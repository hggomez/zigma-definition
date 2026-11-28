//! Operaciones necesarias para las lecturas, renglones y cierre de caja.
const std = @import("std");
const f = @import("compile_errors/fixtures/typed_postgres.zig");
const postgres = f.postgres;

const get_sql = "SELECT * FROM \"entries\" WHERE \"tenant_id\" = $1 AND \"item_id\" = $2";
const insert_sql = "INSERT INTO \"entries\" (\"tenant_id\", \"item_id\", \"quantity\", \"enabled\", \"label\", \"note\") VALUES ($1, $2, $3, $4, $5, $6) RETURNING *";
const delete_sql = "DELETE FROM \"entries\" WHERE \"tenant_id\" = $1 AND \"item_id\" = $2 RETURNING *";
const entry: f.Entry = .{ .tenant_id = 7, .item_id = 12, .quantity = 3, .enabled = true, .label = "Alpha", .note = null };

test "get selecciona la PK completa y devuelve la entidad concreta" {
    var connection = f.Connection{ .steps = &.{.{ .sql = get_sql, .parameters = &.{ "7", "12" }, .rows = &.{f.row} }} };
    var repository = postgres.Repository(f.Model).init(&connection);
    var db = repository.typed(std.testing.allocator, f.codecs);
    defer db.deinit();
    const found = try db.get("entries", .{ .item_id = 12, .tenant_id = 7 });
    try std.testing.expect(@TypeOf(found) == ?f.Entry);
    try std.testing.expect(found != null);
    try connection.expectFinished();
    try std.testing.expect(found.?.tenant_id == 7 and found.?.item_id == 12 and found.?.quantity == 3);
    try std.testing.expect(found.?.enabled and found.?.note == null);
    try std.testing.expectEqualStrings("Alpha", found.?.label);
}

test "get devuelve null cuando la clave no existe" {
    var connection = f.Connection{ .steps = &.{.{ .sql = get_sql, .parameters = &.{ "7", "12" } }} };
    var repository = postgres.Repository(f.Model).init(&connection);
    var db = repository.typed(std.testing.allocator, f.codecs);
    defer db.deinit();
    try std.testing.expect((try db.get("entries", .{ .tenant_id = 7, .item_id = 12 })) == null);
    try connection.expectFinished();
}

test "get rechaza más de una fila para una PK" {
    var connection = f.Connection{ .steps = &.{.{ .sql = get_sql, .parameters = &.{ "7", "12" }, .rows = &.{ f.row, f.row } }} };
    var repository = postgres.Repository(f.Model).init(&connection);
    var db = repository.typed(std.testing.allocator, f.codecs);
    defer db.deinit();
    try std.testing.expectError(error.UnexpectedRowCount, db.get("entries", .{ .tenant_id = 7, .item_id = 12 }));
    try connection.expectFinished();
}

test "insert codifica la fila completa y devuelve el valor de RETURNING" {
    var connection = f.Connection{ .steps = &.{.{
        .sql = insert_sql,
        .parameters = &.{ "7", "12", "3", "true", "db:Alpha", null },
        .rows = &.{&.{ "7", "12", "3", "t", "db:Normalized", "from database" }},
    }} };
    var repository = postgres.Repository(f.Model).init(&connection);
    var db = repository.typed(std.testing.allocator, f.codecs);
    defer db.deinit();
    const created = try db.insert("entries", entry);
    try std.testing.expect(@TypeOf(created) == f.Entry);
    try connection.expectFinished();
    try std.testing.expect(created.tenant_id == 7 and created.item_id == 12 and created.quantity == 3 and created.enabled);
    try std.testing.expectEqualStrings("Normalized", created.label);
    try std.testing.expect(created.note != null);
    try std.testing.expectEqualStrings("from database", created.note.?);
}

test "insert exige exactamente una fila devuelta" {
    for ([_][]const []const ?[]const u8{ &.{}, &.{ f.row, f.row } }) |rows| {
        var connection = f.Connection{ .steps = &.{.{ .sql = insert_sql, .parameters = &.{ "7", "12", "3", "true", "db:Alpha", null }, .rows = rows }} };
        var repository = postgres.Repository(f.Model).init(&connection);
        var db = repository.typed(std.testing.allocator, f.codecs);
        defer db.deinit();
        try std.testing.expectError(error.UnexpectedRowCount, db.insert("entries", entry));
        try connection.expectFinished();
    }
}

test "delete usa la PK compuesta y devuelve la fila eliminada o null" {
    for ([_]bool{ true, false }) |exists| {
        var connection = f.Connection{ .steps = &.{.{ .sql = delete_sql, .parameters = &.{ "7", "12" }, .rows = if (exists) &.{f.row} else &.{} }} };
        var repository = postgres.Repository(f.Model).init(&connection);
        var db = repository.typed(std.testing.allocator, f.codecs);
        defer db.deinit();
        const removed = try db.delete("entries", .{ .item_id = 12, .tenant_id = 7 });
        try std.testing.expect(@TypeOf(removed) == ?f.Entry);
        try connection.expectFinished();
        try std.testing.expect((removed != null) == exists);
        if (removed) |row| {
            try std.testing.expect(row.tenant_id == 7 and row.item_id == 12);
            try std.testing.expectEqualStrings("Alpha", row.label);
        }
    }
}

test "delete rechaza más de una fila eliminada para una PK" {
    var connection = f.Connection{ .steps = &.{.{ .sql = delete_sql, .parameters = &.{ "7", "12" }, .rows = &.{ f.row, f.row } }} };
    var repository = postgres.Repository(f.Model).init(&connection);
    var db = repository.typed(std.testing.allocator, f.codecs);
    defer db.deinit();
    try std.testing.expectError(error.UnexpectedRowCount, db.delete("entries", .{ .tenant_id = 7, .item_id = 12 }));
    try connection.expectFinished();
}

fn lockedUpdate(tx: anytype, quantity: i64) !f.Entry {
    const Tx = @typeInfo(@TypeOf(tx)).pointer.child;
    // El callback toma prestada la sesión: no posee su memoria ni otra transacción.
    try std.testing.expect(!@hasDecl(Tx, "deinit") and !@hasDecl(Tx, "transaction"));
    const row = (try tx.getForUpdate("entries", .{ .item_id = 12, .tenant_id = 7 })) orelse return error.EntryNotFound;
    return (try tx.update("entries", .{ .tenant_id = row.tenant_id, .item_id = row.item_id }, .{ .quantity = .{ .set = quantity } })) orelse error.EntryNotFound;
}

test "getForUpdate bloquea y actualiza en la misma transacción con resultado vigente tras commit" {
    var connection = f.Connection{ .require_transaction = true, .steps = &.{
        .{ .sql = get_sql ++ " FOR UPDATE", .parameters = &.{ "7", "12" }, .rows = &.{f.row} },
        .{
            .sql = "UPDATE \"entries\" SET \"quantity\" = $1 WHERE \"tenant_id\" = $2 AND \"item_id\" = $3 RETURNING *",
            .parameters = &.{ "9", "7", "12" },
            .rows = &.{&.{ "7", "12", "9", "t", "db:Alpha", null }},
            .write = true,
        },
    } };
    var repository = postgres.Repository(f.Model).init(&connection);
    var db = repository.typed(std.testing.allocator, f.codecs);
    defer db.deinit();
    const updated = try db.transaction(@as(i64, 9), lockedUpdate);
    try std.testing.expect(@TypeOf(updated) == f.Entry);
    try connection.expectFinished();
    try std.testing.expect(connection.begins == 1 and connection.commits == 1 and connection.rollbacks == 0 and !connection.active);
    try std.testing.expect(connection.writes == 1 and updated.quantity == 9);
    try std.testing.expectEqualStrings("Alpha", updated.label);
}

fn lockedRead(tx: anytype, _: void) !?f.Entry {
    return tx.getForUpdate("entries", .{ .tenant_id = 7, .item_id = 12 });
}

test "getForUpdate conserva la cardinalidad cero o uno y revierte ante un resultado múltiple" {
    for ([_]bool{ false, true }) |multiple| {
        var connection = f.Connection{ .require_transaction = true, .steps = &.{.{
            .sql = get_sql ++ " FOR UPDATE",
            .parameters = &.{ "7", "12" },
            .rows = if (multiple) &.{ f.row, f.row } else &.{},
        }} };
        var repository = postgres.Repository(f.Model).init(&connection);
        var db = repository.typed(std.testing.allocator, f.codecs);
        defer db.deinit();
        if (multiple) {
            try std.testing.expectError(error.UnexpectedRowCount, db.transaction({}, lockedRead));
            try std.testing.expect(connection.commits == 0 and connection.rollbacks == 1);
        } else {
            try std.testing.expect((try db.transaction({}, lockedRead)) == null);
            try std.testing.expect(connection.commits == 1 and connection.rollbacks == 0);
        }
        try connection.expectFinished();
        try std.testing.expect(connection.begins == 1 and !connection.active);
    }
}
