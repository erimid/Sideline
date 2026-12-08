<#
    Sideline
    Close background apps before local AI work, then put them all back with one click.

    - Toggle which apps should close (your choices are remembered).
    - "Sideline apps" saves a snapshot of those apps, closes them, and shows what you freed.
    - "Restore apps" relaunches everything from the snapshot (even after a reboot).
    - Profiles (AI, Gaming, your own) each remember their own set of apps.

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
function Set-Status([string]$msg, [string]$kind = 'info') {
    if ($script:Headless) {
        try { Add-Content -Path $ActivityLog -Value ("[{0}] {1}" -f (Get-Date -Format s), $msg) } catch {}
        return
    }
    $c = switch ($kind) { 'ok' { '#3DDC97' } 'warn' { '#FFB547' } 'err' { '#FF5C7A' } default { '#6B7183' } }
    $StatusDot.Fill  = Get-Brush $c
    $StatusText.Text = $msg
}

function Update-Summary {
    if ($script:Headless) { return }
    $sel = @($script:Items | Where-Object { $_.Selected })
    $mb = ($sel | Measure-Object -Property MemMB -Sum).Sum
    if (-not $mb) { $mb = 0 }
    $FreeValue.Text = Format-Size $mb
    $vmb = ($sel | Measure-Object -Property VramMB -Sum).Sum
    $FreeSub.Text   = '{0} app{1} switched on' -f $sel.Count, $(if ($sel.Count -eq 1) { '' } else { 's' })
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
        $ModeText.Foreground = Get-Brush '#3DDC97'
        $ModeDot.Fill       = Get-Brush '#3DDC97'
        $ModePill.Background = Get-Brush '#13291F'
        $ModeDetail.Text    = "{0} app{1} waiting to come back  ·  since {2}" -f $apps.Count, $(if ($apps.Count -eq 1) { '' } else { 's' }), $since
        $RestoreBtn.Content = "Restore {0} app{1}" -f $apps.Count, $(if ($apps.Count -eq 1) { '' } else { 's' })
        $RestoreBtn.IsEnabled = -not $script:Busy
        $EnterBtn.Content   = 'Close more'
    } else {
        $ModeText.Text      = 'NORMAL'
        $ModeText.Foreground = Get-Brush '#C9CDD8'
        $ModeDot.Fill       = Get-Brush '#6B7183'
        $ModePill.Background = Get-Brush '#1E2230'
        $ModeDetail.Text    = 'Switch on the apps to close, then hit Sideline apps.'
        $RestoreBtn.Content = 'Restore apps'
        $RestoreBtn.IsEnabled = $false
        $EnterBtn.Content   = 'Sideline apps'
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
    $EmptyText.Visibility = if ($script:View.IsEmpty) { 'Visible' } else { 'Collapsed' }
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
    if ($denied.Count)  { $msg += " Couldn't close $(@($denied) -join ', ') - try Run as admin."; $kind = 'warn' }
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

# ---------------------------------------------------------------- profiles
function Read-ProfileName([string]$prompt, [string]$default = '') {
    Add-Type -AssemblyName Microsoft.VisualBasic
    $n = [Microsoft.VisualBasic.Interaction]::InputBox($prompt, 'Sideline', $default)
    if ($n) { $n = $n.Trim() }
    if (-not $n) { return $null }
    if ($n -match '["\\]') { Set-Status 'Profile names can''t contain quotes or backslashes.' 'warn'; return $null }
    return $n
}

function Switch-Profile([string]$name) {
    Select-Profile $name
    Save-Settings
    Update-ProfileBar
    Load-Apps
    Set-Status "Switched to the $($script:ActiveProfile) profile."
}

function New-SidelineProfile {
    $n = Read-ProfileName 'Name for the new profile (it starts with the apps switched on now):'
    if (-not $n) { return }
    if (Find-ProfileName $n) { Set-Status "There's already a profile called $n." 'warn'; return }
    $script:Profiles[$n] = New-ProfileData @($script:CloseList) @($script:NoRestore)
    Switch-Profile $n
}

function Rename-SidelineProfile([string]$old) {
    $n = Read-ProfileName "New name for the $old profile:" $old
    if (-not $n -or $n -ceq $old) { return }
    if ((Find-ProfileName $n) -and -not ($n -ieq $old)) { Set-Status "There's already a profile called $n." 'warn'; return }
    $copy = [ordered]@{}
    foreach ($k in $script:Profiles.Keys) { if ($k -eq $old) { $copy[$n] = $script:Profiles[$k] } else { $copy[$k] = $script:Profiles[$k] } }
    $script:Profiles = $copy
    Switch-Profile $(if ($script:ActiveProfile -eq $old) { $n } else { $script:ActiveProfile })
}

function Remove-SidelineProfile([string]$name) {
    if ($script:Profiles.Count -le 1) { Set-Status 'You need at least one profile.' 'warn'; return }
    $ok = [System.Windows.MessageBox]::Show("Delete the $name profile?", 'Sideline', 'YesNo', 'Question')
    if ($ok -ne 'Yes') { return }
    $script:Profiles.Remove($name)
    Switch-Profile $(if ($script:ActiveProfile -eq $name) { @($script:Profiles.Keys)[0] } else { $script:ActiveProfile })
}

function Update-ProfileBar {
    if ($script:Headless -or -not $ProfileBar) { return }
    $ProfileBar.Children.Clear()
    foreach ($k in @($script:Profiles.Keys)) {
        $b = New-Object System.Windows.Controls.Button
        $b.Content = $k
        $b.Tag     = $k
        $b.Style   = $window.FindResource($(if ($k -eq $script:ActiveProfile) { 'PillActive' } else { 'Pill' }))
        $b.ToolTip = 'Right-click to rename or delete'
        $b.add_Click({ param($s, $e) Invoke-Safe { if ($s.Tag -ne $script:ActiveProfile) { Switch-Profile $s.Tag } } })

        $menu = New-Object System.Windows.Controls.ContextMenu
        $ren  = New-Object System.Windows.Controls.MenuItem; $ren.Header = 'Rename'; $ren.Tag = $k
        $ren.add_Click({ param($s, $e) Invoke-Safe { Rename-SidelineProfile $s.Tag } })
        $del  = New-Object System.Windows.Controls.MenuItem; $del.Header = 'Delete'; $del.Tag = $k
        $del.IsEnabled = $script:Profiles.Count -gt 1
        $del.add_Click({ param($s, $e) Invoke-Safe { Remove-SidelineProfile $s.Tag } })
        [void]$menu.Items.Add($ren); [void]$menu.Items.Add($del)
        $b.ContextMenu = $menu

        [void]$ProfileBar.Children.Add($b)
    }
    $add = New-Object System.Windows.Controls.Button
    $add.Content = '+ New'
    $add.Style   = $window.FindResource('Ghost')
    $add.ToolTip = 'New profile from the apps switched on now'
    $add.add_Click({ Invoke-Safe { New-SidelineProfile } })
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
$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Sideline" Width="620" Height="780" MinWidth="500" MinHeight="600"
        WindowStartupLocation="CenterScreen" WindowStyle="None" AllowsTransparency="True"
        Background="Transparent" ResizeMode="CanResize"
        FontFamily="Segoe UI Variable Text, Segoe UI" UseLayoutRounding="True"
        TextOptions.TextFormattingMode="Display">
  <WindowChrome.WindowChrome>
    <WindowChrome CaptionHeight="0" ResizeBorderThickness="10" GlassFrameThickness="0" CornerRadius="0"/>
  </WindowChrome.WindowChrome>

  <Window.Resources>
    <LinearGradientBrush x:Key="Accent" StartPoint="0,0" EndPoint="1,1">
      <GradientStop Color="#7C5CFF" Offset="0"/>
      <GradientStop Color="#00B8FF" Offset="1"/>
    </LinearGradientBrush>

    <Style x:Key="Btn" TargetType="Button">
      <Setter Property="Foreground" Value="#E8EAF0"/>
      <Setter Property="Background" Value="#1E2230"/>
      <Setter Property="BorderBrush" Value="#2C3142"/>
      <Setter Property="Padding" Value="18,11"/>
      <Setter Property="FontSize" Value="13.5"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Focusable" Value="False"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="b" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                    BorderThickness="1" CornerRadius="10" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="Opacity" Value="0.85"/></Trigger>
              <Trigger Property="IsPressed" Value="True"><Setter TargetName="b" Property="Opacity" Value="0.7"/></Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter TargetName="b" Property="Opacity" Value="0.35"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="Primary" TargetType="Button" BasedOn="{StaticResource Btn}">
      <Setter Property="Background" Value="{StaticResource Accent}"/>
      <Setter Property="BorderBrush" Value="Transparent"/>
      <Setter Property="Foreground" Value="White"/>
    </Style>

    <Style x:Key="Ghost" TargetType="Button">
      <Setter Property="Foreground" Value="#9AA0B2"/>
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
                <Setter TargetName="b" Property="Background" Value="#1C2030"/>
                <Setter Property="Foreground" Value="#E8EAF0"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="Chrome" TargetType="Button" BasedOn="{StaticResource Ghost}">
      <Setter Property="FontFamily" Value="Segoe Fluent Icons, Segoe MDL2 Assets"/>
      <Setter Property="FontSize" Value="10"/>
      <Setter Property="Width" Value="38"/>
      <Setter Property="Height" Value="30"/>
      <Setter Property="Padding" Value="0"/>
    </Style>

    <Style x:Key="Pill" TargetType="Button">
      <Setter Property="Foreground" Value="#9AA0B2"/>
      <Setter Property="Background" Value="#151822"/>
      <Setter Property="BorderBrush" Value="#222634"/>
      <Setter Property="Padding" Value="12,5"/>
      <Setter Property="Margin" Value="0,0,6,0"/>
      <Setter Property="FontSize" Value="12.5"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Focusable" Value="False"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="b" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                    BorderThickness="1" CornerRadius="14" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="Opacity" Value="0.85"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="PillActive" TargetType="Button" BasedOn="{StaticResource Pill}">
      <Setter Property="Background" Value="{StaticResource Accent}"/>
      <Setter Property="BorderBrush" Value="Transparent"/>
      <Setter Property="Foreground" Value="White"/>
    </Style>

    <Style x:Key="Card" TargetType="Border">
      <Setter Property="CornerRadius" Value="12"/>
      <Setter Property="Padding" Value="14,12"/>
      <Setter Property="Background" Value="#151822"/>
      <Setter Property="BorderBrush" Value="#222634"/>
      <Setter Property="BorderThickness" Value="1"/>
    </Style>

    <Style x:Key="Label" TargetType="TextBlock">
      <Setter Property="FontSize" Value="10.5"/>
      <Setter Property="FontWeight" Value="Bold"/>
      <Setter Property="Foreground" Value="#6B7183"/>
    </Style>

    <Style x:Key="Value" TargetType="TextBlock">
      <Setter Property="FontSize" Value="17"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Foreground" Value="#F2F4F8"/>
      <Setter Property="Margin" Value="0,4,0,0"/>
    </Style>

    <Style TargetType="ProgressBar">
      <Setter Property="Height" Value="5"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ProgressBar">
            <Grid>
              <Border x:Name="PART_Track" CornerRadius="3" Background="#222634"/>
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
                      <Border CornerRadius="3" Background="#2C3142"/>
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
    <Border CornerRadius="18" Background="#0E1016">
      <Border.Effect><DropShadowEffect BlurRadius="28" ShadowDepth="0" Opacity="0.6" Color="Black"/></Border.Effect>
    </Border>

    <Border CornerRadius="18" BorderBrush="#232837" BorderThickness="1">
      <Grid Margin="22,14,22,20">
        <Grid.RowDefinitions>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="*"/>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <!-- Title bar -->
        <Grid x:Name="TitleBar" Background="Transparent" Margin="0,0,-12,10">
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="Auto"/>
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="Auto"/>
          </Grid.ColumnDefinitions>
          <Border Width="38" Height="38" CornerRadius="11" Background="{StaticResource Accent}" Margin="0,6,0,0">
            <TextBlock Text="&#xE945;" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" FontSize="18"
                       Foreground="White" HorizontalAlignment="Center" VerticalAlignment="Center"/>
          </Border>
          <StackPanel Grid.Column="1" Margin="13,6,0,0" VerticalAlignment="Center">
            <TextBlock Text="Sideline" FontSize="19" FontWeight="SemiBold" Foreground="#F2F4F8"/>
            <TextBlock Text="Clear the decks for local AI, then put everything back" FontSize="12" Foreground="#6B7183"/>
          </StackPanel>
          <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Top">
            <Button x:Name="AdminBtn" Style="{StaticResource Ghost}" Content="Run as admin" Margin="0,0,4,0"
                    ToolTip="Lets Sideline see and close apps that run with admin rights (some RGB / peripheral software)"/>
            <Button x:Name="MinBtn" Style="{StaticResource Chrome}" Content="&#xE921;"/>
            <Button x:Name="CloseBtn" Style="{StaticResource Chrome}" Content="&#xE8BB;"/>
          </StackPanel>
        </Grid>

        <!-- Mode banner -->
        <Border Grid.Row="1" Style="{StaticResource Card}" Margin="0,4,0,10">
          <Grid>
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="Auto"/>
              <ColumnDefinition Width="*"/>
            </Grid.ColumnDefinitions>
            <Border x:Name="ModePill" CornerRadius="8" Padding="10,5" Background="#1E2230" VerticalAlignment="Center">
              <StackPanel Orientation="Horizontal">
                <Ellipse x:Name="ModeDot" Width="8" Height="8" Fill="#6B7183" Margin="0,0,7,0" VerticalAlignment="Center"/>
                <TextBlock x:Name="ModeText" Text="NORMAL" FontSize="11" FontWeight="Bold" Foreground="#C9CDD8"/>
              </StackPanel>
            </Border>
            <TextBlock x:Name="ModeDetail" Grid.Column="1" Margin="12,0,0,0" VerticalAlignment="Center"
                       Foreground="#A3A9BA" FontSize="12.5" TextTrimming="CharacterEllipsis"/>
          </Grid>
        </Border>

        <!-- Stats -->
        <UniformGrid Grid.Row="2" Columns="3" Margin="0,0,0,12">
          <Border Style="{StaticResource Card}" Margin="0,0,5,0">
            <StackPanel>
              <TextBlock Text="RAM IN USE" Style="{StaticResource Label}"/>
              <TextBlock x:Name="RamValue" Text="-" Style="{StaticResource Value}"/>
              <ProgressBar x:Name="RamBar" Foreground="{StaticResource Accent}" Margin="0,9,0,0"/>
            </StackPanel>
          </Border>
          <Border Style="{StaticResource Card}" Margin="5,0,5,0">
            <StackPanel>
              <TextBlock Text="VRAM IN USE" Style="{StaticResource Label}"/>
              <TextBlock x:Name="VramValue" Text="-" Style="{StaticResource Value}"/>
              <ProgressBar x:Name="VramBar" Foreground="{StaticResource Accent}" Margin="0,9,0,0"/>
            </StackPanel>
          </Border>
          <Border Style="{StaticResource Card}" Margin="5,0,0,0">
            <StackPanel>
              <TextBlock Text="WILL FREE" Style="{StaticResource Label}"/>
              <TextBlock x:Name="FreeValue" Text="0 MB" Style="{StaticResource Value}" Foreground="#3DDC97"/>
              <TextBlock x:Name="FreeSub" Text="" FontSize="11.5" Foreground="#6B7183" Margin="0,4,0,0"/>
            </StackPanel>
          </Border>
        </UniformGrid>

        <!-- Profiles + toolbar -->
        <StackPanel Grid.Row="3">
        <Grid Margin="0,0,0,10">
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="Auto"/>
            <ColumnDefinition Width="*"/>
          </Grid.ColumnDefinitions>
          <TextBlock Text="PROFILE" Style="{StaticResource Label}" VerticalAlignment="Center" Margin="2,0,12,0"/>
          <WrapPanel x:Name="ProfileBar" Grid.Column="1" VerticalAlignment="Center"/>
        </Grid>
        <Grid>
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="Auto"/>
          </Grid.ColumnDefinitions>
          <Border CornerRadius="10" Background="#151822" BorderBrush="#222634" BorderThickness="1" Height="38">
            <Grid>
              <TextBlock Text="&#xE721;" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" Foreground="#6B7183"
                         Margin="13,0,0,0" VerticalAlignment="Center" FontSize="12"/>
              <TextBlock x:Name="Placeholder" Text="Search running apps" Foreground="#5A6072" FontSize="13"
                         Margin="36,0,0,0" VerticalAlignment="Center" IsHitTestVisible="False"/>
              <TextBox x:Name="SearchBox" Margin="32,0,10,0" VerticalAlignment="Center" Background="Transparent"
                       BorderThickness="0" Foreground="#E8EAF0" CaretBrush="#E8EAF0" FontSize="13"/>
            </Grid>
          </Border>
          <StackPanel Grid.Column="1" Orientation="Horizontal" Margin="8,0,0,0">
            <Button x:Name="AllBtn" Style="{StaticResource Ghost}" Content="All"/>
            <Button x:Name="NoneBtn" Style="{StaticResource Ghost}" Content="None"/>
            <Button x:Name="RefreshBtn" Style="{StaticResource Ghost}" ToolTip="Refresh list"
                    FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" Content="&#xE72C;" FontSize="13"/>
          </StackPanel>
        </Grid>
        </StackPanel>

        <!-- App list -->
        <Grid Grid.Row="4" Margin="0,10,0,0">
          <ScrollViewer VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
            <ItemsControl x:Name="AppList" Margin="0,0,8,0">
              <ItemsControl.ItemTemplate>
                <DataTemplate>
                  <CheckBox IsChecked="{Binding Selected, Mode=TwoWay}" Cursor="Hand" Focusable="False">
                    <CheckBox.Template>
                      <ControlTemplate TargetType="CheckBox">
                        <Border x:Name="row" Background="#141720" BorderBrush="#1F2330" BorderThickness="1"
                                CornerRadius="11" Padding="12,10" Margin="0,0,0,6">
                          <Grid>
                            <Grid.ColumnDefinitions>
                              <ColumnDefinition Width="Auto"/>
                              <ColumnDefinition Width="*"/>
                              <ColumnDefinition Width="Auto"/>
                              <ColumnDefinition Width="Auto"/>
                              <ColumnDefinition Width="Auto"/>
                            </Grid.ColumnDefinitions>
                            <Border Width="36" Height="36" CornerRadius="9" Background="#1C2030">
                              <Image Source="{Binding Icon}" Width="24" Height="24" RenderOptions.BitmapScalingMode="HighQuality"/>
                            </Border>
                            <StackPanel Grid.Column="1" Margin="12,0,10,0" VerticalAlignment="Center">
                              <TextBlock Text="{Binding Title}" Foreground="#E8EAF0" FontSize="13.5" FontWeight="SemiBold"
                                         TextTrimming="CharacterEllipsis"/>
                              <TextBlock Text="{Binding Subtitle}" Foreground="#6B7183" FontSize="11.5" Margin="0,1,0,0"
                                         TextTrimming="CharacterEllipsis"/>
                            </StackPanel>
                            <StackPanel Grid.Column="2" VerticalAlignment="Center" Margin="0,0,14,0">
                              <TextBlock Text="{Binding MemText}" Foreground="#8A90A2" FontSize="12.5" HorizontalAlignment="Right"/>
                              <TextBlock x:Name="vramText" Text="{Binding VramText}" Foreground="#5FA8FF" FontSize="11"
                                         HorizontalAlignment="Right" Margin="0,1,0,0"/>
                            </StackPanel>
                            <ToggleButton x:Name="restoreToggle" Grid.Column="3" Visibility="Collapsed" Margin="0,0,10,0"
                                          IsChecked="{Binding NoRestore, Mode=TwoWay}" Cursor="Hand" Focusable="False"
                                          VerticalAlignment="Center">
                              <ToggleButton.Template>
                                <ControlTemplate TargetType="ToggleButton">
                                  <Border x:Name="chip" CornerRadius="7" Padding="7,4" Background="#1C2030"
                                          ToolTip="Will come back on Restore. Click to close it without bringing it back.">
                                    <StackPanel Orientation="Horizontal">
                                      <TextBlock x:Name="glyph" Text="&#xE72C;" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets"
                                                 FontSize="11" Foreground="#8A90A2" VerticalAlignment="Center"/>
                                      <TextBlock x:Name="label" Text="Restore" FontSize="11" Foreground="#8A90A2"
                                                 Margin="5,0,0,0" VerticalAlignment="Center"/>
                                    </StackPanel>
                                  </Border>
                                  <ControlTemplate.Triggers>
                                    <Trigger Property="IsMouseOver" Value="True">
                                      <Setter TargetName="chip" Property="Background" Value="#262A38"/>
                                    </Trigger>
                                    <Trigger Property="IsChecked" Value="True">
                                      <Setter TargetName="glyph" Property="Text" Value="&#xE711;"/>
                                      <Setter TargetName="glyph" Property="Foreground" Value="#FFB547"/>
                                      <Setter TargetName="label" Property="Text" Value="Close only"/>
                                      <Setter TargetName="label" Property="Foreground" Value="#FFB547"/>
                                      <Setter TargetName="chip" Property="ToolTip"
                                              Value="Closes but won't come back on Restore. Click to restore it again."/>
                                    </Trigger>
                                  </ControlTemplate.Triggers>
                                </ControlTemplate>
                              </ToggleButton.Template>
                            </ToggleButton>
                            <Border x:Name="track" Grid.Column="4" Width="42" Height="24" CornerRadius="12"
                                    Background="#262A38" VerticalAlignment="Center">
                              <Ellipse x:Name="knob" Width="16" Height="16" Fill="#7E8497"
                                       HorizontalAlignment="Left" Margin="4,0,0,0"/>
                            </Border>
                          </Grid>
                        </Border>
                        <ControlTemplate.Triggers>
                          <Trigger Property="IsMouseOver" Value="True">
                            <Setter TargetName="row" Property="Background" Value="#191C27"/>
                          </Trigger>
                          <Trigger Property="IsChecked" Value="True">
                            <Setter TargetName="row" Property="BorderBrush" Value="#43389A"/>
                            <Setter TargetName="track" Property="Background" Value="{StaticResource Accent}"/>
                            <Setter TargetName="knob" Property="Fill" Value="White"/>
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
          <TextBlock x:Name="EmptyText" Text="No apps to show" Foreground="#5A6072" FontSize="13"
                     HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed"/>
        </Grid>

        <!-- Status -->
        <Grid Grid.Row="5" Margin="2,12,0,0">
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="Auto"/>
            <ColumnDefinition Width="*"/>
          </Grid.ColumnDefinitions>
          <Ellipse x:Name="StatusDot" Width="7" Height="7" Fill="#6B7183" VerticalAlignment="Top" Margin="0,6,9,0"/>
          <TextBlock x:Name="StatusText" Grid.Column="1" Text="Ready." Foreground="#A3A9BA" FontSize="12.5" TextWrapping="Wrap"/>
        </Grid>

        <!-- Actions -->
        <Grid Grid.Row="6" Margin="0,14,0,0">
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="Auto"/>
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="Auto"/>
            <ColumnDefinition Width="Auto"/>
          </Grid.ColumnDefinitions>
          <Button x:Name="ShortcutBtn" Style="{StaticResource Ghost}" Content="Add desktop shortcut" VerticalAlignment="Center"/>
          <CheckBox x:Name="RestoreMinBox" Grid.Column="1" HorizontalAlignment="Right" VerticalAlignment="Center"
                    Margin="0,0,12,0" Cursor="Hand" Focusable="False"
                    ToolTip="Minimize the windows that restored apps open, for 20 seconds after Restore">
            <CheckBox.Template>
              <ControlTemplate TargetType="CheckBox">
                <StackPanel Orientation="Horizontal" Background="Transparent">
                  <TextBlock x:Name="box" Text="&#xE739;" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" FontSize="14"
                             Foreground="#6B7183" VerticalAlignment="Center"/>
                  <TextBlock x:Name="txt" Text="Restore minimized" FontSize="12.5" Foreground="#9AA0B2"
                             Margin="7,0,0,0" VerticalAlignment="Center"/>
                </StackPanel>
                <ControlTemplate.Triggers>
                  <Trigger Property="IsChecked" Value="True">
                    <Setter TargetName="box" Property="Text" Value="&#xE73A;"/>
                    <Setter TargetName="box" Property="Foreground" Value="#7C5CFF"/>
                    <Setter TargetName="txt" Property="Foreground" Value="#E8EAF0"/>
                  </Trigger>
                  <Trigger Property="IsMouseOver" Value="True">
                    <Setter TargetName="txt" Property="Foreground" Value="#E8EAF0"/>
                  </Trigger>
                </ControlTemplate.Triggers>
              </ControlTemplate>
            </CheckBox.Template>
          </CheckBox>
          <Button x:Name="RestoreBtn" Grid.Column="2" Style="{StaticResource Btn}" Content="Restore apps" MinWidth="150" Margin="0,0,10,0"/>
          <Button x:Name="EnterBtn" Grid.Column="3" Style="{StaticResource Primary}" Content="Sideline apps" MinWidth="170"/>
        </Grid>
      </Grid>
    </Border>
  </Grid>
</Window>
'@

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
    $window = [Windows.Markup.XamlReader]::Parse($xaml)

    foreach ($n in 'TitleBar', 'AdminBtn', 'MinBtn', 'CloseBtn', 'ModePill', 'ModeDot', 'ModeText', 'ModeDetail',
                   'RamValue', 'RamBar', 'VramValue', 'VramBar', 'FreeValue', 'FreeSub', 'Placeholder', 'SearchBox',
                   'AllBtn', 'NoneBtn', 'RefreshBtn', 'ProfileBar', 'AppList', 'EmptyText', 'StatusDot', 'StatusText',
                   'ShortcutBtn', 'RestoreMinBox', 'RestoreBtn', 'EnterBtn') {
        Set-Variable -Name $n -Value $window.FindName($n) -Scope Script
    }

    $AppList.ItemsSource = $script:View
    $script:View.Filter = [Predicate[object]] {
        param($o)
        $q = $script:SearchText
        if (-not $q) { return $true }
        return ($o.Title.IndexOf($q, [StringComparison]::OrdinalIgnoreCase) -ge 0) -or
               ($o.Name.IndexOf($q, [StringComparison]::OrdinalIgnoreCase) -ge 0)
    }

    if ($script:IsAdmin) { $AdminBtn.Visibility = 'Collapsed' }

    # window chrome
    $TitleBar.add_MouseLeftButtonDown({ try { $window.DragMove() } catch {} })
    $MinBtn.add_Click({ $window.WindowState = 'Minimized' })
    $CloseBtn.add_Click({ $window.Close() })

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
    $RestoreMinBox.IsChecked = $script:RestoreMinimized
    $RestoreMinBox.add_Click({ $script:RestoreMinimized = [bool]$RestoreMinBox.IsChecked; Save-Settings })

    $EnterBtn.add_Click({    Invoke-Safe { Start-Sideline } })
    $RestoreBtn.add_Click({  Invoke-Safe { Restore-Apps } })
    $ShortcutBtn.add_Click({ Invoke-Safe { New-DesktopShortcut } })
    $AdminBtn.add_Click({    Invoke-Safe { Restart-AsAdmin } })

    # timers
    $statsTimer = New-Object System.Windows.Threading.DispatcherTimer
    $statsTimer.Interval = [TimeSpan]::FromSeconds(3)
    $statsTimer.add_Tick({ Update-Stats })

    $window.add_Closed({ $statsTimer.Stop(); $script:CloseTimer.Stop() })

    # first paint
    Update-ProfileBar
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
