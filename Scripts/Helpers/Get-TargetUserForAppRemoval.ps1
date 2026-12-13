# Target is determined from $script:Params["AppRemovalTarget"] or defaults to "CurrentUser"
# Target values: "CurrentUser", "AllUsers" (removes for all users + from image), or a specific username
function Get-TargetUserForAppRemoval {
    if ($script:Params.ContainsKey("AppRemovalTarget")) {
        return $script:Params["AppRemovalTarget"]
    }
    
    return "CurrentUser"
}
