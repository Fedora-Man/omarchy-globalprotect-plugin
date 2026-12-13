# Changelog

## 2.1.3 — 2026-12-13

### Fixed
- A sign-in could not be cancelled: the power switch ignored clicks while
  signing in, and the Disconnect button only appears once connected. The
  switch now cancels a pending sign-in, and the panel shows a "Cancel
  sign-in" button while signing in.

### Changed
- After cancelling a browser sign-in, the panel says to close the sign-in
  tab. The tab outlives the cancel; if it still completes, the callback has
  nothing to deliver to.

## 2.1.2 — 2026-12-07

### Fixed
- Disconnecting while the tunnel was still being set up could leave the VPN
  connected and the panel saying so. The disconnect now waits for the
  connection attempt to finish, then takes the tunnel down.
- After a disconnect the panel shows "Disconnected" only once the tunnel is
  confirmed gone. If it is still up, the panel says so.

## 2.1.1 — 2026-12-06

### Fixed
- Qt 6.12 compatibility: palette colors are referenced as `Commons.Color.*`,
  since Qt 6.12's own `Color` type shadows a bare `Color`.

### Added
- `preview.png` screenshot of the panel for the marketplace listing.

## 2.1.0 — 2026-12-06

### Added
- "Sign in with your browser" (`useBrowser`): runs `gpauth --browser default`
  so the SSO page opens in your default browser and password managers such
  as Bitwarden can fill it. Off by default.

## 2.0.1 — 2026-12-06

### Changed
- The HIP wrapper script path is no longer shown in the panel. It is still a
  setting: `omarchy bar set fedoraman.globalprotect hipWrapper <path>`.

## 2.0.0 — 2026-12-06

### Security
- The sign-in result (session cookie) is now written straight to gpclient's
  stdin. 1.x passed it through a `bash -c` command line (readable by every
  user via the process list) and a temp file.
- Removed the always-on debug log at `/tmp/gp-omarchy-debug.log`, which was
  world-readable and contained the session cookie. Delete any old copy.
  Optional `debug` setting logs to the shell log, never secrets.
- gpclient now receives the parsed, re-serialized auth result instead of
  gpauth's raw stdout.

### Fixed
- Connect results were never handled (`connectTimeoutTimer` ReferenceError):
  failed connects now show an error at once instead of after a 2-minute
  spinner, and the signed-in user is shown.
- Interface name was always "tun" (`ip -o addr` has no colon after the name).
- Gateway is now shown, read from gpclient's JSON log.
- Any `tun*` interface (another VPN) no longer counts as GlobalProtect.
- Cancelling during sign-in closes the sign-in window instead of asking for
  the admin password to run `gpclient disconnect`.
- Uptime ticks while the panel is open, and is taken from the gpclient
  process age, so it is right after a shell restart or for terminal sessions.
- pkexec dismissal/denial is reported as such.
- Renamed the service's `state` property to `vpnState` (it shadowed `Item.state`).

### Changed
- **Breaking:** no default portal; `asGateway`, `useHip`, `fixOpenssl` default
  to off. Connect is refused until a portal is set.
- Tunnel starts with `gpclient connect --background`, so it survives shell
  restarts and plugin reloads.
- Status is event-driven via `ip monitor`; the 2-second poll is gone and the
  backup poll defaults to 60s.
- Username and gateway are kept in `$XDG_RUNTIME_DIR/omarchy-globalprotect/`
  (0600, no secrets) so they survive shell restarts.
- Keyboard cursor now reaches Copy IP and every setting.
- Copy IP calls `wl-copy` directly instead of through a shell.
- Empty HIP script path uses gpclient's built-in HIP report.
- Transition pulse respects `omarchy toggle animations`.
- Unit tests for `Model.js` (`node --test tests/`).
