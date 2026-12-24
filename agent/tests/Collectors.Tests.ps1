$agentRoot = Split-Path -Parent $PSScriptRoot
$modulePath = Join-Path $agentRoot 'src\Kerass.Collectors.psm1'
Import-Module $modulePath -Force
Import-Module (Join-Path $agentRoot 'src\Kerass.Runner.psm1') -Force

Describe 'Recopiladores con datos simulados' {
    It 'calcula media y máximo de CPU con varias muestras' {
        $global:kerassSamples = New-Object System.Collections.Queue (, @(10, 20, 90))
        Mock -ModuleName Kerass.Collectors Start-Sleep { }
        Mock -ModuleName Kerass.Collectors Get-KerassCim { [pscustomobject]@{ NumberOfCores = 4; NumberOfLogicalProcessors = 8; MaxClockSpeed = 3000 } } -ParameterFilter { $ClassName -eq 'Win32_Processor' }
        Mock -ModuleName Kerass.Collectors Get-KerassCim { [pscustomobject]@{ PercentProcessorTime = $global:kerassSamples.Dequeue() } } -ParameterFilter { $ClassName -like 'Win32_Perf*' }
        $usage = Get-KerassCpu -SampleCount 3 | Where-Object { $_.id -eq 'cpu.usage' }
        Remove-Variable kerassSamples -Scope Global
        $usage.values.average_percent | Should Be 40
        $usage.values.max_percent | Should Be 90
        $usage.values.sample_count | Should Be 3
    }

    It 'convierte la memoria de KB a bytes' {
        Mock -ModuleName Kerass.Collectors Get-KerassCim { [pscustomobject]@{ TotalVisibleMemorySize = 1000; FreePhysicalMemory = 250 } }
        $check = Get-KerassMemory
        $check.values.total_bytes | Should Be 1024000
        $check.values.used_percent | Should Be 75
    }

    It 'no divide por cero con una unidad sin tamaño' {
        Mock -ModuleName Kerass.Collectors Get-KerassCim { [pscustomobject]@{ DeviceID = 'D:'; Size = $null; FreeSpace = $null } } -ParameterFilter { $ClassName -eq 'Win32_LogicalDisk' }
        Mock -ModuleName Kerass.Collectors Get-KerassCim { } -ParameterFilter { $ClassName -eq 'MSFT_PhysicalDisk' }
        $check = @(Get-KerassDisk)[0]
        $check.status | Should Be 'error'
        $check.error_code | Should Be 'DISK_SIZE_UNAVAILABLE'
    }

    It 'un fallo en un servicio no impide consultar los demás' {
        Mock -ModuleName Kerass.Collectors Get-KerassCim { throw 'fallo' } -ParameterFilter { $Filter -like '*Malo*' }
        Mock -ModuleName Kerass.Collectors Get-KerassCim { } -ParameterFilter { $Filter -like '*Inexistente*' }
        Mock -ModuleName Kerass.Collectors Get-KerassCim { [pscustomobject]@{ Name = 'Bueno'; State = 'Stop Pending'; StartMode = 'Auto' } } -ParameterFilter { $Filter -like '*Bueno*' }
        $checks = @(Get-KerassService -Name 'Malo', 'Inexistente', 'Bueno')
        $checks[0].error_code | Should Be 'SERVICE_QUERY_FAILED'
        $checks[1].error_code | Should Be 'SERVICE_NOT_FOUND'
        $checks[2].values.state | Should Be 'stop_pending'
    }

    It 'sin red devuelve desconectado y no intenta hacer ping' {
        Mock -ModuleName Kerass.Collectors Get-KerassCim { }
        Mock -ModuleName Kerass.Collectors Test-KerassPing { throw 'no debería llamarse' }
        $checks = @(Get-KerassNetwork)
        $checks.Count | Should Be 3
        $checks[0].values.connected | Should Be $false
        $checks[1].values.present | Should Be $false
        $checks[2].values.level | Should Be 'none'
    }

    It 'considera no válida una dirección automática 169.254 (PrefixOrigin 2)' {
        Mock -ModuleName Kerass.Collectors Get-KerassCim {
            switch ($ClassName) {
                'MSFT_NetAdapter' { [pscustomobject]@{ InterfaceIndex = 7; InterfaceType = 71; InterfaceOperationalStatus = 1; HardwareInterface = $true } }
                'MSFT_NetIPAddress' { [pscustomobject]@{ AddressState = 4; PrefixOrigin = 2 } }
                'MSFT_NetIPInterface' { [pscustomobject]@{ Dhcp = 1 } }
            }
        }
        $adapter = @(Get-KerassNetwork)[0]
        $adapter.values.type | Should Be 'wifi'
        $adapter.values.valid_address | Should Be $false
        $adapter.values.dhcp_enabled | Should Be $true
    }

    It 'si falla la consulta de red, la puerta de enlace queda como desconocida' {
        Mock -ModuleName Kerass.Collectors Get-KerassCim { throw 'fallo' }
        $checks = @(Get-KerassNetwork)
        ($checks | ForEach-Object { $_.status }) -join ',' | Should Be 'error,error,error'
    }
}

Describe 'Traducción de errores de Windows' {
    function New-TestCimError {
        # Crea el mismo tipo de error que devuelve Windows, sin depender del hardware ni de los permisos.
        param([string]$Code)
        $exception = New-Object Microsoft.Management.Infrastructure.CimException 'error simulado'
        $native = [Microsoft.Management.Infrastructure.NativeErrorCode]$Code
        [Microsoft.Management.Infrastructure.CimException].GetProperty('NativeErrorCode').SetValue($exception, $native, $null)
        return $exception
    }

    $expected = [ordered]@{
        AccessDenied = 'not_permitted'; NotSupported = 'not_supported'; InvalidClass = 'not_supported'
        InvalidNamespace = 'not_supported'; Failed = 'error'
    }
    foreach ($code in $expected.Keys) {
        It "$code -> $($expected[$code])" {
            $global:kerassError = New-TestCimError $code
            try {
                # Recorre un recopilador real: la consulta falla con el error simulado.
                Mock -ModuleName Kerass.Collectors Get-KerassCim { throw $global:kerassError }
                $checks = @(Get-KerassDisk)
            }
            finally { Remove-Variable kerassError -Scope Global }
            ($checks | ForEach-Object { "$($_.id):$($_.status)" }) -join ',' | Should Be "disk.free_space:$($expected[$code]),disk.health:$($expected[$code])"
        }
    }
}

Describe 'Recopiladores contra el equipo real' {
    It 'un nombre DNS inexistente es una medición correcta con mal resultado' {
        $check = Get-KerassDns -Probe ([pscustomobject]@{ id = 'probe-1'; name = 'no-existe.invalid' })
        $check.status | Should Be 'ok'
        $check.values.resolved | Should Be $false
    }

    It 'traduce un acceso denegado real de Windows a not_permitted' {
        $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
        if ($isAdmin) { Set-TestInconclusive 'Esta prueba necesita una consola sin elevar.' }
        InModuleScope Kerass.Collectors {
            $code = ''
            try { Get-KerassCim -Namespace root/wmi -ClassName MSStorageDriver_FailurePredictStatus -Property PredictFailure; throw 'sin error' }
            catch {
                $check = New-KerassFailedCheck -Id 'disk.health' -Target 'all' -ErrorCode 'X' -ErrorRecord $_
                if ($_.Exception.GetType().Name -eq 'CimException') { $code = [string]$_.Exception.NativeErrorCode }
            }
            if ($code -eq 'NotSupported') {
                # Ocurre con discos virtuales: no hay acceso que denegar. La traducción se prueba arriba con errores simulados.
                $check.status | Should Be 'not_supported'
                Set-TestInconclusive 'No aplicable: el disco de este equipo no admite la consulta.'
            }
            $check.status | Should Be 'not_permitted'
        }
    }
}

Describe 'Límite de tiempo' {
    $fake = Join-Path $TestDrive 'Fake.psm1'
    Set-Content $fake -Encoding UTF8 -Value @'
function Get-Blocked { [System.Threading.Thread]::Sleep(15000) }
function Get-Broken { throw 'C:\Users\alguien\secreto' }
function Get-Fine { param($Value) @{ id = 'x'; target = $Value; status = 'ok' } }
'@
    It 'abandona un recopilador bloqueado que no se puede interrumpir' {
        $watch = [Diagnostics.Stopwatch]::StartNew()
        $check = Invoke-KerassCollector -ModulePath $fake -FunctionName Get-Blocked -CheckId 'cpu.usage' -TimeoutSeconds 1
        $check.status | Should Be 'timeout'
        $watch.Elapsed.TotalSeconds | Should BeLessThan 6
    }
    It 'convierte un fallo inesperado en un código, sin el mensaje original' {
        $check = Invoke-KerassCollector -ModulePath $fake -FunctionName Get-Broken -CheckId 'cpu.usage' -TimeoutSeconds 10
        $check.error_code | Should Be 'COLLECTOR_FAILED'
        ($check | ConvertTo-Json) | Should Not Match 'secreto'
    }
    It 'entrega los parámetros al recopilador' {
        (Invoke-KerassCollector -ModulePath $fake -FunctionName Get-Fine -Parameters @{ Value = 'hola' } -CheckId 'x' -TimeoutSeconds 10).target | Should Be 'hola'
    }
}
