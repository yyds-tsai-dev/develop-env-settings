# Windows Desktop checks (PowerShell twin of 70-desktop.sh).
# winget-installed apps WARN when missing: a package without a user-scope
# installer needs the elevated command 70-desktop printed. -Ci: the
# Secret-backed ~/.ssh/config check is SKIP.

function Test-AnyPath([string[]]$Paths) {
    foreach ($p in $Paths) { if ($p -and (Test-Path $p)) { return $true } }
    return $false
}

function Test-DesktopApp([string]$Cmd, [string[]]$Paths) {
    if (Get-Command $Cmd -ErrorAction SilentlyContinue) { return $true }
    return (Test-AnyPath $Paths)
}

function check_git {
    if (Get-Command git -ErrorAction SilentlyContinue) { return $null }
    return @{ Status = 'FAIL'; Reason = 'git missing (winget install --id Git.Git -e --scope user)' }
}
Register 'check_git'

function check_gh {
    if (Test-DesktopApp 'gh' @((Join-Path "$env:ProgramFiles" 'GitHub CLI\gh.exe'))) { return $null }
    return @{ Status = 'WARN'; Reason = 'gh missing (winget install --id GitHub.cli -e)' }
}
Register 'check_gh'

function check_wezterm {
    if (Test-DesktopApp 'wezterm' @((Join-Path "$env:ProgramFiles" 'WezTerm\wezterm.exe'), (Join-Path "$env:LOCALAPPDATA" 'Programs\WezTerm\wezterm.exe'))) { return $null }
    return @{ Status = 'WARN'; Reason = 'WezTerm missing (winget install --id wez.wezterm -e)' }
}
Register 'check_wezterm'

function check_vscode {
    if (Test-DesktopApp 'code' @((Join-Path "$env:LOCALAPPDATA" 'Programs\Microsoft VS Code\Code.exe'), (Join-Path "$env:ProgramFiles" 'Microsoft VS Code\Code.exe'))) { return $null }
    return @{ Status = 'WARN'; Reason = 'VS Code missing (winget install --id Microsoft.VisualStudioCode -e --scope user)' }
}
Register 'check_vscode'

# The Claude and Codex apps are MSIX packages: their per-user data dir (the
# package family name is fixed) shows they are installed. Never the `claude` or
# `codex` command: those are the CLIs.
function check_claude_app {
    if (Test-AnyPath @((Join-Path "$env:LOCALAPPDATA" 'Packages\Claude_pzs8sxrjxfjjc'), (Join-Path "$env:LOCALAPPDATA" 'AnthropicClaude'))) { return $null }
    return @{ Status = 'WARN'; Reason = 'Claude app missing (winget install --id Anthropic.Claude -e --scope user)' }
}
Register 'check_claude_app'

function check_codex_app {
    if (Test-AnyPath @((Join-Path "$env:LOCALAPPDATA" 'Packages\OpenAI.Codex_2p2nqsd0c76g0'))) { return $null }
    return @{ Status = 'WARN'; Reason = 'Codex app missing (winget install --id OpenAI.ChatGPT -e --scope user)' }
}
Register 'check_codex_app'

function check_docker_desktop {
    if (Test-AnyPath @((Join-Path "$env:ProgramFiles" 'Docker\Docker\Docker Desktop.exe'))) { return $null }
    return @{ Status = 'WARN'; Reason = 'Docker Desktop missing (needs admin rights; in an elevated PowerShell: winget install --id Docker.DockerDesktop -e)' }
}
Register 'check_docker_desktop'

function check_app_upgrade_task {
    $ErrorActionPreference = 'Continue'   # local: schtasks' stderr must not become a FAIL (PowerShell 5.1)
    & schtasks /query /tn 'develop-env desktop app upgrade' *> $null
    if ($LASTEXITCODE -eq 0) { return $null }
    return @{ Status = 'WARN'; Reason = 'desktop app upgrade task (every 5 days) not registered: re-run the bootstrap one-liner (irm https://raw.githubusercontent.com/yyds-tsai-dev/develop-env-settings/main/bootstrap.ps1 | iex)' }
}
Register 'check_app_upgrade_task'

function check_app_upgrade_admin_task {
    $ErrorActionPreference = 'Continue'   # local: schtasks' stderr must not become a FAIL (PowerShell 5.1)
    & schtasks /query /tn 'develop-env desktop app upgrade (admin)' *> $null
    if ($LASTEXITCODE -eq 0) { return $null }
    return @{ Status = 'WARN'; Reason = 'elevated upgrade task not set up, so machine-wide installs are upgraded by hand; to set it up, in an elevated PowerShell: & "$HOME\.local\bin\desktop-app-upgrade.ps1" -RegisterMachineTask' }
}
Register 'check_app_upgrade_admin_task'

function check_nerd_font {
    foreach ($d in @((Join-Path "$env:LOCALAPPDATA" 'Microsoft\Windows\Fonts'), (Join-Path "$env:WINDIR" 'Fonts'))) {
        if (Test-Path (Join-Path $d 'JetBrainsMonoNerdFont-Regular.ttf')) { return $null }
    }
    return @{ Status = 'FAIL'; Reason = 'JetBrainsMono Nerd Font not in the user font dir: re-run the bootstrap one-liner (irm https://raw.githubusercontent.com/yyds-tsai-dev/develop-env-settings/main/bootstrap.ps1 | iex)' }
}
Register 'check_nerd_font'

function check_wezterm_config {
    if (Test-Path (Join-Path $HOME '.wezterm.lua')) { return $null }
    return @{ Status = 'FAIL'; Reason = '~/.wezterm.lua missing: re-run the bootstrap one-liner (irm https://raw.githubusercontent.com/yyds-tsai-dev/develop-env-settings/main/bootstrap.ps1 | iex)' }
}
Register 'check_wezterm_config'

function check_ssh_config {
    if ($script:DoctorCi) { return @{ Status = 'SKIP'; Reason = 'secret check skipped in -Ci' } }
    $f = Join-Path $HOME '.ssh\config'
    if ((Test-Path $f) -and ((Get-Item $f).Length -gt 0)) { return $null }
    return @{ Status = 'FAIL'; Reason = '~/.ssh/config missing: unlock Bitwarden (bw login; $env:BW_SESSION = bw unlock --raw; bw sync), then re-run the bootstrap one-liner (irm https://raw.githubusercontent.com/yyds-tsai-dev/develop-env-settings/main/bootstrap.ps1 | iex)' }
}
Register 'check_ssh_config'
