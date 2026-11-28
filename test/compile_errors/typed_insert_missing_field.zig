const std = @import("std");
const f = @import("fixtures/typed_postgres.zig");
const Database = f.withMethod("insert");
export fn check() void {
    var connection = f.Connection{ .steps = &.{} };
    var repository = f.postgres.Repository(f.Model).init(&connection);
    var db: Database = repository.typed(std.heap.page_allocator, f.codecs);
    defer db.deinit();
    _ = db.insert("entries", .{ .tenant_id = 7, .item_id = 12, .quantity = 3, .enabled = true, .note = null }) catch {};
}
