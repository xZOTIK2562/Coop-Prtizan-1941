@echo off
setlocal
set "PARTISANS_TEST_APP_ID=1227530"
set "PARTISANS_STEAM_HANDOFF=1"
set "PARTISANS_HANDOFF_FILE=%TEMP%\partisans-handoff-%RANDOM%%RANDOM%.json"
if exist "%PARTISANS_HANDOFF_FILE%" del "%PARTISANS_HANDOFF_FILE%"

for %%F in ("%~dp0*1941.exe") do (
    if exist "%%~fF" (
        start "" /wait "%%~fF" %*
        if errorlevel 72 if not errorlevel 73 goto launch_coop
        if errorlevel 71 if not errorlevel 72 goto launch_english
        if errorlevel 70 if not errorlevel 71 goto launch_russian
        exit /b
    )
)

echo Portable launcher was not found. Extract all files into the same folder.
pause
exit /b 1

:launch_coop
if not exist "%PARTISANS_HANDOFF_FILE%" goto launch_russian
if not exist "%~dp0Coop\Launch.ps1" goto launch_russian
echo Starting the co-op mod...
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0Coop\Launch.ps1" -SteamP2P -SecondFighter -HandoffFile "%PARTISANS_HANDOFF_FILE%"
set "PARTISANS_COOP_RESULT=%ERRORLEVEL%"
del "%PARTISANS_HANDOFF_FILE%" 2>nul
if not "%PARTISANS_COOP_RESULT%"=="0" pause
exit /b %PARTISANS_COOP_RESULT%

:launch_english
set "PARTISANS_GAME_LANGUAGE=en"
goto launch_game

:launch_russian
set "PARTISANS_GAME_LANGUAGE=ru"

:launch_game
echo Opening Partisans 1941 in Steam...
set "PARTISANS_STEAM_EXE="
for /f "tokens=2,*" %%A in ('"%SystemRoot%\System32\reg.exe" query "HKCU\Software\Valve\Steam" /v SteamExe 2^>nul') do set "PARTISANS_STEAM_EXE=%%B"
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -Command "Start-Sleep -Seconds 3"
if defined PARTISANS_STEAM_EXE if exist "%PARTISANS_STEAM_EXE%" (
    start "" "%PARTISANS_STEAM_EXE%" -applaunch 1227530 -culture=%PARTISANS_GAME_LANGUAGE% -language=%PARTISANS_GAME_LANGUAGE%
    exit /b
)
start "" "steam://run/1227530"
exit /b
