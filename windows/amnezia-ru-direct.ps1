#Requires -Version 5.1
<#
.SYNOPSIS
    Keep Russian IPv4 subnets outside the AmneziaWG VPN on Windows.

.DESCRIPTION
    Installed as <Program Files>\amnezia-ru-split\amnezia-ru-direct.ps1 and run
    by the AmneziaRuSplit scheduled task in -Watch mode. Idempotent: exits
    quickly when everything is already in place.

    Without parameters it applies the split once (routes + WFP permits + DNS
    fallback). Use -Watch for the background loop, -Status for a report and
    -Cleanup to remove everything this tool added.

.PARAMETER Watch
    Run the re-apply loop forever (used by the scheduled task).

.PARAMETER Status
    Print the current state and exit.

.PARAMETER Cleanup
    Remove our routes, WFP filters and the DNS override.

.PARAMETER CidrFile
    CIDR list to use. Defaults to <ProgramData>\amnezia-ru-split\ru_cidrs.txt
    (or the repository data/ru_cidrs.txt when run from a checkout).

.PARAMETER StateFile
    Path to the JSON state file.

.PARAMETER LogFile
    Path to the log file.

.PARAMETER IntervalSeconds
    Watcher poll interval, in seconds (default 15).

.PARAMETER Force
    Apply even when the AmneziaWG adapter is not detected (testing).

.PARAMETER SkipDns
    Do not touch DNS.

.PARAMETER SkipFirewall
    Do not install WFP filters.

.PARAMETER SkipAmneziaSync
    Do not write the addresses into AmneziaVPN's split-tunneling settings.
#>
[CmdletBinding(DefaultParameterSetName = 'Once')]
param(
    [Parameter(ParameterSetName = 'Watch')][switch]$Watch,
    [Parameter(ParameterSetName = 'Status')][switch]$Status,
    [Parameter(ParameterSetName = 'Cleanup')][switch]$Cleanup,
    [string]$CidrFile,
    [string]$StateFile,
    [string]$LogFile,
    [ValidateRange(1, 3600)][int]$IntervalSeconds = 15,
    [switch]$Force,
    [switch]$SkipDns,
    [switch]$SkipFirewall,
    [switch]$SkipAmneziaSync
)

$ErrorActionPreference = 'Stop'

$modulePath = Join-Path $PSScriptRoot 'AmneziaRuSplit.psm1'
if (-not (Test-Path -LiteralPath $modulePath)) {
    $modulePath = Join-Path $env:ProgramFiles 'amnezia-ru-split\AmneziaRuSplit.psm1'
}
if (-not (Test-Path -LiteralPath $modulePath)) {
    throw "AmneziaRuSplit.psm1 not found next to this script or in Program Files."
}
Import-Module $modulePath -Force

# When running from a git checkout, fall back to the shared data/ru_cidrs.txt.
if (-not $CidrFile) {
    $defaults = Get-RuSplitPaths
    if (-not (Test-Path -LiteralPath $defaults.DataFile)) {
        $repoData = Join-Path (Split-Path -Parent $PSScriptRoot) 'data\ru_cidrs.txt'
        if (Test-Path -LiteralPath $repoData) { $CidrFile = $repoData }
    }
}

function Show-Status {
    $status = Test-RuSplitStatus -CidrFile $CidrFile -StateFile $StateFile -LogFile $LogFile

    if ($status.Vpn) {
        Write-Host ("VPN:            {0} (interface {1})" -f $status.Vpn.InterfaceAlias, $status.Vpn.InterfaceIndex)
    } else {
        Write-Host 'VPN:            not connected'
    }
    if ($status.Physical) {
        Write-Host ("Physical:       {0} (interface {1}) via {2}" -f $status.Physical.InterfaceAlias, $status.Physical.InterfaceIndex, $status.Physical.Gateway)
    } else {
        Write-Host 'Physical:       no physical default gateway'
    }
    Write-Host ("CIDRs:          {0}" -f $status.Cidrs)

    $routesPresent = 0
    if ($status.Cidrs -gt 0) {
        $state = $status.State
        $wanted = @($state.Routes)
        $present = @(Get-NetRoute -AddressFamily IPv4 -ErrorAction SilentlyContinue |
            Where-Object { $_.RouteMetric -eq 24178 -and $_.Protocol -eq 'NetMgmt' })
        if ($wanted.Count -gt 0) {
            $set = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($p in $wanted) { [void]$set.Add([string]$p) }
            $routesPresent = @($present | Where-Object { $set.Contains([string]$_.DestinationPrefix) }).Count
        } else {
            $routesPresent = $present.Count
        }
    }
    Write-Host ("Routes present: {0}" -f $routesPresent)
    Write-Host ("WFP filters:    {0} (marker {1})" -f $status.FirewallFilters, $(if ($status.FirewallMarker) { 'yes' } else { 'no' }))
    if ($status.State -and $status.State.AppliedAt) {
        Write-Host ("Last applied:   {0}" -f $status.State.AppliedAt)
    }
    Write-Host ("DNS servers:    {0}" -f (@($status.Dns) -join ', '))
    Write-Host ("DNS works:      {0}" -f $(if ($status.DnsWorks) { 'yes' } else { 'no' }))
}

switch ($PSCmdlet.ParameterSetName) {
    'Status' {
        Show-Status
        exit 0
    }
    'Cleanup' {
        $result = Invoke-RuSplitCleanup -StateFile $StateFile -LogFile $LogFile -RestoreAmnezia
        Write-Host ("Cleanup complete (changed: {0})." -f $result.Changed)
        exit 0
    }
    'Watch' {
        Watch-RuSplit -CidrFile $CidrFile -StateFile $StateFile -LogFile $LogFile `
            -IntervalSeconds $IntervalSeconds -SkipDns:$SkipDns -SkipFirewall:$SkipFirewall -SkipAmneziaSync:$SkipAmneziaSync
        exit 0
    }
    default {
        $result = Invoke-RuSplitOnce -CidrFile $CidrFile -StateFile $StateFile -LogFile $LogFile `
            -Force:$Force -SkipDns:$SkipDns -SkipFirewall:$SkipFirewall -SkipAmneziaSync:$SkipAmneziaSync
        if ($result.Reason -eq 'applied') {
            Write-Host ("Applied {0} routes ({1} merged ranges, {2} WFP filters) via {3}." -f `
                $result.Routes, $result.Ranges, $result.Filters, $result.Gateway)
            if ($result.RouteAdded -gt 0 -or $result.RouteRemoved -gt 0) {
                Write-Host ("Routes: {0} added, {1} removed." -f $result.RouteAdded, $result.RouteRemoved)
            }
            if ($result.AmneziaCount -gt 0) {
                Write-Host ("AmneziaVPN split tunneling: {0} addresses{1}." -f $result.AmneziaCount, $(if ($result.AmneziaSynced) { ' written' } else { ' (already present)' }))
                if ($result.AmneziaRunning) {
                    Write-Host 'Restart AmneziaVPN to see the addresses in its split-tunneling settings.'
                }
            }
        } elseif ($result.Reason -eq 'vpn-down') {
            Write-Host 'AmneziaWG is not connected; nothing to do.'
        } elseif ($result.Reason -eq 'no-gateway') {
            Write-Host 'No physical default gateway found; nothing to do.'
            exit 1
        } elseif ($result.Reason -eq 'cleanup') {
            Write-Host 'VPN is down: removed split routes, WFP filters and DNS override.'
        }
        exit 0
    }
}
