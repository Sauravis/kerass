# Ejecuta el agente completo en este equipo, en un proceso aparte. Solo lee; escribe en una carpeta temporal.
$agentRoot = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $agentRoot 'src\Kerass.Report.psm1') -Force
. (Join-Path $PSScriptRoot 'ContractHelper.ps1')

function Invoke-TestAgent {
    param([string]$Data, [string]$Config = (Join-Path $agentRoot 'config\agent.config.json'), [switch]$Queue)
    # Se usa el mismo ejecutable que lanza las pruebas: powershell.exe (5.1) o pwsh.exe (7).
    $exe = (Get-Process -Id $PID).Path
    $output = & $exe -NoProfile -File (Join-Path $agentRoot 'Invoke-KerassAgent.ps1') -DataDirectory $Data -ConfigPath $Config $(if ($Queue) { '-Queue' })
    $code = $LASTEXITCODE
    $file = Get-ChildItem (Join-Path $Data 'reports') -Filter *.json -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -Last 1
    @{ Code = $code; Output = $output -join "`n"; Json = $(if ($file) { Get-Content $file.FullName -Raw -Encoding UTF8 }) }
}

Describe 'Agente completo' {
    $data = Join-Path $TestDrive 'normal'
    $run = Invoke-TestAgent -Data $data

    It 'termina con código de salida 0' {
        $run.Code | Should Be 0
    }
    It 'genera un informe conforme al contrato' {
        Test-KerassContract ($run.Json | ConvertFrom-Json) | Should BeNullOrEmpty
    }
    It 'cubre todas las áreas' {
        $ids = @(($run.Json | ConvertFrom-Json).checks | ForEach-Object { $_.id } | Sort-Object -Unique) -join ','
        $ids | Should Be 'cpu.info,cpu.usage,disk.free_space,disk.health,dns.resolve,memory.usage,network.adapter,network.connectivity,network.gateway,service.state'
    }
    It 'no contiene datos personales reales de este equipo' {
        $secrets = @($env:USERNAME, $env:COMPUTERNAME, $env:USERDOMAIN)
        $secrets += Get-CimInstance Win32_NetworkAdapterConfiguration | ForEach-Object { $_.MACAddress; $_.IPAddress; $_.DefaultIPGateway; $_.DNSServerSearchOrder }
        $secrets += (Get-CimInstance Win32_BIOS).SerialNumber
        $secrets += Get-CimInstance Win32_DiskDrive | ForEach-Object { ([string]$_.SerialNumber).Trim() }
        $secrets += Get-CimInstance Win32_LogicalDisk | ForEach-Object { $_.VolumeSerialNumber; $_.VolumeName }
        $secrets = @($secrets | Where-Object { $_ } | Sort-Object -Unique)
        $secrets.Count | Should BeGreaterThan 5
        # Se comparan palabras completas y se cuenta, para no mostrar el dato si la prueba falla.
        $found = @($secrets | Where-Object { $run.Json -match ('(?<![A-Za-z0-9])' + [regex]::Escape($_) + '(?![A-Za-z0-9])') })
        $found.Count | Should Be 0
        $run.Json | Should Not Match '\\\\|Users'
    }
    It 'rechaza una segunda ejecución simultánea' {
        $lock = [IO.File]::Open((Join-Path $data 'agent.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
        try { $second = Invoke-TestAgent -Data $data } finally { $lock.Dispose() }
        $second.Code | Should Be 1
        $second.Output | Should Match 'otra ejecuci'
    }
}

Describe 'Agente completo con la cola de envío' {
    # El informe es el de este equipo, pero no sale de la carpeta temporal: no hay alta ni se llama al envío.
    $data = Join-Path $TestDrive 'cola'
    $queue = Join-Path $data 'queue'
    It 'sin -Queue no crea la cola' {
        (Invoke-TestAgent -Data $data).Code | Should Be 0
        @(Get-ChildItem $data -Name | Sort-Object) -join ',' | Should Be 'agent.lock,installation.json,reports'
    }
    It 'con -Queue deja en la cola los mismos bytes y cuenta lo que ya había' {
        [void][IO.Directory]::CreateDirectory($queue)
        $now = [datetime]::UtcNow
        [IO.File]::WriteAllText((Join-Path $queue "report-$($now.AddHours(-1).ToString("yyyyMMdd'T'HHmmss'Z'"))-00000001.json"), '{}')
        [IO.File]::WriteAllText((Join-Path $queue "report-$($now.AddHours(-30).ToString("yyyyMMdd'T'HHmmss'Z'"))-00000002.json"), '{}')
        $run = Invoke-TestAgent -Data $data -Queue
        $run.Code | Should Be 0
        $run.Output | Should Match 'Todavía no se ha enviado|no se ha enviado'
        $report = $run.Json | ConvertFrom-Json
        Test-KerassContract $report | Should BeNullOrEmpty
        $report.agent_health.queued_reports | Should Be 1
        $report.agent_health.dropped_reports | Should Be 1
        $queued = @(Get-ChildItem $queue -Name)
        $queued.Count | Should Be 2
        $last = Get-ChildItem (Join-Path $data 'reports') | Sort-Object LastWriteTime | Select-Object -Last 1
        (Get-FileHash (Join-Path $queue $last.Name)).Hash | Should Be (Get-FileHash $last.FullName).Hash
    }
}

Describe 'Agente completo con problemas provocados por la configuración' {
    It 'detecta disco, memoria, DNS y servicio inexistente sin tocar el equipo' {
        $config = Get-Content (Join-Path $agentRoot 'config\agent.config.json') -Raw | ConvertFrom-Json
        $config.cpu_samples = 1
        $config.services = @('KerassNoExiste')
        $config.dns_probes = @(@{ id = 'probe-1'; name = 'no-existe.invalid' })
        # Con umbrales tan altos, cualquier equipo real incumple la regla.
        $config.rules.disk_free_percent = @{ warning = 100; critical = 99.9 }
        $config.rules.memory_available_percent = @{ warning = 100; critical = 99.9 }
        $path = Join-Path $TestDrive 'problemas.json'
        ConvertTo-Json $config -Depth 5 | Set-Content $path -Encoding UTF8

        $report = (Invoke-TestAgent -Data (Join-Path $TestDrive 'problemas') -Config $path).Json | ConvertFrom-Json
        Test-KerassContract $report | Should BeNullOrEmpty
        $report.overall_status | Should Be 'critical'
        $rules = @($report.findings | ForEach-Object { $_.rule })
        $rules -contains 'disk.low_space' | Should Be $true
        $rules -contains 'memory.low_available' | Should Be $true
        ($rules -contains 'dns.resolution_failed' -or $rules -contains 'network.disconnected') | Should Be $true
        @($report.checks | Where-Object { $_.error_code -eq 'SERVICE_NOT_FOUND' }).Count | Should Be 1
    }
}

Describe 'Agente completo con nombres DNS internos' {
    function Invoke-DnsScenario {
        param([string]$Name, [object[]]$Probe)
        $config = Get-Content (Join-Path $agentRoot 'config\agent.config.json') -Raw | ConvertFrom-Json
        $config.cpu_samples = 1
        $config.external_access = 'not_expected'
        $config.dns_probes = $Probe
        $path = Join-Path $TestDrive "$Name.json"
        ConvertTo-Json $config -Depth 5 | Set-Content $path -Encoding UTF8
        Invoke-TestAgent -Data (Join-Path $TestDrive $Name) -Config $path
    }
    $external = @{ id = 'probe-2'; name = 'externo-kerass.invalid'; scope = 'external' }

    It 'un fallo interno es crítico aunque la red esté aislada, y el informe no revela los dominios' {
        $run = Invoke-DnsScenario 'interno' @(@{ id = 'probe-1'; name = 'interno-kerass.invalid'; scope = 'internal' }, $external)
        $report = $run.Json | ConvertFrom-Json
        Test-KerassContract $report | Should BeNullOrEmpty
        $report.overall_status | Should Be 'critical'
        $rules = @($report.findings | ForEach-Object { $_.rule })
        ($rules -contains 'dns.internal_failed' -or $rules -contains 'network.disconnected') | Should Be $true
        $run.Json | Should Not Match 'kerass\.invalid|scope|external_access'
        $run.Output | Should Not Match 'kerass\.invalid'
    }
    It 'un fallo externo se consulta y se registra, pero no genera hallazgos en una red aislada' {
        $report = (Invoke-DnsScenario 'externo' @($external)).Json | ConvertFrom-Json
        Test-KerassContract $report | Should BeNullOrEmpty
        ($report.checks | Where-Object { $_.id -eq 'dns.resolve' }).values.resolved | Should Be $false
        @($report.findings | Where-Object { $_.rule -like 'dns.*' -or $_.rule -eq 'network.no_internet' }).Count | Should Be 0
    }
}

Describe 'Reglas de seguridad del código' {
    $files = @(Get-ChildItem $agentRoot -Recurse -Include *.ps1, *.psm1 | Where-Object { $_.FullName -notlike '*\tests\*' })
    foreach ($file in $files) {
        It "$($file.Name) no ejecuta texto, no usa la red sin permiso y no modifica el equipo" {
            $tokens = $null; $errors = $null
            $tree = [Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors)
            @($errors).Count | Should Be 0
            # Se analiza el código, no el texto: así los comentarios no dan falsas alarmas.
            $commands = @($tree.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() } | Where-Object { $_ })
            $banned = @($commands | Where-Object { $_ -match '^(iex|iwr|irm|curl|wget|Invoke-(Expression|WebRequest|RestMethod|Command|CimMethod|WmiMethod)|Start-(Process|Service|BitsTransfer)|(Stop|Restart|Set|New|Remove)-(Service|Item|ItemProperty|CimInstance|Computer)|Add-Type)$' })
            $banned -join ',' | Should Be ''
            $tree.Extent.Text | Should Not Match 'WebClient|HttpClient|TcpClient|Sockets|ScriptBlock\]::Create|DownloadString'
            # Solo un módulo puede hacer peticiones, y solo pueden cargarlo el alta y el envío.
            if ($file.Name -ne 'Kerass.Server.psm1') { $tree.Extent.Text | Should Not Match 'WebRequest|ServicePoint|https?://(?!127\.0\.0\.1:5443)' }
            # El instalador solo puede nombrar el alta, y la ronda, el envío: los ejecutan en otro proceso.
            if ($file.Name -notin 'Kerass.Server.psm1', 'Register-KerassAgent.ps1', 'Send-KerassReport.ps1') { $tree.Extent.Text | Should Not Match "Import-Module.*Kerass\.Server" }
            if ($file.Name -notin 'Kerass.Server.psm1', 'Register-KerassAgent.ps1', 'Send-KerassReport.ps1', 'Install-KerassAgent.ps1') { $tree.Extent.Text | Should Not Match "Kerass\.Server|'Server'|Register-Kerass" }
            # La ayuda puede nombrar el envío, pero ningún otro script puede lanzarlo.
            $code = @($tokens | Where-Object { $_.Kind -ne 'Comment' } | ForEach-Object { $_.Text }) -join ' '
            if ($file.Name -notin 'Kerass.Server.psm1', 'Send-KerassReport.ps1', 'Invoke-KerassRound.ps1', 'Install-KerassAgent.ps1') { $code | Should Not Match 'Send-Kerass' }
            # Solo un módulo abre otros procesos, y solo el instalador toca las tareas y los permisos de carpetas.
            if ($file.Name -ne 'Kerass.Round.psm1') { $code | Should Not Match 'Process\]::Start|ProcessStartInfo' }
            if ($file.Name -ne 'Install-KerassAgent.ps1') { @($commands | Where-Object { $_ -match 'ScheduledTask|^Set-Acl$|^schtasks|^icacls' }) -join ',' | Should Be '' }
            # Nadie puede desactivar la comprobación de certificados.
            $tree.Extent.Text | Should Not Match 'ServerCertificateValidationCallback\s*=|CertificatePolicy'
        }
        It "$($file.Name) tiene BOM, para que PowerShell 5.1 lea bien las tildes" {
            [IO.File]::ReadAllBytes($file.FullName)[0] | Should Be 0xEF
        }
    }
}
