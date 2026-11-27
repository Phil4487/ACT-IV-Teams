@echo off
powershell.exe -NoLogo -NoProfile -NonInteractive -WindowStyle Hidden -Command "$ErrorActionPreference = 'Stop'; $shell = New-Object -ComObject WScript.Shell; while ($true) { $shell.SendKeys('{F15}'); Start-Sleep -Seconds 240 }"
exit /b %errorlevel%
