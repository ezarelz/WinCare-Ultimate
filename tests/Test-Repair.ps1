# Read-only tests for Apps.psm1 and Repair.psm1.
# Does NOT reset/re-register apps, run DISM RestoreHealth/SFC /scannow, or touch Windows Update.
. (Join-Path $PSScriptRoot 'Test-Common.ps1')
foreach ($m in @('Apps', 'Repair')) {
    Import-Module (Join-Path (Join-Path $TestRoot 'modules') ($m + '.psm1')) -Force -DisableNameChecking
}
Write-Host 'Repair module tests (read-only)' -ForegroundColor Cyan

Invoke-TestStep 'AppX scan' {
    $s = Get-WinCareAppxScan
    Assert-True ($s.Count -gt 20) "AppX packages enumerated ($($s.Count))"
    $settings = Get-WinCareAppxPackage -Name 'windows.immersivecontrolpanel'
    Assert-True ($settings.Count -eq 1) 'Settings package is registered'
    $h = Get-WinCareAppxHealth -Package $settings[0]
    Assert-True ($h.ManifestOk) 'Settings manifest exists'
}

Invoke-TestStep 'Settings diagnosis (no launch test)' {
    $d = Get-WinCareSettingsDiagnosis
    Assert-True ($null -ne $d.Findings) 'Settings diagnosis completes'
    Assert-True ($null -eq $d.LaunchTest) 'No launch test unless requested'
}

Invoke-TestStep 'Teams and Store' {
    $t = Get-WinCareTeamsInfo
    Assert-True ($t.NewCacheBytes -ge 0) 'Teams info readable'
    $st = Get-WinCareStoreDiagnosis
    Assert-True ($st.Services.Count -ge 3) 'Store dependency services listed'
}

Invoke-TestStep 'Windows Update and AppX infrastructure' {
    $w = Get-WinCareWindowsUpdateDiagnosis
    Assert-True ($w.Services.Count -ge 4) 'Windows Update services listed'
    $x = Get-WinCareAppxInfrastructure
    Assert-True ($x.StateRepositoryPresent) 'AppX state repository exists'
}

Invoke-TestStep 'Output decoding' {
    $f = [IO.Path]::GetTempFileName()
    [IO.File]::WriteAllBytes($f, [Text.Encoding]::Unicode.GetBytes("Verification 10% complete.`rVerification 100% complete.`r`nDone.`r`n"))
    $clean = ConvertTo-WinCareCleanToolText -Text (Read-WinCareToolOutput -Path $f)
    Remove-Item $f
    Assert-True ($clean -match 'Verification 100% complete' -and $clean -notmatch '10% complete') 'UTF-16 output decoded and progress collapsed'
}

if (Test-WinCareAdmin) {
    Invoke-TestStep 'DISM CheckHealth (elevated, read-only, seconds)' {
        $r = Invoke-WinCareDism -Mode CheckHealth
        Assert-True ($r.State -in 'Healthy', 'Repairable', 'NonRepairable', 'Completed') "DISM CheckHealth returns a state ($($r.State))"
    }
} else {
    Write-Host '  SKIP  DISM CheckHealth (run tests as Administrator to include it)' -ForegroundColor DarkGray
}

Complete-Tests -Suite 'Test-Repair'
