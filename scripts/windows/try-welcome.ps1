# Opens a debug build for the first time and takes pictures of its welcome page.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type @"
using System; using System.Runtime.InteropServices;
public static class U {
  [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr c);
  [DllImport("user32.dll")] public static extern int GetSystemMetrics(int i);
}
"@
[U]::SetProcessDpiAwarenessContext([IntPtr](-4)) | Out-Null
$exe = "$PWD\build\windows\x64\Hover\Hover.exe"; $shots = "$PWD\shots"; New-Item -ItemType Directory -Force $shots | Out-Null
$env:HOVER_SEEN = '1'
$app = Start-Process $exe -PassThru
Start-Sleep 4
foreach ($t in 1..12) {
    Start-Sleep -Milliseconds 600
    $b = New-Object Drawing.Bitmap ([U]::GetSystemMetrics(0)), ([U]::GetSystemMetrics(1)); $g = [Drawing.Graphics]::FromImage($b)
    $g.CopyFromScreen(0, 0, 0, 0, $b.Size); $b.Save("$shots\w$($t.ToString('00')).png"); $g.Dispose(); $b.Dispose()
}
$app.Refresh(); Write-Output "ended: $($app.HasExited); processor seconds: $($app.TotalProcessorTime.TotalSeconds)"
Stop-Process -Id $app.Id -Force -ErrorAction SilentlyContinue
