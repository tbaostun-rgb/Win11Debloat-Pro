# MainWindow-SoftwareInstall.ps1
# Software installation panel functions: loading catalog, async WinGet status detection, search filtering, selection helpers, and status updates.

function Get-SavedInstallAppsFromSettingsJson {
    param($SettingsJson)

    if (-not $SettingsJson -or -not $SettingsJson.Settings) {
        return @()
    }

    foreach ($setting in $SettingsJson.Settings) {
        if ($setting.Name -eq 'InstallApps' -and -not [string]::IsNullOrWhiteSpace([string]$setting.Value)) {
            return @(([string]$setting.Value) -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ } | Select-Object -Unique)
        }
    }

    return @()
}

function Update-SoftwareSelectionStatus {
    param(
        [System.Windows.Window]$Window
    )

    $softwarePanel = $Window.FindName('SoftwareSelectionPanel')
    $statusText = $Window.FindName('SoftwareSelectionStatus')
    if (-not $softwarePanel -or -not $statusText) { return }

    $selectedCount = 0
    foreach ($child in $softwarePanel.Children) {
        if ($child -is [System.Windows.Controls.CheckBox] -and $child.IsChecked) {
            $selectedCount++
        }
    }

    if ($selectedCount -gt 0) {
        $statusText.Text = Get-Translation -Key 'SoftwareSelectionStatusSelected' -Count $selectedCount -FormatArgs @($selectedCount)
    }
    else {
        $statusText.Text = ''
    }
}

function Get-SelectedSoftwarePackages {
    param(
        [System.Windows.Window]$Window
    )

    $softwarePanel = $Window.FindName('SoftwareSelectionPanel')
    if (-not $softwarePanel) { return @() }

    $packages = @()
    foreach ($child in $softwarePanel.Children) {
        if ($child -is [System.Windows.Controls.CheckBox] -and $child.IsChecked -and $child.Tag) {
            $packages += [string]$child.Tag
        }
    }

    return @($packages | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique)
}

function Update-SoftwareSearchFilter {
    param(
        [System.Windows.Window]$Window
    )

    $softwarePanel = $Window.FindName('SoftwareSelectionPanel')
    $searchBox = $Window.FindName('SoftwareSearchBox')
    $placeholder = $Window.FindName('SoftwareSearchPlaceholder')
    if (-not $softwarePanel -or -not $searchBox) { return }

    $query = $searchBox.Text.Trim()
    if ($placeholder) {
        $placeholder.Visibility = if ([string]::IsNullOrWhiteSpace($searchBox.Text)) { 'Visible' } else { 'Collapsed' }
    }

    foreach ($child in $softwarePanel.Children) {
        if ($child -isnot [System.Windows.Controls.CheckBox]) { continue }

        if ([string]::IsNullOrWhiteSpace($query)) {
            $child.Visibility = 'Visible'
            continue
        }

        $haystack = "$($child.SoftwareName) $($child.SoftwareCategory) $($child.SoftwareDescription) $($child.Tag)"
        $child.Visibility = if ($haystack.IndexOf($query, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
            'Visible'
        }
        else {
            'Collapsed'
        }
    }
}

function Set-SoftwareRowInstalledStatus {
    param(
        [System.Windows.Window]$Window,
        [System.Windows.Controls.CheckBox]$CheckBox,
        [ValidateSet('Checking', 'Installed', 'NotInstalled', 'Unavailable')][string]$State
    )

    if (-not $CheckBox -or -not $CheckBox.StatusTextBlock) { return }

    $tb = $CheckBox.StatusTextBlock
    switch ($State) {
        'Checking' {
            $CheckBox.IsInstalled = $false
            $tb.Text = Get-Translation -Key 'SoftwareStatusChecking'
            $tb.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'AppFgColor')
            $tb.Opacity = 0.6
        }
        'Installed' {
            $CheckBox.IsInstalled = $true
            $tb.Text = Get-Translation -Key 'SoftwareStatusInstalled'
            if ($Window -and $Window.Resources['ValidationSuccessColor']) {
                $tb.Foreground = $Window.Resources['ValidationSuccessColor']
            }
            $tb.Opacity = 1.0
        }
        'NotInstalled' {
            $CheckBox.IsInstalled = $false
            $tb.Text = Get-Translation -Key 'SoftwareStatusNotInstalled'
            $tb.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'AppFgColor')
            $tb.Opacity = 0.7
        }
        'Unavailable' {
            $CheckBox.IsInstalled = $false
            $tb.Text = Get-Translation -Key 'SoftwareStatusUnavailable'
            $tb.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'AppFgColor')
            $tb.Opacity = 0.55
        }
    }
}

function Update-SoftwarePanelRowStatuses {
    param(
        [System.Windows.Window]$Window,
        $InstalledList = $null,
        [bool]$UncheckInstalled = $false
    )

    if (-not $Window) { return }
    $panel = $Window.FindName('SoftwareSelectionPanel')
    if (-not $panel) { return }

    foreach ($child in $panel.Children) {
        if ($child -isnot [System.Windows.Controls.CheckBox]) { continue }
        $entry = $child.SoftwareEntry
        $hasLocalDetect = ($entry -and ($entry.DetectExePaths -or $entry.DetectUninstallNames))

        if (Test-SoftwareEntryInstalled -Entry $entry -PackageId ([string]$child.Tag) -InstalledList $InstalledList) {
            Set-SoftwareRowInstalledStatus -Window $Window -CheckBox $child -State 'Installed'
            if ($UncheckInstalled -and $child.IsChecked) {
                $child.IsChecked = $false
            }
        }
        elseif ($null -ne $InstalledList -or $hasLocalDetect) {
            Set-SoftwareRowInstalledStatus -Window $Window -CheckBox $child -State 'NotInstalled'
        }
        else {
            Set-SoftwareRowInstalledStatus -Window $Window -CheckBox $child -State 'Unavailable'
        }
    }

    Update-SoftwareSelectionStatus -Window $Window
}

function Update-SoftwareInstalledStatusesAsync {
    param(
        [System.Windows.Window]$Window,
        [switch]$ForceRefresh,
        [switch]$UncheckInstalled
    )

    if (-not $Window -or $script:IsCheckingSoftware) { return }

    $softwarePanel = $Window.FindName('SoftwareSelectionPanel')
    if (-not $softwarePanel -or $softwarePanel.Children.Count -eq 0) { return }

    if (-not $script:WingetInstalled) {
        Update-SoftwarePanelRowStatuses -Window $Window -InstalledList $null -UncheckInstalled ([bool]$UncheckInstalled)
        return
    }

    foreach ($child in $softwarePanel.Children) {
        if ($child -is [System.Windows.Controls.CheckBox]) {
            Set-SoftwareRowInstalledStatus -Window $Window -CheckBox $child -State 'Checking'
        }
    }

    $refreshBtn = $Window.FindName('RefreshSoftwareStatusBtn')
    if ($refreshBtn) { $refreshBtn.IsEnabled = $false }
    $script:IsCheckingSoftware = $true

    $script:SoftwareStatusRefreshRequested = [bool]$ForceRefresh
    $script:SoftwareUncheckInstalledRequested = [bool]$UncheckInstalled
    $Window.Dispatcher.BeginInvoke([System.Windows.Threading.DispatcherPriority]::ContextIdle, [action]{
        $w = $script:MainWindow
        try {
            if ($script:SoftwareStatusRefreshRequested -or $null -eq $script:WingetInstalledAppsCache) {
                $script:WingetInstalledAppsCache = Get-WingetInstalledApps -TimeOut 20 -NonBlocking
            }

            Update-SoftwarePanelRowStatuses -Window $w -InstalledList $script:WingetInstalledAppsCache -UncheckInstalled ([bool]$script:SoftwareUncheckInstalledRequested)
        }
        catch {
            Write-Warning "Failed to detect installed software via WinGet: $($_.Exception.Message)"
            Update-SoftwarePanelRowStatuses -Window $w -InstalledList $null -UncheckInstalled ([bool]$script:SoftwareUncheckInstalledRequested)
        }
        finally {
            $script:IsCheckingSoftware = $false
            $script:SoftwareStatusRefreshRequested = $false
            $script:SoftwareUncheckInstalledRequested = $false
            $btn = $w.FindName('RefreshSoftwareStatusBtn')
            if ($btn) { $btn.IsEnabled = $true }
        }
    }) | Out-Null
}

function Initialize-MainWindowSoftwareInstall {
    param(
        [System.Windows.Window]$Window,
        [string[]]$SavedInstallAppIds = @()
    )

    $softwarePanel = $Window.FindName('SoftwareSelectionPanel')
    $selectAllBtn = $Window.FindName('SelectAllSoftwareBtn')
    $clearBtn = $Window.FindName('ClearSoftwareSelectionBtn')
    $refreshBtn = $Window.FindName('RefreshSoftwareStatusBtn')
    $searchBox = $Window.FindName('SoftwareSearchBox')

    if (-not $softwarePanel) { return }

    $softwarePanel.Children.Clear()
    $softwareEntries = Import-SoftwareFromJson

    foreach ($entry in $softwareEntries) {
        $packageId = [string]$entry.PackageId
        $displayName = if ($entry.DisplayName) { [string]$entry.DisplayName } else { $packageId }
        $category = if ($entry.Category) { [string]$entry.Category } else { '' }
        $description = if ($entry.Description) { [string]$entry.Description } else { '' }

        $checkbox = New-Object System.Windows.Controls.CheckBox
        $checkbox.SetValue([System.Windows.Automation.AutomationProperties]::NameProperty, $displayName)
        $checkbox.Tag = $packageId
        $checkbox.Style = $Window.Resources['AppsPanelCheckBoxStyle']
        $checkbox.IsChecked = (($SavedInstallAppIds -contains $packageId) -or ($entry.SelectedByDefault -eq $true))

        $row = New-Object System.Windows.Controls.Grid
        $row.Style = $Window.Resources['AppTableRowStyle']
        $c0 = New-Object System.Windows.Controls.ColumnDefinition; $c0.Width = [System.Windows.GridLength]::new(170)
        $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = [System.Windows.GridLength]::new(125)
        $c2 = New-Object System.Windows.Controls.ColumnDefinition; $c2.Width = [System.Windows.GridLength]::new(90)
        $c3 = New-Object System.Windows.Controls.ColumnDefinition; $c3.Width = $Window.Resources['AppTableDescColWidth']
        $c4 = New-Object System.Windows.Controls.ColumnDefinition; $c4.Width = [System.Windows.GridLength]::new(210)
        $row.ColumnDefinitions.Add($c0)
        $row.ColumnDefinitions.Add($c1)
        $row.ColumnDefinitions.Add($c2)
        $row.ColumnDefinitions.Add($c3)
        $row.ColumnDefinitions.Add($c4)

        $tbName = New-Object System.Windows.Controls.TextBlock
        $tbName.Text = $displayName
        $tbName.Style = $Window.Resources['AppNameTextStyle']
        $tbName.FontWeight = [System.Windows.FontWeights]::SemiBold
        [System.Windows.Controls.Grid]::SetColumn($tbName, 0)

        $tbCategory = New-Object System.Windows.Controls.TextBlock
        $tbCategory.Text = $category
        $tbCategory.Style = $Window.Resources['AppIdTextStyle']
        $tbCategory.Margin = [System.Windows.Thickness]::new(8, 0, 8, 0)
        [System.Windows.Controls.Grid]::SetColumn($tbCategory, 1)

        $tbStatus = New-Object System.Windows.Controls.TextBlock
        $tbStatus.VerticalAlignment = 'Center'
        $tbStatus.FontSize = 12
        $tbStatus.FontWeight = [System.Windows.FontWeights]::SemiBold
        $tbStatus.Margin = [System.Windows.Thickness]::new(8, 0, 8, 0)
        [System.Windows.Controls.Grid]::SetColumn($tbStatus, 2)

        $tbDesc = New-Object System.Windows.Controls.TextBlock
        $tbDesc.Text = $description
        $tbDesc.Style = $Window.Resources['AppDescTextStyle']
        $tbDesc.ToolTip = $description
        [System.Windows.Controls.Grid]::SetColumn($tbDesc, 3)

        $tbId = New-Object System.Windows.Controls.TextBlock
        $tbId.Text = $packageId
        $tbId.Style = $Window.Resources['AppIdTextStyle']
        $tbId.ToolTip = $packageId
        [System.Windows.Controls.Grid]::SetColumn($tbId, 4)

        $row.Children.Add($tbName) | Out-Null
        $row.Children.Add($tbCategory) | Out-Null
        $row.Children.Add($tbStatus) | Out-Null
        $row.Children.Add($tbDesc) | Out-Null
        $row.Children.Add($tbId) | Out-Null
        $checkbox.Content = $row

        Add-Member -InputObject $checkbox -MemberType NoteProperty -Name 'SoftwareEntry' -Value $entry
        Add-Member -InputObject $checkbox -MemberType NoteProperty -Name 'SoftwareName' -Value $displayName
        Add-Member -InputObject $checkbox -MemberType NoteProperty -Name 'SoftwareCategory' -Value $category
        Add-Member -InputObject $checkbox -MemberType NoteProperty -Name 'SoftwareDescription' -Value $description
        Add-Member -InputObject $checkbox -MemberType NoteProperty -Name 'IsInstalled' -Value $false
        Add-Member -InputObject $checkbox -MemberType NoteProperty -Name 'StatusTextBlock' -Value $tbStatus

        $checkbox.Add_Checked({ Update-SoftwareSelectionStatus -Window $script:MainWindow })
        $checkbox.Add_Unchecked({ Update-SoftwareSelectionStatus -Window $script:MainWindow })

        $softwarePanel.Children.Add($checkbox) | Out-Null
    }

    if ($selectAllBtn) {
        $selectAllBtn.Add_Click({
            $w = $script:MainWindow
            $panel = $w.FindName('SoftwareSelectionPanel')
            if ($panel) {
                foreach ($child in $panel.Children) {
                    if ($child -is [System.Windows.Controls.CheckBox] -and $child.Visibility -eq 'Visible' -and -not $child.IsInstalled) {
                        $child.IsChecked = $true
                    }
                }
            }
            Update-SoftwareSelectionStatus -Window $w
        })
    }

    if ($clearBtn) {
        $clearBtn.Add_Click({
            $w = $script:MainWindow
            $panel = $w.FindName('SoftwareSelectionPanel')
            if ($panel) {
                foreach ($child in $panel.Children) {
                    if ($child -is [System.Windows.Controls.CheckBox]) {
                        $child.IsChecked = $false
                    }
                }
            }
            Update-SoftwareSelectionStatus -Window $w
        })
    }

    if ($refreshBtn) {
        $refreshBtn.Add_Click({
            $w = $script:MainWindow
            Update-SoftwareInstalledStatusesAsync -Window $w -ForceRefresh
        })
    }

    if ($searchBox) {
        $searchBox.Add_TextChanged({
            Update-SoftwareSearchFilter -Window $script:MainWindow
        })
    }

    Update-SoftwareSelectionStatus -Window $Window
    Update-SoftwareInstalledStatusesAsync -Window $Window -UncheckInstalled
}
