# Pester 5 tests for the pure helper functions. Run from the repo root:
#   Invoke-Pester ./tests
BeforeAll {
    $env:SIDELINE_TEST = '1'
    . (Join-Path $PSScriptRoot '..\Sideline.ps1')
}

Describe 'Get-LaunchArgs' {
    It 'returns arguments after a quoted exe path' {
        Get-LaunchArgs '"C:\Program Files\Steam\steam.exe" -silent' | Should -Be '-silent'
    }
    It 'returns arguments after an unquoted exe path' {
        Get-LaunchArgs 'C:\Tools\app.exe --minimized' | Should -Be '--minimized'
    }
    It 'returns nothing for an empty command line' {
        Get-LaunchArgs '' | Should -Be ''
    }
}

Describe 'Get-SafeLaunchArgs' {
    It 'keeps ordinary start-up flags' {
        Get-SafeLaunchArgs '"C:\Steam\steam.exe" -silent' | Should -Be '-silent'
    }
    It 'drops app links and URLs' {
        Get-SafeLaunchArgs '"C:\x\Discord.exe" discord://-/channels/1/2 --start-minimized' | Should -Be '--start-minimized'
    }
    It 'drops updater hand-off flags' {
        Get-SafeLaunchArgs '"C:\x\Discord.exe" --squirrel-firstrun' | Should -Be ''
        Get-SafeLaunchArgs '"C:\x\app.exe" --updated --hidden' | Should -Be '--hidden'
    }
    It 'keeps quoted arguments together' {
        Get-SafeLaunchArgs '"C:\x\app.exe" --profile "My Profile" --url=https://example.com' |
            Should -Be '--profile "My Profile"'
    }
}

Describe 'Get-StableLauncher' {
    BeforeAll {
        $root = Join-Path $TestDrive 'Discord'
        New-Item -ItemType Directory -Path (Join-Path $root 'app-1.0.9172') -Force | Out-Null
        Set-Content -Path (Join-Path $root 'Update.exe') -Value ''
        $script:exe = Join-Path $root 'app-1.0.9172\Discord.exe'
    }
    It 'finds Update.exe for a Squirrel-style versioned folder' {
        $l = Get-StableLauncher $script:exe ''
        $l.Path | Should -Be (Join-Path $root 'Update.exe')
        $l.Args | Should -Be '--processStart "Discord.exe"'
    }
    It 'passes saved arguments through' {
        (Get-StableLauncher $script:exe '--start-minimized').Args |
            Should -Be '--processStart "Discord.exe" --process-start-args "--start-minimized"'
    }
    It 'returns nothing for a normal install folder' {
        Get-StableLauncher 'C:\Program Files\Steam\steam.exe' '' | Should -BeNullOrEmpty
    }
}

Describe 'Protected apps' {
    It 'hides local AI runtimes from the list' {
        $script:Hidden.Contains('ollama') | Should -BeTrue
        $script:Hidden.Contains('LM Studio') | Should -BeTrue
    }
    It 'never offers Windows itself' {
        Test-Candidate ([pscustomobject]@{ ExecutablePath = "$env:WINDIR\explorer.exe"; ProcessId = 1; Name = 'explorer.exe' }) |
            Should -BeFalse
    }
    It 'offers an ordinary app' {
        Test-Candidate ([pscustomobject]@{ ExecutablePath = 'C:\Apps\Spotify\Spotify.exe'; ProcessId = 1; Name = 'Spotify.exe' }) |
            Should -BeTrue
    }
}

Describe 'Profiles' {
    It 'starts with AI and Gaming profiles' {
        @($script:Profiles.Keys) | Should -Contain 'AI'
        @($script:Profiles.Keys) | Should -Contain 'Gaming'
    }
    It 'finds a profile regardless of case' {
        Find-ProfileName 'gaming' | Should -Be 'Gaming'
        Find-ProfileName 'nope' | Should -BeNullOrEmpty
    }
    It 'points the close list at the selected profile' {
        Select-Profile 'Gaming'
        $script:ActiveProfile | Should -Be 'Gaming'
        $script:CloseList.Contains('Spotify') | Should -BeTrue
        $script:CloseList.Contains('Steam') | Should -BeFalse
        Select-Profile 'AI'
        $script:CloseList.Contains('Steam') | Should -BeTrue
    }
    It 'falls back to the first profile for an unknown name' {
        Select-Profile 'does-not-exist'
        $script:ActiveProfile | Should -Be (@($script:Profiles.Keys)[0])
    }
}

Describe 'VRAM readout' {
    It 'reads per-process GPU memory without throwing, even with no GPU' {
        { [Sideline.Native]::GpuDedicatedByPid() } | Should -Not -Throw
        [Sideline.Native]::GpuDedicatedByPid().GetType().Name | Should -Match 'Dictionary'
    }
    It 'reports total GPU memory or -1 when the counters are missing' {
        [Sideline.Native]::GpuDedicatedUsed() | Should -BeGreaterOrEqual -1
    }
}

Describe 'Themes' {
    It 'offers dark and light themes' {
        @($script:Themes.Values | Where-Object { $_.Dark }).Count | Should -BeGreaterThan 1
        @($script:Themes.Values | Where-Object { -not $_.Dark }).Count | Should -BeGreaterThan 1
        $script:Themes.Contains($DefaultTheme) | Should -BeTrue
    }
    It 'gives every theme the same colors, written as #RRGGBB' {
        $expected = @($script:Themes[$DefaultTheme].Keys | Sort-Object) -join ','
        foreach ($name in $script:Themes.Keys) {
            $t = $script:Themes[$name]
            (@($t.Keys | Sort-Object) -join ',') | Should -Be $expected -Because "$name should define the same colors"
            foreach ($k in $t.Keys) {
                if ($k -ne 'Dark') { $t[$k] | Should -Match '^#[0-9A-Fa-f]{6}$' -Because "$name.$k is a color" }
            }
        }
    }
    It 'keeps the sidelining list dark in dark themes' {
        foreach ($name in $script:Themes.Keys) {
            if (-not $script:Themes[$name].Dark) { continue }
            $p = Get-ThemePalette $name
            Get-ContrastRatio $p.Panel $p.Surface   | Should -BeLessThan 1.6 -Because "$name sidelining list should sit close to the other list"
            Get-ContrastRatio $p.MainBtn $p.Text    | Should -BeGreaterThan 1.3 -Because "$name main button should not be a white block"
        }
    }
    It 'keeps text readable in every theme' {
        foreach ($name in $script:Themes.Keys) {
            $p = Get-ThemePalette $name
            Get-ContrastRatio $p.Text $p.Surface             | Should -BeGreaterThan 7   -Because "$name text in the left list"
            Get-ContrastRatio $p.Text $p.Win                 | Should -BeGreaterThan 7   -Because "$name text on the window"
            Get-ContrastRatio $p.Text $p.Hover               | Should -BeGreaterThan 7   -Because "$name text on a hovered row"
            Get-ContrastRatio $p.TextMuted $p.Surface        | Should -BeGreaterThan 4.5 -Because "$name muted text in the left list"
            Get-ContrastRatio $p.TextMuted $p.Surface2       | Should -BeGreaterThan 4.5 -Because "$name search hint"
            Get-ContrastRatio $p.TextMuted $p.Win            | Should -BeGreaterThan 4.5 -Because "$name status text"
            Get-ContrastRatio $p.OnMainBtn $p.MainBtn        | Should -BeGreaterThan 4.5 -Because "$name main button"
            Get-ContrastRatio $p.OnBarUsed $p.BarUsed        | Should -BeGreaterThan 4.5 -Because "$name in-use bar"
            Get-ContrastRatio $p.OnAccent $p.Accent          | Should -BeGreaterThan 4.5 -Because "$name freed bar"
            Get-ContrastRatio $p.OnPanel $p.Panel            | Should -BeGreaterThan 4.5 -Because "$name text in the sidelining list"
            Get-ContrastRatio $p.OnPanel $p.PanelHover       | Should -BeGreaterThan 4.5 -Because "$name text on a hovered sidelining row"
            Get-ContrastRatio $p.OnPanelMuted $p.Panel       | Should -BeGreaterThan 4.5 -Because "$name muted text in the sidelining list"
            Get-ContrastRatio $p.OnChipOn $p.ChipOn          | Should -BeGreaterThan 4.5 -Because "$name Stays closed chip"
            Get-ContrastRatio $p.AccentText $p.Win           | Should -BeGreaterThan 4.5 -Because "$name headline number"
            Get-ContrastRatio $p.AccentText $p.Surface       | Should -BeGreaterThan 4.5 -Because "$name Sideline all link"
            Get-ContrastRatio $p.AccentText $p.AccentSoft    | Should -BeGreaterThan 4.5 -Because "$name sideline arrow"
            foreach ($k in 'Ok', 'Warn', 'Err') {
                Get-ContrastRatio $p[$k] $p.Win              | Should -BeGreaterThan 3   -Because "$name $k status dot"
            }
        }
    }
    It 'measures contrast the standard way' {
        [Math]::Round((Get-ContrastRatio '#000000' '#FFFFFF'), 1) | Should -Be 21
        [Math]::Round((Get-ContrastRatio '#777777' '#777777'), 1) | Should -Be 1
    }
    It 'blends two colors' {
        Get-BlendedColor '#000000' '#FFFFFF' 0   | Should -Be '#000000'
        Get-BlendedColor '#000000' '#FFFFFF' 1   | Should -Be '#FFFFFF'
        Get-BlendedColor '#000000' '#FFFFFF' 0.5 | Should -Be '#808080'
    }
    It 'finds a theme regardless of case, and knows Auto' {
        Find-ThemeName 'daylight' | Should -Be 'Daylight'
        Find-ThemeName 'AUTO'     | Should -Be 'Auto'
        Find-ThemeName 'nope'     | Should -BeNullOrEmpty
        Find-ThemeName ''         | Should -BeNullOrEmpty
    }
    It 'falls back to the default theme for an unknown name' {
        Resolve-ThemeName 'nope' | Should -Be $DefaultTheme
        Resolve-ThemeName ''     | Should -Be $DefaultTheme
    }
    It 'turns Auto into a real light or dark theme' {
        Resolve-ThemeName 'Auto' | Should -BeIn @('Daylight', 'Midnight')
    }
    It 'supplies every color the window asks for' {
        $asked = [regex]::Matches($xaml, '\{DynamicResource (\w+)\}') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique
        $asked.Count | Should -BeGreaterThan 10
        foreach ($name in $script:Themes.Keys) {
            $p = Get-ThemePalette $name
            foreach ($k in $asked) {
                $p.ContainsKey($k) | Should -BeTrue -Because "$name needs a $k color"
            }
        }
    }
    It 'remembers the picked theme' {
        $before = $script:ThemeName
        try {
            Set-Theme 'sand'
            $script:ThemeName | Should -Be 'Sand'
            Set-Theme 'not-a-theme'
            $script:ThemeName | Should -Be $DefaultTheme
        } finally { Set-Theme $before }
    }
}

Describe 'Window layout' {
    It 'is well-formed XAML with no hard-coded colors' {
        { [xml]$xaml } | Should -Not -Throw
        # Black (shadows) and White (close button hover) are the only literal colors allowed
        [regex]::Matches($xaml, '#[0-9A-Fa-f]{6,8}\b').Count | Should -Be 0
    }
    It 'names every control the script looks up' {
        foreach ($n in 'ProfileBtn', 'ThemeBtn', 'SettingsBtn', 'KeepList', 'SideList', 'RestoreBtn', 'EnterBtn', 'MenuPopup', 'MenuPanel', 'Dialog', 'DialogInput') {
            $xaml | Should -Match ('x:Name="{0}"' -f $n)
        }
    }
}

Describe 'Names in the window' {
    It 'gives no control the name of a variable the script already uses' {
        # Controls become script variables of the same name, so a clash silently replaces the script's own data
        $names = $script:ControlNames
        $names.Count | Should -BeGreaterThan 20
        foreach ($n in $names) {
            $taken = Get-Variable -Name $n -ValueOnly -ErrorAction SilentlyContinue
            $xaml | Should -Match ('x:Name="{0}"' -f $n)
            ($null -eq $taken -or $taken -is [System.Windows.DependencyObject]) | Should -BeTrue -Because "the $n control would overwrite the script's `$$n"
        }
    }
    It 'keeps the list of apps to close as a set of names' {
        $script:CloseList.GetType().Name | Should -Match 'HashSet'
        { $script:CloseList.Contains('Spotify') } | Should -Not -Throw
    }
    It 'gives no color the name of a style' {
        $styles = [regex]::Matches($xaml, 'x:Key="(\w+)"') | ForEach-Object { $_.Groups[1].Value }
        foreach ($k in (Get-ThemePalette $DefaultTheme).Keys) { $styles | Should -Not -Contain $k }
    }
}

Describe 'Profile names' {
    It 'trims a typed name' {
        Get-CleanProfileName '  Streaming ' | Should -Be 'Streaming'
    }
    It 'rejects an empty name' {
        Get-CleanProfileName '   ' | Should -BeNullOrEmpty
    }
}

Describe 'Memory bars' {
    It 'formats megabytes as gigabytes' {
        Format-GB 6963 | Should -Be ('{0:N1} GB' -f 6.8)
    }
    It 'knows singular from plural' {
        Get-Plural 1 | Should -Be ''
        Get-Plural 9 | Should -Be 's'
    }
    It 'keeps the two lists as separate views of the same apps' {
        # An empty view sends nothing down the pipe, so test the variable itself
        ($null -ne $script:KeepView)  | Should -BeTrue
        ($null -ne $script:CloseView) | Should -BeTrue
        [object]::ReferenceEquals($script:KeepView, $script:CloseView) | Should -BeFalse
    }
}
