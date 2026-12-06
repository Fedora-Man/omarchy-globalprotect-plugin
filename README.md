# GlobalProtect — Omarchy bar widget

A full GUI for the `globalprotect-openconnect` client, living in the Omarchy bar.

## Features

- **Live state in the bar** — shield icon pulses while connecting/authenticating, solid when connected, dim when disconnected.
- **Left click** — opens the full panel: state hero, VPN IP, interface, gateway, user, portal, uptime, disconnect and copy-IP actions, and settings.
- **Right click** — quick connect/disconnect.
- **Middle click** — force a status refresh.
- **Interactive SSO/SAML sign-in** — Connect launches `gpauth` (webkit window); the sign-in result is written straight to the stdin of `pkexec gpclient connect --cookie-on-stdin`. It never touches the process list, a temp file, or a log.
- **Survives shell restarts** — the tunnel is started with `gpclient connect --background`, so it is not a child of the shell: reloading the shell or saving a plugin file does not drop the VPN.
- **Detects external connections** — status comes from gpclient's PID lock file (`/var/run/gpclient.lock`, or a running `gpclient … connect` if the lock isn't readable) plus its tun interface, so a session started with `gpclient` in a terminal is reflected too, and another VPN's `tun0` is not mistaken for GlobalProtect.
- **Event-driven** — `ip monitor` wakes the status check when links or addresses change; a slow poll is only a backstop.
- **Sign in with your browser** — optional: the SSO page opens in your default browser, where password-manager extensions (Bitwarden, 1Password, …) work. The portal returns you via a `globalprotectcallback://` link, handled by the `gpclient launch-gui` entry the package installs; let the browser open it (tick "always allow" the first time).
- **Cancel sign-in** — toggling while the sign-in window is open just closes it, without asking for your password.

## Keyboard

Inside the panel:

- `j` / `k` or arrows — move the cursor through the header, Copy IP, and every setting
- `enter` / `space` — activate (toggle VPN on the header, flip a toggle, or edit a field; `enter`/`esc` in a field returns to the cursor)
- `c` — connect
- `d` — disconnect
- `t` — toggle
- `r` — refresh
- `esc` — close

## Settings (persisted in `~/.config/omarchy/shell.json` under the widget entry)

| Key | Default | Meaning |
|---|---|---|
| `portal` | *(empty)* | Portal/gateway server to auth against. Connect is refused until it is set. |
| `useBrowser` | `false` | Sign in in your default browser (`gpauth --browser default`) instead of the built-in window, so password managers such as Bitwarden can fill it |
| `asGateway` | `false` | Pass `--gateway` to gpauth and `--as-gateway` to gpclient |
| `useHip` | `false` | Send a HIP report on connect (`--hip`) |
| `hipWrapper` | `/usr/lib/openconnect/hipreport.sh` | HIP script; empty uses gpclient's built-in report. Terminal only, not shown in the panel. |
| `fixOpenssl` | `false` | Pass `--fix-openssl` (legacy renegotiation) |
| `refreshIntervalSec` | `60` | Backup status poll; changes are normally picked up instantly via `ip monitor` |
| `debug` | `false` | Log plugin events to the shell log (never cookies or credentials) |

Set them from the panel, or from a terminal:

```bash
omarchy bar set fedoraman.globalprotect portal vpn.example.com
omarchy bar set fedoraman.globalprotect asGateway true --json
```

## Install

### 1. Install the GlobalProtect client (prerequisite)

The plugin is only a front end. It drives `gpauth` and `gpclient`, which come
from the AUR package `globalprotect-openconnect`:

```bash
omarchy pkg aur add globalprotect-openconnect
```

That package also brings in `openconnect` (which supplies the HIP report script
at `/usr/lib/openconnect/hipreport.sh`) and the `pkexec` rules used to connect
and disconnect. Check it worked:

```bash
gpclient --version && gpauth --version
```

### 2. Add the plugin

```bash
omarchy plugin add https://github.com/Fedora-Man/omarchy-globalprotect-plugin.git --enable
```

This clones the plugin into `~/.config/omarchy/plugins/fedoraman.globalprotect/`,
validates its manifest, and places the widget in the bar.

### 3. Set your portal

Open the panel from the bar and set **Portal server** to your own portal, then
press Connect. A sign-in window opens for SSO/SAML.

## Requirements

- `gpclient` and `gpauth` on PATH, from `globalprotect-openconnect` (step 1)
- `pkexec` rules from the same package, used for connect and disconnect
- a globalprotect-openconnect whose gpclient has `connect --background` and `--log-format json` (see `gpclient connect --help`; tested with 3.0.5)
- `wl-copy` for the Copy IP action (ships with Omarchy)
- A graphical session for the `gpauth` sign-in window

## Privileges and data

- Only `gpclient connect` and `gpclient disconnect` run as root, through
  `pkexec`, so you approve each one in the polkit dialog. The plugin installs
  no sudoers or polkit rules of its own.
- The sign-in result (session cookie) is passed to gpclient on stdin. It is
  never put on a command line, in a file, or in a log.
- The only file the plugin writes is
  `$XDG_RUNTIME_DIR/omarchy-globalprotect/session.json` (mode 0600), holding
  the portal, username and gateway name so the panel can show them after a
  shell restart. It is removed on disconnect.
- The plugin makes no network requests of its own; gpauth and gpclient talk to
  your portal.

## Update

```bash
omarchy plugin update fedoraman.globalprotect
```

## Remove

Disconnect the VPN first, then:

```bash
omarchy plugin remove fedoraman.globalprotect
```

Your settings stay in `~/.config/omarchy/shell.json` under the widget entry.

## Upgrading from 1.x

2.0 no longer ships an organisation-specific default portal, and `asGateway`,
`useHip` and `fixOpenssl` now default to off. If your widget entry relied on
the old defaults, set them explicitly (see Settings above), and delete the old
debug log, which 1.x wrote world-readable and could contain your session
cookie: `rm -f /tmp/gp-omarchy-debug.log`.

## Develop

Check a working copy before pushing:

```bash
omarchy plugin validate .
node --test tests/
```

`Model.js` holds the parsing (gpauth result, gpclient log, status probe) as
pure JS so the tests can run it under node.

Files saved under `~/.config/omarchy/plugins/` reload automatically. If a change
does not appear, run `omarchy-shell shell rescanPlugins`.

## IPC

```
omarchy-shell fedoraman.globalprotect open / close / toggle
omarchy-shell fedoraman.globalprotect connect / disconnect / toggleVpn
omarchy-shell fedoraman.globalprotect status        # → disconnected | authenticating | connecting | connected | disconnecting | offline
```

## Notes on the gpservice WebSocket API

The package also ships `gpservice`, which speaks an encrypted WebSocket protocol
(ChaCha20-Poly1305) with a fresh random key per run, handed to the official GUI
on stdin. That key is only recoverable from the running service's memory, so a
third-party Omarchy plugin cannot talk to gpservice directly. Hence this plugin
drives `gpauth` + `gpclient` itself — same auth window, same tunnel, no extra
daemon required.
