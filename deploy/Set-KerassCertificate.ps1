#Requires -Version 5.1
<#
.SYNOPSIS
    Comprueba, instala o retira la confianza de Windows en el certificado de desarrollo de KERASS.
.DESCRIPTION
    Solo usa la parte pública y solo el almacén del usuario actual: Cert:\CurrentUser\Root.
    Sin -Action, únicamente muestra el certificado. Instalar y retirar exigen indicar su huella SHA-256
    completa, y Windows pide además confirmación. Con -WhatIf no se cambia nada.
.EXAMPLE
    .\deploy\Set-KerassCertificate.ps1
.EXAMPLE
    .\deploy\Set-KerassCertificate.ps1 -Action Install -Sha256 <huella>
.EXAMPLE
    .\deploy\Set-KerassCertificate.ps1 -Action Remove -Sha256 <huella>
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [ValidateSet('Show', 'Install', 'Remove')][string]$Action = 'Show',
    [string]$Sha256
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

# Los nombres que incluye "dotnet dev-certs". Uno distinto impide instalarlo.
$knownNames = 'localhost', '*.dev.localhost', '*.dev.internal', 'host.docker.internal', 'host.containers.internal', '127.0.0.1', '::1'

function Get-KerassFingerprint {
    param([Parameter(Mandatory = $true)]$Certificate)
    $algorithm = [System.Security.Cryptography.SHA256]::Create()
    try { [System.BitConverter]::ToString($algorithm.ComputeHash($Certificate.RawData)).Replace('-', ':') }
    finally { $algorithm.Dispose() }
}

function ConvertTo-KerassFingerprint {
    # Admite la huella con o sin separadores, pero siempre completa.
    param([string]$Text)
    $digits = ($Text -replace '[\s:-]', '').ToUpperInvariant()
    if ($digits -notmatch '^[0-9A-F]{64}$') { throw 'Indica con -Sha256 la huella SHA-256 completa: 64 cifras hexadecimales.' }
    ($digits -split '(..)' | Where-Object { $_ }) -join ':'
}

function ConvertFrom-KerassPem {
    param([Parameter(Mandatory = $true)][string]$Text)
    if ($Text -match 'PRIVATE') { throw 'El texto contiene una clave privada. No se continúa.' }
    $found = [regex]::Matches($Text, '-----BEGIN CERTIFICATE-----([A-Za-z0-9+/=\s]+)-----END CERTIFICATE-----')
    if ($found.Count -ne 1) { throw 'Se esperaba exactamente un certificado.' }
    New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 -ArgumentList (, [System.Convert]::FromBase64String($found[0].Groups[1].Value))
}

function Get-KerassAlternativeName {
    # Lee los bytes: el texto que da Windows cambia con el idioma. Una entrada de otro tipo se muestra como desconocida.
    param([Parameter(Mandatory = $true)]$Certificate)
    $extension = $Certificate.Extensions['2.5.29.17']
    if (-not $extension) { return }
    $data = $extension.RawData
    $position = if ($data[1] -lt 0x80) { 2 } else { 2 + ($data[1] -band 0x7F) }
    while ($position -lt $data.Length) {
        $type = $data[$position]
        $length = $data[$position + 1]
        if ($length -ge 0x80) { throw 'El certificado contiene un nombre demasiado largo.' }
        $value = [byte[]]@($data[($position + 2)..($position + 1 + $length)])
        if ($type -eq 0x82) { [System.Text.Encoding]::ASCII.GetString($value) }
        elseif ($type -eq 0x87) { (New-Object System.Net.IPAddress -ArgumentList (, $value)).ToString() }
        else { "desconocido (tipo $type)" }
        $position += 2 + $length
    }
}

function Get-KerassCertificateProblem {
    # Devuelve los motivos para no confiar en el certificado. Sin motivos, no devuelve nada.
    param([Parameter(Mandatory = $true)]$Certificate, [datetime]$Now = (Get-Date))
    if ($Certificate.HasPrivateKey) { 'Incluye la clave privada.' }
    if ($Certificate.Subject -ne 'CN=localhost' -or $Certificate.Issuer -ne 'CN=localhost') { 'No es un certificado autofirmado de localhost.' }
    if ($Now -lt $Certificate.NotBefore -or $Now -gt $Certificate.NotAfter) { 'No está vigente.' }
    if (($Certificate.NotAfter - $Certificate.NotBefore).TotalDays -gt 366) { 'Dura más de un año.' }

    $constraints = $Certificate.Extensions['2.5.29.19']
    if (-not $constraints -or -not $constraints.Critical) { 'No declara de forma obligatoria si es una autoridad certificadora.' }
    elseif ($constraints.CertificateAuthority) { 'ES UNA AUTORIDAD CERTIFICADORA: podría firmar otros certificados.' }
    $keyUsage = $Certificate.Extensions['2.5.29.15']
    if (-not $keyUsage -or ([int]$keyUsage.KeyUsages -band [int][System.Security.Cryptography.X509Certificates.X509KeyUsageFlags]'KeyCertSign, CrlSign')) { 'Su clave puede firmar certificados, o no indica para qué sirve.' }
    $purposes = $Certificate.Extensions['2.5.29.37']
    if (-not $purposes -or (@($purposes.EnhancedKeyUsages | ForEach-Object { $_.Value }) -join ',') -ne '1.3.6.1.5.5.7.3.1') { 'No sirve exclusivamente para autenticar servidores.' }

    $names = @(Get-KerassAlternativeName -Certificate $Certificate)
    if ($names -notcontains 'localhost') { 'No cubre localhost.' }
    foreach ($name in $names) { if ($knownNames -notcontains $name) { "Contiene un nombre no previsto: $name" } }
    if ($Certificate.PublicKey.Oid.Value -ne '1.2.840.113549.1.1.1' -or $Certificate.PublicKey.Key.KeySize -lt 2048) { 'La clave no es RSA de 2.048 bits o más.' }
    if ($Certificate.SignatureAlgorithm.Value -ne '1.2.840.113549.1.1.11') { 'No está firmado con SHA-256.' }
}

function Find-KerassCertificate {
    # Compara el certificado entero mediante SHA-256: otro con el mismo nombre no coincide.
    param([Parameter(Mandatory = $true)]$Store, [Parameter(Mandatory = $true)][string]$Fingerprint)
    @($Store.Certificates | Where-Object { (Get-KerassFingerprint -Certificate $_) -eq $Fingerprint })
}

function Add-KerassTrust {
    param([Parameter(Mandatory = $true)]$Store, [Parameter(Mandatory = $true)]$Certificate)
    if ($Certificate.HasPrivateKey) { throw 'Solo se puede instalar la parte pública.' }
    $Store.Add($Certificate)
}

function Remove-KerassTrust {
    # Retira solo la coincidencia exacta y comprueba que los demás siguen ahí.
    param([Parameter(Mandatory = $true)]$Store, [Parameter(Mandatory = $true)][string]$Fingerprint)
    $others = @($Store.Certificates | ForEach-Object { Get-KerassFingerprint -Certificate $_ } | Where-Object { $_ -ne $Fingerprint })
    foreach ($match in @(Find-KerassCertificate -Store $Store -Fingerprint $Fingerprint)) { $Store.Remove($match) }
    $left = @($Store.Certificates | ForEach-Object { Get-KerassFingerprint -Certificate $_ })
    if ($left -contains $Fingerprint) { throw 'El certificado sigue instalado.' }
    if (@($others | Where-Object { $left -notcontains $_ }).Count -gt 0) { throw 'Falta algún otro certificado del almacén. Revísalo con certmgr.msc.' }
}

function Get-KerassCertificate {
    # Se lee del contenedor de la API, y solo el archivo público. No se crea ninguna copia en disco.
    $text = & docker compose -f (Join-Path $PSScriptRoot 'compose.yaml') exec -T api cat /certificates/kerass.pem
    if ($LASTEXITCODE -ne 0) { throw 'No se ha podido leer el certificado. ¿Está arrancada la API?' }
    ConvertFrom-KerassPem -Text ($text -join "`n")
}

function Open-KerassTrustStore {
    param([Parameter(Mandatory = $true)][string]$Access)
    $store = New-Object System.Security.Cryptography.X509Certificates.X509Store -ArgumentList 'Root', 'CurrentUser'
    $store.Open($Access)
    $store
}

# Al cargarlo con ". archivo", por ejemplo para probarlo, solo se definen las funciones.
if ($MyInvocation.InvocationName -eq '.') { return }

$target = 'Cert:\CurrentUser\Root'
$store = $null
try {
    if ($Action -eq 'Remove') {
        # No necesita Docker: se puede retirar aunque KERASS ya no exista.
        $fingerprint = ConvertTo-KerassFingerprint -Text $Sha256
        $store = Open-KerassTrustStore -Access 'ReadOnly'
        $found = Find-KerassCertificate -Store $store -Fingerprint $fingerprint
        if (@($found).Count -eq 0) { Write-Host 'Ese certificado no está instalado. No se ha cambiado nada.'; exit 0 }
        # Esta herramienta no retira certificados que no sean los suyos, aunque se indique su huella.
        if (@($found)[0].Subject -ne 'CN=localhost') { throw 'Esa huella pertenece a otro certificado, que no es de KERASS.' }
        if ($PSCmdlet.ShouldProcess($target, "Retirar solo el certificado $fingerprint")) {
            $store.Close()
            $store = Open-KerassTrustStore -Access 'ReadWrite'
            Remove-KerassTrust -Store $store -Fingerprint $fingerprint
            Write-Host 'Certificado retirado. Los demás no han cambiado.'
        }
        exit 0
    }

    $certificate = Get-KerassCertificate
    $fingerprint = Get-KerassFingerprint -Certificate $certificate
    $problems = @(Get-KerassCertificateProblem -Certificate $certificate)
    $store = Open-KerassTrustStore -Access 'ReadOnly'
    $installed = @(Find-KerassCertificate -Store $store -Fingerprint $fingerprint).Count -gt 0

    Write-Host "Sujeto y emisor: $($certificate.Subject) / $($certificate.Issuer)"
    Write-Host "Vigencia (UTC):  $($certificate.NotBefore.ToUniversalTime().ToString('yyyy-MM-dd HH:mm')) a $($certificate.NotAfter.ToUniversalTime().ToString('yyyy-MM-dd HH:mm'))"
    Write-Host "Nombres:         $(@(Get-KerassAlternativeName -Certificate $certificate) -join ', ')"
    Write-Host "Clave privada:   $(if ($certificate.HasPrivateKey) { 'INCLUIDA' } else { 'no incluida' })"
    Write-Host "SHA-256:         $fingerprint"
    Write-Host "SHA-1:           $(($certificate.Thumbprint -split '(..)' | Where-Object { $_ }) -join ':')"
    Write-Host "Instalado en $target`: $(if ($installed) { 'sí' } else { 'no' })"
    if ($problems.Count -gt 0) { throw "El certificado no cumple los requisitos:`n- $($problems -join "`n- ")" }
    Write-Host 'Comprobaciones:  correctas. Es solo de servidor y no es una autoridad certificadora.'

    if ($Action -eq 'Install') {
        if ((ConvertTo-KerassFingerprint -Text $Sha256) -ne $fingerprint) { throw 'La huella indicada no es la de este certificado. No se ha instalado.' }
        if ($installed) { Write-Host 'Ya estaba instalado. No se ha cambiado nada.' }
        elseif ($PSCmdlet.ShouldProcess($target, "Confiar en el certificado $fingerprint")) {
            $store.Close()
            $store = Open-KerassTrustStore -Access 'ReadWrite'
            Add-KerassTrust -Store $store -Certificate $certificate
            if (@(Find-KerassCertificate -Store $store -Fingerprint $fingerprint).Count -ne 1) { throw 'Windows no ha instalado el certificado.' }
            Write-Host 'Certificado instalado para el usuario actual.'
        }
    }
    exit 0
}
catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    exit 1
}
finally {
    if ($store) { $store.Close() }
}
