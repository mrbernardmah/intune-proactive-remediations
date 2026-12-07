<#
.SYNOPSIS
    Intune Remediation - REMEDIATION
    Forces "Microsoft 365 Apps for enterprise - en-us" (Click-to-Run) to update to the
    latest build for its current update channel.

.NOTES
    Runs as SYSTEM, 64-bit PowerShell.
    Exit 0 = update applied (or triggered and staged), Exit 1 = failed.

    WARNING: with $ForceAppShutdown = $true, open Office apps (Outlook, Teams add-ins,
    Word, Excel...) are closed WITHOUT prompting. Unsaved work may be lost.
    Schedule the remediation outside business hours, or set it to $false - the update
    then stages and applies the next time the user closes their Office apps.
#>

$ErrorActionPreference = 'Stop'

# ----------------------------- Settings -----------------------------
$ForceAppShutdown = $true      # $false = don't close running apps; update applies when apps are closed
$ClearVersionPins = $true      # Remove local UpdateToVersion/UpdateTargetVersion pins left by old ODT/scripts
$WaitMinutes      = 40         # How long to wait for the new build (Intune remediation timeout is 60 min)
$ReleaseFeedUrl   = 'https://clients.config.office.net/releases/v1.0/OfficeReleases'
$LogFile          = "$env:ProgramData\Microsoft\IntuneManagementExtension\Logs\M365Apps-ForceUpdate-Remediate.log"
# --------------------------------------------------------------------

function Write-Log {
    param([string]$Message)
    $line = "{0}  {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
    Write-Output $Message
    try { Add-Content -Path $LogFile -Value $line -ErrorAction SilentlyContinue } catch {}
}

$ChannelMap = @{
    '492350f6-3a01-4f97-b9c0-c7c6ddf67d60' = 'Current'
    '64256afe-f5d9-4f86-8936-8840a6a4f5be' = 'CurrentPreview'
    '5440fd1f-7ecb-4221-8110-145efaa6372f' = 'BetaChannel'
    '55336b82-a18d-4dd6-b5f6-9e5095c314a6' = 'MonthlyEnterprise'
    '7ffbc6bf-bc32-4f92-8982-f9dd17fd3114' = 'SemiAnnual'
    'b8f9b850-328d-4355-9145-c59439a0c4cf' = 'SemiAnnualPreview'
}
$PolicyMap = @{
    'Current' = 'Current'; 'FirstReleaseCurrent' = 'CurrentPreview'; 'CurrentPreview' = 'CurrentPreview'
    'InsiderFast' = 'BetaChannel'; 'BetaChannel' = 'BetaChannel'; 'MonthlyEnterprise' = 'MonthlyEnterprise'
    'Deferred' = 'SemiAnnual'; 'SemiAnnual' = 'SemiAnnual'
    'FirstReleaseDeferred' = 'SemiAnnualPreview'; 'SemiAnnualPreview' = 'SemiAnnualPreview'
}

$C2RKey    = 'HKLM:\SOFTWARE\Microsoft\Office\ClickToRun\Configuration'
$PolicyKey = 'HKLM:\SOFTWARE\Policies\Microsoft\office\16.0\common\officeupdate'

function Get-OfficeChannel {
    $pol = Get-ItemProperty $PolicyKey -ErrorAction SilentlyContinue
    if ($pol.UpdateBranch -and $PolicyMap.ContainsKey($pol.UpdateBranch)) { return $PolicyMap[$pol.UpdateBranch] }
    $cfg = Get-ItemProperty $C2RKey -ErrorAction SilentlyContinue
    foreach ($url in @($cfg.UpdateChannel, $cfg.CDNBaseUrl)) {
        if ($url -match '([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})') {
            $guid = $Matches[1].ToLower()
            if ($ChannelMap.ContainsKey($guid)) { return $ChannelMap[$guid] }
        }
    }
    return $null
}

function Get-LatestBuild {
    param([string]$ChannelId)
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $feed  = Invoke-RestMethod -Uri $ReleaseFeedUrl -UseBasicParsing -TimeoutSec 60
    $entry = $feed | Where-Object { $_.channelId -eq $ChannelId } | Select-Object -First 1
    if (-not $entry) { return $null }
    $candidates = @()
    if ($entry.latestVersion) { $candidates += [version]$entry.latestVersion }
    $candidates += $entry.officeVersions |
        Where-Object { $_.legacyVersion -or $_.buildVersion } |
        ForEach-Object { if ($_.legacyVersion) { [version]$_.legacyVersion } else { [version]("16.0." + $_.buildVersion) } }
    $candidates | Sort-Object -Descending | Select-Object -First 1
}

try {
    Write-Log "===== M365 Apps force update started ====="

    $c2rClient = Join-Path $env:CommonProgramFiles 'Microsoft Shared\ClickToRun\OfficeC2RClient.exe'
    if (-not (Test-Path $c2rClient)) {
        $c2rClient = Join-Path ${env:CommonProgramFiles(x86)} 'Microsoft Shared\ClickToRun\OfficeC2RClient.exe'
    }
    if (-not (Test-Path $c2rClient)) { Write-Log "OfficeC2RClient.exe not found."; exit 1 }

    $cfg       = Get-ItemProperty $C2RKey
    $installed = [version]$cfg.VersionToReport
    $channel   = Get-OfficeChannel
    $latest    = if ($channel) { Get-LatestBuild -ChannelId $channel } else { $null }
    Write-Log "Installed: $installed | Channel: $channel | Latest: $latest"

    if ($latest -and $installed -ge $latest) { Write-Log "Already on latest build."; exit 0 }

    # Warn about policy pins that will block/limit the update (we don't override policy)
    $pol = Get-ItemProperty $PolicyKey -ErrorAction SilentlyContinue
    if ($pol.UpdateTargetVersion) { Write-Log "WARNING: policy UpdateTargetVersion=$($pol.UpdateTargetVersion) is pinning Office." }
    if ($pol.EnableAutomaticUpdates -eq 0) { Write-Log "NOTE: automatic updates disabled by policy - forcing update anyway." }

    # Clear stale local pins (from old ODT runs / previous scripts)
    if ($ClearVersionPins) {
        foreach ($name in 'UpdateToVersion', 'UpdateTargetVersion') {
            if ($null -ne $cfg.$name) {
                Remove-ItemProperty -Path $C2RKey -Name $name -ErrorAction SilentlyContinue
                Write-Log "Removed local pin $name=$($cfg.$name)"
            }
        }
        $updKey = 'HKLM:\SOFTWARE\Microsoft\Office\ClickToRun\Updates'
        if (Get-ItemProperty $updKey -Name UpdateToVersion -ErrorAction SilentlyContinue) {
            Remove-ItemProperty -Path $updKey -Name UpdateToVersion -ErrorAction SilentlyContinue
            Write-Log "Removed Updates\UpdateToVersion"
        }
    }

    # Build OfficeC2RClient arguments
    $c2rArgs = @(
        '/update', 'user',
        'displaylevel=false',
        'updatepromptuser=false',
        ("forceappshutdown={0}" -f $ForceAppShutdown.ToString().ToLower())
    )
    if ($latest) { $c2rArgs += "updatetoversion=$latest" }   # explicit target = latest for channel

    Write-Log "Running: `"$c2rClient`" $($c2rArgs -join ' ')"
    Start-Process -FilePath $c2rClient -ArgumentList $c2rArgs -WindowStyle Hidden | Out-Null

    # OfficeC2RClient is fire-and-forget - poll VersionToReport until it changes or we time out
    $deadline = (Get-Date).AddMinutes($WaitMinutes)
    do {
        Start-Sleep -Seconds 30
        $now = [version](Get-ItemProperty $C2RKey).VersionToReport
        if ($latest -and $now -ge $latest) {
            Write-Log "SUCCESS: updated $installed -> $now"
            exit 0
        }
        if (-not $latest -and $now -gt $installed) {
            Write-Log "SUCCESS: updated $installed -> $now (latest unknown)"
            exit 0
        }
    } while ((Get-Date) -lt $deadline)

    $running = Get-Process -Name OfficeClickToRun, OfficeC2RClient -ErrorAction SilentlyContinue
    if (-not $ForceAppShutdown) {
        Write-Log "Update triggered and staged. It applies once the user closes Office apps. Current: $now"
        exit 0
    }
    if ($running) {
        Write-Log "Update still in progress after $WaitMinutes min (current $now). Detection will re-check next cycle."
        exit 0
    }
    Write-Log "FAILED: version still $now after $WaitMinutes min. See C:\Windows\Temp\<MACHINE>-*.log (C2R logs)."
    exit 1
}
catch {
    Write-Log "ERROR: $($_.Exception.Message)"
    exit 1
}