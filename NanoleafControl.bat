@echo off
rem Opens the Nanoleaf control menu. Keep this file in the same folder as NanoleafOff.ps1.
title Nanoleaf Shapes control
if not exist "%~dp0NanoleafOff.ps1" (
    echo Could not find NanoleafOff.ps1 next to this file.
    echo Keep NanoleafControl.bat and NanoleafOff.ps1 in the same folder.
    pause
    exit /b 1
)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0NanoleafOff.ps1" -Menu
if errorlevel 1 pause