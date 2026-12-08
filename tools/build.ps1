<#
    Builds Sideline.exe, the installer and a portable zip into dist\.
    Run from anywhere on Windows:  powershell -File tools\build.ps1 -Version 1.2.3
    Needs Inno Setup 6 (https://jrsoftware.org/isdl.php) for the installer.
#>
param(
    [string]$Version = '0.0.0-dev'
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$dist = Join-Path $root 'dist'
New-Item -ItemType Directory -Path $dist -Force | Out-Null

# 1) Sideline.exe, compiled with the .NET Framework compiler that ships with Windows
$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path $csc)) { throw "C# compiler not found at $csc" }
$exe = Join-Path $dist 'Sideline.exe'
& $csc /nologo /target:winexe /optimize+ /r:System.Windows.Forms.dll `
    "/win32icon:$(Join-Path $root 'assets\sideline.ico')" "/out:$exe" (Join-Path $root 'launcher\Launcher.cs')
if ($LASTEXITCODE -ne 0) { throw 'Compiling Sideline.exe failed' }

# 2) Portable zip: exe + script + docs
$stage = Join-Path $dist 'portable\Sideline'
if (Test-Path (Join-Path $dist 'portable')) { Remove-Item (Join-Path $dist 'portable') -Recurse -Force }
New-Item -ItemType Directory -Path $stage -Force | Out-Null
Copy-Item $exe, (Join-Path $root 'Sideline.ps1'), (Join-Path $root 'Start Sideline.bat'),
          (Join-Path $root 'README.md'), (Join-Path $root 'LICENSE') -Destination $stage
$zip = Join-Path $dist "Sideline-$Version-portable.zip"
if (Test-Path $zip) { Remove-Item $zip -Force }
Compress-Archive -Path $stage -DestinationPath $zip

# 3) Installer
$iscc = @(
    (Get-Command iscc.exe -ErrorAction SilentlyContinue | ForEach-Object Source),
    "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe",
    "$env:ProgramFiles\Inno Setup 6\ISCC.exe",
    "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe"
) | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
if (-not $iscc) { throw 'Inno Setup 6 (ISCC.exe) not found. Install it from https://jrsoftware.org/isdl.php' }
& $iscc /Qp "/DAppVersion=$Version" (Join-Path $root 'installer\Sideline.iss')
if ($LASTEXITCODE -ne 0) { throw 'Building the installer failed' }

Get-ChildItem $dist -File | Format-Table Name, Length -AutoSize
