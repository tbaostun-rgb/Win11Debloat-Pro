# MainWindow-ProExtensions.ps1
# Renders Pro (custom) tweaks and Windows Services optimization controls on the dedicated Pro Extensions tab.

function Get-SavedServiceChangesFromSettingsJson {
    param($SettingsJson)

    $map = @{}
    if (-not $SettingsJson -or -not $SettingsJson.Settings) {
        return $map
    }

    foreach ($setting in $SettingsJson.Settings) {
        if ($setting.Name -eq 'ServiceChanges' -and -not [string]::IsNullOrWhiteSpace([string]$setting.Value)) {
            foreach ($action in (ConvertTo-ServiceActionList -ServiceChangesSpec ([string]$setting.Value))) {
                $map[$action.ServiceName] = $action.TargetMode
            }
            break
        }
    }

    return $map
}

function Get-SelectedServiceActions {
    param(
        [System.Windows.Window]$Window
    )

    $servicesPanel = $Window.FindName('ServicesSelectionPanel')
    if (-not $servicesPanel) { return @() }

    $actions = @()
    foreach ($rowBorder in $servicesPanel.Children) {
        if ($rowBorder -isnot [System.Windows.Controls.Border]) { continue }
        $combo = $rowBorder.Tag
        if ($combo -isnot [System.Windows.Controls.ComboBox]) { continue }

        $targetMode = switch ($combo.SelectedIndex) {
            1 { 'Manual' }
            2 { 'Disabled' }
            default { $null }
        }
        if (-not $targetMode) { continue }

        $actions += [PSCustomObject]@{
            ServiceName = [string]$combo.ServiceName
            TargetMode  = $targetMode
            DisplayName = [string]$combo.DisplayName
        }
    }

    return @($actions)
}

function Update-ServicesSelectionStatus {
    param(
        [System.Windows.Window]$Window
    )

    $statusText = $Window.FindName('ServicesSelectionStatus')
    if (-not $statusText) { return }

    $count = @(Get-SelectedServiceActions -Window $Window).Count
    if ($count -gt 0) {
        $statusText.Text = Get-Translation -Key 'ServicesSelectionStatusSelected' -Count $count -FormatArgs @($count)
    }
    else {
        $statusText.Text = ''
    }
}

function Get-LocalizedServiceStartupText {
    param([string]$StartupLabel)

    switch ($StartupLabel) {
        'Automatic'        { return (Get-Translation -Key 'ServiceStateAutomatic') }
        'AutomaticDelayed' { return (Get-Translation -Key 'ServiceStateAutomaticDelayed') }
        'Manual'           { return (Get-Translation -Key 'ServiceStateManual') }
        'Disabled'         { return (Get-Translation -Key 'ServiceStateDisabled') }
        'NotInstalled'     { return (Get-Translation -Key 'ServiceStateNotInstalled') }
        default            { return (Get-Translation -Key 'ServiceStateUnknown') }
    }
}

function Update-ProExtensionsSearchFilter {
    param(
        [System.Windows.Window]$Window
    )

    $searchBox = $Window.FindName('ProSearchBox')
    $placeholder = $Window.FindName('ProSearchPlaceholder')
    $servicesPanel = $Window.FindName('ServicesSelectionPanel')
    $col0 = $Window.FindName('ProTweaksCol0')
    $col1 = $Window.FindName('ProTweaksCol1')
    if (-not $searchBox) { return }

    $query = $searchBox.Text.Trim()
    if ($placeholder) {
        $placeholder.Visibility = if ([string]::IsNullOrWhiteSpace($searchBox.Text)) { 'Visible' } else { 'Collapsed' }
    }

    foreach ($col in @($col0, $col1)) {
        if (-not $col) { continue }
        foreach ($child in $col.Children) {
            if ($child -isnot [System.Windows.Controls.CheckBox]) { continue }
            if ([string]::IsNullOrWhiteSpace($query)) {
                $child.ClearValue([System.Windows.Controls.Control]::BackgroundProperty)
                continue
            }
            $label = [string]$child.Content
            if ($label.IndexOf($query, [System.StringComparison]::OrdinalIgnoreCase) -ge 0 -or
                ([string]$child.Name).IndexOf($query, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
                $child.SetResourceReference([System.Windows.Controls.Control]::BackgroundProperty, 'SearchHighlightColor')
            }
            else {
                $child.ClearValue([System.Windows.Controls.Control]::BackgroundProperty)
            }
        }
    }

    if ($servicesPanel) {
        foreach ($rowBorder in $servicesPanel.Children) {
            if ($rowBorder -isnot [System.Windows.Controls.Border]) { continue }
            $combo = $rowBorder.Tag
            if (-not $combo) { continue }

            if ([string]::IsNullOrWhiteSpace($query)) {
                $rowBorder.Visibility = 'Visible'
                continue
            }

            $haystack = "$($combo.DisplayName) $($combo.ServiceName) $($combo.RiskLevel) $($combo.ServiceDescription)"
            $rowBorder.Visibility = if ($haystack.IndexOf($query, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
                'Visible'
            }
            else {
                'Collapsed'
            }
        }
    }
}

function Get-ServiceTargetComboIndex {
    param(
        [string]$TargetMode,
        [string]$CurrentStartupLabel
    )

    if (-not [string]::IsNullOrWhiteSpace($TargetMode) -and $CurrentStartupLabel -eq $TargetMode) {
        return 0
    }

    switch ($TargetMode) {
        'Manual'   { return 1 }
        'Disabled' { return 2 }
        default    { return 0 }
    }
}

function Refresh-ServicesCurrentStatesInUi {
    param(
        [System.Windows.Window]$Window
    )

    $servicesPanel = $Window.FindName('ServicesSelectionPanel')
    if (-not $servicesPanel) { return }

    foreach ($rowBorder in $servicesPanel.Children) {
        if ($rowBorder -isnot [System.Windows.Controls.Border]) { continue }
        $combo = $rowBorder.Tag
        if (-not $combo -or -not $combo.CurrentStateBlock) { continue }

        $info = Get-ServiceCurrentStartupInfo -ServiceName ([string]$combo.ServiceName)
        $combo.CurrentStartupLabel = $info.StartupLabel
        $combo.CurrentStateBlock.Text = Get-LocalizedServiceStartupText -StartupLabel $info.StartupLabel
    }
}

function Initialize-MainWindowProExtensions {
    param(
        [System.Windows.Window]$Window,
        [int]$WinVersion,
        $LastUsedSettingsJson = $null
    )

    $col0 = $Window.FindName('ProTweaksCol0')
    $col1 = $Window.FindName('ProTweaksCol1')
    $servicesPanel = $Window.FindName('ServicesSelectionPanel')

    # ---- 1. Build Pro System Tweaks (Origin = 'Pro' in Features.json) ----
    if ($col0 -and $col1) {
        $col0.Children.Clear()
        $col1.Children.Clear()

        $featuresJson = Import-JsonFile -filePath $script:FeaturesFilePath -expectedVersion '1.0'
        if ($featuresJson -and $featuresJson.Features) {
            $categoryIdByName = @{}
            foreach ($cat in $featuresJson.Categories) {
                $categoryIdByName[$cat.Name] = $cat.CategoryId
            }

            $proFeatures = @($featuresJson.Features | Where-Object {
                $_.Origin -eq 'Pro' -and
                -not [string]::IsNullOrWhiteSpace([string]$_.Category) -and
                (Test-FeatureSupportedOnBuild -Feature $_ -Build $WinVersion)
            })

            $i = 0
            foreach ($feature in $proFeatures) {
                $categoryId = if ($feature.Category -and $categoryIdByName.ContainsKey($feature.Category)) { $categoryIdByName[$feature.Category] } else { 'System' }
                $mapping = @{ Type = 'feature'; FeatureId = $feature.FeatureId; CategoryId = $categoryId; Origin = 'Pro' }
                $text = Get-TweakControlText -Mapping $mapping
                $controlName = ("Feature_{0}_Combo" -f $feature.FeatureId) -replace '[^a-zA-Z0-9_]', ''

                $checkbox = New-Object System.Windows.Controls.CheckBox
                $checkbox.Content = $text.Label
                $checkbox.Name = $controlName
                $checkbox.SetValue([System.Windows.Automation.AutomationProperties]::NameProperty, $text.Label)
                $checkbox.IsChecked = $false
                $checkbox.Style = $Window.Resources['FeatureCheckboxStyle']

                if ($text.ToolTip -and $text.ToolTip -ne $feature.FeatureId) {
                    $tipBlock = New-Object System.Windows.Controls.TextBlock
                    $tipBlock.Text = $text.ToolTip
                    $tipBlock.TextWrapping = 'Wrap'
                    $tipBlock.MaxWidth = 420
                    $checkbox.ToolTip = $tipBlock
                    [System.Windows.Controls.ToolTipService]::SetShowOnDisabled($checkbox, $true)
                }

                $targetCol = if ($i % 2 -eq 0) { $col0 } else { $col1 }
                $targetCol.Children.Add($checkbox) | Out-Null

                try {
                    [System.Windows.NameScope]::SetNameScope($checkbox, [System.Windows.NameScope]::GetNameScope($Window))
                    $Window.RegisterName($controlName, $checkbox)
                }
                catch { }

                $script:UiControlMappings[$controlName] = $mapping
                $i++
            }
        }
    }

    # ---- 2. Build Windows Services Optimization List ----
    if ($servicesPanel) {
        $servicesPanel.Children.Clear()
        $isZh = $script:Lang -and ($script:Lang.LanguageCode -like 'zh-*')
        $savedServiceMap = Get-SavedServiceChangesFromSettingsJson -SettingsJson $LastUsedSettingsJson
        $services = Import-ServicesFromJson

        $brushSafe = $Window.Resources['AppRecommendationSafeColor']
        $brushOptional = $Window.Resources['AppRecommendationOptionalColor']

        foreach ($svc in $services) {
            $svcName = [string]$svc.ServiceName
            $displayName = if ($isZh -and $svc.DisplayNameZh) { [string]$svc.DisplayNameZh } elseif ($svc.DisplayName) { [string]$svc.DisplayName } else { $svcName }
            $desc = if ($isZh -and $svc.DescriptionZh) { [string]$svc.DescriptionZh } elseif ($svc.Description) { [string]$svc.Description } else { '' }
            $risk = if ($svc.RiskLevel -eq 'Safe') { 'Safe' } else { 'Optional' }
            $recommended = if ($svc.RecommendedMode -in @('Manual', 'Disabled')) { [string]$svc.RecommendedMode } else { 'Manual' }

            $info = Get-ServiceCurrentStartupInfo -ServiceName $svcName
            $currentText = Get-LocalizedServiceStartupText -StartupLabel $info.StartupLabel

            $rowBorder = New-Object System.Windows.Controls.Border
            $rowBorder.BorderThickness = [System.Windows.Thickness]::new(0, 0, 0, 1)
            $rowBorder.SetResourceReference([System.Windows.Controls.Border]::BorderBrushProperty, 'AppBorderColor')
            $rowBorder.Padding = [System.Windows.Thickness]::new(8, 6, 8, 6)

            $rowGrid = New-Object System.Windows.Controls.Grid
            $c0 = New-Object System.Windows.Controls.ColumnDefinition; $c0.Width = [System.Windows.GridLength]::new(74)
            $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = [System.Windows.GridLength]::new(240)
            $c2 = New-Object System.Windows.Controls.ColumnDefinition; $c2.Width = [System.Windows.GridLength]::new(115)
            $c3 = New-Object System.Windows.Controls.ColumnDefinition; $c3.Width = [System.Windows.GridLength]::new(128)
            $c4 = New-Object System.Windows.Controls.ColumnDefinition; $c4.Width = [System.Windows.GridLength]::new(1, [System.Windows.GridUnitType]::Star)
            $rowGrid.ColumnDefinitions.Add($c0)
            $rowGrid.ColumnDefinitions.Add($c1)
            $rowGrid.ColumnDefinitions.Add($c2)
            $rowGrid.ColumnDefinitions.Add($c3)
            $rowGrid.ColumnDefinitions.Add($c4)

            # Column 0: Risk indicator dot + label
            $riskPanel = New-Object System.Windows.Controls.StackPanel
            $riskPanel.Orientation = 'Horizontal'
            $riskPanel.VerticalAlignment = 'Center'
            $dot = New-Object System.Windows.Shapes.Ellipse
            $dot.Width = 9
            $dot.Height = 9
            $dot.Margin = [System.Windows.Thickness]::new(0, 1, 5, 0)
            $dot.Fill = if ($risk -eq 'Safe') { $brushSafe } else { $brushOptional }
            $tbRisk = New-Object System.Windows.Controls.TextBlock
            $tbRisk.Text = if ($risk -eq 'Safe') { Get-Translation -Key 'ServicesRiskSafe' } else { Get-Translation -Key 'ServicesRiskOptional' }
            $tbRisk.FontSize = 12
            $tbRisk.FontWeight = [System.Windows.FontWeights]::SemiBold
            $tbRisk.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'AppFgColor')
            $riskPanel.Children.Add($dot) | Out-Null
            $riskPanel.Children.Add($tbRisk) | Out-Null
            [System.Windows.Controls.Grid]::SetColumn($riskPanel, 0)

            # Column 1: Service DisplayName
            $tbName = New-Object System.Windows.Controls.TextBlock
            $tbName.Text = $displayName
            $tbName.ToolTip = "$displayName ($svcName)"
            $tbName.Style = $Window.Resources['AppNameTextStyle']
            $tbName.TextTrimming = 'CharacterEllipsis'
            $tbName.Margin = [System.Windows.Thickness]::new(4, 0, 8, 0)
            [System.Windows.Controls.Grid]::SetColumn($tbName, 1)

            # Column 2: Current live startup state
            $tbCurrent = New-Object System.Windows.Controls.TextBlock
            $tbCurrent.Text = $currentText
            $tbCurrent.Style = $Window.Resources['AppIdTextStyle']
            $tbCurrent.FontSize = 12
            $tbCurrent.Margin = [System.Windows.Thickness]::new(4, 0, 8, 0)
            [System.Windows.Controls.Grid]::SetColumn($tbCurrent, 2)

            # Column 3: Target action ComboBox
            $combo = New-Object System.Windows.Controls.ComboBox
            $combo.Margin = [System.Windows.Thickness]::new(0, 0, 10, 0)
            $combo.VerticalAlignment = 'Center'
            $combo.SetValue([System.Windows.Automation.AutomationProperties]::NameProperty, $displayName)
            foreach ($optKey in @('TweaksOptionNoChange', 'ServiceTargetManual', 'ServiceTargetDisabled')) {
                $item = New-Object System.Windows.Controls.ComboBoxItem
                $item.Content = Get-Translation -Key $optKey
                $combo.Items.Add($item) | Out-Null
            }

            if ($savedServiceMap.ContainsKey($svcName)) {
                $combo.SelectedIndex = Get-ServiceTargetComboIndex -TargetMode $savedServiceMap[$svcName] -CurrentStartupLabel $info.StartupLabel
            }
            else {
                $combo.SelectedIndex = 0
            }

            if (-not $info.Exists) {
                $combo.IsEnabled = $false
                $combo.SelectedIndex = 0
            }

            [System.Windows.Controls.Grid]::SetColumn($combo, 3)

            # Column 4: Description
            $tbDesc = New-Object System.Windows.Controls.TextBlock
            $tbDesc.Text = $desc
            $tbDesc.ToolTip = $desc
            $tbDesc.Style = $Window.Resources['AppDescTextStyle']
            $tbDesc.Opacity = 0.85
            [System.Windows.Controls.Grid]::SetColumn($tbDesc, 4)

            Add-Member -InputObject $combo -MemberType NoteProperty -Name 'ServiceName' -Value $svcName
            Add-Member -InputObject $combo -MemberType NoteProperty -Name 'DisplayName' -Value $displayName
            Add-Member -InputObject $combo -MemberType NoteProperty -Name 'RiskLevel' -Value $risk
            Add-Member -InputObject $combo -MemberType NoteProperty -Name 'RecommendedMode' -Value $recommended
            Add-Member -InputObject $combo -MemberType NoteProperty -Name 'ServiceDescription' -Value $desc
            Add-Member -InputObject $combo -MemberType NoteProperty -Name 'CurrentStartupLabel' -Value $info.StartupLabel
            Add-Member -InputObject $combo -MemberType NoteProperty -Name 'CurrentStateBlock' -Value $tbCurrent

            $combo.Add_SelectionChanged({
                Update-ServicesSelectionStatus -Window $script:MainWindow
            })

            $rowGrid.Children.Add($riskPanel) | Out-Null
            $rowGrid.Children.Add($tbName) | Out-Null
            $rowGrid.Children.Add($tbCurrent) | Out-Null
            $rowGrid.Children.Add($combo) | Out-Null
            $rowGrid.Children.Add($tbDesc) | Out-Null

            $rowBorder.Child = $rowGrid
            $rowBorder.Tag = $combo
            $servicesPanel.Children.Add($rowBorder) | Out-Null
        }
    }

    # ---- 3. Wire Pro Tweaks & Services Toolbar Buttons ----
    $proSelectAllBtn = $Window.FindName('ProTweaksSelectAllBtn')
    if ($proSelectAllBtn) {
        $proSelectAllBtn.Add_Click({
            $w = $script:MainWindow
            foreach ($colName in @('ProTweaksCol0', 'ProTweaksCol1')) {
                $col = $w.FindName($colName)
                if (-not $col) { continue }
                foreach ($child in $col.Children) {
                    if ($child -is [System.Windows.Controls.CheckBox] -and $child.IsEnabled) {
                        $child.IsChecked = $true
                    }
                }
            }
        })
    }

    $proClearBtn = $Window.FindName('ProTweaksClearBtn')
    if ($proClearBtn) {
        $proClearBtn.Add_Click({
            $w = $script:MainWindow
            foreach ($colName in @('ProTweaksCol0', 'ProTweaksCol1')) {
                $col = $w.FindName($colName)
                if (-not $col) { continue }
                foreach ($child in $col.Children) {
                    if ($child -is [System.Windows.Controls.CheckBox]) {
                        $child.IsChecked = $false
                        $child.IsEnabled = $true
                    }
                }
            }
        })
    }

    $servicesSafeBtn = $Window.FindName('ServicesSafePresetBtn')
    if ($servicesSafeBtn) {
        $servicesSafeBtn.Add_Click({
            $w = $script:MainWindow
            $panel = $w.FindName('ServicesSelectionPanel')
            if ($panel) {
                foreach ($rowBorder in $panel.Children) {
                    $combo = $rowBorder.Tag
                    if ($combo -is [System.Windows.Controls.ComboBox] -and $combo.IsEnabled -and $combo.RiskLevel -eq 'Safe') {
                        $combo.SelectedIndex = Get-ServiceTargetComboIndex -TargetMode ([string]$combo.RecommendedMode) -CurrentStartupLabel ([string]$combo.CurrentStartupLabel)
                    }
                }
            }
            Update-ServicesSelectionStatus -Window $w
        })
    }

    $servicesClearBtn = $Window.FindName('ClearServicesSelectionBtn')
    if ($servicesClearBtn) {
        $servicesClearBtn.Add_Click({
            $w = $script:MainWindow
            $panel = $w.FindName('ServicesSelectionPanel')
            if ($panel) {
                foreach ($rowBorder in $panel.Children) {
                    $combo = $rowBorder.Tag
                    if ($combo -is [System.Windows.Controls.ComboBox]) {
                        $combo.SelectedIndex = 0
                    }
                }
            }
            Update-ServicesSelectionStatus -Window $w
        })
    }

    $restoreServiceBackupBtn = $Window.FindName('RestoreServiceBackupBtn')
    if ($restoreServiceBackupBtn) {
        $restoreServiceBackupBtn.Add_Click({
            $w = $script:MainWindow
            $latest = Get-LatestServiceBackup
            if (-not $latest) {
                Show-MessageBox -Owner $w -Message (Get-Translation -Key 'ServicesNoBackupMessage') -Title (Get-Translation -Key 'ServicesRestoreBackupTitle') -Button 'OK' -Icon 'Information' | Out-Null
                return
            }

            $confirm = Show-MessageBox -Owner $w -Message (Get-Translation -Key 'ServicesRestoreConfirmMessage' -FormatArgs @($latest.Name)) -Title (Get-Translation -Key 'ServicesRestoreBackupTitle') -Button 'YesNo' -Icon 'Question'
            if ($confirm -ne 'Yes') { return }

            $res = Restore-LatestServiceBackup
            Refresh-ServicesCurrentStatesInUi -Window $w

            if ($res.Failed -eq 0) {
                Show-MessageBox -Owner $w -Message (Get-Translation -Key 'ServicesRestoreSuccessMessage' -FormatArgs @($res.Restored)) -Title (Get-Translation -Key 'ServicesRestoreBackupTitle') -Button 'OK' -Icon 'Information' | Out-Null
            }
            else {
                Show-MessageBox -Owner $w -Message (Get-Translation -Key 'ServicesRestorePartialMessage' -FormatArgs @($res.Restored, $res.Failed)) -Title (Get-Translation -Key 'ServicesRestoreBackupTitle') -Button 'OK' -Icon 'Warning' | Out-Null
            }
        })
    }

    $searchBox = $Window.FindName('ProSearchBox')
    if ($searchBox) {
        $searchBox.Add_TextChanged({
            Update-ProExtensionsSearchFilter -Window $script:MainWindow
        })
    }

    Update-ServicesSelectionStatus -Window $Window
}
