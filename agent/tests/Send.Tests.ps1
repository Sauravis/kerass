# Envío de informes sin servidor: respuestas inventadas y un puerto en el que no escucha nadie.
$agentRoot = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $agentRoot 'src\Kerass.Server.psm1') -Force

$installation = '22222222-2222-4222-8222-222222222222'
$plain = 'kerass_agent_' + ('A' * 43)
$secret = ConvertTo-SecureString $plain -AsPlainText -Force

Describe 'Qué hacer con cada respuesta' {
    function Get-Decision {
        param([int]$Status, [string]$Text, [string]$Failure = '')
        $reply = [pscustomobject]@{ Failure = $Failure; Status = $Status; Text = $Text; RetryAfter = [long]60 }
        $decision = & (Get-Module Kerass.Server) { param($reply) Resolve-KerassReportReply -Reply $reply } $reply
        "$($decision.Action):$($decision.Code)"
    }
    # El mismo formato que escribe HttpError.cs.
    function New-Problem { param([int]$Status, [string]$Code) '{"title":"Texto.","status":' + $Status + ',"code":"' + $Code + '","errors":[{"code":"otro","path":"/x"}]}' }

    $answers = @(
        @(400, 'body_incomplete', 'retry:incomplete'), @(400, 'json_invalid', 'reject:json_invalid')
        @(401, 'unauthorized', 'hold:not_authorized'), @(403, 'installation_mismatch', 'hold:other_installation')
        @(408, 'body_timeout', 'retry:timeout'), @(409, 'report_conflict', 'reject:report_conflict')
        @(413, 'report_too_large', 'reject:report_too_large'), @(415, 'unsupported_media_type', 'reject:unsupported_media_type')
        @(422, 'version_not_supported', 'reject:version_not_supported'), @(422, 'too_many_items', 'reject:too_many_items')
        @(422, 'report_invalid', 'reject:report_invalid'), @(429, 'too_many_requests', 'retry:too_many_requests')
        @(500, 'internal_error', 'skip:server_error'), @(503, 'validation_timeout', 'skip:validation_timeout')
        @(503, 'database_unavailable', 'retry:unavailable'), @(503, 'service_busy', 'retry:unavailable')
    )
    foreach ($case in $answers) {
        It "$($case[0]) $($case[1]): $($case[2])" { Get-Decision $case[0] (New-Problem $case[0] $case[1]) | Should Be $case[2] }
    }
    It 'cubre todos los errores que el servidor da a un informe' {
        $source = Join-Path (Split-Path -Parent $agentRoot) 'server\src\Kerass.Api\HttpError.cs'
        # En la máquina del laboratorio solo está el agente.
        if (-not (Test-Path $source)) { Set-TestInconclusive 'No está el código del servidor.' }
        $server = @([regex]::Matches([IO.File]::ReadAllText($source), 'new\((\d{3}), "([a-z_]+)"') | ForEach-Object { "$($_.Groups[1].Value) $($_.Groups[2].Value)" } |
                Where-Object { $_ -notmatch 'enrollment|installation_in_use' } | Sort-Object)
        $server.Count | Should BeGreaterThan 10
        $server -join ',' | Should Be ((@($answers | ForEach-Object { "$($_[0]) $($_[1])" }) | Sort-Object) -join ',')
    }
    It 'solo da por entregado un 202 que se entienda' {
        Get-Decision 202 '{"status":"accepted"}' | Should Be 'sent:accepted'
        Get-Decision 202 '{"status":"duplicate"}' | Should Be 'sent:duplicate'
        foreach ($text in '{"status":"otra"}', '{}', '[]', 'ok', '') { Get-Decision 202 $text | Should Be 'hold:unexpected' }
        Get-Decision 200 '{"status":"accepted"}' | Should Be 'hold:unexpected'
    }
    It 'un 202 cortado se repite' {
        $reply = [pscustomobject]@{ Failure = ''; Status = 202; Text = $null; RetryAfter = [long]0 }
        (& (Get-Module Kerass.Server) { param($reply) Resolve-KerassReportReply -Reply $reply } $reply).Action | Should Be 'retry'
    }
    It 'no aparta nada si el rechazo no lo firma KERASS' {
        foreach ($status in 400, 409, 413, 415, 422) {
            foreach ($text in '', '<html>', '{"code":"otra"}', (New-Problem $status 'unauthorized')) { Get-Decision $status $text | Should Be 'hold:unexpected' }
        }
        foreach ($status in 307, 404, 405) { Get-Decision $status '' | Should Be 'hold:unexpected' }
    }
    It 'cualquier 5xx conserva el informe, con o sin explicación' {
        foreach ($status in 500, 502, 503, 504, 599) { foreach ($text in '', '<html>', (New-Problem $status 'report_invalid')) { Get-Decision $status $text | Should Match '\A(retry|skip):' } }
    }
    It 'los fallos de conexión conservan el informe' {
        Get-Decision 0 '' 'untrusted' | Should Be 'retry:untrusted'
        Get-Decision 0 '' 'unreachable' | Should Be 'retry:unreachable'
        foreach ($failure in 'no_answer', 'cut') { Get-Decision 0 '' $failure | Should Be 'retry:no_answer' }
    }
    It 'todos los avisos tienen texto' {
        foreach ($code in 'untrusted', 'unreachable', 'no_answer', 'unexpected', 'not_authorized', 'other_installation', 'timeout', 'incomplete', 'too_many_requests', 'server_error', 'validation_timeout', 'unavailable') {
            Get-KerassReplyText -Code $code | Should Not BeNullOrEmpty
        }
    }
}

Describe 'Petición del informe' {
    It 'no envía nada si la consola ignora los certificados' {
        $before = [Net.ServicePointManager]::ServerCertificateValidationCallback
        [Net.ServicePointManager]::ServerCertificateValidationCallback = { $true }
        try { { Send-KerassReportContent -Server 'https://127.0.0.1:1' -Credential $secret -Content ([byte[]](1, 2)) } | Should Throw 'comprobación de certificados' }
        finally { [Net.ServicePointManager]::ServerCertificateValidationCallback = $before }
    }
    It 'solo admite https' {
        { Send-KerassReportContent -Server 'http://127.0.0.1:1' -Credential $secret -Content ([byte[]](1, 2)) } | Should Throw 'no es válida'
    }
    It 'usa la ruta de informes, con la credencial protegida y los bytes sin tocar' {
        InModuleScope Kerass.Server {
            Mock Invoke-KerassPost { [pscustomobject]@{ Failure = ''; Status = 202; Text = '{"status":"accepted"}'; RetryAfter = 0 } }
            $secret = ConvertTo-SecureString 'x' -AsPlainText -Force
            (Send-KerassReportContent -Server 'https://127.0.0.1:1' -Credential $secret -Content ([byte[]](1, 2))).Action | Should Be 'sent'
            Assert-MockCalled Invoke-KerassPost -Exactly 1 -ParameterFilter { $Url -ceq 'https://127.0.0.1:1/api/v1/agent/reports' -and $Secret -is [securestring] -and ($Body -join ',') -ceq '1,2' }
        }
    }
}

Describe 'Script de envío' {
    function New-TestFolder {
        param([switch]$Enrolled)
        $path = Join-Path $TestDrive ([guid]::NewGuid()); [void][IO.Directory]::CreateDirectory((Join-Path $path 'queue'))
        [IO.File]::WriteAllText((Join-Path $path 'installation.json'), '{"installation_id":"' + $installation + '"}')
        [IO.File]::WriteAllText((Join-Path $path "queue\report-$([datetime]::UtcNow.ToString("yyyyMMdd'T'HHmmss'Z'"))-0000000a.json"), '{"agent":{"installation_id":"' + $installation + '"}}')
        if ($Enrolled) { Save-KerassCredential -Directory $path -Server 'https://127.0.0.1:1' -InstallationId $installation -Credential $secret }
        $path
    }
    function Invoke-TestSend {
        param([string]$Data, [string[]]$Options = @())
        $output = & (Get-Process -Id $PID).Path -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $agentRoot 'Send-KerassReport.ps1') -DataDirectory $Data @Options
        @{ Code = $LASTEXITCODE; Output = $output -join "`n" }
    }
    function Get-Pending { param([string]$Data) @(Get-ChildItem (Join-Path $Data 'queue')).Count }

    It 'sin alta no intenta nada y no toca la carpeta' {
        $folder = New-TestFolder
        $run = Invoke-TestSend $folder
        $run.Code | Should Be 1
        $run.Output | Should Match 'no está dado de alta|dado de alta'
        @(Get-ChildItem $folder -Name | Sort-Object) -join ',' | Should Be 'installation.json,queue'
        Get-Pending $folder | Should Be 1
    }
    It 'con el servidor apagado conserva el informe, espera y solo repite antes con -Now' {
        $folder = New-TestFolder -Enrolled
        $run = Invoke-TestSend $folder
        $run.Code | Should Be 1
        $run.Output | Should Match 'No se puede conectar con el servidor'
        $run.Output | Should Not Match 'kerass_agent_'
        $run = Invoke-TestSend $folder
        $run.Code | Should Be 0
        $run.Output | Should Match 'Faltan \d+ minutos'
        (Invoke-TestSend $folder '-Now').Output | Should Match 'No se puede conectar con el servidor'
        Get-Pending $folder | Should Be 1
        $state = [IO.File]::ReadAllText((Join-Path $folder 'queue-state.json')) | ConvertFrom-Json
        "$($state.failures)|$($state.server)" | Should Be '2|https://127.0.0.1:1'
    }
    It 'sin nada pendiente termina bien y no mira la carpeta reports' {
        $folder = New-TestFolder -Enrolled
        [void][IO.Directory]::CreateDirectory((Join-Path $folder 'reports'))
        $file = Get-ChildItem (Join-Path $folder 'queue')
        [IO.File]::Move($file.FullName, (Join-Path $folder "reports\$($file.Name)"))
        $run = Invoke-TestSend $folder
        $run.Code | Should Be 0
        $run.Output | Should Match 'No hay informes pendientes'
    }
    It 'no envía a un servidor lo que esperaba para otro' {
        $folder = New-TestFolder -Enrolled
        [IO.File]::WriteAllText((Join-Path $folder 'queue-state.json'), '{"version":1,"server":"https://otro.test","failures":0,"next_attempt":0,"dropped":0}')
        $run = Invoke-TestSend $folder
        $run.Output | Should Match 'apartado 1 informes'
        $run.Output | Should Match 'No hay informes pendientes'
        @(Get-ChildItem (Join-Path $folder 'rejected') -Name) -join ',' | Should Match 'other_server'
    }
    It 'con la credencial dañada se detiene y no borra nada' {
        $folder = New-TestFolder -Enrolled
        [IO.File]::WriteAllText((Join-Path $folder 'credential.key'), '{}')
        $run = Invoke-TestSend $folder
        $run.Code | Should Be 1
        $run.Output | Should Match 'repetir el alta'
        Get-Pending $folder | Should Be 1
        Test-KerassCredential -Directory $folder | Should Be $true
    }
    It 'no trabaja a la vez que el diagnóstico' {
        $folder = New-TestFolder -Enrolled
        $lock = [IO.File]::Open((Join-Path $folder 'agent.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
        try { $run = Invoke-TestSend $folder } finally { $lock.Dispose() }
        $run.Code | Should Be 1
        $run.Output | Should Match 'otra ejecuci'
    }
}
