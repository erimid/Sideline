<#
    Sideline
    Close background apps before local AI work, then put them all back with one click.

    - Toggle which apps should close (your choices are remembered).
    - "Sideline apps" saves a snapshot of those apps, closes them, and shows what you freed.
    - "Restore apps" relaunches everything from the snapshot (even after a reboot).
    - Profiles (AI, Gaming, your own) each remember their own set of apps.
    - Color themes, light and dark, from the palette button in the title bar.

    Command line (also works through Sideline.exe, e.g. in a shortcut or a script):
      Sideline.ps1 -Profile Gaming            open the window with the Gaming profile selected
      Sideline.ps1 -Sideline [-Profile AI]    close the profile's apps without opening the window
      Sideline.ps1 -Restore                   bring sidelined apps back without opening the window

    Settings and snapshot live in %APPDATA%\Sideline (moved from %APPDATA%\AIMode if found)
#>

param(
    # Start with the window minimized (used by "Start with Windows")
    [switch]$Minimized,
    # Profile to use (the last one used if left out)
    [Alias('Profile')][string]$ProfileName,
    # Close the profile's apps without showing the window
    [switch]$Sideline,
    # Bring sidelined apps back without showing the window
    [switch]$Restore
)

$ErrorActionPreference = 'Continue'

# Set by Sideline.exe when Sideline is installed; shortcuts and "Run as admin" then go through it
$script:Launcher = if ($env:SIDELINE_LAUNCHER -and (Test-Path -LiteralPath $env:SIDELINE_LAUNCHER)) { $env:SIDELINE_LAUNCHER } else { $null }

# Set SIDELINE_TEST=1 to dot-source this file for tests without opening the window
$script:TestMode = $env:SIDELINE_TEST -eq '1'

# WPF needs a single-threaded apartment
if (-not $script:TestMode -and [Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') {
    $fwd = "-NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$PSCommandPath`""
    if ($Minimized)   { $fwd += ' -Minimized' }
    if ($Sideline)    { $fwd += ' -Sideline' }
    if ($Restore)     { $fwd += ' -Restore' }
    if ($ProfileName) { $fwd += " -Profile `"$ProfileName`"" }
    Start-Process powershell.exe -ArgumentList $fwd
    return
}

# -Sideline / -Restore run without a window
$script:Headless = [bool]($Sideline -or $Restore)

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Drawing

if (-not ('Sideline.AppItem' -as [type])) {
Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
namespace Sideline {
    public class AppItem : INotifyPropertyChanged {
        private bool _selected;
        private bool _noRestore;
        public string Name { get; set; }
        public string Title { get; set; }
        public string Subtitle { get; set; }
        public string Path { get; set; }
        public double MemMB { get; set; }
        public string MemText { get; set; }
        public double VramMB { get; set; }
        public string VramText { get; set; }
        public object Icon { get; set; }
        public bool Selected {
            get { return _selected; }
            set {
                if (_selected != value) {
                    _selected = value;
                    var h = PropertyChanged;
                    if (h != null) h(this, new PropertyChangedEventArgs("Selected"));
                }
            }
        }
        // Close this app but leave it out of the snapshot, so Restore doesn't bring it back
        public bool NoRestore {
            get { return _noRestore; }
            set {
                if (_noRestore != value) {
                    _noRestore = value;
                    var h = PropertyChanged;
                    if (h != null) h(this, new PropertyChangedEventArgs("NoRestore"));
                }
            }
        }
        public event PropertyChangedEventHandler PropertyChanged;
    }
    public static class Native {
        [DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();
        [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

        private delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
        [DllImport("user32.dll")] private static extern bool EnumWindows(EnumWindowsProc cb, IntPtr lParam);
        [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
        [DllImport("user32.dll")] private static extern bool PostMessage(IntPtr hWnd, uint msg, IntPtr w, IntPtr l);

        [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr hWnd);
        [DllImport("user32.dll")] private static extern bool IsIconic(IntPtr hWnd);
        [DllImport("user32.dll")] private static extern IntPtr GetWindow(IntPtr hWnd, uint cmd);
        [DllImport("user32.dll")] private static extern int GetWindowTextLength(IntPtr hWnd);
        [DllImport("kernel32.dll")] private static extern IntPtr OpenProcess(uint access, bool inherit, uint pid);
        [DllImport("kernel32.dll")] private static extern bool CloseHandle(IntPtr h);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
        private static extern bool QueryFullProcessImageName(IntPtr h, uint flags, System.Text.StringBuilder name, ref uint size);

        private static string ProcessPath(uint pid) {
            IntPtr h = OpenProcess(0x1000 /* PROCESS_QUERY_LIMITED_INFORMATION */, false, pid);
            if (h == IntPtr.Zero) return null;
            try {
                var sb = new System.Text.StringBuilder(1024);
                uint size = (uint)sb.Capacity;
                return QueryFullProcessImageName(h, 0, sb, ref size) ? sb.ToString() : null;
            } finally { CloseHandle(h); }
        }

        // Minimize visible, titled, unowned top-level windows whose process runs from one of the given
        // folders. Each window is minimized once (tracked in 'seen'), so the user can restore it.
        public static int MinimizeWindowsFrom(string[] folders, System.Collections.Generic.HashSet<long> seen) {
            int count = 0;
            var paths = new System.Collections.Generic.Dictionary<uint, string>();
            EnumWindows(delegate (IntPtr h, IntPtr l) {
                if (seen.Contains(h.ToInt64())) return true;
                if (!IsWindowVisible(h) || IsIconic(h) || GetWindow(h, 4 /* GW_OWNER */) != IntPtr.Zero) return true;
                if (GetWindowTextLength(h) == 0) return true;
                uint pid;
                GetWindowThreadProcessId(h, out pid);
                string path;
                if (!paths.TryGetValue(pid, out path)) { path = ProcessPath(pid); paths[pid] = path; }
                if (path == null) return true;
                foreach (string f in folders) {
                    if (path.StartsWith(f, StringComparison.OrdinalIgnoreCase)) {
                        seen.Add(h.ToInt64());
                        ShowWindow(h, 7 /* SW_SHOWMINNOACTIVE */);
                        count++;
                        break;
                    }
                }
                return true;
            }, IntPtr.Zero);
            return count;
        }

        // Dedicated GPU memory per process, from Windows' own "GPU Process Memory" counters
        // (the same numbers Task Manager shows), so it works on NVIDIA, AMD and Intel alike.
        public static System.Collections.Generic.Dictionary<int, long> GpuDedicatedByPid() {
            var result = new System.Collections.Generic.Dictionary<int, long>();
            try {
                var data = new System.Diagnostics.PerformanceCounterCategory("GPU Process Memory").ReadCategory();
                var col = data["Dedicated Usage"];
                if (col == null) return result;
                foreach (System.Diagnostics.InstanceData d in col.Values) {
                    // instance names look like pid_1234_luid_0x00000000_0x0000D1C5_phys_0
                    string n = d.InstanceName;
                    if (!n.StartsWith("pid_")) continue;
                    int end = n.IndexOf('_', 4);
                    int pid;
                    if (end < 0 || !int.TryParse(n.Substring(4, end - 4), out pid)) continue;
                    long v;
                    result.TryGetValue(pid, out v);
                    result[pid] = v + d.RawValue;
                }
            } catch { }
            return result;
        }

        // Dedicated GPU memory in use across all adapters, in bytes (-1 if the counters aren't there)
        public static long GpuDedicatedUsed() {
            try {
                var data = new System.Diagnostics.PerformanceCounterCategory("GPU Adapter Memory").ReadCategory();
                var col = data["Dedicated Usage"];
                if (col == null) return -1;
                long sum = 0;
                foreach (System.Diagnostics.InstanceData d in col.Values) sum += d.RawValue;
                return sum;
            } catch { return -1; }
        }

        // Politely ask a process to quit: post WM_CLOSE to every top-level window it owns,
        // including the hidden ones that tray apps use. Same thing `taskkill` (without /f) does.
        public static int RequestClose(int processId) {
            int sent = 0;
            EnumWindows(delegate (IntPtr h, IntPtr l) {
                uint owner;
                GetWindowThreadProcessId(h, out owner);
                if (owner == (uint)processId && PostMessage(h, 0x0010, IntPtr.Zero, IntPtr.Zero)) sent++;
                return true;
            }, IntPtr.Zero);
            return sent;
        }
    }
}
'@
}

# Hide the console window if we were double-clicked / "Run with PowerShell"
if (-not $script:TestMode) { try {
    $me = Get-CimInstance Win32_Process -Filter "ProcessId=$PID"
    $parent = Get-CimInstance Win32_Process -Filter "ProcessId=$($me.ParentProcessId)"
    if ($parent -and $parent.Name -eq 'explorer.exe') {
        [void][Sideline.Native]::ShowWindow([Sideline.Native]::GetConsoleWindow(), 0)
    }
} catch {} }

# ---------------------------------------------------------------- data / settings
$DataDir      = Join-Path $env:APPDATA 'Sideline'
$OldDataDir   = Join-Path $env:APPDATA 'AIMode'   # name used before the rename
if (-not (Test-Path $DataDir)) {
    if (-not $script:TestMode -and (Test-Path $OldDataDir)) { Copy-Item -LiteralPath $OldDataDir -Destination $DataDir -Recurse }
    else { New-Item -ItemType Directory -Path $DataDir | Out-Null }
}
$SettingsFile = Join-Path $DataDir 'settings.json'
$SnapshotFile = Join-Path $DataDir 'snapshot.json'
$LogFile      = Join-Path $DataDir 'error.log'
$ActivityLog  = Join-Path $DataDir 'activity.log'   # what -Sideline / -Restore did, since they have no window

# Switched ON the first time they're seen running
$DefaultClose = @(
    'Discord', 'Steam', 'steamwebhelper', 'EpicGamesLauncher', 'EpicWebHelper', 'Battle.net',
    'EADesktop', 'upc', 'GalaxyClient', 'Spotify', 'Slack', 'Teams', 'ms-teams', 'Zoom',
    'lghub', 'lghub_agent', 'iCUE', 'SignalRgb', 'wallpaper32', 'wallpaper64',
    'OneDrive', 'Dropbox', 'obs64', 'NVIDIA Overlay', 'PhoneExperienceHost'
)

# Starting point for the Gaming profile: keeps game launchers, voice chat and overlays running
$DefaultGamingClose = @(
    'Spotify', 'Slack', 'Teams', 'ms-teams', 'Zoom', 'OneDrive', 'Dropbox', 'wallpaper32', 'wallpaper64',
    'PhoneExperienceHost', 'Creative Cloud', 'Adobe Desktop Service', 'CCXProcess'
)

# Never shown (closing these breaks Windows or this app)
$Excluded = @(
    'explorer', 'powershell', 'pwsh', 'powershell_ise', 'conhost', 'WindowsTerminal', 'OpenConsole',
    'msedgewebview2', 'SearchHost', 'SearchApp', 'StartMenuExperienceHost', 'ShellExperienceHost',
    'TextInputHost', 'RuntimeBroker', 'ApplicationFrameHost', 'ctfmon', 'sihost', 'taskhostw',
    'dllhost', 'SecurityHealthSystray', 'smartscreen', 'LockApp', 'Widgets', 'WidgetService',
    'GameBar', 'GameBarFTServer', 'crashpad_handler', 'nvcontainer', 'NVDisplay.Container'
)

# Never shown either: closing these would stop the very thing you're freeing resources for,
# or leave the PC less safe. Add your own with "NeverClose" in settings.json, or take one
# off this list with "AllowClose".
$Protected = @(
    # local AI runtimes (python covers ComfyUI, text-generation-webui, A1111, ...)
    'ollama', 'ollama app', 'ollama_llama_server', 'LM Studio', 'lms', 'llama-server', 'koboldcpp',
    'python', 'pythonw', 'Jan', 'GPT4All', 'AnythingLLM', 'Msty',
    # anti-cheat
    'EasyAntiCheat', 'EasyAntiCheat_EOS', 'BEService', 'vgtray',
    # security, VPN, passwords
    'MBAMTray', 'AvastUI', 'AVGUI', 'bdagent', 'egui', 'NordVPN', 'ExpressVPN', 'openvpn-gui',
    'wireguard', 'tailscale-ipn', 'ProtonVPN', 'Mullvad VPN', '1Password', 'Bitwarden', 'KeePass', 'KeePassXC',
    # audio, input and accessibility
    'RtkAudUService64', 'voicemeeter', 'voicemeeterpro', 'voicemeeter8', 'voicemeeter8x64', 'nvda',
    'AutoHotkey', 'AutoHotkey64', 'AutoHotkeyU64'
)

function Write-Log($m) { try { Add-Content -Path $LogFile -Value ("[{0}] {1}" -f (Get-Date -Format s), $m) } catch {} }

function Read-Json($path) {
    if (Test-Path $path) { try { return (Get-Content $path -Raw -Encoding UTF8 | ConvertFrom-Json) } catch {} }
    return $null
}
function Write-Json($obj, $path) { ConvertTo-Json -InputObject $obj -Depth 6 | Set-Content -Path $path -Encoding UTF8 }

function New-NameSet($names) {
    $set = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($n in @($names)) { if ($n) { [void]$set.Add([string]$n) } }
    return ,$set
}

# ---------------------------------------------------------------- themes
# A theme is a short list of base colors. The in-between tints (hover, lines on the colored list) are
# mixed from them in Get-ThemePalette. Add a theme here and it shows up in the picker.
$script:Themes = [ordered]@{
    Midnight = @{ Dark = $true;  Win = '#0F1115'; Surface = '#191C23'; Surface2 = '#232730'; Stroke = '#2E333E'
                  Text = '#F2F4F8'; TextMuted = '#A7ADBA'; Ink = '#F2F4F8'; OnInk = '#12141A'
                  Accent = '#5B3FE0'; OnAccent = '#FFFFFF'; AccentText = '#A594FF'
                  Ok = '#3DDC97'; Warn = '#FFB547'; Err = '#FF5C7A' }
    Daylight = @{ Dark = $false; Win = '#ECEEF1'; Surface = '#FFFFFF'; Surface2 = '#F1F3F5'; Stroke = '#D9DDE3'
                  Text = '#12141A'; TextMuted = '#4E5665'; Ink = '#12141A'; OnInk = '#FFFFFF'
                  Accent = '#5B3FE0'; OnAccent = '#FFFFFF'; AccentText = '#5B3FE0'
                  Ok = '#1B8A4B'; Warn = '#9A5800'; Err = '#C5303E' }
    Sand     = @{ Dark = $false; Win = '#EFE8DC'; Surface = '#FFFCF7'; Surface2 = '#F3ECE0'; Stroke = '#DDD1BD'
                  Text = '#2A2018'; TextMuted = '#655545'; Ink = '#2A2018'; OnInk = '#FFFCF7'
                  Accent = '#AE3C18'; OnAccent = '#FFFFFF'; AccentText = '#A83A17'
                  Ok = '#2F7D4F'; Warn = '#9A5800'; Err = '#C5303E' }
    Graphite = @{ Dark = $true;  Win = '#111213'; Surface = '#1B1C1E'; Surface2 = '#26282B'; Stroke = '#33363A'
                  Text = '#F1F1F2'; TextMuted = '#A8AAAE'; Ink = '#F1F1F2'; OnInk = '#111213'
                  Accent = '#2DD4BF'; OnAccent = '#06211E'; AccentText = '#2DD4BF'
                  Ok = '#4ADE80'; Warn = '#FBBF24'; Err = '#F87171' }
    Ember    = @{ Dark = $true;  Win = '#140E0D'; Surface = '#1F1614'; Surface2 = '#2B1F1C'; Stroke = '#3B2A26'
                  Text = '#FAF0EC'; TextMuted = '#C2A9A1'; Ink = '#FAF0EC'; OnInk = '#1F1614'
                  Accent = '#B5390F'; OnAccent = '#FFFFFF'; AccentText = '#FF8A5C'
                  Ok = '#5ED69A'; Warn = '#FFC15A'; Err = '#FF6B6B' }
    Forest   = @{ Dark = $true;  Win = '#0B1210'; Surface = '#131D1A'; Surface2 = '#1B2824'; Stroke = '#263730'
                  Text = '#ECF5F1'; TextMuted = '#9DB5AC'; Ink = '#ECF5F1'; OnInk = '#0B1210'
                  Accent = '#34D399'; OnAccent = '#062016'; AccentText = '#34D399'
                  Ok = '#6EE7B7'; Warn = '#FCD34D'; Err = '#FB7185' }
}
$DefaultTheme = 'Midnight'
$AutoTheme    = 'Auto'   # follows the Windows light / dark app setting

# The saved name as it's spelled in the theme list ('Auto' included), or nothing if there's no such theme
function Find-ThemeName([string]$name) {
    if (-not $name) { return $null }
    if ($name -ieq $AutoTheme) { return $AutoTheme }
    foreach ($k in $script:Themes.Keys) { if ($k -ieq $name) { return $k } }
    return $null
}

function Test-WindowsLightMode {
    try {
        $v = Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' `
                              -Name AppsUseLightTheme -ErrorAction Stop
        return ($v.AppsUseLightTheme -eq 1)
    } catch { return $false }
}

# Turns a saved name into a theme that can be painted: Auto becomes Daylight or Midnight
function Resolve-ThemeName([string]$name) {
    $k = Find-ThemeName $name
    if (-not $k) { return $DefaultTheme }
    if ($k -eq $AutoTheme) { if (Test-WindowsLightMode) { return 'Daylight' } else { return 'Midnight' } }
    return $k
}

# Mixes two '#RRGGBB' colors. $amount is how much of $b goes in, from 0 to 1.
function Get-BlendedColor([string]$a, [string]$b, [double]$amount) {
    $out = '#'
    foreach ($i in 1, 3, 5) {
        $x = [Convert]::ToInt32($a.Substring($i, 2), 16)
        $y = [Convert]::ToInt32($b.Substring($i, 2), 16)
        $out += '{0:X2}' -f [int][Math]::Round($x * (1 - $amount) + $y * $amount)
    }
    return $out
}

# WCAG contrast ratio between two '#RRGGBB' colors (1 = identical, 21 = black on white)
function Get-ContrastRatio([string]$a, [string]$b) {
    $lum = foreach ($hex in $a, $b) {
        $l = 0.0
        $weights = 0.2126, 0.7152, 0.0722
        for ($i = 0; $i -lt 3; $i++) {
            $c = [Convert]::ToInt32($hex.Substring(1 + 2 * $i, 2), 16) / 255.0
            $c = if ($c -le 0.03928) { $c / 12.92 } else { [Math]::Pow(($c + 0.055) / 1.055, 2.4) }
            $l += $weights[$i] * $c
        }
        $l
    }
    $hi = [Math]::Max($lum[0], $lum[1]); $lo = [Math]::Min($lum[0], $lum[1])
    return ($hi + 0.05) / ($lo + 0.05)
}

# Every color the window uses for one theme, keyed by the resource name the XAML asks for
function Get-ThemePalette([string]$name) {
    $t = $script:Themes[(Resolve-ThemeName $name)]
    $p = @{}
    foreach ($k in $t.Keys) { if ($k -ne 'Dark') { $p[$k] = $t[$k] } }
    $p.Hover         = Get-BlendedColor $t.Surface $t.Text 0.06      # a row under the mouse
    $p.AccentSoft    = Get-BlendedColor $t.Surface $t.Accent 0.14    # the "sideline" arrow's backing
    if ($t.Dark) {
        # Dark themes: a solid accent block and white buttons glare, so the sidelining list is a
        # dark surface tinted with the accent, and the main button carries the accent instead.
        $p.Panel        = Get-BlendedColor $t.Surface $t.Accent 0.16
        $p.PanelHover   = Get-BlendedColor $t.Surface $t.Accent 0.26
        $p.PanelLine    = Get-BlendedColor $t.Surface $t.Accent 0.34
        $p.OnPanel      = $t.Text
        $p.OnPanelMuted = $t.TextMuted
        $p.ChipOn       = $t.Accent
        $p.OnChipOn     = $t.OnAccent
        $p.MainBtn      = $t.Accent
        $p.OnMainBtn    = $t.OnAccent
        $p.BarUsed      = Get-BlendedColor $t.Surface2 $t.Text 0.28
        $p.OnBarUsed    = $t.Text
    } else {
        $p.Panel        = $t.Accent
        $p.PanelHover   = Get-BlendedColor $t.Accent $t.OnAccent 0.08
        $p.PanelLine    = Get-BlendedColor $t.Accent $t.OnAccent 0.25
        $p.OnPanel      = $t.OnAccent
        $p.OnPanelMuted = Get-BlendedColor $t.Accent $t.OnAccent 0.88
        $p.ChipOn       = $t.OnAccent
        $p.OnChipOn     = $t.Accent
        $p.MainBtn      = $t.Ink
        $p.OnMainBtn    = $t.OnInk
        $p.BarUsed      = $t.Ink
        $p.OnBarUsed    = $t.OnInk
    }
    $p.Scrim         = if ($t.Dark) { '#B3000000' } else { '#73182030' }
    return $p
}

# Paints the window with a theme. Everything in the XAML looks its colors up by name
# (DynamicResource), so swapping the brushes repaints the lot.
function Set-Theme([string]$name) {
    $k = Find-ThemeName $name
    if (-not $k) { $k = $DefaultTheme }
    $script:ThemeName = $k
    $script:Palette   = Get-ThemePalette $k
    if ($script:Headless -or -not $script:window) { return }
    $res = $script:window.Resources
    foreach ($key in @($script:Palette.Keys)) {
        # ::new, not New-Object: New-Object hands back a wrapped object, and the resource table would store the wrapper
        $brush = [System.Windows.Media.SolidColorBrush]::new(
            [System.Windows.Media.Color][System.Windows.Media.ColorConverter]::ConvertFromString($script:Palette[$key]))
        $brush.Freeze()
        $res[$key] = $brush
    }
}

$SettingsVersion = 2
$saved = Read-Json $SettingsFile
$script:FirstRun = -not ($saved -and ($saved.PSObject.Properties['Profiles'] -or $saved.PSObject.Properties['CloseList']))

# Profiles: name -> @{ CloseList; NoRestore }. $script:CloseList and $script:NoRestore always point
# at the active profile's sets, so the rest of the script doesn't need to know about profiles.
$script:Profiles = [ordered]@{}
function New-ProfileData($close, $noRestore) { @{ CloseList = (New-NameSet $close); NoRestore = (New-NameSet $noRestore) } }

if ($saved -and $saved.PSObject.Properties['Profiles'] -and $saved.Profiles) {
    foreach ($prop in $saved.Profiles.PSObject.Properties) {
        $script:Profiles[$prop.Name] = New-ProfileData $prop.Value.CloseList $prop.Value.NoRestore
    }
} elseif (-not $script:FirstRun) {
    # settings from version 1: one list, which becomes the AI profile
    $script:Profiles['AI']     = New-ProfileData $saved.CloseList $(if ($saved.PSObject.Properties['NoRestore']) { $saved.NoRestore })
    $script:Profiles['Gaming'] = New-ProfileData $DefaultGamingClose @()
}
if ($script:Profiles.Count -eq 0) {
    $script:Profiles['AI']     = New-ProfileData $DefaultClose @()
    $script:Profiles['Gaming'] = New-ProfileData $DefaultGamingClose @()
}

function Find-ProfileName([string]$name) {
    if (-not $name) { return $null }
    foreach ($k in $script:Profiles.Keys) { if ($k -ieq $name) { return $k } }
    return $null
}

function Select-Profile([string]$name) {
    $k = Find-ProfileName $name
    if (-not $k) { $k = @($script:Profiles.Keys)[0] }
    $script:ActiveProfile = $k
    $script:CloseList = $script:Profiles[$k].CloseList
    $script:NoRestore = $script:Profiles[$k].NoRestore
}

$script:ProfileNotFound = $ProfileName -and -not (Find-ProfileName $ProfileName)
Select-Profile $(if ($ProfileName) { $ProfileName } elseif ($saved -and $saved.PSObject.Properties['ActiveProfile']) { $saved.ActiveProfile })

$script:NeverClose = New-NameSet $(if ($saved -and $saved.PSObject.Properties['NeverClose']) { $saved.NeverClose })
$script:AllowClose = New-NameSet $(if ($saved -and $saved.PSObject.Properties['AllowClose']) { $saved.AllowClose })
$script:RestoreMinimized = [bool]($saved -and $saved.PSObject.Properties['RestoreMinimized'] -and $saved.RestoreMinimized)
$script:ThemeName = Find-ThemeName $(if ($saved -and $saved.PSObject.Properties['Theme']) { $saved.Theme })
if (-not $script:ThemeName) { $script:ThemeName = $DefaultTheme }
$script:Palette = Get-ThemePalette $script:ThemeName

# Everything hidden from the list and never closed: Windows bits, the built-in protected list and
# the user's own NeverClose list, minus anything the user explicitly allowed.
$script:Hidden = New-NameSet ($Excluded + $Protected)
foreach ($n in $script:AllowClose) { if ($Excluded -notcontains $n) { [void]$script:Hidden.Remove($n) } }
foreach ($n in $script:NeverClose) { [void]$script:Hidden.Add($n) }

function Save-Settings {
    $profiles = [ordered]@{}
    foreach ($k in $script:Profiles.Keys) {
        $profiles[$k] = [ordered]@{ CloseList = @($script:Profiles[$k].CloseList); NoRestore = @($script:Profiles[$k].NoRestore) }
    }
    Write-Json ([pscustomobject]@{
        Version       = $SettingsVersion
        ActiveProfile = $script:ActiveProfile
        Profiles      = $profiles
        NeverClose    = @($script:NeverClose)
        AllowClose    = @($script:AllowClose)
        RestoreMinimized = $script:RestoreMinimized
        Theme         = $script:ThemeName
    }) $SettingsFile
}

$script:IsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)

$script:NvSmi = $null
$cmd = Get-Command nvidia-smi.exe -ErrorAction SilentlyContinue
if ($cmd) { $script:NvSmi = $cmd.Source }
elseif (Test-Path "$env:ProgramFiles\NVIDIA Corporation\NVSMI\nvidia-smi.exe") { $script:NvSmi = "$env:ProgramFiles\NVIDIA Corporation\NVSMI\nvidia-smi.exe" }

$script:Busy       = $false
$script:SearchText = ''
$script:IconCache  = @{}
$script:BrushConv  = New-Object System.Windows.Media.BrushConverter
$script:Items      = New-Object 'System.Collections.ObjectModel.ObservableCollection[object]'
# Two views of the same apps: the ones that keep running (left list) and the ones picked to sideline (right list)
$script:KeepView   = [System.Windows.Data.ListCollectionView]::new($script:Items)
$script:CloseView  = [System.Windows.Data.ListCollectionView]::new($script:Items)
$script:RefreshQueued = $false

# ---------------------------------------------------------------- helpers
function Get-Brush([string]$hex) { $script:BrushConv.ConvertFromString($hex) }

function Format-Size([double]$mb) {
    if ($mb -ge 1024) { '{0:N1} GB' -f ($mb / 1024) } else { '{0:N0} MB' -f $mb }
}

function Get-BaseName($p) { [IO.Path]::GetFileNameWithoutExtension($p.Name) }

function Get-SessionProcesses {
    $sid = [System.Diagnostics.Process]::GetCurrentProcess().SessionId
    @(Get-CimInstance Win32_Process -Filter "SessionId=$sid" -ErrorAction SilentlyContinue)
}

function Test-Candidate($p) {
    if (-not $p.ExecutablePath) { return $false }
    if ($p.ProcessId -eq $PID) { return $false }
    if ($p.ExecutablePath.StartsWith($env:WINDIR, [StringComparison]::OrdinalIgnoreCase)) { return $false }
    if ($script:Hidden.Contains((Get-BaseName $p))) { return $false }
    return $true
}

function Get-LaunchArgs([string]$cmdLine) {
    if (-not $cmdLine) { return '' }
    $c = $cmdLine.Trim()
    if ($c.StartsWith('"')) {
        $i = $c.IndexOf('"', 1)
        if ($i -gt 0) { return $c.Substring($i + 1).Trim() }
        return ''
    }
    $i = $c.IndexOf('.exe', [StringComparison]::OrdinalIgnoreCase)
    if ($i -ge 0) { return $c.Substring($i + 4).Trim() }
    return ''
}

# Arguments that only made sense for the launch we saw (a link that was opened, an updater
# handing over, an Electron child process) must not be replayed on every restore.
$OneTimeArgPatterns = @(
    '://',                                   # URLs and app links (discord://, steam://, https://...)
    '^-{1,2}squirrel', '^-{1,2}type=', '^-{1,2}updated', '^-{1,2}from-updater', '^-{1,2}relaunch',
    '^-{1,2}restart', '^-{1,2}uninstall', '^-{1,2}install', '^-{1,2}processStart', '^-{1,2}process-start-args'
)

function Split-CommandArgs([string]$argString) {
    if (-not $argString) { return @() }
    @([regex]::Matches($argString, '(?:[^\s"]+|"[^"]*")+') | ForEach-Object { $_.Value })
}

function Get-SafeLaunchArgs([string]$cmdLine) {
    $kept = foreach ($t in (Split-CommandArgs (Get-LaunchArgs $cmdLine))) {
        $plain = $t.Trim('"')
        if (@($OneTimeArgPatterns | Where-Object { $plain -match $_ }).Count) { continue }
        $t
    }
    return (@($kept) -join ' ')
}

# Squirrel-installed apps (Discord, older Teams, GitHub Desktop, ...) live in a versioned folder
# like ...\Discord\app-1.0.9172\Discord.exe that disappears on the next update. Their stable
# entry point is Update.exe one folder up.
function Get-StableLauncher([string]$exePath, [string]$launchArgs) {
    if (-not $exePath) { return $null }
    $dir = Split-Path -Parent $exePath
    if ((Split-Path -Leaf $dir) -notmatch '^app-\d+(\.\d+)*') { return $null }
    $update = Join-Path (Split-Path -Parent $dir) 'Update.exe'
    if (-not (Test-Path -LiteralPath $update)) { return $null }
    $a = '--processStart "{0}"' -f (Split-Path -Leaf $exePath)
    if ($launchArgs) { $a += ' --process-start-args "{0}"' -f $launchArgs.Replace('"', '\"') }
    return [pscustomobject]@{ Path = $update; Args = $a }
}

# Last resort when an app's exe has moved: a Start menu shortcut that points at an exe with the same name
function Find-StartMenuShortcut([string]$exePath) {
    $exeName = Split-Path -Leaf $exePath
    $ws = New-Object -ComObject WScript.Shell
    $roots = @([Environment]::GetFolderPath('StartMenu'), [Environment]::GetFolderPath('CommonStartMenu'))
    foreach ($root in $roots) {
        if (-not $root -or -not (Test-Path -LiteralPath $root)) { continue }
        foreach ($lnk in (Get-ChildItem -LiteralPath $root -Filter *.lnk -Recurse -ErrorAction SilentlyContinue)) {
            try {
                $target = $ws.CreateShortcut($lnk.FullName).TargetPath
                if ($target -and (Split-Path -Leaf $target) -eq $exeName -and (Test-Path -LiteralPath $target)) {
                    return $lnk.FullName
                }
            } catch {}
        }
    }
    return $null
}

function Get-AppIcon([string]$path) {
    if ($script:IconCache.ContainsKey($path)) { return $script:IconCache[$path] }
    $img = $null
    try {
        $ico = [System.Drawing.Icon]::ExtractAssociatedIcon($path)
        if ($ico) {
            $img = [System.Windows.Interop.Imaging]::CreateBitmapSourceFromHIcon(
                $ico.Handle, [System.Windows.Int32Rect]::Empty,
                [System.Windows.Media.Imaging.BitmapSizeOptions]::FromEmptyOptions())
            $img.Freeze()
            $ico.Dispose()
        }
    } catch {}
    $script:IconCache[$path] = $img
    return $img
}

# Total dedicated VRAM in MB, read once from the display drivers' registry entries (the WMI value
# is capped at 4 GB). Uses the largest adapter, which is the one local AI and games run on.
function Get-VramTotalMB {
    if ($null -ne $script:VramTotalMB) { return $script:VramTotalMB }
    $script:VramTotalMB = 0
    try {
        $cls = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}'
        foreach ($k in (Get-ChildItem $cls -ErrorAction SilentlyContinue)) {
            $v = (Get-ItemProperty -LiteralPath $k.PSPath -Name 'HardwareInformation.qwMemorySize' -ErrorAction SilentlyContinue).'HardwareInformation.qwMemorySize'
            if ($v -and ([double]$v / 1MB) -gt $script:VramTotalMB) { $script:VramTotalMB = [double]$v / 1MB }
        }
    } catch {}
    return $script:VramTotalMB
}

function Get-Vram {
    # nvidia-smi is exact for NVIDIA cards; everything else uses Windows' GPU counters
    if ($script:NvSmi) {
        try {
            $o = & $script:NvSmi --query-gpu=memory.used,memory.total --format=csv,noheader,nounits 2>$null | Select-Object -First 1
            if ($o) {
                $parts = $o -split ','
                return @{ Used = [double]$parts[0].Trim(); Total = [double]$parts[1].Trim() }
            }
        } catch {}
    }
    $used = [Sideline.Native]::GpuDedicatedUsed()
    $total = Get-VramTotalMB
    if ($used -lt 0 -or $total -le 0) { return $null }
    return @{ Used = $used / 1MB; Total = $total }
}

function Test-Alive($p) { try { return -not $p.HasExited } catch { return $true } }

function Invoke-Safe([scriptblock]$Action) {
    try { & $Action }
    catch {
        Write-Log ($_ | Out-String)
        $script:Busy = $false
        Set-Status "Something went wrong: $($_.Exception.Message)" 'err'
        Update-Summary; Update-Mode
        if ($script:Headless) { Stop-Headless }
    }
}

# Ends a -Sideline / -Restore run once its work (and any timers it needed) is done
function Stop-Headless {
    if ($script:Headless) { [System.Windows.Threading.Dispatcher]::CurrentDispatcher.InvokeShutdown() }
}

function Invoke-Later([int]$ms, [scriptblock]$Action) {
    $t = New-Object System.Windows.Threading.DispatcherTimer
    $t.Interval = [TimeSpan]::FromMilliseconds($ms)
    $t.Tag = $Action
    $t.add_Tick({ param($s, $e) $s.Stop(); Invoke-Safe $s.Tag })
    $t.Start()
}

# ---------------------------------------------------------------- UI updates
# Points a color property at a theme color by name, so it follows the theme when that changes
function Set-ThemeColor($element, [string]$property, [string]$key) {
    $dp = switch ($property) {
        'Fill'       { [System.Windows.Shapes.Shape]::FillProperty }
        'Background' { [System.Windows.Controls.Border]::BackgroundProperty }
        default      { [System.Windows.Controls.TextBlock]::ForegroundProperty }
    }
    $element.SetResourceReference($dp, $key)
}

function Set-Status([string]$msg, [string]$kind = 'info') {
    if ($script:Headless) {
        try { Add-Content -Path $ActivityLog -Value ("[{0}] {1}" -f (Get-Date -Format s), $msg) } catch {}
        return
    }
    $key = switch ($kind) { 'ok' { 'Ok' } 'warn' { 'Warn' } 'err' { 'Err' } default { 'TextMuted' } }
    Set-ThemeColor $StatusDot 'Fill' $key
    $StatusText.Text = $msg
}

# Memory in MB as last measured. Update-Stats fills it in, and the bars are drawn from it.
$script:Mem = @{ RamUsed = 0.0; RamTotal = 0.0; VramUsed = 0.0; VramTotal = 0.0 }

function Format-GB([double]$mb) { '{0:N1} GB' -f ($mb / 1024) }

function Get-Plural([int]$n) { if ($n -eq 1) { '' } else { 's' } }

# One memory bar: what stays in use, what sidelining would free, and what's free already.
# $cols and $labels are the bar's three columns and their captions, in that order.
function Set-MemoryBar($cols, $labels, [double]$used, [double]$total, [double]$freed) {
    if ($total -le 0) { return }
    $used  = [Math]::Min([Math]::Max($used, 0), $total)
    $freed = [Math]::Min([Math]::Max($freed, 0), $used)
    $parts = @(($used - $freed), $freed, ($total - $used))
    $texts = @(
        $(if ($freed -gt 0) { "$(Format-GB $parts[0]) stays in use" } else { "$(Format-GB $parts[0]) in use" }),
        "$(Format-GB $parts[1]) freed",
        "$(Format-GB $parts[2]) free now"
    )
    for ($i = 0; $i -lt 3; $i++) {
        $cols[$i].Width  = [System.Windows.GridLength]::new([Math]::Max($parts[$i], 0), [System.Windows.GridUnitType]::Star)
        $labels[$i].Text = $texts[$i]
        # a caption needs room: hide it when its slice is under about a tenth of the bar
        $labels[$i].Visibility = if (($parts[$i] / $total) -ge 0.1) { 'Visible' } else { 'Collapsed' }
    }
}

function Update-Bars {
    if ($script:Headless) { return }
    $sel  = @($script:Items | Where-Object { $_.Selected })
    $mb   = [double](($sel | Measure-Object -Property MemMB -Sum).Sum)
    $vmb  = [double](($sel | Measure-Object -Property VramMB -Sum).Sum)
    $m = $script:Mem
    Set-MemoryBar @($RamStaysCol, $RamFreedCol, $RamFreeCol) @($RamStaysText, $RamFreedText, $RamFreeText) $m.RamUsed $m.RamTotal $mb
    $VramRow.Visibility = if ($m.VramTotal -gt 0) { 'Visible' } else { 'Collapsed' }
    Set-MemoryBar @($VramStaysCol, $VramFreedCol, $VramFreeCol) @($VramStaysText, $VramFreedText, $VramFreeText) $m.VramUsed $m.VramTotal $vmb
}

# The headline, the list counts, the bars and the buttons: everything that depends on which apps are picked
function Update-Summary {
    if ($script:Headless) { return }
    $sel = @($script:Items | Where-Object { $_.Selected })
    $mb  = [double](($sel | Measure-Object -Property MemMB -Sum).Sum)
    $vmb = [double](($sel | Measure-Object -Property VramMB -Sum).Sum)
    $snap = Read-Json $SnapshotFile
    $out  = if ($snap -and $snap.Apps) { @($snap.Apps).Count } else { 0 }

    $KeepCount.Text  = [string]($script:Items.Count - $sel.Count)
    $CloseCount.Text = [string]$sel.Count

    # the VRAM half of the headline ("... and 1.6 GB VRAM") only shows when the picked apps hold some
    $HeadJoin.Text    = ''
    $HeadAccent2.Text = ''
    if ($sel.Count -gt 0) {
        $verb = if ($out -gt 0) { 'Closing' } else { 'Sidelining' }
        $more = if ($out -gt 0) { ' more' } else { '' }
        $HeadText.Text   = "$verb $($sel.Count)$more app$(Get-Plural $sel.Count) gives you back "
        $HeadAccent.Text = Format-Size $mb
        if ($vmb -ge 1) {
            $HeadJoin.Text    = ' and '
            $HeadAccent2.Text = "$(Format-Size $vmb) VRAM"
        }
    } elseif ($out -gt 0) {
        $since = ''
        try { $since = ' since ' + ([datetime]$snap.Since).ToString('h:mm tt') } catch {}
        $HeadText.Text   = "$out app$(Get-Plural $out) sidelined$since. "
        $HeadAccent.Text = 'Restore when you''re done.'
    } else {
        $HeadText.Text   = 'Pick the apps to sideline'
        $HeadAccent.Text = ''
    }
    $EnterBtn.IsEnabled = ($sel.Count -gt 0) -and (-not $script:Busy)
    Update-Bars
    Update-Empty
}

# Which of the two buttons is the next step, and what they say
function Update-Mode {
    if ($script:Headless) { return }
    $snap = Read-Json $SnapshotFile
    $apps = if ($snap -and $snap.Apps) { @($snap.Apps) } else { @() }
    $sel  = @($script:Items | Where-Object { $_.Selected }).Count
    if ($apps.Count -gt 0) {
        $RestoreBtn.Content   = "Restore $($apps.Count) app$(Get-Plural $apps.Count)"
        $RestoreBtn.IsEnabled = -not $script:Busy
        $EnterBtn.Content     = if ($sel -gt 0) { "Close $sel more" } else { 'Close more' }
        # Restore is the next thing to do, so it gets the highlight
        $RestoreBtn.Style     = $script:window.FindResource('Primary')
        $EnterBtn.Style       = $script:window.FindResource('Btn')
    } else {
        $RestoreBtn.Content   = 'Restore'
        $RestoreBtn.IsEnabled = $false
        $EnterBtn.Content     = if ($sel -gt 0) { "Sideline $sel app$(Get-Plural $sel)" } else { 'Sideline apps' }
        $RestoreBtn.Style     = $script:window.FindResource('Btn')
        $EnterBtn.Style       = $script:window.FindResource('Primary')
    }
    Update-Summary
}

function Update-Stats {
    if ($script:Headless) { return }
    try {
        $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
        $script:Mem.RamTotal = $os.TotalVisibleMemorySize / 1024
        $script:Mem.RamUsed  = $script:Mem.RamTotal - ($os.FreePhysicalMemory / 1024)
    } catch {}
    $v = Get-Vram
    if ($v -and $v.Total -gt 0) {
        $script:Mem.VramTotal = [double]$v.Total
        $script:Mem.VramUsed  = [double]$v.Used
    } else {
        $script:Mem.VramTotal = 0.0
        $script:Mem.VramUsed  = 0.0
    }
    Update-Bars
}

function Update-Empty {
    if ($script:Headless) { return }
    $KeepEmpty.Visibility  = if ($script:KeepView.IsEmpty)  { 'Visible' } else { 'Collapsed' }
    $CloseEmpty.Visibility = if ($script:CloseView.IsEmpty) { 'Visible' } else { 'Collapsed' }
    $KeepEmpty.Text = if ($script:SearchText) { "No running apps match `"$($script:SearchText)`"." }
                      elseif ($script:Items.Count -eq 0) { 'No apps to show. Hit refresh to look again.' }
                      else { 'Every app is set to be sidelined.' }
}

# Moves apps between the two lists after their switches change. Several changes in a row
# (Sideline all, a profile switch) are handled in one go a moment later.
function Request-ListRefresh {
    if ($script:RefreshQueued) { return }
    $script:RefreshQueued = $true
    Invoke-Later 0 {
        $script:RefreshQueued = $false
        Save-Settings
        Update-Lists
    }
}

function Update-Lists {
    if ($script:Headless) { return }
    $script:KeepView.Refresh()
    $script:CloseView.Refresh()
    Update-Mode
}

function Load-Apps {
    $groups = @{}
    foreach ($p in (Get-SessionProcesses)) {
        if (-not (Test-Candidate $p)) { continue }
        $n = Get-BaseName $p
        if (-not $groups.ContainsKey($n)) { $groups[$n] = New-Object System.Collections.ArrayList }
        [void]$groups[$n].Add($p)
    }

    $gpu = [Sideline.Native]::GpuDedicatedByPid()

    $list = foreach ($n in @($groups.Keys)) {
        $ps   = $groups[$n]
        $path = $ps[0].ExecutablePath
        $mem  = 0.0
        $vram = 0.0
        foreach ($x in $ps) {
            $mem += [double]$x.WorkingSetSize
            $g = 0L
            if ($gpu.TryGetValue([int]$x.ProcessId, [ref]$g)) { $vram += [double]$g }
        }
        $mb = $mem / 1MB
        $vmb = $vram / 1MB

        $desc = $null
        try { $desc = [Diagnostics.FileVersionInfo]::GetVersionInfo($path).FileDescription } catch {}
        if ([string]::IsNullOrWhiteSpace($desc) -or $desc.Length -gt 48) { $desc = $n }

        $item = New-Object Sideline.AppItem
        $item.Name     = $n
        $item.Title    = $desc.Trim()
        $item.Subtitle = if ($ps.Count -gt 1) { "$n.exe  ·  $($ps.Count) processes" } else { "$n.exe" }
        $item.Path     = $path
        $item.MemMB    = $mb
        $item.MemText  = Format-Size $mb
        $item.VramMB   = $vmb
        $item.VramText = Format-Size $vmb
        $item.Icon     = Get-AppIcon $path
        $item.Selected  = $script:CloseList.Contains($n)
        $item.NoRestore = $script:NoRestore.Contains($n)
        $item
    }

    $script:Items.Clear()
    foreach ($i in @($list | Sort-Object -Property @{ Expression = { $_.MemMB + $_.VramMB } } -Descending)) {
        $i.add_PropertyChanged({
            param($s, $e)
            if ($e.PropertyName -eq 'NoRestore') {
                if ($s.NoRestore) { [void]$script:NoRestore.Add($s.Name) } else { [void]$script:NoRestore.Remove($s.Name) }
                Save-Settings
                return
            }
            if ($s.Selected) { [void]$script:CloseList.Add($s.Name) } else { [void]$script:CloseList.Remove($s.Name) }
            Request-ListRefresh
        })
        $script:Items.Add($i)
    }
    Update-Mode
}

# ---------------------------------------------------------------- actions
function Start-Sideline {
    $targets = @($script:Items | Where-Object { $_.Selected })
    if ($targets.Count -eq 0) {
        Set-Status $(if ($script:Headless) { "Nothing to close: none of the $($script:ActiveProfile) profile's apps are running." } else { 'Switch on at least one app to close.' }) 'warn'
        Stop-Headless
        return
    }

    $script:Busy = $true
    Update-Summary; Update-Mode

    $names = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($t in $targets) { [void]$names.Add($t.Name) }
    $script:LastFreed = ($targets | Measure-Object -Property MemMB -Sum).Sum
    $script:LastFreedVram = ($targets | Measure-Object -Property VramMB -Sum).Sum
    $script:LastNoRestore = @($targets | Where-Object { $script:NoRestore.Contains($_.Name) }).Count

    # 1) Snapshot how to relaunch each app (only the "root" process of each app)
    $procs = Get-SessionProcesses
    $byPid = @{}
    foreach ($p in $procs) { $byPid[[int]$p.ProcessId] = $p }

    $snap    = Read-Json $SnapshotFile
    $entries = New-Object System.Collections.ArrayList
    if ($snap -and $snap.Apps) { foreach ($a in @($snap.Apps)) { [void]$entries.Add($a) } }
    $since = if ($snap -and $snap.Since -and $entries.Count) { $snap.Since } else { (Get-Date).ToString('o') }

    foreach ($p in $procs) {
        if (-not (Test-Candidate $p)) { continue }
        $n = Get-BaseName $p
        if (-not $names.Contains($n)) { continue }
        $par = $byPid[[int]$p.ParentProcessId]
        if ($par -and $names.Contains((Get-BaseName $par))) { continue }   # launched by another app we're closing
        if ($script:NoRestore.Contains($n)) { continue }                     # close it, but don't bring it back
        if (@($entries | Where-Object { $_.Path -eq $p.ExecutablePath }).Count) { continue }
        $title = ($targets | Where-Object { $_.Name -eq $n } | Select-Object -First 1).Title
        $entry = [pscustomobject]@{
            Name  = $n
            Title = $title
            Path  = $p.ExecutablePath
            Args  = (Get-SafeLaunchArgs $p.CommandLine)
        }
        $launcher = Get-StableLauncher $entry.Path $entry.Args
        if ($launcher) {
            $entry | Add-Member -NotePropertyName LauncherPath -NotePropertyValue $launcher.Path
            $entry | Add-Member -NotePropertyName LauncherArgs -NotePropertyValue $launcher.Args
        }
        [void]$entries.Add($entry)
    }
    Write-Json ([pscustomobject]@{ Since = $since; Apps = @($entries) }) $SnapshotFile

    # 2) Close politely: windowed apps get their main window closed, tray apps get WM_CLOSE sent to
    #    their hidden windows. Anything still running when the deadline passes is ended, unless it
    #    is showing a window (probably asking to save something).
    $script:Pending  = New-Object System.Collections.ArrayList
    $script:NoWindow = New-Object System.Collections.ArrayList
    $mySid = [Diagnostics.Process]::GetCurrentProcess().SessionId
    foreach ($n in $names) {
        if ($script:Hidden.Contains($n)) { continue }   # protected since it was switched on
        $ps = @(Get-Process -Name $n -ErrorAction SilentlyContinue | Where-Object {
            $_.SessionId -eq $mySid -and $_.Id -ne $PID -and
            -not ($_.Path -and $_.Path.StartsWith($env:WINDIR, [StringComparison]::OrdinalIgnoreCase))
        })
        foreach ($p in $ps) {
            $asked = 0
            try {
                if ($p.MainWindowHandle -ne [IntPtr]::Zero -and $p.CloseMainWindow()) { $asked = 1 }
                else { $asked = [Sideline.Native]::RequestClose($p.Id) }
            } catch {}
            # nothing to ask (a helper with no windows at all): its parent usually takes it down,
            # otherwise it is ended after a short grace period instead of the full deadline
            if ($asked -eq 0) { [void]$script:NoWindow.Add($p) }
            [void]$script:Pending.Add($p)
        }
    }

    $script:GraceDeadline = (Get-Date).AddSeconds(1.5)
    $script:CloseDeadline = (Get-Date).AddSeconds(6)
    Set-Status ("Closing {0} app{1}…" -f $names.Count, $(if ($names.Count -eq 1) { '' } else { 's' })) 'info'
    $script:CloseTimer.Start()
}

function Complete-Close {
    if ($script:NoWindow.Count -and (Get-Date) -ge $script:GraceDeadline) {
        foreach ($p in $script:NoWindow) { if (Test-Alive $p) { try { $p.Kill() } catch {} } }
        $script:NoWindow.Clear()
    }
    $alive = @($script:Pending | Where-Object { Test-Alive $_ })
    if ($alive.Count -gt 0 -and (Get-Date) -lt $script:CloseDeadline) { return }
    $script:CloseTimer.Stop()

    $waiting = New-Object 'System.Collections.Generic.HashSet[string]'
    $denied  = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($p in $alive) {
        $win = $false
        try { $p.Refresh(); $win = $p.MainWindowHandle -ne [IntPtr]::Zero } catch {}
        if ($win) { [void]$waiting.Add($p.ProcessName); continue }   # probably asking to save something
        try { $p.Kill() } catch {}
    }
    Start-Sleep -Milliseconds 300
    foreach ($p in $alive) { if ((Test-Alive $p) -and -not $waiting.Contains($p.ProcessName)) { [void]$denied.Add($p.ProcessName) } }

    $script:Busy = $false
    $msg  = "Apps sidelined. Freed about $(Format-Size $script:LastFreed) of RAM"
    $msg += $(if ($script:LastFreedVram -ge 1) { " and $(Format-Size $script:LastFreedVram) of VRAM." } else { '.' })
    if ($script:LastNoRestore) { $msg += " $($script:LastNoRestore) won't come back on Restore." }
    $kind = 'ok'
    if ($waiting.Count) { $msg += " Waiting on you: $(@($waiting) -join ', ') (unsaved work?)."; $kind = 'warn' }
    if ($denied.Count)  { $msg += " Couldn't close $(@($denied) -join ', ') - try Restart as administrator in the settings menu."; $kind = 'warn' }
    Set-Status $msg $kind

    Update-Mode
    if ($script:Headless) { Stop-Headless; return }
    Invoke-Later 800 { Load-Apps; Update-Stats }
}

# When Sideline runs as admin, anything it starts directly would inherit admin rights. Handing the
# launch to the already-running Explorer shell starts it as a normal user instead. Explorer can't
# pass arguments, so apps that need them go through a temporary shortcut that carries them.
$script:TempLinkDir = Join-Path $env:TEMP 'Sideline'

function Start-Unelevated([string]$file, [string]$arguments, [string]$workDir) {
    $target = $file
    if ($arguments) {
        if (-not (Test-Path -LiteralPath $script:TempLinkDir)) { New-Item -ItemType Directory -Path $script:TempLinkDir | Out-Null }
        $target = Join-Path $script:TempLinkDir ('restore-{0}.lnk' -f [guid]::NewGuid().ToString('N'))
        $ws  = New-Object -ComObject WScript.Shell
        $lnk = $ws.CreateShortcut($target)
        $lnk.TargetPath       = $file
        $lnk.Arguments        = $arguments
        $lnk.WorkingDirectory = $workDir
        $lnk.Save()
    }
    Start-Process -FilePath "$env:WINDIR\explorer.exe" -ArgumentList "`"$target`"" -ErrorAction Stop
}

function Remove-TempLinks([int]$olderThanSeconds = 0) {
    if (-not (Test-Path -LiteralPath $script:TempLinkDir)) { return }
    $cutoff = (Get-Date).AddSeconds(-$olderThanSeconds)
    Get-ChildItem -LiteralPath $script:TempLinkDir -Filter 'restore-*.lnk' -ErrorAction SilentlyContinue |
        Where-Object { $_.LastWriteTime -lt $cutoff } |
        Remove-Item -Force -ErrorAction SilentlyContinue
}

function Start-App([string]$file, [string]$arguments) {
    $wd = Split-Path -Parent $file
    if ($script:IsAdmin) { Start-Unelevated $file $arguments $wd; return }
    $sp = @{ FilePath = $file; WorkingDirectory = $wd; ErrorAction = 'Stop' }
    if ($arguments) { $sp.ArgumentList = $arguments }
    if ($script:RestoreMinimized) { $sp.WindowStyle = 'Minimized' }   # a hint; the watcher below does the rest
    Start-Process @sp
}

# "Restore minimized": many apps ignore the minimized hint or open a splash or login window later,
# so for a while after a restore, any new window from a restored app's folder gets minimized once.
function Start-MinimizeWatch([string[]]$folders, [int]$seconds = 20) {
    $folders = @($folders | Where-Object { $_ } | ForEach-Object { $_.TrimEnd('\') + '\' } |
        Where-Object { $_.Length -gt 3 } | Select-Object -Unique)   # never a whole drive
    if (-not $folders.Count) { return }
    $script:MinFolders  = [string[]]$folders
    $script:MinSeen     = New-Object 'System.Collections.Generic.HashSet[long]'
    $script:MinDeadline = (Get-Date).AddSeconds($seconds)
    if (-not $script:MinTimer) {
        $script:MinTimer = New-Object System.Windows.Threading.DispatcherTimer
        $script:MinTimer.Interval = [TimeSpan]::FromMilliseconds(400)
        $script:MinTimer.add_Tick({
            if ((Get-Date) -gt $script:MinDeadline) { $script:MinTimer.Stop(); return }
            try { [void][Sideline.Native]::MinimizeWindowsFrom($script:MinFolders, $script:MinSeen) } catch {}
        })
    }
    $script:MinTimer.Start()
}

# The folder whose processes belong to a restored app (the launcher's folder for Squirrel apps,
# since their windows come from the versioned app-x.y.z subfolder)
function Get-AppFolder($a) {
    if ($a.PSObject.Properties['LauncherPath'] -and $a.LauncherPath) { return (Split-Path -Parent $a.LauncherPath) }
    if ($a.Path) { return (Split-Path -Parent $a.Path) }
    return $null
}

# Start one snapshot entry. Tries the exe it was closed from, then a stable launcher saved with it
# (for apps that move on update), then a Start menu shortcut to an exe of the same name.
function Restore-Entry($a) {
    if ($a.Path -and (Test-Path -LiteralPath $a.Path)) { Start-App $a.Path $a.Args; return $true }
    if ($a.PSObject.Properties['LauncherPath'] -and $a.LauncherPath -and (Test-Path -LiteralPath $a.LauncherPath)) {
        Start-App $a.LauncherPath $a.LauncherArgs; return $true
    }
    $lnk = Find-StartMenuShortcut $a.Path
    if ($lnk) { Start-App $lnk ''; return $true }
    return $false
}

function Restore-Apps {
    $snap = Read-Json $SnapshotFile
    $apps = if ($snap -and $snap.Apps) { @($snap.Apps) } else { @() }
    if ($apps.Count -eq 0) {
        if ($script:Headless) { Set-Status 'Nothing to restore.'; Stop-Headless }
        Update-Mode
        return
    }

    $running = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($p in (Get-SessionProcesses)) { if ($p.ExecutablePath) { [void]$running.Add($p.ExecutablePath) } }

    $ok = 0
    $failed = New-Object System.Collections.ArrayList
    foreach ($a in $apps) {
        if ($a.Path -and $running.Contains($a.Path)) { $ok++; continue }
        $started = $false
        try { $started = Restore-Entry $a } catch { Write-Log ("Restore {0}: {1}" -f $a.Path, $_.Exception.Message) }
        if ($started) { $ok++ } else { [void]$failed.Add($a) }
    }

    if ($failed.Count) {
        # keep what didn't start, so Restore can be retried (e.g. after reconnecting a drive)
        Write-Json ([pscustomobject]@{ Since = $snap.Since; Apps = @($failed) }) $SnapshotFile
        $names = @($failed | ForEach-Object { $_.Title }) -join ', '
        Set-Status ("Restored {0} app{1}. Couldn't start: {2}. {3} still listed, so you can hit Restore to try again." -f $ok, $(if ($ok -eq 1) { '' } else { 's' }), $names, $(if ($failed.Count -eq 1) { "It's" } else { "They're" })) 'warn'
    } else {
        Remove-Item -LiteralPath $SnapshotFile -ErrorAction SilentlyContinue
        Set-Status ("Back to normal. Restored {0} app{1}." -f $ok, $(if ($ok -eq 1) { '' } else { 's' })) 'ok'
    }
    Update-Mode
    if ($script:RestoreMinimized) {
        $started = @($apps | Where-Object { $failed -notcontains $_ })
        Start-MinimizeWatch @($started | ForEach-Object { Get-AppFolder $_ })
    }
    if ($script:Headless) {
        # stay alive long enough for the minimize watcher and temp shortcut clean-up
        Invoke-Later 21000 { Remove-TempLinks 15; Stop-Headless }
        return
    }
    Invoke-Later 3000 { Load-Apps; Update-Stats }
    Invoke-Later 20000 { Remove-TempLinks 15 }
}

# ---------------------------------------------------------------- menus and dialogs
$script:IconFont     = 'Segoe Fluent Icons, Segoe MDL2 Assets'
$script:MenuOwner    = $null
$script:MenuClosedAt = [datetime]::MinValue
$script:DialogAction = $null
$script:DialogContext = $null

function New-MenuText([string]$text, [double]$size = 12.5) {
    $t = New-Object System.Windows.Controls.TextBlock
    $t.Text = $text
    $t.FontSize = $size
    $t.VerticalAlignment = 'Center'
    return $t
}

# One clickable row of a drop-down menu. $item is a hashtable:
#   Text, Action (scriptblock, sees $item), and optionally Glyph (icon character), Swatch (theme
#   name to preview), Checked, Disabled, Tip, KeepOpen (don't close the menu on click)
function New-MenuRow($item) {
    $row = [System.Windows.Controls.DockPanel]::new()   # not New-Object: it becomes a button's Content, which takes any object
    $row.LastChildFill = $true

    $check = New-MenuText ([string][char]0xE73E) 11
    $check.FontFamily = New-Object System.Windows.Media.FontFamily $script:IconFont
    $check.Margin = '10,0,2,0'
    $check.Visibility = if ($item.Checked) { 'Visible' } else { 'Hidden' }
    Set-ThemeColor $check 'Foreground' 'AccentText'
    [System.Windows.Controls.DockPanel]::SetDock($check, 'Right')
    [void]$row.Children.Add($check)

    if ($item.Swatch) {
        # a little preview of the theme: its background with its accent color on top
        $t = $script:Themes[$item.Swatch]
        $sw = New-Object System.Windows.Controls.Border
        $sw.Width = 30; $sw.Height = 20
        $sw.CornerRadius = New-Object System.Windows.CornerRadius 6
        $sw.Background  = Get-Brush $t.Win
        $sw.BorderBrush = Get-Brush $t.Stroke
        $sw.BorderThickness = New-Object System.Windows.Thickness 1
        $sw.Margin = '0,0,11,0'
        $bar = New-Object System.Windows.Controls.Border
        $bar.Width = 16; $bar.Height = 6
        $bar.CornerRadius = New-Object System.Windows.CornerRadius 3
        $bar.Background = Get-Brush $t.Accent
        $sw.Child = $bar
        [void]$row.Children.Add($sw)
    } elseif ($item.Glyph) {
        $g = New-MenuText ([string]$item.Glyph) 13
        $g.FontFamily = New-Object System.Windows.Media.FontFamily $script:IconFont
        $g.Width = 30
        $g.Margin = '0,0,11,0'
        $g.TextAlignment = 'Center'
        Set-ThemeColor $g 'Foreground' 'TextMuted'
        [void]$row.Children.Add($g)
    }
    [void]$row.Children.Add((New-MenuText $item.Text))

    $b = New-Object System.Windows.Controls.Button
    $b.Style     = $script:window.FindResource('MenuRow')
    $b.Content   = $row
    $b.Tag       = $item
    $b.IsEnabled = -not $item.Disabled
    if ($item.Tip) { $b.ToolTip = $item.Tip }
    $b.add_Click({
        param($s, $e)
        $item = $s.Tag
        if (-not $item.KeepOpen) { $MenuPopup.IsOpen = $false }
        Invoke-Safe $item.Action
    })
    return $b
}

# Opens the drop-down under $target. $items are rows (see New-MenuRow), @{ Header = 'TEXT' } or @{ Separator = $true }.
function Show-Menu($target, [object[]]$items, [switch]$AlignRight) {
    $MenuPanel.Children.Clear()
    foreach ($item in $items) {
        if ($item.Header) {
            $h = New-MenuText $item.Header 10.5
            $h.FontWeight = 'Bold'
            $h.Margin = '10,7,10,5'
            Set-ThemeColor $h 'Foreground' 'TextMuted'
            [void]$MenuPanel.Children.Add($h)
        } elseif ($item.Separator) {
            $line = New-Object System.Windows.Controls.Border
            $line.Height = 1
            $line.Margin = '6,5,6,5'
            Set-ThemeColor $line 'Background' 'Stroke'
            [void]$MenuPanel.Children.Add($line)
        } else {
            [void]$MenuPanel.Children.Add((New-MenuRow $item))
        }
    }
    $script:MenuOwner = $target
    $MenuPopup.PlacementTarget  = $target
    # the popup is 242 wide including the 10 of shadow on each side
    $MenuPopup.HorizontalOffset = if ($AlignRight) { $target.ActualWidth - 232 } else { -10 }
    $MenuPopup.VerticalOffset   = -4
    $MenuPopup.IsOpen = $true
}

# Clicking a menu's own button while the menu is open closes it (the click lands outside the
# popup). Without this check the same click would open it straight back up.
function Test-MenuJustClosed($target) {
    return ($script:MenuOwner -eq $target) -and (((Get-Date) - $script:MenuClosedAt).TotalMilliseconds -lt 400)
}

function Show-ThemeMenu {
    $items = @(@{ Header = 'COLOR THEME' })
    foreach ($k in $script:Themes.Keys) {
        $items += @{ Text = $k; Swatch = $k; Value = $k; Checked = ($script:ThemeName -eq $k); KeepOpen = $true
                     Action = { Select-Theme $item.Value } }
    }
    $items += @{ Separator = $true }
    $items += @{ Text = 'Match Windows'; Glyph = [char]0xE7F4; Value = $AutoTheme; KeepOpen = $true
                 Checked = ($script:ThemeName -eq $AutoTheme)
                 Tip = 'Daylight when Windows apps are set to light, Midnight when they are set to dark'
                 Action = { Select-Theme $item.Value } }
    Show-Menu $ThemeBtn $items -AlignRight
}

function Select-Theme([string]$name) {
    Set-Theme $name
    Save-Settings
    Show-ThemeMenu   # redraw so the tick moves
}

function Show-SettingsMenu {
    $items = @(
        @{ Header = 'SETTINGS' }
        @{ Text = 'Restore apps minimized'; Glyph = [char]0xE921; Checked = $script:RestoreMinimized; KeepOpen = $true
           Tip = 'Minimize the windows that restored apps open, for 20 seconds after Restore'
           Action = { $script:RestoreMinimized = -not $script:RestoreMinimized; Save-Settings; Show-SettingsMenu } }
        @{ Separator = $true }
        @{ Text = 'Add desktop shortcut'; Glyph = [char]0xE71B; Action = { New-DesktopShortcut } }
        @{ Text = 'Open settings folder'; Glyph = [char]0xE8B7
           Tip = 'settings.json, the snapshot and the logs'
           Action = { Start-Process explorer.exe -ArgumentList "`"$DataDir`"" } }
    )
    if (-not $script:IsAdmin) {
        $items += @{ Text = 'Restart as administrator'; Glyph = [char]0xE7EF
                     Tip = 'Lets Sideline see and close apps that run with admin rights (some RGB / peripheral software)'
                     Action = { Restart-AsAdmin } }
    }
    Show-Menu $SettingsBtn $items -AlignRight
}

# A question asked inside the window. $onOk runs when it's accepted and gets the typed text
# (empty for a plain yes / no) and $context.
function Show-Dialog([string]$title, [string]$text, [string]$okText, [scriptblock]$onOk,
                     $context = $null, [switch]$AskText, [string]$value = '') {
    $script:DialogAction  = $onOk
    $script:DialogContext = $context
    $DialogTitle.Text  = $title
    $DialogText.Text   = $text
    $DialogOk.Content  = $okText
    $DialogInput.Text  = $value
    $DialogInputWrap.Visibility = if ($AskText) { 'Visible' } else { 'Collapsed' }
    $Dialog.Visibility = 'Visible'
    if ($AskText) { Invoke-Later 40 { [void]$DialogInput.Focus(); $DialogInput.SelectAll() } }
}

function Close-Dialog {
    $Dialog.Visibility    = 'Collapsed'
    $script:DialogAction  = $null
    $script:DialogContext = $null
}

function Confirm-Dialog {
    if ($Dialog.Visibility -ne 'Visible') { return }
    $action  = $script:DialogAction
    $context = $script:DialogContext
    $value   = $DialogInput.Text
    Close-Dialog
    if ($action) { & $action $value $context }
}

# ---------------------------------------------------------------- profiles
# Trims a typed profile name. Returns nothing (and says why) if it can't be used.
function Get-CleanProfileName([string]$name) {
    if ($name) { $name = $name.Trim() }
    if (-not $name) { return $null }
    if ($name -match '["\\]') { Set-Status 'Profile names can''t contain quotes or backslashes.' 'warn'; return $null }
    return $name
}

function Switch-Profile([string]$name) {
    Select-Profile $name
    Save-Settings
    Update-ProfileBar
    Load-Apps
    Set-Status "Switched to the $($script:ActiveProfile) profile."
}

function Add-SidelineProfile([string]$name) {
    $n = Get-CleanProfileName $name
    if (-not $n) { return }
    if (Find-ProfileName $n) { Set-Status "There's already a profile called $n." 'warn'; return }
    $script:Profiles[$n] = New-ProfileData @($script:CloseList) @($script:NoRestore)
    Switch-Profile $n
}

function Rename-SidelineProfile([string]$old, [string]$name) {
    $n = Get-CleanProfileName $name
    if (-not $n -or $n -ceq $old) { return }
    if ((Find-ProfileName $n) -and -not ($n -ieq $old)) { Set-Status "There's already a profile called $n." 'warn'; return }
    $copy = [ordered]@{}
    foreach ($k in $script:Profiles.Keys) { if ($k -eq $old) { $copy[$n] = $script:Profiles[$k] } else { $copy[$k] = $script:Profiles[$k] } }
    $script:Profiles = $copy
    Switch-Profile $(if ($script:ActiveProfile -eq $old) { $n } else { $script:ActiveProfile })
}

function Remove-SidelineProfile([string]$name) {
    if ($script:Profiles.Count -le 1) { Set-Status 'You need at least one profile.' 'warn'; return }
    $script:Profiles.Remove($name)
    Switch-Profile $(if ($script:ActiveProfile -eq $name) { @($script:Profiles.Keys)[0] } else { $script:ActiveProfile })
}

function Show-NewProfileDialog {
    Show-Dialog 'New profile' 'It starts with the apps that are in the sidelining list now.' 'Create' -AskText `
        -onOk { param($value, $context) Add-SidelineProfile $value }
}

function Show-RenameProfileDialog([string]$name) {
    Show-Dialog 'Rename profile' "New name for the $name profile." 'Rename' -AskText -value $name -context $name `
        -onOk { param($value, $context) Rename-SidelineProfile $context $value }
}

function Show-DeleteProfileDialog([string]$name) {
    if ($script:Profiles.Count -le 1) { Set-Status 'You need at least one profile.' 'warn'; return }
    Show-Dialog "Delete the $name profile?" 'Its list of apps to close will be forgotten. Apps that are sidelined right now can still be restored.' 'Delete' `
        -context $name -onOk { param($value, $context) Remove-SidelineProfile $context }
}

function Show-ProfileMenu {
    $items = @(@{ Header = 'PROFILE' })
    foreach ($k in @($script:Profiles.Keys)) {
        $items += @{ Text = $k; Value = $k; Checked = ($k -eq $script:ActiveProfile)
                     Action = { if ($item.Value -ne $script:ActiveProfile) { Switch-Profile $item.Value } } }
    }
    $active = $script:ActiveProfile
    $items += @{ Separator = $true }
    $items += @{ Text = 'New profile'; Glyph = [char]0xE710; Tip = 'Starts with the apps that are in the sidelining list now'
                 Action = { Show-NewProfileDialog } }
    $items += @{ Text = "Rename $active"; Glyph = [char]0xE8AC; Action = { Show-RenameProfileDialog $script:ActiveProfile } }
    $items += @{ Text = "Delete $active"; Glyph = [char]0xE74D; Disabled = ($script:Profiles.Count -le 1)
                 Action = { Show-DeleteProfileDialog $script:ActiveProfile } }
    Show-Menu $ProfileBtn $items
}

# The profile button in the title bar shows which profile is active
function Update-ProfileBar {
    if ($script:Headless -or -not $ProfileBtn) { return }
    $ProfileBtn.Content = "$($script:ActiveProfile) profile"
}

function New-DesktopShortcut {
    if (-not $PSCommandPath) { Set-Status 'Save the script to a file first.' 'warn'; return }
    $ws  = New-Object -ComObject WScript.Shell
    $lnkPath = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Sideline.lnk'
    $lnk = $ws.CreateShortcut($lnkPath)
    if ($script:Launcher) {
        $lnk.TargetPath   = $script:Launcher
        $lnk.IconLocation = "$($script:Launcher),0"
    } else {
        $lnk.TargetPath   = "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe"
        $lnk.Arguments    = "-NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$PSCommandPath`""
        $lnk.IconLocation = "$env:WINDIR\System32\imageres.dll,76"
    }
    $lnk.WorkingDirectory = Split-Path -Parent $PSCommandPath
    $lnk.Description      = 'Close background apps for local AI, restore them after'
    $lnk.Save()
    Set-Status 'Shortcut added to your desktop. Right-click it to pin to Start or the taskbar.' 'ok'
}

function Restart-AsAdmin {
    if ($script:Launcher) {
        Start-Process -FilePath $script:Launcher -Verb RunAs -ErrorAction Stop
        $window.Close()
        return
    }
    Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$PSCommandPath`"" -ErrorAction Stop
    $window.Close()
}

# ---------------------------------------------------------------- XAML
# Colors are never written here. Everything asks for a theme color by name with DynamicResource,
# and Set-Theme supplies the brushes.
$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Sideline" Width="948" Height="700" MinWidth="820" MinHeight="520"
        WindowStartupLocation="CenterScreen" WindowStyle="None" AllowsTransparency="True"
        Background="Transparent" ResizeMode="CanResize"
        FontFamily="Segoe UI Variable Text, Segoe UI" UseLayoutRounding="True"
        TextOptions.TextFormattingMode="Display">
  <WindowChrome.WindowChrome>
    <WindowChrome CaptionHeight="0" ResizeBorderThickness="10" GlassFrameThickness="0" CornerRadius="0"/>
  </WindowChrome.WindowChrome>

  <Window.Resources>
    <!-- Outlined button -->
    <Style x:Key="Btn" TargetType="Button">
      <Setter Property="Foreground" Value="{DynamicResource Text}"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="BorderBrush" Value="{DynamicResource Stroke}"/>
      <Setter Property="Padding" Value="18,0"/>
      <Setter Property="Height" Value="44"/>
      <Setter Property="FontSize" Value="14"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Focusable" Value="False"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="b" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                    BorderThickness="1" CornerRadius="12" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="Opacity" Value="0.86"/></Trigger>
              <Trigger Property="IsPressed" Value="True"><Setter TargetName="b" Property="Opacity" Value="0.7"/></Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter TargetName="b" Property="Opacity" Value="0.45"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- The one highlighted action -->
    <Style x:Key="Primary" TargetType="Button" BasedOn="{StaticResource Btn}">
      <Setter Property="Background" Value="{DynamicResource MainBtn}"/>
      <Setter Property="BorderBrush" Value="Transparent"/>
      <Setter Property="Foreground" Value="{DynamicResource OnMainBtn}"/>
      <Setter Property="Padding" Value="22,0"/>
    </Style>

    <!-- Quiet text button -->
    <Style x:Key="Ghost" TargetType="Button">
      <Setter Property="Foreground" Value="{DynamicResource TextMuted}"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Padding" Value="8,5"/>
      <Setter Property="FontSize" Value="12"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Focusable" Value="False"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="b" Background="{TemplateBinding Background}" CornerRadius="8" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="b" Property="Background" Value="{DynamicResource Hover}"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- Text button that sits on the colored sidelining list -->
    <Style x:Key="GhostOnAccent" TargetType="Button" BasedOn="{StaticResource Ghost}">
      <Setter Property="Foreground" Value="{DynamicResource OnPanel}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="b" Background="Transparent" CornerRadius="8" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="b" Property="Background" Value="{DynamicResource PanelLine}"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- Icon buttons in the title bar and list header -->
    <Style x:Key="Icon" TargetType="Button" BasedOn="{StaticResource Ghost}">
      <Setter Property="FontFamily" Value="Segoe Fluent Icons, Segoe MDL2 Assets"/>
      <Setter Property="FontWeight" Value="Normal"/>
      <Setter Property="FontSize" Value="14"/>
      <Setter Property="Width" Value="40"/>
      <Setter Property="Height" Value="34"/>
      <Setter Property="Padding" Value="0"/>
    </Style>

    <Style x:Key="CloseIcon" TargetType="Button" BasedOn="{StaticResource Icon}">
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="b" Background="Transparent" CornerRadius="8">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="b" Property="Background" Value="{DynamicResource Err}"/>
                <Setter Property="Foreground" Value="White"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- A row in a drop-down menu -->
    <Style x:Key="MenuRow" TargetType="Button">
      <Setter Property="Foreground" Value="{DynamicResource Text}"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Focusable" Value="False"/>
      <Setter Property="HorizontalContentAlignment" Value="Stretch"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="b" Background="Transparent" CornerRadius="8" Padding="10,8">
              <ContentPresenter HorizontalAlignment="Stretch" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="Background" Value="{DynamicResource Hover}"/></Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter TargetName="b" Property="Opacity" Value="0.4"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- Column captions above each list -->
    <Style x:Key="ColHead" TargetType="TextBlock">
      <Setter Property="FontSize" Value="10.5"/>
      <Setter Property="FontWeight" Value="Bold"/>
      <Setter Property="Foreground" Value="{DynamicResource TextMuted}"/>
      <Setter Property="VerticalAlignment" Value="Center"/>
    </Style>

    <!-- Caption inside a slice of a memory bar -->
    <Style x:Key="BarText" TargetType="TextBlock">
      <Setter Property="FontSize" Value="12"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Margin" Value="10,0,6,0"/>
      <Setter Property="VerticalAlignment" Value="Center"/>
      <Setter Property="TextTrimming" Value="CharacterEllipsis"/>
    </Style>

    <!-- Slim scrollbar. It always keeps its 6 pixels so rows line up with the column captions. -->
    <Style TargetType="ScrollBar">
      <Setter Property="Width" Value="6"/>
      <Setter Property="MinWidth" Value="6"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Foreground" Value="{DynamicResource Stroke}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ScrollBar">
            <Track x:Name="PART_Track" IsDirectionReversed="True" Orientation="{TemplateBinding Orientation}">
              <Track.Thumb>
                <Thumb>
                  <Thumb.Template>
                    <ControlTemplate TargetType="Thumb">
                      <Border CornerRadius="3" Background="{Binding Foreground, RelativeSource={RelativeSource AncestorType=ScrollBar}}"/>
                    </ControlTemplate>
                  </Thumb.Template>
                </Thumb>
              </Track.Thumb>
            </Track>
            <ControlTemplate.Triggers>
              <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>

  <Grid Margin="14">
    <!-- shadow + background -->
    <Border CornerRadius="16" Background="{DynamicResource Win}">
      <Border.Effect><DropShadowEffect BlurRadius="28" ShadowDepth="0" Opacity="0.45" Color="Black"/></Border.Effect>
    </Border>

    <Border CornerRadius="16" BorderBrush="{DynamicResource Stroke}" BorderThickness="1">
      <Grid>
        <Grid.RowDefinitions>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="*"/>
          <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <!-- Title bar: name and profile on the left, look and settings on the right, window buttons last -->
        <Grid x:Name="TitleBar" Background="Transparent" Height="56">
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="Auto"/>
            <ColumnDefinition Width="Auto"/>
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="Auto"/>
          </Grid.ColumnDefinitions>
          <TextBlock Text="Sideline" FontSize="16" FontWeight="Bold" Foreground="{DynamicResource Text}"
                     VerticalAlignment="Center" Margin="28,0,14,0"/>
          <Button x:Name="ProfileBtn" Grid.Column="1" Cursor="Hand" Focusable="False" VerticalAlignment="Center"
                  ToolTip="Switch profile, or add, rename and delete profiles">
            <Button.Template>
              <ControlTemplate TargetType="Button">
                <Border x:Name="b" Height="34" CornerRadius="17" Padding="14,0,12,0" Background="{DynamicResource Surface}"
                        BorderBrush="{DynamicResource Stroke}" BorderThickness="1">
                  <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                    <TextBlock x:Name="ProfileLabelHost" Text="{TemplateBinding Content}" FontSize="13" FontWeight="SemiBold"
                               Foreground="{DynamicResource Text}" VerticalAlignment="Center" MaxWidth="220" TextTrimming="CharacterEllipsis"/>
                    <TextBlock Text="&#xE70D;" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" FontSize="9"
                               Foreground="{DynamicResource TextMuted}" VerticalAlignment="Center" Margin="8,1,0,0"/>
                  </StackPanel>
                </Border>
                <ControlTemplate.Triggers>
                  <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="Background" Value="{DynamicResource Hover}"/></Trigger>
                </ControlTemplate.Triggers>
              </ControlTemplate>
            </Button.Template>
          </Button>
          <StackPanel Grid.Column="3" Orientation="Horizontal" VerticalAlignment="Center" Margin="0,0,10,0">
            <Button x:Name="ThemeBtn" Style="{StaticResource Icon}" Content="&#xE790;" ToolTip="Color theme"/>
            <Button x:Name="SettingsBtn" Style="{StaticResource Icon}" Content="&#xE713;" ToolTip="Settings"/>
            <Border Width="1" Height="16" Background="{DynamicResource Stroke}" Margin="7,0,7,0"/>
            <Button x:Name="MinBtn" Style="{StaticResource Icon}" Content="&#xE921;" FontSize="10" ToolTip="Minimize"/>
            <Button x:Name="CloseBtn" Style="{StaticResource CloseIcon}" Content="&#xE8BB;" FontSize="10" ToolTip="Close"/>
          </StackPanel>
        </Grid>

        <!-- What you'll get: the headline, then RAM and VRAM as stays in use / freed / free now -->
        <StackPanel Grid.Row="1" Margin="28,0,28,18">
          <TextBlock FontSize="26" FontWeight="Bold" Foreground="{DynamicResource Text}" TextTrimming="CharacterEllipsis" Margin="0,0,0,12">
            <Run x:Name="HeadText" Text="Pick the apps to sideline"/><Run x:Name="HeadAccent" Text="" Foreground="{DynamicResource AccentText}"/><Run x:Name="HeadJoin" Text=""/><Run x:Name="HeadAccent2" Text="" Foreground="{DynamicResource AccentText}"/>
          </TextBlock>
          <Grid Height="28">
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="56"/>
              <ColumnDefinition Width="*"/>
            </Grid.ColumnDefinitions>
            <TextBlock Text="RAM" FontSize="12" FontWeight="Bold" Foreground="{DynamicResource Text}" VerticalAlignment="Center"/>
            <Grid Grid.Column="1">
              <Grid.ColumnDefinitions>
                <ColumnDefinition x:Name="RamStaysCol" Width="1*"/>
                <ColumnDefinition x:Name="RamFreedCol" Width="0*"/>
                <ColumnDefinition x:Name="RamFreeCol" Width="1*"/>
              </Grid.ColumnDefinitions>
              <Border Grid.ColumnSpan="3" CornerRadius="8" Background="{DynamicResource Surface}"/>
              <Border CornerRadius="8,0,0,8" Background="{DynamicResource BarUsed}">
                <TextBlock x:Name="RamStaysText" Style="{StaticResource BarText}" Foreground="{DynamicResource OnBarUsed}"/>
              </Border>
              <Border Grid.Column="1" Background="{DynamicResource Accent}">
                <TextBlock x:Name="RamFreedText" Style="{StaticResource BarText}" Foreground="{DynamicResource OnAccent}"/>
              </Border>
              <TextBlock x:Name="RamFreeText" Grid.Column="2" Style="{StaticResource BarText}" Foreground="{DynamicResource Text}"/>
            </Grid>
          </Grid>
          <Grid x:Name="VramRow" Height="28" Margin="0,8,0,0">
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="56"/>
              <ColumnDefinition Width="*"/>
            </Grid.ColumnDefinitions>
            <TextBlock Text="VRAM" FontSize="12" FontWeight="Bold" Foreground="{DynamicResource Text}" VerticalAlignment="Center"/>
            <Grid Grid.Column="1">
              <Grid.ColumnDefinitions>
                <ColumnDefinition x:Name="VramStaysCol" Width="1*"/>
                <ColumnDefinition x:Name="VramFreedCol" Width="0*"/>
                <ColumnDefinition x:Name="VramFreeCol" Width="1*"/>
              </Grid.ColumnDefinitions>
              <Border Grid.ColumnSpan="3" CornerRadius="8" Background="{DynamicResource Surface}"/>
              <Border CornerRadius="8,0,0,8" Background="{DynamicResource BarUsed}">
                <TextBlock x:Name="VramStaysText" Style="{StaticResource BarText}" Foreground="{DynamicResource OnBarUsed}"/>
              </Border>
              <Border Grid.Column="1" Background="{DynamicResource Accent}">
                <TextBlock x:Name="VramFreedText" Style="{StaticResource BarText}" Foreground="{DynamicResource OnAccent}"/>
              </Border>
              <TextBlock x:Name="VramFreeText" Grid.Column="2" Style="{StaticResource BarText}" Foreground="{DynamicResource Text}"/>
            </Grid>
          </Grid>
        </StackPanel>

        <!-- The two lists. Click an app to move it to the other side. -->
        <Grid Grid.Row="2" Margin="28,0,28,0">
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="0.92*"/>
            <ColumnDefinition Width="16"/>
            <ColumnDefinition Width="1.08*"/>
          </Grid.ColumnDefinitions>

          <!-- Keeps running -->
          <Border CornerRadius="16" Background="{DynamicResource Surface}" Padding="16,4,6,8">
            <Grid>
              <Grid.RowDefinitions>
                <RowDefinition Height="44"/>
                <RowDefinition Height="24"/>
                <RowDefinition Height="*"/>
              </Grid.RowDefinitions>
              <Grid Margin="0,0,10,0">
                <Grid.ColumnDefinitions>
                  <ColumnDefinition Width="Auto"/>
                  <ColumnDefinition Width="*"/>
                  <ColumnDefinition Width="Auto"/>
                  <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <TextBlock FontSize="14" FontWeight="Bold" Foreground="{DynamicResource Text}" VerticalAlignment="Center">
                  <Run Text="Keeps running"/><Run Text="  ·  " Foreground="{DynamicResource TextMuted}" FontWeight="Normal"/><Run x:Name="KeepCount" Text="0" Foreground="{DynamicResource TextMuted}" FontWeight="SemiBold"/>
                </TextBlock>
                <Border Grid.Column="1" Height="30" CornerRadius="8" Background="{DynamicResource Surface2}" Margin="12,0,4,0">
                  <Grid>
                    <TextBlock Text="&#xE721;" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" Foreground="{DynamicResource TextMuted}"
                               Margin="10,0,0,0" VerticalAlignment="Center" FontSize="11"/>
                    <TextBlock x:Name="Placeholder" Text="Search apps" Foreground="{DynamicResource TextMuted}" FontSize="13"
                               Margin="30,0,0,0" VerticalAlignment="Center" IsHitTestVisible="False"/>
                    <TextBox x:Name="SearchBox" Margin="26,0,8,0" VerticalAlignment="Center" Background="Transparent"
                             BorderThickness="0" Foreground="{DynamicResource Text}" CaretBrush="{DynamicResource Text}"
                             SelectionBrush="{DynamicResource Accent}" FontSize="13"/>
                  </Grid>
                </Border>
                <Button x:Name="RefreshBtn" Grid.Column="2" Style="{StaticResource Icon}" Width="32" Height="30" FontSize="12"
                        Content="&#xE72C;" ToolTip="Refresh the list"/>
                <Button x:Name="AllBtn" Grid.Column="3" Style="{StaticResource Ghost}" Foreground="{DynamicResource AccentText}"
                        Content="Sideline all" ToolTip="Move every app shown here to the sidelining list"/>
              </Grid>
              <Border Grid.Row="1" BorderBrush="{DynamicResource Stroke}" BorderThickness="0,0,0,1" Margin="0,0,16,0">
                <Grid>
                  <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="28"/>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="66"/>
                    <ColumnDefinition Width="74"/>
                    <ColumnDefinition Width="26"/>
                  </Grid.ColumnDefinitions>
                  <TextBlock Grid.Column="1" Text="APP" Style="{StaticResource ColHead}"/>
                  <TextBlock Grid.Column="2" Text="RAM" Style="{StaticResource ColHead}" HorizontalAlignment="Right"/>
                  <TextBlock Grid.Column="3" Text="VRAM" Style="{StaticResource ColHead}" HorizontalAlignment="Right" Margin="0,0,8,0"/>
                </Grid>
              </Border>
              <ScrollViewer Grid.Row="2" VerticalScrollBarVisibility="Visible" HorizontalScrollBarVisibility="Disabled">
                <ItemsControl x:Name="KeepList" Margin="0,0,10,0">
                  <ItemsControl.ItemTemplate>
                    <DataTemplate>
                      <CheckBox IsChecked="{Binding Selected, Mode=TwoWay}" Cursor="Hand" Focusable="False" ToolTip="{Binding Subtitle}">
                        <CheckBox.Template>
                          <ControlTemplate TargetType="CheckBox">
                            <Border x:Name="row" Height="34" Background="Transparent" BorderBrush="{DynamicResource Stroke}" BorderThickness="0,0,0,1">
                              <Grid>
                                <Grid.ColumnDefinitions>
                                  <ColumnDefinition Width="28"/>
                                  <ColumnDefinition Width="*"/>
                                  <ColumnDefinition Width="66"/>
                                  <ColumnDefinition Width="74"/>
                                  <ColumnDefinition Width="26"/>
                                </Grid.ColumnDefinitions>
                                <Image Source="{Binding Icon}" Width="20" Height="20" HorizontalAlignment="Left" VerticalAlignment="Center"
                                       RenderOptions.BitmapScalingMode="HighQuality"/>
                                <TextBlock Grid.Column="1" Text="{Binding Title}" FontSize="13" FontWeight="SemiBold" Foreground="{DynamicResource Text}"
                                           VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
                                <TextBlock Grid.Column="2" Text="{Binding MemText}" FontSize="13" Foreground="{DynamicResource Text}"
                                           VerticalAlignment="Center" HorizontalAlignment="Right"/>
                                <TextBlock Grid.Column="3" Text="{Binding VramText}" FontSize="13" Foreground="{DynamicResource TextMuted}"
                                           VerticalAlignment="Center" HorizontalAlignment="Right" Margin="0,0,8,0"/>
                                <Border x:Name="go" Grid.Column="4" Width="26" Height="26" CornerRadius="7" Background="{DynamicResource AccentSoft}">
                                  <TextBlock x:Name="arrow" Text="&#xE72A;" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" FontSize="11"
                                             Foreground="{DynamicResource AccentText}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                                </Border>
                              </Grid>
                            </Border>
                            <ControlTemplate.Triggers>
                              <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="row" Property="Background" Value="{DynamicResource Hover}"/>
                                <Setter TargetName="go" Property="Background" Value="{DynamicResource Accent}"/>
                                <Setter TargetName="arrow" Property="Foreground" Value="{DynamicResource OnAccent}"/>
                              </Trigger>
                            </ControlTemplate.Triggers>
                          </ControlTemplate>
                        </CheckBox.Template>
                      </CheckBox>
                    </DataTemplate>
                  </ItemsControl.ItemTemplate>
                </ItemsControl>
              </ScrollViewer>
              <TextBlock x:Name="KeepEmpty" Grid.Row="2" Text="" Foreground="{DynamicResource TextMuted}" FontSize="13" TextWrapping="Wrap"
                         TextAlignment="Center" HorizontalAlignment="Center" VerticalAlignment="Center" Margin="20,0,30,0" Visibility="Collapsed"/>
            </Grid>
          </Border>

          <!-- Sidelining -->
          <Border Grid.Column="2" CornerRadius="16" Background="{DynamicResource Panel}" BorderBrush="{DynamicResource PanelLine}" BorderThickness="1" Padding="16,4,6,8">
            <Border.Resources>
              <Style TargetType="ScrollBar" BasedOn="{StaticResource {x:Type ScrollBar}}">
                <Setter Property="Foreground" Value="{DynamicResource PanelLine}"/>
              </Style>
            </Border.Resources>
            <Grid>
              <Grid.RowDefinitions>
                <RowDefinition Height="44"/>
                <RowDefinition Height="24"/>
                <RowDefinition Height="*"/>
              </Grid.RowDefinitions>
              <Grid Margin="0,0,10,0">
                <TextBlock FontSize="14" FontWeight="Bold" Foreground="{DynamicResource OnPanel}" VerticalAlignment="Center">
                  <Run Text="Sidelining"/><Run Text="  ·  " Foreground="{DynamicResource OnPanelMuted}" FontWeight="Normal"/><Run x:Name="CloseCount" Text="0" Foreground="{DynamicResource OnPanelMuted}" FontWeight="SemiBold"/>
                </TextBlock>
                <Button x:Name="NoneBtn" Style="{StaticResource GhostOnAccent}" HorizontalAlignment="Right"
                        Content="Keep all running" ToolTip="Move every app back to the left list"/>
              </Grid>
              <Border Grid.Row="1" BorderBrush="{DynamicResource PanelLine}" BorderThickness="0,0,0,1" Margin="0,0,16,0">
                <Grid>
                  <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="34"/>
                    <ColumnDefinition Width="28"/>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="62"/>
                    <ColumnDefinition Width="62"/>
                    <ColumnDefinition Width="96"/>
                  </Grid.ColumnDefinitions>
                  <TextBlock Grid.Column="2" Text="APP" Style="{StaticResource ColHead}" Foreground="{DynamicResource OnPanelMuted}"/>
                  <TextBlock Grid.Column="3" Text="RAM" Style="{StaticResource ColHead}" Foreground="{DynamicResource OnPanelMuted}" HorizontalAlignment="Right"/>
                  <TextBlock Grid.Column="4" Text="VRAM" Style="{StaticResource ColHead}" Foreground="{DynamicResource OnPanelMuted}" HorizontalAlignment="Right"/>
                  <TextBlock Grid.Column="5" Text="ON RESTORE" Style="{StaticResource ColHead}" Foreground="{DynamicResource OnPanelMuted}"
                             HorizontalAlignment="Center" Margin="10,0,0,0"/>
                </Grid>
              </Border>
              <ScrollViewer Grid.Row="2" VerticalScrollBarVisibility="Visible" HorizontalScrollBarVisibility="Disabled">
                <ItemsControl x:Name="SideList" Margin="0,0,10,0">
                  <ItemsControl.ItemTemplate>
                    <DataTemplate>
                      <CheckBox IsChecked="{Binding Selected, Mode=TwoWay}" Cursor="Hand" Focusable="False" ToolTip="{Binding Subtitle}">
                        <CheckBox.Template>
                          <ControlTemplate TargetType="CheckBox">
                            <Border x:Name="row" Height="34" Background="Transparent" BorderBrush="{DynamicResource PanelLine}" BorderThickness="0,0,0,1">
                              <Grid>
                                <Grid.ColumnDefinitions>
                                  <ColumnDefinition Width="34"/>
                                  <ColumnDefinition Width="28"/>
                                  <ColumnDefinition Width="*"/>
                                  <ColumnDefinition Width="62"/>
                                  <ColumnDefinition Width="62"/>
                                  <ColumnDefinition Width="96"/>
                                </Grid.ColumnDefinitions>
                                <Border x:Name="back" Width="26" Height="26" CornerRadius="7" Background="{DynamicResource PanelLine}" HorizontalAlignment="Left">
                                  <TextBlock x:Name="arrow" Text="&#xE72B;" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" FontSize="11"
                                             Foreground="{DynamicResource OnPanel}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                                </Border>
                                <Image Grid.Column="1" Source="{Binding Icon}" Width="20" Height="20" HorizontalAlignment="Left" VerticalAlignment="Center"
                                       RenderOptions.BitmapScalingMode="HighQuality"/>
                                <TextBlock Grid.Column="2" Text="{Binding Title}" FontSize="13" FontWeight="SemiBold" Foreground="{DynamicResource OnPanel}"
                                           VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
                                <TextBlock Grid.Column="3" Text="{Binding MemText}" FontSize="13" Foreground="{DynamicResource OnPanel}"
                                           VerticalAlignment="Center" HorizontalAlignment="Right"/>
                                <TextBlock Grid.Column="4" Text="{Binding VramText}" FontSize="13" Foreground="{DynamicResource OnPanelMuted}"
                                           VerticalAlignment="Center" HorizontalAlignment="Right"/>
                                <ToggleButton Grid.Column="5" IsChecked="{Binding NoRestore, Mode=TwoWay}" Cursor="Hand" Focusable="False"
                                              VerticalAlignment="Center" HorizontalAlignment="Right" Width="86" Height="22">
                                  <ToggleButton.Template>
                                    <ControlTemplate TargetType="ToggleButton">
                                      <Border x:Name="chip" CornerRadius="11" Background="Transparent" BorderBrush="{DynamicResource OnPanelMuted}" BorderThickness="1"
                                              ToolTip="Comes back when you hit Restore. Click to leave it closed instead.">
                                        <TextBlock x:Name="label" Text="Comes back" FontSize="11" FontWeight="SemiBold" Foreground="{DynamicResource OnPanel}"
                                                   HorizontalAlignment="Center" VerticalAlignment="Center"/>
                                      </Border>
                                      <ControlTemplate.Triggers>
                                        <Trigger Property="IsChecked" Value="True">
                                          <Setter TargetName="chip" Property="Background" Value="{DynamicResource ChipOn}"/>
                                          <Setter TargetName="chip" Property="BorderBrush" Value="{DynamicResource ChipOn}"/>
                                          <Setter TargetName="label" Property="Text" Value="Stays closed"/>
                                          <Setter TargetName="label" Property="Foreground" Value="{DynamicResource OnChipOn}"/>
                                          <Setter TargetName="chip" Property="ToolTip"
                                                  Value="Closes and stays closed after Restore. Click to bring it back with the rest."/>
                                        </Trigger>
                                      </ControlTemplate.Triggers>
                                    </ControlTemplate>
                                  </ToggleButton.Template>
                                </ToggleButton>
                              </Grid>
                            </Border>
                            <ControlTemplate.Triggers>
                              <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="row" Property="Background" Value="{DynamicResource PanelHover}"/>
                                <Setter TargetName="back" Property="Background" Value="{DynamicResource ChipOn}"/>
                                <Setter TargetName="arrow" Property="Foreground" Value="{DynamicResource OnChipOn}"/>
                              </Trigger>
                            </ControlTemplate.Triggers>
                          </ControlTemplate>
                        </CheckBox.Template>
                      </CheckBox>
                    </DataTemplate>
                  </ItemsControl.ItemTemplate>
                </ItemsControl>
              </ScrollViewer>
              <TextBlock x:Name="CloseEmpty" Grid.Row="2" Text="Nothing picked yet. Click an app on the left to sideline it."
                         Foreground="{DynamicResource OnPanelMuted}" FontSize="13" TextWrapping="Wrap" TextAlignment="Center"
                         HorizontalAlignment="Center" VerticalAlignment="Center" Margin="20,0,30,0" Visibility="Collapsed"/>
            </Grid>
          </Border>
        </Grid>

        <!-- What just happened on the left, the two things you can do on the right -->
        <Grid Grid.Row="3" Margin="28,14,28,14">
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="Auto"/>
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="Auto"/>
            <ColumnDefinition Width="Auto"/>
          </Grid.ColumnDefinitions>
          <Ellipse x:Name="StatusDot" Width="7" Height="7" Fill="{DynamicResource TextMuted}" VerticalAlignment="Center" Margin="0,1,9,0"/>
          <TextBlock x:Name="StatusText" Grid.Column="1" Text="Ready." Foreground="{DynamicResource TextMuted}" FontSize="13"
                     TextWrapping="Wrap" MaxHeight="36" TextTrimming="CharacterEllipsis" VerticalAlignment="Center" Margin="0,0,16,0"/>
          <Button x:Name="RestoreBtn" Grid.Column="2" Style="{StaticResource Btn}" Content="Restore" MinWidth="100" Margin="0,0,8,0"
                  ToolTip="Bring back the apps Sideline closed"/>
          <Button x:Name="EnterBtn" Grid.Column="3" Style="{StaticResource Primary}" Content="Sideline apps" MinWidth="150"
                  ToolTip="Close the apps in the sidelining list"/>
        </Grid>

        <!-- Questions (new profile, rename, delete) are asked here, inside the window -->
        <Border x:Name="Dialog" Grid.RowSpan="4" CornerRadius="15" Background="{DynamicResource Scrim}" Visibility="Collapsed">
          <Border Width="380" Padding="22,20" CornerRadius="16" HorizontalAlignment="Center" VerticalAlignment="Center"
                  Background="{DynamicResource Surface}" BorderBrush="{DynamicResource Stroke}" BorderThickness="1">
            <StackPanel>
              <TextBlock x:Name="DialogTitle" FontSize="16" FontWeight="Bold" Foreground="{DynamicResource Text}" TextWrapping="Wrap"/>
              <TextBlock x:Name="DialogText" FontSize="13" Foreground="{DynamicResource TextMuted}" TextWrapping="Wrap" Margin="0,6,0,0"/>
              <Border x:Name="DialogInputWrap" CornerRadius="10" Height="38" Margin="0,14,0,0" Background="{DynamicResource Surface2}">
                <TextBox x:Name="DialogInput" Margin="10,0,10,0" VerticalAlignment="Center" Background="Transparent" BorderThickness="0"
                         Foreground="{DynamicResource Text}" CaretBrush="{DynamicResource Text}"
                         SelectionBrush="{DynamicResource Accent}" FontSize="13" MaxLength="40"/>
              </Border>
              <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,18,0,0">
                <Button x:Name="DialogCancel" Style="{StaticResource Btn}" Content="Cancel" MinWidth="92" Height="38" Padding="14,0" Margin="0,0,8,0"/>
                <Button x:Name="DialogOk" Style="{StaticResource Primary}" Content="OK" MinWidth="92" Height="38" Padding="14,0"/>
              </StackPanel>
            </StackPanel>
          </Border>
        </Border>
      </Grid>
    </Border>

    <!-- Drop-down used by the profile menu, the theme picker and the settings menu -->
    <Popup x:Name="MenuPopup" AllowsTransparency="True" StaysOpen="False" Placement="Bottom" PopupAnimation="Fade">
      <Grid Margin="10">
        <Border CornerRadius="12" Background="{DynamicResource Surface}">
          <Border.Effect><DropShadowEffect BlurRadius="14" ShadowDepth="2" Opacity="0.3" Color="Black"/></Border.Effect>
        </Border>
        <Border CornerRadius="12" BorderBrush="{DynamicResource Stroke}" BorderThickness="1" Padding="5">
          <StackPanel x:Name="MenuPanel" Width="210"/>
        </Border>
      </Grid>
    </Popup>
  </Grid>
</Window>
'@

# Every control the script talks to. Each becomes a script variable of the same name.
$script:ControlNames = @(
    'TitleBar', 'ProfileBtn', 'ThemeBtn', 'SettingsBtn', 'MinBtn', 'CloseBtn', 'HeadText', 'HeadAccent', 'HeadJoin', 'HeadAccent2',
    'RamStaysCol', 'RamFreedCol', 'RamFreeCol', 'RamStaysText', 'RamFreedText', 'RamFreeText',
    'VramRow', 'VramStaysCol', 'VramFreedCol', 'VramFreeCol', 'VramStaysText', 'VramFreedText', 'VramFreeText',
    'KeepCount', 'Placeholder', 'SearchBox', 'RefreshBtn', 'AllBtn', 'KeepList', 'KeepEmpty',
    'CloseCount', 'NoneBtn', 'SideList', 'CloseEmpty', 'StatusDot', 'StatusText', 'RestoreBtn', 'EnterBtn',
    'MenuPopup', 'MenuPanel',
    'Dialog', 'DialogTitle', 'DialogText', 'DialogInputWrap', 'DialogInput', 'DialogCancel', 'DialogOk'
)

# Builds the window from the XAML, paints it with the saved theme and wires up every control.
# Kept apart from the start-up code below so tools\screenshot.ps1 can build the same window.
function Initialize-Window {
    $script:window = [Windows.Markup.XamlReader]::Parse($xaml)

    foreach ($n in $script:ControlNames) {
        $control = $script:window.FindName($n)
        if (-not $control) { throw "The window is missing its $n control." }
        # A control must not take the name of something the script already keeps (the right-hand list was
        # once named CloseList, which replaced the profile's set of app names and left both lists empty).
        $taken = Get-Variable -Name $n -Scope Script -ValueOnly -ErrorAction SilentlyContinue
        if ($null -ne $taken -and $taken -isnot [System.Windows.DependencyObject]) { throw "The $n control's name is already used by the script." }
        Set-Variable -Name $n -Value $control -Scope Script
    }

    Set-Theme $script:ThemeName

    # left list: apps that keep running, narrowed by the search box. Right list: apps picked to sideline.
    $KeepList.ItemsSource  = $script:KeepView
    $SideList.ItemsSource = $script:CloseView
    $script:KeepView.Filter = [Predicate[object]] {
        param($o)
        if ($o.Selected) { return $false }
        $q = $script:SearchText
        if (-not $q) { return $true }
        return ($o.Title.IndexOf($q, [StringComparison]::OrdinalIgnoreCase) -ge 0) -or
               ($o.Name.IndexOf($q, [StringComparison]::OrdinalIgnoreCase) -ge 0)
    }
    $script:CloseView.Filter = [Predicate[object]] { param($o) return [bool]$o.Selected }

    # window chrome
    $TitleBar.add_MouseLeftButtonDown({ try { $script:window.DragMove() } catch {} })
    $MinBtn.add_Click({ $script:window.WindowState = 'Minimized' })
    $CloseBtn.add_Click({ $script:window.Close() })

    # profile menu, theme picker and settings menu
    $ProfileBtn.add_Click({  Invoke-Safe { if (-not (Test-MenuJustClosed $ProfileBtn))  { Show-ProfileMenu } } })
    $MenuPopup.add_Closed({ $script:MenuClosedAt = Get-Date })
    $ThemeBtn.add_Click({    Invoke-Safe { if (-not (Test-MenuJustClosed $ThemeBtn))    { Show-ThemeMenu } } })
    $SettingsBtn.add_Click({ Invoke-Safe { if (-not (Test-MenuJustClosed $SettingsBtn)) { Show-SettingsMenu } } })

    # search + moving everything at once
    $SearchBox.add_TextChanged({
        $script:SearchText = $SearchBox.Text.Trim()
        $Placeholder.Visibility = if ($SearchBox.Text.Length) { 'Collapsed' } else { 'Visible' }
        $script:KeepView.Refresh()
        Update-Empty
    })
    $AllBtn.add_Click({  Invoke-Safe { foreach ($i in @($script:KeepView))  { $i.Selected = $true } } })
    $NoneBtn.add_Click({ Invoke-Safe { foreach ($i in @($script:CloseView)) { $i.Selected = $false } } })
    $RefreshBtn.add_Click({ Invoke-Safe { Load-Apps; Update-Stats; Set-Status 'List refreshed.' } })

    # actions
    $EnterBtn.add_Click({   Invoke-Safe { Start-Sideline } })
    $RestoreBtn.add_Click({ Invoke-Safe { Restore-Apps } })

    # in-window dialog: Enter accepts, Esc cancels
    $DialogOk.add_Click({     Invoke-Safe { Confirm-Dialog } })
    $DialogCancel.add_Click({ Invoke-Safe { Close-Dialog } })
    $script:window.add_PreviewKeyDown({
        param($s, $e)
        if ($Dialog.Visibility -ne 'Visible') { return }
        if ($e.Key -eq 'Return')     { $e.Handled = $true; Invoke-Safe { Confirm-Dialog } }
        elseif ($e.Key -eq 'Escape') { $e.Handled = $true; Invoke-Safe { Close-Dialog } }
    })

    Update-ProfileBar
}

# ---------------------------------------------------------------- main
if ($script:TestMode) { return }

$script:CloseTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:CloseTimer.Interval = [TimeSpan]::FromMilliseconds(400)
$script:CloseTimer.add_Tick({ Invoke-Safe { Complete-Close } })

if ($script:Headless) {
    if ($script:ProfileNotFound) {
        Set-Status "No profile called '$ProfileName'. Nothing was closed." 'err'
        exit 2
    }
    Invoke-Later 0 {
        if ($Restore) { Restore-Apps }
        else {
            Set-Status "Sidelining with the $($script:ActiveProfile) profile."
            Load-Apps
            Start-Sideline
        }
    }
    [System.Windows.Threading.Dispatcher]::Run()
    exit 0
}

try {
    Initialize-Window

    # timers
    $statsTimer = New-Object System.Windows.Threading.DispatcherTimer
    $statsTimer.Interval = [TimeSpan]::FromSeconds(3)
    $statsTimer.add_Tick({ Update-Stats })

    $window.add_Closed({ $statsTimer.Stop(); $script:CloseTimer.Stop() })

    # first paint
    $window.add_ContentRendered({
        Invoke-Safe {
            Load-Apps
            Update-Mode
            Update-Stats
            if ($script:FirstRun) {
                Save-Settings
                Set-Status 'Common background apps are in the sidelining list to start with. Move anything you like and it will be remembered.'
            } elseif ($script:ProfileNotFound) {
                Set-Status "No profile called '$ProfileName', so $($script:ActiveProfile) is selected." 'warn'
            } elseif (Test-Path $SnapshotFile) {
                Set-Status 'Apps are still sidelined. Hit Restore when you are done.' 'ok'
            } else {
                Set-Status 'Ready.'
            }
            $statsTimer.Start()
            Remove-TempLinks 60
        }
    })

    if ($Minimized) { $window.WindowState = 'Minimized' }
    [void]$window.ShowDialog()
}
catch {
    Write-Log ($_ | Out-String)
    [void][System.Windows.MessageBox]::Show(
        "Sideline couldn't start:`n`n$($_.Exception.Message)`n`nDetails were saved to:`n$LogFile",
        'Sideline', 'OK', 'Error')
}
