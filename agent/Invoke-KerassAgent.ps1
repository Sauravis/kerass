#Requires -Version 5.1
<#
.SYNOPSIS
    Ejecuta un diagnóstico local de Windows y guarda un informe JSON.
.DESCRIPTION
    Solo lee el estado del equipo. No repara nada, no necesita permisos de administrador
    y no envía el informe a ningún sitio. Con -Queue lo deja además en la cola local, para enviarlo después
    con otra orden: Send-KerassReport.ps1.
.PARAMETER ConfigPath
    Archivo de configuración. Por defecto, config\agent.config.json.
.PARAMETER DataDirectory
    Carpeta donde se guardan la identidad del agente y los informes.
.PARAMETER Queue
    Deja una copia del informe en la cola de envío. Tampoco así usa la red.
.EXAMPLE
    .\agent\Invoke-KerassAgent.ps1
#>
[CmdletBinding()]
param(
    [string]$ConfigPath,
    [string]$DataDirectory,
    [switch]$Queue
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$agentVersion = '0.1.0'
$source = Join-Path $PSScriptRoot 'src'
$lock = $null
$blocked = $false

# Los valores por defecto se calculan aquí y no en 'param': en PowerShell 5.1, $PSScriptRoot
# todavía está vacío en ese punto cuando el script se inicia con 'powershell -File'.
if (-not $ConfigPath) { $ConfigPath = Join-Path $PSScriptRoot 'config\agent.config.json' }
if (-not $DataDirectory) { $DataDirectory = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'KERASS' }

try {
    foreach ($name in 'Config', 'Runner', 'Report', 'Rules', 'Console') {
        Import-Module (Join-Path $source "Kerass.$name.psm1") -Force
    }
    $config = Import-KerassConfig -Path $ConfigPath

    # Las clases de .NET no conocen la carpeta actual de PowerShell: se les da una ruta completa.
    $DataDirectory = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($DataDirectory)
    [void][System.IO.Directory]::CreateDirectory($DataDirectory)
    try {
        # Mientras este archivo esté abierto en exclusiva, otra ejecución no puede empezar.
        $lock = [System.IO.File]::Open((Join-Path $DataDirectory 'agent.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
    }
    catch [System.IO.IOException] { throw 'Ya hay otra ejecución del agente en curso.' }

    $installationId = Get-KerassInstallationId -Directory $DataDirectory
    $watch = [System.Diagnostics.Stopwatch]::StartNew()

    # 1. Recopilar. Cada área se ejecuta por separado y con su propio límite de tiempo.
    $collectors = @(
        @{ FunctionName = 'Get-KerassCpu'; CheckId = 'cpu.usage'; Parameters = @{ SampleCount = [int]$config.cpu_samples } }
        @{ FunctionName = 'Get-KerassMemory'; CheckId = 'memory.usage'; Parameters = @{} }
        @{ FunctionName = 'Get-KerassDisk'; CheckId = 'disk.free_space'; Parameters = @{} }
        @{ FunctionName = 'Get-KerassService'; CheckId = 'service.state'; Parameters = @{ Name = [string[]]@($config.services) } }
        @{ FunctionName = 'Get-KerassNetwork'; CheckId = 'network.adapter'; Parameters = @{} }
    )
    # Los nombres internos se miden aparte: si los externos agotan el tiempo, no se pierde su resultado.
    $internalProbes = @($config.dns_probes | Where-Object { $_.scope -eq 'internal' })
    $externalProbes = @($config.dns_probes | Where-Object { $_.scope -eq 'external' })
    if ($internalProbes.Count -gt 0) {
        $collectors += @{ FunctionName = 'Get-KerassDns'; CheckId = 'dns.resolve'; Target = 'internal'; Parameters = @{ Probe = $internalProbes } }
    }
    if ($externalProbes.Count -gt 0) {
        $target = if ($internalProbes.Count -gt 0 -or $config.external_access -eq 'not_expected') { 'external' } else { 'all' }
        $collectors += @{ FunctionName = 'Get-KerassDns'; CheckId = 'dns.resolve'; Target = $target; Parameters = @{ Probe = $externalProbes } }
    }
    $raw = foreach ($collector in $collectors) {
        Invoke-KerassCollector @collector -ModulePath (Join-Path $source 'Kerass.Collectors.psm1') -TimeoutSeconds $config.timeout_seconds
    }

    # 2. Normalizar: solo pasan los campos permitidos.
    $checks = @($raw | ForEach-Object { ConvertTo-KerassSafeCheck -Check $_ })
    $blocked = @($checks | Where-Object { $_.status -eq 'timeout' }).Count -gt 0

    # 3. Diagnosticar con las reglas y los umbrales de la configuración.
    $expectation = @{ Probe = @($config.dns_probes); ExternalAccess = $config.external_access }
    $findings = @(Get-KerassFinding -Check $checks -Rules $config.rules @expectation)
    $relevant = @(Select-KerassRelevantCheck -Check $checks @expectation)
    $overall = Get-KerassOverallStatus -Check $relevant -Finding $findings

    # 4. Construir el informe, guardarlo y mostrar el resumen.
    $counters = @{}
    if ($Queue) {
        Import-Module (Join-Path $source 'Kerass.Queue.psm1') -Force
        # Lo que había antes de este informe, y el total descartado desde que existe la cola.
        $counters.DroppedReports = (Limit-KerassQueue -Directory $DataDirectory).Dropped
        $counters.QueuedReports = Get-KerassQueueCount -Directory $DataDirectory
    }
    $report = New-KerassReport -InstallationId $installationId -AgentVersion $agentVersion -System (Get-KerassSystemInfo) `
        -OverallStatus $overall -Check $checks -Finding $findings -DurationMs $watch.ElapsedMilliseconds @counters
    $path = Save-KerassReport -Report $report -Directory (Join-Path $DataDirectory 'reports')
    Show-KerassSummary -Report $report -Path $path
    if ($Queue) {
        try { Add-KerassQueuedReport -Directory $DataDirectory -Path $path }
        catch { throw 'el informe está guardado, pero no se ha podido poner en la cola de envío.' }
        Write-Host 'Informe en la cola. Todavía no se ha enviado.'
    }
}
catch {
    Write-Host "KERASS no ha podido completar el diagnóstico: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
finally {
    if ($lock) { $lock.Dispose() }
}
# Con un recopilador bloqueado, 'exit' esperaría a que terminase y el proceso podría quedar colgado.
# Solo se fuerza el cierre si PowerShell se abrió para este script (-File): en una consola
# interactiva, forzarlo cerraría la ventana del usuario.
$startedWithFile = @([Environment]::GetCommandLineArgs() | Where-Object { $_ -match '^[-/]f(i(l(e)?)?)?$' }).Count -gt 0
if ($blocked -and $startedWithFile) { [Environment]::Exit(0) }

# 0 significa que el agente funcionó, aunque haya encontrado problemas en el equipo.
exit 0
