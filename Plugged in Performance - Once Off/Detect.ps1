<#
.SYNOPSIS
    One-time setup: when plugged in, use Best performance and do nothing when the lid closes.
    Doesn't enforce anything. The user can change either setting afterwards in
    Settings > System > Power & battery.

.NOTES
    Run as SYSTEM or admin (for example as an Intune platform script, which runs once per device).
    Battery settings are left alone unless -IncludeBattery is passed.
#>
[CmdletBinding()]
param(
    [switch]$IncludeBattery   # also set lid close = Do nothing when on battery
)

$ErrorActionPreference = 'Stop'
$log = "$env:ProgramData\PowerSetup\PluggedInPerformance.log"
New-Item -ItemType Directory -Path (Split-Path $log) -Force | Out-Null
function Write-Log($m) { "$(Get-Date -Format s)  $m" | Tee-Object -FilePath $log -Append }

# Power mode overlay GUIDs (Windows 10/11)
$BestPerformance = 'ded574b5-45a0-4f42-8737-46345c09c238'
$HighPerfPlan    = '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c'

try {
    # 1. Plugged-in power mode = Best performance (Windows 11 "Plugged in" power mode).
    #    These are the same values the Settings app writes, so the user can change them.
    $key = 'HKLM:\SYSTEM\CurrentControlSet\Control\Power\User\PowerSchemes'
    if (-not (Test-Path $key)) { New-Item -Path $key -Force | Out-Null }
    Set-ItemProperty -Path $key -Name 'ActiveOverlayAcPowerScheme' -Value $BestPerformance -Type String
    Write-Log "Plugged-in power mode set to Best performance."

    # Older devices that still have a separate High Performance plan and no power-mode slider:
    # the overlay doesn't apply when a non-Balanced plan is active, so just record what's active.
    $active = (powercfg /getactivescheme) -replace '.*GUID: ([0-9a-f-]+).*', '$1'
    Write-Log "Active power plan: $active"

    # 2. Closing the lid while plugged in = Do nothing (0). Sleep = 1, Hibernate = 2, Shut down = 3.
    powercfg /setacvalueindex SCHEME_CURRENT SUB_BUTTONS LIDACTION 0
    Write-Log "Plugged in: closing the lid set to Do nothing."

    if ($IncludeBattery) {
        powercfg /setdcvalueindex SCHEME_CURRENT SUB_BUTTONS LIDACTION 0
        Write-Log "On battery: closing the lid set to Do nothing."
    }

    # Re-apply the active scheme so the changes take effect now
    powercfg /setactive SCHEME_CURRENT
    Write-Log "Done."
    exit 0
}
catch {
    Write-Log "FAILED: $($_.Exception.Message)"
    exit 1
}