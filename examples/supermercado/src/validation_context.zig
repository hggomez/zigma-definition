//! El transporte obtiene una referencia temporal una vez por solicitud.
const std = @import("std");
pub const ValidationContext = struct { now_milliseconds: i64 };
pub const ContextProvider = struct {
    io: std.Io,
    pub fn get(self: *const @This()) error{}!ValidationContext {
        return .{ .now_milliseconds = std.Io.Clock.real.now(self.io).toMilliseconds() };
    }
};
