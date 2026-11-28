//! Suites locales y con servicios externos conectadas al mismo grafo de módulos.
//! Las integraciones son ramas separadas: test-local no necesita libpq, Docker,
//! PostgreSQL ni Liquibase. Cada helper declara una parte del grafo.

const std = @import("std");
const Modules = @import("modules.zig").Modules;
const fixtures = @import("test_fixtures.zig");
const AidaArtifacts = fixtures.Aida;

pub fn addSteps(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    modules: Modules,
    liquibase_bin: []const u8,
) void {
    const aida = fixtures.createAida(b, target, optimize, modules);
    const unit = addUnitTests(b, target, optimize, modules, aida);
    addCompileErrors(b, target, optimize, modules, aida, unit);
    const launcher = addLauncherTests(b, aida);
    addLocalTests(b, target, optimize, modules, unit.all, launcher);
    addPostgresTests(b, target, optimize, modules, aida, liquibase_bin);
}

const UnitSteps = struct { all: *std.Build.Step, model: *std.Build.Step, rest_extension: *std.Build.Step, transactions: *std.Build.Step, typed_postgres: *std.Build.Step };

// addTest declara la compilación de tests; addRunArtifact agrega su ejecución.
// Este helper comparte esa mecánica; cada suite declara sus imports explícitos.
fn addTestRun(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    source: []const u8,
    imports: []const std.Build.Module.Import,
) *std.Build.Step.Run {
    const tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path(source),
        .target = target,
        .optimize = optimize,
        .imports = imports,
    }) });
    return b.addRunArtifact(tests);
}

fn addUnitTests(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, modules: Modules, aida: AidaArtifacts) UnitSteps {
    const run_tests = addTestRun(b, target, optimize, "test/aida_test.zig", &.{
        .{ .name = "zigma", .module = modules.zigma },
        .{ .name = "aida", .module = aida.modules.contract },
    });

    const model_test_step = b.step("test-model", "Test normalized contract metadata and generated model types");
    const aida_system = b.createModule(.{
        .root_source_file = b.path("examples/aida/src/system.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "contract", .module = aida.modules.contract }},
    });
    const run_entity_tests = addTestRun(b, target, optimize, "test/concrete_entity_test.zig", &.{
        .{ .name = "zigma", .module = modules.zigma },
        .{ .name = "aida", .module = aida.modules.contract },
        .{ .name = "aida_system", .module = aida_system },
    });
    model_test_step.dependOn(&run_entity_tests.step);
    for ([_][]const u8{
        "model_nullability_test.zig",
        "system_model_test.zig",
        "model_consumers_test.zig",
    }) |file| {
        const run_model_tests = addTestRun(b, target, optimize, b.fmt("test/{s}", .{file}), &.{
            .{ .name = "zigma", .module = modules.zigma },
            .{ .name = "aida", .module = aida.modules.contract },
            .{ .name = "aida_postgres", .module = aida.modules.postgres },
            .{ .name = "zigma_rest", .module = modules.rest },
            .{ .name = "zigma_postgres_ddl", .module = modules.postgres_ddl },
            .{ .name = "zigma_postgres_migrations", .module = modules.postgres_migrations },
            .{ .name = "zigma_postgres_crud", .module = modules.postgres_crud },
        });
        model_test_step.dependOn(&run_model_tests.step);
    }

    const run_postgres_ddl_tests = addTestRun(b, target, optimize, "test/postgres_ddl_test.zig", &.{
        .{ .name = "zigma", .module = modules.zigma },
        .{ .name = "aida", .module = aida.modules.contract },
        .{ .name = "zigma_postgres_ddl", .module = modules.postgres_ddl },
    });

    const run_postgres_executor_ddl_tests = addTestRun(b, target, optimize, "test/postgres_executor_ddl_test.zig", &.{
        .{ .name = "zigma", .module = modules.zigma },
        .{ .name = "aida", .module = aida.modules.contract },
        .{ .name = "zigma_postgres_ddl", .module = modules.postgres_ddl },
        .{ .name = "zigma_postgres_executor_ddl", .module = modules.postgres_executor_ddl },
    });

    const run_postgres_migrations_tests = addTestRun(b, target, optimize, "test/postgres_migrations_test.zig", &.{
        .{ .name = "zigma", .module = modules.zigma },
        .{ .name = "aida", .module = aida.modules.contract },
        .{ .name = "zigma_postgres_ddl", .module = modules.postgres_ddl },
        .{ .name = "zigma_postgres_migrations", .module = modules.postgres_migrations },
    });

    const run_postgres_migration_tool_tests = addTestRun(b, target, optimize, "src/postgres/migrations/tools/postgres_migration_tool.zig", &.{
        .{ .name = "application_postgres", .module = aida.modules.postgres },
        .{ .name = "zigma_postgres_migrations", .module = modules.postgres_migrations },
    });

    const run_liquibase_runner_tests = addTestRun(b, target, optimize, "test/liquibase_runner_test.zig", &.{
        .{ .name = "zigma_liquibase_runner", .module = modules.liquibase_runner },
    });
    inline for (.{
        "LIQUIBASE_BIN",
        "LIQUIBASE_CHANGELOG",
        "LIQUIBASE_PASSWORD",
        "LIQUIBASE_SCHEMA",
        "LIQUIBASE_URL",
        "LIQUIBASE_USERNAME",
    }) |application_variable| {
        run_liquibase_runner_tests.setEnvironmentVariable(application_variable, "must-not-reach-liquibase");
    }

    const run_rest_tests = addTestRun(b, target, optimize, "test/rest_test.zig", &.{
        .{ .name = "zigma", .module = modules.zigma },
        .{ .name = "zigma_rest", .module = modules.rest },
    });

    const extension = b.step("test-rest-extension", "Probar políticas CRUD y composición de acciones propias");
    const run_extension = addTestRun(b, target, optimize, "test/rest_extension_test.zig", &.{
        .{ .name = "zigma", .module = modules.zigma },
        .{ .name = "zigma_rest", .module = modules.rest },
    });
    extension.dependOn(&run_extension.step);
    const transactions = b.step("test-transaction", "Probar aislamiento, reintentos, confirmación y propiedad de transacciones");
    const run_transactions = addTestRun(b, target, optimize, "test/postgres_transaction_test.zig", &.{
        .{ .name = "zigma_postgres_crud", .module = modules.postgres_crud },
    });
    transactions.dependOn(&run_transactions.step);
    const run_transaction_options = addTestRun(b, target, optimize, "test/postgres_transaction_options_test.zig", &.{
        .{ .name = "zigma_postgres_crud", .module = modules.postgres_crud },
    });
    transactions.dependOn(&run_transaction_options.step);

    const run_typed_validation_tests = addTestRun(b, target, optimize, "test/typed_business_validation_test.zig", &.{
        .{ .name = "zigma", .module = modules.zigma },
        .{ .name = "zigma_rest", .module = modules.rest },
        .{ .name = "aida", .module = aida.modules.contract },
        .{ .name = "aida_rest", .module = aida.modules.rest },
    });

    const run_postgres_crud_tests = addTestRun(b, target, optimize, "test/postgres_crud_test.zig", &.{
        .{ .name = "zigma", .module = modules.zigma },
        .{ .name = "zigma_rest", .module = modules.rest },
        .{ .name = "zigma_postgres_crud", .module = modules.postgres_crud },
    });

    const typed_postgres = b.step("test-postgres-typed", "Probar CRUD tipado, SQL propio, bloqueos y transacciones");
    for ([_][]const u8{ "postgres_typed_test.zig", "postgres_typed_crud_test.zig", "postgres_typed_query_test.zig", "postgres_typed_transaction_test.zig" }) |file| {
        const run_typed_postgres = addTestRun(b, target, optimize, b.fmt("test/{s}", .{file}), &.{
            .{ .name = "zigma", .module = modules.zigma },
            .{ .name = "zigma_postgres_crud", .module = modules.postgres_crud },
        });
        typed_postgres.dependOn(&run_typed_postgres.step);
    }

    const run_context_tests = addTestRun(b, target, optimize, "test/validation_context_test.zig", &.{
        .{ .name = "zigma", .module = modules.zigma },
        .{ .name = "zigma_rest", .module = modules.rest },
    });

    const run_json_tests = addTestRun(b, target, optimize, "test/json_test.zig", &.{
        .{ .name = "zigma", .module = modules.zigma },
        .{ .name = "aida", .module = aida.modules.contract },
        .{ .name = "zigma_json", .module = modules.json },
    });
    const run_json_model_tests = addTestRun(b, target, optimize, "test/json_model_test.zig", &.{
        .{ .name = "zigma", .module = modules.zigma },
        .{ .name = "aida", .module = aida.modules.contract },
        .{ .name = "zigma_json", .module = modules.json },
    });
    const test_json_step = b.step("test-json", "Probar serialización JSON y catálogo del modelo normalizado");
    test_json_step.dependOn(&run_json_tests.step);
    test_json_step.dependOn(&run_json_model_tests.step);

    const test_step = b.step("test", "Run tests (runtime and expected compile errors)");
    test_step.dependOn(model_test_step);
    test_step.dependOn(&run_tests.step);
    test_step.dependOn(test_json_step);
    test_step.dependOn(&run_postgres_ddl_tests.step);
    test_step.dependOn(&run_postgres_executor_ddl_tests.step);
    test_step.dependOn(&run_postgres_migrations_tests.step);
    test_step.dependOn(&run_postgres_migration_tool_tests.step);
    test_step.dependOn(&run_liquibase_runner_tests.step);
    test_step.dependOn(&run_rest_tests.step);
    test_step.dependOn(extension);
    test_step.dependOn(transactions);
    test_step.dependOn(&run_typed_validation_tests.step);
    test_step.dependOn(&run_postgres_crud_tests.step);
    test_step.dependOn(typed_postgres);
    test_step.dependOn(&run_context_tests.step);
    // El consumidor es dueño de sus suites y del snapshot aceptado.
    const aida_tests = b.addSystemCommand(&.{ b.graph.zig_exe, "build", "test" });
    aida_tests.setCwd(b.path("examples/aida"));
    aida_tests.addArg(b.fmt("-Dtarget={s}", .{target.query.zigTriple(b.allocator) catch @panic("OOM")}));
    aida_tests.addArg(b.fmt("-Doptimize={s}", .{@tagName(optimize)}));
    aida_tests.has_side_effects = true;
    test_step.dependOn(&aida_tests.step);

    return .{ .all = test_step, .model = model_test_step, .rest_extension = extension, .transactions = transactions, .typed_postgres = typed_postgres };
}

fn addLauncherTests(b: *std.Build, aida: AidaArtifacts) *std.Build.Step {
    const test_aida_launcher = b.addSystemCommand(&.{"python3"});
    test_aida_launcher.addFileArg(b.path("test/integration/run_launcher_test.py"));
    test_aida_launcher.addArtifactArg(aida.launcher);
    const test_aida_launcher_step = b.step("test-aida-launcher", "Probar arranque, configuración y cierre conjunto (Python 3; sin PostgreSQL)");
    test_aida_launcher_step.dependOn(&test_aida_launcher.step);
    return test_aida_launcher_step;
}

fn addMigrationToolTests(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, modules: Modules) *std.Build.Step {
    const run = b.addSystemCommand(&.{"python3"});
    run.addFileArg(b.path("test/integration/run_migration_tool_test.py"));
    inline for (.{ false, true }) |extended| {
        const options = b.addOptions();
        options.addOption(bool, "extended", extended);
        const application_postgres = b.createModule(.{
            .root_source_file = b.path("test/integration/migration_application.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "zigma", .module = modules.zigma },
                .{ .name = "zigma_postgres_ddl", .module = modules.postgres_ddl },
                .{ .name = "zigma_postgres_migrations", .module = modules.postgres_migrations },
                .{ .name = "fixture_options", .module = options.createModule() },
            },
        });
        const tool = b.addExecutable(.{
            .name = if (extended) "extended-consumer-migration-tool" else "base-consumer-migration-tool",
            .root_module = b.createModule(.{
                .root_source_file = b.path("src/postgres/migrations/tools/postgres_migration_tool.zig"),
                .target = target,
                .optimize = optimize,
                .imports = &.{
                    .{ .name = "application_postgres", .module = application_postgres },
                    .{ .name = "zigma_postgres_migrations", .module = modules.postgres_migrations },
                },
            }),
        });
        run.addArtifactArg(tool);
    }
    run.has_side_effects = true;
    const step = b.step("test-migration-tool", "Test migration files with an independent consumer (Python 3; no PostgreSQL)");
    step.dependOn(&run.step);
    const consumer = b.addSystemCommand(&.{"python3"});
    consumer.addFileArg(b.path("test/integration/run_migration_consumer_test.py"));
    consumer.addArg(b.graph.zig_exe);
    consumer.has_side_effects = true;
    step.dependOn(&consumer.step);
    const acceptor = b.addExecutable(.{
        .name = "test-migration-acceptor",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/postgres/migrations/tools/accept_migration.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const acceptance = b.addSystemCommand(&.{"python3"});
    acceptance.addFileArg(b.path("test/integration/run_accept_migration_test.py"));
    acceptance.addArtifactArg(acceptor);
    acceptance.has_side_effects = true;
    step.dependOn(&acceptance.step);
    return step;
}

fn addLocalTests(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, modules: Modules, unit_tests: *std.Build.Step, launcher_tests: *std.Build.Step) void {
    // Reutiliza las suites del consumidor sin duplicar sus módulos ni fixtures.
    const test_aida_consumer = b.addSystemCommand(&.{ b.graph.zig_exe, "build", "test-frontend" });
    test_aida_consumer.setCwd(b.path("examples/aida"));
    test_aida_consumer.has_side_effects = true;
    const test_local_step = b.step("test-local", "Probar Zig, frontend, transporte HTTP y lanzador (Node y Python; sin PostgreSQL)");
    test_local_step.dependOn(unit_tests);
    test_local_step.dependOn(launcher_tests);
    test_local_step.dependOn(addMigrationToolTests(b, target, optimize, modules));
    const runtime_consumer = b.addSystemCommand(&.{"python3"});
    runtime_consumer.addFileArg(b.path("test/integration/run_runtime_consumer_test.py"));
    runtime_consumer.addArg(b.graph.zig_exe);
    runtime_consumer.has_side_effects = true;
    const runtime_test_step = b.step("test-runtime", "Test the shared launcher and build API with an independent consumer");
    runtime_test_step.dependOn(&runtime_consumer.step);
    test_local_step.dependOn(runtime_test_step);
    test_local_step.dependOn(&test_aida_consumer.step);
    const test_build_commands = b.addSystemCommand(&.{"python3"});
    test_build_commands.addFileArg(b.path("test/integration/build_commands_test.py"));
    test_build_commands.addArg(b.graph.zig_exe);
    test_local_step.dependOn(&test_build_commands.step);
    const context_server = b.addExecutable(.{
        .name = "context-test-server",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/integration/context_server.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "zigma_rest", .module = modules.rest },
                .{ .name = "zigma_std_http", .module = modules.std_http },
            },
        }),
    });
    const context_test = b.addSystemCommand(&.{"python3"});
    context_test.addFileArg(b.path("test/integration/run_context_test.py"));
    context_test.addArtifactArg(context_server);
    test_local_step.dependOn(&context_test.step);
}

fn addPostgresTests(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, modules: Modules, aida: AidaArtifacts, liquibase_bin: []const u8) void {
    const postgres_integration_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/postgres_integration_test.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "zigma", .module = modules.zigma },
                .{ .name = "aida", .module = aida.modules.contract },
                .{ .name = "zigma_postgres_ddl", .module = modules.postgres_ddl },
                .{ .name = "zigma_postgres_executor_ddl", .module = modules.postgres_executor_ddl },
                .{ .name = "zigma_postgres_libpq", .module = modules.postgres_libpq },
                .{ .name = "zigma_postgres_crud", .module = modules.postgres_crud },
            },
        }),
    });

    const postgres_bootstrap = b.addExecutable(.{
        .name = "postgres-bootstrap",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/integration/postgres_bootstrap.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "aida", .module = aida.modules.contract },
                .{ .name = "aida_postgres", .module = aida.modules.postgres },
                .{ .name = "zigma_postgres_ddl", .module = modules.postgres_ddl },
                .{ .name = "zigma_postgres_executor_ddl", .module = modules.postgres_executor_ddl },
                .{ .name = "zigma_postgres_libpq", .module = modules.postgres_libpq },
                .{ .name = "aida_schema_guard", .module = aida.schema_guard.root_module },
            },
        }),
    });
    const rest_integration_server = b.addExecutable(.{
        .name = "rest-integration-server",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/integration/rest_server.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "aida", .module = aida.modules.contract },
                .{ .name = "aida_rest", .module = aida.modules.rest },
                .{ .name = "zigma_postgres_crud", .module = modules.postgres_crud },
                .{ .name = "zigma_postgres_libpq", .module = modules.postgres_libpq },
                .{ .name = "zigma_std_http", .module = modules.std_http },
            },
        }),
    });

    const run_postgres_integration = b.addSystemCommand(&.{"sh"});
    run_postgres_integration.addFileArg(b.path("test/integration/run_postgres.sh"));
    run_postgres_integration.addArtifactArg(postgres_integration_tests);
    run_postgres_integration.addArtifactArg(postgres_bootstrap);
    run_postgres_integration.addArtifactArg(aida.schema_validator);

    const postgres_test_step = b.step("test-postgres", "Run integration tests against disposable PostgreSQL");
    postgres_test_step.dependOn(&run_postgres_integration.step);

    const run_rest_postgres_integration = b.addSystemCommand(&.{"sh"});
    run_rest_postgres_integration.addFileArg(b.path("test/integration/run_rest_postgres.sh"));
    run_rest_postgres_integration.addArtifactArg(postgres_bootstrap);
    run_rest_postgres_integration.addArtifactArg(rest_integration_server);
    const rest_postgres_test_step = b.step(
        "test-rest-postgres",
        "Run generated REST CRUD tests against disposable PostgreSQL",
    );
    rest_postgres_test_step.dependOn(&run_rest_postgres_integration.step);

    const runtime_backend = b.addSystemCommand(&.{"python3"});
    runtime_backend.addFileArg(b.path("test/integration/run_runtime_consumer_test.py"));
    runtime_backend.addArg(b.graph.zig_exe);
    runtime_backend.addArg("--with-libpq");
    inline for (.{
        .{ "libpq-prefix", modules.libpq_prefix },
        .{ "libpq-include", modules.libpq_include },
        .{ "libpq-lib", modules.libpq_lib },
    }) |option| {
        if (option[1]) |value|
            runtime_backend.addArg(b.fmt("--{s}={s}", .{ option[0], value }));
    }
    runtime_backend.addArg("RuntimeConsumerTest.test_backend_guard_and_migration_failure");
    runtime_backend.has_side_effects = true;
    const runtime_backend_step = b.step("test-runtime-backend", "Test the shared PostgreSQL entry and migration ordering (requires libpq)");
    runtime_backend_step.dependOn(&runtime_backend.step);
    rest_postgres_test_step.dependOn(runtime_backend_step);

    const aida_classpath = b.addSystemCommand(&.{ b.graph.zig_exe, "build", "test-classpath" });
    aida_classpath.setCwd(b.path("examples/aida"));
    inline for (.{
        .{ "libpq-prefix", modules.libpq_prefix },
        .{ "libpq-include", modules.libpq_include },
        .{ "libpq-lib", modules.libpq_lib },
    }) |option| {
        if (option[1]) |value|
            aida_classpath.addArg(b.fmt("-D{s}={s}", .{ option[0], value }));
    }
    aida_classpath.has_side_effects = true;
    const aida_classpath_step = b.step("test-aida-classpath", "Test AIDA JDBC discovery from different directories (requires libpq)");
    aida_classpath_step.dependOn(&aida_classpath.step);
    rest_postgres_test_step.dependOn(aida_classpath_step);

    const run_migration_tests = b.addSystemCommand(&.{"sh"});
    run_migration_tests.addFileArg(b.path("test/integration/run_migrations.sh"));
    run_migration_tests.addArtifactArg(aida.schema_validator);
    run_migration_tests.addArtifactArg(aida.migration_applier);
    run_migration_tests.addArg(liquibase_bin);
    run_migration_tests.addDirectoryArg(b.path("examples/aida"));
    const migration_test_step = b.step("test-migrations", "Run Liquibase migration tests against disposable PostgreSQL");
    migration_test_step.dependOn(&run_migration_tests.step);
    const consumer_acceptance = b.addSystemCommand(&.{"python3"});
    consumer_acceptance.addFileArg(b.path("test/integration/run_migration_consumer_test.py"));
    consumer_acceptance.addArg(b.graph.zig_exe);
    consumer_acceptance.addArg("--liquibase");
    consumer_acceptance.addArg(liquibase_bin);
    inline for (.{
        .{ "libpq-prefix", modules.libpq_prefix },
        .{ "libpq-include", modules.libpq_include },
        .{ "libpq-lib", modules.libpq_lib },
    }) |option| {
        if (option[1]) |value|
            consumer_acceptance.addArg(b.fmt("--{s}={s}", .{ option[0], value }));
    }
    consumer_acceptance.addArg("MigrationConsumerBuildTest.test_acceptance_rejects_wrong_sql_then_accepts_consumer_history");
    consumer_acceptance.has_side_effects = true;
    migration_test_step.dependOn(&consumer_acceptance.step);
    const runtime_integration = b.addSystemCommand(&.{"python3"});
    runtime_integration.addFileArg(b.path("test/integration/run_runtime_consumer_test.py"));
    runtime_integration.addArg(b.graph.zig_exe);
    runtime_integration.addArgs(&.{ "--liquibase", liquibase_bin });
    inline for (.{
        .{ "libpq-prefix", modules.libpq_prefix },
        .{ "libpq-include", modules.libpq_include },
        .{ "libpq-lib", modules.libpq_lib },
    }) |option| {
        if (option[1]) |value|
            runtime_integration.addArg(b.fmt("--{s}={s}", .{ option[0], value }));
    }
    runtime_integration.addArg("RuntimeConsumerTest.test_real_migrations_frontend_and_persistent_crud");
    runtime_integration.has_side_effects = true;
    migration_test_step.dependOn(&runtime_integration.step);
}

fn addCompileErrors(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, modules: Modules, aida: AidaArtifacts, steps: UnitSteps) void {
    for (compile_error_cases ++ model_compile_error_cases ++ entity_compile_error_cases ++ extension_compile_error_cases ++ transaction_compile_error_cases ++ typed_postgres_compile_error_cases) |case| {
        const case_obj = b.addObject(.{
            .name = case.file[0 .. case.file.len - 4],
            .root_module = b.createModule(.{
                .root_source_file = b.path(b.fmt("test/compile_errors/{s}", .{case.file})),
                .target = target,
                .optimize = optimize,
                .imports = &.{
                    .{ .name = "zigma", .module = modules.zigma },
                    .{ .name = "aida", .module = aida.modules.contract },
                    .{ .name = "zigma_postgres_ddl", .module = modules.postgres_ddl },
                    .{ .name = "zigma_postgres_migrations", .module = modules.postgres_migrations },
                    .{ .name = "zigma_rest", .module = modules.rest },
                    .{ .name = "zigma_postgres_crud", .module = modules.postgres_crud },
                },
            }),
        });
        case_obj.expect_errors = .{ .contains = case.expected };
        steps.all.dependOn(&case_obj.step);
        for (extension_compile_error_cases) |extension_case| {
            if (std.mem.eql(u8, case.file, extension_case.file)) steps.rest_extension.dependOn(&case_obj.step);
        }
        for (transaction_compile_error_cases) |transaction_case| {
            if (std.mem.eql(u8, case.file, transaction_case.file)) steps.transactions.dependOn(&case_obj.step);
        }
        for (typed_postgres_compile_error_cases) |typed_case| {
            if (std.mem.eql(u8, case.file, typed_case.file)) steps.typed_postgres.dependOn(&case_obj.step);
        }
        for (model_compile_error_cases ++ entity_compile_error_cases) |model_case| {
            if (std.mem.eql(u8, case.file, model_case.file))
                steps.model.dependOn(&case_obj.step);
        }
    }
}

/// El error debe estar EN la expresión marcada de este fragmento: su ruta,
/// tal como la imprime el compilador, debe iniciar la línea del error. Se usa
/// para mensajes nativos cuyo final no es estable (puede incluir el nombre
/// interno de un struct anónimo) y no admite una comparación literal. El
/// separador es el del sistema anfitrión (`/` en POSIX, `\` en Windows), como
/// lo imprime el compilador, para que los casos funcionen en ambos sistemas.
/// Es una constante comptime: toda la ruta se concatena en compilación.
fn at(comptime file: []const u8) []const u8 {
    const sep = std.fs.path.sep_str;
    return std.fmt.comptimePrint("test{s}compile_errors{s}{s}:/?/", .{ sep, sep, file });
}

/// Casos de error de compilación esperado: cada archivo de test/compile_errors
/// debe FALLAR al compilar con el error indicado (ver Step.Compile.expect_errors).
/// La comparación es por línea: un string sin comodín debe ser el FINAL de una
/// línea de error. Con /?/, el texto anterior debe iniciar la línea y el posterior
/// debe terminarla. Solo el primer /?/ es un comodín; no hay expresiones regulares:
/// esas dos formas son todo el vocabulario. Para los mensajes del framework,
/// que controlamos y por eso son estables, se usa el mensaje completo; para los
/// nativos se usa `at` (ver arriba).
const CompileErrorCase = struct { file: []const u8, expected: []const u8 };

// Los casos nativos comprueban antes la existencia del método en el fixture:
// un error de API ausente no satisface el rechazo del literal o llamada inválida.
// El sufijo exige el error concreto para no aceptar una nota "called at comptime".
const typed_postgres_compile_error_cases = [_]CompileErrorCase{
    .{ .file = "typed_transaction_zero_attempts.zig", .expected = "transaction options: max_attempts must be at least 1" },
    .{ .file = "typed_transaction_retry_read_committed.zig", .expected = "transaction options: retries require explicit serializable isolation" },
    .{ .file = "typed_get_missing_key.zig", .expected = at("typed_get_missing_key.zig") ++ "error: missing struct field: item_id" },
    .{ .file = "typed_insert_missing_field.zig", .expected = at("typed_insert_missing_field.zig") ++ "error: missing struct field: label" },
    .{ .file = "typed_delete_wrong_key.zig", .expected = at("typed_delete_wrong_key.zig") ++ "error: expected type 'i64', found '*const [6:0]u8'" },
    .{ .file = "typed_lock_outside_transaction.zig", .expected = "typed repository: getForUpdate requires a transaction" },
    .{ .file = "typed_query_unknown_entity.zig", .expected = "system: unknown entity 'missing'" },
    .{ .file = "typed_param_unknown_domain.zig", .expected = "PostgreSQL parameter: unknown domain type 'missing'" },
    .{ .file = "typed_query_unsupported_parameter.zig", .expected = "PostgreSQL parameter: unsupported value type" },
};

// Los errores por API ausente no satisfacen estos rechazos del contrato.
const transaction_compile_error_cases = [_]CompileErrorCase{
    .{ .file = "transaction_zero_attempts.zig", .expected = "transaction options: max_attempts must be at least 1" },
    .{ .file = "transaction_retry_read_committed.zig", .expected = "transaction options: retries require explicit serializable isolation" },
    .{ .file = "transaction_retry_default_isolation.zig", .expected = "transaction options: retries require explicit serializable isolation" },
    .{ .file = "transaction_unknown_option.zig", .expected = at("transaction_unknown_option.zig") },
    .{ .file = "transaction_unknown_isolation.zig", .expected = at("transaction_unknown_isolation.zig") },
};

// Rechazos de la API de entidades concretas. Un error por API ausente no
// satisface estos diagnósticos; el caso nativo exige la ubicación del literal.
const entity_compile_error_cases = [_]CompileErrorCase{
    // entityDefinition valida en la declaración; el registro resuelve los destinos de FK.
    .{ .file = "entity_definition_not_struct.zig", .expected = "an entity definition must be a struct like .{ .pk = ..., .fields = ... }" },
    .{ .file = "entity_definition_missing_fields.zig", .expected = "an entity definition needs 'fields'" },
    .{ .file = "entity_definition_missing_pk.zig", .expected = "an entity definition needs 'pk'" },
    .{ .file = "entity_definition_unknown_property.zig", .expected = "entity definition: unknown property 'extra'" },
    .{ .file = "entity_definition_invalid_domain.zig", .expected = "type 'unused': must be a TypeDef (like zigma.TypeDef{ .Type = i64 })" },
    .{ .file = "entity_definition_optional_domain.zig", .expected = "type 'optional_integer': domain types must be non-optional; use field 'nullable'" },
    .{ .file = "entity_definition_unknown_domain.zig", .expected = "field 'id': unknown type 'missing'" },
    .{ .file = "entity_definition_field_missing_type.zig", .expected = "field 'id': missing 'type'" },
    .{ .file = "entity_definition_field_unknown_property.zig", .expected = "field 'id': unknown property 'colour'" },
    .{ .file = "entity_definition_field_invalid_nullable.zig", .expected = "field 'id': 'nullable' must be a bool" },
    .{ .file = "entity_definition_invalid_pk.zig", .expected = "pk field 'missing' is not a field of the entity" },
    .{ .file = "entity_definition_invalid_uk.zig", .expected = "uk 'by_code': uk field 'missing' is not a field of the entity" },
    .{ .file = "entity_definition_fk_source_list.zig", .expected = "fk 'parent': source field 'missing' is not a field of the entity" },
    .{ .file = "entity_definition_fk_source_map.zig", .expected = "fk 'parent': source field 'missing' is not a field of the entity" },
    .{ .file = "entity_definition_fk_invalid_target.zig", .expected = "fk 'parent': 'entity' must be the name of the target entity" },
    .{ .file = "entity_definition_rule_unknown_field.zig", .expected = "rule 'display': field 'missing' is not a field of the entity" },
    .{ .file = "entity_definition_rule_duplicate_field.zig", .expected = "rule 'display': duplicate field 'id'" },
    .{ .file = "entity_definition_rule_invalid_fields.zig", .expected = "rule 'display': 'fields' must be a list of field names" },
    .{ .file = "entity_definition_registry_unknown_target.zig", .expected = "entity 'items', fk 'parent': unknown target entity 'missing'" },
    .{ .file = "entity_definition_registry_partial_key.zig", .expected = "entity 'items', fk 'parent': target fields do not match the complete pk nor any uk of entity 'parents'" },
    .{ .file = "entity_registry_not_struct.zig", .expected = "entity registrations must be a struct keyed by entity name" },
    .{ .file = "entity_registration_not_struct.zig", .expected = "entity 'items': registration must be a struct with 'Type' and 'definition'" },
    .{ .file = "entity_registration_missing_type.zig", .expected = "entity 'items': registration is missing 'Type'" },
    .{ .file = "entity_registration_missing_definition.zig", .expected = "entity 'items': registration is missing 'definition'" },
    .{ .file = "entity_registration_invalid_type.zig", .expected = "entity 'items': registration 'Type' must be a Zig type" },
    .{ .file = "entity_registration_unknown_property.zig", .expected = "entity 'items': unknown registration property 'extra'" },
    .{ .file = "entity_registration_invalid_definition.zig", .expected = "an entity definition must be a struct like .{ .pk = ..., .fields = ... }" },
    .{ .file = "framework_registration_unchecked.zig", .expected = "entity 'items': registration is missing 'Type'" },
    .{ .file = "framework_entity_type_identity.zig", .expected = "entity 'items': registered Type does not match Entity(type_defs, definition)" },
    .{ .file = "framework_entity_changed_nullability.zig", .expected = "entity 'items': registered Type does not match Entity(type_defs, definition)" },
    .{ .file = "framework_entity_changed_domain.zig", .expected = "entity 'items': registered Type does not match Entity(type_defs, definition)" },
    .{ .file = "concrete_entity_unknown_domain.zig", .expected = "field 'id': unknown type 'missing'" },
    .{ .file = "concrete_entity_optional_domain.zig", .expected = "type 'optional_integer': domain types must be non-optional; use field 'nullable'" },
    .{ .file = "concrete_entity_missing_required.zig", .expected = "missing struct field: label" },
    .{ .file = "concrete_entity_missing_nullable.zig", .expected = "missing struct field: note" },
    .{ .file = "concrete_entity_null_pk.zig", .expected = "expected type 'i64', found '@TypeOf(null)'" },
    .{ .file = "concrete_entity_wrong_value.zig", .expected = "expected type 'i64', found 'bool'" },
    .{ .file = "concrete_entity_unknown_field.zig", .expected = at("concrete_entity_unknown_field.zig") },
    .{ .file = "concrete_entity_invalid_pk.zig", .expected = "pk field 'missing' is not a field of the entity" },
    .{ .file = "concrete_entity_invalid_rule.zig", .expected = "rule 'display': field 'missing' is not a field of the entity" },
    .{ .file = "framework_registration_invalid_fk.zig", .expected = "entity 'items', fk 'parent': unknown target entity 'missing'" },
    .{ .file = "concrete_entity_ddl_cycle.zig", .expected = "PostgreSQL DDL: foreign key cycle involving entity 'lefts' cannot be generated with inline constraints" },
};

const extension_compile_error_cases = [_]CompileErrorCase{
    .{ .file = "rest_policy_unknown_option.zig", .expected = "REST API options: unknown property 'method'" },
    .{ .file = "rest_policy_unknown_entity.zig", .expected = "REST method policy 'missing': unknown entity" },
    .{ .file = "rest_policy_duplicate_method.zig", .expected = "REST method policy 'things': duplicate method GET" },
    .{ .file = "rest_extension_prefix_collision.zig", .expected = "REST extension prefix '/api/things': overlaps a CRUD route" },
    .{ .file = "rest_extension_context_mismatch.zig", .expected = "REST composition: incompatible validation contexts" },
};

const compile_error_cases = [_]CompileErrorCase{
    .{ .file = "types_not_a_typedef.zig", .expected = "type 'text': must be a TypeDef (like zigma.TypeDef{ .Type = i64 })" },
    .{ .file = "types_extra_property.zig", .expected = "type 'fecha': must be a TypeDef (like zigma.TypeDef{ .Type = i64 })" },
    .{ .file = "record_unknown_type.zig", .expected = "unknown type 'inexistente'" },
    .{ .file = "record_unknown_property.zig", .expected = "unknown property 'colour'" },
    .{ .file = "record_is_name_false.zig", .expected = "is_name only admits true in a definition (false is the default)" },
    .{ .file = "instance_wrong_value_type.zig", .expected = "expected type '?i64', found '*const [6:0]u8'" },
    .{ .file = "instance_unknown_field.zig", .expected = at("instance_unknown_field.zig") },
    .{ .file = "entity_pk_not_in_fields.zig", .expected = "pk field 'inexistente' is not a field of the entity" },
    .{ .file = "entity_pk_partially_wrong.zig", .expected = "pk field 'inexistente' is not a field of the entity" },
    .{ .file = "entity_fk_source_not_in_fields_list.zig", .expected = "source field 'inexistente' is not a field of the entity" },
    .{ .file = "entity_fk_source_not_in_fields_map.zig", .expected = "source field 'inexistente' is not a field of the entity" },
    .{ .file = "entity_uk_not_in_fields.zig", .expected = "uk field 'inexistente' is not a field of the entity" },
    .{ .file = "extract_pk_no_field.zig", .expected = at("extract_pk_no_field.zig") },
    .{ .file = "system_fk_unknown_entity.zig", .expected = "unknown target entity 'inexistentes'" },
    .{ .file = "system_fk_partial_pk.zig", .expected = "target fields do not match the complete pk nor any uk of entity 'franjas'" },
    .{ .file = "info_fks_no_array_form.zig", .expected = at("info_fks_no_array_form.zig") },
    .{ .file = "postgres_ddl_mapping_missing.zig", .expected = "entity 'clases', field 'fecha': missing PostgreSQL type mapping for domain type 'fecha'" },
    .{ .file = "postgres_ddl_mapping_invalid.zig", .expected = "PostgreSQL type mapping 'text': 'sql_type' must be a non-empty string" },
    .{ .file = "postgres_ddl_unknown_table.zig", .expected = "PostgreSQL DDL: unknown entity 'inexistentes'" },
    .{ .file = "postgres_ddl_identifier_too_long.zig", .expected = "PostgreSQL identifier 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' exceeds 63 bytes" },
    .{ .file = "postgres_ddl_fk_cycle.zig", .expected = "PostgreSQL DDL: foreign key cycle involving entity 'lefts' cannot be generated with inline constraints" },
    .{ .file = "postgres_migrations_snapshot_stale.zig", .expected = "PostgreSQL schema differs from db/schema.snapshot.json; run 'zig build migration'" },
    .{ .file = "rest_codec_missing.zig", .expected = "entity 'events', field 'when': missing REST codec for domain type 'fecha'" },
    .{ .file = "rest_codec_invalid.zig", .expected = "REST codec 'text': must be a zigma_rest.Codec" },
    .{ .file = "rest_business_validator_unknown_entity.zig", .expected = "REST business validator 'missing': unknown entity" },
    .{ .file = "rest_business_validator_invalid.zig", .expected = "REST business validator 'things': must be a zigma_rest.BusinessValidator(Model.Row(\"things\"), Context)" },
    .{ .file = "rest_typed_validator_wrong_entity_type.zig", .expected = "REST business validator 'things': must be a zigma_rest.BusinessValidator(Model.Row(\"things\"), Context)" },
    .{ .file = "rest_typed_validator_manual_row.zig", .expected = "REST business validator 'things': must be a zigma_rest.BusinessValidator(Model.Row(\"things\"), Context)" },
    .{ .file = "rest_typed_validator_wrong_input.zig", .expected = at("rest_typed_validator_wrong_input.zig") },
    .{ .file = "rest_typed_validator_wrong_return.zig", .expected = at("rest_typed_validator_wrong_return.zig") },
    .{ .file = "rest_validator_mixed_context.zig", .expected = "REST business validator 'seconds': validation context must match other validators" },
    .{ .file = "rest_validator_wrong_context_signature.zig", .expected = "REST business validator 'firsts': must be a zigma_rest.BusinessValidator(Model.Row(\"firsts\"), Context)" },
    .{ .file = "rest_validator_context_wrong_row.zig", .expected = "REST business validator 'firsts': must be a zigma_rest.BusinessValidator(Model.Row(\"firsts\"), Context)" },
};

// Los tests de contrato de la primera etapa también tienen el paso `test-model`.
// Se compara el diagnóstico esperado para que un fallo de compilación ajeno al
// caso no haga pasar un test de rechazo mientras falta implementar la nueva API.
const model_compile_error_cases = [_]CompileErrorCase{
    .{ .file = "types_optional_domain.zig", .expected = "type 'optional_integer': domain types must be non-optional; use field 'nullable'" },
    .{ .file = "record_optional_domain.zig", .expected = "type 'optional_integer': domain types must be non-optional; use field 'nullable'" },
    .{ .file = "system_optional_domain.zig", .expected = "type 'optional_integer': domain types must be non-optional; use field 'nullable'" },
    .{ .file = "system_row_unknown_entity.zig", .expected = "system: unknown entity 'missing'" },
    .{ .file = "system_rule_unknown_field.zig", .expected = "rule 'display': field 'missing' is not a field of the entity" },
    .{ .file = "system_rule_duplicate_field.zig", .expected = "rule 'display': duplicate field 'note'" },
    .{ .file = "entity_rules_invalid.zig", .expected = "entity definition: 'rules' must be a struct of rule definitions" },
    .{ .file = "entity_rule_invalid.zig", .expected = "rule 'display': must be a struct with a 'fields' list" },
    .{ .file = "entity_rule_missing_fields.zig", .expected = "rule 'display': missing 'fields'" },
    .{ .file = "entity_rule_invalid_fields.zig", .expected = "rule 'display': 'fields' must be a list of field names" },
    .{ .file = "entity_rule_unknown_property.zig", .expected = "rule 'display': unknown property 'field'" },
    .{ .file = "system_row_missing_nullable.zig", .expected = "missing struct field: note" },
    .{ .file = "system_patch_required_null.zig", .expected = "expected type 'bool', found '@TypeOf(null)'" },
};
