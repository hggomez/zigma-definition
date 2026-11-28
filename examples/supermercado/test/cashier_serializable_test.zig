//! Caja y publicación adoptan SERIALIZABLE con tres intentos como máximo.
//! El adaptador HTTP conserva un repositorio sin conexión ni SQLSTATE públicos.
const std = @import("std");
const rest = @import("zigma_rest");
const application = @import("application_rest");
const f = @import("fixtures/typed_cashier.zig");
const later = "2026-01-01T00:00:00.124Z";
const price_request: rest.Request = .{
    .method = .POST,
    .target = "/api/productos_precios",
    .content_type = "application/json",
    .body = "{\"id\":11,\"id_producto\":4,\"precio\":125}",
};

fn handle(connection: *f.Connection, request: rest.Request) !rest.Response {
    var repository: f.Repository = .{ .driver = connection };
    var api = application.Api.init(.{});
    return api.handle(std.testing.allocator, &repository, request, .{ .now_milliseconds = 0 });
}

fn serializationFailure(step: f.Step) f.Step {
    var result = step;
    result.failure = error.PostgresError;
    result.sql_state = "40001";
    return result;
}

fn nextTime() f.Step {
    var step = f.calendar_time;
    step.rows = &.{&.{later}};
    return step;
}

fn priceInsert(comptime date: []const u8) f.Step {
    return .{
        .sql_contains = &.{ "insert into productos_precios", "returning" },
        .parameters = &.{ "11", "4", date, "125" },
        .columns = f.price_columns,
        .rows = &.{&.{ "11", "4", date, "125" }},
        .write = true,
    };
}

fn expectAttempts(connection: *f.Connection, begins: usize, commits: usize, rollbacks: usize) !void {
    try std.testing.expect(connection.isolation == .serializable);
    try std.testing.expect(connection.begins == begins and connection.commits == commits and connection.rollbacks == rollbacks);
    try std.testing.expect(!connection.active and connection.position == connection.steps.len);
    try std.testing.expect(connection.issued == connection.released);
}

test "las seis acciones de caja solicitan aislamiento serializable a la sesión" {
    const requests = [_]rest.Request{
        .{ .method = .POST, .target = "/api/caja/carritos", .content_type = "application/json", .body = "{}" },
        .{ .method = .GET, .target = "/api/caja/carritos/7" },
        .{ .method = .POST, .target = "/api/caja/carritos/7/items", .content_type = "application/json", .body = "{\"id_producto\":4,\"cantidad\":1}" },
        .{ .method = .PUT, .target = "/api/caja/carritos/7/items/4", .content_type = "application/json", .body = "{\"cantidad\":2}" },
        .{ .method = .DELETE, .target = "/api/caja/carritos/7/items/4" },
        .{ .method = .POST, .target = "/api/caja/carritos/7/cerrar", .content_type = "application/json", .body = "{}" },
    };
    for (requests) |request| {
        var connection: f.Connection = .{ .steps = &.{}, .begin_failure = error.Unavailable };
        const response = try handle(&connection, request);
        defer std.testing.allocator.free(response.body);
        try std.testing.expect(response.status == 503);
        try std.testing.expect(connection.isolation == .serializable);
        try std.testing.expect(connection.position == 0 and connection.rollbacks == 0 and connection.commits == 0);
    }
}

test "consultar caja reintenta un 40001 del repositorio tipado" {
    var connection: f.Connection = .{ .steps = &.{ serializationFailure(f.lock_cart), f.lock_cart, f.empty_lines } };
    const response = try handle(&connection, .{ .method = .GET, .target = "/api/caja/carritos/7" });
    defer std.testing.allocator.free(response.body);
    try std.testing.expect(response.status == 200);
    try expectAttempts(&connection, 2, 1, 1);
}

test "un commit fallido vuelve a leer el carrito y devuelve solo el estado confirmado" {
    var closed = f.lock_cart;
    closed.rows = &.{&.{ "7", f.instant, "cerrado", null }};
    var connection: f.Connection = .{ .steps = &.{ f.lock_cart, f.empty_lines, closed, f.empty_lines }, .commit_failures = 1 };
    const response = try handle(&connection, .{ .method = .GET, .target = "/api/caja/carritos/7" });
    defer std.testing.allocator.free(response.body);
    try std.testing.expect(response.status == 200);
    try std.testing.expect(std.mem.indexOf(u8, response.body, "cerrado") != null);
    try std.testing.expect(std.mem.indexOf(u8, response.body, "abierto") == null);
    try expectAttempts(&connection, 2, 2, 1);
}

test "una modificación revertida se repite sin conservar escrituras del intento fallido" {
    const row: []const ?[]const u8 = &.{ "7", "4", "3", "11", null };
    const update: f.Step = .{
        .sql_contains = &.{ "update productos_carritos", "cantidad" },
        .parameters = &.{ "3", "7", "4" },
        .columns = f.line_columns,
        .rows = &.{row},
        .write = true,
    };
    var lines = f.empty_lines;
    lines.rows = &.{row};
    var connection: f.Connection = .{ .steps = &.{
        f.lock_cart,                                                                                                                              update, serializationFailure(lines),
        f.lock_cart,                                                                                                                              update, lines,
        .{ .sql_contains = &.{ "select", "from productos_precios" }, .columns = f.price_columns, .rows = &.{&.{ "11", "4", f.instant, "125" }} },
    } };
    const response = try handle(&connection, .{ .method = .PUT, .target = "/api/caja/carritos/7/items/4", .content_type = "application/json", .body = "{\"cantidad\":3}" });
    defer std.testing.allocator.free(response.body);
    try std.testing.expect(response.status == 200);
    try std.testing.expect(connection.attempted_writes == 2 and connection.writes == 1);
    const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, response.body, .{});
    defer parsed.deinit();
    try std.testing.expect(parsed.value.object.get("subtotal").?.integer == 375);
    try expectAttempts(&connection, 2, 1, 1);
}

test "agotados tres intentos caja devuelve 503 sin SQL ni diagnósticos privados" {
    const failed = serializationFailure(f.lock_cart);
    var connection: f.Connection = .{ .steps = &.{ failed, failed, failed } };
    const response = try handle(&connection, .{ .method = .GET, .target = "/api/caja/carritos/7" });
    defer std.testing.allocator.free(response.body);
    try std.testing.expect(response.status == 503);
    try std.testing.expect(std.mem.indexOf(u8, response.body, "transaction_conflict") != null);
    try std.testing.expect(std.mem.indexOf(u8, response.body, "40001") == null);
    try std.testing.expect(std.mem.indexOf(u8, response.body, "SELECT") == null);
    try expectAttempts(&connection, 3, 0, 3);
}

test "publicar un precio reintenta antes de convertir el conflicto a una respuesta HTTP" {
    var connection: f.Connection = .{ .steps = &.{
        f.lock_calendar, f.calendar_time, serializationFailure(priceInsert(f.instant)),
        f.lock_calendar, nextTime(),      priceInsert(later),
    } };
    const response = try handle(&connection, price_request);
    defer std.testing.allocator.free(response.body);
    try std.testing.expect(response.status == 201);
    try std.testing.expect(std.mem.indexOf(u8, response.body, later) != null);
    try std.testing.expect(connection.writes == 1);
    try expectAttempts(&connection, 2, 1, 1);
}

test "una publicación cuyo commit falla libera su respuesta y recalcula la vigencia al reintentar" {
    var connection: f.Connection = .{ .steps = &.{
        f.lock_calendar, f.calendar_time, priceInsert(f.instant),
        f.lock_calendar, nextTime(),      priceInsert(later),
    }, .commit_failures = 1 };
    const response = try handle(&connection, price_request);
    defer std.testing.allocator.free(response.body);
    try std.testing.expect(response.status == 201);
    try std.testing.expect(std.mem.indexOf(u8, response.body, later) != null);
    try std.testing.expect(std.mem.indexOf(u8, response.body, f.instant) == null);
    try std.testing.expect(connection.attempted_writes == 2 and connection.writes == 1);
    try expectAttempts(&connection, 2, 2, 1);
}

test "una vigencia explícita que quedó atrás durante el reintento se rechaza como retroactiva" {
    var connection: f.Connection = .{ .steps = &.{
        f.lock_calendar, f.calendar_time, serializationFailure(priceInsert(f.instant)),
        f.lock_calendar, nextTime(),
    } };
    var request = price_request;
    request.body = "{\"id\":11,\"id_producto\":4,\"vigencia_desde\":\"2026-01-01T00:00:00.123Z\",\"precio\":125}";
    const response = try handle(&connection, request);
    defer std.testing.allocator.free(response.body);
    try std.testing.expect(response.status == 422);
    try std.testing.expect(std.mem.indexOf(u8, response.body, "retroactive_version") != null);
    try std.testing.expect(connection.writes == 0);
    try expectAttempts(&connection, 2, 0, 2);
}

test "publicar promociones también limita a tres los conflictos de serialización" {
    const failed: f.Step = .{ .sql_contains = &.{"insert into descuentos_cantidad"}, .failure = error.PostgresError, .sql_state = "40001" };
    var connection: f.Connection = .{ .steps = &.{
        f.lock_calendar, f.calendar_time, failed,
        f.lock_calendar, f.calendar_time, failed,
        f.lock_calendar, f.calendar_time, failed,
    } };
    const response = try handle(&connection, .{
        .method = .POST,
        .target = "/api/descuentos_cantidad",
        .content_type = "application/json",
        .body = "{\"id\":12,\"id_producto\":4,\"cantidad_llevar\":3,\"descuento_porcentaje\":20,\"activo\":true}",
    });
    defer std.testing.allocator.free(response.body);
    try std.testing.expect(response.status == 503);
    try std.testing.expect(std.mem.indexOf(u8, response.body, "transaction_conflict") != null);
    try std.testing.expect(connection.writes == 0);
    try expectAttempts(&connection, 3, 0, 3);
}
