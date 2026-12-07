<#
.SYNOPSIS
    Intune Remediation - REMEDIATION script.
    Silently uninstalls, in this order:
      1. SQL Server Management Studio 22            22.12.1
      2. Microsoft ODBC Driver 18 for SQL Server    18.7.1.1
      3. Microsoft OLE DB Driver 19 for SQL Server  19.4.3.0

.DESCRIPTION
    SSMS 22 is removed through the Visual Studio Installer:
        setup.exe uninstall --installPath "<path>" --quiet --norestart --force
    The Visual Studio Installer itself and any other VS products are left alone.

    The drivers are MSI packages, removed with:
        msiexec.exe /x {ProductCode} /qn /norestart

    Log: C:\ProgramData\Microsoft\IntuneManagementExtension\Logs\Remediate-SSMS22.log
    Per-MSI verbose logs are written next to it.

    Exit 0 = everything removed (or nothing to remove), 1 = failure.
    Run as: SYSTEM, 64-bit PowerShell.
    Keep the configuration block identical to Detect-SSMS22.ps1.
#>

# ---------------- Configuration ----------------
$SsmsVersion  = [version]'22.12.1'
$IncludeOlder = $false   # $true = also remove older builds of SSMS 22 / ODBC 18 / OLE DB 19

$MsiTargets = @(
    @{ Name = 'Microsoft ODBC Driver 18 for SQL Server';   Version = [version]'18.7.1.1'; ProductCode = '{3BDB4B75-1142-441B-9313-FFE275EFEB34}' }
    @{ Name = 'Microsoft OLE DB Driver 19 for SQL Server'; Version = [version]'19.4.3.0'; ProductCode = '{B8F87A96-2998-43A5-93BC-379FF776784F}' }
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

function Get-SsmsInstances {
    $result = @()

    if (Test-Path $VsWhere) {
        $json = & $VsWhere -products Microsoft.VisualStudio.Product.SSMS -all -prerelease -format json -utf8 2>$null
        if ($json) {
            foreach ($i in ($json | Out-String | ConvertFrom-Json)) {
                $v = Get-NormalisedVersion $i.catalog.productDisplayVersion
                if ((Test-VersionMatch $v $SsmsVersion) -and $i.installationPath) {
                    $result += [pscustomobject]@{ Name = $i.displayName; Version = $v; Path = $i.installationPath }
                }
            }
        }
    }

    if (-not $result) {
        Get-ItemProperty -Path $UninstallKeys -ErrorAction SilentlyContinue |
            Where-Object { $_.DisplayName -like '*SQL Server Management Studio*22*' } |
            ForEach-Object {
                $v = Get-NormalisedVersion $_.DisplayVersion
                if ((Test-VersionMatch $v $SsmsVersion) -and $_.InstallLocation) {
                    $result += [pscustomobject]@{ Name = $_.DisplayName; Version = $v; Path = $_.InstallLocation.TrimEnd('\') }
                }
            }
    }

    return $result | Sort-Object Path -Unique
}

function Get-MsiInstances {
    $arp = Get-ItemProperty -Path $UninstallKeys -ErrorAction SilentlyContinue
    $result = @()
    foreach ($t in $MsiTargets) {
        $arp | Where-Object {
            ($_.PSChildName -eq $t.ProductCode) -or
            ($_.DisplayName -eq $t.Name -and (Test-VersionMatch (Get-NormalisedVersion $_.DisplayVersion) $t.Version))
        } | ForEach-Object {
            # Only real MSI entries have a GUID key name we can pass to msiexec
            if ($_.PSChildName -match '^\{[0-9A-Fa-f\-]{36}\}$') {
                $result += [pscustomobject]@{ Name = $_.DisplayName; Version = $_.DisplayVersion; ProductCode = $_.PSChildName }
            }
        }
    }
    return $result | Sort-Object ProductCode -Unique
}

# ================= Main =================
Write-Log "===== SSMS 22 $SsmsVersion + SQL drivers removal started (IncludeOlder=$IncludeOlder) ====="
$failed = $false
$rebootNeeded = $false

try {
    # ---------- 1. SSMS 22 ----------
    $ssms = @(Get-SsmsInstances)
    if ($ssms.Count -eq 0) {
        Write-Log 'SSMS: no matching instance found.'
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

    # ---------- 2 & 3. MSI drivers ----------
    foreach ($m in @(Get-MsiInstances)) {
        $msiLog = Join-Path $LogDir ("Remediate-SSMS22_{0}.log" -f ($m.Name -replace '[^\w]+', '_'))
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