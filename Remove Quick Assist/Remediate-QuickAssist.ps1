<#
.SYNOPSIS
    Intune Remediation - REMEDIATION script for Quick Assist.
.DESCRIPTION
    Removes Quick Assist in every form it can exist on Windows 10/11:
      1. Stops any running Quick Assist session
      2. Removes the Store/MSIX app for all users
      3. Removes the provisioned package so new profiles don't get it
      4. Removes the legacy inbox Windows capability (older Win10/Win11 builds)
    Log: C:\ProgramData\Microsoft\IntuneManagementExtension\Logs\Remediate-QuickAssist.log
    (collected automatically by "Collect diagnostics" in Intune)
.NOTES
    Run as SYSTEM, 64-bit PowerShell = Yes.
#>

$PackageName    = 'MicrosoftCorporationII.QuickAssist'
$CapabilityName = 'App.Support.QuickAssist*'
$LogFile        = "$env:ProgramData\Microsoft\IntuneManagementExtension\Logs\Remediate-QuickAssist.log"
$Errors         = 0

function Write-Log ([string]$Message) {
    $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $Message"
    Add-Content -Path $LogFile -Value $line -ErrorAction SilentlyContinue
}

Write-Log '===== Quick Assist removal started ====='

# 1. Stop running Quick Assist processes (file locks block removal)
Get-Process -Name 'QuickAssist' -ErrorAction SilentlyContinue | ForEach-Object {
    try   { $_ | Stop-Process -Force -ErrorAction Stop; Write-Log "Stopped process PID $($_.Id)" }
    catch { Write-Log "WARN: could not stop PID $($_.Id): $($_.Exception.Message)" }
}

# 2. Remove Store app for all users
$appx = Get-AppxPackage -AllUsers -Name $PackageName -ErrorAction SilentlyContinue
foreach ($pkg in $appx) {
    try {
        Remove-AppxPackage -Package $pkg.PackageFullName -AllUsers -ErrorAction Stop
        Write-Log "Removed AppX: $($pkg.PackageFullName)"
    }
    catch {
        Write-Log "ERROR removing AppX $($pkg.PackageFullName): $($_.Exception.Message)"
        $Errors++
    }
}

# 3. Remove provisioned package
$prov = Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName -eq $PackageName }
foreach ($p in $prov) {
    try {
        Remove-AppxProvisionedPackage -Online -PackageName $p.PackageName -AllUsers -ErrorAction Stop | Out-Null
        Write-Log "Removed provisioned package: $($p.PackageName)"
    }
    catch {
        Write-Log "ERROR removing provisioned package $($p.PackageName): $($_.Exception.Message)"
        $Errors++
    }
}

# 4. Remove legacy Windows capability
$cap = Get-WindowsCapability -Online -Name $CapabilityName -ErrorAction SilentlyContinue |
       Where-Object { $_.State -eq 'Installed' }
foreach ($c in $cap) {
    try {
        Remove-WindowsCapability -Online -Name $c.Name -ErrorAction Stop | Out-Null
        Write-Log "Removed capability: $($c.Name)"
    }
    catch {
        Write-Log "ERROR removing capability $($c.Name): $($_.Exception.Message)"
        $Errors++
    }
}

Write-Log "===== Finished with $Errors error(s) ====="

if ($Errors -gt 0) {
    Write-Output "Quick Assist removal finished with $Errors error(s) - see $LogFile"
    exit 1
}

Write-Output 'Quick Assist removed'
exit 0
