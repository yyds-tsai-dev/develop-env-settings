#!/usr/bin/env bats
# Desktop role: WezTerm config, ~/.ssh/config (Bitwarden note ssh-hosts), the VS
# Code settings snippet, role ignores, install scripts, Doctor and the VS Code
# server extension fallback. A stub `bw` answers status/list; all hosts are
# fake (*.example.invalid). Sandboxes live under the temp dir only.
#
# chezmoi takes .chezmoi.os from the host and the desktop role is refused on
# Linux, so on Linux init_desktop writes a server config and rewrites its data
# to the desktop role: role-gated files then render as on a Desktop (OS-gated
# scripts are rendered with the OS test substituted, see render_for).

load helpers

setup() {
  new_sandbox
  STUB="$SB/stub"; mkdir -p "$STUB"
  HOST_OS="$(uname -s)"
}
teardown() { chmod -R u+w "$SB" 2>/dev/null; rm -rf "$SB"; }

is_windows() { case "$HOST_OS" in MINGW*|MSYS*|CYGWIN*) return 0 ;; *) return 1 ;; esac; }

# init_desktop [ROLE]: ROLE is desktop (default) or desktop+server.
init_desktop() {
  local role="${1:-desktop}" srv=false
  [ "$role" = "desktop+server" ] && srv=true
  if [ "$HOST_OS" = Darwin ] || { is_windows && [ "$role" = desktop ]; }; then
    init_role "$role" >&2
    return
  fi
  is_windows && skip "$role role needs darwin"
  init_role server >&2 || return 1
  sed -e "s/^\( *role = \).*/\1\"$role\"/" -e "s/^\( *isServer = \).*/\1$srv/" \
      -e 's/^\( *isDesktop = \).*/\1true/' "$SB_CONFIG" > "$SB/cfg.new"
  cat "$SB/cfg.new" > "$SB_CONFIG"
}

# stub_bw STATUS [NOTES_JSON_STRING]: fake `bw` reporting STATUS, with an
# ssh-hosts item whose notes default to two hosts (NOTES is already JSON-escaped).
stub_bw() {
  local notes="${2:-}"
  [ -n "$notes" ] || notes='[{\"alias\":\"lab1\",\"hostname\":\"lab1.example.invalid\",\"user\":\"alice\",\"port\":22},{\"alias\":\"lab2\",\"hostname\":\"lab2.example.invalid\",\"user\":\"bob\",\"port\":2222}]'
  printf '[{"name":"ssh-hosts","notes":"%s"}]\n' "$notes" > "$SB/ssh-hosts.json"
  cat > "$STUB/bw" <<STUBEOF
#!/bin/sh
case "\$1 \$2" in
  "status "*) echo '{"status":"$1"}' ;;
  "list folders") echo '[{"id":"fld1","name":"develop-env-settings"}]' ;;
  "list items")
    case "\$*" in
      *ssh-hosts*) cat "$SB/ssh-hosts.json" ;;
      *) echo '[]' ;;
    esac ;;
  *) exit 1 ;;
esac
STUBEOF
  chmod +x "$STUB/bw"
}

# chezmoi on Windows runs bw through PowerShell, which cannot run a sh stub.
need_bw_stub() { is_windows && skip "bw stub is a sh script; chezmoi on Windows calls bw through PowerShell"; return 0; }

# apply_with PATHPREFIX: apply (no scripts) with stderr captured in $output.
apply_with() {
  HOME="$SB_HOME" USERPROFILE="$SB_HOME" XDG_CONFIG_HOME="$SB_HOME/.config" \
    PATH="$1:$PATH" run chezmoi_iso apply --exclude scripts --destination "$SB_DEST"
}

checksum() { cksum < "$1"; }

# render_for OS SCRIPT: render a .chezmoiscripts template as if .chezmoi.os were
# OS: every .chezmoi.os becomes the literal "OS", so eq and ne tests against any
# OS (e.g. 25-bw's ne .chezmoi.os "windows") hold as on that OS whatever the host.
render_for() {
  sed "s/\.chezmoi\.os/\"$1\"/g" "$REPO_ROOT/home/.chezmoiscripts/$2" > "$SB/$2"
  chezmoi_iso execute-template < "$SB/$2" > "$SB/$2.out"
  echo "$SB/$2.out"
}

# ps_parse FILE: PowerShell syntax check (pwsh must be on PATH).
ps_parse() {
  cat > "$SB/parse.ps1" <<'EOF'
$e = $null
[void][System.Management.Automation.Language.Parser]::ParseFile($args[0], [ref]$null, [ref]$e)
if ($e) { $e | ForEach-Object { $_.ToString() }; exit 1 }
exit 0
EOF
  pwsh -NoProfile -File "$SB/parse.ps1" "$1"
}

@test "wezterm config has one ssh domain per host with tmux new -As wez" {
  need_bw_stub
  init_desktop
  stub_bw unlocked
  apply_with "$STUB"
  echo "$output"
  [ "$status" -eq 0 ]
  f="$SB_DEST/.wezterm.lua"
  [ -f "$f" ]
  grep -qF "wezterm.font 'JetBrainsMono Nerd Font'" "$f"
  grep -q "^config.color_scheme = '" "$f"
  [ "$(grep -c 'multiplexing = "None"' "$f")" -eq 2 ]
  [ "$(grep -cF 'default_prog = { "bash", "-lc", "tmux new -As wez" }' "$f")" -eq 2 ]
  grep -qF 'name = "lab1"' "$f"
  grep -qF 'remote_address = "lab1.example.invalid:22"' "$f"
  grep -qF 'remote_address = "lab2.example.invalid:2222"' "$f"
  grep -qF 'username = "bob"' "$f"
  if command -v luac >/dev/null 2>&1; then luac -p "$f"; fi
  # ~/.ssh/config comes from the same note
  c="$SB_DEST/.ssh/config"
  [ -f "$c" ]
  [ "$(grep -c '^Host ' "$c")" -eq 2 ]
  grep -qx '    HostName lab2.example.invalid' "$c"
  grep -qx '    User bob' "$c"
  grep -qx '    Port 2222' "$c"
}

@test "locked vault: wezterm config renders with empty ssh_domains and no ~/.ssh/config" {
  init_desktop
  stub_bw locked
  apply_with "$STUB"
  echo "$output"
  [ "$status" -eq 0 ]
  grep -qx 'config.ssh_domains = {}' "$SB_DEST/.wezterm.lua"
  ! grep -q 'remote_address' "$SB_DEST/.wezterm.lua"
  [ ! -e "$SB_DEST/.ssh/config" ]
  [ "$(grep -c 'Bitwarden locked or missing: skipping .ssh/config' <<<"$output")" -eq 1 ]
}

@test "locked re-apply leaves an existing ~/.ssh/config byte-identical" {
  need_bw_stub
  init_desktop
  stub_bw unlocked
  apply_with "$STUB"
  [ "$status" -eq 0 ]
  before="$(checksum "$SB_DEST/.ssh/config")"
  wez="$(checksum "$SB_DEST/.wezterm.lua")"
  stub_bw locked
  apply_with "$STUB"
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(checksum "$SB_DEST/.ssh/config")" = "$before" ]
  # an existing .wezterm.lua keeps its domains too, with one warning
  [ "$(checksum "$SB_DEST/.wezterm.lua")" = "$wez" ]
  grep -qF 'remote_address = "lab1.example.invalid:22"' "$SB_DEST/.wezterm.lua"
  [ "$(grep -c 'Bitwarden locked or missing: skipping .wezterm.lua' <<<"$output")" -eq 1 ]
}

@test "a host without user or port gets port 22 and no user line" {
  need_bw_stub
  init_desktop
  stub_bw unlocked '[{\"alias\":\"bare\",\"hostname\":\"bare.example.invalid\"},{\"hostname\":\"noalias.example.invalid\"}]'
  apply_with "$STUB"
  echo "$output"
  [ "$status" -eq 0 ]
  f="$SB_DEST/.wezterm.lua"
  grep -qF 'remote_address = "bare.example.invalid:22"' "$f"
  ! grep -q 'username' "$f"
  ! grep -q 'noalias' "$f"
  c="$SB_DEST/.ssh/config"
  grep -qx 'Host bare' "$c"
  grep -qx '    Port 22' "$c"
  ! grep -q '^    User' "$c"
  ! grep -q 'noalias' "$c"
}

@test "a note that is not a JSON list warns and skips, apply exits 0" {
  need_bw_stub
  init_desktop
  stub_bw unlocked 'lab1 lab1.example.invalid'
  apply_with "$STUB"
  echo "$output"
  [ "$status" -eq 0 ]
  [ ! -e "$SB_DEST/.ssh/config" ]
  grep -qx 'config.ssh_domains = {}' "$SB_DEST/.wezterm.lua"
  [[ "$output" == *"not a JSON list: skipping .ssh/config"* ]]
}

@test "~/.ssh/config is mode 600" {
  need_bw_stub
  is_windows && skip "no Unix modes on Windows"
  init_desktop
  stub_bw unlocked
  apply_with "$STUB"
  [ "$status" -eq 0 ]
  [ "$(stat -c %a "$SB_DEST/.ssh/config" 2>/dev/null || stat -f %Lp "$SB_DEST/.ssh/config")" = 600 ]
}

@test "settings-sync.jsonc lists every server extension" {
  d="$REPO_ROOT/desktop/vscode"
  [ "$(grep -cv '^[[:space:]]*$' "$d/server-extensions.txt")" -eq 15 ]
  while IFS= read -r id; do
    [ -n "$id" ] || continue
    grep -qF "\"$id\"" "$d/settings-sync.jsonc" || { echo "missing $id" >&2; false; }
  done < "$d/server-extensions.txt"
  # and nothing else: the defaultExtensions list has exactly as many entries
  n="$(awk '/"remote.SSH.defaultExtensions"/ { s = 1; next } s && /\]/ { s = 0 } s && /"/ { c++ } END { print c + 0 }' "$d/settings-sync.jsonc")"
  [ "$n" -eq 15 ]
  grep -qF '"terminal.integrated.fontFamily": "JetBrainsMono Nerd Font"' "$d/settings-sync.jsonc"
  py="$(command -v python3 || command -v python || true)"
  if [ -n "$py" ]; then
    grep -v '^[[:space:]]*//' "$d/settings-sync.jsonc" | "$py" -c 'import json,sys; json.load(sys.stdin)'
  fi
}

@test "desktop role on darwin ignores server-only files and manages Claude Code and Codex" {
  command -v uv >/dev/null 2>&1 || skip "uv needed for the Codex config merge"
  init_desktop
  stub_bw locked
  apply_with "$STUB"
  [ "$status" -eq 0 ]
  # fish: only a Windows Desktop has it, without the Remote-SSH/tmux file
  if is_windows; then
    [ -s "$SB_DEST/.config/fish/config.fish" ]; [ ! -e "$SB_DEST/.config/fish/conf.d/vscode_remote_env.fish" ]
  else
    [ ! -e "$SB_DEST/.config/fish" ]
  fi
  for p in .tmux.conf .bashrc .tcshrc .cshrc .condarc .config/git .config/paper-search-mcp .ssh/authorized_keys; do
    [ ! -e "$SB_DEST/$p" ] || { echo "server-only $p rendered on a desktop" >&2; false; }
  done
  [ -f "$SB_DEST/.wezterm.lua" ]
  # the winget app upgrade script is a Windows file
  if is_windows; then [ -s "$SB_DEST/.local/bin/desktop-app-upgrade.ps1" ]; else [ ! -e "$SB_DEST/.local/bin/desktop-app-upgrade.ps1" ]; fi
  # Claude Code (not Codex) on every Desktop: the same user files as a Server
  for p in .claude/CLAUDE.md .claude/settings.json .claude/agents/worker.md .claude/agents/semble-search.md; do
    [ -s "$SB_DEST/$p" ] || { echo "$p missing on a desktop" >&2; false; }
  done
  grep -q '"statusLine"' "$SB_DEST/.claude/settings.json"
  ! grep -q graphify "$SB_DEST/.claude/CLAUDE.md"   # no graphify skill on a plain Desktop
  # Codex too: AGENTS.md, generic agents, the vendored skill and the merged config
  for p in .codex/AGENTS.md .codex/agents/deep-reasoner.toml .codex/agents/fast-worker.toml .codex/skills/codex-queue-workflow/SKILL.md .codex/config.toml; do
    [ -s "$SB_DEST/$p" ] || { echo "$p missing on a desktop" >&2; false; }
  done
  grep -qx '\[mcp_servers.openaiDeveloperDocs\]' "$SB_DEST/.codex/config.toml"
  grep -qx 'model = "gpt-6-astra"' "$SB_DEST/.codex/config.toml"
}

@test "windows desktop: MSYS2 fish with the server's plugins and prompt is the default terminal shell" {
  f="$(render_for windows run_onchange_after_75-fish.ps1.tmpl)"
  grep -qF "winget install --id MSYS2.MSYS2 -e" "$f"
  grep -qF '"defaultProfile"' "$f"
  grep -qF "ilancosman/tide" "$REPO_ROOT/home/dot_config/fish/fish_plugins"
  # the same fisher and tide lines as the Server script
  s="$REPO_ROOT/home/.chezmoiscripts/run_onchange_after_20-fish-plugins.sh.tmpl"
  grep -qF '{{ template "fish-setup" }}' "$s"
  grep -qF "fish -c 'fisher update'" "$f"
  grep -qF "fish -c 'tide configure --auto" "$f"
  if command -v pwsh >/dev/null 2>&1; then run ps_parse "$f"; echo "$output"; [ "$status" -eq 0 ]; fi
  # nothing on other systems; WezTerm's default shell is Windows only too
  [ -z "$(tr -d '[:space:]' < "$(render_for darwin run_onchange_after_75-fish.ps1.tmpl)")" ]
}

@test "server role does not manage wezterm or ~/.ssh/config" {
  [ "$HOST_OS" = Linux ] || skip "server role needs linux"
  command -v uv >/dev/null 2>&1 || skip "uv needed for the server render"
  init_role server >&2
  stub_bw unlocked
  apply_with "$STUB"
  [ "$status" -eq 0 ]
  [ ! -e "$SB_DEST/.wezterm.lua" ]
  [ ! -e "$SB_DEST/.ssh/config" ]
}

@test "macOS desktop script installs wezterm, git, gh, vscode, the Claude and Codex apps and the font in user scope" {
  init_desktop
  f="$(render_for darwin run_onchange_after_70-desktop.sh.tmpl)"
  head -n1 "$f" | grep -q '^#!/bin/sh'
  sh -n "$f"
  grep -q 'install --cask --appdir="$HOME/Applications"' "$f"
  for p in wezterm visual-studio-code claude chatgpt git gh; do grep -qw "$p" "$f"; done
  # Docker Desktop is never installed here, only printed with the admin steps
  grep -qx '  brew install --cask docker-desktop"' "$f"
  [ "$(grep -c 'docker-desktop' "$f")" -eq 2 ]
  grep -q 'Library/Fonts' "$f"
  ! grep -q 'sudo ' "$f"
}

@test "macOS desktop script prints the Homebrew install command and exits 0 without brew" {
  [ "$HOST_OS" = Darwin ] && skip "the script would find this host's real Homebrew"
  # The run below puts only symlinked binaries on PATH; under MSYS `ln -s` copies
  # them and a copied sh cannot find its DLLs, so the script cannot even start.
  [ "$HOST_OS" = Linux ] || skip "needs real symlinks for a stub-only PATH (MSYS ln -s copies)"
  init_desktop
  f="$(render_for darwin run_onchange_after_70-desktop.sh.tmpl)"
  printf '#!/bin/sh\nexit 1\n' > "$STUB/curl"; chmod +x "$STUB/curl"
  for t in sh uname mkdir rm mktemp cat; do
    p="$(command -v "$t")" && ln -s "$p" "$STUB/$t"
  done
  HOME="$SB_HOME" PATH="$STUB" run "$STUB/sh" "$f"
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Homebrew"* ]]
  [[ "$output" == *"/bin/bash -c"*"Homebrew/install"* ]]
}

@test "mac cli tools script brew-installs the darwin cli_tools only for desktop+server" {
  init_desktop desktop
  f="$(render_for darwin run_onchange_after_12-mac-cli-tools.sh.tmpl)"
  [ -z "$(tr -d '[:space:]' < "$f")" ]
  rm -rf "$SB/cache" "$SB_CONFIG"; mkdir -p "$SB_CACHE"
  init_desktop "desktop+server"
  f="$(render_for darwin run_onchange_after_12-mac-cli-tools.sh.tmpl)"
  sh -n "$f"
  for p in fish tmux fzf fd bat ripgrep jq gh git-lfs; do grep -q "^brew_formula $p\$" "$f"; done
  ! grep -q 'fd-find' "$f"
}

@test "mac cli tools run before fish plugins and node; fish plugins see Homebrew on PATH" {
  ls "$REPO_ROOT/home/.chezmoiscripts" | grep -E '^run_onchange_after_[0-9]+' | sort > "$SB/order"
  first="$(grep -nE '12-mac-cli-tools|20-fish-plugins|20-node|30-uv-tools' "$SB/order" | head -n1)"
  [[ "$first" == *"12-mac-cli-tools"* ]]
  init_desktop "desktop+server"
  f="$(render_for darwin run_onchange_after_20-fish-plugins.sh.tmpl)"
  sh -n "$f"
  grep -q '/opt/homebrew/bin' "$f"
}

@test "node script renders on a plain macOS desktop so 25-bw has npm" {
  init_desktop desktop
  f="$(render_for darwin run_onchange_after_20-node.sh.tmpl)"
  sh -n "$f"
  grep -q 'fnm-macos.zip' "$f"
  f="$(render_for darwin run_onchange_after_25-bw.sh.tmpl)"
  grep -q 'npm install -g' "$f"
}

@test "node and uv tools scripts also render for macOS desktop+server" {
  init_desktop "desktop+server"
  f="$(render_for darwin run_onchange_after_20-node.sh.tmpl)"
  sh -n "$f"
  grep -q 'fnm-macos.zip' "$f"
  f="$(render_for darwin run_onchange_after_30-uv-tools.sh.tmpl)"
  sh -n "$f"
  grep -q 'uv tool install' "$f"
}

@test "windows desktop script uses winget user scope and prints admin commands" {
  init_desktop
  f="$(render_for windows run_onchange_after_70-desktop.ps1.tmpl)"
  [ -s "$f" ]
  grep -q -- '--scope user' "$f"
  for id in wez.wezterm Git.Git GitHub.cli Microsoft.VisualStudioCode Anthropic.Claude OpenAI.ChatGPT; do grep -qF "$id" "$f"; done
  # Docker Desktop needs admin rights: only in the printed list, never in $packages
  grep -qxF "\$adminPackages = @('Docker.DockerDesktop')" "$f"
  [ "$(grep -c 'Docker.DockerDesktop' "$f")" -eq 1 ]
  # the upgrade task runs the managed script every 5 days
  grep -q "Register-ScheduledTask -TaskName 'develop-env desktop app upgrade'" "$f"
  grep -qF "New-ScheduledTaskTrigger -Daily -DaysInterval 5 -At '08:00'" "$f"
  [ "$(grep -c -- '-Verb RunAs' "$f")" -eq 1 ]   # one UAC prompt: the elevated-task block is there once
  # the elevated task: set up through the managed script, rerun when that script changes
  grep -qF -- '-RegisterMachineTask' "$f"
  grep -qF -- '-Verb RunAs' "$f"
  grep -q '^# upgrade script: [0-9a-f]\{64\}$' "$f"
  grep -qF 'desktop-app-upgrade.ps1' "$f"
  grep -q 'LOCALAPPDATA' "$f"
  ! grep -qi 'runas\|sudo ' "$f"
  if command -v pwsh >/dev/null 2>&1; then
    run ps_parse "$f"
    echo "$output"
    [ "$status" -eq 0 ]
  fi
}

@test "bootstrap.ps1 and the PowerShell doctor files parse" {
  command -v pwsh >/dev/null 2>&1 || skip "pwsh not installed"
  for f in bootstrap.ps1 bin/doctor.ps1 doctor.d/*.ps1 lib/*.ps1 home/dot_local/bin/desktop-app-upgrade.ps1; do
    run ps_parse "$REPO_ROOT/$f"
    echo "$f: $output"
    [ "$status" -eq 0 ]
  done
}

# upgrade_stubs TASK_EXIT: $SB/run.ps1 runs desktop-app-upgrade.ps1 (arguments
# passed on) with stubs. Every listed package but the Codex app has an upgrade.
# Running: VS Code (111), Claude Code's CLI claude.exe (222), which is not the
# Claude app, WezTerm (333), Git Bash (444) and another app's own node.exe
# (555), which is not Node.js. Docker Desktop and Git are machine-wide installs
# (HKLM). The home is $SB/home. A closed process is gone at once. T_PARENT is
# the pid this run was started from (unset: none of them). schtasks exits
# TASK_EXIT (0: the elevated task exists) and records /run. The winget package
# dir is $SB/pkg; Program Files is $SB/pf.
upgrade_stubs() {
  cat > "$SB/run.ps1" <<PSEOF
\$env:ProgramFiles = \$env:T_PF
\$env:USERPROFILE = \$env:T_HOME
function winget {
    if (\$args[0] -eq 'list') { if (\$args[2] -ne 'OpenAI.ChatGPT') { "Name \$(\$args[2]) 1.0 2.0 winget" }; return }
    Add-Content -Path \$env:T_CALLS -Value (\$args -join ' ')
    \$global:LASTEXITCODE = 0
}
function schtasks {
    if (\$args[0] -eq '/run') { Add-Content -Path \$env:T_CALLS -Value "schtasks \$(\$args -join ' ')" }
    \$global:LASTEXITCODE = $1
}
function Get-ScheduledTask { [pscustomobject]@{ State = 'Ready' } }
function Start-Sleep { }
function Get-AppxPackage { [pscustomobject]@{ Version = '1.0'; InstallLocation = \$env:T_PKG } }
function Get-Process {
    if (\$args -contains '-Id') { return }
    \$all = @{ 111 = 'C:\Users\x\AppData\Local\Programs\Microsoft VS Code\Code.exe'; 222 = 'C:\Users\x\.local\bin\claude.exe'
              333 = 'C:\Users\x\AppData\Local\Programs\WezTerm\wezterm-gui.exe'; 444 = 'D:\Git\usr\bin\bash.exe'
              555 = 'C:\Program Files\WindowsApps\Launcher_1.0\backend\node.exe' }
    foreach (\$id in \$all.Keys) {
        \$o = [pscustomobject]@{ Id = \$id; Path = \$all[\$id] }
        \$o | Add-Member -MemberType ScriptMethod -Name CloseMainWindow -Value { Add-Content -Path \$env:T_CALLS -Value "close \$(\$this.Path)"; \$true }
        \$o
    }
}
function Get-CimInstance { [pscustomobject]@{ ProcessId = \$PID; ParentProcessId = \$env:T_PARENT } }
function Get-ItemProperty {
    [pscustomobject]@{ DisplayName = 'Docker Desktop' }
    [pscustomobject]@{ DisplayName = 'Git' }
    [pscustomobject]@{ DisplayName = 'GitHub Desktop' }
}
& \$env:T_SCRIPT @args
exit \$LASTEXITCODE
PSEOF
  mkdir -p "$SB/pf/develop-env" "$SB/pkg"; : > "$SB/calls"
}
run_upgrade() {
  T_PF="$SB/pf" T_HOME="$SB/home" T_PKG="$SB/pkg" T_CALLS="$SB/calls" T_SCRIPT="$REPO_ROOT/home/dot_local/bin/desktop-app-upgrade.ps1" \
    run pwsh -NoProfile -File "$SB/run.ps1" "$@"
  echo "$output"; cat "$SB/calls"
}

@test "desktop-app-upgrade.ps1 upgrades the per-user installs that have an upgrade, closing a running app first" {
  command -v pwsh >/dev/null 2>&1 || skip "pwsh not installed"
  upgrade_stubs 1   # no elevated task
  run_upgrade
  [ "$status" -eq 0 ]
  for id in Microsoft.VisualStudioCode wez.wezterm GitHub.cli Microsoft.PowerShell OpenJS.NodeJS.24 \
            GoLang.Go Oven-sh.Bun JanDeDobbeleer.OhMyPosh Microsoft.PowerToys Notion.Notion Discord.Discord \
            Google.Chrome Google.Chrome.EXE DigitalScholar.Zotero; do
    grep -q "^upgrade --id $id -e --silent " "$SB/calls"
  done
  [ "$(grep -c '^upgrade ' "$SB/calls")" -eq 14 ]
  # VS Code and WezTerm were running: closed, and before their upgrade
  [[ "$output" == *"Microsoft.VisualStudioCode is running: closing it"* ]]
  [ "$(grep -n 'close .*Code.exe' "$SB/calls" | cut -d: -f1)" -lt "$(grep -n '^upgrade --id Microsoft.VisualStudioCode' "$SB/calls" | cut -d: -f1)" ]
  grep -q 'close .*wezterm-gui.exe' "$SB/calls"
  # never Claude Code's CLI for the Claude app, another app's node.exe for Node.js, or a machine-wide install's processes
  [ "$(grep -c '^close ' "$SB/calls")" -eq 2 ]
  # what it printed is kept, after the time the run started
  log="$SB/home/.local/state/develop-env/desktop-app-upgrade.log"
  grep -q 'Microsoft.VisualStudioCode is running: closing it' "$log"
  head -1 "$log" | grep -q '[0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]'
  # machine-wide installs and the Claude app (admin rights for its service) without the elevated task: the commands are printed
  for id in Anthropic.Claude Docker.DockerDesktop Git.Git; do
    [[ "$output" == *"$id has an upgrade that needs admin rights"*"winget upgrade --id $id -e"* ]]
  done
  [[ "$output" != *"OpenAI.ChatGPT"* ]]
}

@test "desktop-app-upgrade.ps1 never closes the app it was started from" {
  command -v pwsh >/dev/null 2>&1 || skip "pwsh not installed"
  upgrade_stubs 0   # the elevated task exists
  T_PARENT=333 run_upgrade   # started from WezTerm, a per-user install
  [ "$status" -eq 0 ]
  [[ "$output" == *"wez.wezterm is what this run was started from: not upgraded"* ]]
  ! grep -q 'wezterm' "$SB/calls"
  grep -q '^upgrade --id Microsoft.VisualStudioCode ' "$SB/calls"
  grep -q '^schtasks /run ' "$SB/calls"
  : > "$SB/calls"
  T_PARENT=444 run_upgrade   # started from Git Bash, a machine-wide install: the elevated task would close it
  [ "$status" -eq 0 ]
  [[ "$output" == *"not upgraded now, because this run was started from Git.Git"* ]]
  ! grep -q '^schtasks /run' "$SB/calls"
  ! grep -q 'bash.exe' "$SB/calls"
}

@test "desktop-app-upgrade.ps1 starts the elevated task for machine-wide installs and prints its log, not with -NoMachine" {
  command -v pwsh >/dev/null 2>&1 || skip "pwsh not installed"
  upgrade_stubs 0   # the elevated task exists
  echo "log of the elevated run" > "$SB/pf/develop-env/desktop-app-upgrade.log"
  run_upgrade
  [ "$status" -eq 0 ]
  grep -qx 'schtasks /run /tn develop-env desktop app upgrade (admin)' "$SB/calls"
  ! grep -q 'Anthropic.Claude\|Docker.DockerDesktop\|Git.Git\|bash.exe' "$SB/calls"   # never touched by the per-user run
  [[ "$output" == *"installs with an upgrade that needs admin rights (Anthropic.Claude, Docker.DockerDesktop, Git.Git): running the elevated task"* ]]
  [[ "$output" == *"log of the elevated run"* ]]
  [[ "$output" != *"run in an elevated PowerShell"* ]]
  : > "$SB/calls"
  run_upgrade -NoMachine
  [ "$status" -eq 0 ]
  ! grep -q '^schtasks /run' "$SB/calls"
  [[ "$output" == *"Git.Git has an upgrade that needs admin rights"* ]]
}

@test "desktop-app-upgrade.ps1 -Machine upgrades only what needs admin rights, with winget from its package dir" {
  command -v pwsh >/dev/null 2>&1 || skip "pwsh not installed"
  is_windows && skip "stub winget.exe is a sh script"
  upgrade_stubs 1
  # the packaged winget is a sh stub; the winget on the PATH (the function stub) must not be used
  printf '#!/bin/sh\nif [ "$1" = list ]; then echo "Name $3 1.0 2.0 winget"; exit 0; fi\necho "packaged $*" >> "%s"\n' "$SB/calls" > "$SB/pkg/winget.exe"
  chmod +x "$SB/pkg/winget.exe"
  run_upgrade -Machine
  [ "$status" -eq 0 ]
  grep -q '^packaged upgrade --id Docker.DockerDesktop -e --silent ' "$SB/calls"
  grep -q '^packaged upgrade --id Git.Git -e --silent ' "$SB/calls"
  grep -q '^packaged upgrade --id Anthropic.Claude -e --silent ' "$SB/calls"
  [ "$(grep -c '^packaged ' "$SB/calls")" -eq 3 ]
  # Git Bash was running: closed; the per-user apps (VS Code, WezTerm) are not this run's
  grep -q 'close .*bash.exe' "$SB/calls"
  [ "$(grep -c '^close ' "$SB/calls")" -eq 1 ]
  # what it printed went to the log under Program Files
  grep -q 'Git.Git is running: closing it' "$SB/pf/develop-env/desktop-app-upgrade.log"
}

@test "doctor.ps1 prints WARN for an advisory check and still exits 0" {
  command -v pwsh >/dev/null 2>&1 || skip "pwsh not installed"
  mkdir -p "$SB/r/bin" "$SB/r/doctor.d"
  cp "$REPO_ROOT/bin/doctor.ps1" "$SB/r/bin/"
  cat > "$SB/r/doctor.d/10-x.ps1" <<'EOF'
function check_a { return $null }
Register 'check_a'
function check_b { return @{ Status = 'WARN'; Reason = 'advisory' } }
Register 'check_b'
EOF
  run pwsh -NoProfile -File "$SB/r/bin/doctor.ps1" -Ci
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"PASS a"* ]]
  [[ "$output" == *"WARN b: advisory"* ]]
}

@test "doctor: server-only checks SKIP on a desktop role, run on a server role" {
  printf '[user]\n\temail = t@example.invalid\n' > "$SB_HOME/.gitconfig"   # git_user_email is role-independent
  # never the host's claude or codex
  for t in claude codex; do printf '#!/bin/sh\nexit 1\n' > "$STUB/$t"; chmod +x "$STUB/$t"; done
  for c in 10 20; do
    DEVENV_ROLE=desktop HOME="$SB_HOME" DOCTOR_ONLY="$c-*" run "$REPO_ROOT/bin/doctor" --ci
    echo "$output"
    [ "$status" -eq 0 ]
    ! grep -q '^FAIL' <<<"$output"
  done
  DEVENV_ROLE=desktop HOME="$SB_HOME" DOCTOR_ONLY='20-*' run "$REPO_ROOT/bin/doctor" --ci
  [[ "$output" == *"SKIP fish_present: server role only (role: desktop)"* ]]
  DEVENV_ROLE=desktop HOME="$SB_HOME" PATH="$STUB:$PATH" DOCTOR_ONLY='65-*' run "$REPO_ROOT/bin/doctor" --ci
  [[ "$output" == *"codex_installed"* ]]   # Codex checks run on every role too
  [[ "$output" != *"server role only"* ]]
  DEVENV_ROLE=desktop HOME="$SB_HOME" PATH="$STUB:$PATH" DOCTOR_ONLY='60-*' run "$REPO_ROOT/bin/doctor" --ci
  [[ "$output" == *"claude_mcp"* ]]   # Claude Code checks run on every role
  [[ "$output" != *"server role only"* ]]
  DEVENV_ROLE=server HOME="$SB_HOME" PATH="$STUB:$PATH" DOCTOR_ONLY='65-*' run "$REPO_ROOT/bin/doctor" --ci
  [[ "$output" == *"codex_installed"* ]]
  [[ "$output" != *"server role only"* ]]
}

@test "doctor.ps1 takes the role from DEVENV_ROLE" {
  command -v pwsh >/dev/null 2>&1 || skip "pwsh not installed"
  mkdir -p "$SB/r/bin" "$SB/r/doctor.d"
  cp "$REPO_ROOT/bin/doctor.ps1" "$SB/r/bin/"
  cat > "$SB/r/doctor.d/10-x.ps1" <<'EOF'
function check_srv { return (Test-DoctorServerOnly) }
Register 'check_srv'
EOF
  DEVENV_ROLE=desktop run pwsh -NoProfile -File "$SB/r/bin/doctor.ps1" -Ci
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"SKIP srv: server role only (role: desktop)"* ]]
  DEVENV_ROLE=server run pwsh -NoProfile -File "$SB/r/bin/doctor.ps1" -Ci
  [[ "$output" == *"PASS srv"* ]]
}

@test "windows chezmoi config runs ps1 scripts with ExecutionPolicy Bypass" {
  grep -q 'interpreters.ps1' "$REPO_ROOT/home/.chezmoi.toml.tmpl"
  grep -qF '"-ExecutionPolicy", "Bypass"' "$REPO_ROOT/home/.chezmoi.toml.tmpl"
  grep -q 'Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force' "$REPO_ROOT/bootstrap.ps1"
  if ! is_windows; then init_desktop; ! grep -q interpreters "$SB_CONFIG"; fi
}

@test "doctor desktop checks register only on macOS" {
  HOME="$SB_HOME" DOCTOR_ONLY='70-*' run "$REPO_ROOT/bin/doctor" --ci
  echo "$output"
  if [ "$HOST_OS" = Darwin ]; then
    [[ "$output" == *"wezterm_config"* ]]
    [[ "$output" == *"SKIP ssh_config"* ]]
  else
    [ "$status" -eq 0 ]
    [ -z "$output" ]
  fi
}

@test "doctor desktop checks on macOS: font and wezterm config fail when missing" {
  [ "$HOST_OS" = Darwin ] || skip "macOS desktop checks"
  HOME="$SB_HOME" DOCTOR_ONLY='70-*' run "$REPO_ROOT/bin/doctor" --ci
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL nerd_font"* ]]
  [[ "$output" == *"FAIL wezterm_config"* ]]
  mkdir -p "$SB_HOME/Library/Fonts"; : > "$SB_HOME/Library/Fonts/JetBrainsMonoNerdFont-Regular.ttf"
  : > "$SB_HOME/.wezterm.lua"
  HOME="$SB_HOME" DOCTOR_ONLY='70-*' run "$REPO_ROOT/bin/doctor" --ci
  [[ "$output" == *"PASS nerd_font"* ]]
  [[ "$output" == *"PASS wezterm_config"* ]]
}

# vscode_stub: a remote-cli `code` under ~/.vscode-server that knows one extension.
vscode_stub() {
  CODE_DIR="$SB_HOME/.vscode-server/cli/servers/Stable-x/server/bin/remote-cli"
  mkdir -p "$CODE_DIR"
  cat > "$CODE_DIR/code" <<EOF
#!/bin/sh
case "\$1" in
  --list-extensions) echo "anthropic.claude-code"; echo "MS-Python.Python" ;;
  --install-extension) echo "\$2" >> "$SB/installed" ;;
esac
exit 0
EOF
  chmod +x "$CODE_DIR/code"
}

@test "vscode-server-extensions installs only the missing server extensions" {
  vscode_stub
  HOME="$SB_HOME" PATH="$CODE_DIR:$PATH" run "$REPO_ROOT/bin/vscode-server-extensions"
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$SB/installed")" -eq 13 ]
  ! grep -q 'anthropic.claude-code' "$SB/installed"
  ! grep -qi 'ms-python.python$' "$SB/installed"
  grep -qx 'tamasfe.even-better-toml' "$SB/installed"
}

@test "vscode-server-extensions skips outside a VS Code server terminal and exits 0" {
  printf '#!/bin/sh\necho "$*" >> "%s/called"\n' "$SB" > "$STUB/code"; chmod +x "$STUB/code"
  HOME="$SB_HOME" PATH="$STUB:$PATH" run "$REPO_ROOT/bin/vscode-server-extensions"
  [ "$status" -eq 0 ]
  [[ "$output" == *"skipping"* ]]
  [ ! -e "$SB/called" ]
}

@test "machine-local runs the vscode server extensions fallback" {
  grep -q 'vscode-server-extensions' "$REPO_ROOT/bin/machine-local"
  bash -n "$REPO_ROOT/bin/vscode-server-extensions"
  [ -x "$REPO_ROOT/bin/vscode-server-extensions" ]
}

@test "claude settings point the status line at statusline-bin.exe on windows only" {
  init_desktop
  # with a locked release, so statusLine renders
  t='{{ template "claude-settings.json" (merge (dict "chezmoi" (merge (dict "os" "OS") .chezmoi) "versions" (dict "statusline" "1.0.0")) .) }}'
  run chezmoi_iso execute-template "${t/OS/windows}"
  [ "$status" -eq 0 ]
  [[ "$output" == *'"command": "\"$HOME/.claude/statusline-bin.exe\""'* ]]
  run chezmoi_iso execute-template "${t/OS/darwin}"
  [ "$status" -eq 0 ]
  [[ "$output" == *'"command": "\"$HOME/.claude/statusline-bin\""'* ]]
}

@test "claude settings call the cbm hooks through cmd.exe and .cmd shims on windows only" {
  init_desktop
  t='{{ template "claude-settings.json" (merge (dict "chezmoi" (merge (dict "os" "OS") .chezmoi)) .) }}'
  run chezmoi_iso execute-template "${t/OS/windows}"
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" > "$SB/win.json"
  # the exact form codebase-memory-mcp's installer writes on Windows (JSON-escaped)
  for h in cbm-code-discovery-gate cbm-session-reminder cbm-subagent-reminder; do
    want="\"command\": \"cmd.exe /d /v:off /s /c '\\\"\\\"%USERPROFILE%\\\\.claude\\\\hooks\\\\$h.cmd\\\"\\\"'\""
    grep -qF "$want" "$SB/win.json" || { echo "windows hook $h: want $want"; false; }
  done
  ! grep -qF '$HOME/.claude/hooks' "$SB/win.json"
  grep -qF '"command": "rtk hook claude"' "$SB/win.json"   # rtk.exe is on the user PATH: a bare command
  py="$(command -v python3 || command -v python || true)"
  [ -z "$py" ] || "$py" -c 'import json,sys; json.load(open(sys.argv[1]))' "$SB/win.json"
  run chezmoi_iso execute-template "${t/OS/darwin}"
  [[ "$output" == *'"command": "\"$HOME/.claude/hooks/cbm-code-discovery-gate\""'* ]]
  [[ "$output" != *cmd.exe* ]]
}

@test "rendered windows Claude, status line, rtk and ccusage scripts parse in PowerShell" {
  command -v pwsh >/dev/null 2>&1 || skip "pwsh not installed"
  init_desktop
  for s in run_onchange_after_50-claude.ps1.tmpl run_onchange_after_60-statusline.ps1.tmpl \
           run_onchange_after_35-rtk.ps1.tmpl run_onchange_after_26-ccusage.ps1.tmpl; do
    f="$(render_for windows "$s")"
    [ -s "$f" ]
    cp "$f" "$f.ps1"
    run ps_parse "$f.ps1"
    echo "$s: $output"
    [ "$status" -eq 0 ]
  done
}

@test "doctor.ps1 Claude checks on a desktop expect only the MCP servers whose command exists" {
  command -v pwsh >/dev/null 2>&1 || skip "pwsh not installed"
  is_windows && skip "stub claude is a sh script"
  mkdir -p "$SB_HOME/.claude/skills/find-skills" "$SB_HOME/.claude/skills/paper-search"
  : > "$SB_HOME/.claude/skills/find-skills/SKILL.md"; : > "$SB_HOME/.claude/skills/paper-search/SKILL.md"
  plugins="$(sed -n 's/^ *- { name: "\([^"]*@[^"]*\)".*/\1/p' "$REPO_ROOT/home/.chezmoidata/manifest.yaml")"
  for p in $plugins; do printf '{"id": "%s"}\n' "$p"; done > "$SB/plugins.json"
  printf 'semble: uvx - \342\234\224 Connected\n' > "$SB/mcplist"
  cat > "$STUB/claude" <<STUBEOF
#!/bin/sh
case "\$1 \$2" in
  "--version "*) echo 9.9.9 ;;
  "plugin list") cat "$SB/plugins.json" ;;
  "mcp list") cat "$SB/mcplist" ;;
esac
exit 0
STUBEOF
  printf '#!/bin/sh\nexit 0\n' > "$STUB/uvx"
  chmod +x "$STUB/claude" "$STUB/uvx"
  # PATH: the stubs and the basic system dirs only (no host npx or codebase-memory-mcp)
  cat > "$SB/run.ps1" <<PSEOF
\$env:PATH = '$STUB' + [IO.Path]::PathSeparator + '/usr/bin' + [IO.Path]::PathSeparator + '/bin'
foreach (\$c in 'npx', 'codebase-memory-mcp', 'graphify') { if (Get-Command \$c -ErrorAction SilentlyContinue) { "SKIPTEST \$c on PATH"; exit 0 } }
\$env:HOME = '$SB_HOME'
& (Join-Path \$PSHOME 'pwsh') -NoProfile -File '$REPO_ROOT/bin/doctor.ps1' -Ci   # the running pwsh: PATH above has no pwsh dir
exit \$LASTEXITCODE
PSEOF
  DEVENV_ROLE=desktop DOCTOR_ONLY='60-*' run pwsh -NoProfile -File "$SB/run.ps1"
  echo "$output"
  [[ "$output" != *SKIPTEST* ]] || skip "${output#SKIPTEST }"
  [ "$status" -eq 0 ]
  for c in claude_installed claude_plugins claude_mcp claude_skills; do [[ "$output" == *"PASS $c"* ]]; done
  [[ "$output" == *"WARN statusline_installed"* ]]
  [[ "$output" == *"SKIP claude_login"* ]]
  printf '#!/bin/sh\nexit 0\n' > "$STUB/npx"; chmod +x "$STUB/npx"
  sed -i.bak '/SKIPTEST/d' "$SB/run.ps1"
  DEVENV_ROLE=desktop DOCTOR_ONLY='60-*' run pwsh -NoProfile -File "$SB/run.ps1"
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL claude_mcp: MCP server(s) not registered: drawio"* ]]
}

@test "windows install script runs under PowerShell: npx shim via cmd /c, uvx pre-warmed, no marker" {
  command -v pwsh >/dev/null 2>&1 || skip "pwsh not installed"
  is_windows && skip "stub claude is a sh script"
  init_desktop
  f="$(render_for windows run_onchange_after_50-claude.ps1.tmpl)"; cp "$f" "$SB/claude.ps1"
  : > "$SB/calls"
  cat > "$STUB/claude" <<STUBEOF
#!/bin/sh
echo "\$*" >> "$SB/calls"
case "\$1 \$2" in
  "--version "*) echo "9.9.9 (Claude Code)" ;;
  "mcp get") exit 1 ;;
  "plugin list"|"plugin marketplace") echo '[]' ;;
esac
exit 0
STUBEOF
  printf '#!/bin/sh\necho "uvx $*" >> "%s/calls"\nexit 0\n' "$SB" > "$STUB/uvx"
  printf '#!/bin/sh\necho "codebase-memory-mcp %s"\n' "$(sed -n "s/^  codebase-memory-mcp: *//p" "$REPO_ROOT/home/.chezmoidata/versions.yaml")" > "$STUB/codebase-memory-mcp"
  chmod +x "$STUB/claude" "$STUB/uvx" "$STUB/codebase-memory-mcp"
  echo 'exit 0' > "$STUB/npx.ps1"   # npm's shim, as on a Windows machine with its own Node
  printf '#!/bin/sh\necho "cmd $*" >> "%s/calls"\nexit 0\n' "$SB" > "$STUB/cmd"; chmod +x "$STUB/cmd"
  printf '#!/bin/sh\nexit 0\n' > "$STUB/python3"; chmod +x "$STUB/python3"   # passes the 3.9+ check
  # aris@aris installed (ARIS codex MCP server); the Claude Scholar tarball holds every allowlisted entry
  aris="$SB_HOME/.claude/plugins/cache/aris/aris/0123456789ab"; mkdir -p "$aris/mcp-servers/codex-exec"
  : > "$aris/mcp-servers/codex-exec/server.py"
  printf '{"plugins": {"aris@aris": [{"installPath": "%s"}]}}\n' "$aris" > "$SB_HOME/.claude/plugins/installed_plugins.json"
  awk '/^  skill_bundles:/ { b = 1 } /^codex:/ { b = 0 } b && /^      skills:/ { k = "s" } b && /^      agents:/ { k = "a" }
       b && /^        - / { print k, $2 }' "$REPO_ROOT/home/.chezmoidata/manifest.yaml" |
  while read -r k x; do
    if [ "$k" = s ]; then mkdir -p "$SB/sch/top/skills/$x"; echo "$x" > "$SB/sch/top/skills/$x/SKILL.md"
    else mkdir -p "$SB/sch/top/agents"; echo "$x" > "$SB/sch/top/agents/$x.md"; fi
  done
  tar -czf "$SB/scholar.tgz" -C "$SB/sch" top
  # offline: skills come from a stub web request; paths arrive through the environment
  cat > "$SB/run.ps1" <<'PSEOF'
$env:PATH = $env:T_STUB + [IO.Path]::PathSeparator + '/usr/bin' + [IO.Path]::PathSeparator + '/bin'
if (Get-Command graphify -ErrorAction SilentlyContinue) { 'SKIPTEST graphify on PATH'; exit 0 }
function Invoke-WebRequest {
    param([switch]$UseBasicParsing, $TimeoutSec, $Uri, $OutFile)
    if ($Uri -like 'https://codeload.github.com/*') { Copy-Item $env:T_TGZ $OutFile } else { Set-Content -Path $OutFile -Value "skill from $Uri" }
}
& $env:T_SCRIPT
exit $LASTEXITCODE
PSEOF
  HOME="$SB_HOME" T_STUB="$STUB" T_SCRIPT="$SB/claude.ps1" T_TGZ="$SB/scholar.tgz" run pwsh -NoProfile -File "$SB/run.ps1"
  echo "$output"; cat "$SB/calls"
  [[ "$output" != *SKIPTEST* ]] || skip "${output#SKIPTEST }"
  [ "$status" -eq 0 ]
  grep -qx "uvx --python 3.12 --from semble\[mcp\]==$(sed -n "s/^  mcp-semble: *//p" "$REPO_ROOT/home/.chezmoidata/versions.yaml") semble --help" "$SB/calls"
  grep -q '^mcp add -s user semble -- uvx --python 3.12 ' "$SB/calls"
  grep -qx 'mcp add -s user codebase-memory-mcp -- codebase-memory-mcp' "$SB/calls"
  grep -q '^mcp add -s user drawio -- cmd /c npx -y @next-ai-drawio/mcp-server@' "$SB/calls"
  # drawio started once through cmd /c with an empty stdin, before it is registered
  [ "$(grep -n '^cmd /c npx -y @next-ai-drawio/mcp-server@' "$SB/calls" | cut -d: -f1)" -lt "$(grep -n '^mcp add -s user drawio' "$SB/calls" | cut -d: -f1)" ]
  [ ! -e "$SB_HOME/.local/state/develop-env/retry/50-claude" ]
  [ -s "$SB_HOME/.claude/settings.json" ]
  grep -qx "mcp add -s user codex -- $STUB/python3 $aris/mcp-servers/codex-exec/server.py" "$SB/calls"
  [ "$(cat "$SB_HOME/.aris/repo")" = "$aris" ]
  for a in kaggle-miner literature-reviewer paper-miner rebuttal-writer; do [ -s "$SB_HOME/.claude/agents/$a.md" ]; done
  [ -s "$SB_HOME/.claude/skills/defuddle/SKILL.md" ]
  [ "$(grep -c '^skill ' "$SB_HOME/.local/state/develop-env/claude-bundles/claude-bundle-claude-scholar")" -eq 40 ]
}

@test "doctor.ps1 Codex checks on a desktop expect only the servers and skills present there" {
  command -v pwsh >/dev/null 2>&1 || skip "pwsh not installed"
  is_windows && skip "stub codex is a sh script"
  m="$REPO_ROOT/home/.chezmoidata/manifest.yaml"
  c="$SB_HOME/.codex"; mkdir -p "$c/skills" "$c/skill-bundles"
  printf '[mcp_servers.semble]\ncommand = "uvx"\ntool_timeout_sec = 120\n\n[mcp_servers.openaiDeveloperDocs]\nurl = "https://developers.openai.com/mcp"\ntool_timeout_sec = 60\n' > "$c/config.toml"
  st="$c/skill-bundles/.devenv-skills"; : > "$st"
  for b in $(sed -n 's/^    - { name: \(codex-bundle-[^,]*\),.*/\1/p' "$m"); do echo "bundle $b $b-1" >> "$st"; done
  for d in codex-queue-workflow find-skills paper-search; do
    mkdir -p "$c/skills/$d"; : > "$c/skills/$d/SKILL.md"
    [ "$d" = codex-queue-workflow ] || echo "skill $d" >> "$st"
  done
  printf '#!/bin/sh\ncase "$1 $2" in\n  "--version "*) echo codex-cli 9 ;;\n  "login status") exit 1 ;;\nesac\nexit 0\n' > "$STUB/codex"
  printf '#!/bin/sh\nexit 0\n' > "$STUB/uvx"
  chmod +x "$STUB/codex" "$STUB/uvx"
  cat > "$SB/run.ps1" <<'PSEOF'
$env:PATH = $env:T_STUB + [IO.Path]::PathSeparator + '/usr/bin' + [IO.Path]::PathSeparator + '/bin'
foreach ($c in 'npx', 'codebase-memory-mcp', 'graphify-mcp', 'paper-search-mcp') { if (Get-Command $c -ErrorAction SilentlyContinue) { "SKIPTEST $c on PATH"; exit 0 } }
& (Join-Path $PSHOME 'pwsh') -NoProfile -File $env:T_SCRIPT -Ci
exit $LASTEXITCODE
PSEOF
  HOME="$SB_HOME" T_STUB="$STUB" T_SCRIPT="$REPO_ROOT/bin/doctor.ps1" DEVENV_ROLE=desktop DOCTOR_ONLY='65-*' run pwsh -NoProfile -File "$SB/run.ps1"
  echo "$output"
  [[ "$output" != *SKIPTEST* ]] || skip "${output#SKIPTEST }"
  [ "$status" -eq 0 ]
  for k in codex_installed codex_mcp codex_skills; do [[ "$output" == *"PASS $k"* ]]; done
  [[ "$output" == *"SKIP codex_login"* ]]
  # with npx present, drawio is expected too
  printf '#!/bin/sh\nexit 0\n' > "$STUB/npx"; chmod +x "$STUB/npx"
  sed -i.bak '/SKIPTEST/d' "$SB/run.ps1"
  HOME="$SB_HOME" T_STUB="$STUB" T_SCRIPT="$REPO_ROOT/bin/doctor.ps1" DEVENV_ROLE=desktop DOCTOR_ONLY='65-*' run pwsh -NoProfile -File "$SB/run.ps1"
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL codex_mcp: MCP server(s) missing from config.toml: drawio"* ]]
}

@test "mac scripts carry a Homebrew marker so installing Homebrew reruns them" {
  init_desktop "desktop+server"
  if [ -x /opt/homebrew/bin/brew ] || [ -x /usr/local/bin/brew ]; then want=present; else want=absent; fi
  for s in run_onchange_after_12-mac-cli-tools.sh.tmpl run_onchange_after_70-desktop.sh.tmpl run_onchange_after_20-fish-plugins.sh.tmpl; do
    f="$(render_for darwin "$s")"
    sh -n "$f"
    grep -qx "# brew: $want" "$f" || { echo "$s: no brew marker"; false; }
  done
  # 70-desktop: a failed font download leaves a retry marker whose nonce the next render shows
  f="$(render_for darwin run_onchange_after_70-desktop.sh.tmpl)"
  grep -qx '# retry: ' "$f"
  mkdir -p "$SB_HOME/.local/state/develop-env/retry"; echo 1700000000.42 > "$SB_HOME/.local/state/develop-env/retry/70-desktop"
  f="$(render_for darwin run_onchange_after_70-desktop.sh.tmpl)"
  grep -qx '# retry: 1700000000.42' "$f"
}

@test "bw script links npm's bw into ~/.local/bin, never over a regular file" {
  [ "$HOST_OS" = Linux ] || skip "stub npm is a sh script; linux host only"
  init_desktop
  f="$(render_for darwin run_onchange_after_25-bw.sh.tmpl)"
  sh -n "$f"
  v="$(sed -n "s/^  bw: *'\{0,1\}\([^']*\)'\{0,1\}$/\1/p" "$REPO_ROOT/home/.chezmoidata/versions.yaml")"
  P="$SB/npm-global"
  cat > "$STUB/npm" <<EOF
#!/bin/sh
case "\$1 \$2" in
  "prefix -g") echo "$P" ;;
  "install -g") mkdir -p "$P/bin"; printf '#!/bin/sh\necho $v\n' > "$P/bin/bw"; chmod +x "$P/bin/bw" ;;
esac
EOF
  chmod +x "$STUB/npm"
  HOME="$SB_HOME" PATH="$STUB:/usr/bin:/bin" run sh "$f"
  echo "$output"
  [ "$status" -eq 0 ]
  [ -L "$SB_HOME/.local/bin/bw" ]
  [ "$("$SB_HOME/.local/bin/bw" --version)" = "$v" ]
  [ ! -e "$SB_HOME/.local/state/develop-env/retry/25-bw" ]
  # a regular file is kept, with a warning
  rm "$SB_HOME/.local/bin/bw"; printf 'mine\n' > "$SB_HOME/.local/bin/bw"
  HOME="$SB_HOME" PATH="$STUB:/usr/bin:/bin" run sh "$f"
  [ "$status" -eq 0 ]
  [ "$(cat "$SB_HOME/.local/bin/bw")" = mine ]
  [[ "$output" == *"regular file"* ]]
  # already at the locked version: still linked
  rm "$SB_HOME/.local/bin/bw"
  HOME="$SB_HOME" PATH="$STUB:/usr/bin:/bin" run sh "$f"
  [ -L "$SB_HOME/.local/bin/bw" ]
  # no npm: warns, exits 0, leaves a retry marker; each failure writes a new nonce
  rm "$STUB/npm"
  HOME="$SB_HOME" PATH="$STUB:/usr/bin:/bin" run sh "$f"
  [ "$status" -eq 0 ]
  n1="$(cat "$SB_HOME/.local/state/develop-env/retry/25-bw")"; [ -n "$n1" ]
  HOME="$SB_HOME" PATH="$STUB:/usr/bin:/bin" run sh "$f"
  n2="$(cat "$SB_HOME/.local/state/develop-env/retry/25-bw")"; [ -n "$n2" ] && [ "$n2" != "$n1" ]
}

@test "doctor puts ~/.local/bin first and finds bw there; paper-search check is server only" {
  is_windows && skip "stub bw is a sh script"
  mkdir -p "$SB_HOME/.local/bin"
  printf '#!/bin/sh\necho %s\n' "'{\"status\":\"unlocked\"}'" > "$SB_HOME/.local/bin/bw"; chmod +x "$SB_HOME/.local/bin/bw"
  DEVENV_ROLE=desktop HOME="$SB_HOME" PATH="/usr/bin:/bin" DOCTOR_ONLY='50-*' run "$REPO_ROOT/bin/doctor"
  echo "$output"
  [[ "$output" == *"PASS bw_installed"* ]]
  [[ "$output" == *"SKIP paper_search_env: server role only"* ]]
}

@test "doctor: plain desktop runs every Claude check; every role WARNs on a missing status line" {
  printf '#!/bin/sh\nexit 1\n' > "$STUB/claude"; chmod +x "$STUB/claude"   # never the host's claude
  DEVENV_ROLE=desktop HOME="$SB_HOME" PATH="$STUB:$PATH" DOCTOR_ONLY='60-*' run "$REPO_ROOT/bin/doctor" --ci
  echo "$output"
  for c in claude_installed claude_plugins claude_mcp claude_skills statusline_installed claude_login; do
    [[ "$output" == *" $c"* ]]
    [[ "$output" != *"$c: server role only"* ]]
  done
  [[ "$output" == *"WARN statusline_installed:"*"release download failed"* ]]
  [[ "$output" == *"SKIP claude_login: login check skipped in --ci"* ]]
  DEVENV_ROLE=server HOME="$SB_HOME" PATH="$STUB:$PATH" DOCTOR_ONLY='60-*' run "$REPO_ROOT/bin/doctor" --ci
  echo "$output"
  [[ "$output" == *"WARN statusline_installed:"*"release download failed"*"bin/update"* ]]
  [[ "$output" != *"no statusline release locked"* ]]
}

@test "macOS ~/.zshrc renders through the real ignore and sources cleanly" {
  [ "$HOST_OS" = Darwin ] || skip "~/.zshrc is managed on macOS only"
  init_desktop
  stub_bw locked
  apply_with "$STUB"
  [ "$status" -eq 0 ]
  f="$SB_DEST/.zshrc"
  [ -f "$f" ]
  grep -q '^# >>> develop-env >>>' "$f"
  command -v zsh >/dev/null 2>&1 || skip "zsh not installed"
  zsh -n "$f"
  # non-interactive: no error and no exec fish
  HOME="$SB_HOME" run zsh -c 'source "$1"; echo sourced-ok' _ "$f"
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *sourced-ok* ]]
}
