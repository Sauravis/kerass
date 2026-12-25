#Requires -Version 5.1
<#
.SYNOPSIS
    Una ronda completa del agente: diagnóstico, cola, envío y limpieza de informes antiguos.
.DESCRIPTION
    Está pensado para una tarea programada: no pregunta nada, no muestra datos y termina siempre a tiempo.
    Usa los mismos scripts que se ejecutan a mano. Si el envío falla, los informes se quedan en la cola.
    Si el equipo no está dado de alta, hace el diagnóstico pero no pone nada en la cola ni usa la red.
    Anota una línea por ronda en agent.log, con resultados y cifras. No necesita permisos de administrador.

    Termina con código 0 si todo ha ido bien, 1 si algo ha fallado y 3 si ya había otra ronda en marcha.
.PARAMETER DataDirectory
    Carpeta de datos del agente. Debe ser la misma que se usó en el alta.
.PARAMETER ConfigPath
    Archivo de configuración del diagnóstico.
.PARAMETER DiagnosisSeconds
    Tiempo máximo del diagnóstico.
.PARAMETER SendSeconds
    Tiempo máximo del envío.
#>
[CmdletBinding()]
param(
    [string]$DataDirectory,
    [string]$ConfigPath,
    [ValidateRange(1, 3600)][int]$DiagnosisSeconds = 120,
    # Entre los dos, menos de los 5 minutos que separan dos rondas.
    [ValidateRange(1, 3600)][int]$SendSeconds = 150
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$round = $null; $lock = $null; $ready = $false
$watch = [System.Diagnostics.Stopwatch]::StartNew()
$detail = [ordered]@{}
$result = 'fallida'; $exit = 1

try {
    foreach ($name in 'Queue', 'Round') { Import-Module (Join-Path $PSScriptRoot "src\Kerass.$name.psm1") -Force }
    if (-not $DataDirectory) { $DataDirectory = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'KERASS' }
    $DataDirectory = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($DataDirectory)
    [void][System.IO.Directory]::CreateDirectory($DataDirectory)
    # Un bloqueo propio: agent.lock lo toma cada script por separado.
    try { $round = [System.IO.File]::Open((Join-Path $DataDirectory 'round.lock'), 'OpenOrCreate', 'ReadWrite', 'None') }
    catch [System.IO.IOException] { Write-Host 'Ya hay otra ronda en curso.'; exit 3 }
    $ready = $true

    # Solo mira si hay un alta. Quien la comprueba y la usa es el envío.
    $enrolled = [System.IO.File]::Exists((Join-Path $DataDirectory 'credential.key'))
    $arguments = @('-DataDirectory', $DataDirectory)
    if ($ConfigPath) { $ConfigPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ConfigPath) }
    $step = Invoke-KerassStep -Script (Join-Path $PSScriptRoot 'Invoke-KerassAgent.ps1') -Seconds $DiagnosisSeconds `
        -Argument ($arguments + @(if ($ConfigPath) { '-ConfigPath'; $ConfigPath }) + @(if ($enrolled) { '-Queue' }))
    $detail.diagnostico = if ($step.TimedOut) { 'sin_tiempo' } elseif ($step.Exit -eq 0) { 'correcto' } else { 'fallido' }

    # Aunque el diagnóstico falle, puede haber informes pendientes.
    if (-not $enrolled) { $detail.envio = 'sin_alta' }
    else {
        $step = Invoke-KerassStep -Script (Join-Path $PSScriptRoot 'Send-KerassReport.ps1') -Seconds $SendSeconds -Argument ($arguments + '-Summary')
        $summary = [regex]::Match($step.Output, '(?m)^KERASS: sent=(\d{1,6}) rejected=(\d{1,6}) problem=([a-z_]{1,40})\r?$')
        $detail.envio = if ($step.TimedOut) { 'sin_tiempo' } elseif ($summary.Success) { $summary.Groups[3].Value } else { 'fallido' }
        if ($summary.Success) { $detail.enviados = $summary.Groups[1].Value; $detail.apartados = $summary.Groups[2].Value }
    }
    $detail.pendientes = Get-KerassQueueCount -Directory $DataDirectory

    # La limpieza no trabaja a la vez que un diagnóstico o un envío lanzados a mano.
    try {
        $lock = [System.IO.File]::Open((Join-Path $DataDirectory 'agent.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
        $detail.borrados = Remove-KerassOldReport -Directory $DataDirectory
    }
    catch { $detail.borrados = 'fallido' }

    if ($detail.diagnostico -ceq 'correcto' -and $detail.envio -ceq 'none' -and $detail.borrados -cne 'fallido' -and '0', $null -ccontains $detail['apartados']) { $result = 'correcta'; $exit = 0 }
}
catch { $detail.motivo = 'inesperado' }
finally {
    if ($lock) { $lock.Dispose() }
    if ($ready) {
        $detail.segundos = [int]$watch.Elapsed.TotalSeconds
        try { Write-KerassLog -Directory $DataDirectory -Result $result -Detail $detail } catch { $exit = 1 }
    }
    if ($round) { $round.Dispose() }
}
Write-Host "Ronda ${result}: $(@($detail.Keys | ForEach-Object { "$_=$($detail[$_])" }) -join ' ')"
exit $exit
