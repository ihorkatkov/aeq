"""Integration tests with an isolated home and a mock of Mac/Control.swift."""
import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest.mock import patch
import uuid

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Agent"))
import aeq as app  # noqa: E402


def identifier():
    return str(uuid.uuid4()).upper()


class AgentTest(unittest.TestCase):
    def setUp(self):
        location = tempfile.TemporaryDirectory()
        self.addCleanup(location.cleanup)
        self.home = Path(location.name)
        self.root = self.home / "Library/Application Support/AEQ/Control"
        self.root.mkdir(parents=True, mode=0o700)
        self.session = self.root / identifier()
        self.session.mkdir(mode=0o700)
        self.marker = self.root / "active"
        self.marker.write_text(self.session.name)
        self.marker.chmod(0o600)
        control = patch.object(app, "CONTROL", self.root)
        control.start()
        self.addCleanup(control.stop)
        self.revisions = [identifier() for _ in range(40)]
        self.seen = []
        self.failure = None

    def responder(self):
        done = threading.Event()

        def run():
            flat = dict(preset="flat", bass=0, presence=0, air=0, width=1, crossfeed=0)
            state = dict(output="Headphones", active=True, bypass=False, current=flat.copy(),
                         sampleRate=48000, revision=self.revisions[0])
            while not done.wait(0.005):
                for path in self.session.glob("*.request"):
                    try:
                        self.assertTrue(app.is_uuid(path.stem))
                        self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
                        request = json.loads(path.read_text())
                        self.assertLess(path.stat().st_size, 4096)
                        self.assertTrue(0 < request.pop("expires") - time.time() <= 4.1)
                        self.seen.append(request)
                        op = request["op"]
                        if op not in ("status", "pairing") and request.get("revision") != state["revision"]:
                            message = {"error": "Settings or output changed. Read status first."}
                        else:
                            if op == "preview":
                                state["current"].update(request["patch"])
                                state["bypass"] = False
                            if op == "compare":
                                state["bypass"] = request["original"]
                            if op == "stream":
                                state.update(streaming=request["enabled"], muted=False, lan=False)
                            if op == "playback":
                                state.update(shuffle=request.get("shuffle", state.get("shuffle", False)),
                                             repeat=request.get("repeat", state.get("repeat", "off")), queueCount=3)
                            if op == "restore":
                                state.update(current=flat.copy(), bypass=False)
                            if op not in ("status", "pairing"):
                                state["revision"] = self.revisions[len(self.seen) - 1]
                            message = {"state": state}
                        tmp = path.with_suffix(".tmp")
                        tmp.write_text(json.dumps(message))
                        tmp.chmod(0o600)
                        tmp.replace(path.with_suffix(".reply"))
                        path.unlink(missing_ok=True)
                    except Exception as error:
                        self.failure = error
                        return

        thread = threading.Thread(target=run, daemon=True)
        thread.start()
        self.addCleanup(thread.join)
        self.addCleanup(done.set)

    def cli(self, *args, data="", ok=True):
        result = subprocess.run([sys.executable, "-B", app.__file__, *args],
                                input=data, capture_output=True, timeout=7, text=True,
                                env={**os.environ, "HOME": str(self.home), "AEQ_LIBRARY_TOKEN": ""})
        if self.failure:
            raise self.failure
        self.assertEqual(result.returncode == 0, ok, result.stderr)
        self.assertNotIn("Traceback", result.stderr)
        if ok:
            self.assertEqual(result.stderr, "")
            if args[0] == "mcp":
                return [json.loads(line) for line in result.stdout.splitlines()]
            return json.loads(result.stdout)
        return result.stderr

    def test_controls(self):
        self.responder()
        audio = self.home / "sample.flac"
        audio.touch()
        for transport in ("CLI", "MCP"):
            server = app.Server()
            def call(op, **args):
                if transport == "MCP":
                    result = server.handle(dict(jsonrpc="2.0", id=1, method="tools/call",
                                                params=dict(name="aeq_" + op, arguments=args)))["result"]
                    self.assertFalse(result.get("isError"))
                    return json.loads(result["content"][0]["text"])
                flags = []
                for key, value in args.items():
                    if key == "paths":
                        flags.extend(value)
                    else:
                        flags.extend(["--" + {"trackId": "track-id", "tunnelUrl": "tunnel-url"}.get(key, key),
                                      ("on" if value else "off") if type(value) is bool else value])
                return self.cli(op, *flags)
            rev = call("pairing")["revision"]
            for op, args in [
                    ("stream", dict(enabled=True, mute=True, tunnelUrl="https://stream.example.org")),
                    ("stream", dict(enabled=False)), ("enhance", dict(enabled=True)),
                    ("enhance", dict(enabled=False)), ("playback", dict(action="play", trackId="a"*64)),
                    ("playback", dict(shuffle=True, repeat="one")),
                    ("playback", dict(shuffle=False, repeat="all", action="next")),
                    ("playback", dict(repeat="off")),
                    *[("playback", dict(action=a)) for a in ("pause", "next", "prev")]]:
                state = call(op, revision=rev, **args)
                if "repeat" in args:
                    self.assertEqual(state["repeat"], args["repeat"])
                    self.assertEqual(state["shuffle"], args.get("shuffle", False))
                    self.assertEqual(state["queueCount"], 3)
                self.assertEqual(self.seen[-1], dict(op=op, revision=rev, **args))
                rev = state["revision"]
            call("library_import", paths=[str(audio)])
            self.assertEqual(self.seen[-1], dict(op="library_import", paths=[str(audio)], revision=rev))
            self.cli("enhance", "--enabled", "off", "--revision", rev, ok=False)
        for args in [{}, {"repeat": "bad"}, {"shuffle": 1}, {"shuffle": True, "trackId": "a"*64}]:
            with self.assertRaises(ValueError):
                app.command("playback", dict(revision=rev, **args))
        for url in ("http://example.org", "https://name@studio.local", "https://example.org?q=x"):
            with self.assertRaises(ValueError):
                app.command("stream", dict(revision=rev, enabled=True, tunnelUrl=url))

    def test_playback_contract(self):
        schema = app.tool("playback")["inputSchema"]
        self.assertNotIn("anyOf", schema)
        self.assertEqual(schema["required"], ["revision"])
        with patch.object(app, "transact", return_value={"repeat": "one"}):
            with self.assertRaisesRegex(app.ControlError, "Playback mode mismatch"):
                app.exchange(dict(op="playback", shuffle=True))
            with self.assertRaisesRegex(app.ControlError, "Playback mode mismatch"):
                app.exchange(dict(op="playback", repeat="all"))

    def test_stream(self):
        self.responder()
        rev = self.cli("status")["revision"]
        for flag in ("on", "off"):
            state = self.cli("stream", "--revision", rev, "--enabled", flag)
            self.assertEqual(state["streaming"], flag == "on")
            self.assertFalse(state["lan"])
            rev = state["revision"]

    def test_cli_roundtrip(self):
        self.responder()
        rev = self.cli("status")["revision"]
        state = self.cli("preview", "--revision", rev, "--bass", "-1.5", "--preset", "deep")
        self.assertEqual(state["current"]["bass"], -1.5)
        self.assertEqual(self.seen[-1], {"op": "preview", "revision": rev,
                                         "patch": {"bass": -1.5, "preset": "deep"}})
        self.assertIn("changed", self.cli("restore", "--revision", rev, ok=False))
        for value in ("on", "off"):
            state = self.cli("compare", "--revision", state["revision"], "--original", value)
            self.assertEqual(state["bypass"], value == "on")
        reset = self.cli("restore", "--revision", state["revision"])
        self.assertEqual(reset["current"]["preset"], "flat")
        self.assertEqual(list(self.session.iterdir()), [])

    def test_mcp_roundtrip(self):
        self.responder()
        rev = self.revisions[0]
        messages = [
            ("initialize", {"protocolVersion": "2025-06-18"}),
            ("ping", {}), ("tools/list", {}),
            ("tools/call", {"name": "aeq_restore", "arguments": {"revision": rev}}),
            ("tools/call", {"name": "aeq_status"}),
            ("tools/call", {"name": "aeq_preview", "arguments": {"revision": rev, "air": 1}}),
            ("tools/call", {"name": "aeq_compare",
                            "arguments": {"revision": self.revisions[1], "original": True}}),
            ("tools/call", {"name": "aeq_restore", "arguments": {"revision": self.revisions[2]}}),
            ("tools/call", {"name": "aeq_save"}), ("unknown", {}),
        ]
        lines = [json.dumps({"jsonrpc": "2.0", "id": i, "method": op, "params": params})
                 for i, (op, params) in enumerate(messages)]
        lines.insert(1, '{"jsonrpc":"2.0","method":"notifications/initialized"}')
        lines.extend(['{"jsonrpc":"2.0","method":"tools/call","params":{"name":"aeq_status"}}',
                      'invalid', '{"id":0,"id":1}'])
        results = self.cli("mcp", data="\n".join(lines) + "\n")
        self.assertEqual([x["id"] for x in results], list(range(10)) + [None, None])
        self.assertEqual(results[0]["result"]["protocolVersion"], "2025-06-18")
        self.assertEqual(results[1]["result"], {})
        self.assertEqual({t["name"] for t in results[2]["result"]["tools"]},
                         {"aeq_stream", "aeq_pairing", "aeq_enhance", "aeq_playback", "aeq_library_import", "aeq_status", "aeq_preview", "aeq_compare", "aeq_restore"})
        self.assertTrue(results[3]["result"]["isError"])
        states = [json.loads(x["result"]["content"][0]["text"]) for x in results[4:8]]
        self.assertEqual(states[1]["current"]["air"], 1)
        self.assertTrue(states[2]["bypass"])
        self.assertEqual(states[3]["current"]["air"], 0)
        self.assertEqual([r["error"]["code"] for r in results[8:]], [-32602, -32601, -32700, -32700])
        self.assertEqual([r["op"] for r in self.seen], ["status", "preview", "compare", "restore"])

    def test_mcp_oversized_input_recovery(self):
        data = "x" * (2 * app.MAX_LINE) + '\n{"jsonrpc":"2.0","method":"ping","id":9}\n'
        first, second = self.cli("mcp", data=data)
        self.assertEqual(first["error"]["code"], -32600)
        self.assertEqual(second, {"jsonrpc": "2.0", "id": 9, "result": {}})

    def test_legacy_effects_rejected_before_mutation(self):
        self.responder()
        with self.assertRaisesRegex(app.ControlError, "Restart"):
            app.exchange(dict(op="preview", revision=self.revisions[0],
                              patch=dict(space=.4, presence=1)))
        self.assertEqual(self.seen, [{"op":"status"}])

    def test_strict_arguments(self):
        rev = self.revisions[0]
        for extra in ({}, {"preset": "fake"}, {"air": True}, {"bass": 6.1}, {"width": 0.4}, {"space": 1.01}, {"boost": -0.1},
                      {"presence": "1"}, {"crossfeed": -1}, {"air": float("nan")}, {"save": 1}):
            with self.subTest(extra=extra), self.assertRaises(ValueError):
                app.command("preview", {"revision": rev, **extra})
        for operation, args in [("restore", {}), ("restore", {"revision": "not-a-uuid"}),
                                ("status", {"path": "x"}), ("compare", {"revision": rev, "original": 1})]:
            with self.assertRaises(ValueError):
                app.command(operation, args)
        self.cli("preview", "--revision", rev, "--air", "nan", ok=False)
        self.cli("preview", "--revision", rev, "--bas", "1", ok=False)
        self.assertEqual(list(self.session.iterdir()), [])

    def test_private_directories_and_marker(self):
        request = {"op": "status"}
        for path in (self.root, self.session, self.marker):
            orig = stat.S_IMODE(path.stat().st_mode)
            path.chmod(0o777)
            with self.assertRaises(app.ControlError):
                app.exchange(request)
            path.chmod(orig)
        self.marker.chmod(0o644)
        with self.assertRaises(app.ControlError):
            app.exchange(request)
        self.marker.chmod(0o600)
        self.marker.write_text("../escape")
        with self.assertRaises(app.ControlError):
            app.exchange(request)
        self.marker.unlink()
        self.assertIn("Open AEQ", self.cli("status", ok=False))
        target = self.home / "target"
        target.write_text(self.session.name)
        self.marker.symlink_to(target)
        with self.assertRaises(app.ControlError):
            app.exchange(request)
        self.marker.unlink()
        self.marker.write_text(self.session.name)
        self.marker.chmod(0o600)
        alternate = self.home / "real"
        self.session.rename(alternate)
        self.session.symlink_to(alternate)
        with self.assertRaises(app.ControlError):
            app.exchange(request)

    def test_private_fields(self):
        state = dict(output="Test", active=True, bypass=False, current=dict(
            preset="flat", bass=0, presence=0, air=0, width=1, crossfeed=0),
            sampleRate=48000, revision=identifier(), streaming=True)
        secret = uuid.uuid4().hex + uuid.uuid4().hex
        address = "https://stream.example.org/a+b"
        link = "aeq://pair?url=" + address + "&token=" + secret
        for fields in (dict(token=secret), dict(tunnelUrl=address),
                       dict(token=secret, tunnelUrl=address, pairingLink=link)):
            raw = json.dumps({"state": dict(state, **fields)}).encode()
            for op in ("stream", "pairing"):
                self.assertTrue(app.decode_reply(raw, op)["streaming"])
            for op in ("status", "preview", "playback", "enhance", "library_import"):
                with self.assertRaises(app.ControlError):
                    app.decode_reply(raw, op)
        for op in ("stream", "pairing"):
            for extra in (dict(streaming=False, token=identifier()), dict(port=65536),
                          dict(pairingLink="invalid"), dict(token=1), dict(importStatus=0)):
                with self.assertRaises(app.ControlError):
                    app.decode_reply(json.dumps({"state": dict(state, **extra)}).encode(), op)
        sensitive = identifier()
        self.assertNotIn(sensitive, self.cli("stream", "--enabled", sensitive, ok=False))

    def test_reply_and_timeout(self):
        with patch.object(app, "TTL", 0.05), self.assertRaisesRegex(app.ControlError, "confirmation"):
            app.exchange({"op": "status"})
        self.assertEqual(list(self.session.iterdir()), [])
        for bad in [b"{}", b"null", b'{"state":{"active":true}}', b'{"error":1}']:
            with self.assertRaises(app.ControlError):
                app.decode_reply(bad)
        with app.directory(self.session) as folder:
            target = self.session / "data"
            target.write_bytes(b"012345")
            target.chmod(0o644)
            with self.assertRaises(app.ControlError):
                app.read_file(folder, "data", 16)
            target.chmod(0o600)
            self.assertEqual(app.read_file(folder, "data", 16), b"012345")
            (self.session / "link").symlink_to(target)
            with self.assertRaises(OSError):
                app.read_file(folder, "link", 16)
            with self.assertRaises(app.ControlError):
                app.read_file(folder, "data", 4)
            os.mkfifo(self.session / "fifo")
            with self.assertRaises(app.ControlError):
                app.read_file(folder, "fifo", 16)


if __name__ == "__main__":
    unittest.main()
