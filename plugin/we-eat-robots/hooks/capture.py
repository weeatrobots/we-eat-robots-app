#!/usr/bin/env python3
"""We Eat Robots capture hook.

Sends one JSON line of session metadata per Claude Code lifecycle event to the
local collector's Unix socket, or appends it to the recovery spool when the
collector is down. Prints nothing and always exits 0.

Scope comes first: an event whose config folder is not an allowed one, or whose
working directory, project directory or transcript sits under a denied folder,
is dropped before anything is written. A drop leaves only a marker (time,
reason, session id) on the socket; nothing out of scope reaches the spool.

Prompt text, tool input and output, assistant text and notification messages
are never copied. Runs on the macOS system Python (3.9), so no newer syntax.
"""
import datetime
import fcntl
import json
import os
import socket
import subprocess
import sys
import time
import unicodedata
import uuid

T0 = time.monotonic()
SCHEMA = 1
HOME = os.path.expanduser("~")
BASE = os.environ.get("WER_HOME") or os.path.join(HOME, "Library", "Application Support", "WeEatRobots")
SOCKET = os.path.join(BASE, "capture.sock")
SPOOL = os.path.join(BASE, "spool", "events.jsonl")
SCOPE = os.path.join(BASE, "scope.json")
VERSIONS_DIR = os.path.join(HOME, ".local", "share", "claude", "versions")

# Input fields copied as-is: ids, enums, numbers, booleans, and the paths the scope check reads.
COPY = (
    "session_id", "prompt_id", "cwd", "transcript_path", "source", "reason",
    "notification_type", "session_title", "agent_id", "agent_type",
    "permission_mode", "seconds_since_last_response",
)


def now_iso():
    return datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")


def canon(path):
    """Absolute, symlinks resolved, Unicode NFC, case-folded (APFS volumes here are case-insensitive)."""
    real = os.path.realpath(os.path.expanduser(path))
    return unicodedata.normalize("NFC", real).casefold()


def parts(path):
    return [p for p in canon(path).split(os.sep) if p]


def under(path, folder):
    """True when path is folder or inside it, compared by whole path components."""
    p, f = parts(path), parts(folder)
    return len(p) >= len(f) and p[:len(f)] == f


def encoded_project_folder(folder):
    """Claude Code names a project folder after its path with '/' and '.' replaced by '-'."""
    return canon(folder).replace(os.sep, "-").replace(".", "-")


def load_scope():
    with open(SCOPE) as f:
        scope = json.load(f)
    return [canon(d) for d in scope["config_dirs"]], list(scope["deny_paths"])


def out_of_scope(payload, config_dir, project_dir, allowed, deny):
    """Return the drop reason, or None when the event is in scope."""
    if not payload.get("cwd"):
        return "path_unknown"  # without a working directory the folder scope cannot be proven
    if canon(config_dir) not in allowed:
        return "config_dir"
    for key, value in (("cwd", payload.get("cwd")), ("project_dir", project_dir),
                       ("transcript_path", payload.get("transcript_path"))):
        if value and any(under(value, d) for d in deny):
            return "deny_path"
    transcript = payload.get("transcript_path")
    if transcript:
        if not any(under(transcript, c) for c in allowed):
            return "config_dir"
        folder = os.path.basename(os.path.dirname(canon(transcript)))
        for d in deny:
            enc = encoded_project_folder(d)
            if folder == enc or folder.startswith(enc + "-"):
                return "deny_path"
    return None


def claude_ancestor():
    """The nearest ancestor (up to three levels) named claude or run from Claude Code's
    versions folder: its pid, tty, and start time (which tells a reused pid apart)."""
    pid, level = os.getppid(), 0
    while pid > 1 and level < 3:
        out = subprocess.run(["ps", "-o", "ppid=,tty=,lstart=,comm=", "-p", str(pid)],
                             stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True).stdout.strip()
        if not out:
            break
        fields = out.split(None, 7)
        ppid, tty, start, comm = fields[0], fields[1], " ".join(fields[2:7]), fields[7]
        if os.path.basename(comm) == "claude" or (
                os.path.isabs(comm) and os.path.dirname(os.path.realpath(comm)) == os.path.realpath(VERSIONS_DIR)):
            return pid, tty, start
        pid, level = int(ppid), level + 1
    return None, None, None


def send(line):
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(0.2)
    try:
        s.connect(SOCKET)
        s.sendall(line)
    finally:
        s.close()


def spool(line):
    """Append under an exclusive lock, to the file the spool path names at that moment.

    The collector drains by renaming the spool, then locking and reading the renamed
    file. A writer that opened the old file and locks it later sees the path now names
    another file (or none) and reopens, so no append lands in a file already read.
    """
    os.makedirs(os.path.dirname(SPOOL), mode=0o700, exist_ok=True)
    pause = float(os.environ.get("WER_TEST_SPOOL_PAUSE") or 0) if os.environ.get("WER_HOME") else 0
    for _ in range(10):
        fd = os.open(SPOOL, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o600)
        try:
            if pause:
                time.sleep(pause)  # tests only: hold the file open across a drain
            fcntl.flock(fd, fcntl.LOCK_EX)
            mine = os.fstat(fd)
            try:
                named = os.stat(SPOOL)
            except FileNotFoundError:
                named = None
            if named is None or (named.st_dev, named.st_ino) != (mine.st_dev, mine.st_ino):
                pause = 0
                continue
            os.write(fd, line)
            return
        finally:
            os.close(fd)
    raise RuntimeError("spool moved on every attempt")


def encode(rec):
    return (json.dumps(rec, separators=(",", ":")) + "\n").encode("utf-8")


def main():
    try:
        payload = json.loads(sys.stdin.buffer.read() or b"{}")
    except ValueError:
        payload = {}
    base = {"v": SCHEMA, "id": str(uuid.uuid4()), "ts": now_iso()}
    env = os.environ
    config_dir = env.get("CLAUDE_CONFIG_DIR") or os.path.join(HOME, ".claude")
    project_dir = env.get("CLAUDE_PROJECT_DIR")
    try:
        allowed, deny = load_scope()
        reason = out_of_scope(payload, config_dir, project_dir, allowed, deny)
    except Exception:
        reason = "scope_unreadable"
    if reason:
        # Socket only: a stopped collector keeps nothing about an out-of-scope session.
        marker = dict(base, event="_dropped", reason=reason)
        if reason != "scope_unreadable" and payload.get("session_id"):
            marker["session_id"] = payload["session_id"]
        try:
            send(encode(marker))
        except Exception:
            pass
        return 0
    rec = dict(base, event=payload.get("hook_event_name"))
    for key in COPY:
        if key in payload:
            rec[key] = payload[key]
    rec["config_dir"] = os.path.realpath(os.path.expanduser(config_dir))
    rec["project_dir"] = project_dir
    rec["entrypoint"] = env.get("CLAUDE_CODE_ENTRYPOINT")
    rec["bridge"] = bool(env.get("CLAUDE_CODE_BRIDGE_SESSION_ID"))
    try:
        rec["claude_pid"], rec["claude_tty"], rec["claude_start"] = claude_ancestor()
    except Exception:
        rec["claude_pid"], rec["claude_tty"], rec["claude_start"] = None, None, None
    rec["hook_ms"] = round((time.monotonic() - T0) * 1000, 1)
    line = encode(rec)
    try:
        send(line)
    except Exception:
        try:
            spool(line)
        except Exception:
            pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
