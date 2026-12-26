# Takes the Swift libraries of another kind of processor out of the merge module that comes with Swift, and gives back their folder.
param([string]$Modules, [string]$Arch, [string]$To)
$ErrorActionPreference = 'Stop'
$module = "$Modules\rtl.shared.$(if ($Arch -eq 'x64') { 'amd64' } else { $Arch }).msm"
if (Test-Path $To) { Remove-Item -Recurse -Force $To }
New-Item -ItemType Directory -Force "$To\raw" | Out-Null
$installer = New-Object -ComObject WindowsInstaller.Installer
function Invoke-Com($object, $name, $kind, $with) { [__ComObject].InvokeMember($name, $kind, $null, $object, $with) }
$database = Invoke-Com $installer 'OpenDatabase' 'InvokeMethod' @($module, 0)
function Read-Table($query, $body) {
    $view = Invoke-Com $database 'OpenView' 'InvokeMethod' @($query)
    Invoke-Com $view 'Execute' 'InvokeMethod' $null | Out-Null
    while ($record = Invoke-Com $view 'Fetch' 'InvokeMethod' $null) { & $body $record }
    Invoke-Com $view 'Close' 'InvokeMethod' $null | Out-Null
}
$cabinet = "$To\runtime.cab"
Read-Table "SELECT ``Data`` FROM ``_Streams`` WHERE ``Name``='MergeModule.CABinet'" {
    param($record)
    $size = Invoke-Com $record 'DataSize' 'GetProperty' @(1)
    # Two bytes in each letter of the text it gives.
    $letters = (Invoke-Com $record 'ReadStream' 'InvokeMethod' @(1, $size, 3)).ToCharArray()
    $bytes = New-Object byte[] $size
    [Buffer]::BlockCopy($letters, 0, $bytes, 0, [Math]::Min($size, 2 * $letters.Length))
    [IO.File]::WriteAllBytes($cabinet, $bytes)
}
& expand.exe $cabinet '-F:*' "$To\raw" | Out-Null
if ($LASTEXITCODE) { throw "$module could not be unpacked" }
Read-Table 'SELECT `File`, `FileName` FROM `File`' {
    param($record)
    $file = Invoke-Com $record 'StringData' 'GetProperty' @(1); $name = (Invoke-Com $record 'StringData' 'GetProperty' @(2)).Split('|')[-1]
    if (Test-Path "$To\raw\$file") { Move-Item -Force "$To\raw\$file" "$To\$name" }
}
if (!(Test-Path "$To\swiftCore.dll")) { throw "no Swift libraries in $module" }
Remove-Item -Recurse "$To\raw", $cabinet
$To
