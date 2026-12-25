#Requires -Version 5.1
<#
.SYNOPSIS
    Comprueba que la configuración de Docker no expone KERASS ni pierde sus restricciones.
.DESCRIPTION
    Solo lee los archivos de Compose: no arranca, crea ni detiene nada, y no abre deploy\.env.
    Comprueba lo que está escrito, no los contenedores que ya existan ni el cortafuegos de Windows.

    Las reglas valen para todos los servicios: uno nuevo que no las cumpla hace fallar la comprobación.
    Termina con código 0 si todo es correcto y 1 si algo no lo es.
.PARAMETER SelfTest
    Además, introduce defectos en copias temporales y comprueba que cada uno se detecta.
#>
[CmdletBinding()]
param([switch]$SelfTest)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

# Compose escribe la configuración ya combinada. Las contraseñas quedan como ${NOMBRE}, sin sustituir, y con un
# archivo de variables vacío no busca deploy\.env.
function Read-Configuration {
    param([string[]]$File, [string]$EmptyFile)
    $arguments = @('compose', '--project-directory', $PSScriptRoot, '--env-file', $EmptyFile, '--profile', '*')
    foreach ($one in $File) { $arguments += '-f', $one }
    $text = & docker @arguments config --no-interpolate --no-path-resolution --no-env-resolution --format json
    if ($LASTEXITCODE -ne 0) { throw 'Docker Compose no ha podido leer la configuración.' }
    ($text -join "`n") | ConvertFrom-Json
}

# Un campo que puede no existir. Las listas se devuelven elemento a elemento: hay que recogerlas con @().
function Get-Value {
    param($Object, [string]$Name)
    if ($null -ne $Object -and $Object.PSObject.Properties[$Name]) { $Object.$Name }
}
# Las variables de un servicio. Al combinar dos archivos, Compose las escribe como una lista de "NOMBRE=valor".
function Get-Environment {
    param($Service)
    $variables = @{}
    $environment = Get-Value $Service 'environment'
    if ($environment -is [string] -or $environment -is [array]) { foreach ($line in @($environment)) { $key, $value = $line -split '=', 2; $variables[$key] = [string]$value } }
    elseif ($null -ne $environment) { foreach ($one in $environment.PSObject.Properties) { $variables[$one.Name] = [string]$one.Value } }
    $variables
}
function Get-Name { param($Object) if ($null -ne $Object) { @($Object.PSObject.Properties | ForEach-Object { $_.Name } | Sort-Object) } }

# Devuelve un texto por cada problema.
function Get-Problem {
    param($Configuration, [switch]$Itsm)

    # A qué redes se conecta cada servicio. Uno que no esté aquí es un problema: hay que decidir sus redes a propósito.
    $networks = @{
        'api' = 'data default'; 'certificate' = 'none'; 'db' = 'data'; 'migrate' = 'data'; 'admin' = 'data'
        'tests' = 'test'; 'tests-db' = 'test'; 'tests-migrate' = 'test'
    }
    $internal = 'data', 'test'
    # Lo único del equipo que ven los contenedores, siempre en solo lectura.
    $folders = './db', './db/init', '../contracts'
    if ($Itsm) {
        $networks['api'] = 'data default itsm'
        $networks['itsm-proxy'] = 'enlace itsm'; $networks['itsm-certificate'] = 'none'; $networks['itsm-check'] = 'itsm'
        $internal += 'itsm', 'enlace'
        $folders += './itsm/nginx.conf', './itsm/create-certificate.sh'
    }

    foreach ($name in $internal) {
        if ((Get-Value (Get-Value $Configuration.networks $name) 'internal') -ne $true) { "La red $name no es interna." }
    }
    foreach ($name in $networks.Keys) { if ((Get-Name $Configuration.services) -cnotcontains $name) { "Falta el servicio $name." } }

    foreach ($entry in $Configuration.services.PSObject.Properties) {
        $name = $entry.Name; $service = $entry.Value

        # Puertos
        $ports = @(Get-Value $service 'ports')
        if ($name -ceq 'api') {
            $shown = @($ports | ForEach-Object { '{0}:{1}:{2}/{3}' -f (Get-Value $_ 'host_ip'), (Get-Value $_ 'published'), (Get-Value $_ 'target'), (Get-Value $_ 'protocol') }) -join ' '
            if ($shown -cne '127.0.0.1:5443:8443/tcp') { "api: debe publicar solo 127.0.0.1:5443, y publica '$shown'." }
        }
        elseif ($ports.Count) { "${name}: publica un puerto." }

        # Redes
        $mode = Get-Value $service 'network_mode'
        $used = if ($mode) { $mode } else { (Get-Name (Get-Value $service 'networks')) -join ' ' }
        if (-not $networks.ContainsKey($name)) { "${name}: servicio no previsto." }
        elseif ($used -cne $networks[$name]) { "${name}: usa las redes '$used', y se esperaba '$($networks[$name])'." }

        # Permisos
        if (@(Get-Value $service 'cap_drop') -cnotcontains 'ALL') { "${name}: conserva permisos especiales de Linux." }
        $added = @(Get-Value $service 'cap_add') -join ' '
        if ($added -and -not ($name -ceq 'itsm-certificate' -and $added -ceq 'CHOWN')) { "${name}: añade permisos especiales de Linux." }
        if (@(Get-Value $service 'security_opt') -join ' ' -cne 'no-new-privileges:true') { "${name}: puede obtener más permisos o desactiva una protección." }
        foreach ($field in 'privileged', 'devices', 'device_cgroup_rules', 'pid', 'ipc', 'uts', 'userns_mode', 'cgroup', 'group_add', 'volumes_from', 'extra_hosts', 'use_api_socket', 'env_file') {
            if (Get-Value $service $field) { "${name}: usa '$field'." }
        }
        if ((Get-Value $service 'user') -match '^(root|0)(:|$)' -and $name -cne 'itsm-certificate') { "${name}: se ejecuta como administrador." }
        # Solo la base y la API vuelven tras una avería. "migrate" nunca: aplicaría migraciones sin que nadie lo pida.
        $restart = Get-Value $service 'restart'
        if ('api', 'db' -ccontains $name) { if ($restart -cne 'unless-stopped') { "${name}: no vuelve tras una avería, o vuelve aunque se detenga a mano." } }
        elseif (@($null, 'no') -cnotcontains $restart) { "${name}: arranca solo." }
        if (-not (Get-Value $service 'mem_limit')) { "${name}: sin límite de memoria." }
        # El contenedor de las pruebas compila y ejecuta en su propia copia: es desechable y no tiene estos tres límites.
        if ($name -cne 'tests') {
            if ((Get-Value $service 'read_only') -ne $true) { "${name}: puede modificar su propio contenedor." }
            if (-not (Get-Value $service 'pids_limit')) { "${name}: sin límite de procesos." }
            if (-not (Get-Value $service 'cpus')) { "${name}: sin límite de procesador." }
        }

        # Carpetas del equipo y clave privada del certificado
        foreach ($volume in @(Get-Value $service 'volumes')) {
            $source = Get-Value $volume 'source'; $readOnly = (Get-Value $volume 'read_only') -eq $true
            if ((Get-Value $volume 'type') -cne 'volume' -and -not ($folders -ccontains $source -and $readOnly)) { "${name}: accede a una carpeta no prevista o puede modificarla." }
            if ($source -ceq 'certificates' -and $name -cne 'certificate' -and -not ($name -ceq 'api' -and $readOnly)) { "${name}: accede a la clave del certificado." }
            if ($source -ceq 'database' -and $name -cne 'db') { "${name}: accede a los archivos de la base de datos." }
        }

        # Una contraseña escrita aquí acabaría en Git. Las de la base de pruebas son ficticias.
        if ($name -cnotlike 'tests*') {
            $variables = Get-Environment $service
            foreach ($key in $variables.Keys) {
                # Solo vale ${NOMBRE:-}, que la deja vacía si falta, o ${NOMBRE:?aviso}, que detiene Compose.
                $written = $key -match 'PASSWORD$' -and $variables[$key] -notmatch '^\$\{\w+:(-|\?[^}]*)\}$'
                if ($written -or $variables[$key] -match 'Password=(?!\$\{\w+:-\}(;|$))') { "${name}: contraseña escrita en $key." }
            }
        }
    }

    $variables = Get-Environment (Get-Value $Configuration.services 'api')
    if ($variables['ASPNETCORE_HTTP_PORTS'] -cne '' -or $variables['ASPNETCORE_HTTPS_PORTS'] -cne '8443' -or $variables['ASPNETCORE_URLS']) { 'api: debe atender solo HTTPS, en el 8443.' }
}

# Cada defecto cambia un texto de compose.yaml, o del archivo que se indique, y debe causar un problema que contenga lo previsto.
$defects = @(
    @('puerto en todas las direcciones', '"127.0.0.1:5443:8443"', '"5443:8443"', 'api: debe publicar solo'),
    @('puerto en 0.0.0.0', '"127.0.0.1:5443:8443"', '"0.0.0.0:5443:8443"', 'api: debe publicar solo'),
    @('segundo puerto en la API', '      - "127.0.0.1:5443:8443"', "      - `"127.0.0.1:5443:8443`"`n      - `"127.0.0.1:5080:8080`"", 'api: debe publicar solo'),
    @('puerto de PostgreSQL', "  db:`n    <<: *database", "  db:`n    <<: *database`n    ports: ['127.0.0.1:5432:5432']", 'db: publica un puerto'),
    @('PostgreSQL en la red del equipo', "    networks:`n      - data`n    volumes:`n      - database:", "    network_mode: host`n    volumes:`n      - database:", 'db: usa las redes'),
    @('PostgreSQL en otra red', "    networks:`n      - data`n    volumes:`n      - database:", "    networks:`n      - data`n      - default`n    volumes:`n      - database:", 'db: usa las redes'),
    @('red de datos con salida', "  data:`n    internal: true", "  data:`n    internal: false", 'La red data no es interna'),
    @('HTTP activado', 'ASPNETCORE_HTTP_PORTS: ""', 'ASPNETCORE_HTTP_PORTS: "8080"', 'solo HTTPS'),
    @('API con privilegios', "    image: kerass-api:dev", "    image: kerass-api:dev`n    privileged: true", "api: usa 'privileged'"),
    @('API como administrador', "    image: kerass-api:dev", "    image: kerass-api:dev`n    user: root", 'api: se ejecuta como administrador'),
    @('API con permisos de Linux', "    cap_drop:`n      - ALL                #", "    cap_add:`n      - NET_ADMIN          #", 'api: conserva permisos'),
    @('API modificable', 'read_only: true        #', 'read_only: false       #', 'api: puede modificar su propio'),
    @('API que vuelve aunque se detenga', "tickets en pausa.`n    restart: unless-stopped", "tickets en pausa.`n    restart: always", 'api: no vuelve tras una avería'),
    @('PostgreSQL que no vuelve', "    <<: *database`n    restart: unless-stopped", "    <<: *database", 'db: no vuelve tras una avería'),
    @('migraciones que arrancan solas', "  migrate:`n    <<: *postgres", "  migrate:`n    <<: *postgres`n    restart: unless-stopped", 'migrate: arranca solo'),
    @('PostgreSQL sin protección de permisos', "    - no-new-privileges:true`n  mem_limit", "    - no-new-privileges:false`n  mem_limit", 'db: puede obtener más permisos'),
    @('PostgreSQL sin límite de memoria', "  mem_limit: 256m`n  cpus: 1.0`n  pids_limit: 100`n  logging", "  cpus: 1.0`n  pids_limit: 100`n  logging", 'db: sin límite de memoria'),
    @('acceso a Docker', '      - certificates:/certificates:ro', "      - certificates:/certificates:ro`n      - /var/run/docker.sock:/var/run/docker.sock", 'api: accede a una carpeta no prevista'),
    @('certificado modificable por la API', 'certificates:/certificates:ro', 'certificates:/certificates', 'api: accede a la clave'),
    @('contraseña escrita', 'POSTGRES_PASSWORD: ${KERASS_DB_SUPERUSER_PASSWORD:-}', 'POSTGRES_PASSWORD: inventada', 'db: contraseña escrita'),
    @('contraseña por defecto', 'Password=${KERASS_DB_API_PASSWORD:-}', 'Password=${KERASS_DB_API_PASSWORD:-inventada}', 'api: contraseña'),
    @('servicio nuevo sin revisar', "services:`n", "services:`n  otro:`n    image: kerass-api:dev`n", 'otro: servicio no previsto'),
    @('puerto del proxy de LEVIAIR', "  itsm-proxy:`n    <<: *hardened", "  itsm-proxy:`n    <<: *hardened`n    ports: ['8443:8443']", 'itsm-proxy: publica un puerto', 'compose.itsm.yaml'),
    @('red de LEVIAIR con salida', "  itsm:`n    internal: true", "  itsm:`n    internal: false", 'La red itsm no es interna', 'compose.itsm.yaml')
)

$base = Join-Path $PSScriptRoot 'compose.yaml'
$folder = Join-Path ([IO.Path]::GetTempPath()) ('kerass-' + [guid]::NewGuid())
[void][IO.Directory]::CreateDirectory($folder)
$failed = 0
try {
    $empty = Join-Path $folder 'vacio.env'; [IO.File]::WriteAllText($empty, '')

    $sets = @(@{ Name = 'compose.yaml'; File = @($base); Itsm = $false }, @{ Name = 'compose.yaml con compose.itsm.yaml'; File = @($base, (Join-Path $PSScriptRoot 'compose.itsm.yaml')); Itsm = $true })
    foreach ($set in $sets) {
        $problems = @(Get-Problem (Read-Configuration $set.File $empty) -Itsm:$set.Itsm)
        if ($problems.Count) { $failed++; Write-Host "[MAL]  $($set.Name)"; $problems | ForEach-Object { Write-Host "       $_" } }
        else { Write-Host "[BIEN] $($set.Name)" }
    }
    # Docker Compose añadiría este archivo sin pedírselo.
    if (@(Get-ChildItem -Path (Join-Path $PSScriptRoot '*') -Include 'compose.override.y*ml', 'docker-compose*.y*ml').Count) { $failed++; Write-Host '[MAL]  Hay un archivo de Compose que se aplicaría solo.' }

    if ($SelfTest) {
        $copy = Join-Path $folder 'compose.yaml'
        foreach ($defect in $defects) {
            $name, $old, $new, $expected, $other = $defect
            $original = [IO.File]::ReadAllText($(if ($other) { Join-Path $PSScriptRoot $other } else { $base })).Replace("`r`n", "`n")
            $at = $original.IndexOf($old, [StringComparison]::Ordinal)
            if ($at -lt 0) { $failed++; Write-Host "[MAL]  Defecto sin aplicar, ha cambiado el texto: $name"; continue }
            [IO.File]::WriteAllText($copy, $original.Remove($at, $old.Length).Insert($at, $new))
            $files = if ($other) { $base, $copy } else { , $copy }
            $problems = @(Get-Problem (Read-Configuration $files $empty) -Itsm:([bool]$other))
            if (@($problems | Where-Object { $_.Contains($expected) }).Count) { Write-Host "[BIEN] Detecta: $name" }
            else { $failed++; Write-Host "[MAL]  No detecta: $name"; $problems | ForEach-Object { Write-Host "       $_" } }
        }
    }
}
finally { [IO.Directory]::Delete($folder, $true) }

if ($failed) { Write-Host "$failed comprobaciones han fallado."; exit 1 }
Write-Host 'Todo correcto.'
exit 0
