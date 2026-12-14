# Windows Desktop: upgrade the apps and tools that track winget's latest
# release (they have no Version lock). Run by Bootstrap after every apply (so
# by every update) and every 5 days by the per-user scheduled task 70-desktop
# registers. An entry is upgraded only when it is installed, winget has a newer
# version, it is installed for this user only and it is not running: an upgrade
# closes a running app, and with it any session inside it. No admin rights: a
# machine-wide install is never upgraded here; its elevated command is printed.
# Nothing is installed here: an entry this Desktop lacks is skipped.
# Always exits 0. Windows PowerShell 5.1 runs this without a BOM: keep it ASCII.
# ponytail: an app that is open at every run is never upgraded here (its own
# updater has to do it); add a "close it first" switch if that bites.
$ErrorActionPreference = 'Continue'
if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
    Write-Warning 'winget not found; desktop apps not upgraded'
    exit 0
}

# Id: winget package. Running: regex on the path of a running process of the
# app (a path, not a name: Claude Code's CLI is claude.exe too). Machine: regex
# on the DisplayName of its machine-wide (HKLM) uninstall entry, whose upgrade
# needs admin rights; the install dir does not tell (Git can sit anywhere).
# Without Machine the package is MSIX or portable, always per user.
$apps = @(
    @{ Id = 'Microsoft.VisualStudioCode'; Running = '\\Microsoft VS Code\\'; Machine = '^Microsoft Visual Studio Code' },
    @{ Id = 'Anthropic.Claude'; Running = '\\WindowsApps\\Claude_|\\AnthropicClaude\\' },
    @{ Id = 'OpenAI.ChatGPT'; Running = '\\WindowsApps\\OpenAI\.' },   # the Codex app
    @{ Id = 'Docker.DockerDesktop'; Running = '\\Docker\\'; Machine = '^Docker Desktop' },
    @{ Id = 'wez.wezterm'; Running = '\\wezterm[^\\]*\.exe$'; Machine = '^WezTerm' },
    @{ Id = 'Git.Git'; Running = '\\Git\\.*\\(git|bash|sh|ssh-agent)\.exe$'; Machine = '^Git( version .*)?$' },
    @{ Id = 'GitHub.cli'; Running = '\\gh\.exe$'; Machine = '^GitHub CLI' },
    @{ Id = 'Microsoft.PowerShell'; Running = '\\pwsh\.exe$'; Machine = '^PowerShell \d' },
    @{ Id = 'OpenJS.NodeJS.24'; Running = '\\node\.exe$'; Machine = '^Node\.js' },   # the Manifest's node major
    @{ Id = 'GoLang.Go'; Running = '\\go\.exe$'; Machine = '^Go Programming Language' },
    @{ Id = 'Oven-sh.Bun'; Running = '\\bun\.exe$' },
    @{ Id = 'JanDeDobbeleer.OhMyPosh'; Running = '\\oh-my-posh\.exe$'; Machine = '^Oh My Posh' }
)

$running = @(Get-Process -ErrorAction SilentlyContinue | ForEach-Object { $_.Path } | Where-Object { $_ })
$machineWide = @(Get-ItemProperty -ErrorAction SilentlyContinue -Path @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    ) | ForEach-Object { $_.DisplayName } | Where-Object { $_ })
foreach ($app in $apps) {
    $id = $app.Id
    # The id is in the output only when the app is installed and has an upgrade
    # (the exit status is 0 either way, and the text is localised).
    $listed = (winget list --id $id -e --upgrade-available --accept-source-agreements 2>$null | Out-String)
    if ($listed -notmatch [regex]::Escape($id)) { continue }
    if ($app.Machine -and ($machineWide -match $app.Machine)) {
        Write-Output "$id has an upgrade that needs admin rights; run in an elevated PowerShell: winget upgrade --id $id -e"
        continue
    }
    if ($running -match $app.Running) {
        Write-Output "$id is running: not upgraded (close it and re-run the bootstrap one-liner, or leave it to the scheduled task)"
        continue
    }
    winget upgrade --id $id -e --silent --accept-package-agreements --accept-source-agreements
    if ($LASTEXITCODE -ne 0) { Write-Warning "winget could not upgrade $id" }
}
exit 0
