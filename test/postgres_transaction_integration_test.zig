//! Aislamiento y reintentos contra el PostgreSQL descartable de test-postgres.
//! Las dos conexiones se intercalan explícitamente; no hay sleeps ni carreras de tiempo.
const std = @import("std");
const postgres = @import("zigma_postgres_crud");
const libpq = @import("zigma_postgres_libpq");
const allocator = std.testing.allocator;

fn environment(comptime name: [:0]const u8) ![]const u8 {
    return std.mem.span(std.c.getenv(name) orelse return error.MissingIntegrationEnvironment);
}

fn expectScalar(connection: *libpq.Connection, sql: []const u8, expected: []const u8) !void {
    var result = try connection.queryParams(allocator, sql, &.{});
    defer result.deinit();
    try std.testing.expect(result.rows.len == 1 and result.rows[0].len == 1);
    try std.testing.expectEqualStrings(expected, result.rows[0][0] orelse return error.UnexpectedNull);
}

fn readValue(connection: *libpq.Connection) !i64 {
    var result = try connection.queryParams(allocator, "SELECT value FROM retry_balance WHERE id=1", &.{});
    defer result.deinit();
    try std.testing.expect(result.rows.len == 1);
    return std.fmt.parseInt(i64, result.rows[0][0] orelse return error.UnexpectedNull, 10);
}

const Fixture = struct {
    first: libpq.Connection,
    second: libpq.Connection,
    cleanup: []const u8,

    fn init() !@This() {
        const url = try environment("ZIGMA_POSTGRES_URL");
        const base = try environment("ZIGMA_POSTGRES_SCHEMA");
        if (base.len == 0) return error.InvalidIntegrationSchema;
        for (base) |char| {
            if (!std.ascii.isAlphanumeric(char) and char != '_') return error.InvalidIntegrationSchema;
        }
        var first = libpq.Connection.init(allocator);
        errdefer first.deinit();
        try first.connect(url);
        var second = libpq.Connection.init(allocator);
        errdefer second.deinit();
        try second.connect(url);
        const cleanup = try std.fmt.allocPrint(allocator, "DROP SCHEMA \"{s}_transactions\" CASCADE", .{base});
        errdefer allocator.free(cleanup);
        const setup = try std.fmt.allocPrint(allocator,
            \\CREATE SCHEMA "{s}_transactions";
            \\SET search_path TO "{s}_transactions";
            \\SET statement_timeout = '5s';
            \\SET lock_timeout = '2s';
            \\CREATE TABLE retry_balance (id BIGINT PRIMARY KEY, value BIGINT NOT NULL);
            \\INSERT INTO retry_balance VALUES (1, 7);
            \\CREATE TABLE retry_attempts (marker BOOLEAN NOT NULL DEFAULT TRUE);
        , .{ base, base });
        defer allocator.free(setup);
        try first.exec(setup);
        errdefer first.exec(cleanup) catch {};
        const select_schema = try std.fmt.allocPrint(allocator, "SET search_path TO \"{s}_transactions\"; SET statement_timeout = '5s'; SET lock_timeout = '2s'", .{base});
        defer allocator.free(select_schema);
        try second.exec(select_schema);
        return .{ .first = first, .second = second, .cleanup = cleanup };
    }

    fn deinit(self: *@This()) void {
        self.first.rollback() catch {};
        self.second.deinit();
        self.first.exec(self.cleanup) catch {};
        self.first.deinit();
        allocator.free(self.cleanup);
    }
};

test "beginWithIsolation exige una conexión abierta para todos los niveles" {
    var connection = libpq.Connection.init(allocator);
    defer connection.deinit();
    inline for (.{ .read_uncommitted, .read_committed, .repeatable_read, .serializable }) |level| {
        try std.testing.expectError(error.NotConnected, connection.beginWithIsolation(level));
    }
}

test "PostgreSQL aplica cada aislamiento sin cambiar el predeterminado de la sesión" {
    var connection = libpq.Connection.init(allocator);
    defer connection.deinit();
    try connection.connect(try environment("ZIGMA_POSTGRES_URL"));
    try connection.exec("SET SESSION CHARACTERISTICS AS TRANSACTION ISOLATION LEVEL REPEATABLE READ");
    inline for (.{
        .{ .level = .read_uncommitted, .name = "read uncommitted" },
        .{ .level = .read_committed, .name = "read committed" },
        .{ .level = .repeatable_read, .name = "repeatable read" },
        .{ .level = .serializable, .name = "serializable" },
    }) |case| {
        inline for (.{ false, true }) |abort| {
            try connection.beginWithIsolation(case.level);
            try expectScalar(&connection, "SHOW transaction_isolation", case.name);
            try expectScalar(&connection, "SHOW default_transaction_isolation", "repeatable read");
            if (abort) try connection.rollback() else try connection.commit();
            try connection.begin();
            try expectScalar(&connection, "SHOW transaction_isolation", "repeatable read");
            try connection.commit();
        }
    }
}

test "beginWithIsolation rechaza transacciones ajenas tanto activas como abortadas" {
    var connection = libpq.Connection.init(allocator);
    defer connection.deinit();
    try connection.connect(try environment("ZIGMA_POSTGRES_URL"));
    try connection.exec("CREATE TEMP TABLE isolation_probe (id BIGINT PRIMARY KEY)");
    try connection.beginWithIsolation(.read_committed);
    try connection.exec("INSERT INTO isolation_probe VALUES (1)");
    try std.testing.expectError(error.TransactionAlreadyActive, connection.beginWithIsolation(.serializable));
    try expectScalar(&connection, "SHOW transaction_isolation", "read committed");
    try connection.commit();
    try expectScalar(&connection, "SELECT count(*) FROM isolation_probe", "1");

    try connection.beginWithIsolation(.serializable);
    try std.testing.expectError(error.PostgresError, connection.exec("INSERT INTO isolation_probe VALUES (1)"));
    try std.testing.expectError(error.TransactionAlreadyActive, connection.beginWithIsolation(.read_committed));
    try connection.rollback();
    try connection.beginWithIsolation(.serializable);
    // Un comienzo exitoso elimina el diagnóstico de la operación anterior.
    try std.testing.expect(connection.lastSqlState() == null and connection.lastError() == null);
    try connection.commit();
}

const ConcurrentChange = struct {
    other: *libpq.Connection,
    always_conflict: bool = false,
    calls: usize = 0,
    conflicts: usize = 0,
    reads: [4]i64 = undefined,

    fn apply(connection: *libpq.Connection, self: *@This()) !i64 {
        try expectScalar(connection, "SHOW transaction_isolation", "serializable");
        const previous = try readValue(connection);
        self.reads[self.calls] = previous;
        self.calls += 1;
        // Esta escritura anterior al conflicto debe desaparecer con el rollback.
        try connection.exec("INSERT INTO retry_attempts DEFAULT VALUES");
        if (self.calls == 1 or self.always_conflict) {
            try self.other.beginWithIsolation(.serializable);
            errdefer self.other.rollback() catch {};
            try self.other.exec("UPDATE retry_balance SET value=value+10 WHERE id=1");
            try self.other.commit();
        }
        const next = try std.fmt.allocPrint(allocator, "{d}", .{previous + 5});
        defer allocator.free(next);
        var updated = connection.queryParams(allocator, "UPDATE retry_balance SET value=$1 WHERE id=1 RETURNING value", &.{next}) catch |err| {
            try std.testing.expect(err == error.PostgresError);
            try std.testing.expectEqualStrings("40001", connection.lastSqlState() orelse return error.MissingSqlState);
            self.conflicts += 1;
            return err;
        };
        defer updated.deinit();
        return std.fmt.parseInt(i64, updated.rows[0][0].?, 10);
    }
};

test "un conflicto real entre conexiones reintenta con una lectura nueva y confirma una sola modificación" {
    var fixture = try Fixture.init();
    defer fixture.deinit();
    var scenario = ConcurrentChange{ .other = &fixture.second };
    const value = try postgres.withTransactionOptions(&fixture.first, &scenario, .{ .isolation = .serializable, .max_attempts = 3 }, ConcurrentChange.apply);
    try std.testing.expect(scenario.calls == 2 and scenario.conflicts == 1);
    try std.testing.expect(scenario.reads[0] == 7 and scenario.reads[1] == 17 and value == 22);
    try expectScalar(&fixture.first, "SELECT value FROM retry_balance WHERE id=1", "22");
    try expectScalar(&fixture.first, "SELECT count(*) FROM retry_attempts", "1");
    // La conexión sigue utilizable y el aislamiento no quedó fijado para el futuro.
    try fixture.first.begin();
    try expectScalar(&fixture.first, "SHOW transaction_isolation", "read committed");
    try fixture.first.commit();
}

test "los conflictos reales persistentes agotan el límite sin dejar escrituras de los intentos fallidos" {
    var fixture = try Fixture.init();
    defer fixture.deinit();
    var scenario = ConcurrentChange{ .other = &fixture.second, .always_conflict = true };
    try std.testing.expectError(error.PostgresError, postgres.withTransactionOptions(&fixture.first, &scenario, .{ .isolation = .serializable, .max_attempts = 3 }, ConcurrentChange.apply));
    try std.testing.expect(scenario.calls == 3 and scenario.conflicts == 3);
    try std.testing.expect(scenario.reads[0] == 7 and scenario.reads[1] == 17 and scenario.reads[2] == 27);
    try std.testing.expectEqualStrings("40001", fixture.first.lastSqlState() orelse return error.MissingSqlState);
    try expectScalar(&fixture.first, "SELECT value FROM retry_balance WHERE id=1", "37");
    try expectScalar(&fixture.first, "SELECT count(*) FROM retry_attempts", "0");
}

test "una violación real de unicidad se devuelve sin reintentar y revierte las escrituras anteriores" {
    const Duplicate = struct {
        fn apply(connection: *libpq.Connection, count: *usize) !void {
            count.* += 1;
            try connection.exec("INSERT INTO retry_attempts DEFAULT VALUES");
            try connection.exec("INSERT INTO retry_balance VALUES (1, 99)");
        }
    };
    var fixture = try Fixture.init();
    defer fixture.deinit();
    var calls: usize = 0;
    try std.testing.expectError(error.PostgresError, postgres.withTransactionOptions(&fixture.first, &calls, .{ .isolation = .serializable, .max_attempts = 3 }, Duplicate.apply));
    try std.testing.expect(calls == 1);
    try std.testing.expectEqualStrings("23505", fixture.first.lastSqlState() orelse return error.MissingSqlState);
    try expectScalar(&fixture.first, "SELECT count(*) FROM retry_attempts", "0");
    try expectScalar(&fixture.first, "SELECT value FROM retry_balance WHERE id=1", "7");
}
