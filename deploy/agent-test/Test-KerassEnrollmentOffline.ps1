#Requires -Version 7.0
<#
.SYNOPSIS
    Prueba el alta del agente en PowerShell 7 sin red, Docker ni servidor: para la máquina virtual del laboratorio.
.DESCRIPTION
    Imita la API de KERASS dentro de este mismo proceso, solo en 127.0.0.x. No es la API real: reproduce sus respuestas
    y sus reglas para comprobar el agente. Todos los códigos y credenciales son inventados y desaparecen al terminar.

    Durante la prueba, la cuenta actual confía en un certificado temporal. Windows pide confirmación al añadirlo y al
    retirarlo: hay que aceptar las dos veces. No necesita permisos de administrador.
.PARAMETER AgentRoot
    Carpeta "agent" que se quiere probar.
.PARAMETER Paste
    Añade una prueba manual: pegar un código inventado cuando el agente lo pide.
#>
[CmdletBinding()]
param([string]$AgentRoot, [switch]$Paste)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
if (-not $AgentRoot) {
    $AgentRoot = Join-Path $PSScriptRoot 'agent'
    if (-not (Test-Path $AgentRoot)) { $AgentRoot = Join-Path (Split-Path (Split-Path $PSScriptRoot)) 'agent' }
}
$AgentRoot = (Resolve-Path $AgentRoot).Path
$register = Join-Path $AgentRoot 'Register-KerassAgent.ps1'
$module = Join-Path $AgentRoot 'src/Kerass.Server.psm1'
Import-Module $module -Force
$exe = (Get-Process -Id $PID).Path
$work = Join-Path ([IO.Path]::GetTempPath()) "kerass-ps7-$([guid]::NewGuid().ToString('N'))"
$secretPattern = 'kerass_(agent|enroll)_[A-Za-z0-9_-]{20,}'
$script:Outputs = @(); $script:Passed = 0; $script:Failed = 0; $script:Skipped = 0
$servers = @(); $trusted = $null; $rootAdded = $false

function Confirm-Case {
    param([string]$Name, [bool]$Good)
    if ($Good) { $script:Passed++; Write-Host "  bien  $Name" -ForegroundColor Green }
    else { $script:Failed++; Write-Host "  MAL   $Name" -ForegroundColor Red }
}
function Skip-Case { param([string]$Name) $script:Skipped++; Write-Host "  omitida  $Name" -ForegroundColor Yellow }
function New-Secret { param([string]$Prefix) $Prefix + [Convert]::ToBase64String([Security.Cryptography.RandomNumberGenerator]::GetBytes(32)).TrimEnd('=').Replace('+', '-').Replace('/', '_') }
function New-Certificate {
    # Solo para 127.0.0.1, dos horas, y no puede firmar otros certificados.
    $key = [Security.Cryptography.RSA]::Create(2048)
    $request = [Security.Cryptography.X509Certificates.CertificateRequest]::new('CN=KERASS prueba temporal', $key, 'SHA256', [Security.Cryptography.RSASignaturePadding]::Pkcs1)
    $names = [Security.Cryptography.X509Certificates.SubjectAlternativeNameBuilder]::new()
    $names.AddIpAddress([Net.IPAddress]::Loopback)
    $request.CertificateExtensions.Add($names.Build())
    $request.CertificateExtensions.Add([Security.Cryptography.X509Certificates.X509BasicConstraintsExtension]::new($false, $false, 0, $true))
    $use = [Security.Cryptography.OidCollection]::new(); [void]$use.Add([Security.Cryptography.Oid]::new('1.3.6.1.5.5.7.3.1'))
    $request.CertificateExtensions.Add([Security.Cryptography.X509Certificates.X509EnhancedKeyUsageExtension]::new($use, $true))
    $created = $request.CreateSelfSigned([DateTimeOffset]::UtcNow.AddMinutes(-5), [DateTimeOffset]::UtcNow.AddHours(2))
    # Windows no admite en un servidor una clave que solo está en memoria: se vuelve a cargar, sin conservarla después.
    [Security.Cryptography.X509Certificates.X509Certificate2]::new($created.Export('Pfx', 'x'), 'x')
}

# La API imitada. Atiende una conexión cada vez; $State.Mode elige cómo se porta.
$serve = {
    param($Listener, $Certificate, $State)
    $ascii = [Text.Encoding]::ASCII
    while (-not $State.Stop) {
        if (-not $Listener.Pending()) { Start-Sleep -Milliseconds 20; continue }
        $client = $Listener.AcceptTcpClient(); $client.ReceiveTimeout = 5000; $client.SendTimeout = 5000
        $tls = $null
        try {
            $tls = [Net.Security.SslStream]::new($client.GetStream(), $false)
            $tls.AuthenticateAsServer($Certificate, $false, [Security.Authentication.SslProtocols]::None, $false)
            $text = ''; $buffer = [byte[]]::new(8192); $length = 0
            do {
                $read = $tls.Read($buffer, 0, $buffer.Length); if ($read -eq 0) { break }
                $text += $ascii.GetString($buffer, 0, $read); $end = $text.IndexOf("`r`n`r`n")
                if ($end -ge 0 -and $text -match '(?i)content-length: (\d+)') { $length = [int]$Matches[1] }
            } while ($end -lt 0 -or $text.Length -lt $end + 4 + $length)
            if (-not $text) { continue }
            $State.Received++
            $body = $text.Substring($end + 4)
            $secret = if ($text -match '(?i)authorization: Bearer (\S+)') { $Matches[1] } else { '' }
            $status = 404; $answer = '{}'; $extra = ''
            if ($text.StartsWith('POST /api/v1/agent/enroll ')) {
                $State.Tls = [string]$tls.SslProtocol
                switch ($State.Mode) {
                    'redirect' { $status = 307; $extra = "Location: https://127.0.0.1:$($State.Port)/api/v1/agent/enroll?seguida`r`n"; $State.Mode = 'api' }
                    'echo' { $status = 201; $answer = '{"credential":"Bearer ' + $secret + '"}' }
                    'huge' { $status = 201; $answer = '{"credential":"kerass_agent_' + ('A' * 43) + '"}' + (' ' * 5000) }
                    'wrong-status' { $status = 200; $answer = '{"credential":"kerass_agent_' + ('A' * 43) + '"}' }
                    'error' { $status = 500; $answer = '{"title":"' + $secret + '"}' }
                    'database' { $status = 503; $answer = '{"code":"database_unavailable"}' }
                    'busy' { $status = 429; $answer = '{"code":"too_many_requests"}' }
                    'cut' { $status = 0 }
                    'slow' {
                        $status = 0
                        $tls.Write($ascii.GetBytes("HTTP/1.1 201 Created`r`nContent-Type: application/json`r`nContent-Length: 900`r`n`r`n"))
                        while (-not $State.Stop) { $tls.Write($ascii.GetBytes(' ')); $tls.Flush(); Start-Sleep -Seconds 1 }
                    }
                    default {
                        # Las mismas reglas que la API: un solo uso, una ficha por instalación y una credencial activa por ficha.
                        $id = if ($body -cmatch '\A\{"installation_id":"([0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12})"\}\z') { $Matches[1] }
                        $device = $State.Codes[$secret]
                        if (-not $id) { $status = 422 }
                        elseif (-not $device) { $status = 401 }
                        elseif ($State.Devices.ContainsKey($id) -and $State.Devices[$id] -ne $device) { $status = 409 }
                        else {
                            $State.Codes.Remove($secret); $State.Devices[$id] = $device
                            $bytes = [Security.Cryptography.RandomNumberGenerator]::GetBytes(32)
                            $new = 'kerass_agent_' + [Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
                            $State.Active[$device] = $new; [void]$State.Secrets.Add($new)
                            $status = if ($State.Mode -eq 'lost') { 0 } else { 201 }
                            $answer = '{"credential":"' + $new + '"}'
                        }
                    }
                }
            }
            # Un cuerpo vacío nunca es un informe: 422 si reconoce la credencial y 401 si no.
            elseif ($text.StartsWith('POST /api/v1/agent/reports ')) { $status = if ($secret -and $State.Active.ContainsValue($secret)) { 422 } else { 401 } }
            if ($status) {
                $tls.Write($ascii.GetBytes("HTTP/1.1 $status X`r`n${extra}Content-Type: application/json`r`nContent-Length: $($answer.Length)`r`nConnection: close`r`n`r`n$answer")); $tls.Flush()
            }
        }
        catch { $State.Broken++ } # El cliente ha cortado, por ejemplo al no confiar en el certificado.
        finally { if ($tls) { $tls.Dispose() }; $client.Dispose() }
    }
}
function Start-Server {
    param([string]$Address, $Certificate)
    $state = [hashtable]::Synchronized(@{ Mode = 'api'; Stop = $false; Received = 0; Broken = 0; Tls = ''; Port = 0; Codes = @{}; Devices = @{}; Active = @{}; Secrets = [Collections.ArrayList]::Synchronized([Collections.ArrayList]::new()) })
    $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Parse($Address), 0); $listener.Start()
    $state.Port = $listener.LocalEndpoint.Port
    $engine = [PowerShell]::Create(); [void]$engine.AddScript($serve).AddArgument($listener).AddArgument($Certificate).AddArgument($state)
    [pscustomobject]@{ Url = "https://${Address}:$($state.Port)"; State = $state; Listener = $listener; Engine = $engine; Pending = $engine.BeginInvoke() }
}
function New-Code { param([string]$Device) $code = New-Secret 'kerass_enroll_'; [void]$main.State.Secrets.Add($code); $main.State.Codes[$code] = $Device; $code }
function New-Folder { $path = Join-Path $work ([guid]::NewGuid().ToString('N')); [void][IO.Directory]::CreateDirectory($path); $path }
function Invoke-Register {
    # El script real, en otro proceso. El código va en una variable de entorno: en la orden lo verían otros programas.
    param([string]$Server, [string]$Folder, [string]$Code, [string]$Options = '')
    $env:KERASS_PRUEBA_CODIGO = $Code
    try {
        $order = "`$c = ConvertTo-SecureString `$env:KERASS_PRUEBA_CODIGO -AsPlainText -Force; & '$register' -Server '$Server' -DataDirectory '$Folder' -Code `$c -Verbose $Options; exit `$LASTEXITCODE"
        $output = (& $exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command $order) -join "`n"
        $exit = $LASTEXITCODE
    }
    finally { $env:KERASS_PRUEBA_CODIGO = $null }
    $script:Outputs += $output
    [pscustomobject]@{ Exit = $exit; Output = $output; Saved = [IO.File]::Exists((Join-Path $Folder 'credential.key')) }
}
function Invoke-Mode { param([string]$Mode, [string]$Code, [string]$Folder) $main.State.Mode = $Mode; try { Invoke-Register $main.Url $Folder $Code } finally { $main.State.Mode = 'api' } }
function Test-Rejected { param($Run, [string]$Text) $Run.Exit -eq 1 -and $Run.Output -match $Text -and -not $Run.Saved }
function Get-Identity { param([string]$Folder) ([IO.File]::ReadAllText((Join-Path $Folder 'installation.json')) | ConvertFrom-Json).installation_id }
function Get-PlainCredential { param([string]$Folder) [Net.NetworkCredential]::new('', (Import-KerassCredential -Directory $Folder -InstallationId (Get-Identity $Folder)).Credential).Password }
function Get-AccessStatus {
    param([string]$Folder)
    $request = [Net.WebRequest]::CreateHttp("$($main.Url)/api/v1/agent/reports")
    $request.Method = 'POST'; $request.ContentType = 'application/json'; $request.Timeout = 15000; $request.Proxy = $null
    $request.Headers.Add('Authorization', "Bearer $(Get-PlainCredential $Folder)")
    $body = [Text.Encoding]::UTF8.GetBytes('{}'); $request.ContentLength = $body.Length
    try { $stream = $request.GetRequestStream(); $stream.Write($body, 0, $body.Length); $stream.Dispose(); $response = $request.GetResponse() }
    catch [Net.WebException] { $response = $_.Exception.Response; if (-not $response) { return 0 } }
    [int]$response.StatusCode; $response.Dispose()
}
function Get-Sha256 { param([string]$Text) [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($Text))) }

try {
    Write-Host "PowerShell $($PSVersionTable.PSVersion) ($($PSVersionTable.PSEdition)), .NET $([Environment]::Version)"
    [void][IO.Directory]::CreateDirectory($work)
    $trusted = New-Certificate; $unknown = New-Certificate
    Write-Host "Certificado temporal, huella: $($trusted.Thumbprint)"
    if ($IsWindows) { Write-Host 'Windows va a preguntar si se confía en él. Comprueba que la huella coincide y acepta.' -ForegroundColor Yellow }
    $public = [Security.Cryptography.X509Certificates.X509Certificate2]::new($trusted.Export('Cert'))
    $store = [Security.Cryptography.X509Certificates.X509Store]::new('Root', 'CurrentUser'); $store.Open('ReadWrite')
    try { $store.Add($public); $rootAdded = $true } finally { $store.Dispose() }

    $main = Start-Server '127.0.0.1' $trusted; $servers += $main
    $untrusted = Start-Server '127.0.0.1' $unknown; $servers += $untrusted
    $otherName = Start-Server '127.0.0.2' $trusted; $servers += $otherName

    Write-Host 'Cifrado y lectura de la credencial'
    $folder = New-Folder; $code = New-Code 'uno'
    $run = Invoke-Register $main.Url $folder $code
    Confirm-Case 'un código correcto da de alta el equipo' ($run.Exit -eq 0 -and $run.Saved -and $run.Output -match 'dado de alta')
    if (-not $run.Saved) { throw 'Sin un alta correcta no se puede probar lo demás. Salida del agente: ' + ($run.Output -replace $secretPattern, '[secreto]') }
    Confirm-Case 'la credencial leída es la que dio el servidor' ((Get-PlainCredential $folder) -ceq $main.State.Active['uno'])
    Confirm-Case 'la API imitada la reconoce' ((Get-AccessStatus $folder) -eq 422)
    Confirm-Case "el alta usa TLS 1.2 ($($main.State.Tls))" ($main.State.Tls -eq 'Tls12')
    $file = Join-Path $folder 'credential.key'
    $stored = [IO.File]::ReadAllText($file)
    Confirm-Case 'no está en claro en el disco' (-not $stored.Contains($main.State.Active['uno']))
    [IO.File]::WriteAllText($file, ($stored -replace '("credential":\s*")[0-9a-f]{8}', '${1}ffffffff'))
    $message = try { Get-PlainCredential $folder; '' } catch { $_.Exception.Message }
    [IO.File]::WriteAllText($file, $stored)
    Confirm-Case 'un archivo alterado se rechaza con un mensaje claro' ($message -match 'dañada')
    if ($IsWindows) {
        Confirm-Case 'el cifrado es DPAPI' (($stored | ConvertFrom-Json).credential -cmatch '\A01000000d08c9ddf0115d1118c7a00c04fc297eb')
        $rules = @((Get-Acl -LiteralPath $file).GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]))
        Confirm-Case 'solo esta cuenta tiene permiso sobre el archivo' ((Get-Acl -LiteralPath $file).AreAccessRulesProtected -and $rules.Count -eq 1 -and $rules[0].IdentityReference.Value -eq [Security.Principal.WindowsIdentity]::GetCurrent().User.Value)
        # Windows PowerShell 5.1 debe leer lo que guarda PowerShell 7. Devuelve solo una huella.
        $check = "Import-Module '$module'; `$s = (Import-KerassCredential -Directory '$folder' -InstallationId '$(Get-Identity $folder)').Credential; `$b = [Text.Encoding]::UTF8.GetBytes((New-Object Net.NetworkCredential('', `$s)).Password); 'v' + `$PSVersionTable.PSVersion.Major + ':' + [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash(`$b)).Replace('-', '')"
        $five = (& powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command $check) -join ''
        Confirm-Case 'Windows PowerShell 5.1 lee la credencial guardada por la 7' ($five -ceq "v5:$(Get-Sha256 $main.State.Active['uno'])")
        $old = New-Folder; $env:KERASS_PRUEBA_CODIGO = New-Code 'cinco'
        try { $output = (& powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "`$c = ConvertTo-SecureString `$env:KERASS_PRUEBA_CODIGO -AsPlainText -Force; & '$register' -Server '$($main.Url)' -DataDirectory '$old' -Code `$c; exit `$LASTEXITCODE") -join "`n" } finally { $env:KERASS_PRUEBA_CODIGO = $null }
        $script:Outputs += $output
        Confirm-Case 'y la 7 lee la guardada por la 5.1' ([IO.File]::Exists((Join-Path $old 'credential.key')) -and (Get-PlainCredential $old) -ceq $main.State.Active['cinco'])
    }
    else { 1..4 | ForEach-Object { Skip-Case 'DPAPI y permisos: solo en Windows' } }

    Write-Host 'Códigos'
    Confirm-Case 'usado' (Test-Rejected (Invoke-Register $main.Url (New-Folder) $code) 'no admite el código')
    Confirm-Case 'desconocido: la API responde igual a uno cancelado o caducado' (Test-Rejected (Invoke-Register $main.Url (New-Folder) (New-Secret 'kerass_enroll_')) 'no admite el código')
    $before = $main.State.Received
    Confirm-Case 'incompleto: no se envía nada' ((Test-Rejected (Invoke-Register $main.Url (New-Folder) 'kerass_enroll_corto') 'No se ha enviado nada') -and $main.State.Received -eq $before)
    $code = New-Code 'dos'
    $run = Invoke-Register $main.Url $folder $code '-Replace'
    Confirm-Case 'de otra ficha: se rechaza y conserva el alta' ($run.Exit -eq 1 -and $run.Output -match 'ya pertenece a otra ficha' -and (Get-AccessStatus $folder) -eq 422)

    Write-Host 'Errores (con el mismo código, que debe seguir sin gastar)'
    $empty = New-Folder
    Confirm-Case 'certificado desconocido: el código no llega a salir' ((Test-Rejected (Invoke-Register $untrusted.Url $empty $code) 'no confía en el certificado') -and $untrusted.State.Received -eq 0)
    Confirm-Case 'certificado de otra dirección: tampoco' ((Test-Rejected (Invoke-Register $otherName.Url $empty $code) 'no confía en el certificado') -and $otherName.State.Received -eq 0)
    Confirm-Case 'dirección sin https' (Test-Rejected (Invoke-Register $main.Url.Replace('https:', 'http:') $empty $code) 'dirección del servidor no es válida')
    $closed = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0); $closed.Start(); $port = $closed.LocalEndpoint.Port; $closed.Stop()
    Confirm-Case 'servidor apagado' (Test-Rejected (Invoke-Register "https://127.0.0.1:$port" $empty $code) 'No se puede conectar.*No se ha enviado el código')
    Confirm-Case 'redirección' (Test-Rejected (Invoke-Mode 'redirect' $code $empty) 'inesperada \(HTTP 307\)')
    Confirm-Case 'credencial con otra forma' (Test-Rejected (Invoke-Mode 'echo' $code $empty) 'no se entiende')
    Confirm-Case 'respuesta demasiado grande' (Test-Rejected (Invoke-Mode 'huge' $code $empty) 'no se entiende')
    Confirm-Case 'código HTTP que no toca' (Test-Rejected (Invoke-Mode 'wrong-status' $code $empty) 'inesperada \(HTTP 200\)')
    Confirm-Case 'error 500 que repite el código' (Test-Rejected (Invoke-Mode 'error' $code $empty) 'tiene un problema \(HTTP 500\)')
    Confirm-Case 'base de datos parada (503)' (Test-Rejected (Invoke-Mode 'database' $code $empty) 'HTTP 503\).*prueba otra vez')
    Confirm-Case 'demasiadas altas (429)' (Test-Rejected (Invoke-Mode 'busy' $code $empty) 'Espera un minuto')
    Confirm-Case 'conexión cortada' (Test-Rejected (Invoke-Mode 'cut' $code $empty) 'No se sabe si el código se ha gastado')
    $run = Invoke-Register $main.Url $empty $code
    Confirm-Case 'después de todo eso, el código sigue sirviendo' ($run.Exit -eq 0 -and (Get-AccessStatus $empty) -eq 422)
    $lost = New-Folder; $code = New-Code 'tres'
    $run = Invoke-Mode 'lost' $code $lost
    Confirm-Case 'respuesta perdida: el código se gasta y el agente avisa de la duda' ((Test-Rejected $run 'No se sabe si el código se ha gastado') -and -not $main.State.Codes.ContainsKey($code))
    $run = Invoke-Register $main.Url $lost (New-Code 'tres')
    Confirm-Case 'otro código para la misma ficha lo arregla' ($run.Exit -eq 0 -and (Get-AccessStatus $lost) -eq 422)

    Write-Host 'Sustituir y revocar'
    $copy = New-Folder
    foreach ($name in 'credential.key', 'installation.json') { [IO.File]::Copy((Join-Path $folder $name), (Join-Path $copy $name)) }
    $code = New-Code 'uno'; $before = [IO.File]::ReadAllText($file)
    $run = Invoke-Register $main.Url $folder $code
    Confirm-Case 'sin -Replace no se sustituye' ($run.Exit -eq 1 -and $run.Output -match 'ya tiene un alta' -and [IO.File]::ReadAllText($file) -ceq $before)
    $main.State.Mode = 'database'; $run = Invoke-Register $main.Url $folder $code '-Replace'; $main.State.Mode = 'api'
    Confirm-Case 'si la sustitución falla, la anterior sigue sirviendo' ($run.Exit -eq 1 -and (Get-AccessStatus $folder) -eq 422)
    $run = Invoke-Register $main.Url $folder $code '-Replace'
    Confirm-Case 'con -Replace sirve la nueva y no la anterior' ($run.Exit -eq 0 -and (Get-AccessStatus $folder) -eq 422 -and (Get-AccessStatus $copy) -eq 401)
    if ($IsWindows) {
        $rules = @((Get-Acl -LiteralPath $file).GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]))
        Confirm-Case 'la sustituida sigue siendo solo de esta cuenta' ($rules.Count -eq 1 -and $rules[0].IdentityReference.Value -eq [Security.Principal.WindowsIdentity]::GetCurrent().User.Value)
    }
    else { Skip-Case 'permisos tras sustituir: solo en Windows' }
    $main.State.Active.Remove('uno')
    Confirm-Case 'tras revocar, la API imitada la rechaza' ((Get-AccessStatus $folder) -eq 401)

    if ($Paste) {
        Write-Host 'Prueba manual' -ForegroundColor Yellow
        $code = New-Code 'manual'; $folder = New-Folder
        Write-Host "Copia este código, que es inventado, y pégalo cuando se pida: $code"
        & $exe -NoProfile -ExecutionPolicy Bypass -File $register -Server $main.Url -DataDirectory $folder
        Confirm-Case 'el código pegado a mano funciona' ($LASTEXITCODE -eq 0 -and (Get-AccessStatus $folder) -eq 422)
    }

    Write-Host 'Respuesta que no termina (unos 20 segundos) y privacidad'
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $run = Invoke-Mode 'slow' (New-Code 'cuatro') (New-Folder)
    Confirm-Case "se abandona a los $([int]$watch.Elapsed.TotalSeconds) s" ((Test-Rejected $run 'no se entiende') -and $watch.Elapsed.TotalSeconds -ge 15 -and $watch.Elapsed.TotalSeconds -lt 40)
    Confirm-Case "ningún mensaje del agente contiene un secreto ($($script:Outputs.Count) ejecuciones)" (@($script:Outputs | Where-Object { $_ -match $secretPattern }).Count -eq 0)
    $disk = (Get-ChildItem $work -Recurse -File | ForEach-Object { [IO.File]::ReadAllText($_.FullName) }) -join "`n"
    Confirm-Case "ningún secreto en claro en las carpetas ($($main.State.Secrets.Count) buscados)" ($disk -notmatch $secretPattern -and @($main.State.Secrets | Where-Object { $disk.Contains($_) }).Count -eq 0)
}
catch {
    $script:Failed++
    Write-Host "La prueba no ha terminado: $($_.Exception.Message) (línea $($_.InvocationInfo.ScriptLineNumber))" -ForegroundColor Red
}
finally {
    foreach ($server in $servers) { $server.State.Stop = $true }
    foreach ($server in $servers) { [void]$server.Pending.AsyncWaitHandle.WaitOne(8000); $server.Listener.Stop() }
    if (Test-Path -LiteralPath $work) { [IO.Directory]::Delete($work, $true) }
    if ($rootAdded) {
        if ($IsWindows) { Write-Host 'Windows va a preguntar si se retira el certificado temporal. Acepta.' -ForegroundColor Yellow }
        $store = [Security.Cryptography.X509Certificates.X509Store]::new('Root', 'CurrentUser')
        try {
            $store.Open('ReadWrite'); $store.Remove($public)
            if ($store.Certificates.Find('FindByThumbprint', $trusted.Thumbprint, $false).Count -gt 0) { throw 'Sigue instalado.' }
            Write-Host 'Certificado temporal retirado.'
        }
        catch { $script:Failed++; Write-Host "NO se ha retirado el certificado temporal. Bórralo en certmgr.msc, huella $($trusted.Thumbprint)" -ForegroundColor Red }
        finally { $store.Dispose() }
    }
}
Write-Host "Total: $script:Passed correctas, $script:Skipped omitidas, $script:Failed fallidas"
if ($script:Failed -gt 0) { exit 1 }
exit 0
