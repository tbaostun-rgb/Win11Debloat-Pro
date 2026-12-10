<#
    .SYNOPSIS
        Applies and inspects Windows Visual Effects settings using SystemParametersInfoW
        so Control Panel\Desktop changes take effect immediately in the active session.
#>

function Initialize-VisualEffectsNativeType {
    if (-not ('Win11Debloat.VisualEffectsNative' -as [type])) {
        Add-Type -Namespace Win11Debloat -Name VisualEffectsNative -MemberDefinition @'
        [System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Sequential)]
        public struct ANIMATIONINFO {
            public uint cbSize;
            public int iMinAnimate;
        }

        [System.Runtime.InteropServices.DllImport("user32.dll", SetLastError = true)]
        [return: System.Runtime.InteropServices.MarshalAs(System.Runtime.InteropServices.UnmanagedType.Bool)]
        public static extern bool SystemParametersInfoW(
            uint uiAction,
            uint uiParam,
            System.IntPtr pvParam,
            uint fWinIni
        );

        [System.Runtime.InteropServices.DllImport("user32.dll", SetLastError = true)]
        [return: System.Runtime.InteropServices.MarshalAs(System.Runtime.InteropServices.UnmanagedType.Bool)]
        public static extern bool SystemParametersInfoW(
            uint uiAction,
            uint uiParam,
            ref ANIMATIONINFO pvParam,
            uint fWinIni
        );
'@
    }
}

function Sync-VisualEffectsSystemParameters {
    param(
        [bool]$Optimize = $true
    )

    if ($script:Params.ContainsKey('WhatIf') -or $script:Params.ContainsKey('Sysprep')) {
        return $true
    }

    if ($script:Params.ContainsKey('User') -and ((Get-UserName) -ine $env:USERNAME)) {
        return $true
    }

    try {
        Initialize-VisualEffectsNativeType

        # SPIF_UPDATEINIFILE (0x01) | SPIF_SENDCHANGE (0x02) updates both live win32k RAM and HKCU\Control Panel\Desktop.
        $fWinIni = [uint32]3
        $enableVal = if ($Optimize) { [uint32]0 } else { [uint32]1 }
        $enablePtr = if ($Optimize) { [IntPtr]::Zero } else { [IntPtr]::new(1) }

        # SPI_SETDRAGFULLWINDOWS (0x0025) & SPI_SETFONTSMOOTHING (0x004B) always kept enabled
        [void][Win11Debloat.VisualEffectsNative]::SystemParametersInfoW([uint32]0x0025, $enableVal, [IntPtr]::Zero, $fWinIni)
        [void][Win11Debloat.VisualEffectsNative]::SystemParametersInfoW([uint32]0x004B, [uint32]1, [IntPtr]::Zero, $fWinIni)

        # SPI_SETANIMATION (0x0049) controls window minimize/maximize animations (MinAnimate)
        $anim = New-Object Win11Debloat.VisualEffectsNative+ANIMATIONINFO
        $anim.cbSize = [uint32][System.Runtime.InteropServices.Marshal]::SizeOf($anim)
        $anim.iMinAnimate = if ($Optimize) { 0 } else { 1 }
        [void][Win11Debloat.VisualEffectsNative]::SystemParametersInfoW([uint32]0x0049, $anim.cbSize, [ref]$anim, $fWinIni)

        # UserPreferencesMask-backed toggles: client area, menu, combo box, listbox scroll,
        # window drop shadow, selection fade, tooltip anim/fade, cursor shadow
        $spiBoolActions = @(
            [uint32]0x1043, # SPI_SETCLIENTAREAANIMATION
            [uint32]0x1003, # SPI_SETMENUANIMATION
            [uint32]0x1005, # SPI_SETCOMBOBOXANIMATION
            [uint32]0x1007, # SPI_SETLISTBOXSMOOTHSCROLLING
            [uint32]0x1025, # SPI_SETDROPSHADOW
            [uint32]0x1015, # SPI_SETSELECTIONFADE
            [uint32]0x1017, # SPI_SETTOOLTIPANIMATION
            [uint32]0x1019, # SPI_SETTOOLTIPFADE
            [uint32]0x101B  # SPI_SETCURSORSHADOW
        )
        foreach ($action in $spiBoolActions) {
            [void][Win11Debloat.VisualEffectsNative]::SystemParametersInfoW($action, [uint32]0, $enablePtr, $fWinIni)
        }

        # Preserve VisualFXSetting (3 = Custom, 0 = Let Windows choose) after SPI updates.
        $vfPath = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects'
        if (-not (Test-Path -LiteralPath $vfPath)) {
            New-Item -Path $vfPath -Force | Out-Null
        }
        Set-ItemProperty -LiteralPath $vfPath -Name 'VisualFXSetting' -Type DWord -Value $(if ($Optimize) { 3 } else { 0 })

        return $true
    }
    catch {
        Write-Warning "Failed to synchronize live Visual Effects parameters: $($_.Exception.Message)"
        return $false
    }
}

function Test-OptimizeVisualEffectsApplied {
    try {
        $checks = @(
            @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects'; Name = 'VisualFXSetting'; Expected = 3 },
            @{ Path = 'HKCU:\Control Panel\Desktop'; Name = 'DragFullWindows'; Expected = '0' },
            @{ Path = 'HKCU:\Control Panel\Desktop'; Name = 'FontSmoothing'; Expected = '2' },
            @{ Path = 'HKCU:\Control Panel\Desktop\WindowMetrics'; Name = 'MinAnimate'; Expected = '0' },
            @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'IconsOnly'; Expected = 0 },
            @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'ListviewAlphaSelect'; Expected = 0 },
            @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'ListviewShadow'; Expected = 1 },
            @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'TaskbarAnimations'; Expected = 0 },
            @{ Path = 'HKCU:\Software\Microsoft\Windows\DWM'; Name = 'EnableAeroPeek'; Expected = 0 },
            @{ Path = 'HKCU:\Software\Microsoft\Windows\DWM'; Name = 'AlwaysHibernateThumbnails'; Expected = 0 }
        )

        foreach ($c in $checks) {
            $val = Get-ItemPropertyValue -Path $c.Path -Name $c.Name -ErrorAction Stop
            if ($val -ne $c.Expected) { return $false }
        }

        $mask = [byte[]](Get-ItemPropertyValue -Path 'HKCU:\Control Panel\Desktop' -Name 'UserPreferencesMask' -ErrorAction Stop)
        if (-not $mask -or $mask.Length -lt 5) { return $false }

        # Verify animation/shadow bits we turn off are cleared without requiring unrelated mask bits to match verbatim.
        if (($mask[0] -band 0x0E) -ne 0) { return $false }
        if (($mask[1] -band 0x0C) -ne 0) { return $false }
        if (($mask[2] -band 0x04) -ne 0) { return $false }
        if (($mask[4] -band 0x02) -ne 0) { return $false }

        return $true
    }
    catch {
        return $false
    }
}
