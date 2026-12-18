<#
.SYNOPSIS
    Intune Remediation - REMEDIATION
    Enables the LAPS-managed built-in Administrator account (RID 500, renamed "biadm")
    and triggers a LAPS policy cycle so the password is rotated/backed up to Entra ID.

.NOTES
    Run as: SYSTEM | Run in 64-bit PowerShell: Yes
    Exit 0 = success | Exit 1 = failure
#>

$ExpectedName = 'biadm'

try {
    $Account = Get-LocalUser -ErrorAction Stop | Where-Object { $_.SID.Value -like 'S-1-5-21-*-500' }

    if (-not $Account) {
        Write-Output "FAILED: Built-in Administrator account (RID 500) not found."
        exit 1
    }

    if ($Account.Name -ne $ExpectedName) {
        Write-Output "WARNING: RID 500 account is named '$($Account.Name)', expected '$ExpectedName' (rename is handled by CIS/LAPS policy)."
    }

    if (-not $Account.Enabled) {
        Enable-LocalUser -SID $Account.SID -ErrorAction Stop
    }

    # Kick LAPS so the account gets a managed password straight away (cmdlet exists on LAPS-capable builds)
    if (Get-Command Invoke-LapsPolicyProcessing -ErrorAction SilentlyContinue) {
        try { Invoke-LapsPolicyProcessing -ErrorAction Stop }
        catch { Write-Output "WARNING: LAPS policy processing failed: $($_.Exception.Message)" }
    }

    # Verify
    $Account = Get-LocalUser -SID $Account.SID -ErrorAction Stop
    if ($Account.Enabled) {
        Write-Output "REMEDIATED: '$($Account.Name)' ($($Account.SID.Value)) is now enabled."
        exit 0
    }
    else {
        Write-Output "FAILED: '$($Account.Name)' is still disabled after remediation."
        exit 1
    }
}
catch {
    Write-Output "ERROR: $($_.Exception.Message)"
    exit 1
}
