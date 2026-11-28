const std = @import("std");
const f = @import("fixtures/typed_postgres.zig");
fn operation(_: anytype, _: void) !void {}
export fn entry() void {
    var connection = f.Connection{ .steps = &.{} };
    var repository = f.postgres.Repository(f.Model).init(&connection);
    var db = repository.typed(std.heap.page_allocator, f.codecs);
    defer db.deinit();
    db.transactionOptions({}, .{ .isolation = .read_committed, .max_attempts = 3 }, operation) catch {};
}
