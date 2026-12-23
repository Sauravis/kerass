<#
.SYNOPSIS
    Ejecuta todas las pruebas del agente, cada archivo en un proceso y en paralelo.
.DESCRIPTION
    Usa Pester 3.4, incluido en Windows 10. La sintaxis 'Should Be' no es compatible con Pester 5.
#>
$ErrorActionPreference = 'Stop'
if (-not (Get-Module -ListAvailable Pester | Where-Object { $_.Version -eq '3.4.0' })) {
    Write-Host 'No se encuentra Pester 3.4.0. No se ha instalado nada.' -ForegroundColor Yellow
    exit 2
}

$jobs = foreach ($file in Get-ChildItem (Join-Path $PSScriptRoot '*.Tests.ps1')) {
    Start-Job -Name $file.Name -ArgumentList $file.FullName -ScriptBlock {
        param($Path)
        Import-Module Pester -RequiredVersion 3.4.0
        $result = Invoke-Pester -Script $Path -PassThru -Quiet
        [pscustomobject]@{
            Total    = $result.TotalCount
            Passed   = $result.PassedCount
            Problems = @($result.TestResult | Where-Object { $_.Result -ne 'Passed' } | ForEach-Object { "$($_.Result): $($_.Name) - $($_.FailureMessage)" })
        }
    }
}
[void](Wait-Job -Job $jobs -Timeout 180)

$passed = 0; $failedFiles = 0
foreach ($job in $jobs) {
    $result = if ($job.State -eq 'Completed') { Receive-Job $job -ErrorAction SilentlyContinue }
    # Un archivo sin resultados cuenta como fallo: podría no haber ejecutado ninguna prueba.
    if (-not $result -or $result.Total -eq 0) { Write-Host "$($job.Name): NO SE HA COMPLETADO" -ForegroundColor Red; $failedFiles++; continue }
    $passed += $result.Passed
    $good = $result.Passed -eq $result.Total
    Write-Host "$($job.Name): $($result.Passed) de $($result.Total) correctas" -ForegroundColor $(if ($good) { 'Green' } else { 'Red' })
    if (-not $good) { $failedFiles++; $result.Problems | ForEach-Object { Write-Host "  $_" } }
}
$jobs | Remove-Job -Force
Write-Host "Total: $passed pruebas correctas; archivos con problemas: $failedFiles"
if ($failedFiles -gt 0) { exit 1 }
exit 0
