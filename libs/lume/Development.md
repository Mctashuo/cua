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

## Running a Source Build Beside the Released Lume (`lume-local`)

`scripts/install-local.sh` builds Lume from your checkout and installs it as `lume-local`, so you can run it while the released `lume` keeps serving. The two share no file, LaunchAgent, port or log:

| | Released | `lume-local` |
| --- | --- | --- |
| Command | `~/.local/bin/lume` | `~/.local/bin/lume-local` |
| Files | `~/.local/share/lume` | `~/.local/share/lume-local` |
| LaunchAgent | `com.trycua.lume_daemon` | `com.trycua.lume_daemon.local` |
| Port | 7777 | 7787 |
| API token | `~/.lume/server.token` | `~/.lume-local/server.token` |
| Home and VMs | `~/.lume` | `~/.lume-local` |
| Settings | `~/.config/lume/config.yaml` | `~/.lume-local/config.yaml` |
| Daemon logs | `~/Library/Logs/lume/lume_daemon.log` | `~/Library/Logs/lume-local/lume_daemon.local.log` (or `$LUME_LOCAL_LOG_DIR`) |
| `run --detach` logs | `~/Library/Logs/lume/<vm>.log` | `~/Library/Logs/lume-local/<vm>.log` |

```bash
libs/lume/scripts/install-local.sh            # build and install
lume-local serve                              # listens on 127.0.0.1:7787, VMs in ~/.lume-local
libs/lume/scripts/uninstall-local.sh          # remove it; asks before deleting VMs (--yes, --keep-vms)
```

A binary named `lume-local` implies these defaults, like `cua-driver-local`. Explicit flags and environment still win: `lume-local serve --port 9000`, and for `lume-local`, `LUME_HOME=/path` moves its home, VM directory, settings file, image cache, release-channel file and telemetry identity. `lume-local` has its own home, so it ignores `XDG_CONFIG_HOME`, which every Lume on the Mac shares. The released `lume` is unchanged: `LUME_HOME` still only moves its release-channel file. `lume-local` never updates itself: `update` would run the installer of the released Lume.

`lume-local` uses `LUME_HOME` exactly as given, whitespace included (it is never trimmed into another path), and the scripts refuse a value with leading or trailing whitespace.

The `lume-local` command is a small wrapper that sets `LUME_HOME` to the Local home and `LUME_LOCAL_LOG_DIR` to the daemon's log directory, overriding any values it inherits (often the released Lume's), so the command line and the daemon always agree. The LaunchAgent gets the same two variables, so `lume-local logs` and the logs API read where the daemon writes, also when `LUME_LOCAL_LOG_DIR` moved the logs away from `~/Library/Logs/lume-local`. The installer reads a custom home from `LUME_LOCAL_HOME` (it ignores `LUME_HOME`, which may be the released Lume's) and refuses port 7777. Give `uninstall-local.sh` the same `LUME_LOCAL_HOME`, `LUME_LOCAL_INSTALL_DIR` and `LUME_LOCAL_LOG_DIR` you gave the installer.

Both scripts canonicalise every path they write or delete (`.`, `..` and symlinks resolved) and refuse any that equals, sits inside, or contains a path the released Lume uses (`~/.lume`, `~/.config/lume`, `~/.local/bin/lume`, `~/.local/share/lume`, the stable plist, daemon logs and `~/Library/Logs/lume`). `$HOME/./.lume`, `$HOME/x/../.lume` and a symlink to `~/.lume` are all refused, so `uninstall-local.sh --yes` cannot delete the released Lume's VMs.

Older versions of `install-local.sh` installed over the released `lume`; those files are not touched, so reinstall the released Lume with `install.sh` if you still have one of those builds.

`scripts/tests/local-install-isolation-test.sh` runs both scripts against a fake home with stubbed `swift`, `codesign` and `launchctl`, and checks that nothing of the released Lume changes. `swift test` runs it.

### Signing verification

The build and local install scripts verify both signature validity and the final
`com.apple.security.virtualization` entitlement before installation or packaging.
When signing an app bundle, pass entitlements to the bundle signing command:
signing the executable first and then signing the bundle without entitlements
removes them from the main executable.

Run the macOS signing regression checks without building or starting a VM:

```bash
python3 -m unittest discover -s scripts/build/tests -v
```

These checks sign disposable copies of a system executable, including a
reproduction of the entitlement-stripping failure.

## Submitting Pull Requests

1. Push your changes to your fork
2. Open a Pull Request with:
   - A clear title and description
   - Reference to any related issues
   - Screenshots or logs if relevant
3. Respond to any feedback from maintainers

## Testing Offline Unattended Setup

Use an unused VM name and a local Apple restore image. Replace the example
IPSW path with your file. Record `lume --version`, the preset and the guest
build so another contributor can repeat the test.

In one terminal, create the guest and leave the viewer running:

```bash
lume create macos-test --ipsw ~/Downloads/macos-tahoe.ipsw --unattended tahoe
lume run macos-test --display native --vnc disabled --no-clipboard-device --no-audio-device
```

Wait for the desktop without interacting with Setup Assistant. In a second
terminal, check SSH, the boot time and the logged-in desktop:

```bash
lume ssh macos-test 'sw_vers; sysctl -n kern.boottime; id -un; stat -f "%Su" /dev/console; pgrep -x Finder; pgrep -x Dock'
```

Both users should be `lume`, Finder and Dock should each return a PID, and
the viewer should show an unobstructed desktop. An SSH response alone can
arrive before the GUI is ready.

Run `lume restart macos-test` in the second terminal. Lume returns as soon
as it requests the restart. When SSH is available again, rerun the `lume ssh`
command above. Confirm that `kern.boottime` has changed and that the same
user and desktop checks pass. Check the viewer again for Setup Assistant.

Run `lume shutdown macos-test` and wait for `lume ls` to show the VM as
stopped. Keep any credentials in the installer output private.

The example uses the Tahoe preset. On Sequoia, a contributor reported
that Setup Assistant opened the Accessibility step even though the
offline checks passed (see [#2155](https://github.com/trycua/cua/issues/2155)).

## Native input capture verification

The native viewer's **Capture Input** action requires macOS Accessibility access
for the running Lume application. Capture forwards ordinary keyboard events
directly to the guest, including Command-C/V; host clipboard transfer remains
available through the toolbar. Command-Shift-K is reserved to release capture.

**Automatically Capture Input in Full Screen** is on by default in both native
fullscreen modes. The **Capture Input** dropdown and **Window** menu share this
setting across launches. Turn it off to keep capture manual when entering
fullscreen or switching back from another app or Space. Changing the setting
leaves the current capture session alone. Automatic capture uses existing
Accessibility access without prompting. Use **Capture Input** to grant missing
access. With automatic capture enabled, releasing capture keeps it off until you
switch away and back, reenter fullscreen, or select **Capture Input**.
Capture also releases on focus loss, sheets, leaving fullscreen, window
closure, or event-tap failure.
It does not promise exclusive access to media keys, protected system input, or
input intercepted by a lower-level keyboard remapper.

The arrow beside **Capture Input** and the **Window** menu both offer
**Capture Advanced Trackpad Gestures**. This preference defaults to on and
persists across launches. During capture, turn it off to suppress pinch, smart
zoom, rotation, Quick Look and swipe actions. Clicks, dragging and scrolling
continue through the native VM view. Releasing input restores normal native
gesture handling.

For macOS guests, completed three- or four-finger swipes send Control–Arrow
directly to the guest. Swipe left for the next Space, right for the previous
Space, up for Mission Control and down for application windows. These actions
depend on the guest's keyboard shortcuts. macOS can reserve a gesture for the
host or cancel it before the viewer receives it.

**Exclusive Trackpad Mode** is an optional setting for native macOS viewers.
It defaults to off. Selecting it enables advanced gestures, and turning off
advanced gestures clears the exclusive setting. While capture is active, the
Mac temporarily disables three-finger drag, three- and four-finger desktop
swipes, multi-finger pinch and the right-edge Notification Center swipe.
These changes affect the host account. Clicks, two-finger scrolling, pinch zoom
and rotation keep their existing settings. Disabling a host action does not
create an equivalent guest action.

A separate Lume helper saves the affected values in
`~/Library/Application Support/com.trycua.lume/Trackpad/original.plist` before
making changes. It restores them on release, focus loss or viewer exit, including
a viewer crash. If both processes die, the next Lume invocation retries recovery.
Leave the recovery file in place until restoration succeeds. Only one viewer
can hold the lock. This mode uses the private macOS Trackpad settings backend
and checks the live device. If unavailable, normal input capture continues.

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
   Turn off **Automatically Capture Input in Full Screen** and repeat both
   transitions. Verify capture stays off until you enable it manually.
7. Leave fullscreen and verify capture releases. In windowed mode, verify focus
   alone does not capture keys and **Capture Input** still works manually. With
   Accessibility access denied, verify fullscreen activation keeps capture off
   and shows guidance without opening a permission prompt.
8. While captured, test zoom, rotation and swipes over the guest. Toggle
   advanced gestures off and verify only the basic pointer operations remain.
   Verify that a three-finger drag never changes Spaces and that changing the
   setting persists when you relaunch the viewer.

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
When input capture is active, release it with Command-Shift-K first.

Run `swift test` for content geometry and restoration coverage. On an unlocked
Mac, also verify the green button and Control-Command-F enter and exit fullscreen
on both built-in and external displays, with matching and nonmatching saved
resolutions. Verify only matching resolutions stay in the current Space. Check
that borderless fullscreen guest content reaches the top
edge on both sides of the notch, the host menu can be revealed, keyboard input
still reaches the guest, and closing or hiding the viewer restores host controls.
