<p align="center">
  <img src="Resources/LassoText.png" width="128" alt="LassoText icon: a mint lasso ribbon around three ivory lines of text on a petrol-teal tile">
</p>

<h1 align="center">LassoText</h1>

<p align="center">
  <strong>Select a rectangle. Copy its text. Get on with it.</strong><br>
  Offline screen-to-text for macOS · <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>2</kbd>
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/github/license/oana-ffg/lassotext?color=036169" alt="MIT license"></a>
  <img src="https://img.shields.io/badge/macOS-15%2B-036169" alt="macOS 15 or later">
</p>

A small, native macOS menu bar app inspired by the screen-to-text workflow of
TextSniper. Press **Command + Shift + 2** (the same default as TextSniper), drag around text on any display, and
paste it wherever you need it. Escape or right-click cancels.

Built with Swift, AppKit, ScreenCaptureKit, and Apple Vision. MIT licensed.
Recognition works offline. LassoText uses the network to check for updates, which
you can turn off, and when you choose to send an issue report. It requires no accounts, saves no captures, and collects no analytics.
This is an independent project, unaffiliated with TextSniper.

## Install

Download the ZIP from the [latest release](https://github.com/oana-ffg/lassotext/releases/latest),
extract **LassoText.app**, and move it to `/Applications`. Releases are signed with
a Developer ID, notarized by Apple, and run on Apple silicon and Intel Macs.

LassoText checks GitHub for signed updates once a day, installs them in the
background, and relaunches when you are not capturing and none of its windows are
open. Turn off **Update automatically** in Settings to stop this, or choose
**Check for Updates…** there at any time.

Version 0.1.0 cannot update itself. Replace it with the latest release once, then
allow Screen Recording and set your preferences again, because the app's
identifier changed in 0.2.0.

## Build and run

Requires macOS 15 or later and Xcode 16 or later (or its command line tools).

```sh
./scripts/build.sh
open dist/LassoText.app
```

Move the app to `/Applications` before granting permission if you intend to keep
it installed there. On first capture, allow **LassoText** in System Settings →
Privacy & Security → Screen & System Audio Recording. Reopen the app if macOS
requests it. Accessibility and Input Monitoring permissions are not required.

The menu bar uses a monochrome lasso mark that follows the system appearance.
Click it to toggle a nonmodal panel with **Capture Text**, **Settings**, **Report Issue…**, and
**Quit**. Click again, click outside, or press Escape to dismiss it. Opening the
panel does not capture or freeze your screen. Settings
include recognition language, line breaks, copy sound, opt-in start at login, and
updates.
If another app owns Command + Shift + 2, LassoText shows the registration error;
capture remains available from its menu.

## Languages

Automatic mode enables every recognition language reported by Apple Vision on
the current Mac, prioritizing English, Romanian, and Danish. The language picker
lists the actual supported languages, rather than advertising a fixed list that
might not exist on an older system. Choose a specific language when automatic
recognition confuses similar words.

On the development Mac (macOS 27.0.1), Vision reports 33 language identifiers,
including English, Romanian, Danish, Arabic, Chinese, Czech, Dutch, Finnish,
French, German, Hindi, Indonesian, Italian, Japanese, Korean, Malay, Marathi,
Norwegian, Polish, Portuguese, Russian, Spanish, Swedish, Thai, Turkish,
Ukrainian, and Vietnamese, including regional/script variants.

Language coverage depends on macOS. **English, Romanian, and Danish are tested
with their diacritics in both explicit and automatic mode.** Recognition is not
perfect; small text, unusual fonts, complex columns, or low contrast can reduce
accuracy. Vision's reading order is preserved. Line breaks can be flattened.

## Capture behavior and privacy

- All connected displays are frozen before selection. Drag on one display at a
  time; a selection is constrained to the display where the drag starts.
- Full-screen apps and Retina displays are supported by the overlay and pixel
  conversion. Disconnecting a display cancels an active selection.
- Screen images exist only in memory for capture and recognition. Nothing is
  written to disk or sent over the network. The recognized text goes to the
  system clipboard, which other apps and clipboard managers may read.
- Cancelling, empty selections, and failed recognition leave the clipboard alone.
  Errors appear visibly. The menu bar icon becomes an hourglass while LassoText
  reads your selection. A successful copy optionally plays a sound.
- After a macOS update, macOS prepares its text recognition again, which can take
  most of a minute. LassoText does this in the background when it starts. A capture
  made before it finishes waits for it.
- Protected video or other content macOS refuses to capture cannot be recognized.

## Report an issue

Choose **Report Issue…** from the menu bar panel or Settings. Enter a description
and optionally add a summary or reply email. Every in-app report goes to FireFun
Games and includes your LassoText and macOS versions. **Include diagnostic logs**
starts off. Turn it on to preview the exact app and macOS versions, architecture,
Screen Recording permission, shortcut status, and recent LassoText event
categories that would be sent. Screen captures, clipboard contents, and OCR
results stay on your Mac.

If sending fails, **Copy Report** copies your summary, description, and report
metadata. You can copy reviewed diagnostics separately and use **Open Public
GitHub Issues** to post manually. Review the copied text for private information
before posting it in [GitHub Issues](https://github.com/oana-ffg/lassotext/issues).

## Development

```sh
swift build -Xswiftc -warnings-as-errors
swift test
./scripts/build.sh release
```

`LassoCore` owns OCR and point-to-pixel geometry. `LassoCapture` owns per-display
capture and selection windows. The app target owns the global hotkey,
preferences, and clipboard.
`LassoMenuBar` owns the nonmodal status panel and native template icon.
`LassoUpdates` owns Sparkle updates and when they may install.
`LassoIssueReporting` owns report validation, diagnostics, and the intake protocol.
Tests exercise real Vision recognition of rendered English, Romanian, and Danish
text on light and dark backgrounds, line breaks, blank input, unsupported
languages, Retina scaling, clipping, and reverse drags. Selection tests also
bound the area invalidated during a synthetic 4K drag and compare partial
repaints with full in-memory renders at 1× and 2× scale. The primary-language test
requires an OS whose Vision engine supports those languages. CI compiles all
tests and runs the deterministic geometry, selection, issue reporting, and update suites. Run the complete
`swift test` suite locally to verify OCR accuracy: the initial hosted macOS runner exceeded
its 15-minute timeout running Vision recognition. The local AppKit panel tests
exercise a real popover in a window host, including repeat clicks, outside event
delivery, and Escape; they require a graphical macOS session.

The packaging script creates a complete `.app`, generates its vector-derived
icon, and signs it locally. Set `CODE_SIGN_IDENTITY` to sign with your own
identity. Local builds are **not notarized**; see [docs/releases.md](docs/releases.md)
for public releases. Rebuilding an ad-hoc signed app can
require granting Screen Recording permission again. If the switch is already on
but capture still reports access denied, remove only LassoText from that privacy
list, add the current `/Applications/LassoText.app` again, and choose **Quit &
Reopen**. Replacing the stale entry resolved this on the development Mac; simply
toggling it did not.

See [CONTRIBUTING.md](CONTRIBUTING.md) for contribution checks. The social
preview and its source live in [docs/branding](docs/branding/README.md).
