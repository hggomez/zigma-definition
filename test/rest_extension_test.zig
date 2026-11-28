//! Políticas CRUD y composición con un espacio de acciones propio.
const std = @import("std");
const zigma = @import("zigma");
const rest = @import("zigma_rest");
const fixture = @import("fixtures/validation_repository.zig");
const allocator = std.testing.allocator;
const definition = zigma.entityDefinition(zigma.common_type_defs, .{
    .fields = .{ .id = .{ .type = "integer" } },
    .pk = .{"id"},
});
const Row = zigma.Entity(zigma.common_type_defs, definition);
const Model = zigma.Framework(zigma.common_type_defs, zigma.defineEntities(.{
    .things = .{ .Type = Row, .definition = definition },
    .notes = .{ .Type = Row, .definition = definition },
}));
const Repository = fixture.Repository(&.{"id"});
const ReadOnly = rest.ApiWithOptions(Model, rest.common_codecs, .{}, .{
    .methods = .{ .things = &[_]rest.Method{.GET} },
});
const Context = struct { tick: i64 };
const Actions = struct {
    pub const prefix = "/api/actions";
    pub const ValidationContext = Context;
    pub fn init(_: rest.Config) @This() {
        return .{};
    }
    pub fn handle(_: *@This(), a: std.mem.Allocator, repository: anytype, request: rest.Request, context: Context) !rest.Response {
        if (std.mem.eql(u8, request.target, "/api/actions/fail")) return error.OutOfMemory;
        if (!std.mem.eql(u8, request.target, "/api/actions/probe"))
            return .{ .status = 404, .body = try a.dupe(u8, "{}") };
        if (request.method != .POST) return .{ .status = 405, .body = try a.dupe(u8, "{}") };
        var result = try repository.select(a, "things", &.{});
        defer result.deinit();
        return .{ .status = 200, .body = try std.fmt.allocPrint(a, "{{\"tick\":{d}}}", .{context.tick}) };
    }
};
const Api = rest.ComposeApi(ReadOnly, Actions);

fn makeRequest(method: rest.Method, target: []const u8, body: []const u8) rest.Request {
    return .{ .method = method, .target = target, .body = body, .content_type = "application/json" };
}

test "la API anterior mantiene su CRUD sin exigir opciones ni un contexto nuevo" {
    var api = rest.Api(Model, rest.common_codecs, .{}).init(.{});
    var repository = Repository{};
    const result = try api.handle(allocator, &repository, makeRequest(.POST, "/api/things", "{\"id\":7}"), {});
    defer allocator.free(result.body);
    try std.testing.expect(result.status == 201 and repository.insert_calls == 1);
}

test "la política rechaza escrituras antes de parsear cuerpos o filtros y sin tocar el repositorio" {
    inline for (.{ rest.Method.POST, rest.Method.PUT, rest.Method.DELETE }) |method| {
        var api = ReadOnly.init(.{});
        var repository = Repository{};
        const result = try api.handle(allocator, &repository, makeRequest(method, "/api/things?id=not-an-integer", "not-json"), {});
        defer allocator.free(result.body);
        try std.testing.expect(result.status == 405);
        try std.testing.expect(repository.select_calls + repository.insert_calls + repository.update_calls + repository.delete_calls == 0);
    }
}

test "los metadatos de rutas reflejan los métodos permitidos de cada entidad" {
    try std.testing.expect(ReadOnly.routes[0].methods.len == 1 and ReadOnly.routes[0].methods[0] == .GET);
    try std.testing.expect(ReadOnly.routes[1].methods.len == 4);
}

test "las entidades sin política conservan sus escrituras" {
    var api = ReadOnly.init(.{});
    var repository = Repository{};
    const result = try api.handle(allocator, &repository, makeRequest(.POST, "/api/notes", "{\"id\":7}"), {});
    defer allocator.free(result.body);
    try std.testing.expect(result.status == 201 and repository.insert_calls == 1);
}

test "la composición entrega el contexto y el repositorio a la acción" {
    var api = Api.init(.{});
    var repository = Repository{};
    const result = try api.handle(allocator, &repository, makeRequest(.POST, "/api/actions/probe", "{}"), .{ .tick = 123 });
    defer allocator.free(result.body);
    try std.testing.expect(result.status == 200 and repository.select_calls == 1 and repository.deinit_calls == 1);
    try std.testing.expectEqualStrings("{\"tick\":123}", result.body);
}

test "la composición permite combinar acciones con contexto y CRUD de contexto void" {
    var api = Api.init(.{});
    var repository = Repository{};
    const result = try api.handle(allocator, &repository, makeRequest(.GET, "/api/things", ""), .{ .tick = 123 });
    defer allocator.free(result.body);
    try std.testing.expect(result.status == 200 and repository.select_calls == 1);
}

test "un prefijo parecido o una ruta desconocida no alcanza otra acción ni el repositorio" {
    for ([_][]const u8{ "/api/actions-extra/probe", "/api/actions/unknown", "/api/actions", "/api/missing" }) |path| {
        var api = Api.init(.{});
        var repository = Repository{};
        const result = try api.handle(allocator, &repository, makeRequest(.POST, path, "{}"), .{ .tick = 1 });
        defer allocator.free(result.body);
        try std.testing.expect(result.status == 404 and repository.select_calls == 0);
    }
}

test "un método rechazado por la acción no vuelve a despacharse al CRUD" {
    var api = Api.init(.{});
    var repository = Repository{};
    const result = try api.handle(allocator, &repository, makeRequest(.DELETE, "/api/actions/probe", ""), .{ .tick = 1 });
    defer allocator.free(result.body);
    try std.testing.expect(result.status == 405 and repository.delete_calls == 0);
}

test "el límite de cuerpo también se aplica antes de ejecutar acciones personalizadas" {
    var api = Api.init(.{ .max_body_bytes = 2 });
    var repository = Repository{};
    const result = try api.handle(allocator, &repository, makeRequest(.POST, "/api/actions/probe", "large"), .{ .tick = 1 });
    defer allocator.free(result.body);
    try std.testing.expect(result.status == 413 and repository.select_calls == 0);
}

test "los errores de la acción se propagan sin ejecutar otro handler" {
    var api = Api.init(.{});
    var repository = Repository{};
    try std.testing.expectError(error.OutOfMemory, api.handle(allocator, &repository, makeRequest(.POST, "/api/actions/fail", "{}"), .{ .tick = 1 }));
    try std.testing.expect(repository.select_calls + repository.insert_calls == 0);
}

fn validateWithContext(_: Row, context: Context) ?rest.BusinessRuleViolation {
    if (context.tick > 5) return .{ .code = "expired", .message = "Contexto vencido" };
    return null;
}

test "el contexto compartido llega también a los validadores del CRUD compuesto" {
    const Crud = rest.Api(Model, rest.common_codecs, .{
        .notes = rest.BusinessValidator(Row, Context){ .validate = validateWithContext },
    });
    var api = rest.ComposeApi(Crud, Actions).init(.{});
    var repository = Repository{};
    const rejected = try api.handle(allocator, &repository, makeRequest(.POST, "/api/notes", "{\"id\":7}"), .{ .tick = 6 });
    defer allocator.free(rejected.body);
    try std.testing.expect(rejected.status == 422 and repository.insert_calls == 0);
    const accepted = try api.handle(allocator, &repository, makeRequest(.POST, "/api/notes", "{\"id\":7}"), .{ .tick = 4 });
    defer allocator.free(accepted.body);
    try std.testing.expect(accepted.status == 201 and repository.insert_calls == 1);
}
