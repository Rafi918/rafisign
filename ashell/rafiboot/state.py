"""Where rafiboot keeps its own files (the engine keeps its state in
the same folder — the `rafiboot` command points the engine's
$SIBOOT_HOME here, so pairing records, the saved sign-in and the log
all live together).

a-Shell's $HOME is the app's container and can't be written; its
Documents folder can. Everything lives in ~/Documents/.rafiboot."""

import os


def home():
    """`$RAFIBOOT_HOME`, else ~/Documents/.rafiboot (a-Shell), else ~/.rafiboot."""
    if os.environ.get("RAFIBOOT_HOME"):
        return os.environ["RAFIBOOT_HOME"]
    base = os.path.expanduser("~")
    docs = os.path.join(base, "Documents")
    return os.path.join(docs if os.path.isdir(docs) else base, ".rafiboot")


def path(name):
    return os.path.join(home(), name)


def read_text(name, default=""):
    try:
        with open(path(name), encoding="utf-8") as f:
            return f.read()
    except (OSError, UnicodeDecodeError):
        return default


def write_private(target, data):
    """Writes `data` whole or not at all: to a file beside it, then in
    its place, readable by this user only (the engine state's shape)."""
    os.makedirs(os.path.dirname(target) or ".", exist_ok=True)
    tmp = target + ".tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data if isinstance(data, (bytes, bytearray)) else data.encode())
            f.flush()
            os.fsync(f.fileno())
    except BaseException:
        try:
            os.remove(tmp)
        except OSError:
            pass
        raise
    os.replace(tmp, target)
