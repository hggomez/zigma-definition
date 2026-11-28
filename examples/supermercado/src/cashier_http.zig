//! Adaptación HTTP de los casos de uso. El servicio no recibe JSON ni estados HTTP.
const std = @import("std");
const rest = @import("zigma_rest");
const cashier = @import("cashier.zig");
const postgres = @import("application_postgres");
const Context = @import("validation_context.zig").ValidationContext;

pub fn object(allocator: std.mem.Allocator, request: rest.Request) !std.json.Parsed(std.json.Value) {
    const content_type = request.content_type orelse return error.UnsupportedMediaType;
    const end = std.mem.indexOfScalar(u8, content_type, ';') orelse content_type.len;
    if (!std.ascii.eqlIgnoreCase(std.mem.trim(u8, content_type[0..end], " \t"), "application/json"))
        return error.UnsupportedMediaType;
    const parsed = std.json.parseFromSlice(std.json.Value, allocator, request.body, .{ .duplicate_field_behavior = .@"error" }) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return error.InvalidRequest,
    };
    errdefer parsed.deinit();
    if (parsed.value != .object) return error.InvalidRequest;
    return parsed;
}

fn checkFields(value: std.json.ObjectMap, fields: []const []const u8) !void {
    for (value.keys()) |name| {
        for (fields) |allowed| {
            if (std.mem.eql(u8, name, allowed)) break;
        } else return error.InvalidRequest;
    }
}

fn integer(value: std.json.ObjectMap, field: []const u8) !i64 {
    const node = value.get(field) orelse return error.InvalidRequest;
    if (node != .integer) return error.InvalidRequest;
    return node.integer;
}

fn identifier(text: []const u8) !i64 {
    if (text.len == 0) return error.RouteNotFound;
    for (text, 0..) |byte, index| {
        if (!std.ascii.isDigit(byte) and !(index == 0 and byte == '-')) return error.RouteNotFound;
    }
    return std.fmt.parseInt(i64, text, 10) catch error.RouteNotFound;
}

fn decode(allocator: std.mem.Allocator, request: rest.Request) !cashier.Command {
    const end = std.mem.indexOfScalar(u8, request.target, '?') orelse request.target.len;
    const path = request.target[0..end];
    // ComposeApi ya reservó el prefijo /api/caja. La barra inicial deja un
    // segmento vacío: ["", "api", "caja", "carritos", id, "items", producto].
    // Por eso la colección tiene 4 segmentos y un renglón concreto tiene 7.
    var pieces = std.mem.splitScalar(u8, path, '/');
    var segments: [7][]const u8 = undefined;
    var count: usize = 0;
    while (pieces.next()) |part| {
        if (count == segments.len) return error.RouteNotFound;
        segments[count] = part;
        count += 1;
    }
    if (count < 4 or !std.mem.eql(u8, segments[3], "carritos")) return error.RouteNotFound;
    const cart = if (count > 4) try identifier(segments[4]) else 0;
    var action: enum { open, get, add, set, remove, close } = undefined;
    if (count == 4) {
        // POST /api/caja/carritos: abre un carrito vacío, con cliente opcional.
        if (request.method != .POST) return error.MethodNotAllowed;
        action = .open;
    } else if (count == 5) {
        // GET /api/caja/carritos/{id}: consulta el carrito, sus renglones y subtotal.
        if (request.method != .GET) return error.MethodNotAllowed;
        action = .get;
    } else if (count == 6 and std.mem.eql(u8, segments[5], "cerrar")) {
        // POST /api/caja/carritos/{id}/cerrar: emite el ticket y cierra el carrito.
        // El servicio devuelve el ticket existente si el cierre se repite.
        if (request.method != .POST) return error.MethodNotAllowed;
        action = .close;
    } else if (count == 6 and std.mem.eql(u8, segments[5], "items")) {
        // POST /api/caja/carritos/{id}/items: agrega un producto o incrementa
        // sus unidades; el cuerpo indica id_producto y cantidad.
        if (request.method != .POST) return error.MethodNotAllowed;
        action = .add;
    } else if (count == 7 and std.mem.eql(u8, segments[5], "items")) {
        _ = try identifier(segments[6]);
        action = switch (request.method) {
            // PUT /api/caja/carritos/{id}/items/{producto}: fija la cantidad absoluta.
            .PUT => .set,
            // DELETE /api/caja/carritos/{id}/items/{producto}: quita el renglón completo.
            .DELETE => .remove,
            else => return error.MethodNotAllowed,
        };
    } else return error.RouteNotFound;
    // Los identificadores van en la ruta; estos endpoints no admiten query params.
    if (end != request.target.len) return error.InvalidRequest;
    if (action == .get) return .{ .get = cart };
    if (action == .remove) {
        if (request.body.len != 0) return error.InvalidRequest;
        return .{ .remove = .{ .cart = cart, .product = try identifier(segments[6]) } };
    }
    const parsed = try object(allocator, request);
    defer parsed.deinit();
    const value = parsed.value.object;
    switch (action) {
        .open => {
            try checkFields(value, &.{"id_cliente"});
            const customer = value.get("id_cliente");
            return .{ .open = if (customer == null or customer.? == .null) null else try integer(value, "id_cliente") };
        },
        .add => {
            try checkFields(value, &.{ "id_producto", "cantidad" });
            return .{ .add = .{ .cart = cart, .product = try integer(value, "id_producto"), .quantity = try integer(value, "cantidad") } };
        },
        .set => {
            try checkFields(value, &.{"cantidad"});
            return .{ .set = .{ .cart = cart, .product = try identifier(segments[6]), .quantity = try integer(value, "cantidad") } };
        },
        .close => {
            try checkFields(value, &.{});
            return .{ .close = cart };
        },
        else => unreachable,
    }
}

pub fn failure(allocator: std.mem.Allocator, err: anyerror) !rest.Response {
    const details: struct { u16, []const u8, []const u8 } = switch (err) {
        error.OutOfMemory => return err,
        error.SerializationFailure => .{ 503, "transaction_conflict", "No se pudo completar la operación por concurrencia; vuelva a intentar" },
        error.RouteNotFound => .{ 404, "not_found", "Ruta inexistente" },
        error.MethodNotAllowed => .{ 405, "method_not_allowed", "Método no permitido" },
        error.UnsupportedMediaType => .{ 415, "unsupported_media_type", "Se requiere application/json" },
        error.InvalidRequest, error.InvalidValue => .{ 400, "invalid_request", "Campos o valores inválidos" },
        error.CustomerNotFound => .{ 404, "customer_not_found", "Cliente inexistente" },
        error.ProductNotFound => .{ 404, "product_not_found", "Producto inexistente" },
        error.CartNotFound => .{ 404, "cart_not_found", "Carrito inexistente" },
        error.ItemNotFound => .{ 404, "item_not_found", "Renglón inexistente" },
        error.CartNotOpen => .{ 409, "cart_not_open", "El carrito no está abierto" },
        error.PriceNotFound => .{ 422, "price_not_found", "No hay un precio vigente a la apertura" },
        error.InvalidQuantity => .{ 422, "quantity_must_be_positive", "La cantidad debe ser positiva" },
        error.QuantityOverflow => .{ 422, "quantity_overflow", "La cantidad supera el rango permitido" },
        error.AmountOverflow => .{ 422, "amount_overflow", "El importe supera el rango permitido" },
        error.EmptyCart => .{ 422, "empty_cart", "No se puede emitir un ticket vacío" },
        error.RetroactiveVersion => .{ 422, "retroactive_version", "La versión no puede alterar condiciones de carritos ya abiertos" },
        error.Conflict => .{ 409, "constraint_conflict", "La operación viola una restricción de la base" },
        error.Unavailable, error.NotConnected, error.ConnectionFailed => .{ 503, "database_unavailable", "Base de datos no disponible" },
        else => .{ 500, "database_error", "No se pudo completar la operación" },
    };
    return rest.errorResponse(allocator, details[0], details[1], details[2]);
}

pub const Actions = struct {
    pub const prefix = "/api/caja";
    pub const ValidationContext = Context;
    pub fn init(_: rest.Config) @This() {
        return .{};
    }
    pub fn handle(_: *@This(), allocator: std.mem.Allocator, repository: anytype, request: rest.Request, context: Context) !rest.Response {
        var scratch = std.heap.ArenaAllocator.init(allocator);
        defer scratch.deinit();
        const command = decode(scratch.allocator(), request) catch |err| return failure(allocator, err);
        var db = repository.typed(allocator, postgres.codecs);
        defer db.deinit();
        const result = cashier.execute(&db, command, context) catch |err| return failure(allocator, err);
        return switch (result) {
            .cart => |cart| rest.jsonResponse(allocator, if (command == .open) 201 else 200, cart),
            .receipt => |receipt| rest.jsonResponse(allocator, if (receipt.created) 201 else 200, receipt.value),
        };
    }
};
