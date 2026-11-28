const std = @import("std");
const http = @import("cashier_http");

test "la frontera HTTP reconoce los errores normalizados del repositorio tipado" {
    const cases = .{
        .{ error.Unavailable, 503, "database_unavailable" },
        .{ error.Conflict, 409, "constraint_conflict" },
        .{ error.InvalidStoredRow, 500, "database_error" },
        .{ error.DatabaseError, 500, "database_error" },
        .{ error.SerializationFailure, 503, "transaction_conflict" },
    };
    inline for (cases) |case| {
        const response = try http.failure(std.testing.allocator, case[0]);
        defer std.testing.allocator.free(response.body);
        if (response.status != case[1])
            std.debug.print("error.{s}: expected HTTP {d}, got HTTP {d}\n", .{ @errorName(case[0]), case[1], response.status });
        try std.testing.expect(response.status == case[1]);
        try std.testing.expect(std.mem.indexOf(u8, response.body, case[2]) != null);
    }
    try std.testing.expectError(error.OutOfMemory, http.failure(std.testing.allocator, error.OutOfMemory));
}
