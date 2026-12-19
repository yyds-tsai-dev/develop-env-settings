# Windows Desktop: upgrade the apps and tools that track winget's latest
# release (they have no Version lock). Run by Bootstrap after every apply (so
# by every update) and every 5 days by the per-user scheduled task 70-desktop
# registers. An entry is upgraded when it is installed and winget has a newer
# version. A running app is closed first (ruling 2026-12-14): its windows are
# asked to close, and what is left after 10 seconds is stopped, with any
# session inside it. The one exception is an app this run was started from (a
# terminal, an editor's terminal): closing it would stop the upgrade itself, so
# it is left alone and named. Nothing is installed here: an entry this Desktop
# lacks is skipped.
#
# A machine-wide install needs admin rights to upgrade, and so does the Claude
# app (its package holds a service). This script never asks
# for them: it starts the elevated scheduled task (same script, -Machine),
# waits for it and prints its log. Without that task it prints the elevated
# commands instead. 70-desktop sets the task up once, behind one UAC prompt
# (-RegisterMachineTask). The task runs only admin-protected code: a copy of
# this script under Program Files, the system PowerShell and winget from its
# package dir, never from the PATH, which holds user-writable dirs.
#
# Each run keeps what it printed, without winget's progress lines: the per-user
# run in ~/.local/state/develop-env/desktop-app-upgrade.log, the elevated one
# in the log under Program Files.
#
#   desktop-app-upgrade.ps1                       per-user installs, then the elevated task
#   desktop-app-upgrade.ps1 -NoMachine            per-user installs only (CI)
#   desktop-app-upgrade.ps1 -Machine              machine-wide installs only (the elevated task)
#   desktop-app-upgrade.ps1 -RegisterMachineTask  set the elevated task up (needs elevation)
#
# Always exits 0, except -RegisterMachineTask (1 when it fails). Windows
# PowerShell 5.1 runs this without a BOM: keep it ASCII.
# ponytail: a closed app is not started again after its upgrade (an elevated
# run would start it elevated); add a restart through the shell if that bites.
param([switch]$Machine, [switch]$RegisterMachineTask, [switch]$NoMachine)
$ErrorActionPreference = 'Continue'
$machineTask = 'develop-env desktop app upgrade (admin)'
$protectedDir = Join-Path $env:ProgramFiles 'develop-env'   # admins write, users read
$protected = Join-Path $protectedDir 'desktop-app-upgrade.ps1'
$log = Join-Path $protectedDir 'desktop-app-upgrade.log'

if ($RegisterMachineTask) {
    try {
        New-Item -ItemType Directory -Force -Path $protectedDir -ErrorAction Stop | Out-Null
        Copy-Item -Force -Path $PSCommandPath -Destination $protected -ErrorAction Stop
        $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $action = New-ScheduledTaskAction -Execute $ps -Argument "-NoLogo -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$protected`" -Machine"
        $principal = New-ScheduledTaskPrincipal -UserId ([Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType Interactive -RunLevel Highest
        $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 1)
        # No trigger: the per-user run starts it when a machine-wide upgrade is pending.
        Register-ScheduledTask -TaskName $machineTask -Action $action -Principal $principal -Settings $settings -Force -ErrorAction Stop | Out-Null
        exit 0
    } catch {
        Write-Warning "could not set up the elevated upgrade task: $_"
        exit 1
    }
}

if ($Machine) {
    $pkg = Get-AppxPackage -Name Microsoft.DesktopAppInstaller -ErrorAction SilentlyContinue | Sort-Object Version | Select-Object -Last 1
    $winget = if ($pkg) { Join-Path $pkg.InstallLocation 'winget.exe' }
    if (-not ($winget -and (Test-Path $winget))) {
        'winget (Microsoft.DesktopAppInstaller) not found; nothing upgraded' | Out-File -FilePath $log -Encoding utf8
        exit 0
    }
} elseif (Get-Command winget -ErrorAction SilentlyContinue) {
    $winget = 'winget'
} else {
    Write-Warning 'winget not found; desktop apps not upgraded'
    exit 0
}
# winget prints UTF-8: read it as that (a hidden task's console is in the OEM code page).
$consoleEncoding = [Console]::OutputEncoding
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }

# Id: winget package. Running: regex on the path of the app's processes, the
# ones closed before its upgrade (a path, not a name: Claude Code's CLI is
# claude.exe too; Docker Desktop: only its window, the installer stops the
# rest). Machine: regex on the DisplayName of its machine-wide (HKLM)
# uninstall entry; the install dir does not tell (Git can sit anywhere).
# Without Machine the package is MSIX or portable, always per user. Admin: a
# per-user package that still needs admin rights, so the elevated task has it.
# ponytail: a Running path names the default install dir (Node.js: ...\nodejs\);
# an install moved elsewhere is upgraded without being closed first.
$apps = @(
    @{ Id = 'Microsoft.VisualStudioCode'; Running = '\\Microsoft VS Code\\'; Machine = '^Microsoft Visual Studio Code' },
    @{ Id = 'Anthropic.Claude'; Running = '\\WindowsApps\\Claude_|\\AnthropicClaude\\'; Admin = $true },
    @{ Id = 'OpenAI.ChatGPT'; Running = '\\WindowsApps\\OpenAI\.' },   # the Codex app
    @{ Id = 'Docker.DockerDesktop'; Running = '\\Docker Desktop\.exe$'; Machine = '^Docker Desktop' },
    @{ Id = 'wez.wezterm'; Running = '\\wezterm[^\\]*\.exe$'; Machine = '^WezTerm' },
    @{ Id = 'Git.Git'; Running = '\\Git\\.*\\(git|bash|sh|ssh-agent)\.exe$'; Machine = '^Git( version .*)?$' },
    @{ Id = 'GitHub.cli'; Running = '\\gh\.exe$'; Machine = '^GitHub CLI' },
    @{ Id = 'Microsoft.PowerShell'; Running = '\\pwsh\.exe$'; Machine = '^PowerShell \d' },
    @{ Id = 'OpenJS.NodeJS.24'; Running = '\\nodejs\\node\.exe$'; Machine = '^Node\.js' },   # the Manifest's node major
    @{ Id = 'GoLang.Go'; Running = '\\go\.exe$'; Machine = '^Go Programming Language' },
    @{ Id = 'Oven-sh.Bun'; Running = '\\bun\.exe$' },
    @{ Id = 'JanDeDobbeleer.OhMyPosh'; Running = '\\oh-my-posh\.exe$'; Machine = '^Oh My Posh' },
    @{ Id = 'Microsoft.PowerToys'; Running = '\\PowerToys\\'; Machine = '^PowerToys' },
    @{ Id = 'Notion.Notion'; Running = '\\Notion\\Notion\.exe$'; Machine = '^Notion' },
    @{ Id = 'Discord.Discord'; Running = '\\Discord\\'; Machine = '^Discord' },
    @{ Id = 'Google.Chrome'; Running = '\\Google\\Chrome\\Application\\chrome\.exe$'; Machine = '^Google Chrome$' },
    @{ Id = 'Google.Chrome.EXE'; Running = '\\Google\\Chrome\\Application\\chrome\.exe$'; Machine = '^Google Chrome$' },   # the same app from its other installer
    @{ Id = 'DigitalScholar.Zotero'; Running = '\\Zotero\\zotero\.exe$'; Machine = '^Zotero' }
)

$machineWide = @(Get-ItemProperty -ErrorAction SilentlyContinue -Path @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    ) | ForEach-Object { $_.DisplayName } | Where-Object { $_ })
# This run's own process chain: the shell, terminal or editor it was started from.
$self = @($PID)
try {
    $parent = @{}
    Get-CimInstance -ClassName Win32_Process -ErrorAction Stop | ForEach-Object { $parent[[int]$_.ProcessId] = [int]$_.ParentProcessId }
    $at = $PID
    while ($parent[$at] -and ($self -notcontains $parent[$at])) { $at = $parent[$at]; $self += $at }
} catch { }
$script:pending = @()   # machine-wide installs with an upgrade, seen by a per-user run
$script:hosting = @()   # of those, the ones this run was started from

# Close-App: ask the windows to close, then stop what is left after 10 seconds.
function Close-App([object[]]$Processes) {
    $ids = @($Processes | ForEach-Object { $_.Id })
    foreach ($p in $Processes) { try { [void]$p.CloseMainWindow() } catch { } }
    $deadline = (Get-Date).AddSeconds(10)
    while ((Get-Date) -lt $deadline -and (Get-Process -Id $ids -ErrorAction SilentlyContinue)) { Start-Sleep -Milliseconds 500 }
    Get-Process -Id $ids -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
}

# Save-Log PATH: passes the pipeline on and keeps a copy in PATH, started anew
# with the time, without winget's spinner and progress bar lines.
$noise = "^[\s\-\\|/]*$|[$([char]0x2588)$([char]0x2592)]"
function Save-Log {
    param([string]$Path)
    begin {
        New-Item -ItemType Directory -Force -Path (Split-Path $Path) -ErrorAction SilentlyContinue | Out-Null
        Get-Date -Format s | Out-File -FilePath $Path -Encoding utf8 -ErrorAction SilentlyContinue
    }
    process {
        if ("$_" -notmatch $noise) { Add-Content -Path $Path -Value "$_" -Encoding utf8 -ErrorAction SilentlyContinue }
        $_
    }
}

# Upgrades the installs of this run's kind: machine-wide with -Machine, per-user without.
function Invoke-Upgrade {
    foreach ($app in $apps) {
        $id = $app.Id
        # The id is in the output only when the app is installed and has an
        # upgrade (the exit status is 0 either way, and the text is localised).
        $listed = (& $winget list --id $id -e --upgrade-available --accept-source-agreements 2>$null | Out-String)
        if ($listed -notmatch [regex]::Escape($id)) { continue }
        # Looked up now, not once at the start: a run takes minutes, and an app opened meanwhile blocks its upgrade.
        $mine = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.Path -match $app.Running })
        $hosts = [bool]($mine | Where-Object { $self -contains $_.Id })
        $isMachine = [bool]($app.Admin -or ($app.Machine -and ($machineWide -match $app.Machine)))
        if ($isMachine -ne [bool]$Machine) {
            if ($isMachine) { $script:pending += $id; if ($hosts) { $script:hosting += $id } }
            continue
        }
        if ($hosts) {
            Write-Output "$id is what this run was started from: not upgraded (run the bootstrap one-liner from another terminal, or leave it to the scheduled task)"
            continue
        }
        if ($mine.Count -gt 0) {
            Write-Output "$id is running: closing it ($($mine.Count) process(es)) for its upgrade"
            Close-App $mine
        }
        & $winget upgrade --id $id -e --silent --accept-package-agreements --accept-source-agreements
        if ($LASTEXITCODE -ne 0) { Write-Warning "winget could not upgrade $id" }
    }
}

if ($Machine) {
    Invoke-Upgrade *>&1 | Save-Log $log | Out-Null
    [Console]::OutputEncoding = $consoleEncoding
    exit 0
}

function Invoke-UserRun {
    Invoke-Upgrade
    if ($script:pending.Count -eq 0) { return }
    & schtasks /query /tn $machineTask *> $null
    if ($LASTEXITCODE -ne 0 -or $NoMachine) {
        foreach ($id in $script:pending) {
            Write-Output "$id has an upgrade that needs admin rights; run in an elevated PowerShell: winget upgrade --id $id -e"
        }
    } elseif ($script:hosting.Count -gt 0) {
        # ponytail: the elevated task cannot be told what to spare, so it is not started at all here
        Write-Output "installs with an upgrade that needs admin rights ($($script:pending -join ', ')): not upgraded now, because this run was started from $($script:hosting -join ', ') and the elevated task would close it (run the bootstrap one-liner from another terminal, or leave it to the scheduled task)"
    } else {
        Write-Output "installs with an upgrade that needs admin rights ($($script:pending -join ', ')): running the elevated task"
        & schtasks /run /tn $machineTask *> $null
        $deadline = (Get-Date).AddMinutes(30)
        do {
            Start-Sleep -Seconds 5
            $state = (Get-ScheduledTask -TaskName $machineTask -ErrorAction SilentlyContinue).State
        } while ("$state" -eq 'Running' -and (Get-Date) -lt $deadline)
        if ("$state" -eq 'Running') { Write-Warning 'the elevated task is still running after 30 minutes; its log follows' }
        if (Test-Path $log) { Get-Content $log -Encoding UTF8 }
    }
}
Invoke-UserRun *>&1 | Save-Log (Join-Path $env:USERPROFILE '.local\state\develop-env\desktop-app-upgrade.log')
[Console]::OutputEncoding = $consoleEncoding
exit 0
