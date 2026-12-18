<#
.SYNOPSIS
    Intune Remediation - DETECTION
    Flags devices whose last successful Windows Update scan is older than the threshold,
    so the remediation can force a scan and the expedited update policy can progress
    past "Offering / Offer ready".

.NOTES
    Run as: SYSTEM | 64-bit PowerShell: Yes | Signature check: per your org
    Exit 0 = compliant (no remediation), Exit 1 = run remediation
#>

# ---- Settings ---------------------------------------------------------------
# Hours since last successful WU scan before we force another one
$MaxScanAgeHours = 4

# Skip devices already patched for CVE-2026-105519 (Dec 10-11, 2026 OOB updates).
# Key = OS build, value = minimum UBR that contains the fix. UBRs are now five
# digits (10251), so they're compared as integers, never as strings.
# Builds not listed here fall through to the scan-age check.
$TargetBuilds = @{
    '26300' = 10251   # Windows 11 26H2 - KB5143579 (26300.10251)
    '26200' = 10251   # Windows 11 25H2 - KB5143579 (26200.10251)
    '26100' = 10251   # Windows 11 24H2 - KB5143579 (26100.10251)
    '28000' = 3782    # Windows 11 26H1 (Arm) - KB5143578 (28000.3782)
}
# -----------------------------------------------------------------------------

try {
    # 1. Already on the target build? Nothing to do.
    $cv    = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    $build = [string]$cv.CurrentBuildNumber
    $ubr   = [int]$cv.UBR
    $osName = switch ($build) {
        '26300' { 'Win11 26H2' } '26200' { 'Win11 25H2' } '26100' { 'Win11 24H2' }
        '28000' { 'Win11 26H1' } default { "build $build" }
    }
    if ($TargetBuilds.ContainsKey($build) -and $ubr -ge [int]$TargetBuilds[$build]) {
        Write-Output "Compliant: $osName ($build.$ubr) meets target $build.$($TargetBuilds[$build])"
        exit 0
    }

    # 2. When did Windows Update last scan successfully?
    $lastScan = $null
    try {
        $au = New-Object -ComObject 'Microsoft.Update.AutoUpdate'
        $lastScan = $au.Results.LastSearchSuccessDate   # UTC
    } catch { }

    if (-not $lastScan -or $lastScan.Year -lt 2000) {
        Write-Output "Non-compliant: no successful WU scan recorded ($osName ($build.$ubr))"
        exit 1
    }

    $ageHours = [math]::Round(((Get-Date).ToUniversalTime() - $lastScan).TotalHours, 1)

    if ($ageHours -gt $MaxScanAgeHours) {
        Write-Output "Non-compliant: last WU scan $($lastScan.ToString('yyyy-MM-dd HH:mm')) UTC ($ageHours h ago), $osName ($build.$ubr)"
        exit 1
    }

    Write-Output "Compliant: last WU scan $ageHours h ago, $osName ($build.$ubr)"
    exit 0
}
catch {
    Write-Output "Detection error: $($_.Exception.Message)"
    exit 1
}
