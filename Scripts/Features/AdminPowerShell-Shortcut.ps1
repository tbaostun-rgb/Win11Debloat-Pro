<#
    .SYNOPSIS
        Manages a UAC-free Administrator PowerShell desktop shortcut backed by Task Scheduler.
#>

$script:AdminPowerShellTaskName = 'AdminPS'
$script:AdminPowerShellShortcutFileName = 'Admin PowerShell.lnk'

function Get-AdminPowerShellTargetContext {
    $targetUser = if ($script:Params.ContainsKey('User')) {
        Get-UserName
    }
    else {
        $identityName = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
        if (-not [string]::IsNullOrWhiteSpace($identityName)) { $identityName } else { $env:USERNAME }
    }

    $desktopPaths = New-Object System.Collections.Generic.List[string]
    if ($script:Params.ContainsKey('User')) {
        $userDesktop = Get-UserDirectory -userName (Get-UserName) -fileName 'Desktop' -exitIfPathNotFound $false
        if (-not [string]::IsNullOrWhiteSpace($userDesktop)) {
            $desktopPaths.Add($userDesktop)
        }
    }
    else {
        $knownDesktop = [Environment]::GetFolderPath('Desktop')
        if (-not [string]::IsNullOrWhiteSpace($knownDesktop)) {
            $desktopPaths.Add($knownDesktop)
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($env:USERPROFILE)) {
        $fallbackDesktop = Join-Path $env:USERPROFILE 'Desktop'
        if ($desktopPaths -notcontains $fallbackDesktop) {
            $desktopPaths.Add($fallbackDesktop)
        }
    }

    $primaryDesktop = $desktopPaths |
        Where-Object { Test-Path -LiteralPath $_ -PathType Container } |
        Select-Object -First 1

    if (-not $primaryDesktop -and $desktopPaths.Count -gt 0) {
        $primaryDesktop = $desktopPaths[0]
    }

    $shortcutPaths = @(
        foreach ($dir in $desktopPaths) {
            Join-Path $dir $script:AdminPowerShellShortcutFileName
        }
    )

    return [PSCustomObject]@{
        UserId        = $targetUser
        DesktopPath   = $primaryDesktop
        ShortcutPath  = if ($primaryDesktop) { Join-Path $primaryDesktop $script:AdminPowerShellShortcutFileName } else { $null }
        ShortcutPaths = $shortcutPaths
    }
}

function Remove-AdminPowerShellShortcutArtifacts {
    param(
        [string[]]$ShortcutPaths = @()
    )

    $existingTask = Get-ScheduledTask -TaskName $script:AdminPowerShellTaskName -ErrorAction SilentlyContinue
    if ($existingTask) {
        Unregister-ScheduledTask -TaskName $script:AdminPowerShellTaskName -Confirm:$false -ErrorAction Stop
    }

    foreach ($path in $ShortcutPaths) {
        if (-not [string]::IsNullOrWhiteSpace($path) -and (Test-Path -LiteralPath $path -PathType Leaf)) {
            Remove-Item -LiteralPath $path -Force -ErrorAction Stop
        }
    }
}

function Test-AdminPowerShellShortcutPresent {
    try {
        $task = Get-ScheduledTask -TaskName $script:AdminPowerShellTaskName -ErrorAction SilentlyContinue
        if (-not $task) { return $false }

        $context = Get-AdminPowerShellTargetContext
        foreach ($path in $context.ShortcutPaths) {
            if (-not [string]::IsNullOrWhiteSpace($path) -and (Test-Path -LiteralPath $path -PathType Leaf)) {
                return $true
            }
        }
        return $false
    }
    catch {
        return $false
    }
}

function Install-AdminPowerShellShortcut {
    if ($script:Params.ContainsKey('Sysprep')) {
        Write-Warning "Skipping Admin PowerShell desktop shortcut creation in Sysprep mode."
        return $false
    }

    $context = Get-AdminPowerShellTargetContext
    if ([string]::IsNullOrWhiteSpace($context.DesktopPath) -or [string]::IsNullOrWhiteSpace($context.ShortcutPath)) {
        Write-Warning "Unable to resolve the target Desktop path for Admin PowerShell shortcut."
        return $false
    }

    if ($script:Params.ContainsKey('WhatIf')) {
        Write-Host "[WhatIf] Register scheduled task '$($script:AdminPowerShellTaskName)' for '$($context.UserId)' and create '$($context.ShortcutPath)'" -ForegroundColor Cyan
        return $true
    }

    if (-not (Test-Path -LiteralPath $context.DesktopPath -PathType Container)) {
        New-Item -Path $context.DesktopPath -ItemType Directory -Force | Out-Null
    }

    Remove-AdminPowerShellShortcutArtifacts -ShortcutPaths $context.ShortcutPaths

    $action = New-ScheduledTaskAction -Execute 'powershell.exe' -WorkingDirectory $context.DesktopPath
    $principal = New-ScheduledTaskPrincipal -UserId $context.UserId -LogonType Interactive -RunLevel Highest
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
    Register-ScheduledTask -TaskName $script:AdminPowerShellTaskName -Action $action -Principal $principal -Settings $settings -Force -ErrorAction Stop | Out-Null

    $wsh = $null
    $shortcut = $null
    try {
        $wsh = New-Object -ComObject WScript.Shell
        $shortcut = $wsh.CreateShortcut($context.ShortcutPath)
        $shortcut.TargetPath = 'schtasks.exe'
        $shortcut.Arguments = "/run /tn `"$($script:AdminPowerShellTaskName)`""
        $shortcut.WindowStyle = 7
        $shortcut.IconLocation = 'powershell.exe,0'
        $shortcut.Description = 'Launch Windows PowerShell as Administrator without UAC prompt'
        $shortcut.Save()
    }
    finally {
        if ($null -ne $shortcut) {
            [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($shortcut)
        }
        if ($null -ne $wsh) {
            [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($wsh)
        }
    }

    return $true
}

function Uninstall-AdminPowerShellShortcut {
    $context = Get-AdminPowerShellTargetContext

    if ($script:Params.ContainsKey('WhatIf')) {
        Write-Host "[WhatIf] Unregister scheduled task '$($script:AdminPowerShellTaskName)' and remove '$($context.ShortcutPath)'" -ForegroundColor Cyan
        return $true
    }

    Remove-AdminPowerShellShortcutArtifacts -ShortcutPaths $context.ShortcutPaths
    return $true
}
