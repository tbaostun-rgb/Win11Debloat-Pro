<#
    .SYNOPSIS
        Manages UAC-free Administrator shell desktop shortcuts (PowerShell / CMD) backed by Task Scheduler.
#>

$script:AdminShellShortcutSpecs = @{
    PowerShell = @{
        TaskName         = 'AdminPS'
        ShortcutFileName = 'Admin PowerShell.lnk'
        Executable       = 'powershell.exe'
        IconLocation     = 'powershell.exe,0'
        DisplayName      = 'Admin PowerShell'
        Description      = 'Launch Windows PowerShell as Administrator without UAC prompt'
    }
    Cmd = @{
        TaskName         = 'AdminCMD'
        ShortcutFileName = 'Admin CMD.lnk'
        Executable       = 'cmd.exe'
        IconLocation     = 'cmd.exe,0'
        DisplayName      = 'Admin CMD'
        Description      = 'Launch Command Prompt (CMD) as Administrator without UAC prompt'
    }
}

function Get-AdminShellShortcutContext {
    param(
        [Parameter(Mandatory)][string]$ShortcutFileName
    )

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
            Join-Path $dir $ShortcutFileName
        }
    )

    return [PSCustomObject]@{
        UserId        = $targetUser
        DesktopPath   = $primaryDesktop
        ShortcutPath  = if ($primaryDesktop) { Join-Path $primaryDesktop $ShortcutFileName } else { $null }
        ShortcutPaths = $shortcutPaths
    }
}

function Remove-AdminShellShortcutArtifacts {
    param(
        [Parameter(Mandatory)][string]$TaskName,
        [string[]]$ShortcutPaths = @()
    )

    $existingTask = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($existingTask) {
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction Stop
    }

    foreach ($path in $ShortcutPaths) {
        if (-not [string]::IsNullOrWhiteSpace($path) -and (Test-Path -LiteralPath $path -PathType Leaf)) {
            Remove-Item -LiteralPath $path -Force -ErrorAction Stop
        }
    }
}

function Test-AdminShellShortcutPresent {
    param(
        [Parameter(Mandatory)][hashtable]$Spec
    )

    try {
        $task = Get-ScheduledTask -TaskName $Spec.TaskName -ErrorAction SilentlyContinue
        if (-not $task) { return $false }

        $context = Get-AdminShellShortcutContext -ShortcutFileName $Spec.ShortcutFileName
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

function Install-AdminShellShortcut {
    param(
        [Parameter(Mandatory)][hashtable]$Spec
    )

    if ($script:Params.ContainsKey('Sysprep')) {
        Write-Warning "Skipping $($Spec.DisplayName) desktop shortcut creation in Sysprep mode."
        return $false
    }

    $context = Get-AdminShellShortcutContext -ShortcutFileName $Spec.ShortcutFileName
    if ([string]::IsNullOrWhiteSpace($context.DesktopPath) -or [string]::IsNullOrWhiteSpace($context.ShortcutPath)) {
        Write-Warning "Unable to resolve the target Desktop path for $($Spec.DisplayName) shortcut."
        return $false
    }

    if ($script:Params.ContainsKey('WhatIf')) {
        Write-Host "[WhatIf] Register scheduled task '$($Spec.TaskName)' for '$($context.UserId)' and create '$($context.ShortcutPath)'" -ForegroundColor Cyan
        return $true
    }

    if (-not (Test-Path -LiteralPath $context.DesktopPath -PathType Container)) {
        New-Item -Path $context.DesktopPath -ItemType Directory -Force | Out-Null
    }

    Remove-AdminShellShortcutArtifacts -TaskName $Spec.TaskName -ShortcutPaths $context.ShortcutPaths

    $action = New-ScheduledTaskAction -Execute $Spec.Executable -WorkingDirectory $context.DesktopPath
    $principal = New-ScheduledTaskPrincipal -UserId $context.UserId -LogonType Interactive -RunLevel Highest
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
    Register-ScheduledTask -TaskName $Spec.TaskName -Action $action -Principal $principal -Settings $settings -Force -ErrorAction Stop | Out-Null

    $wsh = $null
    $shortcut = $null
    try {
        $wsh = New-Object -ComObject WScript.Shell
        $shortcut = $wsh.CreateShortcut($context.ShortcutPath)
        $shortcut.TargetPath = 'schtasks.exe'
        $shortcut.Arguments = "/run /tn `"$($Spec.TaskName)`""
        $shortcut.WindowStyle = 7
        $shortcut.IconLocation = $Spec.IconLocation
        $shortcut.Description = $Spec.Description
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

function Uninstall-AdminShellShortcut {
    param(
        [Parameter(Mandatory)][hashtable]$Spec
    )

    $context = Get-AdminShellShortcutContext -ShortcutFileName $Spec.ShortcutFileName

    if ($script:Params.ContainsKey('WhatIf')) {
        Write-Host "[WhatIf] Unregister scheduled task '$($Spec.TaskName)' and remove '$($context.ShortcutPath)'" -ForegroundColor Cyan
        return $true
    }

    Remove-AdminShellShortcutArtifacts -TaskName $Spec.TaskName -ShortcutPaths $context.ShortcutPaths
    return $true
}

function Test-AdminPowerShellShortcutPresent {
    return (Test-AdminShellShortcutPresent -Spec $script:AdminShellShortcutSpecs.PowerShell)
}

function Install-AdminPowerShellShortcut {
    return (Install-AdminShellShortcut -Spec $script:AdminShellShortcutSpecs.PowerShell)
}

function Uninstall-AdminPowerShellShortcut {
    return (Uninstall-AdminShellShortcut -Spec $script:AdminShellShortcutSpecs.PowerShell)
}

function Test-AdminCmdShortcutPresent {
    return (Test-AdminShellShortcutPresent -Spec $script:AdminShellShortcutSpecs.Cmd)
}

function Install-AdminCmdShortcut {
    return (Install-AdminShellShortcut -Spec $script:AdminShellShortcutSpecs.Cmd)
}

function Uninstall-AdminCmdShortcut {
    return (Uninstall-AdminShellShortcut -Spec $script:AdminShellShortcutSpecs.Cmd)
}
