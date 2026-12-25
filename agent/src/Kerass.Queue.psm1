# Cola local de informes pendientes de enviar. Este módulo no usa la red: quien lo llama le dice cómo enviar.
#
# La cola guarda copias. El original de cada informe sigue siempre en la carpeta reports, así que quitar
# un informe de aquí nunca lo borra del equipo. Solo entra lo que el diagnóstico pone expresamente con -Queue.

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$script:NamePattern = '\Areport-(\d{8}T\d{6}Z)-[0-9a-f]{8}\.json\z'
# El servidor toma por actual un informe de más de 25 horas. Enviarlo podría abrir o cerrar incidencias por error.
$script:MaxAge = [timespan]::FromHours(24)
$script:MaxAhead = [timespan]::FromMinutes(5)
$script:MaxQueueBytes = 50MB
$script:MaxReportBytes = 256KB
$script:MaxWaitSeconds = 3600
$script:DelayMinutes = 5, 10, 20, 30

function Get-KerassQueueFile {
    # Los informes en espera, del más reciente al más antiguo. Un nombre inesperado o un enlace se ignoran.
    param([Parameter(Mandatory = $true)][string]$Directory)

    $folder = New-Object System.IO.DirectoryInfo(Join-Path $Directory 'queue')
    if (-not $folder.Exists) { return }
    $folder.GetFiles('report-*.json') |
        Where-Object { $_.Name -cmatch $script:NamePattern -and -not ($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) } |
        Sort-Object -Property Name -Descending
}

function Get-KerassQueueState {
    # Un estado ausente o dañado equivale a empezar de cero: solo guarda la espera, un contador y el servidor.
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Directory)

    $state = [pscustomobject]@{ Server = ''; Failures = 0; NextAttempt = [long]0; Dropped = [long]0 }
    $path = Join-Path $Directory 'queue-state.json'
    if (-not [System.IO.File]::Exists($path)) { return $state }
    try {
        $stored = [System.IO.File]::ReadAllText($path) | ConvertFrom-Json
        $read = [pscustomobject]@{
            Server = [string]$stored.server; Failures = [int]$stored.failures
            NextAttempt = [long]$stored.next_attempt; Dropped = [long]$stored.dropped
        }
        if ($stored.version -ne 1 -or $read.Failures -lt 0 -or $read.NextAttempt -lt 0 -or $read.Dropped -lt 0) { return $state }
        return $read
    }
    catch { return $state }
}

function Save-KerassQueueState {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Directory, [Parameter(Mandatory = $true)]$State)

    $content = ConvertTo-Json -InputObject ([ordered]@{
            version = 1; server = $State.Server; failures = $State.Failures
            # Segundos desde 1970 y no una fecha: PowerShell 7 convertiría el texto por su cuenta.
            next_attempt = $State.NextAttempt; dropped = $State.Dropped
        })
    $path = Join-Path $Directory 'queue-state.json'
    [System.IO.File]::WriteAllText("$path.tmp", $content, (New-Object System.Text.UTF8Encoding($false)))
    if ([System.IO.File]::Exists($path)) { [System.IO.File]::Replace("$path.tmp", $path, [NullString]::Value) }
    else { [System.IO.File]::Move("$path.tmp", $path) }
}

function Limit-KerassQueue {
    # Quita de la cola lo caducado y, si no cabe, lo más antiguo. Devuelve el estado, con lo quitado ya contado.
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Directory, [datetime]$Now = [datetime]::UtcNow, [long]$MaxBytes = $script:MaxQueueBytes)

    $state = Get-KerassQueueState -Directory $Directory
    $folder = Join-Path $Directory 'queue'
    if (-not [System.IO.Directory]::Exists($folder)) { return $state }
    # Restos de una copia que se cortó: nunca llegaron a estar en la cola.
    foreach ($rest in [System.IO.Directory]::GetFiles($folder, 'report-*.json.tmp')) { [System.IO.File]::Delete($rest) }

    $bytes = [long]0; $dropped = 0
    foreach ($file in @(Get-KerassQueueFile -Directory $Directory)) {
        $taken = [datetime]::MinValue
        $known = [datetime]::TryParseExact($file.Name.Substring(7, 16), "yyyyMMdd'T'HHmmss'Z'", [cultureinfo]::InvariantCulture,
            [System.Globalization.DateTimeStyles]'AssumeUniversal, AdjustToUniversal', [ref]$taken)
        $age = $Now - $taken
        $bytes += $file.Length
        # Con fecha futura el reloj ha cambiado, y ya no se sabe si el informe es reciente.
        if (-not $known -or $age -gt $script:MaxAge -or $age -lt $script:MaxAhead.Negate() -or $bytes -gt $MaxBytes) {
            $file.Delete()
            $dropped++
        }
    }
    if ($dropped -gt 0) {
        $state.Dropped += $dropped
        Save-KerassQueueState -Directory $Directory -State $state
    }
    return $state
}

function Get-KerassQueueCount {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Directory)
    @(Get-KerassQueueFile -Directory $Directory).Count
}

function Add-KerassQueuedReport {
    # Copia los mismos bytes del informe ya guardado. Solo aparece en la cola cuando está completo.
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Directory, [Parameter(Mandatory = $true)][string]$Path)

    $name = [System.IO.Path]::GetFileName($Path)
    if ($name -cnotmatch $script:NamePattern) { throw 'El archivo no tiene nombre de informe.' }
    $folder = Join-Path $Directory 'queue'
    [void][System.IO.Directory]::CreateDirectory($folder)
    $target = Join-Path $folder $name
    [System.IO.File]::Copy($Path, "$target.tmp", $true)
    [System.IO.File]::Move("$target.tmp", $target)
}

function Move-KerassRejectedReport {
    # Lo aparta para poder examinarlo. El motivo va en el nombre y sale siempre de una lista fija.
    param([Parameter(Mandatory = $true)][string]$Directory, [Parameter(Mandatory = $true)]$File, [Parameter(Mandatory = $true)][ValidatePattern('\A[a-z_]{1,40}\z')][string]$Reason)

    $folder = Join-Path $Directory 'rejected'
    [void][System.IO.Directory]::CreateDirectory($folder)
    $target = Join-Path $folder "$($File.BaseName).$Reason.json"
    if ([System.IO.File]::Exists($target)) { $target = Join-Path $folder "$($File.BaseName).$Reason.$([guid]::NewGuid().ToString('N')).json" }
    [System.IO.File]::Move($File.FullName, $target)
}

function Set-KerassQueueServer {
    # Une la cola a un servidor y quita la espera. Lo pendiente para otro servidor se aparta: no debe acabar en este.
    # Devuelve cuántos informes ha apartado.
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Directory, [Parameter(Mandatory = $true)][string]$Server)

    $state = Get-KerassQueueState -Directory $Directory
    $moved = 0
    if ($state.Server -and $state.Server -cne $Server) {
        foreach ($file in @(Get-KerassQueueFile -Directory $Directory)) {
            Move-KerassRejectedReport -Directory $Directory -File $file -Reason 'other_server'
            $moved++
        }
    }
    $state.Server = $Server; $state.Failures = 0; $state.NextAttempt = 0
    Save-KerassQueueState -Directory $Directory -State $state
    return $moved
}

function Get-KerassQueueDelay {
    # Segundos hasta el próximo intento: más cuantos más fallos seguidos, y nunca menos de lo que pide el servidor.
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][ValidateRange(1, 2147483647)][int]$Failures, [long]$RetryAfter = 0, [switch]$Longest, [int]$Jitter = (Get-Random -Minimum 0 -Maximum 61))

    $step = if ($Longest) { $script:DelayMinutes.Count } else { [math]::Min($Failures, $script:DelayMinutes.Count) }
    $wait = [long]$script:DelayMinutes[$step - 1] * 60 + $Jitter
    return [math]::Min([math]::Max($wait, $RetryAfter), $script:MaxWaitSeconds)
}

function Get-KerassQueueWait {
    # Segundos que faltan. Una espera imposible indica que ha cambiado el reloj: no se tiene en cuenta.
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)]$State, [datetimeoffset]$Now = [datetimeoffset]::UtcNow)

    $left = $State.NextAttempt - $Now.ToUnixTimeSeconds()
    if ($left -le 0 -or $left -gt $script:MaxWaitSeconds) { return 0 }
    return $left
}

function Read-KerassQueuedReport {
    # Devuelve los bytes que se van a enviar, o el motivo por el que ni siquiera se intenta.
    param([Parameter(Mandatory = $true)]$File, [Parameter(Mandatory = $true)][string]$InstallationId)

    if ($File.Length -gt $script:MaxReportBytes) { return [pscustomobject]@{ Bytes = $null; Reason = 'report_too_large' } }
    $bytes = [System.IO.File]::ReadAllBytes($File.FullName)
    $owner = $null
    try {
        $report = (New-Object System.Text.UTF8Encoding($false, $true)).GetString($bytes) | ConvertFrom-Json
        $owner = [string]$report.agent.installation_id
    }
    catch { return [pscustomobject]@{ Bytes = $null; Reason = 'damaged' } }
    # El servidor contestaría 403, igual que ante un problema con el alta, y se detendría toda la cola.
    if ($owner -cne $InstallationId) { return [pscustomobject]@{ Bytes = $null; Reason = 'other_installation' } }
    return [pscustomobject]@{ Bytes = $bytes; Reason = '' }
}

function Invoke-KerassQueueRound {
    # Una ronda de envíos. $Send recibe los bytes de un informe y devuelve Action, Code y RetryAfter:
    #   sent    el servidor lo tiene: se quita de la cola.
    #   reject  nunca lo va a aceptar: se aparta.
    #   skip    fallo temporal que quizá solo afecte a este informe: se conserva y se prueba el siguiente.
    #   retry   fallo temporal general: se conserva todo y termina la ronda.
    #   hold    repetir no lo arregla solo, como una credencial revocada: igual, con la espera más larga.
    # Un informe nunca se aparta por acumular intentos: con un fallo temporal solo sale de la cola al caducar.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Directory,
        [Parameter(Mandatory = $true)][string]$InstallationId,
        [Parameter(Mandatory = $true)][scriptblock]$Send,
        # El servidor admite 60 por minuto de cada equipo.
        [int]$MaxReports = 50,
        [int]$MaxSeconds = 120,
        [int]$MaxSkipped = 3
    )

    $result = [pscustomobject]@{ Sent = 0; Duplicates = 0; Rejected = 0; Skipped = 0; Problem = ''; Pending = 0; WaitSeconds = [long]0 }
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    $tried = 0; $skippedInRow = 0; $retryAfter = [long]0; $longest = $false
    # Primero el más reciente: el servidor conoce antes el estado actual, y los atrasados solo completan el historial.
    foreach ($file in @(Get-KerassQueueFile -Directory $Directory)) {
        if ($tried -ge $MaxReports -or $watch.Elapsed.TotalSeconds -ge $MaxSeconds) { break }
        $report = Read-KerassQueuedReport -File $file -InstallationId $InstallationId
        if ($report.Reason) {
            Move-KerassRejectedReport -Directory $Directory -File $file -Reason $report.Reason
            $result.Rejected++
            continue
        }

        $tried++
        $reply = & $Send $report.Bytes
        if ($reply.Action -ceq 'sent') {
            $file.Delete()
            $result.Sent++; $skippedInRow = 0
            if ($reply.Code -ceq 'duplicate') { $result.Duplicates++ }
            continue
        }
        if ($reply.Action -ceq 'reject') {
            Move-KerassRejectedReport -Directory $Directory -File $file -Reason $reply.Code
            $result.Rejected++; $skippedInRow = 0
            continue
        }

        $result.Problem = [string]$reply.Code
        $retryAfter = [math]::Max($retryAfter, [long]$reply.RetryAfter)
        if ($reply.Action -ceq 'skip') {
            $result.Skipped++; $skippedInRow++
            if ($skippedInRow -lt $MaxSkipped) { continue }
        }
        $longest = $reply.Action -ceq 'hold'
        break
    }

    $state = Get-KerassQueueState -Directory $Directory
    if ($result.Problem) {
        $state.Failures = [math]::Min($state.Failures + 1, 1000)
        $result.WaitSeconds = Get-KerassQueueDelay -Failures $state.Failures -RetryAfter $retryAfter -Longest:$longest
        $state.NextAttempt = [datetimeoffset]::UtcNow.ToUnixTimeSeconds() + $result.WaitSeconds
    }
    else { $state.Failures = 0; $state.NextAttempt = 0 }
    Save-KerassQueueState -Directory $Directory -State $state
    $result.Pending = Get-KerassQueueCount -Directory $Directory
    return $result
}

Export-ModuleMember -Function Get-KerassQueueState, Limit-KerassQueue, Get-KerassQueueCount, Add-KerassQueuedReport, Set-KerassQueueServer, Get-KerassQueueDelay, Get-KerassQueueWait, Invoke-KerassQueueRound
