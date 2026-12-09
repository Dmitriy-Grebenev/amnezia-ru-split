#Requires -Version 5.1
<#
.SYNOPSIS
    Unit and integration tests for the Windows port.

.DESCRIPTION
    Runs without Administrator by default. With -Integration it additionally
    creates a harmless route and WFP filter for 203.0.113.0/24 (TEST-NET-3)
    and removes them again. The integration part needs an elevated prompt.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\windows\tests\Run-Tests.ps1

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\windows\tests\Run-Tests.ps1 -Integration
#>
[CmdletBinding()]
param(
    [switch]$Integration
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

$script:Passed = 0
$script:Failed = 0
$script:Failures = New-Object System.Collections.Generic.List[string]

function Report-Result {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][bool]$Passed,
        [string]$Detail
    )
    if ($Passed) {
        $script:Passed++
        Write-Host ("  PASS  {0}" -f $Name) -ForegroundColor Green
    } else {
        $script:Failed++
        $script:Failures.Add($Name)
        if ($Detail) {
            Write-Host ("  FAIL  {0}: {1}" -f $Name, $Detail) -ForegroundColor Red
        } else {
            Write-Host ("  FAIL  {0}" -f $Name) -ForegroundColor Red
        }
    }
}

function Test-Case {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][scriptblock]$Body
    )
    try {
        $result = & $Body
        Report-Result -Name $Name -Passed ([bool]$result)
    } catch {
        Report-Result -Name $Name -Passed $false -Detail $_.Exception.Message
    }
}

function Test-Throws {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][scriptblock]$Body
    )
    try {
        & $Body | Out-Null
        Report-Result -Name $Name -Passed $false -Detail 'expected a terminating error'
    } catch {
        Report-Result -Name $Name -Passed $true
    }
}

function Test-Administrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

$modulePath = Join-Path (Split-Path -Parent $PSScriptRoot) 'AmneziaRuSplit.psm1'
Import-Module $modulePath -Force
Initialize-Native

$tmpDir = Join-Path ([System.IO.Path]::GetTempPath()) ("amnezia-ru-split-tests-{0}" -f [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null

try {
    Write-Host 'IPv4 helpers' -ForegroundColor Cyan
    Test-Case 'ConvertTo-IPv4Number: zero' { (ConvertTo-IPv4Number -Address '0.0.0.0') -eq [uint32]0 }
    Test-Case 'ConvertTo-IPv4Number: max' { (ConvertTo-IPv4Number -Address '255.255.255.255') -eq [uint32]4294967295 }
    Test-Case 'ConvertTo-IPv4Number: 1.2.3.4' { (ConvertTo-IPv4Number -Address '1.2.3.4') -eq [uint32]16909060 }
    Test-Case 'ConvertFrom-IPv4Number roundtrip' {
        $n = ConvertTo-IPv4Number -Address '203.0.113.7'
        (ConvertFrom-IPv4Number -Number $n) -eq '203.0.113.7'
    }
    Test-Case 'ConvertTo-NormalCidr masks host bits' { (ConvertTo-NormalCidr -Cidr '10.1.2.3/8') -eq '10.0.0.0/8' }
    Test-Case 'ConvertTo-NormalCidr keeps /32' { (ConvertTo-NormalCidr -Cidr '192.168.1.1/32') -eq '192.168.1.1/32' }
    Test-Case 'ConvertTo-NormalCidr handles /0' { (ConvertTo-NormalCidr -Cidr '1.2.3.4/0') -eq '0.0.0.0/0' }
    Test-Throws 'ConvertTo-NormalCidr rejects /33' { ConvertTo-NormalCidr -Cidr '10.0.0.0/33' }
    Test-Throws 'ConvertTo-NormalCidr rejects bad octet' { ConvertTo-NormalCidr -Cidr '300.1.1.1/8' }
    Test-Throws 'ConvertTo-NormalCidr rejects garbage' { ConvertTo-NormalCidr -Cidr 'not-a-cidr' }

    Write-Host 'CIDR list and hashing' -ForegroundColor Cyan
    $listFile = Join-Path $tmpDir 'list.txt'
    @(
        '# comment',
        '',
        '10.1.2.3/8',
        '10.0.0.0/8',
        '192.168.0.0/16',
        '  203.0.113.0/24  '
    ) | Set-Content -LiteralPath $listFile -Encoding ASCII
    $list = @(Read-CidrList -Path $listFile)
    Test-Case 'Read-CidrList skips comments, blanks and duplicates' { $list.Count -eq 3 }
    Test-Case 'Read-CidrList normalizes entries' { $list -contains '10.0.0.0/8' }
    Test-Throws 'Read-CidrList rejects invalid lines' {
        $bad = Join-Path $tmpDir 'bad.txt'
        'definitely-not-a-cidr' | Set-Content -LiteralPath $bad -Encoding ASCII
        Read-CidrList -Path $bad
    }
    Test-Case 'Get-CidrHash ignores order' {
        (Get-CidrHash -Cidrs @('10.0.0.0/8', '192.168.0.0/16')) -eq
        (Get-CidrHash -Cidrs @('192.168.0.0/16', '10.0.0.0/8'))
    }
    Test-Case 'Get-CidrHash changes with content' {
        (Get-CidrHash -Cidrs @('10.0.0.0/8')) -ne (Get-CidrHash -Cidrs @('10.0.0.0/9'))
    }

    Write-Host 'Range merging' -ForegroundColor Cyan
    Test-Case 'Merges adjacent networks' {
        $r = @(Get-MergedIPv4Ranges -Cidrs @('10.0.0.0/25', '10.0.0.128/25', '10.0.1.0/24'))
        $r.Count -eq 1 -and
        $r[0].Start -eq [uint64](ConvertTo-IPv4Number -Address '10.0.0.0') -and
        $r[0].End -eq [uint64](ConvertTo-IPv4Number -Address '10.0.1.255')
    }
    Test-Case 'Keeps disjoint networks separate' {
        $r = @(Get-MergedIPv4Ranges -Cidrs @('10.0.0.0/24', '10.0.2.0/24'))
        $r.Count -eq 2
    }
    Test-Case 'Merges overlapping networks' {
        $r = @(Get-MergedIPv4Ranges -Cidrs @('10.0.0.0/8', '10.1.0.0/16'))
        $r.Count -eq 1 -and $r[0].End -eq [uint64](ConvertTo-IPv4Number -Address '10.255.255.255')
    }

    Write-Host 'Route planning' -ForegroundColor Cyan
    $gw = '192.168.0.1'
    Test-Case 'Adds missing routes' {
        $plan = Get-RoutePlan -DesiredPrefixes @('203.0.113.0/24', '198.51.100.0/24') -ExistingRoutes @() -Gateway $gw -InterfaceIndex 27
        $plan.ToAdd.Count -eq 2 -and $plan.HasChanges
    }
    Test-Case 'Recognizes our own routes' {
        $route = [pscustomobject]@{ DestinationPrefix = '203.0.113.0/24'; NextHop = $gw; InterfaceIndex = 27; RouteMetric = 24178; Protocol = 'NetMgmt' }
        $plan = Get-RoutePlan -DesiredPrefixes @('203.0.113.0/24') -ExistingRoutes @($route) -Gateway $gw -InterfaceIndex 27
        $plan.AlreadyPresent -eq 1 -and $plan.ToAdd.Count -eq 0 -and $plan.ToRemove.Count -eq 0
    }
    Test-Case 'Replaces routes through another gateway' {
        $old = [pscustomobject]@{ DestinationPrefix = '203.0.113.0/24'; NextHop = '10.0.0.1'; InterfaceIndex = 5; RouteMetric = 24178; Protocol = 'NetMgmt' }
        $plan = Get-RoutePlan -DesiredPrefixes @('203.0.113.0/24') -ExistingRoutes @($old) -Gateway $gw -InterfaceIndex 27
        $plan.ToAdd.Count -eq 1 -and $plan.ToRemove.Count -eq 1
    }
    Test-Case 'Removes stale routes from the previous state' {
        $old = [pscustomobject]@{ DestinationPrefix = '203.0.113.0/24'; NextHop = $gw; InterfaceIndex = 27; RouteMetric = 24178; Protocol = 'NetMgmt' }
        $plan = Get-RoutePlan -DesiredPrefixes @() -ExistingRoutes @($old) -Gateway $gw -InterfaceIndex 27 -PreviousRoutes @('203.0.113.0/24') -PreviousGateway $gw -PreviousInterfaceIndex 27
        $plan.ToRemove.Count -eq 1
    }

    Write-Host 'Adapter detection' -ForegroundColor Cyan
    Test-Case 'Recognizes the AmneziaVPN adapter' {
        Test-IsVpnAdapter -Adapter ([pscustomobject]@{ Name = 'AmneziaVPN'; InterfaceDescription = 'Wintun Userspace Tunnel' })
    }
    Test-Case 'Rejects a physical adapter' {
        -not (Test-IsVpnAdapter -Adapter ([pscustomobject]@{ Name = 'Ethernet'; InterfaceDescription = 'Intel(R) Ethernet Controller' }))
    }

    $adapters = @(
        [pscustomobject]@{ Name = 'Ethernet'; InterfaceDescription = 'Intel(R) Ethernet Controller'; Status = 'Up'; ifIndex = 27 },
        [pscustomobject]@{ Name = 'AmneziaVPN'; InterfaceDescription = 'Wintun Userspace Tunnel'; Status = 'Up'; ifIndex = 12 }
    )
    $routes = @(
        [pscustomobject]@{ InterfaceIndex = 27; DestinationPrefix = '0.0.0.0/0'; NextHop = '192.168.0.1'; RouteMetric = 0 },
        [pscustomobject]@{ InterfaceIndex = 12; DestinationPrefix = '0.0.0.0/1'; NextHop = '0.0.0.0'; RouteMetric = 0 }
    )
    Test-Case 'Finds the AmneziaVPN adapter and its split route' {
        $vpn = Get-AmneziaVpn -Adapters $adapters -Routes $routes -Services @([pscustomobject]@{ Status = 'Running' })
        $vpn -and $vpn.InterfaceIndex -eq 12 -and @($vpn.SplitRoutes).Count -eq 1
    }
    Test-Case 'Returns null when VPN is down' {
        $down = @([pscustomobject]@{ Name = 'AmneziaVPN'; InterfaceDescription = 'Wintun'; Status = 'Disconnected'; ifIndex = 12 })
        $null -eq (Get-AmneziaVpn -Adapters $down -Routes @() -Services @())
    }

    Write-Host 'Physical gateway selection' -ForegroundColor Cyan
    $adapters2 = @(
        [pscustomobject]@{ Name = 'Ethernet'; InterfaceDescription = 'Intel Ethernet'; Status = 'Up'; ifIndex = 27 },
        [pscustomobject]@{ Name = 'Wi-Fi'; InterfaceDescription = 'Intel Wi-Fi'; Status = 'Up'; ifIndex = 5 },
        [pscustomobject]@{ Name = 'AmneziaVPN'; InterfaceDescription = 'Wintun Userspace Tunnel'; Status = 'Up'; ifIndex = 12 }
    )
    $routes2 = @(
        [pscustomobject]@{ InterfaceIndex = 27; DestinationPrefix = '0.0.0.0/0'; NextHop = '192.168.0.1'; RouteMetric = 0 },
        [pscustomobject]@{ InterfaceIndex = 5; DestinationPrefix = '0.0.0.0/0'; NextHop = '10.0.0.1'; RouteMetric = 0 },
        [pscustomobject]@{ InterfaceIndex = 12; DestinationPrefix = '0.0.0.0/0'; NextHop = '10.8.0.1'; RouteMetric = 0 }
    )
    $metrics = @{ 27 = 35; 5 = 25; 12 = 5 }
    Test-Case 'Picks the physical route with the lowest effective metric' {
        $p = Get-PhysicalGateway -Adapters $adapters2 -Routes $routes2 -Configs @() -Metrics $metrics
        $p.InterfaceIndex -eq 5 -and $p.Gateway -eq '10.0.0.1' -and $p.EffectiveMetric -eq 25
    }
    Test-Case 'Never picks the VPN adapter' {
        $p = Get-PhysicalGateway -Adapters $adapters2 -Routes $routes2 -Configs @() -Metrics $metrics
        $p.InterfaceIndex -ne 12
    }
    Test-Case 'Falls back to Get-NetIPConfiguration style data' {
        $cfg = [pscustomobject]@{ InterfaceIndex = 27; IPv4DefaultGateway = [pscustomobject]@{ NextHop = '192.168.0.1' } }
        $p = Get-PhysicalGateway -Adapters $adapters2 -Routes @() -Configs @($cfg) -Metrics @{ 27 = 35 }
        $p.InterfaceIndex -eq 27 -and $p.Gateway -eq '192.168.0.1'
    }

    Write-Host 'State file' -ForegroundColor Cyan
    Test-Case 'Round-trips state' {
        $path = Join-Path $tmpDir 'state.json'
        $state = [pscustomobject]@{
            Version = 1
            CidrHash = 'abc'
            AppliedAt = '2026-12-09T00:00:00Z'
            Gateway = $gw
            Physical = [pscustomobject]@{ InterfaceIndex = 27; InterfaceAlias = 'Ethernet'; Gateway = $gw }
            Routes = @('203.0.113.0/24')
            Firewall = $null
            Dns = $null
        }
        Save-RuSplitState -State $state -StateFile $path
        $read = Read-RuSplitState -StateFile $path
        $read.CidrHash -eq 'abc' -and @($read.Routes).Count -eq 1 -and $read.Physical.InterfaceIndex -eq 27
    }
    Test-Case 'Returns a safe default when the file is missing' {
        $read = Read-RuSplitState -StateFile (Join-Path $tmpDir 'missing.json')
        $read.Version -eq 1 -and @($read.Routes).Count -eq 0 -and $null -eq $read.Physical
    }

    Write-Host 'AmneziaVPN settings payload' -ForegroundColor Cyan
    Test-Case 'Builds a QSettings @Variant map' {
        $payload = [AmneziaRuSplit.Native]::EncodeAmneziaSites(@('5.0.0.0/8', '1.2.3.0/24'))
        $payload.StartsWith('@Variant(') -and $payload.EndsWith(')') -and $payload.Length -gt 40
    }
    Test-Case 'Payload is deterministic' {
        $a = [AmneziaRuSplit.Native]::EncodeAmneziaSites(@('5.0.0.0/8', '1.2.3.0/24'))
        $b = [AmneziaRuSplit.Native]::EncodeAmneziaSites(@('1.2.3.0/24', '5.0.0.0/8'))
        $a -eq $b
    }

    if ($Integration) {
        Write-Host 'Integration (harmless TEST-NET-3 traffic)' -ForegroundColor Cyan
        if (-not (Test-Administrator)) {
            throw 'Integration tests need an elevated prompt.'
        }
        Initialize-Native
        $physical = Get-PhysicalGateway
        if (-not $physical) { throw 'No physical default gateway; cannot run integration tests.' }

        Test-Case 'Adds and removes a NetMgmt route with metric 24178' {
            $prefix = '203.0.113.0/24'
            $hr = [AmneziaRuSplit.Native]::AddRoute($prefix, $physical.Gateway, [uint32]$physical.InterfaceIndex, [uint32]24178)
            if ($hr -ne 0) { return $false }
            $found = @(Get-NetRoute -DestinationPrefix $prefix -ErrorAction SilentlyContinue | Where-Object {
                $_.RouteMetric -eq 24178 -and $_.Protocol -eq 'NetMgmt' -and $_.InterfaceIndex -eq $physical.InterfaceIndex
            })
            $hr = [AmneziaRuSplit.Native]::DeleteRoute($prefix, $physical.Gateway, [uint32]$physical.InterfaceIndex, [uint32]24178)
            if ($hr -ne 0) { return $false }
            $left = @(Get-NetRoute -DestinationPrefix $prefix -ErrorAction SilentlyContinue)
            return ($found.Count -eq 1 -and $left.Count -eq 0)
        }

        $testSubLayer = '6f9a2f6e-2d5a-4f3c-9d1b-7a1f5e8c4b41'
        $testMarker = '6f9a2f6e-2d5a-4f3c-9d1b-7a1f5e8c4b42'
        try {
            Test-Case 'Installs, queries and removes WFP permits' {
                $range = [pscustomobject]@{
                    Start = [uint64](ConvertTo-IPv4Number -Address '203.0.113.0')
                    End = [uint64](ConvertTo-IPv4Number -Address '203.0.113.255')
                }
                $applied = Invoke-FirewallApply -Ranges @($range) -Hash 'integration' -SublayerKey $testSubLayer -MarkerKey $testMarker -Force -OwnOnly
                $count = Get-FirewallFilterCount -SublayerKey $testSubLayer
                $marker = Test-FirewallMarker -MarkerKey $testMarker
                $cleaned = Invoke-FirewallCleanup -SublayerKey $testSubLayer
                $after = Get-FirewallFilterCount -SublayerKey $testSubLayer
                return ($applied.Filters -eq 3 -and $count -eq 3 -and $marker -and $cleaned.Deleted -eq 3 -and $after -eq 0)
            }
        } finally {
            try { Invoke-FirewallCleanup -SublayerKey $testSubLayer | Out-Null } catch { }
        }
    }
} finally {
    Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ''
Write-Host ("Passed: {0}  Failed: {1}" -f $script:Passed, $script:Failed) -ForegroundColor $(if ($script:Failed -eq 0) { 'Green' } else { 'Red' })
if ($script:Failed -gt 0) {
    foreach ($name in $script:Failures) { Write-Host ("  - {0}" -f $name) -ForegroundColor Red }
    exit 1
}
exit 0
