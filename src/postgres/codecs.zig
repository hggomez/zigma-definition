//! Conversión entre valores Zig de dominio y el protocolo textual de PostgreSQL.
//! La sesión gestiona null y presta al decoder texto con la vida útil de la sesión.
const std = @import("std");
const zigma = @import("zigma");

pub const CodecError = error{ InvalidValue, OutOfMemory };

/// encode puede prestar su entrada durante la consulta. decode puede prestar su
/// entrada durante la sesión. Cualquier otra reserva debe usar el allocator recibido.
pub fn Codec(comptime T: type) type {
    return struct {
        pub const Type = T;
        encode: *const fn (std.mem.Allocator, T) CodecError![]const u8,
        decode: *const fn (std.mem.Allocator, []const u8) CodecError!T,
    };
}

fn text(_: std.mem.Allocator, value: []const u8) CodecError![]const u8 {
    return value;
}

fn encodeInteger(allocator: std.mem.Allocator, value: i64) CodecError![]const u8 {
    return std.fmt.allocPrint(allocator, "{d}", .{value});
}

fn decodeInteger(_: std.mem.Allocator, value: []const u8) CodecError!i64 {
    return std.fmt.parseInt(i64, value, 10) catch error.InvalidValue;
}

fn encodeBoolean(_: std.mem.Allocator, value: bool) CodecError![]const u8 {
    return if (value) "true" else "false";
}

fn decodeBoolean(_: std.mem.Allocator, value: []const u8) CodecError!bool {
    if (std.mem.eql(u8, value, "t") or std.mem.eql(u8, value, "true")) return true;
    if (std.mem.eql(u8, value, "f") or std.mem.eql(u8, value, "false")) return false;
    return error.InvalidValue;
}

pub const text_codec = Codec([]const u8){ .encode = text, .decode = text };
pub const integer_codec = Codec(i64){ .encode = encodeInteger, .decode = decodeInteger };
pub const boolean_codec = Codec(bool){ .encode = encodeBoolean, .decode = decodeBoolean };
pub const common_codecs = .{
    .text = text_codec,
    .integer = integer_codec,
    .boolean = boolean_codec,
};

pub fn defineCodecs(comptime type_defs: anytype, comptime domain_codecs: anytype) @TypeOf(domain_codecs) {
    _ = zigma.defineTypes(type_defs);
    inline for (@typeInfo(@TypeOf(domain_codecs)).@"struct".field_names) |name| {
        if (!@hasField(@TypeOf(type_defs), name))
            @compileError("PostgreSQL codec '" ++ name ++ "': unknown domain type");
        if (@TypeOf(@field(domain_codecs, name)) != Codec(@field(type_defs, name).Type))
            @compileError("PostgreSQL codec '" ++ name ++ "': incompatible domain type");
    }
    inline for (@typeInfo(@TypeOf(type_defs)).@"struct".field_names) |name| {
        if (!@hasField(@TypeOf(domain_codecs), name))
            @compileError("domain type '" ++ name ++ "': missing PostgreSQL codec");
    }
    return domain_codecs;
}

pub fn checkModelCodecs(comptime Model: type, comptime domain_codecs: anytype) void {
    inline for (@typeInfo(@TypeOf(Model.info)).@"struct".field_names) |entity_name| {
        const entity = @field(Model.info, entity_name);
        inline for (@typeInfo(@TypeOf(entity.fields)).@"struct".field_names) |name| {
            const domain = @field(entity.fields, name).type;
            const Field = @FieldType(Model.Row(entity_name), name);
            const Base = if (@typeInfo(Field) == .optional) @typeInfo(Field).optional.child else Field;
            if (!@hasField(@TypeOf(domain_codecs), domain))
                @compileError("entity '" ++ entity_name ++ "', field '" ++ name ++ "': missing PostgreSQL codec for domain type '" ++ domain ++ "'");
            if (@TypeOf(@field(domain_codecs, domain)) != Codec(Base))
                @compileError("entity '" ++ entity_name ++ "', field '" ++ name ++ "': incompatible PostgreSQL codec for domain type '" ++ domain ++ "'");
        }
    }
}
