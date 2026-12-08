# Sideline

Close background apps before running local AI or a game, then put them all back with one click.

> **Early release:** this version has not been tested on Windows yet. Try it on a PC where losing
> unsaved work in a background app wouldn't hurt, and please open an issue if anything misbehaves.

<!-- TODO: screenshot of the main window -->

Sideline is a single PowerShell script with a small window. You switch on the apps you want gone,
hit **Sideline apps**, and it closes them and shows how much memory you got back. When you're done,
**Restore** starts them again, even after a reboot.

## What it does

- Lists the apps running in your Windows session, biggest memory users first, with live RAM and VRAM use.
- Remembers which apps you switched on.
- Before closing anything, saves a snapshot of how to start each app again.
- Closes apps politely first. Windowed apps get their window closed, and tray apps are asked to quit.
  Only apps that are still running after a few seconds are ended. Apps showing a window (for example
  a "save changes?" prompt) are left alone, and the status line tells you.
- Restores everything from the snapshot. Apps that can't be started stay in the snapshot so you can try again.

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
- VRAM readout: an NVIDIA GPU with `nvidia-smi` (other GPUs show "n/a" for now)

## Install

1. Download the latest release zip from the **Releases** page and extract it anywhere.
2. Right-click the zip **before extracting** → **Properties** → tick **Unblock** → **OK**.
   Windows marks downloaded scripts as untrusted, and this stops the security warning.
3. Double-click **Start Sideline.bat**.
4. Optional: click **Add desktop shortcut** in the app.

Some RGB and peripheral software runs as admin. To close those, click **Run as admin** in the
title bar. Apps you restore will still start as a normal user.

## Settings

Everything is stored in `%APPDATA%\Sideline`:

| File | What it is |
| --- | --- |
| `settings.json` | Which apps are switched on, plus your protection lists |
| `snapshot.json` | The apps waiting to be restored (only while Sideline is on) |
| `error.log` | Errors, if any |

`settings.json` looks like this:

```json
{
  "Version": 1,
  "CloseList": ["Discord", "Steam", "Spotify"],
  "NeverClose": ["MyImportantTool"],
  "AllowClose": ["python"]
}
```

- **NeverClose:** extra apps to hide and never close. Use the exe name without `.exe`.
- **AllowClose:** built-in protected apps you *do* want to be able to close. Windows processes
  can't be allowed.

Restart Sideline after editing the file.

## Uninstall

Delete the folder you extracted, the desktop shortcut if you made one, and `%APPDATA%\Sideline`.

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

Setting `SIDELINE_TEST=1` lets the tests load the script's functions without opening the window.

## License

[MIT](LICENSE)
