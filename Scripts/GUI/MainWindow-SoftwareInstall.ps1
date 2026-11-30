# MainWindow-SoftwareInstall.ps1
# Software installation panel functions: loading catalog, search filtering, selection helpers, and status updates.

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

function Initialize-MainWindowSoftwareInstall {
    param(
        [System.Windows.Window]$Window,
        [string[]]$SavedInstallAppIds = @()
    )

    $softwarePanel = $Window.FindName('SoftwareSelectionPanel')
    $selectAllBtn = $Window.FindName('SelectAllSoftwareBtn')
    $clearBtn = $Window.FindName('ClearSoftwareSelectionBtn')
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
        $c0 = New-Object System.Windows.Controls.ColumnDefinition; $c0.Width = [System.Windows.GridLength]::new(180)
        $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = [System.Windows.GridLength]::new(110)
        $c2 = New-Object System.Windows.Controls.ColumnDefinition; $c2.Width = $Window.Resources['AppTableDescColWidth']
        $c3 = New-Object System.Windows.Controls.ColumnDefinition; $c3.Width = $Window.Resources['AppTableIdColWidth']
        $row.ColumnDefinitions.Add($c0)
        $row.ColumnDefinitions.Add($c1)
        $row.ColumnDefinitions.Add($c2)
        $row.ColumnDefinitions.Add($c3)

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

        $tbDesc = New-Object System.Windows.Controls.TextBlock
        $tbDesc.Text = $description
        $tbDesc.Style = $Window.Resources['AppDescTextStyle']
        $tbDesc.ToolTip = $description
        [System.Windows.Controls.Grid]::SetColumn($tbDesc, 2)

        $tbId = New-Object System.Windows.Controls.TextBlock
        $tbId.Text = $packageId
        $tbId.Style = $Window.Resources['AppIdTextStyle']
        $tbId.ToolTip = $packageId
        [System.Windows.Controls.Grid]::SetColumn($tbId, 3)

        $row.Children.Add($tbName) | Out-Null
        $row.Children.Add($tbCategory) | Out-Null
        $row.Children.Add($tbDesc) | Out-Null
        $row.Children.Add($tbId) | Out-Null
        $checkbox.Content = $row

        Add-Member -InputObject $checkbox -MemberType NoteProperty -Name 'SoftwareName' -Value $displayName
        Add-Member -InputObject $checkbox -MemberType NoteProperty -Name 'SoftwareCategory' -Value $category
        Add-Member -InputObject $checkbox -MemberType NoteProperty -Name 'SoftwareDescription' -Value $description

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
                    if ($child -is [System.Windows.Controls.CheckBox] -and $child.Visibility -eq 'Visible') {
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

    if ($searchBox) {
        $searchBox.Add_TextChanged({
            Update-SoftwareSearchFilter -Window $script:MainWindow
        })
    }

    Update-SoftwareSelectionStatus -Window $Window
}
