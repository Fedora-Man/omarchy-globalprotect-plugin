// Run with: node --test tests/
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import vm from "node:vm";

const M = {};
vm.runInNewContext(readFileSync(new URL("../Model.js", import.meta.url), "utf8"), M);

test("parseIpAddrLines reads `ip -o addr` (no colon after the name)", () => {
  const text = "7: tun0    inet 10.1.2.3/32 scope global tun0\\       valid_lft forever preferred_lft forever\n";
  assert.deepEqual(JSON.parse(JSON.stringify(M.parseIpAddrLines(text))), [{ name: "tun0", ip: "10.1.2.3" }]);
});

test("parseProbe: connected", () => {
  const p = M.parseProbe("gp=4242\nage=125\n7: tun0    inet 10.1.2.3/32 scope global tun0\\ valid_lft forever\n");
  assert.equal(p.running, true);
  assert.equal(p.pid, 4242);
  assert.equal(p.ageSecs, 125);
  assert.equal(p.ip, "10.1.2.3");
  assert.equal(p.iface, "tun0");
});

test("parseProbe: gpclient running, no tunnel yet", () => {
  const p = M.parseProbe("gp=99\nage=\n");
  assert.equal(p.running, true);
  assert.equal(p.ageSecs, -1);
  assert.equal(p.ip, "");
});

test("parseProbe: another VPN's tun without gpclient is not GlobalProtect", () => {
  const p = M.parseProbe("gp=\n5: tun0    inet 10.8.0.2/24 scope global tun0\n");
  assert.equal(p.running, false);
});

test("parseAuthResult: Success with log lines around it re-serializes clean JSON", () => {
  const raw = 'INFO starting\n{"Success":{"username":"alice","preloginCookie":"abcdef123"}}\nINFO done\n';
  const r = M.parseAuthResult(raw);
  assert.equal(r.ok, true);
  assert.equal(r.username, "alice");
  assert.deepEqual(JSON.parse(r.payload), { Success: { username: "alice", preloginCookie: "abcdef123" } });
  assert.ok(!r.payload.includes("INFO"));
});

test("parseAuthResult: pretty-printed, snake_case", () => {
  const raw = '{\n  "success": {\n    "username": "bob",\n    "portal_userauthcookie": "xyz12345"\n  }\n}';
  const r = M.parseAuthResult(raw);
  assert.equal(r.ok, true);
  assert.equal(r.username, "bob");
});

test("parseAuthResult: Failure", () => {
  const r = M.parseAuthResult('{"Failure":"User cancelled"}');
  assert.equal(r.ok, false);
  assert.equal(r.error, "User cancelled");
});

test("parseAuthResult: empty / garbage / no cookie", () => {
  assert.equal(M.parseAuthResult("").ok, false);
  assert.equal(M.parseAuthResult("not json {").ok, false);
  assert.equal(M.parseAuthResult('{"Success":{"username":"a"}}').ok, false);
});

test("parseGpclientLog: JSON lines give gateway and last error", () => {
  const log = [
    '{"level":"INFO","fields":{"message":"Connecting to gateway: GW-East (gw1.example.com)"}}',
    '{"level":"ERROR","fields":{"message":"first"}}',
    '{"level":"ERROR","fields":{"message":"Gateway login failed"}}',
  ].join("\n");
  const r = M.parseGpclientLog(log);
  assert.equal(r.gateway, "GW-East (gw1.example.com)");
  assert.equal(r.error, "Gateway login failed");
});

test("parseGpclientLog: gateway field and plain text fallback", () => {
  assert.equal(M.parseGpclientLog('{"level":"INFO","fields":{"message":"x","gateway":"gw2"}}').gateway, "gw2");
  assert.equal(M.parseGpclientLog("2026-01-01 ERROR something broke").error, "2026-01-01 ERROR something broke");
  assert.deepEqual(JSON.parse(JSON.stringify(M.parseGpclientLog(""))), { gateway: "", error: "" });
});

test("pkexecError", () => {
  assert.match(M.pkexecError(126), /dismissed/);
  assert.match(M.pkexecError(127), /Not authorized/);
  assert.equal(M.pkexecError(1), "");
});

test("humanDuration and statusLabel", () => {
  assert.equal(M.humanDuration(3725), "1h 2m");
  assert.equal(M.humanDuration(65), "1m 5s");
  assert.equal(M.statusLabel("authenticating"), "Signing in…");
  assert.equal(M.statusLabel("weird"), "Disconnected");
});
