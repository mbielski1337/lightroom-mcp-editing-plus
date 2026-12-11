import os
import re
from typing import Mapping

DEFAULT_REQUEST_PORT = 52731
DEFAULT_RESPONSE_PORT = 52732
DEFAULT_DATA_DIR = "~/.lightroom-mcp-editing-plus"
DEFAULT_MAX_IMAGE_BYTES = 3000000
LOG_LEVELS = ("debug", "info", "warn")

_DIGITS = re.compile(r"^[0-9]+$")


class ConfigError(Exception):
    def __init__(self, name: str, reason: str) -> None:
        self.name = name
        self.reason = reason
        super().__init__("invalid %s: %s" % (name, reason))


class Config(object):
    def __init__(self, request_port: int, response_port: int, data_dir: str,
                 max_image_bytes: int, log_level: str) -> None:
        self.request_port = request_port
        self.response_port = response_port
        self.data_dir = data_dir
        self.previews_dir = os.path.join(data_dir, "previews")
        self.work_dir = os.path.join(data_dir, "work")
        self.token_path = os.path.join(data_dir, "token")
        self.lock_path = os.path.join(data_dir, "client.lock")
        self.log_path = os.path.join(data_dir, "server.log")
        self.max_image_bytes = max_image_bytes
        self.log_level = log_level


def _int_setting(environ: Mapping[str, str], name: str, default: int, low: int, high: int) -> int:
    raw = environ.get(name)
    if raw is None or raw.strip() == "":
        return default
    text = raw.strip()
    if not _DIGITS.match(text):
        raise ConfigError(name, "not a whole number")
    value = int(text)
    if value < low or value > high:
        raise ConfigError(name, "must be between %d and %d" % (low, high))
    return value


def _data_dir_setting(environ: Mapping[str, str]) -> str:
    raw = environ.get("LRMEP_DATA_DIR")
    if raw is None or raw.strip() == "":
        raw = DEFAULT_DATA_DIR
    expanded = os.path.expanduser(raw.strip())
    if "\x00" in expanded or "\n" in expanded or "\r" in expanded:
        raise ConfigError("LRMEP_DATA_DIR", "contains a control character")
    if not os.path.isabs(expanded):
        raise ConfigError("LRMEP_DATA_DIR", "must be an absolute path")
    return os.path.normpath(expanded)


def load_config(environ: Mapping[str, str]) -> Config:
    request_port = _int_setting(environ, "LRMEP_REQUEST_PORT", DEFAULT_REQUEST_PORT, 1024, 65535)
    response_port = _int_setting(environ, "LRMEP_RESPONSE_PORT", DEFAULT_RESPONSE_PORT, 1024, 65535)
    if response_port == request_port:
        raise ConfigError("LRMEP_RESPONSE_PORT", "must differ from LRMEP_REQUEST_PORT")
    data_dir = _data_dir_setting(environ)
    max_image_bytes = _int_setting(environ, "LRMEP_MAX_IMAGE_BYTES", DEFAULT_MAX_IMAGE_BYTES, 200000, 4500000)
    level_raw = environ.get("LRMEP_LOG_LEVEL")
    level = (level_raw or "").strip().lower() or "info"
    if level not in LOG_LEVELS:
        raise ConfigError("LRMEP_LOG_LEVEL", "must be debug, info or warn")
    return Config(request_port, response_port, data_dir, max_image_bytes, level)
