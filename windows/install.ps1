#Requires -Version 5.1
<#
.SYNOPSIS
    amnezia-ru-split - Windows installer.

.DESCRIPTION
    Russian IPv4 subnets bypass the AmneziaWG VPN (direct via the physical
    gateway); everything else goes through the VPN.

    Installs the PowerShell module and helper under Program Files, stores the
    CIDR list and state under ProgramData, registers the AmneziaRuSplit
    scheduled task (SYSTEM, at startup) and applies the split immediately.

.PARAMETER Uninstall
    Stop and remove the scheduled task, delete the routes, WFP filters and DNS
    override, then remove installed files.

.PARAMETER DryRun
    Show what would be done. Does not require Administrator.

.PARAMETER Verify
    Check the installed state and exit non-zero when something is wrong.

.PARAMETER Force
    Apply even when the AmneziaWG adapter is not detected (testing).

.PARAMETER SkipDns
    Do not manage DNS.

.PARAMETER SkipFirewall
    Do not install WFP filters (routes only).

.PARAMETER SkipAmneziaSync
    Do not write the CIDR list into AmneziaVPN's split-tunneling settings.

.PARAMETER IntervalSeconds
    Watcher poll interval in seconds (default 15).

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\windows\install.ps1

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\windows\install.ps1 -Verify

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\windows\install.ps1 -Uninstall
#>
[CmdletBinding(DefaultParameterSetName = 'Install')]
param(
    [Parameter(ParameterSetName = 'Uninstall')][switch]$Uninstall,
    [Parameter(ParameterSetName = 'Verify')][switch]$Verify,
    [Parameter(ParameterSetName = 'Install')][switch]$DryRun,
    [switch]$Force,
    [switch]$SkipDns,
    [switch]$SkipFirewall,
    [switch]$SkipAmneziaSync,
    [ValidateRange(1, 3600)][int]$IntervalSeconds = 15
)

$ErrorActionPreference = 'Stop'

$TaskName = 'AmneziaRuSplit'
$CidrUrl = 'https://raw.githubusercontent.com/ipverse/rir-ip/master/country/ru/ipv4-aggregated.txt'
$InstallDir = Join-Path $env:ProgramFiles 'amnezia-ru-split'
$DataDir = Join-Path $env:ProgramData 'amnezia-ru-split'
$DataFile = Join-Path $DataDir 'ru_cidrs.txt'
$StateFile = Join-Path $DataDir 'state.json'
$LogFile = Join-Path $DataDir 'amnezia-ru-direct.log'
$ModuleName = 'AmneziaRuSplit.psm1'
$HelperName = 'amnezia-ru-direct.ps1'
$GuiName = 'AmneziaRuSplit.GUI.ps1'
$CmdName = 'AmneziaRuSplit.GUI.cmd'
$ShortcutName = 'Amnezia RU Split.lnk'
$SourceData = Join-Path (Split-Path -Parent $PSScriptRoot) 'data\ru_cidrs.txt'

function Test-Administrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Write-Step {
    param([string]$Message)
    Write-Host "==> $Message"
}

function Get-CidrList {
    param([switch]$AllowDownload)

    $path = $SourceData
    if (-not (Test-Path -LiteralPath $path)) {
        if (-not $AllowDownload) { return $null }
        Write-Step 'data/ru_cidrs.txt not found; downloading the current list'
        $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("ru_cidrs-{0}.txt" -f [Guid]::NewGuid().ToString('N'))
        try {
            Invoke-WebRequest -Uri $CidrUrl -UseBasicParsing -OutFile $tmp -ErrorAction Stop
            $lines = foreach ($raw in [System.IO.File]::ReadLines($tmp)) {
                $line = $raw.Trim()
                if ($line -and $line -match '^\d') { $line }
            }
            if (@($lines).Count -lt 1000) { throw 'Downloaded CIDR list is suspiciously small.' }
            return @($lines)
        } finally {
            Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        }
    }

    return @(Get-Content -LiteralPath $path | ForEach-Object { $_.Trim() } | Where-Object { $_ -and $_ -notmatch '^#' })
}

function Register-SplitTask {
    param(
        [string]$HelperPath,
        [int]$Interval,
        [switch]$SkipAmneziaSync
    )
    $psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" -Watch -IntervalSeconds {1}' -f $HelperPath, $Interval
    if ($SkipAmneziaSync) { $arguments += ' -SkipAmneziaSync' }
    $action = New-ScheduledTaskAction -Execute $psExe -Argument $arguments -WorkingDirectory $InstallDir
    $trigger = New-ScheduledTaskTrigger -AtStartup
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
        -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::Zero) `
        -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings `
        -Principal $principal -Description 'Keep Russian IPv4 subnets outside the AmneziaWG VPN.' -Force | Out-Null
}

function Install-StartMenuShortcut {
    param([string]$GuiPath)
    $shortcutDir = Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs'
    if (-not (Test-Path -LiteralPath $shortcutDir)) { return $null }
    try {
        $link = Join-Path $shortcutDir $ShortcutName
        $shell = New-Object -ComObject WScript.Shell
        $shortcut = $shell.CreateShortcut($link)
        $shortcut.TargetPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $shortcut.Arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}"' -f $GuiPath
        $shortcut.WorkingDirectory = $InstallDir
        $amnezia = Join-Path $env:ProgramFiles 'AmneziaVPN\AmneziaVPN.exe'
        if (Test-Path -LiteralPath $amnezia) {
            $shortcut.IconLocation = "$amnezia,0"
        } else {
            $shortcut.IconLocation = "$env:SystemRoot\System32\shell32.dll,13"
        }
        $shortcut.Description = 'Amnezia RU Split - Russian IPv4 bypass'
        $shortcut.Save()
        return $link
    } catch {
        return $null
    }
}

function Import-SplitModule {
    $installed = Join-Path $InstallDir $ModuleName
    $source = Join-Path $PSScriptRoot $ModuleName
    if (Test-Path -LiteralPath $installed) {
        Import-Module $installed -Force
        return $installed
    }
    if (Test-Path -LiteralPath $source) {
        Import-Module $source -Force
        return $source
    }
    throw "Cannot find $ModuleName (install or run from the repository)."
}

function Get-SplitCounts {
    param([string[]]$Cidrs)
    $set = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($cidr in $Cidrs) { [void]$set.Add($cidr) }
    $present = @(Get-NetRoute -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object {
        $_.RouteMetric -eq 24178 -and $_.Protocol -eq 'NetMgmt' -and $set.Contains([string]$_.DestinationPrefix)
    })
    return $present.Count
}

function Invoke-Verify {
    $modulePath = Import-SplitModule
    $status = Test-RuSplitStatus -CidrFile $DataFile -StateFile $StateFile -LogFile $LogFile

    $cidrs = @()
    if (Test-Path -LiteralPath $DataFile) { $cidrs = @(Read-CidrList -Path $DataFile) }

    $routes = if ($cidrs.Count -gt 0) { Get-SplitCounts -Cidrs $cidrs } else { 0 }
    $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    $taskInfo = if ($task) { Get-ScheduledTaskInfo -TaskName $TaskName -ErrorAction SilentlyContinue } else { $null }

    $ok = $true
    $guiPath = Join-Path $InstallDir $GuiName
    Write-Host ("module:          {0}" -f $modulePath)
    Write-Host ("GUI:             {0}" -f $(if (Test-Path -LiteralPath $guiPath) { $guiPath } else { 'missing' }))
    Write-Host ("CIDR list:       {0} ({1} entries)" -f $(if (Test-Path -LiteralPath $DataFile) { $DataFile } else { 'missing' }), $cidrs.Count)
    Write-Host ("scheduled task:  {0}" -f $(if ($task) { "registered ({0})" -f $task.State } else { 'missing' }))
    if ($taskInfo) {
        Write-Host ("task last run:   {0:u} result=0x{1:X8}" -f $taskInfo.LastRunTime, $taskInfo.LastTaskResult)
    }
    Write-Host ("VPN:             {0}" -f $(if ($status.Vpn) { "{0} (interface {1})" -f $status.Vpn.InterfaceAlias, $status.Vpn.InterfaceIndex } else { 'not connected' }))
    Write-Host ("routes present:  {0} / {1}" -f $routes, $cidrs.Count)
    Write-Host ("WFP filters:     {0} (marker {1})" -f $status.FirewallFilters, $(if ($status.FirewallMarker) { 'yes' } else { 'no' }))
    Write-Host ("DNS works:       {0}" -f $(if ($status.DnsWorks) { 'yes' } else { 'no' }))
    if ($status.State -and $status.State.AmneziaSync) {
        Write-Host ("AmneziaVPN list: {0} addresses (split tunneling)" -f $status.State.AmneziaSync.Count)
    } else {
        Write-Host 'AmneziaVPN list: not synced'
    }

    if (-not (Test-Path -LiteralPath $DataFile)) { $ok = $false }
    if (-not (Test-Path -LiteralPath $guiPath)) { $ok = $false }
    if (-not $task) { $ok = $false }
    if ($cidrs.Count -lt 1000) { $ok = $false }

    if ($status.Vpn) {
        if ($routes -lt $cidrs.Count) {
            Write-Warning "Only $routes of $($cidrs.Count) split routes are present."
            $ok = $false
        }
        if ($status.FirewallFilters -le 0) {
            Write-Warning 'No WFP filters are installed; the kill-switch may block direct traffic.'
            $ok = $false
        }
    } else {
        if ($routes -gt 0 -or $status.FirewallFilters -gt 0) {
            Write-Warning 'VPN is down but split routes or filters are still present.'
            $ok = $false
        } else {
            Write-Host 'VPN is not connected: nothing should be applied (correct).'
        }
    }

    if ($ok) {
        Write-Host 'Verification: OK'
        return $true
    }
    Write-Host 'Verification: FAILED' -ForegroundColor Red
    return $false
}

# ---------------------------------------------------------------- uninstall --
if ($Uninstall) {
    if (-not (Test-Administrator)) {
        Write-Error 'Run as Administrator: powershell -ExecutionPolicy Bypass -File windows\install.ps1 -Uninstall'
        exit 1
    }

    Write-Step 'Stopping the scheduled task'
    Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue

    Write-Step 'Removing routes, WFP filters and DNS override'
    try {
        [void](Import-SplitModule)
        $result = Invoke-RuSplitCleanup -StateFile $StateFile -LogFile $LogFile -RestoreAmnezia
        Write-Host ("cleanup changed: {0}" -f $result.Changed)
    } catch {
        Write-Warning "Cleanup failed: $($_.Exception.Message)"
    }

    Write-Step 'Removing installed files'
    $shortcut = Join-Path (Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs') $ShortcutName
    Remove-Item -LiteralPath $shortcut -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $InstallDir -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $DataDir -Recurse -Force -ErrorAction SilentlyContinue

    Write-Host 'Removed. Routes added by other tools (or by Amnezia itself) are not touched.'
    exit 0
}

# ------------------------------------------------------------------- verify --
if ($Verify) {
    if (-not (Test-Administrator)) {
        Write-Error 'Verification needs Administrator to query WFP. Open an elevated prompt.'
        exit 1
    }
    if (Invoke-Verify) { exit 0 } else { exit 1 }
}

# ------------------------------------------------------------------ dry run --
if ($DryRun) {
    $cidrs = Get-CidrList
    if ($null -eq $cidrs) {
        Write-Step 'data/ru_cidrs.txt is missing; the installer would download the current list.'
    } else {
        Write-Step ("CIDRs: {0}" -f @($cidrs).Count)
    }
    Write-Step "would install: $InstallDir\$ModuleName"
    Write-Step "would install: $InstallDir\$HelperName"
    Write-Step "would install: $InstallDir\$GuiName"
    Write-Step "would install: $InstallDir\$CmdName"
    Write-Step "would create shortcut: $ShortcutName"
    Write-Step "would write:   $DataFile"
    Write-Step "would register scheduled task '$TaskName' (SYSTEM, at startup)"
    Write-Step ("would run:     $HelperName -Watch -IntervalSeconds {0}" -f $IntervalSeconds)
    if (-not $SkipAmneziaSync) {
        if ($null -ne $cidrs) {
            Write-Step ("would write {0} addresses into AmneziaVPN split-tunneling settings" -f @($cidrs).Count)
        } else {
            Write-Step 'would write the downloaded addresses into AmneziaVPN split-tunneling settings'
        }
    }
    Write-Step 'would apply routes, WFP permits and DNS fallback now'
    exit 0
}

# ------------------------------------------------------------------- install --
if (-not (Test-Administrator)) {
    Write-Error 'Run as Administrator: powershell -ExecutionPolicy Bypass -File windows\install.ps1'
    exit 1
}

$sourceModule = Join-Path $PSScriptRoot $ModuleName
$sourceHelper = Join-Path $PSScriptRoot $HelperName
if (-not (Test-Path -LiteralPath $sourceModule)) { throw "Missing $sourceModule" }
if (-not (Test-Path -LiteralPath $sourceHelper)) { throw "Missing $sourceHelper" }

$cidrs = Get-CidrList -AllowDownload
if ($null -eq $cidrs -or @($cidrs).Count -lt 1000) {
    throw "CIDR list is missing or too small."
}
Write-Step ("Using {0} Russian IPv4 CIDRs" -f @($cidrs).Count)

Write-Step "Creating $InstallDir and $DataDir"
New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
New-Item -ItemType Directory -Path $DataDir -Force | Out-Null

Write-Step 'Installing module, helper and CIDR list'
Copy-Item -LiteralPath $sourceModule -Destination (Join-Path $InstallDir $ModuleName) -Force
Copy-Item -LiteralPath $sourceHelper -Destination (Join-Path $InstallDir $HelperName) -Force

$sourceGui = Join-Path $PSScriptRoot $GuiName
$sourceCmd = Join-Path $PSScriptRoot $CmdName
if (Test-Path -LiteralPath $sourceGui) {
    Copy-Item -LiteralPath $sourceGui -Destination (Join-Path $InstallDir $GuiName) -Force
    if (Test-Path -LiteralPath $sourceCmd) {
        Copy-Item -LiteralPath $sourceCmd -Destination (Join-Path $InstallDir $CmdName) -Force
    }
    $shortcut = Install-StartMenuShortcut -GuiPath (Join-Path $InstallDir $GuiName)
    if ($shortcut) { Write-Host "Start Menu shortcut: $shortcut" }
}

$utf8 = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllLines($DataFile, [string[]]$cidrs, $utf8)

Write-Step ("Registering scheduled task '{0}'" -f $TaskName)
Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
Register-SplitTask -HelperPath (Join-Path $InstallDir $HelperName) -Interval $IntervalSeconds -SkipAmneziaSync:$SkipAmneziaSync

Write-Step 'Applying the split now'
Import-Module $sourceModule -Force
$result = Invoke-RuSplitOnce -CidrFile $DataFile -StateFile $StateFile -LogFile $LogFile `
    -Force:$Force -SkipDns:$SkipDns -SkipFirewall:$SkipFirewall -SkipAmneziaSync:$SkipAmneziaSync
if ($result.Reason -eq 'applied') {
    Write-Host ("Routes: {0} added, {1} removed, {2} already present." -f $result.RouteAdded, $result.RouteRemoved, $result.RoutePresent)
    Write-Host ("WFP filters: {0} ({1} merged ranges)." -f $result.Filters, $result.Ranges)
    if ($result.AmneziaCount -gt 0) {
        Write-Host ("AmneziaVPN split tunneling: {0} addresses{1}." -f $result.AmneziaCount, $(if ($result.AmneziaSynced) { ' written' } else { ' (already present)' }))
        if ($result.AmneziaRunning) {
            Write-Host 'Restart AmneziaVPN to see the addresses in its split-tunneling settings.'
        }
    }
} elseif ($result.Reason -eq 'vpn-down') {
    Write-Host 'AmneziaWG is not connected right now; the watcher will apply the split when it reconnects.'
} elseif ($result.Reason -eq 'no-gateway') {
    Write-Warning 'No physical default gateway found.'
}

Write-Step 'Starting the scheduled task'
Start-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue

Write-Host ''
Write-Host ("Installed {0} Russian IPv4 CIDRs." -f @($cidrs).Count)
Write-Host "Log:   $LogFile"
Write-Host "Check: powershell -ExecutionPolicy Bypass -File windows\install.ps1 -Verify"
Write-Host 'Test:  route print 5.255.255.242   (should use the physical gateway, not AmneziaVPN)'
exit 0
