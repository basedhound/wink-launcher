# What the bar can find and launch: Start menu apps, your shortcuts, Settings pages, Control Panel items,
# built-in actions and games, plus aliases, usage history and launching.
# Dot-sourced by LauncherBar.ps1 (which defines Write-Log). Loads the search engine and the game sources.

$appRoot     = Split-Path $PSScriptRoot
$dataDir     = Join-Path $env:APPDATA 'Launcher'
$histFile    = Join-Path $dataDir 'history.json'
$aliasFile   = Join-Path $appRoot 'alias.txt'
$shortcutDir = Join-Path $appRoot 'shortcuts'   # any file dropped here (.lnk, .url, .exe, document...) shows up in the search
New-Item -ItemType Directory -Force $dataDir, $shortcutDir, (Join-Path $shortcutDir '.icons') | Out-Null

if (-not ('LauncherSearch' -as [type])) { Add-Type -Path (Join-Path $PSScriptRoot 'Search.cs') }
. (Join-Path $PSScriptRoot 'Games.ps1')

function ConvertTo-Key([string]$s) { [LauncherSearch]::Key($s) }

# ---- Entries ----

# Result kinds (shown as a small grey tag next to non-app results) and their ranking offset:
# on equal match quality, apps come first ("sl" + Enter opens Slack, not Sleep).
$kindBonus = @{ 'App' = 0; 'Shortcut' = 0; 'Command' = 0; 'Action' = -50; 'Control Panel' = -50; 'Settings' = -50; 'Drive' = -50; 'Device' = 0 }

$recycleBin   = '::{645FF040-5081-101B-9F08-00AA002F954E}'   # also its icon (full or empty)
$cplIcon      = '::{26EE0668-A00A-44D7-9371-BEB064C98683}'
$settingsIcon = 'shell:AppsFolder\windows.immersivecontrolpanel_cw5n1h2txyewy!microsoft.windows.immersivecontrolpanel'

# Common Settings pages (Windows has no API to list them): name = ms-settings page
$settingsPages = [ordered]@{
    'Display' = 'display'; 'Night light' = 'nightlight'; 'Sound' = 'sound'; 'Notifications & actions' = 'notifications'
    'Focus assist' = 'quiethours'; 'Power & sleep' = 'powersleep'; 'Storage' = 'storagesense'; 'Multitasking' = 'multitasking'
    'Clipboard' = 'clipboard'; 'Remote Desktop' = 'remotedesktop'; 'About this PC' = 'about'
    'Bluetooth & other devices' = 'bluetooth'; 'Printers & scanners' = 'printers'; 'Mouse' = 'mousetouchpad'; 'Typing' = 'typing'
    'AutoPlay' = 'autoplay'; 'Network status' = 'network-status'; 'Wi-Fi' = 'network-wifi'; 'Ethernet' = 'network-ethernet'
    'VPN' = 'network-vpn'; 'Proxy' = 'network-proxy'; 'Background' = 'personalization-background'; 'Colors' = 'colors'
    'Lock screen' = 'lockscreen'; 'Themes' = 'themes'; 'Fonts' = 'fonts'; 'Start menu settings' = 'personalization-start'
    'Taskbar settings' = 'taskbar'; 'Apps & features' = 'appsfeatures'; 'Default apps' = 'defaultapps'; 'Startup apps' = 'startupapps'
    'Your info' = 'yourinfo'; 'Sign-in options' = 'signinoptions'; 'Date & time' = 'dateandtime'; 'Region' = 'regionformatting'
    'Language' = 'regionlanguage'; 'Speech' = 'speech'; 'Game Mode' = 'gaming-gamemode'; 'Xbox Game Bar' = 'gaming-gamebar'
    'Keyboard accessibility' = 'easeofaccess-keyboard'; 'Mouse pointer' = 'easeofaccess-mousepointer'; 'Text size' = 'easeofaccess-display'
    'Privacy' = 'privacy'; 'Microphone privacy' = 'privacy-microphone'; 'Camera privacy' = 'privacy-webcam'; 'Location privacy' = 'privacy-location'
    'Windows Update' = 'windowsupdate'; 'Windows Security' = 'windowsdefender'; 'Backup' = 'backup'; 'Troubleshoot' = 'troubleshoot'
    'Recovery' = 'recovery'; 'Activation' = 'activation'; 'For developers' = 'developers'
    # Other names Windows Search knows these pages by
    'Add or remove programs' = 'appsfeatures'; 'Uninstall apps' = 'appsfeatures'; 'Remove a device' = 'bluetooth'
    'Add a device' = 'bluetooth'; 'Change your background' = 'personalization-background'; 'Screen resolution' = 'display'
    'Check for updates' = 'windowsupdate'; 'Reset this PC' = 'recovery'; 'Optional features' = 'optionalfeatures'
}

# A name's search key. A capital inside a word starts a new word: "drive" finds OneDrive, "shell" PowerShell.
function ConvertTo-NameKey([string]$name) { ConvertTo-Key ($name -creplace '(?<=\p{Ll})(?=\p{Lu})', ' ') }

# Idx: the entry's position in the search index (set by Set-SearchIndex)
function New-Entry($name, $id, $kind, $target = $null, $iconPath = $null, $shell = $null) {
    # Tag: the kind shown on the right of the suggestion (a shortcut's says what it opens: Web, Folder)
    [pscustomobject]@{ Name = $name; Id = $id; Kind = $kind; Tag = $kind; Target = $target; IconPath = $iconPath; Shell = $shell; Key = (ConvertTo-NameKey $name); Aliases = @(); Idx = 0 }
}

# ---- Drives ----

# Every drive ("Windows (C:)"), found by its name or the hidden words of its key: "drive" / "drives" / "disk"
# list them all, "ext" / "external" only the external ones plugged in (USB, SD...)
function Get-DriveEntries {
    if (-not ('LauncherDrives' -as [type])) { return }   # tests without the native part
    foreach ($d in [LauncherDrives]::List()) {
        $root, $label, $ext = $d -split '\|', 3
        $letter = $root.TrimEnd('\')
        $external = $ext -eq '1'
        $name = if ($label) { "$label ($letter)" } elseif ($external) { "External drive ($letter)" } else { "Local Disk ($letter)" }
        $e = New-Entry $name "drive:$letter|$label" 'Drive' $root
        # Letter first and keys padded to one length: drives that match equally are listed C:, D:, E:...
        # (ties are sorted by key length, then alphabetically)
        $e.Key = (ConvertTo-Key "$letter $name drive drives disk$(if ($external) { ' external' })").PadRight(80)
        $e
    }
}

# Phones, cameras and other devices plugged in without a drive letter (they only show up under This PC):
# found by their name or "phone" / "device" / "mobile", opened in Explorer. Reading This PC takes ~80 ms,
# so it's only read again after Windows reports a device change (see Update-AppsIfStale).
function Get-DeviceEntries {
    $script:deviceScanAt = [DateTime]::UtcNow.Ticks
    try {
        @(foreach ($i in (New-Object -ComObject Shell.Application).NameSpace(17).Items()) {
            if ($i.Path -notlike '::*') { continue }   # drives and user folders have real paths
            $e = New-Entry $i.Name "device:$($i.Name)" 'Device' $i.Path $i.Path
            $e.Tag = if ($i.Type -match 'phone') { 'Phone' } else { 'Device' }
            # "phone" first: it's the plugged-in phone that "phone" finds, before Control Panel's "Phone and Modem"
            $e.Key = ConvertTo-Key "phone $(ConvertTo-NameKey $i.Name) phones device devices mobile"
            $e
        })
    } catch { Write-Log "Devices not read: $($_.Exception.Message)" }
}

# Changes when a drive is plugged in or removed
function Get-DriveStamp { [IO.Directory]::GetLogicalDrives() -join '' }

# A device was plugged in or removed since the last read of This PC, or less than 20 s ago
# (a phone can take a few seconds to show up after Windows reports it)
function Test-DeviceChange {
    if (-not ('LauncherNative' -as [type])) { return $false }
    $at = [LauncherNative]::DeviceChangeAt
    $at -gt $script:deviceScanAt -or ($at -and [DateTime]::UtcNow.Ticks - $at -lt 20 * 10000000)
}

# Swaps the drive and device entries for the ones plugged now (the rest of the list is kept)
function Update-DriveEntries {
    $script:driveStamp = Get-DriveStamp
    $script:baseApps = @($script:baseApps | Where-Object { $_.Kind -ne 'Drive' -and $_.Kind -ne 'Device' }) + @(Get-DriveEntries) + @(Get-DeviceEntries)
    Update-Aliases
}

# Files in the shortcuts folder (subfolders included), except dot-files and dot-folders
# (".icons" holds the icons used by the shortcuts)
function Get-ShortcutFiles {
    @(Get-ChildItem -LiteralPath $shortcutDir -File -Recurse -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName.Substring($shortcutDir.Length) -notmatch '\\\.' })
}

# Changes when a shortcut is added, removed, renamed or edited
function Get-ShortcutStamp { (Get-ShortcutFiles | ForEach-Object { "$($_.FullName)|$($_.LastWriteTimeUtc.Ticks)" }) -join ';' }

# Personal shortcuts: name = file name without extension ("C411.lnk" -> "C411")
# Tagged by what they open: "Web" (a .url, or a .lnk giving the browser a web address), "Folder", else "Shortcut"
function Get-ShortcutEntries {
    $sh = New-Object -ComObject Shell.Application
    $noIcon = New-Object Collections.ArrayList
    $entries = @(foreach ($f in Get-ShortcutFiles) {
        $e = New-Entry $f.BaseName $f.FullName 'Shortcut' $f.FullName
        $e.Tag = Get-ShortcutTag $f $sh
        if ($e.Tag -eq 'Web') {
            $ico = Get-ShortcutIconFile $f $sh
            if ($f.Extension -eq '.url') { $ico = Repair-UrlIcon $f $ico }
            if ($ico -and [IO.File]::Exists($ico)) { $e.IconPath = "$ico,0" }   # read from the .ico itself (no stale shell icon)
            elseif (-not $ico) { [void]$noIcon.Add($f.FullName) }
            # An icon given since the last load replaces the one already shown
            if ($script:icons -and $script:shortcutIcons[$e.Id] -ne $e.IconPath) { $script:icons.Remove($e.Id) }
            $script:shortcutIcons[$e.Id] = $e.IconPath
        }
        $e
    })
    Start-SiteIconFetch $noIcon
    $entries
}

$script:shortcutIcons = @{}    # web shortcut -> its icon, to notice a new one
$script:siteIconTried = @{}    # web shortcuts already sent to Favicons.ps1 (once per run, even if it found nothing)

# The icon file a web shortcut points to (IconFile= in a .url, the icon location of a .lnk), if any
function Get-ShortcutIconFile($f, $sh) {
    try {
        if ($f.Extension -eq '.url') {
            $l = [IO.File]::ReadAllLines($f.FullName, [Text.Encoding]::Default) -match '^IconFile=' | Select-Object -First 1
            if ($l) { return $l.Substring(9).Trim() }
        } elseif ($f.Extension -eq '.lnk') {
            $p = ''; [void]$sh.NameSpace($f.DirectoryName).ParseName($f.Name).GetLink.GetIconLocation([ref]$p)
            if ($p) { return [Environment]::ExpandEnvironmentVariables($p) }
        }
    } catch {}
}

# Like Repair-ShortcutIcon, for a .url: its IconFile in shortcuts\.icons repointed after the folder moved
function Repair-UrlIcon($f, $ico) {
    if (-not $ico -or [IO.File]::Exists($ico) -or $ico -notmatch '\\shortcuts\\\.icons\\([^\\]+)$') { return $ico }
    $here = Join-Path $shortcutDir ".icons\$($Matches[1])"
    if (-not [IO.File]::Exists($here)) { return $ico }
    try {
        $lines = [IO.File]::ReadAllLines($f.FullName, [Text.Encoding]::Default) -replace '^IconFile=.*', "IconFile=$here"
        [IO.File]::WriteAllLines($f.FullName, [string[]]$lines, [Text.Encoding]::Default)
        Write-Log "Icon of $($f.Name) moved to $here"
    } catch {}
    $here
}

# Web shortcuts without an icon get their site's icon from Favicons.ps1, in its own hidden process
# (the network is never waited on here); the shortcuts it edits are reloaded like any changed shortcut
function Start-SiteIconFetch($files) {
    $files = @($files | Where-Object { -not $script:siteIconTried[$_] })
    if (-not $files.Count) { return }
    foreach ($f in $files) { $script:siteIconTried[$f] = $true }
    try {
        $si = New-Object Diagnostics.ProcessStartInfo 'powershell.exe'
        $si.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $PSScriptRoot 'Favicons.ps1')`" " + (($files | ForEach-Object { "`"$_`"" }) -join ' ')
        $si.UseShellExecute = $false; $si.CreateNoWindow = $true
        [void][Diagnostics.Process]::Start($si)
        Write-Log "Looking for the site icon of $($files.Count) web shortcut(s)"
    } catch { Write-Log "Site icons not fetched: $($_.Exception.Message)" }
}

function Get-ShortcutTag($f, $sh) {
    if ($f.Extension -eq '.url') { return 'Web' }
    if ($f.Extension -ne '.lnk') { return 'Shortcut' }
    try {
        $item = $sh.NameSpace($f.DirectoryName).ParseName($f.Name)
        if (-not $item -or -not $item.IsLink) { return 'Shortcut' }
        $link = $item.GetLink
        Repair-ShortcutIcon $f $link
        if ($link.Arguments -match 'https?://|--app=') { return 'Web' }
        if ($link.Path -and [IO.Directory]::Exists($link.Path)) { return 'Folder' }
    } catch {}
    'Shortcut'
}

# A shortcut whose icon is in shortcuts\.icons keeps pointing to the old place when the bar's folder is moved:
# repointed to the same icon here
function Repair-ShortcutIcon($f, $link) {
    $p = ''
    $i = $link.GetIconLocation([ref]$p)
    if (-not $p -or $p -notmatch '\\shortcuts\\\.icons\\([^\\]+)$' -or [IO.File]::Exists($p)) { return }
    $here = Join-Path $shortcutDir ".icons\$($Matches[1])"
    if (-not [IO.File]::Exists($here)) { return }
    $link.SetIconLocation($here, $i)
    $link.Save()
    Write-Log "Icon of $($f.Name) moved to $here"
}

function Get-StartMenuApps { Get-StartApps | Where-Object { $_.Name -and $_.AppID } | Sort-Object Name -Unique }

# Changes when Windows' list of Start menu apps changes (it can lag a few seconds behind an uninstall)
function Get-StartMenuStamp { (Get-StartMenuApps | ForEach-Object { $_.AppID }) -join '|' }

# Start menu apps (classic and Store). A shortcut named like an app replaces it (e.g. "Google Calendar"
# opening another page): the shortcut is shown as an app and inherits its launch count.
function Get-StartMenuEntries($shortcuts) {
    $own = @{}
    foreach ($s in $shortcuts) { $own[$s.Key] = $s }
    $startApps = @(Get-StartMenuApps)
    $script:startStamp = ($startApps | ForEach-Object { $_.AppID }) -join '|'
    @($startApps | ForEach-Object {
        $app = New-Entry $_.Name $_.AppID 'App'
        $mine = $own[$app.Key]
        if (-not $mine) { return $app }
        $mine.Kind = 'App'
        if (-not $script:hist[$mine.Id] -and $script:hist[$app.Id]) { $script:hist[$mine.Id] = $script:hist[$app.Id] }
    })
}

# Settings pages not already named by an app ($taken: keys in use, updated).
# Built once: the list never changes, only which pages an app's name hides.
$script:settingsEntries = $null
function Get-SettingsEntries([hashtable]$taken) {
    if (-not $script:settingsEntries) {
        $script:settingsEntries = @(foreach ($p in $settingsPages.GetEnumerator()) {
            New-Entry $p.Key "ms-settings:$($p.Value)" 'Settings' "ms-settings:$($p.Value)" $settingsIcon
        })
    }
    foreach ($e in $script:settingsEntries) {
        if ($taken[$e.Key]) { continue }
        $taken[$e.Key] = $true
        $e
    }
}

# Control Panel items (Indexing Options, Power Options...) not already listed ($taken updated).
# Opened through their shell item, which needs an STA thread (the bar's is).
function Get-ControlPanelEntries([hashtable]$taken) {
    try {
        $ns = (New-Object -ComObject Shell.Application).Namespace("shell:$cplIcon\0")
        if (-not $ns) { return }
        foreach ($it in $ns.Items()) {
            $k = ConvertTo-NameKey $it.Name
            if (-not $it.Name -or $taken[$k]) { continue }
            $taken[$k] = $true
            New-Entry $it.Name $it.Path 'Control Panel' $null $it.Path $it
        }
    } catch {}
}

# Built-in actions: Id -> names it's found by, icon ("file.dll,index" or a shell item), what it does.
# Power actions ask first with No as the default (Enter alone never turns the PC off);
# the Recycle Bin asks with Yes as the default (empty, Enter, Enter).
$sys = Join-Path $env:WINDIR 'System32'
$actions = [ordered]@{
    'action:empty-recycle-bin' = @{ Names = @('Empty Recycle Bin'); Icon = $recycleBin; Run = { Invoke-EmptyRecycleBin } }
    'action:shutdown' = @{ Names = @('Shut down', 'Turn off'); Icon = "$sys\shell32.dll,27"
        Run = { if (Confirm-Action 'Shut down' 'Shut down the PC now?' -DefaultNo) { shutdown.exe /s /t 0 } } }
    'action:restart'  = @{ Names = @('Restart', 'Reboot'); Icon = "$sys\imageres.dll,228"
        Run = { if (Confirm-Action 'Restart' 'Restart the PC now?' -DefaultNo) { shutdown.exe /r /t 0 } } }
    'action:signout'  = @{ Names = @('Sign out', 'Log off'); Icon = "$sys\shell32.dll,176"
        Run = { if (Confirm-Action 'Sign out' 'Sign out of Windows now?' -DefaultNo) { shutdown.exe /l } } }
    'action:sleep'    = @{ Names = @('Sleep'); Icon = "$sys\imageres.dll,96"
        Run = { if (Confirm-Action 'Sleep' 'Put the PC to sleep now?' -DefaultNo) { [void][Windows.Forms.Application]::SetSuspendState('Suspend', $false, $false) } } }
    'action:lock'     = @{ Names = @('Lock'); Icon = "$sys\imageres.dll,54"
        Run = { Start-Process rundll32.exe -ArgumentList 'user32.dll,LockWorkStation' } }
}

function Get-ActionEntries {
    foreach ($id in $actions.Keys) {
        foreach ($name in $actions[$id].Names) { New-Entry $name $id 'Action' $null $actions[$id].Icon }
    }
}

# ---- Aliases ----

$aliasHeader = @(
    '# Launcher aliases: one alias per line, in the form   alias = target'
    '# The target can be the exact name of a Start menu app, a path, a URL or a command.'
    '# Type ":alias" in the bar to open the alias manager.'
)
if (-not (Test-Path $aliasFile)) {
    $aliasHeader + @('w = Word', 'x = Excel', 'calc = Calculator', 'note = Notepad') | Set-Content -Encoding UTF8 $aliasFile
}

# alias.txt -> @{ Alias; Target } for each "alias = target" line (comments skipped)
function Read-Aliases {
    foreach ($line in Get-Content $aliasFile -Encoding UTF8) {
        if ($line -match '^\s*#' -or $line -notmatch '^\s*([^=]+?)\s*=\s*(.+?)\s*$') { continue }
        @{ Alias = $Matches[1]; Target = $Matches[2] }
    }
}

# The entry an alias target names: its exact name, else the shortest name starting like it ("mus" -> Music),
# else none (the target is then a path, URL or command of its own)
function Find-AliasTarget($entries, [string]$target) {
    $app = $entries | Where-Object { $_.Name -eq $target } | Select-Object -First 1
    if ($app -or $target -match '[\\/:.]') { return $app }
    $tk = ConvertTo-Key $target
    $entries | Where-Object { $_.Kind -ne 'Command' -and ($_.Key.StartsWith($tk, [StringComparison]::Ordinal) -or
                              $_.Key.Replace(' ', '').StartsWith($tk.Replace(' ', ''), [StringComparison]::Ordinal)) } |
        Sort-Object { $_.Name.Length } | Select-Object -First 1
}

# Attaches each alias to its entry; targets that match nothing become Command entries (added to the list)
function Add-AliasesTo([Collections.ArrayList]$entries) {
    foreach ($a in Read-Aliases) {
        $app = Find-AliasTarget $entries $a.Target
        if (-not $app) { $app = New-Entry $a.Target $a.Target 'Command' $a.Target; [void]$entries.Add($app) }
        $app.Aliases += ConvertTo-Key $a.Alias
    }
}

# Adds (or replaces) an alias in alias.txt
function Add-Alias([string]$alias, [string]$target) {
    $alias = $alias.Trim(); $target = $target.Trim()
    if (-not $alias -or -not $target) { return }
    $k = ConvertTo-Key $alias
    $keep = foreach ($line in Get-Content $aliasFile -Encoding UTF8) {
        if ($line -notmatch '^\s*#' -and $line -match '^\s*([^=]+?)\s*=' -and (ConvertTo-Key $Matches[1]) -eq $k) { continue }
        $line
    }
    @($keep) + "$alias = $target" | Set-Content -Encoding UTF8 $aliasFile
    Update-Aliases
}

# Re-reads alias.txt only (the rest of the list is kept): instant, where a full reload takes about half a second
function Update-Aliases {
    foreach ($a in $script:baseApps) { $a.Aliases = @() }
    $entries = New-Object Collections.ArrayList
    $entries.AddRange(@($script:baseApps))
    Add-AliasesTo $entries
    Set-SearchIndex @($entries)
    $script:aliasStamp = (Get-Item $aliasFile).LastWriteTime
}

# ---- Usage history ----

$script:hist = @{}
if (Test-Path $histFile) {
    try { (Get-Content $histFile -Raw | ConvertFrom-Json).psobject.Properties | ForEach-Object { $script:hist[$_.Name] = [int]$_.Value } } catch {}
}

function Add-LaunchCount($app) {
    $script:hist[$app.Id] = [int]$script:hist[$app.Id] + 1
    $script:hits[$app.Idx] = $script:hist[$app.Id]
    try { $script:hist | ConvertTo-Json | Set-Content -Encoding UTF8 $histFile } catch {}
}

# ---- The list ----
# Named $entries here, never $list: a reload can be interrupted by the bar's own events (Windows calls made
# while loading let messages through), and PowerShell would then see this list in place of the bar's $list.

# Builds the full list and the arrays the search engine works on
function Import-Apps {
    $shortcuts = @(Get-ShortcutEntries)   # @(): a single shortcut would otherwise come back alone, not as a list
    $entries = New-Object Collections.ArrayList
    $entries.AddRange(@(Get-StartMenuEntries $shortcuts))
    $entries.AddRange($shortcuts)
    $taken = @{}
    foreach ($a in $entries) { $taken[$a.Key] = $true }
    $entries.AddRange(@(Get-ActionEntries))
    # Settings pages before Control Panel: "Add or remove programs" opens the modern page, as in Windows Search
    $entries.AddRange(@(Get-SettingsEntries $taken))
    $entries.AddRange(@(Get-ControlPanelEntries $taken))
    try { $entries.AddRange(@(Get-GameEntries)) } catch { Write-Log "Games not loaded: $($_.Exception.Message)" }
    $entries.AddRange(@(Get-DriveEntries))
    $entries.AddRange(@(Get-DeviceEntries))
    $script:driveStamp = Get-DriveStamp
    $script:baseApps = $entries.ToArray()   # everything but the aliases: kept for Update-Aliases
    Update-Aliases
    $script:shortcutStamp = Get-ShortcutStamp
}

# The arrays the search engine works on, one slot per entry (plain loops: pipelines here cost ~100 ms)
function Set-SearchIndex($entries) {
    $n = $entries.Count
    $keys = New-Object string[] $n; $aliases = New-Object string[] $n; $groups = New-Object string[] $n
    $hits = New-Object int[] $n; $bonus = New-Object int[] $n
    for ($i = 0; $i -lt $n; $i++) {
        $a = $entries[$i]
        $a.Idx = $i
        $keys[$i] = $a.Key
        $aliases[$i] = $a.Aliases -join '|'
        $hits[$i] = [int]$script:hist[$a.Id]
        $bonus[$i] = [int]$kindBonus[$a.Kind]
        $groups[$i] = [string]$gameGroups[$a.Kind]
    }
    $script:apps = $entries; $script:keys = $keys; $script:aliasArr = $aliases
    $script:hits = $hits; $script:bonus = $bonus; $script:groups = $groups
}

# On focus: catches alias.txt edited by hand (aliases re-read), a changed shortcuts folder (full reload)
# or a drive or phone plugged in or removed (drives and devices swapped)
function Update-AppsIfStale {
    if ((Get-ShortcutStamp) -ne $script:shortcutStamp) { Import-Apps }
    elseif ((Get-DriveStamp) -ne $script:driveStamp -or (Test-DeviceChange)) { Update-DriveEntries }
    elseif ((Get-Item $aliasFile).LastWriteTime -ne $script:aliasStamp) { Update-Aliases }
}

# Callers must wrap the result in @(...): with a single match PowerShell 5.1 returns the object alone, with no .Count
function Find-Apps([string]$text, [int]$max = 15) {
    $text = Expand-GamePrefix $text
    $idx = [LauncherSearch]::Find($script:keys, $script:aliasArr, $script:hits, $script:bonus, $script:groups, $text, $max)
    @(foreach ($i in $idx) { $script:apps[$i] })
}

function Get-AppLabel($a) {
    if ($a.Aliases.Count) { return $a.Name + '    [' + ($a.Aliases -join ', ') + ']' }
    $a.Name
}

# ---- Launching ----

# Yes / No question. Yes is the default button (Enter confirms), or No with -DefaultNo.
function Confirm-Action([string]$title, [string]$question, [switch]$DefaultNo) {
    $default = if ($DefaultNo) { 'Button2' } else { 'Button1' }
    [Windows.Forms.MessageBox]::Show($question, $title, 'YesNo', 'Warning', $default) -eq 'Yes'
}

# Asks first (Windows' own confirmation can be turned off), then empties the Recycle Bin
function Invoke-EmptyRecycleBin {
    $n = (New-Object -ComObject Shell.Application).Namespace(10).Items().Count
    if (-not $n) { [void][Windows.Forms.MessageBox]::Show('The Recycle Bin is already empty.', 'Recycle Bin', 'OK', 'Information'); return }
    if (-not (Confirm-Action 'Empty Recycle Bin' "Permanently delete $n item$(if ($n -gt 1) { 's' }) in the Recycle Bin?")) { return }
    Clear-RecycleBin -Force -ErrorAction SilentlyContinue
}

function Start-Entry($app) {
    if ($app.Shell) { $app.Shell.InvokeVerb() }                                                    # Control Panel item
    elseif ($app.Kind -eq 'Settings') { [void][Diagnostics.Process]::Start($app.Target) }          # ms-settings: page
    elseif ($app.Kind -eq 'Action') { & $actions[$app.Id].Run }                                    # built-in action
    elseif ($app.Kind -eq 'Device') { Start-Process explorer.exe "`"$($app.Target)`"" }            # phone (This PC path)
    elseif ($app.Kind -eq 'GOG') { Start-Process $app.Target -WorkingDirectory (Split-Path $app.Target) }   # games expect their own folder
    elseif ($app.Target) { Start-Process $app.Target }
    else { Start-Process explorer.exe "shell:AppsFolder\$($app.Id)" }                              # Start menu app
}

# ---- File location (right-click > Open location) ----

# The real file a .lnk points to, if it exists (an MSI shortcut's "target" is only its icon, in Windows\Installer)
# (Shell.Application, not WScript.Shell: WScript can't read a shortcut whose own path has non-ANSI characters)
function Get-LnkTarget([string]$lnk) {
    $item = (New-Object -ComObject Shell.Application).NameSpace([IO.Path]::GetDirectoryName($lnk)).ParseName([IO.Path]::GetFileName($lnk))
    $t = if ($item -and $item.IsLink) { $item.GetLink.Path }
    if ($t -and $t -notmatch '\\Installer\\\{' -and (Test-Path -LiteralPath $t)) { $t }
}

# A Start menu app's real program file: from its ID ("{known folder GUID}\folder\app.exe"), else the target
# of the Start menu shortcut of the same name. Store apps have none.
function Get-AppLocation($app) {
    if ($app.Id -match '^(\{[0-9A-Fa-f-]{36}\})\\(.+)$') {
        $root = [LauncherNative]::KnownFolder([Guid]$Matches[1])
        if ($root) { $p = Join-Path $root $Matches[2]; if (Test-Path -LiteralPath $p) { return $p } }
    }
    foreach ($dir in [Environment]::GetFolderPath('CommonPrograms'), [Environment]::GetFolderPath('Programs')) {
        $lnk = Get-ChildItem -LiteralPath $dir -Filter "$($app.Name).lnk" -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($lnk) { return Get-LnkTarget $lnk.FullName }
    }
}

# A Microsoft Store app ("Family_hash!AppId"): its program, as named in its package's manifest
# (about 0.4 s the first time: the package list is loaded on demand)
function Get-StoreAppLocation($app) {
    $family, $appId = $app.Id -split '!', 2
    $pkg = Get-AppxPackage -Name ($family -replace '_[^_]+$', '') -ErrorAction SilentlyContinue |
        Where-Object PackageFamilyName -eq $family | Select-Object -First 1
    if (-not $pkg -or -not $pkg.InstallLocation) { return }
    try {
        [xml]$manifest = [IO.File]::ReadAllText((Join-Path $pkg.InstallLocation 'AppxManifest.xml'))
        $exe = ($manifest.Package.Applications.Application | Where-Object Id -eq $appId | Select-Object -First 1).Executable
        if ($exe) { $p = Join-Path $pkg.InstallLocation $exe; if (Test-Path -LiteralPath $p) { return $p } }
    } catch { }
    $pkg.InstallLocation
}

function Test-StoreApp($app) { $app.Kind -eq 'App' -and $app.Id -match '^[^\\]+_[a-z0-9]+![^\\]+$' }

# A file of the shortcuts folder: a .lnk opens where its target is; a .url has no file behind it
function Get-ShortcutLocation([string]$file) {
    if ($file -match '\.lnk$') { return Get-LnkTarget $file }
    if ($file -notmatch '\.url$') { $file }
}

# The file or folder an entry lives in, or nothing (Settings pages, Control Panel, actions, web links)
function Get-EntryLocation($app) {
    switch ($app.Kind) {
        'App'      { if (Test-StoreApp $app) { return Get-StoreAppLocation $app } else { return Get-AppLocation $app } }
        'Steam'    { return Get-SteamGameFolder ($app.Id -replace '^steam:') }
        'GOG'      { return $app.Target }
        'Shortcut' { return Get-ShortcutLocation $app.Target }
        'Command'  { $p = [Environment]::ExpandEnvironmentVariables($app.Target); if (Test-Path -LiteralPath $p) { return $p } }
    }
}

# Opens Explorer on the entry: its folder with the file selected, or the folder itself.
# A Steam game opens where its program is (searched only now: it takes a moment on big games).
function Open-EntryLocation($app) {
    $p = Get-EntryLocation $app
    if (-not $p) { return }
    if ($app.Kind -eq 'Steam') { $exe = Find-GameExe $p $app.Name; if ($exe) { $p = $exe } }
    if (Test-Path -LiteralPath $p -PathType Container) { Start-Process explorer.exe "`"$p`"" }
    else { Start-Process explorer.exe "/select,`"$p`"" }
}

# Typed text that matches nothing is launched only if it can be: a URL, an existing file or folder, or a command.
# Anything else (a typo) does nothing, rather than an error message.
function Test-Launchable([string]$text) {
    if (-not $text) { return $false }
    if ($text -match '^[a-z][a-z0-9+.-]*:(//|[^\\])') { return $true }   # URL or protocol (https://, mailto:, ms-settings:)
    $path = [Environment]::ExpandEnvironmentVariables($text)
    if (Test-Path -LiteralPath $path -ErrorAction SilentlyContinue) { return $true }
    $cmd = ($text -split '\s+', 2)[0]
    [bool](Get-Command $cmd -CommandType Application -ErrorAction SilentlyContinue)
}

# Launches the entry (or, if $app is empty, the typed text: path, URL, command). Returns $true on success.
function Invoke-Launch($app, [string]$text) {
    $text = $text.Trim()
    $what = if ($app) { $app.Name } else { $text }
    try {
        if ($app) {
            Write-Log "Launch: $($app.Name) [$($app.Kind) $($app.Id)]"
            Start-Entry $app
            Add-LaunchCount $app
            return $true
        }
        if (Test-Launchable $text) { Start-Process $text; return $true }
    } catch {
        Write-Log "Launch failed: $(if ($app) { "$($app.Name) [$($app.Id)]" } else { $text }): $($_.Exception.Message)"
        [void][Windows.Forms.MessageBox]::Show("Couldn't launch: $what", 'Wink')
    }
    $false
}

# The bar loads the list once it's on screen ($deferAppList); anything else (tests) gets it right away
if ($deferAppList) { Set-SearchIndex @() } else { Import-Apps }
