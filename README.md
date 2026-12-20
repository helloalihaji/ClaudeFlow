# ClaudeFlow

**System-wide voice dictation for macOS that reuses the dictation built into your local Claude Desktop app. Unofficial; not affiliated with Anthropic.**

![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)
![Platform: macOS 14+](https://img.shields.io/badge/platform-macOS%2014%2B-lightgrey.svg)
![Swift 6](https://img.shields.io/badge/Swift-6-orange.svg)

Hold a modifier key in any app, speak, and release. ClaudeFlow presses the microphone button in Claude Desktop's chat composer in the background. When dictation finishes, it reads the transcript from the composer, removes the dictated text from Claude's input, and pastes it at your cursor in the app you were using.

ClaudeFlow never records audio itself and has no speech model. It drives Claude Desktop's own dictation through the macOS Accessibility API.

---

## Table of contents

- [Features](#features)
- [How it works](#how-it-works)
- [Requirements](#requirements)
- [Installation](#installation)
- [Permissions and first-run setup](#permissions-and-first-run-setup)
- [Usage](#usage)
- [Settings](#settings)
- [Project structure](#project-structure)
- [Development and testing](#development-and-testing)
- [Troubleshooting](#troubleshooting)
- [Privacy and security](#privacy-and-security)
- [Uninstall](#uninstall)
- [License](#license)

---

## Features

- **Hold to talk.** Hold `Right Option (⌥)` in any app to dictate, and release to paste. Recording starts only after a 160 ms hold, so ordinary Option shortcuts keep working. Pressing another key or a mouse button during that window cancels the hold.
- **Configurable trigger key.** Choose `Right ⌥` (default), `Left ⌥`, `Right ⌘`, `Right ⌃` or `Fn / Globe`.
- **Optional hands-free mode.** Double-tap the trigger key to keep recording without holding it, and tap again to stop and paste. This mode is off by default; see [Troubleshooting](#troubleshooting).
- **Works across Spaces and full-screen apps.** ClaudeFlow keeps a reference to Claude Desktop's window (`AXUIElement`), so dictation works while Claude is on another Space. You can turn on **Auto-Focus Fallback** to bring Claude forward briefly when the reference isn't available yet.
- **Correct RTL, LTR and mixed-direction text.** The composer is read in logical order with `AXStringForRange`. This keeps mixed Persian/Arabic, English and digits in the right sequence instead of the visually reordered runs that `AXValue` can return.
- **Your clipboard and Claude drafts are preserved.**
  - ClaudeFlow saves your clipboard before pasting and restores it afterwards.
  - Only the newly dictated text is removed from Claude's composer, so an unsent draft stays where it was.
- **Built-in setup guide.** A 3-step onboarding window: grant Accessibility, keep Claude open, and test dictation in a sample text field.
- **Floating status pill.** A non-activating `NSPanel` that appears over full-screen windows without taking focus.
- **Recent transcripts.** The last 10 transcripts are kept in memory and listed in the menu bar. Click one to copy it.
- **Diagnostics.** **Inspect Claude UI…** and the `--inspect` command-line flag print what ClaudeFlow can see in Claude Desktop's accessibility tree.
- **No dependencies.** The app is plain Swift 6, compiled with `swiftc` against Apple system frameworks.

## How it works

```text
 Trigger key hold (Right ⌥, 160 ms)
        │
        ▼
 HotkeyMonitor ─── NSEvent flagsChanged + IOKit device-side masks; aborts on other keys/mouse
        │
        ▼
 ClaudeBridge ──── enable Electron AX (AXManualAccessibility / AXEnhancedUserInterface),
        │          find Claude's window (cached across Spaces), AXPress the mic button
        ▼
   Claude Desktop records & transcribes into its composer
        │
        ▼
 AXHelpers ─────── read composer via AXStringForRange, diff against pre-dictation baseline
        │
        ▼
 PasteEngine ───── snapshot clipboard → clear dictated text from Claude → transient
                   pasteboard item → CGEvent ⌘V → restore clipboard after 480 ms
```

1. **Global hotkey.** `HotkeyMonitor` watches `NSEvent` `flagsChanged` events and uses device-specific IOKit masks (`NX_DEVICERALTKEYMASK` and similar) to tell the left and right modifier keys apart.
2. **Accessibility bridge.** `ClaudeBridge` finds Claude Desktop by its bundle ID, `com.anthropic.claudefordesktop`. It turns on Electron's accessibility tree, caches Claude's window across Space and app switches, and presses the dictation button with `AXPress`. **Auto-Focus Fallback** can bring Claude forward for a moment if needed.
3. **Logical text read.** When dictation finishes and the text stops changing, `AXHelpers` reads the composer with `kAXStringForRangeParameterizedAttribute`. It then compares the result with the text that was there before dictation, which leaves only the newly spoken text.
4. **Paste.** `PasteEngine` does the following:
   - saves the clipboard items, skipping items that password managers mark as concealed
   - removes the dictated text from Claude's composer
   - puts the transcript on the clipboard as a transient item, so clipboard managers don't keep it
   - sends a synthetic `⌘V`
   - restores your previous clipboard after 480 ms

`FlowCoordinator` holds the state (idle, starting, recording, transcribing, error) and connects these steps. `AppDelegate` builds the menu bar, and `OnboardingWindow` is the setup guide.

## Requirements

| Requirement | Details |
| --- | --- |
| macOS | 14.0 (Sonoma) or later. The build target is `macos14.0` and `LSMinimumSystemVersion` is `14.0`. |
| Hardware | Apple Silicon or Intel. The build script compiles for the current architecture (`uname -m`). |
| Toolchain | Xcode Command Line Tools with a Swift 6 compiler (`xcode-select --install`) |
| Claude | [Claude Desktop](https://claude.ai/download), running with voice dictation available in its chat composer |

## Installation

```zsh
git clone https://github.com/helloalihaji/ClaudeFlow.git
cd ClaudeFlow
./install.sh
```

`./install.sh` does the following:

1. Compiles `Sources/*.swift` with `swiftc -O -swift-version 6` into `build/ClaudeFlow.app`, then copies the app to `~/Applications/ClaudeFlow.app`.
2. Signs the app with a self-signed `ClaudeFlow Local Dev` code-signing certificate. If the certificate isn't in your login keychain yet, the script creates it there. Because the signature stays the same, macOS keeps the Accessibility permission when you rebuild.
3. Writes and loads a LaunchAgent, `~/Library/LaunchAgents/dev.claudeflow.app.plist`, with `RunAtLoad` and `KeepAlive`. ClaudeFlow then starts at login and stays in the menu bar.

### Install options

| Flag | Effect |
| --- | --- |
| `--adhoc` | Sign ad hoc instead of with the local certificate. macOS may ask you to turn on Accessibility again after each rebuild. |
| `--reset-permissions` | Reset the Accessibility entry for the bundle ID during install |

You can override two settings with environment variables: `CLAUDEFLOW_BUNDLE_ID` (default `dev.claudeflow.app`) and `CLAUDEFLOW_SIGN_IDENTITY` (default `ClaudeFlow Local Dev`).

## Permissions and first-run setup

ClaudeFlow needs only **Accessibility** permission. It uses it to read Claude Desktop's UI, press the mic button, and send `⌘V`. ClaudeFlow doesn't request Microphone access, because recording happens inside Claude Desktop.

After `./install.sh`, the app starts and opens the **Setup Guide**. You can reopen it any time from **Setup Guide…** in the menu bar.

1. **Grant Accessibility access.** Click **Open Settings** and turn on **ClaudeFlow** in **System Settings → Privacy & Security → Accessibility**.
2. **Keep Claude Desktop open.** Keep a Claude window open with a chat composer visible. Once ClaudeFlow can see the mic button, this step shows **Claude ready (mic detected)**. If Claude isn't running, click **Open Claude**.
3. **Try it.** Click the test field, hold `Right Option (⌥)`, speak, and release.

## Usage

| Action | How | Behavior |
| --- | --- | --- |
| Hold to talk | Hold `Right ⌥` for 160 ms or more | Starts dictation. Release to transcribe and paste into the active app. |
| Cancel | `Esc` while recording or transcribing | Stops dictation and restores Claude's composer without pasting |
| Hands-free | Double-tap the trigger key | Only when **Double-Tap for Hands-Free** is on. Tap the trigger key again to stop and paste. |
| Manual toggle | Menu bar → **Advanced → Start Dictation Now** | Starts dictation, or stops it and pastes, from the menu |
| Copy an earlier result | Menu bar → **Recent Transcripts** | Click an entry to copy it. **Clear History** empties the list. |

### Menu bar overview

- Status header (for example **Needs Accessibility Permission**), with **Open Accessibility Settings…** when the permission is missing
- **Trigger Key** submenu
- Toggles: **Double-Tap for Hands-Free**, **Clear Claude Input After Paste**, **Restore Previous Clipboard**, **Show Floating Indicator**
- **Recent Transcripts** (last 10)
- **Setup Guide…**
- **Advanced**: **Start Dictation Now** / **Stop Dictation & Paste**, **Auto-Focus Fallback**, **Inspect Claude UI…**, **Open Debug Log**
- **Quit ClaudeFlow** (`⌘Q`)

## Settings

Settings are changed from the menu bar and saved in `UserDefaults` (domain `dev.claudeflow.app`).

| Setting | Default | What it does |
| --- | --- | --- |
| Trigger Key | Right Option (⌥) | Key that starts dictation. Also available: Left Option, Right Command, Right Control, Fn / Globe. |
| Double-Tap for Hands-Free | off | Double-tap the trigger key to record without holding it |
| Clear Claude Input After Paste | on | Removes the dictated text from Claude's composer after it is pasted |
| Restore Previous Clipboard | on | Puts back your earlier clipboard contents after the paste |
| Show Floating Indicator | on | Shows the floating status pill |
| Auto-Focus Fallback (Advanced) | on | Briefly brings Claude forward if its window can't be reached in the background |

## Project structure

```text
ClaudeFlow/
├── Sources/
│   ├── Main.swift                 # entry point; handles the --inspect flag
│   ├── AppDelegate.swift          # menu bar UI and settings
│   ├── FlowCoordinator.swift      # dictation state machine, transcript diffing, recent history
│   ├── HotkeyMonitor.swift        # global trigger key, hold / double-tap, Esc
│   ├── ClaudeBridge.swift         # finds Claude Desktop, caches its window, presses the mic button
│   ├── ClaudeBridge+Scan.swift    # scans the AX tree for composers and dictation buttons
│   ├── AXHelpers.swift            # AX utilities, AXStringForRange text reading, debug log
│   ├── PasteEngine.swift          # clipboard snapshot/restore and synthetic ⌘V
│   ├── OnboardingWindow.swift     # 3-step Setup Guide (SwiftUI)
│   ├── FloatingHUD.swift          # floating status pill
│   └── Models.swift               # trigger keys, states, settings
├── Resources/Info.plist
├── Tests/VerifyClaudeFlow.swift
├── docs/TROUBLESHOOTING.md
├── install.sh
├── uninstall.sh
└── test.sh
```

## Development and testing

Run the verification suite. It compiles every source file except `Main.swift` together with `Tests/VerifyClaudeFlow.swift`, using `-swift-version 6 -warnings-as-errors`, and then runs the result.

```zsh
./test.sh
```

To rebuild and reinstall after changing the code, run `./install.sh` again.

Diagnostics:

```zsh
# Print a report of what ClaudeFlow sees in Claude Desktop's UI
~/Applications/ClaudeFlow.app/Contents/MacOS/ClaudeFlow --inspect

# Follow the debug log
tail -f ~/Library/Logs/ClaudeFlow.log
```

The same report is available from **Advanced → Inspect Claude UI…**, which also has a **Copy Report** button. It lists:

- Claude's PID and how many of its windows are on the current Space
- cross-Space cache status and whether Secure Event Input is on
- the dictation button's state and frame
- the number of composers
- the composer text as read through `AXStringForRange`, `AXChildren` and `AXValue`

## Troubleshooting

The full guide is in [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md). The most common cases:

- **Permissions reset after a rebuild.** Use the default signing, not `--adhoc`. If ClaudeFlow is checked in Accessibility but the menu still shows **Needs Accessibility Permission**, run `./install.sh --reset-permissions` and turn it on again.
- **"Mic button not found in Claude (open a chat input)".** Claude Desktop must show a chat composer, such as a new chat or a conversation. Settings and onboarding screens don't have a mic button. Use **Inspect Claude UI…** to see what ClaudeFlow can find.
- **The first dictation after launch doesn't work while Claude is on another Space.** macOS only lists windows on the current Space. Keep **Auto-Focus Fallback** on, or switch to Claude once so ClaudeFlow can cache its window.
- **Holding the trigger key does nothing in some apps.** Another process probably has **Secure Event Input** on, for example a password field or Terminal's Secure Keyboard Entry. Find which one:
  ```zsh
  ioreg -l -w 0 | grep kCGSSessionSecureInputPID
  ps -p <PID> -o comm=
  ```
- **Double-tapping Option opens Claude's Quick Entry.** Claude Desktop's Quick Entry is often bound to a double-tap of `Option`. That is why **Double-Tap for Hands-Free** is off by default. If you turn it on, remap Quick Entry in Claude Desktop or choose a different trigger key.

### Using it alongside PersianFlow and CmdFlip

ClaudeFlow uses `Right ⌥` by default. [PersianFlow](https://github.com/helloalihaji/PersianFlow) uses `Right ⌘` with a 320 ms hold, and [CmdFlip](https://github.com/helloalihaji/CmdFlip) uses a quick `Right ⌘` tap, so all three can run together.

## Privacy and security

- **ClaudeFlow makes no network requests.** It has no telemetry, no analytics and no API keys.
- **ClaudeFlow doesn't record audio.** It never opens the microphone. Recording and speech-to-text happen inside your Claude Desktop app, and Claude's own privacy terms apply to that audio.
- **Little is stored.**
  - Recent transcripts (up to 10) are kept in memory only and are cleared when ClaudeFlow quits.
  - The debug log at `~/Library/Logs/ClaudeFlow.log` rotates to `ClaudeFlow.log.1` at about 1 MB. It records state changes, timings and character counts, not what you said.
- **Clipboard handling.** Items that password managers mark as concealed are never saved or touched. The transcript goes on the clipboard as a transient item, so clipboard-history apps don't keep it.

## Uninstall

```zsh
./uninstall.sh
# also reset the Accessibility entry:
./uninstall.sh --reset-permissions
```

The script does the following:

- stops ClaudeFlow and unloads its LaunchAgent
- removes `~/Library/LaunchAgents/dev.claudeflow.app.plist`, `~/Applications/ClaudeFlow.app` and `~/Library/Logs/ClaudeFlow.log*`
- deletes the app's `UserDefaults`

The `ClaudeFlow Local Dev` signing certificate stays in your login keychain. To remove it:

```zsh
security delete-certificate -c "ClaudeFlow Local Dev" ~/Library/Keychains/login.keychain-db
```

## License

MIT. See [LICENSE](LICENSE).

ClaudeFlow is an independent project and isn't affiliated with Anthropic. Claude and Claude Desktop are products of Anthropic.
