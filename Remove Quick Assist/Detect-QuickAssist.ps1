<#
.SYNOPSIS
    Intune Remediation - DETECTION script for Quick Assist.
.DESCRIPTION
    Exit 1 (non-compliant -> remediation runs) if Quick Assist is present in any form:
      - Store/MSIX app (MicrosoftCorporationII.QuickAssist) installed for any user
      - Provisioned package (would install for new user profiles)
      - Legacy inbox Windows capability (App.Support.QuickAssist)
    Exit 0 (compliant) if none are found.
.NOTES
    Run as SYSTEM, 64-bit PowerShell = Yes.
#>

$PackageName    = 'MicrosoftCorporationII.QuickAssist'
$CapabilityName = 'App.Support.QuickAssist*'
$Found          = @()

try {
    # 1. Store app installed for any user
    $appx = Get-AppxPackage -AllUsers -Name $PackageName -ErrorAction SilentlyContinue
    if ($appx) { $Found += "AppX ($(@($appx)[0].Version))" }

    # 2. Provisioned package
    $prov = Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue |
            Where-Object { $_.DisplayName -eq $PackageName }
    if ($prov) { $Found += 'Provisioned' }

    # 3. Legacy Windows capability
    $cap = Get-WindowsCapability -Online -Name $CapabilityName -ErrorAction SilentlyContinue |
           Where-Object { $_.State -eq 'Installed' }
    if ($cap) { $Found += 'Capability' }
}
catch {
    Write-Output "Detection error: $($_.Exception.Message)"
    exit 1
}

if ($Found.Count -gt 0) {
    Write-Output "Quick Assist found: $($Found -join ', ')"
    exit 1
}

Write-Output 'Quick Assist not present'
exit 0
