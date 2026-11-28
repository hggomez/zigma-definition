//! Driver guionado detrás del repositorio real del framework. Cada resultado
//! posee memoria independiente; la sesión debe conservar lo que decodifica.
const std = @import("std");
const rest = @import("zigma_rest");
const postgres = @import("zigma_postgres_crud");
const Model = @import("supermercado").Model;

pub const cart_columns: []const []const u8 = &.{ "id", "fecha_inicio", "estado", "id_cliente" };
pub const cart_row: []const ?[]const u8 = &.{ "7", "2026-01-01 01:00:00.123+01", "abierto", null };
pub const line_columns: []const []const u8 = &.{ "id_carrito", "id_producto", "cantidad", "id_precio", "id_descuento" };
pub const price_columns: []const []const u8 = &.{ "id", "id_producto", "vigencia_desde", "precio" };
pub const instant = "2026-01-01T00:00:00.123Z";

pub const Step = struct {
    kind: enum { query, execute } = .query,
    // Fragmentos semánticos: no fijamos whitespace, proyecciones ni quoting.
    sql_contains: []const []const u8,
    parameters: ?[]const ?[]const u8 = null,
    columns: []const []const u8 = &.{},
    rows: []const []const ?[]const u8 = &.{},
    write: bool = false,
    failure: ?anyerror = null,
    sql_state: ?[]const u8 = null,
};

pub const lock_cart: Step = .{
    .sql_contains = &.{ "select", "from carritos", "where", "id", "for update" },
    .parameters = &.{"7"},
    .columns = cart_columns,
    .rows = &.{cart_row},
};
pub const empty_lines: Step = .{
    .sql_contains = &.{ "select", "from productos_carritos", "where", "id_carrito" },
    .parameters = &.{"7"},
    .columns = line_columns,
};
pub const lock_calendar: Step = .{
    .kind = .execute,
    .sql_contains = &.{ "pg_advisory_xact_lock", "1937076325" },
    .parameters = &.{},
};
pub const calendar_time: Step = .{
    .sql_contains = &.{ "clock_timestamp", "max(fecha_inicio)", "from carritos" },
    .parameters = &.{"0"},
    .columns = &.{"now"},
    .rows = &.{&.{instant}},
};

pub const Connection = struct {
    steps: []const Step,
    position: usize = 0,
    active: bool = false,
    begins: usize = 0,
    commits: usize = 0,
    rollbacks: usize = 0,
    writes: usize = 0,
    attempted_writes: usize = 0,
    issued: usize = 0,
    released: usize = 0,
    state: ?[]const u8 = null,
    isolation: ?postgres.IsolationLevel = null,
    begin_failure: ?anyerror = null,
    commit_failures: usize = 0,

    pub const Result = struct {
        arena: std.heap.ArenaAllocator,
        columns: []const []const u8,
        rows: []const []const ?[]const u8,
        released: *usize,

        pub fn deinit(self: *@This()) void {
            self.released.* += 1;
            self.arena.deinit();
            self.* = undefined;
        }
    };

    fn take(self: *@This(), kind: @FieldType(Step, "kind"), sql: []const u8, parameters: []const ?[]const u8) !Step {
        try std.testing.expect(self.active);
        try std.testing.expect(self.position < self.steps.len);
        const step = self.steps[self.position];
        self.position += 1;
        try std.testing.expect(step.kind == kind);
        var normalized: std.ArrayList(u8) = .empty;
        defer normalized.deinit(std.testing.allocator);
        for (sql) |byte| if (byte != '"') {
            try normalized.append(std.testing.allocator, std.ascii.toLower(byte));
        };
        for (step.sql_contains) |fragment|
            try std.testing.expect(std.mem.indexOf(u8, normalized.items, fragment) != null);
        if (step.parameters) |expected| {
            try std.testing.expect(expected.len == parameters.len);
            for (expected, parameters) |left, right| {
                if (left) |text| {
                    try std.testing.expect(right != null);
                    try std.testing.expectEqualStrings(text, right.?);
                } else try std.testing.expect(right == null);
            }
        }
        self.state = step.sql_state;
        if (step.failure) |err| return err;
        if (step.write) {
            self.attempted_writes += 1;
            self.writes += 1;
        }
        return step;
    }

    pub fn queryParams(self: *@This(), _: std.mem.Allocator, sql: []const u8, parameters: []const ?[]const u8) !Result {
        const step = try self.take(.query, sql, parameters);
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        errdefer arena.deinit();
        const allocator = arena.allocator();
        const columns = try allocator.alloc([]const u8, step.columns.len);
        for (step.columns, columns) |name, *copy| copy.* = try allocator.dupe(u8, name);
        const rows = try allocator.alloc([]const ?[]const u8, step.rows.len);
        for (step.rows, rows) |cells, *row| {
            const owned = try allocator.alloc(?[]const u8, cells.len);
            for (cells, owned) |cell, *copy| copy.* = if (cell) |text| try allocator.dupe(u8, text) else null;
            row.* = owned;
        }
        self.issued += 1;
        return .{ .arena = arena, .columns = columns, .rows = rows, .released = &self.released };
    }

    pub fn execParams(self: *@This(), _: std.mem.Allocator, sql: []const u8, parameters: []const ?[]const u8) !void {
        _ = try self.take(.execute, sql, parameters);
    }

    pub fn begin(self: *@This()) !void {
        try std.testing.expect(!self.active);
        if (self.begin_failure) |err| return err;
        self.state = null;
        self.active = true;
        self.begins += 1;
    }
    pub fn beginWithIsolation(self: *@This(), isolation: postgres.IsolationLevel) !void {
        self.isolation = isolation;
        try self.begin();
    }
    pub fn commit(self: *@This()) !void {
        try std.testing.expect(self.active);
        self.commits += 1;
        if (self.commits <= self.commit_failures) {
            self.state = "40001";
            return error.PostgresError;
        }
        self.active = false;
    }
    pub fn rollback(self: *@This()) !void {
        try std.testing.expect(self.active);
        self.active = false;
        self.writes = 0;
        self.rollbacks += 1;
        self.state = null;
    }
    pub fn lastSqlState(self: *@This()) ?[]const u8 {
        return self.state;
    }

    pub fn expectFinished(self: *const @This(), committed: bool) !void {
        try std.testing.expect(self.position == self.steps.len);
        try std.testing.expect(self.begins == 1);
        try std.testing.expect(self.commits == @intFromBool(committed));
        try std.testing.expect(self.rollbacks == @intFromBool(!committed));
        try std.testing.expect(!self.active);
        try std.testing.expect(self.issued == self.released);
    }
};

/// El adaptador de aplicación recibe el contrato del repositorio, no su driver.
/// No hay campo connection ni método lastSqlState en esta fachada.
pub const Repository = struct {
    driver: *Connection,
    const Raw = postgres.Repository(Model);
    const Bound = Raw.Bound(*Connection);

    pub fn typed(self: *@This(), allocator: std.mem.Allocator, comptime codecs: anytype) @TypeOf(@as(*Bound, undefined).typed(allocator, codecs)) {
        var repository = Raw.init(self.driver);
        return repository.typed(allocator, codecs);
    }
    pub fn select(self: *@This(), allocator: std.mem.Allocator, entity: []const u8, filters: []const rest.FieldValue) rest.RepositoryError!Connection.Result {
        var repository = Raw.init(self.driver);
        return repository.select(allocator, entity, filters);
    }
    pub fn insert(self: *@This(), allocator: std.mem.Allocator, entity: []const u8, values: []const rest.FieldValue) rest.RepositoryError!Connection.Result {
        var repository = Raw.init(self.driver);
        return repository.insert(allocator, entity, values);
    }
    pub fn update(self: *@This(), allocator: std.mem.Allocator, entity: []const u8, values: []const rest.FieldValue, filters: []const rest.FieldValue) rest.RepositoryError!Connection.Result {
        var repository = Raw.init(self.driver);
        return repository.update(allocator, entity, values, filters);
    }
    pub fn delete(self: *@This(), allocator: std.mem.Allocator, entity: []const u8, filters: []const rest.FieldValue) rest.RepositoryError!Connection.Result {
        var repository = Raw.init(self.driver);
        return repository.delete(allocator, entity, filters);
    }
};
