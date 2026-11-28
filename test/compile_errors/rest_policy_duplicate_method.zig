const f = @import("fixtures/rest_extension.zig");
comptime {
    _ = f.rest.ApiWithOptions(f.Model, f.rest.common_codecs, .{}, .{
        .methods = .{ .things = &[_]f.rest.Method{ .GET, .GET } },
    }).init(.{});
}
