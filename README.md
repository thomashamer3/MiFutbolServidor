# MiFutbolServidor

Hub del sync de MiFutbol. Lo comparten MiFutbolC, MiFutbolC#, MiFutbolMobile
y MiFutbolR, que sincronizan canchas, camisetas, botines y partidos contra un
único PocketBase.

- `pb_migrations/`: esquema del servidor (4 colecciones `*_sync`). Se aplica solo al arrancar.
- `CONTRATO_SYNC.md`: [contrato de sync v2](CONTRATO_SYNC.md), con reglas, campos por entidad, enums y el algoritmo.
- `MANUAL_USUARIO.md`: [guía de uso para el usuario final](MANUAL_USUARIO.md) (arranque, cuentas y cómo sincronizar desde cada app).
- `fixtures/`: registros golden v2 que usan los tests de compatibilidad de los clientes.
- `scripts/`: arranque y verificación.

## Requisitos

- PowerShell 7 (`pwsh`).
- `pocketbase.exe` 0.40.x en la raíz del repo. No se versiona: hay que copiarlo de
  `MiFutbolIonic/MiFutbol/pocketbase_0.40.6_windows_amd64/` o
  descargarlo de <https://github.com/pocketbase/pocketbase/releases>.

## Arrancar

```powershell
pwsh -File scripts/iniciar.ps1                       # 0.0.0.0:8090
pwsh -File scripts/iniciar.ps1 -Http 127.0.0.1:8091  # otra dirección
```

- Los datos quedan en `pb_data/` (ignorado por git).
- La primera vez, crea el superuser con `./pocketbase.exe superuser upsert <email> <clave>`.
- Los usuarios de la app van en la colección `users`.

## Verificar

```powershell
pwsh -File scripts/verificar.ps1
```

Levanta un PocketBase limpio en una carpeta temporal y un puerto libre, aplica
las migraciones y sube los fixtures con dos usuarios. Comprueba:

- unicidad por owner;
- reglas de acceso y que el owner no se pueda cambiar;
- el cursor `updated,id`;
- la validación de `updated_at_client`.

Termina con código distinto de 0 si algo falla y siempre limpia lo que creó.

## Licencia

Copyright (C) 2026 Thomas Hamer.

Este proyecto se distribuye bajo la **GNU General Public License v3.0** (ver
[LICENSE](LICENSE)): se puede usar, estudiar, modificar y redistribuir, y las
versiones modificadas que se publiquen deben conservar la misma licencia.

PocketBase no se incluye en el repositorio y conserva su propia licencia MIT.
