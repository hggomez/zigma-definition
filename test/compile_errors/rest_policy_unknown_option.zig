const f = @import("fixtures/rest_extension.zig");
comptime {
    _ = f.rest.ApiWithOptions(f.Model, f.rest.common_codecs, .{}, .{
        .method = .{ .things = &[_]f.rest.Method{.GET} },
    }).init(.{});
}
