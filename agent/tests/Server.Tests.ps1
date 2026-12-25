# Alta y credencial, sin red: solo carpetas temporales y secretos inventados. Con el servicio real: deploy/agent-test.
$agentRoot = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $agentRoot 'src\Kerass.Server.psm1') -Force

$installation = '22222222-2222-4222-8222-222222222222'
$server = 'https://127.0.0.1:5443'
$plain = 'kerass_agent_' + ('A' * 43)
$plainCode = 'kerass_enroll_' + ('B' * 43)
function ConvertTo-TestSecret { param([string]$Text) ConvertTo-SecureString $Text -AsPlainText -Force }
function Get-TestPlain { param($Secret) (New-Object Net.NetworkCredential('', $Secret)).Password }
function New-TestFolder { $path = Join-Path $TestDrive ([guid]::NewGuid()); [void][IO.Directory]::CreateDirectory($path); $path }
function Save-TestCredential { param([string]$Directory, [string]$Text = $plain) Save-KerassCredential -Directory $Directory -Server $server -InstallationId $installation -Credential (ConvertTo-TestSecret $Text) }
function Get-TestError { param([scriptblock]$Action) try { & $Action; '' } catch { $_.Exception.Message } }

Describe 'Credencial guardada' {
    It 'se recupera igual y no aparece en claro en el disco' {
        $folder = New-TestFolder
        Save-TestCredential $folder
        $read = Import-KerassCredential -Directory $folder -InstallationId $installation
        $read.Server | Should Be $server
        Get-TestPlain $read.Credential | Should Be $plain
        @(Get-ChildItem $folder -Force).Count | Should Be 1
        $bytes = [IO.File]::ReadAllBytes((Join-Path $folder 'credential.key'))
        foreach ($encoding in [Text.Encoding]::UTF8, [Text.Encoding]::Unicode) { $encoding.GetString($bytes).Contains($plain) | Should Be $false }
    }
    It 'solo da permiso a la cuenta actual, también al sustituirla' {
        $folder = New-TestFolder
        foreach ($round in 1, 2) {
            Save-TestCredential $folder
            $acl = Get-Acl (Join-Path $folder 'credential.key')
            $acl.AreAccessRulesProtected | Should Be $true
            $rules = @($acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]))
            $rules.Count | Should Be 1
            $rules[0].IdentityReference.Value | Should Be ([Security.Principal.WindowsIdentity]::GetCurrent().User.Value)
            # Unos permisos relajados a mano se corrigen en la siguiente alta.
            $everyone = New-Object Security.Principal.SecurityIdentifier('S-1-1-0')
            $loose = New-Object Security.AccessControl.FileSecurity
            $loose.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule($everyone, 'Read', 'Allow')))
            $loose.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule([Security.Principal.WindowsIdentity]::GetCurrent().User, 'FullControl', 'Allow')))
            $target = New-Object IO.FileInfo(Join-Path $folder 'credential.key')
            if ($PSVersionTable.PSEdition -eq 'Core') { [IO.FileSystemAclExtensions]::SetAccessControl($target, $loose) } else { $target.SetAccessControl($loose) }
            @((Get-Acl (Join-Path $folder 'credential.key')).Access).Count | Should BeGreaterThan 1
        }
    }
    It 'se sustituye por la nueva' {
        $folder = New-TestFolder
        Save-TestCredential $folder
        Save-TestCredential $folder ('kerass_agent_' + ('C' * 43))
        Get-TestPlain (Import-KerassCredential -Directory $folder -InstallationId $installation).Credential | Should Be ('kerass_agent_' + ('C' * 43))
    }
    It 'un fallo al sustituirla conserva la anterior y no deja restos' {
        $folder = New-TestFolder
        Save-TestCredential $folder
        $open = [IO.File]::Open((Join-Path $folder 'credential.key'), 'Open', 'Read', 'Read')
        try { Get-TestError { Save-TestCredential $folder ('kerass_agent_' + ('C' * 43)) } | Should Not BeNullOrEmpty } finally { $open.Dispose() }
        Get-TestPlain (Import-KerassCredential -Directory $folder -InstallationId $installation).Credential | Should Be $plain
        @(Get-ChildItem $folder -Force).Count | Should Be 1
    }
    It 'un resto de una ejecución cortada no impide guardar' {
        $folder = New-TestFolder
        [IO.File]::WriteAllText((Join-Path $folder 'credential.key.tmp'), 'resto')
        Save-TestCredential $folder
        @(Get-ChildItem $folder -Force).Count | Should Be 1
    }
    It 'no sirve para otra instalación' {
        $folder = New-TestFolder
        Save-TestCredential $folder
        { Import-KerassCredential -Directory $folder -InstallationId '33333333-3333-4333-8333-333333333333' } | Should Throw 'otra instalación'
    }
    It 'sin alta lo dice' {
        { Import-KerassCredential -Directory (New-TestFolder) -InstallationId $installation } | Should Throw 'no está dado de alta'
    }

    $changes = @(
        @{ Name = 'archivo vacío'; Change = { param($t) '' } }
        @{ Name = 'archivo cortado'; Change = { param($t) $t.Substring(0, 120) } }
        @{ Name = 'cifrado alterado'; Change = { param($t) $i = $t.LastIndexOf('"') - 20; $t.Remove($i, 4).Insert($i, '0f0e') } }
        @{ Name = 'texto en claro en lugar del cifrado'; Change = { param($t) $t -replace '("credential":\s*")[^"]+', "`$1$plain" } }
        @{ Name = 'servidor sin https'; Change = { param($t) $t.Replace('https:', 'http:') } }
        @{ Name = 'campo añadido'; Change = { param($t) $t.Replace('"version"', '"extra": 1, "version"') } }
        @{ Name = 'otra versión'; Change = { param($t) $t -replace '("version":\s*)1', '${1}2' } }
    )
    foreach ($case in $changes) {
        It "dañada: $($case.Name)" {
            $folder = New-TestFolder
            Save-TestCredential $folder
            $path = Join-Path $folder 'credential.key'
            $before = [IO.File]::ReadAllText($path)
            $after = [string](& $case.Change $before)
            $after -ceq $before | Should Be $false
            [IO.File]::WriteAllText($path, $after)
            $message = Get-TestError { Import-KerassCredential -Directory $folder -InstallationId $installation }
            $message | Should Match 'dañada'
            $message.Contains($plain) | Should Be $false
        }
    }
    It 'un secreto cifrado con otra forma se rechaza' {
        $folder = New-TestFolder
        Save-TestCredential $folder 'otra-cosa'
        { Import-KerassCredential -Directory $folder -InstallationId $installation } | Should Throw 'dañada'
    }
    It 'el ensayo no deja nada y falla si no se puede escribir' {
        $folder = New-TestFolder
        Test-KerassCredentialStorage -Directory $folder
        @(Get-ChildItem $folder -Force).Count | Should Be 0
        { Test-KerassCredentialStorage -Directory (Join-Path $folder 'no-existe') } | Should Throw 'No se ha usado el código'
    }
}

Describe 'Fallo al proteger el archivo' {
    # Aparte: en Pester 3, una simulación dura hasta el final de su bloque.
    It 'si no se pueden poner los permisos, no guarda nada' {
        InModuleScope Kerass.Server {
            Mock Set-KerassPrivateAccess { Write-Error 'sin permiso' }
            $folder = Join-Path $TestDrive 'sin-permisos'
            [void][IO.Directory]::CreateDirectory($folder)
            $secret = ConvertTo-SecureString ('kerass_agent_' + ('A' * 43)) -AsPlainText -Force
            { Save-KerassCredential -Directory $folder -Server 'https://127.0.0.1:5443' -InstallationId 'x' -Credential $secret } | Should Throw 'sin permiso'
            @(Get-ChildItem $folder -Force).Count | Should Be 0
        }
    }
}

Describe 'Petición de alta' {
    # Puerto libre en el que no escucha nadie.
    $listener = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, 0)
    $listener.Start(); $port = $listener.LocalEndpoint.Port; $listener.Stop()
    function Send-TestCode { param([string]$Server = "https://127.0.0.1:$port", [string]$Text = $plainCode) Request-KerassEnrollment -Server $Server -InstallationId $installation -Code (ConvertTo-TestSecret $Text) -TimeoutSeconds 3 }

    foreach ($address in 'http://127.0.0.1:5443', 'https://usuario:clave-secreta@127.0.0.1:5443', 'https://127.0.0.1:5443/otra', 'https://127.0.0.1:5443/?a=clave-secreta', '127.0.0.1:5443', 'file:///c:/x', '\\servidor\x', 'https://') {
        It "rechaza la dirección $address" {
            $message = Get-TestError { Send-TestCode -Server $address }
            $message | Should Match 'dirección del servidor no es válida'
            $message | Should Not Match 'clave-secreta'
        }
    }
    foreach ($text in 'x', $plain, ($plainCode + 'B'), $plainCode.Substring(1), ($plainCode.Substring(0, 56) + "`r`n")) {
        It "rechaza un código con otra forma, de $($text.Length) caracteres, sin repetirlo" {
            $message = Get-TestError { Send-TestCode -Text $text }
            $message | Should Match 'No se ha enviado nada'
            if ($text.Length -gt 5) { $message.Contains($text.Trim()) | Should Be $false }
        }
    }
    It 'con el servidor apagado dice que el código no se ha enviado' {
        $message = Get-TestError { Send-TestCode }
        $message | Should Match 'No se puede conectar.*No se ha enviado el código'
        $message.Contains($plainCode) | Should Be $false
    }
    It 'admite espacios alrededor del código pegado' {
        Get-TestError { Send-TestCode -Text " $plainCode " } | Should Match 'No se puede conectar'
    }
    It 'no envía nada si la consola ignora los certificados' {
        $before = [Net.ServicePointManager]::ServerCertificateValidationCallback
        [Net.ServicePointManager]::ServerCertificateValidationCallback = { $true }
        try { $message = Get-TestError { Send-TestCode } } finally { [Net.ServicePointManager]::ServerCertificateValidationCallback = $before }
        $message | Should Match 'comprobación de certificados'
    }
    It 'deja como estaba la versión de TLS de la consola' {
        $before = [Net.ServicePointManager]::SecurityProtocol
        [void](Get-TestError { Send-TestCode })
        [Net.ServicePointManager]::SecurityProtocol | Should Be $before
    }
}

Describe 'Script de alta' {
    # En un proceso aparte. El código llega como SecureString; -NonInteractive hace fallar cualquier pregunta.
    function Invoke-TestRegister {
        param([string]$Data, [string]$Options = '', [switch]$Ask)
        $code = if ($Ask) { '' } else { "-Code (ConvertTo-SecureString '$plainCode' -AsPlainText -Force)" }
        $exe = (Get-Process -Id $PID).Path
        $output = & $exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "& '$(Join-Path $agentRoot 'Register-KerassAgent.ps1')' -Server 'https://127.0.0.1:1' -DataDirectory '$Data' $Options $code; exit `$LASTEXITCODE"
        @{ Code = $LASTEXITCODE; Output = $output -join "`n" }
    }
    It 'sin servidor termina con error, no guarda credencial y conserva la identidad' {
        $folder = New-TestFolder
        $run = Invoke-TestRegister $folder
        $run.Code | Should Be 1
        $run.Output | Should Match 'No se puede conectar'
        $run.Output.Contains($plainCode) | Should Be $false
        @(Get-ChildItem $folder -Name | Sort-Object) -join ',' | Should Be 'agent.lock,installation.json'
    }
    It 'con un alta guardada se detiene antes de pedir el código' {
        $folder = New-TestFolder
        Save-TestCredential $folder
        $run = Invoke-TestRegister $folder -Ask
        $run.Code | Should Be 1
        $run.Output | Should Match 'ya tiene un alta guardada.*-Replace'
    }
    It 'si falla al sustituir, conserva el alta anterior' {
        $folder = New-TestFolder
        Save-TestCredential $folder
        $before = [IO.File]::ReadAllText((Join-Path $folder 'credential.key'))
        $run = Invoke-TestRegister $folder '-Replace'
        $run.Code | Should Be 1
        $run.Output | Should Match 'No se puede conectar'
        [IO.File]::ReadAllText((Join-Path $folder 'credential.key')) -ceq $before | Should Be $true
    }
    It 'no trabaja a la vez que el diagnóstico' {
        $folder = New-TestFolder
        $lock = [IO.File]::Open((Join-Path $folder 'agent.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
        try { $run = Invoke-TestRegister $folder } finally { $lock.Dispose() }
        $run.Code | Should Be 1
        $run.Output | Should Match 'otra ejecuci'
    }
}
