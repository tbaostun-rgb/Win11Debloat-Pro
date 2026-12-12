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

$script:DirectSignedInstallerFallbacks = @{
    'Google.Chrome' = @{
        Url            = 'https://dl.google.com/dl/chrome/install/googlechromestandaloneenterprise64.msi'
        FileName       = 'googlechromestandaloneenterprise64.msi'
        ExpectedSigner = 'Google LLC'
    }
}

function Invoke-WingetInstallAttempt {
    param(
        [Parameter(Mandatory)][string]$PackageId,
        [int]$TimeoutSeconds = 300
    )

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

    return [PSCustomObject]@{
        ExitCode    = $exitCode
        OutputLines = $outputLines
        OutputText  = ($outputLines -join "`n")
    }
}

function Get-WingetInstallAttemptOutcome {
    param([Parameter(Mandatory)]$Attempt)

    $codeText = [string]$Attempt.ExitCode
    if ($Attempt.ExitCode -eq 0 -or $Attempt.ExitCode -eq 3010) {
        return 'Installed'
    }

    # APPINSTALLER_CLI_ERROR_NO_APPLICABLE_UPGRADE (-1978335189 / 0x8A15002B) or already installed
    if ($codeText -eq '-1978335189' -or
        $codeText -match '^0x0?8A15002B$' -or
        $Attempt.OutputText -match 'Found an existing package already installed|No applicable upgrade found|No newer package versions are available') {
        return 'AlreadyInstalled'
    }

    # APPINSTALLER_CLI_ERROR_INSTALLER_HASH_MISMATCH (-1978335215 / 0x8A150011)
    if ($codeText -eq '-1978335215' -or
        $codeText -match '^0x0?8A150011$' -or
        $Attempt.OutputText -match 'Installer hash does not match') {
        return 'HashMismatch'
    }

    return 'Failed'
}

function Install-DirectSignedPackageFallback {
    param(
        [Parameter(Mandatory)][string]$PackageId,
        [Parameter(Mandatory)][string]$DisplayName,
        [int]$TimeoutSeconds = 480
    )

    if (-not $script:DirectSignedInstallerFallbacks.ContainsKey($PackageId)) {
        return $false
    }

    $spec = $script:DirectSignedInstallerFallbacks[$PackageId]
    Write-Host "Falling back to direct signed vendor installer for $DisplayName..." -ForegroundColor Yellow

    $result = Invoke-NonBlocking -ScriptBlock {
        param($url, $fileName, $expectedSigner)
        $ProgressPreference = 'SilentlyContinue'
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

        $msiPath = Join-Path $env:TEMP ("Win11Debloat_{0}_{1}" -f [guid]::NewGuid().ToString('N'), $fileName)
        try {
            Invoke-WebRequest -Uri $url -OutFile $msiPath -UseBasicParsing -ErrorAction Stop

            $sig = Get-AuthenticodeSignature -LiteralPath $msiPath -ErrorAction Stop
            if ($sig.Status -ne 'Valid' -or -not $sig.SignerCertificate -or ($sig.SignerCertificate.Subject -notmatch [regex]::Escape($expectedSigner))) {
                $subject = if ($sig.SignerCertificate) { $sig.SignerCertificate.Subject } else { '<none>' }
                return [PSCustomObject]@{
                    Success  = $false
                    ExitCode = $null
                    Message  = "Authenticode signature check failed (Status=$($sig.Status), Subject=$subject)."
                }
            }

            $proc = Start-Process -FilePath 'msiexec.exe' -ArgumentList "/i `"$msiPath`" /qn /norestart" -Wait -PassThru -NoNewWindow
            return [PSCustomObject]@{
                Success  = ($proc.ExitCode -eq 0 -or $proc.ExitCode -eq 3010)
                ExitCode = $proc.ExitCode
                Message  = $null
            }
        }
        finally {
            if (Test-Path -LiteralPath $msiPath) {
                Remove-Item -LiteralPath $msiPath -Force -ErrorAction SilentlyContinue
            }
        }
    } -ArgumentList $spec.Url, $spec.FileName, $spec.ExpectedSigner -TimeoutSeconds $TimeoutSeconds

    if ($result -and $result.Success) {
        Write-Host "Successfully installed $DisplayName via verified vendor MSI." -ForegroundColor Green
        return $true
    }

    if ($result -and $result.Message) {
        Write-Warning "Direct fallback failed for $DisplayName ($PackageId): $($result.Message)"
    }
    elseif ($result) {
        Write-Warning "Direct fallback installer failed for $DisplayName ($PackageId). msiexec exit code: $($result.ExitCode)"
    }
    return $false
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
        $attempt = Invoke-WingetInstallAttempt -PackageId $PackageId -TimeoutSeconds $TimeoutSeconds
        $outcome = Get-WingetInstallAttemptOutcome -Attempt $attempt

        if ($outcome -eq 'HashMismatch') {
            Write-Host "WinGet installer hash mismatch for $displayName; updating WinGet source and retrying..." -ForegroundColor Yellow
            $null = Invoke-NonBlocking -ScriptBlock {
                & winget source update --name winget --disable-interactivity 2>&1 | Out-Null
            } -TimeoutSeconds 60

            $attempt = Invoke-WingetInstallAttempt -PackageId $PackageId -TimeoutSeconds $TimeoutSeconds
            $outcome = Get-WingetInstallAttemptOutcome -Attempt $attempt
        }

        if ($outcome -eq 'Installed') {
            Write-Host "Successfully installed $displayName." -ForegroundColor Green
            return $true
        }

        if ($outcome -eq 'AlreadyInstalled') {
            Write-Host "$displayName is already installed and up to date." -ForegroundColor DarkGray
            return $true
        }

        if ($outcome -eq 'HashMismatch' -and (Install-DirectSignedPackageFallback -PackageId $PackageId -DisplayName $displayName)) {
            return $true
        }

        Write-Warning "Failed to install $displayName ($PackageId). WinGet exit code: $($attempt.ExitCode)"
        foreach ($line in ($attempt.OutputLines | Select-Object -Last 8)) {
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
