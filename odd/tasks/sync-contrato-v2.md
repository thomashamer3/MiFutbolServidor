# Feature: sync-contrato-v2

Localizador: `MiFutbolServidor/odd/tasks/sync-contrato-v2.md` (repo hub). Espejo Engram: `odd/sync-contrato-v2/tasks`.

## Objetivo
Que MiFutbolC, MiFutbolC#, MiFutbolMobile (MiFutbolIonic) y MiFutbolR sincronicen partido, camiseta, botín y cancha a través de un único PocketBase, con un contrato común (v2) y el mismo esquema en las 4 tablas, sin pérdida de campos ni duplicados.

## Problema (evidencia, informe de exploración 2026-11-25)
- `updated_at_client` mezcla hora local sin zona (partidos de C/R) y UTC Z (Ionic, entidades de C/R). El LWW compara strings, así que elige mal.
- Ionic convierte `fecha_hora` a UTC Z y C/R la reciben corrida.
- Enums: Ionic manda números para clima/tarjeta/estado_cancha y C solo acepta texto.
- Precio: C/R mandan `precio` en pesos e Ionic `precio_centavos`. Se pierde en ambos sentidos.
- C/R ponen el NOMBRE de la camiseta en `camiseta_uuid`. Cancha, camiseta y botín se resuelven por nombre, lo que genera duplicados y fusiones.
- C mueve el cursor en medio de la paginación (saltea registros). C/R filtran por reloj del cliente.
- Ionic: el borrado remoto gana siempre y genera un delete de eco. Hace PATCH sin detectar conflicto.
- PocketBase: no hay migraciones, solo `pb_schema.json` importado a mano. UNIQUE(uuid) es global y no por owner. `pb_data` no tiene las colecciones (no hay datos que migrar).
- C# no tiene sync, uuid, marcas de tiempo ni borrado lógico.

## Decisiones del usuario (2026-11-25)
- Alcance: partido + camiseta + botín + **cancha** (nueva `canchas_sync`). Las relaciones viajan por uuid real.
- Conflictos: LWW automático; si ambos lados cambiaron desde la última sync, se registra un conflicto manual.
- Hub: nuevo repo `MiFutbolServidor` (migraciones, script, contrato, fixtures).
- MiFutbolC: worktree desde `master` en `Proyectos/MiFutbolC-worktrees/sync-v2`, sin tocar los cambios en curso de `feat/mejoras-modificar-modulos`.

## Contrato v2 (reglas; el detalle por campo vive en `CONTRATO_SYNC.md`)
1. **Registro PB** (las 4 colecciones): `uuid` (text, obligatorio), `owner` (text = auth id), `deleted` (bool), `updated_at_client` (text), `schema_version` (number = 2), `payload` (json). Sin columnas desnormalizadas. Índice UNIQUE(owner, uuid). Reglas: todo `owner = @request.auth.id`.
2. **Marcas de tiempo:** `updated_at_client` y `actualizado_en` local de las 4 tablas, en UTC ISO `YYYY-MM-DDTHH:MM:SS.sssZ`. Se generan al modificar la fila, no al encolar.
3. **`fecha_hora` del partido:** hora de pared local, sin zona, `YYYY-MM-DDTHH:MM`. Nadie la convierte a UTC.
4. **Payload:** claves en snake_case; enums como **texto** canónico (tabla en el contrato); dinero en `*_centavos` enteros; booleanos JSON; relaciones como `cancha_uuid` / `camiseta_uuid` / `botin_uuid` (null si no hay). Los ids locales nunca viajan.
5. **Claves desconocidas se preservan:** cada cliente guarda el último payload recibido (`sync_payload` TEXT) y, al subir, parte de él y pisa solo las claves que conoce.
6. **Bajada:** cursor por colección sobre el `updated` del servidor más `id`: `sort=updated,id`, `filter=(updated>X || (updated=X && id>Y))`, perPage 200. El cursor se guarda después de aplicar cada página.
7. **Orden:** primero baja (pull) y después sube (push). Orden de entidades: cancha, camiseta, botín, partido.
8. **Conflicto:** cada fila guarda `sync_base` = `updated_at_client` de la última versión acordada con el servidor.
   - Al bajar, si la fila tiene un cambio local pendiente y el remoto trae un `updated_at_client != sync_base`, se registra un conflicto manual.
   - Si no hay pendiente, gana el mayor `updated_at_client` (si es igual, se ignora: es un eco).
   - Al subir, se hace PATCH si existe y POST si no; después se actualiza `sync_base`.
9. **Borrados:** lápida = registro con `deleted=true` y `payload={}` que queda para siempre en PB.
   - Se aplica con las mismas reglas de LWW y conflicto.
   - Aplicar un cambio remoto (incluido un borrado) **nunca** encola un cambio local.
   - Si borrar una cancha, camiseta o botín falla por FK, se desactiva (`activa=0`).
10. **Resolución de relaciones:** solo por uuid. Si el uuid referido todavía no existe localmente, el partido queda con la relación pendiente (null o "Sin X" según el cliente) y se resuelve cuando llega la entidad. Nunca se adopta por nombre.

## Checklist
- [x] **T1 Hub PocketBase** — HECHO. Commits `dccda96`, `cf91ffd` y `deed45d` en `feat/sync-contrato-v2`. Evidencia: `pwsh -File scripts/verificar.ps1` → 49 OK, exit 0 (corrido por el padre). Decisiones técnicas aceptadas al cerrar T1:
  - regla de "no degradar";
  - GET antes de cada PATCH o POST para detectar conflictos;
  - `tipo_cancha` y `superficie` como arrays;
  - `predeterminada`/`predeterminado` no viajan;
  - los borradores de Ionic no se suben.

  Gotchas:
  - PB ordena alfabéticamente las claves del payload;
  - `ConvertFrom-Json`/`System.Text.Json` puede convertir los strings de fecha a DateTime, así que hay que leerlos como string;
  - los fixtures llevan UTF-8 con acentos.

  Alcance original: (repo MiFutbolServidor): `pb_migrations/` JS con las 4 colecciones v2; `scripts/iniciar.ps1`; `scripts/verificar.ps1` (PB en carpeta temporal + migraciones + usuario de prueba + POST de fixtures + checks de unicidad, reglas y cursor); `CONTRATO_SYNC.md` con la tabla de campos y enums por entidad, derivada de C; `fixtures/*.json` golden (una fila por entidad, más lápida). Binario `pocketbase.exe` copiado desde Ionic y en `.gitignore`. Ruta: delegado (writer trigger: más de 2 archivos no triviales).
- [x] **T2 MiFutbolC** — HECHO. Commit `d178e9f` en `feat/sync-contrato-v2` (worktree `MiFutbolC-worktrees/sync-v2`). Diff +2390/−3678: reemplaza el motor v1.
  - Evidencia (corrida por el padre): build release sin warnings nuevos y `ctest` 19/19. El writer probó además una sync real entre dos dispositivos simulados contra el PB del hub: 25/25 checks, con 251 partidos paginados en páginas de 200.
  - Bug encontrado y corregido: `_spawnvp` no entrecomilla los argumentos, así que los encabezados de curl con espacio se cortaban y la sync de Windows fallaba. Es probable que `master` y `openmeteo_client.c` tengan el mismo bug.
  - Preguntas pendientes:
    - `favorito` está duplicado en `partido.favorito` y `partido_meta`;
    - los cursores y `remoto_id` se comparten entre la URL local y la remota;
    - la primera migración encola todo.

  Alcance original: al contrato v2 (worktree `sync-v2` desde master): migración de esquema (uuid único, actualizado_en UTC, sync_base, sync_payload, cancha uuid y tombstones), sync de cancha, serialización y parseo v2, cursor de servidor, pull→push, test con los fixtures. Ruta: delegado.
- [x] **T3 MiFutbolR** — HECHO. Commit `99a9cbe` en `feat/sync-contrato-v2`. Diff +2477/−1533; migración `021_sync_v2.sql`.
  - Evidencia (corrida por el padre): `cargo test` 391/391 y clippy `-D warnings` OK. `cargo fmt --check` falla solo en `app_bienestar.rs`, `legacy_import_service.rs` y `tests/usuario_ui.rs`, que el diff no toca (ya fallaban antes).
  - Bug previo corregido: `ON DELETE RESTRICT` devuelve 1811, no 787, así que la desactivación por FK nunca se disparaba.
  - Sin probar: contra un PB real (solo hay un PB falso).
  - Preguntas pendientes:
    - una fila "Sin cancha" subida como real por otro cliente;
    - el reloj atrasado al resolver un conflicto con "gana local";
    - doble fuente `cancha_tipo` y columna.

  Alcance original: al contrato v2: migración SQL nueva y lo mismo que T2. Ruta: delegado.
- [x] **T4 MiFutbolMobile** — HECHO. Commit `888d294` en `feat/sync-contrato-v2`. Diff +1732/−1636; se borró `pb_schema.json`.
  - Evidencia (corrida por el padre): `npm run test:ci` 126/126 y lint OK. El writer corrió además `ng build` OK.
  - Sin probar: contra un PB real, y en Android la parte `localtime` de la migración V5. El 401 no está implementado.
  - `MiFutbolMobile.md` está en `.gitignore`: su sección 9 v2 quedó solo en disco.
  - Preguntas pendientes:
    - `atajaste_todo` null → false;
    - conflictos manuales por uuid compartido de v1 aunque el contenido sea idéntico;
    - lápida remota a la papelera con `activa=0`.

  Alcance original: al contrato v2: enums a texto, `fecha_hora` local, precio en centavos, relaciones por uuid (incluido botín), pull→push, borrado sin eco, cancha sync, test con los fixtures. Ruta: delegado.
- [x] **T5 MiFutbolC#** — HECHO.
  - Commits: `c022e29` (estado inicial, master), `674cf40`, `7f15c5a` y `108d15b` en `feat/sync-contrato-v2`. Diff +2557/−2 (el tamaño corresponde a un cliente de sync completo desde cero).
  - Evidencia (corrida por el padre): `dotnet build` sin errores y `dotnet test` 76/76. El writer probó además una sync real entre dos BD contra el PB del hub.
  - Sin probar: la UI a mano, la renovación tras un 401 y la paginación con más de 200 registros.
  - Preguntas pendientes:
    - `formato_partido=otro` no está en el contrato;
    - las filas "Sin cancha" y "Sin camiseta" se ven en los listados;
    - hay campos nuevos sin formulario;
    - los datos previos se suben todos en la primera sync (duplicados si otro dispositivo cargó lo mismo a mano);
    - guardar o no el correo.

  Alcance original: `git init`, migración de las 4 tablas (uuid, timestamps, borrado, sync_base, sync_payload, columnas faltantes de partido), tablas sync_config/dirty/conflicto, `SyncService` con HttpClient, UI mínima (configurar, login, sincronizar, conflictos), test con los fixtures. Ruta: delegado.
- [x] **T6 E2E** — HECHO, sin bugs en los clientes ni commits.
  - Montaje: PB real 0.40.6 con las migraciones del hub y un `--dir` temporal.
  - Escenario de relevo C→C#→R→Mobile→C, más conflicto C/R, idempotencia y paginación de 210 partidos (el corte de página cae en un grupo con el mismo `updated`). 8/8 OK.
  - Oráculo: re-serialización de cada cliente contra el payload del servidor, con 0 diferencias en cada paso.
  - Arneses guardados en `scratchpad\e2e-t6\`.
  - **Problema del contrato:** PB 0.40.6 no devuelve 401 con un token vencido. El list responde 200 vacío, GET/PATCH responden 404 y POST responde 400 con `data {}`. Solo `auth-refresh` da 401. → T7.
  - Limpieza: se borraron los backups `mifutbol_e2e_*.db` que había dejado T2 en OneDrive.

  Alcance original: un PB real con migraciones; cada cliente sube su fixture y baja los de los demás; verificar igualdad campo por campo, LWW, conflicto y borrado. Ruta: inline más delegados por cliente.

- [x] **T7 Sesión vencida** (sale de T6) — HECHO.
  - Contrato, sección 6: cada sync empieza con `POST /api/collections/users/auth-refresh`. Un 200 renueva el token y lo guarda. Un 401 o 403 aborta la sync sin mover cursores y pide volver a iniciar sesión. Un error de red aborta.
  - Commits: C `ddc30f0` (worktree `sync-v2`), C# `f1f7e22`, R `9627109`, Mobile `faac9cb`; contrato §6 en el hub `9cc74a0`.
  - Evidencia: `cargo test` (R) 2/2 nuevos y suite completa en verde; `dotnet test` 76/76 (C#); `npm run test:ci` 128/128 y lint OK (Mobile); build + `ctest` (C). Cada cliente: refresh OK guarda el token, refresh 401/403 corta sin mover cursores ni cola con estado "sesión vencida".
  - Ruta: delegado (un writer, 5 repos, cambio chico en cada uno).

## Aceptación
- Los 4 clientes pasan su test de fixtures v2 (parse → fila local → serialize = fixture, respetando claves preservadas).
- `scripts/verificar.ps1` pasa contra un PB limpio.
- E2E: un partido creado en cualquier cliente aparece igual en los otros 3, incluidos cancha, camiseta y botín por uuid, enums, precio y fecha_hora.

## Checks
- TDD: apagado (fuente: no hay configuración de proyecto ni de sesión; consta en `odd/` de C, R e Ionic). Se corren checks funcionales.
- C: `cmake --build --preset build-release` + `ctest --test-dir build/release`.
- R: `cargo test` + `cargo clippy`.
- Mobile: `npm run test:ci` + `npm run lint` si existe.
- C#: `dotnet build` + `dotnet test tests/MiFutbolC.Tests`.
- Hub: `scripts/verificar.ps1`.

## Entrega
- Pronóstico: más de 400 líneas por repo (5 repos). Hay un slice por repo y su rama; push y PR quedan a decisión del usuario.
- Estrategia: `ask-on-risk`; se pregunta antes del primer PR.
- RDD: `gentle-ai` no está instalado → `disabled/unmanaged`.
- CodeGraph del worktree de C: sin índice propio (gentle-ai no disponible), se usan herramientas de archivos.

## Progreso
- 2026-11-25: exploración terminada (informe del agente Explore), decisiones tomadas, documento creado. Siguiente: T1.
- 2026-11-25: T1 cerrada y verificada. Se lanzan T2–T5 en paralelo, con un writer por repo.
- 2026-11-25: los 4 writers se cortaron por el límite de uso (HTTP 429) a mitad de trabajo, con los cambios sin commitear en cada repo. Se reanudaron los mismos agentes después del reinicio. T2 tenía errores de compilación a medio escribir en `sync_entidades.c`.
