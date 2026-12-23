# Comprueba el agente completo cuando un recopilador se queda bloqueado. Usa una copia temporal del agente.
$agentRoot = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $agentRoot 'src\Kerass.Report.psm1') -Force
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
