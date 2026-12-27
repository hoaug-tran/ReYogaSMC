@echo off
rem SPDX-License-Identifier: GPL-2.0-only
rem Windows launcher: reviewed WMI getters and an unbanked EC snapshot. Both need administrator rights, so a
rem standard account is offered the UAC prompt once; declining it still collects what a standard account can read.
rem The collectors do not install a driver; errors remain visible through the preserved exit code.
setlocal
cd /d "%~dp0\.."
net session >nul 2>nul
if errorlevel 1 (
    echo Asking for administrator rights to read Lenovo WMI values and the EC...
    set "REYOGA_SCRIPT=%~f0"
    set "REYOGA_ARGUMENTS=%*"
    powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "try { if ($env:REYOGA_ARGUMENTS) { Start-Process -FilePath $env:REYOGA_SCRIPT -ArgumentList $env:REYOGA_ARGUMENTS -Verb RunAs -ErrorAction Stop } else { Start-Process -FilePath $env:REYOGA_SCRIPT -Verb RunAs -ErrorAction Stop }; exit 0 } catch { exit 1 }"
    if not errorlevel 1 exit /b 0
    echo Administrator rights were declined. WMI getters and the EC snapshot will report access errors.
)
where py >nul 2>nul
if errorlevel 1 (
    python Scripts\hardware_support.py --windows-live --ec-read %*
) else (
    py -3 Scripts\hardware_support.py --windows-live --ec-read %*
)
set "reyoga_status=%errorlevel%"
if not "%reyoga_status%"=="0" echo Collection reported errors. Read report.json before sharing the export.
pause
exit /b %reyoga_status%
