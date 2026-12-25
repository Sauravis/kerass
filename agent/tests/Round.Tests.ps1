# Ronda automática: registro, limpieza, tiempos máximos y avisos. El diagnóstico y el envío son guiones inventados: no usa la red.
$agentRoot = Split-Path -Parent $PSScriptRoot
foreach ($name in 'Queue', 'Round') { Import-Module (Join-Path $agentRoot "src\Kerass.$name.psm1") -Force }

$installation = '22222222-2222-4222-8222-222222222222'
function New-TestFolder { $path = Join-Path $TestDrive ([guid]::NewGuid()); [void][IO.Directory]::CreateDirectory($path); $path }
function Get-ReportName { param([double]$Days, [int]$Id = 1) 'report-{0}-{1:x8}' -f [datetime]::UtcNow.AddDays(-$Days).ToString("yyyyMMdd'T'HHmmss'Z'"), $Id }
function Add-TestFile {
    # Un archivo con la fecha indicada en el nombre y en el disco. $FileDays permite que no coincidan.
    param([string]$Folder, [string]$Name, [double]$Days, [double]$FileDays = $Days)
    [void][IO.Directory]::CreateDirectory($Folder)
    $path = Join-Path $Folder $Name
    [IO.File]::WriteAllText($path, '{}')
    [IO.File]::SetLastWriteTimeUtc($path, [datetime]::UtcNow.AddDays(-$FileDays))
    $Name
}
function Get-Names { param([string]$Folder) @(Get-ChildItem $Folder -Name -ErrorAction SilentlyContinue | Sort-Object) -join ',' }

Describe 'Limpieza de informes antiguos' {
    It 'borra los de más de 7 días y conserva los demás' {
        $folder = New-TestFolder; $reports = Join-Path $folder 'reports'
        $old = Add-TestFile $reports "$(Get-ReportName 7.1 1).json" 7.1
        $edge = Add-TestFile $reports "$(Get-ReportName 6.9 2).json" 6.9
        $new = Add-TestFile $reports "$(Get-ReportName 0 3).json" 0
        Remove-KerassOldReport -Directory $folder | Should Be 1
        Get-Names $reports | Should Be "$edge,$new"
        Remove-KerassOldReport -Directory $folder | Should Be 0
    }
    It 'borra los apartados de más de 30 días, también con nombre repetido' {
        $folder = New-TestFolder; $rejected = Join-Path $folder 'rejected'
        $kept = Add-TestFile $rejected "$(Get-ReportName 29).report_invalid.json" 29
        [void](Add-TestFile $rejected "$(Get-ReportName 31).report_invalid.json" 31)
        [void](Add-TestFile $rejected "$(Get-ReportName 31).damaged.$('a' * 32).json" 31)
        Remove-KerassOldReport -Directory $folder | Should Be 2
        Get-Names $rejected | Should Be $kept
    }
    It 'nunca borra uno que siga en la cola ni toca la cola' {
        $folder = New-TestFolder
        $name = "$(Get-ReportName 9).json"
        [void](Add-TestFile (Join-Path $folder 'reports') $name 9); [void](Add-TestFile (Join-Path $folder 'queue') $name 9)
        [void](Add-TestFile (Join-Path $folder 'reports') "$(Get-ReportName 0 2).json" 0)
        Remove-KerassOldReport -Directory $folder | Should Be 0
        Get-Names (Join-Path $folder 'queue') | Should Be $name
        Get-Names (Join-Path $folder 'reports') | Should Match ([regex]::Escape($name))
    }
    It 'conserva siempre el más reciente, aunque sea antiguo' {
        $folder = New-TestFolder; $reports = Join-Path $folder 'reports'
        [void](Add-TestFile $reports "$(Get-ReportName 90).json" 90)
        $last = Add-TestFile $reports "$(Get-ReportName 80).json" 80
        Remove-KerassOldReport -Directory $folder | Should Be 1
        Get-Names $reports | Should Be $last
    }
    It 'no borra lo que no puede fechar' {
        $folder = New-TestFolder; $reports = Join-Path $folder 'reports'
        [void](Add-TestFile $reports "$(Get-ReportName 0 9).json" 0)
        # Nombre ajeno, fecha imposible, nombre y archivo con fechas distintas, y nombre futuro.
        $names = 'report-notas.json', 'otro.json', 'report-20201399T000000Z-00000001.json', "$(Get-ReportName 90 1).json.tmp", "$(Get-ReportName 90 1).copia.json"
        foreach ($name in $names) { [void](Add-TestFile $reports $name 90) }
        [void](Add-TestFile $reports "$(Get-ReportName 90 2).json" 90 0)
        [void](Add-TestFile $reports "$(Get-ReportName 2 4).json" 2 90)
        [void](Add-TestFile $reports "$(Get-ReportName -30 3).json" -30 90)
        Remove-KerassOldReport -Directory $folder | Should Be 0
        @(Get-ChildItem $reports).Count | Should Be 9
    }
    It 'no sigue un enlace a otra carpeta' {
        $folder = New-TestFolder; $outside = New-TestFolder
        foreach ($id in 1, 2) { [void](Add-TestFile $outside "$(Get-ReportName 90 $id).json" 90) }
        & cmd.exe /c mklink /J (Join-Path $folder 'reports') $outside | Out-Null
        try { Remove-KerassOldReport -Directory $folder | Should Be 0 } finally { [IO.Directory]::Delete((Join-Path $folder 'reports')) }
        @(Get-ChildItem $outside).Count | Should Be 2
    }
    It 'respeta el máximo por ronda y un archivo abierto' {
        $folder = New-TestFolder; $reports = Join-Path $folder 'reports'
        foreach ($id in 1..5) { [void](Add-TestFile $reports "$(Get-ReportName (20 - $id) $id).json" (20 - $id)) }
        Remove-KerassOldReport -Directory $folder -MaxFiles 2 | Should Be 2
        $open = [IO.File]::Open((Get-ChildItem $reports | Sort-Object Name | Select-Object -First 1).FullName, 'Open', 'Read', 'None')
        try { Remove-KerassOldReport -Directory $folder | Should Be 1 } finally { $open.Dispose() }
        @(Get-ChildItem $reports).Count | Should Be 2
    }
}

Describe 'Registro local' {
    It 'anota una línea con fecha, resultado y cifras' {
        $folder = New-TestFolder
        Write-KerassLog -Directory $folder -Result 'correcta' -Detail ([ordered]@{ envio = 'none'; pendientes = 0 })
        [IO.File]::ReadAllText((Join-Path $folder 'agent.log')) | Should Match '\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ ronda correcta envio=none pendientes=0\r\n\z'
    }
    It 'no admite rutas, credenciales ni texto libre' {
        $folder = New-TestFolder
        $secret = 'kerass_agent_' + ('A' * 43)
        Write-KerassLog -Directory $folder -Result 'fallida' -Detail ([ordered]@{ motivo = "C:\Users\ana"; envio = $secret; otro = "a`nb"; largo = '1' * 11 })
        $text = [IO.File]::ReadAllText((Join-Path $folder 'agent.log'))
        $text | Should Match 'motivo=no_valido envio=no_valido otro=no_valido largo=no_valido\r\n\z'
        $failed = $false; try { Write-KerassLog -Directory $folder -Result $secret } catch { $failed = $true }
        $failed | Should Be $true
    }
    It 'al pasar de 1 MB empieza otro y conserva el anterior' {
        $folder = New-TestFolder; $path = Join-Path $folder 'agent.log'
        [IO.File]::WriteAllText($path, 'x' * (1MB + 1))
        Write-KerassLog -Directory $folder -Result 'correcta'
        (Get-Item $path).Length | Should BeLessThan 100
        (Get-Item "$path.1").Length | Should Be (1MB + 1)
    }
}

Describe 'Ronda completa' {
    # Una copia del agente con el diagnóstico sustituido: pone en la cola un informe inventado. El envío se sustituye según el caso.
    $copy = Join-Path $TestDrive 'agente'
    [void][IO.Directory]::CreateDirectory("$copy\src")
    Copy-Item (Join-Path $agentRoot '*.ps1') $copy; Copy-Item (Join-Path $agentRoot 'src\*') "$copy\src"
    $utf8 = New-Object Text.UTF8Encoding($true)
    $diagnosis = @'
param([string]$DataDirectory, [string]$ConfigPath, [switch]$Queue)
[void][IO.Directory]::CreateDirectory("$DataDirectory\reports")
$name = "report-$([datetime]::UtcNow.ToString("yyyyMMdd'T'HHmmss'Z'"))-$([guid]::NewGuid().ToString('N').Substring(0, 8)).json"
[IO.File]::WriteAllText("$DataDirectory\reports\$name", '{"agent":{"installation_id":"22222222-2222-4222-8222-222222222222"}}')
if ($Queue) { [void][IO.Directory]::CreateDirectory("$DataDirectory\queue"); [IO.File]::Copy("$DataDirectory\reports\$name", "$DataDirectory\queue\$name") }
Write-Host "C:\Users\ana secreto"
'@
    $realSend = [IO.File]::ReadAllText((Join-Path $copy 'Send-KerassReport.ps1'))
    function Invoke-TestRound {
        param([string]$Data, [string]$Diagnosis = $diagnosis, [string]$Send = $realSend, [string[]]$Options = @())
        [IO.File]::WriteAllText("$copy\Invoke-KerassAgent.ps1", $Diagnosis, $utf8)
        [IO.File]::WriteAllText("$copy\Send-KerassReport.ps1", $Send, $utf8)
        $output = & (Get-Process -Id $PID).Path -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$copy\Invoke-KerassRound.ps1" -DataDirectory $Data @Options
        @{ Code = $LASTEXITCODE; Output = $output -join "`n"; Log = $(if ([IO.File]::Exists("$Data\agent.log")) { @([IO.File]::ReadAllLines("$Data\agent.log"))[-1] } else { '' }) }
    }
    function New-Enrolled {
        # Un alta inventada, con un puerto en el que no escucha nadie.
        $folder = New-TestFolder
        [IO.File]::WriteAllText("$folder\installation.json", "{`"installation_id`":`"$installation`"}")
        Import-Module (Join-Path $agentRoot 'src\Kerass.Server.psm1') -Force
        Save-KerassCredential -Directory $folder -Server 'https://127.0.0.1:1' -InstallationId $installation -Credential (ConvertTo-SecureString ('kerass_agent_' + ('A' * 43)) -AsPlainText -Force)
        $folder
    }

    It 'sin alta diagnostica, pero no llena la cola ni envía' {
        $folder = New-TestFolder
        $run = Invoke-TestRound $folder
        $run.Code | Should Be 1
        $run.Log | Should Match 'ronda fallida diagnostico=correcto envio=sin_alta pendientes=0 '
        @(Get-ChildItem "$folder\reports").Count | Should Be 1
        Test-Path "$folder\queue" | Should Be $false
    }
    It 'sin conexión conserva el informe y en la ronda siguiente espera' {
        $folder = New-Enrolled
        $run = Invoke-TestRound $folder
        $run.Code | Should Be 1
        $run.Log | Should Match 'envio=unreachable enviados=0 apartados=0 pendientes=1 borrados=0'
        $run = Invoke-TestRound $folder
        $run.Log | Should Match 'envio=waiting enviados=0 apartados=0 pendientes=2 '
        # Ni la salida ni el registro repiten lo que escriben los otros scripts.
        "$($run.Output)$([IO.File]::ReadAllText("$folder\agent.log"))" | Should Not Match 'Users|secreto|kerass_agent_|22222222'
    }
    It 'con una credencial dañada lo dice y conserva la cola' {
        $folder = New-Enrolled
        [IO.File]::WriteAllText("$folder\credential.key", '{}')
        (Invoke-TestRound $folder).Log | Should Match 'envio=credential .*pendientes=1 '
    }
    It 'si el diagnóstico falla, envía igualmente lo pendiente' {
        $folder = New-Enrolled
        $run = Invoke-TestRound $folder -Diagnosis 'exit 1' -Send 'param([string]$DataDirectory, [switch]$Summary) Write-Host "KERASS: sent=4 rejected=0 problem=none"; exit 0'
        $run.Code | Should Be 1
        $run.Log | Should Match 'diagnostico=fallido envio=none enviados=4 '
    }
    It 'todo correcto termina con 0' {
        $run = Invoke-TestRound (New-Enrolled) -Send 'param([string]$DataDirectory, [switch]$Summary) Write-Host "KERASS: sent=1 rejected=0 problem=none"; exit 0'
        $run.Code | Should Be 0
        $run.Log | Should Match 'ronda correcta '
    }
    It 'un informe apartado no cuenta como ronda correcta' {
        (Invoke-TestRound (New-Enrolled) -Send 'param([string]$DataDirectory, [switch]$Summary) Write-Host "KERASS: sent=1 rejected=1 problem=none"; exit 1').Code | Should Be 1
    }
    It 'corta un diagnóstico y un envío que no terminan' {
        $folder = New-Enrolled
        $watch = [Diagnostics.Stopwatch]::StartNew()
        $run = Invoke-TestRound $folder -Diagnosis 'Start-Sleep 60' -Send 'param([string]$DataDirectory, [switch]$Summary) Start-Sleep 60' -Options '-DiagnosisSeconds', '2', '-SendSeconds', '2'
        $watch.Elapsed.TotalSeconds | Should BeLessThan 30
        $run.Code | Should Be 1
        $run.Log | Should Match 'diagnostico=sin_tiempo envio=sin_tiempo '
    }
    It 'no empieza si hay otra ronda, y no escribe nada' {
        $folder = New-Enrolled
        # Abierto de forma que solo choque con quien lo pida en exclusiva: así se comprueba el bloqueo de la ronda y no el de esta prueba.
        $lock = [IO.File]::Open("$folder\round.lock", 'OpenOrCreate', 'ReadWrite', 'ReadWrite')
        try { $run = Invoke-TestRound $folder } finally { $lock.Dispose() }
        $run.Code | Should Be 3
        $run.Log | Should Be ''
        Test-Path "$folder\reports" | Should Be $false
    }
    It 'si el agente está ocupado a mano, no limpia' {
        $folder = New-Enrolled
        [void](Add-TestFile "$folder\reports" "$(Get-ReportName 90).json" 90)
        $lock = [IO.File]::Open("$folder\agent.lock", 'OpenOrCreate', 'ReadWrite', 'None')
        try { $run = Invoke-TestRound $folder } finally { $lock.Dispose() }
        $run.Log | Should Match 'envio=busy .*borrados=fallido'
        @(Get-ChildItem "$folder\reports").Count | Should Be 2
    }
}

Describe 'Código de alta en un archivo' {
    Import-Module (Join-Path $agentRoot 'src\Kerass.Server.psm1') -Force
    $plainCode = 'kerass_enroll_' + ('B' * 43)
    function New-CodeFile {
        param([string]$Text = $plainCode, [switch]$Open)
        $path = Join-Path (New-TestFolder) 'codigo.key'
        [IO.File]::WriteAllText($path, $Text)
        # Solo la cuenta actual, o además todos los usuarios.
        $access = New-Object Security.AccessControl.FileSecurity; $access.SetAccessRuleProtection($true, $false)
        $accounts = @([Security.Principal.WindowsIdentity]::GetCurrent().User) + $(if ($Open) { New-Object Security.Principal.SecurityIdentifier 'S-1-5-32-545' })
        foreach ($account in $accounts) { $access.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule($account, 'FullControl', 'Allow'))) }
        Set-Acl -LiteralPath $path -AclObject $access
        $path
    }
    function Get-ReadError { param([string]$Path) try { [void](Read-KerassCodeFile -Path $Path); '' } catch { $_.Exception.Message } }
    It 'lo lee, admite un salto de línea final y borra el archivo' {
        $path = New-CodeFile "$plainCode`r`n"
        (New-Object Net.NetworkCredential('', (Read-KerassCodeFile -Path $path))).Password -ceq $plainCode | Should Be $true
        Test-Path $path | Should Be $false
    }
    It 'si lo podían leer todos, lo borra y no lo usa' {
        $path = New-CodeFile -Open
        Get-ReadError $path | Should Match 'Otros usuarios podían leer'
        Test-Path $path | Should Be $false
    }
    It 'no borra un archivo que no puede ser un código' {
        $path = New-CodeFile ('x' * 300)
        Get-ReadError $path | Should Match 'No se ha borrado'
        Test-Path $path | Should Be $true
        Get-ReadError (Join-Path $TestDrive 'nada.key') | Should Match 'No se encuentra'
    }
    It 'el alta sin pantalla borra el código aunque falle, y no lo muestra ni lo guarda' {
        $folder = New-TestFolder; $path = New-CodeFile
        $output = (& (Get-Process -Id $PID).Path -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $agentRoot 'Register-KerassAgent.ps1') -Server 'https://127.0.0.1:1' -DataDirectory $folder -CodePath $path) -join "`n"
        $LASTEXITCODE | Should Be 1
        $output | Should Match 'No se puede conectar'
        $output.Contains($plainCode) | Should Be $false
        Test-Path $path | Should Be $false
        @(Get-ChildItem $folder -Name | Sort-Object) -join ',' | Should Be 'agent.lock,installation.json'
    }
}

Describe 'Instalador del agente' {
    # Solo se cargan sus funciones o se valida: nada registra tareas ni cambia permisos del equipo.
    $installer = Join-Path $agentRoot 'Install-KerassAgent.ps1'
    . $installer
    $plan = Get-InstallPlan

    It 'usa Program Files, ProgramData y LocalService, sin contraseña ni permisos elevados' {
        $plan.Program | Should Be (Join-Path $env:ProgramFiles 'KERASS\Agent')
        $plan.Data | Should Be (Join-Path $env:ProgramData 'KERASS\Agent')
        $task = New-AgentTask -Plan $plan
        $task.Principal.UserId -match '^(S-1-5-19|LOCAL SERVICE|LocalService|SERVICIO LOCAL)$' | Should Be $true
        "$($task.Principal.LogonType) $($task.Principal.RunLevel)" | Should Be 'ServiceAccount Limited'
        "$($task.Settings.MultipleInstances) $($task.Settings.ExecutionTimeLimit) $($task.Settings.Enabled)" | Should Be 'IgnoreNew PT6M False'
        "$($task.Triggers[0].Repetition.Interval)" | Should Be 'PT5M'
        $task.Actions[0].Arguments | Should Match ([regex]::Escape("-File `"$($plan.Program)\Invoke-KerassRound.ps1`" -DataDirectory `"$($plan.Data)`""))
    }
    It 'el tiempo máximo de la tarea supera el de la ronda, y la ronda cabe en 5 minutos' {
        $text = [IO.File]::ReadAllText((Join-Path $agentRoot 'Invoke-KerassRound.ps1'))
        $total = [int][regex]::Match($text, '\$DiagnosisSeconds = (\d+)').Groups[1].Value + [int][regex]::Match($text, '\$SendSeconds = (\d+)').Groups[1].Value
        $total | Should BeLessThan 300
    }
    It 'los datos quedan solo para el sistema, los administradores y LocalService' {
        $plan.Root | Should Be (Split-Path -Parent $plan.Data)
        $sddl = (New-DataSecurity).GetSecurityDescriptorSddlForm('Owner, Access')
        $sddl.Substring(0, 8) | Should Be 'O:BAD:P('
        @([regex]::Matches($sddl, '\([^)]+\)') | ForEach-Object { $_.Value } | Sort-Object) -join '' | Should Be '(A;OICI;0x1301bf;;;LS)(A;OICI;FA;;;BA)(A;OICI;FA;;;SY)'
        # Una carpeta anterior solo sirve si tiene justo esos permisos, en cualquier orden.
        foreach ($case in @('O:BAD:PAI(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;0x1301bf;;;LS)', $true), @('O:LSD:PAI(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;0x1301bf;;;LS)', $false),
            @('O:BAD:(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;0x1301bf;;;LS)', $false), @('O:BAD:PAI(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;0x1301bf;;;LS)(A;OICI;FR;;;BU)', $false)) {
            $other = New-Object Security.AccessControl.DirectorySecurity; $other.SetSecurityDescriptorSddlForm($case[0])
            Test-DataSecurity -Security $other | Should Be $case[1]
        }
        Test-WritableByOthers -Security (Get-Acl -LiteralPath $env:ProgramFiles) | Should Be $false
        Test-WritableByOthers -Security (Get-Acl -LiteralPath $TestDrive) | Should Be $true
    }
    It 'copia una lista cerrada, sin pruebas, y conserva la configuración' {
        $target = New-TestFolder
        $fake = [pscustomobject]@{ Program = $target; Config = (Join-Path $target 'config\agent.config.json') }
        Copy-AgentFile -Source $agentRoot -Plan $fake
        $expected = @(Get-ChildItem $agentRoot -Recurse -File -Include *.ps1, *.psm1, *.json | Where-Object { $_.FullName -notmatch '\\tests\\' -and $_.Name -ne 'Install-KerassAgent.ps1' } | ForEach-Object { $_.FullName.Substring($agentRoot.Length + 1) } | Sort-Object)
        @(Get-ChildItem $target -Recurse -File | ForEach-Object { $_.FullName.Substring((Get-Item $target).FullName.Length + 1) } | Sort-Object) -join ',' | Should Be ($expected -join ',')
        [IO.File]::WriteAllText($fake.Config, 'propia')
        Copy-AgentFile -Source $agentRoot -Plan $fake
        [IO.File]::ReadAllText($fake.Config) | Should Be 'propia'
    }
    It 'validar no cambia nada' {
        $before = "$(Test-Path $plan.Program)$(Test-Path $plan.Data)$(@(Get-ScheduledTask | Where-Object { $_.TaskPath -eq '\KERASS\' }).Count)"
        $output = (& (Get-Process -Id $PID).Path -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $installer) -join "`n"
        $output | Should Match 'No se ha cambiado nada'
        "$(Test-Path $plan.Program)$(Test-Path $plan.Data)$(@(Get-ScheduledTask | Where-Object { $_.TaskPath -eq '\KERASS\' }).Count)" | Should Be $before
    }
    It 'sin ser administrador se niega a instalar, dar de alta o retirar' {
        $admin = (New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
        # Con una consola de administrador lo haría de verdad.
        if ($admin) { Set-TestInconclusive 'Consola de administrador: no se prueba para no cambiar el equipo.' }
        foreach ($action in 'Install', 'Enroll', 'Uninstall') {
            $output = (& (Get-Process -Id $PID).Path -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "& '$installer' -Action $action -Server https://127.0.0.1:5443 -Confirm:`$false; exit `$LASTEXITCODE") -join "`n"
            $LASTEXITCODE | Should Be 1
            $output | Should Match 'consola de administrador'
        }
    }
}
