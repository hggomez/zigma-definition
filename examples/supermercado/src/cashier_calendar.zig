//! Orden temporal propio de caja, compartido por aperturas y publicaciones.
const TransactionOptions = @import("zigma_postgres_crud").TransactionOptions;
pub const transaction_options: TransactionOptions = .{ .isolation = .serializable, .max_attempts = 3 };

/// Ordena apertura/publicación y reduce conflictos; PostgreSQL lo libera al terminar
/// cada intento. Esperarlo no renueva el snapshot SERIALIZABLE: openingTime registra
/// además las lecturas necesarias para detectar un calendario obsoleto y reintentar.
pub fn lock(tx: anytype) !void {
    try tx.execute("SELECT pg_advisory_xact_lock(1937076325, 1)", .{});
}

/// Máximo entre los relojes de PostgreSQL y de la solicitud, y la última apertura
/// confirmada + 1 ms. Apertura/publicación conservan lock hasta finalizar; el cierre
/// usa esta fecha como emisión, protegido por el bloqueo de su carrito.
pub fn time(tx: anytype, milliseconds: i64) ![]const u8 {
    return tx.scalar("instante", clock_sql, .{milliseconds});
}

/// La apertura lee ambos historiales antes de insertar el carrito. Si una publicación
/// concurrente escribe allí pero su snapshot no ve la apertura, las dependencias
/// catálogo→apertura y carritos→publicación forman un ciclo: SSI aborta un intento.
/// Reintentar renueva el snapshot y recalcula el corte, sin cambiar carritos previos.
/// COUNT recorre todo el catálogo (también detecta inserciones cuando está vacío);
/// su resultado participa del WHERE para que el plan no elimine estas lecturas.
pub fn openingTime(tx: anytype, milliseconds: i64) ![]const u8 {
    return tx.scalar("instante", clock_sql ++
        " WHERE (SELECT COUNT(*) FROM productos_precios) >= 0" ++
        " AND (SELECT COUNT(*) FROM descuentos_cantidad) >= 0", .{milliseconds});
}

const clock_sql =
    \\SELECT to_char(GREATEST(date_trunc('milliseconds', clock_timestamp()),
    \\  TIMESTAMPTZ 'epoch' + $1::bigint * INTERVAL '1 millisecond',
    \\  COALESCE((SELECT MAX(fecha_inicio) + INTERVAL '1 millisecond' FROM carritos), '-infinity'))
    \\  AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')
;
