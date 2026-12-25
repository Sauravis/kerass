#Requires -Version 5.1
<#
.SYNOPSIS
    Crea una ISO con lo mínimo para probar el alta en la máquina virtual del laboratorio, sin red.
.DESCRIPTION
    Todos los archivos salen del commit indicado, no de la carpeta de trabajo, y se comprueban uno a uno.
    No usa la red, no necesita permisos de administrador y no toca Hyper-V: la ISO se conecta después a mano.
.PARAMETER Commit
    Commit del que salen los archivos.
.PARAMETER OutputDirectory
    Carpeta nueva en la que se crea la ISO. Debe estar fuera del repositorio.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][ValidatePattern('\A[0-9a-f]{7,40}\z')][string]$Commit,
    [string]$OutputDirectory = (Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'KERASS-iso')
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$repository = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
# Lo único que se transfiere. Kerass.Report crea el identificador de la instalación. La prueba va en la raíz de la ISO.
$test = 'Test-KerassEnrollmentOffline.ps1'
$files = 'agent/Register-KerassAgent.ps1', 'agent/src/Kerass.Server.psm1', 'agent/src/Kerass.Report.psm1', 'agent/tests/Server.Tests.ps1', "deploy/agent-test/$test"

if ([IO.Path]::GetFullPath($OutputDirectory).StartsWith($repository, [StringComparison]::OrdinalIgnoreCase)) { throw 'La ISO no se crea dentro del repositorio.' }
if (Test-Path -LiteralPath $OutputDirectory) { throw "Ya existe $OutputDirectory. No se sobrescribe nada." }
$full = & git -C $repository rev-parse --verify "$Commit^{commit}"
if ($LASTEXITCODE -ne 0) { throw 'No se encuentra ese commit.' }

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
}
[IO.File]::Move((Join-Path $content "deploy/agent-test/$test"), (Join-Path $content $test))
[IO.Directory]::Delete((Join-Path $content 'deploy'), $true)
$names = @($files | Where-Object { $_ -like 'agent/*' }) + $test
foreach ($name in $names) { Add-Sum $name }
[IO.File]::WriteAllText((Join-Path $content 'SHA256SUMS.txt'), ($sums -join "`r`n") + "`r`n")
if (@(Get-ChildItem $content -Recurse -File).Count -ne $names.Count + 1) { throw 'Hay archivos de más.' }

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
$iso = Join-Path $OutputDirectory "kerass-4d-$($full.Substring(0, 7)).iso"
$image = New-Object -ComObject IMAPI2FS.MsftFileSystemImage
$image.FileSystemsToCreate = 3   # ISO 9660 con Joliet, para conservar los nombres largos.
$image.VolumeName = 'KERASS4D'
$image.Root.AddTree($content, $false)
$result = $image.CreateResultImage()
[KerassIso]::Save($result.ImageStream, $iso, $result.BlockSize, $result.TotalBlocks)

Write-Host "ISO creada: $iso ($([int]((Get-Item $iso).Length / 1KB)) KiB)"
Write-Host "Commit: $full"
Write-Host "SHA-256 de SHA256SUMS.txt: $((Get-FileHash (Join-Path $content 'SHA256SUMS.txt') -Algorithm SHA256).Hash)"
$sums | ForEach-Object { Write-Host "  $_" }
