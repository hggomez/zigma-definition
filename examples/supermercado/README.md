# Supermercado

Aplicación independiente de Zigma con frontend WASM, API PostgreSQL con CRUD y servicio de caja, y migraciones
Liquibase para las ocho entidades del MER. Depende de la biblioteca mediante `../..`;
no importa AIDA. Su build y sus pruebas pertenecen al consumidor.

## Estructura y alcance

| Archivo | Responsabilidad |
| --- | --- |
| [src/supermercado.zig](src/supermercado.zig) | Definiciones con campos inline, tipos concretos, registro y `Model`. |
| [src/system.zig](src/system.zig) | Contrato inyectado en el frontend genérico. |
| [src/postgres.zig](src/postgres.zig) | Codecs de persistencia, mappings, snapshot canónico y DDL inicial. |
| [src/rest.zig](src/rest.zig) | API pública, políticas CRUD y publicación de versiones. |
| [src/domain_rest.zig](src/domain_rest.zig) | Codecs y validaciones tipadas por fila. |
| [src/cashier.zig](src/cashier.zig) | Apertura, cambios, consulta y cierre transaccional del carrito. |
| [src/cashier_calendar.zig](src/cashier_calendar.zig) | Bloqueo y orden temporal entre aperturas y publicaciones. |
| [src/cashier_http.zig](src/cashier_http.zig) | Rutas de caja, entrada estricta y errores HTTP. |
| [src/validation_context.zig](src/validation_context.zig) | Referencia temporal del servidor por solicitud. |
| [src/instant.zig](src/instant.zig) y [src/instant_wire.zig](src/instant_wire.zig) | Calendario compartido y conversión de TIMESTAMPTZ a UTC. |
| [src/pricing.zig](src/pricing.zig) | Selección temporal y cálculo exacto por renglón. |
| [build/modules.zig](build/modules.zig) | Módulos nativos compartidos por aplicación y pruebas. |
| [build/application.zig](build/application.zig) | Composición de frontend, runtime y migraciones mediante la API pública del framework. |
| [build/tests.zig](build/tests.zig) | Suites propias y rechazos de compilación. |
| [db/](db/) | Snapshot aceptado, changelog y baseline de las ocho tablas; se publica con la app. |

El servicio abre carritos vacíos, selecciona versiones vigentes a su apertura,
recalcula descuentos y subtotal al modificar renglones y emite el ticket en una
transacción. El CRUD público protege esos datos contra escrituras directas.
El frontend actual sigue siendo la página genérica de entidades; la pantalla de caja
se incorporará por separado y utilizará las rutas descritas más abajo. El pago sigue
siendo externo; cerrar el carrito representa la emisión solicitada tras ese pago.

Los importes HTTP y los controles del frontend usan **centavos enteros** (199 equivale
a 1,99 unidades monetarias). Los instantes de entrada usan exclusivamente
`YYYY-MM-DDTHH:mm:ss.SSSZ`; la salida normaliza el formato ISO de PostgreSQL a UTC. Publicar precios o
promociones sin `vigencia_desde` toma la hora del servidor.
Se rechazan calendarios inválidos y fracciones de milisegundo que perderían precisión.

Los errores de formato devuelven 400. Las reglas por fila devuelven 422: precios y
cantidades positivos, grupos positivos, porcentajes de 1 a 100, estados
`abierto`/`cerrado`/`cancelado`, totales no negativos y descuentos de renglón entre cero
y su importe bruto, sin desbordar `i64`. En PUT se valida la fila completa resultante.
Las violaciones de PK, UK y FK devuelven 409. Las referencias opcionales conservan `null`.
Las reglas numéricas se aplican en REST; el baseline genera claves, tipos y nulabilidad,
pero no agrega `CHECK` SQL para esas reglas de negocio.

## Compilar y ejecutar

Desde `examples/supermercado/`, con la versión de Zig indicada en el manifest:

```sh
zig build frontend      # solo zig-out/frontend/, sin libpq ni servicios
zig build check-schema  # compara el modelo con db/schema.snapshot.json
zig build check -Dlibpq-prefix=/opt/homebrew/opt/libpq
zig build -Dlibpq-prefix=/opt/homebrew/opt/libpq
```

El build por defecto instala `zig-out/frontend/`, `zig-out/bin/supermercado-backend`
y `zig-out/bin/supermercado-launcher`. El backend falla en compilación si el modelo
difiere del snapshot aceptado. El frontend puede compilarse por separado.
En Linux pueden usarse `-Dlibpq-include` y `-Dlibpq-lib` en lugar del prefijo.

Para iniciar, prepará una base PostgreSQL propia y configurá sus conexiones. Por ejemplo,
para una base local llamada `supermercado`, con el usuario y contraseña de tu entorno:

```sh
export DATABASE_URL='postgresql://usuario:clave@127.0.0.1:5432/supermercado'
export LIQUIBASE_URL='jdbc:postgresql://127.0.0.1:5432/supermercado'
export LIQUIBASE_USERNAME='usuario'
export LIQUIBASE_PASSWORD='clave'
export LIQUIBASE_BIN='/ruta/a/liquibase'
zig build run -Dlibpq-prefix=/opt/homebrew/opt/libpq
# Solo API:
zig build run-backend -Dlibpq-prefix=/opt/homebrew/opt/libpq
```

Se requiere Liquibase Community 5.0.4 con Java y el driver PostgreSQL. `run` y
`run-backend` buscan JAR primero en `liquibase_libs/` de la aplicación y luego en el
directorio homónimo de la dependencia. Pasan rutas absolutas y funcionan también al
invocar `zig build --build-file /ruta/al/build.zig` desde otro directorio.
Un `LIQUIBASE_CLASSPATH` explícito tiene prioridad; usá rutas absolutas. También podés
instalar el driver en `lib/` de Liquibase. El lanzador informa las direcciones del
frontend y la API; `FRONTEND_PORT`, `HTTP_ADDRESS` y `HTTP_PORT` permiten cambiarlas.

## Migraciones

El historial incluye el baseline y `000002_cashier_ids.sql`. Este último incorpora
secuencias para IDs de carritos y tickets y las inicializa respetando las filas
preexistentes. El baseline publicado permanece intacto. Para un historial desde cero,
`src/postgres.zig` agrega el mismo SQL de secuencias al DDL inicial generado. `run` y `run-backend` aplican los changesets
pendientes antes de habilitar HTTP. Para evolucionar el modelo:

```sh
zig build check-schema
zig build migration -Dname=nombre_del_cambio
# Revisar y completar db/drafts/ antes de aceptar.
zig build accept-migration -Dlibpq-prefix=/opt/homebrew/opt/libpq
zig build apply-migrations
```

`accept-migration` verifica el draft en PostgreSQL descartable con Docker y Liquibase.
`apply-migrations` aplica el historial aceptado a la conexión configurada y termina.
Para estos comandos, instalá el driver en Liquibase o definí `LIQUIBASE_CLASSPATH`.
`init-migrations` inicializa un consumidor sin historial a partir del modelo, sin
conectar a PostgreSQL; no es necesario ejecutarlo sobre el historial incluido.

## Pruebas

Todas las descripciones están en español:

| Suite | Casos | Cobertura |
| --- | ---: | --- |
| Modelo, cálculo y proyección PostgreSQL | 27 | Ocho entidades, selección histórica, descuentos y schema. |
| Rechazos de compilación | 4 | Nulabilidad, importes enteros y FK completa. |
| `test/rest_test.zig` | 16 | Codecs, validadores por fila, PUT y fallos de memoria. |
| `test/cashier_policy_test.zig` | 4 | Protección del CRUD público y contexto temporal. |
| `test/postgres_codec_test.zig` | 4 | Codecs de persistencia de importe e instante, precisión y memoria. |
| `test/cashier_typed_test.zig` | 5 | Sesión prestada, PK compuesta, rollback por decodificación y cierre repetido. |
| `test/cashier_typed_http_test.zig` | 6 | Caja y publicación sin acceso al driver, calendario y errores HTTP. |
| `test/cashier_error_test.zig` | 1 | Traducción de errores normalizados del repositorio. |
| `test/cashier_serializable_test.zig` | 9 | Aislamiento, reintentos, respuestas descartadas y vigencia recalculada. |
| `test/integration/frontend_test.mjs` | 6 | WASM real, nulabilidad, claves compuestas y cuerpos PUT. |
| `test/integration/application_test.py` | 10 | Paquete, comandos, historial, backend, drivers y persistencia. |

```sh
zig build test           # 72 casos Zig, cuatro rechazos y snapshot; sin servicios
zig build test-model
zig build test-pricing
zig build test-schema
zig build test-rest
zig build test-cashier-typed # los 25 casos de persistencia tipada del ejemplo
zig build test-compile-errors
zig build test-frontend  # Node
zig build test-application # Python y Node; omite los cuatro casos que necesitan libpq
zig build test-local    # reúne las suites anteriores sin servicios
```

`test-application` usa paquetes reales generados con `zig fetch`, en directorios
temporales. Tres casos adicionales prueban el backend con libpq y Liquibase simulado;
el último usa Docker, Liquibase 5.0.4 y PostgreSQL 18.4 descartable. Comprueba arranque,
restricciones, persistencia al reiniciar e idempotencia del baseline. Nunca modifica
el historial del checkout. Para ejecutar los diez casos:

```sh
zig build test-application -- --with-libpq --libpq-prefix=/opt/homebrew/opt/libpq \
  --liquibase=/ruta/a/liquibase --jdbc-classpath=/ruta/al/postgresql.jar
```

## Servicio de caja y extensión del framework

El servicio y la extensión están implementados. Las verificaciones específicas son:

| Comando | Casos | Alcance |
| --- | ---: | --- |
| Desde la raíz: `zig build test-rest-extension` | 11 + 5 rechazos de compilación | Políticas por entidad, composición, contexto, límites y diagnósticos. |
| Desde la raíz: `zig build test-transaction` | 29 + 5 rechazos de compilación | Confirmación, rollback, aislamiento y reintentos acotados. |
| Desde este ejemplo: `zig build test-cashier-policy` | 4 | Métodos públicos y contexto temporal. |
| Desde este ejemplo: `zig build test-cashier-typed` | 25 | Codecs, sesión prestada, caja, publicación y reintentos por HTTP sin driver expuesto. |
| Desde este ejemplo: `zig build test-cashier-postgres -- ...` | 29 | Servicio por HTTP, PostgreSQL real, reintentos al escribir/confirmar y concurrencia temporal. |

El CRUD genérico conserva su API anterior. La extensión ofrece:

- `rest.ApiWithOptions(Model, codecs, validators, .{ .methods = .{ ... } })`: una
  lista de métodos por entidad; las entidades omitidas conservan los cuatro métodos.
  Las escrituras prohibidas devuelven 405 antes de parsear filtros o cuerpos. Los
  metadatos de rutas reflejan la política. Se rechazan opciones o entidades desconocidas y
  métodos duplicados durante la compilación.
- `rest.ComposeApi(CrudApi, Actions)`: `Actions` publica `prefix`, `ValidationContext`,
  `init(Config)` y `handle(allocator, repository, request, context)`. El prefijo
  respeta límites de segmento y no puede solaparse con una ruta CRUD. Las solicitudes
  que le pertenecen no se vuelven a despachar a otro handler al recibir un error.
  CRUD puede tener contexto `void`; si necesita contexto, debe coincidir con el de
  las acciones. La composición mantiene los límites de cuerpo.
- `postgres.withTransaction(connection, context, operation)`: ejecuta
  `operation(connection, context)`, conserva su resultado tipado y confirma una sola
  vez. Ante errores del cuerpo o del commit intenta rollback, conservando el error
  original. Un fallo de begin no habilita rollback sobre una transacción ajena.
  Los resultados con memoria propia siguen perteneciendo al llamador; puede usarse
  la arena de la solicitud para reservar resultados temporales.

El servidor recibe la `Api` del consumidor. El adaptador HTTP crea una sesión con
los codecs de persistencia del ejemplo y serializa la respuesta antes de liberarla:

```zig
var db = repository.typed(allocator, postgres.codecs);
defer db.deinit();
const result = try cashier.execute(&db, command, context);
```

`cashier.execute` abre una transacción mediante `db.transactionOptions`, con
`.isolation = .serializable` y `.max_attempts = 3`. Su callback recibe
una vista prestada: usa `getForUpdate` para bloquear el carrito, `get`, `select`,
`insert`, `update` y `delete` para CRUD, y `query`/`queryOne` para consultas ordenadas
e históricas. La PK compuesta de un renglón es `{ .id_carrito, .id_producto }`;
los patches distinguen campos omitidos mediante `.unset` y cambios mediante `.set`.
Los valores SQL se pasan como tuplas; `tx.param("instante", fecha)` aplica el codec
del dominio. El framework administra parámetros, decodificación, memoria y errores.

Supermercado conserva las reglas de cantidades, importes, selección de versiones,
idempotencia del cierre y secuencias de IDs. `cashier_calendar.zig` mantiene el bloqueo
compartido y el cálculo de fechas mediante `execute` y `scalar`; publicación usa la
misma sesión transaccional que protege su escritura CRUD. Las filas y strings viven
hasta `db.deinit()`, incluso después del commit. Los tests locales prueban esta frontera
y la integración comprueba comportamiento y concurrencia contra PostgreSQL real.

| Ruta | Contrato |
| --- | --- |
| `POST /api/caja/carritos` | Cuerpo `{}` o `{ "id_cliente": 1 }`; ID y fecha del servidor; 201. |
| `POST /api/caja/carritos/{id}/items` | `{ "id_producto": 1, "cantidad": 2 }`; incrementa unidades; 200. |
| `PUT /api/caja/carritos/{id}/items/{producto}` | `{ "cantidad": 3 }`; cantidad absoluta positiva; 200. |
| `DELETE /api/caja/carritos/{id}/items/{producto}` | Elimina el renglón; 200. Un renglón ausente devuelve 404. |
| `GET /api/caja/carritos/{id}` | Vista completa con subtotal; 200. |
| `POST /api/caja/carritos/{id}/cerrar` | Cuerpo `{}`; ticket nuevo: 201; cierre repetido: mismo ticket y 200. |

Abrir, consultar y modificar devuelven `{ carrito, items, subtotal }`. Cada item
contiene `id_producto`, `cantidad`, `id_precio`, `id_descuento`, `precio_unitario`,
`bruto`, `descuento` y `total`, todos los importes en centavos. Cerrar devuelve
`{ ticket, items }`, donde los items son filas de `tickets_productos`. Los IDs de
carrito y ticket son generados por el servidor; deben ser únicos entre instancias.
Las secuencias PostgreSQL generan esos IDs de forma segura entre procesos.
Cada acción usa una transacción breve; no se mantiene una transacción abierta
durante el tiempo que el cliente pasa comprando.

Las seis acciones y la publicación de precios/promociones usan SERIALIZABLE con hasta
tres intentos en total. Un `40001` durante las consultas o el commit revierte el intento
y repite lecturas, validaciones y escrituras. Solo se envía la respuesta confirmada;
al agotarse los intentos se devuelve `503 / transaction_conflict`. Los errores de
negocio, integridad y conexión no se reintentan. Las secuencias pueden dejar huecos
tras un rollback; eso no duplica carritos ni tickets. Cada publicación recalcula su
vigencia automática; una vigencia explícita que quedó atrás al reintentar devuelve 422.

Las versiones se seleccionan con `vigencia_desde <= fecha_inicio`, incluso al agregar
un producto por primera vez después de la apertura. Las PK/FK conservan las versiones
elegidas. Cambiar la cantidad o quitar productos recalcula los grupos completos.
Precios y promociones permiten GET/POST; PUT/DELETE devuelven 405. En POST, omitir
`vigencia_desde` significa publicar con la fecha del servidor; una fecha explícita
solo puede ser actual o futura. Una fecha pasada devuelve 422 `retroactive_version`.
Este default de entrada no cambia la nulabilidad de la columna ni del tipo Zig.
Apertura y publicación comparten un bloqueo transaccional breve. El instante efectivo
usa el reloj de PostgreSQL, la referencia de la solicitud y un límite posterior a
las aperturas confirmadas. Esto evita cambios retroactivos incluso ante coincidencias
en el mismo milisegundo o un reloj atrasado. Las modificaciones de carritos usan
bloqueos de fila independientes.

En SERIALIZABLE, esperar ese bloqueo no renueva el snapshot. Por eso la apertura lee
también los historiales completos de precios y promociones antes de insertar el
carrito. Esas lecturas y la consulta de aperturas realizada por la publicación permiten
que PostgreSQL detecte el ciclo de dependencias y aborte un intento con un corte obsoleto.
El reintento obtiene un snapshot nuevo; los carritos ya confirmados mantienen su fecha
y sus condiciones, incluso al quitar y volver a agregar un producto. Esta estrategia
no agrega tablas; tiene el costo de recorrer ambos historiales al abrir cada carrito.

Carritos, renglones y tickets permiten únicamente GET por CRUD directo; productos y
clientes conservan CRUD. No se permite enviar fechas, estados ni importes calculados
por el servidor en las acciones de caja. El cierre exige un carrito abierto y no
vacío; una segunda invocación sobre uno cerrado recupera su ticket. Los carritos
cancelados rechazan cambios y cierre; el endpoint de cancelación queda fuera de
este contrato inicial. El pago continúa siendo externo y no se procesa aquí.

Los escenarios de concurrencia usan **dos procesos** porque cada servidor HTTP es
secuencial. Una conexión de prueba bloquea el carrito y se verifica en
`pg_stat_activity` que ambas operaciones esperan antes de liberar el bloqueo. Se
comprueban dos cierres, dos incrementos y un incremento contra un cierre. Otro caso
fuerza un error PostgreSQL al insertar el segundo renglón del ticket y verifica que
no persistan ni el ticket ni renglones parciales ni el cambio de estado.

```sh
zig build test-cashier-policy
zig build test-cashier-postgres -- --with-libpq --libpq-prefix=/opt/homebrew/opt/libpq \
  --liquibase=/ruta/a/liquibase --jdbc-classpath=/ruta/al/postgresql.jar -v
```

`test-cashier-postgres` exige las dependencias indicadas: no omite silenciosamente
los casos con servicios. Empaqueta ambos proyectos con `zig fetch`, aplica el historial
publicado en una base descartable y limpia sus procesos, contenedor y archivos.
Los tests anteriores de codecs y reglas por fila usan ahora un CRUD **privado del test**,
para conservar su cobertura sin exigir escrituras públicas que pasan a estar prohibidas.
La integración de aplicación existente también utiliza el servicio de caja y comprueba
que reiniciar no repite changesets ni modifica el ticket emitido. Las pruebas de UI
de caja se incorporarán con esa pantalla.

## Contrato relacional

Los nombres SQL y del registro `entity_defs` son:

| Entidad | PK | UK adicionales |
| --- | --- | --- |
| `productos` | `id` | — |
| `productos_precios` | `id` | `(id_producto, vigencia_desde)`, `(id_producto, id)` |
| `clientes` | `id` | — |
| `carritos` | `id` | — |
| `productos_carritos` | `(id_carrito, id_producto)` | — |
| `descuentos_cantidad` | `id` | `(id_producto, vigencia_desde)`, `(id_producto, id)` |
| `tickets` | `id` | `id_carrito` |
| `tickets_productos` | `(id_ticket, id_producto)` | — |

Cada entidad se declara con `entityDefinition`, incluyendo sus campos directamente
en `.fields` y sus PK, UK y FK. De esa definición se deriva el tipo concreto con
`Entity` y se registra como `Type + definition`. `Model.Row` devuelve ese tipo;
`system.zig` reexporta `type_defs` y `entity_defs` para los consumidores genéricos.
Un record separado queda para conjuntos de campos reutilizados, como `docente` y
`materia` en la composición de `asignacion` de AIDA.

Solo son opcionales `carritos.id_cliente`, `tickets.id_cliente` y
`productos_carritos.id_descuento`. La descripción del producto queda obligatoria en
esta primera versión. Los importes usan el dominio `importe`: `i64`/`BIGINT`, en centavos.
Los porcentajes son enteros de 1 a 100. El dominio `instante` utiliza strings UTC
canónicos `YYYY-MM-DDTHH:mm:ss.SSSZ` en Zig y `TIMESTAMPTZ` en PostgreSQL.

Las FK de precio y descuento son compuestas: `(id_producto, id_precio)` y
`(id_producto, id_descuento)` apuntan a `(id_producto, id)` de sus respectivas tablas.
Esto impide asociar al renglón condiciones comerciales de otro producto. La referencia
nullable al descuento utiliza la semántica PostgreSQL predeterminada `MATCH SIMPLE`:
un `id_descuento` nulo permite un producto sin promoción.

## Contrato de precios y descuentos

`pricing.zig` recibe el contrato de la aplicación como `@import("contract")` y
expone funciones puras:

- `selectPrice(versions, product_id, opened_at)`: devuelve la última versión de precio
  con vigencia menor o igual a la apertura; falla con `PriceNotFound` si no existe.
- `selectPromotion(versions, product_id, opened_at)`: devuelve la última versión
  aplicable si está activa, o `null`. Una desactivación no revive promociones anteriores.
- `calculateLine(quantity, unit_price, promotion)`: devuelve `bruto`, `descuento` y
  `total` en centavos. Descuenta solamente grupos completos de N unidades y redondea
  el descuento una vez por renglón al centavo más cercano, con mitades hacia arriba.

Las selecciones usan la apertura recibida, nunca el reloj actual ni el orden de las
listas. Las pruebas cubren vigencias inclusivas, productos ajenos, versiones futuras,
desactivación, ausencia de precio/promoción y fechas de apertura inválidas. El cálculo
cubre cantidades crecientes/decrecientes, N=1, 100 %, redondeo, entradas inválidas y
desbordamientos. El subtotal del carrito es derivado; el ticket conserva los valores finales.

Las selecciones validan el instante de apertura y las vigencias del producto consultado:
formato canónico, calendario gregoriano entre los años 0001 y 9999, horas, minutos y
segundos. No consultan el reloj ni modifican las listas. Presuponen que las versiones
respetan la unicidad `(id_producto, vigencia_desde)` declarada en el modelo.
Las filas devueltas conservan referencias a los strings provistos por el llamador.

`calculateLine` rechaza cantidades y precios no positivos, grupos no positivos y
porcentajes fuera de 1 a 100 en promociones activas. Usa intermediarios `i128` y
devuelve `AmountOverflow` si el importe bruto no cabe en `i64`. Estos controles se
ejecutan al llamar a la función; construir una fila Zig no los ejecuta automáticamente.

## Alcance de las comprobaciones

Las pruebas del snapshot y DDL verifican PK, UK, FK, nulabilidad y tipos SQL; no
ejecutan SQL. Los cuatro rechazos de compilación comprueban precio obligatorio,
cantidad obligatoria, prohibición de importes fraccionarios en el tipo entero y rechazo
de una FK de precio que no apunta a una clave completa.

El servicio implementa las restricciones de estados, el cierre no vacío, la emisión
atómica y la protección del historial mediante la API. Las claves y referencias siguen
protegidas también en PostgreSQL. Las escrituras SQL directas no ejecutan los
validadores REST ni el servicio; las integraciones las usan exclusivamente para
preparar datos históricos y provocar fallos controlados en bases descartables.
La cancelación mediante una acción pública, la pantalla de caja y la integración
con un proveedor de pagos quedan para una etapa posterior.
