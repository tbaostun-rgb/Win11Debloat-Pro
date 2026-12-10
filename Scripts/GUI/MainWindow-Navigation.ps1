# MainWindow-Navigation.ps1
# Wizard navigation helpers: tab navigation buttons and progress indicators.

function Update-NavigationButtons {
    param(
        [System.Windows.Window]$Window,
        [System.Windows.Controls.TabControl]$TabControl
    )

    $currentIndex = $TabControl.SelectedIndex
    $totalTabs = $TabControl.Items.Count

    $previousBtn = $Window.FindName('PreviousBtn')
    $nextBtn = $Window.FindName('NextBtn')

    $homeIndex = 0
    $overviewIndex = $totalTabs - 1

    # Navigation button visibility
    if ($currentIndex -eq $homeIndex) {
        $nextBtn.Visibility = 'Collapsed'
        $previousBtn.Visibility = 'Collapsed'
    }
    elseif ($currentIndex -eq $overviewIndex) {
        $nextBtn.Visibility = 'Collapsed'
        $previousBtn.Visibility = 'Visible'
    }
    else {
        $nextBtn.Visibility = 'Visible'
        $previousBtn.Visibility = 'Visible'
    }

    # Update progress indicators
    # Tab indices: 0=Home, 1=App Removal, 2=Tweaks, 3=Pro Extensions & Services, 4=Software Install, 5=Deployment Settings
    $progressIndicator1 = $Window.FindName('ProgressIndicator1') # App Removal
    $progressIndicator2 = $Window.FindName('ProgressIndicator2') # Tweaks
    $progressIndicator3 = $Window.FindName('ProgressIndicator3') # Pro Extensions & Services
    $progressIndicator4 = $Window.FindName('ProgressIndicator4') # Software Install
    $progressIndicator5 = $Window.FindName('ProgressIndicator5') # Deployment Settings
    $bottomNavGrid = $Window.FindName('BottomNavGrid')

    # Hide bottom navigation on home page
    if ($currentIndex -eq 0) {
        $bottomNavGrid.Visibility = 'Collapsed'
    }
    else {
        $bottomNavGrid.Visibility = 'Visible'
    }

    # Update indicator colors based on current tab
    if ($currentIndex -ge 1) {
        $progressIndicator1.Fill = $Window.Resources['ProgressActiveColor']
    }
    else {
        $progressIndicator1.Fill = $Window.Resources['ProgressInactiveColor']
    }

    if ($currentIndex -ge 2) {
        $progressIndicator2.Fill = $Window.Resources['ProgressActiveColor']
    }
    else {
        $progressIndicator2.Fill = $Window.Resources['ProgressInactiveColor']
    }

    if ($currentIndex -ge 3) {
        $progressIndicator3.Fill = $Window.Resources['ProgressActiveColor']
    }
    else {
        $progressIndicator3.Fill = $Window.Resources['ProgressInactiveColor']
    }

    if ($progressIndicator4) {
        if ($currentIndex -ge 4) {
            $progressIndicator4.Fill = $Window.Resources['ProgressActiveColor']
        }
        else {
            $progressIndicator4.Fill = $Window.Resources['ProgressInactiveColor']
        }
    }

    if ($progressIndicator5) {
        if ($currentIndex -ge 5) {
            $progressIndicator5.Fill = $Window.Resources['ProgressActiveColor']
        }
        else {
            $progressIndicator5.Fill = $Window.Resources['ProgressInactiveColor']
        }
    }
}
