#Requires -Version 5.1
<#
.SYNOPSIS
    Arranca o detiene los contenedores de KERASS que ya existen: la base y la API.
.DESCRIPTION
    No crea ni actualiza contenedores, no aplica migraciones y no toca LEVIAIR ni su proxy. Para eso no hay que usar
    'docker compose up', que aplicaría las migraciones pendientes.
    La API empieza siempre con el envío de tickets en pausa. Detenida así, no vuelve sola al abrir Docker.
    Termina con código 0 si ha ido bien y 1 si no.
.EXAMPLE
    .\deploy\Switch-KerassService.ps1 -Action Stop
#>
[CmdletBinding()]
param([Parameter(Mandatory = $true)][ValidateSet('Start', 'Stop')][string]$Action, [ValidatePattern('^[a-z0-9_-]+$')][string]$Project = 'kerass',
    [ValidatePattern('^https://[^/]+$')][string]$Url = 'https://127.0.0.1:5443')

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
foreach ($name in 'Backup', 'Operations') { Import-Module (Join-Path $PSScriptRoot "Kerass.$name.psm1") -Force }

function Wait-Until {
    param([scriptblock]$Test, [string]$Message)
    for ($try = 0; -not (& $Test); $try++) { if ($try -ge 60) { Stop-Step 'plazo' $Message }; Start-Sleep -Seconds 1 }
}
try {
    if (-not (Test-Docker)) { Stop-Step 'sin_docker' 'Docker no responde. Abre Docker Desktop y espera a que arranque.' }
    # Las dos deben existir antes de tocar ninguna.
    $db, $api = foreach ($service in 'db', 'api') {
        $container = Get-ServiceContainer $Project $service
        if ($container.Count -ne 1) { Stop-Step 'contenedor' "No hay un único contenedor '$service'. No se ha cambiado nada." }
        $container
    }
    if ($Action -eq 'Start') {
        if ((Invoke-Docker @('start', $db.Id)).Exit -ne 0) { Stop-Step 'arranque' 'La base no ha arrancado.' }
        Wait-Until { (Invoke-Docker @('exec', $db.Id, 'pg_isready', '-q', '-h', '127.0.0.1', '-U', 'postgres', '-d', 'kerass')).Exit -eq 0 } 'La base no responde. La API no se ha arrancado.'
        if ((Invoke-Docker @('start', $api.Id)).Exit -ne 0) { Stop-Step 'arranque' 'La API no ha arrancado.' }
        Wait-Until { (Get-HttpResult "$Url/health/ready") -ceq '200' } 'La API no responde. Mira el estado con Get-KerassStatus.ps1.'
        Write-Host 'KERASS está en marcha.'
    }
    else {
        # Primero la API: así nadie escribe mientras se cierra la base.
        foreach ($one in @($api.Id, '15'), @($db.Id, '60')) { if ((Invoke-Docker @('stop', '-t', $one[1], $one[0])).Exit -ne 0) { Stop-Step 'parada' 'No se ha podido detener del todo.' } }
        Write-Host 'KERASS está detenido. Los datos se conservan.'
    }
    exit 0
}
catch { Write-Host $(if ((Get-StepCode $_) -ceq 'inesperado') { 'Ha fallado por un error inesperado.' } else { $_.Exception.Message }) -ForegroundColor Red; exit 1 }
