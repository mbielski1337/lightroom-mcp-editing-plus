import argparse
import copy
import hashlib
import hmac
import json
import os
import re
import secrets
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SERVER_DIR = os.path.join(REPO, "server")
if SERVER_DIR not in sys.path:
    sys.path.insert(0, SERVER_DIR)

from lrmep import whitelist

SIPS = "/usr/bin/sips"
PLUGIN_VERSION = "1.0.0"
ID_PATTERN = re.compile(r"^[A-Za-z0-9_-]{1,64}$")
NONCE_PATTERN = re.compile(r"^[0-9a-f]{32,64}$")
HELLO_PREFIX = "lrmep-hello|"
DEFAULT_DATA_DIR = "~/.lightroom-mcp-editing-plus"
SNAPSHOT_NAME = "editing-plus before 2026-01-01"
IMAGE_WIDTH = 96
IMAGE_HEIGHT = 64
BAND_VALUES = (0, 64, 192, 255)

PHOTO_ROWS = {
    101: {"id": 101, "file_name": "IMG_0001.CR3", "folder": "/Users/x/Pictures/2026", "file_format": "RAW",
          "is_virtual_copy": False, "copy_name": None, "master_id": None, "editing_copy_id": 102},
    102: {"id": 102, "file_name": "IMG_0001.CR3", "folder": "/Users/x/Pictures/2026", "file_format": "RAW",
          "is_virtual_copy": True, "copy_name": "editing-plus", "master_id": 101, "editing_copy_id": 102},
    103: {"id": 103, "file_name": "IMG_0002.JPG", "folder": "/Users/x/Pictures/2026", "file_format": "JPG",
          "is_virtual_copy": False, "copy_name": None, "master_id": None, "editing_copy_id": None},
}

BASE_SETTINGS = {
    "WhiteBalance": "As Shot",
    "Temperature": 5200,
    "Tint": 4,
    "Exposure2012": 0,
    "Contrast2012": 0,
    "ProcessVersion": "15.4",
}


class FakeError(Exception):
    def __init__(self, code, message, details=None):
        super().__init__(message)
        self.code = code
        self.message = message
        self.details = details


def build_band_bmp(width=IMAGE_WIDTH, height=IMAGE_HEIGHT, values=BAND_VALUES):
    band = width // len(values)
    stride = ((24 * width + 31) // 32) * 4
    padding = bytes(stride - width * 3)
    row = bytearray()
    for x in range(width):
        value = values[min(len(values) - 1, x // band)]
        row += bytes((value, value, value))
    body = bytearray()
    for _ in range(height):
        body += row
        body += padding
    header = b"BM" + struct.pack("<IHHI", 54 + len(body), 0, 0, 54)
    header += struct.pack("<IiiHHIIiiII", 40, width, height, 1, 24, 0, len(body), 2835, 2835, 0, 0)
    return header + bytes(body)


def _make_private_dir(path):
    os.makedirs(path, mode=0o700, exist_ok=True)
    os.chmod(path, 0o700)


def _checked_data_dir(data_dir):
    real = os.path.realpath(os.path.abspath(data_dir))
    temp_base = os.path.realpath(tempfile.gettempdir())
    real_default = os.path.realpath(os.path.expanduser(DEFAULT_DATA_DIR))
    if real == real_default or real.startswith(real_default + os.sep):
        raise ValueError("the fake plug-in refuses the real data dir %s" % DEFAULT_DATA_DIR)
    if not real.startswith(temp_base + os.sep):
        raise ValueError("the fake plug-in only uses a data dir inside the system temp dir (%s)" % temp_base)
    return os.path.abspath(data_dir)


class FakePlugin(object):
    def __init__(self, data_dir, request_port, response_port):
        self.data_dir = _checked_data_dir(data_dir)
        self.previews_dir = os.path.join(self.data_dir, "previews")
        self.fake_dir = os.path.join(self.data_dir, "fake")
        self.token_path = os.path.join(self.data_dir, "token")
        self.request_port = int(request_port)
        self.response_port = int(response_port)
        self.received = []
        self.token = None
        self.bad_proof = False
        self.no_hmac = False
        self.token_requests = 0
        self.instance = secrets.token_hex(4)
        self.test_jpeg = None
        self.settings = {}
        for photo_id in PHOTO_ROWS:
            self.settings[photo_id] = copy.deepcopy(BASE_SETTINGS)
        self._snapshot_targets = set()
        self._render_counter = 0
        self._started_at = time.time()
        self._stop = threading.Event()
        self._state_lock = threading.Lock()
        self._send_lock = threading.Lock()
        self._response_ready = threading.Event()
        self._response_conn = None
        self._request_conn = None
        self._listeners = []
        self._threads = []

    def start(self):
        _make_private_dir(self.data_dir)
        _make_private_dir(self.previews_dir)
        _make_private_dir(self.fake_dir)
        self.token = secrets.token_hex(32)
        fd = os.open(self.token_path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w") as handle:
            handle.write(self.token)
        os.chmod(self.token_path, 0o600)
        self.test_jpeg = self._build_test_jpeg()
        request_listener = self._listen(self.request_port)
        response_listener = self._listen(self.response_port)
        self._spawn(self._accept_requests, request_listener)
        self._spawn(self._accept_responses, response_listener)

    def stop(self):
        self._stop.set()
        for sock in self._listeners + [self._request_conn, self._response_conn]:
            if sock is not None:
                try:
                    sock.close()
                except OSError:
                    pass
        for thread in self._threads:
            thread.join(2.0)

    def commands_received(self, name):
        return [entry for entry in list(self.received) if entry[0] == name]

    def _build_test_jpeg(self):
        if not os.path.exists(SIPS):
            raise RuntimeError("The fake plug-in needs /usr/bin/sips (it ships with macOS) to build its test JPEG.")
        bmp_path = os.path.join(self.fake_dir, "in.bmp")
        jpeg_path = os.path.join(self.fake_dir, "test.jpg")
        with open(bmp_path, "wb") as handle:
            handle.write(build_band_bmp())
        completed = subprocess.run(
            [SIPS, "-s", "format", "jpeg", "-s", "formatOptions", "95", bmp_path, "--out", jpeg_path],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=30,
            check=False,
        )
        if completed.returncode != 0 or not os.path.isfile(jpeg_path):
            raise RuntimeError("sips could not build the test JPEG: %s"
                               % completed.stderr.decode("utf-8", errors="replace")[:200])
        return jpeg_path

    def _listen(self, port):
        sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        sock.bind(("127.0.0.1", port))
        sock.listen(1)
        sock.settimeout(0.2)
        self._listeners.append(sock)
        return sock

    def _spawn(self, target, *args):
        thread = threading.Thread(target=target, args=args, daemon=True)
        self._threads.append(thread)
        thread.start()

    def _accept_requests(self, listener):
        while not self._stop.is_set():
            try:
                conn, _address = listener.accept()
            except socket.timeout:
                continue
            except OSError:
                return
            previous = self._request_conn
            self._request_conn = conn
            if previous is not None:
                try:
                    previous.close()
                except OSError:
                    pass
            self._spawn(self._read_requests, conn)

    def _accept_responses(self, listener):
        while not self._stop.is_set():
            try:
                conn, _address = listener.accept()
            except socket.timeout:
                continue
            except OSError:
                return
            with self._send_lock:
                previous = self._response_conn
                self._response_conn = conn
                self._response_ready.set()
            if previous is not None:
                try:
                    previous.close()
                except OSError:
                    pass

    def _read_requests(self, conn):
        conn.settimeout(0.2)
        buffer = b""
        while not self._stop.is_set():
            try:
                chunk = conn.recv(65536)
            except socket.timeout:
                continue
            except OSError:
                return
            if not chunk:
                return
            buffer += chunk
            while b"\n" in buffer:
                line, buffer = buffer.split(b"\n", 1)
                line = line.strip()
                if line:
                    self._send(self._handle(line))

    def _send(self, message):
        if not self._response_ready.wait(5.0):
            return
        data = (json.dumps(message, separators=(",", ":")) + "\n").encode("utf-8")
        with self._send_lock:
            conn = self._response_conn
            if conn is None:
                return
            try:
                conn.sendall(data)
            except OSError:
                pass

    def _error(self, request_id, code, message, details=None):
        error = {"code": code, "message": message}
        if details is not None:
            error["details"] = details
        return {"v": 1, "id": request_id, "ok": False, "error": error}

    def _handle(self, line):
        try:
            request = json.loads(line.decode("utf-8"))
        except ValueError:
            return self._error(None, "bad_request", "Request is not valid JSON.")
        if not isinstance(request, dict):
            return self._error(None, "bad_request", "Request is not an object.")
        request_id = request.get("id")
        valid_id = isinstance(request_id, str) and bool(ID_PATTERN.match(request_id))
        if request.get("v") != 1 or not valid_id:
            return self._error(request_id if valid_id else None, "bad_request", "Bad version or id.")
        command = request.get("cmd")
        if command == "hello":
            return self._hello(request_id, request.get("params"))
        token = request.get("token")
        if not isinstance(token, str) or not hmac.compare_digest(token, self.token):
            return self._error(request_id, "unauthorized", "Token missing or wrong.")
        self.token_requests += 1
        params = request.get("params")
        self.received.append((command, sorted(params.keys()) if isinstance(params, dict) else []))
        handler = {
            "ping": self._ping,
            "status": self._status,
            "get_selection": self._get_selection,
            "get_develop_settings": self._get_develop_settings,
            "set_develop_settings": self._set_develop_settings,
            "render_preview": self._render_preview,
            "get_ai_status": self._get_ai_status,
            "list_presets": self._list_presets,
        }.get(command)
        if handler is None:
            return self._error(request_id, "unknown_command", "Unknown command: %s" % command)
        if params is None:
            params = {}
        if not isinstance(params, dict):
            return self._error(request_id, "invalid_params", "params must be an object.")
        try:
            with self._state_lock:
                result = handler(params)
        except FakeError as exc:
            return self._error(request_id, exc.code, exc.message, exc.details)
        return {"v": 1, "id": request_id, "ok": True, "result": result}

    def _hello(self, request_id, params):
        nonce = params.get("nonce") if isinstance(params, dict) else None
        self.received.append(("hello", ["nonce"] if nonce is not None else []))
        if not isinstance(nonce, str) or not NONCE_PATTERN.match(nonce):
            return self._error(request_id, "invalid_params", "nonce must be 32 to 64 lowercase hex characters.")
        if self.no_hmac:
            return self._error(request_id, "capability_missing",
                               "LrDigest.HMAC is not available, so the plug-in cannot prove itself",
                               {"functions": ["LrDigest.HMAC"]})
        key = self.token
        if self.bad_proof:
            key = secrets.token_hex(32)
        proof = hmac.new(key.encode("ascii"), (HELLO_PREFIX + nonce).encode("ascii"), hashlib.sha256).hexdigest()
        return {"v": 1, "id": request_id, "ok": True,
                "result": {"proof": proof, "protocol": 1, "instance": self.instance}}

    def _row(self, photo_id):
        return copy.deepcopy(PHOTO_ROWS[photo_id])

    def _read_target(self, photo_id, use_editing_copy):
        if use_editing_copy and photo_id in (101, 102):
            return 102, "editing_copy"
        return photo_id, "photo"

    def _photo_ids(self, params):
        ids = params.get("photo_ids")
        if ids is None:
            return [101]
        if not isinstance(ids, list) or not ids:
            raise FakeError("invalid_params", "photo_ids must be a non-empty array.")
        return ids

    def _ping(self, params):
        return {"pong": True, "protocol": 1, "plugin_version": PLUGIN_VERSION, "instance": self.instance}

    def _status(self, params):
        return {
            "plugin": {"name": "Lightroom MCP Editing Plus", "version": PLUGIN_VERSION, "protocol": 1,
                       "instance": self.instance, "uptime_s": int(time.time() - self._started_at),
                       "request_port": self.request_port, "response_port": self.response_port,
                       "log_file": os.path.join(self.data_dir, "plugin.log")},
            "lightroom": {"version": "16.0.1", "major": 16, "minor": 0, "revision": 1,
                          "build_version": "fake", "catalog_name": "Fake Catalog.lrcat", "module": "library"},
            "settings": {"safe_copy_mode": True, "safe_copy_name": "editing-plus", "develop_write_mode": "catalog",
                         "reveal_edited_photo": True, "preview_method": "export", "log_level": "info",
                         "mask_geometry_writes": True, "show_bezel": True, "snapshot_policy": "daily"},
            "capabilities": {"functions": {}, "features": {}},
            "selection": {"count": 1, "active_id": 101},
            "limits": {"set_develop_settings": 50},
            "deletion_supported": False,
        }

    def _get_selection(self, params):
        return {"count": 1, "active_id": 101, "photos": [self._row(101)], "truncated": False}

    def _get_develop_settings(self, params):
        use_copy = params.get("use_editing_copy", True)
        include_capture = params.get("include_capture", True)
        include_masks = params.get("include_masks", True)
        photos = []
        errors = []
        for photo_id in self._photo_ids(params):
            if photo_id not in PHOTO_ROWS:
                errors.append({"requested_id": photo_id, "code": "not_found", "message": "No photo with id %s" % photo_id})
                continue
            target, read_from = self._read_target(photo_id, use_copy)
            stored = self.settings[target]
            entry = {
                "requested_id": photo_id,
                "read_from": read_from,
                "photo": self._row(target),
                "wb_scale": "kelvin" if PHOTO_ROWS[target]["file_format"] in ("RAW", "DNG") else "relative",
                "process_version": stored.get("ProcessVersion"),
                "has_denoise": None,
                "has_denoise_note": None,
                "snapshot_count": 1 if target in self._snapshot_targets else 0,
                "settings": dict((key, value) for key, value in stored.items() if key in whitelist.KEY_KINDS),
                "geometry": {"orientation": "AB", "crop_angle": 0, "has_crop": False, "crop": None},
                "lens_blur": None,
            }
            if include_capture:
                entry["capture"] = {
                    "camera": None, "lens": None, "iso": None, "shutter_s": None, "aperture": None,
                    "focal_length_mm": None, "exposure_bias": None, "flash": None, "captured_at": None,
                    "dimensions": {"width": IMAGE_WIDTH, "height": IMAGE_HEIGHT},
                    "cropped_dimensions": {"width": IMAGE_WIDTH, "height": IMAGE_HEIGHT},
                }
            if include_masks:
                entry["masks"] = {"count": 0, "enabled": None, "items": []}
            photos.append(entry)
        return {"safe_copy_mode": True, "photos": photos, "errors": errors}

    def _set_develop_settings(self, params):
        settings = params.get("settings")
        if not isinstance(settings, dict) or not settings:
            raise FakeError("invalid_params", "settings must be a non-empty object.")
        unknown = sorted(key for key in settings if key not in whitelist.KEY_KINDS)
        if unknown:
            raise FakeError("unknown_key", "Unknown develop setting: %s" % ", ".join(unknown), {"keys": unknown})
        results = []
        counts = {"ok": 0, "partial": 0, "unchanged": 0, "skipped": 0, "failed": 0}
        for photo_id in self._photo_ids(params):
            if photo_id not in PHOTO_ROWS:
                counts["failed"] += 1
                results.append(self._edit_result(photo_id, None, None, "failed", "not_found", None, [],
                                                 "No photo with id %s" % photo_id))
                continue
            target = 102 if photo_id in (101, 102) else photo_id
            kind = "editing_copy" if target == 102 else "master"
            before = dict(self.settings[target])
            after = dict(before)
            after.update(settings)
            self.settings[target] = after
            changes = []
            for key in whitelist.KEYS:
                if key in settings and before.get(key) != after.get(key):
                    changes.append({"key": key, "before": before.get(key), "after": after.get(key)})
            if changes:
                created = target not in self._snapshot_targets
                self._snapshot_targets.add(target)
                snapshot = {"id": "1", "name": SNAPSHOT_NAME, "created": created}
                status = "ok"
            else:
                snapshot = None
                status = "unchanged"
            counts[status] += 1
            results.append(self._edit_result(photo_id, target, kind, status, None, snapshot, changes, None))
        edited = counts["ok"] + counts["partial"]
        return {
            "operation": "set_develop_settings",
            "safe_copy_mode": True,
            "write_mode": "catalog",
            "results": results,
            "counts": counts,
            "unexpected_change_count": 0,
            "remaining_ids": [],
            "cancelled": False,
            "revealed_photo_id": None,
            "view_restored": False,
            "warnings": [],
            "message": "%d photo(s) edited. Edits went to editing copies (safe copy mode is on)." % edited,
        }

    def _edit_result(self, requested_id, target, kind, status, reason, snapshot, changes, message):
        return {
            "requested_id": requested_id,
            "photo": self._row(target) if target is not None else None,
            "kind": kind,
            "copy_created": False,
            "status": status,
            "reason": reason,
            "message": message,
            "note": None,
            "snapshot": snapshot,
            "changes": changes,
            "not_applied": [],
            "side_effects": [],
            "unexpected_changes": [],
            "adjusted": [],
            "warnings": [],
            "notes": [],
            "summary": "%s%s: %s, fake plug-in. (%s)" % (
                PHOTO_ROWS.get(target if target is not None else requested_id, {}).get("file_name", "photo"),
                " (editing-plus copy)" if kind == "editing_copy" else "", status,
                "copy id %s, master id %s" % (target, requested_id) if kind == "editing_copy"
                else "id %s" % requested_id),
            "write_path": "catalog",
        }

    def _render_preview(self, params):
        photo_id = params.get("photo_id")
        if photo_id is None:
            photo_id = 101
        if photo_id not in PHOTO_ROWS:
            raise FakeError("not_found", "No photo with id %s" % photo_id)
        size = params.get("size")
        if not isinstance(size, int) or size < 128 or size > 4096:
            raise FakeError("invalid_params", "size must be an integer 128..4096.")
        target, read_from = self._read_target(photo_id, params.get("use_editing_copy", True))
        self._render_counter += 1
        stamp = "%d%03d" % (int(time.time() * 1000), self._render_counter % 1000)
        path = os.path.join(self.previews_dir, "lrmep_%d_%s.jpg" % (target, stamp))
        shutil.copyfile(self.test_jpeg, path)
        return {
            "requested_id": photo_id,
            "read_from": read_from,
            "photo": self._row(target),
            "path": path,
            "bytes": os.path.getsize(path),
            "method": "export",
            "fallback_reason": None,
            "settings_changed_during_render": False,
            "waited_after_write_s": 0,
            "crop": {"has_crop": False, "angle": 0, "orientation": "AB"},
        }

    def _get_ai_status(self, params):
        photos = []
        errors = []
        for photo_id in self._photo_ids(params):
            if photo_id not in PHOTO_ROWS:
                errors.append({"requested_id": photo_id, "code": "not_found", "message": "No photo with id %s" % photo_id})
                continue
            target, read_from = self._read_target(photo_id, params.get("use_editing_copy", True))
            photos.append({
                "requested_id": photo_id, "read_from": read_from, "photo": self._row(target),
                "available_for_editing": True, "file_online": True, "ai_needs_update": False,
                "ai_edits": [], "has_denoise": False, "has_denoise_note": None,
            })
        return {"photos": photos, "waited_seconds": 0, "all_available": True, "errors": errors}

    def _list_presets(self, params):
        presets = [
            {"uuid": "11111111-1111-1111-1111-111111111111", "name": "Fake Vivid", "folder": "Fake Color"},
            {"uuid": "22222222-2222-2222-2222-222222222222", "name": "Fake Mono", "folder": "Fake B&W"},
        ]
        return {"total": len(presets), "offset": 0, "presets": presets, "has_more": False}


def main(argv=None):
    parser = argparse.ArgumentParser(description="Fake Lightroom plug-in for the lightroom-mcp-editing-plus tests.")
    parser.add_argument("--data-dir", required=True)
    parser.add_argument("--request-port", type=int, default=52731)
    parser.add_argument("--response-port", type=int, default=52732)
    options = parser.parse_args(argv)
    try:
        plugin = FakePlugin(options.data_dir, options.request_port, options.response_port)
    except ValueError as exc:
        sys.stderr.write("fake plug-in: %s\n" % exc)
        return 2
    plugin.start()
    sys.stdout.write("fake plug-in listening on 127.0.0.1 ports %d/%d, data dir %s; press Ctrl-C to stop\n"
                     % (options.request_port, options.response_port, plugin.data_dir))
    sys.stdout.flush()
    try:
        while True:
            time.sleep(0.5)
    except KeyboardInterrupt:
        pass
    plugin.stop()
    return 0


if __name__ == "__main__":
    sys.exit(main())
