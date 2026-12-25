#Requires -Version 5.1
<#
.SYNOPSIS
    Prepara el agente para ejecutarse solo cada 5 minutos con la cuenta LocalService.
.DESCRIPTION
    Sin -Action solo valida: muestra lo que haría y lo que lo impide, sin cambiar nada.
    Las demás acciones exigen una consola de administrador y piden confirmación:

    Install     Copia el agente a Program Files, crea la carpeta de datos en ProgramData y registra la tarea, desactivada.
    Enroll      Da de alta el equipo con la cuenta LocalService. Pide el código sin mostrarlo. Después activa la tarea.
    Uninstall   Retira la tarea y el programa. Conserva los datos y la credencial.

    LocalService tiene pocos permisos y no necesita contraseña. No debe tener acceso a Docker.
.PARAMETER Server
    Dirección del servidor, con https. Solo para el alta. Su certificado debe ser de confianza para todo el equipo.
.PARAMETER ConfigPath
    Configuración que se instala. Sin ella se conserva la que ya hubiera o se usa la del repositorio.
.PARAMETER PowerShell7
    Usa PowerShell 7, instalado en Program Files, en vez de Windows PowerShell 5.1.
.EXAMPLE
    .\agent\Install-KerassAgent.ps1
#>
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
param(
    [ValidateSet('Validate', 'Install', 'Enroll', 'Uninstall')][string]$Action = 'Validate',
    [string]$Server,
    [string]$ConfigPath,
    [switch]$PowerShell7,
    [switch]$Replace
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$localService = 'S-1-5-19'
# Las cuentas que pueden modificar el programa. TrustedInstaller y CREATOR OWNER son las de Windows en Program Files.
$trusted = 'S-1-5-18', 'S-1-5-32-544', 'S-1-3-0', 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464'
$taskPath = '\KERASS\'

function Get-InstallPlan {
    # Todo lo que usa el instalador. No comprueba ni cambia nada.
    param([switch]$PowerShell7)
    $program = Join-Path $env:ProgramFiles 'KERASS\Agent'
    [pscustomobject]@{
        Program = $program
        Config  = Join-Path $program 'config\agent.config.json'
        # Los permisos se ponen en la carpeta superior y la de datos los hereda: si no, otro usuario podría cambiarla por la suya.
        Root    = Join-Path $env:ProgramData 'KERASS'
        Data    = Join-Path $env:ProgramData 'KERASS\Agent'
        Engine  = if ($PowerShell7) { Join-Path $env:ProgramFiles 'PowerShell\7\pwsh.exe' } else { Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe' }
        Task    = 'Agente'
    }
}

function Get-InstallFile {
    # Lista cerrada: ni pruebas ni archivos sueltos. Devuelve rutas relativas.
    foreach ($name in 'Invoke-KerassAgent', 'Invoke-KerassRound', 'Register-KerassAgent', 'Send-KerassReport') { "$name.ps1" }
    foreach ($name in 'Collectors', 'Config', 'Console', 'Queue', 'Report', 'Round', 'Rules', 'Runner', 'Server') { "src\Kerass.$name.psm1" }
}

function New-DataSecurity {
    # Solo el sistema, los administradores y LocalService. Sin heredar los permisos de ProgramData.
    $access = New-Object System.Security.AccessControl.DirectorySecurity
    $access.SetAccessRuleProtection($true, $false)
    $access.SetOwner((New-Object System.Security.Principal.SecurityIdentifier 'S-1-5-32-544'))
    foreach ($rule in @('S-1-5-18', 'FullControl'), @('S-1-5-32-544', 'FullControl'), @($localService, 'Modify')) {
        $account = New-Object System.Security.Principal.SecurityIdentifier $rule[0]
        $access.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($account, $rule[1], 'ContainerInherit, ObjectInherit', 'None', 'Allow')))
    }
    $access
}

function Test-DataSecurity {
    # ¿Es una carpeta preparada por este instalador? El orden y los indicadores del texto de permisos cambian al guardarlos: se compara cada regla.
    param([Parameter(Mandatory = $true)]$Security)
    $sid = [System.Security.Principal.SecurityIdentifier]
    $list = { param($One) @($One.GetAccessRules($true, $true, $sid) | ForEach-Object { "$($_.IdentityReference.Value) $($_.AccessControlType) $([int]$_.FileSystemRights) $($_.InheritanceFlags) $($_.PropagationFlags)" } | Sort-Object) -join ';' }
    $Security.AreAccessRulesProtected -and ('S-1-5-18', 'S-1-5-32-544' -ccontains $Security.GetOwner($sid).Value) -and (& $list $Security) -ceq (& $list (New-DataSecurity))
}

function Test-WritableByOthers {
    # ¿Puede modificarlo alguien que no sea administrador ni el sistema?
    param([Parameter(Mandatory = $true)]$Security)
    $write = [System.Security.AccessControl.FileSystemRights]'WriteData, AppendData, WriteAttributes, WriteExtendedAttributes, Delete, DeleteSubdirectoriesAndFiles, ChangePermissions, TakeOwnership'
    # Los permisos genéricos (GENERIC_WRITE y GENERIC_ALL) no aparecen con su nombre.
    $generic = 0x50000000
    @($Security.GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier]) | Where-Object {
            $_.AccessControlType -eq 'Allow' -and $trusted -cnotcontains $_.IdentityReference.Value -and
            (($_.FileSystemRights -band $write) -or ([int]$_.FileSystemRights -band $generic)) }).Count -gt 0
}

function New-AgentTask {
    # La definición, solo en memoria. Se registra desactivada: sin alta no hay nada que enviar.
    param([Parameter(Mandatory = $true)]$Plan, [string]$Script = 'Invoke-KerassRound.ps1', [string]$Options = "-ConfigPath `"$($Plan.Config)`"", [switch]$Once)
    $arguments = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$(Join-Path $Plan.Program $Script)`" -DataDirectory `"$($Plan.Data)`" $Options".TrimEnd()
    $task = @{
        Action      = New-ScheduledTaskAction -Execute $Plan.Engine -Argument $arguments -WorkingDirectory $Plan.Program
        # Sin contraseña y sin privilegios elevados.
        Principal   = New-ScheduledTaskPrincipal -UserId $localService -LogonType ServiceAccount -RunLevel Limited
        # Nunca dos a la vez, y con un máximo mayor que el que ya se pone la propia ronda.
        Settings    = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 6) -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -Disable:(-not $Once)
        Description = 'KERASS: diagnóstico, envío y limpieza de informes.'
    }
    # El alta se lanza a mano una vez: no lleva programación.
    if (-not $Once) { $task.Trigger = New-ScheduledTaskTrigger -Once -At ([datetime]::Today) -RepetitionInterval (New-TimeSpan -Minutes 5) }
    New-ScheduledTask @task
}

function Copy-AgentFile {
    param([Parameter(Mandatory = $true)][string]$Source, [Parameter(Mandatory = $true)]$Plan, [string]$ConfigPath)
    foreach ($folder in 'src', 'config') { [void][System.IO.Directory]::CreateDirectory((Join-Path $Plan.Program $folder)) }
    foreach ($file in Get-InstallFile) { [System.IO.File]::Copy((Join-Path $Source $file), (Join-Path $Plan.Program $file), $true) }
    if ($ConfigPath) { [System.IO.File]::Copy($ConfigPath, $Plan.Config, $true) }
    elseif (-not [System.IO.File]::Exists($Plan.Config)) { [System.IO.File]::Copy((Join-Path $Source 'config\agent.config.json'), $Plan.Config) }
}

function Get-AgentTask { param($Plan) @(Get-ScheduledTask -TaskPath $taskPath -ErrorAction SilentlyContinue | Where-Object { $_.TaskName -ceq $Plan.Task }) }

function Get-InstallProblem {
    # Un texto por cada cosa que impide instalar. Solo lee.
    param([Parameter(Mandatory = $true)]$Plan, [Parameter(Mandatory = $true)][string]$Source, [string]$ConfigPath)
    if (-not (New-Object System.Security.Principal.WindowsPrincipal([System.Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)) { 'Hace falta una consola de administrador.' }
    foreach ($file in Get-InstallFile) { if (-not [System.IO.File]::Exists((Join-Path $Source $file))) { "Falta $file." } }
    if (-not [System.IO.File]::Exists($Plan.Engine)) { 'No está instalado el PowerShell elegido.' }
    if ($ConfigPath) {
        try { Import-Module (Join-Path $Source 'src\Kerass.Config.psm1') -Force; [void](Import-KerassConfig -Path $ConfigPath) } catch { 'El archivo de configuración no es válido.' }
    }
    if ([System.IO.Directory]::Exists($Plan.Program) -and (Test-WritableByOthers -Security (Get-Acl -LiteralPath $Plan.Program))) { 'La carpeta del programa ya existe y otros usuarios pueden modificarla.' }
    # ProgramData deja crear carpetas a cualquiera: una preparada por otra persona no sirve.
    if ([System.IO.Directory]::Exists($Plan.Root)) {
        $safe = try { Test-DataSecurity -Security (Get-Acl -LiteralPath $Plan.Root) } catch { $false }
        if (-not $safe) { 'La carpeta de datos ya existe con otros permisos o no se pueden comprobar.' }
    }
}

# Al cargarlo con ". archivo", por ejemplo para probarlo, solo se definen las funciones.
if ($MyInvocation.InvocationName -eq '.') { return }

$plan = Get-InstallPlan -PowerShell7:$PowerShell7
if ($ConfigPath) { $ConfigPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ConfigPath) }
try {
    $problems = @(Get-InstallProblem -Plan $plan -Source $PSScriptRoot -ConfigPath $ConfigPath)
    if ($Action -eq 'Validate') {
        $task = New-AgentTask -Plan $plan
        Write-Host "Programa:   $($plan.Program), que solo podrán modificar los administradores"
        Write-Host "Datos:      $($plan.Data), solo para el sistema, los administradores y LocalService"
        Write-Host "Tarea:      $taskPath$($plan.Task), cada 5 minutos, como LocalService y sin elevar"
        Write-Host "Orden:      $($task.Actions[0].Execute) $($task.Actions[0].Arguments)"
        if (@(Get-AgentTask -Plan $plan).Count) { Write-Host 'La tarea ya existe: se sustituiría.' }
        if ($problems.Count) { Write-Host 'Todavía no se puede instalar:' -ForegroundColor Yellow; $problems | ForEach-Object { Write-Host "  - $_" }; Write-Host 'No se ha cambiado nada.'; exit 1 }
        Write-Host 'Se puede instalar con -Action Install. No se ha cambiado nada.'
        exit 0
    }
    if ($problems.Count) { throw ($problems -join ' ') }

    if ($Action -eq 'Install') {
        if (-not $PSCmdlet.ShouldProcess($plan.Program, 'Instalar el agente y registrar su tarea, desactivada')) { Write-Host 'No se ha cambiado nada.'; exit 0 }
        # Primero se para: así no se sustituyen archivos en uso.
        foreach ($old in Get-AgentTask -Plan $plan) { $old | Disable-ScheduledTask | Out-Null; $old | Stop-ScheduledTask }
        Copy-AgentFile -Source $PSScriptRoot -Plan $plan -ConfigPath $ConfigPath
        if (Test-WritableByOthers -Security (Get-Acl -LiteralPath $plan.Program)) { throw 'Otros usuarios pueden modificar la carpeta del programa. La tarea no se ha registrado.' }
        if (-not [System.IO.Directory]::Exists($plan.Root)) {
            [void][System.IO.Directory]::CreateDirectory($plan.Root)
            Set-Acl -LiteralPath $plan.Root -AclObject (New-DataSecurity)
            # Entre crearla y protegerla, otro usuario podría haber puesto algo dentro.
            if ([System.IO.Directory]::GetFileSystemEntries($plan.Root).Length) { throw 'La carpeta de datos no está vacía. La tarea no se ha registrado.' }
        }
        [void][System.IO.Directory]::CreateDirectory($plan.Data)
        [void](Register-ScheduledTask -TaskPath $taskPath -TaskName $plan.Task -InputObject (New-AgentTask -Plan $plan) -Force)
        Write-Host 'Agente instalado, con la tarea desactivada. Falta el alta: -Action Enroll -Server <dirección>.' -ForegroundColor Green
    }
    elseif ($Action -eq 'Enroll') {
        if (-not @(Get-AgentTask -Plan $plan).Count) { throw 'El agente no está instalado: usa antes -Action Install.' }
        # Va dentro de la orden de la tarea: solo se admiten los caracteres de una dirección.
        $address = $Server -as [uri]
        if ($Server -cnotmatch '\A[A-Za-z0-9./:\-\[\]]+\z' -or -not $address.IsAbsoluteUri -or $address.Scheme -cne 'https') { throw 'Indica con -Server la dirección del servidor, que debe usar https.' }
        if (-not $PSCmdlet.ShouldProcess($plan.Data, 'Dar de alta este equipo y activar la tarea')) { Write-Host 'No se ha cambiado nada.'; exit 0 }
        $code = Read-Host -Prompt 'Código de alta (no se verá al pegarlo)' -AsSecureString
        # El archivo hereda los permisos de la carpeta de datos. Quien lo lee, LocalService, lo borra en el acto.
        $path = Join-Path $plan.Data "alta-$([guid]::NewGuid().ToString('N')).key"
        $name = "Alta-$([guid]::NewGuid().ToString('N'))"
        $registered = $false
        try {
            [System.IO.File]::WriteAllText($path, (New-Object System.Net.NetworkCredential('', $code)).Password)
            $options = "-Server `"$Server`" -CodePath `"$path`"$(if ($Replace) { ' -Replace' })"
            [void](Register-ScheduledTask -TaskPath $taskPath -TaskName $name -InputObject (New-AgentTask -Plan $plan -Script 'Register-KerassAgent.ps1' -Options $options -Once))
            $registered = $true
            Start-ScheduledTask -TaskPath $taskPath -TaskName $name
            # 267011: todavía no se ha ejecutado. 267009: en marcha.
            $limit = [datetime]::UtcNow.AddSeconds(90)
            do { Start-Sleep -Milliseconds 500; $result = (Get-ScheduledTaskInfo -TaskPath $taskPath -TaskName $name).LastTaskResult } while (267009, 267011 -contains $result -and [datetime]::UtcNow -lt $limit)
        }
        finally {
            if ($registered) { Stop-ScheduledTask -TaskPath $taskPath -TaskName $name; Unregister-ScheduledTask -TaskPath $taskPath -TaskName $name -Confirm:$false }
            [System.IO.File]::Delete($path)
        }
        if ($result -ne 0) { throw 'El alta no se ha completado. Causas habituales: código usado o caducado, servidor apagado, o un certificado que no es de confianza para todo el equipo. La tarea sigue como estaba.' }
        [void](Enable-ScheduledTask -TaskPath $taskPath -TaskName $plan.Task)
        Write-Host 'Equipo dado de alta y tarea activada.' -ForegroundColor Green
    }
    else {
        if (-not $PSCmdlet.ShouldProcess($plan.Program, 'Retirar la tarea y el programa')) { Write-Host 'No se ha cambiado nada.'; exit 0 }
        foreach ($old in Get-AgentTask -Plan $plan) { $old | Stop-ScheduledTask; $old | Unregister-ScheduledTask -Confirm:$false }
        # Solo los archivos que instala este script: si hay algo más, la carpeta se queda.
        foreach ($file in @(Get-InstallFile) + 'config\agent.config.json') { [System.IO.File]::Delete((Join-Path $plan.Program $file)) }
        foreach ($folder in 'src', 'config', '') { $one = Join-Path $plan.Program $folder; if ([System.IO.Directory]::Exists($one) -and -not [System.IO.Directory]::GetFileSystemEntries($one).Length) { [System.IO.Directory]::Delete($one) } }
        Write-Host "Agente retirado. Los datos siguen en $($plan.Data). Revoca la credencial en el servidor si no se va a volver a usar." -ForegroundColor Green
    }
}
catch {
    Write-Host "No se ha completado: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
exit 0
