//! Transacciones propias, sin dependencia de libpq, REST ni modelos concretos.
//! El llamador conserva la conexión y la memoria de los resultados del callback.
const std = @import("std");

pub const IsolationLevel = enum {
    // PostgreSQL admite este nombre, aunque su comportamiento equivale a READ COMMITTED.
    read_uncommitted,
    read_committed,
    repeatable_read,
    serializable,
};

pub const TransactionOptions = struct {
    /// null utiliza BEGIN sin cambiar el aislamiento predeterminado de la sesión.
    isolation: ?IsolationLevel = null,
    /// Incluye el primer intento. Los reintentos son optativos y acotados.
    max_attempts: usize = 1,
};

/// Conserva el contrato mínimo begin/commit/rollback y realiza un único intento.
pub fn withTransaction(connection: anytype, context: anytype, operation: anytype) anyerror!@typeInfo(@TypeOf(operation(connection, context))).error_union.payload {
    return withTransactionOptions(connection, context, .{}, operation);
}

/// Repite la operación completa solo ante PostgresError con SQLSTATE 40001.
/// El callback debe propagar los errores del driver y admitir repetición: el helper
/// no restaura el contexto ni deshace efectos externos. La memoria de cada intento
/// pertenece al llamador, también si el commit falla después de construir un resultado.
/// Los reintentos son inmediatos; max_attempts limita su cantidad.
pub fn withTransactionOptions(connection: anytype, context: anytype, comptime options: TransactionOptions, operation: anytype) anyerror!@typeInfo(@TypeOf(operation(connection, context))).error_union.payload {
    if (options.max_attempts == 0)
        @compileError("transaction options: max_attempts must be at least 1");
    if (options.max_attempts > 1 and options.isolation != .serializable)
        @compileError("transaction options: retries require explicit serializable isolation");

    var attempt: usize = 1;
    while (true) : (attempt += 1) {
        // Un begin fallido no nos da propiedad sobre la transacción: no limpiamos
        // una transacción ajena ni volvemos a intentar usar esa conexión.
        if (options.isolation) |level|
            try connection.beginWithIsolation(level)
        else
            try connection.begin();

        return executeAndCommit(connection, context, operation) catch |err| {
            // Evaluar antes del rollback: la limpieza puede reemplazar SQLSTATE.
            // Exigir también PostgresError evita reintentar errores de negocio o
            // conexión que coincidan con un diagnóstico anterior.
            const retry = if (options.max_attempts > 1)
                err == error.PostgresError and std.mem.eql(u8, connection.lastSqlState() orelse "", "40001")
            else
                false;
            // Un rollback fallido impide reutilizar la conexión. Siempre se conserva
            // el error de la operación/commit que originó la limpieza.
            connection.rollback() catch return err;
            if (!retry or attempt == options.max_attempts) return err;
            continue;
        };
    }
}

fn executeAndCommit(connection: anytype, context: anytype, operation: anytype) anyerror!@typeInfo(@TypeOf(operation(connection, context))).error_union.payload {
    const result = try operation(connection, context);
    try connection.commit();
    return result;
}
