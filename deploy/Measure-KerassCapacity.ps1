#Requires -Version 5.1
<#
.SYNOPSIS
    Mide cuánto ocupan y cuánto tardan 50 equipos durante siete días, y qué pasa cuando se llena el disco.
.DESCRIPTION
    Usa solo bases desechables con informes ficticios, y retira lo que ha creado. No conoce la base real ni LEVIAIR.
    50 equipos, un informe cada 5 minutos y 7 días son 100.800 informes con contenido. Van de hace 8 días a hace 1, así
    que un día entero, 14.400, ya puede vaciarse. Se añaden otros 14.400 ya vaciados y de más de 30 días, que pueden
    borrarse: es el trabajo de una limpieza diaria.
    No empieza si el disco del sistema no puede conservar el mínimo indicado, y se detiene si baja de él.
.PARAMETER MinimumFreeGB
    Espacio libre que hay que respetar. No admite menos de 90.
.PARAMETER NeededGB
    Lo que puede llegar a ocupar la medición. Se suma al mínimo antes de empezar.
#>
[CmdletBinding()]
param([ValidateRange(90, 1000000)][double]$MinimumFreeGB = 90, [ValidateRange(2, 1000)][double]$NeededGB = 2)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$project = 'kerass-capacidad-prueba'
$file = Join-Path $PSScriptRoot 'capacity-test\compose.yaml'
$compose = @('compose', '--progress', 'quiet', '-f', $file)
$drive = "$env:SystemDrive\"
$examples = Join-Path (Split-Path -Parent $PSScriptRoot) 'contracts\examples'
$backups = Join-Path ([IO.Path]::GetTempPath()) "$project-$([guid]::NewGuid().ToString('N'))"

function Get-FreeGB { (New-Object IO.DriveInfo $drive).AvailableFreeSpace / 1GB }
$freeBefore = Get-FreeGB
if ($freeBefore -lt $MinimumFreeGB + $NeededGB) {
    Write-Host ('No se empieza: hay {0:N1} GB libres y hacen falta {1:N1} para no bajar de {2:N0}.' -f $freeBefore, ($MinimumFreeGB + $NeededGB), $MinimumFreeGB) -ForegroundColor Red
    exit 1
}
Import-Module (Join-Path $PSScriptRoot 'Kerass.Backup.psm1') -Force

function Confirm-Free { if ((Get-FreeGB) -lt $MinimumFreeGB) { throw 'El espacio libre ha bajado del mínimo: la medición se detiene.' } }
function Invoke-Compose {
    param([string[]]$Order, [string]$InputText = '', [int]$Seconds = 600)
    Confirm-Free
    $run = Invoke-Docker ($compose + $Order) -InputText $InputText -Seconds $Seconds
    if ($run.Exit -ne 0) { throw "Ha fallado 'docker compose $($Order[0])': $($run.Errors)" }
    $run.Output
}
function Invoke-Sql { param([string]$Sql, [string]$Service = 'db') Invoke-Compose @('exec', '-T', $Service, 'psql', '-X', '-q', '-A', '-t', '-v', 'ON_ERROR_STOP=1', '-U', 'postgres', '-d', 'kerass', '-f', '-') -InputText $Sql }
function Measure-Step { param([scriptblock]$Step) $watch = [Diagnostics.Stopwatch]::StartNew(); $script:Out = & $Step; $watch.Elapsed.TotalSeconds }
function Show { param([string]$Name, [string]$Value) Write-Host ('  {0,-58} {1}' -f $Name, $Value) }
function Get-MB { param([string]$Bytes) '{0:N1} MB' -f ([long]$Bytes / 1MB) }
function Show-Size {
    param([string]$When)
    $parts = (Invoke-Sql "SELECT pg_database_size('kerass'), pg_table_size('reports'), pg_indexes_size('reports'), (SELECT sum(size) FROM pg_ls_waldir())") -split '\|'
    Show "Base $When" (Get-MB $parts[0]); Show '  informes, sin índices' (Get-MB $parts[1]); Show '  índices de informes' (Get-MB $parts[2]); Show '  registro de transacciones (WAL), aparte' (Get-MB $parts[3])
}
function Show-Memory {
    param([string]$When)
    # "anon" es la memoria propia; el resto es sobre todo caché de disco, que el sistema recupera si hace falta.
    $parts = (Invoke-Compose @('exec', '-T', 'db', 'sh', '-c', 'cat /sys/fs/cgroup/memory.current /sys/fs/cgroup/memory.peak; grep -E "^(anon|shmem) " /sys/fs/cgroup/memory.stat | cut -d " " -f 2; grep "^oom_kill " /sys/fs/cgroup/memory.events | cut -d " " -f 2')) -split '\s+'
    Show "Memoria de PostgreSQL $When, de 256 MB" ('{0}; propia y compartida: {1}; máximo: {2}; muertes por falta de memoria: {3}' -f (Get-MB $parts[0]), (Get-MB ([long]$parts[2] + [long]$parts[3])), (Get-MB $parts[1]), $parts[4])
}
# Un resumen de las respuestas: cuántas de cada código y sus tiempos.
function Format-Answer {
    param([string]$Text)
    $rows = @($Text -split "`n" | Where-Object { $_ } | ForEach-Object { $code, $time = $_.Trim() -split ' '; [pscustomobject]@{ Code = $code; Time = [double]::Parse($time, [Globalization.CultureInfo]::InvariantCulture) } })
    $times = @($rows | ForEach-Object Time | Sort-Object)
    '{0}; mediana {1:N0} ms, máximo {2:N0} ms' -f ((@($rows | Group-Object Code | ForEach-Object { "$($_.Count) con $($_.Name)" })) -join ', '), (1000 * $times[[int][Math]::Floor($times.Count / 2)]), (1000 * $times[-1])
}
# Estado de la base pequeña. Devuelve si sigue en marcha.
function Show-Small {
    param([string]$Name)
    $state = (Invoke-Docker @('inspect', '-f', '{{.State.Status}}', "$project-small-db-1")).Output
    $logs = Invoke-Docker @('logs', "$project-small-db-1"); $logs = $logs.Output + $logs.Errors
    Show $Name ('{0}; errores por falta de espacio: {1}; paradas de emergencia (PANIC): {2}' -f $state, [regex]::Matches($logs, 'No space left').Count, [regex]::Matches($logs, 'PANIC').Count)
    $state
}
function Get-Admin { param([string[]]$Order) Invoke-Compose (@('run', '--rm', '--no-deps', '-T', 'admin') + $Order) }

# Equipos ficticios. La credencial se deduce de su identificador: no protege nada y desaparece con la base.
$agents = @'
INSERT INTO organizations (name) VALUES ('Medición ficticia');
INSERT INTO devices (organization_id, alias, installation_id) SELECT o.id, 'Equipo ficticio ' || n, gen_random_uuid() FROM organizations o, generate_series(1, @@) n;
CREATE TEMP TABLE keys AS SELECT *, 'kerass_agent_' || rtrim(translate(encode(sha256(id::text::bytea), 'base64'), '+/', '-_'), '=') AS key FROM devices;
INSERT INTO agent_credentials (organization_id, device_id, secret_hash) SELECT organization_id, id, sha256(key::bytea) FROM keys;
SELECT key || ' ' || installation_id FROM keys;
'@
# Un día de informes para todos los equipos: 8 de cada 10 sin problemas, y valores distintos en cada uno.
$day = @'
INSERT INTO reports (organization_id, device_id, report_id, content_hash, schema_version, collected_at, received_at, overall_status, body)
SELECT organization_id, id, report, sha256(report::text::bytea), '1.0', at, at, body->>'overall_status', CASE WHEN @@FULL@@ THEN jsonb_set(jsonb_set(jsonb_set(jsonb_set(body,
    '{report_id}', to_jsonb(report)), '{collected_at}', to_jsonb(at)), '{agent,installation_id}', to_jsonb(installation_id)), '{checks,1,values,average_percent}', to_jsonb(round((random() * 100)::numeric, 1))) END
FROM (SELECT d.*, gen_random_uuid() AS report, now() - make_interval(days => @@DAY@@, mins => 5 * n) AS at,
        CASE WHEN n % 10 < 8 THEN $ok$@@OK@@$ok$::jsonb WHEN n % 10 = 8 THEN $pr$@@PROBLEMS@@$pr$::jsonb ELSE $er$@@ERRORS@@$er$::jsonb END AS body
    FROM generate_series(0, 287) n, devices d) AS source;
'@
foreach ($pair in @('OK', 'report-ok'), @('PROBLEMS', 'report-problems'), @('ERRORS', 'report-collection-errors')) { $day = $day.Replace("@@$($pair[0])@@", [IO.File]::ReadAllText((Join-Path $examples "$($pair[1]).json"))) }

$busy = Invoke-Docker @('ps', '-aq', '--filter', "label=com.docker.compose.project=$project")
$left = Invoke-Docker @('volume', 'ls', '-q', '--filter', "label=com.docker.compose.project=$project")
if ($busy.Exit -ne 0) { throw 'Docker no responde.' }
if ($busy.Output -or $left.Output) { throw "Ya hay recursos de $project. Revísalos antes de repetir la medición." }

$code = 1
try {
    Write-Host 'Preparación'
    $config = Invoke-Compose @('--profile', 'admin', 'config', '--format', 'json') | ConvertFrom-Json
    $services = @($config.services.PSObject.Properties | ForEach-Object { $_.Value })
    $volumes = @($config.volumes.PSObject.Properties | ForEach-Object { $_.Value })
    if ($config.name -cne $project -or -not $config.networks.data.internal -or @($config.networks.PSObject.Properties).Count -ne 1 -or
        @($volumes | Where-Object { -not $_.name.StartsWith("${project}_") -or $_.PSObject.Properties['external'] }).Count -or
        @($services | Where-Object { $_.PSObject.Properties['ports'] -and $_.ports }).Count) { throw 'La configuración no está aislada: no se arranca nada.' }
    [void](Invoke-Compose @('--profile', 'admin', 'build', '--quiet', 'api', 'admin'))
    [void](Invoke-Compose @('up', '-d', '--no-build', 'db', 'migrate', 'small-db', 'small-migrate', 'certificate'))
    foreach ($name in 'migrate', 'small-migrate', 'certificate') { if ((Invoke-Docker @('wait', "$project-$name-1")).Output -cne '0') { throw "Ha fallado $name." } }
    [void](Invoke-Compose @('up', '-d', '--no-build', '--no-recreate', 'api', 'client', 'small-api', 'small-client'))
    Show 'Espacio libre al empezar' ('{0:N1} GB' -f $freeBefore)

    Write-Host 'Siete días de 50 equipos'
    $keys = Invoke-Sql $agents.Replace('@@', '50')
    Show-Size 'vacía'
    $seconds = Measure-Step {
        foreach ($number in 7..1) { [void](Invoke-Sql $day.Replace('@@DAY@@', "$number").Replace('@@FULL@@', 'true')) }
        [void](Invoke-Sql $day.Replace('@@DAY@@', '31').Replace('@@FULL@@', 'false'))
        [void](Invoke-Sql "INSERT INTO device_status SELECT DISTINCT ON (device_id) organization_id, device_id, report_id, received_at, overall_status FROM reports ORDER BY device_id, received_at DESC; ANALYZE; CHECKPOINT")
    }
    $counts = (Invoke-Sql "SELECT count(*), count(body), count(DISTINCT device_id), round(avg(pg_column_size(body))), round(avg(octet_length(body::text))) FROM reports") -split '\|'
    Show 'Informes, con contenido, equipos' ($counts[0..2] -join ', ')
    Show 'Contenido medio guardado y como texto' "$($counts[3]) y $($counts[4]) bytes"
    Show 'Inserción directa en la base, no por la API' ('{0:N1} s' -f $seconds)
    Show-Size 'con los datos'
    Show-Memory 'con los datos'

    Write-Host 'Uso con esos datos, antes de limpiar'
    [void](Invoke-Compose @('exec', '-T', 'client', 'sh', '-c', 'for i in $(seq 60); do curl -s --cacert /certificates/kerass.pem -f -o /dev/null https://localhost:8443/health/ready && exit 0; sleep 0.5; done; exit 1'))
    $organization = Invoke-Sql 'SELECT id FROM organizations'
    $device = Invoke-Sql 'SELECT id FROM devices LIMIT 1'
    Show 'Recibir 50 informes por la API, uno tras otro' (Format-Answer (Invoke-Compose @('exec', '-T', 'client', 'sh', '/send.sh', 'new') -InputText ($keys.Replace("`r", '') + "`n")))
    $orders = @('device', 'status', '--organization', $organization), @('report', 'list', '--organization', $organization, '--device', $device), @('data', 'status')
    foreach ($order in $orders) { Show "Herramienta: $($order[0..1] -join ' '), con su arranque" ('{0:N1} s' -f (Measure-Step { Get-Admin $order })) }

    Write-Host 'Copia comprobada y limpieza'
    $options = @{ ComposeFile = $file; BackupDirectory = $backups; MinimumFreeGB = $MinimumFreeGB }
    $arguments = @($options.GetEnumerator() | ForEach-Object { "-$($_.Key)"; "$($_.Value)" })
    $seconds = Measure-Step { & powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'Invoke-KerassMaintenance.ps1') @arguments; if ($LASTEXITCODE -ne 0) { throw 'Ha fallado la copia.' } }
    Show 'Copiar, restaurar en otra base y comparar' ('{0:N1} s' -f $seconds)
    Show 'Tamaño de la copia' (Get-MB (Get-ChildItem $backups -Filter '*.dump').Length)
    $seconds = Measure-Step { Get-Admin @('data', 'clean') }
    Show 'Limpieza de un día' ('{0:N1} s' -f $seconds)
    Write-Host "    $($script:Out -replace '[0-9a-f-]{36}', '(organización)' -replace "`n", "`n    ")"
    Show 'Repetirla sin nada que borrar' ('{0:N1} s' -f (Measure-Step { Get-Admin @('data', 'clean') }))
    Show-Size 'después de limpiar'
    [void](Invoke-Sql 'VACUUM ANALYZE reports')
    Show-Size 'después de limpiar y de VACUUM'
    # Lo liberado se reutiliza: un día más no debería hacer crecer la tabla en la misma medida.
    [void](Invoke-Sql ($day.Replace('@@DAY@@', '0').Replace('@@FULL@@', 'true') + 'CHECKPOINT;'))
    Show-Size 'tras otro día de informes'
    Show 'Recibir otros 50 informes por la API' (Format-Answer (Invoke-Compose @('exec', '-T', 'client', 'sh', '/send.sh', 'new') -InputText ($keys.Replace("`r", '') + "`n")))
    foreach ($order in $orders) { Show "Herramienta: $($order[0..1] -join ' '), con su arranque" ('{0:N1} s' -f (Measure-Step { Get-Admin $order })) }
    Show-Memory 'al terminar'

    Write-Host 'Disco lleno, con otra base pequeña en memoria'
    $keys = (Invoke-Sql $agents.Replace('@@', '5') 'small-db').Replace("`r", '') + "`n"
    # Pocos por equipo: la API admite 60 por minuto de cada uno.
    $send = { param($Times) Invoke-Compose @('exec', '-T', 'small-client', 'sh', '/send.sh', 'new') -InputText ($keys * $Times) }
    Show 'Con sitio' (Format-Answer (& $send 2))
    $fill = 'dd if=/dev/zero of=/var/lib/postgresql/relleno bs=64k 2>/dev/null; dd if=/dev/zero of=/var/lib/postgresql/relleno2 bs=4k 2>/dev/null; true'
    [void](Invoke-Compose @('exec', '-T', 'small-db', 'sh', '-c', $fill))
    Show 'Con el disco lleno' (Format-Answer (& $send 8))
    $state = Show-Small 'PostgreSQL durante el fallo'
    if ($state -cne 'running') { throw 'PostgreSQL se ha detenido con el disco lleno: no se puede medir la recuperación.' }
    $seconds = Measure-Step {
        [void](Invoke-Compose @('exec', '-T', 'small-db', 'rm', '-f', '/var/lib/postgresql/relleno', '/var/lib/postgresql/relleno2'))
        [void](Invoke-Compose @('exec', '-T', 'small-client', 'sh', '-c', 'for i in $(seq 120); do curl -s --cacert /certificates/kerass.pem -f -o /dev/null https://localhost:8443/health/ready && exit 0; sleep 0.5; done; exit 1'))
    }
    Show 'Vuelve a responder tras liberar espacio' ('{0:N1} s' -f $seconds)
    Show 'Reenvío de todos, con los mismos bytes' (Format-Answer (Invoke-Compose @('exec', '-T', 'small-client', 'sh', '/send.sh', 'again')))
    $sent = Invoke-Compose @('exec', '-T', 'small-client', 'sh', '-c', 'ls /tmp/reports/*.json | wc -l')
    $saved = Invoke-Sql 'SELECT count(*) FROM reports' 'small-db'
    Show 'Informes enviados y guardados' "$sent y $saved"
    if ($sent -cne $saved) { throw 'No coinciden los informes enviados y los guardados.' }

    # Lo peor: que tampoco quepa el registro de transacciones. Solo se observa: esta base vive en memoria y no puede recuperarse.
    [void](Invoke-Compose @('exec', '-T', 'small-db', 'sh', '-c', $fill))
    [void](Invoke-Docker ($compose + @('exec', '-T', 'small-db', 'sh', '-c', 'for i in 1 2 3 4 5 6 7 8; do psql -X -q -U postgres -d kerass -c "CREATE TEMP TABLE t AS SELECT 1; SELECT pg_logical_emit_message(true, ''prueba'', repeat(''x'', 9000000))"; done')))
    Start-Sleep -Seconds 3
    [void](Show-Small 'Sin sitio para el registro de transacciones')
    $code = 0
}
catch { Write-Host "La medición se ha cortado: $($_.Exception.Message)" -ForegroundColor Red }
finally {
    Show 'Espacio libre al terminar, antes de retirar' ('{0:N1} GB' -f (Get-FreeGB))
    # Solo este proyecto y sus dos volúmenes, que ha creado esta misma ejecución.
    $down = Invoke-Docker ($compose + @('--profile', 'admin', 'down', '--volumes', '--remove-orphans'))
    if ($down.Exit -ne 0) { Write-Host "No se ha podido retirar todo. Revisa los recursos de $project." -ForegroundColor Red; $code = 1 }
    if (Test-Path -LiteralPath $backups) { Remove-Item -LiteralPath $backups -Recurse -Force }
    Show 'Espacio libre después' ('{0:N1} GB' -f (Get-FreeGB))
}
exit $code
