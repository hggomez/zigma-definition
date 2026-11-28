//! Extensión propuesta: opciones y reintentos sin sacar SQLSTATE a los consumidores.
//! Los resultados pertenecen a la sesión; solo se devuelve el intento confirmado.
const std = @import("std");
const f = @import("compile_errors/fixtures/typed_postgres.zig");
const options: f.postgres.TransactionOptions = .{ .isolation = .serializable, .max_attempts = 3 };
const read: f.Step = .{ .sql = "SELECT value", .columns = &.{"value"}, .rows = &.{&.{"7"}} };
const conflict: f.Step = .{ .sql = "SELECT value", .failure = error.PostgresError, .sql_state = "40001" };
const Context = struct {
    calls: usize = 0,
    fn execute(tx: anytype, self: *@This()) !i64 {
        self.calls += 1;
        return tx.scalar("integer", "SELECT value", .{});
    }
};

test "la sesión tipada acepta opciones y conserva el resultado tras confirmar" {
    var connection = f.Connection{ .steps = &.{read}, .require_transaction = true };
    var repository = f.postgres.Repository(f.Model).init(&connection);
    var db = repository.typed(std.testing.allocator, f.codecs);
    defer db.deinit();
    var context = Context{};
    const value = try db.transactionOptions(&context, options, Context.execute);
    try std.testing.expect(value == 7 and context.calls == 1 and connection.isolation == .serializable);
    try std.testing.expect(connection.commits == 1 and connection.rollbacks == 0);
    try connection.expectFinished();
}

test "la sesión tipada reintenta el error normalizado y vuelve a ejecutar sus lecturas" {
    var connection = f.Connection{ .steps = &.{ conflict, read }, .require_transaction = true };
    var repository = f.postgres.Repository(f.Model).init(&connection);
    var db = repository.typed(std.testing.allocator, f.codecs);
    defer db.deinit();
    var context = Context{};
    const value = try db.transactionOptions(&context, options, Context.execute);
    try std.testing.expect(value == 7 and context.calls == 2);
    try std.testing.expect(connection.begins == 2 and connection.commits == 1 and connection.rollbacks == 1);
    try connection.expectFinished();
}

test "el fallo de serialización al confirmar descarta la respuesta del primer intento" {
    var later = read;
    later.rows = &.{&.{"20"}};
    var connection = f.Connection{ .steps = &.{ read, later }, .commit_failures = 1, .require_transaction = true };
    var repository = f.postgres.Repository(f.Model).init(&connection);
    var db = repository.typed(std.testing.allocator, f.codecs);
    defer db.deinit();
    var context = Context{};
    const value = try db.transactionOptions(&context, options, Context.execute);
    try std.testing.expect(value == 20 and context.calls == 2);
    try std.testing.expect(connection.commits == 2 and connection.rollbacks == 1);
    try connection.expectFinished();
}

test "agotar los reintentos tipados devuelve SerializationFailure sin diagnósticos privados" {
    var connection = f.Connection{ .steps = &.{ conflict, conflict, conflict }, .require_transaction = true };
    var repository = f.postgres.Repository(f.Model).init(&connection);
    var db = repository.typed(std.testing.allocator, f.codecs);
    defer db.deinit();
    var context = Context{};
    try std.testing.expectError(error.SerializationFailure, db.transactionOptions(&context, options, Context.execute));
    try std.testing.expect(context.calls == 3 and connection.commits == 0 and connection.rollbacks == 3);
    try connection.expectFinished();
}

test "agotar los commits tipados devuelve el mismo error normalizado" {
    var connection = f.Connection{ .steps = &.{ read, read, read }, .commit_failures = 3, .require_transaction = true };
    var repository = f.postgres.Repository(f.Model).init(&connection);
    var db = repository.typed(std.testing.allocator, f.codecs);
    defer db.deinit();
    var context = Context{};
    try std.testing.expectError(error.SerializationFailure, db.transactionOptions(&context, options, Context.execute));
    try std.testing.expect(context.calls == 3 and connection.commits == 3 and connection.rollbacks == 3);
    try connection.expectFinished();
}

test "la sesión sin opciones conserva un intento aunque el error sea de serialización" {
    var connection = f.Connection{ .steps = &.{conflict}, .require_transaction = true };
    var repository = f.postgres.Repository(f.Model).init(&connection);
    var db = repository.typed(std.testing.allocator, f.codecs);
    defer db.deinit();
    var context = Context{};
    try std.testing.expectError(error.SerializationFailure, db.transaction(&context, Context.execute));
    try std.testing.expect(context.calls == 1 and connection.isolation == null and connection.rollbacks == 1);
    try connection.expectFinished();
}

test "un error de negocio conserva su identidad y no reintenta la transacción tipada" {
    const Business = struct {
        fn execute(tx: anytype, count: *usize) !void {
            count.* += 1;
            _ = try tx.scalar("integer", "SELECT value", .{});
            return error.InvalidQuantity;
        }
    };
    var connection = f.Connection{ .steps = &.{read}, .require_transaction = true };
    var repository = f.postgres.Repository(f.Model).init(&connection);
    var db = repository.typed(std.testing.allocator, f.codecs);
    defer db.deinit();
    var calls: usize = 0;
    try std.testing.expectError(error.InvalidQuantity, db.transactionOptions(&calls, options, Business.execute));
    try std.testing.expect(calls == 1 and connection.rollbacks == 1);
    try connection.expectFinished();
}
