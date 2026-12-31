# Lume

CLI and framework for macOS and Linux VMs using Apple Virtualization Framework.

**[Documentation](https://cua.ai/docs/lume)** - Installation, guides, and API reference.

## Vanilla macOS VMs

Create a fresh macOS VM from an Apple restore image with the offline unattended
setup enabled:

```bash
lume create macos-tahoe --ipsw ~/Downloads/macos-tahoe.ipsw --unattended tahoe
lume run macos-tahoe
```

The built-in `sequoia` and `tahoe` presets configure the installed guest
without GUI automation. They create the `lume` user, enable SSH, configure
autologin, and disable sleep and screen locking. The default SSH credentials
are `lume` / `lume`.

Tahoe is E2E verified from a local IPSW. Sequoia can still present the
Accessibility step of Setup Assistant on its first display boot; this is
tracked in [#2155](https://github.com/trycua/cua/issues/2155).

To use the other built-in preset, replace `tahoe` with `sequoia` in the
`--unattended` option and choose a matching VM name.

## Microphone access

VM speaker output is enabled by default. Host microphone input is disabled for
both macOS and Linux guests, including headless and detached runs. Enable it for
an individual run only when needed:

```bash
lume run macos-tahoe --microphone
```

For the HTTP run endpoint, pass `"microphone": true` in the request body; for the
`lume_run_vm` MCP tool, pass `microphone: true`. Omitting the option or passing
`false` keeps microphone input disabled. This setting is not saved in VM config.
Restart an already running VM with the updated build to apply the new default.

## Clipboard with the native macOS display

Clipboard sync and the viewer's copy and paste buttons use your SSH key, never
the guest password. Set it up once for each VM, with its address from `lume ls`:

```bash
ssh-copy-id -F /dev/null lume@192.168.64.2
```

If SSH reports a changed host key because a new VM got an old VM's address,
run `ssh-keygen -R 192.168.64.2` first.

## Optional dependencies

The `lume sip` command uses `vncdotool` to control macOS Recovery over VNC.
Install it only if you need to enable or disable SIP:

```bash
pip3 install vncdotool
```

Other Lume commands do not require this package.

## Telemetry

Lume telemetry is enabled by default and records pseudonymous installation,
release, command, and API-event metadata. It does not collect prompts,
VM/image names, file paths, command arguments, or VM contents.

```bash
lume config telemetry status
lume config telemetry disable
lume config telemetry enable
lume config telemetry reset-id
```

`LUME_TELEMETRY_ENABLED` overrides the persisted preference for the current
process. A normal uninstall preserves the preference and pseudonymous installation
ID so a reinstall is recognized as returning. `uninstall.sh --purge` deletes
the ID, markers, configuration, cache, and VMs.

See [Telemetry and privacy](../../docs/content/docs/reference/lume/telemetry.mdx)
for the exact schema-v3 events, integrity controls, and excluded data.
