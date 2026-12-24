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

Describe 'DNS interno, DNS externo y redes aisladas' {
    $rules = '{"disk_free_percent":{"warning":10,"critical":5},"memory_available_percent":{"warning":10,"critical":5},"service_stopped_severity":"warning"}' | ConvertFrom-Json
    $probes = @(
        [pscustomobject]@{ id = 'probe-1'; name = 'a.test'; scope = 'internal' }
        [pscustomobject]@{ id = 'probe-2'; name = 'b.test'; scope = 'internal' }
        [pscustomobject]@{ id = 'probe-3'; name = 'example.com'; scope = 'external' }
        [pscustomobject]@{ id = 'probe-4'; name = 'example.org'; scope = 'external' }
    )
    $isolated = 'not_expected'
    $adapter = New-Check 'network.adapter' 'primary' @{ connected = $true; valid_address = $true }
    $noGateway = New-Check 'network.gateway' 'primary' @{ present = $false }

    function New-Dns {
        # Un carácter por nombre: 1 resuelve, 0 no resuelve, x no se pudo medir y - no se consultó.
        param([string]$Result)
        for ($i = 0; $i -lt $Result.Length; $i++) {
            $target = "probe-$($i + 1)"
            switch ([string]$Result[$i]) {
                '1' { New-Check 'dns.resolve' $target @{ resolved = $true; outcome = 'resolved' } }
                '0' { New-Check 'dns.resolve' $target @{ resolved = $false; outcome = 'timeout' } }
                'x' { New-Check 'dns.resolve' $target @{} 'error' }
            }
        }
    }
    function Get-Diagnosis {
        # Sigue los mismos pasos que el agente y resume: estado general | hallazgos.
        param([string]$Dns, [string]$Access = 'expected', [string]$Level = 'internet', $Adapter = $adapter, [object[]]$Probe = $probes, [object[]]$Extra = @())
        $checks = @($Adapter, $noGateway, (New-Check 'network.connectivity' 'windows' @{ level = $Level })) + @(New-Dns $Dns) + $Extra
        $expectation = @{ Probe = $Probe; ExternalAccess = $Access }
        $found = @(Get-KerassFinding -Check $checks -Rules $rules @expectation)
        $overall = Get-KerassOverallStatus -Check @(Select-KerassRelevantCheck -Check $checks @expectation) -Finding $found
        "$overall|" + (@($found | ForEach-Object { "$($_.rule):$($_.target):$($_.severity)" }) -join ',')
    }

    $cases = @(
        @{ Name = 'todo resuelve'; Dns = '1111'; Result = 'ok|' }
        @{ Name = 'fallan todos los internos aunque los externos resuelvan'; Dns = '0011'; Result = 'critical|dns.internal_failed:internal:critical' }
        @{ Name = 'fallan internos y externos: solo la causa principal'; Dns = '0000'; Result = 'critical|dns.internal_failed:internal:critical' }
        @{ Name = 'falla parte de los internos'; Dns = '1011'; Result = 'warning|dns.name_failed:probe-2:warning' }
        @{ Name = 'fallan todos los externos'; Dns = '1100'; Result = 'warning|dns.external_failed:external:warning' }
        @{ Name = 'falla parte de los externos'; Dns = '1110'; Result = 'warning|dns.name_failed:probe-4:warning' }
        @{ Name = 'internos sin medir'; Dns = 'xx11'; Result = 'warning|' }
        @{ Name = 'externo sin medir'; Dns = '111x'; Result = 'warning|' }
        @{ Name = 'aislada, fallan todos los externos'; Dns = '1100'; Access = $isolated; Result = 'ok|' }
        @{ Name = 'aislada, falla parte de los externos'; Dns = '1110'; Access = $isolated; Result = 'ok|' }
        @{ Name = 'aislada, externos sin medir'; Dns = '11xx'; Access = $isolated; Result = 'ok|' }
        @{ Name = 'aislada, solo nombres internos'; Dns = '11'; Access = $isolated; Result = 'ok|' }
        @{ Name = 'aislada, fallan todos los internos'; Dns = '0000'; Access = $isolated; Result = 'critical|dns.internal_failed:internal:critical' }
        @{ Name = 'aislada, fallan los internos y resuelven los externos'; Dns = '0011'; Access = $isolated; Result = 'critical|dns.internal_failed:internal:critical' }
        @{ Name = 'aislada, falla parte de los internos'; Dns = '1000'; Access = $isolated; Result = 'warning|dns.name_failed:probe-2:warning' }
        @{ Name = 'aislada, un interno falla y otro no se pudo medir'; Dns = '0x00'; Access = $isolated; Result = 'critical|dns.internal_failed:internal:critical' }
        @{ Name = 'aislada, internos sin medir: nunca es ok'; Dns = 'xx00'; Access = $isolated; Result = 'warning|' }
    )
    foreach ($case in $cases) {
        It "$($case.Name) -> $($case.Result)" {
            $access = if ($case.Access) { $case.Access } else { 'expected' }
            Get-Diagnosis -Dns $case.Dns -Access $access | Should Be $case.Result
        }
    }

    foreach ($level in 'none', 'local') {
        It "con level=$level solo avisa de la falta de Internet si se esperaba" {
            Get-Diagnosis -Dns '1100' -Level $level -Access $isolated | Should Be 'ok|'
            Get-Diagnosis -Dns '1100' -Level $level | Should Be 'warning|network.no_internet:windows:warning,dns.external_failed:external:warning'
        }
    }
    It 'un adaptador desconectado sigue siendo crítico en una red aislada' {
        $bad = New-Check 'network.adapter' 'primary' @{ connected = $false; valid_address = $false }
        Get-Diagnosis -Dns '0000' -Level 'none' -Access $isolated -Adapter $bad | Should Be 'critical|network.disconnected:primary:critical'
    }
    It 'avisa de una puerta de enlace que no responde también en una red aislada' {
        $checks = @($adapter, (New-Check 'network.gateway' 'primary' @{ present = $true; reachable = $false })) + @(New-Dns '11')
        @(Get-KerassFinding -Check $checks -Rules $rules -Probe $probes -ExternalAccess $isolated).rule | Should Be 'network.gateway_unreachable'
    }
    It 'una red aislada no oculta los demás problemas' {
        $disk = New-Check 'disk.free_space' 'C:' @{ total_bytes = 100; free_bytes = 1 }
        Get-Diagnosis -Dns '1100' -Access $isolated -Extra $disk | Should Be 'critical|disk.low_space:C::critical'
        Get-Diagnosis -Dns '1100' -Access $isolated -Extra (New-Check 'memory.usage' 'total' @{} 'error') | Should Be 'warning|'
    }
    It 'solo descarta el tiempo agotado del grupo externo, y solo en una red aislada' {
        $external = New-Check 'dns.resolve' 'external' @{} 'timeout'
        $internal = New-Check 'dns.resolve' 'internal' @{} 'timeout'
        Get-Diagnosis -Dns '11' -Access $isolated -Extra $external | Should Be 'ok|'
        Get-Diagnosis -Dns '11' -Extra $external | Should Be 'warning|'
        Get-Diagnosis -Dns '--00' -Access $isolated -Extra $internal | Should Be 'warning|'
    }
    It 'sin nombres internos mantiene el comportamiento anterior' {
        $old = @($probes[2], $probes[3])
        Get-Diagnosis -Dns '--00' -Level 'none' -Probe $old | Should Be 'critical|network.no_internet:windows:warning,dns.resolution_failed:all:critical'
        Get-Diagnosis -Dns '--10' -Probe $old | Should Be 'warning|dns.name_failed:probe-4:warning'
        Get-Diagnosis -Dns '--00' -Level 'none' -Probe $old -Access $isolated | Should Be 'ok|'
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
