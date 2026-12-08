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
# A theme is a short list of base colors. The softer tints (hover, selected row, status pills) are
# mixed from them in Get-ThemePalette. Add a theme here and it shows up in the picker.
$script:Themes = [ordered]@{
    Midnight = @{ Dark = $true;  Win = '#0D0F15'; Surface = '#151822'; Surface2 = '#1E2231'; Stroke = '#272C3D'
                  Text = '#F2F4F8'; TextMuted = '#A7ADBE'; TextFaint = '#7C8296'
                  Accent = '#7C5CFF'; Accent2 = '#1583E9'; OnAccent = '#FFFFFF'
                  Ok = '#3DDC97'; Warn = '#FFB547'; Err = '#FF5C7A'; Info = '#5FA8FF'; Track = '#2B3042'; Knob = '#8A90A2' }
    Graphite = @{ Dark = $true;  Win = '#111213'; Surface = '#1A1B1D'; Surface2 = '#242628'; Stroke = '#303236'
                  Text = '#F1F1F2'; TextMuted = '#A8AAAE'; TextFaint = '#7E8187'
                  Accent = '#2DD4BF'; Accent2 = '#38BDF8'; OnAccent = '#06211E'
                  Ok = '#4ADE80'; Warn = '#FBBF24'; Err = '#F87171'; Info = '#7DD3FC'; Track = '#323438'; Knob = '#8D9096' }
    Ember    = @{ Dark = $true;  Win = '#140E0D'; Surface = '#1E1513'; Surface2 = '#2A1D1A'; Stroke = '#3A2824'
                  Text = '#FAF0EC'; TextMuted = '#C2A9A1'; TextFaint = '#957C75'
                  Accent = '#E5531F'; Accent2 = '#DB2763'; OnAccent = '#FFFFFF'
                  Ok = '#5ED69A'; Warn = '#FFC15A'; Err = '#FF6B6B'; Info = '#FFA36B'; Track = '#40302B'; Knob = '#9A827B' }
    Forest   = @{ Dark = $true;  Win = '#0B1210'; Surface = '#121C19'; Surface2 = '#1A2723'; Stroke = '#24352F'
                  Text = '#ECF5F1'; TextMuted = '#9DB5AC'; TextFaint = '#728A81'
                  Accent = '#34D399'; Accent2 = '#A3E635'; OnAccent = '#062016'
                  Ok = '#6EE7B7'; Warn = '#FCD34D'; Err = '#FB7185'; Info = '#5EEAD4'; Track = '#293B35'; Knob = '#84998F' }
    Daylight = @{ Dark = $false; Win = '#F3F5FA'; Surface = '#FFFFFF'; Surface2 = '#EDF0F7'; Stroke = '#DCE1ED'
                  Text = '#161A26'; TextMuted = '#515A70'; TextFaint = '#6B748C'
                  Accent = '#5B4BEA'; Accent2 = '#1877E0'; OnAccent = '#FFFFFF'
                  Ok = '#0B7F58'; Warn = '#A85F00'; Err = '#D92D50'; Info = '#1F6FD6'; Track = '#BFC6D6'; Knob = '#FFFFFF' }
    Sand     = @{ Dark = $false; Win = '#F5EFE6'; Surface = '#FFFCF7'; Surface2 = '#F1E9DC'; Stroke = '#E2D7C5'
                  Text = '#2A2018'; TextMuted = '#6B5B4B'; TextFaint = '#7A6955'
                  Accent = '#B8401A'; Accent2 = '#C4640F'; OnAccent = '#FFFFFF'
                  Ok = '#2F7D4F'; Warn = '#9A5800'; Err = '#C5303E'; Info = '#2D6CA8'; Track = '#CDBFA8'; Knob = '#FFFFFF' }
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
    $p.Hover        = Get-BlendedColor $t.Surface2 $t.Text 0.07
    $p.AccentSoft   = Get-BlendedColor $t.Surface $t.Accent 0.10
    $p.AccentStroke = Get-BlendedColor $t.Surface $t.Accent 0.55
    $p.OkSoft       = Get-BlendedColor $t.Surface $t.Ok 0.14
    $p.Scrim        = if ($t.Dark) { '#B3000000' } else { '#73182030' }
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
    $accent = [System.Windows.Media.LinearGradientBrush]::new(
        [System.Windows.Media.Color][System.Windows.Media.ColorConverter]::ConvertFromString($script:Palette.Accent),
        [System.Windows.Media.Color][System.Windows.Media.ColorConverter]::ConvertFromString($script:Palette.Accent2),
        45.0)
    $accent.Freeze()
    $res['AccentBrush'] = $accent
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
$script:View       = [System.Windows.Data.CollectionViewSource]::GetDefaultView($script:Items)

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
    $key = switch ($kind) { 'ok' { 'Ok' } 'warn' { 'Warn' } 'err' { 'Err' } default { 'TextFaint' } }
    Set-ThemeColor $StatusDot 'Fill' $key
    $StatusText.Text = $msg
}

function Update-Summary {
    if ($script:Headless) { return }
    $sel = @($script:Items | Where-Object { $_.Selected })
    $mb = ($sel | Measure-Object -Property MemMB -Sum).Sum
    if (-not $mb) { $mb = 0 }
    $FreeValue.Text = Format-Size $mb
    $vmb = ($sel | Measure-Object -Property VramMB -Sum).Sum
    $FreeSub.Text   = if ($sel.Count -eq 0) { 'Switch on an app to close it' }
                      else { '{0} app{1} switched on' -f $sel.Count, $(if ($sel.Count -eq 1) { '' } else { 's' }) }
    # green only when there's something to gain
    Set-ThemeColor $FreeValue 'Foreground' $(if ($sel.Count -gt 0) { 'Ok' } else { 'TextFaint' })
    if ($vmb -ge 1) { $FreeSub.Text += "  ·  $(Format-Size $vmb) VRAM" }
    $EnterBtn.IsEnabled = ($sel.Count -gt 0) -and (-not $script:Busy)
}

function Update-Mode {
    if ($script:Headless) { return }
    $snap = Read-Json $SnapshotFile
    $apps = if ($snap -and $snap.Apps) { @($snap.Apps) } else { @() }
    if ($apps.Count -gt 0) {
        $since = ''
        try { $since = ([datetime]$snap.Since).ToString('h:mm tt') } catch {}
        $ModeText.Text      = 'APPS SIDELINED'
        Set-ThemeColor $ModeText 'Foreground' 'Ok'
        Set-ThemeColor $ModeDot  'Fill'       'Ok'
        Set-ThemeColor $ModePill 'Background' 'OkSoft'
        $ModeDetail.Text    = "{0} app{1} waiting to come back  ·  since {2}" -f $apps.Count, $(if ($apps.Count -eq 1) { '' } else { 's' }), $since
        $RestoreBtn.Content = "Restore {0} app{1}" -f $apps.Count, $(if ($apps.Count -eq 1) { '' } else { 's' })
        $RestoreBtn.IsEnabled = -not $script:Busy
        $EnterBtn.Content   = 'Close more'
        # Restore is the next thing to do, so it gets the highlight
        $RestoreBtn.Style   = $script:window.FindResource('Primary')
        $EnterBtn.Style     = $script:window.FindResource('Btn')
    } else {
        $ModeText.Text      = 'READY'
        Set-ThemeColor $ModeText 'Foreground' 'TextMuted'
        Set-ThemeColor $ModeDot  'Fill'       'TextFaint'
        Set-ThemeColor $ModePill 'Background' 'Surface2'
        $ModeDetail.Text    = 'Switch on the apps to close, then hit Sideline apps.'
        $RestoreBtn.Content = 'Restore apps'
        $RestoreBtn.IsEnabled = $false
        $EnterBtn.Content   = 'Sideline apps'
        $RestoreBtn.Style   = $script:window.FindResource('Btn')
        $EnterBtn.Style     = $script:window.FindResource('Primary')
    }
}

function Update-Stats {
    if ($script:Headless) { return }
    try {
        $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
        $total = $os.TotalVisibleMemorySize / 1024
        $used  = $total - ($os.FreePhysicalMemory / 1024)
        $RamValue.Text = '{0:N1} / {1:N0} GB' -f ($used / 1024), ($total / 1024)
        $RamBar.Value  = 100 * $used / $total
    } catch {}
    $v = Get-Vram
    if ($v -and $v.Total -gt 0) {
        $VramValue.Text = '{0:N1} / {1:N0} GB' -f ($v.Used / 1024), ($v.Total / 1024)
        $VramBar.Value  = 100 * $v.Used / $v.Total
    } else {
        $VramValue.Text = 'n/a'
        $VramBar.Value  = 0
    }
}

function Update-Empty {
    if ($script:Headless) { return }
    $EmptyState.Visibility = if ($script:View.IsEmpty) { 'Visible' } else { 'Collapsed' }
    if ($script:SearchText) {
        $EmptyText.Text = "No running apps match `"$($script:SearchText)`"."
        $EmptyHint.Text = 'Try a shorter search, or clear it to see everything.'
    } else {
        $EmptyText.Text = 'Nothing to close right now'
        $EmptyHint.Text = 'Apps you start will show up here. Hit refresh to check again.'
    }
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
        $item.VramText = if ($vmb -ge 1) { 'VRAM ' + (Format-Size $vmb) } else { '' }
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
            Save-Settings
            Update-Summary
        })
        $script:Items.Add($i)
    }
    Update-Summary
    Update-Empty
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
    Set-ThemeColor $check 'Foreground' 'Accent'
    [System.Windows.Controls.DockPanel]::SetDock($check, 'Right')
    [void]$row.Children.Add($check)

    if ($item.Swatch) {
        # a little preview of the theme: its background with its accent colors on top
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
        $bar.Background = New-Object System.Windows.Media.LinearGradientBrush (
            (Get-Brush $t.Accent).Color, (Get-Brush $t.Accent2).Color, 0.0)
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
            Set-ThemeColor $h 'Foreground' 'TextFaint'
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
    Show-Dialog 'New profile' 'It starts with the apps that are switched on now.' 'Create' -AskText `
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

function Show-ProfileMenu($button) {
    $name = [string]$button.Tag
    Show-Menu $button @(
        @{ Text = 'Rename'; Glyph = [char]0xE8AC; Value = $name; Action = { Show-RenameProfileDialog $item.Value } }
        @{ Text = 'Delete'; Glyph = [char]0xE74D; Value = $name; Disabled = ($script:Profiles.Count -le 1)
           Action = { Show-DeleteProfileDialog $item.Value } }
    )
}

function Update-ProfileBar {
    if ($script:Headless -or -not $ProfileBar) { return }
    $ProfileBar.Children.Clear()
    foreach ($k in @($script:Profiles.Keys)) {
        $b = New-Object System.Windows.Controls.Button
        $b.Content = $k
        $b.Tag     = $k
        $b.Style   = $script:window.FindResource($(if ($k -eq $script:ActiveProfile) { 'TabActive' } else { 'Tab' }))
        $b.ToolTip = 'Right-click to rename or delete'
        $b.add_Click({ param($s, $e) Invoke-Safe { if ($s.Tag -ne $script:ActiveProfile) { Switch-Profile $s.Tag } } })
        $b.add_MouseRightButtonUp({ param($s, $e) $e.Handled = $true; Invoke-Safe { Show-ProfileMenu $s } })
        [void]$ProfileBar.Children.Add($b)
    }
    $add = New-Object System.Windows.Controls.Button
    $add.Content = '+ New'
    $add.Style   = $script:window.FindResource('Tab')
    $add.ToolTip = 'New profile from the apps switched on now'
    $add.add_Click({ Invoke-Safe { Show-NewProfileDialog } })
    [void]$ProfileBar.Children.Add($add)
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
        Title="Sideline" Width="640" Height="820" MinWidth="540" MinHeight="620"
        WindowStartupLocation="CenterScreen" WindowStyle="None" AllowsTransparency="True"
        Background="Transparent" ResizeMode="CanResize"
        FontFamily="Segoe UI Variable Text, Segoe UI" UseLayoutRounding="True"
        TextOptions.TextFormattingMode="Display">
  <WindowChrome.WindowChrome>
    <WindowChrome CaptionHeight="0" ResizeBorderThickness="10" GlassFrameThickness="0" CornerRadius="0"/>
  </WindowChrome.WindowChrome>

  <Window.Resources>
    <!-- Secondary button -->
    <Style x:Key="Btn" TargetType="Button">
      <Setter Property="Foreground" Value="{DynamicResource Text}"/>
      <Setter Property="Background" Value="{DynamicResource Surface2}"/>
      <Setter Property="BorderBrush" Value="{DynamicResource Stroke}"/>
      <Setter Property="Padding" Value="18,11"/>
      <Setter Property="FontSize" Value="13.5"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Focusable" Value="False"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="b" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                    BorderThickness="1" CornerRadius="11" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="Opacity" Value="0.88"/></Trigger>
              <Trigger Property="IsPressed" Value="True"><Setter TargetName="b" Property="Opacity" Value="0.72"/></Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter TargetName="b" Property="Opacity" Value="0.4"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- The one highlighted action -->
    <Style x:Key="Primary" TargetType="Button" BasedOn="{StaticResource Btn}">
      <Setter Property="Background" Value="{DynamicResource AccentBrush}"/>
      <Setter Property="BorderBrush" Value="Transparent"/>
      <Setter Property="Foreground" Value="{DynamicResource OnAccent}"/>
    </Style>

    <!-- Quiet text button -->
    <Style x:Key="Ghost" TargetType="Button">
      <Setter Property="Foreground" Value="{DynamicResource TextMuted}"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Padding" Value="10,6"/>
      <Setter Property="FontSize" Value="12.5"/>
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
                <Setter Property="Foreground" Value="{DynamicResource Text}"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- Icon buttons in the title bar and toolbar -->
    <Style x:Key="Icon" TargetType="Button" BasedOn="{StaticResource Ghost}">
      <Setter Property="FontFamily" Value="Segoe Fluent Icons, Segoe MDL2 Assets"/>
      <Setter Property="FontSize" Value="14"/>
      <Setter Property="Width" Value="36"/>
      <Setter Property="Height" Value="32"/>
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

    <!-- Profile tabs -->
    <Style x:Key="Tab" TargetType="Button">
      <Setter Property="Foreground" Value="{DynamicResource TextMuted}"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Padding" Value="15,6"/>
      <Setter Property="FontSize" Value="12.5"/>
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
                <Setter Property="Foreground" Value="{DynamicResource Text}"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="TabActive" TargetType="Button" BasedOn="{StaticResource Tab}">
      <Setter Property="Foreground" Value="{DynamicResource OnAccent}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border Background="{DynamicResource AccentBrush}" CornerRadius="8" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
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

    <Style x:Key="Card" TargetType="Border">
      <Setter Property="CornerRadius" Value="14"/>
      <Setter Property="Padding" Value="16,14"/>
      <Setter Property="Background" Value="{DynamicResource Surface}"/>
      <Setter Property="BorderBrush" Value="{DynamicResource Stroke}"/>
      <Setter Property="BorderThickness" Value="1"/>
    </Style>

    <Style x:Key="Label" TargetType="TextBlock">
      <Setter Property="FontSize" Value="10.5"/>
      <Setter Property="FontWeight" Value="Bold"/>
      <Setter Property="Foreground" Value="{DynamicResource TextFaint}"/>
    </Style>

    <Style x:Key="Value" TargetType="TextBlock">
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Foreground" Value="{DynamicResource Text}"/>
      <Setter Property="HorizontalAlignment" Value="Right"/>
    </Style>

    <Style TargetType="ProgressBar">
      <Setter Property="Height" Value="6"/>
      <Setter Property="Foreground" Value="{DynamicResource AccentBrush}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ProgressBar">
            <Grid>
              <Border x:Name="PART_Track" CornerRadius="3" Background="{DynamicResource Track}"/>
              <Border x:Name="PART_Indicator" CornerRadius="3" HorizontalAlignment="Left" Background="{TemplateBinding Foreground}"/>
            </Grid>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="ScrollBar">
      <Setter Property="Width" Value="6"/>
      <Setter Property="MinWidth" Value="6"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ScrollBar">
            <Track x:Name="PART_Track" IsDirectionReversed="True" Orientation="{TemplateBinding Orientation}">
              <Track.Thumb>
                <Thumb>
                  <Thumb.Template>
                    <ControlTemplate TargetType="Thumb">
                      <Border CornerRadius="3" Background="{DynamicResource Track}"/>
                    </ControlTemplate>
                  </Thumb.Template>
                </Thumb>
              </Track.Thumb>
            </Track>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>

  <Grid Margin="14">
    <!-- shadow + background -->
    <Border CornerRadius="18" Background="{DynamicResource Win}">
      <Border.Effect><DropShadowEffect BlurRadius="28" ShadowDepth="0" Opacity="0.5" Color="Black"/></Border.Effect>
    </Border>

    <Border CornerRadius="18" BorderBrush="{DynamicResource Stroke}" BorderThickness="1">
      <Grid>
        <Grid.RowDefinitions>
          <RowDefinition Height="*"/>
          <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <Grid Margin="22,14,22,12">
          <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
          </Grid.RowDefinitions>

          <!-- Title bar: name on the left, look and settings on the right, window buttons last -->
          <Grid x:Name="TitleBar" Background="Transparent" Margin="0,0,-10,14">
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="Auto"/>
              <ColumnDefinition Width="*"/>
              <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <Border Width="38" Height="38" CornerRadius="11" Background="{DynamicResource AccentBrush}" Margin="0,4,0,0">
              <TextBlock Text="&#xE945;" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" FontSize="18"
                         Foreground="{DynamicResource OnAccent}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <StackPanel Grid.Column="1" Margin="13,4,0,0" VerticalAlignment="Center">
              <TextBlock Text="Sideline" FontSize="19" FontWeight="SemiBold" Foreground="{DynamicResource Text}"/>
              <TextBlock Text="Clear the decks for AI and games, then put everything back" FontSize="12"
                         Foreground="{DynamicResource TextFaint}" TextTrimming="CharacterEllipsis"/>
            </StackPanel>
            <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Top">
              <Button x:Name="ThemeBtn" Style="{StaticResource Icon}" Content="&#xE790;" ToolTip="Color theme"/>
              <Button x:Name="SettingsBtn" Style="{StaticResource Icon}" Content="&#xE713;" ToolTip="Settings"/>
              <Border Width="1" Height="16" Background="{DynamicResource Stroke}" Margin="7,0,7,0"/>
              <Button x:Name="MinBtn" Style="{StaticResource Icon}" Content="&#xE921;" FontSize="10" ToolTip="Minimize"/>
              <Button x:Name="CloseBtn" Style="{StaticResource CloseIcon}" Content="&#xE8BB;" FontSize="10" ToolTip="Close"/>
            </StackPanel>
          </Grid>

          <!-- Status card: what state things are in, and how full memory is -->
          <Border Grid.Row="1" Style="{StaticResource Card}" Margin="0,0,0,14">
            <StackPanel>
              <Grid>
                <Grid.ColumnDefinitions>
                  <ColumnDefinition Width="Auto"/>
                  <ColumnDefinition Width="*"/>
                </Grid.ColumnDefinitions>
                <Border x:Name="ModePill" CornerRadius="9" Padding="10,5" Background="{DynamicResource Surface2}" VerticalAlignment="Center">
                  <StackPanel Orientation="Horizontal">
                    <Ellipse x:Name="ModeDot" Width="8" Height="8" Fill="{DynamicResource TextFaint}" Margin="0,0,7,0" VerticalAlignment="Center"/>
                    <TextBlock x:Name="ModeText" Text="READY" FontSize="11" FontWeight="Bold" Foreground="{DynamicResource TextMuted}"/>
                  </StackPanel>
                </Border>
                <TextBlock x:Name="ModeDetail" Grid.Column="1" Margin="12,0,0,0" VerticalAlignment="Center"
                           Foreground="{DynamicResource TextMuted}" FontSize="12.5" TextTrimming="CharacterEllipsis"/>
              </Grid>
              <Grid Margin="0,15,0,2">
                <Grid.ColumnDefinitions>
                  <ColumnDefinition Width="*"/>
                  <ColumnDefinition Width="26"/>
                  <ColumnDefinition Width="*"/>
                </Grid.ColumnDefinitions>
                <StackPanel>
                  <Grid>
                    <TextBlock Text="RAM IN USE" Style="{StaticResource Label}" VerticalAlignment="Center"/>
                    <TextBlock x:Name="RamValue" Text="-" Style="{StaticResource Value}"/>
                  </Grid>
                  <ProgressBar x:Name="RamBar" Margin="0,8,0,0"/>
                </StackPanel>
                <StackPanel Grid.Column="2">
                  <Grid>
                    <TextBlock Text="VRAM IN USE" Style="{StaticResource Label}" VerticalAlignment="Center"/>
                    <TextBlock x:Name="VramValue" Text="-" Style="{StaticResource Value}"/>
                  </Grid>
                  <ProgressBar x:Name="VramBar" Margin="0,8,0,0"/>
                </StackPanel>
              </Grid>
            </StackPanel>
          </Border>

          <!-- Profiles -->
          <Grid Grid.Row="2" Margin="0,0,0,12">
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="Auto"/>
              <ColumnDefinition Width="*"/>
            </Grid.ColumnDefinitions>
            <TextBlock Text="PROFILE" Style="{StaticResource Label}" VerticalAlignment="Center" Margin="2,0,12,0"/>
            <Border Grid.Column="1" HorizontalAlignment="Left" CornerRadius="11" Padding="3"
                    Background="{DynamicResource Surface}" BorderBrush="{DynamicResource Stroke}" BorderThickness="1">
              <WrapPanel x:Name="ProfileBar"/>
            </Border>
          </Grid>

          <!-- Search and list tools -->
          <Grid Grid.Row="3">
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="*"/>
              <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <Border CornerRadius="11" Background="{DynamicResource Surface}" BorderBrush="{DynamicResource Stroke}" BorderThickness="1" Height="38">
              <Grid>
                <TextBlock Text="&#xE721;" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" Foreground="{DynamicResource TextFaint}"
                           Margin="13,0,0,0" VerticalAlignment="Center" FontSize="12"/>
                <TextBlock x:Name="Placeholder" Text="Search running apps" Foreground="{DynamicResource TextFaint}" FontSize="13"
                           Margin="36,0,0,0" VerticalAlignment="Center" IsHitTestVisible="False"/>
                <TextBox x:Name="SearchBox" Margin="32,0,10,0" VerticalAlignment="Center" Background="Transparent"
                         BorderThickness="0" Foreground="{DynamicResource Text}" CaretBrush="{DynamicResource Text}"
                         SelectionBrush="{DynamicResource Accent}" FontSize="13"/>
              </Grid>
            </Border>
            <StackPanel Grid.Column="1" Orientation="Horizontal" Margin="8,0,0,0" VerticalAlignment="Center">
              <Button x:Name="AllBtn" Style="{StaticResource Ghost}" Content="Select all" ToolTip="Switch on every app in the list"/>
              <Button x:Name="NoneBtn" Style="{StaticResource Ghost}" Content="Clear" ToolTip="Switch off every app in the list"/>
              <Button x:Name="RefreshBtn" Style="{StaticResource Icon}" Content="&#xE72C;" FontSize="13" ToolTip="Refresh the list"/>
            </StackPanel>
          </Grid>

          <!-- App list -->
          <Grid Grid.Row="4" Margin="0,10,0,0">
            <ScrollViewer VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
              <ItemsControl x:Name="AppList" Margin="0,0,8,0">
                <ItemsControl.ItemTemplate>
                  <DataTemplate>
                    <CheckBox IsChecked="{Binding Selected, Mode=TwoWay}" Cursor="Hand" Focusable="False">
                      <CheckBox.Template>
                        <ControlTemplate TargetType="CheckBox">
                          <Border x:Name="row" Background="{DynamicResource Surface}" BorderBrush="{DynamicResource Stroke}" BorderThickness="1"
                                  CornerRadius="12" Padding="12,10" Margin="0,0,0,6">
                            <Grid>
                              <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="Auto"/>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="Auto"/>
                                <ColumnDefinition Width="Auto"/>
                                <ColumnDefinition Width="Auto"/>
                              </Grid.ColumnDefinitions>
                              <Border Width="36" Height="36" CornerRadius="10" Background="{DynamicResource Surface2}">
                                <Image Source="{Binding Icon}" Width="24" Height="24" RenderOptions.BitmapScalingMode="HighQuality"/>
                              </Border>
                              <StackPanel Grid.Column="1" Margin="12,0,10,0" VerticalAlignment="Center">
                                <TextBlock Text="{Binding Title}" Foreground="{DynamicResource Text}" FontSize="13.5" FontWeight="SemiBold"
                                           TextTrimming="CharacterEllipsis"/>
                                <TextBlock Text="{Binding Subtitle}" Foreground="{DynamicResource TextFaint}" FontSize="11.5" Margin="0,1,0,0"
                                           TextTrimming="CharacterEllipsis"/>
                              </StackPanel>
                              <StackPanel Grid.Column="2" VerticalAlignment="Center" Margin="0,0,14,0">
                                <TextBlock Text="{Binding MemText}" Foreground="{DynamicResource TextMuted}" FontSize="12.5" HorizontalAlignment="Right"/>
                                <TextBlock x:Name="vramText" Text="{Binding VramText}" Foreground="{DynamicResource Info}" FontSize="11"
                                           HorizontalAlignment="Right" Margin="0,1,0,0"/>
                              </StackPanel>
                              <ToggleButton x:Name="restoreToggle" Grid.Column="3" Visibility="Collapsed" Margin="0,0,10,0"
                                            IsChecked="{Binding NoRestore, Mode=TwoWay}" Cursor="Hand" Focusable="False"
                                            VerticalAlignment="Center">
                                <ToggleButton.Template>
                                  <ControlTemplate TargetType="ToggleButton">
                                    <Border x:Name="chip" CornerRadius="8" Padding="8,4" Background="{DynamicResource Surface2}"
                                            ToolTip="Will come back on Restore. Click to close it without bringing it back.">
                                      <StackPanel Orientation="Horizontal">
                                        <TextBlock x:Name="glyph" Text="&#xE72C;" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets"
                                                   FontSize="11" Foreground="{DynamicResource TextMuted}" VerticalAlignment="Center"/>
                                        <TextBlock x:Name="label" Text="Restore" FontSize="11" Foreground="{DynamicResource TextMuted}"
                                                   Margin="5,0,0,0" VerticalAlignment="Center"/>
                                      </StackPanel>
                                    </Border>
                                    <ControlTemplate.Triggers>
                                      <Trigger Property="IsMouseOver" Value="True">
                                        <Setter TargetName="chip" Property="Background" Value="{DynamicResource Hover}"/>
                                      </Trigger>
                                      <Trigger Property="IsChecked" Value="True">
                                        <Setter TargetName="glyph" Property="Text" Value="&#xE711;"/>
                                        <Setter TargetName="glyph" Property="Foreground" Value="{DynamicResource Warn}"/>
                                        <Setter TargetName="label" Property="Text" Value="Close only"/>
                                        <Setter TargetName="label" Property="Foreground" Value="{DynamicResource Warn}"/>
                                        <Setter TargetName="chip" Property="ToolTip"
                                                Value="Closes but won't come back on Restore. Click to restore it again."/>
                                      </Trigger>
                                    </ControlTemplate.Triggers>
                                  </ControlTemplate>
                                </ToggleButton.Template>
                              </ToggleButton>
                              <Border x:Name="track" Grid.Column="4" Width="42" Height="24" CornerRadius="12"
                                      Background="{DynamicResource Track}" VerticalAlignment="Center">
                                <Ellipse x:Name="knob" Width="16" Height="16" Fill="{DynamicResource Knob}"
                                         HorizontalAlignment="Left" Margin="4,0,0,0"/>
                              </Border>
                            </Grid>
                          </Border>
                          <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                              <Setter TargetName="row" Property="BorderBrush" Value="{DynamicResource AccentStroke}"/>
                            </Trigger>
                            <Trigger Property="IsChecked" Value="True">
                              <Setter TargetName="row" Property="Background" Value="{DynamicResource AccentSoft}"/>
                              <Setter TargetName="row" Property="BorderBrush" Value="{DynamicResource AccentStroke}"/>
                              <Setter TargetName="track" Property="Background" Value="{DynamicResource AccentBrush}"/>
                              <Setter TargetName="knob" Property="Fill" Value="{DynamicResource OnAccent}"/>
                              <Setter TargetName="knob" Property="HorizontalAlignment" Value="Right"/>
                              <Setter TargetName="knob" Property="Margin" Value="0,0,4,0"/>
                              <Setter TargetName="restoreToggle" Property="Visibility" Value="Visible"/>
                            </Trigger>
                            <DataTrigger Binding="{Binding VramText}" Value="">
                              <Setter TargetName="vramText" Property="Visibility" Value="Collapsed"/>
                            </DataTrigger>
                          </ControlTemplate.Triggers>
                        </ControlTemplate>
                      </CheckBox.Template>
                    </CheckBox>
                  </DataTemplate>
                </ItemsControl.ItemTemplate>
              </ItemsControl>
            </ScrollViewer>
            <StackPanel x:Name="EmptyState" HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed">
              <TextBlock Text="&#xE73E;" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" FontSize="26"
                         Foreground="{DynamicResource TextFaint}" HorizontalAlignment="Center"/>
              <TextBlock x:Name="EmptyText" Text="Nothing to close right now" Foreground="{DynamicResource TextMuted}" FontSize="14"
                         FontWeight="SemiBold" HorizontalAlignment="Center" Margin="0,10,0,0"/>
              <TextBlock x:Name="EmptyHint" Text="" Foreground="{DynamicResource TextFaint}" FontSize="12"
                         HorizontalAlignment="Center" Margin="0,4,0,0"/>
            </StackPanel>
          </Grid>

          <!-- What just happened -->
          <Grid Grid.Row="5" Margin="2,10,0,0">
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="Auto"/>
              <ColumnDefinition Width="*"/>
            </Grid.ColumnDefinitions>
            <Ellipse x:Name="StatusDot" Width="7" Height="7" Fill="{DynamicResource TextFaint}" VerticalAlignment="Top" Margin="0,6,9,0"/>
            <TextBlock x:Name="StatusText" Grid.Column="1" Text="Ready." Foreground="{DynamicResource TextMuted}" FontSize="12.5" TextWrapping="Wrap"/>
          </Grid>
        </Grid>

        <!-- Action bar: what you'll get on the left, the two things you can do on the right -->
        <Border Grid.Row="1" Background="{DynamicResource Surface}" BorderBrush="{DynamicResource Stroke}" BorderThickness="0,1,0,0"
                CornerRadius="0,0,17,17" Padding="22,14,22,16">
          <Grid>
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="*"/>
              <ColumnDefinition Width="Auto"/>
              <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <StackPanel VerticalAlignment="Center" Margin="0,0,12,0">
              <StackPanel Orientation="Horizontal">
                <TextBlock x:Name="FreeValue" Text="0 MB" FontSize="20" FontWeight="SemiBold" Foreground="{DynamicResource Ok}"/>
                <TextBlock Text="WILL FREE" Style="{StaticResource Label}" Margin="8,0,0,4" VerticalAlignment="Bottom"/>
              </StackPanel>
              <TextBlock x:Name="FreeSub" Text="" FontSize="11.5" Foreground="{DynamicResource TextMuted}" Margin="0,1,0,0"
                         TextTrimming="CharacterEllipsis"/>
            </StackPanel>
            <Button x:Name="RestoreBtn" Grid.Column="1" Style="{StaticResource Btn}" Content="Restore apps" MinWidth="140" Margin="0,0,10,0"
                    ToolTip="Bring back the apps Sideline closed"/>
            <Button x:Name="EnterBtn" Grid.Column="2" Style="{StaticResource Primary}" Content="Sideline apps" MinWidth="150"
                    ToolTip="Close the apps that are switched on"/>
          </Grid>
        </Border>

        <!-- Questions (new profile, rename, delete) are asked here, inside the window -->
        <Border x:Name="Dialog" Grid.RowSpan="2" CornerRadius="17" Background="{DynamicResource Scrim}" Visibility="Collapsed">
          <Border Style="{StaticResource Card}" Width="380" Padding="22,20" HorizontalAlignment="Center" VerticalAlignment="Center">
            <StackPanel>
              <TextBlock x:Name="DialogTitle" FontSize="16" FontWeight="SemiBold" Foreground="{DynamicResource Text}" TextWrapping="Wrap"/>
              <TextBlock x:Name="DialogText" FontSize="12.5" Foreground="{DynamicResource TextMuted}" TextWrapping="Wrap" Margin="0,6,0,0"/>
              <Border x:Name="DialogInputWrap" CornerRadius="10" Height="38" Margin="0,14,0,0"
                      Background="{DynamicResource Win}" BorderBrush="{DynamicResource Stroke}" BorderThickness="1">
                <TextBox x:Name="DialogInput" Margin="10,0,10,0" VerticalAlignment="Center" Background="Transparent" BorderThickness="0"
                         Foreground="{DynamicResource Text}" CaretBrush="{DynamicResource Text}"
                         SelectionBrush="{DynamicResource Accent}" FontSize="13" MaxLength="40"/>
              </Border>
              <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,18,0,0">
                <Button x:Name="DialogCancel" Style="{StaticResource Btn}" Content="Cancel" MinWidth="92" Padding="14,9" Margin="0,0,8,0"/>
                <Button x:Name="DialogOk" Style="{StaticResource Primary}" Content="OK" MinWidth="92" Padding="14,9"/>
              </StackPanel>
            </StackPanel>
          </Border>
        </Border>
      </Grid>
    </Border>

    <!-- Drop-down used by the theme picker, the settings menu and the profile right-click menu -->
    <Popup x:Name="MenuPopup" AllowsTransparency="True" StaysOpen="False" Placement="Bottom" PopupAnimation="Fade">
      <Grid Margin="10">
        <Border CornerRadius="12" Background="{DynamicResource Surface}">
          <Border.Effect><DropShadowEffect BlurRadius="14" ShadowDepth="2" Opacity="0.35" Color="Black"/></Border.Effect>
        </Border>
        <Border CornerRadius="12" BorderBrush="{DynamicResource Stroke}" BorderThickness="1" Padding="5">
          <StackPanel x:Name="MenuPanel" Width="210"/>
        </Border>
      </Grid>
    </Popup>
  </Grid>
</Window>
'@

# Builds the window from the XAML, paints it with the saved theme and wires up every control.
# Kept apart from the start-up code below so tools\screenshot.ps1 can build the same window.
function Initialize-Window {
    $script:window = [Windows.Markup.XamlReader]::Parse($xaml)

    foreach ($n in 'TitleBar', 'ThemeBtn', 'SettingsBtn', 'MinBtn', 'CloseBtn', 'ModePill', 'ModeDot', 'ModeText', 'ModeDetail',
                   'RamValue', 'RamBar', 'VramValue', 'VramBar', 'FreeValue', 'FreeSub', 'Placeholder', 'SearchBox',
                   'AllBtn', 'NoneBtn', 'RefreshBtn', 'ProfileBar', 'AppList', 'EmptyState', 'EmptyText', 'EmptyHint',
                   'StatusDot', 'StatusText', 'RestoreBtn', 'EnterBtn', 'MenuPopup', 'MenuPanel',
                   'Dialog', 'DialogTitle', 'DialogText', 'DialogInputWrap', 'DialogInput', 'DialogCancel', 'DialogOk') {
        $control = $script:window.FindName($n)
        if (-not $control) { throw "The window is missing its $n control." }
        Set-Variable -Name $n -Value $control -Scope Script
    }

    Set-Theme $script:ThemeName

    $AppList.ItemsSource = $script:View
    $script:View.Filter = [Predicate[object]] {
        param($o)
        $q = $script:SearchText
        if (-not $q) { return $true }
        return ($o.Title.IndexOf($q, [StringComparison]::OrdinalIgnoreCase) -ge 0) -or
               ($o.Name.IndexOf($q, [StringComparison]::OrdinalIgnoreCase) -ge 0)
    }

    # window chrome
    $TitleBar.add_MouseLeftButtonDown({ try { $script:window.DragMove() } catch {} })
    $MinBtn.add_Click({ $script:window.WindowState = 'Minimized' })
    $CloseBtn.add_Click({ $script:window.Close() })

    # theme picker and settings menu
    $MenuPopup.add_Closed({ $script:MenuClosedAt = Get-Date })
    $ThemeBtn.add_Click({    Invoke-Safe { if (-not (Test-MenuJustClosed $ThemeBtn))    { Show-ThemeMenu } } })
    $SettingsBtn.add_Click({ Invoke-Safe { if (-not (Test-MenuJustClosed $SettingsBtn)) { Show-SettingsMenu } } })

    # search + bulk toggles
    $SearchBox.add_TextChanged({
        $script:SearchText = $SearchBox.Text.Trim()
        $Placeholder.Visibility = if ($SearchBox.Text.Length) { 'Collapsed' } else { 'Visible' }
        $script:View.Refresh()
        Update-Empty
    })
    $AllBtn.add_Click({  Invoke-Safe { foreach ($i in @($script:View)) { $i.Selected = $true } } })
    $NoneBtn.add_Click({ Invoke-Safe { foreach ($i in @($script:View)) { $i.Selected = $false } } })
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
                Set-Status 'Common background apps are switched on to start with. Change anything you like and it will be remembered.'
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
