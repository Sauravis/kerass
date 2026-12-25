#Requires -Version 5.1
<#
.SYNOPSIS
    Prepara la tarea que hace la copia diaria y avisa si algo falla.
.DESCRIPTION
    Sin -Action solo valida: muestra la tarea y lo que impide instalarla, sin cambiar nada.
    La tarea usa la cuenta actual, sin contraseña y sin elevar, porque Docker Desktop depende de su sesión: solo funciona
    con la sesión iniciada. Cada hora hace la copia si toca, y después comprueba el estado. No arranca Docker ni KERASS.
.PARAMETER Action
    Install la crea y Remove la retira. Las dos piden confirmación.
.PARAMETER Clean
    La tarea limpia además lo caducado. Necesita la migración 0006 y la imagen actual de la herramienta de administración.
.EXAMPLE
    .\deploy\Install-KerassMaintenanceTask.ps1
#>
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
param([ValidateSet('Validate', 'Install', 'Remove')][string]$Action = 'Validate', [switch]$Clean)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
foreach ($name in 'Backup', 'Operations') { Import-Module (Join-Path $PSScriptRoot "Kerass.$name.psm1") -Force }
$taskPath = '\KERASS\'; $taskName = 'Mantenimiento'

try {
    $own = @(Get-ScheduledTask -TaskPath $taskPath -ErrorAction SilentlyContinue | Where-Object { $_.TaskName -ceq $taskName })
    if ($Action -eq 'Remove') {
        if (-not $own.Count) { Write-Host 'La tarea no existe. No se ha cambiado nada.'; exit 0 }
        if (-not $PSCmdlet.ShouldProcess("$taskPath$taskName", 'Retirar la tarea')) { Write-Host 'No se ha cambiado nada.'; exit 0 }
        $own | Unregister-ScheduledTask -Confirm:$false
        Write-Host 'Tarea retirada. Las copias se conservan.'
        exit 0
    }

    $task = New-MaintenanceTask $PSScriptRoot -Clean:$Clean
    $problems = @(
        if ($own.Count) { 'La tarea ya existe. Retírala antes con -Action Remove.' }
        elseif (@(Get-KerassTask | Where-Object { $_.Command -match 'Invoke-KerassMaintenance\.ps1' }).Count) { 'Ya hay otra tarea que hace el mantenimiento.' }
        # Quien pueda cambiar estos archivos ejecutaría lo que quisiera con esta cuenta.
        $files = @(Get-ChildItem -LiteralPath $PSScriptRoot -File) + @(Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot 'db') -Recurse)
        $open = @(@(Split-Path -Parent $PSScriptRoot; $PSScriptRoot; $files | ForEach-Object { $_.FullName }) | Where-Object { @(Get-OtherWriter $_).Count })
        if ($open.Count) { "Otras cuentas de este equipo pueden modificar los scripts ($($open.Count) archivos o carpetas). La guía explica cómo corregirlo." }
    )
    if ($Action -eq 'Validate') {
        Write-Host "Tarea:    $taskPath$taskName, cada hora, con la cuenta actual, sin contraseña y sin elevar"
        foreach ($step in $task.Actions) { Write-Host "Ejecuta:  $($step.Arguments -replace '^.*-File ', '')" }
        Write-Host "Limpieza: $(if ($Clean) { 'sí' } else { 'no, solo copias' })"
        if ($problems.Count) { Write-Host 'Todavía no se puede instalar:' -ForegroundColor Yellow; $problems | ForEach-Object { Write-Host "  - $_" }; Write-Host 'No se ha cambiado nada.'; exit 1 }
        Write-Host 'Se puede instalar con -Action Install. No se ha cambiado nada.'
        exit 0
    }
    if ($problems.Count) { throw ($problems -join ' ') }
    if (-not $PSCmdlet.ShouldProcess("$taskPath$taskName", 'Crear la tarea')) { Write-Host 'No se ha cambiado nada.'; exit 0 }
    [void](Register-ScheduledTask -TaskPath $taskPath -TaskName $taskName -InputObject $task)
    Write-Host 'Tarea creada. Comprueba el resultado con Get-KerassStatus.ps1.'
    exit 0
}
catch { Write-Host "No se ha completado: $($_.Exception.Message)" -ForegroundColor Red; exit 1 }
