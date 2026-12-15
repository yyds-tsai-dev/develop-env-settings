# fish on a Windows Desktop (MSYS2's, set up by 75-fish.ps1). WARN, never FAIL:
# PowerShell still works without it.

$script:FishFix = 're-run the bootstrap one-liner (irm https://raw.githubusercontent.com/yyds-tsai-dev/develop-env-settings/main/bootstrap.ps1 | iex)'

function check_fish_present {
    if (Test-Path 'C:\msys64\usr\bin\fish.exe') { return $null }
    return @{ Status = 'WARN'; Reason = "fish missing (C:\msys64\usr\bin\fish.exe): $($script:FishFix)" }
}
Register 'check_fish_present'

function check_fisher_tide {
    if (Test-Path (Join-Path $HOME '.config\fish\functions\tide.fish')) { return $null }
    return @{ Status = 'WARN'; Reason = "fish plugins not installed (no tide in ~/.config/fish/functions): $($script:FishFix)" }
}
Register 'check_fisher_tide'
