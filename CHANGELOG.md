# Changelog

All notable changes to Split. Versions follow [Semantic Versioning](https://semver.org/) and are shared by
the Windows and macOS apps. CI publishes a GitHub release for each version listed here when `VERSION` is
bumped on `main`.

## [4.3.1] - 2027-01-02

### Fixed
- macOS: an update offered in the first minutes after a release could install the previous version and report a failure.
  A release is now offered to Macs only once its Mac app is attached, and the install script takes the newest release that has it.

## [4.3.0] - 2026-12-27

### Changed
- Updates work the same way as in the other BinaryRulez apps. When one is found, click the notification to install it.
- Too late to click? *Install update x.y.z* stays in the right-click menu, next to *Check for updates*.
- If the update has been withdrawn in the meantime, a message says so and the menu entry goes away.
- Windows: fixed the very first right-click after a start, which did not open the menu.
- macOS: after *Later*, *Install update x.y.z* stays in the menu, with the same message if it has been withdrawn.

## [4.2.1] - 2026-12-16

### Fixed
- macOS: after *Check for updates › Install*, nothing seemed to happen. The update now runs in its own
  session, so it cannot be stopped together with Split, and if it has not finished after 2 minutes,
  Split says so and shows its log.
- macOS: the update could reset the Accessibility permission even when the installed version was
  already signed with Split's local certificate, so Split had to be allowed again after updating.
  The check of the previous signature is more robust.

## [4.2.0] - 2026-12-15

### Added
- **Split follows your virtual desktops** (Spaces on the Mac, the desktops of *Task view* on Windows).
  Each desktop has its own split: turning Split on or off only acts on the desktop you are on, takes
  only the windows of that desktop, and the split of the other desktops stays as it is. Come back to a
  desktop and its split is still there: the icon shows its state, the shortcut puts it back as before.
- Each desktop keeps its own layout, window order, proportions and spacing. A desktop you have never
  used with Split starts from a copy of the current layout. Menu › *One layout per desktop* (on by
  default) turns this off to share one layout between all desktops; the split itself stays per desktop.
- The menu shows the desktop number next to *Arrange* when there are several desktops.

### Notes
- macOS has no public way to know the current desktop: Split reads it the way Amethyst or yabai do.
  If a future macOS version removes it, Split simply works as before (one desktop).
- With several screens on the Mac (*Displays have separate Spaces*), the desktop that counts is the
  one of the screen where the split is, or where the pointer is when no split is on.

## [4.1.0] - 2026-12-08

### Changed
- **Turning Split back on brings back your working setup.** The automatic positions take the windows of
  the previous split again, in the same places, even if other windows came in front of them in the
  meantime, instead of the most recent windows. Windows set in *Window order* or in a template are found
  too.
- Those windows come back even if they were minimized (Dock or taskbar), or if their app was hidden on
  the Mac; *Put back as before* minimizes them again.
- On the Mac, every window of the split comes to the front when Split turns on, including the ones of
  other apps: before, only the first app came forward and the others could stay behind.

### Fixed
- macOS: the **OK** button of the *Check for updates* message (and of the other update and uninstall
  messages) did not close it.

## [4.0.0] - 2026-12-06

First release of Split as one project for **Windows and macOS**. It replaces the two single-file installers
(`installer-split-3.3.sh` for the Mac, `installer-split-windows-1.0.ps1` for Windows): the apps are now built
by GitHub Actions and installed with one command, so nothing is compiled on your computer any more. The
version jumps to 4.0.0 to follow the Mac version, the older of the two.

Both apps keep every feature of the versions they replace, and gain:

- **English and French**: follows the system language by default, selectable from the menu (*Language*).
- **Check for updates** from the menu; downloads are verified with SHA-256.
- **Website** and **Uninstall Split…** entries in the menu.

### Windows (was 1.0)
- A single `Split.exe` (.NET Framework 4.8, built into Windows 10 and 11) that installs itself per user on
  double-click, with no admin rights, in the same place as before (`%LOCALAPPDATA%\Programs\Split`).
  Your settings and templates (`%APPDATA%\Split`) are kept.
- Listed in *Settings › Apps › Installed apps*, with a clean uninstaller.
- Install or update with `irm https://raw.githubusercontent.com/BinaryRulez/Split/main/install.ps1 | iex`.

### macOS (was 3.3)
- Universal app (Apple Silicon and Intel), installed in `~/Applications`, with no admin rights.
- Install or update with `curl -fsSL https://raw.githubusercontent.com/BinaryRulez/Split/main/install.sh | bash`.
  As before, the app is signed on your Mac with the local certificate *Split Local Code Signing*, so the
  Accessibility permission is kept from one update to the next.
- New identifier `com.binaryrulez.split`: your settings and templates are copied over at first launch, the
  previous `/Applications/Split.app` is removed, and macOS asks for the Accessibility permission one last time.
- Starts at login by default (can be turned off in the menu).
