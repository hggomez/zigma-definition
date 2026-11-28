//! SQL propio del consumidor: valores tipados, cardinalidad, memoria y transacciones.
//! scalar exige una fila (UnexpectedRowCount) y una celda válida (InvalidStoredRow).
const std = @import("std");
const f = @import("compile_errors/fixtures/typed_postgres.zig");
const postgres = f.postgres;

test "query preserva SQL y orden de resultados con parámetros enteros separados" {
    const sql = "SELECT * FROM entries WHERE tenant_id=$1 AND quantity <= $2 ORDER BY item_id DESC";
    var connection = f.Connection{ .steps = &.{.{
        .sql = sql,
        .parameters = &.{ "7", "9223372036854775807" },
        .columns = &.{ "label", "note", "item_id", "tenant_id", "quantity", "enabled" },
        .rows = &.{
            &.{ "db:Beta", "null", "13", "7", "4", "f" },
            &.{ "db:Alpha", null, "12", "7", "3", "t" },
        },
    }} };
    var repository = postgres.Repository(f.Model).init(&connection);
    var db = repository.typed(std.testing.allocator, f.codecs);
    defer db.deinit();
    const rows = try db.query("entries", sql, .{ @as(i64, 7), @as(i64, std.math.maxInt(i64)) });
    try std.testing.expect(@TypeOf(rows) == []f.Entry);
    try connection.expectFinished();
    try std.testing.expect(rows.len == 2 and rows[0].item_id == 13 and rows[1].item_id == 12);
    try std.testing.expect(rows[0].quantity == 4 and !rows[0].enabled and rows[1].enabled);
    try std.testing.expectEqualStrings("Beta", rows[0].label);
    try std.testing.expect(rows[0].note != null and rows[1].note == null);
    try std.testing.expectEqualStrings("null", rows[0].note.?);
    try std.testing.expectEqualStrings("Alpha", rows[1].label);
}

test "query admite resultados vacíos y parámetros opcionales con codec explícito" {
    const sql = "SELECT * FROM entries WHERE tenant_id=$1 AND note IS NOT DISTINCT FROM $2 AND label IS NOT DISTINCT FROM $3 AND enabled=$4 AND quantity=$5 AND note IS DISTINCT FROM $6 AND label=$7";
    var connection = f.Connection{ .steps = &.{.{
        .sql = sql,
        .parameters = &.{ "7", null, null, "false", "-3", "null", "db:Alpha ' $1" },
    }} };
    var repository = postgres.Repository(f.Model).init(&connection);
    var db = repository.typed(std.testing.allocator, f.codecs);
    defer db.deinit();
    const rows = try db.query("entries", sql, .{
        @as(?i64, 7),
        @as(?[]const u8, null),
        db.param("tagged_text", @as(?[]const u8, null)),
        @as(?bool, false),
        @as(i64, -3),
        "null",
        db.param("tagged_text", @as(?[]const u8, "Alpha ' $1")),
    });
    try std.testing.expect(rows.len == 0);
    try connection.expectFinished();
}

test "queryOne permite INSERT con ID generado y devuelve la fila tipada" {
    const sql = "INSERT INTO entries (tenant_id,item_id,quantity,enabled,label,note) VALUES ($1,nextval('entry_ids'),$2,$3,$4,$5) RETURNING *";
    var connection = f.Connection{ .steps = &.{.{
        .sql = sql,
        .parameters = &.{ "7", "3", "true", "db:New ' $1", null },
        .rows = &.{&.{ "7", "41", "3", "t", "db:New ' $1", null }},
    }} };
    var repository = postgres.Repository(f.Model).init(&connection);
    var db = repository.typed(std.testing.allocator, f.codecs);
    defer db.deinit();
    const created = try db.queryOne("entries", sql, .{
        @as(i64, 7), @as(i64, 3), true, db.param("tagged_text", "New ' $1"), @as(?[]const u8, null),
    });
    try std.testing.expect(@TypeOf(created) == ?f.Entry);
    try std.testing.expect(created != null);
    try connection.expectFinished();
    try std.testing.expect(created.?.item_id == 41 and created.?.note == null);
    try std.testing.expectEqualStrings("New ' $1", created.?.label);
}

test "queryOne devuelve null sin filas y rechaza resultados múltiples" {
    for ([_]bool{ false, true }) |multiple| {
        var connection = f.Connection{ .steps = &.{.{ .sql = "SELECT * FROM entries", .rows = if (multiple) &.{ f.row, f.row } else &.{} }} };
        var repository = postgres.Repository(f.Model).init(&connection);
        var db = repository.typed(std.testing.allocator, f.codecs);
        defer db.deinit();
        if (multiple) {
            try std.testing.expectError(error.UnexpectedRowCount, db.queryOne("entries", "SELECT * FROM entries", .{}));
        } else try std.testing.expect((try db.queryOne("entries", "SELECT * FROM entries", .{})) == null);
        try connection.expectFinished();
    }
}

test "query rechaza columnas incorrectas, filas incompletas y valores inválidos liberando el driver" {
    const cases = [_]f.Step{
        .{ .sql = "SELECT * FROM entries", .columns = &.{ "tenant_id", "item_id" }, .rows = &.{&.{ "7", "12" }} },
        .{ .sql = "SELECT * FROM entries", .columns = &.{ "tenant_id", "item_id", "quantity", "enabled", "label", "label" }, .rows = &.{f.row} },
        .{ .sql = "SELECT * FROM entries", .rows = &.{&.{ "7", "12" }} },
        .{ .sql = "SELECT * FROM entries", .rows = &.{&.{ "7", "12", null, "t", "db:Alpha", null }} },
        .{ .sql = "SELECT * FROM entries", .rows = &.{&.{ "7", "12", "not-an-integer", "t", "db:Alpha", null }} },
        .{ .sql = "SELECT * FROM entries", .rows = &.{&.{ "7", "12", "3", "invalid-bool", "db:Alpha", null }} },
        .{ .sql = "SELECT * FROM entries", .rows = &.{&.{ "7", "12", "3", "t", "missing-prefix", null }} },
    };
    for (cases) |step| {
        var connection = f.Connection{ .steps = &.{step} };
        var repository = postgres.Repository(f.Model).init(&connection);
        var db = repository.typed(std.testing.allocator, f.codecs);
        defer db.deinit();
        try std.testing.expectError(error.InvalidStoredRow, db.query("entries", step.sql, .{}));
        try connection.expectFinished();
    }
}

test "un parámetro de dominio inválido evita ejecutar SQL" {
    var connection = f.Connection{ .steps = &.{} };
    var repository = postgres.Repository(f.Model).init(&connection);
    var db = repository.typed(std.testing.allocator, f.codecs);
    defer db.deinit();
    try std.testing.expectError(error.InvalidValue, db.query("entries", "SELECT * FROM entries WHERE label=$1", .{db.param("tagged_text", "")}));
    try std.testing.expect(connection.queries == 0 and connection.executions == 0);
    try connection.expectFinished();
}

test "scalar usa el codec del dominio y conserva el valor después de otras consultas" {
    var connection = f.Connection{ .steps = &.{
        .{ .sql = "SELECT current_label($1)", .parameters = &.{"7"}, .columns = &.{"value"}, .rows = &.{&.{"db:Clock"}} },
        .{ .sql = "SELECT nextval('entry_ids')", .columns = &.{"value"}, .rows = &.{&.{"41"}} },
        .{ .sql = "SELECT false", .columns = &.{"value"}, .rows = &.{&.{"f"}} },
    } };
    var repository = postgres.Repository(f.Model).init(&connection);
    var db = repository.typed(std.testing.allocator, f.codecs);
    defer db.deinit();
    const label = try db.scalar("tagged_text", "SELECT current_label($1)", .{@as(i64, 7)});
    const id = try db.scalar("integer", "SELECT nextval('entry_ids')", .{});
    const enabled = try db.scalar("boolean", "SELECT false", .{});
    try std.testing.expect(@TypeOf(label) == []const u8 and @TypeOf(id) == i64 and @TypeOf(enabled) == bool);
    try connection.expectFinished();
    try std.testing.expectEqualStrings("Clock", label);
    try std.testing.expect(id == 41 and !enabled);
}

test "scalar exige una sola fila y una única celda no nula válida" {
    const Case = struct { columns: []const []const u8 = &.{"value"}, rows: []const []const ?[]const u8, expected: anyerror };
    const cases = [_]Case{
        .{ .rows = &.{}, .expected = error.UnexpectedRowCount },
        .{ .rows = &.{ &.{"db:one"}, &.{"db:two"} }, .expected = error.UnexpectedRowCount },
        .{ .columns = &.{ "first", "second" }, .rows = &.{&.{ "db:one", "db:two" }}, .expected = error.InvalidStoredRow },
        .{ .rows = &.{&.{}}, .expected = error.InvalidStoredRow },
        .{ .rows = &.{&.{null}}, .expected = error.InvalidStoredRow },
        .{ .rows = &.{&.{"invalid"}}, .expected = error.InvalidStoredRow },
    };
    for (cases) |case| {
        var connection = f.Connection{ .steps = &.{.{ .sql = "SELECT current_label()", .columns = case.columns, .rows = case.rows }} };
        var repository = postgres.Repository(f.Model).init(&connection);
        var db = repository.typed(std.testing.allocator, f.codecs);
        defer db.deinit();
        try std.testing.expectError(case.expected, db.scalar("tagged_text", "SELECT current_label()", .{}));
        try connection.expectFinished();
    }
}

test "execute envía parámetros y admite comandos sin RETURNING" {
    const sql = "UPDATE entries SET enabled=$1 WHERE tenant_id=$2 AND item_id=$3";
    var connection = f.Connection{ .steps = &.{.{ .kind = .exec, .sql = sql, .parameters = &.{ "false", "7", "12" }, .write = true }} };
    var repository = postgres.Repository(f.Model).init(&connection);
    var db = repository.typed(std.testing.allocator, f.codecs);
    defer db.deinit();
    const result = try db.execute(sql, .{ false, @as(i64, 7), @as(i64, 12) });
    try std.testing.expect(@TypeOf(result) == void);
    try connection.expectFinished();
    try std.testing.expect(connection.executions == 1 and connection.queries == 0 and connection.writes == 1);
}

fn lockAndReadClock(tx: anytype, milliseconds: i64) ![]const u8 {
    try tx.execute("SELECT pg_advisory_xact_lock($1,$2)", .{ @as(i64, 1937076325), @as(i64, 1) });
    return tx.scalar("tagged_text", "SELECT calendar_time($1)", .{milliseconds});
}

test "execute descarta el resultado de un advisory lock y scalar comparte su transacción" {
    var connection = f.Connection{ .require_transaction = true, .steps = &.{
        .{ .kind = .exec, .sql = "SELECT pg_advisory_xact_lock($1,$2)", .parameters = &.{ "1937076325", "1" } },
        .{ .sql = "SELECT calendar_time($1)", .parameters = &.{"1700000000123"}, .columns = &.{"time"}, .rows = &.{&.{"db:Now"}} },
    } };
    var repository = postgres.Repository(f.Model).init(&connection);
    var db = repository.typed(std.testing.allocator, f.codecs);
    defer db.deinit();
    const now = try db.transaction(@as(i64, 1700000000123), lockAndReadClock);
    try connection.expectFinished();
    try std.testing.expect(connection.executions == 1 and connection.queries == 1);
    try std.testing.expect(connection.begins == 1 and connection.commits == 1 and connection.rollbacks == 0 and !connection.active);
    try std.testing.expectEqualStrings("Now", now);
}

test "las operaciones SQL propias traducen fallos del driver sin exponer SQLSTATE al consumidor" {
    const Failure = struct { cause: anyerror, state: ?[]const u8 = null, expected: anyerror };
    const failures = [_]Failure{
        .{ .cause = error.PostgresError, .state = "23505", .expected = error.Conflict },
        .{ .cause = error.PostgresError, .state = "08006", .expected = error.Unavailable },
        .{ .cause = error.PostgresError, .state = "XX000", .expected = error.DatabaseError },
        .{ .cause = error.NotConnected, .expected = error.Unavailable },
        .{ .cause = error.OutOfMemory, .expected = error.OutOfMemory },
    };
    inline for (.{ "query", "queryOne", "scalar", "execute" }) |method| {
        for (failures) |failure| {
            var connection = f.Connection{ .steps = &.{.{
                .kind = if (std.mem.eql(u8, method, "execute")) .exec else .query,
                .sql = "SELECT * FROM entries",
                .failure = failure.cause,
                .sql_state = failure.state,
            }} };
            var repository = postgres.Repository(f.Model).init(&connection);
            var db = repository.typed(std.testing.allocator, f.codecs);
            defer db.deinit();
            if (comptime std.mem.eql(u8, method, "query")) {
                try std.testing.expectError(failure.expected, db.query("entries", "SELECT * FROM entries", .{}));
            } else if (comptime std.mem.eql(u8, method, "queryOne")) {
                try std.testing.expectError(failure.expected, db.queryOne("entries", "SELECT * FROM entries", .{}));
            } else if (comptime std.mem.eql(u8, method, "scalar")) {
                try std.testing.expectError(failure.expected, db.scalar("integer", "SELECT * FROM entries", .{}));
            } else try std.testing.expectError(failure.expected, db.execute("SELECT * FROM entries", .{}));
            try connection.expectFinished();
        }
    }
}

fn updateAndDecode(tx: anytype, _: void) !?f.Entry {
    return tx.queryOne("entries", "UPDATE entries SET quantity=$1 WHERE tenant_id=$2 AND item_id=$3 RETURNING *", .{ @as(i64, 9), @as(i64, 7), @as(i64, 12) });
}

test "queryOne revierte la escritura si falla el codec de RETURNING" {
    var connection = f.Connection{ .require_transaction = true, .steps = &.{.{
        .sql = "UPDATE entries SET quantity=$1 WHERE tenant_id=$2 AND item_id=$3 RETURNING *",
        .parameters = &.{ "9", "7", "12" },
        .rows = &.{&.{ "7", "12", "9", "t", "invalid", null }},
        .write = true,
    }} };
    var repository = postgres.Repository(f.Model).init(&connection);
    var db = repository.typed(std.testing.allocator, f.codecs);
    defer db.deinit();
    try std.testing.expectError(error.InvalidStoredRow, db.transaction({}, updateAndDecode));
    try connection.expectFinished();
    try std.testing.expect(connection.attempted_writes == 1 and connection.writes == 0);
    try std.testing.expect(connection.begins == 1 and connection.commits == 0 and connection.rollbacks == 1 and !connection.active);
}

fn writeThenFail(tx: anytype, _: void) !void {
    try tx.execute("UPDATE entries SET quantity=$1", .{@as(i64, 9)});
    try tx.execute("INSERT INTO entries SELECT * FROM entries", .{});
}

test "execute revierte escrituras anteriores y conserva Conflict aunque rollback borre SQLSTATE" {
    var connection = f.Connection{ .require_transaction = true, .steps = &.{
        .{ .kind = .exec, .sql = "UPDATE entries SET quantity=$1", .parameters = &.{"9"}, .write = true },
        .{ .kind = .exec, .sql = "INSERT INTO entries SELECT * FROM entries", .failure = error.PostgresError, .sql_state = "23505" },
    } };
    var repository = postgres.Repository(f.Model).init(&connection);
    var db = repository.typed(std.testing.allocator, f.codecs);
    defer db.deinit();
    try std.testing.expectError(error.Conflict, db.transaction({}, writeThenFail));
    try connection.expectFinished();
    try std.testing.expect(connection.attempted_writes == 1 and connection.writes == 0);
    try std.testing.expect(connection.commits == 0 and connection.rollbacks == 1 and !connection.active);
    try std.testing.expect(connection.state == null);
}
test "el repositorio distingue 40001 de otros fallos antes de traducirlos a HTTP" {
    const cases = .{
        .{ "40001", error.SerializationFailure },
        .{ "40002", error.DatabaseError },
        .{ "40P01", error.DatabaseError },
        .{ "23505", error.Conflict },
    };
    inline for (cases) |case| {
        inline for (.{ false, true }) |command| {
            var connection = f.Connection{ .steps = &.{.{
                .kind = if (command) .exec else .query,
                .sql = "SELECT value",
                .failure = error.PostgresError,
                .sql_state = case[0],
            }} };
            var repository = postgres.Repository(f.Model).init(&connection);
            var db = repository.typed(std.testing.allocator, f.codecs);
            defer db.deinit();
            if (command)
                try std.testing.expectError(case[1], db.execute("SELECT value", .{}))
            else
                try std.testing.expectError(case[1], db.scalar("integer", "SELECT value", .{}));
            try connection.expectFinished();
        }
    }
}
