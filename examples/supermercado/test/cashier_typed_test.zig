const std = @import("std");
const cashier = @import("cashier");
const postgres = @import("postgres");
const fixture = @import("fixtures/typed_cashier.zig");

test "caja recibe una sesion tipada prestada y conserva filas despues de liberar resultados" {
    var connection: fixture.Connection = .{ .steps = &.{ fixture.lock_cart, fixture.empty_lines } };
    var repository: fixture.Repository = .{ .driver = &connection };
    var db = repository.typed(std.testing.allocator, postgres.codecs);
    defer db.deinit();
    const result = try cashier.execute(&db, .{ .get = 7 }, .{ .now_milliseconds = 0 });
    try connection.expectFinished(true);
    try std.testing.expect(result == .cart);
    try std.testing.expect(result.cart.carrito.id == 7);
    try std.testing.expect(result.cart.carrito.id_cliente == null);
    try std.testing.expectEqualStrings(fixture.instant, result.cart.carrito.fecha_inicio);
    try std.testing.expectEqualStrings("abierto", result.cart.carrito.estado);
    try std.testing.expect(result.cart.items.len == 0 and result.cart.subtotal == 0);
    // La sesión es del llamador y sigue utilizable tras ejecutar el servicio.
    const retained = try db.allocator().dupe(u8, result.cart.carrito.estado);
    try std.testing.expectEqualStrings("abierto", retained);
}

test "fijar cantidad usa la PK completa y calcula el subtotal antes del commit" {
    const row: []const ?[]const u8 = &.{ "7", "4", "3", "11", null };
    var connection: fixture.Connection = .{ .steps = &.{
        fixture.lock_cart,
        .{
            .sql_contains = &.{ "update productos_carritos", "cantidad", "where", "id_carrito", "id_producto" },
            .parameters = &.{ "3", "7", "4" },
            .columns = fixture.line_columns,
            .rows = &.{row},
            .write = true,
        },
        .{ .sql_contains = fixture.empty_lines.sql_contains, .parameters = &.{"7"}, .columns = fixture.line_columns, .rows = &.{row} },
        .{
            .sql_contains = &.{ "select", "from productos_precios", "where", "id" },
            .columns = fixture.price_columns,
            .rows = &.{&.{ "11", "4", fixture.instant, "125" }},
        },
    } };
    var repository: fixture.Repository = .{ .driver = &connection };
    var db = repository.typed(std.testing.allocator, postgres.codecs);
    defer db.deinit();
    const result = try cashier.execute(&db, .{ .set = .{ .cart = 7, .product = 4, .quantity = 3 } }, .{ .now_milliseconds = 0 });
    try connection.expectFinished(true);
    try std.testing.expect(connection.writes == 1);
    try std.testing.expect(result.cart.items.len == 1);
    try std.testing.expect(result.cart.items[0].id_precio == 11);
    try std.testing.expect(result.cart.items[0].id_descuento == null);
    try std.testing.expect(result.cart.items[0].cantidad == 3 and result.cart.subtotal == 375);
}

test "quitar un renglon inexistente conserva ItemNotFound y revierte la transaccion" {
    var connection: fixture.Connection = .{ .steps = &.{
        fixture.lock_cart,
        .{
            .sql_contains = &.{ "delete from productos_carritos", "where", "id_carrito", "id_producto" },
            .parameters = &.{ "7", "4" },
            .columns = fixture.line_columns,
        },
    } };
    var repository: fixture.Repository = .{ .driver = &connection };
    var db = repository.typed(std.testing.allocator, postgres.codecs);
    defer db.deinit();
    try std.testing.expectError(error.ItemNotFound, cashier.execute(&db, .{ .remove = .{ .cart = 7, .product = 4 } }, .{ .now_milliseconds = 0 }));
    try connection.expectFinished(false);
    try std.testing.expect(connection.writes == 0);
}

test "una fila invalida en RETURNING revierte la escritura de caja" {
    var connection: fixture.Connection = .{ .steps = &.{
        fixture.lock_cart,
        .{
            .sql_contains = &.{ "update productos_carritos", "where", "id_carrito", "id_producto" },
            .parameters = &.{ "3", "7", "4" },
            .columns = fixture.line_columns,
            .rows = &.{&.{ "7", "4", "not-an-integer", "11", null }},
            .write = true,
        },
    } };
    var repository: fixture.Repository = .{ .driver = &connection };
    var db = repository.typed(std.testing.allocator, postgres.codecs);
    defer db.deinit();
    try std.testing.expectError(error.InvalidStoredRow, cashier.execute(&db, .{ .set = .{ .cart = 7, .product = 4, .quantity = 3 } }, .{ .now_milliseconds = 0 }));
    try connection.expectFinished(false);
    try std.testing.expect(connection.attempted_writes == 1 and connection.writes == 0);
}

test "repetir el cierre devuelve el ticket historico sin volver a escribir" {
    var closed = fixture.lock_cart;
    closed.rows = &.{&.{ "7", fixture.instant, "cerrado", null }};
    var connection: fixture.Connection = .{ .steps = &.{
        closed,
        .{
            .sql_contains = &.{ "select", "from tickets", "where", "id_carrito" },
            .parameters = &.{"7"},
            .columns = &.{ "id", "id_carrito", "fecha_emision", "total", "id_cliente" },
            .rows = &.{&.{ "90", "7", "2026-01-01 00:01:00+00", "375", null }},
        },
        .{
            .sql_contains = &.{ "select", "from tickets_productos", "where", "id_ticket", "order by" },
            .parameters = &.{"90"},
            .columns = &.{ "id_ticket", "id_producto", "cantidad", "precio_unitario", "importe_descuento" },
            .rows = &.{&.{ "90", "4", "3", "125", "0" }},
        },
    } };
    var repository: fixture.Repository = .{ .driver = &connection };
    var db = repository.typed(std.testing.allocator, postgres.codecs);
    defer db.deinit();
    const result = try cashier.execute(&db, .{ .close = 7 }, .{ .now_milliseconds = 0 });
    try connection.expectFinished(true);
    try std.testing.expect(result == .receipt and !result.receipt.created);
    try std.testing.expect(result.receipt.value.ticket.id == 90 and result.receipt.value.ticket.total == 375);
    try std.testing.expect(result.receipt.value.ticket.id_cliente == null);
    try std.testing.expect(result.receipt.value.items.len == 1 and result.receipt.value.items[0].precio_unitario == 125);
    try std.testing.expect(connection.attempted_writes == 0);
}
