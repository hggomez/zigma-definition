//! Modelo y driver compartidos por los tests runtime y rechazos de la sesión tipada.
//! queryParams entrega memoria propia; execParams descarta cualquier resultado.
const std = @import("std");
const zigma = @import("zigma");
pub const postgres = @import("zigma_postgres_crud");

pub const type_defs = zigma.defineTypes(zigma.merge(.{
    zigma.common_type_defs,
    .{ .tagged_text = zigma.common_type_defs.text },
}));
const definition = zigma.entityDefinition(type_defs, .{
    .fields = .{
        .tenant_id = .{ .type = "integer" },
        .item_id = .{ .type = "integer" },
        .quantity = .{ .type = "integer", .nullable = false },
        .enabled = .{ .type = "boolean", .nullable = false },
        .label = .{ .type = "tagged_text", .nullable = false },
        .note = .{ .type = "text", .nullable = true },
    },
    .pk = .{ "tenant_id", "item_id" },
});
pub const Entry = zigma.Entity(type_defs, definition);
pub const Model = zigma.Framework(type_defs, zigma.defineEntities(.{
    .entries = .{ .Type = Entry, .definition = definition },
}));

fn encodeTaggedText(allocator: std.mem.Allocator, value: []const u8) postgres.CodecError![]const u8 {
    if (value.len == 0) return error.InvalidValue;
    return std.fmt.allocPrint(allocator, "db:{s}", .{value});
}

fn decodeTaggedText(_: std.mem.Allocator, value: []const u8) postgres.CodecError![]const u8 {
    if (!std.mem.startsWith(u8, value, "db:") or value.len == 3) return error.InvalidValue;
    // Presta el texto que la sesión debe conservar después de liberar el driver.
    return value[3..];
}

pub const codecs = postgres.defineCodecs(type_defs, zigma.merge(.{
    postgres.common_codecs,
    .{ .tagged_text = postgres.Codec([]const u8){ .encode = encodeTaggedText, .decode = decodeTaggedText } },
}));
pub const columns: []const []const u8 = &.{ "tenant_id", "item_id", "quantity", "enabled", "label", "note" };
pub const row: []const ?[]const u8 = &.{ "7", "12", "3", "t", "db:Alpha", null };

pub const Step = struct {
    kind: enum { query, exec } = .query,
    sql: []const u8,
    parameters: []const ?[]const u8 = &.{},
    columns: []const []const u8 = columns,
    rows: []const []const ?[]const u8 = &.{},
    failure: ?anyerror = null,
    sql_state: ?[]const u8 = null,
    write: bool = false,
};

pub const Connection = struct {
    steps: []const Step,
    position: usize = 0,
    queries: usize = 0,
    executions: usize = 0,
    issued_results: usize = 0,
    released_results: usize = 0,
    require_transaction: bool = false,
    active: bool = false,
    begins: usize = 0,
    commits: usize = 0,
    rollbacks: usize = 0,
    writes: usize = 0,
    saved_writes: usize = 0,
    attempted_writes: usize = 0,
    state: ?[]const u8 = null,
    isolation: ?postgres.IsolationLevel = null,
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
        try std.testing.expect(self.position < self.steps.len);
        const step = self.steps[self.position];
        self.position += 1;
        try std.testing.expect(step.kind == kind);
        try std.testing.expectEqualStrings(step.sql, sql);
        try std.testing.expect(step.parameters.len == parameters.len);
        for (step.parameters, parameters) |expected, actual| {
            if (expected) |text| {
                try std.testing.expect(actual != null);
                try std.testing.expectEqualStrings(text, actual.?);
            } else try std.testing.expect(actual == null);
        }
        if (self.require_transaction) try std.testing.expect(self.active);
        self.state = step.sql_state;
        if (step.failure) |failure| return failure;
        if (step.write) {
            self.writes += 1;
            self.attempted_writes += 1;
        }
        return step;
    }

    pub fn queryParams(self: *@This(), _: std.mem.Allocator, sql: []const u8, parameters: []const ?[]const u8) !Result {
        self.queries += 1;
        const step = try self.take(.query, sql, parameters);
        const backing = if (@import("builtin").is_test) std.testing.allocator else std.heap.page_allocator;
        var arena = std.heap.ArenaAllocator.init(backing);
        errdefer arena.deinit();
        const allocator = arena.allocator();
        const owned_columns = try allocator.alloc([]const u8, step.columns.len);
        for (step.columns, owned_columns) |column, *owned| owned.* = try allocator.dupe(u8, column);
        const owned_rows = try allocator.alloc([]const ?[]const u8, step.rows.len);
        for (step.rows, owned_rows) |cells, *owned| {
            const copy = try allocator.alloc(?[]const u8, cells.len);
            for (cells, copy) |cell, *value| value.* = if (cell) |text| try allocator.dupe(u8, text) else null;
            owned.* = copy;
        }
        self.issued_results += 1;
        return .{ .arena = arena, .columns = owned_columns, .rows = owned_rows, .released = &self.released_results };
    }

    pub fn execParams(self: *@This(), _: std.mem.Allocator, sql: []const u8, parameters: []const ?[]const u8) !void {
        self.executions += 1;
        _ = try self.take(.exec, sql, parameters);
    }

    pub fn begin(self: *@This()) !void {
        if (self.active) return error.TransactionAlreadyActive;
        self.saved_writes = self.writes;
        self.active = true;
        self.begins += 1;
    }

    pub fn beginWithIsolation(self: *@This(), isolation: postgres.IsolationLevel) !void {
        try self.begin();
        self.isolation = isolation;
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
        self.rollbacks += 1;
        self.writes = self.saved_writes;
        self.active = false;
        self.state = null;
    }

    pub fn lastSqlState(self: *const @This()) ?[]const u8 {
        return self.state;
    }

    pub fn expectFinished(self: *const @This()) !void {
        try std.testing.expect(self.position == self.steps.len);
        try std.testing.expect(self.issued_results == self.released_results);
    }
};

/// Un rechazo nativo debe ocurrir en el caso inválido, no porque falte el método.
/// Esta comprobación ubica el error de API ausente en el fixture compartido.
pub fn withMethod(comptime name: []const u8) type {
    const Repository = postgres.Repository(Model).Bound(*Connection);
    const Database = @TypeOf(@as(*Repository, undefined).typed(std.heap.page_allocator, codecs));
    if (!@hasDecl(Database, name)) @compileError("typed API not implemented: " ++ name);
    return Database;
}
