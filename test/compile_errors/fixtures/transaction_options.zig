const postgres = @import("zigma_postgres_crud");
// Si falta la API, el diagnóstico debe apuntar aquí y no al literal del caso:
// así los rechazos nativos por opción/nivel inválido no dan un falso verde.
pub const Options = postgres.TransactionOptions;
const Connection = struct {
    pub fn begin(_: *@This()) !void {}
    pub fn beginWithIsolation(_: *@This(), _: postgres.IsolationLevel) !void {}
    pub fn commit(_: *@This()) !void {}
    pub fn rollback(_: *@This()) !void {}
    pub fn lastSqlState(_: *@This()) ?[]const u8 {
        return null;
    }
};
fn apply(_: *Connection, _: void) !void {}
pub fn run(comptime options: Options) void {
    var connection = Connection{};
    postgres.withTransactionOptions(&connection, {}, options, apply) catch {};
}
