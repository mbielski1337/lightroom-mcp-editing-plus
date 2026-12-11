import argparse
import base64
import json
import os
import queue
import shutil
import socket
import stat
import subprocess
import sys
import tempfile
import threading
import time

TESTS_DIR = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(TESTS_DIR)
SERVER_SCRIPT = os.path.join(REPO, "server", "lrmep_server.py")
if TESTS_DIR not in sys.path:
    sys.path.insert(0, TESTS_DIR)

from fake_plugin import FakePlugin

REQUEST_TIMEOUT = 20.0
DEFAULT_PORTS = (52731, 52732)
ALT_PORTS = (52741, 52742)

EXPECTED_TOOLS = [
    "lr_status", "lr_get_selection", "lr_find_photos", "lr_list_collections", "lr_get_develop_settings",
    "lr_list_presets", "lr_get_preview", "lr_get_photo_stats", "lr_get_ai_status", "lr_list_snapshots",
    "lr_set_develop_settings", "lr_apply_preset", "lr_copy_settings", "lr_auto_tone", "lr_apply_denoise",
    "lr_set_enhance", "lr_set_reflection_removal", "lr_set_lens_blur", "lr_update_process_version",
    "lr_set_crop_aspect", "lr_rotate", "lr_create_snapshot", "lr_restore_snapshot", "lr_build_smart_previews",
    "lr_auto_white_balance", "lr_set_point_color", "lr_create_mask", "lr_add_gradient_mask",
    "lr_show_in_develop",
]


class StepFailed(Exception):
    pass


class SkipStep(Exception):
    pass


def check(condition, reason):
    if not condition:
        raise StepFailed(reason)


class Report(object):
    def __init__(self, verbose):
        self.verbose = verbose
        self.passed = 0
        self.failed = 0
        self.skipped = 0

    def run(self, name, function):
        try:
            function()
        except SkipStep as exc:
            self.skipped += 1
            print("[SKIP] %s: %s" % (name, exc))
            return False
        except StepFailed as exc:
            self.failed += 1
            print("[FAIL] %s: %s" % (name, exc))
            return False
        except Exception as exc:
            self.failed += 1
            print("[FAIL] %s: unexpected %s: %s" % (name, type(exc).__name__, exc))
            if self.verbose:
                import traceback
                traceback.print_exc()
            return False
        self.passed += 1
        print("[PASS] %s" % name)
        return True

    def summary(self):
        print("SUMMARY: %d passed, %d failed" % (self.passed, self.failed))
        return 0 if self.failed == 0 else 1


class ServerProcess(object):
    def __init__(self, env, stderr_path):
        self.stderr_handle = open(stderr_path, "ab")
        self.proc = subprocess.Popen(
            [sys.executable, SERVER_SCRIPT],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=self.stderr_handle,
            env=env,
        )
        self.messages = queue.Queue()
        self.next_id = 0
        self.reader = threading.Thread(target=self._read, daemon=True)
        self.reader.start()

    def _read(self):
        for raw in iter(self.proc.stdout.readline, b""):
            try:
                self.messages.put(json.loads(raw.decode("utf-8")))
            except ValueError:
                self.messages.put({"_unparsable": raw.decode("utf-8", errors="replace")})

    def _write(self, message):
        self.proc.stdin.write((json.dumps(message) + "\n").encode("utf-8"))
        self.proc.stdin.flush()

    def request(self, method, params=None, timeout=REQUEST_TIMEOUT):
        self.next_id += 1
        request_id = self.next_id
        message = {"jsonrpc": "2.0", "id": request_id, "method": method}
        if params is not None:
            message["params"] = params
        self._write(message)
        deadline = time.monotonic() + timeout
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise StepFailed("no answer to %s within %d s" % (method, int(timeout)))
            try:
                answer = self.messages.get(timeout=remaining)
            except queue.Empty:
                continue
            if "_unparsable" in answer:
                raise StepFailed("server wrote a non-JSON line to stdout: %r" % answer["_unparsable"][:200])
            if answer.get("id") == request_id:
                return answer

    def notify(self, method, params=None):
        message = {"jsonrpc": "2.0", "method": method}
        if params is not None:
            message["params"] = params
        self._write(message)

    def call_tool(self, name, arguments):
        answer = self.request("tools/call", {"name": name, "arguments": arguments})
        if "error" in answer:
            raise StepFailed("JSON-RPC error for %s: %s" % (name, answer["error"]))
        return answer["result"]

    def initialize(self):
        answer = self.request("initialize", {
            "protocolVersion": "2025-06-18",
            "capabilities": {},
            "clientInfo": {"name": "smoke-test", "version": "1"},
        })
        self.notify("notifications/initialized")
        return answer

    def close(self, timeout=5.0):
        try:
            self.proc.stdin.close()
        except OSError:
            pass
        try:
            self.proc.wait(timeout)
            exited = True
        except subprocess.TimeoutExpired:
            self.proc.kill()
            self.proc.wait(5)
            exited = False
        self.stderr_handle.close()
        return exited


def text_of(result):
    for block in result.get("content", []):
        if block.get("type") == "text":
            return json.loads(block["text"])
    raise StepFailed("no text block in the result")


def error_code(result):
    check(result.get("isError") is True, "expected isError true, got %r" % result.get("isError"))
    return text_of(result).get("error", {}).get("code")


def all_objects_closed(schema, path="inputSchema"):
    problems = []
    if isinstance(schema, dict):
        if schema.get("type") == "object" and schema.get("additionalProperties") is not False:
            problems.append(path)
        for key, value in schema.items():
            problems.extend(all_objects_closed(value, "%s.%s" % (path, key)))
    elif isinstance(schema, list):
        for index, value in enumerate(schema):
            problems.extend(all_objects_closed(value, "%s[%d]" % (path, index)))
    return problems


def dir_is_empty(path):
    if not os.path.isdir(path):
        return True
    return len(os.listdir(path)) == 0


class Smoke(object):
    def __init__(self, options):
        self.options = options
        self.ports = ALT_PORTS if options.alt_ports else DEFAULT_PORTS
        self.report = Report(options.verbose)
        self.data_dir = None
        self.fake = None
        self.server = None
        self.env = None

    def need_server(self):
        if self.server is None:
            raise SkipStep("the server did not start")

    def step_preflight(self):
        check(sys.version_info >= (3, 9), "Python 3.9 or newer is needed")
        check(os.path.exists("/usr/bin/sips"), "/usr/bin/sips is missing")
        for port in self.ports:
            sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
            try:
                sock.bind(("127.0.0.1", port))
            except OSError:
                raise StepFailed("port %d is in use (quit Lightroom or use --alt-ports)" % port)
            finally:
                sock.close()

    def step_fake_plugin(self):
        self.data_dir = tempfile.mkdtemp(prefix="lrmep-smoke-")
        fake = FakePlugin(self.data_dir, self.ports[0], self.ports[1])
        fake.start()
        self.fake = fake
        token_path = os.path.join(self.data_dir, "token")
        check(os.path.isfile(token_path), "token file missing")
        mode = stat.S_IMODE(os.stat(token_path).st_mode)
        check(mode == 0o600, "token file mode is %o, expected 600" % mode)

    def step_server_start(self):
        if self.fake is None:
            raise SkipStep("the fake plug-in did not start")
        env = dict(os.environ)
        env["LRMEP_DATA_DIR"] = self.data_dir
        env["LRMEP_REQUEST_PORT"] = str(self.ports[0])
        env["LRMEP_RESPONSE_PORT"] = str(self.ports[1])
        env["LRMEP_LOG_LEVEL"] = "debug"
        self.env = env
        server = ServerProcess(env, os.path.join(self.data_dir, "server_stderr.txt"))
        time.sleep(0.3)
        if server.proc.poll() is not None:
            server.close()
            raise StepFailed("the server exited at once with status %s" % server.proc.returncode)
        self.server = server

    def step_initialize(self):
        self.need_server()
        answer = self.server.initialize()
        check("result" in answer, "initialize failed: %r" % answer.get("error"))
        result = answer["result"]
        check(result.get("serverInfo", {}).get("name") == "lightroom-mcp-editing-plus", "wrong serverInfo.name")
        check(isinstance(result.get("capabilities", {}).get("tools"), dict), "capabilities.tools missing")
        check("cannot delete photos" in result.get("instructions", ""), "instructions lack the deletion policy")

    def step_tools_list(self):
        self.need_server()
        answer = self.server.request("tools/list", {})
        tools = answer.get("result", {}).get("tools", [])
        names = [tool.get("name") for tool in tools]
        check(names == EXPECTED_TOOLS, "tool names or order differ: %r" % names)
        for tool in tools:
            schema = tool.get("inputSchema")
            check(isinstance(schema, dict) and schema.get("type") == "object",
                  "%s has no object inputSchema" % tool.get("name"))
            open_objects = all_objects_closed(schema)
            check(not open_objects, "%s has objects without additionalProperties false: %s"
                  % (tool.get("name"), ", ".join(open_objects[:3])))

    def step_status(self):
        self.need_server()
        result = self.server.call_tool("lr_status", {})
        check(result.get("isError") is False, "isError is not false")
        payload = text_of(result)
        check(payload.get("connected") is True, "not connected: %r" % payload.get("error"))
        check(payload.get("settings", {}).get("safe_copy_mode") is True, "safe_copy_mode is not true")
        check(len(self.fake.commands_received("hello")) >= 1, "the server did not ask the plug-in to prove itself")

    def step_selection(self):
        self.need_server()
        payload = text_of(self.server.call_tool("lr_get_selection", {}))
        check(payload.get("photos", [{}])[0].get("id") == 101, "first photo is not 101")

    def step_set_valid(self):
        self.need_server()
        result = self.server.call_tool("lr_set_develop_settings",
                                       {"photo_ids": [101], "settings": {"Exposure2012": 0.5}})
        check(result.get("isError") is False, "isError is not false: %s" % result.get("content"))
        first = text_of(result)["results"][0]
        check(first.get("photo", {}).get("id") == 102, "edited photo is not the editing copy 102")
        check(first.get("kind") == "editing_copy", "kind is not editing_copy")
        found = [change for change in first.get("changes", []) if change.get("key") == "Exposure2012"]
        check(found and found[0].get("before") == 0 and found[0].get("after") == 0.5,
              "changes lack Exposure2012 0 -> 0.5")
        check(str(first.get("snapshot", {}).get("name", "")).startswith("editing-plus before"),
              "snapshot name does not start with 'editing-plus before'")

    def step_set_unknown(self):
        self.need_server()
        result = self.server.call_tool("lr_set_develop_settings", {"settings": {"Foo": 1}})
        check(error_code(result) == "unknown_key", "error code is not unknown_key")
        sent = self.fake.commands_received("set_develop_settings")
        check(len(sent) == 1, "the fake received %d set_develop_settings commands, expected 1" % len(sent))

    def step_preview(self):
        self.need_server()
        result = self.server.call_tool("lr_get_preview", {})
        check(result.get("isError") is False, "isError is not false: %s" % result.get("content"))
        blocks = result.get("content", [])
        texts = [block for block in blocks if block.get("type") == "text"]
        images = [block for block in blocks if block.get("type") == "image"]
        check(texts and images, "expected a text block and an image block")
        check(images[0].get("mimeType") == "image/jpeg", "image mimeType is not image/jpeg")
        data = base64.b64decode(images[0]["data"])
        check(data[:2] == b"\xff\xd8", "image does not start with FF D8")
        info = json.loads(texts[0]["text"])
        check(info.get("width") == 96 and info.get("height") == 64,
              "size is %sx%s, expected 96x64" % (info.get("width"), info.get("height")))
        check(dir_is_empty(os.path.join(self.data_dir, "previews")), "previews/ is not empty afterwards")

    def step_stats(self):
        self.need_server()
        result = self.server.call_tool("lr_get_photo_stats", {"photo_ids": [101]})
        check(result.get("isError") is False, "isError is not false: %s" % result.get("content"))
        payload = text_of(result)
        check(payload.get("photos"), "no photos in the result: %r" % payload.get("errors"))
        stats = payload["photos"][0]["stats"]
        clipping = stats["clipping"]
        check(20 <= clipping["shadows_pct"] <= 30, "shadows_pct %s not in 20..30" % clipping["shadows_pct"])
        check(20 <= clipping["highlights_pct"] <= 30, "highlights_pct %s not in 20..30" % clipping["highlights_pct"])
        check(120 <= stats["luma"]["mean"] <= 135, "luma.mean %s not in 120..135" % stats["luma"]["mean"])
        histogram = stats["luma"]["histogram_64"]
        check(len(histogram) == 64, "histogram_64 has %d values" % len(histogram))
        check(abs(sum(histogram) - 1.0) <= 0.001, "histogram_64 sums to %s" % sum(histogram))
        check(dir_is_empty(os.path.join(self.data_dir, "previews")), "previews/ is not empty afterwards")
        check(dir_is_empty(os.path.join(self.data_dir, "work")), "work/ is not empty afterwards")

    def step_routing(self):
        self.need_server()
        result = self.server.call_tool("lr_auto_tone", {})
        check(error_code(result) == "unknown_command", "lr_auto_tone did not reach the fake as auto_tone")
        result = self.server.call_tool("lr_create_mask", {"subtype": "sky", "adjustments": {"local_Exposure": -0.5}})
        check(error_code(result) == "unknown_command", "lr_create_mask did not reach the fake as create_mask")
        before = len(self.fake.commands_received("create_mask"))
        check(before == 1, "the fake received %d create_mask commands, expected 1" % before)
        result = self.server.call_tool("lr_create_mask", {"subtype": "sky", "adjustments": {"local_Foo": 1}})
        check(error_code(result) == "unknown_key", "local_Foo was not rejected with unknown_key")
        after = len(self.fake.commands_received("create_mask"))
        check(after == before, "the invalid create_mask reached the fake")

    def step_second_client(self):
        self.need_server()
        second = ServerProcess(self.env, os.path.join(self.data_dir, "server2_stderr.txt"))
        try:
            second.initialize()
            payload = text_of(second.call_tool("lr_status", {}))
            check(payload.get("connected") is False, "the second server reports connected")
            reason = payload.get("error", {}).get("details", {}).get("reason")
            check(reason == "client_lock_held", "reason is %r, expected client_lock_held" % reason)
        finally:
            second.close()

    def step_impostor_refused(self):
        self.need_server()
        self.server.close(5.0)
        self.server = None
        self.fake.bad_proof = True
        before = self.fake.token_requests
        third = ServerProcess(self.env, os.path.join(self.data_dir, "server3_stderr.txt"))
        try:
            third.initialize()
            payload = text_of(third.call_tool("lr_status", {}))
            check(payload.get("connected") is False, "a server trusted a peer that gave a wrong proof")
            reason = payload.get("error", {}).get("details", {}).get("reason")
            check(reason == "peer_not_verified", "reason is %r, expected peer_not_verified" % reason)
            check(self.fake.token_requests == before, "the token was sent to a peer that was not verified")
        finally:
            third.close()
            self.fake.bad_proof = False

    def step_no_hmac_reported(self):
        if self.fake is None or self.data_dir is None:
            raise SkipStep("the fake plug-in did not start")
        if self.server is not None:
            self.server.close(5.0)
            self.server = None
        self.fake.no_hmac = True
        before = self.fake.token_requests
        fourth = ServerProcess(self.env, os.path.join(self.data_dir, "server4_stderr.txt"))
        try:
            fourth.initialize()
            payload = text_of(fourth.call_tool("lr_status", {}))
            check(payload.get("connected") is False, "a server trusted a plug-in that could not make the proof")
            details = payload.get("error", {}).get("details", {})
            reason = details.get("reason")
            check(reason == "capability_missing", "reason is %r, expected capability_missing" % reason)
            check(details.get("functions") == ["LrDigest.HMAC"], "details do not name LrDigest.HMAC")
            check(self.fake.token_requests == before, "the token was sent to a plug-in that gave no proof")
        finally:
            fourth.close()
            self.fake.no_hmac = False

    def step_no_secrets(self):
        if self.fake is None or self.data_dir is None:
            raise SkipStep("the fake plug-in did not start")
        token = self.fake.token
        candidates = ["server_stderr.txt", "server2_stderr.txt", "server3_stderr.txt", "server4_stderr.txt", "server.log",
                      "server.log.1"]
        for name in candidates:
            path = os.path.join(self.data_dir, name)
            if not os.path.isfile(path):
                continue
            with open(path, "rb") as handle:
                content = handle.read().decode("utf-8", errors="replace")
            check(token not in content, "the token appears in %s" % name)

    def step_shutdown(self):
        problems = []
        if self.server is not None:
            exited = self.server.close(5.0)
            if not exited:
                problems.append("the server did not exit within 5 s after stdin closed")
        if self.fake is not None:
            self.fake.stop()
        if self.data_dir and not self.options.keep_temp:
            real = os.path.realpath(self.data_dir)
            base = os.path.realpath(tempfile.gettempdir())
            if real.startswith(base + os.sep) and os.path.basename(real).startswith("lrmep-"):
                shutil.rmtree(real)
            else:
                problems.append("refused to remove %s" % self.data_dir)
        elif self.data_dir:
            print("kept temporary data dir: %s" % self.data_dir)
        check(not problems, "; ".join(problems))

    def run(self):
        steps = [
            ("preflight", self.step_preflight),
            ("fake plug-in", self.step_fake_plugin),
            ("server start", self.step_server_start),
            ("initialize", self.step_initialize),
            ("tools/list", self.step_tools_list),
            ("lr_status", self.step_status),
            ("lr_get_selection", self.step_selection),
            ("lr_set_develop_settings valid", self.step_set_valid),
            ("lr_set_develop_settings unknown key", self.step_set_unknown),
            ("lr_get_preview", self.step_preview),
            ("lr_get_photo_stats", self.step_stats),
            ("command routing", self.step_routing),
            ("second client", self.step_second_client),
            ("impostor refused", self.step_impostor_refused),
            ("missing HMAC reported", self.step_no_hmac_reported),
            ("no secrets in logs", self.step_no_secrets),
            ("shutdown", self.step_shutdown),
        ]
        for name, function in steps:
            self.report.run(name, function)
        return self.report.summary()


def main(argv=None):
    parser = argparse.ArgumentParser(description="End-to-end smoke test with a fake Lightroom plug-in.")
    parser.add_argument("--alt-ports", action="store_true", help="use ports 52741/52742 instead of 52731/52732")
    parser.add_argument("--keep-temp", action="store_true", help="keep the temporary data dir")
    parser.add_argument("--verbose", action="store_true", help="print tracebacks of unexpected errors")
    options = parser.parse_args(argv)
    return Smoke(options).run()


if __name__ == "__main__":
    sys.exit(main())
