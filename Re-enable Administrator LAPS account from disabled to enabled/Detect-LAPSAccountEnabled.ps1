<#
.SYNOPSIS
    Intune Remediation - DETECTION
    Checks that the LAPS-managed built-in Administrator account (RID 500, renamed "biadm") is enabled.

.NOTES
    Run as: SYSTEM | Run in 64-bit PowerShell: Yes | Enforce signature check: per your policy
    Exit 0 = compliant (enabled) | Exit 1 = non-compliant (disabled / not found) -> remediation runs
#>

$ExpectedName = 'biadm'

try {
    # Find the built-in Administrator by its well-known RID (-500), so a rename can't break detection
    $Account = Get-LocalUser -ErrorAction Stop | Where-Object { $_.SID.Value -like 'S-1-5-21-*-500' }

    if (-not $Account) {
        Write-Output "NON-COMPLIANT: Built-in Administrator account (RID 500) not found."
        exit 1
    }

    if ($Account.Name -ne $ExpectedName) {
        Write-Output "WARNING: RID 500 account is named '$($Account.Name)', expected '$ExpectedName'. Enabled=$($Account.Enabled)"
    }

    if ($Account.Enabled) {
        Write-Output "COMPLIANT: '$($Account.Name)' ($($Account.SID.Value)) is enabled."
        exit 0
    }
    else {
        Write-Output "NON-COMPLIANT: '$($Account.Name)' ($($Account.SID.Value)) is disabled."
        exit 1
    }
}
catch {
    Write-Output "ERROR: $($_.Exception.Message)"
    exit 1
}
