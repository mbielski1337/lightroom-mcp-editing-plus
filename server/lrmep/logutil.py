import logging
import os
import sys
import time

LOG_CAP = 262144
MAX_LINE = 500
MAX_TRACE = 4000

LEVELS = {"debug": logging.DEBUG, "info": logging.INFO, "warn": logging.WARNING}


def _single_line(text: str, limit: int, joiner: str = " ") -> str:
    value = text.replace("\r\n", "\n").replace("\r", "\n").replace("\n", joiner)
    if len(value) > limit:
        value = value[:limit]
    return value


class LineFormatter(logging.Formatter):
    def format(self, record: logging.LogRecord) -> str:
        stamp = time.strftime("%Y-%m-%dT%H:%M:%S", time.localtime(record.created))
        level = "WARN" if record.levelno == logging.WARNING else record.levelname
        message = _single_line(record.getMessage(), MAX_LINE)
        if record.exc_info:
            trace = self.formatException(record.exc_info)
            message = message + " | " + _single_line(trace, MAX_TRACE, " | ")
        return "%s %s %s" % (stamp, level, message)


def _write_whole(path: str, content: bytes) -> None:
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_NOFOLLOW, 0o600)
    try:
        if content:
            os.write(fd, content)
    finally:
        os.close(fd)


def _read_whole(path: str) -> bytes:
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    try:
        chunks = []
        while True:
            chunk = os.read(fd, 65536)
            if not chunk:
                break
            chunks.append(chunk)
        return b"".join(chunks)
    finally:
        os.close(fd)


class CappedFileHandler(logging.Handler):
    def __init__(self, path: str, cap: int = LOG_CAP) -> None:
        super().__init__()
        self.path = path
        self.rotated_path = path + ".1"
        self.cap = cap

    def emit(self, record: logging.LogRecord) -> None:
        try:
            line = (self.format(record) + "\n").encode("utf-8", "replace")
            fd = os.open(self.path, os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_NOFOLLOW, 0o600)
            try:
                os.write(fd, line)
                size = os.fstat(fd).st_size
            finally:
                os.close(fd)
            if size > self.cap:
                self._rotate()
        except Exception:
            pass

    def _rotate(self) -> None:
        try:
            content = _read_whole(self.path)
            _write_whole(self.rotated_path, content)
            _write_whole(self.path, b"")
        except Exception:
            pass


def setup_logging(config) -> logging.Logger:
    logger = logging.getLogger("lrmep")
    for handler in list(logger.handlers):
        logger.removeHandler(handler)
        try:
            handler.close()
        except Exception:
            pass
    level = LEVELS.get(getattr(config, "log_level", "info"), logging.INFO)
    logger.setLevel(level)
    logger.propagate = False
    formatter = LineFormatter()
    file_handler = CappedFileHandler(config.log_path)
    file_handler.setLevel(level)
    file_handler.setFormatter(formatter)
    logger.addHandler(file_handler)
    error_handler = logging.StreamHandler(sys.stderr)
    error_handler.setLevel(logging.WARNING)
    error_handler.setFormatter(formatter)
    logger.addHandler(error_handler)
    return logger
