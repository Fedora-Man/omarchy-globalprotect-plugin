import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import "Model.js" as Model

// GlobalProtect client service.
//
// This plugin talks to GlobalProtect via the package's CLIs:
//   - gpauth <portal>  → interactive SAML window, prints a JSON SamlAuthResult
//   - pkexec gpclient connect --background --cookie-on-stdin
//                       → signs in to the gateway, brings the tunnel up, and
//                         exits; the tunnel keeps running on its own, so a
//                         shell reload or plugin save never drops the VPN
//   - pkexec gpclient disconnect → tears the tunnel down
//
// The auth result travels over the connect process's stdin: never argv, never
// a temp file, never a log.
//
// State is read from the system, not from our own processes, so a session
// started with gpclient in a terminal is reflected too: gpclient's PID lock
// file (or, if unreadable, a running `gpclient … connect`) says GlobalProtect
// is up, and its tun interface supplies the address. `ip monitor` wakes the
// probe when links or addresses change, with a slow poll as a backstop.
//
// The shell creates exactly one instance of this service (manifest "service"
// entry point). Every bar copy of the widget (one per monitor) binds to it.
Item {
  id: root

  readonly property string pluginId: "fedoraman.globalprotect"
  readonly property string lockFile: "/var/run/gpclient.lock"

  // Injected by the shell: a scoped facade (summon/hide/toggle, ...).
  property var shell: null

  // Pushed in by the bar widget from its shell.json entry; defaults apply
  // until a widget is on the bar.
  property var settings: ({})

  IpcHandler {
    target: root.pluginId
    function open(): void { if (root.shell) root.shell.summon(root.pluginId, "") }
    function close(): void { if (root.shell) root.shell.hide(root.pluginId) }
    function show(): void { if (root.shell) root.shell.summon(root.pluginId, "") }
    function hide(): void { if (root.shell) root.shell.hide(root.pluginId) }
    function toggle(): void { if (root.shell) root.shell.toggle(root.pluginId, "") }
    function refresh(): string { root.refresh(); return "ok" }
    function connect(): string { return root.connect() ? "ok" : (root.lastError || root.vpnState) }
    function disconnect(): string { root.disconnect(); return "ok" }
    function toggleVpn(): string { root.toggle(); return "ok" }
    function status(): string { return root.vpnState }
  }

  // ----- settings -----
  readonly property string portal: stringSetting("portal", "").trim()
  readonly property bool asGateway: boolSetting("asGateway", false)
  readonly property bool useHip: boolSetting("useHip", false)
  readonly property string hipWrapper: stringSetting("hipWrapper", "/usr/lib/openconnect/hipreport.sh").trim()
  readonly property bool fixOpenssl: boolSetting("fixOpenssl", false)
  // Sign in in the default web browser (password managers work there)
  // instead of gpauth's built-in window. The portal hands the result back
  // through the globalprotectcallback:// link the package registers.
  readonly property bool useBrowser: boolSetting("useBrowser", false)
  readonly property int refreshIntervalSec: intSetting("refreshIntervalSec", 60, 5, 3600)
  readonly property bool debugLog: boolSetting("debug", false)

  // ----- status -----
  // vpnState: "offline" | "disconnected" | "authenticating" | "connecting" | "connected" | "disconnecting"
  // (not `state`: every Item already has one.)
  property string vpnState: "offline"
  property bool installed: false
  property string lastError: ""
  property string actionStatus: ""

  // Tunnel details when connected
  property string connectedIp: ""
  property string connectedInterface: ""
  property string gatewayServer: ""
  property double connectedAtMs: 0
  property string connectedUsername: ""

  readonly property bool busy: authProcess.running || connectProcess.running || disconnectProcess.running
  readonly property bool active: vpnState === "connected"
  readonly property bool transitional: vpnState === "connecting" || vpnState === "authenticating" || vpnState === "disconnecting"
  readonly property bool portalMissing: portal === ""

  readonly property string runtimeDir: Quickshell.env("XDG_RUNTIME_DIR") || ""
  readonly property string sessionFile: runtimeDir !== "" ? runtimeDir + "/omarchy-globalprotect/session.json" : ""

  property bool _authCancelled: false
  // Disconnect pressed while `gpclient connect` is still running: it runs as
  // root and can't be killed from here, so the disconnect waits for it.
  property bool _disconnectAfterConnect: false
  // When the last disconnect returned; a probe started before then can't
  // say whether the tunnel went down.
  property double _disconnectDoneMs: 0
  property string _pendingUsername: ""
  property bool _sessionLoaded: false

  // ----- setting helpers -----
  function setting(name, fallback) {
    var value = settings ? settings[name] : undefined
    return value === undefined || value === null ? fallback : value
  }
  function stringSetting(name, fallback) { return String(setting(name, fallback)) }
  function boolSetting(name, fallback) {
    var v = setting(name, fallback)
    return v === true || v === "true" || v === 1
  }
  function intSetting(name, fallback, min, max) {
    var n = parseInt(String(setting(name, fallback)), 10)
    if (!isFinite(n)) n = fallback
    return Math.max(min, Math.min(max, n))
  }

  // Never pass secrets here.
  function debug(msg) {
    if (debugLog) console.log("[globalprotect] " + String(msg))
  }

  // ----- public API -----
  function refresh() {
    if (!installed) {
      if (!whichProcess.running) whichProcess.running = true
      return
    }
    probeDebounce.restart()
  }

  function toggle() {
    if (!installed) return
    if (active || transitional) disconnect()
    else connect()
  }

  function connect() {
    if (!installed || busy || active || transitional) return false
    if (portalMissing) {
      lastError = "Set a portal server first"
      if (shell) shell.summon(pluginId, "")
      return false
    }
    _authCancelled = false
    _pendingUsername = ""
    vpnState = "authenticating"
    actionStatus = useBrowser ? "Finish signing in in your browser…" : "Opening sign-in window…"
    lastError = ""
    authProcess.command = authCommand()
    authProcess.running = true
    return true
  }

  function disconnect() {
    if (!installed) return
    // Still in the sign-in window: just close it, no root needed.
    if (authProcess.running) {
      _authCancelled = true
      authProcess.running = false
      return
    }
    if (disconnectProcess.running || _disconnectAfterConnect) return
    if (vpnState === "disconnected" || vpnState === "offline") return
    vpnState = "disconnecting"
    lastError = ""
    // The connect's result must not land after this disconnect and report
    // the VPN as connected: queue the disconnect behind it instead.
    if (connectProcess.running) {
      _disconnectAfterConnect = true
      connectWatchdog.stop()
      actionStatus = "Disconnecting once the connection attempt ends…"
      return
    }
    startDisconnect()
  }

  function startDisconnect() {
    vpnState = "disconnecting"
    actionStatus = "Disconnecting…"
    disconnectProcess.command = ["pkexec", "gpclient", "disconnect", "--wait", "15"]
    disconnectProcess.running = true
  }

  function authCommand() {
    var cmd = ["gpauth"]
    if (asGateway) cmd.push("--gateway")
    if (fixOpenssl) cmd.push("--fix-openssl")
    if (useBrowser) cmd.push("--browser", "default")
    cmd.push(portal)
    return cmd
  }

  function connectCommand() {
    var cmd = ["pkexec", "gpclient"]
    if (fixOpenssl) cmd.push("--fix-openssl")
    cmd.push("--log-format", "json")
    cmd.push("connect", "--background", "--cookie-on-stdin")
    if (asGateway) cmd.push("--as-gateway")
    if (useHip) cmd.push(hipWrapper !== "" ? "--hip=" + hipWrapper : "--hip")
    cmd.push(portal)
    return cmd
  }

  function clearDetails() {
    connectedIp = ""
    connectedInterface = ""
    gatewayServer = ""
    connectedUsername = ""
    connectedAtMs = 0
  }

  // ----- process results -----
  function handleAuthFinished(exitCode, out, err) {
    debug("gpauth exit=" + exitCode + " stdoutLen=" + out.length)
    if (_authCancelled) {
      _authCancelled = false
      vpnState = "disconnected"
      // The browser tab outlives gpauth: if the sign-in there still
      // completes, its callback finds nothing waiting and xdg-open dumps
      // the raw globalprotectcallback: URL into a fallback browser.
      actionStatus = useBrowser ? "Sign-in cancelled — close the sign-in tab in your browser" : ""
      lastError = ""
      return
    }
    var parsed = Model.parseAuthResult(out)
    if (!parsed.ok) {
      vpnState = "disconnected"
      actionStatus = ""
      lastError = exitCode !== 0 && out.trim() === ""
          ? (Model.elide(err) || "Sign-in failed (gpauth exit " + exitCode + ")")
          : parsed.error
      return
    }
    _pendingUsername = parsed.username
    vpnState = "connecting"
    actionStatus = "Establishing VPN tunnel…"
    connectProcess.payload = parsed.payload
    connectProcess.command = connectCommand()
    connectProcess.running = true
    connectWatchdog.restart()
  }

  function handleConnectFinished(exitCode, log) {
    connectWatchdog.stop()
    var info = Model.parseGpclientLog(log)
    debug("connect exit=" + exitCode + " gateway=" + info.gateway)
    if (_disconnectAfterConnect) {
      _disconnectAfterConnect = false
      _pendingUsername = ""
      // Exit 0 means a tunnel came up: take it down before reporting
      // anything. Otherwise nothing was started (or polkit was dismissed),
      // and another prompt would only be in the way; the probe has the
      // final word either way.
      if (exitCode === 0) {
        startDisconnect()
      } else {
        vpnState = "disconnected"
        actionStatus = ""
        probeDebounce.restart()
      }
      return
    }
    if (exitCode !== 0) {
      vpnState = "disconnected"
      actionStatus = ""
      lastError = Model.pkexecError(exitCode) || info.error || ("VPN tunnel failed to establish (exit " + exitCode + ")")
      _pendingUsername = ""
      probeDebounce.restart()
      return
    }
    // --background: exit 0 means signed in and the tunnel is up.
    connectedUsername = _pendingUsername
    gatewayServer = info.gateway
    _pendingUsername = ""
    saveSession()
    actionStatus = ""
    vpnState = "connected"
    if (connectedAtMs === 0) connectedAtMs = Date.now()
    probeDebounce.restart()
  }

  function handleDisconnectFinished(exitCode) {
    actionStatus = ""
    _disconnectDoneMs = Date.now()
    if (exitCode !== 0) {
      lastError = Model.pkexecError(exitCode) || "Disconnect failed (exit " + exitCode + ")"
      // Let the probe decide what is really up.
      vpnState = "disconnected"
    } else {
      // Stay "disconnecting" until the probe confirms the tunnel is gone.
      clearDetails()
      clearSession()
    }
    probeDebounce.restart()
  }

  function handleProbe(exitCode, text) {
    if (exitCode !== 0) return
    var p = Model.parseProbe(text)
    if (vpnState === "disconnecting" && !busy && statusProcess.startedMs < _disconnectDoneMs) {
      probeDebounce.restart()
      return
    }
    if (p.running && p.ip !== "") {
      connectedIp = p.ip
      connectedInterface = p.iface
      if (p.ageSecs >= 0) connectedAtMs = Date.now() - p.ageSecs * 1000
      else if (connectedAtMs === 0) connectedAtMs = Date.now()
      // The auth/connect flow owns its own transitions; a disconnect in
      // flight must not be overridden by a tunnel that is still going away.
      if (vpnState === "disconnecting" && !busy) {
        // gpclient disconnect returned but the tunnel is still there.
        vpnState = "connected"
        actionStatus = ""
        lastError = "The VPN is still up after disconnecting"
      } else if (vpnState !== "connected" && vpnState !== "authenticating" && vpnState !== "disconnecting") {
        vpnState = "connected"
        actionStatus = ""
        lastError = ""
        connectWatchdog.stop()
      }
      if (connectedUsername === "" && !_sessionLoaded) loadSession()
    } else if (p.running) {
      // gpclient is running but no tunnel address yet: a connect started in a
      // terminal, or a reconnect after a network change.
      if (!transitional || (vpnState === "disconnecting" && !busy)) {
        vpnState = "connecting"
        connectedIp = ""
      }
    } else if (!busy) {
      if (vpnState === "connected") clearSession()
      vpnState = "disconnected"
      actionStatus = ""
      clearDetails()
      _sessionLoaded = false
    }
  }

  // ----- session details (username/gateway) across shell reloads -----
  // No secrets: just what the panel shows. 0600 under $XDG_RUNTIME_DIR.
  function saveSession() {
    if (sessionFile === "") return
    sessionWriter.payload = JSON.stringify({ portal: portal, username: connectedUsername, gateway: gatewayServer })
    sessionWriter.command = ["sh", "-c", "umask 077 && mkdir -p \"$(dirname \"$1\")\" && cat > \"$1\"", "sh", sessionFile]
    sessionWriter.running = true
  }
  function clearSession() {
    if (sessionFile === "") return
    Quickshell.execDetached(["rm", "-f", sessionFile])
  }
  function loadSession() {
    if (sessionFile === "" || sessionReader.running) return
    _sessionLoaded = true
    sessionReader.command = ["cat", sessionFile]
    sessionReader.running = true
  }
  function applySession(text) {
    try {
      var s = JSON.parse(String(text || ""))
      if (connectedUsername === "" && typeof s.username === "string") connectedUsername = Model.elide(s.username, 80)
      if (gatewayServer === "" && typeof s.gateway === "string") gatewayServer = Model.elide(s.gateway, 80)
    } catch (e) { /* missing or stale file */ }
  }

  // ----- processes -----

  Process {
    id: whichProcess
    running: true
    command: ["sh", "-c", "command -v gpclient >/dev/null && command -v gpauth >/dev/null"]
    onExited: function(exitCode) {
      root.installed = exitCode === 0
      if (root.installed) {
        root.vpnState = "disconnected"
        root.startStatusProbe()
      } else {
        root.vpnState = "offline"
      }
    }
  }

  // Probe: gpclient's PID from its lock file (or pgrep when the lock is not
  // readable), how long it has run, and IPv4 addresses on tun*/gpd* links.
  Process {
    id: statusProcess
    property double startedMs: 0
    stdout: StdioCollector { id: statusStdout; waitForEnd: true }
    onExited: function(exitCode) { root.handleProbe(exitCode, String(statusStdout.text || "")) }
  }

  readonly property string probeScript:
      "pid=''; " +
      "if [ -r \"$1\" ]; then p=$(tr -dc 0-9 < \"$1\"); " +
      "  if [ -n \"$p\" ] && [ -d \"/proc/$p\" ]; then pid=$p; fi; fi; " +
      "[ -z \"$pid\" ] && pid=$(pgrep -o -f 'gpclient( [^ ]+)* connect( |$)'); " +
      "echo \"gp=$pid\"; " +
      "if [ -n \"$pid\" ]; then echo \"age=$(ps -o etimes= -p \"$pid\" | tr -dc 0-9)\"; fi; " +
      "for i in $(ip -o link show | awk -F': ' '{print $2}' | cut -d@ -f1 | grep -E '^(tun|gpd)[0-9]+$'); do " +
      "  ip -o -4 addr show dev \"$i\" 2>/dev/null; done; " +
      "exit 0"

  function startStatusProbe() {
    if (!installed || statusProcess.running) return
    statusProcess.command = ["sh", "-c", probeScript, "sh", lockFile]
    statusProcess.startedMs = Date.now()
    statusProcess.running = true
  }

  Process {
    id: authProcess
    stdout: StdioCollector { id: authStdout; waitForEnd: true }
    stderr: StdioCollector { id: authStderr; waitForEnd: true }
    onExited: function(exitCode) {
      root.handleAuthFinished(exitCode, String(authStdout.text || ""), String(authStderr.text || ""))
    }
  }

  // The auth result goes in over stdin as soon as the process starts, then
  // stdin is closed so gpclient sees EOF.
  Process {
    id: connectProcess
    property string payload: ""
    stdinEnabled: true
    stdout: StdioCollector { id: connectStdout; waitForEnd: true }
    stderr: StdioCollector { id: connectStderr; waitForEnd: true }
    onStarted: {
      write(payload + "\n")
      payload = ""
      stdinEnabled = false
    }
    onExited: function(exitCode) {
      connectProcess.payload = ""
      connectProcess.stdinEnabled = true
      root.handleConnectFinished(exitCode, String(connectStdout.text || "") + "\n" + String(connectStderr.text || ""))
    }
  }

  Process {
    id: disconnectProcess
    onExited: function(exitCode) { root.handleDisconnectFinished(exitCode) }
  }

  Process {
    id: sessionWriter
    property string payload: ""
    stdinEnabled: true
    onStarted: {
      write(payload)
      payload = ""
      stdinEnabled = false
    }
    onExited: sessionWriter.stdinEnabled = true
  }

  Process {
    id: sessionReader
    stdout: StdioCollector { id: sessionStdout; waitForEnd: true }
    onExited: function(exitCode) { if (exitCode === 0) root.applySession(sessionStdout.text) }
  }

  // Event-driven status: any link/address change triggers a (debounced) probe.
  // Restarted if it ever exits.
  Process {
    id: linkMonitor
    running: root.installed
    command: ["ip", "monitor", "link", "address"]
    stdout: SplitParser { onRead: function(line) { probeDebounce.restart() } }
    onExited: if (root.installed) monitorRestart.restart()
  }

  Timer {
    id: monitorRestart
    interval: 5000
    onTriggered: if (root.installed && !linkMonitor.running) linkMonitor.running = true
  }

  Timer {
    id: probeDebounce
    interval: 300
    onTriggered: root.startStatusProbe()
  }

  // Backstop poll, in case an event is missed (e.g. lock file changes with no
  // link change).
  Timer {
    interval: root.refreshIntervalSec * 1000
    repeat: true
    running: root.installed
    onTriggered: root.startStatusProbe()
  }

  // The connect process normally finishes well within this (it includes the
  // polkit prompt); if it hasn't, report it rather than spin forever.
  Timer {
    id: connectWatchdog
    interval: 180000
    onTriggered: {
      if (root.vpnState === "connecting") {
        root.vpnState = "disconnected"
        root.actionStatus = ""
        root.lastError = "Connection did not establish in time"
        root.startStatusProbe()
      }
    }
  }

  Component.onDestruction: {
    if (authProcess.running) authProcess.running = false
    if (linkMonitor.running) linkMonitor.running = false
  }
}
