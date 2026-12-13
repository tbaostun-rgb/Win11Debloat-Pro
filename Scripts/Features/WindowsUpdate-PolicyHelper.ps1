<#
    .SYNOPSIS
        Configures Windows Update for Business policies to lock the current Windows release
        and allow only monthly quality/security updates (delayed 4 days) while deferring
        major feature updates for 365 days (effective on Pro/Enterprise/Education).
#>

$script:WuPolicyRegPath = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'

function Get-CurrentWindowsReleaseInfo {
    $cv = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction SilentlyContinue
    $displayVer = if ($cv -and -not [string]::IsNullOrWhiteSpace([string]$cv.DisplayVersion)) {
        [string]$cv.DisplayVersion
    }
    elseif ($cv -and -not [string]::IsNullOrWhiteSpace([string]$cv.ReleaseId)) {
        [string]$cv.ReleaseId
    }
    else {
        $null
    }

    $build = Get-CurrentWindowsBuild
    $productVer = if ($build -ge 22000) { 'Windows 11' } else { 'Windows 10' }
    $editionId = if ($cv -and $cv.EditionID) { [string]$cv.EditionID } else { '' }

    return [PSCustomObject]@{
        ProductVersion = $productVer
        DisplayVersion = $displayVer
        EditionID      = $editionId
        IsHomeEdition  = ($editionId -match '^Core')
    }
}

function Test-SecurityUpdatesOnlyApplied {
    $props = Get-ItemProperty -LiteralPath $script:WuPolicyRegPath -ErrorAction SilentlyContinue
    if (-not $props) { return $false }

    $rel = Get-CurrentWindowsReleaseInfo
    if ([string]::IsNullOrWhiteSpace($rel.DisplayVersion)) { return $false }

    return (
        ($props.TargetReleaseVersion -eq 1) -and
        ([string]$props.TargetReleaseVersionInfo -eq $rel.DisplayVersion) -and
        ([string]$props.ProductVersion -eq $rel.ProductVersion) -and
        ($props.DeferFeatureUpdates -eq 1) -and
        ($props.DeferFeatureUpdatesPeriodInDays -eq 365) -and
        ($props.DeferQualityUpdates -eq 1) -and
        ($props.DeferQualityUpdatesPeriodInDays -eq 4)
    )
}

function Invoke-SecurityUpdatesOnlyApply {
    $rel = Get-CurrentWindowsReleaseInfo
    if ([string]::IsNullOrWhiteSpace($rel.DisplayVersion)) {
        Write-Warning "Unable to determine current Windows DisplayVersion; cannot lock target release version."
        return $false
    }

    if ($script:Params -and $script:Params.ContainsKey('WhatIf')) {
        Write-Host "[WhatIf] Lock Windows Update to $($rel.ProductVersion) $($rel.DisplayVersion) (Feature updates +365d, Quality/Security updates +4d)" -ForegroundColor Cyan
        return $true
    }

    if ($rel.IsHomeEdition) {
        Write-Warning "Detected Windows Home edition ($($rel.EditionID)): Windows Home ignores Windows Update for Business policies (Pro/Enterprise/Education required). Writing registry values anyway."
    }

    try {
        if (-not (Test-Path -LiteralPath $script:WuPolicyRegPath)) {
            New-Item -Path $script:WuPolicyRegPath -Force -ErrorAction Stop | Out-Null
        }

        Set-ItemProperty -LiteralPath $script:WuPolicyRegPath -Name 'ProductVersion' -Value $rel.ProductVersion -Type String -Force -ErrorAction Stop
        Set-ItemProperty -LiteralPath $script:WuPolicyRegPath -Name 'TargetReleaseVersion' -Value 1 -Type DWord -Force -ErrorAction Stop
        Set-ItemProperty -LiteralPath $script:WuPolicyRegPath -Name 'TargetReleaseVersionInfo' -Value $rel.DisplayVersion -Type String -Force -ErrorAction Stop
        Set-ItemProperty -LiteralPath $script:WuPolicyRegPath -Name 'DeferFeatureUpdates' -Value 1 -Type DWord -Force -ErrorAction Stop
        Set-ItemProperty -LiteralPath $script:WuPolicyRegPath -Name 'DeferFeatureUpdatesPeriodInDays' -Value 365 -Type DWord -Force -ErrorAction Stop
        Set-ItemProperty -LiteralPath $script:WuPolicyRegPath -Name 'DeferQualityUpdates' -Value 1 -Type DWord -Force -ErrorAction Stop
        Set-ItemProperty -LiteralPath $script:WuPolicyRegPath -Name 'DeferQualityUpdatesPeriodInDays' -Value 4 -Type DWord -Force -ErrorAction Stop

        Write-Host "Locked Windows Update to $($rel.ProductVersion) $($rel.DisplayVersion) (feature updates deferred 365 days; security/quality updates delayed 4 days)." -ForegroundColor Green
        return $true
    }
    catch {
        Write-Warning "Failed to configure Windows Update security-only policies: $($_.Exception.Message)"
        return $false
    }
}

function Invoke-SecurityUpdatesOnlyUndo {
    if ($script:Params -and $script:Params.ContainsKey('WhatIf')) {
        Write-Host "[WhatIf] Remove TargetReleaseVersion and deferral policies from '$($script:WuPolicyRegPath)'" -ForegroundColor Cyan
        return $true
    }

    if (-not (Test-Path -LiteralPath $script:WuPolicyRegPath)) {
        return $true
    }

    try {
        $valueNames = @(
            'ProductVersion',
            'TargetReleaseVersion',
            'TargetReleaseVersionInfo',
            'DeferFeatureUpdates',
            'DeferFeatureUpdatesPeriodInDays',
            'DeferQualityUpdates',
            'DeferQualityUpdatesPeriodInDays'
        )
        foreach ($name in $valueNames) {
            Remove-ItemProperty -LiteralPath $script:WuPolicyRegPath -Name $name -ErrorAction SilentlyContinue
        }
        return $true
    }
    catch {
        Write-Warning "Failed to remove Windows Update security-only policies: $($_.Exception.Message)"
        return $false
    }
}
