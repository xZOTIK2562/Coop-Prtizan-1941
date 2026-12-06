param([switch]$SteamP2P, [switch]$SecondFighter, [string]$HandoffFile, [string]$Role, [string]$Peer, [string]$Language, [string]$CoopMode)

$ErrorActionPreference = 'Stop'

function Read-PakString($Reader) {
    $count = $Reader.ReadInt32()
    if ($count -lt 0) {
        return [Text.Encoding]::Unicode.GetString($Reader.ReadBytes(-2 * $count)).TrimEnd([char]0)
    }
    return [Text.Encoding]::UTF8.GetString($Reader.ReadBytes($count)).TrimEnd([char]0)
}

function Get-PartisansEngineConfig([string]$Pak) {
    $file = [IO.File]::OpenRead($Pak)
    $reader = [IO.BinaryReader]::new($file)
    try {
        # This build has a PAK v8B footer with five 32-byte compression slots.
        [void]$file.Seek(-204, 'End')
        if ($reader.ReadUInt32() -ne 0x5A6F12E1 -or $reader.ReadUInt32() -ne 8) {
            throw 'Unsupported game archive. Expected PAK v8B.'
        }
        $file.Position = $reader.ReadInt64()
        if ((Read-PakString $reader) -ne '../../../') { throw 'Unexpected PAK mount point.' }
        $count = $reader.ReadInt32()
        for ($entry = 0; $entry -lt $count; $entry++) {
            $name = Read-PakString $reader
            $offset = $reader.ReadInt64()
            $stored = $reader.ReadInt64()
            $size = $reader.ReadInt64()
            $method = $reader.ReadUInt32()
            [void]$reader.ReadBytes(20)
            $blocks = @()
            if ($method) {
                $blockCount = $reader.ReadInt32()
                for ($block = 0; $block -lt $blockCount; $block++) {
                    $blocks += ,@($reader.ReadInt64(), $reader.ReadInt64())
                }
            }
            $flags = $reader.ReadByte()
            [void]$reader.ReadUInt32()
            if ($name -ne 'Partisans/Config/DefaultEngine.ini') { continue }
            if ($flags -or $method -gt 1 -or $size -gt 1048576) { throw 'Unexpected config entry format.' }
            $output = [IO.MemoryStream]::new()
            try {
                if (-not $method) {
                    $file.Position = $offset + 53
                    $bytes = $reader.ReadBytes([int]$stored)
                    $output.Write($bytes, 0, $bytes.Length)
                } else {
                    foreach ($span in $blocks) {
                        $file.Position = $offset + $span[0] + 2
                        $bytes = $reader.ReadBytes([int]($span[1] - $span[0] - 6))
                        $stream = [IO.MemoryStream]::new($bytes)
                        $deflate = [IO.Compression.DeflateStream]::new($stream, [IO.Compression.CompressionMode]::Decompress)
                        try { $deflate.CopyTo($output) } finally { $deflate.Dispose(); $stream.Dispose() }
                    }
                }
                if ($output.Length -ne $size) { throw 'Extracted config length mismatch.' }
                return [Text.Encoding]::UTF8.GetString($output.ToArray()).TrimStart([char]0xFEFF)
            } finally { $output.Dispose() }
        }
        throw 'DefaultEngine.ini not found.'
    } finally { $reader.Dispose() }
}

# The desktop launcher (Start-Steam-Test.cmd) passes the role, the other player and the language from the Steam lobby.
function Read-PartisansHandoff([string]$Path) {
    # The elevated copy gets the values as arguments: an administrator account may not be able to read the user's TEMP.
    if ($Role) {
        if ($Role -notin 'host','client' -or $Peer -notmatch '^[0-9]{17}$') { throw 'Invalid -Role or -Peer.' }
        $roleMode = '2'
        if ($Role -eq 'host') { $roleMode = '1' }
        $roleLanguage = 'ru'
        if ($Language -eq 'en') { $roleLanguage = 'en' }
        $roleCoop = 'mirror'
        if ($CoopMode -eq 'join') { $roleCoop = 'join' }
        return [pscustomobject]@{ Mode = $roleMode; Peer = $Peer; Language = $roleLanguage; CoopMode = $roleCoop }
    }
    if (-not $Path) { return $null }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "Launcher handoff file not found: $Path" }
    $data = [IO.File]::ReadAllText($Path) | ConvertFrom-Json
    if ($data.role -notin 'host','client') { throw 'The launcher handoff has an unknown role.' }
    if ([string]$data.peerSteamId -notmatch '^[0-9]{17}$') { throw 'The launcher handoff has no valid SteamID64.' }
    $language = if ($data.language -eq 'en') { 'en' } else { 'ru' }
    $fileCoop = 'mirror'
    if ($data.coopMode -eq 'join') { $fileCoop = 'join' }
    return [pscustomobject]@{
        Mode = if ($data.role -eq 'host') { '1' } else { '2' }
        Peer = [string]$data.peerSteamId
        Language = $language
        CoopMode = $fileCoop
    }
}

function Get-PartisansSteamExe {
    $steam = (Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction SilentlyContinue).SteamPath
    if (-not $steam) { $steam = Join-Path ${env:ProgramFiles(x86)} 'Steam' }
    return (Join-Path $steam 'steam.exe')
}

function Find-PartisansGame {
    $steam = Split-Path -Parent (Get-PartisansSteamExe)
    $libraries = @($steam)
    $libraryFile = Join-Path $steam 'steamapps\libraryfolders.vdf'
    if (Test-Path -LiteralPath $libraryFile) {
        $libraries += [regex]::Matches([IO.File]::ReadAllText($libraryFile), '"path"\s+"([^"]+)"') |
            ForEach-Object { $_.Groups[1].Value.Replace('\\','\') }
    }
    return ($libraries | ForEach-Object { Join-Path $_ 'steamapps\common\Partisans 1941' } |
        Where-Object { Test-Path -LiteralPath (Join-Path $_ 'Partisans\Binaries\Win64\Partisans-Win64-Shipping.exe') } |
        Select-Object -First 1)
}

# Administrator rights are needed only to write the mod into a game folder the user cannot change (Program Files).
# A library such as D:\SteamLibrary is writable: then nothing asks for rights.
function Test-PartisansNeedsAdministrator {
    $game = Find-PartisansGame
    if (-not $game) { return $false }
    $folder = Join-Path $game 'Partisans\Binaries\Win64\ue4ss\Mods'
    if (-not (Test-Path -LiteralPath $folder -PathType Container)) { $folder = Join-Path $game 'Partisans\Binaries\Win64' }
    $probe = Join-Path $folder ('.partisans-write-test-' + [guid]::NewGuid().ToString('N'))
    try { [IO.File]::WriteAllText($probe, 'ok'); Remove-Item -LiteralPath $probe -Force; return $false }
    catch { return $true }
}

# The logos and the disclaimer at start: any key or click skips them. The game reads this from its own Game.ini
# in the profile folder (Saved\Config\WindowsNoEditor).
function Set-PartisansIntroSkippable([string]$SavedConfig) {
    $folder = (New-Item -ItemType Directory -Force -Path $SavedConfig).FullName
    $file = Join-Path $folder 'Game.ini'
    $section = '[/Script/MoviePlayer.MoviePlayerSettings]'
    $text = if (Test-Path -LiteralPath $file -PathType Leaf) { [IO.File]::ReadAllText($file) } else { '' }
    # Drop an earlier copy of the section, then add it at the end.
    $text = [regex]::Replace($text, '(?ms)^\[/Script/MoviePlayer\.MoviePlayerSettings\]\r?\n.*?(?=^\[|\z)', '')
    $text = $text.TrimEnd() + "`r`n`r`n$section`r`nbWaitForMoviesToComplete=False`r`nbMoviesAreSkippable=True`r`n"
    [IO.File]::WriteAllText($file, $text.TrimStart(), [Text.UTF8Encoding]::new($false))
}

function Start-PartisansLauncher {
    $handoff = Read-PartisansHandoff $HandoffFile
    if ($handoff) {
        $mode = $handoff.Mode
        Write-Host ("Лобби лаунчера: " + $(if ($mode -eq '1') { 'хост' } else { 'клиент' }) + ", второй игрок " + $handoff.Peer)
    } else {
        $prompt = if ($SecondFighter) { '1 = Хост, 2 = Клиент' } else { '1 = Host, 2 = Client' }
        $mode = (Read-Host $prompt).Trim()
    }
    $gameLanguage = if ($handoff) { $handoff.Language } else { 'ru' }
    # mirror: each player runs their own game of the same mission; join: player 2 enters the host's game.
    $sessionMode = 'mirror'
    if ($handoff) {
        if ($handoff.CoopMode -eq 'join') { $sessionMode = 'join' }
    } elseif ($CoopMode -eq 'join') {
        $sessionMode = 'join'
    }
    if ($mode -notin '1','2') { throw 'Select 1 or 2.' }
    if (Get-Process -Name 'Partisans-Win64-Shipping' -ErrorAction SilentlyContinue) {
        throw 'Close Partisans 1941 first.'
    }

    $steamExe = Get-PartisansSteamExe
    if (-not (Test-Path -LiteralPath $steamExe -PathType Leaf)) { throw 'Steam executable not found.' }
    $game = Find-PartisansGame
    if (-not $game) {
        if ($script:Unattended) { throw 'Папка игры Partisans 1941 не найдена в библиотеках Steam.' }
        $game = (Read-Host 'Enter the Partisans 1941 game folder').Trim().Trim('"')
    }
    $win64 = Join-Path $game 'Partisans\Binaries\Win64'
    $mods = Join-Path $win64 'ue4ss\Mods'
    if (-not (Test-Path -LiteralPath (Join-Path $win64 'ue4ss\UE4SS.dll') -PathType Leaf) -or
        -not (Test-Path -LiteralPath (Join-Path $win64 'dwmapi.dll') -PathType Leaf)) {
        throw "Install UE4SS 4.0.0 in $win64 first."
    }

    $ip = $null
    $steamAddress = $null
    $peerSteamId = $null
    if ($SecondFighter -and -not $SteamP2P) { throw 'Second Fighter requires Steam mode.' }
    if ($SteamP2P) {
        if ($mode -eq '2' -or $SecondFighter) {
            $peerRole = if ($mode -eq '1') { 'friend' } else { 'host' }
            $idPrompt = if ($SecondFighter -and $mode -eq '1') { 'Введи SteamID64 друга (17 цифр)' }
                elseif ($SecondFighter) { 'Введи SteamID64 хоста (17 цифр)' }
                else { "Enter the $peerRole SteamID64 (17 digits)" }
            $steamId = if ($handoff) { $handoff.Peer } else { (Read-Host $idPrompt).Trim() }
            $numericSteamId = [uint64]0
            if ($steamId -notmatch '^[0-9]{17}$' -or -not [uint64]::TryParse($steamId, [ref]$numericSteamId) -or
                $numericSteamId -le 76561197960265728 -or $numericSteamId -gt 76561202255233023) {
                throw 'Enter the other player''s 17-digit SteamID64.'
            }
            $peerSteamId = $steamId
            $steamAddress = "steam.${steamId}:7777"
        }
    } else {
        $adapters = @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
            Where-Object InterfaceAlias -Match 'Radmin' | Select-Object -ExpandProperty IPAddress -Unique)
        if (-not $adapters.Count) { throw 'No Radmin VPN IPv4 address found. Start Radmin VPN first.' }
        $ip = if ($mode -eq '1' -and $adapters.Count -eq 1) { $adapters[0] }
            else { (Read-Host 'Enter the host Radmin VPN IPv4 address').Trim() }
        $parsed = $null
        if ($ip -notmatch '^\d{1,3}(\.\d{1,3}){3}$' -or
            -not [Net.IPAddress]::TryParse($ip,[ref]$parsed) -or [Net.IPAddress]::IsLoopback($parsed)) {
            throw 'Enter a valid Radmin VPN IPv4 address.'
        }
        if ($mode -eq '1' -and $ip -notin $adapters) { throw 'The address does not belong to an active Radmin VPN adapter on this PC.' }
    }

    $state = Join-Path $PSScriptRoot 'LauncherData'
    $role = if ($mode -eq '1') { 'Host' } else { 'Client' }
    $profileDir = (New-Item -ItemType Directory -Force -Path (Join-Path $state $role)).FullName
    $utf8 = [Text.UTF8Encoding]::new($false)
    try { Set-PartisansIntroSkippable (Join-Path $profileDir 'Saved\Config\WindowsNoEditor') }
    catch { Write-Host "Intro skip setting not written: $($_.Exception.Message)" }
    if ($SecondFighter) {
        $bridge = Join-Path $PSScriptRoot 'Bridge\PartisansSteamBridge.dll'
        $steamDll = Join-Path $game 'Engine\Binaries\ThirdParty\Steamworks\Steamv146\Win64\steam_api64.dll'
        $dotnet = (Get-Command dotnet.exe -ErrorAction SilentlyContinue).Source
        if (-not $dotnet -or -not (& $dotnet --list-runtimes | Select-String '^Microsoft\.NETCore\.App 8\.')) {
            throw 'Install the x64 .NET 8 Runtime first.'
        }
        if (-not (Test-Path -LiteralPath $bridge) -or -not (Test-Path -LiteralPath $steamDll)) {
            throw 'Steam fighter bridge or game Steam API DLL is missing.'
        }
        $mailboxRoot = Get-PartisansMailboxRoot $state $win64
        $mailbox = (New-Item -ItemType Directory -Force -Path (Join-Path $mailboxRoot ('Controls-' + [guid]::NewGuid().ToString('N')))).FullName
    }
    if (-not $SteamP2P) {
        $ini = Join-Path $state 'DefaultEngine-Radmin.ini'
        $config = Get-PartisansEngineConfig (Join-Path $game 'Partisans\Content\Paks\Partisans-WindowsNoEditor.pak')
        $oldDriver = 'DriverClassName="OnlineSubsystemSteam.SteamNetDriver"'
        if (-not $config.Contains($oldDriver)) { throw 'Steam driver definition not found in the game config.' }
        [IO.File]::WriteAllText($ini, $config.Replace($oldDriver, 'DriverClassName="OnlineSubsystemUtils.IpNetDriver"'), $utf8)
    }

    $mod = if ($mode -eq '1') { 'PartisansCampaignHost' } else { 'PartisansListenProbe' }
    $source = Join-Path $PSScriptRoot "Payload\$mod\Scripts\main.lua"
    $script = [IO.File]::ReadAllText($source)
    if ($mode -eq '2') {
        if ($SteamP2P) { $script = $script.Replace('__STEAM_CONNECT_ADDRESS__', $steamAddress) }
        else { $script = $script.Replace('127.0.0.1:17777',"${ip}:17777").Replace('loopback port 17777',"${ip}:17777") }
        # Own-squad mode: the client must not enter the host's game by itself.
        $autoJoin = 'off'
        if ($sessionMode -eq 'join') { $autoJoin = 'on' }
        $script = $script.Replace('__AUTO_JOIN__', $autoJoin)
    }
    $scripts = (New-Item -ItemType Directory -Force -Path (Join-Path $mods "$mod\Scripts")).FullName
    $target = Join-Path $scripts 'main.lua'
    $modsFile = Join-Path $mods 'mods.txt'
    $backup = (New-Item -ItemType Directory -Force -Path (Join-Path $state ('Backup-' + [guid]::NewGuid().ToString('N')))).FullName
    if (Test-Path -LiteralPath $target) { Copy-Item -LiteralPath $target -Destination $backup }
    if (Test-Path -LiteralPath $modsFile) { Copy-Item -LiteralPath $modsFile -Destination $backup }
    [IO.File]::WriteAllText($target, $script, $utf8)
    $lines = @(if (Test-Path -LiteralPath $modsFile) { [IO.File]::ReadAllLines($modsFile) } )
    # Turn off the other role's mod left over from an earlier session on this PC
    # (a host must never run the client's auto-join script, and the other way round).
    $otherMod = if ($mod -eq 'PartisansCampaignHost') { 'PartisansListenProbe' } else { 'PartisansCampaignHost' }
    $lines = @($lines | Where-Object { $_ -notmatch ('^\s*(' + [regex]::Escape($mod) + '|' + $otherMod + '|PartisansSecondFighter)\s*:') })
    $lines += "${mod} : 1"
    $lines += "${otherMod} : 0"
    if ($SecondFighter) {
        $controlMod = 'PartisansSecondFighter'
        $controlScripts = (New-Item -ItemType Directory -Force -Path (Join-Path $mods "$controlMod\Scripts")).FullName
        $controlTarget = Join-Path $controlScripts 'main.lua'
        if (Test-Path -LiteralPath $controlTarget) { Copy-Item -LiteralPath $controlTarget -Destination (Join-Path $backup 'fighter.lua') }
        $controlCode = [IO.File]::ReadAllText((Join-Path $PSScriptRoot "Payload\$controlMod\Scripts\main.lua"))
        $controlCode = $controlCode.Replace('__CONTROL_ROLE__', $role).Replace('__CONTROL_DIRECTORY__', $mailbox.Replace('\','/')).Replace('__COOP_MODE__', $sessionMode)
        [IO.File]::WriteAllText($controlTarget, $controlCode, $utf8)
        $lines += "${controlMod} : 1"
    }
    [IO.File]::WriteAllLines($modsFile, [string[]]$lines, $utf8)

    $arguments = '-applaunch 1227530 -UserDir="' + $profileDir + '"'
    if ($SteamP2P) {
        if ($mode -eq '1') { $arguments += ' -port=7777' }
        if ($SecondFighter) { $arguments += " -culture=$gameLanguage -language=$gameLanguage" }
    } else {
        $arguments = '-applaunch 1227530 -DEFENGINEINI="' + $ini + '" -UserDir="' + $profileDir + '"'
        if ($mode -eq '1') { $arguments += " -port=17777 -MULTIHOME=$ip" }
    }
    $log = Join-Path $win64 'ue4ss\UE4SS.log'
    $marker = "[Lua] [$mod] Loaded."
    $previous = Get-ModLoadLine $log $marker
    if ($SteamP2P) {
        Write-Host 'Transport: Steam P2P (experimental)'
        if ($mode -eq '1') {
            $active = Get-ItemProperty 'HKCU:\Software\Valve\Steam\ActiveProcess' -ErrorAction SilentlyContinue
            if ($active.ActiveUser) {
                $account = [uint64]([int64]$active.ActiveUser -band 4294967295L)
                Write-Host "Host SteamID64: $([uint64]76561197960265728 + $account)"
            } else {
                Write-Host 'The host can find SteamID64 on the Steam Account Details page.'
            }
        }
    }
    else { Write-Host "Target: ${ip}:17777" }
    Write-Host "Log: $log"
    if ($SecondFighter) {
        if ($sessionMode -eq 'mirror') {
            Write-Host 'Режим «у каждого свой отряд»: оба игрока начинают ОДНУ И ТУ ЖЕ миссию у себя (новая игра или своё сохранение).'
            Write-Host 'Враги идут от хоста, отряд каждого виден у другого.'
        } elseif ($mode -eq '1') {
            Write-Host 'В главном меню начни новую игру или загрузи сохранение: друг подключится к любой миссии.'
        } else {
            Write-Host 'Клиент сам пробует войти к хосту каждые 20 секунд, пока открыто главное меню. F4 повторяет попытку сразу.'
        }
    } elseif ($mode -eq '1') { Write-Host 'Main menu: press F2, then New Game > Play.' }
    else { Write-Host 'Main menu: press F4 after the host mission loads, then F3 to log the map.' }
    if ($SecondFighter) {
        $bridgeStart = @{
            FilePath = $dotnet
            ArgumentList = ('"{0}" {1} "{2}" {3} "{4}"' -f $bridge,$role.ToLowerInvariant(),$steamDll,$peerSteamId,$mailbox)
            WindowStyle = 'Hidden'
            RedirectStandardOutput = (Join-Path $mailbox 'Steam-bridge.log')
            RedirectStandardError = (Join-Path $mailbox 'Steam-bridge-errors.log')
        }
    }
    # The bridge registers with Steam as app 1227530. If it (or a bridge left over from an earlier attempt)
    # is running before the game starts, Steam refuses -applaunch with "the game is already running".
    # So: stop old bridges, start the game first, and only then start the bridge.
    Stop-PartisansBridges
    Start-Sleep -Seconds 3  # let Steam notice that the launcher has exited
    Start-Process -FilePath $steamExe -ArgumentList $arguments -WindowStyle Hidden
    if ($SecondFighter) {
        Write-Host 'Ждём запуска игры, потом подключим мост Steam...'
        $gameProcess = $null
        for ($i = 0; $i -lt 120 -and -not $gameProcess; $i++) {
            Start-Sleep -Seconds 1
            $gameProcess = Get-Process -Name 'Partisans-Win64-Shipping' -ErrorAction SilentlyContinue | Select-Object -First 1
        }
        if (-not $gameProcess) { throw 'Игра не запустилась за 2 минуты. Проверь окно Steam: нет ли там вопроса или ошибки.' }
        Start-Sleep -Seconds 5
        $bridgeProcess = Start-Process @bridgeStart -PassThru
        Write-Host "Control bridge logs: $mailbox"
        # Stop the bridge together with the game, so it never blocks the next launch.
        $watch = "Wait-Process -Id $($gameProcess.Id) -ErrorAction SilentlyContinue; Start-Sleep -Seconds 6; Stop-Process -Id $($bridgeProcess.Id) -Force -ErrorAction SilentlyContinue"
        Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') `
            -ArgumentList @('-NoProfile', '-WindowStyle', 'Hidden', '-Command', $watch) -WindowStyle Hidden
    }
    for ($i = 0; $i -lt 40; $i++) {
        Start-Sleep -Seconds 1
        $latest = Get-ModLoadLine $log $marker
        if ($latest -and $latest -ne $previous) {
            Write-Host "$mod loaded successfully." -ForegroundColor Green
            return
        }
    }
    throw "No fresh $mod startup entry found. Check Steam and $log"
}

# The game's Lua mods open files through the ANSI C runtime, so they cannot open a path with Cyrillic or other
# non-ASCII letters (for example a Coop folder renamed in Russian). The bridge mailbox must have an ASCII path.
function Get-PartisansMailboxRoot([string]$State, [string]$Win64) {
    $ascii = '^[\x20-\x7E]+$'
    if ($State -match $ascii) { return $State }
    $candidates = @((Join-Path $Win64 'ue4ss\PartisansCoopMailbox'), (Join-Path $env:PUBLIC 'Partisans1941Coop'), 'C:\Partisans1941Coop')
    foreach ($candidate in $candidates) {
        if ($candidate -notmatch $ascii) { continue }
        try {
            $root = (New-Item -ItemType Directory -Force -Path $candidate -ErrorAction Stop).FullName
            # The bridge runs as administrator, the game as the user: both must be able to change the files.
            & icacls.exe $root /grant '*S-1-5-11:(OI)(CI)M' /Q | Out-Null
            Write-Host "В пути к папке Coop есть русские буквы, поэтому файлы моста лежат в $root"
            return $root
        } catch { }
    }
    throw 'Путь к папке Coop содержит русские буквы, а запасную папку создать не удалось. Переименуй папку латиницей, например C:\Games\Partisans-Coop.'
}

function Stop-PartisansBridges {
    $old = @(Get-CimInstance Win32_Process -Filter "Name = 'dotnet.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -like '*PartisansSteamBridge.dll*' })
    foreach ($process in $old) {
        Write-Host "Stopping an old Steam bridge (PID $($process.ProcessId))"
        Stop-Process -Id $process.ProcessId -Force -ErrorAction SilentlyContinue
    }
    if ($old.Count) { Start-Sleep -Seconds 3 }
}

function Get-ModLoadLine([string]$Log, [string]$Marker) {
    if (Test-Path -LiteralPath $Log -PathType Leaf) {
        $hit = Select-String -LiteralPath $Log -SimpleMatch $Marker -ErrorAction SilentlyContinue |
            Select-Object -Last 1
        if ($hit) { return $hit.Line }
    }
}

function Test-PartisansAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    try {
        $principal = [Security.Principal.WindowsPrincipal]::new($identity)
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } finally { $identity.Dispose() }
}

function Restart-PartisansLauncherAsAdmin {
    $arguments = '-NoProfile -ExecutionPolicy Bypass -File "' + $PSCommandPath + '" -SteamP2P -SecondFighter'
    $handoff = Read-PartisansHandoff $HandoffFile
    if ($handoff) {
        $role = if ($handoff.Mode -eq '1') { 'host' } else { 'client' }
        $arguments += " -Role $role -Peer $($handoff.Peer) -Language $($handoff.Language) -CoopMode $($handoff.CoopMode)"
    }
    $windowsPowerShell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $elevated = Start-Process -FilePath $windowsPowerShell -ArgumentList ('-WindowStyle Hidden -NonInteractive ' + $arguments) -Verb RunAs -WindowStyle Hidden -Wait -PassThru
    return $elevated.ExitCode
}

# Started by the launcher (a handoff file) or as its elevated copy (-Role): no console, no questions.
$script:Unattended = [bool]($HandoffFile -or $Role)

if ($MyInvocation.InvocationName -ne '.') {
    # Keep a copy of everything this window prints, for bug reports: LauncherData\Launch-user.log / Launch-admin.log
    $transcriptName = if (Test-PartisansAdministrator) { 'Launch-admin.log' } else { 'Launch-user.log' }
    try {
        $transcriptDir = (New-Item -ItemType Directory -Force -Path (Join-Path $PSScriptRoot 'LauncherData')).FullName
        Start-Transcript -LiteralPath (Join-Path $transcriptDir $transcriptName) -Append | Out-Null
    } catch { }
    # Files from a downloaded zip carry the internet mark; clear it so the bridge and payload load without prompts.
    Get-ChildItem -LiteralPath $PSScriptRoot -Recurse -File -ErrorAction SilentlyContinue |
        Unblock-File -ErrorAction SilentlyContinue
    try {
        if ($SecondFighter -and -not (Test-PartisansAdministrator) -and (Test-PartisansNeedsAdministrator)) {
            Write-Host 'Запрашиваем права администратора для установки мода...'
            $code = Restart-PartisansLauncherAsAdmin
            if ($code) {
                # The administrator window closes on exit; show what it printed here as well.
                $adminLog = Join-Path $PSScriptRoot 'LauncherData\Launch-admin.log'
                Write-Host "Окно администратора завершилось с ошибкой (код $code). Последние строки Launch-admin.log:" -ForegroundColor Red
                if (Test-Path -LiteralPath $adminLog) {
                    Get-Content -LiteralPath $adminLog -Tail 25 | Where-Object { $_ -notmatch '^\*{5,}|^(Время|Имя|Компьютер|Ведущее|ИД|PS|BuildVersion|CLRVersion|WSMan|Serialization|Запуск от|Start time|Username|RunAs|Machine|Host Application|Process ID)' } |
                        ForEach-Object { Write-Host "  $_" }
                } else { Write-Host '  Журнал администратора не создан: возможно, запрос прав был отклонён.' }
            }
            exit $code
        }
        Start-PartisansLauncher
    } catch {
        Write-Host $_.Exception.Message -ForegroundColor Red
        if ((Test-PartisansAdministrator) -and -not $script:Unattended) { Write-Host 'Нажми Enter, чтобы закрыть окно.'; [void](Read-Host) }
        exit 1
    }
}
