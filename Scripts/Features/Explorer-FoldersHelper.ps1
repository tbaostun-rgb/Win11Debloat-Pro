<#
    .SYNOPSIS
        Cleans This PC user-folder namespace entries and unpins Pictures/Music/Videos from Quick Access.
#>

$script:ThisPcUserFolderGuids = @(
    '{B4BFCC3A-DB2C-424C-B029-7FE99A87C641}', # Desktop
    '{d3162b92-9365-467a-956b-92703aca08af}', # Documents
    '{088e3905-0323-4b02-9826-5d99428e115f}', # Downloads
    '{3dfdf296-dbec-4fb4-81d1-6a3438bcf4de}', # Music
    '{1CF1260C-4DD0-4ebb-811F-33C572699FDE}', # Music (legacy)
    '{24ad3ad4-a569-4530-98e1-ab02f9417aa8}', # Pictures
    '{f86fa3ab-70d2-4fc7-9c99-fcbf05467f3a}'  # Videos
)

$script:ThisPcNameSpaceRoots = @(
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\MyComputer\NameSpace',
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Explorer\MyComputer\NameSpace',
    'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\MyComputer\NameSpace'
)

$script:QuickAccessNamespaceShellPath = 'shell:::{679f85cb-0220-4080-b29b-5540cc05aab6}'
$script:ExplorerPrivacyRegPath = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer'
$script:ExplorerPrivacyValueNames = @('ShowRecent', 'ShowFrequent', 'ShowCloudFilesInQuickAccess')

function Get-MediaQuickAccessFolderPaths {
    $paths = @(
        [Environment]::GetFolderPath('MyPictures'),
        [Environment]::GetFolderPath('MyMusic'),
        [Environment]::GetFolderPath('MyVideos')
    ) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique
    return @($paths)
}

function Test-InteractiveQuickAccessAvailable {
    if ($script:Params -and $script:Params.ContainsKey('Sysprep')) { return $false }
    if ($script:Params -and $script:Params.ContainsKey('User') -and ((Get-UserName) -ine $env:USERNAME)) { return $false }
    return $true
}

function Get-PinnedQuickAccessMediaItems {
    $targetPaths = @(Get-MediaQuickAccessFolderPaths)
    if ($targetPaths.Count -eq 0) { return @() }

    $shell = $null
    $ns = $null
    try {
        $shell = New-Object -ComObject Shell.Application
        $ns = $shell.Namespace($script:QuickAccessNamespaceShellPath)
        if (-not $ns) { return @() }

        $matched = @()
        foreach ($item in @($ns.Items())) {
            if ($item -and $item.Path -and ($targetPaths -icontains $item.Path)) {
                $matched += [string]$item.Path
            }
        }
        return @($matched)
    }
    catch {
        return @()
    }
    finally {
        if ($null -ne $ns) { [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($ns) }
        if ($null -ne $shell) { [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($shell) }
    }
}

function Test-ExplorerFoldersCleaned {
    foreach ($root in $script:ThisPcNameSpaceRoots) {
        foreach ($guid in $script:ThisPcUserFolderGuids) {
            $path = Join-Path $root $guid
            if (Test-Path -LiteralPath $path) {
                return $false
            }
        }
    }

    if (Test-InteractiveQuickAccessAvailable) {
        if (@(Get-PinnedQuickAccessMediaItems).Count -gt 0) {
            return $false
        }
    }

    $privacyProps = Get-ItemProperty -LiteralPath $script:ExplorerPrivacyRegPath -ErrorAction SilentlyContinue
    if (-not $privacyProps) { return $false }
    foreach ($name in $script:ExplorerPrivacyValueNames) {
        $prop = $privacyProps.PSObject.Properties[$name]
        if (-not $prop -or $prop.Value -ne 0) {
            return $false
        }
    }

    return $true
}

function Invoke-CleanExplorerFolders {
    if ($script:Params -and $script:Params.ContainsKey('WhatIf')) {
        Write-Host "[WhatIf] Remove This PC user folder NameSpace entries, unpin Pictures/Music/Videos, and disable Explorer recent/frequent/Office.com privacy history" -ForegroundColor Cyan
        return $true
    }

    foreach ($root in $script:ThisPcNameSpaceRoots) {
        foreach ($guid in $script:ThisPcUserFolderGuids) {
            $path = Join-Path $root $guid
            if (Test-Path -LiteralPath $path) {
                Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction Stop
            }
        }
    }

    if (Test-InteractiveQuickAccessAvailable) {
        $targetPaths = @(Get-MediaQuickAccessFolderPaths)
        if ($targetPaths.Count -gt 0) {
            $shell = $null
            $ns = $null
            try {
                $shell = New-Object -ComObject Shell.Application
                $ns = $shell.Namespace($script:QuickAccessNamespaceShellPath)
                if ($ns) {
                    foreach ($item in @($ns.Items())) {
                        if ($item -and $item.Path -and ($targetPaths -icontains $item.Path)) {
                            [void]$item.InvokeVerb('unpinfromhome')
                        }
                    }
                }
            }
            catch {
                Write-Warning "Failed to unpin media folders from Quick Access: $($_.Exception.Message)"
                return $false
            }
            finally {
                if ($null -ne $ns) { [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($ns) }
                if ($null -ne $shell) { [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($shell) }
            }
        }
    }

    try {
        if (-not (Test-Path -LiteralPath $script:ExplorerPrivacyRegPath)) {
            New-Item -Path $script:ExplorerPrivacyRegPath -Force -ErrorAction Stop | Out-Null
        }
        foreach ($name in $script:ExplorerPrivacyValueNames) {
            Set-ItemProperty -LiteralPath $script:ExplorerPrivacyRegPath -Name $name -Value 0 -Type DWord -Force -ErrorAction Stop
        }
    }
    catch {
        Write-Warning "Failed to configure Explorer privacy settings: $($_.Exception.Message)"
        return $false
    }

    return $true
}

function Restore-ExplorerFolders {
    if ($script:Params -and $script:Params.ContainsKey('WhatIf')) {
        Write-Host "[WhatIf] Re-pin Pictures/Music/Videos to Quick Access and restore Explorer privacy history toggles" -ForegroundColor Cyan
        return $true
    }

    try {
        if (-not (Test-Path -LiteralPath $script:ExplorerPrivacyRegPath)) {
            New-Item -Path $script:ExplorerPrivacyRegPath -Force -ErrorAction Stop | Out-Null
        }
        foreach ($name in $script:ExplorerPrivacyValueNames) {
            Set-ItemProperty -LiteralPath $script:ExplorerPrivacyRegPath -Name $name -Value 1 -Type DWord -Force -ErrorAction Stop
        }
    }
    catch {
        Write-Warning "Failed to restore Explorer privacy settings: $($_.Exception.Message)"
        return $false
    }

    if (Test-InteractiveQuickAccessAvailable) {
        $targetPaths = @(Get-MediaQuickAccessFolderPaths)
        $pinned = @(Get-PinnedQuickAccessMediaItems)
        $shell = $null
        try {
            $shell = New-Object -ComObject Shell.Application
            foreach ($path in $targetPaths) {
                if (($pinned -icontains $path) -or (-not (Test-Path -LiteralPath $path -PathType Container))) {
                    continue
                }
                $folderNs = $null
                try {
                    $folderNs = $shell.Namespace($path)
                    if ($folderNs -and $folderNs.Self) {
                        [void]$folderNs.Self.InvokeVerb('pintohome')
                    }
                }
                finally {
                    if ($null -ne $folderNs) { [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($folderNs) }
                }
            }
        }
        catch {
            Write-Warning "Failed to re-pin media folders to Quick Access: $($_.Exception.Message)"
            return $false
        }
        finally {
            if ($null -ne $shell) { [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($shell) }
        }
    }

    return $true
}
