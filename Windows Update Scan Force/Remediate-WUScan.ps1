<#
.SYNOPSIS
    Intune Remediation - REMEDIATION
    Makes sure the Windows Update services are running, then forces an Update
    Orchestrator scan so the device picks up the expedited update offer.

.NOTES
    Run as: SYSTEM | 64-bit PowerShell: Yes
    Doesn't change any update policy, pause or deferral settings; it only reports them.
#>

$log = New-Object System.Collections.Generic.List[string]
function Add-Log($m) { $log.Add($m) }

function Get-LastScanUtc {
    try {
        $d = (New-Object -ComObject 'Microsoft.Update.AutoUpdate').Results.LastSearchSuccessDate
        if ($d -and $d.Year -ge 2000) { return $d }
    } catch { }
    return $null
}

try {
    $before = Get-LastScanUtc

    # 1. Services Windows Update needs (start only; startup type left as-is,
    #    except wuauserv/UsoSvc if someone set them to Disabled)
    foreach ($svcName in 'wuauserv', 'UsoSvc', 'BITS', 'CryptSvc') {
        $svc = Get-Service -Name $svcName -ErrorAction SilentlyContinue
        if (-not $svc) { Add-Log "$svcName missing"; continue }

        if ($svc.StartType -eq 'Disabled' -and $svcName -in 'wuauserv', 'UsoSvc') {
            Set-Service -Name $svcName -StartupType Manual
            Add-Log "$svcName was Disabled -> Manual"
        }
        if ($svc.Status -ne 'Running') {
            try { Start-Service -Name $svcName -ErrorAction Stop; Add-Log "$svcName started" }
            catch { Add-Log "$svcName start failed: $($_.Exception.Message)" }
        }
    }

    # 2. Flag things that will block the expedite (report only)
    $ux = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings' -ErrorAction SilentlyContinue
    if ($ux.PauseQualityUpdatesStartTime -or $ux.PauseUpdatesExpiryTime) { Add-Log 'WARN: updates paused' }

    $wuPol = Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate' -ErrorAction SilentlyContinue
    if ($wuPol.WUServer) { Add-Log "WARN: WSUS configured ($($wuPol.WUServer))" }

    if (-not (Get-Service -Name 'uhssvc' -ErrorAction SilentlyContinue)) {
        Add-Log 'WARN: Microsoft Update Health Tools (uhssvc) not installed'
    }

    # 3. Trigger the scan via the Update Orchestrator
    $uso = Join-Path $env:SystemRoot 'System32\UsoClient.exe'
    if (Test-Path $uso) {
        Start-Process -FilePath $uso -ArgumentList 'StartInteractiveScan' -WindowStyle Hidden
        Add-Log 'UsoClient StartInteractiveScan sent'
    }

    # Belt and braces: kick the built-in scheduled scan task too
    try {
        Start-ScheduledTask -TaskPath '\Microsoft\Windows\UpdateOrchestrator\' -TaskName 'Schedule Scan' -ErrorAction Stop
        Add-Log 'Schedule Scan task started'
    } catch {
        Add-Log "Schedule Scan task not started: $($_.Exception.Message)"
    }

    # 4. Wait up to 3 minutes for the scan to complete
    $after = $null
    $deadline = (Get-Date).AddMinutes(3)
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 15
        $after = Get-LastScanUtc
        if ($after -and (-not $before -or $after -gt $before)) { break }
    }

    if ($after -and (-not $before -or $after -gt $before)) {
        Add-Log "Scan completed $($after.ToString('yyyy-MM-dd HH:mm')) UTC"
        Write-Output ($log -join ' | ')
        exit 0
    }

    Add-Log 'Scan triggered but not finished within 3 min (may still complete)'
    Write-Output ($log -join ' | ')
    exit 0
}
catch {
    Add-Log "Remediation error: $($_.Exception.Message)"
    Write-Output ($log -join ' | ')
    exit 1
}
