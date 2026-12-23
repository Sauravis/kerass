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

    $invalid = @(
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
