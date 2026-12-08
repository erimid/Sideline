<#
    Renders the Sideline window to PNG files: once per color theme, plus the sidelined state, the
    theme picker and the new-profile dialog. The list is filled with made-up apps, so nothing on
    this PC is read or closed, and settings are kept in a temp folder.

    It doubles as a smoke test: it fails if the window can't be built or a theme can't be painted.

      powershell -STA -File tools\screenshot.ps1 [-OutDir dist\screenshots] [-Scale 2]
#>
param(
    [string]$OutDir = (Join-Path (Split-Path -Parent $PSScriptRoot) 'dist\screenshots'),
    [double]$Scale = 2
)
$ErrorActionPreference = 'Stop'
if ([Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') { throw 'Run this with powershell -STA.' }

# Load Sideline's functions without starting it, with its data folder pointed somewhere harmless
$env:SIDELINE_TEST = '1'
$realAppData = $env:APPDATA
$env:APPDATA = Join-Path ([IO.Path]::GetTempPath()) ('sideline-shots-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $env:APPDATA -Force | Out-Null
. (Join-Path $PSScriptRoot '..\Sideline.ps1')
$ErrorActionPreference = 'Stop'

New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$OutDir = (Resolve-Path $OutDir).Path

function Wait-Layout {
    $script:window.Dispatcher.Invoke([Action] {}, [System.Windows.Threading.DispatcherPriority]::ApplicationIdle)
}

function Get-Snapshot($visual, [double]$width, [double]$height) {
    $bmp = [System.Windows.Media.Imaging.RenderTargetBitmap]::new(
        [int][Math]::Ceiling($width * $Scale), [int][Math]::Ceiling($height * $Scale),
        96 * $Scale, 96 * $Scale, [System.Windows.Media.PixelFormats]::Pbgra32)
    $bmp.Render($visual)
    $bmp.Freeze()
    return $bmp
}

function Save-Png($bitmap, [string]$name) {
    $enc = [System.Windows.Media.Imaging.PngBitmapEncoder]::new()
    $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
    $file = Join-Path $OutDir $name
    $fs = [IO.File]::Create($file)
    try { $enc.Save($fs) } finally { $fs.Dispose() }
    Write-Host ("  {0}  ({1} x {2})" -f $name, $bitmap.PixelWidth, $bitmap.PixelHeight)
}

function Get-WindowShot {
    Wait-Layout
    return Get-Snapshot $script:window $script:window.ActualWidth $script:window.ActualHeight
}

# Draws bitmaps onto one canvas. $parts is a list of @{ Image; X; Y; Width; Height } in window units.
function Join-Shots([double]$width, [double]$height, $parts, [string]$background) {
    $dv = [System.Windows.Media.DrawingVisual]::new()
    $dc = $dv.RenderOpen()
    if ($background) {
        $dc.DrawRectangle((Get-Brush $background), $null, [System.Windows.Rect]::new(0, 0, $width, $height))
    }
    foreach ($p in $parts) {
        $dc.DrawImage($p.Image, [System.Windows.Rect]::new($p.X, $p.Y, $p.Width, $p.Height))
    }
    $dc.Close()
    return Get-Snapshot $dv $width $height
}

function New-FakeIcon([string]$letter, [string]$hex) {
    $dv = [System.Windows.Media.DrawingVisual]::new()
    $dc = $dv.RenderOpen()
    $dc.DrawRoundedRectangle((Get-Brush $hex), $null, [System.Windows.Rect]::new(0, 0, 48, 48), 13, 13)
    $text = [System.Windows.Media.FormattedText]::new(
        $letter, [Globalization.CultureInfo]::InvariantCulture, [System.Windows.FlowDirection]::LeftToRight,
        [System.Windows.Media.Typeface]::new('Segoe UI Semibold'), 26, [System.Windows.Media.Brushes]::White)
    $dc.DrawText($text, [System.Windows.Point]::new((48 - $text.Width) / 2, (48 - $text.Height) / 2))
    $dc.Close()
    $bmp = [System.Windows.Media.Imaging.RenderTargetBitmap]::new(48, 48, 96, 96, [System.Windows.Media.PixelFormats]::Pbgra32)
    $bmp.Render($dv)
    $bmp.Freeze()
    return $bmp
}

function Add-FakeApp([string]$title, [string]$exe, [int]$processes, [double]$mb, [double]$vramMb, [bool]$on, [bool]$closeOnly, [string]$color) {
    $item = New-Object Sideline.AppItem
    $item.Name      = $exe
    $item.Title     = $title
    $item.Subtitle  = if ($processes -gt 1) { "$exe.exe  $([char]0xB7)  $processes processes" } else { "$exe.exe" }
    $item.MemMB     = $mb
    $item.MemText   = Format-Size $mb
    $item.VramMB    = $vramMb
    $item.VramText  = Format-Size $vramMb
    $item.Icon      = New-FakeIcon $title.Substring(0, 1) $color
    $item.Selected  = $on
    $item.NoRestore = $closeOnly
    $script:Items.Add($item)
}

function Set-FakeApps {
    $script:Items.Clear()
    #            title                  exe                  procs  RAM  VRAM  sideline  stays closed  icon color
    Add-FakeApp 'Google Chrome'        'chrome'              23 3072 412 $true  $false '#E8710A'
    Add-FakeApp 'Discord'              'Discord'              6 1229 310 $true  $false '#5865F2'
    Add-FakeApp 'Visual Studio Code'   'Code'                12  912 148 $false $false '#1D4ED8'
    Add-FakeApp 'Steam'                'steam'                9  864 228 $true  $false '#1B2838'
    Add-FakeApp 'Spotify'              'Spotify'              5  512  96 $true  $true  '#1DB954'
    Add-FakeApp 'Slack'                'slack'                7  478  64 $false $false '#611F69'
    Add-FakeApp 'Wallpaper Engine'     'wallpaper32'          1  342 520 $true  $false '#2F80ED'
    Add-FakeApp 'Notion'               'Notion'               4  296   0 $false $false '#444444'
    Add-FakeApp 'Epic Games Launcher'  'EpicGamesLauncher'    3  268   0 $true  $true  '#2A2A2A'
    Add-FakeApp 'Obsidian'             'Obsidian'             4  244  36 $false $false '#5B3FA0'
    Add-FakeApp 'Adobe Creative Cloud' 'Creative Cloud'       6  236  42 $true  $false '#B91C1C'
    Add-FakeApp 'Razer Synapse'        'Razer Synapse 3'      2  214  18 $true  $false '#15803D'
    Add-FakeApp 'OneDrive'             'OneDrive'             1  188   0 $true  $false '#1D4ED8'
    Add-FakeApp 'Zoom'                 'Zoom'                 2  182   0 $false $false '#2D8CFF'
    Add-FakeApp 'qBittorrent'          'qbittorrent'          1  121   0 $false $false '#2F6F9F'
    Add-FakeApp 'Windows Terminal'     'WindowsTerminal'      1   96  22 $false $false '#2A2A2A'
    Add-FakeApp '7-Zip'                '7zFM'                 1   48   0 $false $false '#444444'
    Update-Lists
}

# Made-up memory readings, in MB
function Set-FakeMemory([double]$ramUsed, [double]$vramUsed) {
    $script:Mem = @{ RamUsed = $ramUsed; RamTotal = 32768.0; VramUsed = $vramUsed; VramTotal = 12288.0 }
    Update-Bars
}

$failed = $false
try {
    Initialize-Window
    # no taskbar entry, no focus stealing, and no resize frame (that would cap the height to the screen's)
    $script:window.ShowInTaskbar = $false
    $script:window.ShowActivated = $false
    $script:window.ResizeMode    = 'NoResize'
    $script:window.WindowStartupLocation = 'Manual'
    $script:window.Left = 0; $script:window.Top = 0
    $script:window.Show()

    Set-FakeMemory 18842 7066
    Set-FakeApps
    Set-Status 'Ready.'
    Wait-Layout
    $w = $script:window.ActualWidth; $h = $script:window.ActualHeight
    Write-Host "Window is $w x $h. Writing to $OutDir"
    if ($w -lt 100 -or $h -lt 100) { throw 'The window has no size, so nothing would be drawn.' }

    # 1) every theme, and a contact sheet of all of them
    $shots = [ordered]@{}
    foreach ($name in $script:Themes.Keys) {
        Set-Theme $name
        if ($script:ThemeName -ne $name) { throw "Set-Theme didn't switch to $name." }
        foreach ($key in @($script:Palette.Keys)) {
            if (-not $script:window.Resources.Contains($key)) { throw "The $name theme didn't supply the $key color." }
        }
        $shots[$name] = Get-WindowShot
        Save-Png $shots[$name] ("theme-{0}.png" -f $name.ToLower())
    }
    $cols = 3; $rows = [int][Math]::Ceiling($shots.Count / $cols)
    $cw = $w * 0.5; $ch = $h * 0.5
    $parts = @(); $i = 0
    foreach ($name in $shots.Keys) {
        $parts += @{ Image = $shots[$name]; X = ($i % $cols) * $cw; Y = [Math]::Floor($i / $cols) * $ch; Width = $cw; Height = $ch }
        $i++
    }
    Save-Png (Join-Shots ($cols * $cw) ($rows * $ch) $parts '#8A8F9C') 'themes.png'

    # 2) the theme is remembered in settings.json
    Set-Theme 'Sand'
    Save-Settings
    $savedTheme = (Get-Content $SettingsFile -Raw -Encoding UTF8 | ConvertFrom-Json).Theme
    if ($savedTheme -ne 'Sand') { throw "settings.json has Theme '$savedTheme' after picking Sand." }

    # 3) apps sidelined: Restore becomes the highlighted button
    $script:Items.Clear()
    Set-Theme $DefaultTheme
    Write-Json ([pscustomobject]@{ Since = (Get-Date '2026-01-15 21:42').ToString('o'); Apps = @(1..9 | ForEach-Object { @{ Name = "app$_" } }) }) $SnapshotFile
    Add-FakeApp 'Visual Studio Code' 'Code'   12 912 148 $false $false '#1D4ED8'
    Add-FakeApp 'Slack'              'slack'   7 478  64 $false $false '#611F69'
    Add-FakeApp 'Notion'             'Notion'  4 296   0 $false $false '#444444'
    Add-FakeApp 'Obsidian'           'Obsidian' 4 244 36 $false $false '#5B3FA0'
    Add-FakeApp 'Zoom'               'Zoom'    2 182   0 $false $false '#2D8CFF'
    Set-FakeMemory 11878 5400
    Update-Lists
    Set-Status 'Closed 9 apps and freed 6.8 GB of RAM and 1.6 GB of VRAM.' 'ok'
    Save-Png (Get-WindowShot) 'state-sidelined.png'
    Remove-Item $SnapshotFile -Force

    # 4) the in-window dialog, on a light theme
    Set-Theme 'Daylight'
    Set-FakeMemory 18842 7066
    Set-FakeApps
    Set-Status 'Ready.'
    Show-NewProfileDialog
    $DialogInput.Text = 'Streaming'
    Save-Png (Get-WindowShot) 'dialog-new-profile.png'
    Close-Dialog

    # 5) the theme picker, drawn onto the window where it opens. Popups are separate windows, so
    #    this part is best effort: a headless machine may refuse to open one.
    Set-Theme $DefaultTheme
    Set-FakeMemory 18842 7066
    try {
        $MenuPopup.StaysOpen = $true
        $MenuPopup.PopupAnimation = 'None'
        Show-ThemeMenu
        Wait-Layout
        $menu = $MenuPopup.Child
        if (-not $MenuPopup.IsOpen -or $menu.ActualWidth -lt 10) { throw 'the popup did not open' }
        $top = $menu
        while ($true) {
            $parent = [System.Windows.Media.VisualTreeHelper]::GetParent($top)
            if (-not $parent) { break }
            $top = $parent
        }
        $mw = $menu.ActualWidth + 20; $mh = $menu.ActualHeight + 20
        $menuShot = Get-Snapshot $top $mw $mh
        $at = $ThemeBtn.TranslatePoint([System.Windows.Point]::new(0, 0), $script:window)
        $parts = @(
            @{ Image = (Get-WindowShot); X = 0; Y = 0; Width = $w; Height = $h }
            @{ Image = $menuShot; X = $at.X + $MenuPopup.HorizontalOffset; Y = $at.Y + $ThemeBtn.ActualHeight + $MenuPopup.VerticalOffset; Width = $mw; Height = $mh }
        )
        Save-Png (Join-Shots $w $h $parts $null) 'theme-picker.png'
        $MenuPopup.IsOpen = $false
    } catch {
        Write-Warning "Skipped theme-picker.png: $($_.Exception.Message)"
    }
}
catch {
    $failed = $true
    Write-Host "FAILED: $($_.Exception.Message)"
    Write-Host ($_ | Out-String)
    Write-Host $_.ScriptStackTrace
}
finally {
    if ($script:window) { try { $script:window.Close() } catch {} }
    Remove-Item -LiteralPath $env:APPDATA -Recurse -Force -ErrorAction SilentlyContinue
    $env:APPDATA = $realAppData
}
if ($failed) { exit 1 }
Write-Host 'Done.'
