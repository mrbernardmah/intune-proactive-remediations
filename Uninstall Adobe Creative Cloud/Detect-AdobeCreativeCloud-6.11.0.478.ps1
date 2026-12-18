<#
.SYNOPSIS
    Detection script - Adobe Creative Cloud desktop app 6.11.0.478.6

.DESCRIPTION
    Intune Remediations detection script. Runs in SYSTEM context (64-bit PowerShell).
    Exit 1 = target version found   -> remediation runs
    Exit 0 = target version absent  -> compliant, nothing to do

    Checks the machine-wide uninstall registry (64-bit and 32-bit views) first,
    then falls back to the file version of Creative Cloud.exe.
#>

$ErrorActionPreference = 'SilentlyContinue'

# --- Target ---------------------------------------------------------------
$AppName       = 'Adobe Creative Cloud'
# ARP usually reports 4 parts (6.11.0.478); the trailing ".6" is a build suffix.
# Prefix match covers both "6.11.0.478" and "6.11.0.478.6".
$TargetVersion = '6.11.0.478'

$UninstallKeys = @(
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
)

$ExePaths = @(
    "$env:ProgramFiles\Adobe\Adobe Creative Cloud\ACC\Creative Cloud.exe",
    "${env:ProgramFiles(x86)}\Adobe\Adobe Creative Cloud\ACC\Creative Cloud.exe"
)

# --- Registry check -------------------------------------------------------
$match = Get-ItemProperty -Path $UninstallKeys |
    Where-Object {
        $_.DisplayName -eq $AppName -and
        $_.DisplayVersion -and
        ($_.DisplayVersion -eq $TargetVersion -or $_.DisplayVersion -like "$TargetVersion.*")
    } | Select-Object -First 1

if ($match) {
    Write-Output "DETECTED: $AppName $($match.DisplayVersion) (registry)"
    exit 1
}

# --- File version fallback ------------------------------------------------
foreach ($exe in $ExePaths) {
    if (Test-Path -LiteralPath $exe) {
        $ver = (Get-Item -LiteralPath $exe).VersionInfo.ProductVersion
        if (-not $ver) { $ver = (Get-Item -LiteralPath $exe).VersionInfo.FileVersion }
        if ($ver -and ($ver -eq $TargetVersion -or $ver -like "$TargetVersion*")) {
            Write-Output "DETECTED: $AppName $ver (file: $exe)"
            exit 1
        }
    }
}

Write-Output "NOT DETECTED: $AppName $TargetVersion"
exit 0
