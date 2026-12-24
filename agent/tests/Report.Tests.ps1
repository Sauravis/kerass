$agentRoot = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $agentRoot 'src\Kerass.Report.psm1') -Force
Import-Module (Join-Path $agentRoot 'src\Kerass.Rules.psm1') -Force
Import-Module (Join-Path $agentRoot 'src\Kerass.Config.psm1') -Force
. (Join-Path $PSScriptRoot 'ContractHelper.ps1')

Describe 'Filtro de privacidad' {
    It 'elimina los campos no previstos' {
        $safe = ConvertTo-KerassSafeCheck -Check @{
            id = 'service.state'; target = 'X'; status = 'ok'; user = 'ana'
            values = @{ state = 'running'; start_mode = 'auto'; path_name = 'C:\app.exe --clave=1'; start_name = '.\ana' }
        }
        ($safe.Keys -join ',') | Should Be 'id,target,status,values'
        ($safe.values.Keys -join ',') | Should Be 'start_mode,state'
    }
    It 'descarta una comprobación desconocida' { ConvertTo-KerassSafeCheck -Check @{ id = 'user.name'; status = 'ok' } | Should BeNullOrEmpty }
    It 'sustituye un objetivo o un código con texto libre' {
        $safe = ConvertTo-KerassSafeCheck -Check @{ id = 'cpu.usage'; target = 'C:\Users\ana'; status = 'error'; error_code = 'No existe C:\Users\ana' }
        $safe.target | Should Be 'invalid'
        $safe.error_code | Should Be 'UNSPECIFIED'
    }
    foreach ($bad in @(@{ N = 'texto'; V = 'Se requieren privilegios' }, @{ N = 'nulo'; V = $null }, @{ N = 'negativo'; V = -1 }, @{ N = 'NaN'; V = [double]::NaN }, @{ N = 'booleano'; V = $true })) {
        It "no da por bueno un valor que no es un número: $($bad.N)" {
            $safe = ConvertTo-KerassSafeCheck -Check @{ id = 'cpu.usage'; target = 'total'; status = 'ok'; values = @{ average_percent = $bad.V; max_percent = 1; sample_count = 1 } }
            $safe.status | Should Be 'error'
            $safe.error_code | Should Be 'INVALID_RESULT'
        }
    }

    # PowerShell 7 escribe el decimal 100 como '100.0' y la 5.1 como '100': tiene que salir como entero.
    foreach ($case in @(@(99.96, 100), @(0.02, 0), @(41.98, 42))) {
        $value = $case[0]; $expected = $case[1]
        It "un decimal que se redondea a entero sale como entero: $value -> $expected" {
            $raw = @{ id = 'disk.free_space'; target = 'C:'; status = 'ok'; values = @{ total_bytes = 1; free_bytes = 1; free_percent = $value } }
            $safe = ConvertTo-KerassSafeCheck -Check $raw
            $safe.values.free_percent | Should Be $expected
            $safe.values.free_percent.GetType().Name | Should Be 'Int64'
        }
    }
    It 'conserva un decimal que no se redondea a entero' {
        $raw = @{ id = 'disk.free_space'; target = 'C:'; status = 'ok'; values = @{ total_bytes = 1; free_bytes = 1; free_percent = 33.34 } }
        (ConvertTo-KerassSafeCheck -Check $raw).values.free_percent | Should Be 33.3
    }
}

Describe 'Informe y archivos' {
    $check = ConvertTo-KerassSafeCheck -Check @{ id = 'disk.health'; target = 'physical-0'; status = 'ok'; values = @{ health = 'healthy' } }
    $base = @{ InstallationId = [guid]::NewGuid().ToString(); AgentVersion = '0.1.0'; System = [ordered]@{ os_name = 'windows-11'; os_build = 26100 }; OverallStatus = 'ok'; DurationMs = 1 }

    It 'mantiene como listas las de cero y un elemento' {
        $json = ConvertTo-KerassJson (New-KerassReport @base -Check $check)
        $json | Should Match '"checks":\s*\['
        $json | Should Match '"findings":\s*\[\s*\]'
        Test-KerassContract ($json | ConvertFrom-Json) | Should BeNullOrEmpty
    }
    It 'escribe la fecha en UTC con el mismo formato en cualquier idioma' {
        $date = New-Object DateTime 2027, 1, 15, 9, 30, 0, ([DateTimeKind]::Utc)
        (New-KerassReport @base -CollectedAt $date.ToLocalTime()).collected_at | Should Be '2027-01-15T09:30:00Z'
    }
    It 'guarda en UTF-8 sin BOM y sin dejar archivos temporales' {
        $path = Save-KerassReport -Report (New-KerassReport @base -Check $check) -Directory (Join-Path $TestDrive 'r')
        [IO.File]::ReadAllBytes($path)[0] | Should Be ([byte][char]'{')
        @(Get-ChildItem (Join-Path $TestDrive 'r')).Count | Should Be 1
    }
    It 'conserva la identidad entre ejecuciones y no reemplaza una dañada' {
        $first = Get-KerassInstallationId -Directory $TestDrive
        Get-KerassInstallationId -Directory $TestDrive | Should Be $first
        Set-Content (Join-Path $TestDrive 'installation.json') '{ dañado'
        { Get-KerassInstallationId -Directory $TestDrive } | Should Throw 'identidad está dañado'
    }
}

Describe 'Ejemplos del contrato' {
    $rules = (Import-KerassConfig (Join-Path $agentRoot 'config\agent.config.json')).rules
    $files = @(Get-ChildItem (Join-Path (Split-Path -Parent $agentRoot) 'contracts\examples') -Filter *.json)

    It 'hay ejemplos que comprobar' { $files.Count | Should Be 3 }
    foreach ($file in $files) {
        It "$($file.Name) cumple el contrato y sus hallazgos coinciden con las reglas" {
            $example = Get-Content $file.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
            Test-KerassContract $example | Should BeNullOrEmpty
            $checks = @($example.checks | ForEach-Object { ConvertTo-KerassSafeCheck -Check (ConvertTo-TestHashtable $_) })
            $findings = @(Get-KerassFinding -Check $checks -Rules $rules)
            (ConvertTo-Json $findings -Compress) | Should Be (ConvertTo-Json @($example.findings) -Compress)
            Get-KerassOverallStatus -Check $checks -Finding $findings | Should Be $example.overall_status
        }
    }
}
