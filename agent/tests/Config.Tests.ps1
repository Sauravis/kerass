$agentRoot = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $agentRoot 'src\Kerass.Config.psm1') -Force

Describe 'Configuración' {
    $original = Get-Content (Join-Path $agentRoot 'config\agent.config.json') -Raw -Encoding UTF8

    function Save-TestConfig {
        # Aplica un cambio a la configuración real y la guarda en una carpeta temporal de Pester.
        param([scriptblock]$Change)
        $config = $original | ConvertFrom-Json
        . $Change $config
        $path = Join-Path $TestDrive 'config.json'
        ConvertTo-Json $config -Depth 5 | Set-Content $path -Encoding UTF8
        return $path
    }

    It 'acepta la configuración incluida' {
        $config = Import-KerassConfig -Path (Join-Path $agentRoot 'config\agent.config.json')
        $config.rules.disk_free_percent.critical | Should Be 5
    }

    It 'acepta listas vacías y de un elemento' {
        { Import-KerassConfig -Path (Save-TestConfig { param($c) $c.services = @(); $c.dns_probes = @($c.dns_probes[0]) }) } | Should Not Throw
    }

    It 'una configuración antigua, sin los campos nuevos, equivale a la anterior' {
        $path = Save-TestConfig {
            param($c)
            $c.PSObject.Properties.Remove('external_access')
            foreach ($probe in $c.dns_probes) { $probe.PSObject.Properties.Remove('scope') }
        }
        Get-Content $path -Raw | Should Not Match 'external_access|scope'
        $config = Import-KerassConfig -Path $path
        $config.external_access | Should Be 'expected'
        @($config.dns_probes | ForEach-Object { $_.scope }) -join ',' | Should Be 'external,external'
    }

    It 'admite nombres externos en una red aislada y conserva lo declarado' {
        $config = Import-KerassConfig -Path (Save-TestConfig { param($c) $c.external_access = 'not_expected'; $c.dns_probes[0].scope = 'internal' })
        $config.external_access | Should Be 'not_expected'
        @($config.dns_probes | ForEach-Object { $_.scope }) -join ',' | Should Be 'internal,external'
    }

    $invalid = @(
        @{ Name = 'acceso externo inventado'; Change = { param($c) $c.external_access = 'no' } }
        @{ Name = 'acceso externo que no es texto'; Change = { param($c) $c.external_access = $false } }
        @{ Name = 'acceso externo vacío'; Change = { param($c) $c.external_access = $null } }
        @{ Name = 'tipo de nombre DNS inventado'; Change = { param($c) $c.dns_probes[0].scope = 'interno' } }
        @{ Name = 'tipo de nombre DNS con mayúsculas'; Change = { param($c) $c.dns_probes[0].scope = 'Internal' } }
        @{ Name = 'campo desconocido en un nombre DNS'; Change = { param($c) $c.dns_probes[0] | Add-Member -NotePropertyName server -NotePropertyValue 'x' } }
        @{ Name = 'campo desconocido'; Change = { param($c) $c | Add-Member -NotePropertyName command -NotePropertyValue 'x' } }
        @{ Name = 'campo que falta'; Change = { param($c) $c.PSObject.Properties.Remove('services') } }
        @{ Name = 'umbral crítico mayor que el de aviso'; Change = { param($c) $c.rules.disk_free_percent.critical = 50 } }
        @{ Name = 'umbral fuera de rango'; Change = { param($c) $c.rules.memory_available_percent.warning = 150 } }
        @{ Name = 'número escrito como texto'; Change = { param($c) $c.timeout_seconds = '20' } }
        @{ Name = 'servicio con comillas (inyección en el filtro)'; Change = { param($c) $c.services = @("x' OR Name LIKE '%") } }
        @{ Name = 'dominio con caracteres de comando'; Change = { param($c) $c.dns_probes[0].name = 'example.com; calc' } }
        @{ Name = 'identificador DNS repetido'; Change = { param($c) $c.dns_probes[1].id = 'probe-1' } }
        @{ Name = 'gravedad inventada'; Change = { param($c) $c.rules.service_stopped_severity = 'urgente' } }
    )
    foreach ($case in $invalid) {
        It "rechaza: $($case.Name)" {
            { Import-KerassConfig -Path (Save-TestConfig $case.Change) } | Should Throw 'Configuración no válida'
        }
    }

    It 'rechaza un archivo que no es JSON y uno que no existe' {
        $path = Join-Path $TestDrive 'roto.json'
        Set-Content $path '{ esto no es json'
        { Import-KerassConfig -Path $path } | Should Throw 'JSON válido'
        { Import-KerassConfig -Path (Join-Path $TestDrive 'no-existe.json') } | Should Throw 'No se encuentra'
    }
}
