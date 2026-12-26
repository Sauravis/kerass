#Requires -Version 5.1
<#
.SYNOPSIS
    Prepara, comprueba o retira la tarea que hace la copia diaria y avisa si algo falla.
.DESCRIPTION
    Sin -Action solo valida: muestra la tarea y lo que impide instalarla, sin cambiar nada.
    La tarea usa la cuenta actual, sin contraseña y sin elevar, porque Docker Desktop depende de su sesión: solo funciona
    con la sesión iniciada. Cada hora hace la copia si toca, y después comprueba el estado. No arranca Docker ni KERASS.

    Códigos de salida: 0 correcto, 1 hay un problema y 2 no está instalada (solo con -Action Status).
.PARAMETER Action
    Validate no cambia nada. Status compara la tarea instalada con la prevista y dice cómo terminó: solo lee.
    Install la crea y Remove la retira. Las dos piden confirmación.
.PARAMETER Clean
    La tarea borra además, cada día y tras una copia comprobada, lo que ha superado su plazo. Necesita la migración 0006.
.PARAMETER Project
    Proyecto de Docker. Solo lo cambian las pruebas.
.EXAMPLE
    .\deploy\Install-KerassMaintenanceTask.ps1
.EXAMPLE
    .\deploy\Install-KerassMaintenanceTask.ps1 -Action Status
#>
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
param([ValidateSet('Validate', 'Status', 'Install', 'Remove')][string]$Action = 'Validate', [switch]$Clean, [ValidatePattern('^[a-z0-9_-]+$')][string]$Project = 'kerass')

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
foreach ($name in 'Backup', 'Operations') { Import-Module (Join-Path $PSScriptRoot "Kerass.$name.psm1") -Force }
$taskPath = '\KERASS\'; $taskName = 'Mantenimiento'

# Se consultan todas: así, si Windows no las deja leer, falla en vez de decir que no existe.
function Get-Own { Get-ScheduledTask -ErrorAction Stop | Where-Object { $_.TaskPath -eq $taskPath -and $_.TaskName -eq $taskName } }
# Quien pueda cambiar estos archivos ejecutaría lo que quisiera con esta cuenta.
function Get-OpenProblem {
    $files = @(Get-ChildItem -LiteralPath $PSScriptRoot -File) + @(Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot 'db') -Recurse)
    $open = @(@(Split-Path -Parent $PSScriptRoot; $PSScriptRoot; $files | ForEach-Object { $_.FullName }) | Where-Object { @(Get-OtherWriter $_).Count })
    if ($open.Count) { "Otras cuentas de este equipo pueden modificar los scripts ($($open.Count) archivos o carpetas). La guía explica cómo corregirlo." }
    $copies = Get-DefaultDirectory
    if ([IO.Directory]::Exists($copies) -and @(Get-OtherReader $copies).Count) { 'Otras cuentas de este equipo pueden abrir la carpeta de copias: el mantenimiento se negaría a usarla.' }
}

try {
    $own = @(Get-Own)
    if ($Action -eq 'Remove') {
        if (-not $own.Count) { Write-Host 'La tarea no existe. No se ha cambiado nada.'; exit 0 }
        # Retirarla no detiene lo que ya ha empezado.
        if (@($own | Where-Object { [string]$_.State -eq 'Running' }).Count) { throw 'La tarea está en marcha. Espera a que termine y repítelo.' }
        if (-not $PSCmdlet.ShouldProcess("$taskPath$taskName", 'Retirar la tarea')) { Write-Host 'No se ha cambiado nada.'; exit 0 }
        $own | Unregister-ScheduledTask -Confirm:$false
        if (@(Get-Own).Count) { throw 'Windows no ha retirado la tarea.' }
        Write-Host 'Tarea retirada. Las copias, su registro y los datos se conservan.'
        exit 0
    }

    if ($Action -eq 'Status') {
        if (-not $own.Count) { Write-Host 'La tarea no está instalada.'; exit 2 }
        $info = Get-ScheduledTaskInfo -InputObject $own[0]
        $result = $info.LastTaskResult
        # 267011: todavía no se ha ejecutado. 267009: en marcha. De 0 a 3: los códigos de Get-KerassStatus.ps1, el último paso.
        $last = if ($result -eq 267011) { 'todavía no se ha ejecutado' } elseif ($result -eq 267009) { 'en marcha' } elseif (0, 1, 2, 3 -contains $result) { "terminó $($info.LastRunTime.ToString('yyyy-MM-dd HH:mm'))" } else { "falló con el código $result" }
        Write-Host "Tarea:    $taskPath$taskName ($($own[0].State))"
        Write-Host "Limpieza: $(if (Test-CleaningTask $own[0]) { 'sí' } else { 'no, solo copias' })"
        Write-Host "Última:   $last"
        if ($info.NextRunTime) { Write-Host "Próxima:  $($info.NextRunTime.ToString('yyyy-MM-dd HH:mm'))" }
        $log = Join-Path (Get-DefaultDirectory) 'mantenimiento.log'
        if ([IO.File]::Exists($log)) { Write-Host 'Registro:'; Get-Content -LiteralPath $log -Tail 3 | ForEach-Object { Write-Host "  $_" } } else { Write-Host 'Registro: todavía no hay.' }
        $problems = @(
            Compare-MaintenanceTask $own[0] $PSScriptRoot
            if ($last -like 'falló*') { "La última ejecución $last." }
            if (@(Get-KerassTask | Where-Object { $_.Command -match 'Invoke-KerassMaintenance\.ps1' }).Count -gt 1) { 'Hay más de una tarea que hace el mantenimiento.' }
            Get-OpenProblem
            Get-BackupCheck (Get-DefaultDirectory) | Where-Object { $_.State -cne 'bien' -and $_.Code -cne 'copias_permisos' } | ForEach-Object { "$($_.Name): $($_.Text)" }
        )
        if ($problems.Count) { Write-Host 'Hay que revisarla:' -ForegroundColor Yellow; $problems | ForEach-Object { Write-Host "  - $_" }; exit 1 }
        Write-Host 'Es la tarea prevista y no hay nada que revisar.'
        exit 0
    }

    $task = New-MaintenanceTask $PSScriptRoot -Clean:$Clean
    $problems = @(
        if ($own.Count) { 'La tarea ya existe. Retírala antes con -Action Remove.' }
        elseif (@(Get-KerassTask | Where-Object { $_.Command -match 'Invoke-KerassMaintenance\.ps1' }).Count) { 'Ya hay otra tarea que hace el mantenimiento.' }
        Get-OpenProblem
        if (-not (Get-Command docker.exe -CommandType Application -ErrorAction SilentlyContinue)) { 'No se encuentra docker.exe: hace falta Docker Desktop.' }
        # Para copiar basta con que Docker vuelva más tarde. Para borrar, la base tiene que estar comprobada ahora.
        elseif ($Clean) {
            $ready = $false
            try { $ready = (Test-Docker) -and (Get-DatabaseCheck $Project).State -ceq 'bien' } catch { }
            if (-not $ready) { 'Con -Clean, la base tiene que estar en marcha y con todas las migraciones aplicadas.' }
        }
    )
    if ($Action -eq 'Validate') {
        Write-Host "Tarea:    $taskPath$taskName, cada hora, con la cuenta actual, sin contraseña y sin elevar"
        foreach ($step in $task.Actions) { Write-Host "Ejecuta:  $($step.Arguments -replace '^.*-File ', '')" }
        Write-Host "Limpieza: $(if ($Clean) { 'SÍ: borra cada día lo que ha superado su plazo' } else { 'no, solo copias' })"
        if ($problems.Count) { Write-Host 'Todavía no se puede instalar:' -ForegroundColor Yellow; $problems | ForEach-Object { Write-Host "  - $_" }; Write-Host 'No se ha cambiado nada.'; exit 1 }
        Write-Host 'Se puede instalar con -Action Install. No se ha cambiado nada.'
        exit 0
    }
    if ($problems.Count) { throw ($problems -join ' ') }
    $what = if ($Clean) { 'Crear la tarea, que BORRARÁ cada día los datos que superen su plazo' } else { 'Crear la tarea, que solo hace copias' }
    if (-not $PSCmdlet.ShouldProcess("$taskPath$taskName", $what)) { Write-Host 'No se ha cambiado nada.'; exit 0 }
    [void](Register-ScheduledTask -TaskPath $taskPath -TaskName $taskName -InputObject $task)
    # Lo que cuenta es lo que ha guardado Windows. Si no es lo previsto, no se deja.
    $own = @(Get-Own)
    $wrong = @(if ($own.Count -ne 1) { 'No aparece.' } else { Compare-MaintenanceTask $own[0] $PSScriptRoot; if ((Test-CleaningTask $own[0]) -ne [bool]$Clean) { 'La limpieza no es la pedida.' } })
    if ($wrong.Count) { $own | Unregister-ScheduledTask -Confirm:$false; throw "La tarea guardada no era la prevista y se ha retirado. $($wrong -join ' ')" }
    Write-Host 'Tarea creada y comprobada. Consúltala con -Action Status.'
    exit 0
}
catch { Write-Host "No se ha completado: $($_.Exception.Message)" -ForegroundColor Red; exit 1 }
