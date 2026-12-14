@echo off
title Installing PowerShell Toolkit...
set "SCRIPT=%~dp0install.ps1"
if exist "%SCRIPT%" goto run

if not exist "%TEMP%\PowerToolkitSetup" mkdir "%TEMP%\PowerToolkitSetup"
set "SCRIPT=%TEMP%\PowerToolkitSetup\install.ps1"
if exist "%SCRIPT%" del "%SCRIPT%"
powershell.exe -NoProfile -Command "[Net.ServicePointManager]::SecurityProtocol='Tls12'; Invoke-WebRequest -UseBasicParsing -Uri 'https://raw.githubusercontent.com/PowerToolkit-Dev/PowerToolkit/main/install.ps1' -OutFile $env:SCRIPT"

:run
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%"
if %errorlevel% neq 0 (
    echo.
    echo The installer exited with an error. See message above if any.
    pause
)