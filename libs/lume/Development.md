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

## Native fullscreen verification

The native viewer uses borderless fullscreen in the current desktop Space to
cover the entire display, including the menu bar strip on notched MacBooks.
The physical camera housing can obscure guest content at the top center.
Control-Command-F or **View → Exit Full Screen** restores the window and toolbar;
moving the pointer to the top edge reveals the host menu bar.
When keyboard capture is active, release it with Command-Shift-K first.

Run `swift test` for content geometry and restoration coverage. On an unlocked
Mac, also verify the green button and Control-Command-F enter and exit fullscreen
on both built-in and external displays. Check that guest content reaches the top
edge on both sides of the notch, the host menu can be revealed, keyboard input
still reaches the guest, and closing or hiding the viewer restores host controls.
