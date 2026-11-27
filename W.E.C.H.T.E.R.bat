@echo off
setlocal
set "WAECHTER_SCRIPT=%~dp0check_idle.ps1"

powershell.exe -NoLogo -NoProfile -Command "$ErrorActionPreference = 'Stop'; try { $script = $env:WAECHTER_SCRIPT; if (-not (Test-Path -LiteralPath $script -PathType Leaf)) { throw ('File missing: ' + $script) }; $arguments = '-NoLogo -NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File ' + [char]34 + $script + [char]34; Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList $arguments -WindowStyle Hidden } catch { Write-Host $_; exit 1 }"

if errorlevel 1 pause
endlocal
exit /b