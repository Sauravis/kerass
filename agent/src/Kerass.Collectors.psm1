# Recopiladores: leen el estado del equipo y devuelven hechos, sin valorarlos.
# Todos son de solo lectura y funcionan sin permisos de administrador.

Set-StrictMode -Version 2.0

# Convierte los errores leves de los cmdlets en excepciones, para que 'catch' los capture.
$ErrorActionPreference = 'Stop'

$script:NetworkNamespace = 'root/StandardCimv2'
$script:CimTimeoutSeconds = 10

function New-KerassCheck {
    # Crea una comprobación. 'status' dice si se pudo MEDIR, no si el equipo está sano.
    param(
        [Parameter(Mandatory = $true)][string]$Id,
        [Parameter(Mandatory = $true)][string]$Target,
        [string]$Status = 'ok',
        [string]$ErrorCode,
        [hashtable]$Values
    )
    $check = @{ id = $Id; target = $Target; status = $Status }
    if ($ErrorCode) { $check.error_code = $ErrorCode }
    if ($Values) { $check.values = $Values }
    return $check
}

function New-KerassFailedCheck {
    # Traduce una excepción a un código propio. El mensaje original se descarta a propósito:
    # cambia con el idioma de Windows y puede contener rutas con el nombre del usuario.
    param([string]$Id, [string]$Target, [string]$ErrorCode, $ErrorRecord)

    $status = 'error'
    $exception = $ErrorRecord.Exception
    if ($exception -is [System.UnauthorizedAccessException]) {
        $status = 'not_permitted'
    }
    elseif ($exception.GetType().Name -eq 'CimException') {
        switch ([string]$exception.NativeErrorCode) {
            'AccessDenied' { $status = 'not_permitted' }
            'InvalidClass' { $status = 'not_supported' }
            'InvalidNamespace' { $status = 'not_supported' }
            'NotSupported' { $status = 'not_supported' }
        }
    }
    return New-KerassCheck -Id $Id -Target $Target -Status $status -ErrorCode $ErrorCode
}

function Get-KerassCim {
    # Punto único de consulta a CIM: siempre con límite de tiempo y solo las propiedades pedidas.
    param([string]$ClassName, [string]$Namespace = 'root/cimv2', [string]$Filter, [string[]]$Property)

    $query = @{
        ClassName           = $ClassName
        Namespace           = $Namespace
        Property            = $Property
        OperationTimeoutSec = $script:CimTimeoutSeconds
    }
    if ($Filter) { $query.Filter = $Filter }
    # El 'splatting' (@query) pasa la tabla como si fueran parámetros escritos uno a uno.
    Get-CimInstance @query
}

function Get-KerassCpu {
    param([int]$SampleCount = 3)

    try {
        $processors = @(Get-KerassCim -ClassName Win32_Processor -Property NumberOfCores, NumberOfLogicalProcessors, MaxClockSpeed)
        New-KerassCheck -Id 'cpu.info' -Target 'total' -Values @{
            cores              = ($processors | Measure-Object -Property NumberOfCores -Sum).Sum
            logical_processors = ($processors | Measure-Object -Property NumberOfLogicalProcessors -Sum).Sum
            max_clock_mhz      = ($processors | Measure-Object -Property MaxClockSpeed -Maximum).Maximum
        }
    }
    catch { New-KerassFailedCheck -Id 'cpu.info' -Target 'total' -ErrorCode 'CPU_INFO_FAILED' -ErrorRecord $_ }

    try {
        # Una sola lectura puede coincidir con un pico: se toman varias, separadas un segundo.
        $samples = for ($i = 0; $i -lt $SampleCount; $i++) {
            if ($i -gt 0) { Start-Sleep -Seconds 1 }
            (Get-KerassCim -ClassName Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'" -Property PercentProcessorTime).PercentProcessorTime
        }
        $summary = $samples | Measure-Object -Average -Maximum
        New-KerassCheck -Id 'cpu.usage' -Target 'total' -Values @{
            average_percent = $summary.Average
            max_percent     = $summary.Maximum
            sample_count    = $summary.Count
        }
    }
    catch { New-KerassFailedCheck -Id 'cpu.usage' -Target 'total' -ErrorCode 'CPU_USAGE_FAILED' -ErrorRecord $_ }
}

function Get-KerassMemory {
    try {
        $os = Get-KerassCim -ClassName Win32_OperatingSystem -Property TotalVisibleMemorySize, FreePhysicalMemory
        # Windows da estos valores en KB; '1KB' equivale a 1024 en PowerShell.
        $total = [long]$os.TotalVisibleMemorySize * 1KB
        $available = [long]$os.FreePhysicalMemory * 1KB
        New-KerassCheck -Id 'memory.usage' -Target 'total' -Values @{
            total_bytes     = $total
            available_bytes = $available
            used_percent    = 100 * ($total - $available) / $total
        }
    }
    catch { New-KerassFailedCheck -Id 'memory.usage' -Target 'total' -ErrorCode 'MEMORY_QUERY_FAILED' -ErrorRecord $_ }
}

function Get-KerassDisk {
    try {
        # DriveType=3 son unidades locales: excluye las de red, cuyo nombre puede ser sensible.
        $volumes = @(Get-KerassCim -ClassName Win32_LogicalDisk -Filter 'DriveType=3' -Property DeviceID, Size, FreeSpace)
        if ($volumes.Count -eq 0) {
            New-KerassCheck -Id 'disk.free_space' -Target 'all' -Status 'error' -ErrorCode 'DISK_NOT_FOUND'
        }
        foreach ($volume in $volumes) {
            if (-not $volume.Size) {
                # Ocurre, por ejemplo, con una unidad cifrada y bloqueada.
                New-KerassCheck -Id 'disk.free_space' -Target $volume.DeviceID -Status 'error' -ErrorCode 'DISK_SIZE_UNAVAILABLE'
                continue
            }
            New-KerassCheck -Id 'disk.free_space' -Target $volume.DeviceID -Values @{
                total_bytes  = [long]$volume.Size
                free_bytes   = [long]$volume.FreeSpace
                free_percent = 100 * $volume.FreeSpace / $volume.Size
            }
        }
    }
    catch { New-KerassFailedCheck -Id 'disk.free_space' -Target 'all' -ErrorCode 'DISK_QUERY_FAILED' -ErrorRecord $_ }

    try {
        $healthNames = @{ 0 = 'healthy'; 1 = 'warning'; 2 = 'unhealthy' }
        $disks = @(Get-KerassCim -Namespace 'root/Microsoft/Windows/Storage' -ClassName MSFT_PhysicalDisk -Property DeviceId, HealthStatus)
        for ($i = 0; $i -lt $disks.Count; $i++) {
            $code = [int]$disks[$i].HealthStatus
            $health = if ($healthNames.ContainsKey($code)) { $healthNames[$code] } else { 'unknown' }
            New-KerassCheck -Id 'disk.health' -Target "physical-$i" -Values @{ health = $health }
        }
    }
    catch { New-KerassFailedCheck -Id 'disk.health' -Target 'all' -ErrorCode 'DISK_HEALTH_FAILED' -ErrorRecord $_ }
}

function Get-KerassService {
    param([string[]]$Name = @())

    foreach ($serviceName in $Name) {
        try {
            # No se piden PathName (línea de comandos) ni StartName (cuenta de usuario).
            $service = Get-KerassCim -ClassName Win32_Service -Filter "Name='$serviceName'" -Property Name, State, StartMode
            if (-not $service) {
                New-KerassCheck -Id 'service.state' -Target $serviceName -Status 'error' -ErrorCode 'SERVICE_NOT_FOUND'
                continue
            }
            New-KerassCheck -Id 'service.state' -Target $serviceName -Values @{
                state      = $service.State.ToLowerInvariant().Replace(' ', '_')
                start_mode = $service.StartMode.ToLowerInvariant()
            }
        }
        catch { New-KerassFailedCheck -Id 'service.state' -Target $serviceName -ErrorCode 'SERVICE_QUERY_FAILED' -ErrorRecord $_ }
    }
}

function Test-KerassPing {
    # Se usa .NET porque Test-Connection devuelve objetos distintos en PowerShell 5.1 y 7.
    param([string]$Address)

    $ping = New-Object System.Net.NetworkInformation.Ping
    try {
        $best = $null
        foreach ($attempt in 1..2) {
            $reply = $ping.Send($Address, 1000)
            if ($reply.Status -eq 'Success') { $best = $reply.RoundtripTime; break }
        }
        return @{ Reachable = ($null -ne $best); DurationMs = $best }
    }
    finally { $ping.Dispose() }
}

function Get-KerassNetwork {
    # Las direcciones se usan solo dentro de esta función: nunca salen en el resultado.
    $ns = $script:NetworkNamespace
    $route = $null

    try {
        # La ruta por defecto indica por dónde sale el tráfico a otras redes. Se prefiere IPv4 y menor métrica.
        $route = Get-KerassCim -Namespace $ns -ClassName MSFT_NetRoute `
            -Filter "Store=1 AND (DestinationPrefix='0.0.0.0/0' OR DestinationPrefix='::/0')" `
            -Property DestinationPrefix, NextHop, InterfaceIndex, RouteMetric, InterfaceMetric |
            Sort-Object -Property @{ Expression = { $_.DestinationPrefix -ne '0.0.0.0/0' } },
                @{ Expression = { [long]$_.RouteMetric + [long]$_.InterfaceMetric } } |
            Select-Object -First 1

        $adapters = @(Get-KerassCim -Namespace $ns -ClassName MSFT_NetAdapter `
                -Property InterfaceIndex, InterfaceType, InterfaceOperationalStatus, HardwareInterface |
                Where-Object { $_.InterfaceOperationalStatus -eq 1 })
        $primary = if ($route) { $adapters | Where-Object { $_.InterfaceIndex -eq $route.InterfaceIndex } | Select-Object -First 1 }
        else { $adapters | Where-Object { $_.HardwareInterface } | Select-Object -First 1 }

        $values = @{ connected = [bool]($route -or $primary); type = 'none'; valid_address = $false }
        $index = if ($route) { $route.InterfaceIndex } elseif ($primary) { $primary.InterfaceIndex } else { $null }
        if ($null -ne $index) {
            $values.type = 'other'
            if ($primary) {
                switch ([int]$primary.InterfaceType) { 6 { $values.type = 'ethernet' } 71 { $values.type = 'wifi' } }
            }
            # AddressState 4 = preferida. PrefixOrigin 2 = automática de enlace local (169.254.x.x), inútil para salir.
            $addresses = @(Get-KerassCim -Namespace $ns -ClassName MSFT_NetIPAddress -Filter "InterfaceIndex=$index AND Store=1" `
                    -Property AddressState, PrefixOrigin | Where-Object { $_.AddressState -eq 4 -and $_.PrefixOrigin -ne 2 })
            $values.valid_address = $addresses.Count -gt 0

            $ipInterface = Get-KerassCim -Namespace $ns -ClassName MSFT_NetIPInterface `
                -Filter "InterfaceIndex=$index AND AddressFamily=2 AND Store=1" -Property Dhcp | Select-Object -First 1
            if ($ipInterface) { $values.dhcp_enabled = [int]$ipInterface.Dhcp -eq 1 }
        }
        New-KerassCheck -Id 'network.adapter' -Target 'primary' -Values $values
    }
    catch {
        New-KerassFailedCheck -Id 'network.adapter' -Target 'primary' -ErrorCode 'NETWORK_CONFIG_FAILED' -ErrorRecord $_
        # Sin saber si hay ruta, no se puede afirmar nada de la puerta de enlace.
        New-KerassCheck -Id 'network.gateway' -Target 'primary' -Status 'error' -ErrorCode 'GATEWAY_UNKNOWN'
        $route = $false
    }

    if ($route -isnot [bool]) {
        try {
            $hasGateway = $route -and @('0.0.0.0', '::') -notcontains $route.NextHop
            $values = @{ present = [bool]$hasGateway }
            if ($hasGateway) {
                $address = $route.NextHop
                # Las direcciones IPv6 de enlace local necesitan indicar la interfaz.
                if ($address -like 'fe80:*') { $address = "$address%$($route.InterfaceIndex)" }
                $result = Test-KerassPing -Address $address
                $values.reachable = $result.Reachable
                if ($result.Reachable) { $values.duration_ms = $result.DurationMs }
            }
            New-KerassCheck -Id 'network.gateway' -Target 'primary' -Values $values
        }
        catch { New-KerassFailedCheck -Id 'network.gateway' -Target 'primary' -ErrorCode 'GATEWAY_TEST_FAILED' -ErrorRecord $_ }
    }

    try {
        # Conectividad que Windows ya ha determinado por su cuenta: KERASS no contacta con ningún sitio web.
        $profiles = @(Get-KerassCim -Namespace $ns -ClassName MSFT_NetConnectionProfile -Property IPv4Connectivity, IPv6Connectivity)
        $best = 0
        foreach ($item in $profiles) {
            $best = [math]::Max($best, [math]::Max([int]$item.IPv4Connectivity, [int]$item.IPv6Connectivity))
        }
        $level = if ($best -eq 4) { 'internet' } elseif ($best -ge 2) { 'local' } else { 'none' }
        New-KerassCheck -Id 'network.connectivity' -Target 'windows' -Values @{ level = $level }
    }
    catch { New-KerassFailedCheck -Id 'network.connectivity' -Target 'windows' -ErrorCode 'CONNECTIVITY_QUERY_FAILED' -ErrorRecord $_ }
}

function Get-KerassDns {
    param([object[]]$Probe = @())

    foreach ($item in $Probe) {
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        try {
            $outcome = 'no_data'
            try {
                $records = @(Resolve-DnsName -Name $item.name -Type A -DnsOnly -QuickTimeout |
                        Where-Object { [string]$_.Type -eq 'A' })
                if ($records.Count -gt 0) { $outcome = 'resolved' }
            }
            catch [System.ComponentModel.Win32Exception] {
                # Que un nombre no resuelva no es un fallo de medición: se midió bien y el resultado es malo.
                switch ($_.Exception.NativeErrorCode) {
                    9003 { $outcome = 'name_not_found' }
                    9002 { $outcome = 'server_failure' }
                    9501 { $outcome = 'no_data' }
                    1460 { $outcome = 'timeout' }
                    default { $outcome = 'failed' }
                }
            }
            # Se identifica por 'id': un dominio interno podría revelar datos de la organización.
            New-KerassCheck -Id 'dns.resolve' -Target $item.id -Values @{
                resolved    = $outcome -eq 'resolved'
                outcome     = $outcome
                duration_ms = $watch.ElapsedMilliseconds
            }
        }
        catch { New-KerassFailedCheck -Id 'dns.resolve' -Target $item.id -ErrorCode 'DNS_QUERY_FAILED' -ErrorRecord $_ }
    }
}

Export-ModuleMember -Function Get-KerassCpu, Get-KerassMemory, Get-KerassDisk, Get-KerassService, Get-KerassNetwork, Get-KerassDns
