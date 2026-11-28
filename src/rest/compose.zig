//! Composición independiente del transporte y del dominio del consumidor.
const std = @import("std");
const types = @import("types.zig");
const responses = @import("response.zig");

fn within(path: []const u8, prefix: []const u8) bool {
    return std.mem.eql(u8, path, prefix) or
        (std.mem.startsWith(u8, path, prefix) and path.len > prefix.len and path[prefix.len] == '/');
}

pub fn ComposeApi(comptime Crud: type, comptime Actions: type) type {
    const prefix = Actions.prefix;
    if (prefix.len < 2 or prefix[0] != '/' or prefix[prefix.len - 1] == '/' or
        std.mem.indexOfAny(u8, prefix, "?#") != null)
        @compileError("REST extension: prefix must be an absolute path without trailing slash or query");
    for (Crud.routes) |route| {
        if (within(route.path, prefix) or within(prefix, route.path))
            @compileError("REST extension prefix '" ++ prefix ++ "': overlaps a CRUD route");
    }
    if (Crud.ValidationContext != void and Crud.ValidationContext != Actions.ValidationContext)
        @compileError("REST composition: incompatible validation contexts");
    return struct {
        pub const ValidationContext = Actions.ValidationContext;
        /// Metadatos de colecciones CRUD; Actions es dueño de las rutas de su prefijo.
        pub const routes = Crud.routes;
        config: types.Config,
        crud: Crud,
        actions: Actions,

        pub fn init(config: types.Config) @This() {
            return .{ .config = config, .crud = Crud.init(config), .actions = Actions.init(config) };
        }

        pub fn handle(self: *@This(), allocator: std.mem.Allocator, repository: anytype, request: types.Request, context: ValidationContext) !types.Response {
            if (request.body.len > self.config.max_body_bytes)
                return responses.requestValidationResponse(allocator, error.BodyTooLarge);
            const end = std.mem.indexOfScalar(u8, request.target, '?') orelse request.target.len;
            if (within(request.target[0..end], prefix))
                return self.actions.handle(allocator, repository, request, context);
            return self.crud.handle(allocator, repository, request, if (Crud.ValidationContext == void) {} else context);
        }
    };
}
