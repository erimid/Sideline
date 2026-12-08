# Sideline

Close background apps before running local AI or a game, then put them all back with one click.

> **Early release:** this version has not been tested on Windows yet. Try it on a PC where losing
> unsaved work in a background app wouldn't hurt, and please open an issue if anything misbehaves.

![Sideline in its six color themes](docs/screenshots/themes.png)

Sideline is a single PowerShell script with one window and two lists: apps that keep running on the left, apps to
sideline on the right. Click an app to move it across, hit **Sideline apps**, and it closes them and shows how much
memory you got back. When you're done,
**Restore** starts them again, even after a reboot.

## What it does

- **Profiles:** AI and Gaming to start with, each remembering its own apps. The Gaming profile leaves game
  launchers, Discord and overlays alone. The profile button in the title bar switches between them and lets you add,
  rename or delete one.
- Lists the apps running in your Windows session, biggest memory users first, in compact rows with **RAM** and
  **VRAM** columns. VRAM works on any GPU (NVIDIA, AMD or Intel), using the same counters as Task Manager.
- Two bars at the top show RAM and VRAM as what stays in use, what sidelining will free, and what's free already.
- Remembers which apps you put in the sidelining list.
- Before closing anything, saves a snapshot of how to start each app again.
- Closes apps politely first. Windowed apps get their window closed, and tray apps are asked to quit.
  Only apps that are still running after a few seconds are ended. Apps showing a window (for example
  a "save changes?" prompt) are left alone, and the status line tells you.
- Restores everything from the snapshot. Apps that can't be started stay in the snapshot so you can try again.
- **Stays closed:** click an app's **Comes back** chip in the sidelining list to change it to **Stays closed**, and it's
  closed but not brought back.
  This is handy for updaters and launchers you never wanted running anyway.
- **Restore minimized:** switch on **Restore apps minimized** in the settings menu (the gear), and windows that
  restored apps open in the next 20 seconds are minimized. That covers launchers, login windows and splash screens.
- **Color themes:** the palette button in the title bar switches between Midnight (the default), Graphite, Ember and
  Forest (dark), Daylight and Sand (light), or **Match Windows**, which follows your Windows light or dark setting.

## What it will never close

- Anything in the Windows folder, plus core shell processes (Explorer, Start menu, search, terminals).
- **Local AI runtimes:** Ollama, LM Studio, llama.cpp server, KoboldCpp, Python (ComfyUI,
  text-generation-webui and similar run as Python), Jan, GPT4All, AnythingLLM and Msty.
- **Anti-cheat:** Easy Anti-Cheat, BattlEye and the Vanguard tray.
- **Security and privacy:** antivirus tray apps, VPN clients, and the 1Password, Bitwarden and KeePass password managers.
- **Audio, input and accessibility:** Realtek audio, Voicemeeter, NVDA and AutoHotkey.

These apps are hidden from the list. To protect something else, or to allow one of the built-in
ones, see [Settings](#settings).

## Requirements

- Windows 10 or 11
- Windows PowerShell 5.1 (built in)
- VRAM readout: any GPU with a WDDM 2.x driver (Windows 10 1709 or later). NVIDIA cards use `nvidia-smi` for the total when it's available.

## Install

### Installer (recommended)

1. Download **Sideline-Setup-x.y.z.exe** from the [Releases](https://github.com/erimid/sideline/releases) page.
2. Run it. It installs for your user only, so it doesn't need admin rights.
3. Choose whether you want a desktop shortcut, and whether Sideline should start minimized when you sign in.

Sideline then shows up in the Start menu, and you can uninstall it from **Settings → Apps** like any other app.

> **Windows SmartScreen will warn you.** The installer isn't code-signed yet, so Windows shows
> "Windows protected your PC" the first time. Click **More info → Run anyway**. The installer is
> built by GitHub Actions straight from this repository's code, and you can check how in
> [`.github/workflows/release.yml`](.github/workflows/release.yml).

### Portable

1. Download **Sideline-x.y.z-portable.zip** from the Releases page.
2. Right-click the zip **before extracting**, choose **Properties**, tick **Unblock**, then click **OK**.
   Windows marks downloaded scripts as untrusted, and this stops the security warning.
3. Extract it anywhere and double-click **Sideline.exe**, or **Start Sideline.bat**.

Some RGB and peripheral software runs as admin. To close those, open the settings menu (the gear in the title bar)
and pick **Restart as administrator**. Apps you restore will still start as a normal user.

## Command line

`Sideline.exe` (or `Sideline.ps1`) takes these switches, so you can use it from shortcuts, scripts or Task Scheduler:

| Command | What it does |
| --- | --- |
| `Sideline.exe -Profile Gaming` | Opens the window with the Gaming profile selected |
| `Sideline.exe -Sideline` | Closes the last used profile's apps without opening the window |
| `Sideline.exe -Sideline -Profile AI` | Closes the AI profile's apps without opening the window |
| `Sideline.exe -Restore` | Brings sidelined apps back without opening the window |
| `Sideline.exe -Minimized` | Opens minimized |

Runs without a window write what they did to `%APPDATA%\Sideline\activity.log`.

For example, a shortcut that clears the decks before starting a local model:

```bat
"%LOCALAPPDATA%\Programs\Sideline\Sideline.exe" -Sideline -Profile AI
```

## Settings

Everything is stored in `%APPDATA%\Sideline`:

| File | What it is |
| --- | --- |
| `settings.json` | Which apps are in each profile's sidelining list, plus your protection lists |
| `snapshot.json` | The apps waiting to be restored (only while Sideline is on) |
| `activity.log` | What command-line runs did |
| `error.log` | Errors, if any |

`settings.json` looks like this:

```json
{
  "Version": 2,
  "ActiveProfile": "AI",
  "Profiles": {
    "AI":     { "CloseList": ["Discord", "Steam", "Spotify"], "NoRestore": ["EpicGamesLauncher"] },
    "Gaming": { "CloseList": ["Spotify", "OneDrive"],          "NoRestore": [] }
  },
  "NeverClose": ["MyImportantTool"],
  "AllowClose": ["python"],
  "RestoreMinimized": true,
  "Theme": "Midnight"
}
```

- **NeverClose:** extra apps to hide and never close. Use the exe name without `.exe`.
- **NoRestore:** apps that are closed but not brought back. The **Stays closed** chip in the app sets this.
- **RestoreMinimized:** **Restore apps minimized** in the settings menu.
- **Theme:** the color theme from the palette button: `Midnight`, `Graphite`, `Ember`, `Forest`, `Daylight`, `Sand`,
  or `Auto` to match Windows.
- **AllowClose:** built-in protected apps you *do* want to be able to close. Windows processes
  can't be allowed.

Restart Sideline after editing the file.

## Uninstall

Installed: uninstall from **Settings → Apps**. It asks whether to delete your settings too.

Portable: delete the folder you extracted, the desktop shortcut if you made one, and `%APPDATA%\Sideline`.

## Good to know

- Closing an app is like quitting it from its tray icon. Unsaved work in an app that closes
  without asking can be lost, so save first.
- Restore starts apps the way they were running, minus one-time arguments like links that
  were being opened.
- The memory figure is an estimate based on each app's working set. Shared memory means the
  real amount freed can be a little lower.

## Development

```powershell
Install-Module Pester -MinimumVersion 5.5 -Scope CurrentUser
Install-Module PSScriptAnalyzer -Scope CurrentUser

Invoke-Pester ./tests
Invoke-ScriptAnalyzer -Path . -Recurse -Settings ./PSScriptAnalyzerSettings.psd1
```

To build `Sideline.exe`, the installer and the portable zip into `dist\` (needs [Inno Setup 6](https://jrsoftware.org/isdl.php)):

```powershell
./tools/build.ps1 -Version 0.2.0
```

Pushing a tag like `v0.2.0` builds the same files on GitHub and publishes them as a release.

Setting `SIDELINE_TEST=1` lets the tests load the script's functions without opening the window.

To see the window in every theme without touching your apps or settings, render it to PNG files in `dist\screenshots`.
The list is filled with made-up apps. GitHub runs this on every pull request and keeps the images as the
`sideline-screenshots` artifact.

The images in `docs/screenshots` come from the same script. To refresh them, run the **Screenshots** workflow from the
Actions tab, or add the `screenshots` label to a pull request, and GitHub commits the new images to that branch.

```powershell
powershell -STA -File tools\screenshot.ps1
```

Themes live in the `$script:Themes` table near the top of `Sideline.ps1`. Add an entry with the same color names
and it appears in the picker. The tests check that every theme has every color and that its text is readable.

## License

[MIT](LICENSE)
