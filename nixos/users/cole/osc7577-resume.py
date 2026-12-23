"""Claude Code SessionStart/SessionEnd hook: tells herdr-core (or any OSC 7577
terminal) to bring this session back with `claude --resume <id>` after a reboot.

Hooks run without a controlling terminal, so the report is written to the tty
of the claude process itself.
"""

import base64
import hashlib
import json
import os
import shutil
import subprocess
import sys
import time

# Flags worth keeping on resume. ponytail: ps args split on whitespace, so a
# value with spaces breaks; read the real argv if that ever matters.
VALUE_FLAGS = {"--effort", "--model", "--permission-mode"}
BOOL_FLAGS = {"--dangerously-skip-permissions"}


def ps(pid, field):
    out = subprocess.run(
        ["ps", "-ww", "-o", field + "=", "-p", str(pid)],
        capture_output=True,
        text=True,
    ).stdout
    return out.strip()


def claude_ancestor():
    pid = os.getppid()
    while pid > 1:
        if os.path.basename(ps(pid, "comm")).lstrip(".").startswith("claude"):
            return pid
        pid = int(ps(pid, "ppid") or 0)
    return 0


def kept_flags(words):
    kept = []
    for i, w in enumerate(words):
        name = w.split("=", 1)[0]
        if name in BOOL_FLAGS or (name in VALUE_FLAGS and "=" in w):
            kept.append(w)
        elif name in VALUE_FLAGS:
            kept += words[i : i + 2]
    return kept


def b64(s):
    return base64.b64encode(s.encode()).decode()


def start_cwd(hook):
    # hook["cwd"] follows every cd the agent makes, so after a compaction it is
    # some worktree; the session began in the first cwd its transcript records.
    try:
        with open(hook["transcript_path"]) as f:
            for line in f:
                if '"cwd":' in line:
                    cwd = json.loads(line).get("cwd")
                    if cwd:
                        return cwd
    except (KeyError, OSError, ValueError):
        pass
    return hook["cwd"]


def main():
    token = os.environ.get("OSC7577_TOKEN", "")
    if not token:
        return
    hook = json.load(sys.stdin)
    event = hook.get("hook_event_name")
    if hook.get("agent_id"):
        return
    # Only a deliberate quit clears: `other` may be a signal at shutdown, and
    # clear/resume are followed by a SessionStart that reports the new id.
    if event == "SessionEnd" and hook.get("reason") not in ("prompt_input_exit", "logout"):
        return

    pid = claude_ancestor()
    tty = ps(pid, "tty") if pid else ""
    if not tty or tty.startswith("?"):
        return
    words = ps(pid, "args").split()[1:]
    if "-p" in words or "--print" in words:
        return

    body = "pid=%d:time=%d" % (pid, time.time())
    if event == "SessionEnd":
        body += ":clear=1"
    else:
        argv = [shutil.which("claude") or "claude", *kept_flags(words), "--resume", hook["session_id"]]
        body += ":argv=" + ",".join(map(b64, argv)) + ":cwd=" + b64(start_cwd(hook))
    mac = hashlib.sha256((body + ":" + token).encode()).hexdigest()
    fd = os.open("/dev/" + tty, os.O_WRONLY | os.O_NOCTTY)
    try:
        os.write(fd, ("\x1b]7577;%s:mac=%s\x1b\\" % (body, mac)).encode())
    finally:
        os.close(fd)


if __name__ == "__main__":
    try:
        main()
    except Exception:
        pass
