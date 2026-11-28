# Build del proyecto

Los comandos del framework se ejecutan desde la raíz; los de AIDA, desde
`examples/aida/`, y los de Supermercado, desde `examples/supermercado/`.
Usá la versión de Zig indicada en
`minimum_zig_version` de `build.zig.zon`.

## Cómo leer el build

Empezá por [build.zig](../build.zig). Su función `build(b)` elige target y optimización,
crea los módulos del framework y conecta las suites de tests. El build completo de
AIDA pertenece a [examples/aida/build.zig](../examples/aida/build.zig).
Las implementaciones están separadas por responsabilidad:

| Archivo | Qué buscar allí |
| --- | --- |
| [build.zig](../build.zig) | Opciones generales, API pública y comportamiento de `zig build` sin argumentos. |
| [build/modules.zig](../build/modules.zig) | Bibliotecas del framework, imports entre módulos y opciones de libpq; no registra AIDA. |
| [build/app.zig](../build/app.zig) | `addApp` / `addAppFromDep`: frontend WASM y archivos estáticos para consumidores. |
| [build/migrations.zig](../build/migrations.zig) | `addMigrations` / `addMigrationsFromDep`: herramientas, guard y comandos de migración del consumidor. |
| [build/runtime.zig](../build/runtime.zig) | `addRuntime` / `addRuntimeFromDep`: backend PostgreSQL y lanzador compartidos. |
| [examples/aida/build/application.zig](../examples/aida/build/application.zig) | Composición de los comandos de AIDA con los helpers de runtime y migraciones. |
| [examples/aida/build/modules.zig](../examples/aida/build/modules.zig) | Contrato, REST y PostgreSQL nativos compartidos por la aplicación y sus tests. |
| [examples/aida/build/tests.zig](../examples/aida/build/tests.zig) | Dominio, codecs, referencias de schema, rechazos de Cargo, frontend y classpath de AIDA. |
| [build/tests.zig](../build/tests.zig) | Suites, integración con servicios y lista de rechazos de compilación esperados. |
| [build/test_fixtures.zig](../build/test_fixtures.zig) | Módulos privados de AIDA y herramientas que necesitan las pruebas; no registra comandos de aplicación. |

`build()` es un programa Zig que **describe un grafo de tareas**. Crear un nodo con
`addExecutable` no inicia el servidor ni compila inmediatamente todo el proyecto.
Después de describir el grafo, Zig ejecuta los nodos necesarios para el comando elegido.

| Concepto | Función dentro del grafo |
| --- | --- |
| `b.createModule(...)` | Describe fuentes, target, optimización e imports de un módulo interno. |
| `b.addModule("zigma", ...)` | Además publica ese módulo para que otro paquete lo obtenga con `.module("zigma")`. |
| `b.addExecutable(...)` / `b.addTest(...)` | Declara la compilación de un ejecutable o una suite de tests. |
| `b.addRunArtifact(exe)` | Declara la ejecución de un artefacto y depende de su compilación. |
| `b.step("nombre", "descripción")` | Crea un comando público, seleccionable con `zig build nombre`. |
| `paso.dependOn(otro)` | Expresa que `otro` debe completarse antes que `paso`. |

Por ejemplo, en `examples/aida/build/application.zig` ambos comandos reutilizan el mismo ejecutable:

```zig
b.step("run-backend", "Iniciar el backend").dependOn(&runtime.run_backend.step);
b.step("check-backend", "Compilar el backend").dependOn(&runtime.backend.step);
```

`run-backend` necesita compilar **y ejecutar** el servidor. `check-backend` solo
depende de su compilación. El orden textual de estas líneas no ordena las tareas:
las dependencias lo hacen; las ramas independientes pueden correr en paralelo.

El paso por defecto de la raíz configura la biblioteca sin comprobar snapshots.
El build por defecto de AIDA instala frontend, backend y lanzador, y comprueba su
snapshot sin conectar a la DB. `test-local` agrega las suites locales, mientras que las integraciones
PostgreSQL pertenecen a ramas separadas. Por eso declarar libpq en `modules.zig` no
obliga a tenerlo instalado para ejecutar los tests locales.

`build/modules.zig` publica únicamente módulos del framework. La composición del
ejemplo crea sus módulos privados usando la dependencia `zigma_definition` y llama
a `addAppFromDep`, `addMigrationsFromDep` y `addRuntimeFromDep`. Las suites del framework
crean sus fixtures por separado; AIDA reutiliza sus módulos nativos en sus pruebas.
`aida`, `aida_rest` y `aida_postgres` no son módulos publicados por la biblioteca.

`zigma_postgres_transaction` publica los helpers transaccionales y el tipo de
aislamiento compartido por CRUD y libpq. Se puede importar sin REST ni libpq;
`zigma_postgres_crud` reexporta su API para consumidores que ya usan el repositorio.

La API tipada también se obtiene de `zigma_postgres_crud`: publica `Codec(T)`,
`defineCodecs`, los codecs comunes y `Repository(Model)`. El método
`repository.typed(allocator, codecs)` crea la sesión. `src/postgres/typed.zig` y
`src/postgres/codecs.zig` son implementaciones internas; el consumidor no necesita
registrar módulos adicionales para ellas. Usar la sesión con un driver de pruebas
no requiere libpq. La referencia está en
[Repositorio PostgreSQL tipado](../DOCS.md#repositorio-postgresql-tipado).

`Modules` y `Artifacts` agrupan referencias a nodos ya creados para reutilizarlos.
Los archivos de `build/` son auxiliares del programa de build; no son nuevos módulos
runtime del framework. La API pública sigue en `build.zig`, incluido `addAppFromDep`.
El backend nativo y el frontend WASM conservan grafos de módulos separados porque
usan targets distintos.

Las rutas también conservan su dueño: `b.path("src/...")` se refiere al paquete que
posee `b`, aunque la función esté escrita en `build/app.zig`. `dep.path("src/...")`
se refiere al paquete de la dependencia. `build/` está incluido en los archivos
publicados de `build.zig.zon` para que estos helpers estén disponibles fuera del repo.
En el build del ejemplo, `b.path` apunta a AIDA y `dep.path` al framework.
Frontend, backend y migraciones se componen en un mismo grafo, sin un segundo
`zig build` para generar el frontend.

## Default build (the library)

```sh
zig build
```

Exporta módulos sin comprobar el snapshot ni compilar AIDA. Funciona también si
el paquete no contiene `examples/`.
Los generadores permiten que un consumidor componga su build con `addAppFromDep`.

## Tests

```sh
zig build test-local # todas las suites locales; requiere Node y Python
```

`test-local` ejecuta la suite Zig `test`, las pruebas del lanzador y de los comandos del
build, consumidores independientes, transporte HTTP y `test-frontend` en AIDA.
El `test` raíz delega las pruebas propias de AIDA a su comando `test`, con el mismo
target y optimización. Las suites genéricas conservan sus fixtures en la raíz.
Usa el mismo compilador; el frontend siempre usa WASM y optimización `.small`. No requiere libpq,
Docker, PostgreSQL ni Liquibase, y propaga cualquier fallo.

También incluye `test-migration-tool`: prueba el workflow de archivos con un inventario
independiente y crea un paquete temporal que usa `addMigrationsFromDep` desde cero.
Comprueba inicialización, borradores, hashes, bloqueos y el guard de compilación;
la invocación de Liquibase se sustituye por un ejecutable de prueba en esta suite local.
También ejecuta el coordinador Zig de aceptación con Docker, Liquibase y validador
simulados: comprueba el orden de aceptación, rutas con espacios, ejecución sin utilidades
de shell, timeout, interrupciones y limpieza. Las fuentes viven en
`src/postgres/migrations/tools/` y se distribuyen dentro de `src`.

`test-runtime` crea otro paquete independiente y prueba `addRuntimeFromDep`, el
lanzador y la inicialización de su historial sin libpq. `test-runtime-backend` requiere
libpq, comprueba el guard y los fallos de migración y se incluye en `test-rest-postgres`.
`test-aida-classpath` también requiere libpq y está incluido en `test-rest-postgres`:
delega al comando `test-classpath` del ejemplo, cuya suite vive en
`examples/aida/test/integration/run_classpath_test.py`.
Usa Liquibase simulado para comprobar la detección de JAR desde distintos directorios,
las rutas con espacios, la prioridad del classpath explícito y cambios de drivers
sin limpiar cachés. No necesita Java, Liquibase ni una base de datos.
`test-migrations` también arranca el runtime genérico con Liquibase y PostgreSQL reales,
verifica frontend, CRUD persistente e idempotencia al reiniciar solo el backend.

Los pasos específicos siguen disponibles: `test` conserva las suites Zig de contrato,
modelo, JSON, REST, PostgreSQL sin servicios, migraciones, rechazos de compilación y
snapshot; `test-model` y `test-json` ejecutan subconjuntos. Ninguno de esos tres requiere
Node o Python. Las integraciones `test-postgres`, `test-rest-postgres` y `test-migrations`
son separadas y usan PostgreSQL descartable; la última también requiere Liquibase.
`test-migrations` incluye la aceptación desde un paquete independiente: rechaza SQL
que produce un catálogo incorrecto, conserva su historial y luego acepta el draft
corregido. El caso usa un directorio de historial propio, con espacios en su ruta.

### Pruebas de persistencia y sesiones tipadas

Los comandos siguientes permiten ejecutar cada frontera por separado. Los nombres
se resuelven en el paquete desde el cual se invoca `zig build`:

| Directorio | Comando | Cobertura | Requisitos adicionales |
| --- | --- | --- | --- |
| Raíz | `zig build test-model` | Tipos derivados y contrato del modelo, con rechazos de compilación. | Ninguno. |
| Raíz | `zig build test-postgres-typed` | Lectura y CRUD tipados, PK compuesta, codecs, SQL propio, memoria, bloqueos, transacciones y rechazos de compilación. | Ninguno; usa drivers de prueba. |
| Raíz | `zig build test-transaction` | Helpers sobre conexiones, aislamiento, reintentos y opciones rechazadas al compilar. | Ninguno; usa conexiones de prueba. |
| Raíz | `zig build test-postgres -Dlibpq-prefix=...` | SQL y transacciones contra PostgreSQL descartable. | Docker y libpq. |
| Raíz | `zig build test-rest-postgres -Dlibpq-prefix=...` | Contrato CRUD HTTP y valores persistidos, además de checks del runtime. | Docker, libpq y Python. |
| `examples/supermercado/` | `zig build test-cashier-typed` | Integración de la sesión con codecs, caja, publicación y errores HTTP del consumidor. | Ninguno; no conecta a una base. |
| `examples/supermercado/` | `zig build test-cashier-postgres -- ...` | Caja con PostgreSQL real, escrituras parciales, concurrencia entre backends e IDs. | Docker, libpq, Python, Java, Liquibase y driver JDBC. |

`test-postgres-typed` agrupa las suites `test/postgres_typed*_test.zig` y los casos
`typed_*` registrados en `typed_postgres_compile_error_cases` de `build/tests.zig`.
`test-transaction` reúne `postgres_transaction_test.zig`,
`postgres_transaction_options_test.zig` y sus rechazos. Ambos pasos dependen solo
del compilador y están incluidos en `test` y, por transitividad, en `test-local`.
Una compilación rechazada cuenta como correcta únicamente cuando coincide con el
diagnóstico esperado; no basta con que falle por cualquier motivo.

Las suites de Supermercado pertenecen a su propio build: el `test` raíz delega AIDA,
pero no ejecuta las pruebas de caja. Desde `examples/supermercado/` se pueden aislar
`test-postgres-codecs`, `test-cashier-typed-service`, `test-cashier-typed-http` y
`test-cashier-errors` y `test-cashier-serializable`; su comando `test` incluye
`test-cashier-typed`. Las integraciones de caja verifican también reintentos durante
INSERT y COMMIT, agotamiento y conservación del corte ante publicaciones concurrentes.

Ejemplos de ejecución, cada bloque desde el directorio indicado:

```sh
# Raíz del framework, sin servicios:
zig build test-model --summary all
zig build test-postgres-typed --summary all
zig build test-transaction --summary all
```

```sh
# examples/supermercado/, sin servicios:
zig build test-cashier-typed --summary all

# Desde el mismo directorio, integración real en macOS/Homebrew:
zig build test-cashier-postgres -- --with-libpq \
  --libpq-prefix=/opt/homebrew/opt/libpq \
  --liquibase=/ruta/a/liquibase --jdbc-classpath=/ruta/al/postgresql.jar -v
```

Las opciones después de `--` se pasan al runner Python del consumidor. Esta suite
usa PostgreSQL `18.4-alpine3.24` y Liquibase 5.0.4, empaqueta el framework y la app,
crea una base descartable y limpia sus procesos y contenedor. No modifica el
historial del checkout. La [guía del ejemplo](../examples/supermercado/README.md)
detalla los escenarios de caja y sus dependencias.

## Example app

The aida demo is a **consumer** of this package (`examples/aida/build.zig.zon` uses a path dependency). From that directory:

```sh
cd examples/aida
zig build -Dlibpq-prefix=/opt/homebrew/opt/libpq # frontend/ y bin/; sin ejecutar
zig build frontend     # WASM page only
zig build test           # dominio, REST, schema y rechazos; sin servicios
zig build test-local     # lo anterior más frontend; requiere Node
zig build test-frontend   # catálogo, controles y WASM real (Node)
```

How to run it in a browser: [run-example.md](run-example.md).

`examples/aida/test/` contiene las pruebas propias del consumidor, incluidos los
fixtures necesarios. Se publica junto con `build/`, `src/` y `db/`: sus tests pueden
ejecutarse con el paquete distribuido del framework, sin sus tests unitarios privados.
`test-compile-errors` permite ejecutar por separado los tres rechazos de Cargo.
Las pruebas genéricas de records, entidades y contexto HTTP permanecen en la raíz;
las reglas de Cargo y Docente y el día civil argentino se prueban dentro de AIDA.

Para el backend real con PostgreSQL, desde `examples/aida/`:

```sh
zig build run -Dlibpq-prefix=/opt/homebrew/opt/libpq
zig build check -Dlibpq-prefix=/opt/homebrew/opt/libpq # solo compilar
```

`run` requiere las variables de conexión del [README](../README.md), sin Python.
El build compila el backend real y el frontend en el mismo grafo.
`examples/aida/build/application.zig` usa `addRuntimeFromDep`: `src/runtime/launcher.zig` produce
`aida-launcher`, que espera la API, sirve los archivos y cierra ambos con Ctrl+C en
macOS/Linux; `src/server.zig` produce `aida-backend`, que aplica migraciones
y atiende la API. `ZIGMA_STARTUP_TIMEOUT` configura la espera inicial.
Desde la raíz, `test-aida-launcher` usa Python para simular procesos y prueba el mismo lanzador.

## What the library build graph contains

| Directorio | Comando | Resultado |
| --- | --- | --- |
| Raíz | `zig build` | configurar módulos de la biblioteca; sin aplicación ni schema |
| Raíz | `zig build test-local` | suite Zig, frontend, HTTP, lanzador y comandos |
| Raíz | `zig build test` | suite Zig y snapshot del fixture; sin Node ni Python |
| `examples/aida` | `zig build` | instalar frontend, backend y lanzador; comprobar el schema |
| `examples/aida` | `zig build run` | aplicación PostgreSQL y frontend |
| `examples/aida` | `zig build check` | compilar aplicación y comprobar schema sin ejecutarla |
| `examples/aida` | `zig build test` | dominio, REST, referencias de schema, snapshot y rechazos de Cargo |
| `examples/aida` | `zig build test-local` | pruebas propias y frontend, sin servicios |
| `examples/aida` | `zig build apply-migrations` | aplicar el historial aceptado y terminar, sin HTTP |

`run-backend` y `check-backend` conservan las operaciones exclusivas del backend.
`check-schema`, `migration` y `accept-migration` forman el flujo de cambios de schema;
`init-migrations` inicializa una sola vez el historial de un sistema nuevo.
En este repositorio esos comandos gestionan `examples/aida/db/` desde el build
del ejemplo. `project_root` usa su valor por defecto: la raíz de AIDA. `run` y
`run-backend` también se ejecutan desde ese directorio, por lo que el changelog
conserva su ruta lógica `db/changelog-root.yaml`.
`examples/aida/build/application.zig` busca primero los JAR de `liquibase_libs/` de AIDA
y, si no hay, los del directorio de la dependencia (la raíz del repositorio durante
el desarrollo). Agrega sus rutas absolutas al ambiente de ambos
comandos de arranque mediante rutas absolutas, salvo que ya exista un
`LIQUIBASE_CLASSPATH` explícito. La detección se repite en cada invocación del build;
los artefactos compilados siguen usando su caché. Si falta el directorio o está
vacío, no se modifica el classpath de Liquibase.
El bootstrap DDL es un auxiliar de integración y no tiene un paso público de arranque.

El paquete del framework excluye `examples/` de `.paths`. Conserva los helpers,
las fuentes y las herramientas genéricas de migración, además de los auxiliares
de integración. AIDA publica su propio `build/`, `src/` y `db/`.

Módulos principales publicados por `build.zig`:

- `zigma` → `src/core/zigma.zig` (exported; leaf)
- `zigma_json` → `src/json.zig` (exportado; recibe Model y utiliza std.json)
- `zigma_rest` → `src/rest/api.zig` (API compartida)
- `zigma_postgres_crud` → `src/postgres/crud.zig` (CRUD textual y sesión tipada)
- `zigma_postgres_transaction` → `src/postgres/transaction.zig` (helpers e aislamiento)
- `zigma_postgres_libpq` → `src/postgres/libpq.zig` (driver opcional; requiere libpq)

`addApp` / `addAppFromDep` se implementan en `build/app.zig` y se reexportan desde
`build.zig`. Los llama el build del **consumidor**, no el `build()` raíz del framework.
Compilan e instalan el frontend WASM (`wasm32-freestanding`, `.small`).
La ejecución nativa se compone con `addRuntimeFromDep`, que recibe target y optimización.

List every step:

```sh
zig build --help
```

## Using this repo as a dependency

Para un proyecto completo con contrato propio, seguí
[Crear una aplicación nueva](new-application.md). También podés fijar una dependencia
remota a un commit o tag existente que contenga las APIs necesarias:

```sh
zig fetch --save 'git+https://github.com/ari-dc-uba-ar/zigma-definition.git#<revision>'
```

Reemplazá `<revision>` por esa revisión; los ejemplos de esta documentación corresponden
al árbol actual del proyecto.

Vocabulary only:

```zig
const zigma = b.dependency("zigma_definition", .{}).module("zigma");
exe.root_module.addImport("zigma", zigma);
```

Generate the frontend from a `system` file (`type_defs` + `entity_defs`).

`entity_defs` es el registro de asociaciones `.Type` + `.definition` validado por
`zigma.defineEntities`. El contrato AIDA expone esos tipos como `Docente`, `Curso`, etc.;
el consumidor sigue inyectando las dos
propiedades habituales, sin necesitar exponer un `Model` adicional:

```zig
const zigma_def = b.dependency("zigma_definition", .{});
const zigma_build = @import("zigma_definition");
_ = zigma_build.addAppFromDep(b, zigma_def, .{
    .system_root = b.path("src/system.zig"),
    .contract_root = b.path("src/aida.zig"),
    .widgets_js = b.path("src/widgets.js"), // optional
    .title = "aida", // optional; browser tab, generated `title.js`
});
```

In-tree, `examples/aida/` does the same with `.path = "../.."`.

`contract_root` se expone como `@import("contract")` a `system_root` en el grafo WASM. Si se omite, el helper usa `system_root` como raíz del contrato.

El paquete exporta `zigma_json`; el contrato de cada aplicación se crea en su propio build.

El resultado `App` expone `frontend`, `frontend_directory` y `frontend_step`. Los dos últimos conectan los archivos instalados
a `addRuntimeFromDep`, respetando el prefijo de instalación elegido con `--prefix`.
`PackageFiles` describe únicamente las fuentes y recursos del frontend.
