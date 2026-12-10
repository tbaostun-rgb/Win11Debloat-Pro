<#
    .SYNOPSIS
        Imports enabled, compatible feature settings from a JSON file into the active parameters.
#>
function Import-Settings {
    param (
        [string]$filePath,
        [string]$expectedVersion = "1.0"
    )
    
    $settingsJson = Import-JsonFile -filePath $filePath -expectedVersion $expectedVersion
    
    if (-not $settingsJson -or -not $settingsJson.Settings) {
        throw "Failed to load settings from $(Split-Path $filePath -Leaf)"
    }

    # Get current Windows build version
    $WinVersion = Get-ItemPropertyValue 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' CurrentBuild
    
    foreach ($setting in $settingsJson.Settings) {
        if ($setting.Value -eq $false) {
            continue
        }

        if ($setting.Name -eq 'InstallApps' -and -not [string]::IsNullOrWhiteSpace([string]$setting.Value)) {
            Add-Parameter 'InstallApps' ([string]$setting.Value)
            continue
        }

        if ($setting.Name -eq 'ServiceChanges' -and -not [string]::IsNullOrWhiteSpace([string]$setting.Value)) {
            Add-Parameter 'ServiceChanges' ([string]$setting.Value)
            continue
        }

        $feature = $script:Features[$setting.Name]

        # Skip unknown settings that aren't defined in Features.json
        if (-not $feature) { continue }

        # Check version and feature compatibility using Features.json
        if (-not (Test-FeatureSupportedOnBuild -Feature $feature -Build $WinVersion) -or ($feature.FeatureId -eq 'DisableModernStandbyNetworking' -and (-not $script:ModernStandbySupported))) {
           continue
        }
        
        Add-Parameter $setting.Name $setting.Value
    }
}
