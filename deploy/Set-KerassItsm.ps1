#Requires -Version 5.1
<#
.SYNOPSIS
    Guarda en deploy\.env la cuenta de LEVIAIR que usará KERASS.
.DESCRIPTION
    Pide la contraseña sin mostrarla y conserva lo demás del archivo y sus permisos. No conecta con nada ni activa el envío.
    Repetirlo sustituye los datos anteriores. Con -Remove los quita.
.EXAMPLE
    .\deploy\Set-KerassItsm.ps1 -OrganizationId <id> -Email kerass@empresa.example -CategoryId 9
#>
[CmdletBinding(DefaultParameterSetName = 'Set')]
param(
    [Parameter(Mandatory = $true, ParameterSetName = 'Set')][guid]$OrganizationId,
    [Parameter(Mandatory = $true, ParameterSetName = 'Set')][ValidatePattern('^[^\s@''"\\]+@[^\s@''"\\]+$')][string]$Email,
    [Parameter(Mandatory = $true, ParameterSetName = 'Set')][ValidateRange(1, 2147483647)][int]$CategoryId,
    [Parameter(ParameterSetName = 'Set')][ValidateRange(1, 20)][int]$MaxPerHour = 2,
    [Parameter(ParameterSetName = 'Set')][securestring]$Password,
    [Parameter(Mandatory = $true, ParameterSetName = 'Remove')][switch]$Remove,
    [string]$Path = (Join-Path $PSScriptRoot '.env')
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

if (-not (Test-Path -LiteralPath $Path)) { throw 'Falta deploy\.env. Créalo antes con New-KerassEnv.ps1.' }
$Path = (Resolve-Path -LiteralPath $Path).ProviderPath
$lines = @([System.IO.File]::ReadAllLines($Path) | Where-Object { $_ -notmatch '^\s*KERASS_ITSM_(ORGANIZATION_ID|EMAIL|PASSWORD|CATEGORY_ID|MAX_PER_HOUR)\s*=' })

if (-not $Remove) {
    if ($null -eq $Password) { $Password = Read-Host 'Contraseña de la cuenta de LEVIAIR' -AsSecureString }
    $plain = (New-Object System.Management.Automation.PSCredential('x', $Password)).GetNetworkCredential().Password
    # Las comillas simples evitan que Compose interprete signos como el dólar.
    if ($plain.Length -eq 0 -or $plain -match "['\\\r\n]") { throw 'La contraseña no puede estar vacía ni contener comillas simples o barras invertidas.' }
    $lines += "KERASS_ITSM_ORGANIZATION_ID=$OrganizationId", "KERASS_ITSM_EMAIL='$Email'", "KERASS_ITSM_PASSWORD='$plain'",
        "KERASS_ITSM_CATEGORY_ID=$CategoryId", "KERASS_ITSM_MAX_PER_HOUR=$MaxPerHour"
    $plain = $null
}

# Se escribe aparte y se cambia de una vez: una interrupción no puede dejar a medias las contraseñas de la base de datos.
$new = "$Path.new"
$user = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
New-Item -ItemType File -Path $new -Force | Out-Null
try {
    icacls.exe $new /inheritance:r /grant:r "*${user}:F" '*S-1-5-32-544:F' '*S-1-5-18:F' | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'No se han podido restringir los permisos. No se ha cambiado nada.' }
    [System.IO.File]::WriteAllText($new, (($lines -join "`n") + "`n"), (New-Object System.Text.UTF8Encoding($false)))
    [System.IO.File]::Replace($new, $Path, [NullString]::Value)
}
finally { if (Test-Path -LiteralPath $new) { Remove-Item -LiteralPath $new } }
if ($Remove) { Write-Host 'Datos de LEVIAIR retirados de deploy\.env.' }
else { Write-Host 'Datos de LEVIAIR guardados en deploy\.env. El envío sigue sin activar.' }
