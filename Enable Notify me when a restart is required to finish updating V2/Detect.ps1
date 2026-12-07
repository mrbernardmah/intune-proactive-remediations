# Intune Remediations - detection
# Exit 0 = compliant (no remediation), exit 1 = run remediation.
# NOTE: RestartNotificationsAllowed2 is the undocumented value behind the user-controlled
# "Notify me when a restart is required to finish updating" toggle. Microsoft states IT
# can't configure this setting, so treat this as best-effort and expect Windows or the
# user to be able to change it back.

$path = 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings'
$name = 'RestartNotificationsAllowed2'

try {
    $value = (Get-ItemProperty -Path $path -Name $name -ErrorAction Stop).$name
    if ($value -eq 1) {
        Write-Output "Compliant: $name = 1"
        exit 0
    }
    Write-Output "Not compliant: $name = $value"
    exit 1
}
catch {
    Write-Output "Not compliant: $name not present"
    exit 1
}