@echo off
title Uninstalling PowerShell Toolkit...
set "SCRIPT=%~dp0Uninstall.ps1"
if not exist "%SCRIPT%" set "SCRIPT=%LOCALAPPDATA%\PowerToolkit\uninstall.ps1"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%"

if %errorlevel% neq 0 (
    echo.
    echo The uninstaller exited with an error. See message above if any.
    pause
)
