const std = @import("std");
const f = @import("fixtures/typed_postgres.zig");
export fn check() void {
    var connection = f.Connection{ .steps = &.{} };
    var repository = f.postgres.Repository(f.Model).init(&connection);
    var db = repository.typed(std.heap.page_allocator, f.codecs);
    defer db.deinit();
    _ = db.getForUpdate("entries", .{ .tenant_id = 7, .item_id = 12 }) catch {};
}
