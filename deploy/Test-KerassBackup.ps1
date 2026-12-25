#Requires -Version 5.1
<#
.SYNOPSIS
    Comprueba una copia automática de KERASS restaurándola en una base vacía.
.DESCRIPTION
    Compara la huella del archivo, lo restaura en un PostgreSQL nuevo, sin red, y comprueba que la estructura, los permisos
    y los datos son los de la base original en el momento de la copia. Después retira esa base de prueba.
    No necesita que KERASS esté en marcha ni se conecta a él. Termina con código 0 si la copia es válida y 1 si no.
.PARAMETER Path
    El archivo .dump. Sin él, se comprueba la última copia automática de la carpeta.
.PARAMETER BackupDirectory
    Carpeta de copias automáticas y de su registro. Por defecto, %LOCALAPPDATA%\KERASS-backups\automaticas.
#>
[CmdletBinding()]
param([string]$Path, [string]$BackupDirectory, [double]$MinimumFreeGB = 2)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Kerass.Backup.psm1') -Force

$directory = $null; $lock = $null; $code = 1
$watch = [Diagnostics.Stopwatch]::StartNew()
try {
    $directory = Initialize-Directory $(if ($BackupDirectory) { $BackupDirectory } else { Get-DefaultDirectory })
    $lock = Lock-Directory $directory
    if ($Path) {
        $dump = [IO.Path]::GetFullPath($Path); $json = [IO.Path]::ChangeExtension($dump, '.json')
        if (-not [IO.File]::Exists($dump)) { Stop-Step 'no_existe' 'No existe ese archivo.' }
        $manifest = Read-Manifest $json
        if (-not $manifest) { Stop-Step 'sin_resumen' 'Esa copia no tiene un archivo .json válido de esta herramienta: no hay con qué compararla.' }
        $backup = [pscustomobject]@{ Dump = $dump; Manifest = $manifest }
    }
    else {
        $backup = @(Get-ManagedBackup $directory) | Select-Object -Last 1
        if (-not $backup) { Stop-Step 'no_existe' 'No hay ninguna copia automática en esa carpeta.' }
    }
    # Una copia comprimida puede ocupar unas diez veces más al restaurarla.
    Confirm-Space $directory ([long](4 * $backup.Manifest.bytes)) $MinimumFreeGB
    $result = Confirm-Backup $backup $directory
    Write-KerassLog $directory 'restauracion' 'correcta' ('tablas={0} filas={1} segundos={2:N0}' -f $result.Tables, $result.Rows, $watch.Elapsed.TotalSeconds)
    Write-Host "Copia correcta: $($result.Tables) tablas y $($result.Rows) filas restauradas, idénticas al original."
    $code = 0
}
catch {
    $reason = Get-StepCode $_
    Write-Host $(if ($reason -ceq 'inesperado') { 'La comprobación ha fallado por un error inesperado.' } else { $_.Exception.Message }) -ForegroundColor Red
    # Sin la carpeta en exclusiva no se escribe: lo está usando otra operación.
    if ($lock) { try { Write-KerassLog $directory 'restauracion' 'fallida' "motivo=$reason" } catch { } }
}
finally { if ($lock) { $lock.Dispose() } }
exit $code
