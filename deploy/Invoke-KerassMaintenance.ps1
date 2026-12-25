#Requires -Version 5.1
<#
.SYNOPSIS
    Hace una copia de seguridad de KERASS, la comprueba y, si se pide, borra después los datos que han superado su plazo.
.DESCRIPTION
    1. Copia la base mientras funciona, sin detener nada.
    2. Restaura la copia en una base vacía y compara estructura, permisos y datos.
    3. Conserva las siete últimas copias automáticas. Nunca toca otros archivos.
    4. Solo con -Clean, y solo si lo anterior ha ido bien, limpia lo caducado con la herramienta de administración.

    Necesita la base de KERASS en marcha y no la arranca. No aplica migraciones ni toca los tickets.
    Está preparado para una tarea programada: no pregunta nada, anota el resultado en mantenimiento.log y termina con
    código 0 si todo ha ido bien y 1 si no.
.PARAMETER Clean
    Borra lo caducado después de comprobar la copia. Sin esta opción solo hace la copia.
.PARAMETER IfDue
    Solo hace lo que toque: una copia si la última tiene 20 horas o más y, con -Clean, una limpieza si han pasado las
    mismas desde la anterior. Así se puede ejecutar cada hora: si algo falla, la siguiente vez lo reintenta.
    Limpiar sin copiar solo es posible con una copia propia de menos de 20 horas, ya comprobada y con su huella intacta.
.PARAMETER BackupDirectory
    Carpeta de copias automáticas. Por defecto, %LOCALAPPDATA%\KERASS-backups\automaticas.
.PARAMETER MinimumFreeGB
    Espacio que debe quedar libre además del que necesitan la copia y su comprobación.
.PARAMETER ComposeFile
    Configuración de Docker de la base. Solo la cambian las pruebas.
#>
[CmdletBinding()]
param([switch]$Clean, [switch]$IfDue, [string]$BackupDirectory, [ValidateRange(0, 1000000)][double]$MinimumFreeGB = 2, [string]$ComposeFile)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Kerass.Backup.psm1') -Force
if (-not $ComposeFile) { $ComposeFile = Join-Path $PSScriptRoot 'compose.yaml' }
$compose = @('compose', '--progress', 'quiet', '-f', $ComposeFile)

# Menos de un día: así la hora de la copia no se va retrasando.
$hours = 20
$directory = $null; $lock = $null; $code = 1; $step = 'copia'
$watch = [Diagnostics.Stopwatch]::StartNew()
try {
    $directory = Initialize-Directory $(if ($BackupDirectory) { $BackupDirectory } else { Get-DefaultDirectory })
    $lock = Lock-Directory $directory
    Repair-Directory $directory

    $copyDue = $true; $cleanDue = [bool]$Clean
    if ($IfDue) {
        $latest = Get-LatestBackup $directory
        $copyDue = Test-Due $(if ($latest) { $latest.Time }) $hours
        $cleanDue = $Clean -and (Test-Due (Get-CleanTime $directory) $hours)
    }
    if (-not $copyDue -and -not $cleanDue) { Write-Host 'Todavía no toca. No se ha hecho nada.'; $code = 0; return }
    if (-not $copyDue) { $step = 'limpieza' }

    if ((Invoke-Docker @('version', '-f', '{{.Server.Version}}') -Seconds 30).Exit -ne 0) { Stop-Step 'sin_docker' 'Docker no responde. No se ha arrancado ni se ha cambiado nada.' }
    $found = Invoke-Docker ($compose + @('ps', '-q', '--status', 'running', 'db'))
    $container = $found.Output
    if ($found.Exit -ne 0 -or $container -notmatch '^[0-9a-f]{12,64}$') { Stop-Step 'base_parada' 'La base de KERASS no está en marcha. No se ha arrancado ni se ha cambiado nada.' }
    $size = Invoke-Docker @('exec', $container, 'psql', '-X', '-A', '-t', '-U', 'postgres', '-d', 'kerass', '-c', 'SELECT pg_database_size(current_database())')
    if ($size.Exit -ne 0 -or $size.Output -notmatch '^\d+$') { Stop-Step 'base_parada' 'La base de KERASS no responde.' }
    if ($copyDue) {
        Confirm-Space $directory ([long]$size.Output) $MinimumFreeGB
        $backup = New-Backup $container $directory
        $result = Confirm-Backup $backup $directory
        Publish-Backup $directory $backup.Name
        $removed = Remove-OldBackup $directory
        Write-KerassLog $directory 'copia' 'correcta' ('bytes={0} tablas={1} filas={2} retiradas={3} segundos={4:N0}' -f $backup.Manifest.bytes, $result.Tables, $result.Rows, $removed, $watch.Elapsed.TotalSeconds)
        Write-Host "Copia hecha y comprobada: $($backup.Name).dump, con $($result.Tables) tablas y $($result.Rows) filas. Copias antiguas retiradas: $removed."
    }

    if ($cleanDue) {
        $step = 'limpieza'; $watch.Restart()
        # Sin esto, Compose intentaría crear una imagen que falte.
        $image = Invoke-Docker ($compose + @('--profile', 'admin', 'config', '--images', 'admin'))
        $names = @($image.Output -split '\s+' | Where-Object { $_ -match 'admin' })
        if ($image.Exit -ne 0 -or $names.Count -ne 1 -or (Invoke-Docker @('image', 'inspect', '-f', '.', $names[0])).Exit -ne 0) { Stop-Step 'sin_herramienta' 'Falta la imagen de la herramienta de administración. La copia está hecha y no se ha limpiado nada.' }
        $run = Invoke-Docker ($compose + @('run', '--rm', '--no-deps', '-T', 'admin', 'data', 'clean')) -Seconds 3600
        if ($run.Exit -eq 2) { Stop-Step 'sin_herramienta' 'La imagen de la herramienta es anterior a la limpieza: hay que volver a crearla. No se ha limpiado nada.' }
        if ($run.Exit -ne 0) { Stop-Step 'limpieza' 'La limpieza no ha terminado. Lo que ya ha borrado es correcto, y repetirla sigue por donde iba.' }
        $sums = 0, 0, 0
        foreach ($match in [regex]::Matches($run.Output, ': (\d+) \S+ \S+, (\d+) \S+ y (\d+) ')) { 0..2 | ForEach-Object { $sums[$_] += [long]$match.Groups[$_ + 1].Value } }
        Set-CleanTime $directory
        Write-KerassLog $directory 'limpieza' 'correcta' ('vaciados={0} borrados={1} auditoria={2} segundos={3:N0}' -f $sums[0], $sums[1], $sums[2], $watch.Elapsed.TotalSeconds)
        Write-Host "Limpieza terminada: $($sums[0]) informes vaciados, $($sums[1]) borrados y $($sums[2]) entradas de auditoría borradas."
    }
    $code = 0
}
catch {
    $reason = Get-StepCode $_
    Write-Host $(if ($reason -ceq 'inesperado') { "La operación '$step' ha fallado por un error inesperado." } else { $_.Exception.Message }) -ForegroundColor Red
    if ($lock) {
        # Una copia sin comprobar no sirve.
        try { Repair-Directory $directory } catch { }
        try { Write-KerassLog $directory $step 'fallida' "motivo=$reason" } catch { }
    }
}
finally {
    if ($lock) { $lock.Dispose() }
    # Aquí y no fuera: si no toca nada, se sale antes con return.
    exit $code
}
