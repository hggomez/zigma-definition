//! Casos de uso de caja. Cada operación usa una transacción y cada carrito una fila bloqueada.
const std = @import("std");
const contract = @import("contract");
const pricing = @import("pricing");
const calendar = @import("cashier_calendar.zig");
const Context = @import("validation_context.zig").ValidationContext;

const QuantityChange = struct { cart: i64, product: i64, quantity: i64 };
pub const Command = union(enum) {
    open: ?i64,
    get: i64,
    add: QuantityChange,
    set: QuantityChange,
    remove: struct { cart: i64, product: i64 },
    close: i64,
};
pub const Item = struct {
    id_producto: i64,
    cantidad: i64,
    id_precio: i64,
    id_descuento: ?i64,
    precio_unitario: i64,
    bruto: i64,
    descuento: i64,
    total: i64,
};
pub const Cart = struct { carrito: contract.Carrito, items: []const Item, subtotal: i64 };
pub const Receipt = struct { ticket: contract.Ticket, items: []const contract.TicketProducto };
pub const Result = union(enum) { cart: Cart, receipt: struct { value: Receipt, created: bool } };

/// Toma prestada una sesión tipada. El resultado pertenece a esa sesión y sigue
/// vigente después del commit, hasta que el llamador ejecute db.deinit().
pub fn execute(db: anytype, command: Command, context: Context) !Result {
    return db.transactionOptions(.{ .command = command, .context = context }, calendar.transaction_options, transact);
}

fn transact(tx: anytype, input: anytype) !Result {
    const command: Command = input.command;
    if (command == .open) {
        if (command.open) |customer| {
            if (try tx.get("clientes", .{ .id = customer }) == null)
                return error.CustomerNotFound;
        }
        try calendar.lock(tx);
        const now = try calendar.openingTime(tx, input.context.now_milliseconds);
        const cart = try tx.insert("carritos", .{
            .id = try tx.scalar("integer", "SELECT nextval('carritos_id_seq')", .{}),
            .fecha_inicio = now,
            .estado = "abierto",
            .id_cliente = command.open,
        });
        return .{ .cart = try view(tx, cart) };
    }
    const cart_id = switch (command) {
        .open => unreachable,
        .get, .close => |id| id,
        .add, .set => |change| change.cart,
        .remove => |change| change.cart,
    };
    const cart = (try tx.getForUpdate("carritos", .{ .id = cart_id })) orelse return error.CartNotFound;
    if (command == .get) return .{ .cart = try view(tx, cart) };
    if (command == .close and std.mem.eql(u8, cart.estado, "cerrado"))
        return .{ .receipt = .{ .value = try receipt(tx, cart.id), .created = false } };
    if (!std.mem.eql(u8, cart.estado, "abierto")) return error.CartNotOpen;

    switch (command) {
        .open, .get => unreachable,
        .add => |change| {
            if (change.quantity <= 0) return error.InvalidQuantity;
            if (try tx.get("productos", .{ .id = change.product }) == null)
                return error.ProductNotFound;
            const key: contract.Model.Key("productos_carritos") = .{ .id_carrito = cart.id, .id_producto = change.product };
            if (try tx.get("productos_carritos", key)) |row| {
                const sum = @addWithOverflow(row.cantidad, change.quantity);
                if (sum[1] != 0) return error.QuantityOverflow;
                _ = (try tx.update("productos_carritos", key, .{ .cantidad = .{ .set = sum[0] } })) orelse return error.ItemNotFound;
            } else {
                const price = (try tx.queryOne("productos_precios", "SELECT * FROM productos_precios WHERE id_producto=$1 AND vigencia_desde <= $2 ORDER BY vigencia_desde DESC LIMIT 1", .{ change.product, tx.param("instante", cart.fecha_inicio) })) orelse return error.PriceNotFound;
                // Primero se elige la última versión; activo=false no revive otra anterior.
                const offer = try tx.queryOne("descuentos_cantidad", "SELECT * FROM descuentos_cantidad WHERE id_producto=$1 AND vigencia_desde <= $2 ORDER BY vigencia_desde DESC LIMIT 1", .{ change.product, tx.param("instante", cart.fecha_inicio) });
                _ = try tx.insert("productos_carritos", .{
                    .id_carrito = cart.id,
                    .id_producto = change.product,
                    .cantidad = change.quantity,
                    .id_precio = price.id,
                    .id_descuento = if (offer) |version| if (version.activo) version.id else null else null,
                });
            }
        },
        .set => |change| {
            if (change.quantity <= 0) return error.InvalidQuantity;
            _ = (try tx.update("productos_carritos", .{ .id_carrito = cart.id, .id_producto = change.product }, .{ .cantidad = .{ .set = change.quantity } })) orelse return error.ItemNotFound;
        },
        .remove => |change| {
            _ = (try tx.delete("productos_carritos", .{ .id_carrito = cart.id, .id_producto = change.product })) orelse return error.ItemNotFound;
        },
        .close => {
            const current = try view(tx, cart);
            if (current.items.len == 0) return error.EmptyCart;
            const now = try calendar.time(tx, input.context.now_milliseconds);
            const ticket = try tx.insert("tickets", .{
                .id = try tx.scalar("integer", "SELECT nextval('tickets_id_seq')", .{}),
                .id_carrito = cart.id,
                .fecha_emision = now,
                .total = current.subtotal,
                .id_cliente = cart.id_cliente,
            });
            for (current.items) |item| {
                _ = try tx.insert("tickets_productos", .{
                    .id_ticket = ticket.id,
                    .id_producto = item.id_producto,
                    .cantidad = item.cantidad,
                    .precio_unitario = item.precio_unitario,
                    .importe_descuento = item.descuento,
                });
            }
            _ = (try tx.update("carritos", .{ .id = cart.id }, .{ .estado = .{ .set = "cerrado" } })) orelse return error.CartNotFound;
            return .{ .receipt = .{ .value = try receipt(tx, cart.id), .created = true } };
        },
    }
    // El cálculo ocurre antes de confirmar: un overflow también revierte la modificación.
    return .{ .cart = try view(tx, cart) };
}

fn view(tx: anytype, cart: contract.Carrito) !Cart {
    const rows = try tx.query("productos_carritos", "SELECT * FROM productos_carritos WHERE id_carrito=$1 ORDER BY id_producto", .{cart.id});
    const items = try tx.allocator().alloc(Item, rows.len);
    var subtotal: i64 = 0;
    for (rows, items) |row, *item| {
        const price = (try tx.get("productos_precios", .{ .id = row.id_precio })) orelse return error.InvalidStoredRow;
        if (price.id_producto != row.id_producto) return error.InvalidStoredRow;
        var promotion: ?contract.DescuentoCantidad = null;
        if (row.id_descuento) |offer_id| {
            const offer = (try tx.get("descuentos_cantidad", .{ .id = offer_id })) orelse return error.InvalidStoredRow;
            if (offer.id_producto != row.id_producto) return error.InvalidStoredRow;
            promotion = offer;
        }
        const amounts = try pricing.calculateLine(row.cantidad, price.precio, promotion);
        const sum = @addWithOverflow(subtotal, amounts.total);
        if (sum[1] != 0) return error.AmountOverflow;
        subtotal = sum[0];
        item.* = .{ .id_producto = row.id_producto, .cantidad = row.cantidad, .id_precio = row.id_precio, .id_descuento = row.id_descuento, .precio_unitario = price.precio, .bruto = amounts.bruto, .descuento = amounts.descuento, .total = amounts.total };
    }
    return .{ .carrito = cart, .items = items, .subtotal = subtotal };
}

fn receipt(tx: anytype, cart: i64) !Receipt {
    const tickets = try tx.select("tickets", .{ .id_carrito = cart });
    if (tickets.len != 1) return error.InvalidStoredRow;
    return .{ .ticket = tickets[0], .items = try tx.query("tickets_productos", "SELECT * FROM tickets_productos WHERE id_ticket=$1 ORDER BY id_producto", .{tickets[0].id}) };
}
