# Puts a build in an installer: build\windows\Hover-Setup-<arch>.exe. Run build.ps1 first. Needs Inno Setup 6.
param([ValidateSet('x64', 'arm64')][string]$Arch = $(if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'arm64' } else { 'x64' }))
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path "$PSScriptRoot\..\..").Path
$work = "$root\build\windows"
. "$PSScriptRoot\sign.ps1"
$inno = "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe", "$env:ProgramFiles\Inno Setup 6\ISCC.exe", "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe" |
    Where-Object { Test-Path $_ } | Select-Object -First 1
if (!$inno) { throw 'Inno Setup 6 is not installed (https://jrsoftware.org/isdl.php)' }
$arguments = "/DArch=$Arch", "/DSource=$work\$Arch\Hover", "/DIcon=$work\$Arch\Hover.ico", "/DOutput=$work", '/Qp'
if ($env:HOVER_SIGN) { $arguments += '/DSigns', "/Shover=$($env:HOVER_SIGN.Replace('"', '$q')) `$f" }
& $inno @arguments "$PSScriptRoot\Hover.iss"
if ($LASTEXITCODE) { throw 'the installer was not made' }
$file = Get-Item "$work\Hover-Setup-$Arch.exe"
if ($env:HOVER_SIGN -and (Get-AuthenticodeSignature $file).Status -ne 'Valid') { throw 'the installer is not signed' }
Write-Output "Made $file, $([int]($file.Length / 1MB)) MB, sha256 $((Get-FileHash $file).Hash.ToLower())"
