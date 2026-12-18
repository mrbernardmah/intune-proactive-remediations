<#
.SYNOPSIS
    Remediation script - uninstall Adobe Creative Cloud desktop app 6.11.0.478.6

.DESCRIPTION
    Intune Remediations remediation script. Runs in SYSTEM context (64-bit PowerShell).
    1. Locates the Creative Cloud uninstall entry for the target version
    2. Warns if other Creative Cloud apps are still installed (these block removal)
    3. Stops Creative Cloud processes
    4. Runs "Creative Cloud Uninstaller.exe -uninstall=1" silently
    5. Re-checks and returns 0 on success, 1 on failure

    Log: C:\ProgramData\Microsoft\IntuneManagementExtension\Logs\Remediate-AdobeCreativeCloud.log
#>

$ErrorActionPreference = 'Stop'

# --- Config ---------------------------------------------------------------
$AppName        = 'Adobe Creative Cloud'
$TargetVersion  = '6.11.0.478'
$TimeoutSeconds = 900
$LogFile        = "$env:ProgramData\Microsoft\IntuneManagementExtension\Logs\Remediate-AdobeCreativeCloud.log"

$UninstallKeys = @(
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
)

$UninstallerCandidates = @(
    "$env:ProgramFiles\Adobe\Adobe Creative Cloud\Utils\Creative Cloud Uninstaller.exe",
    "${env:ProgramFiles(x86)}\Adobe\Adobe Creative Cloud\Utils\Creative Cloud Uninstaller.exe"
)

$ProcessesToStop = @(
    'Creative Cloud', 'Creative Cloud Helper', 'CCXProcess', 'CCLibrary',
    'Adobe Desktop Service', 'AdobeIPCBroker', 'AdobeNotificationClient',
    'CoreSync', 'AdobeUpdateService', 'Adobe Crash Processor', 'node'
)

# --- Helpers --------------------------------------------------------------
function Write-Log {
    param([string]$Message, [string]$Level = 'INFO')
    $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
    try { Add-Content -Path $LogFile -Value $line -ErrorAction SilentlyContinue } catch {}
    Write-Output $line
}

function Get-TargetEntry {
    Get-ItemProperty -Path $UninstallKeys -ErrorAction SilentlyContinue |
        Where-Object {
            $_.DisplayName -eq $AppName -and
            $_.DisplayVersion -and
            ($_.DisplayVersion -eq $TargetVersion -or $_.DisplayVersion -like "$TargetVersion.*")
        } | Select-Object -First 1
}

function Get-OtherCCApps {
    # Creative Cloud apps (Photoshop, Acrobat via HDCore, etc.) are uninstalled through HDCore.
    # The CC desktop app refuses to uninstall while any of them remain.
    Get-ItemProperty -Path $UninstallKeys -ErrorAction SilentlyContinue |
        Where-Object {
            $_.UninstallString -match 'HDCore\\Uninstaller\.exe' -and
            $_.UninstallString -notmatch 'sapCode=(COSY|KASU|CCXP|CCLB)'   # CC's own support components
        }
}

function Resolve-Uninstaller {
    param($Entry)
    # Prefer the path in the registry UninstallString
    if ($Entry.UninstallString -match '^\s*"?([^"]+?\.exe)"?') {
        $path = $Matches[1]
        if (Test-Path -LiteralPath $path) { return $path }
    }
    foreach ($p in $UninstallerCandidates) {
        if (Test-Path -LiteralPath $p) { return $p }
    }
    return $null
}

# --- Main -----------------------------------------------------------------
try {
    Write-Log "==== Remediation start: $AppName $TargetVersion (running as $([Security.Principal.WindowsIdentity]::GetCurrent().Name)) ===="

    $entry = Get-TargetEntry
    if (-not $entry) {
        Write-Log "$AppName $TargetVersion not found in uninstall registry. Nothing to do."
        exit 0
    }
    Write-Log "Found $($entry.DisplayName) $($entry.DisplayVersion) | UninstallString: $($entry.UninstallString)"

    $otherApps = @(Get-OtherCCApps)
    if ($otherApps.Count -gt 0) {
        $names = ($otherApps | ForEach-Object { "$($_.DisplayName) $($_.DisplayVersion)" }) -join '; '
        Write-Log "Other Creative Cloud apps are installed and will block removal of the desktop app: $names" 'WARN'
    }

    $uninstaller = Resolve-Uninstaller -Entry $entry
    if (-not $uninstaller) {
        Write-Log 'Creative Cloud Uninstaller.exe not found.' 'ERROR'
        exit 1
    }
    Write-Log "Uninstaller: $uninstaller"

    # Stop running Creative Cloud processes (all sessions)
    foreach ($name in $ProcessesToStop) {
        $procs = Get-Process -Name $name -ErrorAction SilentlyContinue
        if ($name -eq 'node') {
            # Only kill node.exe instances that belong to Adobe
            $procs = $procs | Where-Object { $_.Path -like '*\Adobe\*' }
        }
        foreach ($p in $procs) {
            try {
                Stop-Process -Id $p.Id -Force -ErrorAction Stop
                Write-Log "Stopped process $($p.ProcessName) (PID $($p.Id))"
            } catch {
                Write-Log "Could not stop $($p.ProcessName) (PID $($p.Id)): $($_.Exception.Message)" 'WARN'
            }
        }
    }
    Start-Sleep -Seconds 3

    # Run silent uninstall
    Write-Log "Executing: `"$uninstaller`" -uninstall=1"
    $proc = Start-Process -FilePath $uninstaller -ArgumentList '-uninstall=1' -PassThru -WindowStyle Hidden
    if (-not $proc.WaitForExit($TimeoutSeconds * 1000)) {
        Write-Log "Uninstaller did not finish within $TimeoutSeconds seconds. Killing it." 'ERROR'
        try { $proc.Kill() } catch {}
        exit 1
    }
    $exitCode = $proc.ExitCode
    Write-Log "Uninstaller exit code: $exitCode"

    Start-Sleep -Seconds 10

    # Verify
    if (Get-TargetEntry) {
        Write-Log "$AppName $TargetVersion is still registered after uninstall (exit code $exitCode)." 'ERROR'
        if ($otherApps.Count -gt 0) {
            Write-Log 'Likely cause: other Creative Cloud apps are still installed. Remove them first.' 'ERROR'
        }
        exit 1
    }

    Write-Log "$AppName $TargetVersion uninstalled successfully."
    exit 0
}
catch {
    Write-Log "Unhandled error: $($_.Exception.Message)" 'ERROR'
    exit 1
}
