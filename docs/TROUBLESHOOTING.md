# Troubleshooting

Common issues and how to resolve them.

## 1. Accessibility Permission & Persistent Local Signing Certificate

ClaudeFlow requires **Accessibility** access (`System Settings → Privacy & Security → Accessibility`) to inspect Claude Desktop's UI tree and post `⌘V` paste events.

- **Permissions reset after rebuilding**: macOS ties TCC Accessibility grants to an app's code signature. `./install.sh` automatically creates (if missing) and signs with a local code-signing certificate named `ClaudeFlow Local Dev` in your `login` keychain so permissions persist across rebuilds and updates. If you run `./install.sh --adhoc`, macOS treats each rebuild as a new binary and requires re-enabling `ClaudeFlow` in Accessibility.
- **Stale TCC entry**: If `ClaudeFlow` is checked in Accessibility Settings yet the Menu Bar still shows `Needs Accessibility Permission`, run:
  ```zsh
  ./install.sh --reset-permissions
  ```
  Then re-enable `ClaudeFlow` via Step 1 of the Setup Guide.

## 2. "Mic button not found in Claude (open a chat input)"

ClaudeFlow locates the dictation button inside an active Claude Desktop chat window.

- Confirm **Claude Desktop** is running and not minimized with all windows closed.
- Make sure Claude Desktop is showing a screen with a chat composer (a new chat or an existing conversation — settings dialogs or onboarding screens do not expose a mic button).
- Confirm voice dictation is available and enabled in your Claude Desktop version.
- Run **Inspect Claude UI…** from the Menu Bar to see which buttons and composers ClaudeFlow detects.

## 3. Multi-Space & Full-Screen Apps

macOS's `kAXWindowsAttribute` only returns windows on the currently active Space. If Claude Desktop lives on Desktop 1 and you dictate inside a full-screen app on Desktop 2, macOS initially hides Claude's window from the AX query.

- **How cross-Space caching works**: Whenever ClaudeFlow launches, or whenever you switch Spaces or apps while Claude Desktop is on the active Space, ClaudeFlow warms an internal `AXUIElement` reference (`cachedWindow`) to Claude's window. Subsequent dictations reuse that cached handle silently without switching Spaces.
- **First dictation after launch**: If Claude Desktop was already on another Space before ClaudeFlow launched, keep **Auto-Focus Fallback** enabled in the Menu Bar. On the first trigger, ClaudeFlow briefly activates Claude once to warm the cache and returns you to your app; later triggers run in the background.
- If you close and reopen Claude Desktop's window, switching to Claude once (or letting Auto-Focus Fallback run once) refreshes the cache.

## 4. Secure Input (Password Fields & Terminal)

macOS blocks global keyboard monitoring (`NSEvent` global monitors) whenever any process holds **Secure Event Input**. When Secure Input is active, holding your trigger key will appear to do nothing.

Common causes:
- Cursor is focused in a password field (browser, Keychain, sudo prompt, or a password manager like 1Password).
- **Terminal.app → Terminal → Secure Keyboard Entry** (or iTerm2's **Secure Keyboard Entry**) is enabled.

To check which process is currently holding Secure Input:

```zsh
ioreg -l -w 0 | grep kCGSSessionSecureInputPID
```

Look up the returned PID with `ps -p <PID> -o comm=`, then turn off Secure Keyboard Entry or move focus out of the password field.

## 5. Double-Tap Right Option vs. Claude Quick Entry

Claude Desktop's default **Quick Entry** launcher is often bound to double-tapping `Option`.

- Because of this overlap, **Double-Tap for Hands-Free** is **off by default** in ClaudeFlow, and normal **Hold-to-Talk** (holding `Right ⌥` for 160ms+) does not conflict with Quick Entry.
- If you enable **Double-Tap for Hands-Free** in the ClaudeFlow Menu Bar, either disable/remap Quick Entry in Claude Desktop's settings, or pick a different trigger key in ClaudeFlow (`Left Option`, `Right Command`, `Right Control`, or `Fn / Globe`).

## 6. Inspecting Logs & Running `Inspect Claude UI…`

- **UI Diagnostics**: Click **Advanced → Inspect Claude UI…** in the Menu Bar (with a **Copy Report** button), or run from Terminal:
  ```zsh
  ~/Applications/ClaudeFlow.app/Contents/MacOS/ClaudeFlow --inspect
  ```
  The report prints Claude's PID, on-Space window count, cross-Space cache status, Secure Event Input state, detected dictation button state/frame, composer count, and text readouts across `AXStringForRange`, `AXChildren`, and `AXValue`.
- **Debug Log**: Open via Menu Bar → **Advanced → Open Debug Log**, or tail it directly:
  ```zsh
  tail -f ~/Library/Logs/ClaudeFlow.log
  ```
  The log records trigger presses, hold/release timings, `AXPress` results, focus fallback events, and transcript lengths without storing spoken text.
