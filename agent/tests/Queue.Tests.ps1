# Cola de envío, sin red: carpetas temporales, informes inventados y un envío simulado.
$agentRoot = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $agentRoot 'src\Kerass.Queue.psm1') -Force

$installation = '22222222-2222-4222-8222-222222222222'
function New-TestFolder { $path = Join-Path $TestDrive ([guid]::NewGuid()); [void][IO.Directory]::CreateDirectory($path); $path }
function Add-TestReport {
    # Devuelve el nombre. $Id distingue los informes; $Hours, su antigüedad.
    param([string]$Folder, [int]$Id, [double]$Hours = 0, [string]$Owner = $installation, [string]$Text)
    $name = 'report-{0}-{1:x8}.json' -f [datetime]::UtcNow.AddHours(-$Hours).ToString("yyyyMMdd'T'HHmmss'Z'"), $Id
    if (-not $Text) { $Text = '{"id":' + $Id + ',"agent":{"installation_id":"' + $Owner + '"}}' }
    [void][IO.Directory]::CreateDirectory((Join-Path $Folder 'reports'))
    $path = Join-Path $Folder "reports\$name"
    [IO.File]::WriteAllText($path, $Text)
    Add-KerassQueuedReport -Directory $Folder -Path $path
    $name
}
function New-Reply { param([string]$Action, [string]$Code = 'x', [long]$RetryAfter = 0) [pscustomobject]@{ Action = $Action; Code = $Code; RetryAfter = $RetryAfter } }
function Invoke-TestRound {
    # $Answer recibe el número del informe y contesta por el servidor. Lo enviado queda en $script:Seen.
    param([string]$Folder, [scriptblock]$Answer, [hashtable]$Options = @{})
    $script:Seen = @()
    Invoke-KerassQueueRound -Directory $Folder -InstallationId $installation @Options -Send {
        param($Bytes)
        $id = ([Text.Encoding]::UTF8.GetString($Bytes) | ConvertFrom-Json).id
        $script:Seen += $id
        & $Answer $id
    }
}
function Get-Names { param([string]$Folder, [string]$Name) @(Get-ChildItem (Join-Path $Folder $Name) -Name -ErrorAction SilentlyContinue) }

Describe 'Poner informes en la cola' {
    It 'copia los mismos bytes y conserva el original' {
        $folder = New-TestFolder
        $name = Add-TestReport $folder 1 -Text "{`"a`":`"ñ`"}`r`n"
        $copy = [IO.File]::ReadAllBytes((Join-Path $folder "queue\$name"))
        [Convert]::ToBase64String($copy) | Should Be ([Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $folder "reports\$name"))))
        Get-KerassQueueCount -Directory $folder | Should Be 1
    }
    It 'no admite otro nombre' {
        $folder = New-TestFolder
        [IO.File]::WriteAllText((Join-Path $folder 'credential.key'), 'x')
        { Add-KerassQueuedReport -Directory $folder -Path (Join-Path $folder 'credential.key') } | Should Throw 'nombre de informe'
        [IO.Directory]::Exists((Join-Path $folder 'queue')) | Should Be $false
    }
    It 'ignora los archivos ajenos y retira una copia cortada' {
        $folder = New-TestFolder
        [void](Add-TestReport $folder 1)
        foreach ($name in 'report-x.json', 'notas.txt', 'report-20260101T000000Z-0000000a.json.tmp') { [IO.File]::WriteAllText((Join-Path $folder "queue\$name"), '{}') }
        [void](Limit-KerassQueue -Directory $folder)
        Get-KerassQueueCount -Directory $folder | Should Be 1
        (Get-Names $folder 'queue') -join ',' | Should Match 'notas.txt,report-2\d+T\d+Z-00000001.json,report-x.json'
    }
}

Describe 'Límites de la cola' {
    It 'retira lo de más de 24 horas y lo que tiene fecha futura, lo cuenta y conserva los originales' {
        $folder = New-TestFolder
        $recent = Add-TestReport $folder 1 -Hours 23.9
        [void](Add-TestReport $folder 2 -Hours 24.1); [void](Add-TestReport $folder 3 -Hours -1)
        (Limit-KerassQueue -Directory $folder).Dropped | Should Be 2
        (Get-Names $folder 'queue') -join ',' | Should Be $recent
        (Get-Names $folder 'reports').Count | Should Be 3
        # El contador es el total: no vuelve a cero ni cuenta dos veces.
        (Limit-KerassQueue -Directory $folder).Dropped | Should Be 2
        [void](Add-TestReport $folder 4 -Hours 30)
        (Limit-KerassQueue -Directory $folder).Dropped | Should Be 3
    }
    It 'si no caben todos, retira los más antiguos' {
        $folder = New-TestFolder
        $names = 1..4 | ForEach-Object { Add-TestReport $folder $_ -Hours $_ }
        $size = (Get-Item (Join-Path $folder "queue\$($names[0])")).Length
        (Limit-KerassQueue -Directory $folder -MaxBytes ($size * 2)).Dropped | Should Be 2
        (Get-Names $folder 'queue') -join ',' | Should Be "$($names[1]),$($names[0])"
    }
}

Describe 'Estado de la cola' {
    foreach ($text in '', '{', '[]', '{"version":2,"server":"x","failures":3,"next_attempt":5,"dropped":7}', '{"version":1,"server":"x","failures":-1,"next_attempt":5,"dropped":7}', '{"version":1,"server":"x","failures":"a","next_attempt":5,"dropped":7}') {
        It "dañado equivale a vacío: $text" {
            $folder = New-TestFolder
            [IO.File]::WriteAllText((Join-Path $folder 'queue-state.json'), $text)
            $state = Get-KerassQueueState -Directory $folder
            "$($state.Server)|$($state.Failures)|$($state.NextAttempt)|$($state.Dropped)" | Should Be '|0|0|0'
        }
    }
    It 'espera 5, 10, 20 y 30 minutos, respeta al servidor y nunca pasa de una hora' {
        (1..6 | ForEach-Object { Get-KerassQueueDelay -Failures $_ -Jitter 0 }) -join ',' | Should Be '300,600,1200,1800,1800,1800'
        Get-KerassQueueDelay -Failures 1 -Jitter 0 -Longest | Should Be 1800
        Get-KerassQueueDelay -Failures 1 -Jitter 0 -RetryAfter 60 | Should Be 300
        Get-KerassQueueDelay -Failures 1 -Jitter 0 -RetryAfter 900 | Should Be 900
        Get-KerassQueueDelay -Failures 1 -RetryAfter 999999999 | Should Be 3600
        $many = 1..200 | ForEach-Object { Get-KerassQueueDelay -Failures 1 }
        ($many | Measure-Object -Minimum).Minimum -ge 300 -and ($many | Measure-Object -Maximum).Maximum -le 360 | Should Be $true
        @($many | Sort-Object -Unique).Count | Should BeGreaterThan 10
    }
    It 'no espera eternamente si cambia el reloj' {
        $now = [datetimeoffset]::UtcNow
        $state = [pscustomobject]@{ NextAttempt = $now.ToUnixTimeSeconds() + 90 }
        Get-KerassQueueWait -State $state -Now $now | Should Be 90
        Get-KerassQueueWait -State $state -Now $now.AddMinutes(2) | Should Be 0
        Get-KerassQueueWait -State $state -Now $now.AddDays(-1) | Should Be 0
    }
    It 'al cambiar de servidor aparta lo pendiente; con el mismo, solo quita la espera' {
        $folder = New-TestFolder
        [void](Add-TestReport $folder 1)
        # Sin servidor anterior no hay nada que apartar.
        Set-KerassQueueServer -Directory $folder -Server 'https://uno.test' | Should Be 0
        [void](Invoke-TestRound $folder { New-Reply 'retry' })
        (Get-KerassQueueState -Directory $folder).NextAttempt | Should BeGreaterThan 0
        Set-KerassQueueServer -Directory $folder -Server 'https://uno.test' | Should Be 0
        (Get-KerassQueueState -Directory $folder).NextAttempt | Should Be 0
        Get-KerassQueueCount -Directory $folder | Should Be 1
        Set-KerassQueueServer -Directory $folder -Server 'https://dos.test' | Should Be 1
        Get-KerassQueueCount -Directory $folder | Should Be 0
        (Get-Names $folder 'rejected') -join ',' | Should Match '00000001\.other_server\.json'
    }
}

Describe 'Ronda de envío' {
    It 'envía primero el más reciente y vacía la cola' {
        $folder = New-TestFolder
        foreach ($id in 2, 1, 3) { [void](Add-TestReport $folder $id -Hours $id) }
        $round = Invoke-TestRound $folder { param($id) New-Reply 'sent' $(if ($id -eq 2) { 'duplicate' } else { 'accepted' }) }
        $script:Seen -join ',' | Should Be '1,2,3'
        "$($round.Sent),$($round.Duplicates),$($round.Pending),$($round.Problem)" | Should Be '3,1,0,'
        (Get-Names $folder 'reports').Count | Should Be 3
    }
    It 'un fallo general detiene la ronda, conserva todo y espera cada vez más; un éxito lo borra' {
        $folder = New-TestFolder
        1..3 | ForEach-Object { [void](Add-TestReport $folder $_ -Hours $_) }
        foreach ($expected in 300, 600, 1200, 1800, 1800) {
            $round = Invoke-TestRound $folder { New-Reply 'retry' 'unavailable' }
            $script:Seen -join ',' | Should Be '1'
            $round.Pending | Should Be 3
            $round.WaitSeconds -ge $expected -and $round.WaitSeconds -le ($expected + 60) | Should Be $true
        }
        (Invoke-TestRound $folder { New-Reply 'sent' }).Sent | Should Be 3
        (Get-KerassQueueState -Directory $folder).Failures | Should Be 0
    }
    It 'un 503 que se repite nunca aparta el informe ni impide enviar los demás' {
        $folder = New-TestFolder
        1..3 | ForEach-Object { [void](Add-TestReport $folder $_ -Hours $_) }
        $first = Invoke-TestRound $folder { param($id) if ($id -eq 1) { New-Reply 'skip' 'validation_timeout' 60 } else { New-Reply 'sent' } }
        "$($first.Sent),$($first.Pending),$($first.Problem)" | Should Be '2,1,validation_timeout'
        foreach ($try in 1..40) { [void](Invoke-TestRound $folder { New-Reply 'skip' 'validation_timeout' }) }
        Get-KerassQueueCount -Directory $folder | Should Be 1
        (Get-Names $folder 'rejected').Count | Should Be 0
        (Get-KerassQueueState -Directory $folder).Dropped | Should Be 0
        (Invoke-TestRound $folder { New-Reply 'sent' }).Sent | Should Be 1
    }
    It 'tres fallos seguidos de ese tipo detienen la ronda' {
        $folder = New-TestFolder
        1..5 | ForEach-Object { [void](Add-TestReport $folder $_ -Hours $_) }
        (Invoke-TestRound $folder { New-Reply 'skip' }).Pending | Should Be 5
        $script:Seen -join ',' | Should Be '1,2,3'
    }
    It 'una credencial rechazada conserva todo, con la espera más larga' {
        $folder = New-TestFolder
        1..2 | ForEach-Object { [void](Add-TestReport $folder $_ -Hours $_) }
        $round = Invoke-TestRound $folder { New-Reply 'hold' 'not_authorized' }
        $script:Seen -join ',' | Should Be '1'
        "$($round.Pending),$($round.Problem)" | Should Be '2,not_authorized'
        $round.WaitSeconds -ge 1800 | Should Be $true
    }
    It 'un rechazo definitivo se aparta con su motivo y sigue con el resto' {
        $folder = New-TestFolder
        1..2 | ForEach-Object { [void](Add-TestReport $folder $_ -Hours $_) }
        $round = Invoke-TestRound $folder { param($id) if ($id -eq 1) { New-Reply 'reject' 'report_invalid' } else { New-Reply 'sent' } }
        "$($round.Sent),$($round.Rejected),$($round.Pending),$($round.WaitSeconds)" | Should Be '1,1,0,0'
        (Get-Names $folder 'rejected') -join ',' | Should Match '\Areport-\w+-00000001\.report_invalid\.json\z'
    }
    It 'no envía lo que no es un informe de esta instalación' {
        $folder = New-TestFolder
        [void](Add-TestReport $folder 1 -Hours 1 -Owner '33333333-3333-4333-8333-333333333333')
        [void](Add-TestReport $folder 2 -Hours 2 -Text 'no es json'); [void](Add-TestReport $folder 3 -Hours 3 -Text '[]')
        [void](Add-TestReport $folder 4 -Hours 4 -Text (' ' * (256KB + 1))); [void](Add-TestReport $folder 5 -Hours 5)
        $round = Invoke-TestRound $folder { New-Reply 'sent' }
        $script:Seen -join ',' | Should Be '5'
        "$($round.Sent),$($round.Rejected)" | Should Be '1,4'
        ((Get-Names $folder 'rejected') | ForEach-Object { $_.Split('.')[1] } | Sort-Object) -join ',' | Should Be 'damaged,damaged,other_installation,report_too_large'
    }
    It 'respeta el máximo por ronda, sin contarlo como un fallo' {
        $folder = New-TestFolder
        1..5 | ForEach-Object { [void](Add-TestReport $folder $_ -Hours $_) }
        $round = Invoke-TestRound $folder { New-Reply 'sent' } @{ MaxReports = 2 }
        "$($round.Sent),$($round.Pending),$($round.WaitSeconds)" | Should Be '2,3,0'
        (Invoke-TestRound $folder { New-Reply 'sent' } @{ MaxSeconds = 0 }).Pending | Should Be 3
    }
    It 'envía siempre los mismos bytes' {
        $folder = New-TestFolder
        $name = Add-TestReport $folder 1
        $script:Sent = @()
        foreach ($action in 'retry', 'sent') {
            [void](Invoke-KerassQueueRound -Directory $folder -InstallationId $installation -Send { param($Bytes) $script:Sent += [Convert]::ToBase64String($Bytes); New-Reply $action })
        }
        $script:Sent.Count | Should Be 2
        $script:Sent[0] | Should Be ([Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $folder "reports\$name"))))
        $script:Sent[1] | Should Be $script:Sent[0]
    }
}
