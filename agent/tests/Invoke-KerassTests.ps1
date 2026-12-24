<#
.SYNOPSIS
    Ejecuta todas las pruebas del agente, cada archivo en un proceso y en paralelo.
.DESCRIPTION
    Usa Pester 3.4, incluido en Windows 10. La sintaxis 'Should Be' no es compatible con Pester 5.
    Una prueba omitida no se puede aplicar en este equipo: se cuenta aparte, ni como correcta ni como fallida.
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
        $omitted = 'Inconclusive', 'Skipped', 'Pending'
        [pscustomobject]@{
            Total   = $result.TotalCount
            Passed  = $result.PassedCount
            Skipped = @($result.TestResult | Where-Object { $omitted -contains $_.Result } | ForEach-Object { "Omitida: $($_.Name) - $($_.FailureMessage)" })
            # Cualquier resultado desconocido cuenta como fallo.
            Failed  = @($result.TestResult | Where-Object { $_.Result -ne 'Passed' -and $omitted -notcontains $_.Result } | ForEach-Object { "Fallida: $($_.Name) - $($_.FailureMessage)" })
        }
    }
}
[void](Wait-Job -Job $jobs -Timeout 180)

Write-Host "PowerShell $($PSVersionTable.PSVersion) ($($PSVersionTable.PSEdition)), Pester 3.4.0"
$passed = 0; $skipped = 0; $failed = 0; $failedFiles = 0
foreach ($job in $jobs) {
    $result = if ($job.State -eq 'Completed') { Receive-Job $job -ErrorAction SilentlyContinue }
    # Un archivo sin ninguna prueba correcta ni fallida no demuestra nada: cuenta como fallo.
    if (-not $result -or ($result.Passed + $result.Failed.Count) -eq 0) { Write-Host "$($job.Name): NO SE HA COMPLETADO" -ForegroundColor Red; $failedFiles++; continue }
    $passed += $result.Passed; $skipped += $result.Skipped.Count; $failed += $result.Failed.Count
    # El total debe cuadrar: una prueba sin clasificar no puede pasar desapercibida.
    $good = $result.Failed.Count -eq 0 -and ($result.Passed + $result.Skipped.Count) -eq $result.Total
    Write-Host "$($job.Name): $($result.Passed) correctas, $($result.Skipped.Count) omitidas, $($result.Failed.Count) fallidas, de $($result.Total)" -ForegroundColor $(if ($good) { 'Green' } else { 'Red' })
    if (-not $good) { $failedFiles++ }
    $result.Failed | ForEach-Object { Write-Host "  $_" -ForegroundColor Red }
    $result.Skipped | ForEach-Object { Write-Host "  $_" -ForegroundColor Yellow }
}
$jobs | Remove-Job -Force
Write-Host "Total: $passed correctas, $skipped omitidas, $failed fallidas; archivos con problemas: $failedFiles"
if ($failedFiles -gt 0) { exit 1 }
exit 0
