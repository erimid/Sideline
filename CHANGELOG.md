# Changelog

## Unreleased

### New look
- **Two lists:** apps that keep running on the left, apps to sideline on the right. Click an app to move it to the other side. **Sideline all** and **Keep all running** move everything at once.
- **Compact rows with columns:** each list has labeled APP, RAM and VRAM columns, and rows are about a third shorter, so many more apps fit without scrolling.
- **Memory bars:** RAM and VRAM each show what stays in use, what sidelining will free, and what's free already. The headline says how much RAM and VRAM you get back.
- **Color themes:** Midnight (dark, the default), Graphite, Ember and Forest (dark), Daylight and Sand (light), and **Match Windows**. Pick one from the palette button in the title bar. It's saved as `Theme` in settings.json.
- **Dark themes stay dark:** the sidelining list is a dark panel tinted with the theme color and the main button uses the theme color, so nothing glares.
- **The highlighted button is the next step:** **Sideline apps** normally, **Restore** while apps are sidelined.
- **Profile button:** profiles moved from a row of pills to one button in the title bar, with new, rename and delete in its menu.
- **Settings menu (the gear):** Restore apps minimized, Add desktop shortcut, Open settings folder and Restart as administrator moved here.
- The **Close only** chip is now **Comes back** / **Stays closed**, in an "On restore" column.
- New profile, rename and delete ask inside the window, in the current theme, instead of in separate Windows boxes. Enter accepts and Esc cancels.
- `tools/screenshot.ps1` renders the window in every theme with made-up apps. CI runs it and uploads the images.

### VRAM
- Per-app dedicated VRAM, from Windows' GPU Process Memory counters (the ones Task Manager uses), so it works on NVIDIA, AMD and Intel. It's shown under each app's RAM, included in the "will free" total and in the result message, and used to sort the list.
- The VRAM card now works without NVIDIA too. The total comes from the display driver's registry entry, and nvidia-smi is still used when it's present.

### Profiles and command line
- **Profiles:** AI and Gaming to start with, each with its own close list and Close only choices. Click **+ New** to copy the current switches into a new profile, and right-click to rename or delete one. The last used profile is remembered.
- Settings move to version 2. An existing single list becomes the AI profile.
- **Command line:** `-Profile <name>`, `-Sideline` and `-Restore`. The last two run without a window and log to `activity.log`.

### Restore options
- **Close only:** a per-app chip that closes the app without adding it to the snapshot, so Restore leaves it closed. It's saved as `NoRestore` in settings.json.
- **Restore minimized:** a checkbox next to Restore. Apps are started with a minimized hint, then new windows from restored apps' folders are minimized once each for 20 seconds. It's saved as `RestoreMinimized`.

### Windows app
- `Sideline.exe` launcher with its own icon. It starts the script with no console window and passes arguments through.
- Installer (Inno Setup): per-user install with no admin prompt, a Start menu entry, an optional desktop shortcut, optional start minimized at sign-in, and an uninstaller that asks before deleting settings.
- New `-Minimized` switch.
- Desktop shortcuts and **Run as admin** go through `Sideline.exe` when it is installed.
- GitHub Actions builds the installer and portable zip on every PR, and publishes a release for every `v*` tag.

### Renamed
- AI Mode is now Sideline. The main button is **Sideline apps**. Settings and any pending snapshot are copied over from `%APPDATA%\AIMode` on first launch.

### Safety
- Added a built-in protected list that is never shown or closed: local AI runtimes (Ollama, LM Studio, llama.cpp server, KoboldCpp, Python, Jan, GPT4All, AnythingLLM, Msty), anti-cheat, antivirus tray apps, VPN clients, password managers, audio mixers and drivers, screen readers and AutoHotkey.
- New `NeverClose` and `AllowClose` lists in `settings.json` to add to or take things off the protected list.
- Tray apps are now asked to quit (`WM_CLOSE` to their hidden windows, like `taskkill` without `/f`) and only force-ended if they are still running after 6 seconds. Helper processes with no windows get 1.5 seconds.
- Only processes outside the Windows folder are ever ended, even if they share a name with a listed app.

### Restore
- Apps that fail to start stay in the snapshot, so Restore can be retried instead of forgetting them.
- Apps installed in versioned folders (Discord and other Squirrel apps) are restored through their stable `Update.exe` launcher after an update.
- If an app's exe has moved, Restore falls back to a Start menu shortcut for it.
- One-time launch arguments (links such as `discord://`, URLs, updater and Electron child-process flags) are no longer replayed.
- When running as admin, apps that need arguments are now also restored as a normal user, through a temporary shortcut opened by Explorer.

### Project
- MIT license, README, Pester tests, PSScriptAnalyzer settings and a GitHub Actions workflow.
- `settings.json` now carries a `Version` field.
