<#
    .SYNOPSIS
        Ensures WinGet is installed and meets the minimum version required for app installation.

    .DESCRIPTION
        Checks whether `winget` is available and at least v1.7.0 (aligned with WinScript's
        verified bootstrap flow). If missing or outdated, downloads the official App Installer
        bundle from https://aka.ms/getwinget and installs it non-blockingly, then enables
        BypassCertificatePinningForMicrosoftStore as a best-effort safeguard.

    .OUTPUTS
        System.Boolean. $true if WinGet is ready for use; otherwise $false.
#>
function Get-ParsedWingetVersion {
    param([string]$RawVersion)

    if ([string]::IsNullOrWhiteSpace($RawVersion)) { return $null }
    if ($RawVersion -match 'v?(\d+\.\d+\.\d+(?:\.\d+)?)') {
        try {
            return [version]$Matches[1]
        }
        catch {
            return $null
        }
    }
    return $null
}

function Ensure-WingetReady {
    param(
        [version]$MinimumVersion = [version]'1.7.0',
        [int]$TimeoutSeconds = 180
    )

    if ($script:Params -and $script:Params.ContainsKey('WhatIf')) {
        Write-Host "[WhatIf] Verify WinGet >= $MinimumVersion and enable BypassCertificatePinningForMicrosoftStore" -ForegroundColor Cyan
        return $true
    }

    $wingetCmd = Get-Command winget -ErrorAction SilentlyContinue
    $needsInstallOrUpgrade = $true

    if ($wingetCmd) {
        try {
            $rawVersion = (& winget -v 2>$null | Out-String).Trim()
            $parsedVersion = Get-ParsedWingetVersion -RawVersion $rawVersion
            if ($parsedVersion -and $parsedVersion -ge $MinimumVersion) {
                $needsInstallOrUpgrade = $false
                Write-Verbose "WinGet $parsedVersion meets minimum version $MinimumVersion."
            }
            else {
                Write-Host "WinGet version '$rawVersion' is older than $MinimumVersion; upgrading WinGet..." -ForegroundColor Yellow
            }
        }
        catch {
            Write-Warning "Failed to query WinGet version: $($_.Exception.Message)"
        }
    }
    else {
        Write-Host "WinGet was not found; installing App Installer (WinGet)..." -ForegroundColor Yellow
    }

    if ($needsInstallOrUpgrade) {
        try {
            $bootstrapSucceeded = Invoke-NonBlocking -ScriptBlock {
                $ProgressPreference = 'SilentlyContinue'
                [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
                $bundlePath = Join-Path $env:TEMP ("WinGetBootstrap_{0}.msixbundle" -f [guid]::NewGuid().ToString('N'))
                try {
                    Invoke-WebRequest -Uri 'https://aka.ms/getwinget' -OutFile $bundlePath -UseBasicParsing -ErrorAction Stop
                    Add-AppPackage -ForceApplicationShutdown -Path $bundlePath -ErrorAction Stop
                    return $true
                }
                finally {
                    if (Test-Path -LiteralPath $bundlePath) {
                        Remove-Item -LiteralPath $bundlePath -Force -ErrorAction SilentlyContinue
                    }
                }
            } -TimeoutSeconds $TimeoutSeconds

            if (-not $bootstrapSucceeded) {
                Write-Warning "WinGet bootstrap did not complete successfully."
                return $false
            }
        }
        catch {
            Write-Warning "Failed to install or upgrade WinGet: $($_.Exception.Message)"
            return $false
        }
    }

    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
        Write-Warning "WinGet command is still unavailable after bootstrap attempt."
        $script:WingetInstalled = $false
        return $false
    }

    $script:WingetInstalled = $true

    try {
        $null = Invoke-NonBlocking -ScriptBlock {
            & winget settings --enable BypassCertificatePinningForMicrosoftStore 2>&1 | Out-Null
        } -TimeoutSeconds 20
    }
    catch {
        Write-Verbose "Unable to enable BypassCertificatePinningForMicrosoftStore: $($_.Exception.Message)"
    }

    return $true
}
