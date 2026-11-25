# Test del hub: levanta PocketBase limpio en una carpeta temporal, aplica
# pb_migrations y comprueba unicidad, reglas, cursor y validaciones del
# contrato v2 con los fixtures. Uso: pwsh -File scripts/verificar.ps1
$ErrorActionPreference = 'Stop'

$raiz = Split-Path -Parent $PSScriptRoot
$pb = Join-Path $raiz 'pocketbase.exe'
$migraciones = Join-Path $raiz 'pb_migrations'
$fixtures = Join-Path $raiz 'fixtures'
if (-not (Test-Path $pb)) { throw "Falta $pb (ver README)" }

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("mifutbol-pb-" + [guid]::NewGuid().ToString('N'))
$datos = Join-Path $tmp 'pb_data'
New-Item -ItemType Directory -Force $datos | Out-Null

$escucha = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
$escucha.Start(); $puerto = $escucha.LocalEndpoint.Port; $escucha.Stop()
$base = "http://127.0.0.1:$puerto"

$script:fallos = 0
function Test-Check([string]$Nombre, [bool]$Ok, [string]$Detalle = '') {
    if ($Ok) { Write-Host "OK   $Nombre" }
    else { Write-Host "FAIL $Nombre $Detalle" -ForegroundColor Red; $script:fallos++ }
}

function Invoke-Pb([string]$Metodo, [string]$Ruta, $Cuerpo = $null, [string]$Token = '') {
    $p = @{ Method = $Metodo; Uri = "$base$Ruta"; SkipHttpErrorCheck = $true; Headers = @{} }
    if ($Token) { $p.Headers.Authorization = $Token }
    if ($null -ne $Cuerpo) {
        $p.Body = $Cuerpo | ConvertTo-Json -Depth 30 -Compress
        $p.ContentType = 'application/json; charset=utf-8'
    }
    $r = Invoke-WebRequest @p
    $json = $null
    if ($r.Content) { $json = $r.Content | ConvertFrom-Json -Depth 50 -DateKind String }
    [pscustomobject]@{ Status = [int]$r.StatusCode; Json = $json }
}

function Get-Fixture([string]$Nombre, [string]$Owner) {
    $f = Get-Content -Raw -Encoding utf8 (Join-Path $fixtures "$Nombre.json") | ConvertFrom-Json -AsHashtable -DateKind String
    $f.owner = $Owner
    $f
}

function New-Usuario([string]$Email) {
    $clave = 'clave-de-prueba-123'
    $r = Invoke-Pb POST '/api/collections/users/records' @{ email = $Email; password = $clave; passwordConfirm = $clave }
    if ($r.Status -ne 200) { throw "No se pudo crear $Email ($($r.Status))" }
    $a = Invoke-Pb POST '/api/collections/users/auth-with-password' @{ identity = $Email; password = $clave }
    if ($a.Status -ne 200) { throw "No se pudo autenticar $Email ($($a.Status))" }
    [pscustomobject]@{ Id = $a.Json.record.id; Token = $a.Json.token }
}

# PB devuelve las claves del json ordenadas: se compara con las claves ordenadas.
function ConvertTo-JsonOrdenado($Valor) {
    function Sort-Claves($v) {
        if ($v -is [Collections.IDictionary]) {
            $o = [ordered]@{}
            foreach ($k in ($v.Keys | Sort-Object)) { $o[$k] = Sort-Claves $v[$k] }
            return $o
        }
        if ($v -is [Collections.IList]) { return , @($v | ForEach-Object { Sort-Claves $_ }) }
        $v
    }
    Sort-Claves $Valor | ConvertTo-Json -Depth 30 -Compress
}

function ConvertTo-FiltroUrl([string]$Filtro) { [uri]::EscapeDataString($Filtro) }

$coleccionDe = [ordered]@{
    cancha = 'canchas_sync'; camiseta = 'camisetas_sync'; botin = 'botines_sync'
    partido = 'partidos_sync'; partido_min = 'partidos_sync'; partido_claves_extra = 'partidos_sync'
}

$proceso = $null
try {
    $su = 'superuser@verificar.local'; $suClave = 'clave-superuser-123'
    & $pb superuser upsert $su $suClave --dir $datos --migrationsDir $migraciones | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'superuser upsert fallo' }

    $q = { param($s) '"' + $s + '"' }
    $argumentos = @('serve', '--http', "127.0.0.1:$puerto", '--dir', (& $q $datos),
        '--migrationsDir', (& $q $migraciones), '--hooksDir', (& $q (Join-Path $tmp 'pb_hooks')),
        '--publicDir', (& $q (Join-Path $tmp 'pb_public')))
    $proceso = Start-Process -FilePath $pb -ArgumentList $argumentos -PassThru -NoNewWindow `
        -RedirectStandardOutput (Join-Path $tmp 'pb.out.log') -RedirectStandardError (Join-Path $tmp 'pb.err.log')

    $listo = $false
    for ($i = 0; $i -lt 60 -and -not $listo; $i++) {
        Start-Sleep -Milliseconds 250
        try { $listo = (Invoke-WebRequest "$base/api/health" -SkipHttpErrorCheck).StatusCode -eq 200 } catch { }
    }
    if (-not $listo) { throw "PocketBase no respondio en $base" }
    Write-Host "PocketBase en $base (datos en $tmp)"

    $suAuth = Invoke-Pb POST '/api/collections/_superusers/auth-with-password' @{ identity = $su; password = $suClave }
    $A = New-Usuario 'a@verificar.local'
    $B = New-Usuario 'b@verificar.local'

    # a) colecciones creadas por la migracion, con su indice unico
    foreach ($c in ($coleccionDe.Values | Select-Object -Unique)) {
        $r = Invoke-Pb GET "/api/collections/$c" -Token $suAuth.Json.token
        $unico = $r.Status -eq 200 -and (($r.Json.indexes -join ' ') -match 'UNIQUE INDEX \S+ ON \S+ \(owner, uuid\)')
        Test-Check "a) existe $c con UNIQUE(owner, uuid)" $unico "status $($r.Status)"
    }

    # b) A sube cada fixture
    $deA = @{}
    foreach ($n in $coleccionDe.Keys) {
        $r = Invoke-Pb POST "/api/collections/$($coleccionDe[$n])/records" (Get-Fixture $n $A.Id) -Token $A.Token
        Test-Check "b) A POST $n -> 200" ($r.Status -eq 200) "status $($r.Status)"
        $deA[$n] = $r.Json
        $esperado = ConvertTo-JsonOrdenado (Get-Fixture $n $A.Id).payload
        $guardado = ConvertTo-JsonOrdenado ($r.Json.payload | ConvertTo-Json -Depth 30 | ConvertFrom-Json -AsHashtable -DateKind String)
        Test-Check "b) PB devuelve el payload de $n sin cambios" ($esperado -eq $guardado) $guardado
    }
    Test-Check 'b) se conserva la clave desconocida x_futuro' ($deA.partido_claves_extra.payload.x_futuro.a -eq 1)
    $lapida = Get-Fixture 'partido_lapida' $A.Id
    $lapida.Remove('owner')
    $r = Invoke-Pb PATCH "/api/collections/partidos_sync/records/$($deA.partido.id)" $lapida -Token $A.Token
    Test-Check 'b) A PATCH partido -> lapida 200' ($r.Status -eq 200 -and $r.Json.deleted -eq $true -and @($r.Json.payload.PSObject.Properties).Count -eq 0) "status $($r.Status)"

    # c) mismo uuid y owner -> 400
    foreach ($n in $coleccionDe.Keys) {
        $r = Invoke-Pb POST "/api/collections/$($coleccionDe[$n])/records" (Get-Fixture $n $A.Id) -Token $A.Token
        Test-Check "c) A POST $n repetido -> 400" ($r.Status -eq 400) "status $($r.Status)"
    }

    # d) B puede usar los mismos uuid (unicidad por owner)
    foreach ($n in $coleccionDe.Keys) {
        $r = Invoke-Pb POST "/api/collections/$($coleccionDe[$n])/records" (Get-Fixture $n $B.Id) -Token $B.Token
        Test-Check "d) B POST $n mismo uuid -> 200" ($r.Status -eq 200) "status $($r.Status)"
    }

    # e) B no ve lo de A
    foreach ($c in ($coleccionDe.Values | Select-Object -Unique)) {
        $f = ConvertTo-FiltroUrl "owner = `"$($A.Id)`""
        $r = Invoke-Pb GET "/api/collections/$c/records?filter=$f" -Token $B.Token
        $todos = Invoke-Pb GET "/api/collections/$c/records?perPage=500" -Token $B.Token
        $soloB = @($todos.Json.items | Where-Object { $_.owner -ne $B.Id }).Count -eq 0
        Test-Check "e) B no ve registros de A en $c" ($r.Status -eq 200 -and $r.Json.items.Count -eq 0 -and $soloB)
        $v = Invoke-Pb GET "/api/collections/$c/records/$(($deA.Values | Where-Object { $_.collectionName -eq $c } | Select-Object -First 1).id)" -Token $B.Token
        Test-Check "e) B GET por id de A en $c -> 404" ($v.Status -eq 404) "status $($v.Status)"
    }

    # f) B no puede modificar un registro de A
    $r = Invoke-Pb PATCH "/api/collections/canchas_sync/records/$($deA.cancha.id)" @{ deleted = $true } -Token $B.Token
    $sigue = Invoke-Pb GET "/api/collections/canchas_sync/records/$($deA.cancha.id)" -Token $A.Token
    Test-Check 'f) B PATCH sobre registro de A -> rechazado' ($r.Status -ge 400 -and $sigue.Json.deleted -eq $false) "status $($r.Status)"

    # g) A no puede cambiar el owner (pero puede reenviar el propio)
    $r = Invoke-Pb PATCH "/api/collections/canchas_sync/records/$($deA.cancha.id)" @{ owner = $B.Id } -Token $A.Token
    $sigue = Invoke-Pb GET "/api/collections/canchas_sync/records/$($deA.cancha.id)" -Token $A.Token
    Test-Check 'g) A PATCH owner=B -> rechazado' ($r.Status -ge 400 -and $sigue.Json.owner -eq $A.Id) "status $($r.Status)"
    $r = Invoke-Pb PATCH "/api/collections/canchas_sync/records/$($deA.cancha.id)" @{ owner = $A.Id } -Token $A.Token
    Test-Check 'g) A PATCH owner=A -> 200' ($r.Status -eq 200) "status $($r.Status)"

    # h) cursor (updated, id) con perPage=2: orden estricto y sin saltos,
    #    aunque un registro ya leido se modifique a mitad de la bajada
    $extra = Get-Fixture 'partido_min' $A.Id
    1..3 | ForEach-Object {
        $extra.uuid = [guid]::NewGuid().ToString()
        $null = Invoke-Pb POST '/api/collections/partidos_sync/records' $extra -Token $A.Token
    }
    $vistos = [Collections.Generic.List[object]]::new()
    $cx = ''; $cy = ''; $paginas = 0; $tocado = $null
    while ($true) {
        $q2 = 'sort=updated,id&perPage=2&skipTotal=1'
        if ($cx) { $q2 += '&filter=' + (ConvertTo-FiltroUrl "(updated > `"$cx`" || (updated = `"$cx`" && id > `"$cy`"))") }
        $r = Invoke-Pb GET "/api/collections/partidos_sync/records?$q2" -Token $A.Token
        if ($r.Status -ne 200) { Test-Check 'h) pagina del cursor' $false "status $($r.Status)"; break }
        $items = @($r.Json.items)
        if ($items.Count -eq 0) { break }
        $items | ForEach-Object { $vistos.Add($_) }
        $cx = $items[-1].updated; $cy = $items[-1].id; $paginas++
        if ($paginas -eq 1) {
            $tocado = $items[0].id
            $null = Invoke-Pb PATCH "/api/collections/partidos_sync/records/$tocado" @{ updated_at_client = '2026-11-25T00:00:00.000Z' } -Token $A.Token
        }
        if ($paginas -gt 20) { break }
    }
    $ordenado = $true
    for ($i = 1; $i -lt $vistos.Count; $i++) {
        $prev = "$($vistos[$i - 1].updated)|$($vistos[$i - 1].id)"; $act = "$($vistos[$i].updated)|$($vistos[$i].id)"
        if ([string]::CompareOrdinal($prev, $act) -ge 0) { $ordenado = $false }
    }
    $todos = Invoke-Pb GET '/api/collections/partidos_sync/records?perPage=500' -Token $A.Token
    $idsTodos = @($todos.Json.items.id | Sort-Object)
    $idsVistos = @($vistos.id | Sort-Object -Unique)
    Test-Check "h) cursor en orden (updated, id) en $paginas paginas" ($ordenado -and $paginas -ge 3)
    Test-Check 'h) cursor sin saltos' (($idsTodos -join ',') -eq ($idsVistos -join ',')) "vistos $($idsVistos.Count) de $($idsTodos.Count)"
    Test-Check 'h) registro modificado a mitad reaparece al final' ($vistos[-1].id -eq $tocado)

    # i) updated_at_client mal formado -> 400 (y schema_version < 2)
    foreach ($malo in @('2026-11-25 10:00:00', '2026-11-25T10:00:00Z', '2026-11-25T10:00:00.000', '2026-11-25T10:00:00.000-03:00')) {
        $m = Get-Fixture 'partido_min' $A.Id
        $m.uuid = [guid]::NewGuid().ToString(); $m.updated_at_client = $malo
        $r = Invoke-Pb POST '/api/collections/partidos_sync/records' $m -Token $A.Token
        Test-Check "i) updated_at_client '$malo' -> 400" ($r.Status -eq 400) "status $($r.Status)"
    }
    $m = Get-Fixture 'partido_min' $A.Id
    $m.uuid = [guid]::NewGuid().ToString(); $m.schema_version = 1
    $r = Invoke-Pb POST '/api/collections/partidos_sync/records' $m -Token $A.Token
    Test-Check 'i) schema_version 1 -> 400' ($r.Status -eq 400) "status $($r.Status)"

    # j) sesion (contrato, seccion 6): solo auth-refresh da 401 con un token invalido;
    #    los registros responden como anonimo (list 200 vacio), por eso la sync empieza con auth-refresh
    $r = Invoke-Pb POST '/api/collections/users/auth-refresh' -Token 'token-basura'
    Test-Check 'j) auth-refresh con token basura -> 401' ($r.Status -eq 401) "status $($r.Status)"
    $r = Invoke-Pb POST '/api/collections/users/auth-refresh' -Token $A.Token
    $nuevo = if ($r.Status -eq 200) { $r.Json.token } else { '' }
    Test-Check 'j) auth-refresh con token valido -> 200 y token' ($nuevo -and $r.Json.record.id -eq $A.Id) "status $($r.Status)"
    $l = Invoke-Pb GET '/api/collections/partidos_sync/records?perPage=1' -Token $nuevo
    Test-Check 'j) el token renovado sirve' ($l.Status -eq 200 -and @($l.Json.items).Count -eq 1) "status $($l.Status)"
    $l = Invoke-Pb GET '/api/collections/partidos_sync/records?perPage=1' -Token 'token-basura'
    Test-Check 'j) list con token basura -> 200 vacio (no 401)' ($l.Status -eq 200 -and @($l.Json.items).Count -eq 0) "status $($l.Status)"
}
catch {
    Write-Host "FAIL error inesperado: $_" -ForegroundColor Red
    $script:fallos++
}
finally {
    if ($proceso -and -not $proceso.HasExited) { Stop-Process -Id $proceso.Id -Force; $proceso.WaitForExit(5000) | Out-Null }
    for ($i = 0; $i -lt 10 -and (Test-Path $tmp); $i++) {
        try { Remove-Item -Recurse -Force $tmp -ErrorAction Stop } catch { Start-Sleep -Milliseconds 300 }
    }
}

if ($script:fallos -gt 0) { Write-Host "$($script:fallos) check(s) fallaron" -ForegroundColor Red; exit 1 }
Write-Host 'Todos los checks pasaron' -ForegroundColor Green
exit 0
