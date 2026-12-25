#Requires -Version 5.1
<#
.SYNOPSIS
    Envía al servicio central de KERASS los informes que esperan en la cola.
.DESCRIPTION
    Solo envía lo que el diagnóstico puso en la cola con -Queue, y solo si el equipo está dado de alta.
    Hace una ronda y termina. Si el servidor falla, los informes se conservan para otra ronda.
    No necesita permisos de administrador y no ejecuta nada que indique el servidor.
.PARAMETER DataDirectory
    Carpeta de datos del agente. Debe ser la misma que usan el diagnóstico y el alta.
.PARAMETER Now
    Lo intenta aunque todavía no haya terminado la espera tras un fallo.
.PARAMETER Summary
    Añade una última línea con cifras y un motivo de una lista fija. La usa Invoke-KerassRound.ps1.
.EXAMPLE
    .\agent\Send-KerassReport.ps1
#>
[CmdletBinding()]
param([string]$DataDirectory, [switch]$Now, [switch]$Summary)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$lock = $null
$problem = $false
# Para el resumen: none, waiting (falta la espera tras un fallo), busy, credential, error o el código de la respuesta.
$sent = 0; $rejected = 0; $reason = 'error'
if (-not $DataDirectory) { $DataDirectory = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'KERASS' }

try {
    foreach ($name in 'Report', 'Queue', 'Server') { Import-Module (Join-Path $PSScriptRoot "src\Kerass.$name.psm1") -Force }

    $DataDirectory = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($DataDirectory)
    if (-not (Test-KerassCredential -Directory $DataDirectory)) { throw 'Este equipo no está dado de alta.' }
    # El mismo bloqueo que usan el diagnóstico y el alta: nunca trabajan a la vez en esta carpeta.
    try { $lock = [System.IO.File]::Open((Join-Path $DataDirectory 'agent.lock'), 'OpenOrCreate', 'ReadWrite', 'None') }
    catch [System.IO.IOException] { $reason = 'busy'; throw 'Ya hay otra ejecución del agente en curso.' }

    $reason = 'credential'
    $installationId = Get-KerassInstallationId -Directory $DataDirectory
    $access = Import-KerassCredential -Directory $DataDirectory -InstallationId $installationId
    $reason = 'error'

    $state = Limit-KerassQueue -Directory $DataDirectory
    if ($state.Server -cne $access.Server) {
        $moved = Set-KerassQueueServer -Directory $DataDirectory -Server $access.Server
        if ($moved -gt 0) { Write-Host "Se han apartado $moved informes que eran para otro servidor." -ForegroundColor Yellow }
        $state = Get-KerassQueueState -Directory $DataDirectory
    }

    $wait = Get-KerassQueueWait -State $state
    if ((Get-KerassQueueCount -Directory $DataDirectory) -eq 0) { $reason = 'none'; Write-Host 'No hay informes pendientes de enviar.' }
    elseif ($wait -gt 0 -and -not $Now) {
        $reason = 'waiting'
        Write-Host "El último envío falló. Faltan $([math]::Ceiling($wait / 60)) minutos para el siguiente intento. Para no esperar, usa -Now."
    }
    else {
        $round = Invoke-KerassQueueRound -Directory $DataDirectory -InstallationId $installationId -Send {
            param($Bytes)
            Send-KerassReportContent -Server $access.Server -Credential $access.Credential -Content $Bytes
        }
        if ($round.Sent -gt 0) { Write-Host "Informes entregados: $($round.Sent) (ya los tenía el servidor: $($round.Duplicates))." -ForegroundColor Green }
        if ($round.Rejected -gt 0) { Write-Host "Informes apartados en la carpeta rejected: $($round.Rejected). El motivo está en el nombre." -ForegroundColor Yellow }
        if ($round.Problem) {
            Write-Host "$(Get-KerassReplyText -Code $round.Problem) Siguiente intento en $([math]::Ceiling($round.WaitSeconds / 60)) minutos." -ForegroundColor Red
        }
        if ($round.Pending -gt 0) { Write-Host "Informes que siguen en la cola: $($round.Pending)." }
        $sent = $round.Sent; $rejected = $round.Rejected; $reason = if ($round.Problem) { $round.Problem } else { 'none' }
        $problem = [bool]$round.Problem -or $round.Rejected -gt 0
    }
}
catch {
    Write-Host "KERASS no ha podido enviar los informes: $($_.Exception.Message)" -ForegroundColor Red
    $problem = $true
}
finally {
    if ($lock) { $lock.Dispose() }
}
if ($Summary) { Write-Host "KERASS: sent=$sent rejected=$rejected problem=$reason" }
# 0: no ha habido ningún problema. 1: algo no se ha podido entregar o se ha apartado.
if ($problem) { exit 1 }
exit 0
