# Service-Management.ps1
# Loads curated Windows service catalog, inspects current startup types, snapshots pre-change state, applies changes, and restores backups.

function Import-ServicesFromJson {
    param(
        [string]$FilePath = $script:ServicesListFilePath
    )

    if ([string]::IsNullOrWhiteSpace($FilePath) -or -not (Test-Path -LiteralPath $FilePath -PathType Leaf)) {
        return @()
    }

    $data = Import-JsonFile -filePath $FilePath -expectedVersion '1.0' -optionalFile
    if (-not $data -or -not $data.Services) {
        return @()
    }

    return @($data.Services | Where-Object { $_ -and -not [string]::IsNullOrWhiteSpace([string]$_.ServiceName) })
}

function Get-ServiceBackupsDirectory {
    $baseDir = if (-not [string]::IsNullOrWhiteSpace($script:RegistryBackupsPath)) {
        $script:RegistryBackupsPath
    }
    elseif (-not [string]::IsNullOrWhiteSpace($script:UserDataPath)) {
        Join-Path $script:UserDataPath 'Backups'
    }
    else {
        Join-Path $PSScriptRoot '..\..\Backups'
    }
    return (Join-Path $baseDir 'Services')
}

function Get-ServiceCurrentStartupInfo {
    param(
        [Parameter(Mandatory)][string]$ServiceName
    )

    $regPath = "HKLM:\SYSTEM\CurrentControlSet\Services\$ServiceName"
    if (-not (Test-Path -LiteralPath $regPath)) {
        return [PSCustomObject]@{
            ServiceName      = $ServiceName
            Exists           = $false
            Start            = $null
            DelayedAutostart = $null
            StartupLabel     = 'NotInstalled'
        }
    }

    try {
        $props = Get-ItemProperty -LiteralPath $regPath -ErrorAction Stop
        $startVal = if ($null -ne $props.Start) { [int]$props.Start } else { $null }
        $delayedVal = if ($null -ne $props.DelayedAutostart) { [int]$props.DelayedAutostart } else { $null }

        $label = switch ($startVal) {
            2 { if ($delayedVal -eq 1) { 'AutomaticDelayed' } else { 'Automatic' } }
            3 { 'Manual' }
            4 { 'Disabled' }
            default { 'Unknown' }
        }

        return [PSCustomObject]@{
            ServiceName      = $ServiceName
            Exists           = $true
            Start            = $startVal
            DelayedAutostart = $delayedVal
            StartupLabel     = $label
        }
    }
    catch {
        return [PSCustomObject]@{
            ServiceName      = $ServiceName
            Exists           = $false
            Start            = $null
            DelayedAutostart = $null
            StartupLabel     = 'Unknown'
        }
    }
}

function ConvertTo-ServiceActionList {
    param(
        [Parameter(Mandatory)][string]$ServiceChangesSpec
    )

    $actions = @()
    foreach ($part in ($ServiceChangesSpec -split ',')) {
        $trimmed = $part.Trim()
        if ([string]::IsNullOrWhiteSpace($trimmed)) { continue }
        $kv = $trimmed -split '=', 2
        if ($kv.Count -ne 2) { continue }

        $name = $kv[0].Trim()
        $mode = $kv[1].Trim()
        if ([string]::IsNullOrWhiteSpace($name) -or $mode -notin @('Automatic', 'Manual', 'Disabled')) {
            continue
        }

        $actions += [PSCustomObject]@{
            ServiceName = $name
            TargetMode  = $mode
        }
    }
    return @($actions)
}

function Backup-SelectedServices {
    param(
        [Parameter(Mandatory)][string[]]$ServiceNames
    )

    if ($script:Params -and $script:Params.ContainsKey('WhatIf')) {
        Write-Host "[WhatIf] Save pre-change service startup snapshot for $($ServiceNames.Count) service(s)." -ForegroundColor Cyan
        return $null
    }

    $backupDir = Get-ServiceBackupsDirectory
    if (-not (Test-Path -LiteralPath $backupDir)) {
        New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
    }

    $entries = @()
    foreach ($svcName in ($ServiceNames | Select-Object -Unique)) {
        $info = Get-ServiceCurrentStartupInfo -ServiceName $svcName
        if ($info.Exists -and $null -ne $info.Start) {
            $entries += @{
                ServiceName      = $svcName
                Start            = $info.Start
                DelayedAutostart = $info.DelayedAutostart
                StartupLabel     = $info.StartupLabel
            }
        }
    }

    if ($entries.Count -eq 0) {
        return $null
    }

    $timestamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $backupPath = Join-Path $backupDir "Services_$timestamp.json"
    $payload = @{
        Version   = '1.0'
        CreatedAt = (Get-Date).ToString('o')
        Services  = $entries
    }

    if (Save-ToFile -Config $payload -FilePath $backupPath) {
        Write-Host "Saved service startup backup to $backupPath" -ForegroundColor DarkGray
        return $backupPath
    }

    Write-Warning "Failed to save service backup snapshot at '$backupPath'."
    return $null
}

function Get-LatestServiceBackup {
    $backupDir = Get-ServiceBackupsDirectory
    if (-not (Test-Path -LiteralPath $backupDir -PathType Container)) {
        return $null
    }

    $latest = Get-ChildItem -LiteralPath $backupDir -Filter 'Services_*.json' -File -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending |
        Select-Object -First 1
    return $latest
}

function Set-SingleWindowsServiceStartup {
    param(
        [Parameter(Mandatory)][string]$ServiceName,
        [Parameter(Mandatory)][ValidateSet('Automatic', 'Manual', 'Disabled')][string]$TargetMode,
        $DelayedAutostart = $null
    )

    if ($script:Params -and $script:Params.ContainsKey('WhatIf')) {
        Write-Host "[WhatIf] Set service '$ServiceName' startup type to $TargetMode" -ForegroundColor Cyan
        return $true
    }

    $info = Get-ServiceCurrentStartupInfo -ServiceName $ServiceName
    if (-not $info.Exists) {
        Write-Host "Service '$ServiceName' is not present on this system; skipping." -ForegroundColor DarkGray
        return $true
    }

    $targetStart = switch ($TargetMode) {
        'Automatic' { 2 }
        'Manual'    { 3 }
        'Disabled'  { 4 }
    }

    try {
        $result = Invoke-NonBlocking -ScriptBlock {
            param($name, $mode, $startVal, $delayedVal)
            $errors = @()
            try {
                Set-Service -Name $name -StartupType $mode -ErrorAction Stop
            }
            catch {
                # Fallback to registry Start value for protected/per-user template services where Set-Service is blocked
                $regPath = "HKLM:\SYSTEM\CurrentControlSet\Services\$name"
                try {
                    Set-ItemProperty -LiteralPath $regPath -Name 'Start' -Value $startVal -Type DWord -Force -ErrorAction Stop
                }
                catch {
                    $errors += $_.Exception.Message
                }
            }

            $regPath = "HKLM:\SYSTEM\CurrentControlSet\Services\$name"
            if ($errors.Count -eq 0 -and (Test-Path -LiteralPath $regPath)) {
                try {
                    if ($null -ne $delayedVal) {
                        Set-ItemProperty -LiteralPath $regPath -Name 'DelayedAutostart' -Value ([int]$delayedVal) -Type DWord -Force -ErrorAction SilentlyContinue
                    }
                    elseif ($startVal -ne 2) {
                        Remove-ItemProperty -LiteralPath $regPath -Name 'DelayedAutostart' -ErrorAction SilentlyContinue
                    }
                }
                catch { }
            }

            if ($mode -eq 'Disabled') {
                try {
                    # Also stop per-user instantiated instances (e.g. CloudBackupRestoreSvc_<LUID>)
                    $svcs = @(Get-Service -Name $name, "${name}_*" -ErrorAction SilentlyContinue)
                    foreach ($svc in $svcs) {
                        if ($svc -and $svc.Status -eq 'Running' -and $svc.CanStop) {
                            Stop-Service -InputObject $svc -Force -ErrorAction SilentlyContinue
                        }
                    }
                }
                catch { }
            }

            return $errors
        } -ArgumentList $ServiceName, $TargetMode, $targetStart, $DelayedAutostart -TimeoutSeconds 30

        if ($result -and @($result).Count -gt 0) {
            Write-Warning "Unable to update service '$ServiceName': $($result -join '; ')"
            return $false
        }

        Write-Host "Set service '$ServiceName' to $TargetMode." -ForegroundColor Green
        return $true
    }
    catch {
        Write-Warning "Failed to update service '$ServiceName': $($_.Exception.Message)"
        return $false
    }
}

function Set-SelectedServices {
    param(
        [Parameter(Mandatory)][object[]]$Actions
    )

    $validActions = @($Actions | Where-Object { $_ -and $_.ServiceName -and $_.TargetMode })
    if ($validActions.Count -eq 0) { return $true }

    $pendingActions = @()
    foreach ($action in $validActions) {
        $info = Get-ServiceCurrentStartupInfo -ServiceName $action.ServiceName
        if ($info.Exists -and $info.StartupLabel -eq $action.TargetMode) {
            Write-Host "Service '$($action.ServiceName)' is already set to $($action.TargetMode); skipping." -ForegroundColor DarkGray
            continue
        }
        $pendingActions += $action
    }

    if ($pendingActions.Count -eq 0) {
        return $true
    }

    $serviceNames = @($pendingActions | ForEach-Object { $_.ServiceName })
    $null = Backup-SelectedServices -ServiceNames $serviceNames

    $failuresBefore = [int]$script:ServiceChangeFailures
    $index = 0
    $total = $pendingActions.Count

    foreach ($action in $pendingActions) {
        if ($script:CancelRequested) { return $false }

        $index++
        if ($script:ApplySubStepCallback -and $total -gt 0) {
            & $script:ApplySubStepCallback (Get-Translation -Key 'OptimizingServicesSubStep' -FormatArgs @($action.ServiceName, $index, $total)) $index $total
        }

        if (-not (Set-SingleWindowsServiceStartup -ServiceName $action.ServiceName -TargetMode $action.TargetMode)) {
            $script:ServiceChangeFailures++
        }
    }

    return ([int]$script:ServiceChangeFailures -eq $failuresBefore)
}

function Restore-LatestServiceBackup {
    $latest = Get-LatestServiceBackup
    if (-not $latest) {
        return [PSCustomObject]@{
            Found    = $false
            Restored = 0
            Failed   = 0
            Path     = $null
        }
    }

    $backupJson = Import-JsonFile -filePath $latest.FullName -expectedVersion '1.0' -optionalFile
    if (-not $backupJson -or -not $backupJson.Services) {
        return [PSCustomObject]@{
            Found    = $false
            Restored = 0
            Failed   = 0
            Path     = $latest.FullName
        }
    }

    $restored = 0
    $failed = 0
    foreach ($entry in $backupJson.Services) {
        $targetMode = switch ([int]$entry.Start) {
            2 { 'Automatic' }
            3 { 'Manual' }
            4 { 'Disabled' }
            default { $null }
        }
        if (-not $targetMode) { continue }

        if (Set-SingleWindowsServiceStartup -ServiceName $entry.ServiceName -TargetMode $targetMode -DelayedAutostart $entry.DelayedAutostart) {
            $restored++
        }
        else {
            $failed++
        }
    }

    return [PSCustomObject]@{
        Found    = $true
        Restored = $restored
        Failed   = $failed
        Path     = $latest.FullName
    }
}
