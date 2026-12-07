# Intune Remediations - remediation
# Sets the value behind "Notify me when a restart is required to finish updating" to On.
# If the toggle is greyed out by legacy restart-notification policies, clear those
# policies first (see the Windows Update Ring Advisor's Graph PATCH); this script
# won't unlock the toggle on its own.

try { Stop-Transcript | Out-Null } catch {}
$logFile = Join-Path $env:ProgramData 'Microsoft\IntuneManagementExtension\Logs\Remediate-RebootNotification.log'
Start-Transcript -Append -Path $logFile | Out-Null

$exitCode = 1
$path = 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings'
$name = 'RestartNotificationsAllowed2'

try {
    if (-not (Test-Path $path)) {
        New-Item -Path $path -Force | Out-Null
        Write-Output "Created $path"
    }

    # Write explicitly as REG_DWORD so the type is never inferred.
    New-ItemProperty -Path $path -Name $name -PropertyType DWord -Value 1 -Force | Out-Null

    $value = (Get-ItemProperty -Path $path -Name $name -ErrorAction Stop).$name
    if ($value -eq 1) {
        Write-Output "Set $path\$name = 1 (REG_DWORD)"
        $exitCode = 0
    } else {
        Write-Output "Value after write is '$value'"
    }

    # Report legacy restart-notification policies that commonly lock the toggle.
    $pol = 'HKLM:\SOFTWARE\Microsoft\PolicyManager\current\device\Update'
    $legacy = 'ScheduleRestartWarning','ScheduleImminentRestartWarning','AutoRestartRequiredNotificationDismissal',
              'AutoRestartNotificationSchedule','SetAutoRestartNotificationDisable',
              'EngagedRestartDeadline','EngagedRestartSnoozeSchedule','EngagedRestartTransitionSchedule'
    if (Test-Path $pol) {
        $props = Get-ItemProperty -Path $pol
        $found = $legacy | Where-Object { $null -ne $props.$_ }
        if ($found) { Write-Output ("Legacy restart policies still applied: " + ($found -join ', ')) }
    }
}
catch {
    Write-Output "Error: $_"
}
finally {
    try { Stop-Transcript | Out-Null } catch {}
    exit $exitCode
}