# clarification-commands (OpenClaw plugin)

Telegram slash commands for the clarification-agent (E10 Operational Loop
Hardening wave-3). Registers 5 `/clr_*` commands through the OpenClaw SDK and invokes
`~/.openclaw/clarification-agent/cli.sh` via `execFile`, bypassing the LLM.

## Commands

- `/clr_pending` — lists open escalations.
- `/clr_show <task-id | clarification-id>` — shows the question + answer.
- `/clr_override <task-id> <texto>` — applies an override + unblock.
- `/clr_reject <task-id> <categoria>: <motivo>` — rejects the task.
- `/clr_redraft <task-id>` — re-invokes the local-first drafter.

## Auth

Declarative `requireAuth: true`. The gateway validates it against
`elevated.allowFrom.telegram` in `openclaw.json`.

## Installation (local deploy)

The plugin is loaded via `path` in `openclaw.json` (same pattern as
`knowledge-sync-commands`). Flow:

1. Commit the source to `bernardTavares/bevox-knowledge-sync` (`plugins/clarification-commands/`).
2. In `~/.openclaw/openclaw.json`, add:

    "plugins": {
      "allow": ["knowledge-sync-commands", "clarification-commands", ...],
      "entries": {
        "clarification-commands": { "enabled": true }
      },
      "installs": {
        "clarification-commands": {
          "source": "path",
          "sourcePath": "~/code/knowledge-sync/plugins/clarification-commands",
          "installPath": "~/.openclaw/extensions/clarification-commands",
          "version": "0.1.0",
          "installedAt": "<ISO timestamp>"
        }
      }
    }

3. Copy (or symlink) the folder to the `installPath`.
4. Reload the gateway.

## Tests

    node --test tests/

37 unit tests (parse + format + exec + commands). Zero runtime npm install.

## Rollback

- Disable: `openclaw.json` → `plugins.entries.clarification-commands.enabled: false` + gateway reload.
- Uninstall: remove `plugins.installs.clarification-commands` + `rm -rf ~/.openclaw/extensions/clarification-commands`.
- The CLI keeps working directly: `vox clarification override T-XXX --answer "..." --commit`.

## Source

Mirror of `~/code/knowledge-sync/plugins/clarification-commands/`. Canonical spec
in `bevox-knowledge/35_specs/2026-04-21-e10-telegram-reply-handler.md`.
