import errno
import fcntl
import hashlib
import hmac
import json
import os
import re
import secrets
import socket
import stat
import threading
import time
from typing import Any, Dict, Optional, Tuple

from . import PROTOCOL
from .errors import ToolError

HOSTS = ("127.0.0.1",)
MAX_LINE = 16777216
CONNECT_TIMEOUT = 3.0
SEND_TIMEOUT = 10.0
PING_TIMEOUT = 5.0
IDLE_PING_AFTER = 60.0
RECONNECT_GAP = 1.5
RESPONSE_CONNECT_WINDOW = 3.0
RESPONSE_CONNECT_STEP = 0.25
TOKEN_RETRIES = 3
TOKEN_RETRY_DELAY = 0.3
TOKEN_PATTERN = re.compile(r"[0-9a-f]{64}")
ID_PATTERN = re.compile(r"^[A-Za-z0-9_-]{1,64}$")

NO_TOKEN_MESSAGE = (
    "Lightroom plug-in is not running (no token file). Start Lightroom Classic and check "
    "File > Plug-in Extras > Lightroom MCP Editing Plus: Status."
)
LOCK_HELD_MESSAGE = (
    "Another MCP client session is connected to the Lightroom plug-in. Close it, or wait until it is idle, "
    "then try again."
)
RESULT_UNKNOWN_MESSAGE = (
    "The connection to Lightroom broke during the call. The change may or may not have been applied. "
    "Check with lr_get_develop_settings."
)
WRITE_TIMEOUT_SUFFIX = " The change may still be applied. Check with lr_get_develop_settings before retrying."
MASK_TIMEOUT_SUFFIX = (
    " Do not run the mask tool again on these photos before checking them with lr_get_develop_settings "
    "include_masks, or a second mask may be made."
)
MASK_COMMANDS = ("create_mask", "add_gradient_mask")
HELLO_PREFIX = "lrmep-hello|"
PROOF_PATTERN = re.compile(r"^[0-9a-fA-F]{64}$")
PEER_NOT_VERIFIED_MESSAGE = (
    "Something answered on the plug-in ports but could not prove that it is the Lightroom plug-in, so the token "
    "was not sent to it. Check that Lightroom is running with this version of the plug-in "
    "(File > Plug-in Extras > Lightroom MCP Editing Plus: Status), then try again."
)
HELLO_NO_HMAC_MESSAGE = (
    "The plug-in answered but says LrDigest.HMAC is not available in this Lightroom build, so it cannot prove "
    "itself and the token was not sent. Report this with the lines from plugin.log."
)


class _LinkBroken(Exception):
    pass


class _Timeout(Exception):
    pass


def _reject_constant(name: str) -> None:
    raise ValueError("non-finite number %s" % name)


def expected_proof(token: str, nonce: str) -> str:
    return hmac.new(token.encode("ascii"), (HELLO_PREFIX + nonce).encode("ascii"), hashlib.sha256).hexdigest()


def proof_matches(proof: Any, token: str, nonce: str) -> bool:
    if not isinstance(proof, str) or not PROOF_PATTERN.match(proof):
        return False
    return hmac.compare_digest(proof.lower(), expected_proof(token, nonce))


class PluginBridge(object):
    def __init__(self, config, logger) -> None:
        self.config = config
        self.logger = logger
        self.instance = None
        self._lock = threading.Lock()
        self._request_sock = None
        self._response_sock = None
        self._buffer = b""
        self._token = None
        self._lock_fd = None
        self._last_close = 0.0
        self._last_used = 0.0
        self._suspect = False
        self._prefix = secrets.token_hex(4)
        self._counter = 0

    def call(self, cmd: str, params: Optional[Dict[str, Any]] = None, timeout: float = 30.0,
             retry_safe: bool = True) -> Dict[str, Any]:
        with self._lock:
            return self._call(cmd, dict(params or {}), float(timeout), bool(retry_safe))

    def close(self) -> None:
        acquired = self._lock.acquire(timeout=1.0)
        try:
            self._drop_link("server stopping")
            self._release_client_lock()
        finally:
            if acquired:
                self._lock.release()

    def _call(self, cmd: str, params: Dict[str, Any], timeout: float, retry_safe: bool) -> Dict[str, Any]:
        self._ensure_link()
        auth_retried = False
        transport_retried = False
        while True:
            try:
                response = self._exchange(cmd, params, timeout)
            except _Timeout:
                self._suspect = True
                self.logger.info("bridge timeout cmd=%s timeout_s=%d", cmd, int(timeout))
                message = "Lightroom did not answer %s within %d s." % (cmd, int(timeout))
                if not retry_safe:
                    message += WRITE_TIMEOUT_SUFFIX
                if cmd in MASK_COMMANDS:
                    message += MASK_TIMEOUT_SUFFIX
                raise ToolError("plugin_timeout", message, {"command": cmd, "timeout_s": int(timeout)})
            except _LinkBroken as exc:
                self._drop_link(str(exc))
                if not retry_safe:
                    raise ToolError("result_unknown", RESULT_UNKNOWN_MESSAGE, {"command": cmd})
                if transport_retried:
                    raise ToolError("transport_error",
                                    "The connection to Lightroom broke again while retrying %s." % cmd,
                                    {"command": cmd})
                transport_retried = True
                self.logger.info("bridge retry cmd=%s", cmd)
                self._reconnect_for_retry(cmd)
                continue
            if response.get("ok") is True:
                return self._result_of(response)
            code, message, details = self._error_of(response)
            if code == "unauthorized" and not auth_retried:
                auth_retried = True
                fresh = self._read_token()
                if fresh is not None and fresh != self._token:
                    self._token = fresh
                    self.logger.info("bridge token changed; resending cmd=%s", cmd)
                    continue
            raise ToolError(code, message, details)

    def _reconnect_for_retry(self, cmd: str) -> None:
        try:
            self._connect()
        except ToolError as exc:
            details = {"command": cmd, "reason": exc.code}
            if isinstance(exc.details, dict) and exc.details.get("reason"):
                details["reason"] = exc.details.get("reason")
            raise ToolError("transport_error",
                            "The connection to Lightroom broke during %s and could not be restored: %s"
                            % (cmd, exc.message), details)

    def _ensure_link(self) -> None:
        if self._request_sock is None or self._response_sock is None:
            self._connect()
            return
        if self._suspect or time.monotonic() - self._last_used > IDLE_PING_AFTER:
            if self._ping_ok():
                return
            self._drop_link("health check failed")
            self._connect()

    def _ping_ok(self) -> bool:
        try:
            response = self._exchange("ping", {}, PING_TIMEOUT)
        except (_Timeout, _LinkBroken, ToolError):
            return False
        result = response.get("result")
        if response.get("ok") is True and isinstance(result, dict) and result.get("protocol") == PROTOCOL:
            self._suspect = False
            return True
        return False

    def _connect(self) -> None:
        token = self._read_token()
        if token is None:
            raise ToolError("not_connected", NO_TOKEN_MESSAGE, {"reason": "no_token"})
        self._acquire_client_lock()
        try:
            self._open_link(token)
        except ToolError:
            self._drop_link("connect failed")
            self._release_client_lock()
            raise
        except Exception:
            self._drop_link("connect failed")
            self._release_client_lock()
            raise ToolError("not_connected", "Could not connect to the plug-in.", {"reason": "connect_failed"})
        self._suspect = False
        self._last_used = time.monotonic()
        self.logger.info("bridge connected instance=%s", self.instance or "unknown")

    def _open_link(self, token: str) -> None:
        if self._last_close:
            wait = RECONNECT_GAP - (time.monotonic() - self._last_close)
            if wait > 0:
                time.sleep(wait)
        request_sock = self._open_socket(self.config.request_port)
        if request_sock is None:
            raise ToolError("not_connected", "Could not connect to the plug-in on port %d." % self.config.request_port,
                            {"reason": "connection_refused", "port": self.config.request_port})
        self._request_sock = request_sock
        time.sleep(0.2)
        deadline = time.monotonic() + RESPONSE_CONNECT_WINDOW
        response_sock = None
        while True:
            response_sock = self._open_socket(self.config.response_port)
            if response_sock is not None or time.monotonic() >= deadline:
                break
            time.sleep(RESPONSE_CONNECT_STEP)
        if response_sock is None:
            raise ToolError("not_connected", "Could not connect to the plug-in on port %d." % self.config.response_port,
                            {"reason": "connection_refused", "port": self.config.response_port})
        self._response_sock = response_sock
        self._buffer = b""
        try:
            request_sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        except OSError:
            pass
        self._token = token
        self._handshake()

    def _open_socket(self, port: int) -> Optional[socket.socket]:
        for host in HOSTS:
            try:
                return socket.create_connection((host, port), timeout=CONNECT_TIMEOUT)
            except OSError:
                continue
        return None

    def _verify_peer(self) -> None:
        nonce = secrets.token_hex(16)
        try:
            response = self._exchange("hello", {"nonce": nonce}, PING_TIMEOUT, with_token=False)
        except _Timeout:
            raise ToolError("not_connected",
                            "The plug-in accepted the connection but did not answer within 5 s. "
                            "Lightroom may be busy or showing a dialog.",
                            {"reason": "hello_timeout"})
        except _LinkBroken:
            raise ToolError("not_connected", "The plug-in closed the connection during the greeting.",
                            {"reason": "hello_failed"})
        if response.get("ok") is not True:
            code = self._error_of(response)[0]
            if code == "capability_missing":
                self.logger.warning("plug-in cannot make the hello proof (capability_missing)")
                raise ToolError("not_connected", HELLO_NO_HMAC_MESSAGE,
                                {"reason": "capability_missing", "functions": ["LrDigest.HMAC"]})
            if code == "shutting_down":
                raise ToolError("not_connected", "The plug-in is stopping. Try again when Lightroom has restarted it.",
                                {"reason": "shutting_down"})
        result = response.get("result") if response.get("ok") is True else None
        proof = result.get("proof") if isinstance(result, dict) else None
        if proof_matches(proof, self._token, nonce):
            return
        fresh = self._read_token()
        if fresh is not None and fresh != self._token and proof_matches(proof, fresh, nonce):
            self._token = fresh
            return
        self.logger.warning("peer not verified on the plug-in ports")
        raise ToolError("not_connected", PEER_NOT_VERIFIED_MESSAGE, {"reason": "peer_not_verified"})

    def _handshake(self) -> None:
        self._verify_peer()
        for attempt in range(2):
            try:
                response = self._exchange("ping", {}, PING_TIMEOUT)
            except _Timeout:
                raise ToolError("not_connected",
                                "The plug-in accepted the connection but did not answer ping within 5 s. "
                                "Lightroom may be busy or showing a dialog.",
                                {"reason": "ping_timeout"})
            except _LinkBroken:
                raise ToolError("not_connected", "The plug-in closed the connection during ping.",
                                {"reason": "ping_failed"})
            if response.get("ok") is True:
                result = response.get("result")
                if not isinstance(result, dict):
                    raise ToolError("bad_response", "The plug-in answered ping without a result object.")
                protocol = result.get("protocol")
                if protocol != PROTOCOL:
                    raise ToolError("protocol_mismatch",
                                    "The plug-in speaks wire protocol %s; this server needs %d. "
                                    "Install matching versions of the plug-in and the server." % (protocol, PROTOCOL),
                                    {"plugin_protocol": protocol, "server_protocol": PROTOCOL})
                instance = result.get("instance")
                self.instance = instance if isinstance(instance, str) and ID_PATTERN.match(instance) else None
                return
            code, message, details = self._error_of(response)
            if code == "unauthorized":
                fresh = self._read_token()
                if attempt == 0 and fresh is not None and fresh != self._token:
                    self._token = fresh
                    continue
                raise ToolError("not_connected",
                                "The plug-in rejected the token. Restart the server from File > Plug-in Extras > "
                                "Lightroom MCP Editing Plus: Restart Server, then try again.",
                                {"reason": "unauthorized"})
            raise ToolError(code, message, details)
        raise ToolError("not_connected", "The plug-in did not accept the connection.", {"reason": "ping_failed"})

    def _exchange(self, cmd: str, params: Dict[str, Any], timeout: float, with_token: bool = True) -> Dict[str, Any]:
        if self._request_sock is None or self._response_sock is None:
            raise _LinkBroken("not connected")
        self._counter += 1
        request_id = "%s-%d" % (self._prefix, self._counter)
        envelope = {"v": 1, "id": request_id, "cmd": cmd, "params": params}
        if with_token:
            envelope["token"] = self._token
        try:
            line = json.dumps(envelope, ensure_ascii=False, separators=(",", ":"), allow_nan=False)
        except (TypeError, ValueError):
            raise ToolError("invalid_params", "The arguments could not be encoded as JSON.")
        try:
            self._request_sock.settimeout(SEND_TIMEOUT)
            self._request_sock.sendall((line + "\n").encode("utf-8"))
        except OSError:
            raise _LinkBroken("send failed")
        self._last_used = time.monotonic()
        deadline = time.monotonic() + timeout
        while True:
            raw = self._next_line(deadline)
            lenient = False
            try:
                text = raw.decode("utf-8")
            except UnicodeDecodeError:
                text = raw.decode("utf-8", errors="replace")
                lenient = True
            try:
                message = json.loads(text, parse_constant=_reject_constant)
            except (ValueError, RecursionError):
                self._suspect = True
                raise ToolError("bad_response", "The plug-in sent a line that is not valid JSON.")
            if not isinstance(message, dict):
                self._suspect = True
                raise ToolError("bad_response", "The plug-in sent a line that is not a JSON object.")
            if lenient and message.get("ok") is not False:
                self._suspect = True
                raise ToolError("bad_response", "The plug-in sent a result that is not valid UTF-8.")
            response_id = message.get("id")
            if response_id is None or response_id == request_id:
                self._last_used = time.monotonic()
                return message
            shown = response_id if isinstance(response_id, str) and ID_PATTERN.match(response_id) else "?"
            self.logger.debug("discarded late response id=%s", shown)

    def _next_line(self, deadline: float) -> bytes:
        while True:
            index = self._buffer.find(b"\n")
            if index >= 0:
                line = self._buffer[:index]
                self._buffer = self._buffer[index + 1:]
                if line.endswith(b"\r"):
                    line = line[:-1]
                if len(line) > MAX_LINE:
                    self._drop_link("oversized response")
                    raise ToolError("bad_response", "The plug-in sent a response line longer than 16 MiB.")
                if not line.strip():
                    continue
                return line
            if len(self._buffer) > MAX_LINE:
                self._drop_link("oversized response")
                raise ToolError("bad_response", "The plug-in sent a response line longer than 16 MiB.")
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise _Timeout()
            try:
                self._response_sock.settimeout(min(remaining, 1.0))
                chunk = self._response_sock.recv(65536)
            except socket.timeout:
                continue
            except (OSError, AttributeError):
                raise _LinkBroken("receive failed")
            if not chunk:
                raise _LinkBroken("plug-in closed the connection")
            self._buffer += chunk

    def _result_of(self, response: Dict[str, Any]) -> Dict[str, Any]:
        result = response.get("result")
        if result is None or result == []:
            return {}
        if not isinstance(result, dict):
            raise ToolError("bad_response", "The plug-in sent a result that is not an object.")
        return result

    def _error_of(self, response: Dict[str, Any]) -> Tuple[str, str, Optional[Dict[str, Any]]]:
        error = response.get("error")
        if not isinstance(error, dict):
            return ("bad_response", "The plug-in sent an error without details.", None)
        code = error.get("code")
        if not isinstance(code, str) or not re.match(r"^[a-z_]{1,64}$", code):
            code = "internal"
        message = error.get("message")
        if not isinstance(message, str) or not message:
            message = "The plug-in reported %s." % code
        details = error.get("details")
        if not isinstance(details, dict):
            details = None
        return (code, message, details)

    def _drop_link(self, reason: str) -> None:
        had_link = self._request_sock is not None or self._response_sock is not None
        for sock in (self._request_sock, self._response_sock):
            if sock is not None:
                try:
                    sock.close()
                except OSError:
                    pass
        self._request_sock = None
        self._response_sock = None
        self._buffer = b""
        self._suspect = False
        self._release_client_lock()
        if had_link:
            self._last_close = time.monotonic()
            self.logger.info("bridge disconnected reason=%s", reason)

    def _acquire_client_lock(self) -> None:
        if self._lock_fd is not None:
            return
        try:
            fd = os.open(self.config.lock_path, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
        except OSError as exc:
            raise ToolError("not_connected", "Could not open the client lock file: %s." % (exc.strerror or exc),
                            {"reason": "lock_file"})
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError as exc:
            os.close(fd)
            if exc.errno in (errno.EWOULDBLOCK, errno.EAGAIN, errno.EACCES):
                self.logger.info("client lock held")
                raise ToolError("not_connected", LOCK_HELD_MESSAGE, {"reason": "client_lock_held"})
            raise ToolError("not_connected", "Could not lock the client lock file.", {"reason": "lock_file"})
        self._lock_fd = fd

    def _release_client_lock(self) -> None:
        fd = self._lock_fd
        self._lock_fd = None
        if fd is None:
            return
        try:
            fcntl.flock(fd, fcntl.LOCK_UN)
        except OSError:
            pass
        try:
            os.close(fd)
        except OSError:
            pass

    def _read_token(self) -> Optional[str]:
        for attempt in range(TOKEN_RETRIES + 1):
            state, token = self._read_token_once()
            if state == "ok":
                return token
            if state == "missing":
                return None
            if attempt < TOKEN_RETRIES:
                time.sleep(TOKEN_RETRY_DELAY)
        return None

    def _read_token_once(self) -> Tuple[str, Optional[str]]:
        path = self.config.token_path
        try:
            info = os.lstat(path)
        except FileNotFoundError:
            return ("missing", None)
        except OSError:
            return ("invalid", None)
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_size > 256:
            return ("invalid", None)
        if info.st_mode & 0o077:
            try:
                os.chmod(path, 0o600)
                self.logger.warning("token file permissions fixed")
            except OSError:
                return ("invalid", None)
        try:
            fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
            try:
                raw = os.read(fd, 257)
            finally:
                os.close(fd)
        except OSError:
            return ("invalid", None)
        text = raw.decode("ascii", errors="replace").strip()
        if TOKEN_PATTERN.fullmatch(text):
            return ("ok", text)
        return ("invalid", None)
