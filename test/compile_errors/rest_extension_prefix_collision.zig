const f = @import("fixtures/rest_extension.zig");
comptime {
    const Crud = f.rest.Api(f.Model, f.rest.common_codecs, .{});
    _ = f.rest.ComposeApi(Crud, f.Actions("/api/things", void)).init(.{});
}
