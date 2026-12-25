#!/usr/bin/env bash
# Exercise the SQLite and session adapters using disposable metadata only.
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d /tmp/cooktop-providers.XXXXXXXX)
worker=
cleanup() {
  if [[ -n $worker ]]; then
    kill "$worker" 2>/dev/null || true
    wait "$worker" 2>/dev/null || true
  fi
  rm -rf "$scratch"
}
trap cleanup EXIT
cp sampler/*.blood sampler/*.c tests/providers.blood "$scratch/"
cd "$scratch"
# SQLite's NOFOLLOW rejects macOS's /var symlink.
COOKTOP_TEST_ROOT="$(pwd -P)/data"
export COOKTOP_TEST_ROOT
export TZ=UTC
mkdir -p data/{codex,claude/sessions,git/team/.git,git/team/orbit/src}
touch data/git/team/orbit/.git
config=data/config
stamp=123
if [[ $(uname -s) == Darwin ]]; then
  config='data/Library/Application Support'
  stamp='Mon Jan  1 00:00:00 2024'
  # A local executable lets macOS expose a synthetic environment. A signed
  # system binary such as /bin/sleep may hide its environment.
  clang -x c -o cargo - <<'C'
#include <unistd.h>
int main(void) { sleep(300); }
C
  (
    cd data/git/team/orbit/src
    exec env -i CODEX_THREAD_ID=00000001-0000-0000-0000-000000000001 "$scratch/cargo" test \
      CODEX_THREAD_ID=00000002-0000-0000-0000-000000000002
  ) &
  worker=$!
  export COOKTOP_TEST_PID="$worker"
fi
mkdir -p "$config/Cursor/User/globalStorage"
export CODEX_HOME="$COOKTOP_TEST_ROOT/codex" CLAUDE_CONFIG_DIR="$COOKTOP_TEST_ROOT/claude"
export XDG_CONFIG_HOME="$COOKTOP_TEST_ROOT/config"
sqlite3 data/codex/state_5.sqlite <<'SQL'
CREATE TABLE threads (id, name, cwd, updated_at, source, archived);
CREATE TABLE thread_attachments (thread_id, identity_key, attachment_type, created_at);
INSERT INTO threads VALUES ('00000001-0000-0000-0000-000000000001','Lighting','/demo/Projects/orbit',unixepoch(),'vscode',0);
INSERT INTO threads VALUES ('00000002-0000-0000-0000-000000000002','Old','/demo/Projects/orbit',unixepoch(),'vscode',1);
INSERT INTO thread_attachments SELECT id,'/demo/.codex/worktrees/lights/orbit','worktree',unixepoch() FROM threads;
SQL
sqlite3 data/codex/thread_history_1.sqlite <<'SQL'
CREATE TABLE thread_items (thread_id,rollout_ordinal,item_type,item_json,created_at_ms);
INSERT INTO thread_items VALUES ('00000001-0000-0000-0000-000000000001',1,'commandExecution',
 '{"cwd":"/demo/Projects/other","command":"systemd-run --user --unit=orbit-tests.service cargo test","aggregatedOutput":"should not appear"}',unixepoch()*1000);
INSERT INTO thread_items VALUES ('00000001-0000-0000-0000-000000000001',2,'agentMessage',
 '{"cwd":"/demo/Projects/ignored","command":"systemd-run --unit=ignored test"}',unixepoch()*1000);
SQL
sqlite3 "$config/Cursor/User/globalStorage/state.vscdb" <<'SQL'
CREATE TABLE composerHeaders (composerId, value, recency, isArchived, isSubagent);
INSERT INTO composerHeaders VALUES ('00000003-0000-0000-0000-000000000003',
 '{"name":"Level editor","agentLocation":{"type":"worktree","worktreePath":"/demo/Projects/editor"}}',unixepoch()*1000,0,0);
SQL
trace=data/.cursor/projects/demo-Projects-editor/agent-transcripts/00000003-0000-0000-0000-000000000003
mkdir -p "$trace"
touch "$trace/00000003-0000-0000-0000-000000000003.jsonl"
cat >data/claude/sessions/998.json <<JSON
{"pid":998,"procStart":"$stamp","name":"Maps","sessionId":"00000004-0000-0000-0000-000000000004","cwd":"/demo/Projects/maps"}
JSON
blood test --release
