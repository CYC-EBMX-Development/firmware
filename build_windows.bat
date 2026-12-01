@echo off
setlocal
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "%~dp0windows\installer\package.ps1"
set "package_exit=%ERRORLEVEL%"
if not "%package_exit%"=="0" pause
exit /b %package_exit%
