<#
    .SYNOPSIS
        Loads software catalog entries and installs selected packages via WinGet or verified direct vendor MSI.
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

function Get-SoftwareEntryById {
    param([Parameter(Mandatory)][string]$PackageId)

    foreach ($entry in (Import-SoftwareFromJson)) {
        if ($entry.PackageId -eq $PackageId) {
            return $entry
        }
    }
    return $null
}

function Get-SoftwareDisplayName {
    param([Parameter(Mandatory)][string]$PackageId)

    $entry = Get-SoftwareEntryById -PackageId $PackageId
    if ($entry -and -not [string]::IsNullOrWhiteSpace([string]$entry.DisplayName)) {
        return [string]$entry.DisplayName
    }
    return $PackageId
}

function Test-LocalSoftwareInstalled {
    param($Entry)

    if (-not $Entry) { return $false }

    if ($Entry.DetectExePaths) {
        foreach ($rawPath in @($Entry.DetectExePaths)) {
            if ([string]::IsNullOrWhiteSpace([string]$rawPath)) { continue }
            $expanded = [Environment]::ExpandEnvironmentVariables([string]$rawPath)
            if (Test-Path -LiteralPath $expanded -PathType Leaf) {
                return $true
            }
        }
    }

    if ($Entry.DetectUninstallNames) {
        $uninstallRoots = @(
            'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
            'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
            'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*'
        )
        $targetNames = @($Entry.DetectUninstallNames | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
        if ($targetNames.Count -gt 0) {
            foreach ($root in $uninstallRoots) {
                $items = Get-ItemProperty -Path $root -ErrorAction SilentlyContinue
                foreach ($item in $items) {
                    $dn = [string]$item.DisplayName
                    if ([string]::IsNullOrWhiteSpace($dn)) { continue }
                    foreach ($target in $targetNames) {
                        if ($dn -ieq $target -or $dn -ilike "$target *") {
                            return $true
                        }
                    }
                }
            }
        }
    }

    return $false
}

function Test-SoftwareEntryInstalled {
    param(
        $Entry,
        [string]$PackageId,
        $InstalledList = $null
    )

    if ($Entry -and (Test-LocalSoftwareInstalled -Entry $Entry)) {
        return $true
    }

    $id = if (-not [string]::IsNullOrWhiteSpace($PackageId)) { $PackageId } elseif ($Entry) { [string]$Entry.PackageId } else { '' }
    if (-not [string]::IsNullOrWhiteSpace($id) -and $null -ne $InstalledList) {
        return (Test-AppInWingetList -appId $id -InstalledList $InstalledList)
    }

    return $false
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
        [int]$TimeoutSeconds = 300,
        [string]$Locale = $null
    )

    $result = Invoke-NonBlocking -ScriptBlock {
        param($id, $targetLocale)
        $wingetArgs = @('install', '--id', $id, '-e', '--source', 'winget', '--silent', '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity')
        if (-not [string]::IsNullOrWhiteSpace($targetLocale)) {
            $wingetArgs += @('--locale', $targetLocale)
        }
        $output = @(& winget @wingetArgs 2>&1)
        return [PSCustomObject]@{
            ExitCode = $LASTEXITCODE
            Output   = $output
        }
    } -ArgumentList $PackageId, $Locale -TimeoutSeconds $TimeoutSeconds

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

function Install-VerifiedMsiFromUrl {
    param(
        [Parameter(Mandatory)][string]$PackageId,
        [Parameter(Mandatory)][string]$DisplayName,
        [Parameter(Mandatory)][string]$Url,
        [Parameter(Mandatory)][string]$FileName,
        [string]$ExpectedSigner = $null,
        [string]$ExpectedSha256 = $null,
        [int]$TimeoutSeconds = 480
    )

    $result = Invoke-NonBlocking -ScriptBlock {
        param($downloadUrl, $msiFileName, $signer, $sha256)
        $ProgressPreference = 'SilentlyContinue'
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

        $msiPath = Join-Path $env:TEMP ("Win11Debloat_{0}_{1}" -f [guid]::NewGuid().ToString('N'), $msiFileName)
        try {
            Invoke-WebRequest -Uri $downloadUrl -OutFile $msiPath -UseBasicParsing -ErrorAction Stop

            if (-not [string]::IsNullOrWhiteSpace($sha256)) {
                $actualHash = (Get-FileHash -LiteralPath $msiPath -Algorithm SHA256 -ErrorAction Stop).Hash
                if ($actualHash -ine $sha256) {
                    return [PSCustomObject]@{
                        Success  = $false
                        ExitCode = $null
                        Message  = "SHA-256 hash verification failed (Expected=$sha256, Actual=$actualHash)."
                    }
                }
            }

            if (-not [string]::IsNullOrWhiteSpace($signer)) {
                $sig = Get-AuthenticodeSignature -LiteralPath $msiPath -ErrorAction Stop
                if ($sig.Status -ne 'Valid' -or -not $sig.SignerCertificate -or ($sig.SignerCertificate.Subject -notmatch [regex]::Escape($signer))) {
                    $subject = if ($sig.SignerCertificate) { $sig.SignerCertificate.Subject } else { '<none>' }
                    return [PSCustomObject]@{
                        Success  = $false
                        ExitCode = $null
                        Message  = "Authenticode signature check failed (Status=$($sig.Status), Subject=$subject)."
                    }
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
    } -ArgumentList $Url, $FileName, $ExpectedSigner, $ExpectedSha256 -TimeoutSeconds $TimeoutSeconds

    if ($result -and $result.Success) {
        Write-Host "Successfully installed $DisplayName via official MSI." -ForegroundColor Green
        return $true
    }

    if ($result -and $result.Message) {
        Write-Warning "MSI installation failed for $DisplayName ($PackageId): $($result.Message)"
    }
    elseif ($result) {
        Write-Warning "MSI installer failed for $DisplayName ($PackageId). msiexec exit code: $($result.ExitCode)"
    }
    return $false
}

function Resolve-GitHubReleaseMsiAsset {
    param(
        [Parameter(Mandatory)][string]$Repo,
        [string]$AssetPrefix = ''
    )

    $archSuffix = if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'aarch64' } else { 'x86_64' }
    $assetPattern = "^$([regex]::Escape($AssetPrefix)).*-$([regex]::Escape($archSuffix))\.msi$"

    $resolved = Invoke-NonBlocking -ScriptBlock {
        param($repoSlug, $pattern, $prefix, $arch)
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

        # Try GitHub API first so we get exact asset name and optional sha256 digest
        try {
            $release = Invoke-RestMethod -Uri "https://api.github.com/repos/$repoSlug/releases/latest" -Headers @{ 'User-Agent' = 'Win11Debloat-Pro' } -TimeoutSec 20 -ErrorAction Stop
            if ($release -and $release.assets) {
                foreach ($asset in $release.assets) {
                    if ($asset.name -match $pattern -and $asset.browser_download_url) {
                        $sha256 = $null
                        if ($asset.digest -and $asset.digest -match '^sha256:([0-9a-fA-F]{64})$') {
                            $sha256 = $Matches[1]
                        }
                        return [PSCustomObject]@{
                            Url      = [string]$asset.browser_download_url
                            FileName = [string]$asset.name
                            Sha256   = $sha256
                        }
                    }
                }
            }
        }
        catch { }

        # Fallback: follow releases/latest redirect without consuming GitHub REST API quota
        $req = [System.Net.HttpWebRequest]::Create("https://github.com/$repoSlug/releases/latest")
        $req.Method = 'HEAD'
        $req.AllowAutoRedirect = $true
        $req.UserAgent = 'Win11Debloat-Pro'
        $req.Timeout = 20000
        $resp = $req.GetResponse()
        try {
            $finalUri = $resp.ResponseUri.AbsoluteUri
        }
        finally {
            $resp.Close()
        }

        if ($finalUri -match '/releases/tag/([^/?#]+)$') {
            $tag = $Matches[1]
            $ver = $tag.TrimStart('v')
            $fileName = "$prefix$ver-$arch.msi"
            return [PSCustomObject]@{
                Url      = "https://github.com/$repoSlug/releases/download/$tag/$fileName"
                FileName = $fileName
                Sha256   = $null
            }
        }

        return $null
    } -ArgumentList $Repo, $assetPattern, $AssetPrefix, $archSuffix -TimeoutSeconds 30

    if ($resolved -and $resolved.Url -match '^https://(github\.com|objects\.githubusercontent\.com|release-assets\.githubusercontent\.com)/') {
        return $resolved
    }

    return $null
}

function Install-GitHubReleasePackage {
    param(
        [Parameter(Mandatory)]$Entry,
        [int]$TimeoutSeconds = 480
    )

    $packageId = [string]$Entry.PackageId
    $displayName = Get-SoftwareDisplayName -PackageId $packageId

    if ($script:Params -and $script:Params.ContainsKey('WhatIf')) {
        Write-Host "[WhatIf] Install $displayName ($packageId) via GitHub Release MSI ($($Entry.GitHubRepo))" -ForegroundColor Cyan
        return $true
    }

    if (Test-LocalSoftwareInstalled -Entry $Entry) {
        Write-Host "$displayName is already installed." -ForegroundColor DarkGray
        return $true
    }

    Write-Host "Installing $displayName via official GitHub Release..."
    try {
        $asset = Resolve-GitHubReleaseMsiAsset -Repo ([string]$Entry.GitHubRepo) -AssetPrefix ([string]$Entry.AssetPrefix)
        if (-not $asset) {
            Write-Warning "Unable to resolve the latest Windows MSI release for $displayName ($($Entry.GitHubRepo))."
            return $false
        }

        return (Install-VerifiedMsiFromUrl -PackageId $packageId -DisplayName $displayName -Url $asset.Url -FileName $asset.FileName -ExpectedSha256 $asset.Sha256 -TimeoutSeconds $TimeoutSeconds)
    }
    catch {
        Write-Warning "Failed to install $displayName ($packageId): $($_.Exception.Message)"
        return $false
    }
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

    return (Install-VerifiedMsiFromUrl -PackageId $PackageId -DisplayName $DisplayName -Url $spec.Url -FileName $spec.FileName -ExpectedSigner $spec.ExpectedSigner -TimeoutSeconds $TimeoutSeconds)
}

function Install-WingetPackage {
    param(
        [Parameter(Mandatory)][string]$PackageId,
        [int]$TimeoutSeconds = 300
    )

    $entry = Get-SoftwareEntryById -PackageId $PackageId
    $displayName = Get-SoftwareDisplayName -PackageId $PackageId
    $locale = if ($entry -and -not [string]::IsNullOrWhiteSpace([string]$entry.WingetLocale)) { [string]$entry.WingetLocale } else { $null }

    if ($script:Params -and $script:Params.ContainsKey('WhatIf')) {
        Write-Host "[WhatIf] Install software via WinGet: $displayName ($PackageId)" -ForegroundColor Cyan
        return $true
    }

    Write-Host "Installing $displayName ($PackageId)..."

    try {
        $attempt = Invoke-WingetInstallAttempt -PackageId $PackageId -TimeoutSeconds $TimeoutSeconds -Locale $locale
        $outcome = Get-WingetInstallAttemptOutcome -Attempt $attempt

        if ($outcome -eq 'HashMismatch') {
            Write-Host "WinGet installer hash mismatch for $displayName; updating WinGet source and retrying..." -ForegroundColor Yellow
            $null = Invoke-NonBlocking -ScriptBlock {
                & winget source update --name winget --disable-interactivity 2>&1 | Out-Null
            } -TimeoutSeconds 60

            $attempt = Invoke-WingetInstallAttempt -PackageId $PackageId -TimeoutSeconds $TimeoutSeconds -Locale $locale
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

    $needsWinget = $false
    $wingetReady = $false
    foreach ($packageId in $packageList) {
        $entry = Get-SoftwareEntryById -PackageId $packageId
        if (-not $entry -or $entry.InstallMethod -ne 'GitHubRelease') {
            $needsWinget = $true
            break
        }
    }

    if ($needsWinget) {
        $wingetReady = Ensure-WingetReady
        if (-not $wingetReady) {
            Write-Warning "WinGet is not ready; WinGet-based software installations will be skipped."
        }
    }

    $failuresBefore = [int]$script:AppInstallFailures
    $index = 0
    $total = $packageList.Count

    foreach ($packageId in $packageList) {
        if ($script:CancelRequested) { return $false }

        $index++
        $entry = Get-SoftwareEntryById -PackageId $packageId
        $displayName = Get-SoftwareDisplayName -PackageId $packageId

        if ($script:ApplySubStepCallback -and $total -gt 0) {
            & $script:ApplySubStepCallback (Get-Translation -Key 'InstallingSoftwareSubStep' -FormatArgs @($displayName, $index, $total)) $index $total
        }

        if ($entry -and $entry.InstallMethod -eq 'GitHubRelease') {
            if (-not (Install-GitHubReleasePackage -Entry $entry)) {
                $script:AppInstallFailures++
            }
            continue
        }

        if (-not $wingetReady -or -not (Install-WingetPackage -PackageId $packageId)) {
            $script:AppInstallFailures++
        }
    }

    return ([int]$script:AppInstallFailures -eq $failuresBefore)
}
