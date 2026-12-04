@echo off
rem LittleBluePet launcher - double click me
setlocal
cd /d "%~dp0"
start "" powershell.exe -NoProfile -Sta -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0DesktopPet.ps1"
