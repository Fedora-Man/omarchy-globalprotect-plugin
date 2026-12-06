// Model helpers for the GlobalProtect plugin.
// Pure JS, no Qt deps, so tests/model.test.mjs can load it under node.

function statusLabel(state) {
  switch (String(state || "")) {
    case "connected": return "Connected";
    case "connecting": return "Connecting…";
    case "disconnecting": return "Disconnecting…";
    case "authenticating": return "Signing in…";
    case "offline": return "Not installed";
    default: return "Disconnected";
  }
}

function humanDuration(totalSecs) {
  var s = Math.max(0, parseInt(String(totalSecs), 10) || 0);
  var h = Math.floor(s / 3600);
  var m = Math.floor((s % 3600) / 60);
  var sec = s % 60;
  if (h > 0) return h + "h " + m + "m";
  if (m > 0) return m + "m " + sec + "s";
  return sec + "s";
}

function elide(text, max) {
  var limit = max || 160;
  var s = String(text || "").replace(/\s+/g, " ").trim();
  return s.length > limit ? s.substring(0, limit - 1) + "…" : s;
}

// ----- status probe -----
//
// Service.qml's probe script prints:
//   gp=<pid of the running gpclient connect, or empty>
//   age=<seconds that process has been running, or empty>
//   <`ip -o -4 addr show dev X` lines for tun*/gpd* interfaces>
//
// `ip -o addr` lines look like
//   "7: tun0    inet 10.1.2.3/32 scope global tun0\       valid_lft forever ..."
// with no colon after the interface name (unlike `ip -o link`).
function parseIpAddrLines(text) {
  var out = [];
  var lines = String(text || "").split("\n");
  for (var i = 0; i < lines.length; i++) {
    var m = lines[i].match(/^\s*\d+:\s+([A-Za-z0-9_.\-]+)\s+inet\s+(\d{1,3}(?:\.\d{1,3}){3})(?:\/\d+)?/);
    if (m) out.push({ name: m[1], ip: m[2] });
  }
  return out;
}

function parseProbe(text) {
  var s = String(text || "");
  var pidMatch = s.match(/^gp=(\d*)\s*$/m);
  var ageMatch = s.match(/^age=(\d*)\s*$/m);
  var pid = pidMatch && pidMatch[1] !== "" ? parseInt(pidMatch[1], 10) : 0;
  var age = ageMatch && ageMatch[1] !== "" ? parseInt(ageMatch[1], 10) : -1;
  var ifaces = parseIpAddrLines(s);
  return {
    running: pid > 0,
    pid: pid,
    ageSecs: pid > 0 ? age : -1,
    interfaces: ifaces,
    ip: ifaces.length > 0 ? ifaces[0].ip : "",
    iface: ifaces.length > 0 ? ifaces[0].name : ""
  };
}

// ----- gpauth result -----
//
// gpauth prints a JSON SamlAuthResult on stdout:
//   {"Success": {"username": ..., "preloginCookie": ..., "portalUserauthcookie": ...}}
// or {"Failure": "reason"} (older builds may use lowercase keys, and the data
// fields may appear snake_case). The payload can be compact or pretty-printed
// with log lines before/after it, so extract the outermost balanced JSON object
// rather than assuming the whole stdout is JSON.
function extractJsonCandidate(text, filterFn, startFrom) {
  var s = String(text || "");
  for (var i = startFrom || 0; i < s.length; i++) {
    if (s[i] !== "{") continue;
    var depth = 0, inStr = false, esc = false;
    for (var j = i; j < s.length; j++) {
      var ch = s[j];
      if (inStr) {
        if (esc) esc = false;
        else if (ch === "\\") esc = true;
        else if (ch === '"') inStr = false;
        continue;
      }
      if (ch === '"') inStr = true;
      else if (ch === "{") depth++;
      else if (ch === "}") {
        depth--;
        if (depth === 0) {
          var candidate = s.substring(i, j + 1);
          try {
            var value = JSON.parse(candidate);
            if (!filterFn || filterFn(value)) return { value: value, nextFrom: i + 1 };
          } catch (e) { /* not JSON-shaped; keep scanning */ }
          break;
        }
      }
    }
  }
  return null;
}

function looksLikeAuthResult(value) {
  if (!value || typeof value !== "object") return false;
  if (value.success || value.Success || value.failure || value.Failure) return true;
  return value.username !== undefined || value.un !== undefined;
}

// Returns { ok, error } or { ok, username, payload } where payload is the
// clean, re-serialized auth result to hand to `gpclient --cookie-on-stdin`
// (never the raw stdout, which may carry log lines around the JSON).
function parseAuthResult(raw) {
  var text = String(raw || "").trim();
  if (text === "") return { ok: false, error: "No sign-in data received" };

  var parsed = null;
  var from = 0;
  while (parsed === null && from < text.length) {
    var hit = extractJsonCandidate(text, looksLikeAuthResult, from);
    if (hit === null) break;
    parsed = hit.value;
    from = hit.nextFrom;
  }
  if (parsed === null) return { ok: false, error: "Unreadable sign-in result" };

  var data = parsed.success || parsed.Success || null;
  if (!data) {
    if (parsed.failure || parsed.Failure)
      return { ok: false, error: elide(parsed.failure || parsed.Failure) };
    // Bare {username, ...} object without the Success wrapper.
    if (parsed.username !== undefined || parsed.un !== undefined) data = parsed;
    else return { ok: false, error: "Sign-in failed or was cancelled" };
  }

  var cookie = data.preloginCookie || data.prelogin_cookie || data.portalUserauthcookie || data.portal_userauthcookie || "";
  var username = data.username || data.un || "";
  if (String(cookie).length < 5) return { ok: false, error: "Sign-in returned no session cookie" };

  return { ok: true, username: elide(username, 80), payload: JSON.stringify(parsed) };
}

// ----- gpclient output -----
//
// gpclient runs with `--log-format json`: one JSON object per line, in the
// tracing-subscriber shape {"level":"INFO","fields":{"message":"..."},...}.
// Non-JSON lines (interactive prompts, older builds) are read as plain text.
// Returns { gateway, error } with both elided; empty when not found.
function parseGpclientLog(text) {
  var lines = String(text || "").split("\n");
  var gateway = "";
  var error = "";
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i].trim();
    if (line === "") continue;
    var level = "";
    var message = line;
    var fields = null;
    if (line[0] === "{") {
      try {
        var obj = JSON.parse(line);
        level = String(obj.level || "").toUpperCase();
        fields = obj.fields || null;
        message = String((fields && fields.message) || obj.message || obj.msg || "");
        if (fields && typeof fields.gateway === "string" && fields.gateway !== "") gateway = fields.gateway;
      } catch (e) { /* plain text */ }
    } else {
      var lm = line.match(/\b(ERROR|WARN|INFO|DEBUG|TRACE)\b/);
      if (lm) level = lm[1];
    }
    var gm = message.match(/gateway[^:]{0,40}:\s*([A-Za-z0-9][A-Za-z0-9.\-_:()\s]{0,80}?)\s*(?:,|$)/i);
    if (gm && !/^https?$/i.test(gm[1])) gateway = gm[1];
    if (level === "ERROR" && message !== "") error = message;
  }
  return { gateway: elide(gateway, 80), error: elide(error) };
}

// pkexec's own exit codes, before gpclient ever runs.
function pkexecError(exitCode) {
  if (exitCode === 126) return "Administrator authorization was dismissed";
  if (exitCode === 127) return "Not authorized to run gpclient";
  return "";
}
