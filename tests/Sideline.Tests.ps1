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
