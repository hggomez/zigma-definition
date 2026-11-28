//! Proyección y codecs PostgreSQL del supermercado, independientes del driver.
const std = @import("std");
const zigma = @import("zigma");
const contract = @import("contract");
const ddl = @import("zigma_postgres_ddl");
const migrations = @import("zigma_postgres_migrations");
const postgres = @import("zigma_postgres_crud");
const instant = @import("instant");

fn encodeInstant(_: std.mem.Allocator, value: []const u8) postgres.CodecError![]const u8 {
    _ = try instant.parseCanonical(value);
    return value;
}

fn decodeInstant(allocator: std.mem.Allocator, value: []const u8) postgres.CodecError![]const u8 {
    return (try instant.parsePostgres(value)).format(allocator);
}

pub const codecs = postgres.defineCodecs(contract.type_defs, zigma.merge(.{
    postgres.common_codecs,
    .{
        .importe = postgres.integer_codec,
        .instante = postgres.Codec([]const u8){ .encode = encodeInstant, .decode = decodeInstant },
    },
}));

pub const type_mappings = ddl.defineTypeMappings(zigma.merge(.{
    ddl.common_type_mappings,
    .{
        .importe = ddl.TypeMapping{ .sql_type = "BIGINT" },
        .instante = ddl.TypeMapping{ .sql_type = "TIMESTAMPTZ" },
    },
}));

pub const schema_snapshot = migrations.createSchemaSnapshot(contract.Model, type_mappings);
// Las secuencias son infraestructura del servicio, fuera del catálogo de entidades.
// El baseline nuevo y la actualización del historial existente instalan lo mismo.
pub const baseline_ddl = ddl.createBaselineDdl(contract.Model, type_mappings) ++ "\n" ++ @embedFile("cashier_sequences.sql");
