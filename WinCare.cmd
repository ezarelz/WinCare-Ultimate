@echo off
setlocal
title WinCare Ultimate
cd /d "%~dp0"

rem Execution policy bypass applies ONLY to this child PowerShell process.
rem System-wide execution policy is never changed.

where pwsh.exe >nul 2>&1
if %errorlevel%==0 if /i "%WINCARE_USE_PWSH%"=="1" (
    pwsh.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0WinCare.ps1" %*
    goto :done
)

powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0WinCare.ps1" %*

:done
set "WC_EXIT=%errorlevel%"
if not "%WC_EXIT%"=="0" (
    echo.
    echo WinCare encountered an error. Exit code: %WC_EXIT%
    echo See the logs folder for details.
    pause
)
endlocal & exit /b %WC_EXIT%
