const assert = require("node:assert/strict")
const fs = require("node:fs")
const vm = require("node:vm")
const command = vm.runInNewContext(fs.readFileSync(__dirname + "/../Actions.js","utf8") + "\ncommand")
const id = "12345678-0000-0000-0000-000000000000"
const home = "/home/demo"
const link = ["Codex","<img> $(false)",id,"session",home + "/Projects/game",""]
const args = (copy = false) => Array.from(command(link,home,copy))
assert.deepEqual(args(), ["xdg-open","codex://threads/" + id])
assert.deepEqual(args(true), ["wl-copy","--sensitive","--",id])
link[0] = "Claude Code"
assert.deepEqual(args(), ["wl-copy","--sensitive","--","claude --resume " + id])
link[0] = "Cursor"
assert.deepEqual(args(), ["cursor",link[4]])
link[5] = "transcript"
assert.deepEqual(args(), ["cursor",home + "/.cursor/projects/home-demo-Projects-game/agent-transcripts/" + id + "/" + id + ".jsonl"])
link[4] = home + "/../other"
assert.deepEqual(args(), [])
link[0] = "Codex"
link[2] = id + "?extra"
assert.deepEqual(args(), [])
assert.deepEqual(args(true), [])
console.log("Provider actions passed")
