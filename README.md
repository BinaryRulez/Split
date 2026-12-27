<p align="center"><img src="docs/icon.png" width="96" alt="Split"></p>

<h1 align="center">Split</h1>

<p align="center">
Arranges your windows side by side in one click or one shortcut, and puts them back <b>exactly</b> as they were the next time.<br>
For <b>Windows</b> and <b>macOS</b>. No admin rights, nothing to configure.
</p>

<p align="center">
<a href="https://github.com/BinaryRulez/Split/actions/workflows/ci.yml"><img src="https://github.com/BinaryRulez/Split/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
<a href="https://github.com/BinaryRulez/Split/releases/latest"><img src="https://img.shields.io/github/v/release/BinaryRulez/Split" alt="Latest release"></a>
<a href="LICENSE"><img src="https://img.shields.io/github/license/BinaryRulez/Split" alt="MIT license"></a>
</p>

---

## Install

### Windows 10 / 11

**PowerShell** (install or update, no admin rights needed):

```powershell
irm https://raw.githubusercontent.com/BinaryRulez/Split/main/install.ps1 | iex
```

**Or** download `Split.exe` from the [latest release](https://github.com/BinaryRulez/Split/releases/latest) and double-click it.

The Split icon appears near the clock. If you don't see it, click the small ^ arrow and drag it next to the clock.

> Windows SmartScreen may warn about an unsigned app on the first run: click *More info* › *Run anyway*.

### macOS 13 Ventura or later

**Terminal** (install or update, no admin rights needed):

```bash
curl -fsSL https://raw.githubusercontent.com/BinaryRulez/Split/main/install.sh | bash
```

The Split icon appears at the top right of the screen. The first time, macOS asks for the **Accessibility** permission (*System Settings › Privacy & Security › Accessibility*): it is what lets Split move and resize windows.

> Use the Terminal command rather than the zip of the release: it signs Split on your Mac with a local certificate (created once in your login keychain, named *Split Local Code Signing*), so macOS keeps the Accessibility permission from one update to the next. If macOS asks to let `codesign` use the keychain, enter your password and click **Always Allow**.

## Usage

| | Windows | macOS |
|---|---|---|
| Split the windows / put them back as before | `Ctrl` + `Alt` + `S`, or click the icon | `⌃` `⌥` `S`, or click the icon |
| Settings | right-click the icon | right-click the icon |
| Quick placement, during a split | hold `Ctrl` + `Alt` (left Alt) | hold `⌃` `⌥` |

The shortcut and the quick placement keys can be changed in the menu.

### What it does

| | |
|---|---|
| **Split, then put back** | The most recent windows are arranged on the screen of the active window, and go back to their exact place and size when you split again. |
| **5 layouts** | 2 side by side, 2 stacked, 1 large + 2, 3 columns, 2 × 2 grid. |
| **Proportions** | Presets (60 / 40, 70 / 30, 50 / 25 / 25…), or resize a window with the mouse: the others follow. A window never goes below 15 % of the screen. |
| **Quick placement** | Hold the keys during a split: a single panel in the middle of the screen shows the layout with the icon of the app in each zone. Drag an icon to another zone to swap, outside the zones to detach it, or drag in any other window, minimized ones included. Change the layout on the fly, and give a window more or less room with − / + (1 % per click, keep pressing for a continuous change). |
| **Detached windows** | Move a window of the split by hand, minimize it or maximize it: it leaves the split, its zone becomes free (orange badge on the icon) and the other windows stay where they are. Fill the zone again from quick placement. |
| **Window order** | Choose which app, or which exact window, goes in each position, or leave it automatic (most recent window). |
| **Virtual desktops** | Each desktop (Spaces on the Mac, *Task view* desktops on Windows) has its own split: turning Split on or off only acts on the desktop you are on, with its own windows. Each desktop also keeps its own layout, window order, proportions and spacing; a new desktop starts from a copy of the current one. Turn off *One layout per desktop* in the menu to share one layout between all desktops. |
| **Templates** | Save the current setup (layout, proportions, spacing and the windows in place) and bring it back in one click. |
| **Spacing** | 0 to 24 px between windows. |
| **English / French** | Follows the system language by default; change it from the menu (*Language*). |
| **Updates** | Menu › *Check for updates*, then click the notification (Windows) or *Install* (macOS). Later: menu › *Install update x.y.z*. Or run the install command again. Downloads are checked against their SHA-256. |

**On the Mac only:** Split keeps the windows above a Dock that is always shown (and uses the whole height when the Dock hides itself), can turn Stage Manager off during the split, and a double-click on a title bar detaches the window and fills the screen, like macOS does; double-click again to put it back in its zone.

## Uninstall

**Windows:** *Settings › Apps › Installed apps › Split › Uninstall*, or the icon menu › *Uninstall Split…*. From a command line: `"%LOCALAPPDATA%\Programs\Split\Split.exe" --uninstall` (add `--quiet` for no dialogs).

**macOS:** the icon menu › *Uninstall Split…*, or in Terminal:

```bash
curl -fsSL https://raw.githubusercontent.com/BinaryRulez/Split/main/install.sh | bash -s -- --uninstall
```

Both remove the app, its start at login, its settings and templates. Your windows stay where they are.

## Where things are

| What | Windows | macOS |
|---|---|---|
| Program | `%LOCALAPPDATA%\Programs\Split\Split.exe` | `~/Applications/Split.app` |
| Start at login | `HKCU\Software\Microsoft\Windows\CurrentVersion\Run` › `Split` | *System Settings › General › Login Items* |
| Settings and templates | `%APPDATA%\Split\reglages.txt` | `defaults read com.binaryrulez.split` |
| Installed apps entry | `HKCU\…\CurrentVersion\Uninstall\Split` | |
| Error log (only if something fails) | `%LOCALAPPDATA%\Programs\Split\Split.log` | `~/Library/Logs/Split-update.log` (updates) |

Coming from the single-file installers (`installer-split-windows-1.0.ps1`, `installer-split-3.3.sh`)? Install Split over them: settings and templates are kept, and on the Mac the old `/Applications/Split.app` is removed.

## Command line (Windows)

| Option | Effect |
|---|---|
| *(none)* | From anywhere but the install folder: install or update, then start. From the install folder: run in the notification area. |
| `--install` | Install or update, then start (`--no-launch` to skip the start, `--quiet` for no dialogs). |
| `--uninstall` | Uninstall (`--quiet` for no dialogs). |
| `--selftest` | Internal checks used by CI; exit code 0 when everything passes. |

## Development

Both apps are built by GitHub Actions on every push; nothing is compiled on the user's machine. They share the version number in `VERSION`.

```
VERSION                      version of both apps
install.ps1                  Windows installer (irm | iex)
install.sh                   macOS installer (curl | bash), signs the app with the stable local certificate
windows/src/Split/           Windows app, C# / WinForms, .NET Framework 4.8
  Program.cs                 entry point, command line, self-test
  Core/                      window management, layouts, settings, keyboard hook, Win32 calls
  UI/                        notification area icon and menu, quick placement, toasts
  Setup/                     per-user install, updates, single instance
windows/tests/smoke.ps1      install / update / uninstall tests run by CI
mac/                         macOS app, Swift package (AppKit)
  Sources/Split/             window management (Accessibility API), menu, quick placement, updates
  scripts/build-app.sh       builds Split.app (universal) and Split.zip
tools/make-icon.py           draws the icons (Windows .ico, macOS AppIcon.png, docs/icon.png)
```

Build locally:

```bash
dotnet build windows/src/Split/Split.csproj -c Release -o out   # Windows exe (any OS with the .NET 8 SDK)
mac/scripts/build-app.sh                                         # mac/dist/Split.app (macOS with Xcode or the Command Line Tools)
```

### Releasing

1. Bump the version in `VERSION`.
2. Add a section for it at the top of `CHANGELOG.md`.
3. Push to `main`.

CI builds and tests both apps, then creates the `vX.Y.Z` release with `Split.exe`, `Split.zip`, `SHA256SUMS.txt`, `install.ps1` and `install.sh`. Installed copies find it through *Check for updates*.

## License

[MIT](LICENSE) © 2026 BinaryRulez
