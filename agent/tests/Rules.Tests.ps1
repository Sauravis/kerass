$agentRoot = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $agentRoot 'src\Kerass.Rules.psm1') -Force

function New-Check { param($Id, $Target = 'x', $Values = @{}, $Status = 'ok') @{ id = $Id; target = $Target; status = $Status; values = $Values } }

Describe 'Reglas de diagnóstico' {
    $rules = '{"disk_free_percent":{"warning":10,"critical":5},"memory_available_percent":{"warning":10,"critical":5},"service_stopped_severity":"warning"}' | ConvertFrom-Json

    function Get-Result {
        # Resume los hallazgos como 'regla:gravedad' para compararlos con facilidad.
        param([object[]]$Check)
        @(Get-KerassFinding -Check $Check -Rules $rules | ForEach-Object { "$($_.rule):$($_.severity)" }) -join ','
    }

    # Se prueban los límites exactos: ahí es donde suelen esconderse los errores.
    foreach ($case in @(@(10, ''), @(9.99, 'warning'), @(5, 'warning'), @(4.99, 'critical'), @(0, 'critical'))) {
        $free = $case[0]; $severity = $case[1]
        It "disco y memoria con $free % libre -> '$severity'" {
            $disk = if ($severity) { "disk.low_space:$severity" } else { '' }
            $memory = if ($severity) { "memory.low_available:$severity" } else { '' }
            Get-Result (New-Check 'disk.free_space' 'C:' @{ total_bytes = 10000; free_bytes = $free * 100 }) | Should Be $disk
            Get-Result (New-Check 'memory.usage' 'total' @{ total_bytes = 10000; available_bytes = $free * 100 }) | Should Be $memory
        }
    }

    It 'avisa de un servicio automático detenido, pero no de uno manual' {
        Get-Result (New-Check 'service.state' 'S' @{ state = 'stopped'; start_mode = 'auto' }) | Should Be 'service.stopped:warning'
        Get-Result (New-Check 'service.state' 'S' @{ state = 'stopped'; start_mode = 'manual' }) | Should Be ''
    }

    It 'detecta un disco no saludable' {
        Get-Result (New-Check 'disk.health' 'physical-0' @{ health = 'unhealthy' }) | Should Be 'disk.unhealthy:critical'
    }

    $adapterOk = New-Check 'network.adapter' 'primary' @{ connected = $true; valid_address = $true }
    $gatewayBad = New-Check 'network.gateway' 'primary' @{ present = $true; reachable = $false }
    $online = New-Check 'network.connectivity' 'windows' @{ level = 'internet' }
    $offline = New-Check 'network.connectivity' 'windows' @{ level = 'local' }
    $dnsOk = New-Check 'dns.resolve' 'probe-1' @{ resolved = $true }
    $dnsBad = New-Check 'dns.resolve' 'probe-2' @{ resolved = $false }

    It 'sin red señala solo la causa raíz, no sus consecuencias' {
        $adapterBad = New-Check 'network.adapter' 'primary' @{ connected = $false; valid_address = $false }
        Get-Result @($adapterBad, $gatewayBad, $offline, $dnsBad) | Should Be 'network.disconnected:critical'
    }
    It 'no avisa de una puerta de enlace que ignora el ping si hay Internet' {
        Get-Result @($adapterOk, $gatewayBad, $online) | Should Be ''
    }
    It 'avisa de la puerta de enlace cuando además no hay Internet' {
        Get-Result @($adapterOk, $gatewayBad, $offline) | Should Be 'network.no_internet:warning,network.gateway_unreachable:warning'
    }
    It 'distingue un fallo DNS parcial de uno total' {
        Get-Result @($dnsOk, $dnsBad) | Should Be 'dns.name_failed:warning'
        Get-Result @($dnsBad) | Should Be 'dns.resolution_failed:critical'
    }
    It 'no inventa hallazgos a partir de lo que no se pudo medir' {
        Get-Result @(@{ id = 'disk.free_space'; target = 'all'; status = 'timeout'; error_code = 'X' }) | Should Be ''
    }
}

Describe 'Estado general' {
    $ok = New-Check 'cpu.usage'
    It 'es ok si todo se midió y no hay hallazgos' { Get-KerassOverallStatus -Check $ok | Should Be 'ok' }
    It 'nunca es ok si algo falló al medirse' { Get-KerassOverallStatus -Check $ok, (New-Check 'x' -Status 'timeout') | Should Be 'warning' }
    It 'ignora lo que el equipo no admite' { Get-KerassOverallStatus -Check $ok, (New-Check 'x' -Status 'not_supported') | Should Be 'ok' }
    It 'no es ok si no hay ninguna medición' { Get-KerassOverallStatus | Should Be 'warning' }
    It 'prevalece el hallazgo más grave' {
        Get-KerassOverallStatus -Check $ok -Finding @{ severity = 'warning' }, @{ severity = 'critical' } | Should Be 'critical'
    }
}
