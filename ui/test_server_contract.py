#!/usr/bin/env python3
"""
Contract tests for ui/server.py: what the server sends the privileged helper,
whether the sudoers whitelist in install-ui.sh allows it, and the shapes the
page reads back.

Covered:
  * every helper call the server makes matches a sudoers line byte for byte,
    every whitelisted subcommand exists in the helper's dispatch, env_keep
    covers every TN_* variable the server sets, and install-ui.sh runs its
    steps in the order that installs the whitelist last;
  * the setup environment (_setup_env) and its 400s;
  * the public RPC enable call: its four argv shapes and its 400s;
  * the action streams: one `done`, then `closed`, stray output as `log`
    events, a made-up `done` when the script sends none, a client that goes
    away mid-stream;
  * _parse_json_tail, the hostname rule, physical_cores, and the operator-only
    fields of /api/nodes;
  * the setup preflight's hardware tiers per network (?network=) and their
    RAM and disk floors.

No network, no sudo, no node: run() and subprocess.Popen are replaced by
recorders, and temp files go to a per-test directory. Python 3.10 or later
with Flask (ui/requirements.txt):

    python3 -m unittest discover -s ui -p 'test_*.py'
"""

import fnmatch
import json
import os
import re
import subprocess
import sys
import tempfile
import types
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import server  # noqa: E402
from test_support import local_client  # noqa: E402

local_client(server)

REPO = os.path.dirname(HERE)
SERVER_PY = os.path.join(HERE, "server.py")
INSTALLER = os.path.join(HERE, "install-ui.sh")
HELPER_SH = os.path.join(HERE, "telcoin-ui-helper.sh")
HELPER_PATH = "/usr/local/sbin/telcoin-ui-helper"

# The node subcommands and the arguments each takes once the role is gone
# (A.1). The server must send exactly this many, not counting the trailing
# allow-quorum-risk of the calls that stop or restart the node (OVERRIDABLE).
NODE_SUBCOMMAND_ARITY = {
    "service": 1,
    "tracing-enable": 0, "tracing-disable": 0, "update-check": 0,
    "update-prepare": 1, "update-apply": 0, "update-discard": 0,
    "restart-count": 0, "log-clear": 0, "config-set": 2, "set-hostname": 1,
    "addons-status": 0, "meta-cat": 0, "setup-keygen": 0, "setup-finalize": 0,
}

OVERRIDABLE = {"service", "tracing-enable", "tracing-disable", "set-hostname"}

DONE_OK = json.dumps({"event": "done", "ok": True, "msg": "finished"})

# The real run(), before any test replaces it (test_public_readonly.py uses it
# to prove a public request never reaches sudo).
REAL_RUN = server.run


def read(path):
    with open(path, "r", encoding="utf-8") as f:
        return f.read()


# ---------------------------------------------------------------------------
# install-ui.sh and telcoin-ui-helper.sh, parsed
# ---------------------------------------------------------------------------

def sudoers_text():
    """The sudoers heredoc install-ui.sh writes, as text."""
    m = re.search(r'cat > "\$\{SUDOERS_TMP\}" <<EOF\n(.*?)\nEOF\n', read(INSTALLER), re.S)
    if not m:
        raise AssertionError("sudoers heredoc not found in install-ui.sh")
    return m.group(1)


def split_transitional(text):
    """(text without the TRANSITIONAL block, the block). The block keeps the old
    observer|validator lines for servers before 1.9.0 and is removed in UI-4,
    so this server must not need any line in it."""
    m = re.search(r"^# TRANSITIONAL\b.*?^# END TRANSITIONAL$", text, re.S | re.M)
    if not m:
        return text, ""
    return text[:m.start()] + text[m.end():], m.group(0)


_HELPER_LINE_RE = re.compile(
    r"^\$\{SVC_USER\} ALL=\(root\) NOPASSWD: " + re.escape(HELPER_PATH) + r" (.+)$", re.M)


def helper_rules(text):
    """The argument patterns of the helper lines in a sudoers text, such as
    'update-check' or 'config-set *', including the commands of the TN_SETUP
    alias when the text grants it."""
    rules = [r.rstrip() for r in _HELPER_LINE_RE.findall(text)]
    if re.search(r"^\$\{SVC_USER\} ALL=\(root\) NOPASSWD: TN_SETUP$", text, re.M):
        m = re.search(r"^Cmnd_Alias TN_SETUP = (.+)$", text, re.M)
        if not m:
            raise AssertionError("TN_SETUP is granted but not defined")
        for cmd in m.group(1).split(","):
            cmd = cmd.strip()
            assert cmd.startswith(HELPER_PATH + " "), cmd
            rules.append(cmd[len(HELPER_PATH) + 1:])
    return rules


def env_keep_vars():
    m = re.search(r'^Defaults!TN_SETUP env_keep \+= "([^"]*)"$', sudoers_text(), re.M)
    if not m:
        raise AssertionError("env_keep line for TN_SETUP not found")
    return set(m.group(1).split())


def sudo_allows(argv, rules):
    """True when sudo would run argv under one of `rules`. A rule without
    wildcards allows exactly those arguments; with `*` it allows any match,
    spaces included (sudoers matches the arguments joined by spaces)."""
    if argv[:3] != ["sudo", "-n", HELPER_PATH] or len(argv) < 4:
        return False
    args = " ".join(argv[3:])
    for rule in rules:
        if any(ch in rule for ch in "*?["):
            if fnmatch.fnmatchcase(args, rule):
                return True
        elif args == rule:
            return True
    return False


def helper_dispatch():
    """Subcommand names in the `case "$sub" in` block of the helper's main()."""
    text = read(HELPER_SH)
    m = re.search(r'^main\(\) \{.*?case "\$sub" in\n(.*?)^\s*esac', text, re.S | re.M)
    if not m:
        raise AssertionError("dispatch case not found in telcoin-ui-helper.sh")
    return set(re.findall(r"^\s*([a-z][a-z-]*)\)", m.group(1), re.M))


def server_subcommands():
    """Every helper subcommand named in server.py's source."""
    return set(re.findall(r'\bHELPER,\s*"([a-z][a-z-]*)"', read(SERVER_PY)))


# ---------------------------------------------------------------------------
# Fakes
# ---------------------------------------------------------------------------

class FakeStdout:
    def __init__(self, lines):
        self._lines = [ln if ln.endswith("\n") else ln + "\n" for ln in lines]
        self.closed = False

    def readline(self):
        return self._lines.pop(0) if self._lines else ""

    def close(self):
        self.closed = True


class FakeStdin:
    """Records what the server writes to a child's stdin."""

    def __init__(self):
        self.data = ""
        self.closed = False

    def write(self, text):
        self.data += text
        return len(text)

    def close(self):
        self.closed = True


class FakePopen:
    """A finished (or hanging) child: canned stdout lines, an exit code, and
    stderr text written to the file the server passes, as a real child would."""

    def __init__(self, argv, stderr, env, kwargs, lines=(), rc=0, stderr_text="",
                 hang=False, start_error=None):
        if start_error is not None:
            raise start_error
        self.args = list(argv)
        self.env = env
        self.kwargs = kwargs
        self.stdout = FakeStdout(list(lines))
        self.returncode = None
        self.terminated = False
        self._rc = rc
        self._hang = hang
        if stderr_text:
            stderr.write(stderr_text)
            stderr.flush()

    def poll(self):
        return self.returncode

    def wait(self, timeout=None):
        if self.returncode is None:
            if self._hang:
                raise subprocess.TimeoutExpired(self.args, timeout)
            self.returncode = self._rc
        return self.returncode

    def terminate(self):
        self.terminated = True
        self.returncode = -15

    def kill(self):
        self.returncode = -9


def scripts_nodes(slot="observer", **extra):
    """detect_nodes() output with one scripts-managed node in `slot`."""
    empty = {"mode": None, "status": "not installed", "container": None,
             "image": None, "rpc_port": None, "node_info_path": None}
    out = {t: dict(empty) for t in server.NODE_TYPES}
    out[slot] = dict(empty, mode="scripts", status="active", rpc_port=8545, **extra)
    return out


def external_nodes(slot="observer"):
    out = scripts_nodes(slot)
    out[slot].update(mode="external", container="tn-ext", image="adiri:v0.15.0-adiri",
                     inspect={"State": {"Running": True}})
    return out


# Helper replies by subcommand: (rc, stdout, stderr).
HELPER_REPLIES = {
    "helper-version": (0, "3", ""),
    "meta-cat": (0, "NODE_TYPE=observer\nDATA_DIR=/var/lib/telcoin\n"
                    "PUBLIC_RPC_DOMAIN=node7.example.com\n", ""),
    "caddy-status": (0, json.dumps({"installed": True, "running": True, "enabled": True,
                                    "domain": "dashboard.example.com",
                                    "username": "admin"}), ""),
    "rpc-status": (0, json.dumps({"installed": True, "running": True, "enabled": True,
                                  "domain": "node7.example.com"}), ""),
    "caddy-dns-check": (0, json.dumps({"propagated": True}), ""),
    "rpc-dns-check": (0, json.dumps({"propagated": True}), ""),
    "firewall-status": (0, json.dumps({"installed": True, "active": True}), ""),
    "firewall-port": (0, json.dumps({"ok": True}), ""),
    "firewall-enable": (0, json.dumps({"event": "done", "ok": True, "action": "enable",
                                       "active": True, "msg": "ufw enabled"}), ""),
    "update-check": (0, json.dumps({"current_ref": "v0.14.0-adiri",
                                    "latest_ref": "v0.15.0-adiri"}), ""),
    "update-discard": (0, "", ""),
    "addons-status": (0, json.dumps({"network": "testnet"}), ""),
    "restart-count": (0, "3", ""),
    "log-clear": (0, "ok", ""),
    "set-hostname": (0, "ok", ""),
    "set-logrotate": (0, "ok", ""),
    "clear-rotated": (0, "removed 2", ""),
    "internal-ip": (0, "10.0.0.5", ""),
    "docker-detect": (0, "tn-ext", ""),
    "docker-status": (0, json.dumps([{"Config": {"Cmd": [], "Image": "adiri:v1"},
                                      "State": {"Running": True}}]), ""),
    "docker-stats": (0, "1.5%\t1GiB / 2GiB\t1kB / 2kB\t0B / 0B", ""),
    "docker-log-size": (0, "123", ""),
    "docker-node-info": (0, "node_type: observer\n", ""),
    "docker-logs": (0, "line one\nline two", ""),
    "docker-logs-full": (0, "line one\nline two", ""),
    "jaeger-status": (0, "running", ""),
    "jaeger-start": (0, "", ""),
    "jaeger-stop": (0, "", ""),
    "tracing-enable": (0, "", ""),
    "tracing-disable": (0, "", ""),
    "node-env-cat": (0, "PRIMARY_LISTENER_MULTIADDR=/ip4/10.0.0.5/udp/49590/quic-v1\n", ""),
    "journal-tail": (0, "journal one\njournal two", ""),
    "quorum-check": (0, json.dumps({"available": True, "rc": 0, "detail": ""}), ""),
    "host-audit": (1, "\x1b[33m  [WARN]\x1b[0m No Telcoin node detected on this server\n"
                      "ok    systemd 255 (encrypted credentials supported)\n"
                      "warn  BLS passphrase: plaintext root-only file; encrypt it with "
                      "edit-config.sh --migrate-credential\n"
                      "info  no usable TPM2 (credentials rest on the host key)\n", ""),
}


class ServerTestCase(unittest.TestCase):
    """Patches every way the server reaches the host or the network, and
    records each argv it runs (run) or spawns (Popen) in self.calls."""

    def setUp(self):
        self.calls = []
        self.procs = []
        self.helper_replies = dict(HELPER_REPLIES)
        self.host_replies = {}          # argv[0] -> (rc, stdout, stderr)
        self.popen_script = {"lines": [DONE_OK], "rc": 0}
        self.nodes = scripts_nodes()
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)

        proxy = types.SimpleNamespace(**{k: getattr(subprocess, k) for k in dir(subprocess)
                                         if not k.startswith("__")})
        proxy.Popen = self.popen
        self.patch(server, "subprocess", proxy)
        self.patch(server, "run", self.fake_run)
        self.patch(server, "detect_nodes", lambda: self.nodes)
        self.patch(server.tempfile, "tempdir", self.tmp.name)
        self.patch(server.urllib.request, "urlopen", self.no_network)
        self.patch(server, "jaeger_get", lambda *a, **k: None)
        self.patch(server, "CPUINFO_PATH", os.path.join(self.tmp.name, "no-cpuinfo"))

        server._helper_cache.update({"expires": 0.0, "data": None})
        server._quorum_cache.update({"expires": 0.0, "data": None})
        server._audit_cache.update({"expires": 0.0, "data": None})
        server._write_times.clear()
        self.patch(server, "SYSTEMD_DIR", os.path.join(self.tmp.name, "systemd"))
        self.patch(server, "DEFAULT_CONFIG_DIR", os.path.join(self.tmp.name, "etc-telcoin"))
        server.clear_meta_cache()
        server._docker_stats_cache.clear()
        server._docker_image_cache.clear()
        server._setup_running["active"] = False
        self.client = server.app.test_client()

    def patch(self, obj, name, value):
        p = mock.patch.object(obj, name, value)
        p.start()
        self.addCleanup(p.stop)

    @staticmethod
    def no_network(*_a, **_k):
        raise OSError("network disabled in test_server_contract.py")

    def fake_run(self, cmd, timeout=10):
        cmd = [str(c) for c in cmd]
        self.calls.append(cmd)
        if cmd[:3] == ["sudo", "-n", server.HELPER] and len(cmd) > 3:
            return self.helper_replies.get(cmd[3], (1, "", "no reply for " + cmd[3]))
        return self.host_replies.get(cmd[0] if cmd else "", (127, "", "not found"))

    def popen(self, argv, stdout=None, stderr=None, env=None, **kwargs):
        self.calls.append([str(a) for a in argv])
        proc = FakePopen(argv, stderr, env, kwargs, **self.popen_script)
        proc.stdin = FakeStdin()
        self.procs.append(proc)
        return proc

    def helper_calls(self):
        return [c for c in self.calls if server.HELPER in c]

    def events(self, resp):
        """The JSON events of a stream response, each from one `data:` frame."""
        out = []
        for chunk in resp.response:
            self.assertTrue(chunk.startswith("data: ") and chunk.endswith("\n\n"), chunk)
            self.assertNotIn("\n", chunk[:-2], "one line per frame")
            out.append(json.loads(chunk[len("data: "):-2]))
        resp.close()
        return out

    def stream_events(self, data):
        """Parse a buffered text/event-stream body."""
        out = []
        for frame in data.decode().split("\n\n"):
            if frame.startswith("data: "):
                out.append(json.loads(frame[len("data: "):]))
        return out


# ---------------------------------------------------------------------------
# Cross-file contract: server.py <-> sudoers <-> helper <-> installer
# ---------------------------------------------------------------------------

FULL_SETUP = {
    "network": "testnet", "install_method": "docker",
    "docker_image": "ghcr.io/telcoin-association/tn-testnet:v0.15.0-adiri",
    "passphrase_method": "loadcredential", "address": "0x" + "ab" * 20,
    "external_primary": "/ip4/203.0.113.10/udp/49590/quic-v1",
    "external_worker": "/ip4/203.0.113.10/udp/49594/quic-v1",
    "listener_primary": "/ip4/10.0.0.5/udp/49590/quic-v1",
    "listener_worker": "/ip4/10.0.0.5/udp/49594/quic-v1",
    "public_ip": "203.0.113.10", "rpc_public": True, "rpc_domain": "node7.example.com",
    "service_user": "telcoin", "service_group": "telcoin", "advertised_name": "node7",
    "data_dir": "/var/lib/telcoin", "passphrase": "correct horse battery staple",
}


class CrossFileContractTest(ServerTestCase):

    def exercise_every_helper_call(self):
        """Drive every code path that calls the helper, with valid input."""
        c = self.client
        server.helper_status()
        server.read_meta()
        server.service_restart_count("observer")
        server.internal_ip()
        server._docker_detect()
        server._docker_inspect("tn-ext")
        server._docker_stats("tn-ext")
        server._docker_log_size("tn-ext")
        # docker-node-info: an external node's node-info.yaml (identity and the
        # execution address the role check asks the chain about).
        server.read_node_info_text("observer", external_nodes()["observer"])

        server.read_node_env()
        server.quorum_status()
        c.get("/api/system/audit")

        self.nodes = external_nodes()
        c.get("/api/logs/observer?lines=50")
        c.get("/api/logs/observer/download")
        self.nodes = scripts_nodes()

        # A node that logs to the journal: tail and follow go through the helper.
        self.helper_replies["meta-cat"] = (0, "LOG_TARGET=journal\n", "")
        server.clear_meta_cache()
        c.get("/api/logs/observer?lines=50")
        resp = c.get("/api/logs/observer/stream")
        next(iter(resp.response), None)
        resp.close()
        self.helper_replies["meta-cat"] = HELPER_REPLIES["meta-cat"]
        server.clear_meta_cache()

        c.post("/api/logs/observer/clear", json={})
        c.post("/api/config/observer/set", json={"field": "verbosity", "value": "-vv"},
               buffered=True)
        for action in server.CREDENTIAL_ACTIONS:
            c.post("/api/config/observer/credential", json={"action": action}, buffered=True)
        server._write_times.clear()     # the write rate limit would refuse the rest
        c.post("/api/config/observer/hostname", json={"name": "node7"}, buffered=True)
        c.post("/api/config/observer/logrotate", json={"size": "1G"})
        c.post("/api/config/observer/clear-rotated", json={})
        c.get("/api/firewall")
        for spec in server.FIREWALL_PORTS:
            port, proto = spec.split("/")
            for state in ("on", "off"):
                c.post("/api/firewall/port", json={"port": port, "proto": proto,
                                                   "state": state})
        c.post("/api/firewall/enable", json={})
        c.post("/api/firewall/enable", json={"ssh_from": "203.0.113.7/32, 2001:db8::/48"})
        c.post("/api/firewall/enable", json={"ssh_from": "203.0.113.7/32",
                                             "p2p_from": "198.51.100.0/24, 2001:db8::/32"})
        c.post("/api/firewall/enable", json={"p2p_from": "198.51.100.0/24"})
        server._write_times.clear()     # the write rate limit would refuse the rest
        c.post("/api/setup/observer/keygen", json=FULL_SETUP, buffered=True)
        c.post("/api/setup/observer/finalize", json=FULL_SETUP, buffered=True)
        c.get("/api/caddy/status")
        c.post("/api/caddy/dns-check", json={"domain": "dashboard.example.com"})
        c.post("/api/caddy/dns-check", json={"domain": "dashboard.example.com",
                                             "public_ip": "203.0.113.10"})
        c.post("/api/caddy/enable", json={"domain": "dashboard.example.com",
                                          "username": "admin", "password": "long enough password",
                                          "public_ip": "203.0.113.10"}, buffered=True)
        c.post("/api/caddy/disable", json={}, buffered=True)
        c.get("/api/rpc/status")
        c.post("/api/rpc/dns-check", json={"domain": "node7.example.com",
                                           "public_ip": "203.0.113.10"})
        for body in ({"domain": "node7.example.com"},
                     {"domain": "node7.example.com", "public_ip": "203.0.113.10"},
                     {"domain": "node7.example.com",
                      "move_dashboard_to": "dashboard.node7.example.com"},
                     {"domain": "node7.example.com", "public_ip": "203.0.113.10",
                      "move_dashboard_to": "dashboard.node7.example.com"}):
            c.post("/api/rpc/enable", json=body, buffered=True)
        c.post("/api/rpc/disable", json={}, buffered=True)
        c.get("/api/addons/status?node_type=observer")
        c.get("/api/update/status/observer")
        self.helper_replies["meta-cat"] = (0, "NETWORK=testnet\n", "")
        server.clear_meta_cache()
        c.post("/api/update/prepare/observer", json={"ref": "v0.15.0-adiri"}, buffered=True)
        self.helper_replies["meta-cat"] = HELPER_REPLIES["meta-cat"]
        server.clear_meta_cache()
        c.post("/api/update/apply/observer", json={}, buffered=True)
        c.post("/api/update/discard/observer", json={})
        c.get("/api/jaeger/status")
        c.post("/api/jaeger/start", json={})
        c.post("/api/jaeger/stop", json={})
        server._write_times.clear()
        c.post("/api/tracing/enable/observer", json={}, buffered=True)
        c.post("/api/tracing/disable/observer", json={}, buffered=True)
        c.post("/api/tracing/enable/observer", json={"allow_quorum_risk": True}, buffered=True)
        c.post("/api/tracing/disable/observer", json={"allow_quorum_risk": True}, buffered=True)
        c.post("/api/config/observer/hostname", json={"name": "node7", "allow_quorum_risk": True},
               buffered=True)
        # Stop and restart go through the helper; start stays a systemctl call.
        server._write_times.clear()
        os.makedirs(server.SYSTEMD_DIR, exist_ok=True)
        open(server.service_file("observer"), "w").close()
        for action in ("stop", "restart"):
            c.post("/api/service/observer/" + action, json={}, buffered=True)
            c.post("/api/service/observer/" + action, json={"allow_quorum_risk": True},
                   buffered=True)

    def test_helper_path_matches_sudoers(self):
        self.assertEqual(server.HELPER, HELPER_PATH)
        paths = set(re.findall(r"/[\w./-]*telcoin-ui-helper[\w.-]*", sudoers_text()))
        self.assertIn(HELPER_PATH, paths)
        other = paths - {HELPER_PATH}
        self.assertEqual(other, set(), "sudoers names the helper by another path")

    def test_every_helper_call_matches_a_sudoers_line(self):
        rules, _ = split_transitional(sudoers_text())
        rules = helper_rules(rules)
        self.exercise_every_helper_call()
        calls = self.helper_calls()
        self.assertTrue(calls)
        for argv in calls:
            with self.subTest(argv=argv):
                self.assertEqual(argv[:3], ["sudo", "-n", HELPER_PATH],
                                 "helper calls go through sudo -n with the full path")
                self.assertTrue(sudo_allows(argv, rules),
                                "no sudoers line (outside TRANSITIONAL) allows %r" % argv)

    def test_every_subcommand_in_the_source_is_exercised(self):
        # Ties the call check above to the source: a new helper call in
        # server.py fails here until exercise_every_helper_call drives it.
        self.exercise_every_helper_call()
        called = {argv[3] for argv in self.helper_calls()}
        self.assertEqual(server_subcommands() - called, set())
        self.assertEqual(called - server_subcommands(), set())

    def test_every_source_subcommand_has_a_sudoers_line(self):
        rules, _ = split_transitional(sudoers_text())
        whitelisted = {r.split()[0] for r in helper_rules(rules)}
        self.assertEqual(server_subcommands() - whitelisted, set())

    def test_node_subcommands_carry_no_role(self):
        self.exercise_every_helper_call()
        seen = set()
        for argv in self.helper_calls():
            sub = argv[3]
            if sub in NODE_SUBCOMMAND_ARITY:
                seen.add(sub)
                n = len(argv) - 4
                if sub in OVERRIDABLE and argv[-1] == "allow-quorum-risk":
                    n -= 1
                with self.subTest(argv=argv):
                    self.assertEqual(n, NODE_SUBCOMMAND_ARITY[sub])
        self.assertEqual(seen, set(NODE_SUBCOMMAND_ARITY))

    def test_every_sudoers_subcommand_is_dispatched_by_the_helper(self):
        dispatch = helper_dispatch()
        self.assertIn("helper-version", dispatch)
        for rule in helper_rules(sudoers_text()):
            with self.subTest(rule=rule):
                self.assertIn(rule.split()[0], dispatch)

    def test_helper_version_matches_the_server(self):
        m = re.search(r"^HELPER_API=(\d+)$", read(HELPER_SH), re.M)
        self.assertIsNotNone(m)
        self.assertEqual(int(m.group(1)), server.HELPER_API_REQUIRED)

    def test_env_keep_covers_every_variable_the_server_sets(self):
        keep = env_keep_vars()
        with mock.patch.dict(os.environ, {}, clear=True):
            env, err = server._setup_env(FULL_SETUP, want_passphrase=True)
        self.assertIsNone(err)
        set_vars = {k for k in env if k.startswith("TN_")}
        self.assertIn("TN_SETUP_RPC_DOMAIN", set_vars)
        self.assertEqual(set_vars - keep, set())
        # Every TN_* the source assigns.
        assigned = set(re.findall(r'env\["(TN_[A-Z_]+)"\]', read(SERVER_PY)))
        self.assertEqual(assigned - keep, set())
        # No secret is kept across sudo, and no secret is put in the environment.
        for secret in ("TN_BLS_PASSPHRASE", "TN_CADDY_PASSWORD", "TN_SETUP_PASSPHRASE_METHOD"):
            self.assertNotIn(secret, keep | assigned | set_vars)
        for gone in ("TN_SETUP_RPC_PUBLIC", "TN_SETUP_INSTANCE"):
            self.assertNotIn(gone, set_vars | assigned | keep)

    def test_helper_reads_every_setup_variable(self):
        helper = read(HELPER_SH)
        with mock.patch.dict(os.environ, {}, clear=True):
            env, _ = server._setup_env(FULL_SETUP, want_passphrase=True)
        for var in sorted(k for k in env if k.startswith("TN_SETUP_")):
            with self.subTest(var=var):
                self.assertIn("${" + var + ":-", helper)

    def test_installer_steps_follow_the_safe_order(self):
        text = read(INSTALLER)
        marks = [(int(m.group(1)), m.start())
                 for m in re.finditer(r"^# ---- (\d+)\. ", text, re.M)]
        self.assertEqual([n for n, _ in marks], list(range(1, 13)))
        bounds = [pos for _, pos in marks] + [len(text)]
        steps = {n: text[bounds[i]:bounds[i + 1]] for i, (n, _) in enumerate(marks)}
        anchors = {
            1: ["$EUID -ne 0", "WAS_ACTIVE=", '"${SUDO_USER:-}" == "$SVC_USER"'],
            2: ["--require-hashes", "--only-binary=:all:", 'swap_tree "$VENV_NEW" "$VENV_DIR"'],
            3: ["useradd --system"],
            4: ['bash -n "${SRC_DIR}/telcoin-ui-helper.sh"'],
            5: ['mktemp "${SUDOERS_TMP_TEMPLATE}"', 'visudo -cf "${SUDOERS_TMP}"'],
            6: ['"${HELPER_DST}.new"', 'mv -f "${HELPER_DST}.new" "${HELPER_DST}"'],
            7: ['"${ENGINE_NEW}/update-node.sh"', 'swap_tree "$ENGINE_NEW" "$UPDATE_DIR"',
                'lib/release-keys/*.asc'],
            8: ['cp "${SRC_DIR}/server.py"', 'swap_tree "$UI_NEW" "$INSTALL_DIR"'],
            9: ["LOGROTATE_CONF=", "logrotate-seed"],
            10: ["ensure_token 0", "systemctl daemon-reload"],
            11: ['mv -f "${SUDOERS_TMP}" "${SUDOERS_FILE}"'],
            12: ["systemctl restart telcoin-ui"],
        }
        for n, needles in anchors.items():
            for needle in needles:
                with self.subTest(step=n, needle=needle):
                    self.assertIn(needle, steps[n])
        self.assertEqual(text.count('mv -f "${SUDOERS_TMP}" "${SUDOERS_FILE}"'), 1,
                         "the whitelist is swapped in once, at step 11")
        self.assertEqual(text.count("visudo -cf"), 1)
        # Retired: an unpinned pip install into the system Python, and a chown of
        # the app tree to the UI account.
        for gone in ("pip3 install", "--break-system-packages", "chown -R \"${SVC_USER}"):
            self.assertNotIn(gone, text)


# ---------------------------------------------------------------------------
# Setup environment
# ---------------------------------------------------------------------------

class SetupEnvTest(ServerTestCase):

    def env_for(self, **changes):
        data = dict(FULL_SETUP, **changes)
        for k in [k for k, v in changes.items() if v is None]:
            data.pop(k)
        with mock.patch.dict(os.environ, {}, clear=True):
            return server._setup_env(data, want_passphrase=True)

    def test_domain_is_normalised(self):
        env, err = self.env_for(rpc_domain="  Node7.Example.COM. ")
        self.assertIsNone(err)
        self.assertEqual(env["TN_SETUP_RPC_DOMAIN"], "node7.example.com")

    def test_domain_without_rpc_public_still_requests_public_rpc(self):
        env, err = self.env_for(rpc_public=None)
        self.assertIsNone(err)
        self.assertEqual(env["TN_SETUP_RPC_DOMAIN"], "node7.example.com")

    def test_rpc_public_without_domain_is_refused(self):
        for domain in (None, "", "   "):
            with self.subTest(domain=domain):
                env, err = self.env_for(rpc_domain=domain)
                self.assertIsNone(env)
                self.assertEqual(err, server.RPC_PUBLIC_NEEDS_HOST)

    def test_invalid_domain_is_refused(self):
        for domain in ("localhost", "1.2.3.4", "a..b", "-a.example.com", "a_b.example.com",
                       "x" * 64 + ".com", "https://node7.example.com", "node7.example.com:443"):
            with self.subTest(domain=domain):
                env, err = self.env_for(rpc_domain=domain)
                self.assertIsNone(env)
                self.assertTrue(err.startswith("That public RPC hostname is not valid: "), err)

    def test_explicit_private_rpc_drops_a_leftover_domain(self):
        env, err = self.env_for(rpc_public=False, rpc_domain="node7.example.com")
        self.assertIsNone(err)
        self.assertEqual(env["TN_SETUP_RPC_DOMAIN"], "")
        env, err = self.env_for(rpc_public=False, rpc_domain="not a host")
        self.assertIsNone(err)

    def test_private_rpc_sets_an_empty_domain(self):
        env, err = self.env_for(rpc_public=None, rpc_domain=None)
        self.assertIsNone(err)
        self.assertEqual(env["TN_SETUP_RPC_DOMAIN"], "")

    def test_retired_variables_are_never_set(self):
        env, err = self.env_for(instance="2")
        self.assertIsNone(err)
        self.assertNotIn("TN_SETUP_RPC_PUBLIC", env)
        self.assertNotIn("TN_SETUP_INSTANCE", env)

    def test_passphrase_required_for_keygen_only(self):
        data = dict(FULL_SETUP)
        data.pop("passphrase")
        env, err = server._setup_env(data, want_passphrase=True)
        self.assertTrue(err.startswith("passphrase required"), err)
        env, err = server._setup_env(data, want_passphrase=False)
        self.assertIsNone(err)
        self.assertNotIn("TN_BLS_PASSPHRASE", env)
        env, err = server._setup_env(FULL_SETUP, want_passphrase=True)
        self.assertIsNone(err)
        self.assertNotIn("TN_BLS_PASSPHRASE", env, "the passphrase never enters the environment")

    def test_routes_refuse_before_any_helper_call(self):
        for phase in ("keygen", "finalize"):
            for body in (dict(FULL_SETUP, rpc_domain=""),
                         dict(FULL_SETUP, rpc_domain="1.2.3.4")):
                with self.subTest(phase=phase, body=body["rpc_domain"]):
                    self.calls.clear()
                    resp = self.client.post("/api/setup/observer/" + phase, json=body)
                    self.assertEqual(resp.status_code, 400)
                    self.assertTrue(resp.get_json()["error"])
                    self.assertEqual(self.helper_calls(), [])
                    self.assertFalse(server._setup_running["active"])

    def test_routes_send_the_domain_in_the_environment(self):
        for phase in ("keygen", "finalize"):
            with self.subTest(phase=phase):
                self.procs.clear()
                resp = self.client.post("/api/setup/validator/" + phase,
                                        json=dict(FULL_SETUP, rpc_domain="Node7.Example.com"),
                                        buffered=True)
                self.assertEqual(resp.status_code, 200)
                proc = self.procs[-1]
                self.assertEqual(proc.args, ["sudo", "-n", HELPER_PATH, "setup-" + phase])
                self.assertEqual(proc.env["TN_SETUP_RPC_DOMAIN"], "node7.example.com")
                self.assertNotIn("TN_BLS_PASSPHRASE", proc.env)
                self.assertEqual(proc.stdin.data,
                                 FULL_SETUP["passphrase"] + "\n" if phase == "keygen" else "")
                self.assertEqual(proc.kwargs.get("stdin"),
                                 subprocess.PIPE if phase == "keygen" else subprocess.DEVNULL)
                self.assertFalse(server._setup_running["active"],
                                 "the setup guard is released when the stream closes")

    def test_finalize_sends_the_genesis_dir_in_the_environment(self):
        for value, want in (("/opt/tn/chain-configs", "/opt/tn/chain-configs"),
                            ("  /opt/tn/chain-configs ", "/opt/tn/chain-configs"),
                            ("/" + "a" * 511, "/" + "a" * 511),
                            ("", ""), ("   ", ""), (None, "")):
            with self.subTest(value=value):
                self.procs.clear()
                resp = self.client.post("/api/setup/observer/finalize",
                                        json=dict(FULL_SETUP, genesis_dir=value),
                                        buffered=True)
                self.assertEqual(resp.status_code, 200)
                self.assertEqual(self.procs[-1].env["TN_SETUP_GENESIS_DIR"], want)

    def test_keygen_ignores_the_genesis_dir(self):
        for value in ("/opt/tn/chain-configs", "relative/dir"):
            with self.subTest(value=value):
                self.procs.clear()
                resp = self.client.post("/api/setup/observer/keygen",
                                        json=dict(FULL_SETUP, genesis_dir=value),
                                        buffered=True)
                self.assertEqual(resp.status_code, 200)
                self.assertEqual(self.procs[-1].env["TN_SETUP_GENESIS_DIR"], "")

    def test_finalize_refuses_a_bad_genesis_dir(self):
        for value in ("relative/dir", "chain-configs", "/opt/tn/../etc", "/opt/tn/..",
                      "/opt/t n", "/opt/t\nn", "/opt/$HOME", "/", "/" + "a" * 512):
            with self.subTest(value=value):
                self.calls.clear()
                resp = self.client.post("/api/setup/observer/finalize",
                                        json=dict(FULL_SETUP, genesis_dir=value))
                self.assertEqual(resp.status_code, 400)
                self.assertIn("invalid genesis directory", resp.get_json()["error"])
                self.assertEqual(self.helper_calls(), [])
                self.assertFalse(server._setup_running["active"])


# ---------------------------------------------------------------------------
# Public RPC enable
# ---------------------------------------------------------------------------

class RpcEnableTest(ServerTestCase):
    D = "node7.example.com"
    IP = "203.0.113.10"
    MOVE = "dashboard.node7.example.com"

    def enable(self, body):
        self.procs.clear()
        resp = self.client.post("/api/rpc/enable", json=body, buffered=True)
        return resp, (self.procs[-1].args if self.procs else None)

    def test_four_argv_shapes(self):
        base = ["sudo", "-n", HELPER_PATH, "rpc-enable"]
        cases = [
            ({"domain": self.D}, [self.D]),
            ({"domain": self.D, "public_ip": self.IP}, [self.D, self.IP]),
            ({"domain": self.D, "move_dashboard_to": self.MOVE}, [self.D, "-", self.MOVE]),
            ({"domain": self.D, "public_ip": self.IP, "move_dashboard_to": self.MOVE},
             [self.D, self.IP, self.MOVE]),
        ]
        for body, tail in cases:
            with self.subTest(body=body):
                resp, argv = self.enable(body)
                self.assertEqual(resp.status_code, 200)
                self.assertEqual(argv, base + tail)

    def test_hostnames_are_normalised(self):
        resp, argv = self.enable({"domain": " NODE7.Example.com. ",
                                  "move_dashboard_to": "Dashboard.NODE7.example.com."})
        self.assertEqual(resp.status_code, 200)
        self.assertEqual(argv[4:], [self.D, "-", self.MOVE])

    def test_refusals_happen_before_the_helper(self):
        cases = [
            ({"domain": "localhost"}, 'That public RPC hostname is not valid: "localhost".'),
            ({"domain": "1.2.3.4"}, 'That public RPC hostname is not valid: "1.2.3.4".'),
            ({"domain": ""}, "Enter a public RPC hostname, such as node7.example.com."),
            ({"domain": "a_b.example.com"}, "That public RPC hostname is not valid"),
            ({"domain": self.D, "public_ip": "203.0.113.10; rm"}, "invalid public IP"),
            ({"domain": self.D, "move_dashboard_to": "dashboard"},
             'That new dashboard hostname is not valid: "dashboard".'),
            ({"domain": self.D, "move_dashboard_to": "10.0.0.1"},
             "That new dashboard hostname is not valid"),
            ({"domain": self.D, "move_dashboard_to": "NODE7.example.com."},
             "The dashboard needs a hostname other than the RPC hostname"),
        ]
        for body, message in cases:
            with self.subTest(body=body):
                self.calls.clear()
                resp, argv = self.enable(body)
                self.assertEqual(resp.status_code, 400)
                self.assertIn(message, resp.get_json()["error"])
                self.assertIsNone(argv)
                self.assertEqual(self.helper_calls(), [])

    def test_dns_checks_use_the_strict_rule(self):
        for route, what in (("/api/caddy/dns-check", "dashboard hostname"),
                            ("/api/rpc/dns-check", "public RPC hostname")):
            with self.subTest(route=route):
                self.calls.clear()
                resp = self.client.post(route, json={"domain": "localhost"})
                self.assertEqual(resp.status_code, 400)
                self.assertTrue(resp.get_json()["error"].startswith(
                    f'That {what} is not valid: "localhost". '), resp.get_json()["error"])
                self.assertEqual(self.helper_calls(), [])
                resp = self.client.post(route, json={"domain": "Node7.Example.com."})
                self.assertEqual(resp.status_code, 200)
                self.assertEqual(self.helper_calls()[-1][4], self.D)

    def test_caddy_enable_uses_the_strict_rule(self):
        body = {"domain": "1.2.3.4", "username": "admin", "password": "long enough password"}
        resp = self.client.post("/api/caddy/enable", json=body)
        self.assertEqual(resp.status_code, 400)
        self.assertIn('That dashboard hostname is not valid: "1.2.3.4".', resp.get_json()["error"])
        self.assertEqual(self.helper_calls(), [])


# ---------------------------------------------------------------------------
# Config edits: the fields and values the helper's config-set accepts
# ---------------------------------------------------------------------------

def helper_config_patterns():
    """{field: regex text} from the `case "$field"` in the helper's
    cmd_config_set, one entry per label."""
    m = re.search(r"^cmd_config_set\(\) \{\n(.*?)^\}", read(HELPER_SH), re.S | re.M)
    if not m:
        raise AssertionError("cmd_config_set not found in telcoin-ui-helper.sh")
    out = {}
    for labels, block in re.findall(r"^\s+([a-z_|]+)\)\n(.*?);;", m.group(1), re.S | re.M):
        rx = re.search(r"=~ (\S+)", block)
        for label in labels.split("|"):
            out[label] = rx.group(1) if rx else None
    return out


# The same rows as the config-set section of ui/tests/helper_test.sh.
CONFIG_GOOD = [
    ("primary_listener", "/ip4/0.0.0.0/udp/49590/quic-v1"),
    ("worker_listener", "/ip6/::/udp/49594/quic-v1"),
    ("metrics", "127.0.0.1:9101"),
    ("metrics", "off"),
    ("verbosity", "-v"),
    ("verbosity", "-vvv"),
    ("bootstrap_peers", "none"),
    ("bootstrap_peers", "/home/ubuntu/peers.yaml"),
    ("state_export", "off"),
    ("state_export", "unlimited"),
    ("state_export", "1"),
    ("state_export", "999999"),
    ("allow_private_forward_targets", "true"),
    ("allow_private_forward_targets", "false"),
]
CONFIG_BAD = [
    ("metrics", "on"),
    ("metrics", "OFF"),
    ("metrics", "127.0.0.1"),
    ("verbosity", "-vvvvvv"),
    ("verbosity", "-vvvv"),
    ("verbosity", "-vvvvv"),
    ("metrics", "0.0.0.0:9101"),
    ("metrics", "10.0.0.5:9101"),
    ("bootstrap_peers", "peers.yaml"),
    ("bootstrap_peers", "None"),
    ("bootstrap_peers", "/tmp/peers file.yaml"),
    ("bootstrap_peers", "/tmp/$(id).yaml"),
    ("bootstrap_peers", ""),
    ("state_export", "0"),
    ("state_export", "01"),
    ("state_export", "1000000"),
    ("state_export", "-1"),
    ("state_export", "Unlimited"),
    ("allow_private_forward_targets", "yes"),
    ("allow_private_forward_targets", "1"),
    ("allow_private_forward_targets", "TRUE"),
]


class ConfigSetTest(ServerTestCase):

    def set_field(self, field, value):
        self.calls.clear()
        return self.client.post("/api/config/observer/set",
                                json={"field": field, "value": value}, buffered=True)

    def test_fields_and_patterns_match_the_helper(self):
        helper = helper_config_patterns()
        self.assertEqual(set(helper), set(server.CONFIG_FIELDS))
        for field in server.CONFIG_FIELDS:
            with self.subTest(field=field):
                self.assertEqual(server.CONFIG_VALUE_RE[field].pattern, helper[field])

    def test_accepted_values_reach_the_helper_unchanged(self):
        for field, value in CONFIG_GOOD:
            with self.subTest(field=field, value=value):
                resp = self.set_field(field, value)
                self.assertEqual(resp.status_code, 200)
                self.assertEqual(self.helper_calls(),
                                 [["sudo", "-n", HELPER_PATH, "config-set", field, value]])

    def test_refused_values_never_reach_the_helper(self):
        for field, value in CONFIG_BAD:
            with self.subTest(field=field, value=value):
                resp = self.set_field(field, value)
                self.assertEqual(resp.status_code, 400)
                self.assertEqual(resp.get_json(), {"error": "invalid value for field"})
                self.assertEqual(self.helper_calls(), [])

    def test_unknown_fields_are_refused(self):
        for field in ("not_a_field", "Metrics", "hostname", "", "docker_image"):
            with self.subTest(field=field):
                resp = self.set_field(field, "off")
                self.assertEqual(resp.status_code, 400)
                self.assertEqual(resp.get_json(), {"error": "field not editable"})
                self.assertEqual(self.helper_calls(), [])

    def test_allow_port_mismatch_adds_the_helper_option_for_a_listener(self):
        addr = "/ip4/0.0.0.0/udp/49600/quic-v1"
        for field in ("primary_listener", "worker_listener"):
            with self.subTest(field=field):
                self.calls.clear()
                resp = self.client.post("/api/config/observer/set", buffered=True, json={
                    "field": field, "value": addr, "allow_port_mismatch": True})
                self.assertEqual(resp.status_code, 200)
                self.assertEqual(self.helper_calls(), [[
                    "sudo", "-n", HELPER_PATH, "config-set", field, addr, "allow-port-mismatch"]])
        self.calls.clear()
        resp = self.client.post("/api/config/observer/set", buffered=True, json={
            "field": "primary_listener", "value": addr, "allow_port_mismatch": False})
        self.assertEqual(self.helper_calls(), [[
            "sudo", "-n", HELPER_PATH, "config-set", "primary_listener", addr]])

    def test_allow_port_mismatch_refused_elsewhere_or_not_a_bool(self):
        for body in ({"field": "verbosity", "value": "-vv", "allow_port_mismatch": True},
                     {"field": "primary_listener", "value": "/ip4/0.0.0.0/udp/49600/quic-v1",
                      "allow_port_mismatch": "yes"},
                     {"field": "primary_listener", "value": "/ip4/0.0.0.0/udp/49600/quic-v1",
                      "allow_port_mismatch": 1}):
            with self.subTest(body=body):
                self.calls.clear()
                resp = self.client.post("/api/config/observer/set", json=body, buffered=True)
                self.assertEqual(resp.status_code, 400)
                self.assertEqual(self.helper_calls(), [])

    def test_a_trailing_newline_fails_as_in_bash(self):
        # The route strips its input; config_value_ok itself must still refuse
        # what the helper's [[ =~ ]] refuses.
        for field, value in CONFIG_GOOD:
            with self.subTest(field=field, value=value):
                self.assertTrue(server.config_value_ok(field, value))
                self.assertFalse(server.config_value_ok(field, value + "\n"))


class CredentialTest(ServerTestCase):

    def post(self, body):
        self.calls.clear()
        return self.client.post("/api/config/observer/credential", json=body, buffered=True)

    def test_each_action_is_one_helper_call_without_other_arguments(self):
        for action, flag in (("migrate", "--migrate-credential"), ("reseal", "--reseal")):
            with self.subTest(action=action):
                self.popen_script = {"lines": [json.dumps({"event": "done", "ok": True,
                                                           "field": "passphrase", "value": action,
                                                           "msg": "passphrase " + action + " done"})],
                                     "rc": 0}
                resp = self.post({"action": action})
                self.assertEqual(resp.status_code, 200)
                self.assertEqual(self.helper_calls(), [["sudo", "-n", HELPER_PATH, "credential", action]])
                events = self.stream_events(resp.data)
                done = [e for e in events if e.get("event") == "done"]
                self.assertEqual(len(done), 1)
                self.assertTrue(done[0]["ok"])

    def test_a_failure_reaches_the_page(self):
        self.popen_script = {"lines": [json.dumps({"event": "error", "msg": "no usable TPM2 here"}),
                                       json.dumps({"event": "done", "ok": False, "field": "passphrase",
                                                   "msg": "passphrase reseal failed (rc 1)"})],
                             "rc": 1}
        events = self.stream_events(self.post({"action": "reseal"}).data)
        self.assertIn({"event": "error", "msg": "no usable TPM2 here"}, events)
        self.assertFalse([e for e in events if e.get("event") == "done"][0]["ok"])

    def test_other_actions_are_refused_before_the_helper(self):
        for body in ({}, {"action": ""}, {"action": "Migrate"}, {"action": "tpm"},
                     {"action": "--reseal"}, {"action": ["migrate"]}, {"action": "migrate reseal"}):
            with self.subTest(body=body):
                resp = self.post(body)
                self.assertEqual(resp.status_code, 400)
                self.assertEqual(self.helper_calls(), [])

    def test_external_nodes_are_read_only(self):
        self.nodes = external_nodes()
        resp = self.post({"action": "migrate"})
        self.assertEqual(resp.status_code, 403)
        self.assertEqual(self.helper_calls(), [])

    def test_sudoers_allows_exactly_the_two_calls(self):
        rules = helper_rules(split_transitional(sudoers_text())[0])
        self.assertEqual(sorted(r for r in rules if r.startswith("credential")),
                         ["credential migrate", "credential reseal"])


class RestartRoutesTest(ServerTestCase):
    """Stop, restart and the edits that restart the node stream a helper call
    that takes the update lock and checks the committee first; start stays a
    direct systemctl call."""

    def setUp(self):
        super().setUp()
        os.makedirs(server.SYSTEMD_DIR, exist_ok=True)
        open(server.service_file("observer"), "w").close()

    def post(self, url, body):
        self.calls.clear()
        server._write_times.clear()
        return self.client.post(url, json=body, buffered=True)

    def test_stop_and_restart_stream_the_helper(self):
        refused = json.dumps({"event": "done", "ok": False, "quorum": True,
                              "msg": "Not restarted: the committee check refused it"})
        self.popen_script = {"lines": [json.dumps({"event": "step", "msg": "Checking the committee"}),
                                       refused], "rc": 1}
        for action in ("stop", "restart"):
            with self.subTest(action=action):
                resp = self.post("/api/service/observer/" + action, {})
                self.assertEqual(resp.mimetype, "text/event-stream")
                self.assertEqual(self.helper_calls(), [["sudo", "-n", HELPER_PATH, "service", action]])
                self.assertFalse([c for c in self.calls if "/bin/systemctl" in c])
                done = [e for e in self.stream_events(resp.data) if e.get("event") == "done"]
                self.assertEqual(len(done), 1)
                self.assertIs(done[0]["quorum"], True)

    def test_the_override_is_sent_only_when_asked_for_exactly(self):
        for body, extra in (({"allow_quorum_risk": True}, ["allow-quorum-risk"]),
                            ({"allow_quorum_risk": "true"}, []), ({"allow_quorum_risk": 1}, []),
                            ({"allow_quorum_risk": False}, []), ({}, [])):
            with self.subTest(body=body):
                self.post("/api/service/observer/restart", body)
                self.assertEqual(self.helper_calls(),
                                 [["sudo", "-n", HELPER_PATH, "service", "restart"] + extra])
                self.post("/api/tracing/enable/observer", body)
                self.assertEqual(self.helper_calls(),
                                 [["sudo", "-n", HELPER_PATH, "tracing-enable"] + extra])
                self.post("/api/config/observer/hostname", dict(body, name="node7"))
                self.assertEqual(self.helper_calls(),
                                 [["sudo", "-n", HELPER_PATH, "set-hostname", "node7"] + extra])

    def test_start_stays_a_systemctl_call(self):
        self.helper_replies = dict(HELPER_REPLIES)
        self.host_replies["sudo"] = (0, "", "")
        self.calls.clear()
        server._write_times.clear()
        with mock.patch.object(server.time, "sleep", lambda *_: None):
            resp = self.client.post("/api/service/observer/start", json={})
        self.assertEqual(resp.status_code, 200)
        self.assertIn(["sudo", "/bin/systemctl", "start", server.service_name("observer")], self.calls)
        self.assertEqual(self.helper_calls(), [])

    def test_sudoers_has_no_raw_stop_or_restart(self):
        text = sudoers_text()
        self.assertNotRegex(text, r"/bin/systemctl (stop|restart) telcoin")
        self.assertRegex(text, r"(?m)^\$\{SVC_USER\} ALL=\(root\) NOPASSWD: /bin/systemctl start telcoin$")
        rules = helper_rules(split_transitional(text)[0])
        self.assertEqual(sorted(r for r in rules if r.startswith("service")),
                         ["service restart", "service restart allow-quorum-risk",
                          "service stop", "service stop allow-quorum-risk"])
        for sub in ("tracing-enable", "tracing-disable"):
            self.assertEqual(sorted(r for r in rules if r.split()[0] == sub),
                             [sub, sub + " allow-quorum-risk"])


class FirewallEnableTest(ServerTestCase):

    def post(self, body):
        self.calls.clear()
        server._write_times.clear()
        return self.client.post("/api/firewall/enable", json=body)

    def test_sources_become_one_comma_list(self):
        for raw, want in (("203.0.113.7", "203.0.113.7"),
                          ("203.0.113.0/24, 198.51.100.7/32\n2001:db8::/32",
                           "203.0.113.0/24,198.51.100.7/32,2001:db8::/32"),
                          (",10.0.0.1,,10.0.0.0/8,", "10.0.0.1,10.0.0.0/8")):
            with self.subTest(raw=raw):
                body = self.post({"ssh_from": raw}).get_json()
                self.assertTrue(body["ok"])
                self.assertEqual(self.helper_calls(),
                                 [["sudo", "-n", HELPER_PATH, "firewall-enable", want]])

    def test_no_sources_sends_none(self):
        for body in ({}, {"ssh_from": ""}, {"ssh_from": "  "}, {"ssh_from": None, "p2p_from": None}):
            with self.subTest(body=body):
                self.post(body)
                self.assertEqual(self.helper_calls(), [["sudo", "-n", HELPER_PATH, "firewall-enable"]])

    def test_bad_sources_never_reach_the_helper(self):
        bad = ["0.0.0.0/0", "0.0.0.0", "::/0", "::", "10.0.0.0/7", "010.0.0.1", "10.0.0.256",
               "10.0.0.1/33", "10.0.0.1/08", "2001:db8::/129", "/etc/passwd", "fe80::1%eth0",
               "10.0.0.1;id", "node.example.org", ",".join("10.0.0.%d" % i for i in range(1, 18))]
        for raw in bad + [["10.0.0.1"], 7]:
            with self.subTest(raw=raw):
                resp = self.post({"ssh_from": raw})
                self.assertEqual(resp.status_code, 400)
                self.assertFalse(resp.get_json()["ok"])
                self.assertEqual(self.helper_calls(), [])
        self.assertEqual(server.ssh_source_list(",".join("10.0.0.%d" % i for i in range(1, 17)))[1], None)

    def test_the_engine_refusal_comes_back_verbatim(self):
        msg = ("Mainnet: give the SSH sources with --ssh-from CIDR[,CIDR] (or --ssh-anywhere to "
               "keep SSH open to every address); nothing was changed.")
        self.helper_replies["firewall-enable"] = (1, "\n".join([
            json.dumps({"event": "error", "msg": msg}),
            json.dumps({"event": "done", "ok": False, "action": "enable", "rc": 1,
                        "ssh_port": "22", "active": False, "msg": msg})]), "")
        body = self.post({}).get_json()
        self.assertEqual(body, {"ok": False, "active": False, "error": msg})

    def test_a_helper_refusal_comes_back(self):
        self.helper_replies["firewall-enable"] = (1, "", "invalid SSH source: x")
        self.assertEqual(self.post({"ssh_from": "10.0.0.1"}).get_json()["error"], "invalid SSH source: x")

    def test_external_nodes_are_read_only(self):
        self.nodes = external_nodes()
        resp = self.post({"ssh_from": "10.0.0.1"})
        self.assertEqual(resp.status_code, 403)
        self.assertEqual(self.helper_calls(), [])

    def test_sudoers_allows_the_call_with_and_without_sources(self):
        rules = helper_rules(split_transitional(sudoers_text())[0])
        self.assertIn("firewall-enable", rules)
        self.assertIn("firewall-enable *", rules)
        for args in ([], ["203.0.113.7"], ["203.0.113.7", "198.51.100.0/24"], ["-", "198.51.100.0/24"]):
            with self.subTest(args=args):
                self.assertTrue(sudo_allows(["sudo", "-n", HELPER_PATH, "firewall-enable"] + args, rules))

    def test_a_p2p_list_comes_after_the_ssh_list(self):
        for body, want in (
                ({"ssh_from": "203.0.113.7", "p2p_from": "198.51.100.0/24, 2001:db8::/32"},
                 ["203.0.113.7", "198.51.100.0/24,2001:db8::/32"]),
                ({"p2p_from": "198.51.100.7"}, ["-", "198.51.100.7"]),
                ({"ssh_from": " ", "p2p_from": "198.51.100.7\n198.51.100.8"},
                 ["-", "198.51.100.7,198.51.100.8"]),
                ({"ssh_from": "203.0.113.7", "p2p_from": ""}, ["203.0.113.7"]),
                ({"ssh_from": "203.0.113.7", "p2p_from": None}, ["203.0.113.7"]),
                ({"p2p_from": "  "}, [])):
            with self.subTest(body=body):
                self.assertTrue(self.post(body).get_json()["ok"])
                self.assertEqual(self.helper_calls(),
                                 [["sudo", "-n", HELPER_PATH, "firewall-enable"] + want])

    def test_bad_p2p_sources_never_reach_the_helper(self):
        bad = ["0.0.0.0/0", "0.0.0.0", "::/0", "::", "10.0.0.0/7", "010.0.0.1", "10.0.0.256",
               "10.0.0.1/33", "2001:db8::/129", "/etc/passwd", "/10.0.0.0/8", "-",
               "fe80::1%eth0", "10.0.0.1;id", "node.example.org",
               ",".join("10.0.0.%d" % i for i in range(1, 18))]
        for raw in bad + [["10.0.0.1"], 7]:
            with self.subTest(raw=raw):
                resp = self.post({"ssh_from": "203.0.113.7", "p2p_from": raw})
                self.assertEqual(resp.status_code, 400)
                self.assertFalse(resp.get_json()["ok"])
                self.assertEqual(self.helper_calls(), [])
        self.assertEqual(self.post({"p2p_from": ["10.0.0.1"]}).get_json()["error"],
                         "p2p_from must be text")
        self.assertEqual(self.post({"p2p_from": "0.0.0.0/0"}).get_json()["error"],
                         "P2P sources: not an address or a CIDR of /8 or narrower: 0.0.0.0/0")
        self.assertEqual(self.post({"p2p_from": ",".join("10.0.0.%d" % i for i in range(1, 18))})
                         .get_json()["error"], "at most 16 P2P sources")
        self.assertEqual(self.post({"ssh_from": "10.0.0.0/7"}).get_json()["error"],
                         "SSH sources: not an address or a CIDR of /8 or narrower: 10.0.0.0/7")
        self.assertEqual(server.p2p_source_list(",".join("10.0.0.%d" % i for i in range(1, 17)))[1], None)

    def test_a_list_that_is_not_text_is_refused_even_when_falsy(self):
        for field in ("ssh_from", "p2p_from"):
            for raw in (0, False, [], {}, 0.0, 7, True, ["10.0.0.1"]):
                with self.subTest(field=field, raw=raw):
                    resp = self.post({field: raw})
                    self.assertEqual(resp.status_code, 400)
                    self.assertEqual(resp.get_json(), {"ok": False, "error": field + " must be text"})
                    self.assertEqual(self.helper_calls(), [])


class FirewallStatusTest(ServerTestCase):
    """/api/firewall: the engine's status as it prints it (p2p_new_flow_limit
    and p2p_committee included) and `p2p_sources`, the P2P list .node-meta
    keeps."""

    LIMIT_ON = {"active": True, "rate": 20, "burst": 40, "reason": None, "persistent": True}
    LIMIT_OFF = {"active": False, "rate": None, "burst": None, "reason": "p2p-list",
                 "persistent": False}
    LIMIT_COMMITTEE = {"active": False, "rate": None, "burst": None, "reason": "committee",
                       "persistent": False, "persistent_reason": "boot-file-missing"}
    COMMITTEE_ON = {"enabled": True, "persistent": True, "timer": True, "reason": None,
                    "loaded": True, "epoch": 42, "allowed_v4": 10, "allowed_v6": 2, "static": 3,
                    "floor": 1, "keys": 7, "dns_skipped": 0, "last_good": 1762300000,
                    "age_secs": 120, "stale": False, "stale_since": None, "stale_reason": None,
                    "counters": {"accepted": 1234, "dropped": 56}}
    COMMITTEE_OFF = {"enabled": False, "persistent": False, "timer": False, "reason": "off"}
    # the line firewall-setup.sh --json --status prints with committee mode on,
    # byte for byte as tools/tests/p2p_committee_mode_test.sh produces it: the
    # engine's four p2p_committee keys, then the tool's status line spliced into
    # the same object by printf.
    ENGINE_ON_LINE = (
        '{"installed":true,"active":true,"default_incoming":"unknown","ssh_port":"22",'
        '"kuma":"closed","kuma_extra":[],"caddy_managed":false,'
        '"desired":[{"spec":"22/tcp","label":"SSH","source":"anywhere","ok":true},'
        '{"spec":"49590/udp","label":"Node P2P (primary)","source":"committee allowlist","ok":true},'
        '{"spec":"49594/udp","label":"Node P2P (worker)","source":"committee allowlist","ok":true}],'
        '"unexpected":[],"ports":{"49590/udp":true,"49594/udp":true,"43174/tcp":false},'
        '"p2p_ports":[{"port":49590,"proto":"udp","label":"primary","allowed":true},'
        '{"port":49594,"proto":"udp","label":"worker-0","allowed":true}],'
        '"p2p_new_flow_limit":{"active":false,"rate":null,"burst":null,"reason":"committee",'
        '"persistent":false,"persistent_reason":"boot-file-missing"},'
        '"p2p_committee":{"enabled":true,"persistent":true,"timer":true,"reason":null,'
        '"loaded":true,"epoch":42,"allowed_v4":10,"allowed_v6":2,"static":3,"floor":1,"keys":7,'
        '"dns_skipped":0,"last_good":1762300000,"age_secs":120,"stale":false,"stale_since":null,'
        '"stale_reason":null,"counters":{"accepted":1234,"dropped":56}}}')

    def status(self, meta, limit=None, committee=None):
        reply = {"installed": True, "active": True, "ssh_port": "22"}
        if limit is not None:
            reply["p2p_new_flow_limit"] = limit
        if committee is not None:
            reply["p2p_committee"] = committee
        self.helper_replies["firewall-status"] = (0, json.dumps(reply), "")
        self.helper_replies["meta-cat"] = (0, meta, "")
        server.clear_meta_cache()
        return self.client.get("/api/firewall").get_json()

    def test_the_kept_p2p_list_is_reported(self):
        for meta, want in (("NETWORK=testnet\nP2P_ALLOW_FROM=198.51.100.0/24,2001:db8::/32\n",
                            ["198.51.100.0/24", "2001:db8::/32"]),
                           ("NETWORK=testnet\nP2P_ALLOW_FROM=10.0.0.0/8\r\nRPC_PORT=8545\n",
                            ["10.0.0.0/8"]),
                           ("NETWORK=testnet\n", []),
                           ("NETWORK=testnet\nP2P_ALLOW_FROM=\n", []),
                           ("# P2P_ALLOW_FROM=10.0.0.0/8\n", []),
                           ("", [])):
            with self.subTest(meta=meta):
                body = self.status(meta)
                self.assertEqual(body["p2p_sources"], want)
                self.assertNotIn("p2p_sources_note", body)

    def test_an_unreadable_meta_is_unknown_not_empty(self):
        self.helper_replies["firewall-status"] = (0, json.dumps({"installed": True, "active": True}), "")
        self.helper_replies["meta-cat"] = (1, "", "sudo: a password is required")
        server.clear_meta_cache()
        body = self.client.get("/api/firewall").get_json()
        self.assertIsNone(body["p2p_sources"])
        self.assertNotIn("p2p_sources_note", body)

    def test_a_doubled_p2p_list_is_not_shown_and_says_why(self):
        for meta in ("P2P_ALLOW_FROM=10.0.0.0/8\nNETWORK=testnet\nP2P_ALLOW_FROM=198.51.100.0/24\n",
                     "P2P_ALLOW_FROM=10.0.0.0/8\nP2P_ALLOW_FROM=10.0.0.0/8\n",
                     "P2P_ALLOW_FROM=\nP2P_ALLOW_FROM=10.0.0.0/8\n"):
            with self.subTest(meta=meta):
                body = self.status(meta)
                self.assertIsNone(body["p2p_sources"])
                self.assertEqual(body["p2p_sources_note"],
                                 "P2P_ALLOW_FROM is set more than once in .node-meta; "
                                 "remove the extra lines on the server")

    def test_read_meta_is_unchanged_by_the_text_it_now_keeps(self):
        self.helper_replies["meta-cat"] = (0, "NETWORK=testnet\n RPC_PORT = 9545 \n#X=1\n", "")
        server.clear_meta_cache()
        self.assertEqual(server.read_meta(), {"NETWORK": "testnet", "RPC_PORT": "9545"})
        self.assertEqual(server.read_meta("validator"), {"NETWORK": "testnet", "RPC_PORT": "9545"})
        self.assertEqual(server.read_meta("bogus"), {})
        self.assertEqual(len([c for c in self.helper_calls() if c[3] == "meta-cat"]), 1, "cached")

    def test_the_new_flow_limit_passes_through_unchanged(self):
        for limit in (self.LIMIT_ON, self.LIMIT_OFF):
            with self.subTest(limit=limit):
                body = self.status("NETWORK=testnet\n", limit)
                self.assertEqual(body["p2p_new_flow_limit"], limit)
        self.assertNotIn("p2p_new_flow_limit", self.status("NETWORK=testnet\n"))

    def test_the_committee_allowlist_passes_through_unchanged(self):
        for committee in (self.COMMITTEE_ON, self.COMMITTEE_OFF,
                          {"enabled": None, "persistent": True, "timer": True, "reason": "unreadable"},
                          {"enabled": True, "persistent": True, "timer": True, "reason": "tool-missing"},
                          {"enabled": True, "persistent": False, "timer": False, "reason": "tool-error"}):
            with self.subTest(committee=committee):
                body = self.status("NETWORK=testnet\nP2P_ALLOW_FROM=198.51.100.0/24\n",
                                   self.LIMIT_COMMITTEE, committee)
                self.assertEqual(body["p2p_committee"], committee)
                self.assertEqual(body["p2p_new_flow_limit"], self.LIMIT_COMMITTEE)
                self.assertEqual(body["p2p_sources"], ["198.51.100.0/24"])
        self.assertNotIn("p2p_committee", self.status("NETWORK=testnet\n"))

    def test_the_spliced_engine_line_parses(self):
        self.helper_replies["firewall-status"] = (0, self.ENGINE_ON_LINE + "\n", "")
        self.helper_replies["meta-cat"] = (0, "NETWORK=testnet\n", "")
        server.clear_meta_cache()
        body = self.client.get("/api/firewall").get_json()
        self.assertNotIn("error", body)
        self.assertEqual(body["p2p_committee"], self.COMMITTEE_ON)
        self.assertEqual(body["p2p_new_flow_limit"], self.LIMIT_COMMITTEE)
        self.assertEqual(body["p2p_sources"], [])
        self.assertEqual(set(body) - {"p2p_sources"}, set(json.loads(self.ENGINE_ON_LINE)))

    def test_an_enable_drops_the_cached_meta(self):
        self.status("P2P_ALLOW_FROM=10.0.0.0/8\n")
        self.helper_replies["meta-cat"] = (0, "P2P_ALLOW_FROM=198.51.100.0/24\n", "")
        server._write_times.clear()
        self.client.post("/api/firewall/enable", json={"p2p_from": "198.51.100.0/24"})
        self.assertEqual(self.client.get("/api/firewall").get_json()["p2p_sources"],
                         ["198.51.100.0/24"])

    def test_an_unavailable_engine_still_degrades(self):
        self.helper_replies["firewall-status"] = (1, "", "sudo: a password is required")
        body = self.client.get("/api/firewall").get_json()
        self.assertFalse(body["installed"])
        self.assertEqual(body["error"], "sudo: a password is required")


class UiUnitTest(unittest.TestCase):
    """ui/telcoin-ui.service: no core dumps, and no NoNewPrivileges (sudo needs
    its setuid transition)."""

    def test_core_dumps_are_off_and_sudo_still_works(self):
        lines = read(os.path.join(HERE, "telcoin-ui.service")).splitlines()
        directives = [ln for ln in lines if ln and not ln.startswith("#")]
        self.assertEqual([ln for ln in directives if ln.startswith("LimitCORE=")], ["LimitCORE=0"])
        self.assertFalse([ln for ln in directives if ln.startswith("NoNewPrivileges")])
        self.assertTrue(any("NoNewPrivileges is intentionally NOT set" in ln for ln in lines))
        service = lines[lines.index("[Service]"):lines.index("[Install]")]
        self.assertIn("LimitCORE=0", service)


class NetworkStatusLinkTest(ServerTestCase):
    """/api/network/status names the network's public status page in
    `status_page`: testnet's page, nothing for mainnet (no page yet), devnet
    and an unknown slug, whether the status data is fresh, cached or
    unreachable."""

    TESTNET_PAGE = "https://status.adiri.telcoin.network/"

    def setUp(self):
        super().setUp()
        server._network_cache.clear()
        self.addCleanup(server._network_cache.clear)
        self.kuma = {"config": {"title": "Status"}}
        self.patch(server, "_http_get_json", lambda url: self.kuma)

    def status(self, slug):
        return self.client.get("/api/network/status?slug=" + slug).get_json()

    def test_each_network_gets_its_own_link(self):
        for slug, want in (("testnet", self.TESTNET_PAGE), ("mainnet", ""), ("devnet", "")):
            with self.subTest(slug=slug):
                body = self.status(slug)
                self.assertTrue(body["available"])
                self.assertEqual(body["status_page"], want)
                self.assertEqual(self.status(slug)["status_page"], want, "the cached answer too")

    def test_an_unreachable_status_page_keeps_the_link(self):
        self.kuma = None
        for slug, want in (("testnet", self.TESTNET_PAGE), ("mainnet", ""), ("devnet", "")):
            with self.subTest(slug=slug):
                body = self.status(slug)
                self.assertFalse(body["available"])
                self.assertEqual(body["status_page"], want)

    def test_an_unknown_network_has_no_link(self):
        body = self.status("adiri-staging")
        self.assertFalse(body["configured"])
        self.assertEqual(body["status_page"], "")

    def test_only_known_networks_have_a_link_and_each_is_https(self):
        self.assertEqual(server.status_page_link("testnet"), self.TESTNET_PAGE)
        self.assertLessEqual(set(server.STATUS_PAGE_LINKS), server.KNOWN_SLUGS)
        self.assertNotIn("mainnet", server.STATUS_PAGE_LINKS)
        self.assertNotIn("devnet", server.STATUS_PAGE_LINKS)
        for url in server.STATUS_PAGE_LINKS.values():
            self.assertRegex(url, r"^https://[^\s\"'<>]+$")

    def test_the_adiri_page_line_carries_the_network_gated_marker(self):
        lines = [ln for ln in read(SERVER_PY).splitlines() if "status.adiri.telcoin.network" in ln]
        self.assertEqual(len(lines), 1, lines)
        self.assertIn("# network-gated: status page per network", lines[0])


class RpcExposureTest(ServerTestCase):

    def engine_summary(self, domain):
        """install-caddy.sh's caddy_rpc_exposure_summary, run, joined as its
        --json warn event joins it (newlines to spaces)."""
        script = read(os.path.join(REPO, "install-caddy.sh"))
        m = re.search(r"^caddy_rpc_exposure_summary\(\) \{\n.*?^\}\n", script, re.S | re.M)
        self.assertIsNotNone(m, "caddy_rpc_exposure_summary not found in install-caddy.sh")
        out = subprocess.run(["bash", "-c", m.group(0) + 'caddy_rpc_exposure_summary "$1" | tr "\\n" " "',
                              "_", domain], capture_output=True, text=True, check=True).stdout
        return out.strip()

    def test_the_page_text_is_the_engine_text(self):
        for domain in ("node7.example.com", "rpc.adiri.telcoin.network"):
            with self.subTest(domain=domain):
                self.assertEqual(server.rpc_exposure_summary(domain), self.engine_summary(domain))

    def test_route(self):
        body = self.client.get("/api/rpc/exposure?domain=Node7.Example.com.").get_json()
        self.assertEqual(body, {"ok": True, "domain": "node7.example.com",
                                "summary": server.rpc_exposure_summary("node7.example.com")})
        self.assertEqual(self.client.get("/api/rpc/exposure?domain=localhost").status_code, 400)
        self.assertEqual(self.helper_calls(), [])
        self.assertNotIn("api_rpc_exposure", server.PUBLIC_ENDPOINTS)


class DockerLaunchLineTest(ServerTestCase):

    def test_image_comes_from_the_start_script_when_meta_has_none(self):
        # A node installed from the legacy repository before .node-meta kept the image.
        self.helper_replies["meta-cat"] = (0, "NETWORK=testnet\n", "")
        server.clear_meta_cache()
        image = server.TESTNET_LEGACY_IMAGE_REPO + "@sha256:" + "d" * 64
        script = os.path.join(self.tmp.name, "tn-start-docker")
        with open(script, "w") as f:
            f.write("#!/bin/bash\nexec docker run --rm --name telcoin %s node --http\n" % image)
        os.makedirs(server.SYSTEMD_DIR, exist_ok=True)
        with open(os.path.join(server.SYSTEMD_DIR, "telcoin.service"), "w") as f:
            f.write("[Service]\nExecStart=/usr/local/libexec/telcoin/tn-start-docker\n")
        self.patch(server, "wrapper_path", lambda t: script)
        self.assertEqual(server.docker_image_ref("observer"), image)


class UpdateEventsTest(ServerTestCase):

    def test_check_passes_tag_moved_through(self):
        self.helper_replies["update-check"] = (0, json.dumps({
            "install_method": "release", "current_ref": "v1.0.0", "latest_ref": "v1.0.1",
            "update_available": True, "pending": None, "storage_migration": False,
            "tag_moved": True}), "")
        body = self.client.get("/api/update/status/observer").get_json()
        self.assertIs(body["tag_moved"], True)
        self.assertEqual(body["install_method"], "release")

    def test_done_fields_reach_the_page_unchanged(self):
        self.helper_replies["meta-cat"] = (0, "NETWORK=mainnet\n", "")
        server.clear_meta_cache()
        for done in ({"event": "done", "ok": False, "phase": "prepare", "downgrade": True,
                      "storage_downgrade": True, "msg": "v1.0.0 is older than the running v1.1.0"},
                     {"event": "done", "ok": False, "phase": "apply", "rolled_back": True,
                      "voting": False, "msg": "not voting"}):
            with self.subTest(done=done):
                self.popen_script = {"lines": [json.dumps(done)], "rc": 1}
                url = "/api/update/%s/observer" % done["phase"]
                body = {"ref": "v1.0.0"} if done["phase"] == "prepare" else {}
                server._write_times.clear()
                events = self.stream_events(self.client.post(url, json=body, buffered=True).data)
                self.assertIn(done, events)

    def test_refusal_messages_for_refs_that_are_not_release_tags(self):
        for net, ref, example in (("mainnet", "v1.0.0-adiri", "vX.Y.Z"), ("testnet", "v1.0.0", "vX.Y.Z-adiri"),
                                  ("mainnet", "main", "vX.Y.Z")):
            with self.subTest(net=net, ref=ref):
                self.helper_replies["meta-cat"] = (0, "NETWORK=%s\n" % net, "")
                server.clear_meta_cache()
                self.calls.clear()
                server._write_times.clear()
                resp = self.client.post("/api/update/prepare/observer", json={"ref": ref})
                self.assertEqual(resp.status_code, 400)
                self.assertEqual(resp.get_json()["error"],
                                 "ref must be a %s release tag (%s); branches and commit ids are refused"
                                 % (net, example))
                self.assertEqual([c for c in self.helper_calls() if "update-prepare" in c], [])


class SetupDefaultsTest(ServerTestCase):

    TAGS = "\n".join("abc123\trefs/tags/" + t for t in (
        "v0.15.0-adiri", "v0.16.0-adiri", "v0.16.1-adiri-hotfix", "v0.9.9", "v1.0.0", "v1.0.1",
        "v1.0.1-rc1", "v1.0.2-rc1", "v1.0.1^{}", "v0.17.0-adiri-rc1", "v0.16.0-adiri-rc2", "main"))

    def setUp(self):
        super().setUp()
        server._source_tag_cache.clear()
        self.host_replies["git"] = (0, self.TAGS, "")
        self.patch(server, "detect_public_ip", lambda: "203.0.113.10")
        self.patch(server, "detect_internal_ip", lambda: "10.0.0.5")
        self.patch(server, "latest_docker_image",
                   lambda net="testnet": server.DEFAULT_DOCKER_IMAGE if net == "testnet" else "")

    def test_latest_release_tag_per_network(self):
        # Finals only: v0.17.0-adiri-rc1 is a testnet release tag, but a release
        # candidate is never the newest release.
        self.assertTrue(server.release_tag_ok("testnet", "v0.17.0-adiri-rc1"))
        self.assertEqual(server.latest_source_tag("testnet"), "v0.16.0-adiri")
        self.assertEqual(server.latest_source_tag("mainnet"), "v1.0.1")
        self.calls.clear()
        self.assertEqual(server.latest_source_tag("devnet"), "")
        self.assertEqual(self.calls, [], "devnet has no releases: nothing is run for it")

    def test_mainnet_defaults_to_a_release_install_logging_to_the_journal(self):
        d = self.client.get("/api/setup/defaults?network=mainnet").get_json()
        self.assertEqual((d["network"], d["install_method"], d["log_target"], d["source_ref"],
                          d["docker_image"]), ("mainnet", "release", "journal", "v1.0.1", ""))
        d = self.client.get("/api/setup/defaults").get_json()
        self.assertEqual((d["network"], d["install_method"], d["log_target"], d["source_ref"]),
                         ("testnet", "source", "", "v0.16.0-adiri"))
        self.assertIn("@sha256:", d["docker_image"])

    def test_preflight_reports_the_tpm_from_the_audit(self):
        self.patch(server, "hardware_profile", lambda network="testnet": {"cpu": 8})
        self.assertIs(self.client.get("/api/setup/preflight").get_json()["tpm2"], False)
        server._audit_cache.update({"expires": 0.0, "data": None})
        self.helper_replies["host-audit"] = (0, "ok    TPM2 usable by systemd-creds\n", "")
        self.assertIs(self.client.get("/api/setup/preflight").get_json()["tpm2"], True)


class HostAuditTest(ServerTestCase):

    def test_lines_in_the_audit_form_are_kept(self):
        body = self.client.get("/api/system/audit").get_json()
        self.assertTrue(body["available"])
        self.assertEqual(body["warnings"], 1)
        self.assertEqual([i["level"] for i in body["items"]], ["ok", "warn", "info"])
        self.assertEqual(body["items"][2]["text"], "no usable TPM2 (credentials rest on the host key)")
        self.assertEqual(self.helper_calls(), [["sudo", "-n", HELPER_PATH, "host-audit"]])
        self.assertFalse(server.host_has_tpm(body))

    def test_tpm_answer(self):
        self.assertTrue(server.host_has_tpm({"items": [{"level": "ok", "text": "TPM2 usable by systemd-creds"}]}))
        self.assertIsNone(server.host_has_tpm({"items": []}))

    def test_no_secret_like_value_reaches_the_page(self):
        # Whatever the helper prints outside the audit form is dropped, so a
        # stray line can never carry a value to the page.
        self.helper_replies["host-audit"] = (0, "TN_BLS_PASSPHRASE=hunter2-secret\n"
                                                "passphrase: hunter2-secret\n"
                                                "ok    kernel.yama.ptrace_scope = 1\n", "")
        text = json.dumps(self.client.get("/api/system/audit").get_json())
        self.assertNotIn("hunter2", text)
        self.assertIn("ptrace_scope", text)

    def test_a_helper_failure_is_reported(self):
        self.helper_replies["host-audit"] = (1, "", "check script not found: /opt/x (run update-scripts.sh)")
        body = self.client.get("/api/system/audit").get_json()
        self.assertFalse(body["available"])
        self.assertIn("run update-scripts.sh", body["error"])

    def test_not_on_the_public_path(self):
        self.assertNotIn("api_system_audit", server.PUBLIC_ENDPOINTS)


# ---------------------------------------------------------------------------
# Action streams
# ---------------------------------------------------------------------------

ARGV = ["sudo", "-n", HELPER_PATH, "update-apply"]


def ev(event, **kw):
    return json.dumps(dict({"event": event}, **kw))


class StreamTest(ServerTestCase):

    def run_stream(self, lines=(), rc=0, stderr_text="", **script):
        self.popen_script = dict(script, lines=list(lines), rc=rc, stderr_text=stderr_text)
        return self.events(server._update_stream(list(ARGV)))

    def assert_framing(self, events):
        names = [e["event"] for e in events]
        self.assertEqual(names.count("done"), 1, names)
        self.assertEqual(names.count("closed"), 1, names)
        self.assertEqual(names[-2:], ["done", "closed"], names)
        self.assertEqual(os.listdir(self.tmp.name), [], "stderr temp file removed")

    def test_child_done_passes_through(self):
        events = self.run_stream([ev("step", msg="one"), ev("log", msg="two"),
                                  ev("done", ok=True, msg="Updated")])
        self.assert_framing(events)
        self.assertEqual([e["event"] for e in events], ["step", "log", "done", "closed"])
        self.assertEqual(events[2], {"event": "done", "ok": True, "msg": "Updated"})

    def test_missing_done_with_failure(self):
        events = self.run_stream([ev("step", msg="one")], rc=1,
                                 stderr_text="\x1b[31m[ERROR]\x1b[0m first\n\nsecond\n")
        self.assert_framing(events)
        self.assertEqual([e["event"] for e in events], ["step", "error", "done", "closed"])
        self.assertEqual(events[1]["msg"], "output: [ERROR] first | second")
        done = events[2]
        self.assertEqual({k: done[k] for k in ("ok", "synthesized", "rc")},
                         {"ok": False, "synthesized": True, "rc": 1})
        self.assertIn("exit code 1", done["msg"])

    def test_missing_done_with_success(self):
        events = self.run_stream([ev("step", msg="one")], rc=0, stderr_text="noise\n")
        self.assert_framing(events)
        self.assertEqual([e["event"] for e in events], ["step", "done", "closed"])
        self.assertEqual({k: events[1][k] for k in ("ok", "synthesized", "rc")},
                         {"ok": True, "synthesized": True, "rc": 0})

    def test_failure_tail_comes_before_the_child_done(self):
        events = self.run_stream([ev("done", ok=False, msg="apply failed")], rc=2,
                                 stderr_text="docker: no space left on device\n")
        self.assert_framing(events)
        self.assertEqual([e["event"] for e in events], ["error", "done", "closed"])
        self.assertIn("no space left", events[0]["msg"])
        self.assertNotIn("synthesized", events[1])

    def test_stray_lines_become_log_events(self):
        events = self.run_stream([
            "Status: Downloaded newer image for adiri:v0.15.0-adiri",
            "\x1b[1;32mgreen\x1b[0m text\x1b]0;title\x07",
            '{"not_an_event": 1}',
            "[1, 2]",
            "   ",
            "\x1b[0m",
            DONE_OK,
        ])
        self.assert_framing(events)
        logs = [e for e in events if e["event"] == "log"]
        self.assertEqual([e["msg"] for e in logs],
                         ["Status: Downloaded newer image for adiri:v0.15.0-adiri",
                          "green text", '{"not_an_event": 1}', "[1, 2]"])

    def test_exactly_one_done_and_server_owned_closed(self):
        events = self.run_stream([ev("step", msg="one"), ev("closed"),
                                  ev("done", ok=True, msg="first"),
                                  ev("log", msg="late"),
                                  ev("done", ok=False, msg="second")])
        self.assert_framing(events)
        self.assertEqual([e["event"] for e in events], ["step", "log", "done", "closed"])
        self.assertEqual(events[2]["msg"], "first")

    def test_child_killed_by_signal(self):
        events = self.run_stream([ev("step", msg="one")], hang=True)
        self.assert_framing(events)
        self.assertTrue(self.procs[-1].terminated)
        self.assertEqual(events[-2]["rc"], -15)
        self.assertIn("signal 15", events[-2]["msg"])

    def test_start_failure_still_ends_the_stream(self):
        self.popen_script = {"start_error": FileNotFoundError(2, "No such file", "sudo")}
        events = self.events(server._update_stream(list(ARGV)))
        self.assert_framing(events)
        self.assertEqual([e["event"] for e in events], ["error", "done", "closed"])
        self.assertEqual(events[1]["rc"], 127)
        self.assertFalse(events[1]["ok"])

    def test_client_disconnect_mid_stream(self):
        closed = []
        for hang in (False, True):
            with self.subTest(hang=hang):
                self.popen_script = {"lines": [ev("step", msg="one"), ev("step", msg="two"),
                                               DONE_OK], "rc": 0, "hang": hang}
                resp = server._update_stream(list(ARGV), on_close=lambda: closed.append(1))
                gen = resp.response
                self.assertIn('"step"', next(gen))
                closed.clear()
                resp.close()            # what the WSGI server does when the client goes
                with self.assertRaises(StopIteration):
                    next(gen)           # nothing more is yielded after the close
                proc = self.procs[-1]
                self.assertTrue(proc.stdout.closed)
                self.assertEqual(proc.terminated, hang,
                                 "a child still running after the grace period is terminated")
                self.assertEqual(closed, [1], "on_close runs once")
                self.assertEqual(os.listdir(self.tmp.name), [])

    def test_on_close_runs_even_if_the_stream_never_started(self):
        closed = []
        resp = server._update_stream(list(ARGV), on_close=lambda: closed.append(1))
        resp.close()
        self.assertEqual(closed, [1])
        self.assertEqual(self.procs, [], "no child is started for an unread response")

    def test_child_gets_utf8_with_replacement_and_a_stderr_file(self):
        self.run_stream([DONE_OK])
        kw = self.procs[-1].kwargs
        self.assertEqual((kw.get("encoding"), kw.get("errors"), kw.get("text")),
                         ("utf-8", "replace", True))

    def test_routes_keep_their_method_and_framing(self):
        cases = [
            ("post", "/api/update/prepare/observer", {"ref": "v0.15.0-adiri"}),
            ("post", "/api/update/apply/observer", {}),
            ("post", "/api/config/observer/set", {"field": "verbosity", "value": "-vv"}),
            ("post", "/api/setup/observer/keygen", FULL_SETUP),
            ("post", "/api/setup/observer/finalize", FULL_SETUP),
            ("post", "/api/caddy/enable", {"domain": "dashboard.example.com",
                                           "username": "admin",
                                           "password": "long enough password"}),
            ("post", "/api/caddy/disable", {}),
            ("post", "/api/rpc/enable", {"domain": "node7.example.com"}),
            ("post", "/api/rpc/disable", {}),
        ]
        self.helper_replies["meta-cat"] = (0, "NETWORK=testnet\n", "")
        self.popen_script = {"lines": ["stray"], "rc": 3, "stderr_text": "why\n"}
        for method, url, body in cases:
            with self.subTest(url=url):
                kwargs = {"json": body} if body is not None else {}
                resp = getattr(self.client, method)(url, buffered=True, **kwargs)
                self.assertEqual(resp.status_code, 200)
                self.assertEqual(resp.mimetype, "text/event-stream")
                events = self.stream_events(resp.data)
                self.assertEqual([e["event"] for e in events],
                                 ["log", "error", "done", "closed"])
                self.assertTrue(events[2]["synthesized"])
        self.assertFalse(server._setup_running["active"])


class RealChildStreamTest(ServerTestCase):
    """The same generator over a real child process (this Python), so the
    Popen arguments, the stderr file and the decoding are the real ones."""

    def setUp(self):
        super().setUp()
        real = types.SimpleNamespace(**{k: getattr(subprocess, k) for k in dir(subprocess)
                                        if not k.startswith("__")})
        self.patch(server, "subprocess", real)

    def stream(self, code):
        return self.events(server._update_stream([sys.executable, "-c", code]))

    def test_real_child_without_done(self):
        code = (
            "import sys\n"
            "sys.stdout.write('{\"event\":\"step\",\"msg\":\"one\"}\\n')\n"
            "sys.stdout.flush()\n"
            "sys.stdout.buffer.write(b'bad byte \\xff here\\n')\n"
            "sys.stdout.flush()\n"
            "sys.stderr.write('\\x1b[31mfailed:\\x1b[0m disk full\\n')\n"
            "sys.exit(4)\n"
        )
        events = self.stream(code)
        self.assertEqual([e["event"] for e in events], ["step", "log", "error", "done", "closed"])
        self.assertEqual(events[1]["msg"], "bad byte � here")
        self.assertEqual(events[2]["msg"], "output: failed: disk full")
        self.assertEqual((events[3]["rc"], events[3]["synthesized"]), (4, True))
        self.assertEqual(os.listdir(self.tmp.name), [])

    def test_real_child_with_done(self):
        code = "print('{\"event\":\"done\",\"ok\":true,\"msg\":\"fine\"}')"
        events = self.stream(code)
        self.assertEqual(events, [{"event": "done", "ok": True, "msg": "fine"},
                                  {"event": "closed"}])

    def test_missing_program(self):
        events = self.events(server._update_stream(
            [os.path.join(self.tmp.name, "no-such-program")]))
        self.assertEqual([e["event"] for e in events], ["error", "done", "closed"])
        self.assertEqual(events[1]["rc"], 127)


# ---------------------------------------------------------------------------
# Parsers and probes
# ---------------------------------------------------------------------------

class ParseJsonTailTest(unittest.TestCase):

    def test_cases(self):
        cases = [
            (None, None),
            ("", None),
            ("   \n  ", None),
            ('{"a": 1}', {"a": 1}),
            ('warning: slow disk\n{"a": 1}', {"a": 1}),
            ('{"a": 1}\n{"b": 2}', {"b": 2}),
            ('{"a": 1}\ntrailing log line', {"a": 1}),
            ('{"a": 1}\r\n', {"a": 1}),
            ('  {"a": 1}  ', {"a": 1}),
            ('{"a": 1}\n{"b": ', {"a": 1}),
            ("[1, 2]", None),
            ('"text"', None),
            ("42", None),
            ('{"a": 1', None),
        ]
        for text, want in cases:
            with self.subTest(text=text):
                self.assertEqual(server._parse_json_tail(text), want)


class HostnameRuleTest(unittest.TestCase):
    LONG_OK = ".".join(["a" * 63, "b" * 63, "c" * 63, "d" * 61])   # 253 characters

    def test_valid(self):
        self.assertEqual(len(self.LONG_OK), 253)
        for h in ("node7.adiri.telcoin.network", "a.b", "1.2.3.a", "xn--bcher-kva.example",
                  "a-b.c-d.example", "a" * 63 + ".com", self.LONG_OK):
            with self.subTest(h=h):
                self.assertTrue(server.valid_hostname(h))

    def test_invalid(self):
        for h in ("localhost", "1.2.3.4", "1.2.3.4.5", "a..b", "a.b.", ".a.b", "-a.b",
                  "a-.b", "a_b.com", "a" * 64 + ".com", self.LONG_OK + "d", "",
                  "http://a.b", "a.b:443", "a b.c", "a.b\n", None, 7):
            with self.subTest(h=h):
                self.assertFalse(server.valid_hostname(h))

    def test_normalise(self):
        self.assertEqual(server.norm_host("  NODE7.Example.COM.  "), "node7.example.com")
        self.assertEqual(server.norm_host("a.b.."), "a.b.")
        self.assertFalse(server.valid_hostname(server.norm_host("a.b..")))
        self.assertEqual(server.norm_host(None), "")

    def test_same_host(self):
        self.assertTrue(server.same_host("A.b.", "a.B"))
        self.assertFalse(server.same_host("", ""))
        self.assertFalse(server.same_host("a.b", "a.c"))


LSCPU_8C16T = "# The following is the parsable format\n# Core,Socket\n" + "".join(
    "%d,0\n%d,0\n" % (c, c) for c in range(8))

CPUINFO_2S2C2T = "".join(
    "processor\t: %d\nvendor_id\t: GenuineIntel\nphysical id\t: %d\ncore id\t\t: %d\n\n"
    % (n, n // 4, (n // 2) % 2) for n in range(8))

CPUINFO_ARM = "".join("processor\t: %d\nBogoMIPS\t: 50.00\n\n" % n for n in range(4))


class PhysicalCoresTest(ServerTestCase):

    def cpuinfo(self, text):
        path = os.path.join(self.tmp.name, "cpuinfo")
        with open(path, "w") as f:
            f.write(text)
        self.patch(server, "CPUINFO_PATH", path)

    def test_lscpu_pairs(self):
        self.host_replies = {"lscpu": (0, LSCPU_8C16T.strip(), ""), "nproc": (0, "16", "")}
        self.assertEqual(server.physical_cores(), 8)
        self.assertEqual(self.calls[0], ["lscpu", "--parse=CORE,SOCKET"])

    def test_lscpu_two_sockets_reuse_core_ids(self):
        self.host_replies = {"lscpu": (0, "0,0\n1,0\n0,1\n1,1", "")}
        self.assertEqual(server.physical_cores(), 4)

    def test_cpuinfo_pairs_when_lscpu_is_missing(self):
        self.cpuinfo(CPUINFO_2S2C2T)
        self.assertEqual(server.physical_cores(), 4)

    def test_lscpu_without_rows_falls_through(self):
        self.host_replies = {"lscpu": (0, "# Core,Socket", "")}
        self.cpuinfo(CPUINFO_2S2C2T.rstrip("\n"))   # no blank line at the end
        self.assertEqual(server.physical_cores(), 4)

    def test_sysctl_when_cpuinfo_has_no_core_ids(self):
        self.cpuinfo(CPUINFO_ARM)
        self.host_replies = {"sysctl": (0, "10", "")}
        self.assertEqual(server.physical_cores(), 10)
        self.assertIn(["sysctl", "-n", "hw.physicalcpu"], self.calls)

    def test_order_when_every_source_answers(self):
        self.cpuinfo(CPUINFO_2S2C2T)
        self.host_replies = {"lscpu": (0, LSCPU_8C16T.strip(), ""), "sysctl": (0, "10", ""),
                             "nproc": (0, "16", "")}
        self.assertEqual(server.physical_cores(), 8)     # lscpu first
        del self.host_replies["lscpu"]
        self.assertEqual(server.physical_cores(), 4)     # then /proc/cpuinfo
        self.cpuinfo(CPUINFO_ARM)
        self.assertEqual(server.physical_cores(), 10)    # then sysctl
        del self.host_replies["sysctl"]
        self.assertEqual(server.physical_cores(), 16)    # then the logical count

    def test_logical_count_last(self):
        self.host_replies = {"nproc": (0, "16", "")}
        self.assertEqual(server.physical_cores(), 16)
        self.host_replies = {}
        self.patch(server.os, "cpu_count", lambda: 6)
        self.assertEqual(server.physical_cores(), 6)
        self.assertEqual(server.logical_cpus(), 6)

    def test_hardware_cpu_kind_follows_the_source_that_answered(self):
        def kind():
            hw = server.hardware_profile("testnet")
            return hw["cpu"], hw["cpu_kind"]

        self.host_replies = {"lscpu": (0, LSCPU_8C16T.strip(), ""), "nproc": (0, "16", "")}
        self.assertEqual(kind(), (8, "physical"))
        del self.host_replies["lscpu"]
        self.cpuinfo(CPUINFO_2S2C2T)
        self.assertEqual(kind(), (4, "physical"))
        self.cpuinfo(CPUINFO_ARM)
        self.host_replies["sysctl"] = (0, "10", "")
        self.assertEqual(kind(), (10, "physical"))
        del self.host_replies["sysctl"]
        self.assertEqual(kind(), (16, "logical"))
        self.assertEqual(server.physical_cores(), 16, "physical_cores keeps its fallback")
        self.host_replies = {}
        self.patch(server.os, "cpu_count", lambda: None)
        self.assertEqual(kind(), (None, None))
        self.assertIsNone(server.physical_cores())

    def test_system_and_preflight_report_both_counts(self):
        self.host_replies = {"lscpu": (0, LSCPU_8C16T.strip(), ""), "nproc": (0, "16", "")}
        system = self.client.get("/api/system").get_json()
        self.assertEqual((system["cpu_cores"], system["cpu_threads"]), ("8", 16))
        pre = self.client.get("/api/setup/preflight").get_json()
        self.assertEqual((pre["cpu_physical"], pre["cpu_threads"]), (8, 16))
        self.assertEqual(pre["hardware"]["cpu"], 8)
        for net in ("testnet", "mainnet"):
            hw = self.client.get("/api/setup/preflight?network=" + net).get_json()["hardware"]
            self.assertEqual(hw["network"], net)
            validator = [t for t in hw["tiers"] if t["role"] == "validator"][0]
            self.assertNotIn("cpu", validator["gaps"],
                             "8 physical cores meet the %s validator tier" % net)


class HardwareTiersTest(ServerTestCase):
    """The preflight's hardware tiers per network. The host is the testnet
    validator, a c3-highcpu-8: 4 physical cores (8 logical CPUs), 16 GB of RAM
    (MemTotal about 15.6 GiB) and a 350 GB disk."""

    RAM_16GB_KB = 16375000              # MemTotal of a 16 GB machine, about 15.6 GiB
    DISK_350GB = 350 * 1000 ** 3        # bytes: disks are sold in decimal GB

    TESTNET_PASS = {"node": (True, []), "rpc": (True, []), "validator": (True, [])}
    MAINNET_C3 = {"node": (False, ["disk"]), "rpc": (False, ["disk"]),
                  "validator": (False, ["cpu", "ram", "disk"])}
    PREFLIGHT_KEYS = {"tpm2", "systemd", "internet", "disk", "docker", "rust", "hardware",
                      "cpu_physical", "cpu_threads"}
    HARDWARE_KEYS = {"network", "cpu", "cpu_kind", "ram_kb", "disk", "tiers",
                     "validator_recommended"}
    NO_VERDICT = {role: (False, []) for role in ("node", "rpc", "validator")}
    MEM_TOTAL_KB = staticmethod(server._mem_total_kb)   # the reader setUp replaces

    def setUp(self):
        super().setUp()
        # cpu: the physical count (None: it cannot be counted); threads: the logical one.
        self.host = {"cpu": 4, "threads": 8, "ram_kb": self.RAM_16GB_KB,
                     "disk_bytes": self.DISK_350GB}
        self.patch(server, "_counted_physical_cores", lambda: self.host["cpu"])
        self.patch(server, "logical_cpus", lambda: self.host["threads"])
        self.patch(server, "_mem_total_kb", lambda: self.host["ram_kb"])
        self.patch(server.shutil, "disk_usage", self.disk_usage)
        self.patch(server, "DEFAULT_DATA_DIR", os.path.join(self.tmp.name, "var-lib-telcoin"))

    def disk_usage(self, path):
        total = self.host["disk_bytes"]
        if total is None:
            raise OSError("cannot stat " + path)
        used = total // 6
        return types.SimpleNamespace(total=total, used=used, free=total - used)

    @staticmethod
    def verdicts(hw):
        return {t["role"]: (t["ok"], t["gaps"]) for t in hw["tiers"]}

    def preflight(self, query=""):
        resp = self.client.get("/api/setup/preflight" + query)
        self.assertEqual(resp.status_code, 200, query)
        body = resp.get_json()
        self.assertEqual(set(body), self.PREFLIGHT_KEYS, query)
        return body

    def test_both_tier_sets_and_their_numbers(self):
        self.assertEqual(server.HW_TIERS, {
            "testnet": (("node", "Full node (follower)", 2, 8, 350),
                        ("rpc", "Public RPC node", 4, 16, 350),
                        ("validator", "Validator (minimum)", 3, 16, 350)),
            "mainnet": (("node", "Full node (follower)", 2, 8, 2000),
                        ("rpc", "Public RPC node", 4, 16, 2000),
                        ("validator", "Validator (minimum)", 8, 32, 2000)),
        })
        self.assertEqual(server.HW_VALIDATOR_RECOMMENDED, {
            "testnet": {"cpu": 4, "ram_gb": 16, "disk_gb": 500, "ecc": False},
            "mainnet": {"cpu": 16, "ram_gb": 64, "disk_gb": 4000, "ecc": True},
        })

    def test_the_profile_applies_one_set_and_names_it(self):
        for net in ("testnet", "mainnet"):
            hw = server.hardware_profile(net)
            self.assertEqual(set(hw), self.HARDWARE_KEYS)
            self.assertEqual((hw["network"], hw["cpu_kind"]), (net, "physical"))
            self.assertEqual([(t["role"], t["label"], t["min_cpu"], t["min_ram_gb"],
                               t["min_disk_gb"]) for t in hw["tiers"]],
                             list(server.HW_TIERS[net]))
            self.assertEqual(hw["validator_recommended"], server.HW_VALIDATOR_RECOMMENDED[net])
            self.assertEqual((hw["cpu"], hw["ram_kb"]), (4, self.RAM_16GB_KB))
            self.assertEqual(hw["disk"], {"path": self.tmp.name, "total_kb": 341796875,
                                          "free_kb": 284830729, "used_pct": 17})

    def test_testnet_is_the_default_and_only_mainnet_reads_as_mainnet(self):
        self.assertEqual(server.hardware_profile()["network"], "testnet")
        for value in ("testnet", "devnet", "bogus", "", None):
            self.assertEqual(server.hardware_profile(value)["network"], "testnet", value)
        self.assertEqual(server.hardware_profile("mainnet")["network"], "mainnet")

    def test_the_testnet_validator_host_meets_testnet_and_misses_mainnet(self):
        self.assertEqual(self.verdicts(server.hardware_profile("testnet")), self.TESTNET_PASS)
        self.assertEqual(self.verdicts(server.hardware_profile("mainnet")), self.MAINNET_C3)

    def test_the_route_reads_the_network_parameter(self):
        cases = (("", "testnet"), ("?network=testnet", "testnet"),
                 ("?network=mainnet", "mainnet"), ("?network=adiri", "testnet"),
                 ("?network=bogus", "testnet"), ("?network=", "testnet"))
        for query, net in cases:
            hw = self.preflight(query)["hardware"]
            self.assertEqual(set(hw), self.HARDWARE_KEYS, query)
            self.assertEqual(hw["network"], net, query)
            self.assertEqual(self.verdicts(hw),
                             self.MAINNET_C3 if net == "mainnet" else self.TESTNET_PASS, query)
        self.assertEqual(self.preflight("?network=mainnet")["cpu_physical"], 4)

    def test_disk_floor_is_decimal_gb_at_the_350_gb_boundary(self):
        # The shell's formula: gb * 1000000000 * 95 / 100 / 1024 kB. In binary GB
        # the floor would be 348651520 kB and a 350 GB disk (341796875 kB) would
        # miss its own tier.
        self.assertEqual(server._hw_disk_floor_kb(350), 324707031)
        self.assertEqual(server._hw_disk_floor_kb(2000), 1855468750)
        self.host["disk_bytes"] = 324707031 * 1024
        self.assertEqual(self.verdicts(server.hardware_profile("testnet")), self.TESTNET_PASS)
        self.host["disk_bytes"] = 324707030 * 1024
        self.assertEqual(self.verdicts(server.hardware_profile("testnet")),
                         {role: (False, ["disk"]) for role in ("node", "rpc", "validator")})

    def test_ram_floor_stays_binary(self):
        self.assertEqual(server._hw_ram_floor_kb(16), 15938355)
        self.assertEqual(self.verdicts(server.hardware_profile("testnet")), self.TESTNET_PASS)
        self.host["ram_kb"] = 15938355
        self.assertEqual(self.verdicts(server.hardware_profile("testnet")), self.TESTNET_PASS)
        self.host["ram_kb"] = 15938354
        self.assertEqual(self.verdicts(server.hardware_profile("testnet")),
                         {"node": (True, []), "rpc": (False, ["ram"]),
                          "validator": (False, ["ram"])})

    def test_ecc_is_recommended_on_mainnet_only(self):
        self.assertIs(self.preflight()["hardware"]["validator_recommended"]["ecc"], False)
        self.assertIs(self.preflight("?network=mainnet")["hardware"]["validator_recommended"]
                      ["ecc"], True)

    def test_an_unreadable_value_is_neither_a_pass_nor_a_gap(self):
        self.host["ram_kb"] = None
        self.assertEqual(self.verdicts(server.hardware_profile("testnet")),
                         {role: (False, []) for role in ("node", "rpc", "validator")})
        self.assertEqual(self.verdicts(server.hardware_profile("mainnet")),
                         {"node": (False, ["disk"]), "rpc": (False, ["disk"]),
                          "validator": (False, ["cpu", "disk"])})
        self.host.update({"ram_kb": self.RAM_16GB_KB, "disk_bytes": None})
        hw = server.hardware_profile("testnet")
        self.assertIsNone(hw["disk"]["total_kb"])
        self.assertEqual(self.verdicts(hw), self.NO_VERDICT)

    def meminfo(self, text):
        path = os.path.join(self.tmp.name, "meminfo")
        with open(path, "w") as f:
            f.write(text)
        self.patch(server, "MEMINFO_PATH", path)
        self.patch(server, "_mem_total_kb", self.MEM_TOTAL_KB)

    def test_a_memtotal_of_zero_is_not_measured(self):
        # check_hardware reads a value that is not a positive integer as "could
        # not check", never as below the minimum.
        self.meminfo("MemTotal:       16375000 kB\nMemFree:  1 kB\n")
        self.assertEqual(server._mem_total_kb(), self.RAM_16GB_KB)
        self.assertEqual(self.verdicts(server.hardware_profile("testnet")), self.TESTNET_PASS)
        for value in ("0", "-5", "x"):
            self.meminfo("MemTotal:       %s kB\n" % value)
            self.assertIsNone(server._mem_total_kb(), value)
            hw = server.hardware_profile("testnet")
            self.assertIsNone(hw["ram_kb"], value)
            self.assertEqual(self.verdicts(hw), self.NO_VERDICT, value)
        self.patch(server, "MEMINFO_PATH", os.path.join(self.tmp.name, "no-meminfo"))
        self.assertIsNone(server._mem_total_kb())

    def test_a_filesystem_of_zero_kb_is_not_measured(self):
        for size in (0, 1023):                       # bytes: 0 kB once divided
            self.host["disk_bytes"] = size
            hw = server.hardware_profile("testnet")
            self.assertEqual(hw["disk"], {"path": self.tmp.name, "total_kb": None,
                                          "free_kb": None, "used_pct": None}, size)
            self.assertEqual(self.verdicts(hw), self.NO_VERDICT, size)
        self.host["disk_bytes"] = 1024               # 1 kB is measured, and far too small
        self.assertEqual(self.verdicts(server.hardware_profile("testnet")),
                         {role: (False, ["disk"]) for role in ("node", "rpc", "validator")})

    def test_cores_are_compared_exactly(self):
        # With the 95 % slack of RAM and disk, 19 cores would pass a 20-core tier
        # (1900 >= 1900); check_hardware compares cores exactly.
        self.patch(server, "HW_TIERS", {"testnet": (("validator", "Validator (minimum)",
                                                     20, 16, 350),)})
        self.host["cpu"] = 19
        self.assertEqual(self.verdicts(server.hardware_profile("testnet")),
                         {"validator": (False, ["cpu"])})
        self.host["cpu"] = 20
        self.assertEqual(self.verdicts(server.hardware_profile("testnet")),
                         {"validator": (True, [])})

    def test_cpu_kind_names_the_count_cpu_is(self):
        hw = server.hardware_profile("testnet")
        self.assertEqual((hw["cpu"], hw["cpu_kind"]), (4, "physical"))
        # Physical cores cannot be counted: the logical count is compared with the
        # tiers, as check_hardware does, and the verdicts do not change.
        self.host["cpu"] = None
        body = self.preflight()
        hw = body["hardware"]
        self.assertEqual(set(hw), self.HARDWARE_KEYS)
        self.assertEqual((hw["cpu"], hw["cpu_kind"]), (8, "logical"))
        self.assertEqual(self.verdicts(hw), self.TESTNET_PASS)
        self.assertEqual((body["cpu_physical"], body["cpu_threads"]), (8, 8))
        self.host["threads"] = None
        hw = server.hardware_profile("testnet")
        self.assertEqual((hw["cpu"], hw["cpu_kind"]), (None, None))
        self.assertEqual(self.verdicts(hw), self.NO_VERDICT)


# ---------------------------------------------------------------------------
# /api/nodes, /api/rpc/status, constants
# ---------------------------------------------------------------------------

class NodesAndStatusTest(ServerTestCase):

    def nodes_json(self, public=False):
        headers = {"X-TN-Dashboard-Public": "1"} if public else {}
        return self.client.get("/api/nodes", headers=headers).get_json()

    def test_operator_path_reports_helper_and_role(self):
        self.nodes = scripts_nodes("validator", role_source="local",
                                   role_checked_at=1790000000, role_address="0x" + "ab" * 20)
        data = self.nodes_json()
        self.assertEqual(data["helper"], {"ok": True, "api": 3, "required": 3, "error": ""})
        self.assertEqual(data["role_source"], "local")
        self.assertEqual(data["role_checked_at"], 1790000000)
        self.assertEqual(data["role_address"], "0x" + "ab" * 20)
        self.assertEqual(data["role"], "validator")

    def test_public_path_reports_neither(self):
        self.nodes = scripts_nodes("validator", role_source="local",
                                   role_checked_at=1790000000)
        data = self.nodes_json(public=True)
        for key in ("helper", "role_source", "role_checked_at", "role_address"):
            self.assertNotIn(key, data)
        self.assertEqual(self.helper_calls(), [], "no helper-version call on the public path")

    def test_role_fields_null_without_a_node(self):
        self.nodes = {t: {"mode": None} for t in server.NODE_TYPES}
        data = self.nodes_json()
        self.assertIsNone(data["role_source"])
        self.assertIsNone(data["role_checked_at"])
        self.assertIsNone(data["role_address"])

    def test_detector_without_a_role_answer_leaves_the_fields_out(self):
        self.nodes = scripts_nodes("observer")      # like ui/dev/serve.py's detector
        data = self.nodes_json()
        self.assertNotIn("role_source", data)
        self.assertIn("helper", data)

    def test_helper_status_cache(self):
        self.assertTrue(server.helper_status()["ok"])
        server.helper_status()
        self.assertEqual(len(self.helper_calls()), 1, "a good answer is cached")

        server._helper_cache.update({"expires": 0.0, "data": None})
        self.helper_replies["helper-version"] = (1, "", "sudo: a password is required")
        bad = server.helper_status()
        self.assertEqual(bad, {"ok": False, "api": None, "required": 3,
                               "error": "sudo: a password is required"})
        self.helper_replies["helper-version"] = (0, "3\n", "")
        self.assertEqual(server.helper_status(), bad, "a failed probe is cached too")
        self.assertEqual(len(self.helper_calls()), 2,
                         "a denied sudo is not repeated on every poll")
        server._helper_cache.update({"expires": 0.0})      # the minute is over
        self.assertTrue(server.helper_status()["ok"])
        self.assertEqual(len(self.helper_calls()), 3)

    def test_helper_status_old_api(self):
        self.helper_replies["helper-version"] = (0, "1", "")
        st = server.helper_status()
        self.assertEqual((st["ok"], st["api"]), (False, 1))
        self.assertIn("API 1", st["error"])
        server._helper_cache.update({"expires": 0.0, "data": None})
        self.helper_replies["helper-version"] = (0, "two", "")
        st = server.helper_status()
        self.assertEqual((st["ok"], st["api"]), (False, None))

    def test_helper_status_newer_api(self):
        self.helper_replies["helper-version"] = (0, "4", "")
        st = server.helper_status()
        self.assertEqual(st, {"ok": True, "api": 4, "required": 3, "error": ""})

    def test_rpc_status_meta_domain_and_pass_through(self):
        full = {"installed": True, "running": True, "enabled": True,
                "domain": "node7.example.com", "advertised_http": "https://node7.example.com",
                "advertised_ws": "", "ws_listening": False, "block_stale": True}
        self.helper_replies["rpc-status"] = (0, "warning: x\n" + json.dumps(full), "")
        data = self.client.get("/api/rpc/status").get_json()
        self.assertEqual(data["meta_domain"], "node7.example.com")
        for key in ("advertised_http", "advertised_ws", "ws_listening", "block_stale"):
            self.assertEqual(data[key], full[key])

        self.helper_replies["rpc-status"] = (0, json.dumps({"installed": True}), "")
        data = self.client.get("/api/rpc/status").get_json()
        for key in ("advertised_http", "advertised_ws", "ws_listening", "block_stale"):
            self.assertNotIn(key, data)

        self.helper_replies["rpc-status"] = (1, "", "boom")
        server.clear_meta_cache()
        self.helper_replies["meta-cat"] = (1, "", "no meta")
        data = self.client.get("/api/rpc/status").get_json()
        self.assertEqual((data["installed"], data["error"], data["meta_domain"]),
                         (False, "boom", ""))

    def test_status_readers_take_the_last_json_object(self):
        self.helper_replies["caddy-status"] = (0, 'note\n{"installed": true, "domain": "d.e"}', "")
        self.assertEqual(self.client.get("/api/caddy/status").get_json()["domain"], "d.e")
        self.helper_replies["update-check"] = (0, 'log line\n{"latest_ref": "v9"}', "")
        body = self.client.get("/api/update/status/observer").get_json()
        self.assertEqual(body["latest_ref"], "v9")
        self.assertEqual(body["quorum"], {"available": True, "rc": 0, "detail": ""})

    def test_endpoint_constants(self):
        self.assertEqual(server.NETWORK_PUBLIC_RPC[2017], ["https://rpc.adiri.tel"])
        self.assertFalse(hasattr(server, "NETWORK_PUBLIC_WS"))
        self.assertNotIn("scan.telcoin.network", read(SERVER_PY))

    def test_jaeger_service_preference(self):
        rs = server.resolve_service
        self.assertEqual(rs(["telcoin-observer-A", "telcoin", "telcoin-B"]), "telcoin")
        self.assertEqual(rs(["telcoin-validator-Z", "telcoin-QCZPqMY2zfp", "jaeger-all-in-one"]),
                         "telcoin-QCZPqMY2zfp")
        # A legacy name that sorts first still loses to a current one.
        self.assertEqual(rs(["telcoin-zKq3", "telcoin-observer-A"]), "telcoin-zKq3")
        self.assertEqual(rs(["telcoin-validator-Z", "telcoin-observer-A"]), "telcoin-observer-A")
        self.assertIsNone(rs(["jaeger-all-in-one", "telcoinx"]))
        self.assertIsNone(rs([]))


# ---------------------------------------------------------------------------
# Refs that reach git or update-node.sh never start with "-"
# ---------------------------------------------------------------------------

class RefValidationTest(ServerTestCase):
    """An update ref, and a source setup's build ref, is a release tag of the
    node's network: vX.Y.Z-adiri on testnet, vX.Y.Z on mainnet."""

    def prepare(self, ref, network="testnet"):
        self.helper_replies["meta-cat"] = (0, f"NETWORK={network}\n", "")
        server.clear_meta_cache()
        self.calls.clear()
        return self.client.post("/api/update/prepare/observer", json={"ref": ref}, buffered=True)

    def action_calls(self):
        """Helper calls other than the meta-cat read that finds the network."""
        return [c for c in self.helper_calls() if c[3] != "meta-cat"]

    def test_update_prepare_refuses_anything_but_a_release_tag(self):
        for ref in ("-v0.15.0", "--help", "-", "", "v0.15.0 adiri", "v0.15.0;id", "main",
                    "feature/epoch-wait", "0.15.0", "v1.2-", "v0.15.0",
                    "5535ef1f0425973bd81ef3162f3d07219c3456d0", "v0.15.0-adiri-hotfix"):
            with self.subTest(ref=ref):
                resp = self.prepare(ref)
                self.assertEqual(resp.status_code, 400)
                self.assertIn("release tag", resp.get_json()["error"])
                self.assertEqual(self.action_calls(), [], "a refused ref never reaches the helper")

    def test_update_prepare_accepts_release_tags(self):
        for ref, net in (("v0.15.0-adiri", "testnet"), ("v0.16.1-adiri", "adiri"),
                         ("v1.0.0", "mainnet")):
            with self.subTest(ref=ref):
                resp = self.prepare(ref, net)
                self.assertEqual(resp.status_code, 200)
                self.assertEqual(self.action_calls(),
                                 [["sudo", "-n", HELPER_PATH, "update-prepare", ref]])

    def test_update_prepare_follows_the_network(self):
        self.assertEqual(self.prepare("v1.0.0-adiri", "mainnet").status_code, 400)
        self.assertEqual(self.prepare("v1.0.0", "testnet").status_code, 400)
        self.assertEqual(self.prepare("v1.0.0", "devnet").status_code, 400)
        resp = self.prepare("v0.2.0-devnet", "devnet")
        self.assertEqual(resp.status_code, 400, "the UI does not update a devnet node")
        self.assertIn("cannot tell this node's network", resp.get_json()["error"])
        self.assertEqual(self.action_calls(), [])

    def test_update_prepare_and_apply_refuse_get(self):
        self.assertEqual(self.client.get("/api/update/prepare/observer?ref=v0.15.0-adiri").status_code, 405)
        self.assertEqual(self.client.get("/api/update/apply/observer").status_code, 405)
        self.assertEqual(self.helper_calls(), [])

    def test_setup_build_ref_is_a_release_tag(self):
        with mock.patch.dict(os.environ, {}, clear=True):
            for bad in ("-v0.15.0", "main", "v1.0.0"):
                with self.subTest(ref=bad):
                    env, err = server._setup_env(dict(FULL_SETUP, install_method="source",
                                                      build_ref=bad), want_passphrase=True)
                    self.assertIsNone(env)
                    self.assertEqual(err, "build ref must be a testnet release tag")
            env, err = server._setup_env(dict(FULL_SETUP, install_method="source",
                                              build_ref="v0.15.0-adiri"), want_passphrase=True)
            self.assertIsNone(err)
            self.assertEqual(env["TN_SETUP_BUILD_REF"], "v0.15.0-adiri")


if __name__ == "__main__":
    unittest.main()
