@echo off
setlocal
title Plutonium Quick Launcher Setup

echo Made by SyncHole

set "ROOT=%LOCALAPPDATA%\PlutoniumQuickLaunch"
set "PSFILE=%ROOT%\Launcher.ps1"
set "BATFILE=%~f0"

if not exist "%ROOT%" mkdir "%ROOT%"

echo Generating Launcher.ps1...

powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "$text=[IO.File]::ReadAllText($env:BATFILE); $marker='###PLUTO_PS_PAYLOAD_7F31###'; $i=$text.LastIndexOf($marker); if($i -lt 0){throw 'Payload marker missing'}; $payload=$text.Substring($i+$marker.Length).TrimStart([char[]](13,10)); [IO.File]::WriteAllText($env:PSFILE,$payload,[Text.Encoding]::UTF8)"

if errorlevel 1 (
    echo Failed to generate Launcher.ps1.
    timeout /t 5 /nobreak >nul
    exit /b 1
)

powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%PSFILE%" -Setup

if errorlevel 1 (
    echo Setup failed.
    timeout /t 5 /nobreak >nul
    exit /b 1
)

echo.
echo Setup complete.
timeout /t 5 /nobreak >nul
exit /b

###PLUTO_PS_PAYLOAD_7F31###
param(
    [switch]$Setup,
    [switch]$RegisterTaskOnly,
    [switch]$Lan,
    [ValidateSet("t6zm","t6mp","t5sp","t5mp","t4sp","t4mp","iw5mp")]
    [string]$Mode
)

$ErrorActionPreference = "Stop"

$Pluto = Join-Path $env:LOCALAPPDATA "Plutonium"
$Bin = Join-Path $Pluto "bin"
$InstallDir = Join-Path $env:LOCALAPPDATA "PlutoniumQuickLaunch"
$SettingsFile = Join-Path $InstallDir "settings.json"
$LanLauncher = Join-Path $InstallDir "Launcher-lan.ps1"
$IconDir = Join-Path $InstallDir "icons"
$Config = Join-Path $Pluto "config.json"
$Info = Join-Path $Pluto "info.json"
$Bootstrapper = Join-Path $Bin "plutonium-bootstrapper-win32.exe"
$Updater = Join-Path $InstallDir "plutonium.exe"
$UpdateScript = Join-Path $InstallDir "SilentUpdate.ps1"
$Desktop = [Environment]::GetFolderPath("Desktop")

$Games = @(
    [pscustomobject]@{N=1;Name="BO2 Zombies";Mode="t6zm";Ids=@("212910","202970")}
    [pscustomobject]@{N=2;Name="BO2 Multiplayer";Mode="t6mp";Ids=@("202970","202990")}
    [pscustomobject]@{N=3;Name="BO1 Zombies";Mode="t5sp";Ids=@("42700")}
    [pscustomobject]@{N=4;Name="BO1 Multiplayer";Mode="t5mp";Ids=@("42710")}
    [pscustomobject]@{N=5;Name="WaW Zombies";Mode="t4sp";Ids=@("10090")}
    [pscustomobject]@{N=6;Name="WaW Multiplayer";Mode="t4mp";Ids=@("10090")}
    # MW3 is intentionally not manifest-gated: users may run downgraded depot installs.
    [pscustomobject]@{N=7;Name="MW3 Multiplayer";Mode="iw5mp";Ids=@()}
)

function Show-LauncherError {
    param([string]$Message)

    try {
        Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
        [System.Windows.Forms.MessageBox]::Show(
            $Message,
            "Plutonium Quick Launcher",
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error
        ) | Out-Null
    }
    catch {
        Write-Host ""
        Write-Host "========== LAUNCHER ERROR ==========" -ForegroundColor Red
        Write-Host $Message -ForegroundColor Yellow
        Write-Host "====================================" -ForegroundColor Red
        Start-Sleep -Seconds 5
    }
}

function Get-ManifestField {
    param(
        [Parameter(Mandatory=$true)][string]$Content,
        [Parameter(Mandatory=$true)][string]$Name
    )

    $pattern = '(?im)^\s*"' + [regex]::Escape($Name) + '"\s+"([^"]*)"\s*$'
    $match = [regex]::Match($Content, $pattern)
    if ($match.Success) { return $match.Groups[1].Value }
    return $null
}

function Get-Libraries {
    $steamRoots = @()

    $key = Get-ItemProperty "HKCU:\Software\Valve\Steam" -ErrorAction SilentlyContinue
    if ($key -and $key.SteamPath) { $steamRoots += [string]$key.SteamPath }

    foreach ($reg in @(
        "HKLM:\SOFTWARE\WOW6432Node\Valve\Steam",
        "HKLM:\SOFTWARE\Valve\Steam"
    )) {
        $key = Get-ItemProperty $reg -ErrorAction SilentlyContinue
        if ($key -and $key.InstallPath) { $steamRoots += [string]$key.InstallPath }
    }

    $libraries = @()
    foreach ($root in ($steamRoots | Select-Object -Unique)) {
        try {
            $root = [IO.Path]::GetFullPath([Environment]::ExpandEnvironmentVariables($root.Trim().Trim('"')))
            $steamExe = Join-Path $root "steam.exe"
            $steamApps = Join-Path $root "steamapps"
            if (-not (Test-Path -LiteralPath $steamExe -PathType Leaf) -or
                -not (Test-Path -LiteralPath $steamApps -PathType Container)) {
                continue
            }

            $libraries += $root
            $vdf = Join-Path $steamApps "libraryfolders.vdf"
            if (Test-Path -LiteralPath $vdf -PathType Leaf) {
                $content = [IO.File]::ReadAllText($vdf)
                foreach ($match in [regex]::Matches($content, '"path"\s+"([^"]+)"')) {
                    $libraryPath = $match.Groups[1].Value.Replace('\\', '\')
                    $libraryPath = [Environment]::ExpandEnvironmentVariables($libraryPath)
                    if (-not [string]::IsNullOrWhiteSpace($libraryPath)) {
                        $libraries += $libraryPath
                    }
                }
            }
        }
        catch {
            continue
        }
    }

    $validLibraries = New-Object 'System.Collections.Generic.List[string]'
    foreach ($library in ($libraries | Select-Object -Unique)) {
        try {
            $fullLibrary = [IO.Path]::GetFullPath($library)
            $steamApps = Join-Path $fullLibrary "steamapps"
            if (Test-Path -LiteralPath $steamApps -PathType Container) {
                if (-not ($validLibraries.Contains($fullLibrary))) {
                    $validLibraries.Add($fullLibrary)
                }
            }
        }
        catch {
            continue
        }
    }

    return @($validLibraries.ToArray())
}

function Find-Game {
    param([string[]]$AppIds)

    if (-not $AppIds -or $AppIds.Count -eq 0) { return $null }

    foreach ($library in @(Get-Libraries)) {
        $steamApps = Join-Path $library "steamapps"
        $commonRoot = Join-Path $steamApps "common"
        if (-not (Test-Path -LiteralPath $commonRoot -PathType Container)) { continue }

        try {
            $commonFull = [IO.Path]::GetFullPath($commonRoot).TrimEnd('\')
            $commonPrefix = $commonFull + '\'
        }
        catch {
            continue
        }

        foreach ($id in $AppIds) {
            if ($id -notmatch '^\d+$') { continue }

            $manifest = Join-Path $steamApps ("appmanifest_{0}.acf" -f $id)
            $manifestItem = Get-Item -LiteralPath $manifest -ErrorAction SilentlyContinue
            if (-not $manifestItem -or $manifestItem.PSIsContainer) { continue }
            if (($manifestItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
            if ($manifestItem.Length -lt 300) { continue }

            try {
                $content = [IO.File]::ReadAllText($manifest)
            }
            catch {
                continue
            }

            # The manifest filename alone is not accepted: its internal AppID must match.
            $manifestAppId = Get-ManifestField -Content $content -Name "appid"
            if ($manifestAppId -ne [string]$id) { continue }

            # Require a completed Steam install record with normal installation metadata.
            $stateText = Get-ManifestField -Content $content -Name "StateFlags"
            $sizeText = Get-ManifestField -Content $content -Name "SizeOnDisk"
            $buildText = Get-ManifestField -Content $content -Name "buildid"
            $ownerText = Get-ManifestField -Content $content -Name "LastOwner"
            $installDir = Get-ManifestField -Content $content -Name "installdir"

            $stateFlags = 0L
            $sizeOnDisk = 0L
            $buildId = 0L
            if (-not [long]::TryParse([string]$stateText, [ref]$stateFlags)) { continue }
            if (($stateFlags -band 4) -ne 4) { continue }
            if (-not [long]::TryParse([string]$sizeText, [ref]$sizeOnDisk) -or $sizeOnDisk -le 0) { continue }
            if (-not [long]::TryParse([string]$buildText, [ref]$buildId) -or $buildId -le 0) { continue }
            if ([string]$ownerText -notmatch '^\d{17}$') { continue }
            if ($content -notmatch '(?im)^\s*"(?:MountedDepots|InstalledDepots)"\s*\{') { continue }

            # installdir must be a single safe folder name, never an arbitrary path.
            if ([string]::IsNullOrWhiteSpace($installDir) -or
                $installDir -in @('.', '..') -or
                $installDir -match '[\\/:*?"<>|]' -or
                $installDir.EndsWith('.') -or
                $installDir.EndsWith(' ')) {
                continue
            }

            try {
                $gamePath = [IO.Path]::GetFullPath((Join-Path $commonFull $installDir))
            }
            catch {
                continue
            }

            if (-not $gamePath.StartsWith($commonPrefix, [StringComparison]::OrdinalIgnoreCase)) { continue }
            $gameItem = Get-Item -LiteralPath $gamePath -Force -ErrorAction SilentlyContinue
            if (-not $gameItem -or -not $gameItem.PSIsContainer) { continue }
            if (($gameItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { continue }

            # Reject empty placeholder directories. The manifest must point to actual local files.
            $firstFile = Get-ChildItem -LiteralPath $gamePath -File -Force -ErrorAction SilentlyContinue |
                Select-Object -First 1
            if (-not $firstFile) { continue }

            return [pscustomobject]@{
                AppId = [string]$id
                Path = $gamePath
                LastOwner = [string]$ownerText
                BuildId = $buildId
            }
        }
    }

    return $null
}

function Write-LanLauncher {
    $wrapper = @'
param(
    [ValidateSet("t6zm","t6mp","t5sp","t5mp","t4sp","t4mp","iw5mp")]
    [string]$Mode
)

$engine = Join-Path $PSScriptRoot "Launcher.ps1"
if (-not (Test-Path -LiteralPath $engine -PathType Leaf)) {
    Add-Type -AssemblyName System.Windows.Forms
    [System.Windows.Forms.MessageBox]::Show(
        "The main launcher file is missing. Run Setup.bat again.",
        "Plutonium LAN Launcher",
        [System.Windows.Forms.MessageBoxButtons]::OK,
        [System.Windows.Forms.MessageBoxIcon]::Error
    ) | Out-Null
    exit 1
}

& $engine -Mode $Mode -Lan
'@

    [IO.File]::WriteAllText($LanLauncher, $wrapper, [Text.Encoding]::UTF8)
}

function Install-GameIcons {
    New-Item -ItemType Directory -Force -Path $IconDir | Out-Null

    $iconNames = @(
        "iw5mp.ico","iw5sp.ico","t4mp.ico","t4sp.ico",
        "t5mp.ico","t5sp.ico","t6mp.ico","t6zm.ico"
    )

    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

    foreach ($iconName in $iconNames) {
        $iconPath = Join-Path $IconDir $iconName
        $temp = "$iconPath.download"
        $url = "https://raw.githubusercontent.com/syncholex/PlutoniumLauncherSkip/main/icons/$iconName"

        try {
            Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $temp
            $iconBytes = [IO.File]::ReadAllBytes($temp)
            if ($iconBytes.Length -lt 100 -or
                $iconBytes[0] -ne 0 -or $iconBytes[1] -ne 0 -or
                $iconBytes[2] -ne 1 -or $iconBytes[3] -ne 0) {
                throw "Downloaded icon is not a valid ICO file."
            }
            Move-Item $temp $iconPath -Force
        }
        catch {
            Remove-Item $temp -Force -ErrorAction SilentlyContinue
            Write-Warning "Could not download $iconName."
        }
    }
}

function New-GameShortcut {
    param(
        [string]$Name,
        [string]$GameMode,
        [switch]$Lan
    )

    $powershell = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
    if ($Lan) {
        $launcherFile = $LanLauncher
        $shortcutName = "Plutonium - LAN - $Name"
        $description = "Launch $Name through Plutonium in LAN mode"
    }
    else {
        $launcherFile = $PSCommandPath
        $shortcutName = "Plutonium - Online - $Name"
        $description = "Launch $Name through Plutonium online authentication"
    }

    $shell = New-Object -ComObject WScript.Shell
    $shortcut = $shell.CreateShortcut((Join-Path $Desktop "$shortcutName.lnk"))
    $shortcut.TargetPath = $powershell
    $shortcut.Arguments = '-NoLogo -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' +
        $launcherFile + '" -Mode ' + $GameMode
    $shortcut.WorkingDirectory = $Pluto
    $shortcut.Description = $description

    $iconName = switch ($GameMode) {
        "t6zm"  { "t6zm.ico" }
        "t6mp"  { "t6mp.ico" }
        "t5sp"  { "t5sp.ico" }
        "t5mp"  { "t5mp.ico" }
        "t4sp"  { "t4sp.ico" }
        "t4mp"  { "t4mp.ico" }
        "iw5mp" { "iw5mp.ico" }
    }

    $iconPath = Join-Path $IconDir $iconName
    if (Test-Path -LiteralPath $iconPath -PathType Leaf) {
        $shortcut.IconLocation = "$iconPath,0"
    }

    $shortcut.Save()
    Write-Host "Created shortcut: $shortcutName" -ForegroundColor Green
}

function Install-Updater {
    $temp = "$Updater.download"

    Write-Host "Downloading Plutonium updater..."
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Remove-Item $temp -Force -ErrorAction SilentlyContinue

    Invoke-WebRequest `
        -UseBasicParsing `
        -Uri "https://cdn.plutonium.pw/updater/plutonium.exe" `
        -OutFile $temp

    if (-not (Test-Path -LiteralPath $temp -PathType Leaf) -or (Get-Item -LiteralPath $temp).Length -lt 100000) {
        Remove-Item $temp -Force -ErrorAction SilentlyContinue
        throw "Updater download failed size validation."
    }

    $updaterBytes = [IO.File]::ReadAllBytes($temp)
    if ($updaterBytes[0] -ne 0x4D -or $updaterBytes[1] -ne 0x5A) {
        Remove-Item $temp -Force -ErrorAction SilentlyContinue
        throw "Updater download is not a Windows executable."
    }

    Move-Item $temp $Updater -Force
    Write-Host "Updater saved outside Plutonium's update-managed directory."
}

function Register-HiddenUpdater {
    $wrapper = @'
$ErrorActionPreference = "Stop"
$updater = Join-Path $env:LOCALAPPDATA "PlutoniumQuickLaunch\plutonium.exe"
$log = Join-Path $env:LOCALAPPDATA "PlutoniumQuickLaunch\updater.log"

try {
    if (-not (Test-Path $updater)) {
        throw "Updater executable not found."
    }

    # Hidden task session: no interactive desktop is available.
    $process = Start-Process -FilePath $updater `
        -WorkingDirectory (Split-Path $updater) -PassThru

    Wait-Process -Id $process.Id -Timeout 600 -ErrorAction SilentlyContinue
    $process.Refresh()

    if (-not $process.HasExited) {
        Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
        Add-Content $log "$(Get-Date -Format s) Updater stopped after 10-minute timeout."
    }
}
catch {
    Add-Content $log "$(Get-Date -Format s) $($_.Exception.Message)"
}
'@

    [IO.File]::WriteAllText(
        $UpdateScript,
        $wrapper,
        [Text.Encoding]::UTF8
    )

    $identity = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    $powershell = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"

    $action = New-ScheduledTaskAction `
        -Execute $powershell `
        -Argument "-NoLogo -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$UpdateScript`"" `
        -WorkingDirectory $InstallDir

    $triggers = @(
        (New-ScheduledTaskTrigger -AtLogOn -User $identity)
        (New-ScheduledTaskTrigger -Daily -At 3:00AM)
    )

    $principal = New-ScheduledTaskPrincipal `
        -UserId $identity `
        -LogonType S4U `
        -RunLevel Limited

    $settings = New-ScheduledTaskSettingsSet `
        -StartWhenAvailable `
        -ExecutionTimeLimit (New-TimeSpan -Minutes 10) `
        -MultipleInstances IgnoreNew

    Register-ScheduledTask `
        -TaskName "Plutonium Quick Launcher Hidden Updater" `
        -Action $action `
        -Trigger $triggers `
        -Principal $principal `
        -Settings $settings `
        -Description "Runs the Plutonium updater at login and daily at 3 AM." `
        -Force | Out-Null
}

function Request-TaskRegistrationElevation {
    Write-Host ""
    Write-Host "Windows denied registration of the hidden updater task." -ForegroundColor Yellow
    Write-Host "Administrator permission may be required to configure this scheduled task."
    Write-Host "This is only for setting up automatic Plutonium updates; game shortcuts do not need admin rights."
    Write-Host "Requesting permission in 5 seconds..."
    Start-Sleep -Seconds 5

    $powershell = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
    $arguments = '-NoProfile -ExecutionPolicy Bypass -File "' + $PSCommandPath + '" -RegisterTaskOnly'

    Start-Process -FilePath $powershell `
        -ArgumentList $arguments `
        -Verb RunAs `
        -ErrorAction Stop
}

if ($RegisterTaskOnly) {
    try {
        Register-HiddenUpdater
        Write-Host "Hidden updater task registered successfully."
        Start-Sleep -Seconds 5
        exit 0
    }
    catch {
        Show-LauncherError ("Elevated task registration failed: " + $_.Exception.Message)
        exit 1
    }
}

if ($Setup) {
    try {
        New-Item -ItemType Directory -Force -Path $InstallDir, $Bin, $IconDir | Out-Null

        Write-Host ""
        Write-Host "=== Plutonium Quick Launcher ===" -ForegroundColor Cyan
        Write-Host "1. BO2 Zombies"
        Write-Host "2. BO2 Multiplayer"
        Write-Host "3. BO1 Zombies"
        Write-Host "4. BO1 Multiplayer"
        Write-Host "5. WaW Zombies"
        Write-Host "6. WaW Multiplayer"
        Write-Host "7. MW3 Multiplayer"
        Write-Host ""

        Install-GameIcons
        $choice = Read-Host "Select modes separated by commas (example: 1,2,5,7)"

        $selected = @(
            $choice -split '[,\s]+' |
            Where-Object { $_ -match '^[1-7]$' } |
            ForEach-Object { [int]$_ } |
            Select-Object -Unique
        )

        if (-not $selected.Count) {
            throw "No valid modes selected."
        }

        Write-LanLauncher

        foreach ($game in ($Games | Where-Object { $selected -contains $_.N })) {
            if ($game.Mode -eq "iw5mp") {
                # MW3 must support user-selected downgraded depot installations.
                # Steam's current manifest can describe the updated game, not the
                # downgraded files Plutonium is expected to launch.
                Add-Type -AssemblyName System.Windows.Forms
                $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
                $dialog.Description = "Select your downgraded MW3 Multiplayer installation folder"
                $dialog.ShowNewFolderButton = $false

                if ($dialog.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) {
                    Write-Warning "MW3 setup cancelled; no MW3 shortcuts were created."
                    continue
                }

                $mw3Path = [IO.Path]::GetFullPath($dialog.SelectedPath)
                if (-not (Test-Path -LiteralPath $mw3Path -PathType Container)) {
                    Write-Warning "The selected MW3 folder is not accessible. No MW3 shortcuts were created."
                    continue
                }

                [pscustomobject]@{ iw5mpPath = $mw3Path } |
                    ConvertTo-Json -Depth 2 |
                    Set-Content -LiteralPath $SettingsFile -Encoding UTF8

                Write-Host "MW3 downgraded installation selected: $mw3Path"
                Write-Host "MW3 intentionally uses this selected path rather than Steam manifest validation."
            }
            else {
                Write-Host "`nChecking Steam installation for $($game.Name)..."
                $found = Find-Game -AppIds $game.Ids
                if (-not $found) {
                    Write-Warning "No qualifying Steam installation was found for $($game.Name). No shortcuts were created. A valid Steam app manifest and installed game directory are required."
                    continue
                }

                Write-Host "Matched Steam App ID: $($found.AppId)"
                Write-Host "Steam game directory: $($found.Path)"
                Write-Host "Manifest build ID: $($found.BuildId)"
            }

            # BO1, BO2, and WaW remain bound to Steam manifest validation.
            # MW3 uses the explicitly selected downgraded depot installation.
            New-GameShortcut -Name $game.Name -GameMode $game.Mode
            New-GameShortcut -Name $game.Name -GameMode $game.Mode -Lan
        }

        Install-Updater

        try {
            Register-HiddenUpdater
            Write-Host "Hidden updater scheduled for login and 3:00 AM." -ForegroundColor Green
        }
        catch {
            Write-Host ""
            Write-Host "Task registration error: $($_.Exception.Message)" -ForegroundColor Red

            if ($_.Exception.Message -match 'Access is denied|denied|0x80070005') {
                Request-TaskRegistrationElevation
            }
            else {
                throw
            }
        }

        Write-Host ""
        Write-Host "Setup finished." -ForegroundColor Green
    }
    catch {
        Show-LauncherError $_.Exception.Message
        exit 1
    }

    exit 0
}

try {
    if ([string]::IsNullOrWhiteSpace($Mode)) {
        throw "No game mode was specified. Use one of the generated shortcuts."
    }

    $game = $Games | Where-Object { $_.Mode -eq $Mode } | Select-Object -First 1
    if (-not $game) { throw "Unknown game mode." }

    if ($Mode -eq "iw5mp") {
        # MW3 is the documented exception. Its downgraded depot files may not
        # match Steam's current appmanifest, so use the path selected at setup.
        if (-not (Test-Path -LiteralPath $SettingsFile -PathType Leaf)) {
            throw "The downgraded MW3 path has not been configured. Run Setup.bat and select your MW3 installation."
        }

        $mw3Settings = Get-Content -LiteralPath $SettingsFile -Raw | ConvertFrom-Json
        $gamePath = [string]$mw3Settings.iw5mpPath
        if ([string]::IsNullOrWhiteSpace($gamePath)) {
            throw "The saved MW3 installation path is empty. Run Setup.bat and select your MW3 installation again."
        }
        try { $gamePath = [IO.Path]::GetFullPath($gamePath) }
        catch { throw "The saved MW3 installation path is invalid. Run Setup.bat again." }
        if (-not (Test-Path -LiteralPath $gamePath -PathType Container)) {
            throw "The saved MW3 installation folder no longer exists. Run Setup.bat and select the downgraded MW3 folder again."
        }
    }
    else {
        # Mandatory anti-piracy gate for BO1, BO2, and WaW in BOTH profiles.
        # Every launch rechecks Steam metadata; no custom path is accepted.
        $found = Find-Game -AppIds $game.Ids
        if (-not $found) {
            throw "Steam installation validation failed for $($game.Name). A valid installed Steam manifest and its matching game directory are required for both Online and LAN mode."
        }
        $gamePath = $found.Path
    }

    if (-not (Test-Path -LiteralPath $Bootstrapper -PathType Leaf)) {
        throw "Plutonium bootstrapper not found. Run the official Plutonium launcher first."
    }

    if ($Lan) {
        # LAN bypasses ONLY Plutonium's online session-token exchange.
        # It does not bypass Steam installation validation above.
        $arguments = '"' + $Mode + '" "' + $gamePath + '" -lan'
    }
    else {
        if (-not (Test-Path -LiteralPath $Config -PathType Leaf)) {
            throw "Plutonium config.json was not found. Run the official Plutonium launcher first."
        }
        if (-not (Test-Path -LiteralPath $Info -PathType Leaf)) {
            throw "Plutonium info.json was not found. Run the official Plutonium launcher first."
        }

        $config = Get-Content -LiteralPath $Config -Raw | ConvertFrom-Json
        $infoData = Get-Content -LiteralPath $Info -Raw | ConvertFrom-Json
        $revision = [string]$infoData.revision

        if ([string]::IsNullOrWhiteSpace($revision)) {
            throw "Plutonium revision was not found in info.json."
        }
        if ([string]::IsNullOrWhiteSpace([string]$config.token)) {
            throw "Plutonium UserToken was not found in config.json."
        }

        $encrypted = $null
        $decrypted = $null
        $userToken = $null
        try {
            $encrypted = [Convert]::FromBase64String([string]$config.token)
            if ($encrypted.Length -eq 0) { throw "Plutonium UserToken data is empty." }

            # Use Windows DPAPI directly. This avoids depending on the
            # ProtectedData managed type being preloaded or exposed by a particular
            # .NET / PowerShell runtime. DPAPI still decrypts only for this user.
            if (-not ("PlutoDpapiNative" -as [type])) {
                Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

public static class PlutoDpapiNative
{
    [StructLayout(LayoutKind.Sequential)]
    private struct DATA_BLOB
    {
        public int cbData;
        public IntPtr pbData;
    }

    [DllImport("crypt32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern bool CryptUnprotectData(
        ref DATA_BLOB pDataIn,
        IntPtr ppszDataDescr,
        IntPtr pOptionalEntropy,
        IntPtr pvReserved,
        IntPtr pPromptStruct,
        int dwFlags,
        out DATA_BLOB pDataOut);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr LocalFree(IntPtr hMem);

    public static byte[] Unprotect(byte[] encrypted)
    {
        if (encrypted == null) throw new ArgumentNullException("encrypted");

        DATA_BLOB input = new DATA_BLOB();
        DATA_BLOB output = new DATA_BLOB();
        input.cbData = encrypted.Length;
        input.pbData = Marshal.AllocHGlobal(encrypted.Length);

        try
        {
            Marshal.Copy(encrypted, 0, input.pbData, encrypted.Length);
            if (!CryptUnprotectData(ref input, IntPtr.Zero, IntPtr.Zero,
                IntPtr.Zero, IntPtr.Zero, 0, out output))
            {
                throw new System.ComponentModel.Win32Exception(
                    Marshal.GetLastWin32Error());
            }

            byte[] result = new byte[output.cbData];
            Marshal.Copy(output.pbData, result, 0, output.cbData);
            return result;
        }
        finally
        {
            if (input.pbData != IntPtr.Zero) Marshal.FreeHGlobal(input.pbData);
            if (output.pbData != IntPtr.Zero) LocalFree(output.pbData);
        }
    }
}
"@
            }

            $decrypted = [PlutoDpapiNative]::Unprotect($encrypted)
            $userToken = [Text.Encoding]::UTF8.GetString($decrypted)
            if ([string]::IsNullOrWhiteSpace($userToken)) {
                throw "Decrypted Plutonium UserToken is empty."
            }

            $response = Invoke-RestMethod `
                -Uri "https://nix.plutonium.pw/api/auth/session" `
                -Method Post `
                -ContentType "application/json" `
                -Headers @{
                    Authorization = "UserToken $userToken"
                    "X-Plutonium-Revision" = $revision
                    "User-Agent" = "Nix/3.0"
                } `
                -Body (@{game=$Mode} | ConvertTo-Json -Compress) `
                -TimeoutSec 30 `
                -ErrorAction Stop

            $sessionToken = [string]$response.token
            if ([string]::IsNullOrWhiteSpace($sessionToken)) {
                throw "Plutonium session API did not return a session token."
            }
        }
        finally {
            if ($encrypted) { [Array]::Clear($encrypted, 0, $encrypted.Length) }
            if ($decrypted) { [Array]::Clear($decrypted, 0, $decrypted.Length) }
            $userToken = $null
        }

        $arguments = '"' + $Mode + '" "' + $gamePath + '" -token "' + $sessionToken + '" -lgbtq'
        $sessionToken = $null
    }

    Start-Process `
        -FilePath $Bootstrapper `
        -ArgumentList $arguments `
        -WorkingDirectory $Pluto `
        -ErrorAction Stop

    Start-Sleep -Seconds 5
    exit 0
}
catch {
    Show-LauncherError $_.Exception.Message
    exit 1
}
