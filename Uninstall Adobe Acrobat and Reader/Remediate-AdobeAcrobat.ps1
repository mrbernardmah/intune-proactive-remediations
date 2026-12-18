<#
.SYNOPSIS
    Remediation script - uninstall Adobe Acrobat AND Adobe Acrobat Reader - ALL versions
    (owner of "Acrobat Collaboration Synchronizer" / AdobeCollabSync.exe)

.DESCRIPTION
    Intune Remediations remediation script. Runs in SYSTEM context (64-bit PowerShell).
    1. Finds every matching Acrobat / Acrobat Reader entry in the uninstall registry
    1b. Includes Continuous (DC) and Classic (2017/2020/2024) tracks, plus Acrobat Reader (32-bit, 64-bit and unified)
    2. Stops Acrobat processes and the Adobe update service
    3. MSI installs:  msiexec /x {ProductCode} /qn /norestart (verbose MSI log per product)
       Creative Cloud (HDCore) installs: runs the registered HDCore uninstall string hidden
    4. Re-checks and returns 0 on success, 1 on failure

    Log:     C:\ProgramData\Microsoft\IntuneManagementExtension\Logs\Remediate-AdobeAcrobat.log
    MSI log: C:\ProgramData\Microsoft\IntuneManagementExtension\Logs\AdobeAcrobat_Uninstall_<ProductCode>.log
#>

$ErrorActionPreference = 'Stop'

# --- Config ---------------------------------------------------------------
# $true = remove Acrobat Reader as well as Acrobat. $false = keep Reader.
$IncludeReader = $true
$TargetVersionPrefixes = @()   # empty = all versions
$TimeoutSeconds        = 900
$LogDir                = "$env:ProgramData\Microsoft\IntuneManagementExtension\Logs"
$LogFile               = Join-Path $LogDir 'Remediate-AdobeAcrobat.log'

$UninstallKeys = @(
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
)

$ProcessesToStop = @(
    'Acrobat', 'AcroRd32', 'AcroCEF', 'RdrCEF', 'AdobeCollabSync',
    'AcroBroker', 'AcroTray', 'AdobeARM', 'AdobeARMHelper', 'acrocef_low',
    'Acrobat Elements', 'AcrobatNotificationClient', 'AdobeIPCBroker'
)
$ServicesToStop = @('AdobeARMservice', 'AdobeUpdateService')

# MSI codes that count as success. 1605 = product not installed. 3010/1641 = reboot needed/started.
$MsiSuccess = @(0, 1605, 1641, 3010)

# --- Helpers --------------------------------------------------------------
function Write-Log {
    param([string]$Message, [string]$Level = 'INFO')
    $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
    try { Add-Content -Path $LogFile -Value $line -ErrorAction SilentlyContinue } catch {}
    Write-Output $line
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

function Get-TargetEntries {
    @(Get-ItemProperty -Path $UninstallKeys -ErrorAction SilentlyContinue |
        Where-Object { (Test-IsAcrobatEntry $_) -and (Test-TargetVersion $_.DisplayVersion) })
}

function Get-ProductCode {
    param($Entry)
    if ($Entry.PSChildName -match '^\{[0-9A-Fa-f\-]{36}\}$') { return $Entry.PSChildName }
    if ($Entry.UninstallString -match '(\{[0-9A-Fa-f\-]{36}\})' -and $Entry.UninstallString -match 'msiexec') { return $Matches[1] }
    return $null
}

function Stop-AcrobatProcesses {
    foreach ($svc in $ServicesToStop) {
        $s = Get-Service -Name $svc -ErrorAction SilentlyContinue
        if ($s -and $s.Status -ne 'Stopped') {
            try { Stop-Service -Name $svc -Force -ErrorAction Stop; Write-Log "Stopped service $svc" }
            catch { Write-Log "Could not stop service ${svc}: $($_.Exception.Message)" 'WARN' }
        }
    }
    foreach ($p in (Get-Process -Name $ProcessesToStop -ErrorAction SilentlyContinue)) {
        try {
            Stop-Process -Id $p.Id -Force -ErrorAction Stop
            Write-Log "Stopped process $($p.ProcessName) (PID $($p.Id))"
        } catch {
            Write-Log "Could not stop $($p.ProcessName) (PID $($p.Id)): $($_.Exception.Message)" 'WARN'
        }
    }
    Start-Sleep -Seconds 3
}

function Invoke-MsiUninstall {
    param([string]$ProductCode, [string]$Name)
    $msiLog = Join-Path $LogDir "AdobeAcrobat_Uninstall_$($ProductCode.Trim('{}')).log"
    $msiArgs = "/x $ProductCode /qn /norestart REBOOT=ReallySuppress /L*v `"$msiLog`""
    Write-Log "Executing: msiexec.exe $msiArgs"
    $p = Start-Process -FilePath "$env:SystemRoot\System32\msiexec.exe" -ArgumentList $msiArgs -PassThru -WindowStyle Hidden
    if (-not $p.WaitForExit($TimeoutSeconds * 1000)) {
        Write-Log "msiexec did not finish within $TimeoutSeconds seconds for $Name." 'ERROR'
        return -1
    }
    Write-Log "msiexec exit code for ${Name}: $($p.ExitCode)"
    return $p.ExitCode
}

function Invoke-HDCoreUninstall {
    # Acrobat deployed through Creative Cloud registers an HDCore uninstall string, e.g.
    # "...\HDCore\Uninstaller.exe" --uninstall=1 --sapCode=APRO --productVersion=26.1 ...
    param($Entry)
    if ($Entry.UninstallString -notmatch '^\s*"?([^"]+?\.exe)"?\s*(.*)$') { return -1 }
    $exe = $Matches[1]; $exeArgs = $Matches[2]
    if (-not (Test-Path -LiteralPath $exe)) { Write-Log "Uninstaller not found: $exe" 'ERROR'; return -1 }
    if ($exeArgs -notmatch '--deleteUserPreferences') { $exeArgs += ' --deleteUserPreferences=false' }
    Write-Log "Executing: `"$exe`" $exeArgs"
    $p = Start-Process -FilePath $exe -ArgumentList $exeArgs -PassThru -WindowStyle Hidden
    if (-not $p.WaitForExit($TimeoutSeconds * 1000)) {
        Write-Log "HDCore uninstaller did not finish within $TimeoutSeconds seconds." 'ERROR'
        return -1
    }
    Write-Log "HDCore uninstaller exit code: $($p.ExitCode)"
    return $p.ExitCode
}

# --- Main -----------------------------------------------------------------
try {
    Write-Log "==== Remediation start: Adobe Acrobat $(if ($TargetVersionPrefixes.Count) { ($TargetVersionPrefixes -join ', ') + 'x' } else { '(all versions)' }) (running as $([Security.Principal.WindowsIdentity]::GetCurrent().Name)) ===="

    $entries = Get-TargetEntries
    if ($entries.Count -eq 0) {
        Write-Log 'No matching Adobe Acrobat install in the uninstall registry. Nothing to do.'
        exit 0
    }
    foreach ($e in $entries) {
        Write-Log "Found $($e.DisplayName) $($e.DisplayVersion) | Key: $($e.PSChildName) | UninstallString: $($e.UninstallString)"
    }

    Stop-AcrobatProcesses

    $rebootNeeded = $false
    foreach ($e in $entries) {
        $code = Get-ProductCode -Entry $e
        if ($code) {
            $rc = Invoke-MsiUninstall -ProductCode $code -Name $e.DisplayName
            if ($rc -in 1641, 3010) { $rebootNeeded = $true }
            if ($rc -notin $MsiSuccess) { Write-Log "Uninstall of $($e.DisplayName) returned $rc." 'ERROR' }
        }
        elseif ($e.UninstallString -match 'HDCore\\Uninstaller\.exe') {
            [void](Invoke-HDCoreUninstall -Entry $e)
        }
        else {
            Write-Log "No MSI product code or HDCore uninstaller for $($e.DisplayName); skipping." 'ERROR'
        }
    }

    Start-Sleep -Seconds 10

    # Verify
    $remaining = Get-TargetEntries
    if ($remaining.Count -gt 0) {
        $list = ($remaining | ForEach-Object { "$($_.DisplayName) $($_.DisplayVersion)" }) -join '; '
        Write-Log "Still installed after uninstall: $list" 'ERROR'
        Write-Log "See MSI logs in $LogDir (AdobeAcrobat_Uninstall_*.log)." 'ERROR'
        exit 1
    }

    if ($rebootNeeded) { Write-Log 'Uninstall complete. A reboot is required to finish removing files.' 'WARN' }
    Write-Log 'Adobe Acrobat uninstalled successfully.'
    exit 0
}
catch {
    Write-Log "Unhandled error: $($_.Exception.Message)" 'ERROR'
    exit 1
}
