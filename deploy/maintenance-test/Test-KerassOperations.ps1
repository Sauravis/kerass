#Requires -Version 5.1
<#
.SYNOPSIS
    Prueba el estado, los avisos, el arranque, la parada y el instalador de la tarea con un KERASS vacío, que se retira al terminar.
.DESCRIPTION
    No usa la base real, sus copias ni deploy\.env, y no conoce LEVIAIR. No crea tareas de Windows ni muestra notificaciones:
    las tareas y el aviso son inventados. La falta de Docker se simula sin detenerlo.
.PARAMETER WithoutDocker
    Solo las comprobaciones que no arrancan contenedores.
#>
[CmdletBinding()]
param([switch]$WithoutDocker)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$deploy = Split-Path -Parent $PSScriptRoot
foreach ($name in 'Backup', 'Operations') { Import-Module (Join-Path $deploy "Kerass.$name.psm1") -Force }
$project = 'kerass-operacion-prueba'
$url = 'https://127.0.0.1:5480'
$compose = @('compose', '--progress', 'quiet', '-f', (Join-Path $PSScriptRoot 'compose.operations.yaml'))
$work = Join-Path ([IO.Path]::GetTempPath()) "$project-$([guid]::NewGuid().ToString('N'))"
$copies = Join-Path $work 'copias'
$script:Passed = 0; $script:Failed = 0; $script:Said = ''
# La misma versión de PowerShell que ejecuta esta prueba.
$engine = (Get-Process -Id $PID).Path
$started = $false

function Confirm-Case {
    param([string]$Name, [bool]$Good)
    if ($Good) { $script:Passed++; Write-Host "  bien  $Name" -ForegroundColor Green }
    else { $script:Failed++; Write-Host "  MAL   $Name" -ForegroundColor Red; if ($script:Said) { Write-Host $script:Said } }
}
function Use-Docker { param([string[]]$Order) $run = Invoke-Docker $Order; if ($run.Exit -ne 0) { throw "Ha fallado 'docker $($Order[0])'." }; $run.Output }
function Invoke-Script {
    param([string]$Name, [string[]]$Options)
    $script:Said = (& $engine -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $deploy $Name) @Options) -join "`n"
    $LASTEXITCODE
}
function Get-Status { param([string]$Address = $url, [string]$Name = $project) Invoke-Script 'Get-KerassStatus.ps1' @('-Project', $Name, '-Url', $Address, '-BackupDirectory', $copies, '-MinimumFreeGB', '1') }
function Switch-Service { param([string]$Action) Invoke-Script 'Switch-KerassService.ps1' @('-Action', $Action, '-Project', $project, '-Url', $url) }
function Get-Own { param([string]$Kind) @((Use-Docker (@($Kind, 'ls') + @(if ($Kind -eq 'container') { '-a' }) + @('-q', '--filter', "label=com.docker.compose.project=$project"))) -split '\s+' | Where-Object { $_ }) }
# Lo que no es de esta prueba. De uno que se reinicia solo no se compara la hora.
function Get-Foreign {
    $ids = @((Use-Docker @('container', 'ls', '-aq', '--no-trunc')) -split '\s+' | Where-Object { $_ })
    $lines = @(if ($ids) { (Use-Docker (@('inspect', '-f', '{{index .Config.Labels "com.docker.compose.project"}}|{{.Id}}|{{.State.Status}}|{{if .RestartCount}}-{{else}}{{.State.StartedAt}}{{end}}') + $ids)) -split "`n" })
    $lines += (Use-Docker @('network', 'ls', '--no-trunc', '--format', '{{.Label "com.docker.compose.project"}}|red|{{.ID}}')) -split "`n"
    $lines += (Use-Docker @('volume', 'ls', '--format', '{{.Label "com.docker.compose.project"}}|volumen|{{.Name}}')) -split "`n"
    @($lines | Where-Object { -not $_.StartsWith("$project|") } | Sort-Object) -join "`n"
}
function Invoke-Sql { param([string]$Sql) Use-Docker @('exec', "$project-db-1", 'psql', '-X', '-A', '-t', '-U', 'postgres', '-d', 'kerass', '-c', $Sql) }
function Get-Started { param([string]$Service) Use-Docker @('inspect', '-f', '{{.State.StartedAt}}', "$project-$Service-1") }
function Get-Codes { param($Checks) @($Checks | Where-Object { $_.State -cne 'bien' } | ForEach-Object { $_.Code }) -join ',' }
function New-FakeCopy {
    # Una copia propia con una fecha elegida. No hace falta que se pueda restaurar: el estado solo mira su huella.
    param([DateTime]$Time, [switch]$Damaged)
    $name = 'kerass-auto-' + $Time.ToString('yyyyMMdd-HHmmss'); $path = Join-Path $copies "$name.dump"
    [IO.File]::WriteAllText($path, 'ficticia')
    $manifest = [ordered]@{ tool = 'kerass-mantenimiento'; name = $name; bytes = 8; sha256 = (Get-FileHash $path).Hash.ToLowerInvariant(); content = @() }
    [IO.File]::WriteAllText([IO.Path]::ChangeExtension($path, '.json'), ($manifest | ConvertTo-Json))
    if ($Damaged) { [IO.File]::WriteAllText($path, 'cambiada') }
}
function New-FakeTask { param([string]$Script = 'Invoke-KerassMaintenance.ps1', [string]$State = 'Ready', $Result = 0) [pscustomobject]@{ Path = '\KERASS\'; Name = 'x'; State = $State; Command = "powershell.exe -File `"C:\k\$Script`""; Result = $Result } }

$now = [DateTime]::UtcNow
$tasksBefore = @(Get-ScheduledTask | ForEach-Object { $_.TaskPath + $_.TaskName } | Sort-Object) -join '|'
[void][IO.Directory]::CreateDirectory($copies)
try {
    Write-Host 'Certificado'
    foreach ($case in @(400, $true, 'bien', ''), @(31.5, $true, 'bien', ''), @(30.5, $true, 'aviso', 'certificado_caduca'), @(0.1, $true, 'aviso', 'certificado_caduca'), @(-0.1, $true, 'mal', 'certificado_caducado'), @(400, $false, 'mal', 'certificado_no_valido')) {
        $check = Get-CertificateResult $now.AddDays($case[0]) $case[1] $now
        Confirm-Case "a $($case[0]) días, de confianza: $($case[1])" ($check.State -ceq $case[2] -and $check.Code -ceq $case[3])
    }

    Write-Host 'Contenedores'
    foreach ($case in @('exited', 0, 'parado'), @('created', 0, 'parado'), @('exited', 137, 'mal'), @('exited', 255, 'mal'), @('restarting', 1, 'mal'), @('restarting', 0, 'mal'), @('paused', 0, 'mal'), @('dead', 0, 'mal')) {
        Confirm-Case "$($case[0]) con código $($case[1]): $($case[2])" ((Get-ContainerCheck 'x' 'base' ([pscustomobject]@{ Count = 1; Id = 'a'; Status = $case[0]; ExitCode = $case[1] })).State -ceq $case[2])
    }
    Confirm-Case 'dos contenedores del mismo servicio' ((Get-ContainerCheck 'x' 'base' ([pscustomobject]@{ Count = 2; Id = ''; Status = ''; ExitCode = 0 })).Code -ceq 'base_repetida')

    Write-Host 'Tareas inventadas'
    foreach ($case in @(
            @('ausentes', @(), 'tarea_mantenimiento_ausente,tarea_agente_ausente'), @('correctas', @((New-FakeTask), (New-FakeTask 'Invoke-KerassRound.ps1')), '')
            @('repetida', @((New-FakeTask), (New-FakeTask), (New-FakeTask 'Invoke-KerassRound.ps1')), 'tarea_mantenimiento_repetida'), @('desactivada', @((New-FakeTask -State 'Disabled'), (New-FakeTask 'Invoke-KerassRound.ps1')), 'tarea_mantenimiento_desactivada')
            , @('cortada por tiempo', @((New-FakeTask -Result 267014), (New-FakeTask 'Invoke-KerassRound.ps1' -Result 1)), 'tarea_mantenimiento_fallida,tarea_agente_fallida')
            , @('en marcha, sin estrenar o con un aviso del estado', @((New-FakeTask -Result 3), (New-FakeTask 'Invoke-KerassRound.ps1' -Result 267011)), ''))) {
        Confirm-Case $case[0] ((Get-Codes (Get-TaskCheck $case[1])) -ceq $case[2])
    }

    Write-Host 'Copias'
    Confirm-Case 'ninguna' ((Get-Codes (Get-BackupCheck $copies)) -ceq 'sin_copia' -and (Get-Codes (Get-BackupCheck (Join-Path $work 'nada'))) -ceq 'sin_copia' -and -not (Test-Path (Join-Path $work 'nada')))
    New-FakeCopy $now.AddDays(-3)
    Confirm-Case 'antigua' ((Get-Codes (Get-BackupCheck $copies)) -ceq 'copia_antigua')
    New-FakeCopy $now.AddHours(-1) -Damaged
    Confirm-Case 'la última está alterada: cuenta la anterior' ((Get-Codes (Get-BackupCheck $copies)) -ceq 'copia_antigua')
    New-FakeCopy $now.AddHours(-2)
    Confirm-Case 'reciente' ((Get-Codes (Get-BackupCheck $copies)) -ceq '')
    Write-KerassLog $copies 'copia' 'fallida' 'motivo=sin_espacio'; Write-KerassLog $copies 'limpieza' 'fallida' 'motivo=limpieza'
    Confirm-Case 'el último intento falló' ((Get-Codes (Get-BackupCheck $copies)) -ceq 'copia_fallida,limpieza_fallida')
    Write-KerassLog $copies 'copia' 'correcta' 'bytes=1'; Write-KerassLog $copies 'limpieza' 'correcta' 'vaciados=0'
    Confirm-Case 'y el siguiente fue bien' ((Get-Codes (Get-BackupCheck $copies)) -ceq '')
    Confirm-Case 'plazos: 19 horas, 20 horas, fecha futura y ninguna' (-not (Test-Due $now.AddHours(-19.9) 20 $now) -and (Test-Due $now.AddHours(-20) 20 $now) -and (Test-Due $now.AddHours(1) 20 $now) -and (Test-Due $null 20 $now))
    Confirm-Case 'poco espacio' ((Get-Codes (Get-SpaceCheck $copies 1000000)) -match 'poco_espacio' -and (Get-Codes (Get-SpaceCheck $copies 0)) -ceq '')

    Write-Host 'Aviso, sin mostrarlo'
    $script:Shown = @(); $show = { param($Title, $Text) $script:Shown += "$Title / $Text"; $true }
    $bad = Get-Summary @((New-Check 'PostgreSQL' 'mal' 'No responde.' 'base_no_responde')); $other = Get-Summary @((New-Check 'Espacio' 'aviso' 'Poco.' 'poco_espacio'))
    $results = @(
        Send-Notice (Get-Summary @((New-Check 'API' 'parado' 'Detenida.' 'api_detenida'), (New-Check 'Tarea' 'aviso' 'x' 'x'))) $copies $show $now
        Send-Notice $bad $copies { $false } $now; Send-Notice $bad $copies { throw 'sin sesión' } $now
        Send-Notice $bad $copies $show $now; Send-Notice $bad $copies $show $now.AddHours(11); Send-Notice $bad $copies $show $now.AddHours(12)
        Send-Notice $other $copies $show $now.AddHours(13); Send-Notice (Get-Summary @((New-Check 'API' 'bien' 'x'))) $copies $show $now; Send-Notice $other $copies $show $now.AddHours(13))
    Confirm-Case 'detenido a propósito no avisa; si no se puede mostrar, lo intenta otra vez; no repite antes de 12 horas' (($results -join ',') -ceq 'detenido,no_disponible,no_disponible,mostrado,repetido,mostrado,mostrado,nada,mostrado' -and $script:Shown.Count -eq 4)
    Confirm-Case 'el texto dice qué pasa' ($script:Shown[0] -ceq 'KERASS: no disponible / PostgreSQL: No responde.')
    Confirm-Case 'el registro solo lleva cifras y motivos' (@([IO.File]::ReadAllLines((Join-Path $copies 'mantenimiento.log')) | Where-Object { $_ -cnotmatch '^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ (copia|limpieza|aviso) (correcta( [a-z]+=\d+)+|fallida motivo=[a-z_]+)$' }).Count -eq 0)

    Write-Host 'Instalador de la tarea, sin instalar'
    $task = New-MaintenanceTask 'C:\Mi carpeta' -Clean
    Confirm-Case 'cuenta del usuario, sin contraseña ni permisos elevados' ("$($task.Principal.LogonType) $($task.Principal.RunLevel)" -ceq 'Interactive Limited')
    Confirm-Case 'cada hora, una sola a la vez y como mucho dos horas' ("$($task.Triggers[0].Repetition.Interval) $($task.Settings.MultipleInstances) $($task.Settings.ExecutionTimeLimit)" -ceq 'PT1H IgnoreNew PT2H')
    Confirm-Case 'primero el mantenimiento y luego el estado' ($task.Actions.Count -eq 2 -and $task.Actions[0].Arguments.EndsWith('"C:\Mi carpeta\Invoke-KerassMaintenance.ps1" -IfDue -Clean') -and $task.Actions[1].Arguments.EndsWith('Get-KerassStatus.ps1" -Notify'))
    Confirm-Case 'solo limpia si se pide' (-not (New-MaintenanceTask 'C:\x').Actions[0].Arguments.Contains('-Clean'))
    [void](Invoke-Script 'Install-KerassMaintenanceTask.ps1' @())
    Confirm-Case 'validar no cambia nada' ($script:Said -match 'No se ha cambiado nada')
    $open = Join-Path $work 'abierta'; [void][IO.Directory]::CreateDirectory($open)
    $safe = @(Get-OtherWriter $open).Count
    & icacls.exe $open /grant '*S-1-5-32-545:(OI)(CI)M' | Out-Null
    Confirm-Case 'detecta una carpeta que otros pueden modificar' ($safe -eq 0 -and @(Get-OtherWriter $open).Count -gt 0)

    Write-Host 'Sin Docker'
    $env:DOCKER_HOST = 'tcp://127.0.0.1:1'
    try { $code = Get-Status; $text = $script:Said; $switch = Switch-Service 'Start' } finally { $env:DOCKER_HOST = $null }
    Confirm-Case 'NO DISPONIBLE, y lo demás se comprueba igual' ($code -eq 1 -and $text -match 'Docker: No responde' -and $text -match 'Servicio: NO DISPONIBLE' -and $text -match 'Última copia|ltima copia')
    Confirm-Case 'no intenta arrancar nada' ($switch -eq 1 -and $script:Said -match 'Docker no responde')

    if (-not $WithoutDocker) {
        if (@(Get-Own container).Count) { throw "Ya hay contenedores de $project. Revísalos antes de repetir la prueba." }
        $foreign = Get-Foreign
        $config = (Use-Docker ($compose + @('config', '--format', 'json'))) | ConvertFrom-Json
        Write-Host 'Aislamiento'
        Confirm-Case 'proyecto, base y puertos propios' ($config.name -ceq $project -and $config.volumes.database.name -ceq "${project}_database" -and @($config.services.api.ports | Where-Object { $_.published -cne '5480' -or $_.host_ip -cnotmatch '^127\.0\.0\.[12]$' }).Count -eq 0 -and $config.services.api.image -ceq 'kerass-api:mantenimiento-prueba')
        Confirm-Case 'el certificado compartido, solo en lectura' (@($config.services.PSObject.Properties | ForEach-Object { if ($_.Value.PSObject.Properties['volumes']) { $_.Value.volumes } } | Where-Object { $_.source -ceq 'certificates' -and -not ($_.PSObject.Properties['read_only'] -and $_.read_only) }).Count -eq 0)
        if ($script:Failed) { throw 'Hay fallos: no se arranca nada.' }
        Confirm-Case 'sin contenedores: NO DISPONIBLE' ((Get-Status) -eq 1 -and $script:Said -match 'PostgreSQL: No se ha creado')

        $started = $true
        [void](Invoke-Docker ($compose + @('build', '--quiet', 'api')) -Seconds 600)
        [void](Use-Docker ($compose + @('up', '-d', '--no-build')))
        for ($try = 0; (Get-HttpResult "$url/health/ready") -cne '200' -and $try -lt 60; $try++) { Start-Sleep -Milliseconds 500 }

        Write-Host 'En marcha'
        Confirm-Case 'CORRECTO, y avisa de la migración pendiente' ((Get-Status) -eq 3 -and $script:Said -match 'Servicio: CORRECTO, con avisos' -and $script:Said -match 'sin aplicar: 1\.' -and $script:Said -match 'health/ready responden')
        Confirm-Case 'certificado que no vale para esa dirección' ((Get-Status 'https://127.0.0.2:5480') -eq 1 -and $script:Said -match 'no conf.a en su certificado' -and $script:Said -match 'Certificado: Windows no conf')
        Confirm-Case 'nadie responde en la dirección' ((Get-Status 'https://127.0.0.1:5483') -eq 1 -and $script:Said -match 'health/live no responde')
        [void](Use-Docker @('pause', "$project-db-1"))
        try { $code = Get-Status } finally { [void](Use-Docker @('unpause', "$project-db-1")) }
        Confirm-Case 'base congelada: NO DISPONIBLE, y se ve que la API sigue viva' ($code -eq 1 -and $script:Said -match 'PostgreSQL: Congelada' -and $script:Said -match 'health/ready no')

        Write-Host 'Vuelve sola tras una avería'
        $migrate = Get-Started 'migrate'; $db = Get-Started 'db'
        [void](Invoke-Docker @('exec', "$project-db-1", 'pg_ctl', 'stop', '-m', 'immediate', '-D', '/var/lib/postgresql/18/docker'))
        for ($try = 0; $try -lt 60; $try++) { Start-Sleep -Milliseconds 500; if ((Get-Started 'db') -cne $db -and (Get-HttpResult "$url/health/ready") -ceq '200') { break } }
        Confirm-Case 'la base cae y vuelve, y la API la encuentra' ((Get-Started 'db') -cne $db -and (Get-Status) -eq 3)
        Confirm-Case 'sin aplicar migraciones' ((Get-Started 'migrate') -ceq $migrate -and (Invoke-Sql 'SELECT max(name) FROM schema_migrations') -ceq '0005_itsm_pause.sql')

        Write-Host 'Parada y arranque'
        [void](Invoke-Sql "INSERT INTO organizations (name) VALUES ('Ficticia')")
        [void](Use-Docker @('stop', "$project-db-1"))
        Confirm-Case 'base detenida con la API en marcha: NO DISPONIBLE' ((Get-Status) -eq 1 -and $script:Said -match 'PostgreSQL: Detenida')
        Confirm-Case 'se detiene todo' ((Switch-Service 'Stop') -eq 0 -and (Get-Status) -eq 2 -and $script:Said -match 'Servicio: DETENIDO')
        Start-Sleep -Seconds 3
        Confirm-Case 'detenido a mano, no vuelve solo' ((Get-Status) -eq 2)
        Confirm-Case 'arranca los mismos contenedores, con sus datos y sin migrar' ((Switch-Service 'Start') -eq 0 -and (Get-Status) -eq 3 -and (Invoke-Sql "SELECT count(*) || ' ' || (SELECT max(name) FROM schema_migrations) FROM organizations") -ceq '1 0005_itsm_pause.sql' -and (Get-Started 'migrate') -ceq $migrate)
        Confirm-Case 'el envío de tickets no se ha activado' ((Use-Docker @('logs', "$project-api-1")) -notmatch 'Itsm|LEVIAIR')
    }
}
catch { $script:Failed++; Write-Host "  MAL   la prueba se ha cortado: $($_.Exception.Message) (línea $($_.InvocationInfo.ScriptLineNumber))" -ForegroundColor Red }
finally {
    if ($started) {
        # Sin -v: el único volumen propio se retira por su nombre, y el certificado compartido se queda.
        [void](Invoke-Docker ($compose + @('down', '--remove-orphans')))
        [void](Invoke-Docker @('volume', 'rm', "${project}_database"))
        Confirm-Case 'no queda nada de la prueba y lo demás sigue igual' ((@(Get-Own container) + @(Get-Own volume) + @(Get-Own network)).Count -eq 0 -and (Get-Foreign) -ceq $foreign)
    }
    [IO.Directory]::Delete($work, $true)
}
$script:Said = ''
Confirm-Case 'las tareas de Windows son las mismas' ((@(Get-ScheduledTask | ForEach-Object { $_.TaskPath + $_.TaskName } | Sort-Object) -join '|') -ceq $tasksBefore)
Write-Host "Resultado: $($script:Passed) bien, $($script:Failed) mal."
exit [int]($script:Failed -gt 0)
