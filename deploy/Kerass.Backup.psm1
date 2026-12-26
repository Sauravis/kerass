#Requires -Version 5.1
# Lo común a Invoke-KerassMaintenance.ps1 y Test-KerassBackup.ps1 (D-54). No arranca, detiene ni modifica KERASS.
# Una copia son dos archivos: el .dump de PostgreSQL y un .json con su huella y un resumen de cada tabla, sin su contenido.
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$script:Tool = 'kerass-mantenimiento'
$script:NamePattern = '^kerass-auto-\d{8}-\d{6}$'
$script:Kept = 7

# --- Errores y registro ---

# Un fallo previsto. El código va al registro y el mensaje, a la consola. Ninguno repite lo que diga Docker: podría contener rutas.
function Stop-Step {
    param([string]$Code, [string]$Message)
    $exception = New-Object InvalidOperationException $Message
    $exception.Data['Kerass'] = $Code
    throw $exception
}
function Get-StepCode { param($Failure) if ($Failure.Exception.Data.Contains('Kerass')) { $Failure.Exception.Data['Kerass'] } else { 'inesperado' } }

# Solo fecha, operación, resultado y cifras. Nunca rutas, identificadores, nombres ni contenido.
function Write-KerassLog {
    param([string]$Directory, [string]$Operation, [string]$Result, [string]$Detail = '')
    $path = Join-Path $Directory 'mantenimiento.log'
    if ([IO.File]::Exists($path) -and (Get-Item -LiteralPath $path).Length -gt 1MB) {
        [IO.File]::Copy($path, "$path.1", $true); [IO.File]::Delete($path)
    }
    $line = ('{0} {1} {2} {3}' -f [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ'), $Operation, $Result, $Detail).TrimEnd()
    [IO.File]::AppendAllText($path, "$line`r`n", (New-Object Text.UTF8Encoding($false)))
}

# --- Docker ---

# Ejecuta docker y espera. Con -OutputFile, guarda su salida tal cual: PowerShell 5.1 estropea los datos binarios al redirigirlos.
function Invoke-Docker {
    param([string[]]$Order, [string]$InputText = '', [string]$OutputFile = '', [int]$Seconds = 120)
    $start = New-Object Diagnostics.ProcessStartInfo 'docker'
    $start.Arguments = @($Order | ForEach-Object { '"' + $_.Replace('"', '\"') + '"' }) -join ' '
    $start.UseShellExecute = $false; $start.CreateNoWindow = $true
    $start.RedirectStandardInput = $true; $start.RedirectStandardOutput = $true; $start.RedirectStandardError = $true
    $start.StandardOutputEncoding = $start.StandardErrorEncoding = New-Object Text.UTF8Encoding($false)
    try { $process = [Diagnostics.Process]::Start($start) } catch { Stop-Step 'sin_docker' 'No se puede ejecutar Docker.' }
    $finished = $false
    try {
        $errors = $process.StandardError.ReadToEndAsync()
        $bytes = (New-Object Text.UTF8Encoding($false)).GetBytes($InputText)
        try { $process.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length); $process.StandardInput.Close() } catch [IO.IOException] { }
        $limit = [DateTime]::UtcNow.AddSeconds($Seconds)
        if ($OutputFile) {
            $file = New-Object IO.FileStream($OutputFile, [IO.FileMode]::CreateNew)
            try {
                $copy = $process.StandardOutput.BaseStream.CopyToAsync($file)
                while (-not $copy.IsCompleted) { if ([DateTime]::UtcNow -gt $limit) { Stop-Step 'plazo' 'Docker ha tardado demasiado.' }; Start-Sleep -Milliseconds 50 }
                if ($copy.IsFaulted) { Stop-Step 'escritura' 'No se ha podido escribir la copia. Puede que falte espacio.' }
                $file.Flush($true)
            }
            finally { $file.Dispose() }
            $text = ''
        }
        else {
            $output = $process.StandardOutput.ReadToEndAsync()
            while (-not $output.IsCompleted) { if ([DateTime]::UtcNow -gt $limit) { Stop-Step 'plazo' 'Docker ha tardado demasiado.' }; Start-Sleep -Milliseconds 20 }
            $text = $output.Result
        }
        $process.WaitForExit()
        $finished = $true
        [pscustomobject]@{ Exit = $process.ExitCode; Output = $text.Trim(); Errors = $errors.Result }
    }
    finally {
        if (-not $finished) { try { $process.Kill() } catch { } }
        $process.Dispose()
    }
}

# --- Carpeta ---

function Get-DefaultDirectory { Join-Path $env:LOCALAPPDATA 'KERASS-backups\automaticas' }

# Qué otras cuentas pueden abrir la carpeta de copias, además del usuario, los administradores y el sistema.
function Get-OtherReader {
    param([string]$Path)
    $allowed = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value, 'S-1-5-32-544', 'S-1-5-18'
    @((Get-Acl -LiteralPath $Path).GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]) | Where-Object { $_.AccessControlType -eq 'Allow' -and $allowed -cnotcontains $_.IdentityReference.Value } | ForEach-Object { $_.IdentityReference.Value })
}

# Las copias contienen datos: solo pueden abrirlas el usuario, los administradores y el sistema, y nunca van en un repositorio.
function Initialize-Directory {
    param([string]$Path)
    $full = [IO.Path]::GetFullPath($Path)
    for ($folder = $full; $folder; $folder = [IO.Path]::GetDirectoryName($folder)) {
        if (Test-Path -LiteralPath (Join-Path $folder '.git')) { Stop-Step 'carpeta' 'La carpeta de copias no puede estar dentro de un repositorio de Git.' }
    }
    $user = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    if (-not [IO.Directory]::Exists($full)) {
        [void][IO.Directory]::CreateDirectory($full)
        & icacls.exe $full /inheritance:r /grant:r "*${user}:(OI)(CI)F" '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' | Out-Null
        if ($LASTEXITCODE -ne 0) { [IO.Directory]::Delete($full); Stop-Step 'permisos' 'No se han podido restringir los permisos de la carpeta de copias.' }
    }
    if (@(Get-OtherReader $full).Count) { Stop-Step 'permisos' 'Otras cuentas de este equipo pueden abrir la carpeta de copias. Usa una carpeta que no exista todavía.' }
    $full
}

# Una sola operación a la vez en cada carpeta. Windows suelta el archivo aunque el proceso muera.
function Lock-Directory {
    param([string]$Directory)
    try { New-Object IO.FileStream((Join-Path $Directory 'mantenimiento.lock'), [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None, 1, [IO.FileOptions]::DeleteOnClose) }
    catch [IO.IOException] { Stop-Step 'ocupado' 'Ya hay otra operación de copia en marcha en esa carpeta.' }
}

function Get-FreeBytes { param([string]$Path) (New-Object IO.DriveInfo ([IO.Path]::GetPathRoot($Path))).AvailableFreeSpace }

# Hace falta sitio para la copia y para restaurarla. La copia va comprimida: contar con el tamaño de la base es prudente.
# Docker guarda sus datos, por defecto, en el disco del sistema.
function Confirm-Space {
    param([string]$Directory, [long]$DatabaseBytes, [double]$MinimumFreeGB)
    $needed = [long](3 * $DatabaseBytes + $MinimumFreeGB * 1GB)
    foreach ($path in $Directory, "$env:SystemDrive\") {
        if ((Get-FreeBytes $path) -lt $needed) { Stop-Step 'sin_espacio' ('No hay espacio suficiente: hacen falta {0:N1} GB libres.' -f ($needed / 1GB)) }
    }
}

# --- Resumen de una base ---

# Recuento y huella de cada tabla, secuencias y huella de la estructura, que incluye dueños, permisos y políticas.
# Con la copia, todo sale de la misma instantánea: el resumen describe la copia aunque lleguen informes a la vez.
# El resumen va por la salida de errores, porque la normal lleva la copia. "restrict" es un texto aleatorio que pg_dump cambia cada vez.
$script:SummarySql = @'
\set ON_ERROR_STOP on
SET TIME ZONE 'UTC';
BEGIN ISOLATION LEVEL REPEATABLE READ, READ ONLY;
SELECT pg_export_snapshot() AS snapshot \gset
\setenv KERASS_SNAPSHOT :snapshot
\o |cat >&2
SELECT 'M|tamano|' || pg_database_size(current_database());
SELECT format('SELECT %L || count(*) || ''|'' || encode(sha256(convert_to(coalesce(string_agg(h, '''' ORDER BY h), ''''), ''UTF8'')), ''hex'') FROM (SELECT encode(sha256(convert_to(t::text, ''UTF8'')), ''hex'') AS h FROM %I.%I t) AS rows',
    'M|tabla|' || n.nspname || '.' || c.relname || '|', n.nspname, c.relname)
FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE c.relkind = 'r' AND n.nspname NOT IN ('pg_catalog', 'information_schema') ORDER BY 1 \gexec
SELECT 'M|secuencia|' || schemaname || '.' || sequencename || '|' || coalesce(last_value::text, '-') FROM pg_sequences ORDER BY 1;
\o
\! pg_dump -U postgres -d kerass -s --snapshot="$KERASS_SNAPSHOT" > /tmp/esquema-$PPID && echo "M|esquema|$(grep -v -e '^.restrict ' -e '^.unrestrict ' /tmp/esquema-$PPID | sha256sum | cut -d ' ' -f 1)" >&2; code=$?; rm -f /tmp/esquema-$PPID; exit $code
\if :SHELL_ERROR
SELECT 1 / 0;
\endif
@@COPIA@@
COMMIT;
\o |cat >&2
SELECT 'M|fin|';
\o
'@
$script:DumpSql = @'
\! pg_dump -U postgres -d kerass -Fc --snapshot="$KERASS_SNAPSHOT"
\if :SHELL_ERROR
SELECT 1 / 0;
\endif
'@

# Con -OutputFile, hace además la copia.
function Read-Summary {
    param([string]$Container, [string]$OutputFile = '', [int]$Seconds = 3600)
    $sql = $script:SummarySql.Replace('@@COPIA@@', $(if ($OutputFile) { $script:DumpSql } else { '' })).Replace("`r", '')
    $run = Invoke-Docker @('exec', '-i', $Container, 'psql', '-X', '-q', '-A', '-t', '-U', 'postgres', '-d', 'kerass', '-f', '-') -InputText $sql -OutputFile $OutputFile -Seconds $Seconds
    $lines = @($run.Errors -split "`r?`n" | Where-Object { $_.StartsWith('M|') } | ForEach-Object { $_.Substring(2) })
    # "fin" solo aparece si todo lo anterior ha terminado.
    if ($run.Exit -ne 0 -or $lines -cnotcontains 'fin|') { Stop-Step 'copia_incompleta' 'La base no ha terminado de copiarse o de leerse.' }
    [pscustomobject]@{
        Bytes   = [long]@($lines | Where-Object { $_.StartsWith('tamano|') })[0].Substring(7)
        Content = @($lines | Where-Object { $_ -match '^(tabla|secuencia|esquema)\|' } | Sort-Object)
    }
}

# --- Las copias ---

# El .json de una copia hecha por esta herramienta, o nada. Lo que no la tenga y coincida es ajeno: ni se cuenta ni se borra.
function Read-Manifest {
    param([string]$Path)
    if ([IO.Path]::GetFileNameWithoutExtension($Path) -cnotmatch $script:NamePattern) { return }
    if (-not [IO.File]::Exists($Path)) { return }
    try { $manifest = [IO.File]::ReadAllText($Path) | ConvertFrom-Json } catch { return }
    foreach ($field in 'tool', 'name', 'bytes', 'sha256', 'content') { if ($null -eq $manifest -or -not $manifest.PSObject.Properties[$field]) { return } }
    if ($manifest.tool -cne $script:Tool -or $manifest.name -cne [IO.Path]::GetFileNameWithoutExtension($Path) -or $manifest.sha256 -cnotmatch '^[0-9a-f]{64}$') { return }
    $manifest
}
function Get-ManagedBackup {
    param([string]$Directory)
    foreach ($file in @(Get-ChildItem -LiteralPath $Directory -File -Filter 'kerass-auto-*.json' | Sort-Object Name)) {
        $manifest = Read-Manifest $file.FullName
        $dump = [IO.Path]::ChangeExtension($file.FullName, '.dump')
        if ($manifest -and [IO.File]::Exists($dump) -and (Get-Item -LiteralPath $dump).Length -eq $manifest.bytes) { [pscustomobject]@{ Name = $manifest.name; Dump = $dump; Json = $file.FullName; Manifest = $manifest } }
    }
}
function Get-Sha256 { param([string]$Path) (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() }

# Copia sin publicar: hasta que se compruebe, los dos archivos terminan en .partial.
function New-Backup {
    param([string]$Container, [string]$Directory)
    $name = 'kerass-auto-' + [DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss')
    $dump = Join-Path $Directory "$name.dump"
    if (Test-Path -Path "$(Join-Path $Directory $name).*") { Stop-Step 'nombre' 'Ya existe una copia con esa hora. Repítelo dentro de un segundo.' }
    $summary = Read-Summary $Container -OutputFile "$dump.partial"
    $manifest = [ordered]@{ tool = $script:Tool; name = $name; bytes = (Get-Item -LiteralPath "$dump.partial").Length; sha256 = Get-Sha256 "$dump.partial"; content = $summary.Content }
    [IO.File]::WriteAllText("$(Join-Path $Directory $name).json.partial", ($manifest | ConvertTo-Json), (New-Object Text.UTF8Encoding($false)))
    [pscustomobject]@{ Name = $name; Dump = "$dump.partial"; Json = "$(Join-Path $Directory $name).json.partial"; Manifest = [pscustomobject]$manifest }
}
function Publish-Backup {
    param([string]$Directory, [string]$Name)
    $base = Join-Path $Directory $Name
    if ([IO.File]::Exists("$base.dump.partial")) { [IO.File]::Move("$base.dump.partial", "$base.dump") }
    [IO.File]::Move("$base.json.partial", "$base.json")
}

# Lo que dejó una ejecución cortada. Solo toca archivos con el nombre exacto de esta herramienta.
function Repair-Directory {
    param([string]$Directory)
    foreach ($file in @(Get-ChildItem -LiteralPath $Directory -File -Filter 'kerass-auto-*')) {
        if ($file.Name -cnotmatch '^(kerass-auto-\d{8}-\d{6})\.(dump|json)(\.partial)?$') { continue }
        $name, $kind, $partial = $Matches[1], $Matches[2], $Matches.ContainsKey(3)
        $base = Join-Path $Directory $name
        # El .dump se publica antes que el .json y solo tras comprobarlo: falta el último paso.
        if ($partial -and $kind -ceq 'json' -and [IO.File]::Exists("$base.dump")) { Publish-Backup $Directory $name }
        elseif ($partial) { [IO.File]::Delete($file.FullName) }
        # Al retirar una copia, el .dump se borra antes.
        elseif ($kind -ceq 'json' -and -not [IO.File]::Exists("$base.dump") -and (Read-Manifest $file.FullName)) { [IO.File]::Delete($file.FullName) }
    }
}

# Deja las siete últimas. Devuelve cuántas ha retirado.
function Remove-OldBackup {
    param([string]$Directory)
    $all = @(Get-ManagedBackup $Directory)
    $old = @($all | Select-Object -First ([Math]::Max(0, $all.Count - $script:Kept)))
    foreach ($backup in $old) { [IO.File]::Delete($backup.Dump); [IO.File]::Delete($backup.Json) }
    $old.Count
}

# La última copia propia cuya huella coincide. Solo se publican copias ya restauradas y comparadas. No necesita Docker ni crea nada.
function Get-LatestBackup {
    param([string]$Directory)
    if (-not [IO.Directory]::Exists($Directory)) { return }
    foreach ($backup in @(Get-ManagedBackup $Directory | Sort-Object Name -Descending)) {
        $time = [DateTime]::MinValue
        $good = [DateTime]::TryParseExact($backup.Name.Substring(12), 'yyyyMMdd-HHmmss', [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]'AssumeUniversal, AdjustToUniversal', [ref]$time)
        if ($good -and (Get-Sha256 $backup.Dump) -ceq $backup.Manifest.sha256) { return [pscustomobject]@{ Name = $backup.Name; Time = $time } }
    }
}

# ¿Hace ya bastante? Una fecha futura no vale: el reloj ha cambiado y no se puede saber.
function Test-Due {
    param($Time, [double]$Hours, [DateTime]$Now = [DateTime]::UtcNow)
    $null -eq $Time -or $Time -gt $Now -or ($Now - $Time).TotalHours -ge $Hours
}
# La hora de la última limpieza correcta. Un archivo aparte: el registro se renueva al crecer.
function Get-CleanTime {
    param([string]$Directory)
    $path = Join-Path $Directory 'ultima-limpieza.txt'; $time = [DateTime]::MinValue
    if ([IO.File]::Exists($path) -and [DateTime]::TryParseExact([IO.File]::ReadAllText($path).Trim(), "yyyy-MM-dd'T'HH:mm:ss'Z'", [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]'AssumeUniversal, AdjustToUniversal', [ref]$time)) { $time }
}
function Set-CleanTime { param([string]$Directory) [IO.File]::WriteAllText((Join-Path $Directory 'ultima-limpieza.txt'), [DateTime]::UtcNow.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")) }

# --- Restauración de prueba ---

# Todo lo que crea lleva esta etiqueta, propia de cada carpeta de copias: así solo se retira lo suyo.
function Get-RestoreLabel {
    param([string]$Directory)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { 'kerass.restauracion=' + [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Directory.ToLowerInvariant()))).Replace('-', '').Substring(0, 16).ToLowerInvariant() } finally { $sha.Dispose() }
}
function Remove-Restore {
    param([string]$Label)
    foreach ($id in @((Invoke-Docker @('ps', '-aq', '--filter', "label=$Label")).Output -split '\s+' | Where-Object { $_ })) { [void](Invoke-Docker @('rm', '-f', $id)) }
    foreach ($id in @((Invoke-Docker @('volume', 'ls', '-q', '--filter', "label=$Label")).Output -split '\s+' | Where-Object { $_ })) { [void](Invoke-Docker @('volume', 'rm', $id)) }
}

# Restaura en un PostgreSQL nuevo, vacío y sin red, compara y lo retira. Nunca se acerca a la base de KERASS.
function Confirm-Backup {
    param($Backup, [string]$Directory)
    $manifest = $Backup.Manifest
    if ((Get-Item -LiteralPath $Backup.Dump).Length -ne $manifest.bytes -or (Get-Sha256 $Backup.Dump) -cne $manifest.sha256) { Stop-Step 'copia_alterada' 'La copia no coincide con su huella: está cortada o alterada.' }

    $image = [regex]::Match([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'compose.yaml')), 'image: (postgres:\S+@sha256:[0-9a-f]{64})').Groups[1].Value
    $label = Get-RestoreLabel $Directory
    Remove-Restore $label
    $name = 'kerass-restauracion-' + [guid]::NewGuid().ToString('N').Substring(0, 12)
    $password = [guid]::NewGuid().ToString('N')
    try {
        if ((Invoke-Docker @('volume', 'create', '--label', $label, $name)).Exit -ne 0) { Stop-Step 'restauracion' 'No se ha podido preparar la base de prueba.' }
        $run = Invoke-Docker @('run', '-d', '--pull', 'never', '--name', $name, '--label', $label, '--network', 'none', '--user', 'postgres', '--read-only', '--cap-drop', 'ALL',
            '--security-opt', 'no-new-privileges:true', '--memory', '512m', '--cpus', '2', '--pids-limit', '100', '--log-driver', 'none', '--tmpfs', '/tmp', '--tmpfs', '/var/run/postgresql:uid=999,gid=999,mode=0775',
            '-v', "${name}:/var/lib/postgresql", '--mount', "type=bind,source=$(Join-Path $PSScriptRoot 'db\init'),target=/docker-entrypoint-initdb.d,readonly", '--mount', "type=bind,source=$($Backup.Dump),target=/copia,readonly",
            '-e', "POSTGRES_PASSWORD=$password", '-e', "KERASS_DB_OWNER_PASSWORD=$password", '-e', "KERASS_DB_API_PASSWORD=$password", '-e', "KERASS_DB_ADMIN_PASSWORD=$password",
            $image, 'postgres', '-c', 'shared_buffers=64MB', '-c', 'max_wal_size=256MB', '-c', 'fsync=off')
        if ($run.Exit -ne 0) { Stop-Step 'restauracion' 'No se ha podido arrancar la base de prueba.' }
        # Por red: mientras se crea la base solo responde por el archivo local.
        for ($try = 0; (Invoke-Docker @('exec', $name, 'pg_isready', '-q', '-h', '127.0.0.1', '-U', 'postgres', '-d', 'kerass')).Exit -ne 0; $try++) {
            if ($try -ge 120) { Stop-Step 'restauracion' 'La base de prueba no responde.' }
            Start-Sleep -Milliseconds 500
        }
        if ((Invoke-Docker @('exec', $name, 'pg_restore', '-U', 'postgres', '-d', 'kerass', '--exit-on-error', '--single-transaction', '/copia') -Seconds 3600).Exit -ne 0) { Stop-Step 'copia_danada' 'La copia no se puede restaurar.' }
        $found = @((Read-Summary $name).Content); $expected = @($manifest.content)
        $differences = @(Compare-Object $expected $found -CaseSensitive | ForEach-Object { ($_.InputObject -split '\|')[0] } | Sort-Object -Unique)
        if ($differences -ccontains 'esquema') { Stop-Step 'estructura_distinta' 'La estructura o los permisos restaurados no coinciden con el original.' }
        if ($differences.Count) { Stop-Step 'datos_distintos' 'Los datos restaurados no coinciden con el original.' }
        [pscustomobject]@{ Tables = @($found | Where-Object { $_.StartsWith('tabla|') }).Count; Rows = [long](@($found | Where-Object { $_.StartsWith('tabla|') } | ForEach-Object { [long]($_ -split '\|')[2] } | Measure-Object -Sum).Sum) }
    }
    finally { Remove-Restore $label }
}

Export-ModuleMember -Function Stop-Step, Get-StepCode, Write-KerassLog, Invoke-Docker, Get-DefaultDirectory, Get-OtherReader, Initialize-Directory, Lock-Directory, Get-FreeBytes, Confirm-Space, New-Backup, Publish-Backup, Repair-Directory, Remove-OldBackup, Get-ManagedBackup, Read-Manifest, Confirm-Backup, Get-LatestBackup, Test-Due, Get-CleanTime, Set-CleanTime
