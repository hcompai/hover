# Builds Hover for Windows in build\windows\<arch>\Hover, ready to run or to be put in an installer (installer.ps1).
#   build.ps1 [-Arch x64|arm64] [-Config release|debug]
# HOVER_SIGN: the command that signs a file, given last, such as `signtool sign /fd SHA256 /tr URL /td SHA256 /sha1 THUMBPRINT`.
# Without it nothing is signed, and the build never replaces itself with an update.
param(
    [ValidateSet('x64', 'arm64')][string]$Arch = $(if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'arm64' } else { 'x64' }),
    [ValidateSet('release', 'debug')][string]$Config = 'release')
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path "$PSScriptRoot\..\..").Path
$machine = if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'arm64' } else { 'x64' }
$work = "$root\build\windows\$Arch"
$out = "$work\Hover"
. "$PSScriptRoot\sign.ps1"
& "$PSScriptRoot\deps.ps1" -Arch $Arch

# The same version as on the Mac, from the only place that says it.
$version = [regex]::Match((Get-Content -Raw "$root\scripts\build.sh"), 'CFBundleShortVersionString</key><string>([0-9.]+) ').Groups[1].Value
if (!$version) { throw 'no version in scripts\build.sh' }
$numbers = ("$version.0.0.0".Split('.')[0..3]) -join ','

# The icon at every size Windows asks for, from the picture of the app.
New-Item -ItemType Directory -Force $work | Out-Null
Add-Type -AssemblyName System.Drawing
$picture = [Drawing.Image]::FromFile("$root\Resources\HoverIcon.png")
$sizes = 16, 20, 24, 32, 40, 48, 64, 128, 256
$images = foreach ($size in $sizes) {
    $small = New-Object Drawing.Bitmap $size, $size
    $g = [Drawing.Graphics]::FromImage($small)
    $g.InterpolationMode = 'HighQualityBicubic'; $g.PixelOffsetMode = 'HighQuality'
    $g.DrawImage($picture, 0, 0, $size, $size); $g.Dispose()
    $bytes = New-Object IO.MemoryStream; $small.Save($bytes, [Drawing.Imaging.ImageFormat]::Png); $small.Dispose()
    , $bytes.ToArray()
}
$picture.Dispose()
$ico = New-Object IO.BinaryWriter ([IO.File]::Create("$work\Hover.ico"))
$ico.Write([uint16]0); $ico.Write([uint16]1); $ico.Write([uint16]$sizes.Count)
$at = 6 + 16 * $sizes.Count
for ($i = 0; $i -lt $sizes.Count; $i++) {
    $side = [byte]($sizes[$i] % 256)
    $ico.Write($side); $ico.Write($side); $ico.Write([uint16]0); $ico.Write([uint16]1); $ico.Write([uint16]32)
    $ico.Write([uint32]$images[$i].Length); $ico.Write([uint32]$at); $at += $images[$i].Length
}
foreach ($image in $images) { $ico.Write([byte[]]$image) }
$ico.Close()

@"
1 ICON "Hover.ico"
1 24 "$($PSScriptRoot.Replace('\', '\\'))\\Hover.manifest"
1 VERSIONINFO
FILEVERSION $numbers
PRODUCTVERSION $numbers
FILEOS 0x40004
FILETYPE 1
{
  BLOCK "StringFileInfo" { BLOCK "040904B0" {
    VALUE "CompanyName", "H Company"
    VALUE "FileDescription", "Hover"
    VALUE "FileVersion", "$version"
    VALUE "ProductName", "Hover"
    VALUE "ProductVersion", "$version"
    VALUE "LegalCopyright", "H Company, MIT License"
  } }
  BLOCK "VarFileInfo" { VALUE "Translation", 0x409, 1200 }
}
"@ | Set-Content -Encoding ascii "$work\Hover.rc"
$rc = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin\*\$machine\rc.exe" | Sort-Object { [version]$_.Directory.Parent.Name } | Select-Object -Last 1
Push-Location $work
& $rc.FullName /nologo /fo Hover.res Hover.rc
Pop-Location
if ($LASTEXITCODE) { throw 'the resources were not compiled' }

$triple = if ($Arch -eq 'arm64') { 'aarch64-unknown-windows-msvc' } else { 'x86_64-unknown-windows-msvc' }
$scratch = "$work\swift"
# No console window, and libraries that Windows may place anywhere in memory.
$link = "$work\Hover.res", '/MANIFEST:NO', '/SUBSYSTEM:WINDOWS', '/ENTRY:mainCRTStartup', '/DYNAMICBASE', '/HIGHENTROPYVA', '/NXCOMPAT'
$flags = @('build', '-c', $Config, '--product', 'Hover', '--triple', $triple, '--scratch-path', $scratch) + ($link | ForEach-Object { '-Xlinker', $_ })
# The build does not see that only the version or the icon changed.
if (Test-Path $scratch) { Get-ChildItem $scratch -Recurse -Include Hover.exe, HoverSandbox.exe | Remove-Item -Force }
Push-Location $root
& swift @flags
$failed = $LASTEXITCODE
$bin = (& swift @flags --show-bin-path | Select-Object -Last 1)
Pop-Location
if ($failed) { throw 'the build failed' }
if ((Get-Item "$bin\Hover.exe").VersionInfo.FileVersion -ne $version) { throw "Hover.exe is not version $version" }

if (Test-Path $out) { Remove-Item -Recurse -Force $out }
New-Item -ItemType Directory $out | Out-Null
Copy-Item "$bin\Hover.exe", "$bin\HoverSandbox.exe" $out
Copy-Item "$root\.windows-deps\bin-$Arch\onnxruntime.dll" $out
Copy-Item -Recurse "$root\Resources\Fonts", "$root\Resources\Legal", "$root\Resources\SileroVAD.mlmodelc", "$root\Resources\HoverIcon.png" $out
New-Item -ItemType Directory "$out\Licenses" | Out-Null
Copy-Item "$root\LICENSE", "$root\THIRD_PARTY_NOTICES.md" "$out\Licenses"
Copy-Item "$root\.windows-deps\bin-$Arch\LICENSE" "$out\Licenses\ONNX Runtime.txt"
Copy-Item "$root\.windows-deps\bin-$Arch\ThirdPartyNotices.txt" "$out\Licenses\ONNX Runtime notices.txt"

# Swift's libraries and Microsoft's, only those that are used.
$swift = Split-Path (Split-Path (Split-Path (Split-Path (Split-Path (Get-Command swift).Source))))
$release = (Get-ChildItem "$swift\Runtimes" | Sort-Object { [version]$_.Name } | Select-Object -Last 1).Name
$runtime = if ($Arch -eq $machine) { "$swift\Runtimes\$release\usr\bin" } else { & "$PSScriptRoot\runtime.ps1" "$swift\Redistributables\$release" $Arch "$work\runtime" }
$studio = & "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" -latest -products * -property installationPath
$dumpbin = Get-ChildItem "$studio\VC\Tools\MSVC\*\bin\Host$machine\$machine\dumpbin.exe" | Select-Object -Last 1
$crt = Get-ChildItem "$studio\VC\Redist\MSVC\*\$Arch\Microsoft.VC*.CRT" | Select-Object -Last 1
$left = [Collections.Queue]@("$out\Hover.exe", "$out\HoverSandbox.exe", "$out\onnxruntime.dll")
while ($left.Count) {
    foreach ($line in & $dumpbin.FullName /nologo /dependents $left.Dequeue()) {
        $name = $line.Trim()
        if ($name -notmatch '^[\w.+-]+\.dll$' -or (Test-Path "$out\$name")) { continue }
        $found = "$($crt.FullName)\$name", "$runtime\$name" | Where-Object { Test-Path $_ } | Select-Object -First 1
        if ($found) { Copy-Item $found $out; $left.Enqueue("$out\$name") }
        elseif (!(Test-Path "$env:SystemRoot\System32\$name") -and $name -notmatch '^(api|ext)-ms-') { throw "$name is in neither Swift, Visual C++ nor Windows" }
    }
}

# Libraries that have a signature of their own keep it.
Get-ChildItem $out -File | Where-Object { $_.Extension -in '.exe', '.dll' -and (Get-AuthenticodeSignature $_.FullName).Status -ne 'Valid' } | ForEach-Object { Add-Signature $_.FullName }
$size = [int]((Get-ChildItem $out -Recurse -File | Measure-Object Length -Sum).Sum / 1MB)
Write-Output "Built $out, version $version, $size MB$(if (!$env:HOVER_SIGN) { ', not signed' })"
