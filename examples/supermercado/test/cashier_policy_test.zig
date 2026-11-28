//! Política pública del consumidor; los codecs y validadores conservan sus pruebas propias.
const std = @import("std");
const rest = @import("zigma_rest");
const application = @import("application_rest");

fn expectMethods(path: []const u8, expected: []const rest.Method) !void {
    for (application.Api.routes) |route| {
        if (!std.mem.eql(u8, path, route.path)) continue;
        try std.testing.expect(route.methods.len == expected.len);
        for (route.methods, expected) |actual, wanted| try std.testing.expect(actual == wanted);
        return;
    }
    return error.MissingCrudRoute;
}

test "carritos renglones y tickets solo permiten lectura por el CRUD público" {
    for ([_][]const u8{ "/api/carritos", "/api/productos_carritos", "/api/tickets", "/api/tickets_productos" }) |path|
        try expectMethods(path, &.{.GET});
}

test "precios y promociones permiten consultar y agregar versiones pero no reescribirlas" {
    for ([_][]const u8{ "/api/productos_precios", "/api/descuentos_cantidad" }) |path|
        try expectMethods(path, &.{ .GET, .POST });
}

test "productos y clientes conservan los cuatro métodos CRUD" {
    for ([_][]const u8{ "/api/productos", "/api/clientes" }) |path|
        try expectMethods(path, &.{ .GET, .POST, .PUT, .DELETE });
}

test "la API de caja exige un contexto temporal obtenido por el servidor" {
    try std.testing.expect(application.Api.ValidationContext != void);
    try std.testing.expect(@hasDecl(application, "ContextProvider"));
}
