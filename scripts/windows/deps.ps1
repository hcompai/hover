# Fetches what the Windows build needs and the repository does not hold, each file at a fixed version and checked against
# the checksum written here. Usage: deps.ps1 [-Arch x64|arm64]
param([ValidateSet('x64', 'arm64')][string]$Arch = $(if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'arm64' } else { 'x64' }))
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$root = (Resolve-Path "$PSScriptRoot\..\..").Path
$cache = Join-Path $root '.windows-deps'
New-Item -ItemType Directory -Force $cache | Out-Null

function Get-Pinned($name, $url, $sha256) {
    $file = Join-Path $cache $name
    if (!(Test-Path $file) -or (Get-FileHash $file -Algorithm SHA256).Hash -ne $sha256) {
        Invoke-WebRequest -UseBasicParsing $url -OutFile $file
        if ((Get-FileHash $file -Algorithm SHA256).Hash -ne $sha256) { Remove-Item $file; throw "$name is not the expected file" }
    }
    $folder = Join-Path $cache ([IO.Path]::GetFileNameWithoutExtension($name))
    if (!(Test-Path $folder)) { Expand-Archive $file "$folder.new"; Move-Item "$folder.new" $folder }
    $folder
}

# QuickJS-ng (MIT): runs the tools Holo writes, in a process without any right (Sources/Windows/HoverSandbox).
$quickjs = Get-Pinned 'quickjs-0.19.0.zip' 'https://github.com/quickjs-ng/quickjs/releases/download/v0.19.0/quickjs-amalgam.zip' `
    '755a7a2f1c432402e31d7b7e903be09ce30d73a3be6ed4c9f219e1c0621946c7'
$to = "$root\Sources\Windows\HoverSandbox\quickjs"
New-Item -ItemType Directory -Force $to | Out-Null
Copy-Item "$quickjs\quickjs-amalgam.c", "$quickjs\quickjs.h" $to

# ONNX Runtime (MIT): runs the voice model on this PC.
$onnxHashes = @{
    x64   = 'aaa1d04fcf86bd31e84b90bc0cbde80e632bd0720dcc5d8ba05c4fe45c09d127'
    arm64 = '5eacf4eb3bee0cc99e280ddef563c90c561de61b1e08809fe648922326e3ce50'
}
$onnx = Get-Pinned "onnxruntime-win-$Arch-1.32.0.zip" "https://github.com/microsoft/onnxruntime/releases/download/v1.32.0/onnxruntime-win-$Arch-1.32.0.zip" $onnxHashes[$Arch]
$onnx = "$onnx\onnxruntime-win-$Arch-1.32.0"
$to = "$root\Sources\Windows\CHoverWin\onnxruntime"
New-Item -ItemType Directory -Force $to | Out-Null
Copy-Item "$onnx\include\onnxruntime_*c_api.h", "$onnx\include\onnxruntime_error_code.h" $to
$bin = "$cache\bin-$Arch"
New-Item -ItemType Directory -Force $bin | Out-Null
Copy-Item "$onnx\lib\onnxruntime.dll" $bin
Copy-Item "$onnx\LICENSE", "$onnx\ThirdPartyNotices.txt" $bin
Write-Output "Windows dependencies are ready ($Arch)"
