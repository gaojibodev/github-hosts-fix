@echo off
setlocal
net session >nul 2>&1
if %errorlevel%==0 goto elevated
echo Requesting administrator privileges...
powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
exit /b
:elevated
cd /d "%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0fix-github.ps1" %*
echo.
pause >nul
