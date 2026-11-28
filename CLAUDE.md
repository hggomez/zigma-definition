# zigma-definition

Port a Zig del módulo `system-design` (TypeScript): la parte descriptiva del framework
SSOTIGAD (Single Source Of Truth Implies Good Application Design). Provee el vocabulario
para describir sistemas (tipos de dominio, entidades, campos, pks, uks, fks) de modo que
generadores automáticos puedan derivar tablas, endpoints, pantallas, serializadores y
validadores. El núcleo `zigma` (`src/core/zigma.zig`) cubre **solo la parte
descriptiva** y no importa generadores. JSON, HTTP, frontend WASM y la generación y
ejecución PostgreSQL viven en módulos independientes que consumen el contrato.

La referencia semántica es el repo `system-design` (hermano de este): la convención
Def/Info, los nombres ya elegidos y las decisiones de diseño están documentados en su
CLAUDE.md y valen acá, adaptados al lenguaje.

## Forma de trabajo

* Avanzamos de a pasos chicos, guiados por el programador. Acordar antes de programar.
* Enfoque TDD: primero el test que muestra el problema. Mostrar los rojos y **esperar la
  revisión del programador antes de corregir**.
* Los tests deben ser fuertes: además de los positivos, los rechazos se prueban como
  casos de "no compila" (ver abajo), el equivalente de los `@ts-expect-error` del repo
  TypeScript.
* Código e identificadores en inglés (los nombres de dominio del ejemplo aida quedan en
  castellano, igual que en el repo TypeScript). Este archivo y los planes, en castellano.

## Estructura

`AGENTS.md` contiene el mapa de consulta por tarea.

* `README.md`: guía de uso, arranque de AIDA, migraciones y tests.
* `DOCS.md`: referencia del contrato, arquitectura y APIs del framework.
* `docs/`: guías de build, ejecución del ejemplo, frontend, vocabulario, validadores REST tipados y bindings de reglas pendientes.
* `src/core/zigma.zig`: entrada pública del descriptor y modelo normalizado (módulo
  `zigma`). Reexporta `records.zig` (dominios, campos y records), `entities.zig`
  (definiciones validadas con `entityDefinition`, tipos concretos `Entity`, claves,
  relaciones y reglas declaradas) y `model.zig`
  (`Framework`, registro de tipos y tipos derivados).
  `names.zig` contiene los helpers internos de nombres. El núcleo no conoce ningún
  sistema concreto ni importa generadores; `docs/zigma.md` explica cómo recorrerlo.
* `src/json.zig`: catálogo basado en `Model`, serialización con `std.json` y parsing
  de celdas (módulo `zigma_json`); no conoce REST ni PostgreSQL.
* `src/frontend/`: cliente WASM genérico que consume el mismo contrato `system`.
* `src/rest/api.zig`: entrada pública de `zigma_rest`, rutas y coordinación CRUD.
  Reexporta los tipos compartidos de `types.zig`, los codecs de `codecs.zig` y el registro
  de validadores de `validation.zig`, que convierte filas textuales a entidades concretas
  antes de llamar a la lógica de negocio. Delega parsing a `request.zig` y respuestas a
  `response.zig`; estos archivos no conocen sockets ni conexiones PostgreSQL.
* `src/rest/std_http.zig`: servidor secuencial de referencia (módulo `zigma_std_http`).
* `src/postgres/ddl.zig`: generación comptime del DDL inicial (módulo
  `zigma_postgres_ddl`).
* `src/postgres/executor_ddl.zig`: ejecución transaccional independiente del driver (módulo
  `zigma_postgres_executor_ddl`).
* `src/postgres/libpq.zig`: adaptador bloqueante opcional sobre `libpq` (módulo
  `zigma_postgres_libpq`).
* `src/postgres/crud.zig`: SQL CRUD parametrizado derivado de entidades (módulo
  `zigma_postgres_crud`).
* `src/postgres/migrations/schema.zig`: entrada pública del módulo `zigma_postgres_migrations`.
  Reexporta `snapshot.zig` (modelo canónico, parsing y hashes), `diff.zig` (comparación y
  nombres) y `draft.zig` (SQL Liquibase y bloqueos). Estos archivos no conocen filesystem,
  procesos ni conexiones; los helpers estructurales compartidos viven en `snapshot.zig`.
* `src/postgres/migrations/liquibase_runner.zig`: startup versionado mediante el CLI externo (módulo
  `zigma_liquibase_runner`); credenciales solo por ambiente.
* `examples/aida/src/aida.zig`: contrato del sistema de alumnos (módulo `aida`), compartido
  por los ejemplos y usado como fixture de tests.
* `examples/aida/`: app de ejemplo que depende del paquete; `src/system.zig` expone el
  contrato para el frontend WASM que compone `build.zig`.
* `examples/supermercado/`: consumidor con ocho entidades, frontend genérico, CRUD
  protegido y servicio transaccional de caja. `src/rest.zig` compone políticas y acciones;
  `domain_rest.zig` conserva codecs y validadores; `cashier_http.zig`, `cashier.zig` y
  `cashier_calendar.zig` separan HTTP, casos de uso y calendario. Caja recibe una sesión
  tipada del framework; `postgres.zig` declara sus codecs de persistencia.
  Caja/publicación usan SERIALIZABLE con tres intentos mediante transactionOptions.
  Apertura/publicación ordenan versiones con un bloqueo breve; la apertura lee ambos
  historiales para detectar cortes obsoletos mediante SSI. Cada carrito usa bloqueo
  de fila para cambios/cierre; agotar 40001 produce HTTP 503 transaction_conflict.
  `db/changes/000002_cashier_ids.sql` instala secuencias respetando IDs existentes;
  el baseline original se conserva y un init nuevo incluye también las secuencias.
  `test` reúne 72 pruebas Zig, cuatro rechazos y schema; `test-cashier-typed` agrupa
  los 25 casos de sesiones tipadas y reintentos. `test-local` agrega Node y
  Python. `test-cashier-postgres` ejecuta 29 escenarios reales con dos backends y Docker.
  La pantalla de caja, la cancelación pública y el pago externo quedan para después.
* `src/rest/compose.zig`: `ComposeApi` combina CRUD con un prefijo de acciones; contextos
  compatibles, límites compartidos y sin redispatch. `ApiWithOptions` en `api.zig`
  controla métodos por entidad y publica la política en `Route.methods`.
* `src/postgres/transaction.zig`: módulo `zigma_postgres_transaction`, reexportado por
  CRUD; `withTransaction` conserva un intento, `withTransactionOptions` elige el
  aislamiento y reintenta únicamente PostgresError/40001 con serializable explícito.
  `max_attempts` incluye el primero; un rollback fallido impide reintentar. libpq
  comparte `IsolationLevel` y expone `beginWithIsolation` sin alterar la sesión.
* `examples/aida/src/postgres.zig`: mappings y proyección PostgreSQL compartida de AIDA.
* `examples/aida/src/rest.zig`: codecs y validadores de negocio de AIDA para REST.
* `src/runtime/launcher.zig`: lanzador genérico para macOS/Linux; sirve el frontend,
  espera la API después de las migraciones y cierra ambos con Ctrl+C. No requiere Python.
* `src/server.zig`: servidor compartido con libpq y Liquibase; recibe
  `contract.Model`, `application_rest.Api` y `schema_guard`.
* `test/integration/postgres_bootstrap.zig`: auxiliar de las integraciones DDL/REST que
  usa los mappings PostgreSQL de AIDA; no tiene comando público de arranque.
* `examples/aida/db/`: snapshot aceptado, baseline/changesets inmutables y directorio
  del único draft de AIDA. Sus comandos se invocan desde `examples/aida/`.
* `src/postgres/migrations/tools/postgres_migration_tool.zig`: workflow de init/check/draft/accept-files.
  Recibe `application_postgres` (`schema_snapshot` + `baseline_ddl`), igual que el validador.
* `src/postgres/migrations/tools/schema_guard.zig`: compara en comptime el snapshot deseado del consumidor
  con su archivo aceptado, inyectado por el build; no conoce AIDA ni su Model.
* `src/postgres/migrations/tools/apply_migrations.zig`: aplica el historial aceptado y termina sin iniciar HTTP;
  se ejecuta mediante `zig build apply-migrations` y también desde `test-migrations`.
* `src/postgres/migrations/tools/postgres_schema_validator.zig`: comparación SSOT↔`pg_catalog` en un schema esperado
  temporal; se usa al aceptar migraciones y en las integraciones PostgreSQL.
* `src/postgres/migrations/tools/accept_migration.zig`: coordina Docker, Liquibase, validación
  y aceptación sin shell en macOS/Linux. Limpia procesos y recursos ante SIGINT/SIGTERM;
  `ZIGMA_MIGRATION_STARTUP_TIMEOUT` limita el arranque de PostgreSQL (120 segundos por defecto).
  `test/integration/run_accept_migration_test.py` lo prueba con procesos simulados.
* `build.zig`: opciones generales, conexiones del grafo y API pública del build.
* `build/modules.zig`: módulos del framework e imports compartidos; configuración de libpq.
  No registra módulos de aplicaciones concretas.
* `build/app.zig`: implementación de `addApp` / `addAppFromDep`, reexportadas por la raíz.
  Compilan e instalan el frontend WASM para consumidores como `examples/aida/`;
  el `build()` de la librería no instala esa app.
* `examples/aida/build.zig` y `build/application.zig`: build completo del consumidor.
  Usan `addAppFromDep`, `addMigrationsFromDep` y `addRuntimeFromDep` mediante
  `zigma_definition`; instalan frontend, backend y lanzador en el build por defecto.
  `run`, `run-backend`, `check`, `check-backend` y migraciones pertenecen al ejemplo.
* `examples/aida/build/modules.zig`: módulos nativos privados compartidos por aplicación y tests.
* `examples/aida/build/tests.zig`: suites propias, tres rechazos de Cargo, schema, frontend
  y classpath. `examples/aida/test/` y sus fixtures forman parte del paquete AIDA.
* `build/test_fixtures.zig`: módulos privados de AIDA y herramientas de las suites.
  No importa el build del ejemplo ni registra comandos de aplicación. El build
  por defecto del framework funciona sin `examples/` ni snapshot aceptado.
* `build/runtime.zig`: `addRuntime` / `addRuntimeFromDep`; declara backend, lanzador
  y ejecuciones por separado. El consumidor elige comandos e instalación.
* `build/migrations.zig`: `addMigrations` / `addMigrationsFromDep`, composición reutilizable
  de herramientas, guard y comandos; cada aplicación conserva su historial `db/`.
* `build/tests.zig`: suites locales, integraciones y casos esperados de no-compila.
  `docs/build.md` explica módulos, artefactos, ejecución y dependencias para leer el grafo.
* `test/*_test.zig`: pruebas de comportamiento (runtime y asserts comptime), incluidos
  el contrato del framework con AIDA como fixture, JSON, modelo normalizado, REST y PostgreSQL.
  Las reglas de AIDA, Fecha, codecs y referencias propias viven en `examples/aida/test/`.
* `test/compile_errors/*.zig`: fragmentos que **deben fallar** la compilación; `build/tests.zig`
  los compila con `expect_errors` (el paso tiene éxito solo si el error coincide) y los
  cuelga del step `test`. La lista de casos con su mensaje esperado está en `build/tests.zig`.

## Comprobaciones

* `zig build test-local`: agrega la suite `test`, el lanzador, los nombres públicos de
  comandos, consumidores independientes, transporte HTTP y `test-frontend`. Requiere Node y
  Python; no requiere libpq ni servicios.
* `zig build test-runtime`: paquete consumidor sin AIDA; migraciones y lanzador sin libpq.
* `zig build test-runtime-backend -Dlibpq-prefix=...`: guard, contexto void y fallo de
  migración antes de conectar; incluido en `test-rest-postgres`.
* `zig build test-json`: serialización y catálogo del modelo; incluye escaping y buffers.
* Desde `examples/aida/`, `zig build test` prueba dominio, REST, schema y rechazos sin servicios.
  `zig build test-local` agrega el frontend; `test-classpath -Dlibpq-prefix=...` prueba JDBC.
  El `test` raíz delega al consumidor una sola vez, conservando target y optimización.
* Desde `examples/aida/`, `zig build test-frontend`: catálogo, nulabilidad, controles
  escalares y protocolo del WASM compilado; requiere Node.
* Desde `examples/aida/`, `zig build check -Dlibpq-prefix=...`: compila backend real y frontend sin ejecutarlos.
* `zig build test-aida-launcher`: prueba el arranque y cierre conjunto con procesos simulados
  (Python 3); desde `examples/aida/`, `zig build run -Dlibpq-prefix=...` inicia la aplicación configurada.
* `zig build test`: suite de runtime, asserts comptime, casos de no-compila y comprobación
  del snapshot aceptado. Las integraciones con servicios externos se ejecutan por separado.
* `zig build test-model`: pruebas del modelo normalizado y sus consumidores, incluidos
  los rechazos de compilación correspondientes.
* `zig build test-postgres -Dlibpq-prefix=...` levanta un PostgreSQL descartable con Docker
  y prueba la ejecución real; queda separado para que la suite normal no requiera servicios.
* `zig build test-migrations -Dlibpq-prefix=... -Dliquibase-bin=...` fija Liquibase 5.0.4 y
  PostgreSQL 18.4, y prueba el historial aceptado, idempotencia, migraciones manuales,
  rollback y checksum; también verifica rechazo y aceptación de drafts desde un
  paquete consumidor independiente. Además prueba el runtime genérico con Liquibase,
  frontend, CRUD persistente y reinicio contra una base descartable.
* `zig build test-rest-postgres -Dlibpq-prefix=...` prueba el CRUD generado end-to-end con
  `std.http`, libpq y PostgreSQL descartable, incluidos CORS, escaping, nulabilidad
  y fechas mediante `test/integration/rest_values_http.py`.
* `python3 test/integration/build_commands_test.py`: comprueba los nombres públicos del
  build, el empaquetado real de AIDA y la ejecución y propagación de fallos de sus suites.
  No inicia aplicaciones ni aplica migraciones.

## Decisiones de diseño

* Las definiciones son valores comptime anónimos (structs literales). `zigma.record`
  valida una definición de campos y `zigma.entityDefinition(type_defs, definition)`
  valida dominios, campos y restricciones locales de una entidad. Ambos cumplen el papel
  de `satisfies`: devuelven el valor sin cambiarlo y conservan su tipo literal exacto
  (qué propiedades están presentes), sin completar defaults ni imponer PK no-null.
* Preferir `entityDefinition(type_defs, .{ .fields = .{...}, .pk = ... })` cuando los
  campos solo se usan en esa entidad. `merge` y `extractPk` pueden componer `.fields`
  directamente. Declarar un `record` separado cuando se reutilizan sus campos o cuando
  describe datos independientes de una entidad. AIDA conserva `docente` y `materia`
  para componer `asignacion`, y los records independientes `cargo` y `asignacion`;
  las demás entidades de AIDA y las ocho de Supermercado usan campos inline.
* Criterio DevXP: los controles se agregan si ayudan al que define un sistema con la
  librería a encontrar antes el problema, en el lugar donde está el error. Por eso
  `defineTypes(.{...})` valida la colección de tipos en el punto de declaración (acepta
  `zigma.TypeDef{...}` o la forma anónima estructuralmente igual); sin eso, una colección
  malformada recién fallaría donde se usa por primera vez. `anytype` acá es genericidad
  (los chequeos son comptime), no un `any`: Zig no permite declarar la cota del genérico
  en la firma, la cota se impone con estos chequeos.
* De la definición se derivan los tipos estáticos con funciones comptime
  (`Entity`, `RecordInstanceType`, `RecordInfoOf`, etc.): los campos se escriben una sola vez.
  `Entity(type_defs, definition)` reutiliza la validación de `entityDefinition` y devuelve
  un struct de datos sin defaults ni metadatos. Sigue aceptando definiciones literales
  sin pasar antes por `entityDefinition`; ese helper permite validarlas al declararlas.
  El registro asocia nombres plurales con `.Type` y `.definition`; `Framework` comprueba
  la identidad exacta y `Model.Row` devuelve el tipo registrado. Records y definiciones
  siguen siendo valores descriptivos; `Model.info` no contiene tipos Zig.
* Def → Info: `completeRecord` / `completeEntity` explicitan todos los defaults
  (`is_name: false`, `nullable: true`, label derivado del nombre con `_`→espacio,
  fks siempre en forma de mapa origen→destino, pk deduplicada).
* Las fks referencian la entidad destino **por nombre** (string): serializable y permite
  fks circulares y reflexivas. Chequeo local en `entityDefinition`, reutilizado por
  `Entity` (campos origen, pk, uks y dependencias de reglas); chequeo global en
  `defineEntities` (entidad destino existe, campos destino son su pk completa o una de
  sus uks). Los errores son `@compileError` con mensajes diseñados.
* En vez del spread de TypeScript: `zigma.merge(.{a, b})` para records y colecciones de
  tipos (dedup por nombre, gana el último, orden de primera aparición) y
  `zigma.mergePk(.{pk1, pk2})` para pks (dedup preservando orden). La concatenación con
  duplicados (`a.pk ++ b.pk`) también sirve como pk: `completeEntity` la deduplica.
* En el flujo versionado, las entidades son estado deseado y `db/schema.snapshot.json` es
  el último estado aceptado. Un mismatch falla el build. Los drafts llevan hashes SHA-256
  de ambos extremos; operaciones riesgosas quedan como `ZIGMA-BLOCKER` y nunca se infieren
  `CASCADE`, renames ni casts. Solo la reproducción en PostgreSQL y la igualdad de catálogo
  permiten mover el draft a `db/changes/` y reemplazar atómicamente el snapshot.

## Zig: versión y particularidades

* Compila con Zig 0.17.0-dev (ver `minimum_zig_version` en `build.zig.zon`). Esta versión
  tiene la API nueva de reflexión: `std.lang.Type` (arrays paralelos `field_names` /
  `field_types` / `field_attrs`), builtins `@Struct` y `@Tuple` en lugar de `@Type`,
  y `std.testing` sin `expectEqual`/`expectEqualDeep` (usar `expect` y
  `expectEqualStrings`). Ante dudas de API, la fuente de verdad es la std de la
  instalación local de zig.
* La palabra clave `comptime` en un scope ya comptime es **error** ("redundant
  comptime"). Como casi todo acá se usa tanto desde scope comptime (defs a nivel
  contenedor) como runtime (tests), no se puede usar `comptime` dentro de las funciones
  del framework. El truco usado: una const a nivel de contenedor de un struct generado
  (`PkMerge(pks).names`, `FkSources(fk).names`, `LabelHolder(name).label`) siempre se
  evalúa en scope comptime y su acceso es comptime-known también en contexto runtime.
* El matching de `expect_errors = .{ .contains = ... }` es **por línea**: el texto debe
  ser el final de alguna línea de error, o con el comodín `/?/` prefijo y sufijo de la
  línea. Solo el **primer** `/?/` de la línea es comodín y no hay regex: esas dos formas
  son todo el vocabulario. Para errores del framework se usa el mensaje completo; para
  errores nativos del compilador (cuyo final no es estable) el `expected` se escribe
  `at("fragmento.zig")`, que concatena en comptime el path del fragmento como prefijo con
  el separador del host (`std.fs.path.sep_str`: `\` en Windows, `/` en Linux), que es como
  lo imprime el compilador. Así los casos corren igual en cualquiera de los dos.
