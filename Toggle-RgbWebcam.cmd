@echo off
rem Double-click: RGB webcam off if it is on, on if it is off (Set-RgbWebcam.ps1 -Toggle), then wait for Enter.
rem Turning it on also cancels a pending turn-on from the companion / 3d_playlist_local; their next start turns it off again.
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0Set-RgbWebcam.ps1" -Toggle %*
echo.
set /p "_=Press Enter to close..."
