# Reglas de diagnóstico: reciben comprobaciones ya normalizadas y devuelven hallazgos.
# No leen el sistema, así que se pueden probar con datos inventados.

Set-StrictMode -Version 2.0

function New-KerassFinding {
    param([string]$Rule, [string]$Target, [string]$Severity)

    [ordered]@{ rule = $Rule; rule_version = 1; target = $Target; severity = $Severity }
}

function Get-KerassThresholdSeverity {
    # Devuelve la gravedad de un porcentaje libre, o nada si está dentro de lo normal.
    param([double]$FreePercent, $Threshold)

    if ($FreePercent -lt $Threshold.critical) { return 'critical' }
    if ($FreePercent -lt $Threshold.warning) { return 'warning' }
}

function Get-KerassFinding {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$Check,
        [Parameter(Mandatory = $true)]$Rules,
        # Nombres DNS de la configuración: indican qué objetivos son internos. El informe no lo incluye.
        [AllowEmptyCollection()][object[]]$Probe = @(),
        [ValidateSet('expected', 'not_expected')][string]$ExternalAccess = 'expected'
    )

    # Solo se valora lo que se pudo medir. Lo demás no es un hallazgo: queda reflejado en su 'status'.
    $measured = @($Check | Where-Object { $_.status -eq 'ok' })

    foreach ($item in $measured) {
        $values = $item.values
        switch ($item.id) {
            'disk.free_space' {
                # Se recalcula con los bytes: el porcentaje del informe está redondeado y podría cruzar el umbral.
                $free = 100 * [double]$values.free_bytes / [double]$values.total_bytes
                $severity = Get-KerassThresholdSeverity -FreePercent $free -Threshold $Rules.disk_free_percent
                if ($severity) { New-KerassFinding -Rule 'disk.low_space' -Target $item.target -Severity $severity }
            }
            'disk.health' {
                if ($values.health -eq 'warning') { New-KerassFinding -Rule 'disk.unhealthy' -Target $item.target -Severity 'warning' }
                if ($values.health -eq 'unhealthy') { New-KerassFinding -Rule 'disk.unhealthy' -Target $item.target -Severity 'critical' }
            }
            'memory.usage' {
                $free = 100 * [double]$values.available_bytes / [double]$values.total_bytes
                $severity = Get-KerassThresholdSeverity -FreePercent $free -Threshold $Rules.memory_available_percent
                if ($severity) { New-KerassFinding -Rule 'memory.low_available' -Target $item.target -Severity $severity }
            }
            'service.state' {
                # Un servicio manual o deshabilitado puede estar parado a propósito.
                if ($values.start_mode -eq 'auto' -and $values.state -ne 'running') {
                    New-KerassFinding -Rule 'service.stopped' -Target $item.target -Severity $Rules.service_stopped_severity
                }
            }
        }
    }

    # La red se analiza en orden: si falla un paso, los siguientes fallan como consecuencia.
    $adapter = $measured | Where-Object { $_.id -eq 'network.adapter' } | Select-Object -First 1
    $gateway = $measured | Where-Object { $_.id -eq 'network.gateway' } | Select-Object -First 1
    $connectivity = $measured | Where-Object { $_.id -eq 'network.connectivity' } | Select-Object -First 1
    $dns = @($measured | Where-Object { $_.id -eq 'dns.resolve' })

    if ($adapter -and (-not $adapter.values.connected -or -not $adapter.values.valid_address)) {
        New-KerassFinding -Rule 'network.disconnected' -Target 'primary' -Severity 'critical'
        return
    }

    $hasInternet = $connectivity -and $connectivity.values.level -eq 'internet'
    if ($connectivity -and -not $hasInternet -and $ExternalAccess -eq 'expected') {
        New-KerassFinding -Rule 'network.no_internet' -Target 'windows' -Severity 'warning'
    }
    # Algunas puertas de enlace ignoran el ping. Si hay Internet, que no responda no es un problema.
    if ($gateway -and -not $hasInternet -and $gateway.values.Contains('reachable') -and -not $gateway.values.reachable) {
        New-KerassFinding -Rule 'network.gateway_unreachable' -Target 'primary' -Severity 'warning'
    }

    $internalIds = @($Probe | Where-Object { $_.scope -eq 'internal' } | ForEach-Object { $_.id })
    $internal = @($dns | Where-Object { $internalIds -contains $_.target })
    $external = @($dns | Where-Object { $internalIds -notcontains $_.target })

    # El DNS interno se valora primero y siempre, aunque la red esté aislada.
    $failed = @($internal | Where-Object { -not $_.values.resolved })
    if ($internal.Count -gt 0 -and $failed.Count -eq $internal.Count) {
        New-KerassFinding -Rule 'dns.internal_failed' -Target 'internal' -Severity 'critical'
        # Los nombres externos se resuelven a través del mismo servidor: su fallo sería una consecuencia.
        return
    }
    foreach ($item in $failed) { New-KerassFinding -Rule 'dns.name_failed' -Target $item.target -Severity 'warning' }

    if ($ExternalAccess -eq 'not_expected') { return }

    $failed = @($external | Where-Object { -not $_.values.resolved })
    if ($external.Count -gt 0 -and $failed.Count -eq $external.Count) {
        # Sin nombres internos no se sabe si falla el DNS o solo la salida: se mantiene el caso más grave.
        if ($internalIds.Count -gt 0) { New-KerassFinding -Rule 'dns.external_failed' -Target 'external' -Severity 'warning' }
        else { New-KerassFinding -Rule 'dns.resolution_failed' -Target 'all' -Severity 'critical' }
    }
    else {
        foreach ($item in $failed) { New-KerassFinding -Rule 'dns.name_failed' -Target $item.target -Severity 'warning' }
    }
}

function Select-KerassRelevantCheck {
    # Aparta los nombres externos que no se pudieron medir cuando no se espera acceso a Internet.
    # Siguen en el informe, pero no deben influir en el estado general.
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()][object[]]$Check = @(),
        [AllowEmptyCollection()][object[]]$Probe = @(),
        [ValidateSet('expected', 'not_expected')][string]$ExternalAccess = 'expected'
    )

    if ($ExternalAccess -eq 'expected') { return $Check }
    # 'external' es el objetivo que se usa si no termina el grupo completo.
    $ignored = @('external') + @($Probe | Where-Object { $_.scope -eq 'external' } | ForEach-Object { $_.id })
    $Check | Where-Object { $_.id -ne 'dns.resolve' -or $_.status -eq 'ok' -or $ignored -notcontains $_.target }
}

function Get-KerassOverallStatus {
    # critical: hay un hallazgo crítico. warning: hay un aviso o algo no se pudo comprobar. ok: todo medido y bien.
    [CmdletBinding()]
    param([AllowEmptyCollection()][object[]]$Check = @(), [AllowEmptyCollection()][object[]]$Finding = @())

    if (@($Finding | Where-Object { $_.severity -eq 'critical' }).Count -gt 0) { return 'critical' }
    # 'not_supported' no cuenta: el equipo no tiene esa característica y no va a cambiar.
    $unknown = @($Check | Where-Object { @('ok', 'not_supported') -notcontains $_.status })
    $hasMeasurement = @($Check | Where-Object { $_.status -eq 'ok' }).Count -gt 0
    if (@($Finding).Count -gt 0 -or $unknown.Count -gt 0 -or -not $hasMeasurement) { return 'warning' }
    return 'ok'
}

Export-ModuleMember -Function Get-KerassFinding, Select-KerassRelevantCheck, Get-KerassOverallStatus
