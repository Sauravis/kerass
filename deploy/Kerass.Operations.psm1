#Requires -Version 5.1
# Estado, avisos y tareas de KERASS (D-55). Lo usan Get-KerassStatus.ps1, Switch-KerassService.ps1 e Install-KerassMaintenanceTask.ps1.
# Consultar el estado solo lee: no arranca, detiene ni modifica nada.
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Kerass.Backup.psm1')

# Cada comprobación da un estado: bien, aviso, mal, parado (se detuvo a propósito) o nada (no se puede o no hace falta comprobar).
# El código sale de una lista fija y es lo único que va al registro. Ningún texto repite lo que diga Docker.
function New-Check { param([string]$Name, [string]$State, [string]$Text, [string]$Code = '') [pscustomobject]@{ Name = $Name; State = $State; Text = $Text; Code = $Code } }

# --- Docker y contenedores ---

function Test-Docker { try { (Invoke-Docker @('version', '-f', '{{.Server.Version}}') -Seconds 20).Exit -eq 0 } catch { $false } }

# El contenedor de un servicio. Falta si no hay ninguno; varios es un error que no se intenta resolver.
function Get-ServiceContainer {
    param([string]$Project, [string]$Service)
    $list = Invoke-Docker @('ps', '-aq', '--no-trunc', '--filter', "label=com.docker.compose.project=$Project", '--filter', "label=com.docker.compose.service=$Service", '--filter', 'label=com.docker.compose.oneoff=False') -Seconds 20
    if ($list.Exit -ne 0) { Stop-Step 'sin_docker' 'Docker no responde.' }
    $ids = @($list.Output -split '\s+' | Where-Object { $_ })
    if ($ids.Count -ne 1) { return [pscustomobject]@{ Count = $ids.Count; Id = ''; Status = ''; ExitCode = 0 } }
    $state = Invoke-Docker @('inspect', '-f', '{{.State.Status}}|{{.State.ExitCode}}', $ids[0]) -Seconds 20
    if ($state.Exit -ne 0) { Stop-Step 'sin_docker' 'Docker no responde.' }
    $status, $exit = $state.Output -split '\|'
    [pscustomobject]@{ Count = 1; Id = $ids[0]; Status = $status; ExitCode = [long]$exit }
}

# Lo común a la base y la API. Sin resultado: está en marcha y hay que preguntarle.
function Get-ContainerCheck {
    param([string]$Name, [string]$Prefix, $Container)
    if ($Container.Count -eq 0) { return New-Check $Name 'mal' 'No se ha creado en este equipo.' "${Prefix}_falta" }
    if ($Container.Count -gt 1) { return New-Check $Name 'mal' 'Hay más de un contenedor: hay que revisarlo a mano.' "${Prefix}_repetida" }
    if ($Container.Status -ceq 'running') { return }
    # Al detenerlas con normalidad, las dos terminan con 0.
    if (($Container.Status -ceq 'exited' -and $Container.ExitCode -eq 0) -or $Container.Status -ceq 'created') { return New-Check $Name 'parado' 'Detenida.' "${Prefix}_detenida" }
    if ($Container.Status -ceq 'paused') { return New-Check $Name 'mal' 'Congelada en Docker.' "${Prefix}_congelada" }
    New-Check $Name 'mal' "Se ha cerrado por un error ($($Container.Status), código $($Container.ExitCode))." "${Prefix}_caida"
}

function Get-DatabaseCheck {
    param([string]$Project)
    $container = Get-ServiceContainer $Project 'db'
    $check = Get-ContainerCheck 'PostgreSQL' 'base' $container
    if ($check) { return $check }
    if ((Invoke-Docker @('exec', $container.Id, 'pg_isready', '-q', '-t', '3', '-h', '127.0.0.1', '-U', 'postgres', '-d', 'kerass') -Seconds 15).Exit -ne 0) { return New-Check 'PostgreSQL' 'mal' 'En marcha, pero no responde.' 'base_no_responde' }
    $run = Invoke-Docker @('exec', $container.Id, 'psql', '-X', '-A', '-t', '-U', 'postgres', '-d', 'kerass', '-c', 'SELECT name FROM schema_migrations') -Seconds 15
    if ($run.Exit -ne 0) { return New-Check 'PostgreSQL' 'mal' 'Responde, pero no tiene la estructura de KERASS.' 'base_sin_estructura' }
    $applied = @($run.Output -split '\s+')
    $pending = @(Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot 'db\migrations') -Filter '*.sql' | Where-Object { $applied -cnotcontains $_.Name })
    if ($pending.Count) { return New-Check 'PostgreSQL' 'aviso' "Responde. Migraciones sin aplicar: $($pending.Count). No se aplican solas." 'migraciones_pendientes' }
    New-Check 'PostgreSQL' 'bien' 'Responde y su estructura está al día.'
}

# --- API y certificado ---

# Una petición con la validación normal del certificado. Devuelve el código HTTP, o 'certificado' o 'sin_respuesta'.
function Get-HttpResult {
    param([string]$Url)
    $request = [Net.WebRequest]::Create($Url)
    $request.Timeout = 8000; $request.ReadWriteTimeout = 8000; $request.AllowAutoRedirect = $false; $request.Proxy = $null; $request.KeepAlive = $false
    try { $response = $request.GetResponse(); try { [string][int]$response.StatusCode } finally { $response.Dispose() } }
    catch {
        # PowerShell envuelve la excepción.
        $failure = $_.Exception; while ($failure -and $failure -isnot [Net.WebException]) { $failure = $failure.InnerException }
        if (-not $failure) { return 'sin_respuesta' }
        if ($failure.Response) { try { return [string][int]$failure.Response.StatusCode } finally { $failure.Response.Dispose() } }
        if ($failure.Status -eq 'TrustFailure' -or $failure.InnerException -is [Security.Authentication.AuthenticationException] -or ($failure.InnerException -and $failure.InnerException.InnerException -is [Security.Authentication.AuthenticationException])) { return 'certificado' }
        'sin_respuesta'
    }
}

function Get-ApiCheck {
    param([string]$Project, [string]$Url)
    $check = Get-ContainerCheck 'API' 'api' (Get-ServiceContainer $Project 'api')
    if ($check) { return $check }
    $live = Get-HttpResult "$Url/health/live"
    if ($live -ceq 'certificado') { return New-Check 'API' 'mal' 'En marcha, pero Windows no confía en su certificado.' 'api_certificado' }
    if ($live -cne '200') { return New-Check 'API' 'mal' '/health/live no responde como debe.' 'api_no_responde' }
    if ((Get-HttpResult "$Url/health/ready") -cne '200') { return New-Check 'API' 'mal' '/health/live responde, pero /health/ready no: la API no llega a la base.' 'api_sin_base' }
    New-Check 'API' 'bien' '/health/live y /health/ready responden.'
}

function Get-CertificateResult {
    param([DateTime]$Expires, [bool]$Trusted, [DateTime]$Now = [DateTime]::UtcNow)
    $days = [Math]::Floor(($Expires - $Now).TotalDays)
    if ($Expires -le $Now) { return New-Check 'Certificado' 'mal' 'Ha caducado.' 'certificado_caducado' }
    if (-not $Trusted) { return New-Check 'Certificado' 'mal' 'Windows no confía en él.' 'certificado_no_valido' }
    if ($days -le 30) { return New-Check 'Certificado' 'aviso' "Caduca dentro de $days días." 'certificado_caduca' }
    New-Check 'Certificado' 'bien' "Válido durante $days días."
}
function Get-CertificateCheck {
    param([string]$Url)
    $address = [uri]$Url
    $seen = @{ Expires = $null; Trusted = $false }
    $client = New-Object Net.Sockets.TcpClient; $stream = $null
    try {
        if (-not $client.ConnectAsync($address.Host, $address.Port).Wait(5000)) { throw 'plazo' }
        $client.ReceiveTimeout = 5000; $client.SendTimeout = 5000
        # Anota cómo es el certificado y repite la decisión de Windows: uno que no es válido nunca se acepta.
        $stream = New-Object Net.Security.SslStream($client.GetStream(), $false, { param($From, $Certificate, $Chain, $Errors)
                if ($Certificate) { $seen.Expires = (New-Object Security.Cryptography.X509Certificates.X509Certificate2 $Certificate).NotAfter.ToUniversalTime() }
                $seen.Trusted = $Errors -eq [Net.Security.SslPolicyErrors]::None
                $seen.Trusted }.GetNewClosure())
        $stream.AuthenticateAsClient($address.Host)
    }
    catch { if (-not $seen.Expires) { return New-Check 'Certificado' 'nada' 'Sin comprobar: la API no responde.' } }
    finally { if ($stream) { $stream.Dispose() }; $client.Dispose() }
    Get-CertificateResult $seen.Expires $seen.Trusted
}

# --- Copias, espacio y tareas ---

function Get-BackupCheck {
    param([string]$Directory)
    # Con la carpeta abierta, el mantenimiento se niega a usarla y no escribe en su registro: hay que decirlo aquí.
    if ([IO.Directory]::Exists($Directory) -and @(Get-OtherReader $Directory).Count) { New-Check 'Carpeta de copias' 'aviso' 'Otras cuentas pueden abrirla: no se hacen copias nuevas.' 'copias_permisos' }
    $latest = Get-LatestBackup $Directory
    if (-not $latest) { New-Check 'Última copia' 'aviso' 'No hay ninguna copia automática válida.' 'sin_copia' }
    else {
        $age = [DateTime]::UtcNow - $latest.Time
        $text = if ($age.TotalHours -lt 48) { "de hace $([Math]::Floor($age.TotalHours)) horas" } else { "de hace $([Math]::Floor($age.TotalDays)) días" }
        # Dos días: un equipo apagado una noche no es una avería.
        if ($age.TotalHours -ge 48) { New-Check 'Última copia' 'aviso' "Es antigua: $text." 'copia_antigua' } else { New-Check 'Última copia' 'bien' "Comprobada, $text." }
    }
    # Lo último que pasó con cada operación, según el registro.
    $log = Join-Path $Directory 'mantenimiento.log'
    $lines = if ([IO.File]::Exists($log)) { @([IO.File]::ReadAllLines($log)) } else { @() }
    foreach ($operation in 'copia', 'limpieza') {
        $last = @($lines | Where-Object { $_ -cmatch "^\S+ $operation (correcta|fallida)" }) | Select-Object -Last 1
        if ($last -and $last -cmatch ' fallida motivo=([a-z_]+)$') { New-Check "Última $operation" 'aviso' "Falló: $($Matches[1])." "${operation}_fallida" }
    }
}

function Get-SpaceCheck {
    param([string]$Directory, [double]$MinimumFreeGB)
    foreach ($root in @([IO.Path]::GetPathRoot($Directory), "$env:SystemDrive\" | Sort-Object -Unique)) {
        $free = (Get-FreeBytes $root) / 1GB
        if ($free -lt $MinimumFreeGB) { New-Check "Espacio en $root" 'aviso' ('Quedan {0:N1} GB libres y se recomiendan {1:N0}.' -f $free, $MinimumFreeGB) 'poco_espacio' } else { New-Check "Espacio en $root" 'bien' ('{0:N1} GB libres.' -f $free) }
    }
}

# Las tareas se buscan por lo que ejecutan, no por su nombre: así se ven las repetidas. $Tasks: objetos con Path, Name, State, Command y Result.
function Get-TaskCheck {
    param([object[]]$Tasks = @())
    $kinds = @(
        # Su último paso es Get-KerassStatus.ps1, que termina con 0 a 3. Si falla el mantenimiento, lo dice el registro de copias.
        @{ Name = 'Tarea de mantenimiento'; Script = 'Invoke-KerassMaintenance.ps1'; Code = 'mantenimiento'; Good = 0, 1, 2, 3; Missing = 'aviso'; Text = 'No está instalada: las copias solo se hacen a mano.' }
        # Una cuenta normal puede no ver las tareas de LocalService.
        @{ Name = 'Tarea del agente'; Script = 'Invoke-KerassRound.ps1'; Code = 'agente'; Good = @(0); Missing = 'nada'; Text = 'No está instalada, o hace falta una consola de administrador para verla.' }
    )
    foreach ($kind in $kinds) {
        $found = @($Tasks | Where-Object { $_.Command -match [regex]::Escape($kind.Script) })
        if ($found.Count -eq 0) { New-Check $kind.Name $kind.Missing $kind.Text "tarea_$($kind.Code)_ausente"; continue }
        if ($found.Count -gt 1) { New-Check $kind.Name 'aviso' "Está repetida: hay $($found.Count)." "tarea_$($kind.Code)_repetida"; continue }
        if ($found[0].State -eq 'Disabled') { New-Check $kind.Name 'aviso' 'Está desactivada.' "tarea_$($kind.Code)_desactivada"; continue }
        # 267009: en marcha. 267011: todavía no se ha ejecutado.
        if ($null -ne $found[0].Result -and ($kind.Good + 267009, 267011) -notcontains $found[0].Result) { New-Check $kind.Name 'aviso' "Su última ejecución terminó con el código $($found[0].Result)." "tarea_$($kind.Code)_fallida"; continue }
        New-Check $kind.Name 'bien' 'Instalada y activa.'
    }
}
function Get-KerassTask {
    foreach ($task in @(Get-ScheduledTask -ErrorAction Stop)) {
        $command = @($task.Actions | Where-Object { $_.PSObject.Properties['Arguments'] } | ForEach-Object { "$($_.Execute) $($_.Arguments)" }) -join ' '
        if ($command -notmatch 'Invoke-Kerass(Maintenance|Round)\.ps1') { continue }
        $info = Get-ScheduledTaskInfo -InputObject $task -ErrorAction SilentlyContinue
        [pscustomobject]@{ Path = $task.TaskPath; Name = $task.TaskName; State = [string]$task.State; Command = $command; Result = $(if ($info) { $info.LastTaskResult }) }
    }
}

# --- Resumen ---

function Get-ServiceStatus {
    param([string]$Project, [string]$Url, [string]$Directory, [double]$MinimumFreeGB)
    $checks = @(
        try {
            if (Test-Docker) {
                New-Check 'Docker' 'bien' 'Responde.'
                Get-DatabaseCheck $Project
                $api = Get-ApiCheck $Project $Url; $api
                if ($api.State -cne 'parado') { Get-CertificateCheck $Url } else { New-Check 'Certificado' 'nada' 'Sin comprobar: la API está detenida.' }
            }
            else { New-Check 'Docker' 'mal' 'No responde: puede que Docker Desktop esté cerrado.' 'sin_docker' }
        }
        catch { New-Check 'Docker' 'mal' 'Ha dejado de responder a mitad de la comprobación.' 'sin_docker' }
        try { Get-BackupCheck $Directory } catch { New-Check 'Última copia' 'aviso' 'No se puede leer la carpeta de copias.' 'copias_ilegibles' }
        try { Get-SpaceCheck $Directory $MinimumFreeGB } catch { New-Check 'Espacio' 'aviso' 'No se puede comprobar.' 'espacio_ilegible' }
        try { Get-TaskCheck @(Get-KerassTask) } catch { New-Check 'Tareas' 'aviso' 'No se pueden consultar.' 'tareas_ilegibles' }
    )
    Get-Summary $checks
}
# Una avería pesa más que una parada, y una parada, más que un aviso.
function Get-Summary {
    param([object[]]$Checks)
    $states = @($Checks | ForEach-Object { $_.State })
    $service, $exit = if ($states -ccontains 'mal') { 'NO DISPONIBLE', 1 } elseif ($states -ccontains 'parado') { 'DETENIDO', 2 } elseif ($states -ccontains 'aviso') { 'CORRECTO, con avisos', 3 } else { 'CORRECTO', 0 }
    [pscustomobject]@{ Service = $service; Exit = $exit; Checks = $Checks }
}

# --- Aviso de Windows ---

# Una notificación normal del usuario. Devuelve si se ha podido enviar: sin sesión, con PowerShell 7 o en Windows Server puede no haber.
function Show-Notice {
    param([string]$Title, [string]$Text)
    try {
        [void][Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
        [void][Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom, ContentType = WindowsRuntime]
        $xml = [Windows.UI.Notifications.ToastNotificationManager]::GetTemplateContent([Windows.UI.Notifications.ToastTemplateType]::ToastText02)
        $lines = $xml.GetElementsByTagName('text')
        [void]$lines.Item(0).AppendChild($xml.CreateTextNode($Title)); [void]$lines.Item(1).AppendChild($xml.CreateTextNode($Text))
        # El identificador de Windows PowerShell: no hace falta registrar otra aplicación.
        $notifier = [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier('{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe')
        if ([string]$notifier.Setting -cne 'Enabled') { return $false }
        $notifier.Show((New-Object Windows.UI.Notifications.ToastNotification $xml))
        $true
    }
    catch { $false }
}

# Avisa una vez de cada situación y la recuerda cada 12 horas. Si está detenido a propósito, no molesta. Devuelve qué ha hecho.
function Send-Notice {
    param($Status, [string]$Directory, [scriptblock]$Show = { param($Title, $Text) Show-Notice $Title $Text }, [DateTime]$Now = [DateTime]::UtcNow)
    $path = Join-Path $Directory 'ultimo-aviso.txt'
    if ($Status.Exit -eq 2) { return 'detenido' }
    $problems = @($Status.Checks | Where-Object { 'mal', 'aviso' -ccontains $_.State })
    if (-not $problems.Count) { [IO.File]::Delete($path); return 'nada' }
    $key = @($problems | ForEach-Object { $_.Code } | Sort-Object -Unique) -join ','
    if ([IO.File]::Exists($path)) {
        $time, $last = [IO.File]::ReadAllText($path).Trim() -split ' ', 2
        $before = $time -as [long]
        if ($last -ceq $key -and $before -and $before -le $Now.Ticks -and ($Now.Ticks - $before) -lt [TimeSpan]::FromHours(12).Ticks) { return 'repetido' }
    }
    $shown = $false
    try { $shown = [bool](& $Show "KERASS: $($Status.Service.ToLowerInvariant())" (@($problems | Select-Object -First 3 | ForEach-Object { "$($_.Name): $($_.Text)" }) -join ' ')) } catch { }
    # Si no se ha podido mostrar, no se da por avisado: se intenta la próxima vez.
    if ($shown) { [IO.File]::WriteAllText($path, "$($Now.Ticks) $key"); Write-KerassLog $Directory 'aviso' 'correcta' "problemas=$($problems.Count)"; return 'mostrado' }
    Write-KerassLog $Directory 'aviso' 'fallida' 'motivo=sin_notificaciones'
    'no_disponible'
}

# --- Tarea programada ---

# Quién puede modificar algo, aparte del usuario, los administradores y el sistema.
function Get-OtherWriter {
    param([string]$Path)
    $allowed = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value, 'S-1-5-18', 'S-1-5-32-544', 'S-1-3-0', 'S-1-3-4', 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464'
    $write = [Security.AccessControl.FileSystemRights]'WriteData, AppendData, WriteAttributes, WriteExtendedAttributes, Delete, DeleteSubdirectoriesAndFiles, ChangePermissions, TakeOwnership'
    foreach ($rule in (Get-Acl -LiteralPath $Path).GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])) {
        # El último valor son los permisos genéricos de escritura y control total.
        if ($rule.AccessControlType -eq 'Allow' -and $allowed -cnotcontains $rule.IdentityReference.Value -and (($rule.FileSystemRights -band $write) -or ([int]$rule.FileSystemRights -band 0x50000000))) { $rule.IdentityReference.Value }
    }
}

# La definición, solo en memoria. Con la cuenta del usuario porque Docker Desktop depende de su sesión: sin contraseña y sin elevar.
function New-MaintenanceTask {
    param([string]$Folder, [switch]$Clean)
    $engine = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $common = '-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File'
    $user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    New-ScheduledTask -Description 'KERASS: copia diaria comprobada y aviso si algo falla.' `
        -Action (New-ScheduledTaskAction -Execute $engine -Argument "$common `"$(Join-Path $Folder 'Invoke-KerassMaintenance.ps1')`" -IfDue$(if ($Clean) { ' -Clean' })"),
        (New-ScheduledTaskAction -Execute $engine -Argument "$common `"$(Join-Path $Folder 'Get-KerassStatus.ps1')`" -Notify") `
        -Trigger (New-ScheduledTaskTrigger -Once -At ([DateTime]::Today.AddMinutes(20)) -RepetitionInterval (New-TimeSpan -Hours 1)) `
        -Principal (New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited) `
        -Settings (New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Hours 2) -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries)
}

# El identificador de una cuenta. Windows devuelve el nombre de otra forma al leer la tarea. Vacío si no existe.
function Get-AccountSid { param([string]$Name) try { (New-Object Security.Principal.NTAccount $Name).Translate([Security.Principal.SecurityIdentifier]).Value } catch { '' } }

# En qué se diferencia una tarea de la que crearía el instalador desde esa carpeta. Sin resultado: es la misma.
# La limpieza no cuenta: es una opción, y quien llama dice si la tarea la tiene.
function Compare-MaintenanceTask {
    param($Task, [string]$Folder)
    $clean = Test-CleaningTask $Task
    $good = New-MaintenanceTask $Folder -Clean:$clean
    # Sin distinguir mayúsculas, como Windows en las rutas.
    $orders = foreach ($one in $Task, $good) { @($one.Actions | ForEach-Object { if ($_.PSObject.Properties['Execute']) { "$($_.Execute) $($_.Arguments) $($_.WorkingDirectory)" } else { 'otra' } }) -join "`n" }
    if ($orders[0] -ne $orders[1]) { 'No ejecuta los scripts de esta carpeta con las opciones previstas.' }
    if ((Get-AccountSid $Task.Principal.UserId) -cne [Security.Principal.WindowsIdentity]::GetCurrent().User.Value) { 'No usa esta cuenta.' }
    if ("$($Task.Principal.LogonType) $($Task.Principal.RunLevel)" -cne 'Interactive Limited') { 'Guarda una contraseña o usa permisos elevados.' }
    $times = foreach ($one in $Task, $good) { @($one.Triggers | ForEach-Object { $again = $_.Repetition; "$($_.CimClass.CimClassName) $($_.Enabled) $($_.EndBoundary) $(if ($again) { "$($again.Interval) $($again.Duration)" })" }) -join '|' }
    if ($times[0] -cne $times[1]) { 'No se repite cada hora sin fecha de fin.' }
    $limits = foreach ($one in $Task, $good) { $s = $one.Settings; "$($s.MultipleInstances) $($s.ExecutionTimeLimit) $($s.StartWhenAvailable) $($s.DisallowStartIfOnBatteries) $($s.StopIfGoingOnBatteries) $($s.RunOnlyIfIdle) $($s.RunOnlyIfNetworkAvailable)" }
    if ($limits[0] -cne $limits[1]) { 'Tiene otros límites: podría coincidir consigo misma, cortarse antes o no arrancar.' }
    if (-not $Task.Settings.Enabled) { 'Está desactivada.' }
}
function Test-CleaningTask { param($Task) [bool]@($Task.Actions | Where-Object { $_.PSObject.Properties['Arguments'] -and $_.Arguments -match '(^|\s)-Clean\b' }).Count }

Export-ModuleMember -Function New-Check, Test-Docker, Get-ServiceContainer, Get-ContainerCheck, Get-DatabaseCheck, Get-HttpResult, Get-CertificateResult, Get-CertificateCheck, Get-BackupCheck, Get-SpaceCheck, Get-TaskCheck, Get-KerassTask, Get-ServiceStatus, Get-Summary, Show-Notice, Send-Notice, Get-OtherWriter, New-MaintenanceTask, Compare-MaintenanceTask, Test-CleaningTask
