# Alta del equipo, credencial protegida y envío de informes. Es el único módulo que usa la red.
# El diagnóstico no lo carga: sin alta y sin una orden expresa, nada sale del equipo.
#
# Los secretos viajan entre funciones como SecureString. Nunca se pasan en claro a una función ni a un cmdlet:
# si la empresa tiene activado el registro de módulos de PowerShell, Windows anotaría su valor.

Set-StrictMode -Version 2.0
# Un módulo no hereda este ajuste del script que lo carga. Sin él, un fallo al poner los permisos pasaría inadvertido.
$ErrorActionPreference = 'Stop'

# Acaba en .key porque el repositorio ya excluye esa extensión, por si alguien elige una carpeta dentro de él.
$script:FileName = 'credential.key'
$script:EnrollRoute = '/api/v1/agent/enroll'
$script:ReportRoute = '/api/v1/agent/reports'

# Respuestas del servicio a un informe (HttpError.cs). Apartar un informe exige que coincidan el código HTTP y el propio:
# si contesta otro programa, no se da por perdido nada.
$script:Rejections = @{ 400 = @('json_invalid'); 409 = @('report_conflict'); 413 = @('report_too_large'); 415 = @('unsupported_media_type'); 422 = @('version_not_supported', 'too_many_items', 'report_invalid') }
$script:ReplyText = @{
    untrusted          = 'Windows no confía en el certificado del servidor, o no es el de esa dirección. No se ha enviado nada.'
    unreachable        = 'No se puede conectar con el servidor.'
    no_answer          = 'El servidor no ha contestado. Repetir el envío no duplica nada.'
    not_authorized     = 'El servidor no reconoce la credencial: puede estar revocada o sustituida. Hay que pedir un código y repetir el alta con -Replace.'
    other_installation = 'El servidor dice que el informe no es de la instalación dada de alta. Hay que revisar el alta.'
    timeout            = 'El informe ha tardado demasiado en llegar al servidor.'
    incomplete         = 'El informe ha llegado incompleto al servidor.'
    too_many_requests  = 'El servidor pide esperar: hay demasiadas peticiones.'
    validation_timeout = 'El servidor no ha podido terminar de comprobar algún informe.'
    unavailable        = 'El servidor no está disponible en este momento.'
    server_error       = 'El servidor ha tenido un problema con algún informe.'
    unexpected         = 'La respuesta no es la de un servidor KERASS. Hay que comprobar la dirección.'
}

function Get-KerassPlainText {
    # Solo para usar el secreto en el momento. Quien llama no debe guardarlo ni mostrarlo.
    param([Parameter(Mandatory = $true)][securestring]$Secret)
    (New-Object System.Net.NetworkCredential('', $Secret)).Password
}

function Assert-KerassServer {
    # Devuelve la dirección normalizada. Los errores no repiten lo recibido: podría contener una contraseña.
    param([string]$Server)

    $uri = $null
    if (-not [uri]::TryCreate($Server, [UriKind]::Absolute, [ref]$uri) -or $uri.Scheme -cne 'https') {
        throw 'La dirección del servidor no es válida: debe empezar por https://.'
    }
    if ($uri.UserInfo -or $uri.AbsolutePath -ne '/' -or $uri.Query -or $uri.Fragment) {
        throw 'La dirección del servidor no es válida: solo puede llevar el nombre y el puerto.'
    }
    return $uri.GetLeftPart([UriPartial]::Authority)
}

function Set-KerassPrivateAccess {
    # Solo la cuenta actual, sin heredar los permisos de la carpeta.
    param([Parameter(Mandatory = $true)][string]$Path)

    $user = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
    $access = New-Object System.Security.AccessControl.FileSecurity
    $access.SetAccessRuleProtection($true, $false)
    $access.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($user, 'FullControl', 'Allow')))
    # No se usa Set-Acl: a veces intenta cambiar también la auditoría del archivo, y eso exige ser administrador.
    $file = New-Object System.IO.FileInfo($Path)
    if ($PSVersionTable.PSEdition -eq 'Core') { [System.IO.FileSystemAclExtensions]::SetAccessControl($file, $access) }
    else { $file.SetAccessControl($access) }
}

function Write-KerassPrivateFile {
    # Escribe aparte y sustituye al final: si algo falla a mitad, el archivo anterior sigue intacto.
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][string]$Content)

    $temporary = "$Path.tmp"
    try {
        # Los permisos se ponen con el archivo todavía vacío.
        [System.IO.File]::WriteAllText($temporary, '')
        Set-KerassPrivateAccess -Path $temporary
        [System.IO.File]::WriteAllText($temporary, $Content, (New-Object System.Text.UTF8Encoding($false)))
        if ([System.IO.File]::Exists($Path)) {
            [System.IO.File]::Replace($temporary, $Path, [NullString]::Value)
            # Replace conserva los permisos del archivo sustituido.
            Set-KerassPrivateAccess -Path $Path
        }
        else { [System.IO.File]::Move($temporary, $Path) }
    }
    finally { [System.IO.File]::Delete($temporary) }
}

function Test-KerassCredential {
    # Dice si hay un alta guardada, aunque esté dañada.
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Directory)
    [System.IO.File]::Exists((Join-Path $Directory $script:FileName))
}

function Save-KerassCredential {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Directory,
        [Parameter(Mandatory = $true)][string]$Server,
        [Parameter(Mandatory = $true)][string]$InstallationId,
        [Parameter(Mandatory = $true)][securestring]$Credential
    )

    $content = ConvertTo-Json -InputObject ([ordered]@{
            version         = 1
            server          = Assert-KerassServer -Server $Server
            installation_id = $InstallationId
            # Sin clave propia, ConvertFrom-SecureString cifra con DPAPI: solo lo descifra esta cuenta en este equipo.
            credential      = ConvertFrom-SecureString -SecureString $Credential
        })
    Write-KerassPrivateFile -Path (Join-Path $Directory $script:FileName) -Content $content
}

function Import-KerassCredential {
    # Devuelve la dirección y la credencial, todavía protegida.
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Directory, [Parameter(Mandatory = $true)][string]$InstallationId)

    if (-not (Test-KerassCredential -Directory $Directory)) { throw 'Este equipo no está dado de alta.' }
    $problem = 'La credencial guardada está dañada, o es de otra cuenta de Windows o de otro equipo. Hay que repetir el alta.'
    try {
        $stored = [System.IO.File]::ReadAllText((Join-Path $Directory $script:FileName)) | ConvertFrom-Json
        $names = @($stored.PSObject.Properties | ForEach-Object { $_.Name }) -join ','
        if ($names -cne 'version,server,installation_id,credential' -or $stored.version -ne 1) { throw $problem }
        $server = Assert-KerassServer -Server $stored.server
        $secret = ConvertTo-SecureString -String $stored.credential
        if ((Get-KerassPlainText -Secret $secret) -cnotmatch '\Akerass_agent_[A-Za-z0-9_-]{43}\z') { throw $problem }
    }
    # El error original se descarta: puede citar el contenido del archivo.
    catch { throw $problem }
    if ($stored.installation_id -cne $InstallationId) {
        throw 'La credencial guardada es de otra instalación del agente. Hay que repetir el alta.'
    }
    return [pscustomobject]@{ Server = $server; Credential = $secret }
}

function Test-KerassCredentialStorage {
    # Ensaya el guardado completo con un valor inventado. Se hace antes de gastar el código de alta.
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Directory)

    $path = Join-Path $Directory 'credential-test.key'
    try {
        $sample = New-Object System.Security.SecureString
        foreach ($character in 'ensayo'.ToCharArray()) { $sample.AppendChar($character) }
        Write-KerassPrivateFile -Path $path -Content (ConvertFrom-SecureString -SecureString $sample)
        $read = Get-KerassPlainText -Secret (ConvertTo-SecureString -String ([System.IO.File]::ReadAllText($path)))
        if ($read -cne 'ensayo') { throw 'No coincide.' }
    }
    catch { throw 'No se puede guardar la credencial de forma segura en la carpeta de datos. No se ha usado el código de alta.' }
    finally { try { [System.IO.File]::Delete($path) } catch { Write-Verbose 'No se ha podido retirar el archivo de ensayo.' } }
}

function Read-KerassCodeFile {
    # Lee el código de alta y borra el archivo. Los errores no dicen la ruta ni lo que contenía.
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path)

    $file = New-Object System.IO.FileInfo($Path)
    if (-not $file.Exists) { throw 'No se encuentra el archivo con el código de alta.' }
    # Un enlace podría hacer que se leyera y borrara otro archivo.
    if (($file.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -or $file.Length -gt 256) { throw 'El archivo no contiene un código de alta. No se ha borrado.' }

    $secret = New-Object System.Security.SecureString
    $bytes = $null; $open = $true
    try {
        # Todos, usuarios autenticados, usuarios e interactivos: el código pudo verlo cualquiera.
        $access = if ($PSVersionTable.PSEdition -eq 'Core') { [System.IO.FileSystemAclExtensions]::GetAccessControl($file) } else { $file.GetAccessControl() }
        $open = @($access.GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier]) |
                Where-Object { $_.AccessControlType -eq 'Allow' -and 'S-1-1-0', 'S-1-5-11', 'S-1-5-32-545', 'S-1-5-4' -ccontains $_.IdentityReference.Value }).Count -gt 0
        $bytes = [System.IO.File]::ReadAllBytes($Path)
        foreach ($byte in $bytes) { if ($byte -gt 32 -and $byte -lt 127) { $secret.AppendChar([char]$byte) } }
    }
    catch { throw 'No se puede leer el archivo con el código de alta.' }
    finally {
        if ($bytes) { [array]::Clear($bytes, 0, $bytes.Length) }
        try { $file.Delete() } catch { $open = $null }
    }
    if ($null -eq $open) { throw 'No se ha podido borrar el archivo con el código. No se ha enviado nada: bórralo y pide otro código.' }
    if ($open) { throw 'Otros usuarios podían leer el archivo con el código. Se ha borrado sin usarlo: pide otro.' }
    $secret.MakeReadOnly()
    return $secret
}

function Read-KerassResponse {
    # Lee la respuesta con un máximo de tamaño y de tiempo. $null si no llega entera o es demasiado grande.
    param([Parameter(Mandatory = $true)]$Response, [Parameter(Mandatory = $true)]$Watch, [Parameter(Mandatory = $true)][int]$TimeoutMs, [Parameter(Mandatory = $true)][int]$MaxBytes)

    $buffer = New-Object byte[] ($MaxBytes + 1)
    $length = 0
    try {
        $stream = $Response.GetResponseStream()
        do {
            $read = $stream.Read($buffer, $length, $buffer.Length - $length)
            $length += $read
            if ($length -gt $MaxBytes -or $Watch.ElapsedMilliseconds -gt $TimeoutMs) { return $null }
        } while ($read -gt 0)
    }
    catch { return $null }
    return [System.Text.Encoding]::UTF8.GetString($buffer, 0, $length)
}

function Test-KerassCertificateCheck {
    # Alguien pudo desactivar la comprobación de certificados en esta misma consola.
    $null -eq [System.Net.ServicePointManager]::ServerCertificateValidationCallback
}

function Invoke-KerassPost {
    # Una petición HTTPS, con un solo intento. Es el único lugar del agente que se conecta a algo.
    # Failure queda vacío si hay respuesta. Si no: untrusted y unreachable (no se ha enviado nada), no_answer o cut.
    param(
        [Parameter(Mandatory = $true)][string]$Url,
        [Parameter(Mandatory = $true)][securestring]$Secret,
        [Parameter(Mandatory = $true)][byte[]]$Body,
        [Parameter(Mandatory = $true)][int]$TimeoutSeconds,
        [Parameter(Mandatory = $true)][int]$MaxResponseBytes
    )

    $reply = [pscustomobject]@{ Failure = ''; Status = 0; Text = $null; RetryAfter = [long]0 }
    $previousProtocol = [System.Net.ServicePointManager]::SecurityProtocol
    $response = $null
    try {
        # TLS 1.2: sin esto, Windows 10 aceptaría también versiones antiguas.
        [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12
        $request = [System.Net.WebRequest]::CreateHttp($Url)
        $request.Method = 'POST'
        $request.ContentType = 'application/json'
        $request.Timeout = $TimeoutSeconds * 1000
        $request.ReadWriteTimeout = $TimeoutSeconds * 1000
        # Sin redirecciones ni proxy: el secreto solo puede llegar a la dirección indicada.
        $request.AllowAutoRedirect = $false
        $request.Proxy = $null
        $request.KeepAlive = $false
        $request.ServicePoint.Expect100Continue = $false
        $request.Headers.Add('Authorization', "Bearer $((Get-KerassPlainText -Secret $Secret).Trim())")
        $request.ContentLength = $Body.Length

        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        try {
            $stream = $request.GetRequestStream()
            $stream.Write($Body, 0, $Body.Length)
            $stream.Dispose()
            $response = $request.GetResponse()
        }
        catch [System.Net.WebException] {
            # Una respuesta 4xx o 5xx también llega como excepción.
            $response = $_.Exception.Response
            if (-not $response) {
                $cause = $_.Exception
                $status = [string]$cause.Status
                while ($cause) {
                    if ($cause -is [System.Security.Authentication.AuthenticationException]) { $status = 'TrustFailure' }
                    # PowerShell 7 da el motivo en una excepción interna que la 5.1 no tiene.
                    if ($cause.GetType().FullName -ceq 'System.Net.Http.HttpRequestException' -and 'ConnectionError', 'NameResolutionError' -ccontains [string]$cause.HttpRequestError) { $status = 'ConnectFailure' }
                    $cause = $cause.InnerException
                }
                $reply.Failure = if ('TrustFailure', 'SecureChannelFailure' -ccontains $status) { 'untrusted' }
                elseif ('ConnectFailure', 'NameResolutionFailure' -ccontains $status) { 'unreachable' }
                else { 'no_answer' }
                return $reply
            }
        }
        catch { $reply.Failure = 'cut'; return $reply }

        $reply.Status = [int]$response.StatusCode
        $reply.Text = Read-KerassResponse -Response $response -Watch $watch -TimeoutMs ($TimeoutSeconds * 1000) -MaxBytes $MaxResponseBytes
        # Solo segundos, que es lo que envía el servicio. Quien lo usa le pone un máximo.
        $after = [string]$response.Headers['Retry-After']
        if ($after -cmatch '\A[0-9]{1,9}\z') { $reply.RetryAfter = [long]$after }
        return $reply
    }
    finally {
        if ($response) { $response.Dispose() }
        [System.Net.ServicePointManager]::SecurityProtocol = $previousProtocol
    }
}

function Request-KerassEnrollment {
    # Cambia el código de alta por la credencial. Un solo intento: no repite nada por su cuenta.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Server,
        [Parameter(Mandatory = $true)][string]$InstallationId,
        [Parameter(Mandatory = $true)][securestring]$Code,
        [ValidateRange(1, 60)][int]$TimeoutSeconds = 20
    )

    $address = Assert-KerassServer -Server $Server
    if (-not (Test-KerassCertificateCheck)) { throw 'Esta consola tiene modificada la comprobación de certificados. Abre otra y repite el alta.' }
    if ((Get-KerassPlainText -Secret $Code).Trim() -cnotmatch '\Akerass_enroll_[A-Za-z0-9_-]{43}\z') {
        throw 'El código de alta no tiene la forma esperada. Cópialo entero. No se ha enviado nada.'
    }

    $maybeUsed = 'No se sabe si el código se ha gastado: prueba otra vez con el mismo y, si se rechaza, pide otro para la misma ficha.'
    $body = [System.Text.Encoding]::UTF8.GetBytes('{"installation_id":"' + $InstallationId + '"}')
    $reply = Invoke-KerassPost -Url ($address + $script:EnrollRoute) -Secret $Code -Body $body -TimeoutSeconds $TimeoutSeconds -MaxResponseBytes 4096
    switch ($reply.Failure) {
        'untrusted' { throw 'Windows no confía en el certificado del servidor, o no es el de esa dirección. No se ha enviado el código.' }
        'unreachable' { throw 'No se puede conectar con el servidor. No se ha enviado el código.' }
        'no_answer' { throw "El servidor no ha contestado. $maybeUsed" }
        'cut' { throw "Se ha cortado la conexión con el servidor. $maybeUsed" }
    }
    switch ($reply.Status) {
        201 {
            $match = [regex]::Match([string]$reply.Text, '\A\s*\{\s*"credential"\s*:\s*"(kerass_agent_[A-Za-z0-9_-]{43})"\s*\}\s*\z')
            if (-not $match.Success) {
                throw 'La respuesta del servidor no se entiende o ha llegado incompleta. El código puede estar gastado: pide otro para la misma ficha.'
            }
            $credential = New-Object System.Security.SecureString
            foreach ($character in $match.Groups[1].Value.ToCharArray()) { $credential.AppendChar($character) }
            $credential.MakeReadOnly()
            return $credential
        }
        401 { throw 'El servidor no admite el código: puede estar usado, cancelado o caducado. Pide otro para la misma ficha.' }
        409 { throw 'Esta instalación ya pertenece a otra ficha. Pide un código para esa ficha.' }
        429 { throw 'Demasiadas altas seguidas. Espera un minuto y prueba con el mismo código.' }
        { $_ -ge 500 } { throw "El servidor tiene un problema (HTTP $_). $maybeUsed" }
        default { throw "El servidor ha dado una respuesta inesperada (HTTP $_). Comprueba la dirección." }
    }
}

function Resolve-KerassReportReply {
    # Decide qué hacer con el informe según la respuesta. Las acciones están descritas en Invoke-KerassQueueRound.
    # Code sale siempre de las listas de este módulo: nunca es un texto recibido.
    param([Parameter(Mandatory = $true)]$Reply)

    $status = $Reply.Status
    $received = ''; $accepted = ''
    try {
        $json = [string]$Reply.Text | ConvertFrom-Json
        if ($json.PSObject.Properties['code']) { $received = [string]$json.code }
        if ($json.PSObject.Properties['status']) { $accepted = [string]$json.status }
    }
    # Sin un JSON que se entienda, decide solo el código HTTP.
    catch { $received = ''; $accepted = '' }

    $action = 'hold'; $code = 'unexpected'
    if ($Reply.Failure -ceq 'untrusted' -or $Reply.Failure -ceq 'unreachable') { $action = 'retry'; $code = $Reply.Failure }
    elseif ($Reply.Failure) { $action = 'retry'; $code = 'no_answer' }
    elseif ($status -eq 202) {
        if ('accepted', 'duplicate' -ccontains $accepted) { $action = 'sent'; $code = $accepted }
        # La respuesta se ha cortado: quizá esté guardado, y repetirlo no lo duplica.
        elseif ($null -eq $Reply.Text) { $action = 'retry'; $code = 'no_answer' }
    }
    elseif ($script:Rejections.ContainsKey($status) -and $script:Rejections[$status] -ccontains $received) { $action = 'reject'; $code = $received }
    elseif ($status -eq 400 -and $received -ceq 'body_incomplete') { $action = 'retry'; $code = 'incomplete' }
    elseif ($status -eq 401) { $code = 'not_authorized' }
    elseif ($status -eq 403) { $code = 'other_installation' }
    elseif ($status -eq 408) { $action = 'retry'; $code = 'timeout' }
    elseif ($status -eq 429) { $action = 'retry'; $code = 'too_many_requests' }
    # Estos dos quizá los provoque un informe concreto: se conserva, pero no debe impedir el envío de los demás.
    elseif ($status -eq 503 -and $received -ceq 'validation_timeout') { $action = 'skip'; $code = 'validation_timeout' }
    elseif ($status -eq 500) { $action = 'skip'; $code = 'server_error' }
    elseif ($status -gt 500) { $action = 'retry'; $code = 'unavailable' }
    return [pscustomobject]@{ Action = $action; Code = $code; RetryAfter = [long]$Reply.RetryAfter }
}

function Send-KerassReportContent {
    # Envía un informe tal como está en el disco y dice qué hacer con él.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Server,
        [Parameter(Mandatory = $true)][securestring]$Credential,
        [Parameter(Mandatory = $true)][byte[]]$Content,
        [ValidateRange(1, 60)][int]$TimeoutSeconds = 30
    )

    $address = Assert-KerassServer -Server $Server
    if (-not (Test-KerassCertificateCheck)) { throw 'Esta consola tiene modificada la comprobación de certificados. Abre otra y repite el envío.' }
    # Un rechazo puede traer hasta 20 errores: ocupa más que la respuesta a un alta.
    $reply = Invoke-KerassPost -Url ($address + $script:ReportRoute) -Secret $Credential -Body $Content -TimeoutSeconds $TimeoutSeconds -MaxResponseBytes 16384
    Resolve-KerassReportReply -Reply $reply
}

function Get-KerassReplyText {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Code)
    $script:ReplyText[$Code]
}

Export-ModuleMember -Function Read-KerassCodeFile, Test-KerassCredential, Save-KerassCredential, Import-KerassCredential, Test-KerassCredentialStorage, Request-KerassEnrollment, Send-KerassReportContent, Get-KerassReplyText
