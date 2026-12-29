#!/usr/bin/python3 -I
"""Add or remove an agent-only PATH entry for the local Cooktop build."""

import os
import sys
from pathlib import Path

BLOCK = b'''
# >>> Cooktop VM jobs >>>
if [[ -n ${CODEX_THREAD_ID:-}${CLAUDE_CODE_SESSION_ID:-}${CURSOR_CONVERSATION_ID:-} && ${COOKTOP_VM_DISABLE:-0} != 1 && -x "$HOME/Applications/Cooktop.app/Contents/Resources/agents/docker" ]]; then
  path=("$HOME/Applications/Cooktop.app/Contents/Resources/agents" "${(@)path:#$HOME/Applications/Cooktop.app/Contents/Resources/agents}")
fi
# <<< Cooktop VM jobs <<<
'''


def change(action):
    root = Path(os.environ.get("ZDOTDIR") or Path.home())
    tools = Path.home() / "Applications/Cooktop.app/Contents/Resources/agents"
    if action == "install" and not all(os.access(tools / name, os.X_OK) for name in ("dagger", "docker")):
        sys.exit("Install this build in ~/Applications first.")
    # Non-interactive shells read .zshenv. Login profiles may reorder PATH,
    # so move the same directory to the front once more at the end of login.
    files = [root / ".zshenv", root / ".zlogin"]
    for file in files:
        if file.is_symlink() or (file.exists() and not file.is_file()):
            sys.exit(f"Expected a regular file at {file}.")
        if file.exists():
            data = file.read_bytes()
            if b"# >>> Cooktop VM jobs >>>" in data and data.count(BLOCK) != 1:
                sys.exit(f"Please check the edited Cooktop block in {file}.")
    os.umask(0o077)
    for file in files:
        if action == "install":
            with file.open("a+b") as stream:
                stream.seek(0)
                if BLOCK not in stream.read():
                    stream.write(BLOCK)
        elif file.exists():
            with file.open("r+b") as stream:
                data = stream.read()
                start = data.find(BLOCK)
                if start >= 0:
                    stream.seek(start)
                    stream.write(data[start + len(BLOCK):])
                    stream.truncate()


if len(sys.argv) != 2 or sys.argv[1] not in ("install", "remove"):
    sys.exit("Usage: macos/agent-path.py install|remove")
change(sys.argv[1])
