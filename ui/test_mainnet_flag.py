#!/usr/bin/env python3
"""The Node Manager UI's mainnet switches follow the library's.

`readonly TN_MAINNET_ENABLED=<0|1>` in lib/common.sh decides whether a script
release offers mainnet (the network menu, setup-node.sh --json, the UI helper's
setup). ui/server.py keeps its own TN_MAINNET_ENABLED (no mainnet image is looked
up while it is False) and the page its SETUP_MAINNET_ENABLED (the wizard's
mainnet card). The release that flips the library line flips both; these tests
fail when one of them is left behind.

The chain ids are twins too: `readonly {TESTNET,MAINNET,DEVNET}_CHAIN_ID="<id>"` in
lib/common.sh and the keys of NETWORKS in ui/server.py name the same chains.
TN_UI_TEST_LIB_COMMON points that check at another copy of lib/common.sh (a
check of the test itself); without it the repository's file is read.

The flip constants are tied to the flag too: while `readonly TN_MAINNET_ENABLED=1`,
MAINNET_CHAIN_CONFIGS_TAG, the three MAINNET_*_SHA256 pins,
MAINNET_BOOTSTRAP_SERVERS_SHA256, MAINNET_TRUSTED_NODES_SHA256,
MAINNET_COMMITTEE_PEERS_SHA256 and MIN_SOURCE_VERSION_MAINNET in lib/common.sh
and GW_MAINNET_IMAGE_PIN with GW_MAINNET_PIN_RELEASE in lib/gateway.sh must all
be set; the test names each one left empty. It checks presence only:
tools/check-gateway-pin.sh checks the gateway pin against the signed release.

No network, no sudo. Python 3.10 or later with Flask (ui/requirements.txt):

    python3 -m unittest discover -s ui -p 'test_*.py'
"""

import os
import re
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import server  # noqa: E402

LIB_COMMON = os.path.join(os.path.dirname(HERE), "lib", "common.sh")
INDEX = os.path.join(HERE, "static", "index.html")

TIE = ("TN_MAINNET_ENABLED in lib/common.sh, TN_MAINNET_ENABLED in ui/server.py and "
       "SETUP_MAINNET_ENABLED in ui/static/index.html must change together, in the "
       "release that offers mainnet")

_LIB_LINE = re.compile(r"^readonly TN_MAINNET_ENABLED=(.*)$", re.M)
_PAGE_LINE = re.compile(r"^const SETUP_MAINNET_ENABLED = (.*);$", re.M)


def read(path):
    with open(path, encoding="utf-8") as f:
        return f.read()


def library_flag(text):
    """True or False from the one `readonly TN_MAINNET_ENABLED=0|1` line of a
    lib/common.sh text. ValueError when the line is missing, doubled or holds
    anything else."""
    found = _LIB_LINE.findall(text)
    if len(found) != 1:
        raise ValueError("lib/common.sh needs exactly one 'readonly TN_MAINNET_ENABLED=0|1' "
                         "line, found %d" % len(found))
    if found[0] not in ("0", "1"):
        raise ValueError("TN_MAINNET_ENABLED in lib/common.sh is %r, not 0 or 1" % found[0])
    return found[0] == "1"


def page_flag(text):
    """True or False from the page's `const SETUP_MAINNET_ENABLED = true|false;`."""
    found = _PAGE_LINE.findall(text)
    if len(found) != 1 or found[0] not in ("true", "false"):
        raise ValueError("index.html needs exactly one 'const SETUP_MAINNET_ENABLED = "
                         "true|false;' line, found %r" % found)
    return found[0] == "true"


def drift(lib_text, server_value, page_text):
    """'' when the server and the page follow the library, else what differs."""
    lib = library_flag(lib_text)
    out = []
    if server_value is not lib:
        out.append("ui/server.py TN_MAINNET_ENABLED is %s, the library's is %d"
                   % (server_value, lib))
    if page_flag(page_text) is not lib:
        out.append("index.html SETUP_MAINNET_ENABLED is %s, the library's is %d"
                   % (str(page_flag(page_text)).lower(), lib))
    return "; ".join(out + [TIE]) if out else ""


def lib_text(value):
    return ("readonly MAINNET_RPC_URL=\"https://rpc.telcoin.network\"\n"
            "readonly TN_MAINNET_ENABLED=%s\n"
            "tn_mainnet_enabled() {\n    [[ \"$TN_MAINNET_ENABLED\" == \"1\" ]]\n}\n" % value)


def page_text(value):
    return "const SETUP_MAINNET_ENABLED = %s;\n" % ("true" if value else "false")


class MainnetFlagTieTest(unittest.TestCase):

    def test_the_server_follows_the_library(self):
        self.assertIsInstance(server.TN_MAINNET_ENABLED, bool)
        self.assertIs(server.TN_MAINNET_ENABLED, library_flag(read(LIB_COMMON)), TIE)

    def test_the_page_follows_the_library(self):
        self.assertIs(page_flag(read(INDEX)), library_flag(read(LIB_COMMON)), TIE)

    def test_the_repository_has_no_drift(self):
        self.assertEqual(drift(read(LIB_COMMON), server.TN_MAINNET_ENABLED, read(INDEX)), "")

    def test_both_library_values_are_read_and_drift_is_caught_either_way(self):
        for value, on in (("0", False), ("1", True)):
            with self.subTest(value=value):
                self.assertIs(library_flag(lib_text(value)), on)
                self.assertEqual(drift(lib_text(value), on, page_text(on)), "")
                msg = drift(lib_text(value), not on, page_text(on))
                self.assertIn("ui/server.py TN_MAINNET_ENABLED is %s" % (not on), msg)
                self.assertIn("must change together", msg)
                msg = drift(lib_text(value), on, page_text(not on))
                self.assertIn("index.html SETUP_MAINNET_ENABLED", msg)
                self.assertIn("must change together", msg)

    def test_a_missing_doubled_or_odd_library_line_is_an_error(self):
        for text in ("", "TN_MAINNET_ENABLED=1\n", "readonly TN_MAINNET_ENABLED=true\n",
                     'readonly TN_MAINNET_ENABLED="1"\n', "readonly TN_MAINNET_ENABLED=1 # on\n",
                     lib_text("0") + lib_text("0")):
            with self.subTest(text=text):
                with self.assertRaises(ValueError):
                    library_flag(text)


LIB_GATEWAY = os.path.join(os.path.dirname(HERE), "lib", "gateway.sh")
FLIP = ("the release that sets TN_MAINNET_ENABLED=1 must also set MAINNET_CHAIN_CONFIGS_TAG, "
        "the three MAINNET_*_SHA256 pins, MAINNET_BOOTSTRAP_SERVERS_SHA256, "
        "MAINNET_TRUSTED_NODES_SHA256, MAINNET_COMMITTEE_PEERS_SHA256 and "
        "MIN_SOURCE_VERSION_MAINNET in lib/common.sh and GW_MAINNET_IMAGE_PIN with "
        "GW_MAINNET_PIN_RELEASE in lib/gateway.sh")

# The flip constants: empty until the launch release, which sets every one of them
# in the change that flips the flag. The bootstrap-servers pin is among them because
# chain-configs/mainnet/bootstrap_servers.yaml exists upstream (telcoin-network
# #1848), so the launch tag carries it and tn_chain_configs_from_tag refuses a
# mainnet install without the pin. The trusted-nodes and committee-peers pins
# joined them after the flip, for the same reason: the launch tag v1.0.0 carries
# trusted_nodes.yaml and committee_peers.yaml, and a tag that carries either with
# no pin is refused (this repository's #105). MIN_SOURCE_VERSION_MAINNET carries a trailing
# comment, so each library line allows one: the quoted value alone is read. The
# gateway keeps its pin and release on one line.
_LIB_NAMES = ("MAINNET_CHAIN_CONFIGS_TAG", "MAINNET_GENESIS_SHA256", "MAINNET_COMMITTEE_SHA256",
              "MAINNET_PARAMETERS_SHA256", "MAINNET_BOOTSTRAP_SERVERS_SHA256",
              "MAINNET_TRUSTED_NODES_SHA256", "MAINNET_COMMITTEE_PEERS_SHA256",
              "MIN_SOURCE_VERSION_MAINNET")
_GW_NAMES = ("GW_MAINNET_IMAGE_PIN", "GW_MAINNET_PIN_RELEASE")
_FLIP_NAMES = _LIB_NAMES + _GW_NAMES
_FLIP_LINES = tuple(
    ("lib/common.sh", (name,), re.compile(r'^readonly %s="([^"]*)"(?:\s+#.*)?$' % name, re.M))
    for name in _LIB_NAMES
) + (("lib/gateway.sh", _GW_NAMES,
      re.compile(r'^GW_MAINNET_IMAGE_PIN="([^"]*)" GW_MAINNET_PIN_RELEASE="([^"]*)"$', re.M)),)


def flip_gaps(lib_text, gateway_text):
    """The flip constants left empty while the library's TN_MAINNET_ENABLED is 1,
    in _FLIP_NAMES order; [] while it is 0. ValueError, in both states, when a
    constant's line is missing or doubled, so the parse itself is proven on
    today's tree."""
    texts = {"lib/common.sh": lib_text, "lib/gateway.sh": gateway_text}
    values = []
    for where, names, line in _FLIP_LINES:
        found = line.findall(texts[where])
        if len(found) != 1:
            raise ValueError("%s needs exactly one line for %s, found %d"
                             % (where, " with ".join(names), len(found)))
        got = found[0] if isinstance(found[0], tuple) else (found[0],)
        values.extend(zip(names, got))
    if not library_flag(lib_text):
        return []
    return [name for name, value in values if value == ""]


def flip_texts(flag, **values):
    """A lib/common.sh text at TN_MAINNET_ENABLED=flag and a lib/gateway.sh text,
    with the flip constants at values (name -> value; the rest empty)."""
    v = dict.fromkeys(_FLIP_NAMES, "")
    v.update(values)
    lib = lib_text(flag) + "".join(
        'readonly %s="%s"\n' % (name, v[name]) for name in _LIB_NAMES[:-1])
    lib += 'readonly MIN_SOURCE_VERSION_MAINNET="%s"  # the floor\n' % v["MIN_SOURCE_VERSION_MAINNET"]
    gateway = ('GW_TESTNET_IMAGE_PIN="x" GW_TESTNET_PIN_RELEASE="y"\n'
               'GW_MAINNET_IMAGE_PIN="%s" GW_MAINNET_PIN_RELEASE="%s"\n'
               % (v["GW_MAINNET_IMAGE_PIN"], v["GW_MAINNET_PIN_RELEASE"]))
    return lib, gateway


_SET = {
    "MAINNET_CHAIN_CONFIGS_TAG": "v1.0.0",
    "MAINNET_GENESIS_SHA256": "a" * 64,
    "MAINNET_COMMITTEE_SHA256": "b" * 64,
    "MAINNET_PARAMETERS_SHA256": "c" * 64,
    "MAINNET_BOOTSTRAP_SERVERS_SHA256": "d" * 64,
    "MAINNET_TRUSTED_NODES_SHA256": "f" * 64,
    "MAINNET_COMMITTEE_PEERS_SHA256": "0" * 64,
    "MIN_SOURCE_VERSION_MAINNET": "v1.0.0",
    "GW_MAINNET_IMAGE_PIN": "ghcr.io/example/gateway@sha256:" + "e" * 64,
    "GW_MAINNET_PIN_RELEASE": "v1.0.0",
}


class MainnetFlipTieTest(unittest.TestCase):

    def test_the_repository_has_no_gaps(self):
        self.assertEqual(flip_gaps(read(LIB_COMMON), read(LIB_GATEWAY)), [], FLIP)

    def test_a_flipped_library_with_every_constant_set_has_no_gaps(self):
        self.assertEqual(flip_gaps(*flip_texts("1", **_SET)), [])

    def test_a_flipped_library_names_each_empty_constant(self):
        for name in _FLIP_NAMES:
            with self.subTest(name=name):
                values = dict(_SET, **{name: ""})
                self.assertEqual(flip_gaps(*flip_texts("1", **values)), [name])

    def test_an_unflipped_library_with_every_constant_empty_has_no_gaps(self):
        self.assertEqual(flip_gaps(*flip_texts("0")), [])

    def test_a_missing_or_doubled_constant_line_is_an_error(self):
        for flag in ("0", "1"):
            lib, gateway = flip_texts(flag, **_SET)
            for name in _LIB_NAMES:
                line = re.search(r"^readonly %s=.*\n" % name, lib, re.M).group(0)
                for text in (lib.replace(line, ""), lib.replace(line, line + line)):
                    with self.subTest(flag=flag, name=name, text=text):
                        with self.assertRaises(ValueError):
                            flip_gaps(text, gateway)
            for text in ("", gateway + gateway):
                with self.subTest(flag=flag, gateway=text):
                    with self.assertRaises(ValueError):
                        flip_gaps(lib, text)


CHAIN_LIB = os.environ.get("TN_UI_TEST_LIB_COMMON") or LIB_COMMON
CHAIN_TIE = ("the *_CHAIN_ID constants in lib/common.sh and the keys of NETWORKS in "
             "ui/server.py must change together")


def library_chain_ids(text):
    """[(slug, chain id)] for testnet, mainnet and devnet from the one
    `readonly <NET>_CHAIN_ID="<digits>"` line each of a lib/common.sh text.
    ValueError when a line is missing, doubled or not a decimal number."""
    out = []
    for slug in ("devnet", "mainnet", "testnet"):
        found = re.findall(r'^readonly %s_CHAIN_ID="([0-9]+)"$' % slug.upper(), text, re.M)
        if len(found) != 1:
            raise ValueError('lib/common.sh needs exactly one \'readonly %s_CHAIN_ID="<digits>"\' '
                             "line, found %d" % (slug.upper(), len(found)))
        out.append((slug, int(found[0])))
    return out


def server_chain_ids():
    """[(slug, chain id)] of NETWORKS in ui/server.py, sorted by slug."""
    return sorted((m["slug"], cid) for cid, m in server.NETWORKS.items())


class ChainIdTieTest(unittest.TestCase):

    def test_the_server_keys_the_library_chain_ids(self):
        self.assertEqual(server_chain_ids(), library_chain_ids(read(CHAIN_LIB)), CHAIN_TIE)

    def test_the_library_lines_are_read_and_an_odd_one_is_an_error(self):
        good = ('readonly TESTNET_CHAIN_ID="2017"\nreadonly MAINNET_CHAIN_ID="731"\n'
                'readonly DEVNET_CHAIN_ID="32285"\n')
        self.assertEqual(library_chain_ids(good),
                         [("devnet", 32285), ("mainnet", 731), ("testnet", 2017)])
        for text in (good.replace('"731"', '"0x2db"'), good.replace('"731"', "731"),
                     good.replace("readonly MAINNET", "MAINNET"), good + good):
            with self.subTest(text=text):
                with self.assertRaises(ValueError):
                    library_chain_ids(text)


if __name__ == "__main__":
    unittest.main()
