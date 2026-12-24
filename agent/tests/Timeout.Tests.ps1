# Comprueba el agente completo cuando un recopilador se queda bloqueado. Usa una copia temporal del agente.
$agentRoot = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $agentRoot 'src\Kerass.Report.psm1') -Force
Import-Module (Join-Path $agentRoot 'src\Kerass.Rules.psm1') -Force
. (Join-Path $PSScriptRoot 'ContractHelper.ps1')

Describe 'Agente completo con un recopilador bloqueado' {
    $copy = Join-Path $TestDrive 'agent'
    Copy-Item $agentRoot $copy -Recurse
    $module = Join-Path $copy 'src\Kerass.Collectors.psm1'
    $original = [IO.File]::ReadAllText($module)
    # Thread.Sleep imita una llamada a Windows que no se puede interrumpir.
    $changed = $original.Replace('function Get-KerassMemory {', 'function Get-KerassMemory { [System.Threading.Thread]::Sleep(60000)')
    [IO.File]::WriteAllText($module, $changed, (New-Object Text.UTF8Encoding($true)))

    $configPath = Join-Path $copy 'config\agent.config.json'
    $config = Get-Content $configPath -Raw | ConvertFrom-Json
    $config.timeout_seconds = 10
    ConvertTo-Json $config -Depth 5 | Set-Content $configPath -Encoding UTF8

    $data = Join-Path $TestDrive 'data'
    $watch = [Diagnostics.Stopwatch]::StartNew()
    & (Get-Process -Id $PID).Path -NoProfile -File (Join-Path $copy 'Invoke-KerassAgent.ps1') -DataDirectory $data | Out-Null
    $code = $LASTEXITCODE
    $seconds = $watch.Elapsed.TotalSeconds
    $report = Get-ChildItem (Join-Path $data 'reports') | Get-Content -Raw -Encoding UTF8 | ConvertFrom-Json

    It 'la prueba ha simulado realmente el bloqueo' { $changed -ne $original | Should Be $true }
    It 'el proceso termina sin esperar al recopilador bloqueado' {
        $code | Should Be 0
        $seconds | Should BeLessThan 45
    }
    It 'marca la memoria como timeout y sigue midiendo lo demás' {
        Test-KerassContract $report | Should BeNullOrEmpty
        ($report.checks | Where-Object { $_.id -eq 'memory.usage' }).status | Should Be 'timeout'
        ($report.checks | Where-Object { $_.id -eq 'dns.resolve' } | Select-Object -First 1).status | Should Be 'ok'
        $report.overall_status | Should Not Be 'ok'
    }
}

Describe 'Red aislada con los nombres externos bloqueados' {
    $copy = Join-Path $TestDrive 'aislada'
    Copy-Item $agentRoot $copy -Recurse
    $module = Join-Path $copy 'src\Kerass.Collectors.psm1'
    $original = [IO.File]::ReadAllText($module)
    # El nombre interno siempre resuelve y el externo se bloquea, sin depender de la red de este equipo.
    $changed = $original.Replace('function Get-KerassDns {', @'
function Get-KerassDns {
    param([object[]]$Probe = @())
    foreach ($item in $Probe) {
        if ($item.scope -eq 'external') { [System.Threading.Thread]::Sleep(60000) }
        New-KerassCheck -Id 'dns.resolve' -Target $item.id -Values @{ resolved = $true; outcome = 'resolved'; duration_ms = 1 }
    }
}
function Get-UnusedDns {
'@)
    [IO.File]::WriteAllText($module, $changed, (New-Object Text.UTF8Encoding($true)))

    $configPath = Join-Path $copy 'config\agent.config.json'
    $config = Get-Content $configPath -Raw | ConvertFrom-Json
    $config.timeout_seconds = 10
    $config.external_access = 'not_expected'
    $config.dns_probes = @(@{ id = 'probe-1'; name = 'interno.test'; scope = 'internal' }, @{ id = 'probe-2'; name = 'example.com'; scope = 'external' })
    ConvertTo-Json $config -Depth 5 | Set-Content $configPath -Encoding UTF8

    $data = Join-Path $TestDrive 'datos-aislada'
    & (Get-Process -Id $PID).Path -NoProfile -File (Join-Path $copy 'Invoke-KerassAgent.ps1') -DataDirectory $data | Out-Null
    $report = Get-ChildItem (Join-Path $data 'reports') | Get-Content -Raw -Encoding UTF8 | ConvertFrom-Json
    $dns = @($report.checks | Where-Object { $_.id -eq 'dns.resolve' })

    It 'conserva el resultado interno y registra que el externo no se midió' {
        $changed -ne $original | Should Be $true
        Test-KerassContract $report | Should BeNullOrEmpty
        ($dns | ForEach-Object { "$($_.target):$($_.status)" }) -join ',' | Should Be 'probe-1:ok,external:timeout'
    }
    It 'el estado general es el mismo que sin la comprobación externa' {
        $rest = @($report.checks | Where-Object { $_.target -ne 'external' })
        $report.overall_status | Should Be (Get-KerassOverallStatus -Check $rest -Finding @($report.findings))
    }
}
