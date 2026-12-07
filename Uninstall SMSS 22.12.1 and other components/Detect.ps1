<#
.SYNOPSIS
    Intune Remediation - DETECTION script.
    Detects SQL Server Management Studio 22 (22.12.1) and the SQL drivers it installs:
      - Microsoft ODBC Driver 18 for SQL Server   18.7.1.1
      - Microsoft OLE DB Driver 19 for SQL Server 19.4.3.0

.DESCRIPTION
    SSMS 22 is a Visual Studio Installer product: detected with vswhere.exe, with an
    Add/Remove Programs fallback. The drivers are MSI packages: detected in the
    Add/Remove Programs registry by product code or by name + version.

    Exit 1 = at least one target found -> Intune runs the remediation script
    Exit 0 = none found                -> device is compliant

    Run as: SYSTEM, 64-bit PowerShell.
    Keep the configuration block identical to Remediate-SSMS22.ps1.
#>

# ---------------- Configuration ----------------
$SsmsVersion  = [version]'22.12.1'
$IncludeOlder = $false   # $true = also match older builds of SSMS 22 / ODBC 18 / OLE DB 19

$MsiTargets = @(
    @{ Name = 'Microsoft ODBC Driver 18 for SQL Server';   Version = [version]'18.7.1.1'; ProductCode = '{3BDB4B75-1142-441B-9313-FFE275EFEB34}' }
    @{ Name = 'Microsoft OLE DB Driver 19 for SQL Server'; Version = [version]'19.4.3.0'; ProductCode = '{B8F87A96-2998-43A5-93BC-379FF776784F}' }
)
# ------------------------------------------------

$ErrorActionPreference = 'Stop'
$UninstallKeys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
                 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'

function Get-NormalisedVersion([string]$Raw) {
    if ($Raw -match '(\d+(\.\d+){1,3})') { return [version]$Matches[1] }
    return $null
}

# Compares only as many version parts as the target has (22.12.1 vs 18.7.1.1)
function Test-VersionMatch([version]$Found, [version]$Target) {
    if (-not $Found -or $Found.Major -ne $Target.Major) { return $false }
    $parts = if ($Target.Revision -ge 0) { 4 } else { 3 }
    $f = [version]::new($Found.Major, $Found.Minor, [math]::Max($Found.Build, 0), [math]::Max($Found.Revision, 0))
    $t = [version]::new($Target.Major, $Target.Minor, [math]::Max($Target.Build, 0), [math]::Max($Target.Revision, 0))
    if ($parts -eq 3) { $f = [version]::new($f.Major, $f.Minor, $f.Build); $t = [version]::new($t.Major, $t.Minor, $t.Build) }
    if ($IncludeOlder) { return $f -le $t }
    return $f -eq $t
}

$found = @()

try {
    $arp = Get-ItemProperty -Path $UninstallKeys -ErrorAction SilentlyContinue

    # --- SSMS 22: vswhere ---
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    $ssmsFound = $false
    if (Test-Path $vswhere) {
        $json = & $vswhere -products Microsoft.VisualStudio.Product.SSMS -all -prerelease -format json -utf8 2>$null
        if ($json) {
            foreach ($i in ($json | Out-String | ConvertFrom-Json)) {
                $v = Get-NormalisedVersion $i.catalog.productDisplayVersion
                if (Test-VersionMatch $v $SsmsVersion) {
                    $found += "$($i.displayName) $v"; $ssmsFound = $true
                }
            }
        }
    }

    # --- SSMS 22: Add/Remove Programs fallback ---
    if (-not $ssmsFound) {
        $arp | Where-Object { $_.DisplayName -like '*SQL Server Management Studio*22*' } | ForEach-Object {
            $v = Get-NormalisedVersion $_.DisplayVersion
            if (Test-VersionMatch $v $SsmsVersion) { $found += "$($_.DisplayName) $v" }
        }
    }

    # --- MSI drivers ---
    foreach ($t in $MsiTargets) {
        $arp | Where-Object {
            ($_.PSChildName -eq $t.ProductCode) -or
            ($_.DisplayName -eq $t.Name -and (Test-VersionMatch (Get-NormalisedVersion $_.DisplayVersion) $t.Version))
        } | ForEach-Object { $found += "$($_.DisplayName) $($_.DisplayVersion)" }
    }
}
catch {
    Write-Output "Detection error: $($_.Exception.Message)"
    exit 0   # don't trigger remediation on a detection failure
}

$found = $found | Select-Object -Unique
if ($found) {
    Write-Output "Non-compliant: found $($found -join '; ')"
    exit 1
}

Write-Output 'Compliant: SSMS 22 and target SQL drivers not installed'
exit 0