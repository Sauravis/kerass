# Lo que necesita la ejecución automática: registro local, limpieza de informes antiguos y procesos con tiempo máximo.
# No usa la red. No decide qué se envía: de eso se encargan la cola y el envío.

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$script:ReportDays = 7
$script:RejectedDays = 30
# Con un informe cada 5 minutos hay 288 al día. El máximo por ronda evita que una limpieza atrasada la alargue.
$script:MaxDeleted = 500
$script:MaxLogBytes = 1MB
$script:ReportName = '\Areport-(\d{8}T\d{6}Z)-[0-9a-f]{8}\.json\z'
$script:RejectedName = '\Areport-(\d{8}T\d{6}Z)-[0-9a-f]{8}\.[a-z_]{1,40}(\.[0-9a-f]{32})?\.json\z'

function Write-KerassLog {
    # Una línea por ronda. Solo admite palabras y números de KERASS: así no puede entrar una ruta, un nombre ni un secreto.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Directory,
        [Parameter(Mandatory = $true)][ValidatePattern('\A[a-z_]{1,40}\z')][string]$Result,
        [System.Collections.IDictionary]$Detail = @{}
    )

    $line = "$([datetime]::UtcNow.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")) ronda $Result"
    foreach ($name in $Detail.Keys) {
        $value = [string]$Detail[$name]
        if ($name -cnotmatch '\A[a-z_]{1,20}\z' -or $value -cnotmatch '\A([0-9]{1,10}|[a-z_]{1,40})\z') { $value = 'no_valido' }
        $line += " $name=$value"
    }
    $path = Join-Path $Directory 'agent.log'
    if ([System.IO.File]::Exists($path) -and (New-Object System.IO.FileInfo($path)).Length -gt $script:MaxLogBytes) {
        [System.IO.File]::Copy($path, "$path.1", $true)
        [System.IO.File]::Delete($path)
    }
    [System.IO.File]::AppendAllText($path, "$line`r`n", (New-Object System.Text.UTF8Encoding($false)))
}

function Get-KerassExpiredFile {
    # Los archivos cuya antigüedad se puede asegurar: nombre exacto, fecha del nombre válida y fecha del archivo también antigua.
    param([Parameter(Mandatory = $true)][string]$Folder, [Parameter(Mandatory = $true)][string]$Pattern, [Parameter(Mandatory = $true)][int]$Days, [Parameter(Mandatory = $true)][datetime]$Now)

    $directory = New-Object System.IO.DirectoryInfo($Folder)
    # Un enlace podría llevar a otra carpeta.
    if (-not $directory.Exists -or ($directory.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) { return }
    $limit = $Now.AddDays(-$Days)
    foreach ($file in $directory.GetFiles('report-*.json')) {
        $match = [regex]::Match($file.Name, $Pattern)
        if (-not $match.Success -or ($file.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) { continue }
        $taken = [datetime]::MinValue
        if (-not [datetime]::TryParseExact($match.Groups[1].Value, "yyyyMMdd'T'HHmmss'Z'", [cultureinfo]::InvariantCulture,
                [System.Globalization.DateTimeStyles]'AssumeUniversal, AdjustToUniversal', [ref]$taken)) { continue }
        if ($taken -lt $limit -and $file.LastWriteTimeUtc -lt $limit) { $file }
    }
}

function Remove-KerassOldReport {
    # Borra los informes de más de 7 días y los apartados de más de 30. Devuelve cuántos.
    # Nunca toca la cola, un informe que siga en ella ni el más reciente. Hay que llamarla con agent.lock tomado.
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Directory, [datetime]$Now = [datetime]::UtcNow, [int]$MaxFiles = $script:MaxDeleted)

    $keep = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $queue = Join-Path $Directory 'queue'
    # Si la cola no se puede leer, esto falla y no se borra nada.
    if ([System.IO.Directory]::Exists($queue)) { foreach ($path in [System.IO.Directory]::GetFiles($queue)) { [void]$keep.Add([System.IO.Path]::GetFileName($path)) } }
    $reports = Join-Path $Directory 'reports'
    if ([System.IO.Directory]::Exists($reports)) {
        $newest = [System.IO.Directory]::GetFiles($reports, 'report-*.json') | ForEach-Object { [System.IO.Path]::GetFileName($_) } |
            Where-Object { $_ -cmatch $script:ReportName } | Sort-Object | Select-Object -Last 1
        if ($newest) { [void]$keep.Add($newest) }
    }

    $old = @(Get-KerassExpiredFile -Folder $reports -Pattern $script:ReportName -Days $script:ReportDays -Now $Now | Where-Object { -not $keep.Contains($_.Name) })
    $old += @(Get-KerassExpiredFile -Folder (Join-Path $Directory 'rejected') -Pattern $script:RejectedName -Days $script:RejectedDays -Now $Now)
    $deleted = 0
    foreach ($file in @($old | Sort-Object -Property Name | Select-Object -First $MaxFiles)) {
        # Uno abierto por otro programa se queda para la próxima ronda.
        try { $file.Delete(); $deleted++ } catch [System.IO.IOException] { continue } catch [System.UnauthorizedAccessException] { continue }
    }
    return $deleted
}

function Invoke-KerassStep {
    # Ejecuta uno de los scripts del agente en otro proceso y lo corta si no termina a tiempo.
    # No muestra ni guarda su salida, que puede contener rutas: solo la devuelve para buscar en ella el resumen.
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Script, [string[]]$Argument = @(), [Parameter(Mandatory = $true)][int]$Seconds)

    $start = New-Object System.Diagnostics.ProcessStartInfo
    # El mismo PowerShell que está ejecutando esto.
    $start.FileName = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
    $parts = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $Script) + $Argument
    foreach ($part in $parts) { if ($part.Contains('"')) { throw 'Un argumento contiene comillas.' } }
    # Una barra final delante de las comillas las anularía.
    $start.Arguments = @($parts | ForEach-Object { '"' + ($_ -replace '(\\+)\z', '$1$1') + '"' }) -join ' '
    $start.UseShellExecute = $false; $start.CreateNoWindow = $true
    $start.RedirectStandardInput = $true; $start.RedirectStandardOutput = $true; $start.RedirectStandardError = $true
    $process = [System.Diagnostics.Process]::Start($start)
    try {
        $process.StandardInput.Close()
        $output = $process.StandardOutput.ReadToEndAsync()
        $errors = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit([math]::Max(1, $Seconds) * 1000)) {
            try { $process.Kill() } catch { Write-Verbose 'El proceso ha terminado justo a la vez.' }
            [void]$process.WaitForExit(5000)
            return [pscustomobject]@{ TimedOut = $true; Exit = -1; Output = '' }
        }
        $text = if ($output.Wait(5000)) { $output.Result } else { '' }
        [void]$errors.Wait(1000)
        return [pscustomobject]@{ TimedOut = $false; Exit = $process.ExitCode; Output = $text }
    }
    finally { $process.Dispose() }
}

Export-ModuleMember -Function Write-KerassLog, Remove-KerassOldReport, Invoke-KerassStep
