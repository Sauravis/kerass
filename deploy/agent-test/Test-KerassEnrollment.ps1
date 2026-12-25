#Requires -Version 5.1
<#
.SYNOPSIS
    Prueba el alta del agente contra una API de KERASS con una base vacía, que se retira al terminar.
.DESCRIPTION
    No usa la base real, la identidad de este equipo ni LEVIAIR, y no envía ningún informe del agente.
    Necesita Docker, las imágenes ya compiladas y el certificado en el que Windows ya confía. No descarga nada.
.PARAMETER Keep
    No retira los contenedores al terminar, para poder examinarlos.
#>
[CmdletBinding()]
param([switch]$Keep)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$agentRoot = Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'agent'
Import-Module (Join-Path $agentRoot 'src\Kerass.Server.psm1') -Force
$compose = 'compose', '--progress', 'quiet', '-f', (Join-Path $PSScriptRoot 'compose.yaml')
$work = Join-Path ([IO.Path]::GetTempPath()) "kerass-agent-prueba-$([guid]::NewGuid().ToString('N'))"
$api = 'https://127.0.0.1:5444'; $api2 = 'https://127.0.0.1:5445'
$secretPattern = 'kerass_(agent|enroll)_[A-Za-z0-9_-]{20,}'
$script:Outputs = @(); $script:Secrets = @(); $script:Passed = 0; $script:Failed = 0
$job = $null; $slowJob = $null

function Confirm-Case {
    param([string]$Name, [bool]$Good)
    if ($Good) { $script:Passed++; Write-Host "  bien  $Name" -ForegroundColor Green }
    else { $script:Failed++; Write-Host "  MAL   $Name" -ForegroundColor Red }
}
function Invoke-Admin {
    # Con terminal simulada: 'device enroll' se niega a escribir el código en un archivo.
    param([string[]]$Order)
    $output = & docker @compose run --rm -T=false --interactive=false --no-deps admin @Order
    if ($LASTEXITCODE -ne 0) { throw "La orden de administración '$($Order[0]) $($Order[1])' ha fallado." }
    $output -join "`n"
}
function Invoke-Sql { param([string]$Sql) $value = & docker @compose exec -T db psql -U postgres -d kerass -tA -v ON_ERROR_STOP=1 -c $Sql; if ($LASTEXITCODE -ne 0) { throw 'Ha fallado una consulta.' }; ($value -join '').Trim() }
function New-Device { param([string]$Alias) [regex]::Match((Invoke-Admin @('device', 'create', '--organization', $organization, '--alias', $Alias)), '[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}').Value }
function New-Code {
    param([string]$Device)
    $code = [regex]::Match((Invoke-Admin @('device', 'enroll', '--organization', $organization, '--device', $Device)), 'kerass_enroll_[A-Za-z0-9_-]{43}').Value
    if (-not $code) { throw 'No se ha obtenido el código de alta.' }
    $script:Secrets += $code
    $code
}
function New-Folder { $path = Join-Path $work ([guid]::NewGuid().ToString('N')); [void][IO.Directory]::CreateDirectory($path); $path }
function Invoke-Register {
    # El script real, en otro proceso. El código va en una variable de entorno: en la orden lo verían otros programas.
    param([string]$Server, [string]$Folder, [string]$Code, [string]$Options = '')
    $env:KERASS_PRUEBA_CODIGO = $Code
    try {
        $order = "`$c = ConvertTo-SecureString `$env:KERASS_PRUEBA_CODIGO -AsPlainText -Force; & '$agentRoot\Register-KerassAgent.ps1' -Server '$Server' -DataDirectory '$Folder' -Code `$c -Verbose $Options; exit `$LASTEXITCODE"
        $output = (& (Get-Process -Id $PID).Path -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command $order) -join "`n"
        $exit = $LASTEXITCODE
    }
    finally { $env:KERASS_PRUEBA_CODIGO = $null }
    $script:Outputs += $output
    [pscustomobject]@{ Exit = $exit; Output = $output; Saved = [IO.File]::Exists((Join-Path $Folder 'credential.key')) }
}
function Get-Identity { param([string]$Folder) ([IO.File]::ReadAllText((Join-Path $Folder 'installation.json')) | ConvertFrom-Json).installation_id }
function Get-AccessStatus {
    # Presenta la credencial con un cuerpo que nunca es un informe: 401 si no la reconoce, 422 si la reconoce. No se guarda nada.
    param([string]$Folder)
    $stored = Import-KerassCredential -Directory $Folder -InstallationId (Get-Identity $Folder)
    $plain = (New-Object Net.NetworkCredential('', $stored.Credential)).Password
    if ($script:Secrets -cnotcontains $plain) { $script:Secrets += $plain }
    $request = [Net.WebRequest]::CreateHttp("$api/api/v1/agent/reports")
    $request.Method = 'POST'; $request.ContentType = 'application/json'; $request.Timeout = 15000; $request.KeepAlive = $false
    $request.Headers.Add('Authorization', "Bearer $plain")
    $body = [Text.Encoding]::UTF8.GetBytes('{}')
    try {
        $stream = $request.GetRequestStream(); $stream.Write($body, 0, $body.Length); $stream.Dispose()
        $response = $request.GetResponse()
    }
    catch [Net.WebException] { $response = $_.Exception.Response; if (-not $response) { return 0 } }
    [int]$response.StatusCode
    $response.Dispose()
}
function Test-Rejected { param($Run, [string]$Text) $Run.Exit -eq 1 -and $Run.Output -match $Text -and -not $Run.Saved }

try {
    Write-Host 'Preparando el entorno desechable...'
    [void][IO.Directory]::CreateDirectory($work)
    & docker @compose up -d --no-build --quiet-pull
    if ($LASTEXITCODE -ne 0) { throw 'El entorno no ha arrancado.' }
    foreach ($address in $api, $api2) {
        $ready = $false
        for ($try = 0; $try -lt 60 -and -not $ready; $try++) {
            try { $request = [Net.WebRequest]::CreateHttp("$address/health/ready"); $request.Timeout = 3000; $request.GetResponse().Dispose(); $ready = $true }
            catch { Start-Sleep -Milliseconds 500 }
        }
        if (-not $ready) { throw 'La API de prueba no responde.' }
    }
    $organization = [regex]::Match((Invoke-Admin @('organization', 'create', '--name', 'Ficticia')), '[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}').Value
    $one = New-Device 'Puesto 1'; $two = New-Device 'Puesto 2'; $three = New-Device 'Puesto 3'

    # Dura unos 20 segundos: se hace mientras avanzan las demás. Ese servidor no usa el código, que es inventado.
    $slowJob = Start-Job -ArgumentList "$agentRoot\Register-KerassAgent.ps1", (New-Folder) -ScriptBlock {
        param($Script, $Folder)
        $code = ConvertTo-SecureString ('kerass_enroll_' + ('B' * 43)) -AsPlainText -Force
        $watch = [Diagnostics.Stopwatch]::StartNew()
        $output = (& $Script -Server 'https://127.0.0.1:5455' -DataDirectory $Folder -Code $code 6>&1) -join "`n"
        [pscustomobject]@{ Exit = $LASTEXITCODE; Output = $output; Saved = [IO.File]::Exists((Join-Path $Folder 'credential.key')); Seconds = $watch.Elapsed.TotalSeconds }
    }

    Write-Host 'Alta'
    $folder = New-Folder; $code = New-Code $one
    $run = Invoke-Register $api $folder $code
    Confirm-Case 'un código correcto da de alta el equipo' ($run.Exit -eq 0 -and $run.Saved -and $run.Output -match 'dado de alta')
    Confirm-Case 'la API reconoce la credencial guardada' ((Get-AccessStatus $folder) -eq 422)
    Confirm-Case 'la instalación queda unida a su ficha' ((Invoke-Sql "SELECT installation_id FROM devices WHERE id = '$one'") -ceq (Get-Identity $folder))
    Confirm-Case 'un código usado se rechaza' (Test-Rejected (Invoke-Register $api (New-Folder) $code) 'no admite el código')

    $cancelled = New-Code $two; $expired = New-Code $two
    Confirm-Case 'un código cancelado se rechaza' (Test-Rejected (Invoke-Register $api (New-Folder) $cancelled) 'no admite el código')
    [void](Invoke-Sql "UPDATE enrollment_codes SET expires_at = now() - interval '1 second' WHERE device_id = '$two' AND used_at IS NULL AND cancelled_at IS NULL")
    Confirm-Case 'un código caducado se rechaza' (Test-Rejected (Invoke-Register $api (New-Folder) $expired) 'no admite el código')

    $code = New-Code $two
    $run = Invoke-Register $api $folder $code '-Replace'
    Confirm-Case 'una instalación de otra ficha se rechaza y conserva su alta' ($run.Exit -eq 1 -and $run.Output -match 'ya pertenece a otra ficha' -and (Get-AccessStatus $folder) -eq 422)

    Write-Host 'Servidores en los que no se puede confiar (con el mismo código, que debe seguir sin gastar)'
    $empty = New-Folder
    Confirm-Case 'certificado desconocido' (Test-Rejected (Invoke-Register 'https://127.0.0.1:5446' $empty $code) 'no confía en el certificado')
    Confirm-Case 'certificado de otra dirección' (Test-Rejected (Invoke-Register 'https://127.0.0.2:5444' $empty $code) 'no confía en el certificado')
    Confirm-Case 'redirección' (Test-Rejected (Invoke-Register 'https://127.0.0.1:5450' $empty $code) 'inesperada \(HTTP 307\)')
    Confirm-Case 'credencial con otra forma' (Test-Rejected (Invoke-Register 'https://127.0.0.1:5451' $empty $code) 'no se entiende')
    Confirm-Case 'respuesta demasiado grande' (Test-Rejected (Invoke-Register 'https://127.0.0.1:5452' $empty $code) 'no se entiende')
    Confirm-Case 'error que repite el código' (Test-Rejected (Invoke-Register 'https://127.0.0.1:5453' $empty $code) 'tiene un problema \(HTTP 500\)')
    Confirm-Case 'credencial con un código HTTP que no toca' (Test-Rejected (Invoke-Register 'https://127.0.0.1:5454' $empty $code) 'inesperada \(HTTP 200\)')
    Confirm-Case 'conexión cortada sin respuesta' (Test-Rejected (Invoke-Register 'https://127.0.0.1:5456' $empty $code) 'No se sabe si el código se ha gastado')

    Write-Host 'Averías y recuperación'
    & docker @compose pause db
    try { $run = Invoke-Register $api2 $empty $code } finally { & docker @compose unpause db }
    Confirm-Case 'con la base parada avisa y no guarda nada' (Test-Rejected $run 'tiene un problema \(HTTP 503\).*prueba otra vez')
    $run = Invoke-Register $api2 $empty $code
    Confirm-Case 'el mismo código sirve cuando la base vuelve' ($run.Exit -eq 0 -and (Get-AccessStatus $empty) -eq 422)

    # Un intermediario que deja llegar la petición y corta justo cuando el servidor contesta. No descifra nada:
    # en TLS 1.2, los datos de la aplicación van en registros de tipo 23.
    $job = Start-Job -ScriptBlock {
        $listener = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, 5457)
        $listener.Start(); 'listo'
        $client = $listener.AcceptTcpClient(); $server = New-Object Net.Sockets.TcpClient('127.0.0.1', 5445)
        $from = $client.GetStream(); $to = $server.GetStream(); $buffer = New-Object byte[] 65536
        $up = $from.CopyToAsync($to)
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
    $lost = New-Folder; $code = New-Code $three
    $run = Invoke-Register 'https://127.0.0.1:5457' $lost $code
    [void](Wait-Job $job -Timeout 10)
    $used = Invoke-Sql "SELECT count(*) FROM enrollment_codes WHERE device_id = '$three' AND used_at IS NOT NULL"
    Confirm-Case 'respuesta perdida: el servidor gastó el código y el agente avisa de la duda' (@(Receive-Job $job -Keep) -contains 'respuesta cortada' -and $used -eq '1' -and (Test-Rejected $run 'No se sabe si el código se ha gastado'))
    Confirm-Case 'el mismo código ya no sirve' (Test-Rejected (Invoke-Register $api2 $lost $code) 'no admite el código')
    $run = Invoke-Register $api2 $lost (New-Code $three)
    Confirm-Case 'otro código para la misma ficha lo arregla' ($run.Exit -eq 0 -and (Get-AccessStatus $lost) -eq 422)

    Write-Host 'Sustituir y revocar'
    $copy = New-Folder
    foreach ($name in 'credential.key', 'installation.json') { [IO.File]::Copy((Join-Path $folder $name), (Join-Path $copy $name)) }
    $code = New-Code $one
    $run = Invoke-Register $api2 $folder $code
    Confirm-Case 'sin -Replace no se sustituye un alta' ($run.Exit -eq 1 -and $run.Output -match 'ya tiene un alta' -and (Get-AccessStatus $folder) -eq 422)
    $run = Invoke-Register $api2 $folder $code '-Replace'
    $access = @([IO.File]::GetAccessControl((Join-Path $folder 'credential.key')).GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]))
    Confirm-Case 'la credencial sustituida sigue siendo solo de esta cuenta' ($access.Count -eq 1 -and $access[0].IdentityReference.Value -eq [Security.Principal.WindowsIdentity]::GetCurrent().User.Value)
    Confirm-Case 'con -Replace se guarda la nueva y la anterior deja de servir' ($run.Exit -eq 0 -and (Get-AccessStatus $folder) -eq 422 -and (Get-AccessStatus $copy) -eq 401)
    [void](Invoke-Admin @('device', 'revoke', '--organization', $organization, '--device', $one))
    Confirm-Case 'al revocar el equipo, la API ya no reconoce la credencial' ((Get-AccessStatus $folder) -eq 401)

    [void](Wait-Job $slowJob -Timeout 60)
    $run = Receive-Job $slowJob
    if ($run) { $script:Outputs += $run.Output }
    Confirm-Case "respuesta que no termina: se abandona a los $(if ($run) { [int]$run.Seconds }) s" ($run -and (Test-Rejected $run 'no se entiende') -and $run.Seconds -ge 15 -and $run.Seconds -lt 35)

    Write-Host 'Límite de altas y privacidad'
    $limited = $null; $invented = 'kerass_enroll_' + ('B' * 43); $target = New-Folder
    for ($try = 0; $try -lt 12 -and -not $limited; $try++) { $run = Invoke-Register $api2 $target $invented; if ($run.Output -match 'Demasiadas altas seguidas') { $limited = $run } }
    Confirm-Case 'al superar el cupo pide esperar' ($null -ne $limited -and (Test-Rejected $limited 'Espera un minuto'))
    Confirm-Case 'no se ha guardado ningún informe, incidencia ni ticket' ((Invoke-Sql 'SELECT (SELECT count(*) FROM reports) + (SELECT count(*) FROM incidents) + (SELECT count(*) FROM tickets)') -eq '0')
    Confirm-Case "ningún mensaje del agente contiene un secreto ($($script:Outputs.Count) ejecuciones)" (@($script:Outputs | Where-Object { $_ -match $secretPattern }).Count -eq 0)
    # cmd une las dos salidas: en PowerShell 5.1, redirigir los errores de un programa los convierte en excepciones.
    $logs = (& cmd /c "docker compose -f `"$PSScriptRoot\compose.yaml`" logs --no-color 2>&1") -join "`n"
    Confirm-Case 'los registros de los servidores tampoco' ($logs -match 'Enrollment|enrolled' -and $logs -notmatch $secretPattern)
    $disk = (Get-ChildItem $work -Recurse -File | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join "`n"
    Confirm-Case "ningún secreto en claro en las carpetas del agente ($($script:Secrets.Count) buscados)" (@($script:Secrets | Where-Object { $disk.Contains($_) }).Count -eq 0 -and $disk -notmatch $secretPattern)
}
catch {
    $script:Failed++
    Write-Host "La prueba no ha terminado: $($_.Exception.Message)" -ForegroundColor Red
}
finally {
    $job, $slowJob | Where-Object { $_ } | Remove-Job -Force
    if (Test-Path -LiteralPath $work) { [IO.Directory]::Delete($work, $true) }
    # Sin -v: la base estaba en memoria y el certificado es del entorno real, así que no hay volúmenes que borrar.
    if (-not $Keep) { & docker @compose --profile admin down }
}
Write-Host "Total: $script:Passed correctas, $script:Failed fallidas"
if ($script:Failed -gt 0) { exit 1 }
exit 0
