# Alta del equipo en el servicio central y credencial protegida. Es el único módulo que usa la red.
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
$script:MaxResponseBytes = 4096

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

function Read-KerassResponse {
    # Lee la respuesta con un máximo de tamaño y de tiempo. $null si no llega entera o es demasiado grande.
    param([Parameter(Mandatory = $true)]$Response, [Parameter(Mandatory = $true)]$Watch, [Parameter(Mandatory = $true)][int]$TimeoutMs)

    $buffer = New-Object byte[] ($script:MaxResponseBytes + 1)
    $length = 0
    try {
        $stream = $Response.GetResponseStream()
        do {
            $read = $stream.Read($buffer, $length, $buffer.Length - $length)
            $length += $read
            if ($length -gt $script:MaxResponseBytes -or $Watch.ElapsedMilliseconds -gt $TimeoutMs) { return $null }
        } while ($read -gt 0)
    }
    catch { return $null }
    return [System.Text.Encoding]::UTF8.GetString($buffer, 0, $length)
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
    # Alguien pudo desactivar la comprobación de certificados en esta misma consola: así no se envía nada.
    if ($null -ne [System.Net.ServicePointManager]::ServerCertificateValidationCallback) {
        throw 'Esta consola tiene modificada la comprobación de certificados. Abre otra y repite el alta.'
    }
    $plainCode = (Get-KerassPlainText -Secret $Code).Trim()
    if ($plainCode -cnotmatch '\Akerass_enroll_[A-Za-z0-9_-]{43}\z') {
        throw 'El código de alta no tiene la forma esperada. Cópialo entero. No se ha enviado nada.'
    }

    $maybeUsed = 'No se sabe si el código se ha gastado: prueba otra vez con el mismo y, si se rechaza, pide otro para la misma ficha.'
    $previousProtocol = [System.Net.ServicePointManager]::SecurityProtocol
    $response = $null
    try {
        # TLS 1.2: sin esto, Windows 10 aceptaría también versiones antiguas.
        [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12
        $request = [System.Net.WebRequest]::CreateHttp($address + $script:EnrollRoute)
        $request.Method = 'POST'
        $request.ContentType = 'application/json'
        $request.Timeout = $TimeoutSeconds * 1000
        $request.ReadWriteTimeout = $TimeoutSeconds * 1000
        # Sin redirecciones ni proxy: el código solo puede llegar a la dirección indicada.
        $request.AllowAutoRedirect = $false
        $request.Proxy = $null
        $request.KeepAlive = $false
        $request.ServicePoint.Expect100Continue = $false
        $request.Headers.Add('Authorization', "Bearer $plainCode")
        $body = [System.Text.Encoding]::UTF8.GetBytes('{"installation_id":"' + $InstallationId + '"}')
        $request.ContentLength = $body.Length

        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        try {
            $stream = $request.GetRequestStream()
            $stream.Write($body, 0, $body.Length)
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
                if ('TrustFailure', 'SecureChannelFailure' -ccontains $status) {
                    throw 'Windows no confía en el certificado del servidor, o no es el de esa dirección. No se ha enviado el código.'
                }
                if ('ConnectFailure', 'NameResolutionFailure' -ccontains $status) {
                    throw 'No se puede conectar con el servidor. No se ha enviado el código.'
                }
                throw "El servidor no ha contestado. $maybeUsed"
            }
        }
        catch { throw "Se ha cortado la conexión con el servidor. $maybeUsed" }

        switch ([int]$response.StatusCode) {
            201 {
                $text = Read-KerassResponse -Response $response -Watch $watch -TimeoutMs ($TimeoutSeconds * 1000)
                $match = [regex]::Match([string]$text, '\A\s*\{\s*"credential"\s*:\s*"(kerass_agent_[A-Za-z0-9_-]{43})"\s*\}\s*\z')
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
    finally {
        if ($response) { $response.Dispose() }
        [System.Net.ServicePointManager]::SecurityProtocol = $previousProtocol
    }
}

Export-ModuleMember -Function Test-KerassCredential, Save-KerassCredential, Import-KerassCredential, Test-KerassCredentialStorage, Request-KerassEnrollment
