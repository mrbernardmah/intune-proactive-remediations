<#
.SYNOPSIS
    Detection script - Adobe Acrobat / Acrobat Reader 26.x
    (owner of "Acrobat Collaboration Synchronizer" / AdobeCollabSync.exe)

.DESCRIPTION
    Intune Remediations detection script. Runs in SYSTEM context (64-bit PowerShell).
    Exit 1 = a matching Acrobat install found -> remediation runs
    Exit 0 = none found                        -> compliant, nothing to do

    Checks the machine-wide uninstall registry (64-bit and 32-bit views) first,
    then falls back to the file version of AdobeCollabSync.exe.
#>

$ErrorActionPreference = 'SilentlyContinue'

# --- Target ---------------------------------------------------------------
# Version prefixes to remove. ARP shows e.g. 26.001.20xxx; the file shows 26.1.x.
$TargetVersionPrefixes = @('26.')

$UninstallKeys = @(
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
)

$CollabSyncPaths = @(
    "$env:ProgramFiles\Adobe\Acrobat DC\Acrobat\AdobeCollabSync.exe",
    "${env:ProgramFiles(x86)}\Adobe\Acrobat DC\Acrobat\AdobeCollabSync.exe",
    "$env:ProgramFiles\Adobe\Acrobat Reader DC\Reader\AdobeCollabSync.exe",
    "${env:ProgramFiles(x86)}\Adobe\Acrobat Reader DC\Reader\AdobeCollabSync.exe"
)

function Test-TargetVersion {
    param([string]$Version)
    if (-not $Version) { return $false }
    foreach ($p in $TargetVersionPrefixes) { if ($Version.StartsWith($p)) { return $true } }
    return $false
}

function Test-IsAcrobat {
    param([string]$Name)
    # Adobe Acrobat, Adobe Acrobat (64-bit), Adobe Acrobat DC, Adobe Acrobat Reader, Adobe Acrobat Reader DC MUI, ...
    # Excludes add-ons such as Acrobat Sign, plug-ins and browser extensions.
    $Name -match '^Adobe Acrobat' -and $Name -notmatch 'Sign|Plug-?in|Extension|Add-?in'
}

# --- Registry check -------------------------------------------------------
$found = @(Get-ItemProperty -Path $UninstallKeys |
    Where-Object { (Test-IsAcrobat $_.DisplayName) -and (Test-TargetVersion $_.DisplayVersion) })

if ($found.Count -gt 0) {
    $list = ($found | ForEach-Object { "$($_.DisplayName) $($_.DisplayVersion)" }) -join '; '
    Write-Output "DETECTED: $list (registry)"
    exit 1
}

# --- File version fallback ------------------------------------------------
foreach ($exe in $CollabSyncPaths) {
    if (Test-Path -LiteralPath $exe) {
        $ver = (Get-Item -LiteralPath $exe).VersionInfo.ProductVersion
        if (-not $ver) { $ver = (Get-Item -LiteralPath $exe).VersionInfo.FileVersion }
        if (Test-TargetVersion $ver) {
            Write-Output "DETECTED: AdobeCollabSync.exe $ver (file: $exe)"
            exit 1
        }
    }
}

Write-Output "NOT DETECTED: Adobe Acrobat $($TargetVersionPrefixes -join ', ')x"
exit 0
