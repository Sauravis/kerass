#Requires -Version 5.1
<#
.SYNOPSIS
    Crea deploy\.env con contraseñas aleatorias para la base de datos local.
.DESCRIPTION
    No las muestra. Si el archivo ya existe, no lo cambia: la base de datos dejaría de reconocerlas.
#>
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$path = Join-Path $PSScriptRoot '.env'
if (Test-Path -LiteralPath $path) {
    Write-Host 'deploy\.env ya existe. No se ha cambiado.'
    exit 0
}

$random = [System.Security.Cryptography.RandomNumberGenerator]::Create()
$lines = foreach ($name in 'SUPERUSER', 'OWNER', 'API', 'ADMIN') {
    $bytes = New-Object byte[] 32
    $random.GetBytes($bytes)
    # Solo cifras y letras: no hay que preocuparse por caracteres especiales.
    "KERASS_DB_${name}_PASSWORD=$([System.BitConverter]::ToString($bytes).Replace('-', '').ToLowerInvariant())"
}
$random.Dispose()
[System.IO.File]::WriteAllText($path, (($lines -join "`n") + "`n"), (New-Object System.Text.UTF8Encoding($false)))
Write-Host 'Creado deploy\.env con contraseñas aleatorias.'
