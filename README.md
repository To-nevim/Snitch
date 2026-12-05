# Snitch

A small macOS menu-bar app for area screenshots: press a shortcut, drag out an
area, and the capture opens in an editor where you can mark it up, rename it,
pick a format and drag it straight into another app.

## Requirements

- macOS 26 or newer on an Apple silicon or Intel Mac.
- Screen & System Audio Recording permission to capture the screen.
- Xcode 26 or its command-line tools only if building from source.

## Download and install

1. Download **Snitch.zip** from the [latest release](https://github.com/To-nevim/Snitch/releases/latest).
2. Open the ZIP file and drag **Snitch.app** into your Applications folder.
3. Open Snitch from Applications. Look for its icon in the menu bar.
4. If macOS blocks the app, open **System Settings → Privacy & Security** and choose **Open Anyway**, then confirm. This build is self-signed and is not notarized by Apple.
5. Press `⇧⌘5` or choose a capture from the menu bar. When prompted, allow Snitch under **System Settings → Privacy & Security → Screen & System Audio Recording**. Quit and reopen Snitch if macOS asks you to.

## Take a screenshot

Press `⇧⌘5`, drag across the area you want, and release. The screenshot opens in the editor, where you can annotate it, copy it, save it, or drag it into another app. Press Escape to cancel selection.

To capture quietly in the background, turn off **Open editor after capture** under **Settings… → After a capture**. Captures are kept in recent captures and copied to the clipboard when that option is enabled. Choose **Open Snitch** from the menu-bar icon to open the newest screenshot.

To silence the shutter sound, turn on **Mute screenshot sound** under **Settings… → After a capture**. This choice is remembered when Snitch restarts.

Press `⇧⌘6` for a timed capture, or press **T** while selecting to cycle through the available delays. Open **Settings…** from the menu-bar icon to change shortcuts, colours, and other preferences. If a shortcut is already used by another app, choose a different shortcut in Settings.

While dragging out an area, middle-click to start a timed capture. Snitch uses the delay set in Settings, or the one already chosen for a timed capture. Hold the area still for three seconds during a regular capture to see the shortcut next to your selection. Drag a corner handle during the countdown to adjust the capture area. The timer pauses until you release the handle.

To crop a screenshot in the editor, press **C**, drag an edge or corner inwards, then press **Return** or click **Apply**.

Scroll forward over the screenshot to zoom in, or back toward you to zoom out, using your mouse wheel or two fingers on the trackpad. Trackpad pinch gestures also zoom. Zoom follows the pointer. To move around a magnified screenshot, hold **Option** while scrolling or drag with the middle mouse button. Press **⌘0** to fit the image back into the editor.

## What it does

- **Area capture** (default `⇧⌘5`): full-screen guides, a thin selection frame
  and a translucent wash that follows the drag and fades when you pause.
  Button, selection and timed selection colours can be changed in Settings.
- **Timed capture** of the selected area (default `⇧⌘6`, or press `T` while
  selecting to cycle off / 3 / 5 / 10 seconds). The area stays outlined during
  the countdown and you can keep using the screen underneath.
- **Editor** that can open automatically after each capture:
  arrow, freehand, rectangle, circle, text, pixelate and crop; eight colours
  and three stroke sizes; select, move, restyle and delete; undo and redo.
- **Rename** the capture and choose **PNG, JPG, HEIC or TIFF** in the bottom bar.
- **Drag me** handle: drag the finished picture into any app or folder.
- **Copy** (`⌘C`) and **Save as** (`⌘S`); new captures are also copied to the
  clipboard automatically (can be turned off).
- **Recent captures** strip, shown with the stack button in the top bar. Captures are temporary: they live in
  `~/Library/Caches/com.tonevim.Snitch` and are pruned automatically.

Snitch lives in the menu bar and stays out of the Dock, including while its
editor or Settings window is open.

### Editor keys

| Key | Tool | Key | Action |
| --- | --- | --- | --- |
| `V` | Select & move | `⌫` | Delete selected |
| `A` | Arrow | `⌘Z` / `⇧⌘Z` | Undo / redo |
| `P` | Freehand | `↩` | Apply crop |
| `R` | Rectangle | `esc` | Cancel crop / deselect |
| `O` | Circle | `⇧` while drawing | Square, circle, 45° arrows |
| `T` | Text | double-click text | Edit it |
| `B` | Pixelate | `⌘N` | New capture |
| `C` | Crop | | |

## Install from source

You need Xcode 26 or its command-line tools.

```bash
git clone https://github.com/To-nevim/Snitch.git
cd Snitch
./scripts/build.sh --install
```

This builds `Snitch.app`, signs it, copies it to `/Applications` and starts it.
The first capture asks for **Screen Recording** permission (System Settings →
Privacy & Security → Screen & System Audio Recording), which macOS requires of
every screenshot app. macOS may ask you to confirm it again from time to time.

### Using a mouse button

Point the button at Snitch's capture shortcut in your mouse tool (for example
Mac Mouse Fix → Buttons → *Keyboard Shortcut* → `⇧⌘5`). Change the shortcut
under **Settings…** in the menu-bar menu. If another app such as Skitch or the
macOS screenshot toolbar already uses the same shortcut, quit it or pick a
different one.

### Scripting

Snitch answers `snitch://` links, so anything that can open a URL can drive it:

```bash
open "snitch://capture"                       # start an area selection
open "snitch://timed?seconds=5"               # timed selection
open "snitch://capture?rect=100,100,800,600"  # capture a fixed rectangle
open "snitch://last"                          # reopen the last capture
```

## Signing and sharing

macOS ties the Screen Recording permission to the app's code signature, so
`build.sh` signs every build with the same free, self-signed identity
(`Snitch Dev`). `scripts/make-cert.sh` creates it on first run in its own
keychain file, `~/Library/Keychains/snitch-signing.keychain-db`; your login
keychain is not touched. Keep that file if you hand out builds: an app signed
with a new identity has to be granted permission again.

Ways to share Snitch:

1. **Build from source** using the instructions above.
2. **Zip without a paid account.** `./scripts/build.sh --universal --zip` makes
   `build/Snitch.zip`. A copy downloaded with a browser is quarantined, and
   because it is not notarized macOS may block its first launch. Allow it
   under System Settings → Privacy & Security.
3. **Notarized build** (needs the paid Apple Developer Program). Sign with
   your Developer ID and notarize; then it opens with a double-click anywhere:

   ```bash
   SNITCH_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./scripts/build.sh --universal --zip
   xcrun notarytool submit build/Snitch.zip --keychain-profile "<profile>" --wait
   xcrun stapler staple build/Snitch.app
   ```

## Development

```bash
swift build                                   # compile
./scripts/build.sh --install                  # build, sign, install, relaunch
.build/release/Snitch --render-test /tmp/t.png   # draw every annotation type and check exports
.build/release/Snitch --ui-snapshot /tmp/ui.png  # picture of the editor on sample data
swift scripts/make-icon.swift                 # regenerate the app icon
```

| File | What it holds |
| --- | --- |
| `AppDelegate.swift` | Menu-bar item, shortcuts, capture flow, windows |
| `SelectionOverlay.swift` | Area selection overlay and timed-capture countdown |
| `ScreenCapture.swift` | Permission check and the ScreenCaptureKit call |
| `CanvasView.swift` | Drawing and mouse handling in the editor |
| `Renderer.swift` | Annotation drawing, hit-testing, export encoding |
| `EditorModel.swift` | Open capture, undo, crop, export, clipboard |
| `EditorView.swift` | SwiftUI chrome: tools, name/format bar, drag handle |
| `Chrome.swift` | Shared look: colours, button styles, press and glide animations |
| `CaptureStore.swift` | Recent captures on disk |
| `HotKey.swift`, `Prefs.swift`, `SettingsView.swift` | Shortcuts and settings |

## Uninstall

```bash
rm -rf /Applications/Snitch.app ~/Library/Caches/com.tonevim.Snitch
defaults delete com.tonevim.Snitch
rm ~/Library/Keychains/snitch-signing.keychain-db   # the signing identity
```
