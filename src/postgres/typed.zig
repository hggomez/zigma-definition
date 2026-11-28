//! Fachada tipada sobre el repositorio CRUD: comparte SQL y tratamiento de errores.
//! La sesión posee sus resultados y toma prestada la conexión del repositorio.
const std = @import("std");
const rest = @import("zigma_rest");
const codec = @import("codecs.zig");
const transactions = @import("zigma_postgres_transaction");

const Error = rest.RepositoryError || codec.CodecError || error{
    EmptyPatch,
    InvalidStoredRow,
    UnexpectedRowCount,
};

pub fn Session(comptime Model: type, comptime Repository: type, comptime domain_codecs: anytype) type {
    codec.checkModelCodecs(Model, domain_codecs);
    return struct {
        const Self = @This();
        repository: Repository,
        arena: std.heap.ArenaAllocator,

        /// Invalida todas las filas y strings obtenidos de esta sesión; no cierra
        /// la conexión. La sesión no debe copiarse después de empezar a reservar.
        pub fn deinit(self: *Self) void {
            self.arena.deinit();
            self.* = undefined;
        }

        pub fn allocator(self: *Self) std.mem.Allocator {
            return self.arena.allocator();
        }

        pub fn get(self: *Self, comptime entity: []const u8, key: Model.Key(entity)) Error!?Model.Row(entity) {
            return self.readKey(entity, key, false);
        }

        pub fn getForUpdate(_: *Self, comptime entity: []const u8, _: Model.Key(entity)) Error!?Model.Row(entity) {
            @compileError("typed repository: getForUpdate requires a transaction");
        }

        fn readKey(self: *Self, comptime entity: []const u8, key: Model.Key(entity), comptime for_update: bool) Error!?Model.Row(entity) {
            var scratch = std.heap.ArenaAllocator.init(self.arena.child_allocator);
            defer scratch.deinit();
            const filters = try encodeKey(scratch.allocator(), entity, key);
            var result = if (for_update)
                try self.repository.selectForUpdate(scratch.allocator(), entity, &filters)
            else
                try self.repository.select(scratch.allocator(), entity, &filters);
            defer result.deinit();
            return self.decodeOne(entity, result);
        }

        pub fn select(self: *Self, comptime entity: []const u8, filters: Model.Filters(entity)) Error![]Model.Row(entity) {
            var scratch = std.heap.ArenaAllocator.init(self.arena.child_allocator);
            defer scratch.deinit();
            const names = @typeInfo(Model.Filters(entity)).@"struct".field_names;
            var values: [names.len]rest.FieldValue = undefined;
            var count: usize = 0;
            inline for (names) |name| {
                if (@field(filters, name)) |value| {
                    values[count] = .{ .name = name, .value = try encode(scratch.allocator(), entity, name, value) };
                    count += 1;
                }
            }
            var result = try self.repository.select(scratch.allocator(), entity, values[0..count]);
            defer result.deinit();
            return self.decodeRows(entity, result);
        }

        pub fn insert(self: *Self, comptime entity: []const u8, row: Model.Row(entity)) Error!Model.Row(entity) {
            var scratch = std.heap.ArenaAllocator.init(self.arena.child_allocator);
            defer scratch.deinit();
            const names = @typeInfo(Model.Row(entity)).@"struct".field_names;
            var values: [names.len]rest.FieldValue = undefined;
            inline for (names, 0..) |name, i| {
                values[i] = .{ .name = name, .value = try encode(scratch.allocator(), entity, name, @field(row, name)) };
            }
            var result = try self.repository.insert(scratch.allocator(), entity, &values);
            defer result.deinit();
            return (try self.decodeOne(entity, result)) orelse error.UnexpectedRowCount;
        }

        pub fn update(self: *Self, comptime entity: []const u8, key: Model.Key(entity), patch: Model.Patch(entity)) Error!?Model.Row(entity) {
            var scratch = std.heap.ArenaAllocator.init(self.arena.child_allocator);
            defer scratch.deinit();
            const names = @typeInfo(Model.Patch(entity)).@"struct".field_names;
            var values: [names.len]rest.FieldValue = undefined;
            var count: usize = 0;
            inline for (names) |name| {
                switch (@field(patch, name)) {
                    .unset => {},
                    .set => |value| {
                        values[count] = .{ .name = name, .value = try encode(scratch.allocator(), entity, name, value) };
                        count += 1;
                    },
                }
            }
            if (count == 0) return error.EmptyPatch;
            const filters = try encodeKey(scratch.allocator(), entity, key);
            var result = try self.repository.update(scratch.allocator(), entity, values[0..count], &filters);
            defer result.deinit();
            return self.decodeOne(entity, result);
        }

        pub fn delete(self: *Self, comptime entity: []const u8, key: Model.Key(entity)) Error!?Model.Row(entity) {
            var scratch = std.heap.ArenaAllocator.init(self.arena.child_allocator);
            defer scratch.deinit();
            const filters = try encodeKey(scratch.allocator(), entity, key);
            var result = try self.repository.delete(scratch.allocator(), entity, &filters);
            defer result.deinit();
            return self.decodeOne(entity, result);
        }

        /// SQL confiable del consumidor; todos los valores viajan por separado.
        pub fn query(self: *Self, comptime entity: []const u8, sql: []const u8, arguments: anytype) Error![]Model.Row(entity) {
            var scratch = std.heap.ArenaAllocator.init(self.arena.child_allocator);
            defer scratch.deinit();
            const parameters = try encodeParameters(scratch.allocator(), arguments);
            var result = try self.repository.query(scratch.allocator(), sql, parameters);
            defer result.deinit();
            return self.decodeRows(entity, result);
        }

        pub fn queryOne(self: *Self, comptime entity: []const u8, sql: []const u8, arguments: anytype) Error!?Model.Row(entity) {
            var scratch = std.heap.ArenaAllocator.init(self.arena.child_allocator);
            defer scratch.deinit();
            const parameters = try encodeParameters(scratch.allocator(), arguments);
            var result = try self.repository.query(scratch.allocator(), sql, parameters);
            defer result.deinit();
            return self.decodeOne(entity, result);
        }

        pub fn scalar(self: *Self, comptime domain: []const u8, sql: []const u8, arguments: anytype) Error!DomainType(domain, "scalar") {
            var scratch = std.heap.ArenaAllocator.init(self.arena.child_allocator);
            defer scratch.deinit();
            const parameters = try encodeParameters(scratch.allocator(), arguments);
            var result = try self.repository.query(scratch.allocator(), sql, parameters);
            defer result.deinit();
            if (result.rows.len != 1) return error.UnexpectedRowCount;
            if (result.columns.len != 1 or result.rows[0].len != 1) return error.InvalidStoredRow;
            return self.decodeValue(domain, result.rows[0][0] orelse return error.InvalidStoredRow);
        }

        pub fn execute(self: *Self, sql: []const u8, arguments: anytype) Error!void {
            var scratch = std.heap.ArenaAllocator.init(self.arena.child_allocator);
            defer scratch.deinit();
            const parameters = try encodeParameters(scratch.allocator(), arguments);
            try self.repository.execute(scratch.allocator(), sql, parameters);
        }

        /// Selecciona el codec sin reservar memoria ni ejecutar SQL. La validación
        /// del valor ocurre al ejecutar la consulta; null evita llamar al codec.
        pub fn param(_: *Self, comptime domain: []const u8, value: ?DomainType(domain, "parameter")) Parameter(domain) {
            return .{ .value = value };
        }

        fn DomainType(comptime domain: []const u8, comptime usage: []const u8) type {
            if (!@hasField(@TypeOf(domain_codecs), domain))
                @compileError("PostgreSQL " ++ usage ++ ": unknown domain type '" ++ domain ++ "'");
            return @TypeOf(@field(domain_codecs, domain)).Type;
        }

        fn Parameter(comptime name: []const u8) type {
            return struct {
                pub const domain = name;
                value: ?DomainType(name, "parameter"),
            };
        }

        fn encodeParameters(memory: std.mem.Allocator, arguments: anytype) codec.CodecError![]const ?[]const u8 {
            const info = @typeInfo(@TypeOf(arguments));
            if (info != .@"struct" or (!info.@"struct".is_tuple and info.@"struct".field_names.len != 0))
                @compileError("PostgreSQL parameters must be a tuple");
            const names = info.@"struct".field_names;
            const parameters = try memory.alloc(?[]const u8, names.len);
            inline for (names, 0..) |name, i| parameters[i] = try encodeParameter(memory, @field(arguments, name));
            return parameters;
        }

        fn encodeParameter(memory: std.mem.Allocator, value: anytype) codec.CodecError!?[]const u8 {
            const T = @TypeOf(value);
            switch (@typeInfo(T)) {
                .null => return null,
                .optional => return if (value) |present| try encodeParameter(memory, present) else null,
                .int, .comptime_int => {
                    const number = std.math.cast(i64, value) orelse return error.InvalidValue;
                    return try codec.integer_codec.encode(memory, number);
                },
                .bool => return try codec.boolean_codec.encode(memory, value),
                .pointer => |pointer| {
                    if (pointer.size == .slice and pointer.child == u8)
                        return try codec.text_codec.encode(memory, value);
                    if (pointer.size == .one and @typeInfo(pointer.child) == .array and @typeInfo(pointer.child).array.child == u8)
                        return try codec.text_codec.encode(memory, value);
                },
                .@"struct" => {
                    if (@hasDecl(T, "domain") and T == Parameter(T.domain)) {
                        return if (value.value) |present| try @field(domain_codecs, T.domain).encode(memory, present) else null;
                    }
                },
                else => {},
            }
            @compileError("PostgreSQL parameter: unsupported value type");
        }

        /// El callback recibe una vista prestada, sin deinit ni transaction. No
        /// debe retenerla. Las filas pertenecen a la sesión y sobreviven al commit.
        pub fn transaction(self: *Self, context: anytype, comptime operation: anytype) anyerror!@typeInfo(@TypeOf(operation(@as(*Transaction, undefined), context))).error_union.payload {
            return self.transactionOptions(context, .{}, operation);
        }

        /// Repite el callback completo ante SerializationFailure, incluido un
        /// conflicto al confirmar. El contexto debe admitir repetición y no emitir
        /// efectos externos antes del retorno exitoso. La arena de la sesión conserva
        /// los resultados de todos los intentos hasta deinit, sin invalidar filas previas.
        pub fn transactionOptions(self: *Self, context: anytype, comptime options: transactions.TransactionOptions, comptime operation: anytype) anyerror!@typeInfo(@TypeOf(operation(@as(*Transaction, undefined), context))).error_union.payload {
            const Output = @typeInfo(@TypeOf(operation(@as(*Transaction, undefined), context))).error_union.payload;
            const Adapter = struct {
                connection: @FieldType(Repository, "connection"),
                serialization_failure: bool = false,

                pub fn begin(adapter: *@This()) !void {
                    adapter.serialization_failure = false;
                    adapter.connection.begin() catch |err| return adapter.capture(err);
                }

                pub fn beginWithIsolation(adapter: *@This(), isolation: transactions.IsolationLevel) !void {
                    adapter.serialization_failure = false;
                    adapter.connection.beginWithIsolation(isolation) catch |err| return adapter.capture(err);
                }

                pub fn commit(adapter: *@This()) !void {
                    adapter.connection.commit() catch |err| return adapter.capture(err);
                }

                pub fn rollback(adapter: *@This()) !void {
                    try adapter.connection.rollback();
                }

                fn capture(adapter: *@This(), err: anyerror) anyerror {
                    if (err == error.PostgresError and std.mem.eql(u8, adapter.connection.lastSqlState() orelse "", "40001"))
                        adapter.serialization_failure = true;
                    return err;
                }

                pub fn lastSqlState(adapter: *@This()) ?[]const u8 {
                    return if (adapter.serialization_failure) "40001" else adapter.connection.lastSqlState();
                }

                fn run(adapter: *@This(), input: anytype) anyerror!Output {
                    return operation(input.transaction, input.context) catch |err| {
                        // Adaptar el error tipado al contrato del coordinador de bajo
                        // nivel. La marca sobrevive al rollback, que borra SQLSTATE.
                        if (err == error.SerializationFailure) {
                            adapter.serialization_failure = true;
                            return error.PostgresError;
                        }
                        return err;
                    };
                }
            };
            var view = Transaction{ .session = self };
            var adapter = Adapter{ .connection = self.repository.connection };
            return transactions.withTransactionOptions(&adapter, .{ .transaction = &view, .context = context }, options, Adapter.run) catch |err| {
                if (err == error.PostgresError and adapter.serialization_failure) return error.SerializationFailure;
                return err;
            };
        }

        const Transaction = struct {
            session: *Self,

            pub fn allocator(self: *@This()) std.mem.Allocator {
                return self.session.allocator();
            }

            pub fn get(self: *@This(), comptime entity: []const u8, key: Model.Key(entity)) Error!?Model.Row(entity) {
                return self.session.get(entity, key);
            }

            pub fn getForUpdate(self: *@This(), comptime entity: []const u8, key: Model.Key(entity)) Error!?Model.Row(entity) {
                return self.session.readKey(entity, key, true);
            }

            pub fn select(self: *@This(), comptime entity: []const u8, filters: Model.Filters(entity)) Error![]Model.Row(entity) {
                return self.session.select(entity, filters);
            }

            pub fn insert(self: *@This(), comptime entity: []const u8, row: Model.Row(entity)) Error!Model.Row(entity) {
                return self.session.insert(entity, row);
            }

            pub fn update(self: *@This(), comptime entity: []const u8, key: Model.Key(entity), patch: Model.Patch(entity)) Error!?Model.Row(entity) {
                return self.session.update(entity, key, patch);
            }

            pub fn delete(self: *@This(), comptime entity: []const u8, key: Model.Key(entity)) Error!?Model.Row(entity) {
                return self.session.delete(entity, key);
            }

            pub fn query(self: *@This(), comptime entity: []const u8, sql: []const u8, arguments: anytype) Error![]Model.Row(entity) {
                return self.session.query(entity, sql, arguments);
            }

            pub fn queryOne(self: *@This(), comptime entity: []const u8, sql: []const u8, arguments: anytype) Error!?Model.Row(entity) {
                return self.session.queryOne(entity, sql, arguments);
            }

            pub fn scalar(self: *@This(), comptime domain: []const u8, sql: []const u8, arguments: anytype) Error!DomainType(domain, "scalar") {
                return self.session.scalar(domain, sql, arguments);
            }

            pub fn execute(self: *@This(), sql: []const u8, arguments: anytype) Error!void {
                return self.session.execute(sql, arguments);
            }

            pub fn param(self: *@This(), comptime domain: []const u8, value: ?DomainType(domain, "parameter")) Parameter(domain) {
                return self.session.param(domain, value);
            }
        };

        fn encodeKey(memory: std.mem.Allocator, comptime entity: []const u8, key: Model.Key(entity)) codec.CodecError![@field(Model.info, entity).pk.len]rest.FieldValue {
            const pk = @field(Model.info, entity).pk;
            var filters: [pk.len]rest.FieldValue = undefined;
            inline for (pk, 0..) |name, i| filters[i] = .{ .name = name, .value = try encode(memory, entity, name, @field(key, name)) };
            return filters;
        }

        fn encode(memory: std.mem.Allocator, comptime entity: []const u8, comptime name: []const u8, value: anytype) codec.CodecError!?[]const u8 {
            const domain = @field(@field(Model.info, entity).fields, name).type;
            if (@typeInfo(@TypeOf(value)) == .optional) {
                return if (value) |present| try @field(domain_codecs, domain).encode(memory, present) else null;
            }
            return try @field(domain_codecs, domain).encode(memory, value);
        }

        fn decodeOne(self: *Self, comptime entity: []const u8, result: anytype) Error!?Model.Row(entity) {
            if (result.rows.len > 1) return error.UnexpectedRowCount;
            const rows = try self.decodeRows(entity, result);
            return if (rows.len == 0) null else rows[0];
        }

        fn decodeValue(self: *Self, comptime domain: []const u8, text: []const u8) Error!DomainType(domain, "codec") {
            // Incluso un codec que presta su entrada debe sobrevivir a
            // result.deinit(): la copia pertenece a la sesión.
            const owned_text = try self.allocator().dupe(u8, text);
            return @field(domain_codecs, domain).decode(self.allocator(), owned_text) catch |err| switch (err) {
                error.OutOfMemory => error.OutOfMemory,
                error.InvalidValue => error.InvalidStoredRow,
            };
        }

        fn decodeRows(self: *Self, comptime entity: []const u8, result: anytype) Error![]Model.Row(entity) {
            const Row = Model.Row(entity);
            const names = @typeInfo(Row).@"struct".field_names;
            if (result.columns.len != names.len) return error.InvalidStoredRow;
            var indexes: [names.len]usize = undefined;
            inline for (names, 0..) |name, field_index| {
                var found: ?usize = null;
                for (result.columns, 0..) |column, column_index| {
                    if (std.mem.eql(u8, name, column)) {
                        if (found != null) return error.InvalidStoredRow;
                        found = column_index;
                    }
                }
                indexes[field_index] = found orelse return error.InvalidStoredRow;
            }
            const rows = try self.allocator().alloc(Row, result.rows.len);
            for (result.rows, rows) |cells, *row| {
                if (cells.len != names.len) return error.InvalidStoredRow;
                inline for (names, 0..) |name, i| {
                    const Field = @FieldType(Row, name);
                    if (cells[indexes[i]]) |text| {
                        const domain = @field(@field(Model.info, entity).fields, name).type;
                        @field(row, name) = try self.decodeValue(domain, text);
                    } else if (@typeInfo(Field) == .optional) {
                        @field(row, name) = null;
                    } else return error.InvalidStoredRow;
                }
            }
            return rows;
        }
    };
}
