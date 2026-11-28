const std = @import("std");
const zigma = @import("zigma");
pub const rest = @import("zigma_rest");
const definition = zigma.entityDefinition(zigma.common_type_defs, .{
    .fields = .{ .id = .{ .type = "integer" } },
    .pk = .{"id"},
});
pub const Model = zigma.Framework(zigma.common_type_defs, zigma.defineEntities(.{
    .things = .{ .Type = zigma.Entity(zigma.common_type_defs, definition), .definition = definition },
}));
pub fn Actions(comptime path: []const u8, comptime Context: type) type {
    return struct {
        pub const prefix = path;
        pub const ValidationContext = Context;
        pub fn init(_: rest.Config) @This() {
            return .{};
        }
        pub fn handle(_: *@This(), a: std.mem.Allocator, _: anytype, _: rest.Request, _: Context) !rest.Response {
            return .{ .status = 200, .body = try a.dupe(u8, "{}") };
        }
    };
}
pub fn validate(_: Model.Row("things"), _: i64) ?rest.BusinessRuleViolation {
    return null;
}
