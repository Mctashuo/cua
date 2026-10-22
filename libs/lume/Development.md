# Development Guide

This guide will help you set up your development environment and understand the process for contributing code to lume.

## Environment Setup

Lume development requires:

- Swift 6 or higher
- Xcode 15 or higher
- macOS Sequoia 15.2 or higher
- (Optional) VS Code with Swift extension

If you're working on Lume in the context of the Cua monorepo, we recommend using the dedicated VS Code workspace configuration:

```bash
# Open VS Code workspace from the root of the monorepo
code .vscode/lume.code-workspace
```

This workspace is preconfigured with Swift language support, build tasks, and debug configurations.

## Setting Up the Repository Locally

1. **Fork the Repository**: Create your own fork of lume
2. **Clone the Repository**:
   ```bash
   git clone https://github.com/trycua/lume.git
   cd lume
   ```
3. **Install Dependencies**:
   ```bash
   swift package resolve
   ```
4. **Build the Project**:
   ```bash
   swift build
   ```

## Development Workflow

1. Create a new branch for your changes
2. Make your changes
3. Run the tests: `swift test`
4. Build and test your changes locally
5. Commit your changes with clear commit messages

## Submitting Pull Requests

1. Push your changes to your fork
2. Open a Pull Request with:
   - A clear title and description
   - Reference to any related issues
   - Screenshots or logs if relevant
3. Respond to any feedback from maintainers

## Testing Offline Unattended Setup

Use a local Apple restore image to exercise the vanilla macOS flow end to end:

```bash
lume create macos-tahoe --ipsw ~/Downloads/macos-tahoe.ipsw --unattended tahoe
lume run macos-tahoe
lume ssh macos-tahoe 'id -un'
```

The guest should report `lume`, accept SSH with the default `lume` password,
and boot without Setup Assistant. Tahoe is the currently verified preset;
Sequoia's remaining Accessibility-step issue is tracked in
[#2155](https://github.com/trycua/cua/issues/2155).

## Native keyboard capture verification

The native viewer's **Capture Keys** action requires macOS Accessibility access
for the running Lume application. Capture forwards ordinary keyboard events
directly to the guest, including Command-C/V; host clipboard transfer remains
available through the toolbar. Command-Shift-K is reserved to release capture.
Both native fullscreen modes automatically capture keys when the guest viewer
gains focus, including when entering fullscreen or switching back from another
app or Space. Automatic capture uses existing Accessibility access without
prompting; use **Capture Keys** to grant missing access. Releasing capture keeps
it off until you switch away and back, reenter fullscreen, or select **Capture
Keys**. Capture also releases on focus loss, sheets, leaving fullscreen, window
closure, or event-tap failure.
It does not promise exclusive access to media keys, protected system input, or
input intercepted by a lower-level keyboard remapper.

Run `swift test` for hermetic routing, modifier, and release tests. These tests do
not install an event tap or send input to the desktop. For manual verification,
use a disposable VM started by the candidate build with `--display native`:

1. With capture off, verify the host Lark Command-Shift-A shortcut works.
2. Enable capture. If permission is missing, verify capture stays off and the
   permission guidance appears. Grant access yourself, then retry.
3. In guest Finder, press Command-Shift-A. Verify the guest Applications folder
   opens and the host Lark screenshot interface does not. Also check Command-Tab,
   Command-C/V, Command-Shift-V, key repeat, and both left/right modifier keys.
4. Release with Command-Shift-K. Verify the host Lark shortcut works again.
5. Repeat capture while holding a key, then click another host window. Verify
   capture turns off, guest keys are released, and host typing works normally.
   Repeat with the Share Folder sheet and with viewer closure/reopening.
6. Enter each native fullscreen mode. Verify keys capture automatically, release
   when switching to another app or Space, and capture again when returning.
   Repeat with the viewer already key when its app activates and with its app
   already active when the viewer becomes key. Release with Command-Shift-K and
   verify capture stays off until switching away and back or reentering fullscreen.
7. Leave fullscreen and verify capture releases. In windowed mode, verify focus
   alone does not capture keys and **Capture Keys** still works manually. With
   Accessibility access denied, verify fullscreen activation keeps capture off
   and shows guidance without opening a permission prompt.

Record the candidate commit/build, macOS and Lark versions, permission state,
and both guest delivery and absence of host shortcut activation. A passing unit
test alone does not establish suppression of another application's global hotkey.

## Native fullscreen verification

When the saved VM resolution matches the selected screen's full backing-pixel
size, the native viewer uses borderless fullscreen in the current desktop Space
to cover the entire display, including the menu bar strip on notched MacBooks.
The physical camera housing can obscure guest content at the top center. Other
resolutions use standard macOS fullscreen in a new desktop Space. For example,
on a 3456 × 2234 display, a saved 3456 × 2168 resolution uses a fullscreen Space.
Window resizing can still change the guest's live resolution; it does not change
which fullscreen mode the saved resolution selects.
Control-Command-F or **View → Exit Full Screen** restores the window and toolbar;
moving the pointer to the top edge reveals the host menu bar.
When keyboard capture is active, release it with Command-Shift-K first.

Run `swift test` for content geometry and restoration coverage. On an unlocked
Mac, also verify the green button and Control-Command-F enter and exit fullscreen
on both built-in and external displays, with matching and nonmatching saved
resolutions. Verify only matching resolutions stay in the current Space. Check
that borderless fullscreen guest content reaches the top
edge on both sides of the notch, the host menu can be revealed, keyboard input
still reaches the guest, and closing or hiding the viewer restores host controls.
