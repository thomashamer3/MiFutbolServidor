# Contrato de sincronización v2

Documento canónico del sync de MiFutbol entre MiFutbolC, MiFutbolC#,
MiFutbolMobile (Ionic) y MiFutbolR a través de un único PocketBase (PB).
Las reglas generales vienen de `odd/tasks/sync-contrato-v2.md`; aquí se
explican para quien implementa un cliente y se fija el detalle por campo.

- Versión del contrato: **2** (`schema_version = 2`).
- Esquema del servidor: `pb_migrations/1795564800_sync_v2.js`.
- Ejemplos normativos: `fixtures/*.json` (ver [Fixtures](#fixtures)).
- Referencia de datos: MiFutbolC (rama `master`, commit `3f093a9`). Las citas
  `archivo:línea` de C son de ese commit; las de Ionic y R, del estado actual
  de sus repos (`MiFutbolIonic/MiFutbol/src/app/...` y `MiFutbolR/mifutbolr/...`).

Palabras clave: **debe** = obligatorio; **conviene** = recomendado.

---

## 1. Las 10 reglas

### Regla 1. Registro PB

Las 4 colecciones (`canchas_sync`, `camisetas_sync`, `botines_sync` y
`partidos_sync`) son `base` y tienen exactamente estos campos:

| Campo | Tipo PB | Restricción | Lo escribe |
|---|---|---|---|
| `id` | text (sistema) | 15 caracteres `[a-z0-9]` | PB |
| `uuid` | text | obligatorio, máx. 100 | cliente (uuid v4 en minúsculas) |
| `owner` | text | obligatorio, máx. 100, = id del usuario autenticado | cliente |
| `deleted` | bool | `true` = lápida | cliente |
| `updated_at_client` | text | obligatorio, máx. 30, regex `^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$` | cliente |
| `schema_version` | number | obligatorio, entero, mín. 2 | cliente (siempre `2`) |
| `payload` | json | máx. 2 MB | cliente |
| `created` | autodate | al crear | PB |
| `updated` | autodate | al crear y al modificar | PB |

- Índices: `UNIQUE(owner, uuid)` (el mismo uuid puede existir en dos usuarios) e `(updated, id)` para el cursor.
- Reglas de acceso: list, view y delete con `owner = @request.auth.id`. Create con `@request.auth.id != '' && owner = @request.auth.id`. Update con `owner = @request.auth.id && (@request.body.owner:isset = false || @request.body.owner = @request.auth.id)`, así que el owner no se puede cambiar.
- No hay columnas desnormalizadas (`fecha`, `rival`, `nombre`, `camiseta_uuid`… de v1). Todo dato de negocio va en `payload`.
- El cliente envía solo `uuid`, `owner`, `deleted`, `updated_at_client`, `schema_version` y `payload`. En un PATCH, `owner` se puede omitir.
- PB devuelve las claves de `payload` **ordenadas alfabéticamente**. Ningún cliente debe depender del orden de las claves.

### Regla 2. Marcas de tiempo

`updated_at_client` y la columna local `actualizado_en` de las 4 tablas usan
siempre UTC ISO con milisegundos y `Z`: `YYYY-MM-DDTHH:MM:SS.sssZ` (por ejemplo,
`2026-11-25T18:04:05.123Z`).

- Se generan **al modificar la fila** (en el mismo UPDATE o INSERT o en un trigger), no al encolar ni al subir.
- Con este formato fijo, comparar los strings equivale a comparar los instantes. Es lo que usa el LWW.
- PB rechaza con 400 cualquier otro formato: sin ms, sin `Z`, con offset o con espacio.

### Regla 3. `fecha_hora` del partido

Es la hora de pared local en la que se jugó, sin zona: `YYYY-MM-DDTHH:MM`
(por ejemplo, `2026-11-22T21:30`).

- Nadie la convierte a UTC ni le agrega segundos o zona.
- Un cliente que guarda segundos localmente (C/R: `YYYY-MM-DD HH:MM:SS`) los descarta al serializar y agrega `:00` al parsear.

### Regla 4. Payload

- Las claves van en `snake_case`.
- Los enums se escriben como **texto canónico** (sección 3).
- El dinero va en **centavos enteros**, con sufijo `_centavos`.
- Los booleanos son JSON `true`/`false`. Los tri-estado "sí / no / no sé" se escriben `true` / `false` / `null`.
- Las relaciones van como `cancha_uuid`, `camiseta_uuid` y `botin_uuid` (string, o `null` si no hay).
- Los ids locales nunca viajan, ni tampoco nombres desnormalizados de otras entidades (`cancha_nombre`, `camiseta_nombre`, `botin_nombre`).
- No viajan `uuid` ni `actualizado_en` dentro del payload: ya están en el registro.

### Regla 5. Las claves desconocidas se preservan

Cada fila local guarda el último payload recibido o enviado en una columna
`sync_payload TEXT` (JSON).

- **Al bajar:** se parsea el payload, se llenan las columnas conocidas y se guarda el payload completo en `sync_payload`.
- **Al subir:** se parte de `sync_payload` (o de `{}` si la fila nació localmente) y se pisan solo las claves que el cliente conoce. Las demás (por ejemplo, `x_futuro`) viajan intactas.
- **Regla de no degradar** (obligatoria): al subir, una clave conocida se reescribe **solo si el valor local difiere** del que se obtuvo al parsear el valor preservado. Si son iguales, se deja el valor preservado tal cual. Así no se pierden valores que el cliente no puede representar:
  - un enum desconocido (por ejemplo, `"clima": "granizo"`);
  - un enum degradado (por ejemplo, Ionic guarda `lluvia_moderada` como su código 3 "lluvia");
  - un multi-valor que el cliente guarda como valor único;
  - un texto que el cliente truncó;
  - una clave ausente que el cliente interpretó con su valor por defecto.
- Si la fila nació localmente (no hay `sync_payload`), se escriben **todas** las claves conocidas, con `null` donde no hay dato.

Consecuencia comprobable: `serializar(parsear(F), preservado = F.payload) == F.payload`
para todo fixture `F`. Ese es el test de compatibilidad de cada cliente.

### Regla 6. Bajada (cursor)

El cursor es por colección y guarda el par (`updated`, `id`) del último registro aplicado:

```
GET /api/collections/<col>/records
    ?sort=updated,id
    &perPage=200
    &skipTotal=1
    &filter=(updated > "X" || (updated = "X" && id > "Y"))
```

- **Página siempre 1:** el avance lo da el filtro, no `page`.
- **Sin cursor (primera vez):** se omite `filter`.
- **`X` y `Y`:** el `updated` y el `id` del último ítem de la página anterior, exactamente como los devolvió PB (por ejemplo, `2026-11-25 18:04:05.123Z`).
- **Cuándo se guarda:** después de aplicar cada página, en la misma transacción que los cambios.
- **Fin:** cuando una página trae menos de 200 ítems (o ninguno).
- **Nunca** se filtra por `updated_at_client` ni por el reloj del cliente.
- Un registro que se modifica mientras se pagina recibe un `updated` nuevo y reaparece al final. No se pierde (lo comprueba `scripts/verificar.ps1`).

### Regla 7. Orden

Primero se baja todo y después se sube todo. Dentro de cada fase, el orden de
entidades es **cancha → camiseta → botín → partido**, para que al aplicar un
partido sus relaciones ya existan si llegaron en la misma corrida.

### Regla 8. Conflicto

Cada fila local guarda `sync_base`: el `updated_at_client` de la última versión
acordada con el servidor (la última que se bajó y aplicó, o la última que se
subió con éxito). Si la fila nunca se sincronizó, `sync_base` es `NULL`.

- **Al bajar con un cambio local pendiente:** si el remoto trae `updated_at_client != sync_base`, hay **conflicto manual**. Se registra y la fila local no se toca.
- **Al bajar sin pendiente:** gana el mayor `updated_at_client`. Si es igual al local, es un eco y se ignora.
- **Al subir:** PATCH si el registro existe, POST si no. Después se actualiza `sync_base`.

El algoritmo exacto está en la sección 5.

### Regla 9. Borrados

La lápida es el mismo registro con `deleted = true` y `payload = {}` (sección 4).
Queda en PB para siempre: ningún cliente llama a `DELETE`.

- Una lápida se aplica con las mismas reglas de LWW y conflicto que una modificación.
- Aplicar un cambio remoto, incluido un borrado, **nunca** encola un cambio local. Los triggers o hooks de "fila sucia" deben poder desactivarse mientras se aplica lo remoto.
- Si borrar localmente una cancha, camiseta o botín falla por FK (hay partidos que la usan), la fila se desactiva (`activa = 0`) en lugar de borrarse.

### Regla 10. Resolución de relaciones

Las relaciones se resuelven **solo por uuid**.

- Si `cancha_uuid`, `camiseta_uuid` o `botin_uuid` apunta a un uuid que todavía no existe localmente, el partido queda con la relación pendiente: `NULL`, o la fila "Sin cancha" / "Sin camiseta" del cliente si su FK es NOT NULL.
- El uuid pedido se conserva en `sync_payload`, así que cuando llega la entidad se vuelve a resolver.
- Nunca se adopta ni se crea una entidad por nombre.

---

## 2. Payload por entidad

Columnas:

- **Tipo JSON:** `string`, `integer` (sin decimales), `number`, `boolean`, `enum` (string canónico, ver sección 3) o `array<enum>`. `|null` indica que `null` es válido.
- **Obl.:** la clave debe estar presente y no ser `null` en todo registro no borrado. Si al parsear falta una clave obligatoria o tiene un tipo inválido, el registro se considera inválido: se registra en el log, **no se aplica** y el cursor avanza igual.
- **Defecto:** el valor que se usa si la clave falta, es `null` o tiene un valor no reconocido. En ese último caso, el valor original queda en `sync_payload` (regla 5).
- **Clientes:** qué cliente tiene hoy la columna (C = MiFutbolC, I = Ionic, R = MiFutbolR). MiFutbolC# todavía no tiene sync: en T5 debe tener **todas** las claves.

Columnas locales que **no** viajan: `id`, ids de relaciones, `imagen_ruta` (ruta
local), `sorteada` (estado del sorteo local), `predeterminada`/`predeterminado`
(preferencia del dispositivo), `eliminado`/`eliminado_en` (se reemplazan por la
lápida), `creado_en`/`created_at`, `actualizado_en`/`updated_at`, `uuid`,
`sync_base` y `sync_payload`. Tampoco viajan las columnas legacy de texto de la
cancha en C (`tipo_cancha`, `superficie`, `techada_estado`, `precio_hora`,
`horario`, `direccion_calle`, `direccion_zona`, en `db.c:855-861`), que C ya no lee.

### 2.1 Cancha (`canchas_sync`)

C: `db.c:837-868` (columnas) y `cancha.c:900-960` (lectura). I: `core/db/schema.ts:42-73`. R: `migrations/001_init.sql:62-95`.

| Clave | Tipo JSON | Obl. | Defecto | Significado / unidad | Clientes |
|---|---|---|---|---|---|
| `nombre` | string | sí | — | Nombre visible de la cancha | C I R |
| `telefono` | string | | `""` | Teléfono de contacto | C I R |
| `direccion` | string | | `""` | Dirección (calle y número) | C I R |
| `localidad` | string | | `""` | Barrio o ciudad | C I R |
| `latitud` | number\|null | | `null` | Grados decimales WGS84 | C I R |
| `longitud` | number\|null | | `null` | Grados decimales WGS84 | C I R |
| `tipo_cancha` | array\<enum tipo_cancha\> | | `[]` | Formatos que ofrece; `[]` = sin dato. Multi-selección | C R (multi), I (uno solo) |
| `superficie` | array\<enum superficie\> | | `[]` | Superficies; `[]` = sin dato. Multi-selección | C R (multi), I (una sola) |
| `techada_estado` | enum techada_estado | | `"no_se"` | Si está techada | C I R |
| `tiene_iluminacion` | boolean | | `false` | Tiene luz artificial | C I R |
| `horario_apertura_min` | integer\|null | | `null` | Minutos desde las 00:00 (0–1439); `null` = sin dato (C/R/I guardan `-1`) | C I R |
| `horario_cierre_min` | integer\|null | | `null` | Ídem, hora de cierre | C I R |
| `precio_hora_dia_centavos` | integer | | `0` | Precio por hora de día, en centavos | C I R |
| `precio_hora_noche_centavos` | integer | | `0` | Precio por hora de noche, en centavos | C I R |
| `tiene_vestuarios` | boolean | | `false` | | C I R |
| `tiene_duchas` | boolean | | `false` | | C I R |
| `tiene_buffet` | boolean | | `false` | | C I R |
| `tiene_estacionamiento` | boolean | | `false` | | C I R |
| `cantidad_canchas` | integer | | `1` | Cantidad de canchas del complejo (≥ 1) | C I R |
| `tiene_grabacion` | boolean | | `false` | Graba los partidos | C I R |
| `tiene_marcador` | boolean\|null | | `null` | Tiene marcador electrónico; `null` = no especificado. C/R: `1`→`true`, `2`→`false`, `0`→`null` (`cancha.c:864`, `src/app_canchas.rs:366-370`) | C R |
| `estado` | string | | `""` | Estado del pasto en texto libre (por ejemplo, "Habilitada"). C lo pide así (`cancha.c:854`) | C I R |
| `descripcion` | string | | `""` | Texto libre | C I R |
| `contacto_alt` | string | | `""` | Contacto alternativo (red social, otro teléfono) | C R |
| `activa` | boolean | | `true` | `false` = dada de baja o desactivada por FK (regla 9) | C I R |

### 2.2 Camiseta (`camisetas_sync`)

C: `db.c:821-835` y `sync_entidades.c:435-448`. I: `core/db/schema.ts:75-99`. R: `migrations/001_init.sql:32-52`.

| Clave | Tipo JSON | Obl. | Defecto | Significado / unidad | Clientes |
|---|---|---|---|---|---|
| `nombre` | string | sí | — | Nombre visible | C I R |
| `color_principal` | string | | `""` | Texto libre | C I R |
| `color_secundario` | string | | `""` | Texto libre | C I R |
| `marca` | string | | `""` | | C I R |
| `modelo` | string | | `""` | | C I R |
| `temporada` | string | | `""` | Por ejemplo, `"2025"` o `"2024/25"` | C I R |
| `estado_fisico` | string | | `""` | Texto libre (ver 3.13) | C I R |
| `fecha_compra` | string | | `""` | `YYYY-MM-DD`, o `""` si no hay dato | C I R |
| `costo_centavos` | integer | | `0` | Precio pagado, en centavos | C I R |
| `observaciones` | string | | `""` | | C I R |
| `proveedor` | string | | `""` | Dónde se compró | C I R |
| `fue_regalo` | boolean | | `false` | | C I R |
| `regalo_de` | string | | `""` | Quién la regaló | C I R |
| `activa` | boolean | | `true` | `false` = retirada | C I R |

### 2.3 Botín (`botines_sync`)

C: `db.c:938-942` y `sync_entidades.c:238-251, 452-461`. I: `core/db/schema.ts:104-123`. R: `migrations/001_init.sql:54-60` y `016_sync.sql:13-19`.

| Clave | Tipo JSON | Obl. | Defecto | Significado / unidad | Clientes |
|---|---|---|---|---|---|
| `nombre` | string | sí | — | Nombre visible | C I R |
| `marca` | string | | `""` | | C I R |
| `modelo` | string | | `""` | | C I R |
| `talla` | string | | `""` | Talle tal como lo escribe el usuario (por ejemplo, `"42"` o `"US 9"`) | C I R |
| `superficie` | string | | `""` | Texto libre (por ejemplo, "Césped natural"). No es el enum de cancha | C I R |
| `estado_fisico` | string | | `""` | Texto libre | C I R |
| `fecha_compra` | string | | `""` | `YYYY-MM-DD`, o `""` | C I R |
| `costo_centavos` | integer | | `0` | Precio pagado, en centavos | C I R |
| `activa` | boolean | | `true` | `false` = retirado | C I R |

### 2.4 Partido (`partidos_sync`)

C: `db.c:870-912` y `db.c:1015-1061`. I: `core/db/schema.ts:139-202`. R: `migrations/001_init.sql:142-201`.

| Clave | Tipo JSON | Obl. | Defecto | Significado / unidad | Clientes |
|---|---|---|---|---|---|
| `fecha_hora` | string | sí | — | `YYYY-MM-DDTHH:MM`, hora local sin zona (regla 3) | C I R |
| `goles` | integer | sí | — | Goles propios (≥ 0) | C I R |
| `asistencias` | integer | sí | — | Asistencias propias (≥ 0) | C I R |
| `cancha_uuid` | string\|null | | `null` | uuid de la cancha (regla 10) | C I R (hoy por id) |
| `camiseta_uuid` | string\|null | | `null` | uuid de la camiseta | C I R (hoy por id) |
| `botin_uuid` | string\|null | | `null` | uuid del botín | C I R (hoy por id) |
| `resultado` | enum resultado\|null | | `null` | `null` = sin resultado (entrenamiento o sin dato) | C I R |
| `goles_equipo` | integer\|null | | `null` | Marcador de tu equipo; `null` = sin marcador (C/R/I guardan `-1`) | C I R |
| `goles_rival` | integer\|null | | `null` | Marcador del rival; `null` = sin marcador (`-1` local) | C I R |
| `diferencia_gol` | integer | | `0` | Diferencia de gol registrada | C I R |
| `goles_en_contra` | integer | | `0` | Goles recibidos jugando de arquero | C I R |
| `atajaste_todo_el_partido` | boolean\|null | | `null` | Fuiste arquero todo el partido. C/R: `1`→`true`, `2`→`false`, `0`→`null` (`partido.c:2906`). I: bool (`false`↔`false`) | C I R |
| `tipo_partido` | enum tipo_partido | | `"amistoso"` | | C I R |
| `rival_nombre` | string | | `""` | Nombre del rival (dato propio del partido, no es relación) | C I R |
| `tipo_rival` | string | | `""` | Texto libre; C ofrece "Amistoso", "Torneo", "Entrenamiento" u otro (`partido.c:2668`) | C I R |
| `formato_partido` | enum formato_partido\|null | | `null` | Fútbol 5/7/8/11 | C I R |
| `posicion_jugada` | string | | `""` | Texto libre (`partido.c:2755`) | C I R |
| `minutos_jugados` | integer | | `0` | Minutos (0–180) | C I R |
| `rendimiento_general` | integer | | `0` | Escala 1–10; `0` = sin dato | C I R |
| `cansancio` | integer | | `0` | Escala 1–10; `0` = sin dato | C I R |
| `estado_animo` | integer | | `0` | Escala 1–10; `0` = sin dato | C I R |
| `intensidad` | integer | | `0` | Escala 1–10; `0` = sin dato | C I R |
| `esfuerzo_percibido` | integer | | `0` | RPE, escala 1–10; `0` = sin dato | C I |
| `rating_tecnico` | integer | | `0` | Escala 1–10; `0` = sin dato | C I R |
| `rating_fisico` | integer | | `0` | Escala 1–10; `0` = sin dato | C I R |
| `rating_mental` | integer | | `0` | Escala 1–10; `0` = sin dato | C I R |
| `dolor_fisico` | integer | | `0` | Escala ordinal 0–3: 0 ninguna, 1 leve, 2 moderada, 3 fuerte (`partido.c:2503`) | C I R |
| `arbitraje_score` | integer | | `0` | Escala 1–5: 1 muy malo … 5 excelente; `0` = sin dato (`partido.c:2519`) | C I R |
| `arbitraje` | string | | `""` | Texto libre sobre el arbitraje (C lo deriva del score: "Bueno", "Sin arbitro") | C I R |
| `condicion_cancha` | string | | `""` | Texto libre (C lo deriva de `estado_cancha`: "Buena") | C I R |
| `estado_cancha` | enum estado_cancha\|null | | `null` | Estado del campo de juego ese día | C I R |
| `clima` | enum clima\|null | | `null` | Clima percibido | C I R |
| `dia` | enum dia\|null | | `null` | Franja horaria. Se puede derivar de `fecha_hora` (`partido.c:191`) | C I R |
| `tarjeta` | enum tarjeta | | `"ninguna"` | Tarjeta recibida | C I R |
| `precio_centavos` | integer | | `0` | Lo que pagaste, en centavos. C guarda `precio` en **pesos enteros**: ×100 al subir, ÷100 al bajar (y el resto de la división queda preservado por la regla 5) | C (pesos) I R |
| `comentario_personal` | string | | `""` | | C I R |
| `lo_mejor` | string | | `""` | | C I R |
| `que_mejorar` | string | | `""` | | C I R |
| `eventos_clave` | string | | `""` | | C I R |
| `tags` | string | | `""` | Etiquetas separadas por coma, sin espacios alrededor (`"final,remontada"`) | C I R |
| `goles_detalle` | string | | `""` | Texto libre | C I R |
| `asistencias_detalle` | string | | `""` | Texto libre | C I R |
| `temperatura_c` | number\|null | | `null` | Temperatura en °C | C I R |
| `apparent_temp_c` | number\|null | | `null` | Sensación térmica en °C | C I R |
| `precip_mm` | number\|null | | `null` | Precipitación en mm | C I R |
| `wind_kmh` | number\|null | | `null` | Viento en km/h | C I R |
| `weather_code` | integer\|null | | `null` | Código WMO de Open-Meteo (0–99) | C I R |
| `clima_json` | string | | `""` | JSON crudo de Open-Meteo, como string opaco (no se parsea ni se reformatea) | C I R |
| `favorito` | boolean | | `false` | Marcado como favorito | I R (`partido_meta`) |

Columnas de partido que no viajan:

- `mes_anio` (C/R): se deriva de `fecha_hora`.
- `equipo_id` (I): los equipos no se sincronizan.
- `origen` (I): metadato local.
- `estado` borrador/finalizado (I): un borrador **no se sube**. Ionic lo encola recién cuando pasa a finalizado, y un partido que baja siempre se guarda como finalizado.

---

## 3. Enums

### Criterio para el texto canónico

- El canónico se escribe en minúsculas, sin acentos ni espacios (`snake_case`), y se deriva del texto de C.
- **resultado**, **tipo_partido** y **tarjeta** ya se mandan así desde C en v1 (`sync.c:230-385`), así que se mantienen tal cual.
- El resto de los textos de C tiene mayúsculas o espacios ("Mucho Calor", "Excelente", "NO SE"), y por eso se pasan a `snake_case`.

Reglas comunes para todos los enums:

- Se compara **exacto**, sin normalizar mayúsculas: el emisor siempre escribe el canónico.
- Un valor no reconocido (o de tipo incorrecto) **nunca hace fallar** el sync: se usa el defecto y el valor original queda en `sync_payload`. Por la regla de no degradar, se vuelve a subir intacto mientras el usuario no cambie el campo.
- Un cliente con una tabla más chica **degrada** el valor al código más cercano según la tabla de su columna. La regla de no degradar evita que la degradación vuelva al servidor.
- Las tablas de códigos de abajo son las de hoy. Las de "Ionic hoy" sirven para T4.

### 3.1 `resultado`

C `sync.c:230`. I `core/sync/sync-payload.ts:1-26` y `schema.ts:149`. R `src/db/sync_repo.rs:264, 324`.

| Canónico | C | I | R |
|---|---|---|---|
| `victoria` | 1 | 1 | 1 |
| `empate` | 2 | 2 | 2 |
| `derrota` | 3 | 3 | 3 |
| `null` (sin dato) | 0 | 0 | 0 |

### 3.2 `tipo_partido`

C `sync.c:322` y `partido.c:2606`. I `sync-payload.ts:28-47` y `schema.ts:160`. R `sync_repo.rs:289, 377`.

| Canónico | C | I | R |
|---|---|---|---|
| `amistoso` (defecto) | 1 | 1 | 1 |
| `torneo` | 2 | 2 | 2 |
| `entrenamiento` | 3 | 3 | 3 |

### 3.3 `tarjeta`

C `sync.c:356`, `partido.c:2538` y `db.c:895` (defecto 1). I `features/partidos/partido-form.page.html:290-292`. R `sync_repo.rs:297, 385`.

| Canónico | C | I | R |
|---|---|---|---|
| `ninguna` (defecto) | 1 | 1 | 1 |
| `amarilla` | 2 | 2 | 2 |
| `roja` | 3 | 3 | 3 |

En v1 C y R aceptaban `doble_amarilla` como alias de `roja`. En v2 no es canónico: si llega, se trata como un valor no reconocido.

### 3.4 `estado_cancha` (del partido)

C `sync.c:387` y `partido.c:2484`. I `partido-form.page.html:263-268`. R `sync_repo.rs:305, 393`.

| Canónico | C | I | R |
|---|---|---|---|
| `excelente` | 1 | 1 | 1 |
| `buena` | 2 | 2 | 2 |
| `regular` | 3 | 3 | 3 |
| `mala` | 4 | 4 | 4 |
| `pesima` | 5 | 5 | 5 |
| `null` (sin dato) | 0 | 0 | 0 |

### 3.5 `clima`

C `sync.c:266` y `utils.c:3186`. I `features/partidos/partido-form.page.ts:170-177` y `core/weather/weather.service.ts:26-31`. R `sync_repo.rs:270-287` (los mismos códigos que C).

La tabla de Ionic tiene 6 valores. El mapeo es el de R para el móvil (`src/services/mobile_service.rs:30`, `clima_mobile`).

| Canónico | C / R | I (bajar: canónico → código) | I (subir: código → canónico) |
|---|---|---|---|
| `despejado` | 1 | 1 | 1 → `despejado` |
| `nublado` | 2 | 2 | 2 → `nublado` |
| `lluvia` | 3 | 3 | 3 → `lluvia` |
| `ventoso` | 4 | 4 ("Viento") | 4 → `ventoso` |
| `mucho_calor` | 5 | 6 (degradado) | — |
| `mucho_frio` | 6 | 5 (degradado) | — |
| `frio` | 7 | 5 | 5 → `frio` |
| `calor` | 8 | 6 | 6 → `calor` |
| `llovizna_leve` | 9 | 3 (degradado) | — |
| `lluvia_moderada` | 10 | 3 (degradado) | — |
| `lluvia_fuerte` | 11 | 3 (degradado) | — |
| `cancha_inundada` | 12 | 3 (degradado) | — |
| `null` (sin dato) | 0 | 0 | 0 → `null` |

Ejemplo de la regla de no degradar:

1. Ionic recibe `lluvia_moderada` y guarda el código 3.
2. Si el usuario no toca el clima, al subir `parsear("lluvia_moderada") = 3 = local`, así que se reenvía `lluvia_moderada`.
3. Si lo cambia a 3 a mano, el valor no cambió y se conserva `lluvia_moderada`.
4. Si lo cambia a otro valor, se escribe el canónico de ese valor.

### 3.6 `dia` (franja horaria)

C `utils.c:3208` y `partido.c:191`. I `core/utils/fechas.ts:15-23`. R `sync_repo.rs:336`.

| Canónico | C | I | R | Franja (C) |
|---|---|---|---|---|
| `madrugada` | 1 | 1 | 1 | 00:00–06:00 |
| `manana` | 2 | 2 | 2 | 06:00–12:00 |
| `mediodia` | 3 | 3 | 3 | 12:00–15:00 |
| `tarde` | 4 | 4 | 4 | 15:00 hasta el fin de la tarde (17, 18 o 19 según el mes) |
| `atardecer` | 5 | 5 | 5 | hasta el fin del atardecer (19, 20 o 21) |
| `noche` | 6 | 6 | 6 | hasta las 24:00 |
| `null` (sin dato) | 0 | 0 | 0 | |

### 3.7 `formato_partido`

En C es texto local ("Futbol 5", `partido.c:2626`). V1 mandaba un número y además `formato_partido_texto`. I usa texto "Futbol 5" (`partido-form.page.html:278-281`). R usa texto y lo convierte con `formato_numero` (`sync_repo.rs:405`).

Se usa el mismo vocabulario que `tipo_cancha`.

| Canónico | Texto local C / I / R | Número v1 |
|---|---|---|
| `futbol_5` | "Futbol 5" | 5 |
| `futbol_7` | "Futbol 7" | 7 |
| `futbol_8` | "Futbol 8" | 8 |
| `futbol_11` | "Futbol 11" | 11 |
| `null` (sin dato) | "" | 0 |

### 3.8 `tipo_cancha` (array)

C `cancha.c:102-137, 248-320`: el código simple es 5, 7, 8, 11 o 99. Si hay varios, se guarda `1000 + máscara` (bit 0 = F5, bit 1 = F7, bit 2 = F8, bit 3 = F11, bit 4 = Otro). R `src/domain/cancha_codes.rs:13` usa la misma codificación. I guarda un único texto (`features/canchas/cancha-form.page.html:77-82`).

| Canónico | C / R código simple | C / R bit de máscara | I texto |
|---|---|---|---|
| `futbol_5` | 5 | 1 << 0 | "Fútbol 5" |
| `futbol_7` | 7 | 1 << 1 | "Fútbol 7" |
| `futbol_8` | 8 | 1 << 2 | "Fútbol 8" |
| `futbol_11` | 11 | 1 << 3 | "Fútbol 11" |
| `otro` | 99 | 1 << 4 | "Otro" |
| `[]` (sin dato) | 0 | — | "" |

- El array va en el orden de la tabla y sin repetidos.
- Ionic, que guarda un solo valor, toma el primer elemento del array. La regla de no degradar conserva el resto.

### 3.9 `superficie` (array, de cancha)

C `cancha.c:467-553`: 0 = no sé, 1 = natural, 2 = sintético, 3 = cemento, 4 = otra. Si hay varias, se guarda `2000 + máscara` (bit 0 = natural, bit 1 = sintético, bit 2 = cemento, bit 3 = otra). R `cancha_codes.rs:65` usa la misma codificación. I guarda un único texto (`cancha-form.page.html:91-96`).

| Canónico | C / R código simple | C / R bit | I texto |
|---|---|---|---|
| `natural` | 1 | 1 << 0 | "Césped natural" |
| `sintetico` | 2 | 1 << 1 | "Césped sintético" |
| `cemento` | 3 | 1 << 2 | "Cemento" |
| `tierra` | — (degrada a `otra`) | — | "Tierra" |
| `otra` | 4 | 1 << 3 | "Otro" |
| `[]` (sin dato) | 0 | — | "" |

- `tierra` solo existe en Ionic. C y R la muestran como `otra`, y la regla de no degradar la conserva.
- El orden del array es el de la tabla.

### 3.10 `techada_estado`

C `cancha.c:556-592`. R `migrations/001_init.sql:72-73` y `src/app_canchas.rs:361-365`. I `cancha-form.page.html:105-108`.

| Canónico | C / R | I texto |
|---|---|---|
| `si` | 1 | "Sí" |
| `no` | 0 | "No" |
| `parcial` | — (degrada a `no_se`, código 2) | "Parcial" |
| `no_se` (defecto) | 2 | "NO SE" |

### 3.11 Tri-estados como boolean\|null

Para `tiene_marcador` y `atajaste_todo_el_partido`, C y R usan 0 = no especificado, 1 = sí y 2 = no. En JSON se escriben `null`, `true` y `false`. No son enums de texto porque tienen la forma de un booleano con un "no sé".

### 3.12 Escalas numéricas (no son enums de texto)

`dolor_fisico` (0–3), `arbitraje_score` (0–5) y las escalas 1–10 (`rendimiento_general`, `cansancio`, `estado_animo`, `intensidad`, `esfuerzo_percibido` y `rating_*`) viajan como enteros. Son ordinales y los tres clientes usan los mismos números, así que no hay mapeo que unificar.

### 3.13 Textos libres (no son enums)

En C estos campos son TEXT sin tabla cerrada y el usuario escribe lo que quiere, por eso viajan tal cual, sin normalizar:

- partido: `tipo_rival`, `posicion_jugada`, `condicion_cancha`, `arbitraje`;
- camiseta y botín: `estado_fisico`;
- botín: `superficie`;
- cancha: `estado`.

---

## 4. Lápida

```json
{
  "uuid": "a1d4f7c2-3b6e-4e91-8f2a-c5b07d9e1f64",
  "owner": "<auth id>",
  "deleted": true,
  "updated_at_client": "2026-11-24T08:00:00.000Z",
  "schema_version": 2,
  "payload": {}
}
```

- **`updated_at_client`:** el momento del borrado local (regla 2).
- **Subida:** igual que una modificación: PATCH si el registro existe, POST si no (sección 5).
- **Al recibirla:**
  - Si la fila local existe y gana (regla 8), se borra sin encolar. Si es cancha, camiseta o botín y el borrado falla por FK, se pone `activa = 0`. Se guardan `sync_base` y `sync_payload = {}`.
  - Si la fila local no existe, no se hace nada.
- **Resurrección:** un registro con `deleted = true` puede volver a `deleted = false` si alguien con un cambio más nuevo lo vuelve a subir.

---

## 5. Algoritmo

Estado local por colección: `cursor = (updated, id)` en `sync_config`. Por fila:

- `actualizado_en`: UTC ms Z, se actualiza en cada modificación local;
- `sync_base`;
- `sync_payload`;
- `remoto_id` (opcional, el `id` PB conocido).

Cola de pendientes: `sync_dirty (entidad, uuid, operacion)`. Conflictos: `sync_conflicto (entidad, uuid, local_json, remoto_json, creado_en)`.

```text
sincronizar():
    asegurar_sesion()                                 # siempre primero; ver sección 6
    para col en [canchas_sync, camisetas_sync, botines_sync, partidos_sync]:
        bajar(col)
    para col en [canchas_sync, camisetas_sync, botines_sync, partidos_sync]:
        subir(col)

asegurar_sesion():                                    # antes de tocar cursores o cola
    resp = POST users/auth-refresh (Authorization: token actual)
    si resp 200: guardar resp.token (y resp.record.id); seguir
    si resp 401 o 403: estado = "sesión vencida"; cortar el sync; pedir login
    si 5xx o error de red: cortar el sync

bajar(col):
    (X, Y) = cursor[col]                              # ("", "") la primera vez
    repetir:
        filtro = X == "" ? "" : '(updated > "X" || (updated = "X" && id > "Y"))'
        pagina = GET col/records?sort=updated,id&perPage=200&skipTotal=1&filter=filtro
        si pagina.items vacía: salir
        BEGIN
            para r en pagina.items: aplicar_remoto(col, r)
            (X, Y) = (ultimo.updated, ultimo.id); guardar cursor[col]
        COMMIT
        si len(pagina.items) < 200: salir

aplicar_remoto(col, r):                               # nunca encola nada (regla 9)
    si r.deleted == false y el payload es inválido (falta una obligatoria): log; return
    local = buscar_por_uuid(col, r.uuid)
    si local no existe:
        si r.deleted: return
        insertar(parsear(r.payload)); resolver relaciones por uuid (regla 10)
        local.sync_base = r.updated_at_client; local.sync_payload = r.payload
        local.actualizado_en = r.updated_at_client; local.remoto_id = r.id
        return
    local.remoto_id = r.id
    si hay_pendiente(col, r.uuid):
        si r.updated_at_client == local.sync_base: return        # el servidor no cambió
        registrar_conflicto(local, r); return                    # manual, no se toca la fila
    si r.updated_at_client > local.actualizado_en:
        si r.deleted: borrar_o_desactivar(local)
        si no:        actualizar(local, parsear(r.payload))
        local.sync_base = r.updated_at_client; local.sync_payload = r.payload
        local.actualizado_en = r.updated_at_client
    si no, si r.updated_at_client == local.actualizado_en:
        local.sync_base = r.updated_at_client                    # eco: no se aplica
    # si es menor: el local es más nuevo sin pendiente; se ignora

subir(col):
    para p en pendientes(col):
        local = buscar_por_uuid(col, p.uuid)                     # o su lápida local
        rem = local.remoto_id ? GET col/records/{remoto_id}
                              : primero(GET col/records?filter=uuid="U"&perPage=1)
        si rem existe y rem.updated_at_client == local.actualizado_en:
            marcar_hecho(p); continuar                           # ya estaba subido
        si rem existe y rem.updated_at_client != local.sync_base:
            registrar_conflicto(local, rem); continuar           # alguien subió en el medio
        cuerpo = { uuid, owner: auth.id, deleted, updated_at_client: local.actualizado_en,
                   schema_version: 2, payload: deleted ? {} : serializar(local, local.sync_payload) }
        resp = rem existe ? PATCH col/records/{rem.id} (cuerpo sin owner) : POST col/records cuerpo
        si resp == 404 y fue PATCH: resp = POST col/records cuerpo
        si resp == 400 por unicidad y fue POST: volver a empezar este pendiente una vez (ahora rem existe)
        si resp 2xx:
            local.sync_base = cuerpo.updated_at_client; local.sync_payload = cuerpo.payload
            local.remoto_id = resp.id; marcar_hecho(p)

serializar(local, preservado):                        # regla 5
    out = copia(preservado ?? {})
    para cada clave conocida k:
        v = valor_canonico(local, k)
        si preservado es null o parsear_clave(k, preservado[k]) != valor_local(local, k):
            out[k] = v
    return out
```

Resolución manual de un conflicto:

- **Gana lo local:** `sync_base = remoto.updated_at_client` y `actualizado_en = ahora`. Se deja el pendiente y la próxima subida pisa al servidor.
- **Gana lo remoto:** se aplica el remoto como en `aplicar_remoto` sin pendiente. Se borra el pendiente y `sync_base = remoto.updated_at_client`.

En ambos casos se borra el registro de conflicto.

---

## 6. Errores HTTP

### Sesión: cada sync empieza con `auth-refresh`

PocketBase (comprobado con 0.40.6) **no** responde 401 en las rutas de registros cuando el token está vencido o es inválido. Trata la petición como anónima y las reglas `owner = @request.auth.id` filtran todo:

| Ruta con token vencido o inválido | Respuesta real |
|---|---|
| `GET col/records` (list) | 200 con `items: []` |
| `GET` / `PATCH col/records/{id}` | 404 |
| `POST col/records` | 400 `"Failed to create record."` con `data {}` |
| `POST /api/collections/users/auth-refresh` | **401** |

Si el cliente confiara en el 401 de los registros, con un token vencido la bajada terminaría vacía sin avisar y la subida fallaría con mensajes engañosos. Por eso cada sync empieza con `POST /api/collections/users/auth-refresh` y el token actual:

- **200:** se guarda el token nuevo (`token`) y se sigue con la sync.
- **401 o 403:** se corta la sync **antes** de tocar cursores o la cola de pendientes. El estado queda en "sesión vencida" y se pide volver a iniciar sesión (`auth-with-password`).
- **5xx o error de red:** se corta la sync, igual que en la tabla de abajo.

Las ramas de "401 en registros" de la tabla quedan como defensa, pero ya no son el mecanismo principal.

| Respuesta | Cuándo | Qué hace el cliente |
|---|---|---|
| 400 por unicidad (`validation_not_unique` en `uuid`/`owner`) | POST de un uuid que ya existe para ese owner | GET por `filter=uuid="U"` y se repite el pendiente como PATCH, con el chequeo de conflicto. Solo una vez |
| 400 de validación (otro campo) | `updated_at_client` mal formado, `schema_version < 2`, payload de más de 2 MB | El pendiente queda en `error` con el mensaje. No se reintenta en bucle y se sigue con los demás |
| 401 en registros | Defensa: PB no lo devuelve con un token vencido (ver arriba) | Se renueva la sesión (`POST /api/collections/users/auth-refresh` o `auth-with-password`) y se reintenta **una** vez. Si vuelve a fallar, se corta el sync sin mover cursores |
| 403 | Reglas que no se cumplen (por ejemplo, owner ajeno en un create) | Pendiente en `error`; es un bug del cliente |
| 404 en GET/PATCH por id | El `remoto_id` guardado no existe o no es del usuario | Se olvida `remoto_id` y se hace POST |
| 5xx o error de red | | Se corta el sync. Los pendientes quedan y el cursor queda en la última página aplicada |

---

## 7. Fixtures

`fixtures/` tiene el **cuerpo exacto** de un registro PB (todo menos `owner`,
que se completa en runtime con el id del usuario autenticado). Son el test de
compatibilidad de los 4 clientes: `parsear → fila local → serializar = fixture`,
con la regla 5.

| Archivo | Para qué |
|---|---|
| `cancha.json` | Todas las claves de cancha con valores distintos del defecto (multi-tipo, `tiene_marcador = true`, `activa = false`) |
| `camiseta.json` | Todas las claves de camiseta |
| `botin.json` | Todas las claves de botín |
| `partido.json` | Todas las claves de partido. Referencia por uuid a los tres anteriores. `clima = lluvia_moderada` prueba la degradación en Ionic |
| `partido_lapida.json` | Lápida del mismo uuid que `partido.json`, con `updated_at_client` posterior. Aplicada después de `partido.json`, borra el partido |
| `partido_min.json` | Solo las claves obligatorias: todo lo demás toma su defecto y no debe aparecer al reserializar |
| `partido_claves_extra.json` | Clave desconocida `x_futuro` y enum desconocido `clima = "granizo"`, que deben volver intactos. `camiseta_uuid = null` prueba la relación vacía |

`scripts/verificar.ps1` comprueba que PB acepta todos los fixtures y los
devuelve sin cambios (salvo el orden de las claves).
