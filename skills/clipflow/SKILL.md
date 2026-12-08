---
name: clipflow
description: Manage ClipFlow slots and canvas through its local CLI and MCP. Use when asked to save, read, search, organize or load user content in ClipFlow. Do not use for unrelated clipboard applications.
version: 2.0.0
compatibility: Requires macOS and ClipFlow 2.17.121 or later. The legacy clipslots command remains compatible.
---

# ClipFlow

Use `clipflow` to access the same data shown in Space. Canvas provides node composition; Cinemap provides world creation; Forge manages models and reusable assets.

Probe `clipflow help` and the relevant subcommand `--help` before relying on a flag. The CLI emits one JSON object to stdout; diagnostics use stderr. Check `ok` and the exit status after every call.

## Read and locate

```bash
clipflow pages
clipflow groups --page-name "项目"
clipflow list --page-name "项目" --group-name "素材"
clipflow search "关键词" --all-groups
clipflow read 1 --page-name "项目" --group-name "素材"
```

Always qualify a named group with its page because different pages may contain groups with the same name. Use returned IDs if names are ambiguous. `search` searches the default group unless an explicit scope is supplied; use `--all-groups` for the whole library.

## Write and load

Prefer a slot with `empty:true`. Both the body and attachments must be empty. A label alone does not occupy a slot. Never infer that an unreadable slot is empty.

```bash
clipflow create-page "项目" --group-name "素材"
clipflow write 1 --text "内容" --page-name "项目" --group-name "素材" --if-empty --label "标题"
clipflow write-attachment 1 ~/Desktop/a.png --page-name "项目" --group-name "素材"
clipflow paste 1 --page-name "项目" --group-name "素材"
```

`paste` loads the clipboard; tell the user to press Cmd+V in the destination application. Files and attachments use the existing local storage layer.

If `--if-empty` returns `SLOT_NOT_EMPTY`, choose another empty slot or obtain explicit authorization to replace the body. Only then use `--overwrite-text`, which preserves attachments and labels. Do not combine the two flags. Omit `--label` to preserve it; pass an empty string to clear it.

For several writes, use the native preflight:

```bash
printf '%s' '[{"slot":2,"text":"A","if_empty":true},{"slot":3,"text":"B","if_empty":true}]' |
  clipflow write --batch --stop-on-error --page-name "项目" --group-name "素材"
```

Check `preflight_passed`, each item's `status`, and `written/failed/not_executed`. Preflight failures make no changes. Execution failures can leave successful earlier writes; read the affected slots rather than replaying the whole batch.

Require explicit user intent for deletions and overwrites. Default page/group protections remain enabled. On `AMBIGUOUS_GROUP`, resolve candidates. On storage lock timeout, retry only after checking the target state. On unreadable/corrupt data, stop writes and report the failure.

## MCP

ClipFlow MCP uses stdio. For global slots, configure exactly one equivalent service:

```json
{
  "mcpServers": {
    "clipflow-slots": {
      "command": "/Applications/ClipFlow.app/Contents/MacOS/clipflow-mcp",
      "args": ["--slots"]
    }
  }
}
```

Use the App's “复制配置” when its installed path differs. Verify initialization, `tools/list`, and an actual read before reporting the connection usable. Keep the established tool names, including `clipslots_context`; brand changes do not rename protocol tools.

For a live Canvas project, copy its project-scoped MCP configuration from the external Agent entry. Respect its read/write mode, lease and native confirmations. Read revisions before changing nodes, then read back the result.

## Compatibility and installation

`clipslots` remains an alias of `clipflow`; `clipslots-mcp` remains an alias of `clipflow-mcp`. Old App absolute paths are preserved by the installer. Do not add a second equivalent MCP service to an existing client configuration.

Use the App's Skill installer to migrate `clipslots-manager` to `clipflow`. It archives pristine copy installs and preserves customized copies and their originals. Do not install two identical Skills under different names or edit unrelated Agent settings.

The internal bundle ID, targets, Keychain identifiers, pack extensions and data paths remain compatible. Data stays in `~/.local/share/clipslots/`; configuration stays in `~/.config/clipslots/config.toml`.

For tests, set `CLIPSLOTS_DATA_DIR` and `CLIPSLOTS_CONFIG_PATH` to isolated locations. Even `version` can initialize storage; do not use the live business library for a test probe.
