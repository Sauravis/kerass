#Requires -Version 5.1
<#
.SYNOPSIS
    Prueba el envío de informes del agente contra una API de KERASS con una base vacía, que se retira al terminar.
.DESCRIPTION
    Los informes son los ejemplos ficticios de contracts\examples, con identificadores y fechas nuevos. No ejecuta el
    diagnóstico, no usa la base real ni la identidad de este equipo, y no conoce LEVIAIR.
    Antes de arrancar nada comprueba el aislamiento. No inicia Docker Desktop, no descarga nada y solo retira lo suyo.

    Sin -TrustedCertificate todo es desechable, también el certificado. Windows no confía en él, así que solo se
    comprueban el aislamiento, el arranque y que el agente se niega a enviar.
.PARAMETER TrustedCertificate
    Prueba completa. Usa en solo lectura el certificado de desarrollo de KERASS, que Windows ya reconoce.
.PARAMETER CheckOnly
    Comprueba el aislamiento y termina sin arrancar ningún contenedor.
#>
[CmdletBinding()]
param([switch]$TrustedCertificate, [switch]$CheckOnly)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$repository = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$agentRoot = Join-Path $repository 'agent'
foreach ($name in 'Queue', 'Server') { Import-Module (Join-Path $agentRoot "src\Kerass.$name.psm1") -Force }
$project = 'kerass-envio-prueba'
$compose = @('compose', '--progress', 'quiet', '-f', (Join-Path $PSScriptRoot 'compose.delivery.yaml'))
if ($TrustedCertificate) { $compose += '-f', (Join-Path $PSScriptRoot 'compose.delivery-trusted.yaml') }
$work = Join-Path ([IO.Path]::GetTempPath()) "$project-$([guid]::NewGuid().ToString('N'))"
$api = 'https://127.0.0.1:5460'
$secretPattern = 'kerass_(agent|enroll)_[A-Za-z0-9_-]{20,}'
$script:Outputs = @(); $script:Secrets = @(); $script:Passed = 0; $script:Failed = 0
$started = $false; $job = $null; $before = $null

function Confirm-Case {
    param([string]$Name, [bool]$Good)
    if ($Good) { $script:Passed++; Write-Host "  bien  $Name" -ForegroundColor Green }
    else { $script:Failed++; Write-Host "  MAL   $Name" -ForegroundColor Red }
}
function Invoke-Docker {
    param([string[]]$Order)
    # PowerShell 5.1 pierde las comillas dobles al llamar a un programa si no se protegen.
    # PowerShell 7 protege las comillas por su cuenta: así las dos versiones pasan lo mismo.
    $PSNativeCommandArgumentPassing = 'Legacy'
    $safe = @($Order | ForEach-Object { $_.Replace('"', '\"') })
    $output = & docker @safe
    if ($LASTEXITCODE -ne 0) { throw "Ha fallado 'docker $($Order[0])'." }
    @($output | Where-Object { $_ })
}
function Get-Own { param([string]$Kind) $all = if ($Kind -eq 'container') { @('-a') } else { @() }; Invoke-Docker (@($Kind, 'ls') + $all + @('-q', '--filter', "label=com.docker.compose.project=$project")) }
function Get-Foreign {
    # Todo lo que ya existe y no es de esta prueba. Los contenedores, con el estado, la hora de arranque y sus reinicios automáticos.
    $ids = @(Invoke-Docker @('container', 'ls', '-aq', '--no-trunc'))
    $lines = @(if ($ids) { Invoke-Docker (@('inspect', '-f', '{{index .Config.Labels "com.docker.compose.project"}}|{{.Id}}|{{.Name}}|{{.State.Status}}|{{range $k, $v := .NetworkSettings.Networks}}{{$k}},{{end}}|{{.State.StartedAt}}|{{.RestartCount}}') + $ids) })
    $lines += Invoke-Docker @('network', 'ls', '--no-trunc', '--format', '{{.Label "com.docker.compose.project"}}|red|{{.ID}}|{{.Name}}')
    $lines += Invoke-Docker @('volume', 'ls', '--format', '{{.Label "com.docker.compose.project"}}|volumen|{{.Name}}')
    @($lines | Where-Object { -not $_.StartsWith("$project|") } | Sort-Object)
}
function Compare-Foreign {
    # Devuelve las diferencias. Solo acepta que Docker haya reiniciado por su cuenta un contenedor ajeno que ha terminado:
    # es el mismo, sigue en marcha, no cambia nada más y su contador ha subido. Una orden de arranque o reinicio lo pone a cero.
    param([string[]]$Before, [string[]]$After)
    $pattern = '^(.+\|running\|[^|]*)\|[^|]+\|(\d+)$'
    $restarts = @{}
    foreach ($line in $Before) { if ($line -cmatch $pattern) { $restarts[$Matches[1]] = [int]$Matches[2] } }
    $accepted = @(foreach ($line in $After) { if ($line -cmatch $pattern -and $restarts.ContainsKey($Matches[1]) -and [int]$Matches[2] -gt $restarts[$Matches[1]]) { $Matches[1] } })
    foreach ($one in $accepted) { Write-Host "  aviso Docker ha reiniciado por su cuenta un contenedor ajeno: $($one.Split('|')[2].TrimStart('/'))" -ForegroundColor Yellow }
    @(Compare-Object $Before $After | Where-Object { -not ($_.InputObject -cmatch $pattern -and $accepted -ccontains $Matches[1]) } | ForEach-Object { "$($_.SideIndicator) $($_.InputObject)" })
}
function Test-Isolation {
    $config = (Invoke-Docker ($compose + @('--profile', 'admin', 'config', '--format', 'json'))) -join "`n" | ConvertFrom-Json
    $services = @($config.services.PSObject.Properties | ForEach-Object { $_.Value })
    $volumes = @($config.volumes.PSObject.Properties | ForEach-Object { $_.Value.name })
    $allowed = if ($TrustedCertificate) { 'kerass_certificates' } else { "${project}_certificates" }
    Confirm-Case "el proyecto se llama $project" ($config.name -ceq $project)
    Confirm-Case "un solo volumen: $allowed" (($volumes -join ',') -ceq $allowed)
    Confirm-Case 'las redes son suyas, y la de la base no tiene salida' (@($config.networks.PSObject.Properties | Where-Object { $_.Value.name -cne "${project}_$($_.Name)" -or $_.Value.PSObject.Properties['external'] }).Count -eq 0 -and $config.networks.data.internal)
    $mounts = @(foreach ($service in $services) { if ($service.PSObject.Properties['volumes']) { foreach ($mount in $service.volumes) {
                    [pscustomobject]@{ Image = $service.image; Type = $mount.type; Source = $mount.source; ReadOnly = [bool]($mount.PSObject.Properties['read_only'] -and $mount.read_only) } } } })
    $writable = @($mounts | Where-Object { -not $_.ReadOnly })
    Confirm-Case 'solo escribe en su certificado, y nunca en el compartido' ($writable.Count -eq [int](-not $TrustedCertificate) -and @($writable | Where-Object { $_.Image -cne 'kerass-certificate:dev' -or $_.Type -ne 'volume' }).Count -eq 0)
    $deploy = Join-Path $repository 'deploy'
    Confirm-Case 'solo lee archivos de la carpeta deploy, sin .env ni el control de Docker' (@($mounts | Where-Object { $_.Type -eq 'bind' -and (-not $_.Source.StartsWith("$deploy\", [StringComparison]::OrdinalIgnoreCase) -or $_.Source -match '\.env|docker\.sock') }).Count -eq 0)
    $databases = @($services | Where-Object { $_.PSObject.Properties['tmpfs'] -and ($_.tmpfs -join ' ') -match 'postgresql:uid=999,gid=999,mode=0700' })
    Confirm-Case 'la base vive en memoria' ($databases.Count -eq 1)
    $ports = @($services | ForEach-Object { if ($_.PSObject.Properties['ports']) { $_.ports } })
    Confirm-Case 'solo publica puertos en este equipo' ($ports.Count -gt 0 -and @($ports | Where-Object { $_.host_ip -cnotin '127.0.0.1', '127.0.0.2' }).Count -eq 0)
    $text = ($services | ForEach-Object { ConvertTo-Json $_ -Depth 8 }) -join "`n"
    Confirm-Case 'no menciona LEVIAIR ni configura tickets' ($text -notmatch 'leviair|Itsm')
    Confirm-Case 'no descarga ni compila imágenes, y nada arranca solo' (@($services | Where-Object { $_.pull_policy -cne 'never' -or $_.restart -cne 'no' }).Count -eq 0)
    $busy = @([Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners() | Where-Object { $_.Port -ge 5460 -and $_.Port -le 5469 })
    Confirm-Case 'los puertos están libres' ($busy.Count -eq 0)
    $names = @(Get-Own container) + @(Get-Own volume) + @(Get-Own network)
    Confirm-Case 'no quedan restos de otra prueba' ($names.Count -eq 0)
}
function Invoke-Admin {
    # Con terminal simulada: 'device enroll' se niega a escribir el código en un archivo.
    param([string[]]$Order)
    $output = & docker @compose run --rm -T=false --interactive=false --no-deps admin @Order
    if ($LASTEXITCODE -ne 0) { throw "La orden de administración '$($Order[0]) $($Order[1])' ha fallado." }
    $output -join "`n"
}
function Invoke-Sql { param([string]$Sql) ((Invoke-Docker ($compose + @('exec', '-T', 'db', 'psql', '-U', 'postgres', '-d', 'kerass', '-tA', '-v', 'ON_ERROR_STOP=1', '-c', $Sql))) -join '').Trim() }
function Get-Id { param([string]$Text) [regex]::Match($Text, '[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}').Value }
function Wait-Api {
    for ($try = 0; $try -lt 60; $try++) {
        $state = (Invoke-Docker ($compose + @('logs', '--no-color', '--since', $script:ApiSince, 'api'))) -join "`n"
        if ($state -match 'Application started|Now listening') { return }
        Start-Sleep -Milliseconds 500
    }
    throw 'La API de prueba no responde.'
}
function Invoke-Script {
    # El script real, en otro proceso.
    param([string]$Order)
    $output = (& (Get-Process -Id $PID).Path -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "$Order; exit `$LASTEXITCODE") -join "`n"
    $exit = $LASTEXITCODE
    $script:Outputs += $output
    [pscustomobject]@{ Exit = $exit; Output = $output }
}
function Send-Queue { param([string]$Folder, [switch]$Now) Invoke-Script "& '$agentRoot\Send-KerassReport.ps1' -DataDirectory '$Folder' -Verbose $(if ($Now) { '-Now' })" }
function Register-Device {
    # Con -FromFile, el código va en un archivo, como lo haría el instalador del agente.
    param([string]$Folder, [string]$Device, [string]$Options = '', [switch]$FromFile)
    $code = [regex]::Match((Invoke-Admin @('device', 'enroll', '--organization', $organization, '--device', $Device)), 'kerass_enroll_[A-Za-z0-9_-]{43}').Value
    if (-not $code) { throw 'No se ha obtenido el código de alta.' }
    $script:Secrets += $code
    $path = Join-Path $work "$([guid]::NewGuid().ToString('N')).key"
    if ($FromFile) { [IO.File]::WriteAllText($path, $code); $run = Invoke-Script "& '$agentRoot\Register-KerassAgent.ps1' -Server '$api' -DataDirectory '$Folder' -CodePath '$path' $Options"; $script:CodeGone = -not [IO.File]::Exists($path) }
    else {
        $env:KERASS_PRUEBA_CODIGO = $code
        try { $run = Invoke-Script "`$c = ConvertTo-SecureString `$env:KERASS_PRUEBA_CODIGO -AsPlainText -Force; & '$agentRoot\Register-KerassAgent.ps1' -Server '$api' -DataDirectory '$Folder' -Code `$c $Options" }
        finally { $env:KERASS_PRUEBA_CODIGO = $null }
    }
    if ($run.Exit -eq 0) { $script:Secrets += (New-Object Net.NetworkCredential('', (Import-KerassCredential -Directory $Folder -InstallationId (Get-Installation $Folder)).Credential)).Password }
    $run
}
function New-Folder { param([string]$Copy) $path = Join-Path $work ([guid]::NewGuid().ToString('N')); [void][IO.Directory]::CreateDirectory($path); if ($Copy) { [IO.File]::Copy("$Copy\installation.json", "$path\installation.json") }; $path }
function Get-Installation { param([string]$Folder) ([IO.File]::ReadAllText((Join-Path $Folder 'installation.json')) | ConvertFrom-Json).installation_id }
function Add-Report {
    # Un ejemplo ficticio, con identificador y hora nuevos. Devuelve el identificador y su hash.
    param([string]$Folder, [string]$Example = 'report-ok', [double]$Minutes = 0, [string]$Id = ([guid]::NewGuid().ToString()), [scriptblock]$Change = { param($Text) $Text })
    $time = [datetime]::UtcNow.AddMinutes(-$Minutes)
    $text = [IO.File]::ReadAllText((Join-Path $repository "contracts\examples\$Example.json"))
    $text = $text -replace '("report_id":\s*")[^"]+', "`${1}$Id" -replace '("installation_id":\s*")[^"]+', "`${1}$(Get-Installation $Folder)" -replace '("collected_at":\s*")[^"]+', "`${1}$($time.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'"))"
    $text = & $Change $text
    [void][IO.Directory]::CreateDirectory((Join-Path $Folder 'reports'))
    $path = Join-Path $Folder "reports\report-$($time.ToString("yyyyMMdd'T'HHmmss'Z'"))-$($Id.Substring(0, 8)).json"
    [IO.File]::WriteAllText($path, $text)
    Add-KerassQueuedReport -Directory $Folder -Path $path
    [pscustomobject]@{ Id = $Id; Hash = (Get-FileHash $path -Algorithm SHA256).Hash.ToLowerInvariant() }
}
function Get-Saved { param([string]$Id) Invoke-Sql "SELECT count(*) || ':' || coalesce(max(encode(content_hash, 'hex')), '') FROM reports WHERE report_id = '$Id'" }
function Get-Rejected { param([string]$Folder) @(Get-ChildItem (Join-Path $Folder 'rejected') -Name -ErrorAction SilentlyContinue | ForEach-Object { $_.Split('.')[1] }) -join ',' }
function Get-Total { Invoke-Sql 'SELECT count(*) FROM reports' }

try {
    Write-Host 'Aislamiento'
    Test-Isolation
    if ($script:Failed -gt 0) { throw 'El entorno no está aislado. No se ha arrancado nada.' }
    if ($CheckOnly) { return }

    $before = Get-Foreign
    [void][IO.Directory]::CreateDirectory($work)
    $script:ApiSince = [datetime]::UtcNow.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
    $started = $true
    & docker @compose up -d --no-build
    if ($LASTEXITCODE -ne 0) { throw 'El entorno no ha arrancado.' }
    Wait-Api
    $used = @(Invoke-Docker (@('inspect', '-f', '{{range .Mounts}}{{if eq .Type "volume"}}{{.Name}}{{if .RW}}:rw{{end}} {{end}}{{end}}{{range $k, $v := .NetworkSettings.Networks}}red={{$k}} {{end}}') + @(Get-Own container))) -join ' ' -split '\s+' | Where-Object { $_ } | Sort-Object -Unique
    $expected = @("red=${project}_data", "red=${project}_default") + $(if ($TrustedCertificate) { 'kerass_certificates' } else { "${project}_certificates", "${project}_certificates:rw", 'red=none' })
    Confirm-Case 'en marcha, solo usa sus redes y el certificado previsto' (($used -join ',') -ceq (($expected | Sort-Object -Unique) -join ','))
    Confirm-Case 'la base está vacía' ((Invoke-Sql 'SELECT (SELECT count(*) FROM organizations) + (SELECT count(*) FROM devices) + (SELECT count(*) FROM reports)') -eq '0')

    if (-not $TrustedCertificate) {
        Write-Host 'Servidor en el que Windows no confía'
        $folder = New-Folder
        $installation = [guid]::NewGuid().ToString()
        [IO.File]::WriteAllText((Join-Path $folder 'installation.json'), "{`"installation_id`":`"$installation`"}")
        $invented = 'kerass_agent_' + ('A' * 43); $script:Secrets += $invented
        Save-KerassCredential -Directory $folder -Server $api -InstallationId $installation -Credential (ConvertTo-SecureString $invented -AsPlainText -Force)
        [void](Add-Report $folder)
        $run = Send-Queue $folder
        Confirm-Case 'el agente no envía nada y conserva el informe' ($run.Exit -eq 1 -and $run.Output -match 'no confía en el certificado' -and (Get-KerassQueueCount $folder) -eq 1)
        $logs = (Invoke-Docker ($compose + @('logs', '--no-color', 'api'))) -join "`n"
        Confirm-Case 'la API no ha recibido ningún informe' ($logs -notmatch 'Informe: resultado' -and (Get-Total) -eq '0')
        return
    }

    $organization = Get-Id (Invoke-Admin @('organization', 'create', '--name', 'Ficticia'))
    $one, $two = foreach ($alias in 'Puesto 1', 'Puesto 2') { Get-Id (Invoke-Admin @('device', 'create', '--organization', $organization, '--alias', $alias)) }
    $folder = New-Folder; $other = New-Folder
    if ((Register-Device $folder $one).Exit -ne 0 -or (Register-Device $other $two -FromFile).Exit -ne 0) { throw 'El alta ha fallado.' }
    Confirm-Case 'alta con el código en un archivo, que desaparece' $script:CodeGone

    Write-Host 'Entrega'
    $first = Add-Report $folder -Minutes 30
    $run = Send-Queue $folder
    Confirm-Case 'el informe llega, y se guarda idéntico' ($run.Exit -eq 0 -and $run.Output -match 'entregados: 1' -and (Get-Saved $first.Id) -ceq "1:$($first.Hash)" -and (Get-KerassQueueCount $folder) -eq 0)
    $name = @(Get-ChildItem (Join-Path $folder 'reports'))[0].FullName
    Add-KerassQueuedReport -Directory $folder -Path $name
    $run = Send-Queue $folder
    Confirm-Case 'enviarlo otra vez no lo duplica' ($run.Exit -eq 0 -and $run.Output -match 'ya los tenía el servidor: 1' -and (Get-Saved $first.Id) -ceq "1:$($first.Hash)")
    [void](Add-Report $folder -Minutes 29 -Id $first.Id)
    [void](Add-Report $folder -Minutes 28 -Change { param($Text) $Text.Replace('"schema_version"', '"extra": 1, "schema_version"') })
    [void](Add-Report $folder -Minutes 27 -Change { param($Text) $Text.Replace('"1.0"', '"9.0"') })
    $good = Add-Report $folder -Minutes 26
    $run = Send-Queue $folder
    Confirm-Case 'aparta los que nunca se aceptarán y entrega el resto' ($run.Exit -eq 1 -and (Get-Rejected $folder) -ceq "report_conflict,report_invalid,version_not_supported" -and (Get-Saved $good.Id) -ceq "1:$($good.Hash)" -and (Get-Saved $first.Id) -ceq "1:$($first.Hash)")

    Write-Host 'Orden e incidencias'
    [void](Add-Report $other 'report-problems' -Minutes 120); $current = Add-Report $other -Minutes 60
    $run = Send-Queue $other
    Confirm-Case 'un informe atrasado con averías no abre incidencias ni cambia el estado' ($run.Exit -eq 0 -and (Invoke-Sql "SELECT (SELECT count(*) FROM incidents) || ':' || last_report_id FROM device_status WHERE device_id = '$two'") -ceq "0:$($current.Id)")
    [void](Add-Report $other 'report-problems' -Minutes 1)
    $run = Send-Queue $other
    Confirm-Case 'el actual sí las abre, y sin tickets' ($run.Exit -eq 0 -and [int](Invoke-Sql "SELECT count(*) FROM incidents WHERE device_id = '$two' AND resolved_at IS NULL") -gt 0 -and (Invoke-Sql 'SELECT count(*) FROM tickets') -eq '0')

    Write-Host 'Averías y recuperación'
    $waiting = 3..1 | ForEach-Object { Add-Report $folder -Minutes $_ }
    $total = [int](Get-Total)
    [void](Invoke-Docker ($compose + @('pause', 'db')))
    try { $run = Send-Queue $folder; $again = Send-Queue $folder -Now; $quiet = Send-Queue $folder } finally { [void](Invoke-Docker ($compose + @('unpause', 'db'))) }
    Confirm-Case 'con la base parada (503) conserva todo y espera' ($run.Exit -eq 1 -and $again.Exit -eq 1 -and $run.Output -match 'no está disponible' -and $quiet.Output -match 'Faltan' -and (Get-KerassQueueCount $folder) -eq 3 -and -not ((Get-Rejected $folder) -match 'busy|unavailable'))
    [void](Invoke-Docker ($compose + @('stop', 'api')))
    $run = Send-Queue $folder -Now
    Confirm-Case 'con el servidor apagado también' ($run.Exit -eq 1 -and $run.Output -match 'No se puede conectar' -and (Get-KerassQueueCount $folder) -eq 3)
    $script:ApiSince = [datetime]::UtcNow.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
    [void](Invoke-Docker ($compose + @('start', 'api')))
    Wait-Api
    $run = Send-Queue $folder -Now
    Confirm-Case 'al volver llegan todos, una sola vez' ($run.Exit -eq 0 -and (Get-KerassQueueCount $folder) -eq 0 -and [int](Get-Total) -eq $total + 3 -and @($waiting | Where-Object { (Get-Saved $_.Id) -cne "1:$($_.Hash)" }).Count -eq 0)

    # Un intermediario que deja llegar la petición y corta justo cuando el servidor contesta. No descifra nada:
    # en TLS 1.2, los datos de la aplicación van en registros de tipo 23.
    $job = Start-Job -ScriptBlock {
        $listener = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, 5469)
        $listener.Start(); 'listo'
        $client = $listener.AcceptTcpClient(); $server = New-Object Net.Sockets.TcpClient('127.0.0.1', 5460)
        $from = $client.GetStream(); $to = $server.GetStream(); $buffer = New-Object byte[] 65536
        [void]$from.CopyToAsync($to)
        function Read-Exactly { param($Count) $done = 0; while ($done -lt $Count) { $n = $to.Read($buffer, $done, $Count - $done); if ($n -eq 0) { return $false }; $done += $n }; $true }
        while (Read-Exactly 5) {
            if ($buffer[0] -eq 23) { 'respuesta cortada'; break }
            $size = $buffer[3] * 256 + $buffer[4]
            $from.Write($buffer, 0, 5)
            if (-not (Read-Exactly $size)) { break }
            $from.Write($buffer, 0, $size)
        }
        $client.Close(); $server.Close(); $listener.Stop()
    }
    for ($try = 0; $try -lt 100 -and @(Receive-Job $job -Keep) -notcontains 'listo'; $try++) { Start-Sleep -Milliseconds 100 }
    $access = Import-KerassCredential -Directory $folder -InstallationId (Get-Installation $folder)
    function New-Route {
        # La misma instalación y credencial, con otra dirección y su propia cola.
        param([string]$Server)
        $path = New-Folder -Copy $folder
        Save-KerassCredential -Directory $path -Server $Server -InstallationId (Get-Installation $folder) -Credential $access.Credential
        $path
    }
    $lost = New-Route 'https://127.0.0.1:5469'
    $report = Add-Report $lost
    $run = Send-Queue $lost
    [void](Wait-Job $job -Timeout 10)
    Confirm-Case 'respuesta perdida: el servidor lo tiene y el agente lo conserva' (@(Receive-Job $job -Keep) -contains 'respuesta cortada' -and $run.Exit -eq 1 -and $run.Output -match 'no ha contestado' -and (Get-KerassQueueCount $lost) -eq 1 -and (Get-Saved $report.Id) -ceq "1:$($report.Hash)")
    $retry = New-Route $api
    Add-KerassQueuedReport -Directory $retry -Path @(Get-ChildItem (Join-Path $lost 'queue'))[0].FullName
    $run = Send-Queue $retry
    Confirm-Case 'al repetirlo no se duplica' ($run.Exit -eq 0 -and $run.Output -match 'ya los tenía el servidor: 1' -and (Get-Saved $report.Id) -ceq "1:$($report.Hash)")

    Write-Host 'Servidores que no responden como KERASS'
    $total = Get-Total
    $cases = @(
        @('https://127.0.0.2:5460', 'certificado de otra dirección', 'no confía en el certificado'), @('https://127.0.0.1:5462', 'redirección', 'no es la de un servidor KERASS')
        @('https://127.0.0.1:5463', '202 desconocido', 'no es la de un servidor KERASS'), @('https://127.0.0.1:5464', '202 demasiado grande', 'no ha contestado')
        @('https://127.0.0.1:5465', 'error que repite la credencial', 'ha tenido un problema'), @('https://127.0.0.1:5466', 'conexión cortada', 'no ha contestado')
        @('https://127.0.0.1:5467', '422 de otro programa', 'no es la de un servidor KERASS'), @('https://127.0.0.1:5468', '503 que pide 45 minutos', 'intento en 4[56] minutos')
    )
    foreach ($case in $cases) {
        $path = New-Route $case[0]
        [void](Add-Report $path)
        $run = Send-Queue $path
        Confirm-Case "$($case[1]): conserva el informe" ($run.Exit -eq 1 -and $run.Output -match $case[2] -and (Get-KerassQueueCount $path) -eq 1 -and -not (Get-Rejected $path))
    }
    Confirm-Case 'ninguno de esos informes ha llegado a la API' ((Get-Total) -eq $total)

    Write-Host 'Revocación'
    [void](Invoke-Admin @('device', 'revoke', '--organization', $organization, '--device', $one))
    $report = Add-Report $folder
    $run = Send-Queue $folder
    Confirm-Case 'con la credencial revocada conserva el informe y pide revisar el alta' ($run.Exit -eq 1 -and $run.Output -match 'no reconoce la credencial.*-Replace.*intento en 3[01] minutos' -and (Get-KerassQueueCount $folder) -eq 1 -and (Get-Saved $report.Id) -ceq '0:')
    $run = Register-Device $folder $one '-Replace'
    $sent = Send-Queue $folder
    Confirm-Case 'tras repetir el alta llega sin esperar' ($run.Exit -eq 0 -and $sent.Exit -eq 0 -and (Get-Saved $report.Id) -ceq "1:$($report.Hash)")

    Write-Host 'Ronda automática'
    # El agente de verdad, salvo el diagnóstico: pone en la cola un ejemplo ficticio ya preparado. Así no sale nada de este equipo.
    $copy = Join-Path $work 'agente'
    foreach ($name in 'src', 'config') { [void][IO.Directory]::CreateDirectory("$copy\$name"); Get-ChildItem "$agentRoot\$name" -File | ForEach-Object { [IO.File]::Copy($_.FullName, "$copy\$name\$($_.Name)") } }
    foreach ($name in 'Invoke-KerassRound.ps1', 'Send-KerassReport.ps1') { [IO.File]::Copy("$agentRoot\$name", "$copy\$name") }
    [IO.File]::WriteAllText("$copy\Invoke-KerassAgent.ps1", 'param([string]$DataDirectory, [string]$ConfigPath, [switch]$Queue) $one = @(Get-ChildItem "$DataDirectory\preparados")[0]; [void][IO.Directory]::CreateDirectory("$DataDirectory\queue"); [IO.File]::Move($one.FullName, "$DataDirectory\queue\$($one.Name)")')
    function Invoke-Round {
        $script:Outputs += (& (Get-Process -Id $PID).Path -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$copy\Invoke-KerassRound.ps1" -DataDirectory $folder) -join "`n"
        [pscustomobject]@{ Exit = $LASTEXITCODE; Log = @([IO.File]::ReadAllLines("$folder\agent.log"))[-1] }
    }
    function Add-Prepared { $one = Add-Report $folder; [void][IO.Directory]::CreateDirectory("$folder\preparados"); $file = @(Get-ChildItem "$folder\queue" -Filter "*$($one.Id.Substring(0, 8)).json")[0]; [IO.File]::Move($file.FullName, "$folder\preparados\$($file.Name)"); $one }
    $report = Add-Prepared
    $run = Invoke-Round
    Confirm-Case 'diagnostica, entrega y lo anota' ($run.Exit -eq 0 -and $run.Log -match ' ronda correcta diagnostico=correcto envio=none enviados=1 apartados=0 pendientes=0 ' -and (Get-Saved $report.Id) -ceq "1:$($report.Hash)")
    [void](Invoke-Docker ($compose + @('stop', 'api')))
    $report = Add-Prepared
    $run = Invoke-Round
    Confirm-Case 'sin servidor, conserva el informe' ($run.Exit -eq 1 -and $run.Log -match ' envio=unreachable enviados=0 apartados=0 pendientes=1 ')
    $script:ApiSince = [datetime]::UtcNow.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
    [void](Invoke-Docker ($compose + @('start', 'api')))
    Wait-Api
    $sent = Send-Queue $folder -Now
    Confirm-Case 'al volver, llega una sola vez' ($sent.Exit -eq 0 -and (Get-Saved $report.Id) -ceq "1:$($report.Hash)")

    Write-Host 'Límite de peticiones y privacidad'
    1..62 | ForEach-Object { [void](Add-Report $other -Minutes (200 + $_)) }
    $run = Send-Queue $other; $rest = Get-KerassQueueCount $other
    $limited = Send-Queue $other
    Confirm-Case 'envía 50 por ronda y, si el servidor pide esperar (429), conserva el resto' ($run.Exit -eq 0 -and $rest -eq 12 -and $limited.Exit -eq 1 -and $limited.Output -match 'demasiadas peticiones' -and (Get-KerassQueueCount $other) -gt 0)
    Confirm-Case 'no se ha creado ningún ticket' ((Invoke-Sql 'SELECT count(*) FROM tickets') -eq '0')
    Confirm-Case "ningún mensaje del agente contiene un secreto ($($script:Outputs.Count) ejecuciones)" (@($script:Outputs | Where-Object { $_ -match $secretPattern }).Count -eq 0)
    # cmd une las dos salidas: en PowerShell 5.1, redirigir los errores de un programa los convierte en excepciones.
    $logs = (& cmd /c "docker compose -f `"$PSScriptRoot\compose.delivery.yaml`" -f `"$PSScriptRoot\compose.delivery-trusted.yaml`" logs --no-color 2>&1") -join "`n"
    Confirm-Case 'los registros de los servidores tampoco' ($logs -match 'Informe: resultado accepted' -and $logs -notmatch $secretPattern)
    $disk = (Get-ChildItem $work -Recurse -File | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join "`n"
    Confirm-Case "ningún secreto en claro en las carpetas del agente ($($script:Secrets.Count) buscados)" ($disk -notmatch $secretPattern -and @($script:Secrets | Where-Object { $disk.Contains($_) }).Count -eq 0)
}
catch {
    $script:Failed++
    Write-Host "La prueba no ha terminado: $($_.Exception.Message) (línea $($_.InvocationInfo.ScriptLineNumber))" -ForegroundColor Red
}
finally {
    if ($job) { Remove-Job $job -Force }
    if (Test-Path -LiteralPath $work) { [IO.Directory]::Delete($work, $true) }
    if ($started) {
        # Sin -v. El único volumen propio se retira por su nombre: así nunca se borra el certificado compartido.
        & docker @compose --profile admin down
        if (-not $TrustedCertificate -and @(Get-Own volume) -ccontains "${project}_certificates") { [void](Invoke-Docker @('volume', 'rm', "${project}_certificates")) }
        Confirm-Case 'no queda nada de la prueba' ((@(Get-Own container) + @(Get-Own volume) + @(Get-Own network)).Count -eq 0)
        $changes = @(Compare-Foreign $before (Get-Foreign))
        Confirm-Case 'los demás contenedores, redes y volúmenes siguen igual' ($changes.Count -eq 0)
        $changes | ForEach-Object { Write-Host "        $_" }
    }
    Write-Host "Total: $script:Passed correctas, $script:Failed fallidas"
    # Aquí y no fuera: las comprobaciones cortas salen antes con return.
    if ($script:Failed -gt 0) { exit 1 }
}
exit 0
