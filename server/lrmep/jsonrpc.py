import json
import queue
import signal
import sys
import threading
from typing import Any, Dict, Optional

from . import NAME, VERSION
from . import tooldefs
from .errors import ToolError, hint_for
from .texts import INSTRUCTIONS

SUPPORTED_PROTOCOLS = ("2025-06-18", "2025-03-26", "2024-11-05")
DEFAULT_PROTOCOL = "2025-06-18"
WORKER_GRACE = 5.0
MAX_STDIN_LINE = 16777216


class _Terminate(Exception):
    pass


def _reject_constant(name: str) -> None:
    raise ValueError("non-finite number %s" % name)


def _raise_terminate(signum, frame) -> None:
    raise _Terminate()


def error_result(code: str, message: str, details: Optional[Dict[str, Any]]) -> Dict[str, Any]:
    payload = {"error": {"code": code, "message": message, "details": details}, "hint": hint_for(code, details)}
    text = json.dumps(payload, ensure_ascii=False, separators=(",", ":"))
    return {"content": [{"type": "text", "text": text}], "isError": True}


class StdioServer(object):
    def __init__(self, runner, logger, stdin=None, stdout=None) -> None:
        self.runner = runner
        self.logger = logger
        self.stdin = stdin if stdin is not None else sys.stdin.buffer
        self.stdout = stdout if stdout is not None else sys.stdout.buffer
        self._write_lock = threading.Lock()
        self._jobs = queue.Queue()
        self._stopping = threading.Event()
        self._worker = threading.Thread(target=self._work, name="lrmep-worker", daemon=True)

    def run(self) -> int:
        try:
            signal.signal(signal.SIGTERM, _raise_terminate)
        except (ValueError, OSError):
            pass
        self._worker.start()
        try:
            while True:
                line = self.stdin.readline(MAX_STDIN_LINE + 1)
                if not line:
                    self.logger.info("stdin closed")
                    break
                if len(line) > MAX_STDIN_LINE and not line.endswith(b"\n"):
                    if not self._skip_rest_of_line():
                        self.logger.info("stdin closed")
                        break
                    self.logger.warning("dropped an oversized stdin line")
                    self._send_error(None, -32700, "Parse error: message too large")
                    continue
                self._handle_line(line)
        except _Terminate:
            self.logger.info("terminate signal received")
        except KeyboardInterrupt:
            self.logger.info("interrupted")
        self._shutdown()
        return 0

    def _shutdown(self) -> None:
        try:
            signal.signal(signal.SIGTERM, signal.SIG_IGN)
        except (ValueError, OSError):
            pass
        self._stopping.set()
        self._jobs.put(None)
        self._worker.join(WORKER_GRACE)
        try:
            self.runner.close()
        except Exception:
            self.logger.exception("closing the plug-in link failed")
        self.logger.info("server stop")

    def _send(self, message: Dict[str, Any]) -> None:
        try:
            body = json.dumps(message, ensure_ascii=False, separators=(",", ":"), allow_nan=False)
        except (TypeError, ValueError):
            self.logger.error("a response could not be encoded")
            fallback = {"jsonrpc": "2.0", "id": message.get("id")}
            if "result" in message and isinstance(message.get("result"), dict) and "content" in message["result"]:
                fallback["result"] = error_result("internal", "The result could not be encoded as JSON.", None)
            else:
                fallback["error"] = {"code": -32603, "message": "Internal error"}
            body = json.dumps(fallback, ensure_ascii=False, separators=(",", ":"))
        data = body.encode("utf-8") + b"\n"
        with self._write_lock:
            try:
                self.stdout.write(data)
                self.stdout.flush()
            except (OSError, ValueError):
                self.logger.info("stdout is closed")

    def _send_result(self, request_id: Any, result: Dict[str, Any]) -> None:
        self._send({"jsonrpc": "2.0", "id": request_id, "result": result})

    def _send_error(self, request_id: Any, code: int, message: str) -> None:
        self._send({"jsonrpc": "2.0", "id": request_id, "error": {"code": code, "message": message}})

    def _skip_rest_of_line(self) -> bool:
        while True:
            chunk = self.stdin.readline(MAX_STDIN_LINE)
            if not chunk:
                return False
            if chunk.endswith(b"\n"):
                return True

    def _handle_line(self, raw: bytes) -> None:
        text = raw.decode("utf-8", errors="replace").strip()
        if not text:
            return
        try:
            message = json.loads(text, parse_constant=_reject_constant)
        except (ValueError, RecursionError):
            self._send_error(None, -32700, "Parse error")
            return
        if isinstance(message, list):
            self._send_error(None, -32600, "Batch requests are not supported")
            return
        if not isinstance(message, dict):
            self._send_error(None, -32600, "Invalid Request")
            return
        method = message.get("method")
        has_id = "id" in message
        request_id = message.get("id")
        if not isinstance(method, str):
            if has_id and ("result" in message or "error" in message):
                return
            if has_id:
                self._send_error(request_id, -32600, "Invalid Request")
            return
        if not has_id:
            self.logger.debug("notification method=%s", method[:64])
            return
        params = message.get("params")
        if method == "initialize":
            self._initialize(request_id, params)
        elif method == "ping":
            self._send_result(request_id, {})
        elif method == "tools/list":
            self._send_result(request_id, {"tools": tooldefs.TOOLS})
        elif method == "tools/call":
            self._queue_call(request_id, params)
        else:
            self._send_error(request_id, -32601, "Method not found")

    def _initialize(self, request_id: Any, params: Any) -> None:
        requested = params.get("protocolVersion") if isinstance(params, dict) else None
        version = requested if requested in SUPPORTED_PROTOCOLS else DEFAULT_PROTOCOL
        self.logger.info("initialize protocol=%s", version)
        self._send_result(request_id, {
            "protocolVersion": version,
            "capabilities": {"tools": {"listChanged": False}},
            "serverInfo": {"name": NAME, "version": VERSION},
            "instructions": INSTRUCTIONS,
        })

    def _queue_call(self, request_id: Any, params: Any) -> None:
        if not isinstance(params, dict):
            self._send_error(request_id, -32602, "Invalid params")
            return
        name = params.get("name")
        if not isinstance(name, str) or name not in tooldefs.BY_NAME:
            shown = name if isinstance(name, str) else ""
            self._send_error(request_id, -32602, "Unknown tool: %s" % shown[:100])
            return
        arguments = params.get("arguments")
        if arguments is None:
            arguments = {}
        if not isinstance(arguments, dict):
            self._send_error(request_id, -32602, "Invalid params: arguments must be an object")
            return
        if self._stopping.is_set():
            return
        self._jobs.put((request_id, name, arguments))

    def _work(self) -> None:
        while True:
            job = self._jobs.get()
            if job is None:
                return
            if self._stopping.is_set():
                continue
            request_id, name, arguments = job
            try:
                content = self.runner.call_tool(name, arguments)
                result = {"content": content, "isError": False}
            except ToolError as exc:
                result = error_result(exc.code, exc.message, exc.details)
            except Exception:
                self.logger.exception("tool=%s failed with an unexpected error", name)
                result = error_result("internal", "Unexpected server error; see server.log.", None)
            self._send_result(request_id, result)
