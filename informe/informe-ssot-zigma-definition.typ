#import "@preview/fletcher:0.6.0" as fletcher: diagram, node, edge

#set document(
  title: "Single Source of Truth e implicaciones para el diseño de aplicaciones: el framework zigma-definition",
  author: "Informe de proyecto",
)

#set page(
  paper: "a4",
  margin: (x: 2.2cm, y: 2.2cm),
  numbering: "1",
  header: context {
    if counter(page).get().first() > 1 {
      set text(size: 8.5pt, fill: luma(90))
      grid(
        columns: (1fr, auto),
        align: (left, right),
        [zigma-definition · SSOT],
        [Informe de proyecto],
      )
      v(0.3em)
      line(length: 100%, stroke: 0.4pt + luma(180))
    }
  },
  header-ascent: 30%,
)

#set text(
  lang: "es",
  font: "Liberation Serif",
  size: 11pt,
)
#show raw: set text(font: "Liberation Mono", size: 0.9em)
#set par(
  justify: true,
  leading: 0.68em,
  spacing: 0.9em,
  first-line-indent: 1.15em,
)
#set heading(numbering: "1.1")
#show heading: set block(above: 1.45em, below: 0.75em)
#show heading.where(level: 1): set text(size: 13.5pt)
#show heading.where(level: 2): set text(size: 12pt)
#set list(indent: 1.1em, spacing: 0.6em)
#set enum(indent: 1.1em, spacing: 0.6em)
#set figure(gap: 0.7em)
#show figure: set block(breakable: false, above: 1.2em, below: 1.25em)
#show figure.caption: set text(size: 9.5pt)
#show figure.caption: set align(left)
#show table: set text(size: 10pt)
#show link: underline

// Código inline sin cajas grises que saturan el párrafo.
#show raw.where(block: false): it => {
  set text(font: "Liberation Mono", size: 0.88em)
  it
}

#let decision(title, body) = {
  set par(first-line-indent: 0pt)
  block(width: 100%, above: 0.95em, below: 0.55em, sticky: true)[
    #text(weight: "bold", title).
  ]
  body
}

#v(0.4em)
#align(center)[
  #block(width: 88%)[
    #text(size: 17.5pt, weight: "bold")[
      Single Source of Truth e implicaciones\
      para el diseño de aplicaciones
    ]
    #v(0.45em)
    #text(size: 12.5pt)[_zigma-definition_]
  ]
]

#v(0.95em)

= Introducción y motivación

Al construir una aplicación transaccional, la misma estructura del dominio se repite en varios lugares a la vez. Hay que declarar columnas y restricciones en la base de datos; exponer esos mismos campos en una API REST; armar formularios y listados en el frontend; serializar y deserializar valores entre capas; y aplicar reglas de negocio que dependen de combinaciones concretas de campos. Si cada capa mantiene su propia copia de esa descripción, el sistema es propenso a errores.

Esa duplicación tiene costos concretos. Un cambio de dominio (agregar un campo, cambiar la estructura de una clave primaria, renombrar un atributo, agregar una clave foránea) exige editar scripts SQL, controladores, tipos de la aplicación, pantallas y validadores. Cuando alguna de esas piezas queda desactualizada respecto de las demás, aparecen inconsistencias difíciles de detectar: la base acepta un valor que la UI no muestra, la API rechaza un payload que el formulario envía, o dos capas interpretan la nulabilidad de un mismo campo de manera diferente. El costo de evolucionar el sistema crece con cada representación paralela.

La idea de _single source of truth_ (SSOT) responde a ese problema: describir el dominio una sola vez, de forma canónica, y derivar de esa descripción el resto de los artefactos. En el diseño de aplicaciones, esa idea se formula a veces como SSOTIGAD (_Single Source Of Truth Implies Good Application Design_): si la descripción compartida es suficientemente rica y está bien tipada, las tablas, los endpoints, las pantallas, los serializadores y los validadores pueden generarse o componerse a partir de ella, en lugar de mantenerse a mano en paralelo.

Existen otras aproximaciones que atacan partes del mismo problema. Los ORMs suelen partir del modelo de objetos o de tablas y generar consultas; esquemas OpenAPI o GraphQL permiten generar clientes y stubs de servidor; enfoques _schema-first_ toman un dialecto SQL o un IDL como origen. Todas estas alternativas reducen alguna forma de repetición, pero a menudo dejan fuera alguna capa (por ejemplo, la UI), o acoplan el contrato a un motor de persistencia concreto, o no imponen en tiempo de compilación que las capas derivadas coincidan con la definición. Este trabajo no compara esas vías en profundidad: solo las menciona para situar el problema.

zigma-definition es un framework en Zig que formaliza un vocabulario descriptivo para sistemas (tipos de dominio, entidades, campos, claves primarias, claves únicas y foráneas) y, a partir de ese contrato, deriva tipos estáticos, una API REST CRUD, estructura PostgreSQL con migraciones versionadas, un catálogo JSON y un frontend WASM. El sistema de ejemplo, AIDA, ilustra el enfoque de punta a punta.

= Objetivos y alcance

El objetivo de este trabajo es mostrar cómo un vocabulario descriptivo, escrito una vez como valores fuertemente tipados en tiempo de compilación, alcanza para derivar las piezas habituales de una aplicación, manteniendo coherencia entre ellas.

El alcance incluye:

- Núcleo descriptivo del framework: dominios, records, entidades, modelo normalizado y tipos derivados
- Módulos generadores e independientes: serialización JSON y catálogo, REST CRUD, DDL y CRUD PostgreSQL, migraciones con Liquibase, y frontend WASM;
- AIDA: ejemplo que instancia el vocabulario en un dominio académico y compone backend y frontend.

#text(fill: red)[Quedan fuera de alcance una comparación exhaustiva con ORMs u otros generadores, el detalle operativo de un despliegue en producción, y el binding automático completo de reglas de negocio nombradas en el contrato hacia validadores ejecutables (hoy las reglas aportan metadatos; los validadores REST se registran de forma explícita). Esos límites se retoman en las conclusiones.]

= Enfoque: contrato descriptivo como SSOT

== Idea general

El contrato descriptivo para zigma-definition se escribe en Zig. Ese contrato asocia nombres de dominio a tipos de ejecución, describe records y entidades (records más claves y relaciones), y se valida en compilación. El núcleo normaliza esa descripción y los generadores recorren el modelo resultante sin reinterpretar la semántica del dominio.

La arquitectura es deliberada: el núcleo descriptivo no importa ni conoce REST, PostgreSQL ni el frontend. Esos módulos reciben el mismo modelo y producen artefactos distintos. Así, el SSOT permanece estable aunque se agreguen o reemplacen generadores.

#figure(
  {
    set text(font: "Liberation Sans", size: 9.5pt)
    let ink = luma(45)
    let core-fill = rgb("#E8EEF4")
    let leaf-fill = rgb("#F7F8FA")
    diagram(
      spacing: (10mm, 14mm),
      node-stroke: 0.8pt + ink,
      edge-stroke: 0.85pt + luma(90),
      node-inset: 9pt,
      node(
        (1.5, 0),
        [*Contrato descriptivo*],
        corner-radius: 5pt,
        fill: core-fill,
        width: 42mm,
      ),
      edge((1.5, 0), (1.5, 1), "-|>", stroke: 0.9pt + ink),
      node(
        (1.5, 1),
        [*Núcleo zigma*],
        corner-radius: 5pt,
        fill: rgb("#D5E0EB"),
        width: 42mm,
      ),
      edge((1.5, 1), (0, 2.35), "-|>"),
      edge((1.5, 1), (1, 2.35), "-|>"),
      edge((1.5, 1), (2, 2.35), "-|>"),
      edge((1.5, 1), (3, 2.35), "-|>"),
      node((0, 2.35), align(center)[REST], corner-radius: 4pt, fill: leaf-fill, width: 28mm),
      node(
        (1, 2.35),
        align(center)[PostgreSQL\ y migraciones],
        corner-radius: 4pt,
        fill: leaf-fill,
        width: 32mm,
      ),
      node((2, 2.35), align(center)[Frontend WASM], corner-radius: 4pt, fill: leaf-fill, width: 36mm),
      node((3, 2.35), align(center)[JSON catálogo], corner-radius: 4pt, fill: leaf-fill, width: 30mm),
    )
  },
  caption: [El contrato alimenta el núcleo; los generadores independientes proyectan el mismo modelo a distintas capas.],
) <fig-arquitectura>

== Vocabulario del núcleo

=== Tipos de dominio
Lo tipos de dominio se definen utilizando `TypeDef` (que contiene un tipo de Zig) y se agrupan y verifican utilizando `defineTypes`. Esta función verifica que una colección de tipos de dominio sea un struct de `TypeDef` y ninguno de los tipos que contiene sea opcional.
El framework aporta `common_type_defs` como base:
```zig
pub const common_type_defs = defineTypes(.{
    .text = TypeDef{ .Type = []const u8 },
    .integer = TypeDef{ .Type = i64 },
    .boolean = TypeDef{ .Type = bool },
});
```
El sistema puede combinarlos con los propios utilizando `merge` (por ejemplo, en AIDA, `fecha` como struct y `email` reutilizando `text`).

=== Records

Un record es un conjunto de campos, donde cada campo declara al menos su tipo de dominio y opcionalmente puede definir:

- `label`: nombre legible para humanos o pantallas.
- `nullable`: si el valor puede ausentarse.
- `is_name`: si el campo es un identificador para la fila en pantallas.
- `description`: texto auxiliar para humanos o generadores.

`record(type_defs, .{...})` verifica la estructura de los campos y que los tipos de dominio que utilizan existan dentro de los declarados. En AIDA, por ejemplo:

```zig
pub const docente = zigma.record(type_defs, .{
    .docente = .{ .type = "text" },
    .nombres = .{ .type = "text", .nullable = false },
    .jefe = .{ .type = "text" },
    // ...
});
```

`RecordInstanceType` deriva el struct de valores de runtime (`T` o `?T` según nulabilidad).

=== Definiciones de entidad

Una *definición* (`*_def`) agrega al record las restricciones del sistema: `fields` (el record), `pk` obligatoria y, opcionalmente, `fks`, `uks` y `rules`. Las `rules` registran qué campos intervienen en ciertas funciones de negocio, pero no ejecutan nada. Las claves foráneas nombran la entidad destino con un string, no con un valor Zig: eso mantiene la def serializable y permite relaciones circulares o reflexivas; sus campos pueden listarse por nombre común o mapearse origen→destino cuando difieren.

```zig
pub const docente_def = .{
    .pk = .{"docente"},
    .fks = .{ .jefe = .{ .entity = "docentes", .fields = .{ .jefe = "docente" } } },
    .fields = docente,
};
```

=== Entidades

`Entity(type_defs, definition)` construye el tipo concreto de una fila a partir de la definición: usa los `fields` y la `pk`, resuelve cada campo contra los tipos de dominio (`T` o `?T` según nulabilidad) y fuerza no-null en la clave primaria. El resultado es un struct de datos puro, sin metadatos ni métodos. Lo que no entra en el tipo (`fks`, `uks`, `rules`) queda en la def.

```zig
pub const Docente = zigma.Entity(type_defs, docente_def);
```

=== Registro

El *registro* (`entity_defs`) es el índice del sistema: un nombre plural (tabla o ruta) apunta al tipo concreto y a su definición. El tipo no conserva la def con la que se construyó; el registro vuelve a declarar ese par bajo un nombre estable que comparten REST, el catálogo JSON, las seeds y `Model.Row(...)`. `defineEntities` valida el mapa completo (en particular las FKs entre entidades); `Framework` exige que cada `.Type` sea exactamente `Entity(type_defs, .definition)`.

```zig
pub const entity_defs = zigma.defineEntities(.{
    .docentes = .{ .Type = Docente, .definition = docente_def },
    // ...
});
```

Sin el registro, records, definiciones y tipos quedarían sueltos; con él, el contrato se vuelve un mapa nombrado que generadores y lógica tipada recorren por el mismo nombre.

=== Convención Def → Info

Cada concepto descriptivo aparece en dos formas:

- *Def* (_definition_): lo que escribe quien define el sistema. Es un literal anónimo con lo semánticamente necesario; lo que admite default razonable se omite.
- *Info*: la Def completada de forma determinística. Es lo que consumen los generadores.

`completeRecord` y `completeEntity` realizan esa normalización. No es normalización de bases de datos: es explicitar defaults y unificar formas para que REST, PostgreSQL, JSON y el frontend no reinterpreten a mano la semántica del dominio.

#figure(
  table(
    columns: (0.46fr, 0.54fr),
    align: (left, left),
    stroke: 0.45pt + luma(140),
    inset: (x: 9pt, y: 7pt),
    fill: (_, y) => if y == 0 { luma(240) } else if calc.odd(y) { luma(250) } else { white },
    table.header[*En la Def*][*En la Info*],
    [`nullable` omitido], [Siempre presente (`true` en el record).],
    [`label` omitido], [Nombre del campo, con `_` reemplazado por espacio.],
    [`is_name` / `description` omitidos], [`false` / cadena vacía.],
    [Campo de la PK], [`nullable = false`, sin alterar el record original.],
    [FK como lista o como mapa], [Siempre mapa origen→destino.],
    [PK con duplicados], [Lista deduplicada, preservando el orden de primera aparición.],
    [`fks` / `uks` / `rules` omitidos], [Presentes (vacíos si no se declararon).],
  ),
  caption: [Normalización Def→Info: defaults explicitados y formas unificadas.],
) <tab-def-info>

*`defineEntities`.* Comprueba el registro completo del sistema, en particular el lado global de las FK: la entidad destino existe y los campos destino son su PK completa o una UK.

*`extractPk` / `mergePk` / `merge`.* Permiten heredar y componer claves y campos sin duplicar declaraciones. `extractPk` toma los campos de la PK de otra definición; `merge` combina structs (gana el último valor, orden de primera aparición); `mergePk` une listas de nombres de clave sin repeticiones. Así entidades como cursos, clases o presencias se construyen reutilizando claves ya definidas.

*`Framework` / `Model`.* Dado `type_defs` y `entity_defs`, comprueba que cada `.Type` sea exactamente `Entity(type_defs, .definition)` y expone:

- `Model.info`: metadatos ya normalizados (Info) de todas las entidades; no incluye valores `type` de Zig ni funciones, de modo que el catálogo pueda viajar a JSON, snapshots y el frontend sin arrastrar el sistema de tipos del lenguaje;
- `Model.Row(nombre)`: el tipo concreto registrado;
- `Model.Patch(nombre)`: campos no-PK para actualizaciones parciales;
- `Model.Filters(nombre)`: filtros de igualdad tipados.

Los tipos de ejecución y el registro entidad↔tipo viven aparte de `Model.info`. Con eso, lógica de negocio tipada y generadores que recorren entidades por nombre comparten la misma fuente.

*Reglas declaradas (`rules`).* Una entidad puede declarar dependencias de reglas (qué campos intervienen). En esta etapa aportan metadatos comprobados en compilación; no registran ni ejecutan validadores automáticamente. La validación de negocio en REST se compone aparte sobre el tipo concreto completo.

= Cómo el proyecto resuelve el SSOT

Esta sección recorre las capas derivadas: qué se escribe una vez en el contrato y qué se obtiene sin redefinir el dominio.

== Tipos concretos en compilación

Quien define el sistema escribe records y definiciones de entidad. `Entity` y `Framework` derivan de ahí los tipos de fila. Un cambio de campo o de nulabilidad actualiza el tipo Zig y, si el registro quedó desfasado, la compilación falla. `Model.Row("docentes")` coincide con el tipo `Docente` registrado: no hay una segunda declaración “para la API” distinta de la del dominio.

También se derivan `Patch` y `Filters`, de modo que actualizaciones parciales y consultas por igualdad respeten la misma forma de campos y dominios.

== Validación temprana del contrato

El criterio de experiencia de desarrollo del framework es detectar errores en el lugar donde se escribe el contrato. `defineTypes`, `record`, `Entity`, `defineEntities` y `Framework` emiten errores de compilación con mensajes pensados para el autor del sistema (campos inexistentes en una FK, destino inválido, tipo registrado incompatible, etc.).

Además de tests positivos en runtime y con asserts en tiempo de compilación, el proyecto incluye casos que *deben fallar al compilar*: fragmentos que ejercitan rechazos esperados. Así el SSOT no solo describe el sistema válido; también cierra caminos inválidos antes de ejecutar generadores o servidores.

== REST CRUD

El módulo REST compone, a partir de `Model`, el enrutado y la secuencia CRUD sobre `/api/{entidad}`. Codecs de dominio convierten valores textuales o JSON hacia los dominios del sistema. Los validadores de negocio se registran explícitamente por entidad: reciben el tipo concreto (`Model.Row(...)`) y devuelven una violación o éxito. POST construye la fila completa (completando opcionales omitidos con null), valida e inserta; PUT combina el patch con filas existentes, valida y actualiza; GET y DELETE no ejecutan esos validadores.

La frontera con el repositorio puede seguir siendo textual; la conversión a entidad concreta ocurre en la capa de validación. El transporte HTTP de referencia es secuencial y bloqueante; el mismo controlador sirve tanto a un backend en memoria (pruebas) como a uno respaldado por PostgreSQL.

== PostgreSQL: DDL, CRUD y migraciones

Los tipos SQL no se mezclan con `TypeDef`: un _mapping_ explícito asocia cada dominio a un tipo SQL. El generador de DDL produce `CREATE TABLE` con columnas, PK, UK y FK a partir de `Model`. El CRUD parametrizado se deriva de las mismas entidades.

Para schemas versionados, las entidades siguen siendo el estado deseado. Un snapshot canónico aceptado representa el último estado histórico; un _diff_ produce un draft de migración (SQL Liquibase) con hashes de origen y destino. Operaciones riesgosas (drops, posibles renames, columnas nuevas no nulas, casts, cambios de constraints, etc.) se marcan como bloqueos explícitos: el generador no infiere `CASCADE`, renombres ni conversiones de datos. Solo tras reproducir el cambio en PostgreSQL y verificar el catálogo se acepta el draft en el historial inmutable. En el arranque de la aplicación se aplican únicamente changesets ya aceptados; la compilación del contrato no abre conexiones a la base.

== JSON y frontend WASM

Desde `Model` se serializa un catálogo de entidades (dominios, nulabilidad efectiva, metadatos útiles para controles) hacia el cliente. El frontend WASM construye la página a partir de ese catálogo y habla con la misma API `/api/{entidad}`. La construcción de filas tipadas en el cliente reutiliza `Model.Row`, de modo que la forma de los datos no se redefine en JavaScript a mano.

Widgets y título de página pueden componerse del lado del consumidor; lo relevante para el SSOT es que la estructura visible de campos y entidades proviene del mismo modelo que REST y PostgreSQL.

== Ejemplo AIDA

AIDA describe un sistema de alumnos con el vocabulario del framework: tipos propios (`fecha`, `email`), records reutilizados, entidades independientes (docentes, materias, periodos, alumnos) y entidades que heredan claves (cursos, clases, preguntas, opciones, inscripciones, presencias, mesas). Incluye una FK reflexiva en docentes y dos FKs distintas hacia docentes en mesas (presidente y vocal).

Sobre ese contrato se componen codecs y validadores REST, mappings PostgreSQL, seeds para el backend de prueba, el servidor con migraciones Liquibase y el frontend. Un cambio en el contrato —por ejemplo un campo nuevo o una restricción— se propaga a tipos, API, schema y catálogo a través de las mismas definiciones, en lugar de editar cada capa por separado.

= Decisiones de diseño relevantes

#decision[Definiciones como literales comptime][
  El contrato se escribe con structs anónimos validados por funciones del framework, sin transformar el valor a un tipo “menos preciso”. Se conserva qué propiedades omitió el autor; los defaults viven en la capa Info. Eso mejora la precisión del tipado y la claridad de los diagnósticos.
]

#decision[Núcleo desacoplado de los generadores][
  El descriptor no importa SQL ni HTTP. Los generadores dependen del contrato, no al revés. Se puede probar el modelo sin PostgreSQL, sustituir el transporte HTTP o agregar un generador nuevo sin contaminar el vocabulario.
]

#decision[FK por nombre de entidad][
  Referenciar el destino con un string habilita ciclos y reflexividad, y mantiene el contrato serializable (snapshots, catálogo). La validación se parte en local (campos origen) y global (destino y claves).
]

#decision[`Model.info` solo metadatos serializables][
  Los tipos Zig y las funciones no viajan en la representación que consumen JSON, migraciones y frontend. La identidad de tipos se garantiza en el registro y en `Framework`, no embebiendo `type` en el catálogo.
]

#decision[Mappings SQL explícitos][
  El dominio de aplicación no depende de PostgreSQL. El mismo `TypeDef` puede mapearse a SQL de formas distintas; el contrato permanece portable respecto del motor.
]

#decision[Migraciones conservadoras][
  Ante ambigüedad o riesgo de pérdida de datos, el flujo genera bloqueos en lugar de adivinar. La aceptación exige evidencia en un schema real. Eso alinea el SSOT con un historial auditable: el estado deseado está en las entidades; el estado aceptado, en snapshot y changesets; la base se pone al día aplicando historia, no recalculando diffs en producción.
]

#decision[Validadores de negocio explícitos sobre tipos concretos][
  Aunque `rules` declare dependencias en el contrato, la ejecución automática completa aún no está ligada a esos nombres. REST exige un registro tipado `BusinessValidator(Model.Row(entidad))`, de modo que la lógica de negocio opere sobre la fila real y no sobre mapas ad hoc.
]

= Evaluación y evidencia

La coherencia del SSOT se verifica en varios niveles:

- *Tests de contrato y modelo*: comportamiento de records, entidades, nulabilidad, `Framework`, patches y filtros; asserts en tiempo de compilación donde el resultado debe ser conocido estáticamente.
- *Casos de no-compilación*: fragmentos que deben producir mensajes de error esperados; el build solo los considera exitosos si el rechazo coincide. Equivalen a asegurar que el contrato inválido no “pasa desapercibido”.
- *JSON y catálogo*: serialización, escaping, nulabilidad publicada hacia el frontend.
- *REST*: routing, codecs, validación tipada y respuestas; backend en memoria para ejercitar la API sin servicios externos.
- *PostgreSQL e integraciones*: DDL, CRUD, migraciones (idempotencia, rollback, checksums) y REST sobre base descartable, en pasos de build separados que sí requieren Docker, libpq y Liquibase.

AIDA funciona como prueba de integración conceptual: el mismo `Model` alimenta validadores (`validarDocente` sobre `Docente`), API, schema y UI. La evidencia buscada no es un benchmark de rendimiento, sino que un único contrato baste para mantener alineadas esas capas y que las desviaciones se detecten al compilar o al aceptar migraciones.

= Conclusiones y trabajo futuro

La motivación de partida —evitar el drift entre base de datos, API, interfaz y reglas al duplicar la descripción del dominio— se aborda en zigma-definition con un contrato descriptivo en Zig que actúa como única fuente de verdad estructural. El núcleo normaliza Def→Info y deriva tipos; módulos independientes proyectan ese modelo a REST, PostgreSQL versionado, JSON y frontend. El ejemplo AIDA muestra que un dominio no trivial (herencia de claves, FKs reflexivas y múltiples FKs al mismo destino) se expresa en ese vocabulario y se consume de punta a punta.

Los límites actuales marcan el trabajo futuro más natural: completar el binding automático de reglas nombradas a validadores (y su posible exposición en WASM), madurar la experiencia del frontend generado, y seguir ampliando el conjunto de artefactos derivados sin romper el desacople del núcleo. Incluso con esos frentes abiertos, el diseño ya ilustra la tesis SSOTIGAD: una descripción compartida, tipada y validada en compilación, implica que el resto de la aplicación pueda construirse como proyección de esa descripción en lugar de como copias mantenidas a mano.

= Referencias

#set enum(numbering: "1.", spacing: 0.75em)
+ Zig Software Foundation. _The Zig Programming Language_ (documentación del lenguaje y biblioteca estándar; el proyecto utiliza una versión de desarrollo 0.17).
+ Liquibase. _Liquibase Community_ (aplicación de changesets versionados; el flujo de migraciones del proyecto se integra con la edición Community).
+ Principio de _single source of truth_ en diseño de sistemas de información: idea general de una representación canónica del dominio desde la cual se derivan vistas y artefactos, aplicada aquí al diseño de aplicaciones (SSOTIGAD).
