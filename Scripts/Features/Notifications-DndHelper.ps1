<#
    .SYNOPSIS
        Disables Windows toast notifications globally and turns off Do Not Disturb (Quiet Hours)
        plus the taskbar notification bell icon.
#>

$script:PushNotificationsRegPath  = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\PushNotifications'
$script:QuietHoursPolicyRegPath   = 'HKCU:\SOFTWARE\Policies\Microsoft\Windows\CurrentVersion\QuietHours'
$script:QuietHoursUserRegPath     = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\QuietHours'
$script:ExplorerAdvancedRegPath   = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
$script:CloudStoreQuietHoursPaths = @(
    'HKCU:\Software\Microsoft\Windows\CurrentVersion\CloudStore\Store\Cache\DefaultAccount\$$windows.data.notifications.quiethourssettings\Current',
    'HKCU:\Software\Microsoft\Windows\CurrentVersion\CloudStore\Store\DefaultAccount\Current\default$windows.data.donotdisturb.quiethourssettings'
)

function Test-CloudStoreDndActive {
    foreach ($path in $script:CloudStoreQuietHoursPaths) {
        if (-not (Test-Path -LiteralPath $path)) { continue }

        $props = Get-ItemProperty -LiteralPath $path -Name 'Data' -ErrorAction SilentlyContinue
        if ($props -and $props.Data -is [byte[]]) {
            $decoded = [System.Text.Encoding]::Unicode.GetString($props.Data)
            if ($decoded -match 'PriorityOnly') {
                return $true
            }
        }
    }

    return $false
}

function Restart-WpnUserServiceInstances {
    try {
        $services = @(Get-Service -Name 'WpnUserService_*' -ErrorAction SilentlyContinue)
        foreach ($svc in $services) {
            if ($svc.Status -eq 'Running') {
                Stop-Service -Name $svc.Name -Force -ErrorAction SilentlyContinue
            }
        }
        Start-Sleep -Milliseconds 300
        foreach ($svc in $services) {
            Start-Service -Name $svc.Name -ErrorAction SilentlyContinue
        }
    }
    catch {
        # Best-effort refresh; service protection or absence must not fail the tweak.
    }
}

function Test-NotificationsAndDndDisabled {
    $pushProps = Get-ItemProperty -LiteralPath $script:PushNotificationsRegPath -Name 'ToastEnabled' -ErrorAction SilentlyContinue
    if (-not $pushProps -or $pushProps.ToastEnabled -ne 0) { return $false }

    $policyProps = Get-ItemProperty -LiteralPath $script:QuietHoursPolicyRegPath -Name 'Enable' -ErrorAction SilentlyContinue
    if (-not $policyProps -or $policyProps.Enable -ne 0) { return $false }

    $advProps = Get-ItemProperty -LiteralPath $script:ExplorerAdvancedRegPath -Name 'ShowNotificationIcon' -ErrorAction SilentlyContinue
    if (-not $advProps -or $advProps.ShowNotificationIcon -ne 0) { return $false }

    if (Test-CloudStoreDndActive) { return $false }

    return $true
}

function Invoke-DisableNotificationsAndDndApply {
    if ($script:Params -and $script:Params.ContainsKey('WhatIf')) {
        Write-Host "[WhatIf] Disable toast notifications, turn off Do Not Disturb (QuietHours policy + CloudStore reset), and hide taskbar notification icon" -ForegroundColor Cyan
        return $true
    }

    try {
        foreach ($regPath in @($script:PushNotificationsRegPath, $script:QuietHoursPolicyRegPath, $script:ExplorerAdvancedRegPath)) {
            if (-not (Test-Path -LiteralPath $regPath)) {
                New-Item -Path $regPath -Force -ErrorAction Stop | Out-Null
            }
        }

        # 1. Turn off global notifications master toggle
        Set-ItemProperty -LiteralPath $script:PushNotificationsRegPath -Name 'ToastEnabled' -Value 0 -Type DWord -Force -ErrorAction Stop

        # 2. Enforce "Turn off Quiet Hours" policy and clear legacy user QuietHours flag if present
        Set-ItemProperty -LiteralPath $script:QuietHoursPolicyRegPath -Name 'Enable' -Value 0 -Type DWord -Force -ErrorAction Stop
        if (Test-Path -LiteralPath $script:QuietHoursUserRegPath) {
            Set-ItemProperty -LiteralPath $script:QuietHoursUserRegPath -Name 'Enabled' -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
        }

        # 3. Hide taskbar notification bell icon (keeps taskbar clock/calendar flyout intact)
        Set-ItemProperty -LiteralPath $script:ExplorerAdvancedRegPath -Name 'ShowNotificationIcon' -Value 0 -Type DWord -Force -ErrorAction Stop

        # 4. Clear cached Windows 11 Do Not Disturb CloudStore state and refresh notification user service
        $wpnServices = @()
        try {
            $wpnServices = @(Get-Service -Name 'WpnUserService_*' -ErrorAction SilentlyContinue)
            foreach ($svc in $wpnServices) {
                if ($svc.Status -eq 'Running') {
                    Stop-Service -Name $svc.Name -Force -ErrorAction SilentlyContinue
                }
            }
        }
        catch { }

        foreach ($cloudPath in $script:CloudStoreQuietHoursPaths) {
            if (Test-Path -LiteralPath $cloudPath) {
                Remove-ItemProperty -LiteralPath $cloudPath -Name 'Data' -ErrorAction SilentlyContinue
            }
        }

        try {
            foreach ($svc in $wpnServices) {
                Start-Service -Name $svc.Name -ErrorAction SilentlyContinue
            }
        }
        catch { }

        return $true
    }
    catch {
        Write-Warning "Failed to disable notifications and Do Not Disturb: $($_.Exception.Message)"
        return $false
    }
}

function Invoke-DisableNotificationsAndDndUndo {
    if ($script:Params -and $script:Params.ContainsKey('WhatIf')) {
        Write-Host "[WhatIf] Re-enable toast notifications, remove QuietHours policy, and show taskbar notification icon" -ForegroundColor Cyan
        return $true
    }

    try {
        foreach ($regPath in @($script:PushNotificationsRegPath, $script:ExplorerAdvancedRegPath)) {
            if (-not (Test-Path -LiteralPath $regPath)) {
                New-Item -Path $regPath -Force -ErrorAction Stop | Out-Null
            }
        }

        Set-ItemProperty -LiteralPath $script:PushNotificationsRegPath -Name 'ToastEnabled' -Value 1 -Type DWord -Force -ErrorAction Stop

        if (Test-Path -LiteralPath $script:QuietHoursPolicyRegPath) {
            Remove-ItemProperty -LiteralPath $script:QuietHoursPolicyRegPath -Name 'Enable' -ErrorAction SilentlyContinue
        }

        Set-ItemProperty -LiteralPath $script:ExplorerAdvancedRegPath -Name 'ShowNotificationIcon' -Value 1 -Type DWord -Force -ErrorAction Stop

        Restart-WpnUserServiceInstances
        return $true
    }
    catch {
        Write-Warning "Failed to restore notifications and Do Not Disturb settings: $($_.Exception.Message)"
        return $false
    }
}
