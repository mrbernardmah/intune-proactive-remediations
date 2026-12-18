<#
.SYNOPSIS
    Intune Remediation - DETECTION script for Tenable Nessus Agent (and Tenable Nessus scanner).

.DESCRIPTION
    Exit 1 = something Nessus-related found (non-compliant) -> remediation runs.
    Exit 0 = nothing found (compliant).

    Targets these exact Add/Remove Programs names (publisher "Tenable, Inc."):
      - Nessus Agent (x64)      (10.1.x - 10.8.x seen in inventory)
      - Tenable Agent (x64)     (name used from agent 11.x, in case of upgrades)
      - Tenable Nessus (x64)    (the Nessus scanner - set $IncludeNessusScanner = $false to leave it)

    The device is only reported compliant when there is no uninstall entry,
    no Tenable service and no Nessus binaries left on disk.

    Intune settings:
      Run this script using the logged-on credentials : No  (runs as SYSTEM)
      Run script in 64-bit PowerShell                 : Yes
#>

# ---------------- Settings (keep in sync with the remediation script) ----------------
$IncludeNessusScanner = $true
# -------------------------------------------------------------------------------------

$ErrorActionPreference = 'SilentlyContinue'

$TargetNames   = @('Nessus Agent (x64)', 'Nessus Agent', 'Tenable Agent (x64)', 'Tenable Agent')
$TargetSvcs    = @('Tenable Nessus Agent', 'Tenable Agent')
$TargetFolders = @("$env:ProgramFiles\Tenable\Nessus Agent", "$env:ProgramFiles\Tenable\Tenable Agent")

if ($IncludeNessusScanner) {
    $TargetNames   += @('Tenable Nessus (x64)', 'Tenable Nessus')
    $TargetSvcs    += @('Tenable Nessus')
    $TargetFolders += @("$env:ProgramFiles\Tenable\Nessus")
}

$UninstallKeys = @(
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
)

$found = @()

# 1. Installed product entries (exact name match, Tenable publisher)
foreach ($key in $UninstallKeys) {
    Get-ItemProperty -Path $key | Where-Object {
        $_.DisplayName -and ($TargetNames -contains $_.DisplayName.Trim()) -and ($_.Publisher -like 'Tenable*')
    } | ForEach-Object {
        $found += "Product: $($_.DisplayName) $($_.DisplayVersion) [$($_.PSChildName)]"
    }
}

# 2. Services
foreach ($svc in $TargetSvcs) {
    if (Get-Service -Name $svc) { $found += "Service: $svc" }
}

# 3. Binaries left on disk
foreach ($folder in $TargetFolders) {
    if (Get-ChildItem -Path $folder -Include 'nessusd.exe', 'nessus-service.exe', 'nessuscli.exe' -Recurse -File) {
        $found += "Files: $folder"
    }
}

if ($found.Count -gt 0) {
    Write-Output ("Nessus detected - " + ($found -join '; '))
    exit 1
}

Write-Output 'Nessus not detected'
exit 0
