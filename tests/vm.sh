#!/usr/bin/env bash
# Run after ./build.sh --with-vm on macOS. No Docker or Dagger required.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ -x Cooktop.app/Contents/MacOS/cooktop-vm ]] || { echo 'Run ./build.sh --with-vm first.' >&2; exit 1; }
root=$(mktemp -d /tmp/cooktop-vm.XXXXXXXX)
pid=
cleanup() {
  if [[ -n $pid ]]; then
    kill "$pid" 2>/dev/null || true
    wait "$pid" || true
  fi
  rm -rf "$root"
}
trap cleanup EXIT
# As in providers.sh, SQLite's NOFOLLOW needs the physical path on macOS.
root=$(cd "$root" && pwd -P)
app="$root/Applications/Cooktop.app"
mkdir -p "$root"/{Applications,real,alternate}
ln -s "$PWD/Cooktop.app" "$app"
tools="$app/Contents/Resources/agents"
id=11111111-1111-1111-1111-111111111111
printf "path=(\"\$HOME/real\" \$path)" > "$root/.zshenv"
printf "path=(\"\$HOME/alternate\" \$path)\n" > "$root/.zprofile"
cp "$root/.zshenv" "$root/before"
cat > "$root/real/dagger" <<'SH'
#!/bin/sh
case "$PATH" in *Cooktop.app*) exit 80 ;; esac
case "$1" in
  call) printf '%s' "${OTEL_EXPORTER_OTLP_METRICS_ENDPOINT:-none}" ;;
  fail) exit 42 ;;
  *) printf '%s' "$0" ;;
esac
SH
cat > "$root/real/docker" <<'SH'
#!/bin/sh
printf '%s\n' "$@"
SH
chmod +x "$root"/real/*
cp "$root/real/dagger" "$root/alternate/dagger"

fixture() {
  env -i "HOME=$root" PATH=/usr/bin:/bin:/usr/sbin:/sbin "$@"
}
agent() {
  fixture "CODEX_THREAD_ID=$id" "$@"
}
fixture ./macos/agent-path.py install
fixture ./macos/agent-path.py install
[[ $(grep -c '^# >>> Cooktop VM jobs' "$root/.zshenv") == 1 ]]
[[ $(grep -c '^# >>> Cooktop VM jobs' "$root/.zlogin") == 1 ]]
[[ $(fixture /bin/zsh -c 'command -v dagger') == "$root/real/dagger" ]]
[[ $(agent COOKTOP_VM_DISABLE=1 /bin/zsh -c 'command -v docker') == "$root/real/docker" ]]
[[ $(agent /bin/zsh -c 'command -v docker') == "$tools/docker" ]]
[[ $(agent /bin/zsh -lc 'command -v dagger') == "$tools/dagger" ]]
[[ $(agent /bin/zsh -c 'dagger version') == "$root/real/dagger" ]]
[[ $(agent /bin/zsh -lc 'dagger version') == "$root/alternate/dagger" ]]
[[ $(agent /bin/zsh -c 'dagger call') == none ]]
[[ $(agent /bin/zsh -c 'docker run --rm image "two words" "" hi') == $'run\n--rm\nimage\ntwo words\n\nhi' ]]
status=0
agent /bin/zsh -c 'dagger fail' || status=$?
[[ $status == 42 ]]

env -i "HOME=$root" "$app/Contents/MacOS/cooktop-vm" --collect > "$root/samples" &
pid=$!
socket="$root/Library/Caches/ncecil.cooktop/launch.sock"
for ((i=0; i<80; i++)); do
  if [[ -S "$socket" ]]; then break; fi
  sleep 0.05
done
[[ -S "$socket" ]]
endpoint=$(agent /bin/zsh -c 'dagger call')
[[ $endpoint == http://127.0.0.1:*/v1/metrics/* && $endpoint != *"$id"* ]]
[[ $(agent /bin/zsh -c 'dagger call') != "$endpoint" ]]
[[ $(agent OTEL_EXPORTER_OTLP_METRICS_ENDPOINT=existing /bin/zsh -c 'dagger call') == existing ]]
[[ $(agent OTEL_EXPORTER_OTLP_HEADERS=custom /bin/zsh -c 'dagger call') == none ]]
[[ $(agent DOCKER_HOST=ssh://remote /bin/zsh -c 'dagger call') == none ]]
[[ $(agent CURSOR_CONVERSATION_ID="$id" /bin/zsh -c 'dagger call') == none ]]
[[ $(agent /bin/zsh -c 'COOKTOP_VM_DISABLE=1 dagger call') == none ]]
[[ $(agent /bin/zsh -c 'docker run --cidfile custom image') == $'run\n--cidfile\ncustom\nimage' ]]
[[ $(head -1 "$root/samples") == '[]' ]]

# Exercise the bundled sampler's nonblocking pipe, including the opt-out.
fixture /usr/bin/python3 -I - "$app/Contents/MacOS/cooktop-sampler" "$id" <<'PY'
import json
from pathlib import Path
import select
import sqlite3
import subprocess
import sys

sampler, token = sys.argv[1:]
index = Path.home() / ".codex"
index.mkdir()
with sqlite3.connect(index / "state_5.sqlite") as db:
    db.execute("CREATE TABLE threads(id, name, cwd, updated_at, source, archived)")
    db.execute("INSERT INTO threads VALUES (?, 'Copper', '/demo', 1, 'vscode', 0)", (token,))
db.close()


def read(proc):
    assert select.select([proc.stdout], [], [], 7)[0], "host sampling stalled"
    return json.loads(proc.stdout.readline())


row = ["Codex:" + token, "1 build job", "1", "750", "1572864"]
frame = json.dumps([row]).encode() + b"\n"
for flags in ([], ["--vm-stdin", "--no-links"], ["--vm-stdin"]):
    with subprocess.Popen([sampler, *flags], stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE) as proc:
        try:
            proc.stdin.write(b"[]\n" + frame + b"incomplete")
            proc.stdin.flush()
            sample = read(proc)
            assert "vm" not in sample
            if not flags:
                assert sample["agents"] == [[], [], [], []]
            elif "--no-links" in flags:
                assert "agents" not in sample
            else:
                cpu, ram, gpu, disk = sample["agents"]
                assert cpu[0][:3] == ["Codex", "1 build job", 0]
                assert abs(cpu[0][3] - 75 / sample["cores"]) <= 0.051
                assert ram[0][3] == 1.5 and ram[0][4][:4] == ["Codex", "Copper", token, "session"]
                assert not gpu and not disk
                assert all(r[1] != "1 build job" for metric in sample["ranks"] for r in metric)
                assert read(proc)["agents"] == [[], [], [], []]
                # Drop the unfinished line and recover at the next boundary.
                proc.stdin.write(b"\n" + frame)
                proc.stdin.flush()
                assert read(proc)["agents"][1] == ram
        finally:
            proc.terminate()
PY

fixture ./macos/agent-path.py remove
fixture ./macos/agent-path.py remove
cmp "$root/.zshenv" "$root/before"
[[ ! -s "$root/.zlogin" ]]
# Refuse to follow a profile symlink or partially edit the other profile.
ln -sf "$root/.zshenv" "$root/.zlogin"
if fixture ./macos/agent-path.py install 2>/dev/null; then exit 1; fi
cmp "$root/.zshenv" "$root/before"
echo "macOS VM launchers passed"
