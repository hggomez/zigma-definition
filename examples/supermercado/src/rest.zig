//! API pública: políticas CRUD, publicación de versiones y acciones transaccionales.
const std = @import("std");
const rest = @import("zigma_rest");
const postgres = @import("application_postgres");
const contract = @import("contract");
const domain = @import("domain_rest.zig");
const http = @import("cashier_http.zig");
const calendar = @import("cashier_calendar.zig");
const context = @import("validation_context.zig");
pub const codecs = domain.codecs;
pub const business_validators = domain.business_validators;
pub const ContextProvider = context.ContextProvider;

const Crud = rest.ApiWithOptions(contract.Model, codecs, business_validators, .{ .methods = .{
    .carritos = &[_]rest.Method{.GET},
    .productos_carritos = &[_]rest.Method{.GET},
    .tickets = &[_]rest.Method{.GET},
    .tickets_productos = &[_]rest.Method{.GET},
    .productos_precios = &[_]rest.Method{ .GET, .POST },
    .descuentos_cantidad = &[_]rest.Method{ .GET, .POST },
} });
const Composed = rest.ComposeApi(Crud, http.Actions);

pub const Api = struct {
    pub const ValidationContext = context.ValidationContext;
    pub const routes = Composed.routes;
    composed: Composed,
    config: rest.Config,

    pub fn init(config: rest.Config) @This() {
        return .{ .composed = Composed.init(config), .config = config };
    }

    pub fn handle(self: *@This(), allocator: std.mem.Allocator, repository: anytype, request: rest.Request, clock: ValidationContext) !rest.Response {
        if (request.body.len > self.config.max_body_bytes)
            return rest.errorResponse(allocator, 413, "body_too_large", "El cuerpo supera el límite permitido");
        const end = std.mem.indexOfScalar(u8, request.target, '?') orelse request.target.len;
        const path = request.target[0..end];
        if (request.method == .POST and (std.mem.eql(u8, path, "/api/productos_precios") or std.mem.eql(u8, path, "/api/descuentos_cantidad"))) {
            if (end != request.target.len) return http.failure(allocator, error.InvalidRequest);
            var scratch = std.heap.ArenaAllocator.init(allocator);
            defer scratch.deinit();
            var publication = Publication(@TypeOf(repository)){
                .api = self,
                .allocator = allocator,
                .scratch = scratch.allocator(),
                .repository = repository,
                .request = request,
                .clock = clock,
            };
            var db = repository.typed(allocator, postgres.codecs);
            defer db.deinit();
            db.transactionOptions(&publication, calendar.transaction_options, publish) catch |err| {
                if (err == error.RequestRejected) return publication.response.?;
                if (publication.response) |response| allocator.free(response.body);
                return http.failure(allocator, err);
            };
            return publication.response.?;
        }
        return self.composed.handle(allocator, repository, request, clock);
    }

    fn Publication(comptime Repository: type) type {
        return struct {
            api: *Api,
            allocator: std.mem.Allocator,
            scratch: std.mem.Allocator,
            repository: Repository,
            request: rest.Request,
            clock: ValidationContext,
            response: ?rest.Response = null,
        };
    }

    fn publish(tx: anytype, publication: anytype) !void {
        // Un commit fallido puede dejar una respuesta construida. Cada intento
        // empieza desde la solicitud original y libera la respuesta descartada.
        if (publication.response) |previous| publication.allocator.free(previous.body);
        publication.response = null;
        var parsed = try http.object(publication.scratch, publication.request);
        defer parsed.deinit();
        try calendar.lock(tx);
        const now = try calendar.time(tx, publication.clock.now_milliseconds);
        if (parsed.value.object.get("vigencia_desde")) |explicit| {
            const value = try codecs.instante.jsonToPostgres(publication.scratch, explicit);
            if (std.mem.order(u8, value, now) == .lt) return error.RetroactiveVersion;
        } else {
            try parsed.value.object.put(parsed.arena.allocator(), "vigencia_desde", .{ .string = now });
        }
        // El CRUD valida todas las propiedades y reglas y usa los mismos codecs.
        const body = try rest.jsonResponse(publication.scratch, 200, parsed.value);
        var normalized = publication.request;
        normalized.body = body.body;
        var repository = PublicationRepository(@TypeOf(publication.repository)){ .inner = publication.repository };
        var crud = Crud.init(publication.api.config);
        publication.response = try crud.handle(publication.allocator, &repository, normalized, if (Crud.ValidationContext == void) {} else publication.clock);
        // Conservar el error tipado antes de que la respuesta CRUD lo oculte. El
        // coordinador debe poder repetir INSERT y validaciones sin leer SQLSTATE
        // ni interpretar un cuerpo JSON en la aplicación.
        if (repository.serialization_failure) return error.SerializationFailure;
        // Una respuesta HTTP de error también revierte la transacción, incluida la
        // conexión que PostgreSQL dejó abortada por una restricción de integridad.
        if (publication.response.?.status >= 400) return error.RequestRejected;
    }
};

/// Adaptador local del CRUD usado durante la publicación. Solo observa INSERT;
/// las otras operaciones se delegan para conservar el contrato del controlador.
fn PublicationRepository(comptime Repository: type) type {
    return struct {
        inner: Repository,
        serialization_failure: bool = false,

        pub fn insert(self: *@This(), allocator: std.mem.Allocator, entity: []const u8, values: []const rest.FieldValue) @TypeOf(self.inner.insert(allocator, entity, values)) {
            return self.inner.insert(allocator, entity, values) catch |err| {
                self.serialization_failure = err == error.SerializationFailure;
                return err;
            };
        }

        pub fn select(self: *@This(), allocator: std.mem.Allocator, entity: []const u8, filters: []const rest.FieldValue) @TypeOf(self.inner.select(allocator, entity, filters)) {
            return self.inner.select(allocator, entity, filters);
        }

        pub fn update(self: *@This(), allocator: std.mem.Allocator, entity: []const u8, values: []const rest.FieldValue, filters: []const rest.FieldValue) @TypeOf(self.inner.update(allocator, entity, values, filters)) {
            return self.inner.update(allocator, entity, values, filters);
        }

        pub fn delete(self: *@This(), allocator: std.mem.Allocator, entity: []const u8, filters: []const rest.FieldValue) @TypeOf(self.inner.delete(allocator, entity, filters)) {
            return self.inner.delete(allocator, entity, filters);
        }
    };
}
