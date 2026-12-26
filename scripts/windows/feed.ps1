# Writes build\windows\windows.json, which tells the Hover of everyone about the installers of a release: feed.ps1 -Tag v0.2.0
param([Parameter(Mandatory)][ValidatePattern('^v[0-9]+(\.[0-9]+){1,3}$')][string]$Tag)
$ErrorActionPreference = 'Stop'
$work = (Resolve-Path "$PSScriptRoot\..\..\build\windows").Path
$version = $Tag.Substring(1)
$feed = [ordered]@{ version = $version }
foreach ($arch in 'x64', 'arm64') {
    $file = Get-Item "$work\Hover-Setup-$arch.exe"
    if ((Get-AuthenticodeSignature $file).Status -ne 'Valid') { throw "$file is not signed: nobody could install it as an update" }
    if (!$file.VersionInfo.FileVersion.Trim().StartsWith($version)) { throw "$file is version $($file.VersionInfo.FileVersion), not $version" }
    $feed[$arch] = [ordered]@{
        url = "https://github.com/hcompai/hover/releases/download/$Tag/$($file.Name)"
        size = $file.Length
        sha256 = (Get-FileHash $file -Algorithm SHA256).Hash.ToLower()
    }
}
[IO.File]::WriteAllText("$work\windows.json", ($feed | ConvertTo-Json))
Write-Output "Wrote $work\windows.json for $version"
