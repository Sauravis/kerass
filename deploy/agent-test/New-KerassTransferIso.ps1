#Requires -Version 5.1
<#
.SYNOPSIS
    Crea una ISO para probar el agente en la máquina virtual del laboratorio, sin red: diagnóstico, alta y envío.
.DESCRIPTION
    Contiene el agente completo con sus pruebas, los tres informes ficticios de contracts\examples, la prueba sin red
    y SHA256SUMS.txt, con la huella de cada archivo.

    La lista sale del commit indicado, así que un módulo nuevo no puede olvidarse. Lo que esté en la carpeta de trabajo
    sin commit no se incluye. Si aparece un archivo que no se espera o algo con forma de secreto, se detiene.
    No usa la red, no necesita permisos de administrador y no toca Hyper-V: la ISO se conecta después a mano.
.PARAMETER Commit
    Commit del que salen los archivos.
.PARAMETER OutputDirectory
    Carpeta nueva en la que se crea la ISO. Debe estar fuera del repositorio.
.PARAMETER CheckOnly
    Hace todas las comprobaciones en una carpeta temporal, muestra el contenido previsto y termina sin crear la ISO.
.EXAMPLE
    .\deploy\agent-test\New-KerassTransferIso.ps1 -Commit <commit> -CheckOnly
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][ValidatePattern('\A[0-9a-f]{7,40}\z')][string]$Commit,
    [string]$OutputDirectory = (Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'KERASS9-iso'),
    [switch]$CheckOnly
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$repository = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
# La prueba va en la raíz de la ISO.
$test = 'Test-KerassEnrollmentOffline.ps1'
# Todo lo que puede viajar. Un archivo del commit que no encaje aquí detiene el proceso: hay que decidirlo a mano.
$allowed = '\A(agent/[A-Za-z]+-Kerass[A-Za-z]+\.ps1|agent/src/Kerass\.[A-Za-z]+\.psm1|agent/config/agent\.config\.json|' +
    'agent/tests/([A-Za-z]+\.Tests|ContractHelper|Invoke-KerassTests)\.ps1|contracts/examples/report-(ok|problems|collection-errors)\.json|' +
    "deploy/agent-test/$([regex]::Escape($test)))\z"
# Credenciales y códigos de KERASS, cifrados con DPAPI, claves privadas y rutas de una cuenta de Windows.
# 'alguien' y 'ana' son los nombres inventados que usan las pruebas de privacidad del agente.
$secrets = 'kerass_(agent|enroll)_[A-Za-z0-9_-]{43}|01000000d08c9ddf[0-9a-f]{100}|-----BEGIN [A-Z ]*PRIVATE KEY|[A-Za-z]:\\Users\\(?!(alguien|ana)\b)[A-Za-z0-9]'

if ($CheckOnly) {
    $OutputDirectory = Join-Path ([IO.Path]::GetTempPath()) "kerass-iso-$([guid]::NewGuid().ToString('N'))"
}
# Si una comprobación falla, tampoco deja la carpeta temporal.
trap { if ($CheckOnly -and [IO.Directory]::Exists($OutputDirectory)) { [IO.Directory]::Delete($OutputDirectory, $true) }; break }
if ([IO.Path]::GetFullPath($OutputDirectory).StartsWith($repository, [StringComparison]::OrdinalIgnoreCase)) { throw 'La ISO no se crea dentro del repositorio.' }
if (Test-Path -LiteralPath $OutputDirectory) { throw "Ya existe $OutputDirectory. No se sobrescribe nada." }
$full = & git -C $repository rev-parse --verify "$Commit^{commit}"
if ($LASTEXITCODE -ne 0) { throw 'No se encuentra ese commit.' }
$files = @(& git -C $repository ls-tree -r --name-only $full -- agent contracts/examples "deploy/agent-test/$test")
if ($LASTEXITCODE -ne 0) { throw 'Git no ha podido listar los archivos.' }
$unexpected = @($files | Where-Object { $_ -cnotmatch $allowed })
if ($unexpected.Count -gt 0) { throw "Hay archivos que no se esperan en la ISO: $($unexpected -join ', ')" }
if ($files -cnotcontains "deploy/agent-test/$test" -or @($files | Where-Object { $_ -like 'contracts/examples/*' }).Count -ne 3) { throw 'En ese commit faltan la prueba sin red o los ejemplos.' }
# Un script que cargue un módulo ausente fallaría ya en la máquina virtual.
foreach ($name in 'Invoke-KerassAgent', 'Register-KerassAgent', 'Send-KerassReport') { if ($files -cnotcontains "agent/$name.ps1") { throw "En ese commit falta $name.ps1." } }

$content = Join-Path $OutputDirectory 'contenido'
[void][IO.Directory]::CreateDirectory($content)
$sums = @()
function Add-Sum { param([string]$Name) $script:sums += '{0}  {1}' -f (Get-FileHash -LiteralPath (Join-Path $content $Name) -Algorithm SHA256).Hash.ToLowerInvariant(), $Name }

# Un zip de Git, sin convertir los finales de línea: así cada archivo es idéntico al del commit.
$zip = Join-Path $OutputDirectory 'agente.zip'
& git -C $repository -c core.autocrlf=false -c core.eol=lf archive --format=zip --output=$zip $full -- $files
if ($LASTEXITCODE -ne 0) { throw 'Git no ha podido extraer los archivos.' }
Expand-Archive -LiteralPath $zip -DestinationPath $content
[IO.File]::Delete($zip)
foreach ($name in $files) {
    $expected = & git -C $repository rev-parse "${full}:$name"
    $actual = & git -C $repository hash-object --no-filters (Join-Path $content $name)
    if ($expected -cne $actual) { throw "$name no coincide con el commit." }
    # Se dice en qué archivo está, nunca qué se ha encontrado.
    if ([IO.File]::ReadAllText((Join-Path $content $name)) -match $secrets) { throw "$name contiene algo con forma de secreto o de ruta personal." }
}
foreach ($example in Get-ChildItem (Join-Path $content 'contracts/examples')) {
    if (([IO.File]::ReadAllText($example.FullName) | ConvertFrom-Json).agent.installation_id -cne '11111111-1111-4111-8111-111111111111') { throw "$($example.Name) no es uno de los ejemplos ficticios." }
}
[IO.File]::Move((Join-Path $content "deploy/agent-test/$test"), (Join-Path $content $test))
[IO.Directory]::Delete((Join-Path $content 'deploy'), $true)
$names = @($files | Where-Object { $_ -notlike 'deploy/*' }) + $test
foreach ($name in $names) { Add-Sum $name }
[IO.File]::WriteAllText((Join-Path $content 'SHA256SUMS.txt'), ($sums -join "`r`n") + "`r`n")
if (@(Get-ChildItem $content -Recurse -File).Count -ne $names.Count + 1) { throw 'Hay archivos de más.' }

if ($CheckOnly) {
    Write-Host "Contenido previsto, del commit $full`: $($names.Count + 1) archivos con SHA256SUMS.txt. No se ha creado la ISO."
    $sums | ForEach-Object { Write-Host "  $_" }
    [IO.Directory]::Delete($OutputDirectory, $true)
    return
}

# IMAPI2 viene con Windows. Entrega la imagen como un flujo COM, que PowerShell no sabe copiar a un archivo por sí solo.
Add-Type -TypeDefinition @'
using System; using System.IO; using System.Runtime.InteropServices; using System.Runtime.InteropServices.ComTypes;
public static class KerassIso {
    public static void Save(object source, string path, int blockSize, int blocks) {
        var stream = (IStream)source; var buffer = new byte[blockSize]; IntPtr count = Marshal.AllocHGlobal(4);
        try { using (var file = new FileStream(path, FileMode.CreateNew)) {
            for (int i = 0; i < blocks; i++) { stream.Read(buffer, blockSize, count); file.Write(buffer, 0, Marshal.ReadInt32(count)); }
        } } finally { Marshal.FreeHGlobal(count); }
    }
}
'@
$iso = Join-Path $OutputDirectory "KERASS9-$($full.Substring(0, 7)).iso"
$image = New-Object -ComObject IMAPI2FS.MsftFileSystemImage
$image.FileSystemsToCreate = 3   # ISO 9660 con Joliet, para conservar los nombres largos.
$image.VolumeName = 'KERASS9'
$image.Root.AddTree($content, $false)
$result = $image.CreateResultImage()
[KerassIso]::Save($result.ImageStream, $iso, $result.BlockSize, $result.TotalBlocks)

Write-Host "ISO creada: $iso ($([int]((Get-Item $iso).Length / 1KB)) KiB)"
Write-Host "Commit: $full"
Write-Host "SHA-256 de SHA256SUMS.txt: $((Get-FileHash (Join-Path $content 'SHA256SUMS.txt') -Algorithm SHA256).Hash)"
$sums | ForEach-Object { Write-Host "  $_" }
