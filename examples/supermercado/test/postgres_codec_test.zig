const std = @import("std");
const contract = @import("supermercado");
const postgres = @import("postgres");
const typed = @import("zigma_postgres_crud");

test "los codecs de persistencia cubren el vocabulario y conservan centavos enteros" {
    const codecs = comptime typed.defineCodecs(contract.type_defs, postgres.codecs);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    for ([_]i64{ 0, 125, -1, std.math.minInt(i64), std.math.maxInt(i64) }) |value| {
        const encoded = try codecs.importe.encode(arena.allocator(), value);
        try std.testing.expect(try codecs.importe.decode(arena.allocator(), encoded) == value);
    }
    try std.testing.expectError(error.InvalidValue, codecs.importe.decode(arena.allocator(), "1.25"));
    try std.testing.expectError(error.InvalidValue, codecs.importe.decode(arena.allocator(), "9223372036854775808"));
}

test "el codec de persistencia escribe instantes canonicos y rechaza entradas invalidas" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const codec = postgres.codecs.instante;
    const value = "2024-02-29T23:59:59.123Z";
    try std.testing.expectEqualStrings(value, try codec.encode(arena.allocator(), value));
    for ([_][]const u8{ "2023-02-29T00:00:00.000Z", "2024-02-29 23:59:59.123+00", "2024-02-29T23:59:59Z" }) |invalid|
        try std.testing.expectError(error.InvalidValue, codec.encode(arena.allocator(), invalid));
}

test "el codec de persistencia normaliza TIMESTAMPTZ sin perder precision" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const codec = postgres.codecs.instante;
    try std.testing.expectEqualStrings("2024-02-29T23:30:00.120Z", try codec.decode(arena.allocator(), "2024-03-01 00:30:00.120000+01"));
    try std.testing.expectEqualStrings("2026-01-01T00:30:00.000Z", try codec.decode(arena.allocator(), "2025-12-31 21:30:00-03"));
    for ([_][]const u8{ "2026-01-01 00:00:00.123001+00", "2026-02-30 00:00:00+00", "2026-01-01 00:00:00" }) |invalid|
        try std.testing.expectError(error.InvalidValue, codec.decode(arena.allocator(), invalid));
}

test "el codec de persistencia conserva OutOfMemory al normalizar un instante" {
    var buffer: [0]u8 = .{};
    var fixed = std.heap.FixedBufferAllocator.init(&buffer);
    try std.testing.expectError(error.OutOfMemory, postgres.codecs.instante.decode(fixed.allocator(), "2026-01-01 01:00:00+01"));
}
