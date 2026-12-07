# .SYNOPSIS
#     Intune Remediation - REMEDIATION script.
#     Silently uninstalls ONLY these exact versions:
#     (Never removes: ODBC 18 18.7.1.1, OLE DB 19 19.4.3.0, SSMS 22 22.12.1 - see $Protected)
#
#       SQL Server Management Studio  22.10.0, 22.10.1, 22.4.1, 22.7.2, 22.8.0, 21.4.12
#       Microsoft ODBC Driver 17 for SQL Server     17.10.6.1
#       Microsoft ODBC Driver 18 for SQL Server     18.6.2.1
#       Microsoft ODBC Driver 18 for SQL Server     18.6.1.1
#       Microsoft OLE DB Driver 19 for SQL Server   19.4.1.0
#       Microsoft OLE DB Driver for SQL Server      18.7.4.0
#       Microsoft SQL Server Management Studio - 18.11.1, 18.12.1, 19.0.2, 19.1, 19.3, 20.2, 20.2.1
#
# .DESCRIPTION
#     SSMS is removed first, through the Visual Studio Installer:
#         setup.exe uninstall --installPath "<path>" --quiet --norestart --force
#     The Visual Studio Installer itself and other VS products are left alone.
#
#     The drivers are MSI packages, removed with:
#         msiexec.exe /x {ProductCode} /qn /norestart
#     The product code is read from the matching Add/Remove Programs entry.
#
#     Log: C:\ProgramData\Microsoft\IntuneManagementExtension\Logs\Remediate-SSMS22.log
#     Per-MSI verbose logs are written next to it.
#
#     Exit 0 = everything removed (or nothing to remove), 1 = failure.
#     Run as: SYSTEM, 64-bit PowerShell.
#     Keep the configuration block identical to Detect-SSMS22.ps1.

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

$ForceCloseSsms = $true    # close running Ssms.exe so the uninstall doesn't fail on locked files
$TimeoutMinutes = 30
# ------------------------------------------------

$LogDir    = 'C:\ProgramData\Microsoft\IntuneManagementExtension\Logs'
$LogFile   = Join-Path $LogDir 'Remediate-SSMS22.log'
$Installer = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer'
$SetupExe  = Join-Path $Installer 'setup.exe'
$VsWhere   = Join-Path $Installer 'vswhere.exe'
$UninstallKeys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
                 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'

function Write-Log([string]$Message) {
    $line = '{0}  {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
    try { Add-Content -Path $LogFile -Value $line -ErrorAction Stop } catch {}
    Write-Output $line
}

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

function Get-SsmsInstances {
    $result = @()

    if (Test-Path $VsWhere) {
        $json = & $VsWhere -products Microsoft.VisualStudio.Product.SSMS -all -prerelease -format json -utf8 2>$null
        if ($json) {
            foreach ($i in ($json | Out-String | ConvertFrom-Json)) {
                if ((Test-SsmsVersion $i.catalog.productDisplayVersion) -and $i.installationPath -and -not (Test-Protected $i.displayName $i.catalog.productDisplayVersion)) {
                    $result += [pscustomobject]@{ Name = $i.displayName; Version = $i.catalog.productDisplayVersion; Path = $i.installationPath.TrimEnd('\') }
                }
            }
        }
    }

    # Add/Remove Programs (catches anything vswhere missed)
    Get-ItemProperty -Path $UninstallKeys -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName -like 'SQL Server Management Studio*' -and (Test-SsmsVersion $_.DisplayVersion) -and $_.InstallLocation -and -not (Test-Protected $_.DisplayName $_.DisplayVersion) } |
        ForEach-Object {
            $result += [pscustomobject]@{ Name = $_.DisplayName; Version = $_.DisplayVersion; Path = $_.InstallLocation.TrimEnd('\') }
        }

    return $result | Sort-Object Path -Unique
}

function Get-LegacySsmsInstances {
    $arp = Get-ItemProperty -Path $UninstallKeys -ErrorAction SilentlyContinue
    $result = @()
    foreach ($t in $LegacySsmsTargets) {
        $tv = ConvertTo-Ver4 $t.Version
        $arp | Where-Object { $_.DisplayName -eq $t.Name -and (ConvertTo-Ver4 $_.DisplayVersion) -eq $tv -and $_.UninstallString -and -not (Test-Protected $_.DisplayName $_.DisplayVersion) } |
            ForEach-Object {
                $result += [pscustomobject]@{
                    Name = $_.DisplayName; Version = $_.DisplayVersion; Key = $_.PSChildName
                    Uninstall = $_.UninstallString; QuietUninstall = $_.QuietUninstallString
                }
            }
    }
    return $result | Sort-Object Key -Unique
}

# Splits '"C:\path\setup.exe" /args' (or an unquoted path) into exe + arguments
function Split-CommandLine([string]$Cmd) {
    $Cmd = $Cmd.Trim()
    if ($Cmd -match '^"([^"]+)"\s*(.*)$')            { return @($Matches[1], $Matches[2]) }
    if ($Cmd -match '^(.+?\.exe)\s*(.*)$')            { return @($Matches[1], $Matches[2]) }
    return @($Cmd, '')
}

function Get-MsiInstances {
    $arp = Get-ItemProperty -Path $UninstallKeys -ErrorAction SilentlyContinue
    $result = @()
    foreach ($t in $MsiTargets) {
        $tv = ConvertTo-Ver4 $t.Version
        $arp | Where-Object { $_.DisplayName -eq $t.Name -and (ConvertTo-Ver4 $_.DisplayVersion) -eq $tv -and -not (Test-Protected $_.DisplayName $_.DisplayVersion) } |
            ForEach-Object {
                if ($_.PSChildName -match '^\{[0-9A-Fa-f\-]{36}\}$') {
                    $result += [pscustomobject]@{ Name = $_.DisplayName; Version = $_.DisplayVersion; ProductCode = $_.PSChildName }
                }
                else {
                    Write-Log "WARNING: '$($_.DisplayName)' $($_.DisplayVersion) has no MSI product code (key '$($_.PSChildName)') - skipped."
                }
            }
    }
    return $result | Sort-Object ProductCode -Unique
}

# ================= Main =================
Write-Log '===== SSMS + SQL driver removal started ====='
Get-ItemProperty -Path $UninstallKeys -ErrorAction SilentlyContinue |
    Where-Object { $_.DisplayName -and (Test-Protected $_.DisplayName $_.DisplayVersion) } |
    ForEach-Object { Write-Log "PROTECTED (will not be removed): $($_.DisplayName) $($_.DisplayVersion)" }
$failed = $false
$rebootNeeded = $false

try {
    # ---------- 1. SSMS ----------
    $ssms = @(Get-SsmsInstances)
    if ($ssms.Count -eq 0) {
        Write-Log 'SSMS: no targeted version found.'
    }
    elseif (-not (Test-Path $SetupExe)) {
        Write-Log "ERROR: Visual Studio Installer not found at $SetupExe - cannot uninstall SSMS."
        $failed = $true
    }
    else {
        if ($ForceCloseSsms) {
            Get-Process -Name 'Ssms', 'vs_installer', 'vs_installershell', 'setup' -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -ne 'setup' -or $_.Path -like "$Installer*" } |
                ForEach-Object {
                    Write-Log "Stopping process $($_.Name) (PID $($_.Id))"
                    Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue
                }
            Start-Sleep -Seconds 3
        }

        foreach ($inst in $ssms) {
            Write-Log "SSMS: uninstalling '$($inst.Name)' $($inst.Version) at '$($inst.Path)'"
            $setupArgs = @('uninstall', '--installPath', "`"$($inst.Path)`"", '--quiet', '--norestart', '--force')
            $proc = Start-Process -FilePath $SetupExe -ArgumentList $setupArgs -PassThru -WindowStyle Hidden

            if (-not $proc.WaitForExit($TimeoutMinutes * 60 * 1000)) {
                Write-Log "ERROR: SSMS uninstall timed out after $TimeoutMinutes minutes."
                try { $proc.Kill() } catch {}
                $failed = $true
                continue
            }

            # setup.exe can hand off to child processes; wait for them to finish
            $deadline = (Get-Date).AddMinutes($TimeoutMinutes)
            while ((Get-Process -Name 'setup', 'vs_installer*' -ErrorAction SilentlyContinue |
                    Where-Object { $_.Path -like "$Installer*" }) -and (Get-Date) -lt $deadline) {
                Start-Sleep -Seconds 5
            }

            Write-Log "SSMS: setup.exe exit code $($proc.ExitCode)"
            if ($proc.ExitCode -eq 3010) { $rebootNeeded = $true }
        }
    }

    # ---------- 2. Legacy SSMS 18 / 19 / 20 ----------
    $legacy = @(Get-LegacySsmsInstances)
    if ($legacy.Count -eq 0) { Write-Log 'Legacy SSMS: no targeted version found.' }
    elseif ($ForceCloseSsms) {
        Get-Process -Name 'Ssms' -ErrorAction SilentlyContinue | ForEach-Object {
            Write-Log "Stopping process $($_.Name) (PID $($_.Id))"
            Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue
        }
        Start-Sleep -Seconds 3
    }

    foreach ($l in $legacy) {
        Write-Log "Legacy SSMS: uninstalling '$($l.Name)' $($l.Version)"
        if ($l.QuietUninstall) {
            $exe, $argStr = Split-CommandLine $l.QuietUninstall
        }
        else {
            $exe, $argStr = Split-CommandLine $l.Uninstall
            if ($exe -match 'msiexec') {
                $argStr = ($argStr -replace '/I', '/X') + ' /qn /norestart'
            }
            else {
                if ($argStr -notmatch '/uninstall') { $argStr += ' /uninstall' }
                $argStr += ' /quiet /norestart'
            }
        }

        if ($exe -notmatch 'msiexec' -and -not (Test-Path $exe)) {
            Write-Log "ERROR: uninstaller not found: $exe (Package Cache may have been cleaned)"
            $failed = $true
            continue
        }

        Write-Log "Legacy SSMS: running `"$exe`" $argStr"
        $proc = Start-Process -FilePath $exe -ArgumentList $argStr -PassThru -WindowStyle Hidden
        if (-not $proc.WaitForExit($TimeoutMinutes * 60 * 1000)) {
            Write-Log "ERROR: uninstall timed out after $TimeoutMinutes minutes."
            try { $proc.Kill() } catch {}
            $failed = $true
            continue
        }
        switch ($proc.ExitCode) {
            0       { Write-Log 'Legacy SSMS: removed.' }
            1605    { Write-Log 'Legacy SSMS: already not installed (1605).' }
            3010    { Write-Log 'Legacy SSMS: removed, reboot required (3010).'; $rebootNeeded = $true }
            1641    { Write-Log 'Legacy SSMS: removed, reboot initiated (1641).'; $rebootNeeded = $true }
            default { Write-Log "ERROR: exit code $($proc.ExitCode). Logs: C:\Windows\Temp\SsmsSetup\"; $failed = $true }
        }
    }

    # ---------- 3. MSI drivers ----------
    $msis = @(Get-MsiInstances)
    if ($msis.Count -eq 0) { Write-Log 'Drivers: no targeted version found.' }

    foreach ($m in $msis) {
        $msiLog = Join-Path $LogDir ("Remediate-SSMS22_{0}_{1}.log" -f ($m.Name -replace '[^\w]+', '_'), $m.Version)
        Write-Log "MSI: uninstalling '$($m.Name)' $($m.Version) $($m.ProductCode)"
        $msiArgs = "/x $($m.ProductCode) /qn /norestart /l*v `"$msiLog`""
        $proc = Start-Process -FilePath "$env:SystemRoot\System32\msiexec.exe" -ArgumentList $msiArgs -Wait -PassThru -WindowStyle Hidden
        switch ($proc.ExitCode) {
            0       { Write-Log 'MSI: removed.' }
            1605    { Write-Log 'MSI: already not installed (1605).' }
            3010    { Write-Log 'MSI: removed, reboot required (3010).'; $rebootNeeded = $true }
            1641    { Write-Log 'MSI: removed, reboot initiated (1641).'; $rebootNeeded = $true }
            default { Write-Log "ERROR: msiexec exit code $($proc.ExitCode). See $msiLog"; $failed = $true }
        }
    }

    # ---------- Verify ----------
    Start-Sleep -Seconds 5
    $left = @()
    $left += Get-SsmsInstances | ForEach-Object { "$($_.Name) $($_.Version)" }
    $left += Get-LegacySsmsInstances | ForEach-Object { "$($_.Name) $($_.Version)" }
    $left += Get-MsiInstances  | ForEach-Object { "$($_.Name) $($_.Version)" }

    if ($left) {
        Write-Log "ERROR: still installed: $($left -join '; ')"
        Write-Log 'SSMS installer logs: C:\Windows\Temp\dd_setup_*.log'
        exit 1
    }
    if ($failed) { exit 1 }

    if ($rebootNeeded) { Write-Log 'All targets removed - a reboot is required to finish clean-up.' }
    else               { Write-Log 'All targets removed.' }
    exit 0
}
catch {
    Write-Log "ERROR: $($_.Exception.Message)"
    exit 1
}