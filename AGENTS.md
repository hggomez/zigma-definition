# Agent map

Do not scan the repo. Open only the files listed for the task. Design rules, TDD, and Zig 0.17 notes live in `CLAUDE.md` (always loaded). Human how-tos: `README.md`, `docs/build.md`, `docs/run-example.md`, `docs/frontend.md`. Vocabulary walkthrough (leaves → root): `docs/zigma.md`. Typed REST validators and pending named-rule bindings: `docs/validators.md`.

## Where to look

| Task | Open |
| --- | --- |
| Adopción en una aplicación nueva | `docs/new-application.md`, `build/app.zig`, `build/runtime.zig`, `build/modules.zig`, `build.zig.zon` |
| API pública del núcleo | `src/core/zigma.zig` (reexporta las implementaciones; no importa generadores) |
| Tipos de dominio / records / campos / merge | `src/core/records.zig`, `test/aida_test.zig`, `test/model_nullability_test.zig` |
| `entityDefinition` / PK, UK y FK / metadatos de reglas | `src/core/entities.zig`, `test/concrete_entity_test.zig`, `test/aida_test.zig`, `test/compile_errors/entity_definition_*.zig`, `build/tests.zig` |
| Tipos concretos / registro Type + definition | `src/core/entities.zig`, `src/core/model.zig`, `test/concrete_entity_test.zig`, `test/compile_errors/fixtures/concrete_entities.zig`, `test/integration/concrete_entities_review.md` |
| Framework / Model.info / tipos derivados | `src/core/model.zig`, `test/system_model_test.zig`, `test/model_consumers_test.zig` |
| Helpers internos de nombres | `src/core/names.zig` |
| Example system (records, entities, `Cargo`) | `examples/aida/src/aida.zig` |
| Fecha: calendario, ISO y codecs REST | `examples/aida/src/aida.zig`, `examples/aida/src/fecha_wire.zig`, `examples/aida/test/fecha_test.zig`, `examples/aida/test/fecha_codec_test.zig`, `examples/aida/test/fecha_rest_test.zig`, `examples/aida/test/fixtures/fail_once_allocator.zig`, `test/integration/fecha_validation_review.md` |
| Example application (frontend, backend, migrations, own `build.zig`) | `examples/aida/` |
| Supermercado: MER, tipos y cálculo comercial | `examples/supermercado/README.md`, `examples/supermercado/build.zig`, `examples/supermercado/build.zig.zon`, `examples/supermercado/build/tests.zig`, `examples/supermercado/test/model_test.zig`, `examples/supermercado/test/pricing_test.zig`, `examples/supermercado/test/postgres_test.zig`, `examples/supermercado/test/compile_errors/`, `examples/supermercado/src/supermercado.zig`, `examples/supermercado/src/system.zig`, `examples/supermercado/src/postgres.zig`, `examples/supermercado/src/pricing.zig` |
| Supermercado: composición CRUD, frontend y migraciones | `examples/supermercado/README.md`, `examples/supermercado/build/tests.zig`, `examples/supermercado/build/modules.zig`, `examples/supermercado/build/application.zig`, `examples/supermercado/src/rest.zig`, `examples/supermercado/src/instant.zig`, `examples/supermercado/src/instant_wire.zig`, `examples/supermercado/db/`, `examples/supermercado/test/rest_test.zig`, `examples/supermercado/test/fixtures/validation_repository.zig`, `examples/supermercado/test/integration/frontend_test.mjs`, `examples/supermercado/test/integration/application_test.py` |
| Extensión REST / políticas CRUD / transacciones | `test/rest_extension_test.zig`, `test/postgres_transaction_test.zig`, `test/compile_errors/rest_policy_*.zig`, `test/compile_errors/rest_extension_*.zig`, `test/compile_errors/fixtures/rest_extension.zig`, `build/tests.zig`, `src/rest/api.zig`, `src/rest/types.zig`, `src/rest/compose.zig`, `src/postgres/transaction.zig`, `src/postgres/crud.zig`, `src/postgres/libpq.zig` |
| Aislamiento / reintentos SERIALIZABLE | `src/postgres/transaction.zig`, `src/postgres/libpq.zig`, `src/postgres/crud.zig`, `src/postgres/typed.zig`, `build/modules.zig`, `build/tests.zig`, `test/postgres_transaction_options_test.zig`, `test/postgres_transaction_integration_test.zig`, `test/compile_errors/transaction_*.zig`, `test/compile_errors/fixtures/transaction_options.zig`, `DOCS.md` |
| Supermercado: servicio de caja | `examples/supermercado/README.md`, `examples/supermercado/build/tests.zig`, `examples/supermercado/src/cashier.zig`, `examples/supermercado/src/cashier_calendar.zig`, `examples/supermercado/src/cashier_http.zig`, `examples/supermercado/src/domain_rest.zig`, `examples/supermercado/src/validation_context.zig`, `examples/supermercado/src/cashier_sequences.sql`, `examples/supermercado/db/changes/000002_cashier_ids.sql`, `examples/supermercado/test/cashier_policy_test.zig`, `examples/supermercado/test/cashier_typed_test.zig`, `examples/supermercado/test/cashier_typed_http_test.zig`, `examples/supermercado/test/cashier_error_test.zig`, `examples/supermercado/test/postgres_codec_test.zig`, `examples/supermercado/test/fixtures/typed_cashier.zig`, `examples/supermercado/test/integration/cashier_test.py`, `examples/supermercado/test/integration/application_test.py`, `examples/supermercado/test/rest_test.zig`, `src/server.zig` |
| Positive tests (runtime + comptime asserts) | `test/aida_test.zig` |
| Expected compile failures | `test/compile_errors/<case>.zig` **and** the matching entry in `compile_error_cases` in `build/tests.zig` |
| JSON stringify of record instances / schema | `src/json.zig` + `test/json_test.zig` (+ `test/tiny_system.zig` for the non-aida contract) |
| Catálogo basado en Model / nulabilidad / pruebas WASM | `test/json_model_test.zig`, `test/integration/run_frontend_test.mjs`, `test/integration/frontend_review.md`, `examples/aida/build.zig` |
| WASM page | `src/frontend/main.zig`, `src/frontend/main.js`, `src/frontend/index.html` |
| Typed REST validators and pending named-rule bindings | `docs/validators.md` |
| Consumer widgets | `examples/aida/src/widgets.js` (optional `widgets_js` on `addAppFromDep`) |
| Consumer page title | optional `title` on `addApp` / `addAppFromDep`; generated `title.js` |
| CRUD HTTP con PostgreSQL / CORS y valores | `test/integration/run_rest_postgres.sh`, `test/integration/rest_values_http.py`, `test/integration/docente_age_http.py` |
| API REST / routing / secuencia CRUD | `src/rest/api.zig`, `src/rest/types.zig`, `test/rest_test.zig` |
| Entrada y salida REST / codecs | `src/rest/request.zig`, `src/rest/response.zig`, `src/rest/codecs.zig`, `test/rest_test.zig` |
| Validadores REST actuales | `src/rest/validation.zig`, `examples/aida/src/rest.zig`, `examples/aida/test/aida_rest_test.zig`, `test/rest_test.zig`, `test/typed_business_validation_test.zig`, `test/fixtures/validation_repository.zig` |
| Edad de docente / contexto por solicitud | `examples/aida/src/aida.zig`, `examples/aida/src/validation_context.zig`, `examples/aida/src/rest.zig`, `src/rest/validation.zig`, `src/rest/std_http.zig`, `examples/aida/test/docente_age_test.zig`, `examples/aida/test/docente_age_rest_test.zig`, `test/validation_context_test.zig`, `examples/aida/test/validation_context_test.zig`, `test/integration/context_server.zig`, `test/integration/run_context_test.py`, `test/integration/docente_age_http.py` |
| Lanzador compartido / arranque conjunto de AIDA | `src/runtime/launcher.zig`, `test/integration/run_launcher_test.py`, `examples/aida/build/application.zig`, `src/frontend/api_config.js` |
| Runtime de un consumidor / `addRuntimeFromDep` | `build/runtime.zig`, `src/server.zig`, `test/integration/runtime_consumer_build.zig`, `test/integration/runtime_contract.zig`, `test/integration/runtime_rest.zig`, `test/integration/runtime_postgres.zig`, `test/integration/run_runtime_consumer_test.py` |
| AIDA PostgreSQL y aplicación del historial | `examples/aida/src/postgres.zig`, `src/server.zig`, `examples/aida/db/`, `src/postgres/migrations/tools/apply_migrations.zig`, `test/integration/run_migrations.sh` |
| API de migraciones / snapshot canónico | `src/postgres/migrations/schema.zig`, `src/postgres/migrations/snapshot.zig` |
| Diff, nombres y drafts SQL de migraciones | `src/postgres/migrations/diff.zig`, `src/postgres/migrations/draft.zig`, `test/postgres_migrations_test.zig` |
| Bootstrap exclusivo de integraciones / comandos públicos | `test/integration/postgres_bootstrap.zig`, `test/integration/build_commands_test.py`, `build/tests.zig`, `examples/aida/build/application.zig` |
| Entrada del build / módulos publicados / libpq | `build.zig`, `build/modules.zig`, `docs/build.md` |
| Composición y módulos del ejemplo AIDA | `examples/aida/build/application.zig`, `build.zig`, `build/tests.zig`, `test/integration/build_commands_test.py`, `examples/aida/test/integration/run_classpath_test.py` |
| `addApp`, `addAppFromDep`, frontend del consumidor | `build/app.zig`, `examples/aida/build.zig` |
| Migraciones para aplicaciones consumidoras / contrato `application_postgres` | `build/migrations.zig`, `src/postgres/migrations/tools/schema_guard.zig`, `src/postgres/migrations/tools/postgres_migration_tool.zig`, `src/postgres/migrations/tools/postgres_schema_validator.zig`, `src/postgres/migrations/tools/apply_migrations.zig`, `docs/new-application.md`, `test/integration/migration_application.zig`, `test/integration/migration_consumer_build.zig`, `test/integration/run_migration_tool_test.py`, `test/integration/run_migration_consumer_test.py` |
| Tests propios de AIDA / publicación y delegación | `examples/aida/build/tests.zig`, `examples/aida/build/modules.zig`, `examples/aida/test/`, `examples/aida/build.zig.zon`, `test/integration/build_commands_test.py` |
| Grafo de tests locales e integraciones / fixtures privados | `build/tests.zig`, `build/test_fixtures.zig` |
| Aceptación de migraciones / procesos, señales y limpieza | `src/postgres/migrations/tools/accept_migration.zig`, `test/integration/run_accept_migration_test.py`, `build/migrations.zig` |
| Package name, zig version, published paths | `build.zig.zon` |

`src/core/zigma.zig` does not know any concrete system. `src/frontend/` imports `zigma`, `zigma_json` and an injected `system` module (`type_defs` + `entity_defs`). `examples/aida/src/aida.zig` is the vocabulary fixture; `examples/aida/` is a consumer package (`src/system.zig` + `build.zig`) that depends on this framework. Domain names in aida stay in Spanish; framework identifiers are English.

## Public API (`src/core/zigma.zig`)

Buscar estos nombres en su implementación; `zigma.zig` conserva la entrada pública.
Los helpers compartidos entre archivos del núcleo no se reexportan.

| Nombre | Implementación en `src/core/` | Responsabilidad |
| --- | --- | --- |
| `TypeDef` / `common_type_defs` | `records.zig` | Tipo de dominio no opcional; tipos base `text`, `integer`, `boolean` |
| `defineTypes` | `records.zig` | Valida la colección de tipos en su declaración |
| `record` | `records.zig` | Valida una definición de campos y conserva su tipo literal; record reutilizable o independiente de una entidad |
| `RecordInstanceType` | `records.zig` | Instancia con `T` o `?T` según el record, sin restricciones de entidad |
| `RecordInfoOf` / `completeRecord` | `records.zig` | Def → Info; explicita defaults de campos |
| `FieldInfo` | `records.zig` | Forma normalizada de un campo |
| `merge` / `Merged` | `records.zig` | Combina structs: gana el último valor; orden de primera aparición |
| `entityDefinition` | `entities.zig` | Valida dominios, campos y restricciones locales en la declaración; conserva el valor y su tipo literal sin normalizar |
| `Entity` | `entities.zig` | Definición → tipo concreto de fila, con dominios validados y nulabilidad efectiva; independiente de Framework |
| `defineEntities` | `entities.zig` | Valida registros Type + definition y destinos de FK hacia PK o UK completas |
| `extractPk` / `mergePk` | `entities.zig` | Extrae campos PK / combina claves sin duplicados |
| `completeEntity` | `entities.zig` | Normaliza campos, PK no-null, mapas FK y dependencias de reglas |
| `RuleInfo` | `entities.zig` | Dependencias serializables de una regla, sin implementación |
| `Framework` | `model.zig` | Comprueba identidad de tipos registrados; construye `Model.info`, devuelve el tipo en `Row` y genera `Patch`, `Filters` |

Field Def properties: `type` (required, name in `type_defs`), optional `label`, `nullable`, `is_name` (**only `true`**), `description`. Entity Def: required `fields` + `pk`; optional `fks`, `uks`, `rules`. Fk `fields`: name list (same names) or source→target map. Fk target is a **string** entity name. Cada regla declara una lista `fields`; su binding y ejecución automática siguen fuera del núcleo.

Declarar entidades con `entityDefinition(type_defs, .{ .fields = ..., .pk = ... })`.
Preferir campos inline en `.fields` cuando solo pertenecen a esa entidad; la composición
con `merge` y `extractPk` también puede ir directamente ahí. Separar un `record` cuando
se reutilizan sus campos o se necesita una descripción de datos independiente de una entidad.
AIDA conserva `docente` y `materia` porque aportan campos a `asignacion`; `cargo` y
`asignacion` son records independientes. Las demás entidades de AIDA y las ocho de
Supermercado usan campos inline. `record_defs` de AIDA reúne los records separados y
`*_def.fields` para las entidades compactas.

En el caso compartido, `docente` es el record, `docente_def` es la definición validada
con `entityDefinition`, `Docente = Entity(type_defs, docente_def)` es el tipo de datos y
`entity_defs.docentes = .{ .Type = Docente, .definition = docente_def }` es el registro.
`entityDefinition` no completa defaults ni impone la nulabilidad de la PK; eso ocurre
al normalizar la entidad. `Entity` reutiliza su validación local y genera la fila;
`defineEntities` comprueba los destinos de FK con el registro completo.
`Model.Row("docentes") == Docente`. `Model.info` solo contiene metadatos serializables;
los tipos no llevan campos ni declaraciones de metadatos. `extractPk` y `completeEntity`
reciben definiciones. `defineEntity` fue retirado, sin alias.

## Generators

`system` contract for the frontend: `type_defs`, `entity_defs`.

| Module | Root | Role |
| --- | --- | --- |
| `zigma_json` | `src/json.zig` | serializa filas y el catálogo desde Model.info + Model.Row; publica nullable |
| (WASM) | `src/frontend/main.zig` | catalog + typed row builder; import name `system` |

`addApp` is implemented in `build/app.zig` and reexported by `build.zig`. It compiles and installs only the WASM frontend (`wasm32-freestanding`, `.small`). Consumer (see `examples/aida/build.zig`): `@import("zigma_definition").addAppFromDep(b, dep, .{ .system_root, .contract_root, .widgets_js, .title })`. Only `system_root` is required. Optional `title` is installed as generated `title.js` (`document.title`). `App` exposes `frontend`, `frontend_directory`, `frontend_step`.

`contract_root` se inyecta como `@import("contract")` en `system_root`; si se omite,
usa `system_root`. El adaptador REST pertenece al grafo nativo de `addRuntimeFromDep`.
El contrato de AIDA es privado del ejemplo y de los fixtures de tests; el framework
no publica módulos `aida`, `aida_rest` ni `aida_postgres`.

`addMigrationsFromDep(b, dep, .{ .application_postgres, .target, .optimize })` registra
los comandos de migraciones del consumidor. El módulo inyectado `application_postgres`
publica `schema_snapshot` y `baseline_ddl` como strings comptime. El historial `db/`
pertenece al consumidor; `project_root` permite elegir su directorio. El helper devuelve
`schema_guard`, `schema_check`, `migration_tool`, `schema_validator`, `migration_applier`
y `migration_acceptor`.
El guard se conecta explícitamente a los artefactos que se quieran proteger.

El helper `addRuntimeFromDep` recibe módulos compartidos `contract` (`Model`),
`application_rest` (`Api`; `ContextProvider` inicializable con `.io` si el contexto no es
`void`) y `schema_guard`, más el directorio del frontend y `project_root` (contiene `db/`).
Devuelve `backend`, `launcher`, `run_backend` y `run`; no registra comandos ni instala
artefactos automáticamente. `App.frontend_directory` y `App.frontend_step` conectan el
frontend generado. El lanzador usa `ZIGMA_STARTUP_TIMEOUT` y no importa el dominio.

## Tests

`zig build test` ejecuta las suites Zig de contrato, modelo, JSON, REST, PostgreSQL sin
servicios, herramientas de migración y rechazos de compilación; delega los tests de
dominio y del snapshot a `zig build test` de AIDA.
Desde `examples/aida/`, `test` prueba 54 casos de dominio y tres rechazos de Cargo;
`test-local` agrega `test-frontend` y `test-classpath` queda separado porque requiere libpq.
`zig build test-local` agrega el lanzador, los comandos públicos, consumidores independientes,
el transporte HTTP y `test-frontend`; requiere Node y Python, pero no libpq ni servicios externos.

`zig build test-migration-tool` prueba el workflow de archivos y un paquete consumidor
desde cero; también prueba el coordinador de aceptación con procesos simulados, señales
y limpieza. Está incluido en `test-local` y solo necesita Python, sin servicios.

Adding a rejection: new file under `test/compile_errors/`, then a `{ .file, .expected }` in `build/tests.zig`. Matching is **per line**: full framework `@compileError` text, or `at("file.zig")` for unstable native compiler messages. See `CLAUDE.md` for `/?/` wildcards.
Los rechazos específicos de AIDA siguen la misma convención dentro de
`examples/aida/test/compile_errors/` y `examples/aida/build/tests.zig`.

TDD: write the failing test first, show the red, **wait for review before implementing**.

## Demo

The library `zig build` does **not** install the example app. From `examples/aida/`:

```sh
zig build frontend     # solo zig-out/frontend/; sin libpq
zig build test-frontend # Node + compiled WASM
python3 -m http.server 8000 --directory zig-out/frontend
```

Desde ese mismo directorio, `zig build -Dlibpq-prefix=...` instala frontend y binarios;
`zig build run` inicia la aplicación con PostgreSQL, libpq y Liquibase configurados.
El build raíz publica la biblioteca y sus comandos de pruebas.
Details: [docs/run-example.md](docs/run-example.md).

WASM exports: `schema_ptr`, `schema_len`, `input_ptr`, `input_len`, `lengths_ptr`, `json_ptr`, `json_len`, `error_ptr`, `error_len`, `build_row`, `create_row`. JS import: `env.js_send_post`. El frontend arma la página desde el catálogo de entidades y consulta `/api/{entity}`. POST crea filas; PUT envía los campos editables sin PK y usa la query para seleccionar filas; DELETE usa esos mismos filtros. La API compartida determina validaciones y respuestas. El servidor compartido persiste mediante libpq y delega HTTP/CORS a `std_http.serve`.

## Published package

`build.zig.zon` `.paths`: `build.zig`, `build.zig.zon`, `build/`, `src`,
`test/integration`, `README.md`, `DOCS.md`, `LICENSE`.
`examples/`, los tests unitarios y `docs/` no forman parte del paquete; los auxiliares
de integración sí. AIDA es un paquete separado con su propio `build/`, `src/`, `db/` y `test/`.
