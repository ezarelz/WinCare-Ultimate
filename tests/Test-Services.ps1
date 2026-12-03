# Read-only tests for Services.psm1. Does not change any service.
. (Join-Path $PSScriptRoot 'Test-Common.ps1')
Write-Host 'Services module tests' -ForegroundColor Cyan

Invoke-TestStep 'Protection rules' {
    Assert-True ((Test-WinCareServiceProtected -Name 'RpcSs' -DisplayName 'Remote Procedure Call (RPC)').Protected) 'RpcSs is protected'
    Assert-True ((Test-WinCareServiceProtected -Name 'WinDefend' -DisplayName 'Microsoft Defender Antivirus Service').Protected) 'WinDefend is protected'
    Assert-True ((Test-WinCareServiceProtected -Name 'cbdhsvc_4f2a1' -DisplayName 'Clipboard User Service_4f2a1').Protected) 'Per-user service suffix is stripped'
    Assert-True ((Test-WinCareServiceProtected -Name 'CSFalconService' -DisplayName 'CrowdStrike Falcon Sensor Service').Protected) 'Third-party EDR matched by pattern'
    Assert-True (-not (Test-WinCareServiceProtected -Name 'MapsBroker' -DisplayName 'Downloaded Maps Manager').Protected) 'MapsBroker is not protected'
}

Invoke-TestStep 'Inventory' {
    $inv = Get-WinCareServiceInventory
    Assert-True ($inv.Count -gt 100) "Inventory has >100 services ($($inv.Count))"
    $rpc = $inv | Where-Object { $_.Name -eq 'RpcSs' }
    Assert-True ($rpc.Status -eq 'Running') 'RpcSs is running'
    Assert-True ($rpc.HostType -eq 'svchost') 'RpcSs is hosted in svchost'
    Assert-True ($rpc.Dependents.Count -gt 0) 'RpcSs has dependent services'

    $map = Get-WinCareSvchostMap -Inventory $inv
    Assert-True ($map.Count -gt 5) "svchost map has hosts ($($map.Count))"

    $sum = Get-WinCareServiceSummary -Inventory $inv
    Assert-True ($sum.Total -eq $inv.Count) 'Summary total matches inventory'
    Assert-True ($sum.Running + $sum.Stopped -le $sum.Total) 'Running + Stopped <= Total'
}

Complete-Tests -Suite 'Test-Services'
