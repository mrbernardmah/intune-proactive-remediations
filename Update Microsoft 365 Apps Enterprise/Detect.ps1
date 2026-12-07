<#
.SYNOPSIS
    Intune Remediation - DETECTION
    Checks whether "Microsoft 365 Apps for enterprise - en-us" (O365ProPlusRetail, Click-to-Run)
    is on the latest build for the update channel the device is assigned to.

.NOTES
    Exit 0 = compliant (up to date, or M365 Apps not installed / can't evaluate)
    Exit 1 = non-compliant (older than latest build for its channel) -> remediation runs

    Intune settings:
      Run this script using the logged-on credentials : No  (SYSTEM)
      Enforce script signature check                  : No  (unless you sign it)
      Run script in 64-bit PowerShell                 : Yes
#>

$ErrorActionPreference = 'Stop'

# ----------------------------- Settings -----------------------------
$ProductId      = 'O365ProPlusRetail'   # Microsoft 365 Apps for enterprise
$Culture        = 'en-us'               # Set to $null to ignore language
$ReleaseFeedUrl = 'https://clients.config.office.net/releases/v1.0/OfficeReleases'
$LogFile        = "$env:ProgramData\Microsoft\IntuneManagementExtension\Logs\M365Apps-ForceUpdate-Detect.log"
# --------------------------------------------------------------------

function Write-Log {
    param([string]$Message)
    $line = "{0}  {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
    try { Add-Content -Path $LogFile -Value $line -ErrorAction SilentlyContinue } catch {}
}

# Click-to-Run CDN channel GUID -> channelId used by the OfficeReleases feed
$ChannelMap = @{
    '492350f6-3a01-4f97-b9c0-c7c6ddf67d60' = 'Current'
    '64256afe-f5d9-4f86-8936-8840a6a4f5be' = 'CurrentPreview'
    '5440fd1f-7ecb-4221-8110-145efaa6372f' = 'BetaChannel'
    '55336b82-a18d-4dd6-b5f6-9e5095c314a6' = 'MonthlyEnterprise'
    '7ffbc6bf-bc32-4f92-8982-f9dd17fd3114' = 'SemiAnnual'
    'b8f9b850-328d-4355-9145-c59439a0c4cf' = 'SemiAnnualPreview'
}

# Friendly policy names (UpdateBranch / ODT channel names) -> channelId
$PolicyMap = @{
    'Current'                  = 'Current'
    'FirstReleaseCurrent'      = 'CurrentPreview'
    'CurrentPreview'           = 'CurrentPreview'
    'InsiderFast'              = 'BetaChannel'
    'BetaChannel'              = 'BetaChannel'
    'MonthlyEnterprise'        = 'MonthlyEnterprise'
    'Deferred'                 = 'SemiAnnual'
    'SemiAnnual'               = 'SemiAnnual'
    'FirstReleaseDeferred'     = 'SemiAnnualPreview'
    'SemiAnnualPreview'        = 'SemiAnnualPreview'
}

function Get-OfficeChannel {
    # 1. Group Policy / Intune policy channel wins
    $pol = Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\office\16.0\common\officeupdate' -ErrorAction SilentlyContinue
    if ($pol.UpdateBranch -and $PolicyMap.ContainsKey($pol.UpdateBranch)) { return $PolicyMap[$pol.UpdateBranch] }

    # 2. Click-to-Run configuration (UpdateChannel, then CDNBaseUrl)
    $cfg = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Office\ClickToRun\Configuration' -ErrorAction SilentlyContinue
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
    $feed = Invoke-RestMethod -Uri $ReleaseFeedUrl -UseBasicParsing -TimeoutSec 60
    $entry = $feed | Where-Object { $_.channelId -eq $ChannelId } | Select-Object -First 1
    if (-not $entry) { throw "Channel '$ChannelId' not found in release feed." }

    # Feed gives latestVersion (e.g. "16.0.20527.20194"); fall back to the highest officeVersions build
    $candidates = @()
    if ($entry.latestVersion) { $candidates += [version]$entry.latestVersion }
    $candidates += $entry.officeVersions |
        Where-Object { $_.legacyVersion -or $_.buildVersion } |
        ForEach-Object { if ($_.legacyVersion) { [version]$_.legacyVersion } else { [version]("16.0." + $_.buildVersion) } }

    $latest = $candidates | Sort-Object -Descending | Select-Object -First 1
    if (-not $latest) { throw "No builds listed for channel '$ChannelId'." }
    return $latest
}

try {
    $cfg = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Office\ClickToRun\Configuration' -ErrorAction SilentlyContinue

    if (-not $cfg -or $cfg.ProductReleaseIds -notmatch $ProductId) {
        Write-Output "Microsoft 365 Apps ($ProductId) not installed - nothing to do."
        Write-Log    "Not installed - compliant."
        exit 0
    }
    if ($Culture -and $cfg.ClientCulture -and $cfg.ClientCulture -ne $Culture) {
        Write-Output "Installed culture is $($cfg.ClientCulture), not $Culture - skipping."
        Write-Log    "Culture $($cfg.ClientCulture) out of scope - compliant."
        exit 0
    }

    $installed = [version]$cfg.VersionToReport
    $channel   = Get-OfficeChannel
    if (-not $channel) {
        Write-Output "Installed $installed - could not determine update channel (LTSC/custom source?). Skipping."
        Write-Log    "Unknown channel - compliant (not evaluated)."
        exit 0
    }

    $latest = Get-LatestBuild -ChannelId $channel

    if ($installed -lt $latest) {
        Write-Output "OUTDATED: $installed on $channel. Latest is $latest."
        Write-Log    "Non-compliant: installed $installed, latest $latest ($channel)."
        exit 1
    }

    Write-Output "UP TO DATE: $installed on $channel (latest $latest)."
    Write-Log    "Compliant: installed $installed, latest $latest ($channel)."
    exit 0
}
catch {
    # Fail safe: don't force-close Office apps if we can't confirm an update is needed
    Write-Output "Detection error: $($_.Exception.Message)"
    Write-Log    "ERROR: $($_.Exception.Message)"
    exit 0
}