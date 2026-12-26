#Requires -Version 5.1
<#
.SYNOPSIS
    Dice si KERASS está correcto, detenido o no disponible, y por qué.
.DESCRIPTION
    Comprueba Docker, la base, la API, el certificado, la última copia, el espacio libre y las tareas programadas.
    Solo lee: no arranca, detiene ni cambia nada, y no mira los contenedores de otros proyectos.

    Códigos de salida: 0 correcto, 1 no disponible, 2 detenido y 3 correcto con avisos.
.PARAMETER Notify
    Muestra además una notificación de Windows si hay una avería o un aviso. Repite el mismo como mucho cada 12 horas,
    y no avisa si el servicio se ha detenido con normalidad. Guarda en la carpeta de copias cuándo avisó.
.PARAMETER MinimumFreeGB
    Avisa si queda menos espacio libre.
.PARAMETER Project
    Proyecto de Docker. Solo lo cambian las pruebas, igual que -Url y -BackupDirectory.
.EXAMPLE
    .\deploy\Get-KerassStatus.ps1
#>
[CmdletBinding()]
param([switch]$Notify, [ValidateRange(0, 1000000)][double]$MinimumFreeGB = 10, [ValidatePattern('^[a-z0-9_-]+$')][string]$Project = 'kerass',
    [ValidatePattern('^https://[^/]+$')][string]$Url = 'https://127.0.0.1:5443', [string]$BackupDirectory)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
foreach ($name in 'Backup', 'Operations') { Import-Module (Join-Path $PSScriptRoot "Kerass.$name.psm1") -Force }

try {
    $directory = if ($BackupDirectory) { [IO.Path]::GetFullPath($BackupDirectory) } else { Get-DefaultDirectory }
    $status = Get-ServiceStatus $Project $Url $directory $MinimumFreeGB
    $labels = @{ bien = 'bien  '; aviso = 'aviso '; mal = 'MAL   '; parado = 'parado'; nada = '-     ' }
    foreach ($check in $status.Checks) { Write-Host "[$($labels[$check.State])] $($check.Name): $($check.Text)" }
    Write-Host "Servicio: $($status.Service)"
    if ($Notify) {
        try { $result = Send-Notice $status (Initialize-Directory $directory) }
        catch {
            # Sin una carpeta segura no se puede recordar cuándo avisó, pero callarse sería peor: avisa cada vez.
            $first = @($status.Checks | Where-Object { 'mal', 'aviso' -ccontains $_.State } | Sort-Object { $_.Code -cne 'copias_permisos' } | Select-Object -First 3)
            $result = if ($status.Exit -ne 2 -and $first.Count -and -not (Show-Notice "KERASS: $($status.Service.ToLowerInvariant())" (@($first | ForEach-Object { "$($_.Name): $($_.Text)" }) -join ' '))) { 'no_disponible' }
        }
        if ($result -ceq 'no_disponible') { Write-Host 'No se ha podido mostrar la notificación.' }
    }
    exit $status.Exit
}
catch { Write-Host 'No se ha podido comprobar el estado por un error inesperado.' -ForegroundColor Red; exit 1 }
