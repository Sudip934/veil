[CmdletBinding()]
param(
    [string]$ProjectRoot = (Split-Path $PSScriptRoot -Parent)
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
$ProjectRoot = (Resolve-Path -LiteralPath $ProjectRoot).Path

function Write-VeilMarkPng {
    param(
        [Parameter(Mandatory)][string]$RelativePath,
        [Parameter(Mandatory)][int]$Size,
        [switch]$Transparent
    )
    $target = Join-Path $ProjectRoot $RelativePath
    $null = New-Item -ItemType Directory -Force -Path (Split-Path $target -Parent)
    $samples = 4
    $largeSize = $Size * $samples
    $pixelFormat = if ($Transparent) {
        [System.Drawing.Imaging.PixelFormat]::Format32bppArgb
    } else {
        [System.Drawing.Imaging.PixelFormat]::Format24bppRgb
    }
    $large = [System.Drawing.Bitmap]::new($largeSize, $largeSize, $pixelFormat)
    $output = [System.Drawing.Bitmap]::new($Size, $Size, $pixelFormat)
    $graphics = [System.Drawing.Graphics]::FromImage($large)
    $finalGraphics = [System.Drawing.Graphics]::FromImage($output)
    $path = [System.Drawing.Drawing2D.GraphicsPath]::new()
    $pen = [System.Drawing.Pen]::new([System.Drawing.Color]::White, [single]($largeSize * .063))
    try {
        $graphics.Clear($(if ($Transparent) { [System.Drawing.Color]::Transparent } else { [System.Drawing.Color]::Black }))
        $graphics.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $graphics.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
        $pen.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
        $pen.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
        $pen.LineJoin = [System.Drawing.Drawing2D.LineJoin]::Round
        # These are the exact normalized coordinates in _VeilMarkPainter.
        $points = [System.Drawing.PointF[]]@(
            [System.Drawing.PointF]::new([single]($largeSize * .16), [single]($largeSize * .22)),
            [System.Drawing.PointF]::new([single]($largeSize * .47), [single]($largeSize * .80)),
            [System.Drawing.PointF]::new([single]($largeSize * .79), [single]($largeSize * .22))
        )
        $path.AddLines($points)
        $path.StartFigure()
        $path.AddLine([single]($largeSize * .41), [single]($largeSize * .22), [single]($largeSize * .66), [single]($largeSize * .67))
        $graphics.DrawPath($pen, $path)
        $finalGraphics.CompositingQuality = [System.Drawing.Drawing2D.CompositingQuality]::HighQuality
        $finalGraphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $finalGraphics.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
        $finalGraphics.Clear($(if ($Transparent) { [System.Drawing.Color]::Transparent } else { [System.Drawing.Color]::Black }))
        $finalGraphics.DrawImage($large, [System.Drawing.Rectangle]::new(0, 0, $Size, $Size))
        $output.Save($target, [System.Drawing.Imaging.ImageFormat]::Png)
    } finally {
        $pen.Dispose()
        $path.Dispose()
        $finalGraphics.Dispose()
        $graphics.Dispose()
        $output.Dispose()
        $large.Dispose()
    }
}

$densities = [ordered]@{ mdpi = 48; hdpi = 72; xhdpi = 96; xxhdpi = 144; xxxhdpi = 192 }
foreach ($density in $densities.GetEnumerator()) {
    Write-VeilMarkPng -RelativePath "android/app/src/main/res/mipmap-$($density.Key)/ic_launcher.png" -Size $density.Value
}

$iconsPath = 'ios/Runner/Assets.xcassets/AppIcon.appiconset'
$icons = Get-Content -LiteralPath (Join-Path $ProjectRoot "$iconsPath/Contents.json") -Raw | ConvertFrom-Json
$written = [System.Collections.Generic.HashSet[string]]::new()
foreach ($icon in $icons.images) {
    if ($written.Add($icon.filename)) {
        $logicalSize = [double]::Parse(($icon.size -split 'x')[0], [System.Globalization.CultureInfo]::InvariantCulture)
        $scale = [double]::Parse($icon.scale.TrimEnd('x'), [System.Globalization.CultureInfo]::InvariantCulture)
        Write-VeilMarkPng -RelativePath "$iconsPath/$($icon.filename)" -Size ([int]($logicalSize * $scale))
    }
}

$launchPath = 'ios/Runner/Assets.xcassets/LaunchImage.imageset'
Write-VeilMarkPng -RelativePath "$launchPath/LaunchImage.png" -Size 96 -Transparent
Write-VeilMarkPng -RelativePath "$launchPath/LaunchImage@2x.png" -Size 192 -Transparent
Write-VeilMarkPng -RelativePath "$launchPath/LaunchImage@3x.png" -Size 288 -Transparent
Write-Output "Generated $($densities.Count) Android icons, $($written.Count) opaque iOS icons and 3 transparent launch marks."
