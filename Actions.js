// Build argument vectors, never shell text. IDs and paths come from local apps.
function command(link, home, copy) {
    if (!Array.isArray(link) || link.length !== 6 || typeof link[2] !== "string"
        || !/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(link[2])) return []
    const id = link[2]
    if (copy) return ["wl-copy", "--sensitive", "--", id]
    if (link[0] === "Codex") return ["xdg-open", "codex://threads/" + id]
    if (link[0] === "Claude Code") return ["wl-copy", "--sensitive", "--", "claude --resume " + id]
    const root = link[4]
    if (link[0] !== "Cursor" || !home || typeof root !== "string"
        || !root.startsWith(home + "/") || root.length > 512
        || /[\x00-\x1f]/.test(root) || root.split("/").includes("..")) return []
    if (link[5] === "transcript") {
        const dir = root.slice(1).replace(/\//g, "-")
        return ["cursor", home + "/.cursor/projects/" + dir + "/agent-transcripts/" + id + "/" + id + ".jsonl"]
    }
    return ["cursor", root]
}
