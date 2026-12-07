<#
.SYNOPSIS
    Intune Remediation - REMEDIATION: force restart after a grace period.

.DESCRIPTION
    Schedules a forced restart with shutdown.exe. Logged-on users see a
    Windows restart warning showing $UserMessage and the countdown. Open apps
    are closed without saving when the timer runs out (/f).

    If a restart is already scheduled (shutdown.exe exit code 1190), the
    script leaves it in place and reports success.

    Logs to: C:\ProgramData\Microsoft\IntuneManagementExtension\Logs\ForceRestart-Uptime.log
    (collected automatically by Intune "Collect diagnostics").

    Run as: SYSTEM | 64-bit PowerShell: Yes
#>

# ---- Settings ---------------------------------------------------------------
$GracePeriodMinutes = 60      # Time before the forced restart
$UserMessage = "Your device has not restarted in over 14 days. To keep it secure and up to date, it will restart automatically in $GracePeriodMinutes minutes. Please save your work now."
# -----------------------------------------------------------------------------

$LogFile = Join-Path $env:ProgramData 'Microsoft\IntuneManagementExtension\Logs\ForceRestart-Uptime.log'

function Write-Log {
    param([string]$Message)
    $line = "{0}  {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
    try { Add-Content -Path $LogFile -Value $line -ErrorAction Stop } catch { }
    Write-Output $Message
}

try {
    $os         = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
    $uptimeDays = [math]::Round(((Get-Date) - $os.LastBootUpTime).TotalDays, 2)
    Write-Log "Uptime is $uptimeDays days. Scheduling forced restart in $GracePeriodMinutes minutes."

    # shutdown.exe limits the comment to 512 characters
    if ($UserMessage.Length -gt 512) { $UserMessage = $UserMessage.Substring(0, 512) }

    $seconds = [int]($GracePeriodMinutes * 60)

    # /r restart, /f force-close apps, /t delay, /d p:4:1 = planned (Application: Maintenance)
    & "$env:SystemRoot\System32\shutdown.exe" /r /f /t $seconds /d p:4:1 /c "$UserMessage"
    $exitCode = $LASTEXITCODE

    switch ($exitCode) {
        0 {
            Write-Log "Restart scheduled for $((Get-Date).AddSeconds($seconds).ToString('yyyy-MM-dd HH:mm'))."
            exit 0
        }
        1190 {
            Write-Log "A restart is already scheduled on this device. Leaving it in place."
            exit 0
        }
        default {
            Write-Log "shutdown.exe failed with exit code $exitCode."
            exit 1
        }
    }
}
catch {
    Write-Log "Remediation error: $($_.Exception.Message)"
    exit 1
}