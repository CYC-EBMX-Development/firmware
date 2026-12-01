@echo off
setlocal
pushd "%~dp0" || exit /b 1

where.exe fvm >nul 2>nul
if errorlevel 1 (
    call flutter build windows --release
) else (
    call fvm flutter build windows --release
)
set "result=%ERRORLEVEL%"
if not "%result%"=="0" goto done

set "release_dir=%CD%\build\windows\x64\runner\Release"
if not exist "%release_dir%\firmware_tool.exe" (
    echo Windows build output not found: "%release_dir%\firmware_tool.exe" 1>&2
    set "result=1"
    goto done
)

start "" /D "%release_dir%" "%release_dir%\firmware_tool.exe"
set "result=%ERRORLEVEL%"

:done
popd
exit /b %result%
