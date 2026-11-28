# Documentación de zigma-definition

Referencia del contrato, la arquitectura y las APIs. Para instalar los requisitos, arrancar
AIDA, trabajar con migraciones y ejecutar tests, consultá el [README](README.md).

- [Crear una aplicación nueva](docs/new-application.md): guía práctica para consumidores del framework.
- [Objetivo](#objetivo) y [vocabulario](#vocabulario).
- [Modelo compartido y tipos generados](#modelo-compartido-y-tipos-generados).
- [Estructura del proyecto](#estructura).
- [Usar como dependencia](#usar-como-dependencia).
- [DDL PostgreSQL](#ddl-inicial-para-postgresql) y [migraciones](#postgresql-versionado-con-liquibase).
- [Ejecución transaccional](#ejecución-transaccional) y [REST CRUD](#rest-crud-derivado-de-las-entidades).
- [Instalación de Liquibase en Linux](#instalación-de-liquibase-en-linux).

## Objetivo

Este módulo provee el vocabulario para describir un sistema — tipos de dominio, entidades,
campos, claves primarias, claves únicas, claves foráneas — como valores comptime fuertemente
tipados y serializables. A partir de esas descripciones, generadores de código o
implementaciones on-the-fly pueden derivar los scripts de creación de tablas, los endpoints
CRUD con su capa de base de datos, las pantallas del frontend, los serializadores en ambos
sentidos, los validadores de tipo, etc.

El núcleo descriptivo normaliza el contrato y deriva tipos Zig en compilación. La generación
de SQL y REST vive en módulos independientes.

El paquete también incluye el módulo independiente `zigma_postgres_ddl`, que consume esas
descripciones y genera las sentencias PostgreSQL de creación inicial del schema. No forma
parte del núcleo descriptivo y requiere un mapping explícito de tipos de dominio a tipos SQL.
Los módulos opcionales `zigma_postgres_executor_ddl` y `zigma_postgres_libpq` permiten ejecutar
ese DDL en una transacción sin acoplar el generador a una conexión concreta.

Para schemas versionados, `zigma_postgres_migrations` deriva un snapshot canónico y drafts
de migración desde las mismas entidades, mientras `zigma_liquibase_runner` aplica únicamente
changesets ya aceptados mediante Liquibase. La compilación nunca se conecta a PostgreSQL.

La capa REST opcional mantiene la misma separación: `zigma_rest` genera controllers y
routing en compilación, `zigma_postgres_crud` genera SQL parametrizado y `zigma_std_http`
aporta un servidor secuencial de referencia. Ninguna de esas responsabilidades modifica el
modelo descriptivo ni el snapshot de migraciones.

## Convención de nombres: Def e Info

Cada concepto descriptivo tiene (al menos) dos versiones, distinguidas por sufijo:

* `XxxDef` (definition): lo que escribe el humano. Es un struct literal anónimo con solo lo
  mínimo con sentido semántico; lo que tiene un default razonable se puede omitir.
* `XxxInfo`: lo que produce el framework al completar la `Def` con los defaults. Ahí está
  todo explícito; es lo que consumen los generadores.

La `Info` se deriva determinísticamente de la `Def` con funciones comptime (`completeRecord`,
`completeEntity`). `Model.info` reúne los metadatos serializables de todas las entidades:
no contiene valores Zig `type` ni funciones. Las colecciones `TypeDef`, que sí contienen
tipos Zig, y el registro `entity_defs`, que asocia tipos con definiciones, permanecen
fuera de esa representación.

## Vocabulario

### Tipos de dominio: `TypeDef`

Cada sistema define su propia colección de tipos, asociando un nombre de tipo (por ejemplo
`"text"`, `"legajo"`) con el tipo Zig que le corresponde en tiempo de ejecución
(`zigma.TypeDef{ .Type = i64 }`). El framework aporta unos pocos tipos comunes en
`zigma.common_type_defs` (`text`, `integer`, `boolean`) como punto de partida; cada sistema
puede agregar los suyos (en el ejemplo, `fecha` y `email`) combinándolos con `zigma.merge`.
`defineTypes(.{...})` valida la colección en el punto de declaración. `TypeDef.Type` describe
un valor no-null: se rechazan dominios opcionales como `?i64`; la propiedad `nullable` del
campo es la única responsable de generar `?T`. `entityDefinition`, `Entity`, `Framework`
y `RecordInstanceType` también comprueban esto si se les pasa una colección sin usar
`defineTypes`.

### Campos: `FieldDef` / `FieldInfo`

Un campo se describe con un struct literal: el `type` (el nombre de un tipo de la colección)
y, opcionalmente, `label`, `nullable`, `is_name` y `description`. `zigma.record(type_defs, .{...})`
es el `satisfies` del framework: valida el record contra la colección de tipos y lo devuelve
sin cambios, preservando su tipo literal exacto. `completeRecord` produce el `FieldInfo`
correspondiente a cada campo, con esas propiedades siempre presentes (defaults: `label`
derivado del nombre reemplazando `_` por espacio, `nullable: true`, `is_name: false`,
`description: ""`).

### Records: `RecordDef` / `RecordInfo`

Un record es simplemente un struct de campos: la descripción de una fila. `RecordInfoOf`
calcula el tipo exacto de `Info` que corresponde a un record concreto — conserva los nombres
y los literales de `type` de cada campo — y es el tipo que devuelve `completeRecord`.

`RecordInstanceType(type_defs, rec)` deduce, a partir de un record y la colección de tipos del
sistema, el tipo Zig de una instancia real de ese record (los valores que tomaría cada campo
en tiempo de ejecución). AIDA publica `Cargo = zigma.RecordInstanceType(type_defs, cargo)`
para utilizar el record como un tipo con nombre en la lógica de negocio. Cada campo
es `T` o `?T` según su nulabilidad declarada, cuyo default es `true`. El record no conoce
las restricciones de PK de las entidades que lo reutilizan.

Conviene declarar un `record` separado cuando se reutilizan sus campos o cuando describe
datos independientes de una entidad. AIDA comparte campos de `docente` y `materia` con
`asignacion`; `cargo` y `asignacion` son records independientes. Cuando los campos solo
pertenecen a una entidad, se escriben directamente en `.fields` de su definición.

### Entidades: definición, tipo concreto y registro

Una definición de entidad reúne campos, claves y relaciones. Es un valor descriptivo
con `fields` y `pk`, y colecciones opcionales `fks`, `uks` y `rules`. Se declara con
`entityDefinition(type_defs, definition)`, que valida en comptime los dominios, los campos,
la PK, las UK, los campos origen de las FK y las dependencias de reglas. Devuelve el valor
con su tipo literal exacto, sin completar defaults ni aplicar la nulabilidad de la PK.

La forma compacta incluye los campos inline. Por ejemplo, en AIDA:

```zig
pub const periodo_def = zigma.entityDefinition(type_defs, .{
    .fields = .{
        .periodo = .{ .type = "text", .description = "bimestre, cuatrimestre, etc..." },
    },
    .pk = .{"periodo"},
});
pub const Periodo = zigma.Entity(type_defs, periodo_def);
```

Las composiciones con `merge` y `extractPk` también pueden escribirse directamente
en `.fields`. AIDA usa esta forma en nueve entidades; Supermercado, en sus ocho.
Si el record se comparte, como `docente` con `asignacion`, se pasa por nombre:

```zig
pub const docente_def = zigma.entityDefinition(type_defs, .{
    .fields = docente,
    .pk = .{"docente"},
    .fks = .{ .jefe = .{ .entity = "docentes", .fields = .{ .jefe = "docente" } } },
});
pub const Docente = zigma.Entity(type_defs, docente_def);

pub const entity_defs = zigma.defineEntities(.{
    .docentes = .{ .Type = Docente, .definition = docente_def },
    // Las demás entidades siguen el mismo patrón.
});
```

El record separado es opcional; estas piezas tienen responsabilidades distintas:

| Pieza | Ejemplo | Contenido |
| --- | --- | --- |
| Record separado (opcional) | `docente` | Campos, dominios y nulabilidad declarada; reutilizable o independiente de una entidad. |
| Definición de entidad | `docente_def` | Campos inline o compartidos y restricciones: PK, UK, FK y dependencias de reglas. |
| Tipo concreto | `Docente` | Struct generado con los valores de una fila y la nulabilidad efectiva. |
| Registro | `entity_defs.docentes` | Asociación del nombre plural de tabla/ruta con `.Type` y `.definition`. |

`Entity(type_defs, definition)` reutiliza la validación de `entityDefinition` y devuelve
un tipo Zig usable directamente en parámetros, variables y arrays, por ejemplo `[]const Docente`.
También acepta definiciones literales sin llamar antes a `entityDefinition`; el helper
permite detectar errores al declarar la definición, antes de generar su tipo de fila.
No necesita construir antes `Framework`. Sus campos PK son obligatorios; los demás siguen
la nulabilidad del record. No agrega defaults, campos internos, métodos ni declaraciones
de metadatos: `std.json` puede serializar la fila directamente.

La definición se escribe una sola vez. `Framework` comprueba que cada `.Type` sea exactamente
`Entity(type_defs, .definition)`, también si se omite `defineEntities`. Rechaza un struct
manual incompatible o una asociación que quedó desactualizada al cambiar un dominio o la
nulabilidad. `Model.Row("docentes") == Docente` permite combinar lógica de negocio con
nombres concretos y generadores que recorren el registro por nombre.

Esta API reemplaza `defineEntity`; no se conserva un alias. Los tipos se llaman en singular
y PascalCase, las definiciones usan `*_def`, y las tablas y rutas conservan nombres plurales.

### Claves foráneas: `FkDef` / `FkInfo`

Una `fk` referencia la entidad destino **por nombre** (un string, no el valor): eso mantiene
la definición serializable y permite fks circulares y reflexivas. `fields` admite dos formas:
una lista de nombres cuando el campo origen y el destino se llaman igual (`.fields = curso_def.pk`),
o un mapa origen→destino cuando no (`.fields = .{ .jefe = "docente" }`). La key del mapa de
`fks` es el nombre de la fk, lo que permite dos fks distintas a la misma entidad (`presidente`
y `vocal` → `docentes`).

Los chequeos de fks tienen dos niveles: `entityDefinition` chequea lo local (que los
campos origen existan en `fields`), y `Entity` reutiliza esa validación;
`zigma.defineEntities(.{...})` chequea lo global del sistema (que la entidad destino
exista, y que sus campos destino sean su pk completa o una de sus uks).

### Reutilización de claves: `extractPk` / `mergePk`

* `zigma.extractPk(definition)` devuelve los campos de la pk de una definición como un record con el
  tipo exacto, para heredarlos con `zigma.merge` en otra entidad (por ejemplo, `curso_def.fields` hereda
  las pk de `periodos`, `materias` y `docentes`). Para el resto de los campos no hace falta
  una función especial: `merge` ya deduplica nombres por sí solo. Por ejemplo,
  `extractPk(docente_def)` conserva los metadatos originales, incluida la nulabilidad
  del campo del record; no extrae campos desde el tipo `Docente`.
* `zigma.mergePk(.{pk1, pk2, ...})` une varias pk que pueden superponerse, sin repetir
  elementos y preservando el orden de primera aparición. Se usa para pks combinadas, como la
  de `presencias`, que junta las de `inscripciones` y `clases`. La concatenación con
  duplicados (`a.pk ++ b.pk`) también sirve como pk: `completeEntity` la deduplica.

### Def → Info de una entidad: `completeEntity`

`zigma.completeEntity(definition)` completa una definición descriptiva: los campos (con `completeRecord`),
la pk (deduplicada), las fks (siempre en la forma de mapa origen→destino, aunque se hayan
escrito como lista), las uks y las reglas (vacías por default). Los campos de la PK
quedan con `nullable = false` en la entidad normalizada, sin alterar el record original.

## Modelo compartido y tipos generados

La composición se hace una sola vez; AIDA la publica como `aida.Model`:

```zig
pub const Model = zigma.Framework(type_defs, entity_defs);
const Row = Model.Row("docentes"); // Es exactamente el tipo Docente registrado.
const DocenteKey = Model.Key("docentes");
const DocentePatch = Model.Patch("docentes");
const DocenteFilters = Model.Filters("docentes");
```

| Tipo | Uso y nulabilidad |
|---|---|
| `RecordInstanceType(type_defs, record)` | Instancia del record; respeta su `nullable`, sin imponer PK. |
| `Entity(type_defs, definition)` | Tipo concreto de fila completa, con PK obligatorias, sin necesitar Model. |
| `Model.Row(entity)` | Devuelve exactamente el tipo concreto registrado para esa entidad. |
| `Model.Key(entity)` | Solo los campos de la PK completa, en su orden normalizado, con tipos no-null y sin defaults. |
| `Model.Patch(entity)` | Campos no-PK; cada uno tiene `unset` por default o `set: FieldType`. |
| `Model.Filters(entity)` | Cada campo es `?T`, usando el dominio no-null; default `null` significa ausencia de filtro. |

Las filas completas no tienen defaults Zig: una fila completa debe incluir también los
campos nullable, aunque su valor sea `null`. En HTTP, el parser de POST sigue completando
con null los campos nullable omitidos.

`Key` identifica una fila: exige todas las partes de una PK compuesta y conserva
sus tipos de dominio. No permite omitir campos ni asignarles `null`, aunque el campo
original fuera nullable antes de normalizar la entidad. No contiene campos ajenos a
la PK. Por ejemplo, `const key: DocenteKey = .{ .docente = "d1" };` identifica un
docente. Para una entidad con PK `.{ "warehouse_id", "product_id" }`, ambos campos
deben aparecer en el valor de `Model.Key`. Una entidad desconocida falla en comptime,
igual que en `Row`, `Patch` y `Filters`.

```zig
var patch: DocentePatch = .{};        // Ningún cambio.
patch.telefono = .{ .set = null };   // Borrar el teléfono.
patch.telefono = .{ .set = "null" }; // Guardar el texto literal "null".

var filters: DocenteFilters = .{};   // Ningún filtro.
filters.docente = "d1";              // Igualdad por identificador.
```

`Filters` mantiene los filtros de igualdad actuales: no representa `IS NULL`. Por ejemplo,
`?telefono=null` filtra por el texto `"null"`, mientras un filtro Zig con valor `null` está ausente.

Los metadatos quedan disponibles como `Model.info.docentes.fields.telefono.nullable`.
REST, CRUD, DDL, snapshots y el catálogo del frontend reciben ese mismo `Model`; los mappings SQL y los codecs
se componen por separado. Las firmas anteriores que recibían `entity_defs` se reemplazaron,
sin wrappers de compatibilidad. La frontera REST/repositorio sigue intercambiando
valores textuales. Los casos de uso pueden optar por una
[sesión PostgreSQL tipada](#repositorio-postgresql-tipado), con codecs de persistencia
y filas `Model.Row`, sobre el mismo repositorio y la misma conexión. El CRUD REST
existente, incluido AIDA, no necesita adoptar esa sesión ni declarar sus codecs.

El frontend WASM usa `Model.Row(entity)` para construir filas completas y
`zigma_json.stringifyEntityCatalog(Model, buf)` para describirlas a JavaScript.
`stringifyEntitySchema(Model, entity_name, buf)` produce una entidad. El catálogo
conserva el dominio `type`, agrega la nulabilidad efectiva y describe los controles
con `storage`; los objetos anidados derivan su nulabilidad de los opcionales Zig.
Las reglas no se publican en este catálogo. La escritura de filas y metadatos usa
`std.json` sobre buffers fijos y devuelve `NoSpaceLeft` si no caben.

En los formularios, vacío representa null para texto/números opcionales. Un booleano
opcional distingue Sin valor, Sí y No; una fecha vacía representa null, y un objeto
opcional sin widget tiene un control Sin valor. Una PK no puede quedar vacía. El
reinicio después de POST conserva estos defaults de interfaz; las filas Zig siguen
sin defaults implícitos. Véase [la referencia del frontend](docs/frontend.md).

### Dependencias de reglas

Una entidad puede declarar un mapa de reglas, sin funciones ni tipos repetidos:

```zig
const docente_def = zigma.entityDefinition(type_defs, .{
    .fields = docente,
    .pk = .{"docente"},
    .rules = .{
        .docente_experience = .{ .fields = .{ "cargo", "experiencia" } },
    },
});
const Docente = zigma.Entity(type_defs, docente_def);
const Model = zigma.Framework(type_defs, .{
    .docentes = .{ .Type = Docente, .definition = docente_def },
});
const dependencies = Model.info.docentes.rules.docente_experience.fields;
// Metadatos: .{ "cargo", "experiencia" }, sin generar un tipo parcial.
```

Se comprueban estructura, propiedades, campos inexistentes y dependencias repetidas al
compilar. El orden de reglas y campos se conserva. Consultar una entidad inexistente
mediante `Model.Row`, `Patch` o `Filters` produce un diagnóstico localizado.

En esta etapa `rules` aporta únicamente metadatos; no registra ni ejecuta validadores.
Los validadores REST se componen explícitamente por entidad y reciben su tipo concreto completo. Las reglas
pueden serializarse como parte de `Model.info`, pero se excluyen del DDL y del snapshot
PostgreSQL: modificarlas no genera una migración. No hay todavía un comando de exportación
ni un formato público de manifest.

## Ejemplo: sistema de alumnos (aida)

`examples/aida/src/aida.zig` describe un sistema de alumnos con este vocabulario. Incluye entidades
independientes (`docentes`, `materias`, `periodos`, `alumnos`) y entidades que heredan claves
de otras:

* `cursos` hereda las pk de `periodos`, `materias` y `docentes` (el docente responsable).
* `clases` extiende la pk de `cursos` agregando `orden`.
* `preguntas` extiende la pk de `clases` agregando `pregunta`, y `opciones` extiende la de
  `preguntas` agregando `opcion` (encadenamiento de herencia de pk en varios niveles).
* `inscripciones` hereda las pk de `cursos` y `alumnos`.
* `presencias` combina, con `mergePk`, las pk de `inscripciones` y `clases`, que comparten
  `periodo` y `materia`: esos campos no se repiten.
* `docentes` tiene una fk reflexiva (`jefe` → `docente`, el jefe de cátedra es otro docente),
  y `mesas` tiene dos fks distintas a `docentes` (`presidente` y `vocal`).

Los tests en `test/aida_test.zig` importan estas definiciones y verifican, para cada tramo del
vocabulario, tanto los casos positivos (en runtime y con `comptime std.debug.assert`) como los
rechazos esperados en compilación, que viven aparte como fragmentos en `test/compile_errors/`
(el equivalente de los `// @ts-expect-error` del repo TypeScript).
Las reglas propias de Cargo y Docente, Fecha, sus codecs, el contexto civil y las
referencias PostgreSQL viven en `examples/aida/test/`; los tres rechazos de Cargo
están en su subdirectorio `compile_errors/`. Los registra `examples/aida/build/tests.zig`.

## Estructura

El código del framework se agrupa por responsabilidad:

```text
src/
├── core/
│   ├── zigma.zig
│   ├── records.zig
│   ├── entities.zig
│   ├── model.zig
│   └── names.zig
├── runtime/
│   └── launcher.zig
├── server.zig
├── rest/
│   ├── api.zig
│   ├── types.zig
│   ├── codecs.zig
│   ├── request.zig
│   ├── response.zig
│   ├── validation.zig
│   └── std_http.zig
└── postgres/
    ├── crud.zig
    ├── ddl.zig
    ├── executor_ddl.zig
    ├── libpq.zig
    ├── libpq.h
    └── migrations/
        ├── schema.zig
        ├── snapshot.zig
        ├── diff.zig
        ├── draft.zig
        └── liquibase_runner.zig
```

`build/runtime.zig` implementa `addRuntime` y `addRuntimeFromDep`, reexportados por
`build.zig`. Componen dos ejecutables compartidos: `src/runtime/launcher.zig` y
`src/server.zig`. AIDA los usa como `aida-launcher` y `aida-backend`, con
los comandos `run` y `run-backend` definidos en `examples/aida/build/application.zig`.

El helper recibe `contract` (publica `Model`), `application_rest` (publica `Api`),
`schema_guard` (obtenido de `addMigrationsFromDep`), `frontend_directory`, `target`
y `optimize`. El adaptador REST publica además un `ContextProvider` inicializable
con `.io` cuando `Api.ValidationContext != void`; con `void` se usa
`std_http.EmptyContextProvider`. Los módulos de contrato se comparten entre REST,
PostgreSQL y el ejecutable para preservar la identidad de los tipos.

Opciones adicionales: `name` da el prefijo a los binarios (default `app`);
`project_root` fija el directorio de ejecución que contiene `db/` (default, raíz
del consumidor); `frontend_step` prepara archivos instalados antes del arranque
conjunto. `addAppFromDep` devuelve `frontend_directory` y `frontend_step` para
conectarlos directamente. Un `LazyPath` generado ya incorpora su dependencia.
El resultado expone `backend`, `launcher`, `run_backend` y `run`; el consumidor
registra los comandos e instala los artefactos que necesite. La
[guía de adopción](docs/new-application.md#componer-el-servidor-y-el-lanzador)
muestra una composición completa.

Compilar el backend comprueba el snapshot aceptado. Al ejecutarlo, aplica Liquibase,
abre libpq, selecciona el schema y sirve la API. Ejecutar solo el backend no prepara
el frontend. Compilar solo el lanzador no requiere libpq ni snapshot aceptado.

El lanzador recibe las rutas del backend y del frontend como argumentos, espera la
API después de las migraciones y sirve archivos con `std.http`. Genera `/api-config.js`
a partir de `HTTP_ADDRESS` y `HTTP_PORT`; `FRONTEND_PORT` configura el puerto de la
página y `ZIGMA_STARTUP_TIMEOUT`, la espera inicial (120 segundos por defecto).
Ctrl+C cierra el servidor estático y el grupo de procesos del backend, incluido
Liquibase si aún está ejecutándose. Usa grupos POSIX en macOS/Linux; Python solo
participa en las pruebas. `check` compila todo sin arrancarlo y
`test-aida-launcher` prueba el ciclo de vida con procesos simulados.

`addAppFromDep` compila e instala únicamente el frontend WASM y sus recursos. Recibe
`system_root` y, opcionalmente, `contract_root`, `widgets_js` y `title`; no recibe
adaptador REST ni opciones nativas. El target es `wasm32-freestanding` con optimización
`.small`. Devuelve `frontend`, `frontend_directory` y `frontend_step`. El servidor se
compone por separado con `addRuntimeFromDep`; la interfaz necesita esa API para operar
sobre filas persistidas en PostgreSQL.

`core` contiene el contrato y los tipos derivados; `rest`, el controlador y su
transporte HTTP; `postgres`, la persistencia y sus migraciones. Estas últimas se agrupan
dentro de PostgreSQL porque actualmente el snapshot y el SQL generado son específicos
de ese motor. Los nombres públicos de módulos (`zigma`, `zigma_rest`,
`zigma_postgres_crud`, etc.) se mantienen independientes de las rutas internas.

* `src/core/zigma.zig`: entrada pública del descriptor (módulo `zigma`); reexporta las
  implementaciones sin cambiar los imports de sus consumidores.
* `src/core/records.zig`: dominios, campos, records, composición con `merge` y generación
  de tipos de campo. Centraliza los defaults y la interpretación de `nullable`.
* `src/core/entities.zig`: `entityDefinition` valida las definiciones y `Entity` genera
  tipos concretos. Normaliza claves, relaciones y dependencias de reglas, y aplica la
  restricción no-null de las PK sobre sus campos completados.
* `src/core/model.zig`: `Framework`, `Model.info` y tipos `Row`, `Key`, `Patch` y `Filters`. Reutiliza la validación y normalización de records y entidades.
* `src/core/names.zig`: helpers internos para reconocer y comparar nombres. Ningún
  archivo del núcleo importa generadores ni conoce AIDA. [Recorrido del núcleo](docs/zigma.md).
* `src/postgres/ddl.zig`: generación comptime del DDL PostgreSQL inicial.
* `src/postgres/executor_ddl.zig`: política transaccional independiente del driver.
* `src/postgres/transaction.zig`: módulo `zigma_postgres_transaction`; aislamiento
  por operación y reintentos acotados de transacciones serializables.
* `src/postgres/libpq.zig`: adaptador bloqueante y mínimo sobre `libpq`.
* `src/postgres/crud.zig`: módulo `zigma_postgres_crud`; repositorio textual, SQL CRUD
  parametrizado y entrada `repository.typed(allocator, codecs)`.
* `src/postgres/typed.zig`: sesión, vista transaccional prestada y decodificación de
  filas concretas; implementación interna, sin módulo público adicional.
* `src/postgres/codecs.zig`: codecs de persistencia, reexportados por
  `zigma_postgres_crud`; independientes de los codecs JSON/query de REST.
* `src/postgres/migrations/schema.zig`: entrada pública de `zigma_postgres_migrations`;
  reexporta los tipos y funciones sin cambiar los imports de sus consumidores.
* `src/postgres/migrations/snapshot.zig`: tipos del snapshot, serialización canónica,
  parsing, comprobación del estado aceptado, hashes y helpers estructurales compartidos.
* `src/postgres/migrations/diff.zig`: clasificación de diferencias e inferencia de nombres
  de migración; comparte con los drafts la detección de cambios de orden de columnas.
* `src/postgres/migrations/draft.zig`: SQL Liquibase, bloqueos y verificación de los hashes
  de origen y destino. Consume `snapshot.zig` y `diff.zig`, sin acceder al entorno.
* `src/postgres/migrations/liquibase_runner.zig`: invocación runtime directa y bloqueante de Liquibase.
* `src/rest/api.zig`: entrada pública de `zigma_rest`, composición con `Model`, rutas
  y secuencia de operaciones CRUD. Reexporta los tipos y funciones que usan los consumidores.
* `src/rest/types.zig`: solicitudes, respuestas, configuración y tipos de intercambio
  con los repositorios actuales; centraliza las declaraciones sin imports circulares.
* `src/rest/codecs.zig`: codecs de dominio y comprobación de su registro en compilación.
* `src/rest/request.zig`: parsing de query/JSON y construcción de filtros y valores
  de INSERT/UPDATE según los campos y la nulabilidad del modelo.
* `src/rest/response.zig`: serialización de filas y traducción de errores a estados y JSON HTTP.
* `src/rest/validation.zig`: registro de validadores tipados y conversión de filas
  textuales a entidades concretas, incluida la combinación con el patch de PUT;
  no consulta repositorios ni construye respuestas HTTP.
* `src/postgres/crud.zig`: CRUD PostgreSQL parametrizado derivado de las entidades.
* `src/rest/std_http.zig`: adaptador HTTP bloqueante y secuencial sobre `std.http`.
* `examples/aida/src/aida.zig`: el sistema de alumnos descripto con el framework (módulo `aida`).
* `examples/aida/src/postgres.zig`: mappings y modelo PostgreSQL compilado de AIDA.
* `examples/aida/src/rest.zig`: codecs de `fecha`/`email` y API REST compilada de AIDA.
* `examples/aida/src/validation_context.zig`: reloj de aplicación y fecha por solicitud
  con UTC−03:00 fijo; el dominio recibe esa fecha explícitamente.
* `src/server.zig`: composición compartida Liquibase → libpq → REST → `std.http`.
* `src/runtime/launcher.zig`: supervisión del backend y servidor del frontend.
* `examples/aida/db/`: snapshot aceptado, changelog raíz, changesets inmutables y drafts de AIDA.
* `src/postgres/migrations/tools/`: comandos de desarrollo para crear, aceptar y aplicar migraciones,
  y comparar estructuralmente schemas vía `pg_catalog`.
* `test/*_test.zig`: tests positivos del descriptor, el DDL y el executor.
* `test/compile_errors/*.zig`: fragmentos que deben fallar la compilación, con el mensaje de
  error esperado listado en `build/tests.zig`.

## Forma de trabajo

Enfoque TDD, avanzando de a pasos chicos: primero el test que muestra el problema, después la
implementación mínima que lo hace pasar. Los tests son fuertes: además de los positivos,
prueban los rechazos esperados como casos de "no compila".

`zig build test-model` verifica los tipos generados, la nulabilidad compartida y los
diagnósticos de compilación del framework.
`zig build test` incluye ese conjunto y los demás tests de runtime y casos de no-compila,
y delega al `test` de AIDA sus reglas y comprobaciones de schema.
Desde `examples/aida/`, `zig build test-local` reúne sus pruebas y el frontend;
`test-compile-errors` ejecuta únicamente los rechazos de Cargo.
`zig build test-local` agrega los tests del lanzador, la interfaz de comandos del build
la suite frontend/WASM, los consumidores independientes y el transporte HTTP con un proveedor controlado. Requiere Node y Python;
las integraciones PostgreSQL continúan siendo pasos separados.

## Estado

En etapa de diseño. Sigue, en Zig, los pasos de
[system-definition](https://github.com/ari-dc-uba-ar/system-definition) (actualmente en su
versión 0.1.1); no incluye todavía el equivalente del test de snapshot en formato TOON de ese
repo, que depende de una librería sin equivalente en Zig.

## Usar como dependencia

Elegí una revisión del repositorio que incluya las APIs que vas a usar:

```sh
zig fetch --save 'git+https://github.com/ari-dc-uba-ar/zigma-definition.git#<revision>'
```

Reemplazá `<revision>` por un commit o una etiqueta existente que contenga estas APIs.
Los ejemplos siguientes describen el árbol actual; el número de versión del manifest
no garantiza que exista un tag remoto con ese nombre. Para comenzar con una dependencia
local, seguí [la guía de una aplicación nueva](docs/new-application.md).

Después en `build.zig`:

```zig
const zigma = b.dependency("zigma_definition", .{}).module("zigma");
exe.root_module.addImport("zigma", zigma);

const postgres_ddl = b.dependency("zigma_definition", .{}).module("zigma_postgres_ddl");
exe.root_module.addImport("zigma_postgres_ddl", postgres_ddl);

const postgres_executor_ddl = b.dependency("zigma_definition", .{}).module("zigma_postgres_executor_ddl");
exe.root_module.addImport("zigma_postgres_executor_ddl", postgres_executor_ddl);

const postgres_migrations = b.dependency("zigma_definition", .{}).module("zigma_postgres_migrations");
exe.root_module.addImport("zigma_postgres_migrations", postgres_migrations);

const liquibase_runner = b.dependency("zigma_definition", .{}).module("zigma_liquibase_runner");
exe.root_module.addImport("zigma_liquibase_runner", liquibase_runner);

const rest = b.dependency("zigma_definition", .{}).module("zigma_rest");
exe.root_module.addImport("zigma_rest", rest);

const postgres_crud = b.dependency("zigma_definition", .{}).module("zigma_postgres_crud");
exe.root_module.addImport("zigma_postgres_crud", postgres_crud);

const std_http = b.dependency("zigma_definition", .{}).module("zigma_std_http");
exe.root_module.addImport("zigma_std_http", std_http);

// Opcional: requiere headers y biblioteca de libpq.
const postgres_libpq = b.dependency("zigma_definition", .{}).module("zigma_postgres_libpq");
exe.root_module.addImport("zigma_postgres_libpq", postgres_libpq);
```

AIDA es un consumidor independiente: su contrato está en `examples/aida/src/aida.zig`
y no se publica como módulo del framework.

## DDL inicial para PostgreSQL

Los tipos SQL se mantienen separados de los `TypeDef` para que la descripción del sistema
no dependa de una base de datos concreta:

```zig
const postgres_ddl = @import("zigma_postgres_ddl");

const mappings = postgres_ddl.defineTypeMappings(zigma.merge(.{
    postgres_ddl.common_type_mappings,
    .{
        .fecha = postgres_ddl.TypeMapping{ .sql_type = "DATE" },
        .email = postgres_ddl.TypeMapping{ .sql_type = "TEXT" },
    },
}));

const materias_sql = postgres_ddl.createTableDdl(aida.Model, "materias", mappings);
const schema_sql = postgres_ddl.createSchemaDdl(aida.Model, mappings);
```

La salida contiene `CREATE TABLE IF NOT EXISTS`, columnas, PKs, UKs y FKs con nombres
determinísticos. El schema completo ordena primero las tablas referenciadas, admite FKs
reflexivas y rechaza ciclos entre tablas diferentes, que requerirían una segunda fase con
`ALTER TABLE`.

El generador no conecta ni compara contra una base existente. Si una tabla ya existe,
`IF NOT EXISTS` no agrega columnas ni constraints nuevas: cambiar la definición solo cambia
el script generado. Para bases versionadas se usa el workflow de la sección siguiente; este
DDL crudo se conserva para validación y tests.

## PostgreSQL versionado con Liquibase

Las entidades Zigma siguen siendo el estado deseado. Cada aplicación versiona en Git
dos artefactos históricos, relativos a su raíz:

* `db/schema.snapshot.json`: último modelo canónico aceptado.
* `db/changes/*.sql`: changesets Liquibase formatted-SQL, ordenados por revisión.

En AIDA ese directorio es `examples/aida/db/`. Sus comandos se invocan desde
`examples/aida/`, conservando las rutas lógicas `db/changes/...` que Liquibase utiliza
para identificar los changesets. La mudanza del directorio no modifica su SQL ni sus checksums.

`src/postgres/migrations/tools/schema_guard.zig` embebe el snapshot del consumidor inyectado por el build
y lo compara en compilación. Además, el build normal de AIDA
ejecuta `check-schema`, que muestra un draft legible cuando existe drift. Ninguno de esos dos
chequeos abre una conexión. El build por defecto del framework no comprueba schemas;
sus tests mantienen la cobertura de AIDA mediante fixtures privados.

Las herramientas reciben un módulo `application_postgres` con dos declaraciones públicas
convertibles a `[]const u8`: `schema_snapshot` (JSON canónico) y `baseline_ddl` (SQL inicial
sin `IF NOT EXISTS`). No requieren que el módulo publique `Model` ni sus mappings.
`addMigrationsFromDep(b, dep, .{ .application_postgres = postgres_module, .target = target,
.optimize = optimize })` registra `init-migrations`, `check-schema`, `migration`,
`accept-migration` y `apply-migrations` en el build consumidor. El historial se resuelve
en `db/` del consumidor, o de `project_root` si se indica. AIDA usa
`addMigrationsFromDep` desde su propio build, con su módulo PostgreSQL privado
y el `project_root` por defecto (la raíz del ejemplo).

El resultado devuelve `migration_tool`, `schema_guard`, `schema_check`, `schema_validator`,
`migration_applier` y `migration_acceptor`. Para proteger el build por defecto, conectá
`b.default_step.dependOn(&migrations.schema_guard.step)`. Para proteger un servidor, inyectá
`migrations.schema_guard.root_module` como `schema_guard` y referencialo en comptime.
El helper no agrega automáticamente esa dependencia: crear o aceptar un historial debe
seguir siendo posible cuando el snapshot todavía no existe o está desactualizado.
`init-migrations`, `check-schema` y `migration` no requieren libpq ni servicios;
`accept-migration` requiere libpq, Docker y Liquibase, y `apply-migrations` requiere Liquibase
y la conexión configurada por ambiente. Las fuentes están incluidas en el paquete publicado.

`src/postgres/migrations/tools/accept_migration.zig` coordina la aceptación en macOS/Linux
sin shell: reproduce el historial y el draft en PostgreSQL descartable, verifica su
catálogo y solo entonces solicita la promoción de archivos. El arranque tiene un plazo
de 120 segundos, configurable con `ZIGMA_MIGRATION_STARTUP_TIMEOUT`. Al fallar o recibir
SIGINT/SIGTERM cancela los procesos hijos y limpia los recursos temporales; si ya comenzó
la promoción final de archivos, la deja terminar para no separar SQL y snapshot.

Los comandos cotidianos para revisar cambios, generar un draft y aceptarlo están en
[la guía de uso](README.md#cambiar-el-contrato). El flujo usa Liquibase Community 5.0.4;
la [instalación en Linux](#instalación-de-liquibase-en-linux) se describe al final.

Las revisiones tienen seis dígitos y son secuenciales. Un conflicto entre branches se resuelve
rebaseando y regenerando el draft, porque el orden es parte del contrato. Los hashes SHA-256
de los snapshots origen y destino impiden aceptar un draft stale. Los changesets aceptados no
se editan: Liquibase detecta cualquier modificación mediante su checksum.

El nombre automático es determinístico: un único cambio usa su operación, tabla y objeto;
varios cambios sobre una tabla producen `update_<tabla>` y cambios sobre varias tablas
producen `update_schema`. Los identificadores se normalizan a ASCII minúsculo. `-Dname`
permanece como override opcional y no cambia qué diferencias ni qué SQL se generan.

Los cambios seguros (tabla nueva, columna nullable, quitar `NOT NULL`, nuevas UK/FK) se
renderizan directamente. Drops, posibles renames, columnas nuevas no-null, casts, `SET NOT
NULL`, cambios/remociones de constraints y orden de columnas producen `ZIGMA-BLOCKER`. El
generador nunca infiere `CASCADE`, rename ni conversión de datos; el desarrollador escribe la
operación explícita y `accept-migration` prueba el catálogo resultante.

### Startup versionado

La aplicación ejecuta Liquibase antes de aceptar tráfico. Para aplicar el mismo historial
y terminar sin iniciar HTTP, usá `apply-migrations`. La URL debe ser JDBC; usuario y
password se heredan al hijo mediante variables de ambiente y no aparecen en sus argumentos:

```sh
LIQUIBASE_URL="jdbc:postgresql://localhost:5432/zigma_dev" \
LIQUIBASE_USERNAME=zigma \
LIQUIBASE_PASSWORD=secret \
LIQUIBASE_CHANGELOG=db/changelog-root.yaml \
LIQUIBASE_BIN=/ruta/a/liquibase \
zig build apply-migrations
```

En AIDA, este comando, `run` y `run-backend` se invocan desde `examples/aida/`.
`LIQUIBASE_CHANGELOG` es relativo
a ese directorio. Para ejecutar el servidor directamente, usá el mismo directorio de
trabajo o configurá el changelog y el search path de Liquibase explícitamente.

Liquibase aporta checksums y locking para startups concurrentes. Un error de ejecutable,
conexión, checksum o changeset impide el arranque. `zigma_postgres_executor_ddl` y `libpq` siguen
disponibles, pero no aplican el historial versionado.

### Inicialización y tests

`zig build init-migrations` se usa una sola vez en un sistema sin historia: genera el baseline
sin `IF NOT EXISTS` y el snapshot inicial. Este repositorio ya contiene esa revisión.

Un compañero que clona el historial completo y arranca sobre una base vacía usa el
[arranque normal](README.md#arrancar-aida-con-postgresql).

El validador PostgreSQL compara la estructura resultante con el contrato durante
la aceptación de migraciones y las integraciones. Liquibase conserva el registro
de los changesets aplicados y ejecuta los pendientes al arrancar.

La suite pura no necesita servicios externos. La suite completa fija PostgreSQL
`18.4-alpine3.24` y requiere Docker, libpq y Liquibase 5.0.4:

```sh
zig build test
zig build test-migrations \
  -Dlibpq-prefix="$(brew --prefix libpq)" \
  -Dliquibase-bin=/ruta/a/liquibase
```

Reaplicar `CREATE TABLE IF NOT EXISTS` no es una migración. Producción solo recibe historia
aceptada; nunca calcula diferencias contra una base viva durante startup.

## Repositorio PostgreSQL tipado

El módulo `zigma_postgres_crud` publica `Repository(Model)`. Su binding
`Repository(Model).init(&connection)` conserva el CRUD textual usado por REST y
ofrece `typed(allocator, persistence_codecs)` para casos de uso que trabajan con
valores Zig. Ambas interfaces comparten SQL CRUD, conexión y traducción de errores.
La sesión no conecta a la base ni inicia una transacción al construirse.

El driver se comprueba estructuralmente al compilar: las consultas requieren
`queryParams(allocator, sql, parameters)` y `lastSqlState()`, y devuelven un resultado
propio con `columns`, `rows` y `deinit()`. `execute` usa `execParams`; las transacciones
requieren `begin`, `commit` y `rollback`. El adaptador `zigma_postgres_libpq` cumple
ese contrato; un consumidor también puede usar otro driver o un doble de prueba.

### Codecs de persistencia

`postgres.Codec(T)` convierte entre el tipo no opcional de un dominio y el protocolo
textual de PostgreSQL. Sus dos campos son punteros a funciones con estas firmas:

```zig
encode: *const fn (std.mem.Allocator, T) postgres.CodecError![]const u8,
decode: *const fn (std.mem.Allocator, []const u8) postgres.CodecError!T,
```

`CodecError` contiene `InvalidValue` y `OutOfMemory`. La sesión gestiona `null` sin
invocar el codec: no hace falta escribir un codec para `?T`. El módulo reexporta
`text_codec` (`[]const u8`), `integer_codec` (`i64`) y `boolean_codec` (`bool`), reunidos
como `common_codecs.text`, `.integer` y `.boolean`. El entero se representa en decimal;
el booleano escribe `true`/`false` y lee también `t`/`f`.
Cada `Codec(T)` publica además `Type = T`.

`postgres.defineCodecs(type_defs, codecs)` comprueba en comptime que el registro
cubre todos los dominios declarados, que no agrega nombres desconocidos y que cada
entrada es exactamente `Codec(type_defs.<nombre>.Type)`. Un alias de dominio requiere
su propia entrada aunque reutilice el codec de su tipo base. Por ejemplo, este
registro sirve para un vocabulario formado por los dominios comunes más `importe`:

```zig
const postgres = @import("zigma_postgres_crud");
const type_defs = zigma.defineTypes(zigma.merge(.{
    zigma.common_type_defs,
    .{ .importe = zigma.common_type_defs.integer },
}));
const persistence_codecs = postgres.defineCodecs(type_defs, zigma.merge(.{
    postgres.common_codecs,
    .{ .importe = postgres.integer_codec },
}));
```

Un dominio con representación propia usa
`postgres.Codec(MyType){ .encode = encodeValue, .decode = decodeValue }`.
`encode` puede prestar su entrada durante la consulta; si reserva memoria, debe usar
el allocator recibido. `decode` recibe texto que ya pertenece a la sesión: puede
prestarlo o reservar el valor convertido con su allocator. El codec no debe devolver
referencias a buffers locales ni depender de memoria del resultado del driver.

Los codecs de persistencia no reemplazan `rest.Codec`: estos últimos convierten
JSON y query strings. Tampoco reemplazan los mappings SQL que usa DDL. Por ejemplo,
el consumidor decide que `instante` es un string UTC canónico, lo proyecta como
`TIMESTAMPTZ` y configura por separado sus codecs de entrada HTTP y persistencia.

### Crear y usar una sesión

En el siguiente fragmento, `Model` es el modelo del consumidor y
`persistence_codecs` su registro. La entidad `stock` tiene PK compuesta
`warehouse_id: i64` + `product_id: i64`, `quantity: i64` obligatorio y `note: ?[]const u8`.
`allocator` y una conexión ya abierta pertenecen al llamador:

```zig
var repository = postgres.Repository(Model).init(&connection);
var db = repository.typed(allocator, persistence_codecs);
defer db.deinit();

const key: Model.Key("stock") = .{ .warehouse_id = 7, .product_id = 12 };
const row = try db.get("stock", key); // ?Model.Row("stock")
const rows = try db.select("stock", .{ .warehouse_id = 7 });
// []Model.Row("stock"); .{} seleccionaría todas las filas.
```

Los nombres de entidad y dominio son comptime. En la tabla, `Row`, `Key`, `Patch`
y `Filters` significan los tipos derivados de `Model` para la entidad indicada;
los resultados mostrados son el valor exitoso de una unión de errores.

| Operación | Entrada | Resultado y cardinalidad |
| --- | --- | --- |
| `get(entity, key)` | `Key` completa | `?Row`: cero filas devuelve `null`; más de una es error. |
| `select(entity, filters)` | `Filters` | `[]Row`, posiblemente vacío. |
| `insert(entity, row)` | `Row` completa, incluidos opcionales explícitos | `Row` de `RETURNING`; exige exactamente una fila. |
| `update(entity, key, patch)` | `Key` + `Patch` sin PK | `?Row` de `RETURNING`; `null` si no existe. |
| `delete(entity, key)` | `Key` completa | `?Row` eliminada de `RETURNING`; `null` si no existe. |
| `query(entity, sql, args)` | SQL confiable y tupla de parámetros | `[]Row`; conserva el orden del resultado. |
| `queryOne(entity, sql, args)` | SQL confiable y tupla de parámetros | `?Row`; admite cero o una fila, incluidas escrituras con `RETURNING`. |
| `scalar(domain, sql, args)` | Dominio y tupla de parámetros | Tipo no opcional del dominio; exige una fila y una celda no nula. |
| `execute(sql, args)` | SQL y tupla de parámetros | `void`; admite comandos sin `RETURNING` y descarta resultados tabulares. |
| `param(domain, value)` | Valor del dominio o `null` | Wrapper para una tupla SQL; selecciona un codec sin ejecutar ni reservar. |

`select` combina los filtros presentes por igualdad. `null` significa filtro
ausente; no expresa `IS NULL`. No ofrece ordenación, límite ni comparaciones por
rango: para esos casos se usa SQL propio. `update` omite campos `.unset` y escribe
los `.set`; `.set = null` solo corresponde a campos nullable. Un patch sin cambios
devuelve `EmptyPatch` antes de consultar la base.

`insert` recibe también los valores de la PK; no omite columnas para aplicar defaults
SQL. Una inserción que genere su ID en SQL puede usar `queryOne` con `RETURNING`.

`get`, `select`, `insert`, `update` y `delete` eligen codecs desde los metadatos de
cada campo. No ejecutan validadores REST ni políticas HTTP: el caso de uso debe
aplicar sus reglas de negocio, además de las restricciones de PostgreSQL.

### SQL propio y parámetros

Los valores SQL viajan en una tupla, en orden `$1`, `$2`, etc.; `.{}` representa
cero parámetros. Se aceptan enteros representables en `i64`, booleanos, slices de
bytes, strings literales, opcionales de esos valores y `null`. Los enteros fuera de
rango producen `InvalidValue`; tipos no soportados, como `f64`, fallan al compilar.

```zig
const rows = try db.query("stock",
    "SELECT * FROM stock WHERE warehouse_id=$1 AND quantity >= $2 ORDER BY product_id",
    .{ @as(i64, 7), @as(i64, 3) },
);
const count = try db.scalar("integer", "SELECT count(*) FROM stock", .{});
try db.execute("UPDATE stock SET note=$1 WHERE warehouse_id=$2", .{ null, @as(i64, 7) });
```

La tupla no infiere dominios desde el SQL. Un string usa el codec de texto básico;
para aplicar otro codec se pasa `db.param("instante", fecha)` o
`db.param("importe", amount)`. La codificación y validación ocurren al ejecutar la
consulta, no al construir el wrapper. Un valor `null` evita llamar a `encode`.

El texto SQL no se analiza ni se valida en comptime; debe proceder del programa.
Los parámetros representan valores, no identificadores ni fragmentos SQL.
`query` y `queryOne` exigen todas las columnas de la entidad, con sus nombres y sin
columnas adicionales o duplicadas. El orden de columnas puede variar: la sesión
decodifica por nombre. Para joins o expresiones hay que proyectar y dar alias a las
columnas de la fila esperada; para una única celda se usa `scalar`.

### Transacciones y bloqueo de filas

`db.transaction(context, operation)` invoca `operation(tx, context)` dentro de una
transacción propia, con un intento y el aislamiento predeterminado de la conexión.
El callback devuelve una unión de errores; su resultado exitoso conserva el tipo.
La vista `tx` ofrece las operaciones anteriores y agrega
`getForUpdate(entity, key)`, que devuelve `?Row` mediante `SELECT ... FOR UPDATE`.
Llamar a `db.getForUpdate` fuera de esa vista falla al compilar.

```zig
fn incrementStock(tx: anytype, key: Model.Key("stock")) !Model.Row("stock") {
    const current = (try tx.getForUpdate("stock", key)) orelse return error.StockNotFound;
    const sum = @addWithOverflow(current.quantity, @as(i64, 1));
    if (sum[1] != 0) return error.QuantityOverflow;
    return (try tx.update("stock", key, .{
        .quantity = .{ .set = sum[0] },
    })) orelse error.StockNotFound;
}
// Dentro del caso de uso:
// const updated = try db.transaction(key, incrementStock);
```

`tx` es una vista prestada: no tiene `deinit` ni `transaction`, y no debe guardarse
fuera del callback. Sus resultados pertenecen a `db` y sobreviven al commit.
Al fallar el callback o el commit se intenta rollback conservando el error original.
Si begin falla no se ejecuta el callback ni se revierte una transacción ajena.
No se admiten transacciones anidadas sobre la conexión de libpq.

`db.transactionOptions(context, options, operation)` agrega las mismas opciones
del helper sobre conexiones, sin exponer el driver al caso de uso:

```zig
const updated = try db.transactionOptions(key, .{
    .isolation = .serializable,
    .max_attempts = 3,
}, incrementStock);
```

Repite el callback completo ante `SerializationFailure`, incluido un `40001` del
commit. Tres intentos incluyen el primero; cero intentos o reintentos sin aislamiento
serializable explícito se rechazan al compilar. Los errores de negocio no se reintentan.
Solo se devuelve el resultado confirmado. El contexto y los efectos externos no se
restauran: el callback debe admitir repetición. La arena conserva los resultados
descartados hasta `db.deinit()`, sin invalidar filas obtenidas antes de la transacción.

Las operaciones de la sesión no abren transacciones automáticamente. Cuando una
escritura debe revertirse si falla la decodificación de `RETURNING`, hay que
ejecutarla dentro de `transaction`; el error de decodificación por sí solo no
revierte una escritura ya confirmada fuera de ese bloque.

### Errores

| Error de una operación tipada | Significado |
| --- | --- |
| `InvalidValue` | Falló la codificación de un valor de entrada o un entero SQL no cabe en `i64`; no se ejecuta esa consulta. |
| `EmptyPatch` | No hay campos `.set` en una actualización. |
| `InvalidStoredRow` | Columnas/celdas incompatibles, `NULL` obligatorio o un decoder devolvió `InvalidValue`. |
| `UnexpectedRowCount` | Más de una fila donde se admite cero o una; o cantidad distinta de una en `insert`/`scalar`. |
| `Conflict` | El driver informó `PostgresError` con SQLSTATE de clase `23` (restricciones). |
| `SerializationFailure` | SQLSTATE exactamente `40001`; también se normaliza cuando falla el commit de la sesión tipada. |
| `Unavailable` | `NotConnected`, `ConnectionFailed` o `PostgresError` con SQLSTATE de clase `08`. |
| `DatabaseError` | Otros fallos de consulta/ejecución del driver. |
| `OutOfMemory` | Fallo de reserva; se conserva también cuando proviene de un codec. |

Esta normalización corresponde a las consultas y comandos del repositorio. El
ciclo `begin`/`commit`/`rollback` de `transaction` usa el helper transaccional y puede
propagar errores propios del driver; también conserva los errores de negocio del
callback. La excepción `40001` conserva la categoría `SerializationFailure` aun
cuando el rollback borra los diagnósticos del driver. El adaptador HTTP del consumidor
decide cómo representarla al agotarse los intentos; Supermercado devuelve
`503 / transaction_conflict`.

Una entidad o dominio desconocido, claves incompletas o de tipos incorrectos,
campos faltantes en una fila completa, codecs incompatibles y parámetros SQL no
soportados producen errores de compilación. No son errores runtime recuperables.

### Propiedad y duración de la memoria

La sesión contiene una copia del binding del repositorio y una arena propia. Toma
prestada la conexión: el llamador debe mantenerla válida y cerrarla por separado.
`db.deinit()` libera la arena y no cierra la conexión; debe llamarse una sola vez.
Después de empezar a usarla, la sesión se pasa por puntero y no se copia por valor.

Cada consulta libera su resultado nativo, incluso ante errores, después de copiar y
decodificar los datos. Los slices de filas y los strings devueltos permanecen válidos
hasta `db.deinit()`, también después de otras consultas o del commit. Para conservar
datos después de ese punto hay que copiarlos a memoria del llamador. Los escalares
por valor, como un `i64`, pueden copiarse sin mantener la sesión.

`db.allocator()` y `tx.allocator()` permiten construir resultados del caso de uso
con esa misma duración. No se liberan filas individualmente. Las reservas parciales
de una consulta fallida permanecen en la arena hasta `deinit`; un rollback de base
de datos tampoco reinicia la arena. Conviene delimitar una sesión por solicitud o
caso de uso y serializar su respuesta antes de liberarla.

Las pruebas se ejecutan con `zig build test-postgres-typed`, sin libpq ni servicios.
El [mapa de comandos](docs/build.md#pruebas-de-persistencia-y-sesiones-tipadas)
distingue las suites del framework, las de sus consumidores y las integraciones reales.

## Ejecución transaccional

`zigma_postgres_executor_ddl` recibe el string inmutable y cualquier conexión que implemente
estructuralmente `begin`, `exec`, `commit` y `rollback`. De esa forma la política de
transacción no depende de `libpq` ni de las definiciones del sistema:

```zig
const postgres_executor_ddl = @import("zigma_postgres_executor_ddl");
const postgres_libpq = @import("zigma_postgres_libpq");

const schema_sql = postgres_ddl.createSchemaDdl(aida.Model, mappings);

var connection = postgres_libpq.Connection.init(allocator);
defer connection.deinit();
try connection.connect(database_url);

try postgres_executor_ddl.executeSchema(&connection, schema_sql);
```

El executor abre una transacción propia. Si falla la ejecución o el commit, intenta rollback
sin reemplazar el error original. La conexión debe estar fuera de otra transacción;
`zigma_postgres_libpq` chequea esa precondición. El adaptador es deliberadamente pequeño y
bloqueante: ejecuta SQL confiable, conserva el último diagnóstico de PostgreSQL y no incluye
pool ni concurrencia. Para REST también expone queries de texto parametrizadas, resultados
tabulares owned (incluyendo `NULL`) y el último SQLSTATE; la construcción del CRUD permanece
en `zigma_postgres_crud`.

`zig build test` no necesita PostgreSQL ni `libpq`. La integración real usa un contenedor
descartable, un puerto aleatorio y PostgreSQL 18.4:

```sh
zig build test-postgres -Dlibpq-prefix="$(brew --prefix libpq)"
```

Las rutas de libpq se pueden configurar con estas opciones de build:

| Opción | Efecto |
|---|---|
| `-Dlibpq-prefix=/ruta` | Usa `/ruta/include` para headers y `/ruta/lib` para bibliotecas. |
| `-Dlibpq-include=/ruta` | Usa ese directorio para encontrar `libpq-fe.h`, con prioridad sobre el include del prefijo. |
| `-Dlibpq-lib=/ruta` | Usa ese directorio para encontrar la biblioteca `pq`, con prioridad sobre el lib del prefijo. |

Las prioridades son independientes: se puede sobrescribir solo una ruta y conservar la
otra derivada del prefijo. Sin una ruta explícita ni prefijo, se mantiene la búsqueda
predeterminada de Zig. El descubrimiento de la biblioteca mediante `pkg-config` no
configura automáticamente los includes del paso de traducción de C.

Para instalaciones de Linux con headers y bibliotecas en directorios separados:

```sh
zig build test-postgres \
  -Dlibpq-include="$(pg_config --includedir)" \
  -Dlibpq-lib="$(pg_config --libdir)"
```

`pg_config` debe corresponder a la instalación de libpq que se quiere utilizar. Las
opciones también se aplican a los demás pasos que compilan consumidores de libpq.

### Transacciones de casos de uso

`zigma_postgres_crud.withTransaction(connection, context, operation)` llama a
`operation(connection, context)` dentro de una transacción propia. Conserva el tipo
del resultado del callback y confirma una sola vez. Los errores del callback o del
commit intentan rollback sin reemplazar el error original. Si begin falla, el helper
no ejecuta ni revierte el trabajo de otra transacción. La conexión es estructural;
las pruebas utilizan un doble sin libpq.

`withTransactionOptions` permite elegir el aislamiento de esa transacción y habilitar
reintentos. Ambos helpers y los tipos `IsolationLevel` y `TransactionOptions` también
se publican en `zigma_postgres_transaction`, sin depender de REST, modelos ni libpq;
`zigma_postgres_crud` los reexporta.

```zig
const transactions = @import("zigma_postgres_transaction");

const result = try transactions.withTransactionOptions(
    &connection,
    context,
    .{ .isolation = .serializable, .max_attempts = 3 },
    operation,
);
```

Las opciones son comptime. `isolation` es opcional: `null` (default) conserva el
aislamiento de la sesión mediante `begin()`. Los valores explícitos son
`.read_uncommitted`, `.read_committed`, `.repeatable_read` y `.serializable`;
requieren `beginWithIsolation(level)` en la conexión. PostgreSQL admite el nombre
READ UNCOMMITTED, pero le da el comportamiento de READ COMMITTED. El adaptador libpq
envía `BEGIN ISOLATION LEVEL ...`; no modifica los defaults de la sesión.

`max_attempts` incluye el primer intento y vale `1` por defecto. Un valor cero o
mayor que uno sin aislamiento explícito `.serializable` falla en compilación.
Con reintentos habilitados la conexión también debe exponer `lastSqlState()`.
Solo `error.PostgresError` con SQLSTATE exactamente `40001` repite la operación,
incluidas sus lecturas y decisiones, si falla el cuerpo o el commit. El helper
consulta el diagnóstico antes del rollback, revierte y comienza una transacción
nueva. Los intentos son inmediatos y acotados; al agotarse devuelve el último error.
Si begin falla no hace rollback ni reintenta. Si rollback falla conserva el error
original y se detiene. No reintenta errores de conexión, negocio, unicidad o deadlock.

El callback debe propagar los errores del driver sin convertirlos a respuestas HTTP
y admitir repetición. Los valores, reservas y contexto siguen perteneciendo al
llamador: el helper no restaura el contexto ni deshace efectos externos. Una arena
que abarque toda la operación permite liberar también los resultados de intentos
cuyo commit falló. La respuesta HTTP o cualquier efecto externo se realiza después
del retorno exitoso del helper.

El contrato anterior de `withTransaction` y de `session.transaction` conserva un
solo intento y el aislamiento predeterminado. Cada servicio sigue eligiendo cómo
proteger sus reglas: Supermercado solicita `.serializable` con tres intentos mediante
`session.transactionOptions`, mantiene los bloqueos de fila para modificar/cerrar
un carrito y coordina apertura/publicación con su calendario. La apertura lee también
ambos historiales del catálogo, para que SSI detecte publicaciones concurrentes cuyo
snapshot no ve el carrito recién abierto y obligue a recalcular el corte al reintentar.

`zig build test-transaction` comprueba los dos helpers y las opciones inválidas sin
servicios. `zig build test-postgres -Dlibpq-prefix=...` verifica los cuatro niveles,
su alcance por transacción y conflictos reales entre conexiones en PostgreSQL descartable.

### Auxiliar de integración DDL

`test/integration/postgres_bootstrap.zig` prepara las bases descartables de
`test-postgres` y `test-rest-postgres`. Comparte los mappings de AIDA y genera
`schema_ddl` en compilación; en runtime lee `DATABASE_URL` y aplica el SQL mediante el
ejecutor transaccional. No expone un comando público de arranque.

La aplicación real usa `run` o `run-backend`, que aplican el historial aceptado
de Liquibase. `apply-migrations` permite aplicar ese historial y terminar sin HTTP.
El generador DDL y su ejecutor siguen disponibles como módulos independientes.

## REST CRUD derivado de las entidades

Para seguir el recorrido de una solicitud, empezar por `handle` en `src/rest/api.zig`:
gestiona la arena temporal y selecciona la entidad. `handleEntity` prepara los filtros
y coordina GET, POST, PUT y DELETE. Los detalles de entrada viven en `request.zig`,
los de salida en `response.zig` y las reglas en `validation.zig`. Ninguno de estos
archivos importa el controlador; comparten las declaraciones de `types.zig`.
`codecs.zig` conserva las conversiones entre HTTP/JSON y texto del repositorio.
El repositorio conserva el intercambio de texto/null. `validation.zig` convierte esas
filas a entidades concretas antes de invocar los validadores de negocio. Las familias
de codecs tipados y el repositorio que intercambia filas tipadas siguen pendientes.

`zigma_rest.Api(Model, codecs, validators)` construye el controlador con la política CRUD predeterminada:
produce en compilación la tabla de rutas y el dispatch para todas las entidades.
El tercer argumento es el registro de validadores por entidad; se pasa `.{}` cuando
no hay reglas de negocio. Los codecs se mantienen separados tanto de `TypeDef` como de los
mappings SQL. El framework incluye `text`, `integer` y `boolean`; AIDA agrega `fecha`
como objeto JSON y lo convierte a texto ISO `YYYY-MM-DD` para el repositorio. Para
`email` usa el codec de texto:

```zig
const codecs = rest.defineCodecs(aida.type_defs, zigma.merge(.{
    rest.common_codecs,
    .{
        .fecha = aida_rest.date_codec,
        .email = rest.text_codec,
    },
}));

const Api = rest.Api(aida.Model, codecs, .{});
var api = Api.init(.{});
var repository = postgres_crud.Repository(aida.Model).init(&connection);
```

Las aplicaciones pueden registrar reglas de negocio por entidad sin modificar los
controllers generados. Cada validador recibe la entidad concreta completa, por ejemplo
`aida.Docente`, con sus valores Zig y opcionales. `POST` valida
antes del `INSERT`; para `PUT`, el controller selecciona las filas actuales, aplica el patch
en memoria y valida cada estado resultante antes del `UPDATE`:

```zig
const validators = rest.defineBusinessValidators(aida.Model, .{
    .docentes = rest.BusinessValidator(aida.Docente, aida_rest.ValidationContext){
        .validate = aida_rest.business_validators.docentes.validate,
    },
});

const Api = rest.Api(aida.Model, codecs, validators);
```

La firma del callback es `fn (aida.Docente, aida_rest.ValidationContext) ?rest.BusinessRuleViolation`:
devuelve null o una violación. El registro exige exactamente
`BusinessValidator(Model.Row(entity), Context)` y un mismo tipo de contexto por API;
un struct manual de igual forma, otra entidad o una firma incompatible no compilan.
En AIDA el adaptador llama a `validarDocente(value: Docente, today: Fecha)` y traduce su error de
dominio al código y mensaje públicos, sin buscar columnas ni parsear enteros.

`api.handle(allocator, repository, request, context)` recibe el contexto explícito.
El transporte obtiene ese valor una sola vez por solicitud usando un proveedor de
la aplicación. AIDA usa el día civil en UTC−03:00 fijo para todos los docentes del
mismo PUT; el siguiente request vuelve a consultar el reloj. Con un registro vacío,
`Api.ValidationContext` es `void` y se pasa `{}`. El proveedor y los códigos 422 de
la regla de treinta años se explican en [validators.md](docs/validators.md).

REST convierte la fila textual completa con `postgresToJson`, construye un árbol
`std.json.Value` y obtiene el tipo registrado con `std.json.parseFromValueLeaky`.
No serializa un documento intermedio. SQL NULL se trata fuera de los codecs. Los
repositorios siguen recibiendo parámetros textuales; los codecs y repositorios tipados
son una etapa pendiente.

La arena de la solicitud conserva los datos temporales. La fila se presta al
validador durante la llamada síncrona; no debe retener referencias después de ella.
Los resultados del repositorio se liberan después de utilizarlos, también en errores.
Una conversión imposible produce HTTP 500 sanitizado; `OutOfMemory` de esa conversión
se propaga. El error público `BusinessValidationError` se retiró de los callbacks.

Una regla rechazada responde `422` con el `code` y `message` definidos por la aplicación.
Las entidades sin regla registrada conservan el flujo normal y no realizan la lectura previa
en `PUT`. Estas reglas protegen las escrituras realizadas por esta API, pero no sustituyen un
constraint de base de datos para clientes que escriban por otra vía.

Por cada nombre exacto de entidad se exponen `GET`, `POST`, `PUT` y `DELETE` bajo
`/api/<entidad>`. Los filtros de query usan igualdad y `AND`; su orden en SQL siempre sigue
el orden de campos de la entidad. `POST` exige PK y campos efectivos no-null, `PUT` es parcial
y no modifica PK, y `PUT`/`DELETE` exigen al menos un filtro. Las mutaciones usan
`RETURNING *`.

Los identificadores SQL provienen exclusivamente de las definiciones y se escapan. Todos los
valores viajan mediante `$1`, `$2`, etc.; incluso un valor con forma de inyección nunca se
concatena al SQL. Violaciones PostgreSQL de clase SQLSTATE `23` se devuelven como `409`, una
conexión no disponible como `503`, y los diagnósticos internos no aparecen en HTTP.

### Políticas CRUD y operaciones propias

`ApiWithOptions(Model, codecs, validators, options)` conserva el contrato de `Api` y
permite restringir métodos por entidad:

```zig
const Crud = rest.ApiWithOptions(Model, codecs, validators, .{ .methods = .{
    .carritos = &[_]rest.Method{.GET},
    .productos_precios = &[_]rest.Method{ .GET, .POST },
} });
```

Las entidades omitidas mantienen GET/POST/PUT/DELETE. La política se evalúa antes de
parsear filtros o cuerpos y responde 405 sin llamar al repositorio. `Route.methods`
es un slice de los métodos habilitados. Opciones o entidades desconocidas, métodos duplicados
y `.other` se rechazan durante la compilación. Esta política limita HTTP; el servicio
puede seguir utilizando el repositorio internamente.

`rest.ComposeApi(Crud, Actions)` reserva el prefijo de un controlador propio.
`Actions` declara `prefix`, `ValidationContext`, `init(Config)` y
`handle(allocator, repository, Request, context) !Response`. Se respetan los límites
de segmento al despachar; el prefijo no puede solaparse con una colección CRUD.
Las respuestas y errores del controlador propio no se vuelven a despachar a CRUD.
Ambos reciben el límite de cuerpo y la misma conexión a través del repositorio.
Si CRUD necesita contexto, debe coincidir con el de las acciones; CRUD con contexto
`void` puede combinarse con acciones que sí lo requieren. `routes` conserva los
metadatos de las colecciones, y el controlador de acciones administra sus rutas.

`rest.jsonResponse(allocator, status, value)` y
`rest.errorResponse(allocator, status, code, message)` permiten construir respuestas
con la misma representación JSON; sus cuerpos pertenecen al allocator recibido.

El servicio de caja de Supermercado utiliza esta composición para abrir, modificar,
consultar y cerrar carritos. Sus tablas operativas solo admiten GET por CRUD; precios
y promociones permiten incorporar versiones sin editar las anteriores. El servicio
y su SQL pertenecen al consumidor; el framework no conoce esas operaciones.

### Validación civil de Fecha

El dominio [Fecha](examples/aida/src/aida.zig) conserva los campos `año: u16`,
`mes: u8` y `día: u8`. Sus operaciones son puras, utilizables en runtime y comptime,
y no dependen de HTTP, PostgreSQL ni allocators:

| Operación | Firma | Comportamiento |
| --- | --- | --- |
| Validar | `validate(self: Fecha) error{InvalidDate}!void` | Comprueba año, mes y cantidad de días del mes. |
| Leer ISO | `fromIso(bytes: []const u8) error{InvalidDate}!Fecha` | Exige diez bytes `YYYY-MM-DD`, con dígitos ASCII y una fecha válida. |
| Escribir ISO | `toIso(self: Fecha) error{InvalidDate}![10]u8` | Valida y devuelve diez bytes propios, con ceros iniciales. |
| Edad civil | `ageOn(self: Fecha, today: Fecha) error{InvalidDate, FutureDate}!u16` | Valida ambas fechas y devuelve años cumplidos; rechaza nacimientos futuros. |

La edad se calcula por cumpleaños, sin aproximarla por segundos. Para nacidos el
29 de febrero, el cumpleaños cae el 1 de marzo en años no bisiestos. El método no
consulta el reloj: el llamador proporciona el día de referencia.

El rango es inclusivo: `0001-01-01` a `9999-12-31`. Se aplica el calendario gregoriano
en todo el rango: un año es bisiesto si es divisible por 4, excepto los divisibles
por 100 que no sean divisibles por 400. Por eso 1900 y 2100 no admiten el 29 de febrero,
pero 2000 y 2024 sí. El parsing ISO rechaza signos, espacios, componentes incompletos
y timestamps.

```zig
const fecha = try aida.Fecha.fromIso("2024-02-29");
const iso: [10]u8 = try fecha.toIso();
// Un literal no se valida automáticamente al construirse.
const impossible: aida.Fecha = .{ .@"año" = 2025, .mes = 2, .@"día" = 30 };
try impossible.validate(); // error.InvalidDate
```

[fecha_wire.zig](examples/aida/src/fecha_wire.zig) adapta esas operaciones al codec
REST. POST y PUT siguen recibiendo un objeto `{"año":2024,"mes":2,"día":29}`;
un string ISO en el cuerpo no reemplaza al objeto. Los filtros admiten ISO o un
objeto JSON, codificado para su uso en la URL. El codec copia el ISO al allocator
de la solicitud y convierte los resultados textuales a un objeto `std.json.Value`
en orden `año`, `mes`, `día`, sin generar y volver a parsear un documento JSON.
Los campos nullable mantienen `null`; REST lo maneja sin invocar el codec.

Una fecha inválida en POST, PUT o filtros produce `400 invalid_request` antes de
consultar o modificar el repositorio. Esto se aplica a cualquier campo que utilice
el codec `fecha`; no requiere un validador de negocio por entidad. Una fecha almacenada inválida o fuera de rango
produce un 500 sanitizado: `invalid_repository_result` durante la respuesta o
`business_validation_error` al preparar una validación de negocio. Las reglas de
negocio conservan su respuesta 422.

`InvalidDate` se traduce a `CodecError.InvalidValue`; `OutOfMemory` se propaga hasta
`Api.handle`, incluido el parsing y la serialización, sin convertirse en una respuesta
400 ni en datos almacenados inválidos. Los temporales se liberan con la arena de la
solicitud y el llamador conserva la responsabilidad de liberar `Response.body`.

Agregar métodos al struct no valida literales Zig ni deserializaciones arbitrarias:
otros adaptadores deben llamar estas operaciones explícitamente. WASM todavía solo
construye la forma del objeto; no invoca la validación civil local. La UI conserva su
widget de fecha y el backend valida las solicitudes recibidas. La columna PostgreSQL
sigue siendo `DATE`, sin cambios de schema ni migraciones.

### Servidor AIDA completo

[El README explica cómo arrancar AIDA](README.md#arrancar-aida) sobre una base vacía o
con migraciones pendientes. El servidor aplica primero el historial aceptado con Liquibase,
después abre libpq y finalmente comienza a aceptar solicitudes HTTP.

El adapter de referencia procesa una request por conexión y una conexión por vez, con headers
de hasta 16 KiB y body de hasta 1 MiB. Es deliberadamente simple: todavía no incluye auth,
TLS, paginación, pooling ni concurrencia. El adaptador de referencia sí agrega CORS
permisivo (`Access-Control-Allow-Origin: *` y respuesta `OPTIONS`) para el frontend de
ejemplo en otro origen.

La suite pura valida routing, codecs, JSON y SQL exacto sin servicios externos. La integración
HTTP real usa un PostgreSQL descartable y un puerto aleatorio:

```sh
zig build test-rest-postgres -Dlibpq-prefix="$(brew --prefix libpq)"
```

## Instalación de Liquibase en Linux

Comandos para instalar Liquibase Community 5.0.4 en Linux:

```sh
wget -O- https://repo.liquibase.com/liquibase.asc | gpg --dearmor > liquibase-keyring.gpg && \
cat liquibase-keyring.gpg | sudo tee /usr/share/keyrings/liquibase-keyring.gpg > /dev/null && \
echo 'deb [arch=amd64 signed-by=/usr/share/keyrings/liquibase-keyring.gpg] https://package.liquibase.com stable main' | \
sudo tee /etc/apt/sources.list.d/liquibase.list
```

```sh
sudo apt-get install liquibase=5.0.4
```

Después de instalarlo, comprobá la versión y agregá el driver JDBC PostgreSQL:

```sh
liquibase --version                 # Debe informar 5.0.4.
liquibase lpm add postgresql
```

Si el JAR se instala en `liquibase_libs/` del directorio actual, configurá
`LIQUIBASE_CLASSPATH` con su ruta absoluta para ejecutar desde otros directorios.
También podés instalar el driver en `lib/` de Liquibase; ver su
[resolución de archivos y classpath](https://docs.liquibase.com/community/user-guide-5-0/how-does-liquibase-find-files).

## Licencia

MIT. Ver [LICENSE](LICENSE).
