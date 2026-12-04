@echo off
rem Ask the pet to close itself, then make sure it is really gone.
powershell.exe -NoProfile -WindowStyle Hidden -Command "Get-Process powershell -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowTitle -eq 'LittleBluePet' } | ForEach-Object { $_.CloseMainWindow() | Out-Null }"
timeout /t 2 /nobreak >nul
powershell.exe -NoProfile -WindowStyle Hidden -Command "Get-Process powershell -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowTitle -eq 'LittleBluePet' } | Stop-Process -Force -ErrorAction SilentlyContinue"
echo LittleBluePet stopped.
