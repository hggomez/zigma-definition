const std = @import("std");
const f = @import("fixtures/typed_postgres.zig");
const Database = f.withMethod("delete");
export fn check() void {
    var connection = f.Connection{ .steps = &.{} };
    var repository = f.postgres.Repository(f.Model).init(&connection);
    var db: Database = repository.typed(std.heap.page_allocator, f.codecs);
    defer db.deinit();
    _ = db.delete("entries", .{ .tenant_id = 7, .item_id = "twelve" }) catch {};
}
