<#
.SYNOPSIS
    Intune Remediation - REMEDIATION script that completely removes Tenable Nessus Agent
    (and, optionally, the Tenable Nessus scanner).

.DESCRIPTION
    Targets these exact Add/Remove Programs names (publisher "Tenable, Inc."):
      - Nessus Agent (x64)      (10.x and 11.x)
      - Tenable Agent (x64)
      - Tenable Nessus (x64)    (scanner - controlled by $IncludeNessusScanner)

    Steps:
      1. Unlink the agent from Tenable (best effort, time-limited).
      2. Stop services (time-limited) and kill Nessus processes.
      3. Uninstall each registered product, newest version first, with msiexec /x.
      4. Stale registrations (e.g. a 10.9 entry left behind by an upgrade to 11.x) whose
         uninstall fails once the real install is gone are cleaned out of the registry.
      5. Forced cleanup when the MSI can't uninstall itself (cached MSI missing, 1612 etc.).
      6. Removes services, Run entries, Tenable registry keys and leftover folders.
      7. Verifies nothing remains. Exit 1 if anything does, so Intune retries next run.

    Intune output: the script prints ONE summary line (Intune keeps only the start of
    the output). Full detail is in:
      C:\ProgramData\Microsoft\IntuneManagementExtension\Logs\Remediate-NessusAgent.log
      C:\ProgramData\Microsoft\IntuneManagementExtension\Logs\NessusUninstall-<code>.log  (msiexec)

    Intune settings:
      Run this script using the logged-on credentials : No  (runs as SYSTEM)
      Run script in 64-bit PowerShell                 : Yes
#>

# ---------------- Settings (keep $IncludeNessusScanner in sync with detection) ----------------
$IncludeNessusScanner  = $true   # Also remove "Tenable Nessus (x64)" (the scanner, not the agent)
$UnlinkFirst           = $true   # Run "nessuscli agent unlink" before uninstalling
$ForceCleanupOnFailure = $true   # Strip leftovers when the MSI can't uninstall itself
$UnlinkTimeoutSec      = 60
$ServiceStopTimeoutSec = 60
$MsiTimeoutSec         = 600
# ----------------------------------------------------------------------------------------------

$ErrorActionPreference = 'Stop'

$TargetNames    = @('Nessus Agent (x64)', 'Nessus Agent', 'Tenable Agent (x64)', 'Tenable Agent')
$TargetSvcs     = @('Tenable Nessus Agent', 'Tenable Agent')
$TargetFolders  = @(
    "$env:ProgramFiles\Tenable\Nessus Agent",
    "$env:ProgramFiles\Tenable\Tenable Agent",
    "$env:ProgramData\Tenable\Nessus Agent",
    "$env:ProgramData\Tenable\Tenable Agent"
)
$TargetRegKeys  = @('HKLM:\SOFTWARE\Tenable\Nessus Agent', 'HKLM:\SOFTWARE\Tenable\Tenable Agent')
$BinaryFolders  = @("$env:ProgramFiles\Tenable\Nessus Agent", "$env:ProgramFiles\Tenable\Tenable Agent")

if ($IncludeNessusScanner) {
    $TargetNames   += @('Tenable Nessus (x64)', 'Tenable Nessus')
    $TargetSvcs    += @('Tenable Nessus')
    $TargetFolders += @("$env:ProgramFiles\Tenable\Nessus", "$env:ProgramData\Tenable\Nessus")
    $TargetRegKeys += @('HKLM:\SOFTWARE\Tenable\Nessus')
    $BinaryFolders += @("$env:ProgramFiles\Tenable\Nessus")
}

$ProcessNames = @('nessusd', 'nessus-service', 'nessuscli', 'nessus-agent-module', 'NessusAgentTray', 'nessustray')

$UninstallKeys = @(
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
)

$SuccessCodes   = @(0, 3010, 1641)
# MSI exit codes meaning "the MSI itself can't remove this" -> forced cleanup is appropriate
$ForceableCodes = @(1605, 1612, 1614, 1619, 1620, 1636)

$sysDir  = if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) { 'Sysnative' } else { 'System32' }
$MsiExec = Join-Path $env:SystemRoot "$sysDir\msiexec.exe"
$ScExe   = Join-Path $env:SystemRoot "$sysDir\sc.exe"

$LogDir  = "$env:ProgramData\Microsoft\IntuneManagementExtension\Logs"
$LogFile = Join-Path $LogDir 'Remediate-NessusAgent.log'
if (-not (Test-Path $LogDir)) { New-Item -Path $LogDir -ItemType Directory -Force | Out-Null }

$Summary = New-Object System.Collections.Generic.List[string]

# Detail goes to the log file only; Intune gets one summary line from Exit-Script
function Write-Log {
    param([string]$Message)
    $line = "{0}  {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
    try { Add-Content -Path $LogFile -Value $line -ErrorAction Stop } catch {}
}

function Exit-Script {
    param([int]$Code, [string]$Status)
    $text = "$Status | " + ($Summary -join '; ')
    Write-Log "RESULT (exit $Code): $text"
    Write-Output $text
    exit $Code
}

# Runs a process with a hard time limit. Returns @{ ExitCode; Output }. ExitCode -1 = timed out.
function Invoke-Process {
    param([string]$FilePath, [string]$Arguments, [int]$TimeoutSec)
    $outFile = Join-Path $env:TEMP ("nessus_" + [guid]::NewGuid().ToString('N') + '.txt')
    $errFile = "$outFile.err"
    $p = Start-Process -FilePath $FilePath -ArgumentList $Arguments -PassThru -WindowStyle Hidden `
            -RedirectStandardOutput $outFile -RedirectStandardError $errFile
    $null = $p.Handle   # cache the handle so ExitCode is populated reliably
    $exit = -1
    if ($p.WaitForExit($TimeoutSec * 1000)) {
        $p.WaitForExit()
        $exit = $p.ExitCode
    } else {
        try { $p.Kill() } catch {}
    }
    $out = ((Get-Content $outFile, $errFile -ErrorAction SilentlyContinue) -join ' ').Trim()
    Remove-Item $outFile, $errFile -Force -ErrorAction SilentlyContinue
    return @{ ExitCode = $exit; Output = $out }
}

function Get-TargetProducts {
    foreach ($key in $UninstallKeys) {
        Get-ItemProperty -Path $key -ErrorAction SilentlyContinue | Where-Object {
            $_.DisplayName -and ($TargetNames -contains $_.DisplayName.Trim()) -and ($_.Publisher -like 'Tenable*')
        }
    }
}

function Get-RemainingBinaries {
    foreach ($folder in $BinaryFolders) {
        Get-ChildItem -Path $folder -Include 'nessusd.exe', 'nessus-service.exe', 'nessuscli.exe' -Recurse -File -ErrorAction SilentlyContinue
    }
}

function Get-RemainingServices {
    $TargetSvcs | Where-Object { Get-Service -Name $_ -ErrorAction SilentlyContinue }
}

function ConvertTo-SortableVersion {
    param([string]$v)
    try { return [version]($v -replace '[^\d\.]', '') } catch { return [version]'0.0' }
}

function Stop-NessusEverything {
    foreach ($name in $TargetSvcs) {
        $svc = Get-Service -Name $name -ErrorAction SilentlyContinue
        if (-not $svc) { continue }
        & $ScExe config "$name" start= disabled 2>&1 | Out-Null
        if ($svc.Status -ne 'Stopped') {
            Write-Log "Stopping service '$name' (max $ServiceStopTimeoutSec s)"
            & $ScExe stop "$name" 2>&1 | Out-Null
            try {
                $svc.WaitForStatus('Stopped', [TimeSpan]::FromSeconds($ServiceStopTimeoutSec))
                Write-Log "Service '$name' stopped"
            } catch {
                Write-Log "Service '$name' did not stop in time - killing its processes"
            }
        }
    }
    Get-Process -Name $ProcessNames -ErrorAction SilentlyContinue | ForEach-Object {
        Write-Log "Killing process $($_.Name) ($($_.Id))"
        Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue
    }
    Start-Sleep -Seconds 3
}

# {GUID} -> packed form used under Windows Installer registry keys
function ConvertTo-PackedGuid {
    param([string]$Guid)
    $g = $Guid.Trim('{}').Replace('-', '').ToUpper()
    $packed  = -join ($g.Substring(0, 8).ToCharArray()[7..0])
    $packed += -join ($g.Substring(8, 4).ToCharArray()[3..0])
    $packed += -join ($g.Substring(12, 4).ToCharArray()[3..0])
    for ($i = 16; $i -lt 32; $i += 2) { $packed += "$($g[$i + 1])$($g[$i])" }
    return $packed
}

function Remove-RegKey {
    param([string]$Path)
    if (Test-Path $Path) {
        Write-Log "Removing registry key: $Path"
        Remove-Item -Path $Path -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# Removes a packed product code value from every subkey of an HKLM path (fast .NET read)
function Remove-PackedValueFromSubkeys {
    param([string]$SubPath, [string]$Packed)
    $hklm = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, [Microsoft.Win32.RegistryView]::Registry64)
    $root = $hklm.OpenSubKey($SubPath, $true)
    if (-not $root) { $hklm.Close(); return }
    foreach ($name in $root.GetSubKeyNames()) {
        $ro = $root.OpenSubKey($name)
        if (-not $ro) { continue }
        $hit = $ro.GetValueNames() -contains $Packed
        $ro.Close()
        if (-not $hit) { continue }
        $rw = $root.OpenSubKey($name, $true)
        $rw.DeleteValue($Packed, $false)
        $empty = ($rw.ValueCount -eq 0 -and $rw.SubKeyCount -eq 0)
        $rw.Close()
        if ($empty) { $root.DeleteSubKey($name, $false) }
        Write-Log "Removed $Packed from $SubPath\$name"
    }
    $root.Close(); $hklm.Close()
}

# Removes the Windows Installer + Add/Remove Programs registration for one product
function Remove-ProductRegistration {
    param($Product)
    $code = $Product.PSChildName
    Write-Log "Forced cleanup of registration for $($Product.DisplayName) $($Product.DisplayVersion) [$code]"

    if ($code -match '^\{[0-9A-Fa-f\-]{36}\}$') {
        $packed = ConvertTo-PackedGuid $code
        Remove-RegKey "HKLM:\SOFTWARE\Classes\Installer\Products\$packed"
        Remove-RegKey "HKLM:\SOFTWARE\Classes\Installer\Features\$packed"
        Remove-RegKey "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Installer\UserData\S-1-5-18\Products\$packed"
        Remove-PackedValueFromSubkeys 'SOFTWARE\Microsoft\Windows\CurrentVersion\Installer\UserData\S-1-5-18\Components' $packed
        Remove-PackedValueFromSubkeys 'SOFTWARE\Classes\Installer\UpgradeCodes' $packed
    }

    Remove-RegKey $Product.PSPath
}

function Remove-Leftovers {
    foreach ($name in $TargetSvcs) {
        if (Get-Service -Name $name -ErrorAction SilentlyContinue) {
            Write-Log "Deleting service '$name'"
            & $ScExe delete "$name" 2>&1 | Out-Null
        }
    }

    foreach ($runKey in 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run') {
        $props = Get-ItemProperty -Path $runKey -ErrorAction SilentlyContinue
        if ($props) {
            $props.PSObject.Properties | Where-Object { $_.Name -notlike 'PS*' -and "$($_.Value)" -match '\\Tenable\\(Nessus|Tenable Agent)' } | ForEach-Object {
                Write-Log "Removing Run entry '$($_.Name)'"
                Remove-ItemProperty -Path $runKey -Name $_.Name -Force -ErrorAction SilentlyContinue
            }
        }
    }

    foreach ($k in $TargetRegKeys) { Remove-RegKey $k }
    if ((Test-Path 'HKLM:\SOFTWARE\Tenable') -and -not (Get-ChildItem 'HKLM:\SOFTWARE\Tenable' -ErrorAction SilentlyContinue) -and -not (Get-Item 'HKLM:\SOFTWARE\Tenable').Property) {
        Remove-Item -Path 'HKLM:\SOFTWARE\Tenable' -Force -ErrorAction SilentlyContinue
    }

    foreach ($path in $TargetFolders) {
        if (Test-Path $path) {
            Write-Log "Removing folder: $path"
            try { Remove-Item -Path $path -Recurse -Force -ErrorAction Stop }
            catch {
                Write-Log "First attempt failed ($($_.Exception.Message)) - taking ownership and retrying"
                & "$env:SystemRoot\System32\takeown.exe" /F "$path" /R /D Y 2>&1 | Out-Null
                & "$env:SystemRoot\System32\icacls.exe" "$path" /grant '*S-1-5-18:F' /T /C /Q 2>&1 | Out-Null
                try { Remove-Item -Path $path -Recurse -Force -ErrorAction Stop }
                catch { Write-Log "Could not fully remove $path (files locked): $($_.Exception.Message)" }
            }
        }
    }
    foreach ($parent in "$env:ProgramFiles\Tenable", "$env:ProgramData\Tenable") {
        if ((Test-Path $parent) -and -not (Get-ChildItem -Path $parent -Force -ErrorAction SilentlyContinue)) {
            Remove-Item -Path $parent -Force -ErrorAction SilentlyContinue
        }
    }
}

try {
    Write-Log '===== Nessus removal started ====='

    # Newest version first: the real install is uninstalled before stale entries
    $products = @(Get-TargetProducts |
        Sort-Object -Property PSChildName -Unique |
        Sort-Object -Property @{ Expression = { ConvertTo-SortableVersion $_.DisplayVersion } } -Descending)
    $services = @(Get-RemainingServices)
    $binaries = @(Get-RemainingBinaries)

    if ($products.Count -eq 0 -and $services.Count -eq 0 -and $binaries.Count -eq 0) {
        $Summary.Add('nothing found')
        Exit-Script 0 'OK'
    }
    foreach ($p in $products) { Write-Log "Found: $($p.DisplayName) $($p.DisplayVersion) [$($p.PSChildName)]" }

    # 1. Unlink agent (best effort, time-limited so it can't hang the script)
    if ($UnlinkFirst) {
        $cli = @("$env:ProgramFiles\Tenable\Nessus Agent\nessuscli.exe", "$env:ProgramFiles\Tenable\Tenable Agent\nessuscli.exe") |
            Where-Object { Test-Path $_ } | Select-Object -First 1
        if ($cli) {
            Write-Log "Unlinking agent: `"$cli`" agent unlink (max $UnlinkTimeoutSec s)"
            $r = Invoke-Process -FilePath $cli -Arguments 'agent unlink' -TimeoutSec $UnlinkTimeoutSec
            Write-Log "Unlink exit $($r.ExitCode): $($r.Output)"
            $Summary.Add($(if ($r.ExitCode -eq -1) { 'unlink timed out' } else { "unlink exit $($r.ExitCode)" }))
        } else {
            Write-Log 'Agent nessuscli.exe not found - skipping unlink.'
        }
    }

    # 2. Stop services / processes
    Stop-NessusEverything

    # 3. Uninstall each product
    $failed = New-Object System.Collections.Generic.List[object]
    foreach ($p in $products) {
        $code  = $p.PSChildName
        $label = "$($p.DisplayVersion)"

        if (-not (Test-Path $p.PSPath)) {
            Write-Log "$label [$code] already gone (removed with an earlier product)"
            $Summary.Add("$label removed")
            continue
        }

        if ($code -match '^\{[0-9A-Fa-f\-]{36}\}$') {
            $msiLog = Join-Path $LogDir "NessusUninstall-$($code.Trim('{}')).log"
            $args2  = "/x $code /qn /norestart /l*v `"$msiLog`""
            Write-Log "Running: $MsiExec $args2"
            $exit = (Invoke-Process -FilePath $MsiExec -Arguments $args2 -TimeoutSec $MsiTimeoutSec).ExitCode
        } elseif ($p.QuietUninstallString) {
            Write-Log "Running QuietUninstallString: $($p.QuietUninstallString)"
            $exit = (Invoke-Process -FilePath $env:ComSpec -Arguments "/c $($p.QuietUninstallString)" -TimeoutSec $MsiTimeoutSec).ExitCode
        } else {
            $exit = 1605
        }
        Write-Log "$($p.DisplayName) $label [$code] -> exit $exit"

        if ($exit -in $SuccessCodes) {
            $Summary.Add("$label uninstalled (msi $exit)")
            if (Test-Path $p.PSPath) { Remove-ProductRegistration -Product $p }
        }
        elseif ($ForceCleanupOnFailure -and ($exit -in $ForceableCodes)) {
            $Summary.Add("$label msi $exit, force-cleaned")
            Stop-NessusEverything
            Remove-ProductRegistration -Product $p
        }
        else {
            $failed.Add([pscustomobject]@{ Product = $p; Exit = $exit })
        }
    }

    # 4. Failures: if the agent itself is gone (no services, no binaries) the failed entries
    #    are stale registrations (e.g. 10.9 left behind by an upgrade) - clean them out.
    if ($failed.Count -gt 0) {
        Stop-NessusEverything
        # Orphaned service entries without binaries are removed later by Remove-Leftovers
        $agentGone = (@(Get-RemainingBinaries).Count -eq 0)
        foreach ($f in $failed) {
            $label = "$($f.Product.DisplayVersion)"
            if ($ForceCleanupOnFailure -and $agentGone) {
                Write-Log "$label failed with $($f.Exit) but no agent binaries remain - treating as stale registration"
                $Summary.Add("$label stale (msi $($f.Exit)), force-cleaned")
                Remove-ProductRegistration -Product $f.Product
            } else {
                $Summary.Add("$label FAILED msi $($f.Exit)" + $(if ($f.Exit -eq -1) { ' (timed out)' } else { '' }))
            }
        }
        if (-not ($ForceCleanupOnFailure -and $agentGone)) {
            $Summary.Add("see $LogDir\NessusUninstall-*.log")
            Exit-Script 1 'FAILED'
        }
    }

    # 5/6. Services, registry, folders
    Stop-NessusEverything
    Remove-Leftovers

    # 7. Verify
    $left = @()
    $left += @(Get-TargetProducts | ForEach-Object { "product $($_.DisplayVersion)" })
    $left += @(Get-RemainingServices | ForEach-Object { "service $_" })
    $left += @(Get-RemainingBinaries | ForEach-Object { "file $($_.Name)" })

    if ($left.Count -gt 0) {
        $Summary.Add("still present: " + ($left -join ', '))
        Exit-Script 1 'INCOMPLETE'
    }

    Exit-Script 0 'REMOVED'
}
catch {
    $Summary.Add("error: $($_.Exception.Message)")
    Exit-Script 1 'ERROR'
}
