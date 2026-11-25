# Arranca el PocketBase del hub con pb_data en el repo. Las migraciones de
# pb_migrations se aplican solas al arrancar.
# Uso: pwsh -File scripts/iniciar.ps1 [-Http 0.0.0.0:8090]
param([string]$Http = '0.0.0.0:8090')
$ErrorActionPreference = 'Stop'

$raiz = Split-Path -Parent $PSScriptRoot
$pb = Join-Path $raiz 'pocketbase.exe'
if (-not (Test-Path $pb)) { throw "Falta $pb (ver README)" }

& $pb serve --http $Http --dir (Join-Path $raiz 'pb_data') --migrationsDir (Join-Path $raiz 'pb_migrations')
exit $LASTEXITCODE
