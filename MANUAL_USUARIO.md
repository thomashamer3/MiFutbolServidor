# Manual de usuario — Sincronización de MiFutbol (PocketBase)

Este manual explica cómo usar la sincronización entre las cuatro aplicaciones de
MiFutbol a través del servidor **MiFutbolServidor** (PocketBase):

| Aplicación | Tipo | Rama con sync |
|---|---|---|
| **MiFutbolC** | Escritorio, consola (C) | `feat/sync-contrato-v2` |
| **MiFutbolC#** | Escritorio (C# / WinForms) | `feat/sync-contrato-v2` |
| **MiFutbolMobile** | Móvil (Ionic / Android) | `feat/sync-contrato-v2` |
| **MiFutbolR** | Escritorio, consola (Rust) | `feat/sync-contrato-v2` |

---

## 1. Qué se sincroniza

Las cuatro aplicaciones comparten, por **usuario**, estos cuatro tipos de datos:

1. **Canchas** (nombre, dirección, tipo, superficie, precios, servicios, foto…).
2. **Camisetas** (nombre, colores, marca, temporada, costo, observaciones…).
3. **Botines** (nombre, marca, talle, superficie, costo…).
4. **Partidos** (fecha, goles, asistencias, resultado, rival, clima, métricas,
   la cancha/camiseta/botín usados…).

Todo lo demás (lesiones, finanzas, estadísticas, tiendas, bienestar, etc.) es
**local** de cada aplicación y no viaja.

Cada cuenta de PocketBase ve **solo sus propios datos**: aunque dos usuarios
tengan registros iguales, no se mezclan.

---

## 2. Cómo funciona (en una frase)

Un único PocketBase hace de "hub". Cada aplicación **primero baja** los cambios
que hicieron las demás y **después sube** los suyos, en el orden
cancha → camiseta → botín → partido. Si el mismo registro cambió en dos lugares
desde la última sincronización, queda como **conflicto** para que vos decidas
cuál gana.

---

## 3. Requisitos

En la computadora que hace de servidor:

- **Windows** y **PowerShell 7** (`pwsh`).
- `pocketbase.exe` 0.40.x en la carpeta de `MiFutbolServidor` (ya viene copiado;
  si falta, ver el `README.md`).

En cada dispositivo que se sincroniza:

- Tener la aplicación (C, C#, Mobile o R) y acceso a la red donde esté el
  servidor (misma Wi-Fi, o una URL pública si el servidor está expuesto).

---

## 4. Arrancar el servidor

En la computadora que hace de hub, dentro de `MiFutbolServidor`:

```powershell
pwsh -File scripts/iniciar.ps1                 # escucha en 0.0.0.0:8090
pwsh -File scripts/iniciar.ps1 -Http 127.0.0.1:8091   # otra dirección/puerto
```

- Las tablas se crean solas la primera vez (migraciones).
- Los datos quedan en `pb_data/` (no se versiona).
- Dejá la ventana abierta mientras sincronizás.

> **Para usarlo desde el teléfono (Mobile):** la URL no es `127.0.0.1`, sino la
> IP de esta computadora en la red local, por ejemplo `http://192.168.0.10:8090`.
> Podés verla con `ipconfig` (campo "Dirección IPv4"). Si el teléfono no
> conecta, revisá que el firewall de Windows permita el puerto 8090.

---

## 5. Crear las cuentas de usuario

Cada persona (o cada "conjunto de datos") usa una cuenta de PocketBase con
**correo y contraseña**. Las aplicaciones solo tienen *iniciar sesión*; la
cuenta se crea una sola vez desde acá.

### 5.1 Superusuario (admin, opcional pero recomendado)

```powershell
.\pocketbase.exe superuser upsert admin@example.com unaClaveSegura
```

Con ese correo y clave entrás al panel de administración en
**http://127.0.0.1:8090/_/** y podés crear usuarios, revisar registros y ajustar
permisos.

### 5.2 Crear un usuario normal

Opción A — desde el panel admin (`/_/`): abrí la colección **users** → **New
record** → completá `email`, `password`, `passwordConfirm` y `verifyConfirm`.

Opción B — por API (copiá y pegá en PowerShell, con el servidor encendido):

```powershell
Invoke-RestMethod -Method Post `
  -Uri "http://127.0.0.1:8090/api/collections/users/records" `
  -ContentType "application/json" `
  -Body '{"email":"tu@correo.com","password":"tuClave","passwordConfirm":"tuClave"}'
```

> El correo y la clave son los que después ponés en **todas** las aplicaciones
> de ese mismo usuario, para que compartan los datos entre sí.

---

## 6. Configurar cada aplicación

El flujo es el mismo en las cuatro: **configurar la URL → iniciar sesión →
sincronizar**.

### 6.1 MiFutbolC (consola, C)

En el **menú principal**, opción **25 · Sincronización (PocketBase)**. Dentro:

1. **Configurar servidor**: escribí la URL local (Wi-Fi) y/o la remota (HTTPS).
   - Local, ejemplo: `http://192.168.0.10:8090` (o `http://127.0.0.1:8090`).
   - Remota: la URL pública si tenés una (dejala vacía si no).
2. **Iniciar sesión**: correo y contraseña de PocketBase.
3. **Sincronizar ahora**: baja y sube los cambios.
4. **Subir todos los partidos**: reenvía todo tu historial local (útil la
   primera vez, sin duplicar).
5. **Estado y pendientes**: ve cuántos pendientes, conflictos y cuándo fue la
   última sync.
6. **Resolver conflictos**: te muestra cada conflicto y elegís `1` (conservar
   local) o `2` (conservar servidor).
7. **Activar/desactivar auto-sync al iniciar**.
8. **Cerrar sesión**.

### 6.2 MiFutbolC# (escritorio)

1. Levantá el servidor (sección 4).
2. Abrí **Archivo → Sincronización…**.
3. Escribí la **URL** (ej. `http://127.0.0.1:8090`), tu **correo** y tu
   **contraseña** de PocketBase.
4. Pulsá **Sincronizar ahora**. Solo se guarda el token de sesión; la
   contraseña no queda guardada.
5. La ventana muestra **pendientes**, **conflictos** y la **última
   sincronización**.

Si un registro cambió en este equipo y en otro, aparece en la lista de
conflictos: elegí **Quedarme con lo local** o **Usar lo del servidor**.

### 6.3 MiFutbolMobile (Ionic / Android)

1. Andá a la pestaña **Más → Sincronización**.
2. La primera vez te pide **URL de PocketBase**, **Email** y **Contraseña** →
   **Iniciar sesión**.
   - En el teléfono, la URL es la IP de la PC en la red (ej.
     `http://192.168.0.10:8090`), no `localhost`.
3. Ya configurada, la pantalla muestra URL, correo, **pendientes**,
   **conflictos** y **última sincronización**, con los botones:
   - **Sincronizar ahora**.
   - **Subir todos** (primera vez / reenviar todo).
   - **Cerrar sesión**.
4. El interruptor **Sincronización automática al abrir** sincroniza solo al
   entrar, sin apretar nada.
5. Si hay conflictos, abajo aparecen con **Conservar local** o **Usar versión
   remota**.

### 6.4 MiFutbolR (consola, Rust)

Abrí el módulo **Sincronización (PocketBase)**. Las opciones son las mismas que
en C:

1. **Configurar servidor** → URL local (Wi-Fi) y URL remota (HTTPS).
2. **Iniciar sesión** → correo y contraseña (se guarda solo el token).
3. **Sincronizar ahora**.
4. **Subir todo** → reenvía canchas, camisetas, botines y partidos.
5. **Estado y pendientes**.
6. **Resolver conflictos** → elegí entre la copia local y la del servidor.
7. **Activar/desactivar auto-sync al iniciar**.
8. **Cerrar sesión**.

---

## 7. Primera sincronización (importante)

La primera vez que conectás una aplicación que **ya tenía datos**, esos datos
son nuevos para el servidor y se van a subir todos. Usá **Subir todos** (o su
equivalente) para mandar el historial completo.

Consejo para evitar duplicados: empezás con **una** aplicación, subís todo; y
recién después conectás las demás, que bajarán ese historial. Si dos
aplicaciones ya tenían los mismos datos cargados a mano, la primera subida puede
generar **conflictos** (resolvelos eligiendo una de las dos copias) o registros
duplicados si los datos no eran idénticos.

---

## 8. Qué pasa en cada sincronización

1. **Renovar sesión** (`auth-refresh`). Si la sesión venció, la aplicación te
   pide volver a iniciar sesión y no toca nada.
2. **Bajar** todo lo nuevo del servidor (cancha → camiseta → botín → partido).
3. **Subir** lo que cambiaste localmente.
4. Si algo cambió en ambos lados desde la última sync, queda como **conflicto**.

Reglas que conviene saber:

- **Gana el cambio más nuevo** (por marca de tiempo). Los cambios viejos se
  ignoran.
- **Borrar** un registro no lo elimina del servidor: lo marca como "borrado" y
  ese borrado también se sincroniza a los demás dispositivos.
- **Relaciones por uuid**: un partido apunta a su cancha, camiseta y botín por
  un identificador estable, no por nombre. Si la entidad todavía no llegó, el
  partido queda "pendiente" y se resuelve cuando llega.
- **Sin duplicados**: cada registro tiene un `uuid` único por usuario; aunque
  lo mandes dos veces, no se duplica.

---

## 9. Resolver conflictos

Un conflicto significa que **el mismo registro cambió en este dispositivo y en
otro** (o en el servidor) desde la última sincronización. Vos elegís:

| Opción | Qué hace |
|---|---|
| **Conservar local** | Tu versión gana y se vuelve a subir al servidor. |
| **Usar / conservar servidor** | Se descarta tu cambio y se aplica la versión del servidor. |

Dónde se resuelve en cada app:

- **C**: opción 6 del menú de sincronización (1 = local, 2 = servidor).
- **C#**: en la lista de conflictos de la ventana de sincronización.
- **Mobile**: en la lista de conflictos de la pantalla Sincronización.
- **R**: opción 6 del menú de sincronización.

---

## 10. Solución de problemas

| Problema | Causa probable / solución |
|---|---|
| **"Sesión vencida"** | El token expiró. Volvé a **Iniciar sesión** con tu correo y contraseña. |
| **No conecta / "No se pudo conectar"** | El servidor no está corriendo (`scripts/iniciar.ps1`), la URL está mal escrita, o no hay red. Verificá la URL y el firewall (puerto 8090). |
| **Desde el teléfono no anda** | Usá la IP de la PC en la red (`http://192.168.x.x:8090`), no `127.0.0.1` ni `localhost`. Asegurate de estar en la misma Wi-Fi. |
| **"Correo o contraseña incorrectos"** | La cuenta no existe o la clave está mal. Creala en el panel admin (sección 5) o revisá la clave. |
| **La primera sync no sube nada** | Puede que no haya cambios pendientes. Usá **Subir todos** para forzar el envío inicial. |
| **Aparecen duplicados** | Dos apps tenían los mismos datos cargados a mano antes de sincronizar. Resolvé los conflictos y, de ahí en más, no se duplica. |
| **Un partido muestra "Sin cancha"/"Sin camiseta"** | La relación llegó antes que la entidad. Sincronizá de nuevo: cuando llegue la cancha/camiseta se asigna sola. |
| **El servidor no arranca** | Falta `pocketbase.exe` (ver `README.md`) o `pwsh` no está instalado. |

---

## 11. Referencias

- **`CONTRATO_SYNC.md`** — la norma técnica completa (campos, enums, algoritmo
  de conflicto y borrado), para quien implementa o audita.
- **`README.md`** — requisitos, arranque y cómo verificar el hub
  (`scripts/verificar.ps1`).
- **`pb_migrations/`** — esquema del servidor (4 colecciones `*_sync`).
- **`fixtures/`** — registros de ejemplo que usan los tests de cada cliente.
