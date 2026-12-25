#Requires -Version 5.1
<#
.SYNOPSIS
    Prueba las copias, su restauración y la limpieza con una base vacía y ficticia, que se retira al terminar.
.DESCRIPTION
    No usa la base real, sus copias ni deploy\.env, y no conoce LEVIAIR. No descarga nada, no publica puertos y solo
    retira lo que ha creado. Todas las copias van a una carpeta temporal.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$deploy = Split-Path -Parent $PSScriptRoot
$project = 'kerass-copia-prueba'
$file = Join-Path $PSScriptRoot 'compose.yaml'
$compose = @('compose', '--progress', 'quiet', '-f', $file)
$work = Join-Path ([IO.Path]::GetTempPath()) "$project-$([guid]::NewGuid().ToString('N'))"
$auto = Join-Path $work 'automaticas'
$log = Join-Path $auto 'mantenimiento.log'
$script:Passed = 0; $script:Failed = 0; $script:Said = ''
# La misma versión de PowerShell que ejecuta esta prueba.
$engine = (Get-Process -Id $PID).Path
$started = $false

function Confirm-Case {
    param([string]$Name, [bool]$Good)
    if ($Good) { $script:Passed++; Write-Host "  bien  $Name" -ForegroundColor Green }
    else { $script:Failed++; Write-Host "  MAL   $Name" -ForegroundColor Red }
}
function Invoke-Docker {
    param([string[]]$Order)
    # PowerShell 7 protege las comillas por su cuenta: así las dos versiones pasan lo mismo.
    $PSNativeCommandArgumentPassing = 'Legacy'
    $safe = @($Order | ForEach-Object { $_.Replace('"', '\"') })
    $output = & docker @safe
    if ($LASTEXITCODE -ne 0) { throw "Ha fallado 'docker $($Order[0])'." }
    @($output | Where-Object { $_ })
}
# Todo lo que no es de esta prueba, para comprobar que sigue igual al terminar.
function Get-Foreign {
    $ids = @(Invoke-Docker @('container', 'ls', '-aq', '--no-trunc'))
    $lines = @(if ($ids) { Invoke-Docker (@('inspect', '-f', '{{index .Config.Labels "com.docker.compose.project"}}|{{.Id}}|{{.State.Status}}|{{if .RestartCount}}se reinicia solo{{else}}{{.State.StartedAt}}{{end}}') + $ids) })
    $lines += Invoke-Docker @('network', 'ls', '--no-trunc', '--format', '{{.Label "com.docker.compose.project"}}|red|{{.ID}}')
    $lines += Invoke-Docker @('volume', 'ls', '--format', '{{.Label "com.docker.compose.project"}}|volumen|{{.Name}}')
    @($lines | Where-Object { -not $_.StartsWith("$project|") } | Sort-Object) -join "`n"
}
function Invoke-Sql { param([string]$Sql) (Invoke-Docker ($compose + @('exec', '-T', 'db', 'psql', '-X', '-q', '-A', '-t', '-v', 'ON_ERROR_STOP=1', '-U', 'postgres', '-d', 'kerass', '-c', $Sql))) -join "`n" }
# En otro proceso, como lo haría una tarea programada. Devuelve el código de salida.
function Invoke-Script {
    param([string]$Name, [string[]]$Options)
    $script:Said = (& $engine -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $deploy $Name) @Options) -join "`n"
    $LASTEXITCODE
}
function Invoke-Maintenance { param([string[]]$Options = @(), [string]$Directory = $auto, [string]$FreeGB = '0.5') Invoke-Script 'Invoke-KerassMaintenance.ps1' (@('-ComposeFile', $file, '-BackupDirectory', $Directory, '-MinimumFreeGB', $FreeGB) + $Options) }
function Test-Copy { param([string]$Path) Invoke-Script 'Test-KerassBackup.ps1' @('-BackupDirectory', $auto, '-MinimumFreeGB', '0.5', '-Path', $Path) }
function Get-LastLog { if (Test-Path $log) { [IO.File]::ReadAllLines($log)[-1] } else { '' } }
function Get-Copies { @(Get-ChildItem -LiteralPath $auto -File -Filter 'kerass-auto-*.dump' | Sort-Object Name) }
$tables = 'organizations', 'devices', 'reports', 'device_status', 'incidents', 'tickets', 'audit_log', 'agent_credentials'
function Get-Data { Invoke-Sql (@($tables | ForEach-Object { "SELECT '$_', md5(coalesce(string_agg(t::text, '' ORDER BY t::text), '')) FROM $_ t" }) -join ' UNION ALL ') }
# Copia con otro nombre o contenido, y su resumen ajustado para que la huella vuelva a coincidir.
function New-Variant {
    param([string]$Name, [byte[]]$Bytes, [scriptblock]$Change = { }, [switch]$KeepHash)
    $path = Join-Path $variants "$Name.dump"
    [IO.File]::WriteAllBytes($path, $Bytes)
    $manifest = [IO.File]::ReadAllText([IO.Path]::ChangeExtension($good, '.json')) | ConvertFrom-Json
    $manifest.name = $Name
    if (-not $KeepHash) { $manifest.bytes = $Bytes.Length; $manifest.sha256 = (Get-FileHash -LiteralPath $path).Hash.ToLowerInvariant() }
    & $Change $manifest
    [IO.File]::WriteAllText([IO.Path]::ChangeExtension($path, '.json'), ($manifest | ConvertTo-Json))
    $path
}

$foreign = Get-Foreign
if (Invoke-Docker @('container', 'ls', '-aq', '--filter', "label=com.docker.compose.project=$project")) { throw "Ya hay contenedores de $project. Revísalos antes de repetir la prueba." }
[void](New-Item -ItemType Directory -Path $work)
try {
    Write-Host 'Aislamiento'
    $config = (Invoke-Docker ($compose + @('--profile', 'admin', 'config', '--format', 'json'))) -join "`n" | ConvertFrom-Json
    $services = @($config.services.PSObject.Properties | ForEach-Object { $_.Value })
    Confirm-Case 'proyecto propio, sin volúmenes ni puertos' ($config.name -ceq $project -and -not $config.PSObject.Properties['volumes'] -and @($services | Where-Object { $_.PSObject.Properties['ports'] }).Count -eq 0)
    Confirm-Case 'una red propia y sin salida' (@($config.networks.PSObject.Properties).Count -eq 1 -and $config.networks.data.internal -and $config.networks.data.name -ceq "${project}_data")
    Confirm-Case 'no sustituye la imagen de administración de KERASS' ($config.services.admin.image -ceq 'kerass-admin:mantenimiento-prueba')
    if ($script:Failed) { throw 'La configuración no está aislada: no se arranca nada.' }

    $started = $true
    [void](Invoke-Docker ($compose + @('--profile', 'admin', 'build', '--quiet', 'admin')))
    [void](Invoke-Docker ($compose + @('up', '-d', '--no-build', 'db', 'migrate')))
    if ((Invoke-Docker @('wait', "$project-migrate-1")) -cne '0') { throw 'No se han aplicado las migraciones de prueba.' }

    # Dos organizaciones con dos equipos. El primero de cada una tiene informes de 40, 10 y 1 días; el segundo, uno solo de 90.
    [void](Invoke-Sql @'
INSERT INTO organizations (name) VALUES ('Ficticia A'), ('Ficticia B');
INSERT INTO devices (organization_id, alias) SELECT o.id, 'Puesto ficticio ' || n FROM organizations o, generate_series(1, 2) n;
INSERT INTO reports (organization_id, device_id, report_id, content_hash, schema_version, collected_at, received_at, overall_status, body)
SELECT organization_id, id, gen_random_uuid(), sha256(gen_random_uuid()::text::bytea), '1.0', now() - make_interval(days => d), now() - make_interval(days => d), 'ok', '{"contenido": "ficticio, con tildes: ñ"}'
FROM devices, unnest(CASE WHEN alias LIKE '%1' THEN ARRAY[40, 10, 1] ELSE ARRAY[90] END) d;
INSERT INTO device_status (organization_id, device_id, last_report_id, last_effective_at, overall_status)
SELECT DISTINCT ON (device_id) organization_id, device_id, report_id, received_at, 'ok' FROM reports ORDER BY device_id, received_at DESC;
INSERT INTO audit_log (organization_id, occurred_at, actor, action, device_id) SELECT o.id, now() - a, 'prueba', 'organization.created', NULL FROM organizations o, unnest(ARRAY[interval '2 years', interval '1 day']) a;
'@)
    $before = Get-Data

    Write-Host 'Copia y restauración'
    Confirm-Case 'copia y restauración comprobada' ((Invoke-Maintenance) -eq 0 -and (Get-LastLog) -match ' copia correcta .* tablas=12 ')
    $good = (Get-Copies)[0].FullName
    Confirm-Case 'sin pedirlo, no limpia nada' ((Get-Data) -ceq $before)
    Confirm-Case 'solo el usuario, los administradores y el sistema pueden abrirla' (@((Get-Acl $good).GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]) | Where-Object { @([Security.Principal.WindowsIdentity]::GetCurrent().User.Value, 'S-1-5-32-544', 'S-1-5-18') -notcontains $_.IdentityReference.Value }).Count -eq 0)
    Confirm-Case 'el resumen no lleva contenido de la base' ([IO.File]::ReadAllText([IO.Path]::ChangeExtension($good, '.json')) -notmatch 'icticio|Ficticia')
    Confirm-Case 'comprobarla a mano da el mismo resultado' ((Test-Copy $good) -eq 0 -and (Get-LastLog) -match ' restauracion correcta tablas=12 filas=\d+ ')

    Write-Host 'Copias dañadas'
    $variants = Join-Path $work 'variantes'; [void](New-Item -ItemType Directory -Path $variants)
    $bytes = [IO.File]::ReadAllBytes($good)
    $half = [byte[]]$bytes[0..([int]($bytes.Length / 2))]
    $changed = [byte[]]$bytes.Clone(); $changed[$bytes.Length - 2000] = $changed[$bytes.Length - 2000] -bxor 255
    $path = New-Variant 'kerass-auto-20200101-000001' $half -KeepHash
    Confirm-Case 'cortada' ((Test-Copy $path) -eq 1 -and (Get-LastLog) -match 'motivo=copia_alterada')
    $path = New-Variant 'kerass-auto-20200101-000002' $changed -KeepHash
    Confirm-Case 'del mismo tamaño y con un byte cambiado' ((Test-Copy $path) -eq 1 -and (Get-LastLog) -match 'motivo=copia_alterada')
    $path = New-Variant 'kerass-auto-20200101-000003' $half
    Confirm-Case 'cortada y con la huella rehecha: no se puede restaurar' ((Test-Copy $path) -eq 1 -and (Get-LastLog) -match 'motivo=copia_danada')
    # Una copia válida cuyos datos o permisos no son los que dice su resumen.
    [void](Invoke-Sql "UPDATE devices SET alias = 'Otro' WHERE alias = 'Puesto ficticio 2'")
    [void](Invoke-Docker ($compose + @('exec', '-T', 'db', 'pg_dump', '-U', 'postgres', '-d', 'kerass', '-Fc', '-f', '/tmp/datos')))
    [void](Invoke-Sql "UPDATE devices SET alias = 'Puesto ficticio 2' WHERE alias = 'Otro'; GRANT DELETE ON reports TO kerass_api")
    [void](Invoke-Docker ($compose + @('exec', '-T', 'db', 'pg_dump', '-U', 'postgres', '-d', 'kerass', '-Fc', '-f', '/tmp/permisos')))
    [void](Invoke-Sql 'REVOKE DELETE ON reports FROM kerass_api')
    $number = 4
    foreach ($case in @('datos', 'datos_distintos'), @('permisos', 'estructura_distinta')) {
        $other = Join-Path $variants $case[0]
        # Por base64: la prueba no puede usar docker cp con una carpeta en memoria.
        [IO.File]::WriteAllBytes($other, [Convert]::FromBase64String(((Invoke-Docker ($compose + @('exec', '-T', 'db', 'base64', '-w', '0', "/tmp/$($case[0])"))) -join '')))
        $path = New-Variant "kerass-auto-20200101-00000$number" ([IO.File]::ReadAllBytes($other)); $number++
        Confirm-Case "se restaura, pero con otros $($case[0])" ((Test-Copy $path) -eq 1 -and (Get-LastLog) -match "motivo=$($case[1])")
    }

    Write-Host 'Fallos: si la copia no vale, no se limpia'
    $names = (Get-Copies).Name -join ','
    Confirm-Case 'sin espacio' ((Invoke-Maintenance @('-Clean') -FreeGB '1000000') -eq 1 -and (Get-LastLog) -match ' copia fallida motivo=sin_espacio')
    [void](Invoke-Sql 'CREATE ROLE ajeno; GRANT SELECT ON devices TO ajeno')
    Confirm-Case 'copia que no se puede restaurar' ((Invoke-Maintenance @('-Clean')) -eq 1 -and (Get-LastLog) -match ' copia fallida motivo=copia_danada')
    [void](Invoke-Sql 'REVOKE SELECT ON devices FROM ajeno; DROP ROLE ajeno')
    $lock = New-Object IO.FileStream((Join-Path $auto 'mantenimiento.lock'), [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    Confirm-Case 'otra operación en marcha' ((Invoke-Maintenance @('-Clean')) -eq 1 -and $script:Said -match 'otra operación')
    $lock.Dispose()
    $open = Join-Path $work 'abierta'; [void](New-Item -ItemType Directory -Path $open); & icacls.exe $open /grant '*S-1-1-0:(OI)(CI)R' | Out-Null
    Confirm-Case 'carpeta que otros pueden abrir' ((Invoke-Maintenance @('-Clean') $open) -eq 1 -and @(Get-ChildItem $open).Count -eq 0)
    $git = Join-Path $work 'repositorio'; [void](New-Item -ItemType Directory -Path (Join-Path $git '.git'))
    Confirm-Case 'carpeta dentro de un repositorio' ((Invoke-Maintenance @('-Clean') (Join-Path $git 'copias')) -eq 1 -and -not (Test-Path (Join-Path $git 'copias')))

    # Se corta el proceso en cuanto empieza a escribir.
    $start = @{ FilePath = $engine; PassThru = $true; WindowStyle = 'Hidden'; ArgumentList = "-NoProfile -ExecutionPolicy Bypass -File `"$deploy\Invoke-KerassMaintenance.ps1`" -Clean -ComposeFile `"$file`" -BackupDirectory `"$auto`" -MinimumFreeGB 0.5" }
    $process = Start-Process @start
    $limit = [DateTime]::UtcNow.AddSeconds(30)
    while (-not (Test-Path (Join-Path $auto '*.json.partial')) -and [DateTime]::UtcNow -lt $limit) { Start-Sleep -Milliseconds 20 }
    $process.Kill(); $process.WaitForExit()
    Confirm-Case 'interrumpida: queda sin publicar' (@(Get-ChildItem $auto -Filter '*.partial').Count -eq 2 -and ((Get-Copies).Name -join ',') -ceq $names)
    Confirm-Case 'tras todo eso, los datos y las copias siguen igual' ((Get-Data) -ceq $before -and ((Get-Copies).Name -join ',') -ceq $names)

    Write-Host 'Rotación, archivos ajenos y limpieza'
    1..8 | ForEach-Object { $path = New-Variant "kerass-auto-20210101-00000$_" $bytes; Move-Item $path, ([IO.Path]::ChangeExtension($path, '.json')) $auto }
    # Comprobada y a falta del último paso: se completa.
    Rename-Item (Join-Path $auto 'kerass-auto-20210101-000008.json') 'kerass-auto-20210101-000008.json.partial'
    # Ajenos: otro nombre, sin resumen, con el resumen de otra herramienta y una carpeta.
    $strangers = 'kerass-20200101.dump', 'kerass-20200101.dump.sha256', 'kerass-auto-20200101-000000.dump', 'kerass-auto-20200102-000000.dump', 'kerass-auto-20200102-000000.json', 'kerass-auto-vieja.dump.partial'
    foreach ($name in $strangers) { [IO.File]::WriteAllText((Join-Path $auto $name), '{"tool": "otra"}') }
    # Y otra completa y correcta, pero hecha por otra herramienta.
    $path = New-Variant 'kerass-auto-20200103-000000' $bytes { param($manifest) $manifest.tool = 'otra' }
    Move-Item $path, ([IO.Path]::ChangeExtension($path, '.json')) $auto
    $complete = 'kerass-auto-20200103-000000.dump', 'kerass-auto-20200103-000000.json'
    $ownOld = @(1..8 | ForEach-Object { "kerass-auto-20210101-00000$_.dump" })
    Confirm-Case 'copia y limpieza' ((Invoke-Maintenance @('-Clean')) -eq 0 -and (Get-LastLog) -match ' limpieza correcta vaciados=2 borrados=2 auditoria=2 ')
    $left = @(Get-Copies | Where-Object { ($strangers + $complete) -notcontains $_.Name })
    Confirm-Case 'quedan siete copias propias, con su resumen, y ningún resto' ($left.Count -eq 7 -and @($left | Where-Object { -not (Test-Path ([IO.Path]::ChangeExtension($_.FullName, '.json'))) }).Count -eq 0 -and @(Get-ChildItem $auto -Filter '*.partial').Count -eq 1)
    Confirm-Case 'se retiran las más antiguas y se completa la que estaba a medias' (@($ownOld[0..2] | Where-Object { Test-Path (Join-Path $auto $_) }).Count -eq 0 -and (Test-Path (Join-Path $auto 'kerass-auto-20210101-000008.json')))
    Confirm-Case 'los archivos ajenos siguen intactos' (@($strangers | Where-Object { -not (Test-Path (Join-Path $auto $_)) -or [IO.File]::ReadAllText((Join-Path $auto $_)) -cne '{"tool": "otra"}' }).Count -eq 0 -and @($complete | Where-Object { -not (Test-Path (Join-Path $auto $_)) }).Count -eq 0)
    Confirm-Case 'cada equipo conserva su último informe, con contenido' ((Invoke-Sql 'SELECT count(*) FROM device_status s JOIN reports r ON r.report_id = s.last_report_id WHERE r.body IS NOT NULL') -ceq '4')
    Confirm-Case 'quedan los que no han vencido' ((Invoke-Sql "SELECT count(*), count(body) FROM reports") -ceq '6|4')
    $newest = $left[-1].FullName
    Confirm-Case 'la copia anterior a la limpieza tiene lo borrado' (([IO.File]::ReadAllText([IO.Path]::ChangeExtension($newest, '.json'))) -match 'public\.reports\|8\|')

    Write-Host 'Solo cuando toca'
    $clean = Join-Path $auto 'ultima-limpieza.txt'
    $count = @(Get-Copies).Count; $last = Get-LastLog
    Confirm-Case 'recién hechas, no copia ni limpia, ni escribe en el registro' ((Invoke-Maintenance @('-IfDue', '-Clean')) -eq 0 -and $script:Said -match 'no toca' -and @(Get-Copies).Count -eq $count -and (Get-LastLog) -ceq $last)
    [IO.File]::Delete($clean)
    Confirm-Case 'si solo falta limpiar, limpia sin otra copia' ((Invoke-Maintenance @('-IfDue', '-Clean')) -eq 0 -and @(Get-Copies).Count -eq $count -and (Get-LastLog) -match ' limpieza correcta ' -and (Test-Path $clean))
    [IO.File]::WriteAllText($clean, '2021-01-01T00:00:00Z')
    Confirm-Case 'sin -Clean no limpia, aunque toque' ((Invoke-Maintenance @('-IfDue')) -eq 0 -and $script:Said -match 'no toca')
    [void](Invoke-Sql 'ALTER FUNCTION report_kept() RENAME TO report_kept_otra')
    Confirm-Case 'limpieza bloqueada: falla y sigue pendiente' ((Invoke-Maintenance @('-IfDue', '-Clean')) -eq 1 -and (Get-LastLog) -match ' limpieza fallida ' -and [IO.File]::ReadAllText($clean) -match '^2021' -and @(Get-Copies).Count -eq $count)
    [void](Invoke-Sql 'ALTER FUNCTION report_kept_otra() RENAME TO report_kept')
    Confirm-Case 'la ejecución siguiente la reintenta y termina' ((Invoke-Maintenance @('-IfDue', '-Clean')) -eq 0 -and (Get-LastLog) -match ' limpieza correcta ' -and [IO.File]::ReadAllText($clean) -notmatch '^2021')
    # Las copias de hoy dejan de valer: no sirven para saltarse la siguiente. Las demás propias son de 2021.
    foreach ($path in $good, $newest) { $spoiled = [IO.File]::ReadAllBytes($path); $spoiled[100] = $spoiled[100] -bxor 255; [IO.File]::WriteAllBytes($path, $spoiled) }
    Confirm-Case 'con las copias recientes alteradas, hace otra' ((Invoke-Maintenance @('-IfDue', '-Clean')) -eq 0 -and (Get-LastLog) -match ' copia correcta ' -and (Get-Copies)[-1].FullName -cne $newest)
    $newest = (Get-Copies)[-1].FullName
    # Como una base a la que aún no se le ha aplicado 0006.
    [void](Invoke-Sql 'ALTER FUNCTION report_kept() RENAME TO report_kept_otra')
    Confirm-Case 'si la limpieza falla, se dice y la copia queda hecha' ((Invoke-Maintenance @('-Clean')) -eq 1 -and (Get-LastLog) -match ' limpieza fallida motivo=limpieza' -and (Get-Copies)[-1].FullName -cne $newest)

    Write-Host 'Base parada'
    [void](Invoke-Docker ($compose + @('stop', 'db')))
    $count = @(Get-Copies).Count
    Confirm-Case 'falla sin copiar' ((Invoke-Maintenance @('-Clean')) -eq 1 -and (Get-LastLog) -match ' copia fallida motivo=base_parada' -and @(Get-Copies).Count -eq $count)
    Confirm-Case 'si no toca, no necesita la base' ((Invoke-Maintenance @('-IfDue')) -eq 0 -and $script:Said -match 'no toca')
    $env:DOCKER_HOST = 'tcp://127.0.0.1:1'
    try { $result = Invoke-Maintenance @('-Clean') } finally { $env:DOCKER_HOST = $null }
    Confirm-Case 'sin Docker, lo distingue' ($result -eq 1 -and (Get-LastLog) -match ' copia fallida motivo=sin_docker')
    Confirm-Case 'no la arranca' ((Invoke-Docker @('inspect', '-f', '{{.State.Status}}', "$project-db-1")) -ceq 'exited')
    Confirm-Case 'una copia se comprueba sin KERASS en marcha' ((Test-Copy (Get-Copies)[-1].FullName) -eq 0)

    Write-Host 'Registro'
    $lines = [IO.File]::ReadAllLines($log)
    Confirm-Case 'solo operación, resultado, motivo y cifras' (@($lines | Where-Object { $_ -cnotmatch '^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ (copia|limpieza|restauracion) (correcta( [a-z]+=[\d.,]+)+|fallida motivo=[a-z_]+)$' }).Count -eq 0)
}
catch { $script:Failed++; Write-Host "  MAL   la prueba se ha cortado: $($_.Exception.Message)" -ForegroundColor Red }
finally {
    if ($started) { [void](Invoke-Docker ($compose + @('--profile', 'admin', 'down', '--remove-orphans'))) }
    Remove-Item -LiteralPath $work -Recurse -Force
}
Confirm-Case 'lo que ya existía en Docker sigue igual y no queda nada de la prueba' ((Get-Foreign) -ceq $foreign -and -not (Invoke-Docker @('ps', '-aq', '--filter', "label=com.docker.compose.project=$project")))
Write-Host "Resultado: $($script:Passed) bien, $($script:Failed) mal."
exit [int]($script:Failed -gt 0)
