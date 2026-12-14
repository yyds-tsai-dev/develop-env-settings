# Claude Code checks (PowerShell twin of 60-claude.sh): install, plugins, MCP
# servers, skills, status line, login. -Ci: login is SKIP. On a plain Desktop
# only the MCP servers whose command exists and the installer-made skills whose
# installer exists are expected (50-claude.ps1 skips the others with a warning;
# a .cmd/.ps1 npx is registered as `cmd /c npx`, under the same name).

$script:ClaudeFix = 're-run the bootstrap one-liner (irm https://raw.githubusercontent.com/yyds-tsai-dev/develop-env-settings/main/bootstrap.ps1 | iex)'
$script:ClaudeForce = "run chezmoi state delete-bucket --bucket=entryState, then $($script:ClaudeFix)"

function Get-ClaudeManifestLines {
    Get-Content -LiteralPath (Join-Path $script:DoctorRoot 'home/.chezmoidata/manifest.yaml')
}

function Test-ClaudeDesktop { return ($script:DoctorRole -notin @('server', 'desktop+server')) }

function Test-ClaudePresent { [bool](Get-Command claude -ErrorAction SilentlyContinue) }

# Get-ClaudeSection SECTION: the lines of the manifest's claude.SECTION list.
function Get-ClaudeSection([string]$Section) {
    $in = $false; $topClaude = $false
    foreach ($l in Get-ClaudeManifestLines) {
        if ($l -match '^[a-z_]+:') { $topClaude = ($l -match '^claude:'); $in = $false; continue }
        if (-not $topClaude) { continue }
        if ($l -match '^  ?[a-z_]+:') { $in = ($l -match "^  ${Section}:"); continue }
        if ($in -and $l -match '^\s*- \{') { $l }
    }
}

# Get-ClaudeMcpNames: registered names (lock key minus "mcp-") of the manifest
# MCP servers whose clients include claude; on a plain Desktop only those whose
# command is on PATH.
function Get-ClaudeMcpNames {
    $in = $false; $n = ''; $c = ''
    foreach ($l in Get-ClaudeManifestLines) {
        if ($l -match '^[a-z_]+:') { $in = ($l -match '^mcp:'); continue }
        if (-not $in) { continue }
        if ($l -match '^  - name: *(\S+)') { $n = $Matches[1] -replace '^mcp-', ''; $c = '' }
        elseif ($l -match '^    command: *(\S+)') { $c = $Matches[1] }
        elseif ($l -match '^    clients:.*claude') {
            if ($c -eq 'codebase-memory-mcp' -and -not (Test-CodebaseMemory)) { continue }   # optional, not opted in
            if ((Test-ClaudeDesktop) -and (-not $c -or -not (Get-Command $c -ErrorAction SilentlyContinue))) { continue }
            $n
        }
    }
}

# Get-ClaudeSkillDirs: the manifest skill dirs; on a plain Desktop an
# installer-made skill only when its installer command is on PATH.
function Get-ClaudeSkillDirs {
    foreach ($l in Get-ClaudeSection 'skills') {
        if ($l -notmatch 'dir: *([^,} ]+)') { continue }
        $d = $Matches[1]
        if ($l -match 'installer: *([^,} ]+)') {
            $i = $Matches[1]
            if ($i -eq 'codebase-memory-mcp' -and -not (Test-CodebaseMemory)) { continue }   # optional, not opted in
            if ((Test-ClaudeDesktop) -and -not (Get-Command $i -ErrorAction SilentlyContinue)) { continue }
        }
        $d
    }
}

function check_claude_installed {
    $ErrorActionPreference = 'Continue'   # local: claude's stderr must not become a FAIL (PowerShell 5.1)
    if (-not (Test-ClaudePresent)) { return @{ Status = 'FAIL'; Reason = "claude not on PATH: $($script:ClaudeFix)" } }
    & claude --version *> $null
    if ($LASTEXITCODE -eq 0) { return $null }
    return @{ Status = 'FAIL'; Reason = 'claude --version failed' }
}
Register 'check_claude_installed'

function check_claude_plugins {
    $ErrorActionPreference = 'Continue'   # local: claude's stderr must not become a FAIL (PowerShell 5.1)
    if (-not (Test-ClaudePresent)) { return @{ Status = 'FAIL'; Reason = "claude not on PATH: $($script:ClaudeFix)" } }
    $list = (& claude plugin list --json 2>$null) -join "`n"
    $missing = @()
    foreach ($l in Get-ClaudeSection 'plugins') {
        if ($l -match 'name: *"([^"]+)"') {
            if (-not $list.Contains("""id"": ""$($Matches[1])""")) { $missing += $Matches[1] }
        }
    }
    if ($missing.Count -eq 0) { return $null }
    return @{ Status = 'FAIL'; Reason = "plugin(s) not installed: $($missing -join ' '): $($script:ClaudeFix)" }
}
Register 'check_claude_plugins'

# Every expected server must be registered and connect (`claude mcp list` runs
# a health check: a check mark and "Connected", or "Failed to connect ..."). In a
# folder Claude Code does not trust it starts no stdio server and prints "Not
# checked": registered, health unknown, so a WARN that says where to run Doctor.
function check_claude_mcp {
    $ErrorActionPreference = 'Continue'   # local: claude's stderr must not become a FAIL (PowerShell 5.1)
    if (-not (Test-ClaudePresent)) { return @{ Status = 'FAIL'; Reason = "claude not on PATH: $($script:ClaudeFix)" } }
    $list = @(& claude mcp list 2>$null)
    $missing = @(); $failed = @(); $unchecked = @()
    foreach ($n in Get-ClaudeMcpNames) {
        $line = $list | Where-Object { $_.StartsWith("${n}:") } | Select-Object -First 1
        if (-not $line) { $missing += $n }
        elseif ($line -match 'Not checked') { $unchecked += $n }
        elseif ($line -notmatch 'Connected') { $failed += "$n($(($line -split ' - ')[-1]))" }
    }
    if ($missing.Count -eq 0 -and $failed.Count -eq 0) {
        if ($unchecked.Count -eq 0) { return $null }
        return @{ Status = 'WARN'; Reason = "MCP server(s) registered but not health-checked: $($unchecked -join ' ') (Claude Code starts no stdio server in a folder it does not trust; run doctor from a folder you have opened with claude)" }
    }
    $r = @()
    if ($missing.Count) { $r += "MCP server(s) not registered: $($missing -join ' '): $($script:ClaudeFix)" }
    if ($failed.Count) { $r += "MCP server(s) not connecting: $($failed -join ' '): $($script:ClaudeForce)" }
    return @{ Status = 'FAIL'; Reason = ($r -join '; ') }
}
Register 'check_claude_mcp'

function check_claude_skills {
    $missing = @()
    foreach ($d in Get-ClaudeSkillDirs) {
        if (-not (Test-Path (Join-Path $HOME ".claude/skills/$d/SKILL.md"))) { $missing += $d }
    }
    if ($missing.Count -eq 0) { return $null }
    return @{ Status = 'FAIL'; Reason = "skill(s) missing from ~/.claude/skills: $($missing -join ' '): $($script:ClaudeFix)" }
}
Register 'check_claude_skills'

# Get-ClaudeBundleLists: "<bundle> skill <name>" / "<bundle> agent <name>" for
# every allowlisted entry of the manifest's claude.skill_bundles.
function Get-ClaudeBundleLists {
    $c = $false; $b = $false; $n = ''; $k = ''
    foreach ($l in Get-ClaudeManifestLines) {
        if ($l -match '^[a-z_]+:') { $c = ($l -match '^claude:'); continue }
        if (-not $c) { continue }
        if ($l -match '^  [a-z_]+:') { $b = ($l -match '^  skill_bundles:'); continue }
        if (-not $b) { continue }
        if ($l -match '^    - name: *(\S+)') { $n = $Matches[1]; $k = ''; continue }
        if ($l -match '^      ([a-z_]+):') { $k = $Matches[1]; continue }
        if ($l -match '^        - (\S+)' -and $k -in @('skills', 'agents')) { "$n $($k.Substring(0, 5)) $($Matches[1])" }
    }
}

# WARN (never FAIL): a Claude skill bundle (Claude Scholar) is not installed at
# its locked version, or an allowlisted skill or agent is missing.
function check_claude_bundles {
    $lock = Get-Content -LiteralPath (Join-Path $script:DoctorRoot 'home/.chezmoidata/versions.yaml')
    $lists = @(Get-ClaudeBundleLists)
    $stale = @(); $missing = @()
    foreach ($n in @($lists | ForEach-Object { ($_ -split ' ')[0] } | Sort-Object -Unique)) {
        $want = ''
        foreach ($l in $lock) { if ($l -match "^  $([regex]::Escape($n)): *'?([^']*)'?$") { $want = $Matches[1] } }
        $st = Join-Path $HOME ".local/state/develop-env/claude-bundles/$n"
        $have = ''
        if (Test-Path $st) { foreach ($l in Get-Content $st) { if ($l -match '^version (.*)$') { $have = $Matches[1] } } }
        if ($have -ne $want) { $stale += "$n(installed $have, lock $want)" }
    }
    foreach ($e in $lists) {
        $n, $k, $x = $e -split ' ', 3
        if ($k -eq 'skill' -and -not (Test-Path (Join-Path $HOME ".claude/skills/$x/SKILL.md"))) { $missing += "skill:$x" }
        if ($k -eq 'agent' -and -not (Test-Path (Join-Path $HOME ".claude/agents/$x.md"))) { $missing += "agent:$x" }
    }
    if ($stale.Count -eq 0 -and $missing.Count -eq 0) { return $null }
    $r = @()
    if ($stale.Count) { $r += "Claude skill bundle(s) not at the Version lock: $($stale -join ' '): $($script:ClaudeForce)" }
    if ($missing.Count) { $r += "Claude skill bundle entries missing: $($missing -join ' '): $($script:ClaudeForce)" }
    return @{ Status = 'WARN'; Reason = ($r -join '; ') }
}
Register 'check_claude_bundles'

# WARN (never FAIL): ARIS (aris@aris) is not enabled, or its `codex` MCP
# server is missing or starts a server.py that does not exist (50-claude.ps1
# registers python and server.py from the plugin's current installPath).
function check_claude_aris {
    $ErrorActionPreference = 'Continue'   # local: claude's stderr must not become a FAIL (PowerShell 5.1)
    if (-not (Test-ClaudePresent)) { return @{ Status = 'WARN'; Reason = 'claude not on PATH' } }
    $plug = $null
    try { $plug = @((& claude plugin list --json 2>$null) -join "`n" | ConvertFrom-Json) | Where-Object { $_.id -eq 'aris@aris' } | Select-Object -First 1 } catch { }
    if (-not $plug -or -not $plug.enabled) { return @{ Status = 'WARN'; Reason = "aris@aris is not installed and enabled: $($script:ClaudeFix)" } }
    $got = @(& claude mcp get codex 2>$null)
    $cmd = ''; $cmdArgs = ''
    foreach ($l in $got) {
        if ($l -match '^\s*Command: (.*)$') { $cmd = $Matches[1].Trim() }
        elseif ($l -match '^\s*Args:\s*(.*)$') { $cmdArgs = $Matches[1].Trim() }
    }
    if (-not $cmd) { return @{ Status = 'WARN'; Reason = "MCP server codex (ARIS reviewer) not registered: $($script:ClaudeFix)" } }
    # the path may hold spaces, so compare the end of Args instead of splitting it
    $srv = Join-Path "$($plug.installPath)" 'mcp-servers\codex-exec\server.py'
    if (-not $cmdArgs.EndsWith($srv, [StringComparison]::OrdinalIgnoreCase) -or -not (Test-Path -LiteralPath $srv)) {
        return @{ Status = 'WARN'; Reason = "MCP server codex does not start $srv (registered: $cmd $cmdArgs): $($script:ClaudeFix)" }
    }
    $repoFile = Join-Path $HOME '.aris/repo'
    $repo = ''
    if (Test-Path $repoFile) { $repo = "$(Get-Content -Raw $repoFile)".Trim() }
    if ($repo -and (Test-Path -LiteralPath $repo)) { return $null }
    return @{ Status = 'WARN'; Reason = "~/.aris/repo is missing or names a missing dir: $($script:ClaudeFix)" }
}
Register 'check_claude_aris'

# WARN (never FAIL): the statusline release download failed and no go to build it.
function check_statusline_installed {
    if (Test-Path (Join-Path $HOME '.claude/statusline-bin.exe')) { return $null }
    return @{ Status = 'WARN'; Reason = "~/.claude/statusline-bin.exe missing (the statusline release download failed and no go to build it): $($script:ClaudeFix)" }
}
Register 'check_statusline_installed'

function check_claude_login {
    $ErrorActionPreference = 'Continue'   # local: claude's stderr must not become a FAIL (PowerShell 5.1)
    if ($script:DoctorCi) { return @{ Status = 'SKIP'; Reason = 'login check skipped in -Ci' } }
    if (-not (Test-ClaudePresent)) { return @{ Status = 'FAIL'; Reason = "claude not on PATH: $($script:ClaudeFix)" } }
    & claude auth status *> $null
    if ($LASTEXITCODE -eq 0) { return $null }
    return @{ Status = 'FAIL'; Reason = 'not logged in: run claude and /login' }
}
Register 'check_claude_login'
