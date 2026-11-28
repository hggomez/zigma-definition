const std = @import("std");
const rest = @import("zigma_rest");
const application = @import("application_rest");
const fixture = @import("fixtures/typed_cashier.zig");

fn handle(connection: *fixture.Connection, request: rest.Request) !rest.Response {
    var repository: fixture.Repository = .{ .driver = connection };
    var api = application.Api.init(.{});
    return api.handle(std.testing.allocator, &repository, request, .{ .now_milliseconds = 0 });
}

fn json(response: rest.Response) !std.json.Parsed(std.json.Value) {
    return std.json.parseFromSlice(std.json.Value, std.testing.allocator, response.body, .{});
}

test "HTTP de caja acepta un repositorio sin connection y serializa antes de liberar la sesion" {
    var connection: fixture.Connection = .{ .steps = &.{ fixture.lock_cart, fixture.empty_lines } };
    const response = try handle(&connection, .{ .method = .GET, .target = "/api/caja/carritos/7" });
    defer std.testing.allocator.free(response.body);
    try std.testing.expect(response.status == 200);
    try connection.expectFinished(true);
    const parsed = try json(response);
    defer parsed.deinit();
    const cart = parsed.value.object.get("carrito").?.object;
    try std.testing.expect(cart.get("id").?.integer == 7);
    try std.testing.expect(cart.get("id_cliente").? == .null);
    try std.testing.expectEqualStrings(fixture.instant, cart.get("fecha_inicio").?.string);
    try std.testing.expect(parsed.value.object.get("subtotal").?.integer == 0);
}

test "publicar un precio usa la transaccion tipada y el calendario de caja" {
    var connection: fixture.Connection = .{ .steps = &.{
        fixture.lock_calendar,
        fixture.calendar_time,
        .{
            .sql_contains = &.{ "insert into productos_precios", "returning" },
            .parameters = &.{ "11", "4", fixture.instant, "125" },
            .columns = fixture.price_columns,
            .rows = &.{&.{ "11", "4", fixture.instant, "125" }},
            .write = true,
        },
    } };
    const response = try handle(&connection, .{
        .method = .POST,
        .target = "/api/productos_precios",
        .content_type = "application/json",
        .body = "{\"id\":11,\"id_producto\":4,\"precio\":125}",
    });
    defer std.testing.allocator.free(response.body);
    try std.testing.expect(response.status == 201);
    try connection.expectFinished(true);
    try std.testing.expect(connection.writes == 1);
    const parsed = try json(response);
    defer parsed.deinit();
    const row = parsed.value.object;
    try std.testing.expectEqualStrings(fixture.instant, row.get("vigencia_desde").?.string);
    try std.testing.expect(row.get("precio").?.integer == 125);
}

test "publicar una promocion retroactiva revierte sin escribir" {
    var connection: fixture.Connection = .{ .steps = &.{ fixture.lock_calendar, fixture.calendar_time } };
    const response = try handle(&connection, .{
        .method = .POST,
        .target = "/api/descuentos_cantidad",
        .content_type = "application/json",
        .body = "{\"id\":12,\"id_producto\":4,\"vigencia_desde\":\"2025-12-31T23:59:59.999Z\",\"cantidad_llevar\":3,\"descuento_porcentaje\":20,\"activo\":true}",
    });
    defer std.testing.allocator.free(response.body);
    try std.testing.expect(response.status == 422);
    try std.testing.expect(std.mem.indexOf(u8, response.body, "retroactive_version") != null);
    try connection.expectFinished(false);
    try std.testing.expect(connection.attempted_writes == 0);
}

test "un conflicto al publicar conserva HTTP 409 y hace rollback en la misma conexion" {
    var connection: fixture.Connection = .{ .steps = &.{
        fixture.lock_calendar,
        fixture.calendar_time,
        .{ .sql_contains = &.{"insert into productos_precios"}, .failure = error.PostgresError, .sql_state = "23505" },
    } };
    const response = try handle(&connection, .{
        .method = .POST,
        .target = "/api/productos_precios",
        .content_type = "application/json",
        .body = "{\"id\":11,\"id_producto\":4,\"precio\":125}",
    });
    defer std.testing.allocator.free(response.body);
    try std.testing.expect(response.status == 409);
    try connection.expectFinished(false);
}

test "HTTP traduce Unavailable de la sesion sin consultar SQLSTATE en el adaptador" {
    var failed = fixture.lock_cart;
    failed.failure = error.PostgresError;
    failed.sql_state = "08006";
    var connection: fixture.Connection = .{ .steps = &.{failed} };
    const response = try handle(&connection, .{ .method = .GET, .target = "/api/caja/carritos/7" });
    defer std.testing.allocator.free(response.body);
    try std.testing.expect(response.status == 503);
    try std.testing.expect(std.mem.indexOf(u8, response.body, "database_unavailable") != null);
    try connection.expectFinished(false);
}

test "un instante almacenado invalido devuelve HTTP 500 y revierte" {
    var invalid = fixture.lock_cart;
    invalid.rows = &.{&.{ "7", "2026-02-30 00:00:00+00", "abierto", null }};
    var connection: fixture.Connection = .{ .steps = &.{invalid} };
    const response = try handle(&connection, .{ .method = .GET, .target = "/api/caja/carritos/7" });
    defer std.testing.allocator.free(response.body);
    try std.testing.expect(response.status == 500);
    try std.testing.expect(std.mem.indexOf(u8, response.body, "database_error") != null);
    try connection.expectFinished(false);
}
