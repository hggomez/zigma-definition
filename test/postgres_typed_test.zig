//! Contrato inicial del repositorio tipado, sin libpq ni servicios externos.
//! La conexión verifica SQL y parámetros; devuelve resultados con memoria propia.
const std = @import("std");
const zigma = @import("zigma");
const postgres = @import("zigma_postgres_crud");

const type_defs = zigma.defineTypes(zigma.merge(.{
    zigma.common_type_defs,
    .{ .tagged_text = zigma.common_type_defs.text },
}));
const entry_def = zigma.entityDefinition(type_defs, .{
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
const Entry = zigma.Entity(type_defs, entry_def);
const Model = zigma.Framework(type_defs, zigma.defineEntities(.{
    .entries = .{ .Type = Entry, .definition = entry_def },
}));

// Mismo tipo Zig que text, pero otra representación persistida: obliga a elegir
// el codec por dominio, tanto al escribir parámetros como al leer celdas.
const CodecError = error{ InvalidValue, OutOfMemory };

fn encodeTaggedText(allocator: std.mem.Allocator, value: []const u8) CodecError![]const u8 {
    return std.fmt.allocPrint(allocator, "db:{s}", .{value});
}

fn decodeTaggedText(allocator: std.mem.Allocator, value: []const u8) CodecError![]const u8 {
    if (!std.mem.startsWith(u8, value, "db:")) return error.InvalidValue;
    return allocator.dupe(u8, value[3..]);
}

const codecs = postgres.defineCodecs(type_defs, zigma.merge(.{
    postgres.common_codecs,
    .{ .tagged_text = postgres.Codec([]const u8){
        .encode = encodeTaggedText,
        .decode = decodeTaggedText,
    } },
}));

const columns = &.{ "tenant_id", "item_id", "quantity", "enabled", "label", "note" };

const Connection = struct {
    expected_sql: []const u8,
    expected_parameters: []const ?[]const u8,
    result_columns: []const []const u8 = columns,
    result_rows: []const []const ?[]const u8,
    queries: usize = 0,
    released_results: usize = 0,
    require_transaction: bool = false,
    active: bool = false,
    begins: usize = 0,
    commits: usize = 0,
    rollbacks: usize = 0,
    quantity: i64 = 3,
    saved_quantity: i64 = 0,
    write_quantity: ?i64 = null,
    writes: usize = 0,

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

    pub fn queryParams(
        self: *@This(),
        _: std.mem.Allocator,
        sql: []const u8,
        parameters: []const ?[]const u8,
    ) !Result {
        self.queries += 1;
        try std.testing.expectEqualStrings(self.expected_sql, sql);
        try std.testing.expect(parameters.len == self.expected_parameters.len);
        for (self.expected_parameters, parameters) |expected, actual| {
            if (expected) |text| {
                try std.testing.expect(actual != null);
                try std.testing.expectEqualStrings(text, actual.?);
            } else try std.testing.expect(actual == null);
        }
        if (self.require_transaction) try std.testing.expect(self.active);

        // Una arena independiente hace observable la falta de deinit del resultado,
        // aunque la sesión libere su propia memoria al terminar el test.
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        errdefer arena.deinit();
        const allocator = arena.allocator();
        const owned_columns = try allocator.alloc([]const u8, self.result_columns.len);
        for (self.result_columns, owned_columns) |column, *owned| {
            owned.* = try allocator.dupe(u8, column);
        }
        const owned_rows = try allocator.alloc([]const ?[]const u8, self.result_rows.len);
        for (self.result_rows, owned_rows) |row, *owned| {
            const cells = try allocator.alloc(?[]const u8, row.len);
            for (row, cells) |cell, *copy| {
                copy.* = if (cell) |text| try allocator.dupe(u8, text) else null;
            }
            owned.* = cells;
        }
        if (self.write_quantity) |quantity| {
            self.quantity = quantity;
            self.writes += 1;
        }
        return .{ .arena = arena, .columns = owned_columns, .rows = owned_rows, .released = &self.released_results };
    }

    pub fn begin(self: *@This()) !void {
        if (self.active) return error.TransactionAlreadyActive;
        self.saved_quantity = self.quantity;
        self.active = true;
        self.begins += 1;
    }

    pub fn commit(self: *@This()) !void {
        try std.testing.expect(self.active);
        self.commits += 1;
        self.active = false;
    }

    pub fn rollback(self: *@This()) !void {
        try std.testing.expect(self.active);
        self.rollbacks += 1;
        self.quantity = self.saved_quantity;
        self.active = false;
    }

    pub fn lastSqlState(_: *const @This()) ?[]const u8 {
        return null;
    }
};

test "lectura tipada: codec propio, nulabilidad y columnas por nombre" {
    var connection = Connection{
        .expected_sql = "SELECT * FROM \"entries\" WHERE \"tenant_id\" = $1",
        .expected_parameters = &.{"7"},
        // El driver puede devolver columnas en un orden diferente al del modelo.
        .result_columns = &.{ "label", "note", "item_id", "tenant_id", "quantity", "enabled" },
        .result_rows = &.{
            &.{ "db:Alpha", null, "11", "7", "3", "t" },
            &.{ "db:Beta", "null", "12", "7", "4", "f" },
        },
    };
    var repository = postgres.Repository(Model).init(&connection);
    var db = repository.typed(std.testing.allocator, codecs);
    defer db.deinit();

    const rows = try db.select("entries", .{ .tenant_id = 7 });
    try std.testing.expect(@TypeOf(rows) == []Entry);
    try std.testing.expect(connection.queries == 1 and connection.released_results == 1);
    try std.testing.expect(rows.len == 2);
    try std.testing.expect(rows[0].tenant_id == 7 and rows[0].item_id == 11);
    try std.testing.expect(rows[0].quantity == 3 and rows[0].enabled);
    try std.testing.expectEqualStrings("Alpha", rows[0].label);
    try std.testing.expect(rows[0].note == null);
    try std.testing.expect(rows[1].tenant_id == 7 and rows[1].item_id == 12);
    try std.testing.expect(rows[1].quantity == 4 and !rows[1].enabled);
    try std.testing.expectEqualStrings("Beta", rows[1].label);
    // Los strings siguen siendo válidos después de liberar el resultado del driver.
    try std.testing.expect(rows[1].note != null);
    try std.testing.expectEqualStrings("null", rows[1].note.?);
}

test "actualización tipada: PK compuesta, campo omitido y null explícito" {
    var connection = Connection{
        .expected_sql = "UPDATE \"entries\" SET \"quantity\" = $1, \"label\" = $2, \"note\" = $3 WHERE \"tenant_id\" = $4 AND \"item_id\" = $5 RETURNING *",
        .expected_parameters = &.{ "9", "db:Updated ' $1", null, "7", "12" },
        .result_rows = &.{&.{ "7", "12", "9", "t", "db:Updated ' $1", null }},
    };
    var repository = postgres.Repository(Model).init(&connection);
    var db = repository.typed(std.testing.allocator, codecs);
    defer db.deinit();

    const updated = try db.update(
        "entries",
        .{ .item_id = 12, .tenant_id = 7 },
        .{
            .note = .{ .set = null },
            .label = .{ .set = "Updated ' $1" },
            .quantity = .{ .set = 9 },
            // enabled queda omitido: no debe aparecer en SET.
        },
    );
    try std.testing.expect(@TypeOf(updated) == ?Entry);
    try std.testing.expect(updated != null);
    try std.testing.expect(connection.queries == 1 and connection.released_results == 1);
    const row = updated.?;
    try std.testing.expect(row.tenant_id == 7 and row.item_id == 12);
    try std.testing.expect(row.quantity == 9 and row.enabled and row.note == null);
    try std.testing.expectEqualStrings("Updated ' $1", row.label);
}

fn updateQuantity(tx: anytype, quantity: i64) !Entry {
    return (try tx.update(
        "entries",
        .{ .tenant_id = 7, .item_id = 12 },
        .{ .quantity = .{ .set = quantity } },
    )) orelse error.EntryNotFound;
}

test "transacción tipada: rollback si falla decodificar después de escribir" {
    var connection = Connection{
        .expected_sql = "UPDATE \"entries\" SET \"quantity\" = $1 WHERE \"tenant_id\" = $2 AND \"item_id\" = $3 RETURNING *",
        .expected_parameters = &.{ "9", "7", "12" },
        // SQL tiene éxito; el codec detecta un valor almacenado inválido en RETURNING.
        .result_rows = &.{&.{ "7", "12", "9", "t", "missing-prefix", null }},
        .require_transaction = true,
        .write_quantity = 9,
    };
    var repository = postgres.Repository(Model).init(&connection);
    var db = repository.typed(std.testing.allocator, codecs);
    defer db.deinit();

    try std.testing.expectError(error.InvalidStoredRow, db.transaction(@as(i64, 9), updateQuantity));
    try std.testing.expect(connection.queries == 1 and connection.writes == 1);
    try std.testing.expect(connection.begins == 1 and connection.commits == 0 and connection.rollbacks == 1);
    try std.testing.expect(!connection.active and connection.quantity == 3);
    try std.testing.expect(connection.released_results == 1);
}
