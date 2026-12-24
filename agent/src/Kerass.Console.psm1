# Muestra en pantalla un resumen del informe en español. No añade ni cambia datos.

Set-StrictMode -Version 2.0

$script:StatusText = @{ ok = 'CORRECTO'; warning = 'AVISO'; critical = 'CRÍTICO' }
$script:StatusColor = @{ ok = 'Green'; warning = 'Yellow'; critical = 'Red' }
$script:RuleText = @{
    'disk.low_space'              = 'Poco espacio libre en el disco'
    'disk.unhealthy'              = 'Windows indica un problema de salud en el disco'
    'memory.low_available'        = 'Queda poca memoria disponible'
    'service.stopped'             = 'Servicio supervisado detenido'
    'network.disconnected'        = 'Sin conexión de red válida'
    'network.no_internet'         = 'Windows no detecta acceso a Internet'
    'network.gateway_unreachable' = 'La puerta de enlace no responde'
    'dns.resolution_failed'       = 'No se resuelve ningún nombre de dominio'
    'dns.internal_failed'         = 'No se resuelve ningún nombre interno: posible fallo del DNS de la red'
    'dns.external_failed'         = 'No se resuelve ningún nombre externo'
    'dns.name_failed'             = 'No se resuelve un nombre de dominio'
}

function Show-KerassSummary {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)]$Report, [Parameter(Mandatory = $true)][string]$Path)

    Write-Host ''
    Write-Host 'KERASS - Diagnóstico local'
    Write-Host 'Estado general: ' -NoNewline
    Write-Host $script:StatusText[$Report.overall_status] -ForegroundColor $script:StatusColor[$Report.overall_status]
    Write-Host ''

    foreach ($check in $Report.checks) {
        $detail = if ($check.status -eq 'ok') {
            @($check.values.Keys | ForEach-Object { "$_=$($check.values[$_])" }) -join '  '
        }
        else { "$($check.status) ($($check.error_code))" }
        Write-Host ('  {0,-21} {1,-12} {2}' -f $check.id, $check.target, $detail)
    }

    Write-Host ''
    if (@($Report.findings).Count -eq 0) { Write-Host 'Hallazgos: ninguno' }
    else {
        Write-Host 'Hallazgos:'
        foreach ($finding in $Report.findings) {
            Write-Host ('  [{0}] {1} ({2})' -f $script:StatusText[$finding.severity], $script:RuleText[$finding.rule], $finding.target) `
                -ForegroundColor $script:StatusColor[$finding.severity]
        }
    }
    $unknown = @($Report.checks | Where-Object { $_.status -ne 'ok' }).Count
    if ($unknown -gt 0) { Write-Host "Comprobaciones que no se pudieron medir: $unknown" -ForegroundColor Yellow }
    Write-Host ''
    Write-Host "Informe guardado en: $Path"
}

Export-ModuleMember -Function Show-KerassSummary
