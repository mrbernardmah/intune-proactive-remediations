<#
.SYNOPSIS
    Intune Remediation - DETECTION: device uptime over threshold.

.DESCRIPTION
    Reads the last boot time from Win32_OperatingSystem and compares it to
    $MaxUptimeDays.
      Exit 1 = non-compliant (uptime over threshold) -> remediation runs
      Exit 0 = compliant, or uptime could not be read (fails safe: no restart)

    Run as: SYSTEM | 64-bit PowerShell: Yes | Signature check: per your policy
#>

$MaxUptimeDays = 14

try {
    $os         = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
    $lastBoot   = $os.LastBootUpTime
    $uptime     = (Get-Date) - $lastBoot
    $uptimeDays = [math]::Round($uptime.TotalDays, 2)
    $bootText   = $lastBoot.ToString('yyyy-MM-dd HH:mm')

    if ($uptime.TotalDays -gt $MaxUptimeDays) {
        Write-Output "Non-compliant: uptime $uptimeDays days (last boot $bootText) exceeds $MaxUptimeDays days."
        exit 1
    }

    Write-Output "Compliant: uptime $uptimeDays days (last boot $bootText)."
    exit 0
}
catch {
    # Fail safe: never force a restart because the check itself failed.
    Write-Output "Unable to determine uptime: $($_.Exception.Message)"
    exit 0
}