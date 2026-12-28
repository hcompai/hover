$terms = 'terms 2026-12-24, privacy 2026-12-24, summary 6'
# Drives the orb of a debug build with a real mouse input and takes pictures.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type @"
using System; using System.Runtime.InteropServices; using System.Text;
public static class U {
  [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr c);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, int x, int y, uint d, UIntPtr e);
  [DllImport("user32.dll")] public static extern int GetSystemMetrics(int i);
  [DllImport("user32.dll")] public static extern bool SystemParametersInfoW(uint a, int b, IntPtr c, uint d);
  [DllImport("user32.dll")] public static extern IntPtr WindowFromPoint(P p);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassNameW(IntPtr h, StringBuilder s, int n);
  [StructLayout(LayoutKind.Sequential)] public struct P { public int x, y; }
  public static void To(int x, int y) { mouse_event(0x8001, (int)((x * 65536L + 32768) / GetSystemMetrics(0)), (int)((y * 65536L + 32768) / GetSystemMetrics(1)), 0, UIntPtr.Zero); }
  public static string At(int x, int y) { var s = new StringBuilder(99); GetClassNameW(WindowFromPoint(new P { x = x, y = y }), s, 99); return s.ToString(); }
}
"@
[U]::SetProcessDpiAwarenessContext([IntPtr](-4)) | Out-Null
$exe = "$PWD\build\windows\x64\Hover\Hover.exe"; $shots = "$PWD\shots"; New-Item -ItemType Directory -Force $shots | Out-Null
$env:HOVER_SEEN = '1'; $env:HOVER_LOG_ROOT = $shots; $env:HOLO_API_KEY = 'not-a-key'
$home2 = "$env:LOCALAPPDATA\Hover"; New-Item -ItemType Directory -Force $home2 | Out-Null
@"
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>allowURLControl</key><true/><key>setup.done</key><true/>
<key>terms</key><dict><key>version</key><string>$terms</string><key>date</key><date>2026-12-28T10:00:00Z</date></dict></dict></plist>
"@ | Set-Content -Encoding utf8 "$home2\settings.plist"
function Shot($name) {
    $w = [U]::GetSystemMetrics(0); $h = [U]::GetSystemMetrics(1)
    $b = New-Object Drawing.Bitmap $w, $h; $g = [Drawing.Graphics]::FromImage($b)
    $g.CopyFromScreen(0, 0, 0, 0, $b.Size); $b.Save("$shots\$name.png"); $g.Dispose(); $b.Dispose()
}
function Where-Orb {
    Remove-Item "$shots\orb-debug.json" -ErrorAction SilentlyContinue
    & $exe --link 'hover://orbdebug' | Out-Null
    for ($i = 0; $i -lt 40 -and !(Test-Path "$shots\orb-debug.json"); $i++) { Start-Sleep -Milliseconds 100 }
    Start-Sleep -Milliseconds 150
    Get-Content -Raw "$shots\orb-debug.json"
}
function Center($json) { $n = ($json | ConvertFrom-Json).body -split '[, x]' | ForEach-Object { [int]$_ }; , $n }
function Drag($label, $k, $rest) {
    $before = Where-Orb; $b = Center $before
    $x = [int](($b[0] + 20) * $k); $y = [int](($b[1] + 20) * $k)
    [U]::To($x, $y + 200); Start-Sleep -Milliseconds 300
    [U]::To($x, $y); Start-Sleep -Milliseconds $rest
    Write-Output "[$label] before $before"
    Write-Output "[$label] under the pointer: $([U]::At($x, $y)); $(Where-Orb)"
    Shot "$label-1-hovered"
    [U]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero); Start-Sleep -Milliseconds 120
    for ($i = 1; $i -le 40; $i++) { [U]::To($x - 6 * $i, $y + 8 * $i); Start-Sleep -Milliseconds 12 }
    Start-Sleep -Milliseconds 400
    Write-Output "[$label] held: $([U]::At($x - 240, $y + 320)); $(Where-Orb)"
    Shot "$label-2-held"
    [U]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero); Start-Sleep -Milliseconds 900
    Write-Output "[$label] after $(Where-Orb)"
    Shot "$label-3-after"
}
foreach ($pass in @(@('p100', 1.0), @('p150', 1.5))) {
    if ($pass[0] -eq 'p150') {
        try { Set-DisplayResolution -Width 1920 -Height 1080 -Force } catch { Write-Output "resolution: $_" }
        Start-Sleep 2
        Write-Output "scale set: $([U]::SystemParametersInfoW(0x9F, 2, [IntPtr]::Zero, 1))"; Start-Sleep 3
    }
    Write-Output "screen $([U]::GetSystemMetrics(0))x$([U]::GetSystemMetrics(1))"
    $app = Start-Process $exe -PassThru -RedirectStandardError "$shots\$($pass[0])-err.txt"
    Start-Sleep 6; Shot "$($pass[0])-0-start"
    $k = $pass[1]
    Drag "$($pass[0])-quick" $k 30
    Drag "$($pass[0])-rested" $k 900
    [U]::To(500, 500); Start-Sleep -Milliseconds 500
    & $exe --link 'hover://preview' | Out-Null
    foreach ($t in 1..14) { Start-Sleep -Milliseconds 300; Shot "$($pass[0])-preview-$($t.ToString('00'))" }
    Write-Output "alive: $(!$app.HasExited)"
    Stop-Process -Id $app.Id -Force -ErrorAction SilentlyContinue; Start-Sleep 1
}
