$ErrorActionPreference = "Stop"
$root = (Resolve-Path "$PSScriptRoot\..\..").Path
$build = "$root\.tmp\chat-build"
$out = "$build\Windows"
$sdk = "$build\sdk"
$version = "1.0.3537.50"
$hash = "5EA526BBD728ADDA0DA4D31219267E96460494A427E4894C4E09D9F320F4B9AA"
if (Test-Path $out) { Remove-Item $out -Recurse -Force }
New-Item -ItemType Directory -Force "$out\web\rtc" | Out-Null
if (!(Test-Path "$build\sdk.zip")) {
    Invoke-WebRequest "https://api.nuget.org/v3-flatcontainer/microsoft.web.webview2/$version/microsoft.web.webview2.$version.nupkg" -OutFile "$build\sdk.zip"
}
if ((Get-FileHash "$build\sdk.zip").Hash -ne $hash) { throw "WebView2 SDK checksum mismatch" }
if (!(Test-Path "$sdk\lib\net462\Microsoft.Web.WebView2.Core.dll")) {
    Expand-Archive "$build\sdk.zip" $sdk -Force
}
Copy-Item "$sdk\lib\net462\Microsoft.Web.WebView2.Core.dll","$sdk\lib\net462\Microsoft.Web.WebView2.WinForms.dll","$sdk\runtimes\win-x64\native\WebView2Loader.dll" $out
Copy-Item "$sdk\LICENSE.txt" "$out\WebView2-LICENSE.txt"
Copy-Item "$sdk\NOTICE.txt" "$out\WebView2-NOTICE.txt"
Copy-Item "$PSScriptRoot\web\*" "$out\web" -Force
Copy-Item "$root\flutter\chat_app\android\app\src\main\assets\rtc\*" "$out\web\rtc" -Force
# Build a multi-resolution rounded-square ICO directly from web/logo.png.
Add-Type -AssemblyName System.Drawing
$srcBmp = [System.Drawing.Bitmap]::FromFile("$PSScriptRoot\web\logo.png")
$sizes = @(16, 24, 32, 48, 64, 128, 256)
$pngStreams = New-Object 'System.Collections.Generic.List[byte[]]'
try {
    foreach ($sz in $sizes) {
        $bmp = New-Object System.Drawing.Bitmap($sz, $sz, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        $ms = New-Object System.IO.MemoryStream
        try {
            $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
            $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
            $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
            $g.Clear([System.Drawing.Color]::Transparent)
            $path = New-Object System.Drawing.Drawing2D.GraphicsPath
            $r = [float]($sz * 0.20)
            $d = $r * 2
            $max = [float]$sz
            $path.AddArc(0, 0, $d, $d, 180, 90)
            $path.AddArc($max - $d, 0, $d, $d, 270, 90)
            $path.AddArc($max - $d, $max - $d, $d, $d, 0, 90)
            $path.AddArc(0, $max - $d, $d, $d, 90, 90)
            $path.CloseFigure()
            $g.SetClip($path)
            $g.DrawImage($srcBmp, 0, 0, $sz, $sz)
            $path.Dispose()
            $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
            $pngStreams.Add($ms.ToArray())
        } finally {
            $ms.Dispose()
            $g.Dispose()
            $bmp.Dispose()
        }
    }
} finally {
    $srcBmp.Dispose()
}
$writer = [IO.BinaryWriter]::new([IO.File]::Create("$build\chat.ico"))
try {
    $writer.Write([UInt16]0)
    $writer.Write([UInt16]1)
    $writer.Write([UInt16]$sizes.Count)
    $offset = 6 + (16 * $sizes.Count)
    for ($i = 0; $i -lt $sizes.Count; $i++) {
        $dim = if ($sizes[$i] -ge 256) { [byte]0 } else { [byte]$sizes[$i] }
        $bytes = $pngStreams[$i]
        $writer.Write($dim)
        $writer.Write($dim)
        $writer.Write([byte]0)
        $writer.Write([byte]0)
        $writer.Write([UInt16]1)
        $writer.Write([UInt16]32)
        $writer.Write([UInt32]$bytes.Length)
        $writer.Write([UInt32]$offset)
        $offset += $bytes.Length
    }
    foreach ($bytes in $pngStreams) { $writer.Write($bytes) }
} finally { $writer.Dispose() }

& "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /target:winexe /platform:x64 /optimize+ /codepage:65001 "/win32icon:$build\chat.ico" "/out:$out\WenHeChat.exe" "/r:$out\Microsoft.Web.WebView2.Core.dll" "/r:$out\Microsoft.Web.WebView2.WinForms.dll" /r:System.Windows.Forms.dll /r:System.Drawing.dll "$PSScriptRoot\Program.cs"
if ($LASTEXITCODE -ne 0) { throw "Windows compile failed" }
Compress-Archive "$out\*" "$build\WenHeChat-0.3.1-win-x64.zip" -Force
