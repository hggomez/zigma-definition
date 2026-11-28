const fixture = @import("fixtures/transaction_options.zig");
export fn entry() void {
    fixture.run(.{ .isolation = .read_committed, .max_attempts = 3 });
}
