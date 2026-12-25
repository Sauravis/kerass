# Construye el informe según el contrato de datos y lo guarda de forma segura.

Set-StrictMode -Version 2.0

# Lista de campos permitidos. Lo que no esté aquí NO llega al informe.
# 'number' y 'boolean' indican el tipo; una lista indica los únicos textos admitidos.
$script:AllowedValues = @{
    'cpu.info'             = @{ cores = 'number'; logical_processors = 'number'; max_clock_mhz = 'number' }
    'cpu.usage'            = @{ average_percent = 'number'; max_percent = 'number'; sample_count = 'number' }
    'memory.usage'         = @{ total_bytes = 'number'; available_bytes = 'number'; used_percent = 'number' }
    'disk.free_space'      = @{ total_bytes = 'number'; free_bytes = 'number'; free_percent = 'number' }
    'disk.health'          = @{ health = @('healthy', 'warning', 'unhealthy', 'unknown') }
    'service.state'        = @{
        state      = @('running', 'stopped', 'start_pending', 'stop_pending', 'continue_pending', 'pause_pending', 'paused', 'unknown')
        start_mode = @('auto', 'manual', 'disabled', 'boot', 'system', 'unknown')
    }
    'network.adapter'      = @{ connected = 'boolean'; valid_address = 'boolean'; dhcp_enabled = 'boolean'; type = @('ethernet', 'wifi', 'other', 'none') }
    'network.gateway'      = @{ present = 'boolean'; reachable = 'boolean'; duration_ms = 'number' }
    'network.connectivity' = @{ level = @('internet', 'local', 'none') }
    'dns.resolve'          = @{
        resolved    = 'boolean'
        outcome     = @('resolved', 'name_not_found', 'server_failure', 'no_data', 'timeout', 'failed')
        duration_ms = 'number'
    }
}
# Campos que pueden faltar sin que el resultado sea inválido.
$script:OptionalValues = @('dhcp_enabled', 'reachable', 'duration_ms')
$script:AllowedStatus = @('ok', 'not_permitted', 'not_supported', 'timeout', 'error')

function ConvertTo-KerassNumber {
    # Devuelve un entero o un decimal redondeado; $null si no es un número utilizable.
    param($Value)

    if ($null -eq $Value -or $Value -is [bool] -or $Value -is [string] -or $Value -isnot [System.ValueType]) { return $null }
    try { $number = [double]$Value } catch { return $null }
    if ([double]::IsNaN($number) -or [double]::IsInfinity($number) -or $number -lt 0) { return $null }
    if ([math]::Floor($number) -eq $number) { return [long]$number }
    # Un decimal puede quedar entero al redondearlo (99.96 -> 100). Se convierte también, porque
    # PowerShell 7 lo escribiría como 100.0 y la 5.1 como 100.
    $rounded = [math]::Round($number, 1)
    if ([math]::Floor($rounded) -eq $rounded) { return [long]$rounded }
    return $rounded
}

function ConvertTo-KerassSafeCheck {
    # Copia una comprobación campo a campo, dejando fuera todo lo no previsto.
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)]$Check)

    if ($Check -isnot [System.Collections.IDictionary]) { return }
    $id = [string]$Check['id']
    if (-not $script:AllowedValues.ContainsKey($id)) { return }

    $target = [string]$Check['target']
    if ($target -notmatch '\A[A-Za-z0-9_.:$ -]{1,80}\z') { $target = 'invalid' }
    $status = [string]$Check['status']
    if ($script:AllowedStatus -cnotcontains $status) { $status = 'error' }

    $safe = [ordered]@{ id = $id; target = $target; status = $status }
    if ($status -ne 'ok') {
        $code = [string]$Check['error_code']
        $safe.error_code = if ($code -cmatch '\A[A-Z0-9_]{1,60}\z') { $code } else { 'UNSPECIFIED' }
        return $safe
    }

    $values = [ordered]@{}
    $source = $Check['values']
    $allowed = $script:AllowedValues[$id]
    foreach ($name in ($allowed.Keys | Sort-Object)) {
        $value = $null
        if ($source -is [System.Collections.IDictionary] -and $source.Contains($name)) {
            $raw = $source[$name]
            $rule = $allowed[$name]
            if ($rule -is [array]) { if ($rule -ccontains $raw) { $value = [string]$raw } }
            elseif ($rule -eq 'boolean') { if ($raw -is [bool]) { $value = [bool]$raw } }
            else { $value = ConvertTo-KerassNumber -Value $raw }
        }
        elseif ($script:OptionalValues -contains $name) { continue }

        if ($null -eq $value) {
            # Falta un dato o no es del tipo esperado: no se da por bueno ni se inventa un cero.
            $safe.status = 'error'
            $safe.error_code = 'INVALID_RESULT'
            return $safe
        }
        $values[$name] = $value
    }
    $safe.values = $values
    return $safe
}

function Get-KerassSystemInfo {
    # Se leen dos valores concretos del registro, sin tocar el nombre del equipo ni el del propietario.
    $key = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    $build = [int](Get-ItemProperty -LiteralPath $key -Name CurrentBuildNumber -ErrorAction Stop).CurrentBuildNumber
    $type = (Get-ItemProperty -LiteralPath $key -Name InstallationType -ErrorAction Stop).InstallationType
    # Windows 11 se sigue identificando como 10.0: se distingue por el número de compilación.
    $name = if ($type -ne 'Client') { 'windows-server' } elseif ($build -ge 22000) { 'windows-11' } else { 'windows-10' }
    return [ordered]@{ os_name = $name; os_build = $build }
}

function New-KerassReport {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$InstallationId,
        [Parameter(Mandatory = $true)][string]$AgentVersion,
        [Parameter(Mandatory = $true)]$System,
        [Parameter(Mandatory = $true)][string]$OverallStatus,
        [AllowEmptyCollection()][object[]]$Check = @(),
        [AllowEmptyCollection()][object[]]$Finding = @(),
        [Parameter(Mandatory = $true)][long]$DurationMs,
        [long]$QueuedReports = 0,
        [long]$DroppedReports = 0,
        [string]$ReportId = [guid]::NewGuid().ToString(),
        [datetime]$CollectedAt = [datetime]::UtcNow
    )

    [ordered]@{
        schema_version = '1.0'
        report_id      = $ReportId
        # Texto UTC explícito: cada versión de PowerShell convierte las fechas a JSON de una forma distinta.
        collected_at   = $CollectedAt.ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [cultureinfo]::InvariantCulture)
        overall_status = $OverallStatus
        agent          = [ordered]@{
            installation_id = $InstallationId
            version         = $AgentVersion
            runtime         = 'powershell-{0}.{1}' -f $PSVersionTable.PSVersion.Major, $PSVersionTable.PSVersion.Minor
        }
        system         = $System
        checks         = @($Check)
        findings       = @($Finding)
        # Los dos contadores son cero si el diagnóstico no usa la cola de envío.
        agent_health   = [ordered]@{ duration_ms = $DurationMs; queued_reports = $QueuedReports; dropped_reports = $DroppedReports }
    }
}

function ConvertTo-KerassJson {
    # Sin -Depth, ConvertTo-Json corta a partir del segundo nivel y estropea los datos sin avisar.
    param([Parameter(Mandatory = $true)]$Report)
    ConvertTo-Json -InputObject $Report -Depth 8
}

function Write-KerassFile {
    # Escribe en un archivo temporal y después lo renombra: nunca queda un archivo a medias con nombre válido.
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][string]$Content)

    $temporary = "$Path.tmp"
    $utf8WithoutBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($temporary, $Content, $utf8WithoutBom)
    # File.Move falla si el destino existe, así que no sobrescribe nada por accidente.
    [System.IO.File]::Move($temporary, $Path)
}

function Save-KerassReport {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)]$Report, [Parameter(Mandatory = $true)][string]$Directory)

    [void][System.IO.Directory]::CreateDirectory($Directory)
    $stamp = $Report.collected_at -replace '[-:]', ''
    $path = Join-Path -Path $Directory -ChildPath "report-$stamp-$($Report.report_id.Substring(0, 8)).json"
    Write-KerassFile -Path $path -Content (ConvertTo-KerassJson -Report $Report)
    return $path
}

function Get-KerassInstallationId {
    # Identificador aleatorio y estable. No se calcula a partir de ningún dato del equipo.
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Directory)

    $path = Join-Path -Path $Directory -ChildPath 'installation.json'
    if (-not (Test-Path -LiteralPath $path)) {
        $id = [guid]::NewGuid().ToString()
        Write-KerassFile -Path $path -Content (ConvertTo-Json -InputObject ([ordered]@{ installation_id = $id }))
        return $id
    }

    $parsed = [guid]::Empty
    try { $stored = [string](Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json).installation_id }
    catch { $stored = '' }
    if (-not [guid]::TryParse($stored, [ref]$parsed) -or $parsed -eq [guid]::Empty) {
        # No se crea otro en silencio: el equipo parecería uno nuevo y perdería su historial.
        throw "El archivo de identidad está dañado: $path. Bórralo solo si aceptas que el agente tenga una identidad nueva."
    }
    return $parsed.ToString()
}

Export-ModuleMember -Function ConvertTo-KerassSafeCheck, Get-KerassSystemInfo, New-KerassReport, ConvertTo-KerassJson, Save-KerassReport, Get-KerassInstallationId
