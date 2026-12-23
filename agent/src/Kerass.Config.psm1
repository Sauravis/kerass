# Lee y valida la configuración del agente.
# La configuración son datos: ningún valor de este archivo se ejecuta como código.

Set-StrictMode -Version 2.0

function Assert-KerassField {
    # Exige que un objeto tenga exactamente los campos esperados: ni más, ni menos.
    param($Object, [string[]]$Expected, [string]$Path)

    if ($Object -isnot [System.Management.Automation.PSCustomObject]) {
        throw "Configuración no válida: '$Path' debe ser un objeto."
    }
    $actual = @($Object.PSObject.Properties | ForEach-Object { $_.Name })
    foreach ($name in $Expected) {
        if ($actual -notcontains $name) { throw "Configuración no válida: falta '$name' en '$Path'." }
    }
    foreach ($name in $actual) {
        if ($Expected -notcontains $name) { throw "Configuración no válida: campo desconocido '$name' en '$Path'." }
    }
}

function Assert-KerassNumber {
    param($Value, [double]$Minimum, [double]$Maximum, [string]$Path, [switch]$Integer)

    # Un número en JSON puede llegar como Int32, Int64, Double o Decimal según la versión de PowerShell.
    $isNumber = $Value -is [int] -or $Value -is [long] -or $Value -is [double] -or $Value -is [decimal]
    if (-not $isNumber -or $Value -lt $Minimum -or $Value -gt $Maximum) {
        throw "Configuración no válida: '$Path' debe ser un número entre $Minimum y $Maximum."
    }
    if ($Integer -and [math]::Floor([double]$Value) -ne [double]$Value) {
        throw "Configuración no válida: '$Path' debe ser un número entero."
    }
}

function Assert-KerassThreshold {
    # En porcentajes de recurso libre, 'critical' tiene que ser menor que 'warning'.
    param($Threshold, [string]$Path)

    Assert-KerassField -Object $Threshold -Expected 'warning', 'critical' -Path $Path
    Assert-KerassNumber -Value $Threshold.warning -Minimum 0 -Maximum 100 -Path "$Path.warning"
    Assert-KerassNumber -Value $Threshold.critical -Minimum 0 -Maximum 100 -Path "$Path.critical"
    if ($Threshold.critical -ge $Threshold.warning) {
        throw "Configuración no válida: '$Path.critical' debe ser menor que '$Path.warning'."
    }
}

function Import-KerassConfig {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "No se encuentra el archivo de configuración: $Path"
    }
    try {
        $config = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    }
    catch {
        throw "El archivo de configuración no contiene un JSON válido: $Path"
    }

    Assert-KerassField -Object $config -Path 'raíz' -Expected 'timeout_seconds', 'cpu_samples', 'services', 'dns_probes', 'rules'
    Assert-KerassNumber -Value $config.timeout_seconds -Minimum 10 -Maximum 120 -Path 'timeout_seconds' -Integer
    Assert-KerassNumber -Value $config.cpu_samples -Minimum 1 -Maximum 5 -Path 'cpu_samples' -Integer

    # @( ) garantiza una lista aunque haya un solo elemento o ninguno.
    $services = @($config.services)
    if ($services.Count -gt 20) { throw "Configuración no válida: 'services' admite 20 elementos como máximo." }
    foreach ($service in $services) {
        # Sin comillas permitidas: el nombre se usa después dentro de un filtro de consulta.
        if ($service -isnot [string] -or $service -notmatch '\A[A-Za-z0-9_.$ -]{1,80}\z') {
            throw "Configuración no válida: nombre de servicio no permitido en 'services'."
        }
    }

    $probes = @($config.dns_probes)
    if ($probes.Count -gt 5) { throw "Configuración no válida: 'dns_probes' admite 5 elementos como máximo." }
    $ids = @()
    foreach ($probe in $probes) {
        Assert-KerassField -Object $probe -Expected 'id', 'name' -Path 'dns_probes'
        if ($probe.id -isnot [string] -or $probe.id -cnotmatch '\Aprobe-[0-9]{1,2}\z') {
            throw "Configuración no válida: el 'id' de 'dns_probes' debe tener la forma 'probe-1'."
        }
        if ($ids -contains $probe.id) { throw "Configuración no válida: 'id' repetido en 'dns_probes'." }
        $ids += $probe.id
        if ($probe.name -isnot [string] -or $probe.name.Length -gt 253 -or
            $probe.name -notmatch '\A[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)+\z') {
            throw "Configuración no válida: nombre de dominio no permitido en 'dns_probes'."
        }
    }

    Assert-KerassField -Object $config.rules -Path 'rules' -Expected 'disk_free_percent', 'memory_available_percent', 'service_stopped_severity'
    Assert-KerassThreshold -Threshold $config.rules.disk_free_percent -Path 'rules.disk_free_percent'
    Assert-KerassThreshold -Threshold $config.rules.memory_available_percent -Path 'rules.memory_available_percent'
    if (@('warning', 'critical') -cnotcontains $config.rules.service_stopped_severity) {
        throw "Configuración no válida: 'rules.service_stopped_severity' debe ser 'warning' o 'critical'."
    }

    return $config
}

Export-ModuleMember -Function Import-KerassConfig
