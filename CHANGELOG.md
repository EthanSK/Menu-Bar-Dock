# Changelog

All notable changes to Menu Bar Dock are documented here.

The format is loosely based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).
Sparkle-driven auto-update kicks in from v4.7.0 onward; older versions need
to be manually re-downloaded.

## [Unreleased]

## [4.8.19] — 2026-12-29

- Fix icons appearing in the wrong order at startup when macOS restores their positions. You no longer need to switch apps to put them back in order.

## [4.8.18] — 2026-12-28

- Reduce CPU use when switching apps by reusing unchanged pinned icons and keeping custom icons in memory.

## [4.8.17] — 2026-12-28

- Reduce CPU work when switching or quitting apps by rebuilding the running apps list once and skipping debug messages when logging is off.

## [4.8.16] — 2026-12-27

- Use ⌘+, ⌘− or the buttons in Settings to zoom. ⌘0 restores actual size. Menu bar icons keep their own size.

## [4.8.15] — 2026-12-27

- If macOS can’t open an app or switch to it, Menu Bar Dock briefly explains what to try. Successful launches and cancellations stay quiet.

## [4.8.14] — 2026-12-17

### Fixed

- Removed the floating app names that could get stuck by the pointer. You can still find each app’s name in its icon menu or hear it with VoiceOver.

## [4.8.13] — 2026-12-07

### Changed

- Verbose file logging is off until explicitly enabled for debugging.

## [4.8.12] — 2026-12-02

### Changed

- Click the Menu Bar Dock version at the top of an icon’s menu to open Preferences.

## [4.8.11] — 2026-12-02

### Added

- Show the running Menu Bar Dock version at the top of each menu-bar icon’s menu.

## [4.8.10] — 2026-11-17

### Fixed

- Keep menu commands attached to the app that was clicked, even if the icon
  changes while its menu is open.
- Keep a pinned app on the selected running instance across preference changes
  and background launches.
- Keep the initial recent-app order on the left and include background apps
  in the fixed sort order before applying the app limit.
- Accept pinned-app row moves only within their own list and handle keyboard
  and accessibility actions on the preference sliders.

## [4.8.8] — 2026-11-17

### Fixed

- Keep app icons in the correct order from the first display and when new icons
  are added, without waiting for another app switch.

## [4.8.7] — 2026-11-17

### Fixed

- Show the previously active app again when a menu-bar-only app takes focus,
  while keeping those menu-bar-only apps out of the running-app list.
- Ignore double-clicks outside an app row in Preferences instead of crashing.

## [4.8.6] — 2026-11-17

### Fixed

- Keep an app's last-used position when another process of the same app closes,
  including temporary VS Code processes.

## [4.8.5] — 2026-11-15

### Fixed

- Remove per-app icon fitting so every app uses the shared App Icon Size setting.

## [4.8.4] — 2026-11-15

### Added

- Optional per-app icon fitting, preserving the global icon zoom for other apps.
  Fitted icons use the app's current artwork and stay inside the menu-bar slot.

## [4.8.3] — 2026-11-07

### Changed

- Round icon-size and menu-bar-width settings to the whole numbers shown in
  Preferences, and align artwork and badges to whole points on 1× and 2× screens.
  This removes fractional geometry seen before repeated display-layout crashes;
  preventing every recurrence has not yet been established.

## [4.8.2] — 2026-11-04

### Fixed

- Clear instance-number badges when only one app process remains, including
  after short-lived VS Code processes exit. Exited processes no longer keep
  running-app icons or get rebound to pinned entries.

### Added

- Bounded diagnostics for menu-bar updates, clicks, menus and display/backing-scale
  changes. Preserve the last unfinished session across relaunches so intermittent
  layout crashes can be investigated alongside macOS's crash report.

## [4.8.1] — 2026-10-17

### Fixed

- Clicking a numbered app icon activates that exact running instance, including
  when the app opening method is set to Launch.

## [4.8.0] — 2026-09-30

### Added

- Per-app icon overrides in Preferences. Use an app's three-dot menu to
  configure an image or another app's icon, preview it, save it, or reset it.
  Saved images remain available after the original file is moved or deleted.
- Red numbered badges distinguish separate running instances of the same app.
  Badges appear only while more than one instance is running and follow
  launch order. Multiple windows within one process share the same icon.
- Reopening Menu Bar Dock opens Preferences.

### Fixed

- Keep separate app instances visible when regular apps have duplicate priority,
  and keep pinned apps connected to a remaining instance when one exits.
- Keep the per-app icon menu visible when Preferences first opens.

## [4.7.9] — 2026-07-29

### Changed

- Restored `Quit <app>` as the first action in each running app's menu. The
  less frequently used Hide/Unhide and Activate actions now follow it. This
  reverses the menu reordering associated with issue #15 and restores the
  app's original quit-first workflow.

## [4.7.8] — 2026-06-24

### Fixed

- Fixed the About window version label so three-part semver versions such as
  `4.7.8` display fully instead of clipping down to `4.7`.

## [4.7.7] — 2026-05-31

### Fixed

- "Check for Updates…" now brings the app to the foreground on the FIRST
  click. Because Menu Bar Dock is a menu-bar accessory (LSUIElement) app it is
  never auto-activated by macOS, so Sparkle's update window used to open behind
  the frontmost app — the first click appeared to do nothing and a second click
  was needed to surface it. We now explicitly activate the app right before
  invoking Sparkle's update check (`NSApp.activate()` on macOS 14+, the legacy
  `activate(ignoringOtherApps:)` on older systems). Fixes the two-click bug
  from both the menu-bar dropdown and the Preferences button.

## [4.7.6] — 2026-05-31

### Added

- Lightweight on-device debug logging to diagnose hard-to-reproduce
  activation / recency-ordering issues. Writes a timestamped trace to
  `~/Library/Logs/Menu Bar Dock/debug.log` capturing every app activation
  (including accessory / LSUIElement apps that are intentionally skipped), the
  `ordering` array before/after each change, the final shown apps with the
  limit + sorting method, and the reason any app is excluded (not-regular /
  hide-finder / hide-active-app). Retention is ~24h with a 4 MB size cap
  (oldest lines trimmed first); all IO is off the main thread and crash-safe.
  On by default; disable with
  `defaults write com.ethansk.MenuBarDock MenuBarDockDebugLogging -bool NO`.

### Notes

- Re-verified the v4.7.5 activation/ordering fix: it is correct for the main
  recency-sort case and the un-ordered-app placement. One residual edge
  remains (accessory / LSUIElement app activations don't update the
  "last active app", so the hide-active-app filter can transiently hide the
  wrong app). The logging above is intentionally shipped first to capture a
  real reproduction before any change to core activation-ingestion logic.

## [4.7.5] — 2026-05-31

### Fixed

- Recency ordering ("most recent" app sort) no longer freezes on macOS 14+
  (Sonoma / Sequoia). The app-activation gate was reading
  `NSWorkspace.shared.frontmostApplication`, which under macOS 14's cooperative
  activation isn't updated synchronously with the activation notification — so
  legitimate foreground activations were silently dropped. We now trust the
  activation notification's payload directly (it's authoritative, no race), and
  use `activationPolicy == .regular` only as a cheap skip rather than as a
  (incorrect) foreground test.
- "Hide active app from running apps" (the default) now compares against the
  last-activated app tracked from the activation notification instead of a live
  `frontmostApplication` read, fixing the same staleness so the correct app is
  hidden on macOS 14+.

## [4.7.4] — 2026-05-31

### Fixed

- Apps with no known ordering info are now placed on the least-recent ("end of
  the dock") side instead of stealing the newest-app slot. Previously an
  un-ordered app could land in the spot reserved for the app you just launched,
  and could even evict a genuinely-ordered app when the running-apps limit
  kicked in. (voice 4442)

## [4.7.3] — 2026-05-28

### Changed

- No-op release to verify the Sparkle auto-update flow from v4.7.2.

## [4.7.0] — 2026-05-28

### Added

- Sparkle 2.x auto-update: Menu Bar Dock now checks daily for updates from
  `https://www.menubardock.com/appcast.xml` and offers them in-app. Existing
  installs from pre-4.7 still require a manual re-download to opt in.
- GitHub Actions release pipeline: pushing a `v*` tag (or any commit to
  `master`) triggers a notarized + Sparkle-signed build, a GitHub Release,
  and an appcast update.
- Landing-page download button now reads from the GitHub Releases API so it
  always points at the latest release without manual updates.

### Changed

- Marketing version bumped from `4.6` (2-part) to `4.7.0` (3-part semver) so
  Sparkle's appcast validator accepts it. CFBundleVersion bumped to `27`.

## Previous releases

Tags `4.6` and earlier (`4.5`, `4.4`, `4.3`, `4.2`, `4.1`, `4.0`, `3.3`,
`3.1`, `3.0`) were published manually before the Sparkle pipeline existed.
See [GitHub Releases](https://github.com/EthanSK/Menu-Bar-Dock/releases) for
their notes.
