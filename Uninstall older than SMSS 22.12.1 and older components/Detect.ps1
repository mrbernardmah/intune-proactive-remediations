# .SYNOPSIS
#     Intune Remediation - DETECTION script.
#     Detects specific builds of SQL Server Management Studio and SQL Server drivers.
#
# .DESCRIPTION
#     SSMS 21/22 are Visual Studio Installer products: detected with vswhere.exe, with an
#     Add/Remove Programs fallback. The drivers are MSI packages: detected in Add/Remove
#     Programs by exact DisplayName + DisplayVersion.
#
#     Only the exact versions listed below are matched. Any other version is ignored.
#
#     Exit 1 = at least one target found -> Intune runs the remediation script
#     Exit 0 = none found                -> device is compliant
#
#     Run as: SYSTEM, 64-bit PowerShell.
#     Keep the configuration block identical to Remediate-SSMS22.ps1.

# ---------------- Configuration ----------------
# SSMS versions (as shown in Programs and Features). SSMS 21 and 22 are both matched.
$SsmsVersions = @('22.10.0', '22.10.1', '22.4.1', '22.7.2', '22.8.0', '21.4.12')

# MSI drivers: exact DisplayName + exact DisplayVersion
$MsiTargets = @(
    @{ Name = 'Microsoft ODBC Driver 17 for SQL Server';   Version = '17.10.6.1' }
    @{ Name = 'Microsoft ODBC Driver 18 for SQL Server';   Version = '18.6.2.1'  }
    @{ Name = 'Microsoft ODBC Driver 18 for SQL Server';   Version = '18.6.1.1'  }
    @{ Name = 'Microsoft OLE DB Driver 19 for SQL Server'; Version = '19.4.1.0'  }
    @{ Name = 'Microsoft OLE DB Driver for SQL Server';    Version = '18.7.4.0'  }
)

# Legacy SSMS 18 / 19 / 20 (bootstrapper installs): exact DisplayName + DisplayVersion
$LegacySsmsTargets = @(
    @{ Name = 'Microsoft SQL Server Management Studio - 18.11.1'; Version = '15.0.18410.0' }
    @{ Name = 'Microsoft SQL Server Management Studio - 18.12.1'; Version = '15.0.18424.0' }
    @{ Name = 'Microsoft SQL Server Management Studio - 19.0.2';  Version = '19.0.20209.0' }
    @{ Name = 'Microsoft SQL Server Management Studio - 19.1';    Version = '19.1.56.0'    }
    @{ Name = 'Microsoft SQL Server Management Studio - 19.3';    Version = '19.3.4.0'     }
    @{ Name = 'Microsoft SQL Server Management Studio - 20.2';    Version = '20.2.30.0'    }
    @{ Name = 'Microsoft SQL Server Management Studio - 20.2.1';  Version = '20.2.37.0'    }
)

# PROTECTED - never uninstalled, even if also listed above (name supports * wildcards)
$Protected = @(
    @{ Name = 'Microsoft ODBC Driver 18 for SQL Server';   Version = '18.7.1.1' }
    @{ Name = 'Microsoft OLE DB Driver 19 for SQL Server'; Version = '19.4.3.0' }
    @{ Name = 'SQL Server Management Studio*';             Version = '22.12.1'  }
)
# ------------------------------------------------

$ErrorActionPreference = 'Stop'
$UninstallKeys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
                 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'

# Normalise "22.10.0" / "22.10.0.0" / "17.10.6.1" to a 4-part version so they compare cleanly
function ConvertTo-Ver4([string]$Raw) {
    if ($Raw -notmatch '(\d+(\.\d+){1,3})') { return $null }
    $p = @($Matches[1].Split('.') | ForEach-Object { [int]$_ })
    while ($p.Count -lt 4) { $p += 0 }
    return [version]::new($p[0], $p[1], $p[2], $p[3])
}

$SsmsSet = $SsmsVersions | ForEach-Object { ConvertTo-Ver4 $_ }
function Test-SsmsVersion([string]$Raw) {
    $v = ConvertTo-Ver4 $Raw
    return ($v -and ($SsmsSet -contains $v))
}

function Test-Protected([string]$Name, [string]$Version) {
    $v = ConvertTo-Ver4 $Version
    foreach ($p in $Protected) {
        if ($Name -like $p.Name -and $v -eq (ConvertTo-Ver4 $p.Version)) { return $true }
    }
    return $false
}

$found = @()

try {
    $arp = Get-ItemProperty -Path $UninstallKeys -ErrorAction SilentlyContinue

    # --- SSMS: vswhere ---
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (Test-Path $vswhere) {
        $json = & $vswhere -products Microsoft.VisualStudio.Product.SSMS -all -prerelease -format json -utf8 2>$null
        if ($json) {
            foreach ($i in ($json | Out-String | ConvertFrom-Json)) {
                if ((Test-SsmsVersion $i.catalog.productDisplayVersion) -and -not (Test-Protected $i.displayName $i.catalog.productDisplayVersion)) {
                    $found += "$($i.displayName) $($i.catalog.productDisplayVersion)"
                }
            }
        }
    }

    # --- SSMS: Add/Remove Programs (also catches anything vswhere missed) ---
    $arp | Where-Object { $_.DisplayName -like 'SQL Server Management Studio*' -and (Test-SsmsVersion $_.DisplayVersion) -and -not (Test-Protected $_.DisplayName $_.DisplayVersion) } |
        ForEach-Object { $found += "$($_.DisplayName) $($_.DisplayVersion)" }

    # --- Legacy SSMS 18 / 19 / 20 ---
    foreach ($t in $LegacySsmsTargets) {
        $tv = ConvertTo-Ver4 $t.Version
        $arp | Where-Object { $_.DisplayName -eq $t.Name -and (ConvertTo-Ver4 $_.DisplayVersion) -eq $tv -and $_.UninstallString -and -not (Test-Protected $_.DisplayName $_.DisplayVersion) } |
            ForEach-Object { $found += "$($_.DisplayName) $($_.DisplayVersion)" }
    }

    # --- MSI drivers ---
    foreach ($t in $MsiTargets) {
        $tv = ConvertTo-Ver4 $t.Version
        $arp | Where-Object { $_.DisplayName -eq $t.Name -and (ConvertTo-Ver4 $_.DisplayVersion) -eq $tv -and -not (Test-Protected $_.DisplayName $_.DisplayVersion) } |
            ForEach-Object { $found += "$($_.DisplayName) $($_.DisplayVersion)" }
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

Write-Output 'Compliant: no targeted SSMS or SQL driver versions installed'
exit 0