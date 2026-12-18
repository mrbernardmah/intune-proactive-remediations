<#
.SYNOPSIS
    Detection script - Adobe Acrobat AND Adobe Acrobat Reader - ALL versions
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
# Version prefixes to remove. Empty = ALL versions. Example to limit: @('23.', '24.')
# $true = remove Acrobat Reader as well as Acrobat. $false = keep Reader.
$IncludeReader = $true
$TargetVersionPrefixes = @()   # empty = all versions

$UninstallKeys = @(
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
)

# Acrobat.exe for Continuous (DC) and Classic (2017/2020/2024) tracks, both Program Files folders.
# Reader's AcroRd32.exe is added when $IncludeReader is $true. When it is $false,
# Acrobat DC\Acrobat.exe is skipped if the unified app is in Reader mode.
$AcrobatExePatterns = @(
    "$env:ProgramFiles\Adobe\Acrobat*\Acrobat\Acrobat.exe",
    "${env:ProgramFiles(x86)}\Adobe\Acrobat*\Acrobat\Acrobat.exe"
)
if ($IncludeReader) {
    $AcrobatExePatterns += @(
        "$env:ProgramFiles\Adobe\Acrobat Reader*\Reader\AcroRd32.exe",
        "${env:ProgramFiles(x86)}\Adobe\Acrobat Reader*\Reader\AcroRd32.exe",
        "$env:ProgramFiles\Adobe\Reader*\Reader\AcroRd32.exe",
        "${env:ProgramFiles(x86)}\Adobe\Reader*\Reader\AcroRd32.exe"
    )
}

function Test-TargetVersion {
    param([string]$Version)
    if ($TargetVersionPrefixes.Count -eq 0) { return $true }   # all versions
    if (-not $Version) { return $false }
    foreach ($p in $TargetVersionPrefixes) { if ($Version.StartsWith($p)) { return $true } }
    return $false
}

function Test-IsAcrobat {
    param([string]$Name)
    # Adobe Acrobat, Adobe Acrobat (64-bit), Adobe Acrobat DC, Adobe Acrobat Reader, Adobe Acrobat Reader DC MUI, ...
    # Excludes add-ons such as Acrobat Sign, plug-ins and browser extensions; Reader only if $IncludeReader is $false.
    if ($Name -notmatch '^Adobe (Acrobat|Reader)' -or $Name -match 'Sign|Plug-?in|Extension|Add-?in') { return $false }
    if (-not $IncludeReader -and $Name -match 'Reader') { return $false }   # incl. legacy "Adobe Reader XI"
    return $true
}

function Test-UnifiedIsReader {
    # The 64-bit unified Acrobat/Reader app shows as "Adobe Acrobat (64-bit)" either way.
    # Adobe: HKLM\SOFTWARE\Adobe\Adobe Acrobat\DC\Installer\SCAPackageLevel = 1 means Reader, >1 means Acrobat.
    foreach ($k in 'HKLM:\SOFTWARE\Adobe\Adobe Acrobat\DC\Installer',
                   'HKLM:\SOFTWARE\WOW6432Node\Adobe\Adobe Acrobat\DC\Installer') {
        $lvl = (Get-ItemProperty -Path $k -Name SCAPackageLevel -ErrorAction SilentlyContinue).SCAPackageLevel
        if ($null -ne $lvl) { return ([int]$lvl -le 1) }
    }
    return $false
}

function Test-IsAcrobatEntry {
    # Name filter, plus (only when $IncludeReader is $false): a Continuous-track (DC) entry is skipped
    # when the unified app is in Reader mode.
    # Classic-track entries (2017/2020/2024) are always Acrobat.
    param($Entry)
    if (-not (Test-IsAcrobat $Entry.DisplayName)) { return $false }
    if (-not $IncludeReader -and $Entry.DisplayName -notmatch '20(17|20|24)' -and (Test-UnifiedIsReader)) { return $false }
    return $true
}

# --- Registry check -------------------------------------------------------
$found = @(Get-ItemProperty -Path $UninstallKeys |
    Where-Object { (Test-IsAcrobatEntry $_) -and (Test-TargetVersion $_.DisplayVersion) })

if ($found.Count -gt 0) {
    $list = ($found | ForEach-Object { "$($_.DisplayName) $($_.DisplayVersion)" }) -join '; '
    Write-Output "DETECTED: $list (registry)"
    exit 1
}

# --- File version fallback ------------------------------------------------
foreach ($item in (Get-Item -Path $AcrobatExePatterns -ErrorAction SilentlyContinue)) {
    if (-not $IncludeReader -and $item.FullName -like '*\Acrobat DC\*' -and (Test-UnifiedIsReader)) { continue }
    $ver = $item.VersionInfo.ProductVersion
    if (-not $ver) { $ver = $item.VersionInfo.FileVersion }
    if (Test-TargetVersion $ver) {
        Write-Output "DETECTED: $($item.Name) $ver (file: $($item.FullName))"
        exit 1
    }
}

Write-Output "NOT DETECTED: Adobe Acrobat $(if ($TargetVersionPrefixes.Count) { ($TargetVersionPrefixes -join ', ') + 'x' } else { '(all versions)' })"
exit 0
