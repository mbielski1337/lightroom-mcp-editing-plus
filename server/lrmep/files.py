import logging
import os
import re
import stat
import threading
import time

from .errors import ToolError

PREVIEW_NAME = re.compile(r"^lrmep_[0-9]+_[0-9]+\.jpg$")
WORK_NAME = re.compile(r"^py_[0-9]+_[0-9]+\.(jpg|bmp)$")
MIN_PREVIEW_BYTES = 100
MAX_PREVIEW_BYTES = 52428800
MAX_WORK_BYTES = 268435456
SWEEP_AGE = 600.0
SWEEP_INTERVAL = 60.0

_log = logging.getLogger("lrmep")
_counter_lock = threading.Lock()
_counter = [0]
_sweep_lock = threading.Lock()
_last_sweep = [0.0]


class DataDirError(Exception):
    pass


def _ensure_private_dir(path: str) -> None:
    created = False
    try:
        if not os.path.lexists(path):
            os.makedirs(path, mode=0o700)
            created = True
        info = os.lstat(path)
    except FileExistsError:
        info = os.lstat(path)
    except OSError as exc:
        raise DataDirError("cannot create %s: %s" % (path, exc.strerror or exc))
    if stat.S_ISLNK(info.st_mode):
        raise DataDirError("%s is a symbolic link; use a real directory" % path)
    if not stat.S_ISDIR(info.st_mode):
        raise DataDirError("%s is not a directory" % path)
    if info.st_uid != os.getuid():
        raise DataDirError("%s belongs to another user" % path)
    if stat.S_IMODE(info.st_mode) != 0o700:
        if not created:
            raise DataDirError("%s has permissions %o, expected 700; this tool only changes permissions of "
                               "directories it created. Run chmod 700 on it if it is meant for this tool"
                               % (path, stat.S_IMODE(info.st_mode)))
        try:
            os.chmod(path, 0o700)
        except OSError as exc:
            raise DataDirError("cannot set permissions on %s: %s" % (path, exc.strerror or exc))


def ensure_dirs(config) -> None:
    for path in (config.data_dir, config.previews_dir, config.work_dir):
        _ensure_private_dir(path)


def _invalid(reason: str) -> ToolError:
    return ToolError("preview_invalid", "The plug-in returned an unusable preview file: %s." % reason)


def validate_preview_path(config, path) -> str:
    if not isinstance(path, str) or not path or not os.path.isabs(path):
        raise _invalid("the path is not absolute")
    real = os.path.realpath(path)
    if os.path.dirname(real) != os.path.realpath(config.previews_dir):
        raise _invalid("it is not in the previews folder")
    if not PREVIEW_NAME.match(os.path.basename(real)) or not PREVIEW_NAME.match(os.path.basename(path)):
        raise _invalid("the file name does not match")
    try:
        info = os.lstat(path)
    except OSError:
        raise _invalid("the file does not exist")
    if not stat.S_ISREG(info.st_mode):
        raise _invalid("it is not a regular file")
    if info.st_uid != os.getuid():
        raise _invalid("it belongs to another user")
    if info.st_size < MIN_PREVIEW_BYTES or info.st_size > MAX_PREVIEW_BYTES:
        raise _invalid("its size is out of range")
    return real


def _read_no_follow(path: str, limit: int) -> bytes:
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    try:
        chunks = []
        total = 0
        while True:
            chunk = os.read(fd, 1048576)
            if not chunk:
                break
            total += len(chunk)
            if total > limit:
                raise ToolError("internal", "A temporary image file is larger than expected.")
            chunks.append(chunk)
        return b"".join(chunks)
    finally:
        os.close(fd)


def read_preview(path: str) -> bytes:
    try:
        return _read_no_follow(path, MAX_PREVIEW_BYTES)
    except OSError:
        raise _invalid("it could not be read")


def read_work_file(path: str) -> bytes:
    try:
        return _read_no_follow(path, MAX_WORK_BYTES)
    except OSError as exc:
        raise ToolError("sips_failed", "The converted image could not be read: %s." % (exc.strerror or exc))


def new_work_path(config, extension: str) -> str:
    if extension not in ("jpg", "bmp"):
        raise ToolError("internal", "Unsupported work file type.")
    with _counter_lock:
        _counter[0] += 1
        number = _counter[0]
    return os.path.join(config.work_dir, "py_%d_%d.%s" % (os.getpid(), number, extension))


def safe_remove(config, path, kind: str) -> bool:
    if not isinstance(path, str) or not path:
        return False
    directory = os.path.realpath(os.path.dirname(os.path.abspath(path)))
    name = os.path.basename(path)
    if kind == "preview":
        allowed = directory == os.path.realpath(config.previews_dir) and bool(PREVIEW_NAME.match(name))
    elif kind == "preview_sweep":
        allowed = (directory == os.path.realpath(config.previews_dir)
                   and name.startswith("lrmep_") and name.endswith(".jpg"))
    elif kind == "work":
        allowed = directory == os.path.realpath(config.work_dir) and bool(WORK_NAME.match(name))
    else:
        allowed = False
    if not allowed:
        _log.warning("refused to remove a file kind=%s", kind)
        return False
    target = os.path.join(directory, name)
    try:
        info = os.lstat(target)
    except FileNotFoundError:
        return False
    except OSError:
        _log.warning("could not inspect a file for removal kind=%s", kind)
        return False
    if not stat.S_ISREG(info.st_mode):
        _log.warning("refused to remove a non-regular file kind=%s", kind)
        return False
    if info.st_uid != os.getuid() or info.st_nlink != 1:
        _log.warning("refused to remove a file with another owner or several links kind=%s", kind)
        return False
    if os.path.realpath(target) != target:
        _log.warning("refused to remove a file whose path does not resolve to itself kind=%s", kind)
        return False
    try:
        os.remove(target)
    except FileNotFoundError:
        return False
    except OSError:
        _log.warning("could not remove a file kind=%s", kind)
        return False
    return True


def _sweep_dir(config, directory: str, kind: str, now: float) -> int:
    removed = 0
    try:
        entries = list(os.scandir(directory))
    except OSError:
        return 0
    for entry in entries:
        name = entry.name
        if kind == "preview_sweep":
            if not (name.startswith("lrmep_") and name.endswith(".jpg")):
                continue
        elif not WORK_NAME.match(name):
            continue
        try:
            if not entry.is_file(follow_symlinks=False):
                continue
            mtime = entry.stat(follow_symlinks=False).st_mtime
        except OSError:
            continue
        if now - mtime > SWEEP_AGE:
            if safe_remove(config, os.path.join(directory, name), kind):
                removed += 1
    return removed


def sweep(config) -> int:
    now = time.time()
    removed = _sweep_dir(config, config.previews_dir, "preview_sweep", now)
    removed += _sweep_dir(config, config.work_dir, "work", now)
    with _sweep_lock:
        _last_sweep[0] = time.monotonic()
    if removed:
        _log.info("sweep removed=%d", removed)
    return removed


def maybe_sweep(config) -> int:
    with _sweep_lock:
        due = _last_sweep[0] == 0.0 or time.monotonic() - _last_sweep[0] >= SWEEP_INTERVAL
    if not due:
        return 0
    return sweep(config)
