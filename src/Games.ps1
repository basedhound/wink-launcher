# Installed games (Steam, GOG). They stay out of the normal results: searched only after their prefix
# ("steam dark", "gog "), or through an alias.

# Kind of entry -> search prefix
$gameGroups = @{ 'Steam' = 'steam'; 'GOG' = 'gog' }
# Short prefixes: "s dark" searches like "steam dark"
$gameShortPrefixes = @{ 's' = 'steam' }

function Expand-GamePrefix([string]$text) {
    if ($text -match '^\s*(\S+)\s(.*)$' -and $gameShortPrefixes.ContainsKey($Matches[1].ToLower())) {
        return "$($gameShortPrefixes[$Matches[1].ToLower()]) $($Matches[2])"
    }
    $text
}

# ---- Steam ----

function Get-SteamPath {
    $p = (Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction SilentlyContinue).SteamPath
    if ($p) { $p -replace '/', '\' }
}

# Every Steam library's steamapps folder (other drives included)
function Get-SteamLibraries {
    $steam = Get-SteamPath
    if (-not $steam) { return }
    $libs = @($steam)
    $vdf = Join-Path $steam 'steamapps\libraryfolders.vdf'
    if (Test-Path -LiteralPath $vdf) {
        $text = Get-Content -LiteralPath $vdf -Raw -Encoding UTF8
        $libs += [regex]::Matches($text, '"path"\s+"([^"]+)"') | ForEach-Object { $_.Groups[1].Value -replace '\\\\', '\' }
    }
    $libs | ForEach-Object { Join-Path $_ 'steamapps' } | Where-Object { Test-Path -LiteralPath $_ } | Sort-Object -Unique
}

# One appmanifest file -> @{ Id; Name } if it's a fully installed game (not one of Steam's own runtimes)
function Read-SteamManifest([string]$path) {
    $t = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8)
    $id = [regex]::Match($t, '"appid"\s+"(\d+)"').Groups[1].Value
    $name = [regex]::Match($t, '"name"\s+"([^"]+)"').Groups[1].Value
    $flags = [int][regex]::Match($t, '"StateFlags"\s+"(\d+)"').Groups[1].Value
    $installed = ($flags -band 4) -ne 0
    if ($id -and $name -and $installed -and $name -notmatch '^(Steamworks|Proton|Steam Linux Runtime)') { @{ Id = $id; Name = $name } }
}

# Installed Steam games: appid -> name
function Get-SteamInstalled {
    $res = [ordered]@{}
    foreach ($dir in Get-SteamLibraries) {
        foreach ($f in [IO.Directory]::GetFiles($dir, 'appmanifest_*.acf')) {
            $game = Read-SteamManifest $f
            if ($game -and -not $res.Contains($game.Id)) { $res[$game.Id] = $game.Name }
        }
    }
    $res
}

# Steam keeps each game's small icon as a 32x32 jpg named by its hash (fallback: Steam's own icon)
function Get-SteamIcon([string]$steam, [string]$id) {
    $dir = Join-Path $steam "appcache\librarycache\$id"
    if ([IO.Directory]::Exists($dir)) {
        foreach ($f in [IO.Directory]::GetFiles($dir, '*.jpg')) { if ([IO.Path]::GetFileName($f) -match '^[0-9a-f]{40}\.jpg$') { return $f } }
    }
    Join-Path $steam 'steam.exe'
}

# A Steam game's install folder (steamapps\common\<installdir> of the library that has it)
function Get-SteamGameFolder([string]$id) {
    foreach ($dir in Get-SteamLibraries) {
        $acf = Join-Path $dir "appmanifest_$id.acf"
        if (-not [IO.File]::Exists($acf)) { continue }
        $sub = [regex]::Match([IO.File]::ReadAllText($acf, [Text.Encoding]::UTF8), '"installdir"\s+"([^"]+)"').Groups[1].Value
        $folder = Join-Path $dir "common\$sub"
        if ($sub -and [IO.Directory]::Exists($folder)) { return $folder }
    }
}

# A game's main program in its install folder. Steam doesn't record it, so among the .exe files that aren't
# installers, redistributables, anti-cheats, tools or crash reporters, the best is: named like the game
# (or its folder), then right in the install folder, then the biggest
function Find-GameExe([string]$folder, [string]$name) {
    $skip = '\\(_?CommonRedist|Redist\w*|DirectX|DXMin|PhysX|vcredist|EasyAntiCheat|BattlEye|EpicOnlineServices|__Installer|Support|tools)\\|' +
            '\\[^\\]*(unins|install|crash|redist|setup|vc_|prereq|dotnet|oalinst|helper|reporter|dump|launcher|patch|config|settings|memoria)[^\\]*$'
    $names = @(ConvertTo-Key $name; ConvertTo-Key (Split-Path $folder -Leaf)) | ForEach-Object { $_ -replace '[^a-z0-9]', '' }
    $all = @([IO.Directory]::EnumerateFiles($folder, '*.exe', 'AllDirectories'))
    $exes = @($all | Where-Object { $_ -notmatch $skip })
    if (-not $exes.Count) { $exes = $all }
    $exes |
        Sort-Object @{ e = { $n = (ConvertTo-Key ([IO.Path]::GetFileNameWithoutExtension($_))) -replace '[^a-z0-9]', ''
                              $n.Length -ge 4 -and @($names | Where-Object { $_.Contains($n.Substring(0, 4)) }).Count -gt 0 }; Descending = $true },
                    @{ e = { [IO.Path]::GetDirectoryName($_) -eq $folder }; Descending = $true },
                    @{ e = { (New-Object IO.FileInfo $_).Length }; Descending = $true } |
        Select-Object -First 1
}

# Changes when a Steam game is installed or uninstalled (cheap: used to decide whether to reload)
function Get-SteamStamp { (Get-SteamInstalled).Keys -join ',' }

# ---- GOG ----

# Installed GOG games: listed in the registry by their installer (only those whose game file is there).
# Read through .NET: about 1 ms, against ~30 ms with Get-ItemProperty (checked every few seconds).
function Get-GogInstalled {
    foreach ($root in 'SOFTWARE\WOW6432Node\GOG.com\Games', 'SOFTWARE\GOG.com\Games') {
        $k = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($root)
        if (-not $k) { continue }
        foreach ($n in $k.GetSubKeyNames()) {
            $g = $k.OpenSubKey($n)
            if (-not $g) { continue }
            $name = $g.GetValue('gameName'); $exe = $g.GetValue('exe'); $id = $g.GetValue('gameID')
            $g.Close()
            if ($name -and $exe -and [IO.File]::Exists($exe)) {
                [pscustomobject]@{ gameName = $name; gameID = $(if ($id) { $id } else { $n }); exe = $exe }
            }
        }
        $k.Close()
    }
}

# Changes when a GOG game is installed or uninstalled
function Get-GogStamp { (@(Get-GogInstalled) | ForEach-Object { $_.gameID }) -join ',' }

# ---- Entries for the search ----

# Also records what's installed ($script:steamStamp, $script:gogStamp), to tell later whether it changed
function Get-GameEntries {
    $steam = Get-SteamPath
    $installed = Get-SteamInstalled
    $script:steamStamp = $installed.Keys -join ','
    foreach ($id in $installed.Keys) {
        New-Entry $installed[$id] "steam:$id" 'Steam' "steam://rungameid/$id" (Get-SteamIcon $steam $id)
    }
    $gog = @(Get-GogInstalled)
    $script:gogStamp = ($gog | ForEach-Object { $_.gameID }) -join ','
    $gog | ForEach-Object { New-Entry $_.gameName "gog:$($_.gameID)" 'GOG' $_.exe }
}
