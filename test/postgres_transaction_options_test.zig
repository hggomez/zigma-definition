//! Aislamiento por transacción y reintentos optativos de 40001.
//! El doble modela escrituras reversibles y cambios externos entre intentos.
//!
//! withTransactionOptions(connection, context, comptime options, operation):
//! TransactionOptions { isolation: ?IsolationLevel = null, max_attempts: usize = 1 }.
//! null conserva el default de la sesión; más de un intento exige .serializable.
//! Solo error.PostgresError con SQLSTATE 40001 se reintenta, tras un rollback exitoso.
//! Los callbacks propagan ese error sin traducirlo a HTTP y deben admitir repetición.
//! Contexto, memoria y recursos siguen siendo del llamador: el helper no los restaura.
//! Una arena que abarque la operación completa puede conservar los resultados de
//! intentos descartados hasta su limpieza final; no se repiten efectos externos.
const std = @import("std");
const postgres = @import("zigma_postgres_crud");

const Connection = struct {
    value: i64 = 7,
    saved: i64 = 0,
    active: bool = false,
    session_isolation: postgres.IsolationLevel = .repeatable_read,
    isolation: postgres.IsolationLevel = .repeatable_read,
    begin_calls: usize = 0,
    begins: usize = 0,
    commits: usize = 0,
    rollbacks: usize = 0,
    fail_begin_at: ?usize = null,
    commit_failures: usize = 0,
    commit_error: anyerror = error.PostgresError,
    commit_state: ?[]const u8 = "40001",
    fail_rollback: bool = false,
    value_after_rollback: ?i64 = null,
    state: ?[]const u8 = null,
    events: [64]u8 = undefined,
    event_count: usize = 0,

    fn record(self: *@This(), event: u8) void {
        self.events[self.event_count] = event;
        self.event_count += 1;
    }

    pub fn begin(self: *@This()) !void {
        try self.start(self.session_isolation);
    }

    pub fn beginWithIsolation(self: *@This(), isolation: postgres.IsolationLevel) !void {
        try self.start(isolation);
    }

    fn start(self: *@This(), isolation: postgres.IsolationLevel) !void {
        self.begin_calls += 1;
        if (self.active) return error.TransactionAlreadyActive;
        if (self.fail_begin_at == self.begin_calls) return error.ConnectionFailed;
        self.state = null;
        self.saved = self.value;
        self.active = true;
        self.isolation = isolation;
        self.begins += 1;
        self.record('B');
    }

    pub fn commit(self: *@This()) !void {
        self.commits += 1;
        self.record('C');
        if (self.commits <= self.commit_failures) {
            self.state = self.commit_state;
            return self.commit_error;
        }
        self.state = null;
        self.active = false;
    }

    pub fn rollback(self: *@This()) !void {
        self.rollbacks += 1;
        self.record('R');
        // El contrato no debe depender de que el driver conserve el diagnóstico:
        // el helper decide si 40001 es reintentable ANTES de ejecutar la limpieza.
        self.state = null;
        if (self.fail_rollback) return error.RollbackFailed;
        self.value = self.value_after_rollback orelse self.saved;
        self.active = false;
    }

    pub fn lastSqlState(self: *const @This()) ?[]const u8 {
        return self.state;
    }
};

const Outcome = struct { previous: i64, current: i64, attempt: usize };
const Scenario = struct {
    calls: usize = 0,
    failures: usize = 0,
    failure: anyerror = error.PostgresError,
    state: ?[]const u8 = "40001",
    reads: [8]i64 = undefined,

    fn apply(connection: *Connection, self: *@This()) !Outcome {
        try std.testing.expect(connection.active);
        self.reads[self.calls] = connection.value;
        self.calls += 1;
        connection.record('W');
        const previous = connection.value;
        connection.value += 5;
        if (self.calls <= self.failures) {
            connection.state = self.state;
            return self.failure;
        }
        return .{ .previous = previous, .current = connection.value, .attempt = self.calls };
    }
};

fn expectEvents(connection: *const Connection, expected: []const u8) !void {
    try std.testing.expectEqualStrings(expected, connection.events[0..connection.event_count]);
}

test "las opciones vacías conservan el contrato mínimo de las conexiones existentes" {
    const Legacy = struct {
        active: bool = false,
        commits: usize = 0,
        pub fn begin(self: *@This()) !void {
            self.active = true;
        }
        pub fn commit(self: *@This()) !void {
            self.active = false;
            self.commits += 1;
        }
        pub fn rollback(self: *@This()) !void {
            self.active = false;
        }
        fn apply(self: *@This(), _: void) !u32 {
            try std.testing.expect(self.active);
            return 42;
        }
    };
    // No declara beginWithIsolation ni lastSqlState; sin opciones no hacen falta.
    var connection = Legacy{};
    const result = try postgres.withTransactionOptions(&connection, {}, .{}, Legacy.apply);
    try std.testing.expect(@TypeOf(result) == u32);
    try std.testing.expect(result == 42 and connection.commits == 1 and !connection.active);
}

test "omitir el aislamiento respeta el valor de la sesión" {
    var connection = Connection{ .session_isolation = .repeatable_read };
    var scenario = Scenario{};
    const result = try postgres.withTransactionOptions(&connection, &scenario, .{}, Scenario.apply);
    try std.testing.expect(@TypeOf(result) == Outcome);
    try std.testing.expect(result.previous == 7 and result.current == 12 and result.attempt == 1);
    try std.testing.expect(connection.isolation == .repeatable_read);
    try expectEvents(&connection, "BWC");
}

test "elegir aislamiento sin reintentos no exige diagnósticos al adaptador" {
    const Minimal = struct {
        isolation: ?postgres.IsolationLevel = null,
        pub fn beginWithIsolation(self: *@This(), isolation: postgres.IsolationLevel) !void {
            self.isolation = isolation;
        }
        pub fn commit(_: *@This()) !void {}
        pub fn rollback(_: *@This()) !void {}
        fn apply(_: *@This(), _: void) !void {}
    };
    // Tampoco necesita begin: este camino siempre solicita un aislamiento explícito.
    var connection = Minimal{};
    try postgres.withTransactionOptions(&connection, {}, .{ .isolation = .read_committed }, Minimal.apply);
    try std.testing.expect(connection.isolation == .read_committed);
}

test "los cuatro niveles explícitos se aplican solamente a la transacción elegida" {
    inline for (.{ .read_uncommitted, .read_committed, .repeatable_read, .serializable }) |level| {
        var connection = Connection{};
        var scenario = Scenario{};
        _ = try postgres.withTransactionOptions(&connection, &scenario, .{ .isolation = level }, Scenario.apply);
        try std.testing.expect(connection.isolation == level);
        try std.testing.expect(connection.session_isolation == .repeatable_read);
        try std.testing.expect(!connection.active and scenario.calls == 1);
        try connection.begin();
        try std.testing.expect(connection.isolation == .repeatable_read);
        try connection.rollback();
    }
}

test "el resultado void también puede confirmarse con aislamiento explícito" {
    const Operation = struct {
        fn apply(connection: *Connection, count: *usize) !void {
            try std.testing.expect(connection.active);
            count.* += 1;
        }
    };
    var connection = Connection{};
    var count: usize = 0;
    try postgres.withTransactionOptions(&connection, &count, .{ .isolation = .serializable }, Operation.apply);
    try std.testing.expect(count == 1 and connection.commits == 1 and connection.rollbacks == 0);
}

test "elegir serializable no habilita reintentos por defecto" {
    var connection = Connection{};
    var scenario = Scenario{ .failures = 1 };
    try std.testing.expectError(error.PostgresError, postgres.withTransactionOptions(&connection, &scenario, .{ .isolation = .serializable }, Scenario.apply));
    try std.testing.expect(scenario.calls == 1 and connection.value == 7 and !connection.active);
    try expectEvents(&connection, "BWR");
}

test "el helper original sigue realizando un solo intento ante 40001" {
    var connection = Connection{};
    var scenario = Scenario{ .failures = 1 };
    try std.testing.expectError(error.PostgresError, postgres.withTransaction(&connection, &scenario, Scenario.apply));
    try std.testing.expect(scenario.calls == 1 and connection.value == 7);
    try expectEvents(&connection, "BWR");
}

test "un 40001 del cuerpo revierte y vuelve a leer antes de recalcular" {
    var connection = Connection{ .value_after_rollback = 20 };
    var scenario = Scenario{ .failures = 1 };
    const result = try postgres.withTransactionOptions(&connection, &scenario, .{ .isolation = .serializable, .max_attempts = 3 }, Scenario.apply);
    try std.testing.expect(scenario.calls == 2 and scenario.reads[0] == 7 and scenario.reads[1] == 20);
    try std.testing.expect(result.previous == 20 and result.current == 25 and result.attempt == 2);
    try std.testing.expect(connection.value == 25 and !connection.active and connection.isolation == .serializable);
    try expectEvents(&connection, "BWRBWC");
}

test "un 40001 del commit descarta ese resultado y repite toda la operación" {
    var connection = Connection{ .commit_failures = 1, .value_after_rollback = 20 };
    var scenario = Scenario{};
    const result = try postgres.withTransactionOptions(&connection, &scenario, .{ .isolation = .serializable, .max_attempts = 3 }, Scenario.apply);
    try std.testing.expect(result.previous == 20 and result.current == 25 and result.attempt == 2);
    try std.testing.expect(scenario.calls == 2 and connection.value == 25 and !connection.active);
    try expectEvents(&connection, "BWCRBWC");
}

test "max_attempts incluye el primer intento y permite éxito en el último" {
    var connection = Connection{};
    var scenario = Scenario{ .failures = 2 };
    const result = try postgres.withTransactionOptions(&connection, &scenario, .{ .isolation = .serializable, .max_attempts = 3 }, Scenario.apply);
    try std.testing.expect(scenario.calls == 3 and result.current == 12 and result.attempt == 3);
    try expectEvents(&connection, "BWRBWRBWC");
}

test "agotar los intentos del cuerpo devuelve el error original sin escrituras parciales" {
    var connection = Connection{};
    var scenario = Scenario{ .failures = 8 };
    try std.testing.expectError(error.PostgresError, postgres.withTransactionOptions(&connection, &scenario, .{ .isolation = .serializable, .max_attempts = 3 }, Scenario.apply));
    try std.testing.expect(scenario.calls == 3 and connection.value == 7 and !connection.active);
    try expectEvents(&connection, "BWRBWRBWR");
}

test "agotar los intentos del commit también revierte el último intento" {
    var connection = Connection{ .commit_failures = 8 };
    var scenario = Scenario{};
    try std.testing.expectError(error.PostgresError, postgres.withTransactionOptions(&connection, &scenario, .{ .isolation = .serializable, .max_attempts = 3 }, Scenario.apply));
    try std.testing.expect(scenario.calls == 3 and connection.value == 7 and !connection.active);
    try expectEvents(&connection, "BWCRBWCRBWCR");
}

test "max_attempts igual a uno desactiva los reintentos incluso con serializable" {
    var connection = Connection{};
    var scenario = Scenario{ .failures = 2 };
    try std.testing.expectError(error.PostgresError, postgres.withTransactionOptions(&connection, &scenario, .{ .isolation = .serializable, .max_attempts = 1 }, Scenario.apply));
    try std.testing.expect(scenario.calls == 1 and connection.value == 7);
    try expectEvents(&connection, "BWR");
}

test "solo el SQLSTATE 40001 exacto habilita el reintento automático" {
    for ([_][]const u8{ "23505", "40P01", "08006", "40002", "400010" }) |state| {
        var connection = Connection{};
        var scenario = Scenario{ .failures = 1, .state = state };
        try std.testing.expectError(error.PostgresError, postgres.withTransactionOptions(&connection, &scenario, .{ .isolation = .serializable, .max_attempts = 3 }, Scenario.apply));
        try std.testing.expect(scenario.calls == 1 and connection.value == 7);
        try expectEvents(&connection, "BWR");
    }
}

test "un error de PostgreSQL sin SQLSTATE no se reintenta" {
    var connection = Connection{};
    var scenario = Scenario{ .failures = 1, .state = null };
    try std.testing.expectError(error.PostgresError, postgres.withTransactionOptions(&connection, &scenario, .{ .isolation = .serializable, .max_attempts = 3 }, Scenario.apply));
    try std.testing.expect(scenario.calls == 1 and connection.value == 7);
    try expectEvents(&connection, "BWR");
}

test "un error de PostgreSQL al confirmar exige también SQLSTATE 40001 para reintentar" {
    for ([_]?[]const u8{ "23505", "40P01", null }) |state| {
        var connection = Connection{ .commit_failures = 1, .commit_state = state };
        var scenario = Scenario{};
        try std.testing.expectError(error.PostgresError, postgres.withTransactionOptions(&connection, &scenario, .{ .isolation = .serializable, .max_attempts = 3 }, Scenario.apply));
        try std.testing.expect(scenario.calls == 1 and connection.value == 7 and !connection.active);
        try expectEvents(&connection, "BWCR");
    }
}

test "un diagnóstico 40001 anterior no convierte otros errores en reintentables" {
    for ([_]anyerror{ error.BusinessFailure, error.OutOfMemory, error.ConnectionFailed }) |failure| {
        var connection = Connection{};
        var scenario = Scenario{ .failures = 1, .failure = failure, .state = "40001" };
        try std.testing.expectError(failure, postgres.withTransactionOptions(&connection, &scenario, .{ .isolation = .serializable, .max_attempts = 3 }, Scenario.apply));
        try std.testing.expect(scenario.calls == 1 and connection.value == 7);
        try expectEvents(&connection, "BWR");
    }
}

test "un fallo de conexión al confirmar no repite una operación de resultado incierto" {
    var connection = Connection{ .commit_failures = 1, .commit_error = error.ConnectionFailed, .commit_state = "40001" };
    var scenario = Scenario{};
    try std.testing.expectError(error.ConnectionFailed, postgres.withTransactionOptions(&connection, &scenario, .{ .isolation = .serializable, .max_attempts = 3 }, Scenario.apply));
    try std.testing.expect(scenario.calls == 1);
    try expectEvents(&connection, "BWCR");
}

test "si begin falla no se ejecuta ni se revierte ni se reintenta el cuerpo" {
    var connection = Connection{ .fail_begin_at = 1, .state = "40001" };
    var scenario = Scenario{};
    try std.testing.expectError(error.ConnectionFailed, postgres.withTransactionOptions(&connection, &scenario, .{ .isolation = .serializable, .max_attempts = 3 }, Scenario.apply));
    try std.testing.expect(connection.begin_calls == 1 and scenario.calls == 0 and connection.value == 7);
    try expectEvents(&connection, "");
}

test "el inicio fallido del segundo intento no provoca otro rollback" {
    var connection = Connection{ .fail_begin_at = 2 };
    var scenario = Scenario{ .failures = 1 };
    try std.testing.expectError(error.ConnectionFailed, postgres.withTransactionOptions(&connection, &scenario, .{ .isolation = .serializable, .max_attempts = 3 }, Scenario.apply));
    try std.testing.expect(connection.begin_calls == 2 and scenario.calls == 1 and !connection.active and connection.value == 7);
    try expectEvents(&connection, "BWR");
}

test "el helper con opciones tampoco modifica una transacción ajena" {
    var connection = Connection{ .active = true, .state = "40001" };
    var scenario = Scenario{};
    try std.testing.expectError(error.TransactionAlreadyActive, postgres.withTransactionOptions(&connection, &scenario, .{ .isolation = .serializable, .max_attempts = 3 }, Scenario.apply));
    try std.testing.expect(connection.active and scenario.calls == 0 and connection.value == 7);
    try expectEvents(&connection, "");
}

test "si rollback falla se conserva el error original y no se reutiliza la conexión" {
    var connection = Connection{ .fail_rollback = true };
    var scenario = Scenario{ .failures = 1 };
    try std.testing.expectError(error.PostgresError, postgres.withTransactionOptions(&connection, &scenario, .{ .isolation = .serializable, .max_attempts = 3 }, Scenario.apply));
    try std.testing.expect(connection.active and scenario.calls == 1);
    try expectEvents(&connection, "BWR");
}

test "un rollback fallido tampoco oculta el fallo de serialización del commit" {
    var connection = Connection{ .commit_failures = 1, .fail_rollback = true };
    var scenario = Scenario{};
    try std.testing.expectError(error.PostgresError, postgres.withTransactionOptions(&connection, &scenario, .{ .isolation = .serializable, .max_attempts = 3 }, Scenario.apply));
    try std.testing.expect(connection.active and scenario.calls == 1);
    try expectEvents(&connection, "BWCR");
}
