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
# Build a hybrid Win32 ICO from web/logo.png:
# - 32bpp DIB BMP entries for 16..128px (maximum Explorer/taskbar/ExtractAssociatedIcon compatibility)
# - PNG entry for 256px (standard Vista+ large icon format)
Add-Type -AssemblyName System.Drawing
$srcBmp = [System.Drawing.Bitmap]::FromFile("$PSScriptRoot\web\logo.png")
$sizes = @(16, 24, 32, 48, 64, 128, 256)
$entries = New-Object 'System.Collections.Generic.List[byte[]]'

function New-RoundedCatBitmap([System.Drawing.Bitmap]$src, [int]$sz) {
    $bmp = New-Object System.Drawing.Bitmap($sz, $sz, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    try {
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
        $g.CompositingQuality = [System.Drawing.Drawing2D.CompositingQuality]::HighQuality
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
        $g.DrawImage($src, 0, 0, $sz, $sz)
        $path.Dispose()
    } finally {
        $g.Dispose()
    }
    return $bmp
}

function ConvertTo-IconDib([System.Drawing.Bitmap]$bmp) {
    $w = $bmp.Width
    $h = $bmp.Height
    $andStride = [int]([Math]::Ceiling($w / 32.0) * 4)
    $xorSize = $w * $h * 4
    $andSize = $andStride * $h
    $ms = New-Object System.IO.MemoryStream
    $bw = New-Object System.IO.BinaryWriter($ms)
    try {
        # BITMAPINFOHEADER (height doubled for XOR + AND masks)
        $bw.Write([UInt32]40)
        $bw.Write([Int32]$w)
        $bw.Write([Int32]($h * 2))
        $bw.Write([UInt16]1)
        $bw.Write([UInt16]32)
        $bw.Write([UInt32]0)
        $bw.Write([UInt32]($xorSize + $andSize))
        $bw.Write([Int32]0)
        $bw.Write([Int32]0)
        $bw.Write([UInt32]0)
        $bw.Write([UInt32]0)
        # XOR pixel rows (bottom-up BGRA)
        for ($y = $h - 1; $y -ge 0; $y--) {
            for ($x = 0; $x -lt $w; $x++) {
                $c = $bmp.GetPixel($x, $y)
                $bw.Write([byte]$c.B)
                $bw.Write([byte]$c.G)
                $bw.Write([byte]$c.R)
                $bw.Write([byte]$c.A)
            }
        }
        # AND mask (bottom-up, 1 where fully transparent)
        for ($y = $h - 1; $y -ge 0; $y--) {
            $row = New-Object byte[] $andStride
            for ($x = 0; $x -lt $w; $x++) {
                if ($bmp.GetPixel($x, $y).A -lt 16) {
                    $byteIdx = [int][Math]::Floor($x / 8)
                    $row[$byteIdx] = [byte]($row[$byteIdx] -bor (1 -shl (7 - ($x % 8))))
                }
            }
            $bw.Write($row)
        }
        return $ms.ToArray()
    } finally {
        $bw.Dispose()
        $ms.Dispose()
    }
}

try {
    foreach ($sz in $sizes) {
        $bmp = New-RoundedCatBitmap $srcBmp $sz
        try {
            if ($sz -ge 256) {
                $ms = New-Object System.IO.MemoryStream
                try {
                    $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
                    $entries.Add($ms.ToArray())
                } finally { $ms.Dispose() }
            } else {
                $entries.Add((ConvertTo-IconDib $bmp))
            }
        } finally {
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
        $bytes = $entries[$i]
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
    foreach ($bytes in $entries) { $writer.Write($bytes) }
} finally { $writer.Dispose() }

& "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /target:winexe /platform:x64 /optimize+ /codepage:65001 "/win32icon:$build\chat.ico" "/out:$out\WenHeChat.exe" "/r:$out\Microsoft.Web.WebView2.Core.dll" "/r:$out\Microsoft.Web.WebView2.WinForms.dll" /r:System.Windows.Forms.dll /r:System.Drawing.dll /r:System.IO.Compression.FileSystem.dll "$PSScriptRoot\Program.cs"
if ($LASTEXITCODE -ne 0) { throw "Windows compile failed" }
Compress-Archive "$out\*" "$build\WenHeChat-0.4.0-win-x64.zip" -Force
