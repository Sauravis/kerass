#Requires -Version 5.1
<#
.SYNOPSIS
    Prueba la tarea de mantenimiento de principio a fin: instalarla, consultarla, ejecutar sus órdenes y retirarla.
.DESCRIPTION
    No crea ninguna tarea en Windows: el Programador de tareas es una imitación en memoria, y se comprueba antes de usarla.
    Las órdenes de la tarea se ejecutan tal cual, pero desde una copia de los scripts en una carpeta temporal, con otro
    proyecto de Docker, otra dirección, contraseñas ficticias, otra carpeta de copias y sin notificaciones.
    No usa la base real, sus copias ni deploy\.env, y no conoce LEVIAIR. Solo retira lo que ha creado.

    No prueba lo que hace Windows: guardar la tarea, arrancarla a su hora ni cortarla a las dos horas.
    Necesita la imagen kerass-admin:mantenimiento-prueba, que crea Test-KerassMaintenance.ps1.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$source = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $source 'Kerass.Backup.psm1') -Force
$project = 'kerass-tarea-prueba'
# Con espacios y tildes, como podría ser la carpeta de cualquiera.
$work = Join-Path ([IO.Path]::GetTempPath()) "$project prueba ñ $([guid]::NewGuid().ToString('N'))"
$deploy = Join-Path $work 'deploy'
$copies = Join-Path $work 'KERASS-backups\automaticas'
$log = Join-Path $copies 'mantenimiento.log'
$notices = Join-Path $work 'avisos.txt'
$compose = @('compose', '--progress', 'quiet', '-f', (Join-Path $deploy 'compose.yaml'))
$script:Passed = 0; $script:Failed = 0; $script:Said = ''
$started = $false; $foreign = ''
$profileFolder = $env:LOCALAPPDATA

function Confirm-Case {
    param([string]$Name, [bool]$Good)
    if ($Good) { $script:Passed++; Write-Host "  bien  $Name" -ForegroundColor Green }
    else { $script:Failed++; Write-Host "  MAL   $Name" -ForegroundColor Red; if ($script:Said) { Write-Host $script:Said } }
}
function Use-Docker { param([string[]]$Order) $run = Invoke-Docker $Order; if ($run.Exit -ne 0) { throw "Ha fallado 'docker $($Order[0])'." }; $run.Output }
function Invoke-Sql { param([string]$Sql) Use-Docker @('exec', "$project-db-1", 'psql', '-X', '-q', '-A', '-t', '-v', 'ON_ERROR_STOP=1', '-U', 'postgres', '-d', 'kerass', '-c', $Sql) }
function Get-Own { param([string]$Kind) @((Use-Docker (@($Kind, 'ls') + @(if ($Kind -eq 'container') { '-a' }) + @('-q', '--filter', "label=com.docker.compose.project=$project"))) -split '\s+' | Where-Object { $_ }) }
# Lo que no es de esta prueba. De uno que se reinicia solo no se compara la hora.
function Get-Foreign {
    $ids = @((Use-Docker @('container', 'ls', '-aq', '--no-trunc')) -split '\s+' | Where-Object { $_ })
    $lines = @(if ($ids) { (Use-Docker (@('inspect', '-f', '{{index .Config.Labels "com.docker.compose.project"}}|{{.Id}}|{{.State.Status}}|{{if .RestartCount}}-{{else}}{{.State.StartedAt}}{{end}}') + $ids)) -split "`n" })
    $lines += (Use-Docker @('network', 'ls', '--no-trunc', '--format', '{{.Label "com.docker.compose.project"}}|red|{{.ID}}')) -split "`n"
    $lines += (Use-Docker @('volume', 'ls', '--format', '{{.Label "com.docker.compose.project"}}|volumen|{{.Name}}')) -split "`n"
    @($lines | Where-Object { -not $_.StartsWith("$project|") } | Sort-Object) -join "`n"
}
# Las tareas de verdad, con su módulo: no pasa por la imitación.
function Get-RealTask { @(ScheduledTasks\Get-ScheduledTask | ForEach-Object { $_.TaskPath + $_.TaskName } | Sort-Object) -join '|' }

# --- Imitación del Programador de tareas. Las definiciones las sigue creando el módulo de Windows, solo en memoria. ---

Import-Module ScheduledTasks
$global:KerassFake = @{ Tasks = @(); Spoil = $null; Stuck = $false }
function global:Get-ScheduledTask { [CmdletBinding()] param() $global:KerassFake.Tasks }
function global:Get-ScheduledTaskInfo { [CmdletBinding()] param($InputObject) [pscustomobject]@{ LastTaskResult = $InputObject.Result; LastRunTime = [DateTime]::Now; NextRunTime = [DateTime]::Now.AddHours(1) } }
function global:Register-ScheduledTask {
    [CmdletBinding()] param([string]$TaskPath, [string]$TaskName, $InputObject)
    $task = [pscustomobject]@{ TaskPath = $TaskPath; TaskName = $TaskName; State = 'Ready'; Result = 267011; Actions = $InputObject.Actions; Principal = $InputObject.Principal; Triggers = $InputObject.Triggers; Settings = $InputObject.Settings }
    # Windows puede devolver la cuenta sin el dominio.
    $task.Principal.UserId = $task.Principal.UserId -replace '^.*\\', ''
    if ($global:KerassFake.Spoil) { & $global:KerassFake.Spoil $task }
    $global:KerassFake.Tasks = @($global:KerassFake.Tasks) + $task
    $task
}
function global:Unregister-ScheduledTask {
    [CmdletBinding(SupportsShouldProcess = $true)] param([Parameter(ValueFromPipeline = $true)]$InputObject)
    process { if (-not $global:KerassFake.Stuck) { $global:KerassFake.Tasks = @($global:KerassFake.Tasks | Where-Object { $_ -ne $InputObject }) } }
}

# El instalador de la copia, en este proceso para que use la imitación. Devuelve el código de salida.
function Invoke-Installer {
    param([string]$Action, [switch]$Clean, [switch]$WhatIf)
    $script:Said = (& (Join-Path $deploy 'Install-KerassMaintenanceTask.ps1') -Action $Action -Clean:$Clean -WhatIf:$WhatIf -Project $project -Confirm:$false 6>&1 | ForEach-Object { "$_" }) -join "`n"
    $LASTEXITCODE
}
function Get-Fake { @($global:KerassFake.Tasks | Where-Object { $_.TaskPath -eq '\KERASS\' }) }
# Las órdenes exactas de la tarea, una tras otra, como hace Windows. Devuelve sus códigos.
function Invoke-Task {
    $codes = foreach ($action in (Get-Fake)[0].Actions) {
        $process = Start-Process -FilePath $action.Execute -ArgumentList $action.Arguments -WorkingDirectory "$env:SystemRoot\System32" -WindowStyle Hidden -PassThru -Wait
        $process.ExitCode
    }
    (Get-Fake)[0].Result = $codes[-1]
    $codes -join ','
}
function Get-LogLines { if ([IO.File]::Exists($log)) { @([IO.File]::ReadAllLines($log)) } else { @() } }
function Get-Work { @(Get-LogLines | Where-Object { $_ -match ' (copia|limpieza) ' }) }
function Get-CopyNames { @(Get-ChildItem -LiteralPath $copies -Filter 'kerass-auto-*.dump' -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object { $_.Name }) }
function Get-Data { Invoke-Sql "SELECT 'reports', md5(string_agg(t::text, '' ORDER BY t::text)) FROM reports t UNION ALL SELECT 'audit', md5(string_agg(t::text, '' ORDER BY t::text)) FROM audit_log t UNION ALL SELECT 'status', md5(string_agg(t::text, '' ORDER BY t::text)) FROM device_status t" }
function Set-Copy { param([string]$File, [string]$Old, [string]$New) $path = Join-Path $deploy $File; $text = [IO.File]::ReadAllText($path); if (-not $text.Contains($Old)) { throw "No se puede aislar $File." }; [IO.File]::WriteAllText($path, $text.Replace($Old, $New), (New-Object Text.UTF8Encoding($File -notlike '*.yaml'))) }

$real = Get-RealTask
try {
    # La copia aislada. Nunca deploy\.env.
    [void][IO.Directory]::CreateDirectory($deploy)
    Get-ChildItem -LiteralPath $source -File | Where-Object { '.ps1', '.psm1' -contains $_.Extension -or $_.Name -ceq 'compose.yaml' } | Copy-Item -Destination $deploy
    Copy-Item -LiteralPath (Join-Path $source 'db') -Destination $deploy -Recurse
    Set-Copy 'compose.yaml' 'name: kerass' "name: $project"
    Set-Copy 'compose.yaml' 'image: kerass-admin:dev' 'image: kerass-admin:mantenimiento-prueba'
    Set-Copy 'Get-KerassStatus.ps1' "`$Project = 'kerass'" "`$Project = '$project'"
    Set-Copy 'Get-KerassStatus.ps1' 'https://127.0.0.1:5443' 'https://127.0.0.1:5499'
    Set-Copy 'Kerass.Operations.psm1' '[void][Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]' "[IO.File]::AppendAllText('$notices', `"`$Title / `$Text``n`"); return `$true"
    [IO.File]::WriteAllText((Join-Path $deploy '.env'), "KERASS_DB_SUPERUSER_PASSWORD=prueba-superusuario`nKERASS_DB_OWNER_PASSWORD=prueba-propietaria`nKERASS_DB_API_PASSWORD=prueba-api`nKERASS_DB_ADMIN_PASSWORD=prueba-administracion`n")
    # También la heredan los procesos de la tarea: así sus órdenes, sin cambiarlas, no llegan a las copias reales.
    $env:LOCALAPPDATA = $work

    Write-Host 'Aislamiento'
    $config = (Use-Docker ($compose + @('--profile', 'admin', 'config', '--format', 'json'))) | ConvertFrom-Json
    Confirm-Case 'proyecto, base, red e imagen propios' ($config.name -ceq $project -and $config.volumes.database.name -ceq "${project}_database" -and $config.networks.data.name -ceq "${project}_data" -and $config.services.admin.image -ceq 'kerass-admin:mantenimiento-prueba' -and $config.services.db.environment.POSTGRES_PASSWORD -ceq 'prueba-superusuario')
    Confirm-Case 'otra carpeta de copias y el Programador imitado' ((Get-DefaultDirectory) -ceq $copies -and @('Get-ScheduledTask', 'Get-ScheduledTaskInfo', 'Register-ScheduledTask', 'Unregister-ScheduledTask' | Where-Object { (Get-Command $_).Source }).Count -eq 0)
    Confirm-Case 'la imagen de prueba existe' ((Invoke-Docker @('image', 'inspect', '-f', '.', 'kerass-admin:mantenimiento-prueba')).Exit -eq 0)
    if (@(Get-Own container).Count + @(Get-Own volume).Count) { throw "Ya hay recursos de $project. Revísalos antes de repetir la prueba." }
    if ($script:Failed) { throw 'No está aislada: no se arranca nada.' }
    $foreign = Get-Foreign

    Write-Host 'Instalar, consultar y retirar'
    Confirm-Case 'sin instalar: lo dice y termina con 2' ((Invoke-Installer 'Status') -eq 2 -and $script:Said -match 'no está instalada')
    Confirm-Case 'retirar lo que no existe no es un error' ((Invoke-Installer 'Remove') -eq 0 -and $script:Said -match 'no existe')
    Confirm-Case 'validar: se puede y no cambia nada' ((Invoke-Installer 'Validate') -eq 0 -and $script:Said -match 'solo copias' -and @(Get-Fake).Count -eq 0)
    Confirm-Case 'con -WhatIf no la crea' ((Invoke-Installer 'Install' -WhatIf) -eq 0 -and @(Get-Fake).Count -eq 0)
    Confirm-Case 'con -Clean y sin base, se niega' ((Invoke-Installer 'Install' -Clean) -eq 1 -and $script:Said -match 'Con -Clean' -and @(Get-Fake).Count -eq 0)
    Confirm-Case 'la crea y la comprueba' ((Invoke-Installer 'Install') -eq 0 -and $script:Said -match 'creada y comprobada' -and @(Get-Fake).Count -eq 1)
    Confirm-Case 'la segunda vez se niega y sigue habiendo una' ((Invoke-Installer 'Install') -eq 1 -and $script:Said -match 'ya existe' -and @(Get-Fake).Count -eq 1)
    Confirm-Case 'recién instalada y sin copias: avisa de que faltan' ((Invoke-Installer 'Status') -eq 1 -and $script:Said -match 'todavía no se ha ejecutado' -and $script:Said -match 'ltima copia' -and $script:Said -notmatch 'No ejecuta')
    (Get-Fake)[0].State = 'Running'
    Confirm-Case 'en marcha, no la retira' ((Invoke-Installer 'Remove') -eq 1 -and @(Get-Fake).Count -eq 1)
    (Get-Fake)[0].State = 'Ready'
    Confirm-Case 'con -WhatIf no la retira' ((Invoke-Installer 'Remove' -WhatIf) -eq 0 -and @(Get-Fake).Count -eq 1)
    $global:KerassFake.Stuck = $true
    Confirm-Case 'si Windows no la retira, lo dice' ((Invoke-Installer 'Remove') -eq 1 -and $script:Said -match 'no ha retirado')
    $global:KerassFake.Stuck = $false
    $alien = [pscustomobject]@{ TaskPath = '\Otra\'; TaskName = 'Mantenimiento'; State = 'Ready'; Result = 0; Actions = @((New-ScheduledTaskAction -Execute 'otra.exe' -Argument 'x')) }
    $global:KerassFake.Tasks += $alien
    Confirm-Case 'retira solo la suya' ((Invoke-Installer 'Remove') -eq 0 -and @($global:KerassFake.Tasks).Count -eq 1 -and $global:KerassFake.Tasks[0] -eq $alien)
    $alien.Actions = @((New-ScheduledTaskAction -Execute 'powershell.exe' -Argument '-File "D:\k\Invoke-KerassMaintenance.ps1"'))
    Confirm-Case 'con otra tarea que ya hace el mantenimiento, se niega' ((Invoke-Installer 'Install') -eq 1 -and $script:Said -match 'otra tarea')
    $global:KerassFake.Tasks = @()

    Write-Host 'Detecta una tarea cambiada'
    $changes = [ordered]@{
        'otra carpeta' = @({ param($t) $t.Actions[0].Arguments = $t.Actions[0].Arguments.Replace($deploy, 'C:\otra') }, 'No ejecuta')
        'otra opción' = @({ param($t) $t.Actions[0].Arguments += ' -MinimumFreeGB 0' }, 'No ejecuta')
        'otra carpeta de trabajo' = @({ param($t) $t.Actions[0].WorkingDirectory = 'C:\otra' }, 'No ejecuta')
        'falta el aviso' = @({ param($t) $t.Actions = @($t.Actions[0]) }, 'No ejecuta')
        'otra cuenta' = @({ param($t) $t.Principal.UserId = 'SYSTEM' }, 'No usa esta cuenta')
        'permisos elevados' = @({ param($t) $t.Principal = New-ScheduledTaskPrincipal -UserId $t.Principal.UserId -LogonType Interactive -RunLevel Highest }, 'permisos elevados')
        'una vez al día' = @({ param($t) $t.Triggers = @(New-ScheduledTaskTrigger -Daily -At '10:00') }, 'cada hora')
        'varias a la vez' = @({ param($t) $t.Settings = New-ScheduledTaskSettingsSet -MultipleInstances Parallel }, 'otros límites')
        'desactivada' = @({ param($t) $t.Settings.Enabled = $false }, 'desactivada')
    }
    foreach ($name in $changes.Keys) {
        $global:KerassFake.Spoil = $null; $global:KerassFake.Tasks = @(); [void](Invoke-Installer 'Install')
        & $changes[$name][0] (Get-Fake)[0]
        Confirm-Case $name ((Invoke-Installer 'Status') -eq 1 -and $script:Said -match $changes[$name][1])
    }
    $global:KerassFake.Tasks = @(); $global:KerassFake.Spoil = $changes['permisos elevados'][0]
    Confirm-Case 'si Windows guarda otra cosa, la retira' ((Invoke-Installer 'Install') -eq 1 -and $script:Said -match 'se ha retirado' -and @(Get-Fake).Count -eq 0)
    $global:KerassFake.Spoil = { param($t) $t.Actions[0].Arguments += ' -Clean' }
    Confirm-Case 'y también si apareciera una limpieza que nadie ha pedido' ((Invoke-Installer 'Install') -eq 1 -and $script:Said -match 'limpieza no es la pedida' -and @(Get-Fake).Count -eq 0)
    $global:KerassFake.Spoil = $null

    Write-Host 'Permisos'
    $script1 = Join-Path $deploy 'Invoke-KerassMaintenance.ps1'
    & icacls.exe $script1 /grant '*S-1-5-32-545:M' | Out-Null
    Confirm-Case 'scripts que otros pueden modificar: no se instala' ((Invoke-Installer 'Install') -eq 1 -and $script:Said -match 'pueden modificar los scripts \(1 ' -and @(Get-Fake).Count -eq 0)
    & icacls.exe $script1 /remove:g '*S-1-5-32-545' | Out-Null
    [void](Invoke-Installer 'Install')

    Write-Host 'Ejecución: errores'
    $env:DOCKER_HOST = 'tcp://127.0.0.1:1'
    try { $codes = Invoke-Task } finally { $env:DOCKER_HOST = $null }
    Confirm-Case 'sin Docker: falla, lo anota y avisa' ($codes -ceq '1,1' -and @(Get-Work)[-1] -match ' copia fallida motivo=sin_docker$' -and [IO.File]::ReadAllText($notices) -match 'Docker: No responde')
    Confirm-Case 'y la consulta lo cuenta' ((Invoke-Installer 'Status') -eq 1 -and $script:Said -match 'motivo=sin_docker')
    Confirm-Case 'sin KERASS creado: falla y no crea nada' ((Invoke-Task) -ceq '1,1' -and @(Get-Work)[-1] -match 'motivo=base_parada$' -and @(Get-Own container).Count -eq 0)

    $started = $true
    [void](Use-Docker ($compose + @('up', '-d', '--no-build', '--pull', 'never', '--wait', '--no-deps', 'db')))
    # Primero sin 0006, como un KERASS sin actualizar.
    [void](Use-Docker ($compose + @('run', '--rm', '--no-deps', '-T', 'migrate', '0005_itsm_pause.sql')))
    [void](Invoke-Installer 'Remove')
    Confirm-Case 'con -Clean y sin 0006, se niega' ((Invoke-Installer 'Install' -Clean) -eq 1 -and $script:Said -match 'Con -Clean' -and @(Get-Fake).Count -eq 0)
    [void](Use-Docker ($compose + @('run', '--rm', '--no-deps', '-T', 'migrate')))
    # Un equipo con informes de 40, 10 y 1 días, y auditoría de dos años y de un día.
    [void](Invoke-Sql @'
INSERT INTO organizations (name) VALUES ('Ficticia');
INSERT INTO devices (organization_id, alias) SELECT id, 'Puesto ficticio' FROM organizations;
INSERT INTO reports (organization_id, device_id, report_id, content_hash, schema_version, collected_at, received_at, overall_status, body)
SELECT organization_id, id, gen_random_uuid(), sha256(gen_random_uuid()::text::bytea), '1.0', now() - make_interval(days => d), now() - make_interval(days => d), 'ok', '{"contenido": "ficticio"}'
FROM devices, unnest(ARRAY[40, 10, 1]) d;
INSERT INTO device_status (organization_id, device_id, last_report_id, last_effective_at, overall_status)
SELECT DISTINCT ON (device_id) organization_id, device_id, report_id, received_at, 'ok' FROM reports ORDER BY device_id, received_at DESC;
INSERT INTO audit_log (organization_id, occurred_at, actor, action, device_id) SELECT o.id, now() - a, 'prueba', 'organization.created', NULL FROM organizations o, unnest(ARRAY[interval '2 years', interval '1 day']) a;
'@)
    $before = Get-Data

    [void](Invoke-Installer 'Install')
    [void](Use-Docker @('stop', "$project-db-1"))
    Confirm-Case 'base detenida: falla, lo anota y no la arranca' ((Invoke-Task) -ceq '1,1' -and @(Get-Work)[-1] -match 'motivo=base_parada$' -and (Use-Docker @('inspect', '-f', '{{.State.Status}}', "$project-db-1")) -ceq 'exited' -and @(Get-CopyNames).Count -eq 0)
    [void](Use-Docker @('start', "$project-db-1"))
    for ($try = 0; (Use-Docker @('inspect', '-f', '{{.State.Health.Status}}', "$project-db-1")) -cne 'healthy' -and $try -lt 60; $try++) { Start-Sleep -Milliseconds 500 }

    Write-Host 'Ejecución: reintento y repetición'
    # La API no existe aquí: por eso el segundo paso termina con 1.
    Confirm-Case 'la siguiente vez hace la copia sola' ((Invoke-Task) -ceq '0,1' -and @(Get-Work)[-1] -match ' copia correcta .*tablas=12 ' -and @(Get-CopyNames).Count -eq 1)
    Confirm-Case 'sin -Clean, lo vencido sigue en la base' ((Get-Data) -ceq $before)
    Confirm-Case 'la consulta la da por buena' ((Invoke-Installer 'Status') -eq 0 -and $script:Said -match 'no hay nada que revisar' -and $script:Said -match 'copia correcta')
    $names = (Get-CopyNames) -join ','; $lines = @(Get-Work).Count
    $codes = "$(Invoke-Task) $(Invoke-Task)"
    Confirm-Case 'repetirla dos veces no copia, no anota nada y no cambia datos' ($codes -ceq '0,1 0,1' -and ((Get-CopyNames) -join ',') -ceq $names -and @(Get-Work).Count -eq $lines -and (Get-Data) -ceq $before)
    $lock = Lock-Directory $copies
    try { $codes = Invoke-Task } finally { $lock.Dispose() }
    Confirm-Case 'con otra operación en marcha, no hace nada' ($codes -ceq '1,1' -and ((Get-CopyNames) -join ',') -ceq $names -and @(Get-Work).Count -eq $lines)

    Write-Host 'Carpeta de copias abierta a otros'
    & icacls.exe $copies /grant '*S-1-5-32-545:(OI)(CI)R' | Out-Null
    [IO.File]::Delete($notices); $size = (Get-Item -LiteralPath $log).Length
    Confirm-Case 'se niega, no escribe en ella y avisa' ((Invoke-Task) -ceq '1,1' -and (Get-Item -LiteralPath $log).Length -eq $size -and [IO.File]::ReadAllText($notices) -match '/ Carpeta de copias: Otras cuentas')
    Confirm-Case 'la consulta lo dice' ((Invoke-Installer 'Status') -eq 1 -and $script:Said -match 'pueden abrir la carpeta de copias')
    & icacls.exe $copies /remove:g '*S-1-5-32-545' | Out-Null
    Confirm-Case 'corregida, vuelve a estar bien' ((Invoke-Installer 'Status') -eq 0)

    Write-Host 'Limpieza, solo si se pide al instalar'
    [void](Invoke-Installer 'Remove')
    Confirm-Case 'validar con -Clean lo dice claramente' ((Invoke-Installer 'Validate' -Clean) -eq 0 -and $script:Said -match 'SÍ: borra' -and (Get-Data) -ceq $before)
    Confirm-Case 'se instala, y la consulta dice que limpia' ((Invoke-Installer 'Install' -Clean) -eq 0 -and (Get-Data) -ceq $before -and (Invoke-Installer 'Status') -eq 0 -and $script:Said -match 'Limpieza: sí')
    # Con la copia alterada ya no hay ninguna que valga, y sin espacio no se puede hacer otra: no debe limpiar.
    $dump = Join-Path $copies @(Get-CopyNames)[0]; $bytes = [IO.File]::ReadAllBytes($dump); $bad = [byte[]]$bytes.Clone(); $bad[100] = $bad[100] -bxor 255
    [IO.File]::WriteAllBytes($dump, $bad)
    [void](Invoke-Sql 'CREATE ROLE ajeno; GRANT SELECT ON devices TO ajeno')
    Confirm-Case 'sin una copia comprobada, no limpia' ((Invoke-Task) -ceq '1,1' -and @(Get-Work)[-1] -match ' copia fallida motivo=copia_danada$' -and (Get-Data) -ceq $before)
    [void](Invoke-Sql 'REVOKE SELECT ON devices FROM ajeno; DROP ROLE ajeno')
    [IO.File]::WriteAllBytes($dump, $bytes)
    Confirm-Case 'con ella, borra solo lo vencido' ((Invoke-Task) -ceq '0,1' -and @(Get-Work)[-1] -match ' limpieza correcta vaciados=1 borrados=1 auditoria=1 ' -and (Invoke-Sql "SELECT (SELECT count(*) || '/' || count(body) FROM reports) || ' ' || (SELECT count(*) FROM audit_log WHERE action = 'organization.created')") -ceq '2/1 1')
    $after = Get-Data; $lines = @(Get-Work).Count
    Confirm-Case 'repetirla no borra nada más' ((Invoke-Task) -ceq '0,1' -and (Get-Data) -ceq $after -and @(Get-Work).Count -eq $lines)

    Write-Host 'Retirar'
    $names = (Get-CopyNames) -join ','
    Confirm-Case 'se retira y conserva copias, registro y datos' ((Invoke-Installer 'Remove') -eq 0 -and @(Get-Fake).Count -eq 0 -and ((Get-CopyNames) -join ',') -ceq $names -and @(Get-Work).Count -eq $lines -and (Get-Data) -ceq $after)
    Confirm-Case 'el registro solo lleva cifras y motivos' (@(Get-LogLines | Where-Object { $_ -cnotmatch '^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ (copia|limpieza|aviso) (correcta( [a-z]+=[\d.,]+)+|fallida motivo=[a-z_]+)$' }).Count -eq 0)
}
catch { $script:Failed++; Write-Host "  MAL   la prueba se ha cortado: $($_.Exception.Message) (línea $($_.InvocationInfo.ScriptLineNumber))" -ForegroundColor Red }
finally {
    $env:LOCALAPPDATA = $profileFolder
    foreach ($name in 'Get-ScheduledTask', 'Get-ScheduledTaskInfo', 'Register-ScheduledTask', 'Unregister-ScheduledTask') { Remove-Item -LiteralPath "Function:\$name" -ErrorAction SilentlyContinue }
    Remove-Variable KerassFake -Scope Global
    $script:Said = ''
    if ($started) {
        # Sin -v: los volúmenes propios se retiran por su nombre.
        [void](Invoke-Docker ($compose + @('--profile', 'admin', 'down', '--remove-orphans')))
        foreach ($volume in 'database', 'certificates') { [void](Invoke-Docker @('volume', 'rm', "${project}_$volume")) }
        Confirm-Case 'no queda nada de la prueba y lo demás sigue igual' ((@(Get-Own container) + @(Get-Own volume) + @(Get-Own network)).Count -eq 0 -and (Get-Foreign) -ceq $foreign)
    }
    if ([IO.Directory]::Exists($work)) { [IO.Directory]::Delete($work, $true) }
}
Confirm-Case 'las tareas de Windows son las mismas' ((Get-RealTask) -ceq $real)
Write-Host "Resultado: $($script:Passed) bien, $($script:Failed) mal."
exit [int]($script:Failed -gt 0)
