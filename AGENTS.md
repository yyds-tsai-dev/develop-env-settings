# AGENTS.md: develop-env-settings

This repository builds the person's Personal environment on a new machine with one Bootstrap. Read [GLOSSARY.md](GLOSSARY.md) for the vocabulary and [docs/spec.md](docs/spec.md) for the design. If you are an agent asked to set up a machine, follow this file.

## Before you start

- Never run Bootstrap, `chezmoi apply`, `bin/update` or any installer on a home that has `~/.config/develop-env/hold`, or on a Server whose home is shared (NFS) and in use, without the person's explicit go-ahead. Ask first and say which home it is.
- On a machine that already has a working environment, run `chezmoi diff` and show it to the person before the first apply.
- Admin rights: a Server has none, so never run `sudo`, `apt` or `dnf`; on macOS never run `sudo` either. Print the commands Bootstrap lists for missing system packages and let the person run them. A Windows Desktop is different (ruling 2026-12-14): elevated `winget` may run there without asking each time. Bootstrap sets up an elevated scheduled task behind one UAC prompt, and `desktop-app-upgrade.ps1` starts it to upgrade machine-wide installs. Only the person can approve a UAC prompt; never try to get around one.
- On a Windows Desktop an update (the Bootstrap one-liner, or `desktop-app-upgrade.ps1`) closes every running app that has an upgrade: VS Code, the Claude and Codex apps, terminals, Chrome, Node.js. Tell the person before running it, and never run it from inside a session they would lose.
- Never put a Secret (API key, password, host address) or an absolute home path in the repository.

## Bootstrap order

1. Run the one-liner for the OS. It installs chezmoi and uv into `~/.local/bin`, clones this repo, runs `chezmoi init`, resolves the Version lock, backs up what it will change, applies, runs `bin/machine-local` and finishes with `bin/doctor`.
   - Linux and macOS: `curl -fsSL https://raw.githubusercontent.com/yyds-tsai-dev/develop-env-settings/main/bootstrap.sh | sh`
   - Windows (PowerShell): `irm https://raw.githubusercontent.com/yyds-tsai-dev/develop-env-settings/main/bootstrap.ps1 | iex`
   - Roles: `server` (Linux), `desktop` (Windows, macOS), `desktop+server` (macOS). A Windows Server use goes through WSL2 with role `server`.
2. Existing homes: every file Bootstrap changes is first copied to `~/.dotfiles-backup-<timestamp>` (mode 700). A warning about NFS or long-running processes never blocks. Apply never deletes old tools; `bin/cleanup` does, after confirmation. A hold file makes Bootstrap run only the machine-local steps (SSH key, `known_hosts`).
3. Do the person-only steps below, then re-apply: `bin/update` on Linux and macOS (it retries failed installs too), re-run the `irm ... | iex` one-liner on Windows.
4. Run `bin/doctor`.

## Steps only the person can do

Stop and ask; do not attempt these yourself.

- Bitwarden: `bw login`, then `export BW_SESSION=$(bw unlock --raw)`, then `bw sync`, then apply again. The first apply on a new machine always skips the Secret files because `bw` is installed only during that apply.
- Zotero: create the Bitwarden item `zotero` (folder `develop-env-settings`) with custom fields `api_key` (a key from https://www.zotero.org/settings/keys with library and notes access; write access optional) and `library_id` (your user library ID, shown on that page) once; apply then renders `~/.config/zotero-mcp/config.json`.
- GitHub SSH key: paste the public key Bootstrap printed at https://github.com/settings/ssh/new.
- Log in to Claude Code (`claude`) and Codex (`codex login`) on every role.
- Any admin-rights commands Bootstrap printed (system packages, Homebrew's first install, a winget install that has no user scope, such as Docker Desktop).
- Windows: approve the one UAC prompt that sets up the elevated upgrade task (declining keeps machine-wide upgrades manual).

## Done

Done when `bin/doctor` reports no FAIL (WARN allowed), for example Claude or Codex bundle version drift or a missing status line. Report the remaining person-only steps and every WARN to the person. A FAIL hint names the command to run (`bin/update`, or re-run Bootstrap; `chezmoi state delete-bucket --bucket=entryState && bin/update` when the install script succeeded earlier and must be forced to rerun).

## Migration notes for existing machines

- codebase-memory-mcp is optional since 2026-12-14 and off by default. A machine that should keep it needs the empty file `~/.config/develop-env/codebase-memory` before its next update; without it the next apply takes the cbm hooks out of `~/.claude/settings.json` and stops checking the tool (the binary and its registrations stay). Never create that file unless the person asks for codebase-memory-mcp.
- Codex asks once to re-trust the codebase-memory hooks, which are now bare commands.
- `~/.local/bin/node` is re-pointed to fnm's default Node 24.
- The codebase-memory-mcp installer stops running `codebase-memory-mcp` processes when it upgrades.
- ARIS installed by hand (`/aris:setup`): its `codex` MCP server named `python3 <plugin cache dir>/mcp-servers/codex-exec/server.py`; apply replaces it with the bare `aris-codex-mcp`, which follows plugin updates. A hand-made Codex plugin (`codex plugin add aris@aris`) duplicates the managed ARIS skill bundle; remove it with `codex plugin remove aris@aris`.
- Zotero installed by hand: `zotero-mcp install-skill --target agents --root ~/.codex` wrote `~/.codex/.agents/skills/zotero-cli` and a block in `~/.codex/AGENTS.md`; the managed AGENTS.md now carries the block and the skill lives in `~/.codex/skills/zotero-cli`, so `~/.codex/.agents` can be removed.
- Codex asks once to trust the new rtk hook (`rtk hook codex`, a PreToolUse Bash hook in `~/.codex/config.toml`). A machine that ran `rtk init -g --codex` by hand still has `~/.codex/hooks.json`; remove it (the repo does not manage it), or Codex warns about loading hooks from both files. A machine-local `[[hooks.PreToolUse]]` in `config.toml` is replaced by the managed one.

## Maintaining the repo

- Update: `bin/update` (resets the local Version lock, pulls, runs Bootstrap again). Windows: re-run the `irm https://raw.githubusercontent.com/yyds-tsai-dev/develop-env-settings/main/bootstrap.ps1 | iex` one-liner.
- Capture: `bin/capture` pulls machine changes back (`chezmoi re-add`, VS Code server extensions, manifest membership). It prints `git diff --stat` and never commits; review and commit yourself.
- Rollback: `cd "$(chezmoi source-path)/.." && git checkout <rev> -- home/.chezmoidata/versions.yaml && chezmoi apply`.
- Retrying installs: a failed install script leaves a retry marker with a fresh nonce in `~/.local/state/develop-env/retry/`, so every `bin/update` (Windows: the one-liner) reruns it until it succeeds. To rerun scripts that succeeded earlier (something they installed was removed later): `chezmoi state delete-bucket --bucket=entryState` (run_onchange_ scripts; `--bucket=scriptState` for run_once_), then `bin/update`.
- Tests: `.tools/bin/bats tests/bats` (set `DEVENV_SKIP_DOCKER=1` to skip the Docker tests) and `uv run --with pytest --with pyyaml --with httpx --with tomlkit pytest tests/py`. Tests use sandbox HOMEs under `/tmp`, never the real home.
- Commit messages are in English.
- Merge workflow (ruling 2026-11-07; one user, no pull requests): work on a branch, push it (CI runs on every push, on Ubuntu, macOS and Windows), and once every CI check is green merge it into main with `git merge --no-ff` (message "Merge branch '<name>': ...") and push main. The person agrees before the first push of a branch's work.
