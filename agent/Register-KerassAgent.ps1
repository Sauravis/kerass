#Requires -Version 5.1
<#
.SYNOPSIS
    Da de alta este equipo en el servicio central de KERASS.
.DESCRIPTION
    Cambia un código de un solo uso por la credencial del equipo y la guarda cifrada para la cuenta de Windows actual.
    Solo envía el código y el identificador aleatorio de la instalación. No envía ningún informe.
    No necesita permisos de administrador.
.PARAMETER Server
    Dirección del servidor, siempre con https.
.PARAMETER DataDirectory
    Carpeta de datos del agente. Debe ser la misma que usa el diagnóstico.
.PARAMETER Replace
    Sustituye el alta que ya exista. El servidor anula la credencial anterior.
.PARAMETER Code
    Código de alta. Si no se indica, se pide sin mostrarlo en pantalla, que es lo recomendado.
.PARAMETER CodePath
    Archivo con el código, para una cuenta que no tiene pantalla, como LocalService. Se borra al leerlo, antes de
    enviar nada. No admite uno que puedan leer todos los usuarios del equipo.
.EXAMPLE
    .\agent\Register-KerassAgent.ps1
#>
[CmdletBinding()]
param(
    [string]$Server = 'https://127.0.0.1:5443',
    [string]$DataDirectory,
    [switch]$Replace,
    [securestring]$Code,
    [string]$CodePath
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$lock = $null
if (-not $DataDirectory) { $DataDirectory = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'KERASS' }

try {
    foreach ($name in 'Report', 'Queue', 'Server') { Import-Module (Join-Path $PSScriptRoot "src\Kerass.$name.psm1") -Force }

    # Lo primero, para que el código no se quede en el disco aunque falle lo demás.
    if ($CodePath) {
        if ($Code) { throw 'Indica el código de una sola forma: -Code o -CodePath.' }
        $Code = Read-KerassCodeFile -Path $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($CodePath)
    }

    $DataDirectory = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($DataDirectory)
    [void][System.IO.Directory]::CreateDirectory($DataDirectory)
    # El mismo bloqueo que usa el diagnóstico: nunca trabajan los dos a la vez en esta carpeta.
    try { $lock = [System.IO.File]::Open((Join-Path $DataDirectory 'agent.lock'), 'OpenOrCreate', 'ReadWrite', 'None') }
    catch [System.IO.IOException] { throw 'Ya hay otra ejecución del agente en curso.' }

    # Todo lo que puede fallar sin el servidor se comprueba antes de pedir el código.
    if ((Test-KerassCredential -Directory $DataDirectory) -and -not $Replace) {
        throw 'Este equipo ya tiene un alta guardada. Para sustituirla, usa -Replace con un código nuevo.'
    }
    $installationId = Get-KerassInstallationId -Directory $DataDirectory
    Test-KerassCredentialStorage -Directory $DataDirectory

    if (-not $Code) { $Code = Read-Host -Prompt 'Código de alta (no se verá al pegarlo)' -AsSecureString }
    $credential = Request-KerassEnrollment -Server $Server -InstallationId $installationId -Code $Code
    try {
        Save-KerassCredential -Directory $DataDirectory -Server $Server -InstallationId $installationId -Credential $credential
        [void](Import-KerassCredential -Directory $DataDirectory -InstallationId $installationId)
    }
    catch { throw 'El servidor ha aceptado el alta, pero no se ha podido guardar la credencial. Pide otro código para la misma ficha y repite con -Replace.' }

    Write-Host 'Equipo dado de alta. La credencial está guardada y cifrada para esta cuenta de Windows.' -ForegroundColor Green
    Write-Host 'No se ha enviado ningún informe.'
    # La nueva credencial quita la espera tras un rechazo. Lo pendiente para otro servidor no debe llegar a este.
    try {
        $access = Import-KerassCredential -Directory $DataDirectory -InstallationId $installationId
        $moved = Set-KerassQueueServer -Directory $DataDirectory -Server $access.Server
        if ($moved -gt 0) { Write-Host "Se han apartado $moved informes que eran para otro servidor." -ForegroundColor Yellow }
    }
    catch { Write-Host 'El alta es correcta, pero no se ha podido preparar la cola. Se hará en el primer envío.' -ForegroundColor Yellow }
}
catch {
    Write-Host "KERASS no ha podido completar el alta: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
finally {
    if ($lock) { $lock.Dispose() }
}
exit 0
