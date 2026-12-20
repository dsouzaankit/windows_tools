@echo off
rem Double-click: RGB webcam off if it is on, on if it is off (Set-RgbWebcam.ps1 -Toggle), then wait for Enter.
rem Turning it on also cancels a pending turn-on from the companion / 3d_playlist_local; their next start turns it off again.
setlocal
rem PowerShell 7 if installed, else Windows PowerShell 5.1.
set "PS_EXE=%ProgramFiles%\PowerShell\7\pwsh.exe"
if not exist "%PS_EXE%" set "PS_EXE=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0Set-RgbWebcam.ps1" -Toggle %*
echo.
set /p "_=Press Enter to close..."
