const fixture = @import("fixtures/transaction_options.zig");
export fn entry() void {
    fixture.run(.{ .isolation = .serializable, .max_attempts = 0 });
}
