const f = @import("fixtures/rest_extension.zig");
comptime {
    const Crud = f.rest.Api(f.Model, f.rest.common_codecs, .{
        .things = f.rest.BusinessValidator(f.Model.Row("things"), i64){ .validate = f.validate },
    });
    _ = f.rest.ComposeApi(Crud, f.Actions("/api/actions", bool)).init(.{});
}
