<#
    .SYNOPSIS
        Loads software catalog entries and installs selected packages via WinGet.
#>
function Import-SoftwareFromJson {
    param(
        [string]$FilePath = $script:SoftwareListFilePath
    )

    if ([string]::IsNullOrWhiteSpace($FilePath) -or -not (Test-Path -LiteralPath $FilePath -PathType Leaf)) {
        return @()
    }

    $data = Import-JsonFile -filePath $FilePath -expectedVersion '1.0' -optionalFile
    if (-not $data -or -not $data.Apps) {
        return @()
    }

    return @($data.Apps | Where-Object { $_ -and -not [string]::IsNullOrWhiteSpace([string]$_.PackageId) })
}

function Get-SoftwareDisplayName {
    param([Parameter(Mandatory)][string]$PackageId)

    foreach ($entry in (Import-SoftwareFromJson)) {
        if ($entry.PackageId -eq $PackageId -and -not [string]::IsNullOrWhiteSpace([string]$entry.DisplayName)) {
            return [string]$entry.DisplayName
        }
    }
    return $PackageId
}

function Install-WingetPackage {
    param(
        [Parameter(Mandatory)][string]$PackageId,
        [int]$TimeoutSeconds = 300
    )

    $displayName = Get-SoftwareDisplayName -PackageId $PackageId

    if ($script:Params -and $script:Params.ContainsKey('WhatIf')) {
        Write-Host "[WhatIf] Install software via WinGet: $displayName ($PackageId)" -ForegroundColor Cyan
        return $true
    }

    Write-Host "Installing $displayName ($PackageId)..."

    try {
        $result = Invoke-NonBlocking -ScriptBlock {
            param($id)
            $output = @(& winget install --id $id -e --source winget --silent --accept-package-agreements --accept-source-agreements --disable-interactivity 2>&1)
            return [PSCustomObject]@{
                ExitCode = $LASTEXITCODE
                Output   = $output
            }
        } -ArgumentList $PackageId -TimeoutSeconds $TimeoutSeconds

        $exitCode = if ($result) { $result.ExitCode } else { $null }
        $outputLines = if ($result -and $result.Output) {
            @($result.Output | ForEach-Object { if ($null -ne $_) { $_.ToString() } } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        }
        else {
            @()
        }
        $outputText = $outputLines -join "`n"

        # 0 = installed, 3010 = installed (reboot required)
        if ($exitCode -eq 0 -or $exitCode -eq 3010) {
            Write-Host "Successfully installed $displayName." -ForegroundColor Green
            return $true
        }

        # APPINSTALLER_CLI_ERROR_NO_APPLICABLE_UPGRADE (-1978335189 / 0x8A15002B) or already installed
        $alreadyInstalled = ([string]$exitCode -eq '-1978335189') -or
            ([string]$exitCode -match '^0x0?8A15002B$') -or
            ($outputText -match 'Found an existing package already installed|No applicable upgrade found|No newer package versions are available')

        if ($alreadyInstalled) {
            Write-Host "$displayName is already installed and up to date." -ForegroundColor DarkGray
            return $true
        }

        Write-Warning "Failed to install $displayName ($PackageId). WinGet exit code: $exitCode"
        foreach ($line in ($outputLines | Select-Object -Last 8)) {
            Write-Host "  $line" -ForegroundColor DarkGray
        }
        return $false
    }
    catch {
        Write-Warning "Failed to install $displayName ($PackageId): $($_.Exception.Message)"
        return $false
    }
}

function Install-SelectedSoftware {
    param(
        [Parameter(Mandatory)][string[]]$Packages
    )

    $packageList = @($Packages | ForEach-Object { $_.Trim() } | Where-Object { $_ } | Select-Object -Unique)
    if ($packageList.Count -eq 0) {
        return $true
    }

    if (-not (Ensure-WingetReady)) {
        Write-Warning "WinGet is not ready; skipping software installation."
        $script:AppInstallFailures += $packageList.Count
        return $false
    }

    $failuresBefore = [int]$script:AppInstallFailures
    $index = 0
    $total = $packageList.Count

    foreach ($packageId in $packageList) {
        if ($script:CancelRequested) { return $false }

        $index++
        $displayName = Get-SoftwareDisplayName -PackageId $packageId

        if ($script:ApplySubStepCallback -and $total -gt 0) {
            & $script:ApplySubStepCallback (Get-Translation -Key 'InstallingSoftwareSubStep' -FormatArgs @($displayName, $index, $total)) $index $total
        }

        if (-not (Install-WingetPackage -PackageId $packageId)) {
            $script:AppInstallFailures++
        }
    }

    return ([int]$script:AppInstallFailures -eq $failuresBefore)
}
