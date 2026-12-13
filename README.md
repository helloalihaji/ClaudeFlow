# ClaudeFlow

Wispr Flow–style global voice dictation for macOS, powered by your local Claude Desktop app.

Hold a modifier key in any app, speak, and release. ClaudeFlow triggers Claude Desktop's built-in voice dictation in the background, reads the finished transcript, removes the dictated text from Claude's composer, and pastes it at your cursor.

## Features

- **Hold-to-Talk**: Hold `Right Option (⌥)` in any app to dictate and release to paste, with a 160ms hold guard so normal Option chords continue working uninterrupted.
- **Silent Background & Multi-Space**: Works across macOS Spaces and full-screen apps by caching Claude Desktop's `AXUIElement` window handle.
- **Accurate RTL / LTR & BiDi Text**: Reads Chromium/ProseMirror composers in logical DOM order via `AXStringForRange`, keeping mixed Persian/Arabic, English, and digits in the right sequence.
- **Clipboard & Draft Preservation**: Snapshots all `NSPasteboard` types before pasting and restores your prior clipboard automatically. Existing unsent drafts in Claude Desktop are preserved.
- **Optional Hands-Free Mode**: Enable double-tap recording in the Menu Bar for longer dictation without holding a key.
- **Minimal Floating HUD**: Non-activating status pill (`NSPanel`) visible over full-screen windows without stealing focus.
- **Zero Dependencies**: Pure Swift 6 compiled directly with `swiftc` against native macOS frameworks.

## Requirements

- macOS 14.0 (Sonoma) or later (Apple Silicon or Intel)
- Swift 6 toolchain / Xcode Command Line Tools (`xcode-select --install`)
- [Claude Desktop](https://claude.ai/download) running with voice dictation enabled

## Quick Install

```zsh
git clone https://github.com/helloalihaji/ClaudeFlow.git
cd ClaudeFlow
./install.sh
```

`install.sh` compiles `Sources/*.swift` into `~/Applications/ClaudeFlow.app`, automatically creates or reuses a local `ClaudeFlow Local Dev` code-signing certificate in your Login Keychain so Accessibility permission persists across rebuilds, and installs a `LaunchAgent` (`dev.claudeflow.app`) so ClaudeFlow runs in the Menu Bar on login.

### First-Run Setup

1. Launch completes automatically after `./install.sh` and opens the built-in 3-step **Setup Guide** (reopenable anytime from the Menu Bar).
2. Click **Open Settings** in Step 1 and enable **ClaudeFlow** in **System Settings → Privacy & Security → Accessibility**.
3. Keep a Claude Desktop window open with a chat composer visible (Step 2 shows `Claude ready (mic detected)` automatically).
4. Click the test field in Step 3, hold `Right Option (⌥)`, speak, and release.

## Usage & Shortcuts

| Action | Shortcut | Behavior |
| --- | --- | --- |
| Hold-to-Talk | Hold `Right ⌥` (160ms+) | Starts dictation; release to transcribe and paste into the active app |
| Cancel Dictation | `Esc` while recording or transcribing | Stops dictation and restores Claude's composer without pasting |
| Hands-Free Mode | Double-tap `Right ⌥` | Optional (off by default); tap trigger key again to stop and paste |
| Manual Toggle | Menu Bar → `Advanced` → `Start Dictation Now` | Starts or stops dictation from the Menu Bar |

**Configurable Trigger Keys** (Menu Bar → `Trigger Key`):
- `Right Option (⌥)` (default)
- `Left Option (⌥)`
- `Right Command (⌘)`
- `Right Control (⌃)`
- `Fn / Globe`

The Menu Bar also provides toggles for **Double-Tap for Hands-Free**, **Clear Claude Input After Paste**, **Restore Previous Clipboard**, **Show Floating Indicator**, a **Recent Transcripts** submenu (last 10 items, click to copy), **Setup Guide…**, and an **Advanced** submenu (`Auto-Focus Fallback`, `Inspect Claude UI…`, `Open Debug Log`).

## How It Works

1. **Global Hotkey (`NSEvent` `flagsChanged`)**: `HotkeyMonitor` listens for single-side modifier presses using device-specific IOKit masks (`NX_DEVICERALTKEYMASK`, etc.) and aborts cleanly if another key or mouse button is pressed during the hold window.
2. **Cross-Space `AXUIElement` Bridge**: `ClaudeBridge` enables Electron accessibility (`AXManualAccessibility`, `AXEnhancedUserInterface`), caches Claude Desktop's window reference across Space and app switches, and invokes the microphone button silently via `AXPress` (with an optional brief focus fallback).
3. **Logical DOM Read (`AXStringForRange`)**: Once dictation finishes and settles, `AXHelpers` reads the composer via `kAXStringForRangeParameterizedAttribute` (avoiding visually reordered BiDi runs from `AXValue` / `AXTextMarkerRange`) and diffs against the pre-dictation baseline to isolate only newly spoken text.
4. **Clipboard-Preserving Paste (`⌘V`)**: `PasteEngine` snapshots non-concealed `NSPasteboard` items, clears the newly dictated text from Claude's composer, writes a transient pasteboard item (avoiding clipboard-manager history clutter), posts synthetic `CGEvent` `⌘V`, and restores your previous clipboard after 480ms.

## Privacy & Security

- **100% Local**: Zero telemetry, zero analytics, zero API keys, and zero network requests from ClaudeFlow.
- **No Audio Capture**: ClaudeFlow never accesses your microphone. Audio recording and speech-to-text happen exclusively inside your own Claude Desktop app.
- **Minimal Retention**: Recent transcripts (up to 10 entries) live only in memory and are cleared when ClaudeFlow quits. The debug log auto-rotates at ~1 MB and records state transitions and character counts rather than spoken text.

## Development & Testing

Run the Swift 6 unit and regression test suite (`Tests/VerifyClaudeFlow.swift`):

```zsh
./test.sh
```

Diagnostics and logs:

- **UI Diagnostics**: Click **Advanced → Inspect Claude UI…** in the Menu Bar, or run from a terminal:
  ```zsh
  ~/Applications/ClaudeFlow.app/Contents/MacOS/ClaudeFlow --inspect
  ```
- **Debug Log**: `~/Library/Logs/ClaudeFlow.log` (also available via Menu Bar → **Advanced → Open Debug Log**).
- **Troubleshooting**: See [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md).

## Uninstall

```zsh
./uninstall.sh
```

This unloads the LaunchAgent, stops ClaudeFlow, removes `~/Library/LaunchAgents/dev.claudeflow.app.plist`, `~/Applications/ClaudeFlow.app`, and `~/Library/Logs/ClaudeFlow.log*`. Pass `--reset-permissions` to also clear the Accessibility entry.

## License

MIT — see [LICENSE](LICENSE).
