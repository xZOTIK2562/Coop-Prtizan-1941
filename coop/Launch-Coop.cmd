@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Launch.ps1" -SteamP2P -SecondFighter
if errorlevel 1 pause
