# Gives web shortcuts the icon of their site. Run by the bar in the background (its own hidden process,
# so the bar never waits on the network), with the shortcut files to fix as arguments.
# For each one: the site's icon is saved as shortcuts\.icons\<name>.ico (an .ico already there with that name
# is used as is, so you can pick your own), then the shortcut is pointed to it. The bar notices the edited
# shortcut and reloads it. Only the site itself is asked for its icon (no third-party icon service).

$ErrorActionPreference = 'Stop'
$appRoot = Split-Path $PSScriptRoot
$iconDir = Join-Path $appRoot 'shortcuts\.icons'
$logFile = Join-Path $env:APPDATA 'Launcher\bar.log'
Add-Type -AssemblyName System.Drawing
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

function Write-Log([string]$m) { try { Add-Content $logFile "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $m" } catch {} }

# Returns the response bytes and the address it ended at (after redirects)
function Get-Web([string]$url) {
    $r = [Net.HttpWebRequest]::Create($url)
    $r.UserAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36'
    $r.Timeout = 10000; $r.ReadWriteTimeout = 10000
    $r.AutomaticDecompression = 'GZip, Deflate'
    $resp = $r.GetResponse()
    try {
        $ms = New-Object IO.MemoryStream
        $resp.GetResponseStream().CopyTo($ms)
        @{ Bytes = $ms.ToArray(); Uri = $resp.ResponseUri }
    } finally { $resp.Close() }
}

# Icon addresses the page declares (<link rel="icon" / "apple-touch-icon" ...>), biggest first
function Get-DeclaredIcons([string]$html, [Uri]$base) {
    $found = foreach ($m in [regex]::Matches($html, '<link\b[^>]*>', 'IgnoreCase')) {
        $tag = $m.Value
        if ($tag -notmatch '\brel\s*=\s*["'']?[^"''>]*icon') { continue }
        if ($tag -notmatch '\bhref\s*=\s*["'']([^"'']+)["'']') { continue }
        $href = [Net.WebUtility]::HtmlDecode($Matches[1])
        if ($href -match '\.svg(\?|$)' -or $tag -match 'image/svg|mask-icon') { continue }   # can't be drawn here
        $size = if ($tag -match '\bsizes\s*=\s*["'']?(\d+)x') { [int]$Matches[1] } elseif ($tag -match 'apple-touch-icon') { 180 } else { 16 }
        [pscustomobject]@{ Url = (New-Object Uri($base, $href)).AbsoluteUri; Size = $size }
    }
    @($found | Sort-Object Size -Descending | ForEach-Object Url)
}

function Test-Ico([byte[]]$b) { $b.Length -gt 6 -and $b[0] -eq 0 -and $b[1] -eq 0 -and $b[2] -eq 1 -and $b[3] -eq 0 }

# A picture (PNG, JPG, GIF...) as a 64 px .ico holding a PNG (supported by Windows since Vista)
function ConvertTo-Ico([byte[]]$b) {
    $src = [Drawing.Image]::FromStream((New-Object IO.MemoryStream(, $b)))
    $n = 64
    $bmp = New-Object Drawing.Bitmap $n, $n
    $g = [Drawing.Graphics]::FromImage($bmp)
    $g.InterpolationMode = 'HighQualityBicubic'; $g.SmoothingMode = 'HighQuality'; $g.PixelOffsetMode = 'HighQuality'
    $g.DrawImage($src, 0, 0, $n, $n)
    $g.Dispose(); $src.Dispose()
    $png = New-Object IO.MemoryStream
    $bmp.Save($png, [Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
    $p = $png.ToArray()
    $out = New-Object IO.MemoryStream
    $w = New-Object IO.BinaryWriter $out
    $w.Write([uint16]0); $w.Write([uint16]1); $w.Write([uint16]1)                  # header: icon, 1 image
    $w.Write([byte]$n); $w.Write([byte]$n); $w.Write([byte]0); $w.Write([byte]0)    # 64x64, no palette
    $w.Write([uint16]1); $w.Write([uint16]32); $w.Write([uint32]$p.Length); $w.Write([uint32]22)
    $w.Write($p); $w.Flush()
    $out.ToArray()
}

# The site's icon as .ico bytes: the biggest one its page declares, else /favicon.ico
function Get-SiteIcon([string]$url) {
    $u = [Uri]$url
    $tries = New-Object Collections.ArrayList
    try {
        $page = Get-Web $url
        # A sign-in redirect (Gmail, Drive...) lands on another site: its icons aren't this site's
        if ($page.Uri.Host -eq $u.Host) { $tries.AddRange(@(Get-DeclaredIcons ([Text.Encoding]::UTF8.GetString($page.Bytes)) $page.Uri)) }
    } catch {}
    [void]$tries.Add("$($u.Scheme)://$($u.Host)/favicon.ico")
    foreach ($t in $tries) {
        try {
            $b = (Get-Web $t).Bytes
            if (Test-Ico $b) { return , $b }
            return , (ConvertTo-Ico $b)   # throws if it isn't a picture
        } catch {}
    }
}

$sh = New-Object -ComObject Shell.Application
foreach ($path in $args) {
    try {
        $f = Get-Item -LiteralPath $path
        $link = $null
        if ($f.Extension -eq '.url') {
            $lines = [IO.File]::ReadAllLines($f.FullName, [Text.Encoding]::Default)
            if ($lines -match '^IconFile=') { continue }
            $url = ($lines -match '^URL=' | Select-Object -First 1) -replace '^URL='
        } else {
            $link = $sh.NameSpace($f.DirectoryName).ParseName($f.Name).GetLink
            $p = ''; [void]$link.GetIconLocation([ref]$p)
            if ($p) { continue }
            $url = if ($link.Arguments -match '(https?://\S+)') { $Matches[1].Trim('"') }
        }
        if ($url -notmatch '^https?://') { continue }
        $ico = Join-Path $iconDir "$($f.BaseName).ico"
        if (-not [IO.File]::Exists($ico)) {
            $bytes = Get-SiteIcon $url
            if (-not $bytes) { Write-Log "No icon found for $($f.Name) ($(([Uri]$url).Host))"; continue }
            [IO.File]::WriteAllBytes($ico, $bytes)
        }
        if ($link) { $link.SetIconLocation($ico, 0); $link.Save() }
        else {
            # Right after the URL= line, in the [InternetShortcut] section
            $new = foreach ($l in $lines) { $l; if ($l -match '^URL=') { "IconFile=$ico"; 'IconIndex=0' } }
            [IO.File]::WriteAllLines($f.FullName, [string[]]$new, [Text.Encoding]::Default)
        }
        Write-Log "Site icon added to $($f.Name)"
    } catch { Write-Log "Site icon for $path failed: $($_.Exception.Message)" }
}
