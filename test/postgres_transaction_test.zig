//! El helper no conoce libpq ni la aplicación; controla la propiedad de la transacción.
const std = @import("std");
const postgres = @import("zigma_postgres_crud");
const Connection = struct {
    value: i64 = 7,
    saved: i64 = 0,
    active: bool = false,
    begins: usize = 0,
    commits: usize = 0,
    rollbacks: usize = 0,
    fail_begin: bool = false,
    fail_commit: bool = false,
    fail_rollback: bool = false,
    pub fn begin(self: *@This()) !void {
        if (self.fail_begin) return error.Unavailable;
        if (self.active) return error.TransactionAlreadyActive;
        self.begins += 1;
        self.saved = self.value;
        self.active = true;
    }
    pub fn commit(self: *@This()) !void {
        self.commits += 1;
        if (self.fail_commit) return error.CommitFailed;
        self.active = false;
    }
    pub fn rollback(self: *@This()) !void {
        self.rollbacks += 1;
        self.value = self.saved;
        self.active = false;
        if (self.fail_rollback) return error.RollbackFailed;
    }
};
fn succeed(connection: *Connection, amount: i64) !i64 {
    try std.testing.expect(connection.active);
    connection.value += amount;
    return connection.value;
}
fn fail(connection: *Connection, _: void) error{BusinessFailure}!void {
    connection.value = 999;
    return error.BusinessFailure;
}

test "la transacción confirma una vez y conserva el resultado tipado" {
    var connection = Connection{};
    const value = try postgres.withTransaction(&connection, @as(i64, 5), succeed);
    try std.testing.expect(value == 12 and connection.value == 12);
    try std.testing.expect(connection.begins == 1 and connection.commits == 1 and connection.rollbacks == 0 and !connection.active);
}

test "un fallo de negocio revierte las escrituras y conserva su error" {
    var connection = Connection{};
    try std.testing.expectError(error.BusinessFailure, postgres.withTransaction(&connection, {}, fail));
    try std.testing.expect(connection.value == 7 and connection.commits == 0 and connection.rollbacks == 1);
}

test "un fallo al iniciar no ejecuta el cuerpo ni intenta rollback" {
    var connection = Connection{ .fail_begin = true };
    try std.testing.expectError(error.Unavailable, postgres.withTransaction(&connection, @as(i64, 5), succeed));
    try std.testing.expect(connection.value == 7 and connection.commits == 0 and connection.rollbacks == 0);
}

test "un fallo al confirmar intenta rollback y conserva el error de confirmación" {
    var connection = Connection{ .fail_commit = true };
    try std.testing.expectError(error.CommitFailed, postgres.withTransaction(&connection, @as(i64, 5), succeed));
    try std.testing.expect(connection.value == 7 and connection.commits == 1 and connection.rollbacks == 1);
}

test "el error de rollback no reemplaza el error original" {
    var connection = Connection{ .fail_rollback = true };
    try std.testing.expectError(error.BusinessFailure, postgres.withTransaction(&connection, {}, fail));
    try std.testing.expect(connection.rollbacks == 1);
}

test "una transacción ajena no se confirma ni se revierte" {
    var connection = Connection{ .active = true };
    try std.testing.expectError(error.TransactionAlreadyActive, postgres.withTransaction(&connection, @as(i64, 5), succeed));
    try std.testing.expect(connection.active and connection.value == 7 and connection.commits == 0 and connection.rollbacks == 0);
}
