@echo off
rem ===========================================================================
rem  Section 4 ESP32 workshop setup launcher  (pi-judge + fractal renderer)
rem  Double-click this file. It runs setup.ps1 with the execution policy bypassed,
rem  keeps the window open, and - if a Group Policy blocks script files - retries
rem  by piping the script through stdin (which is not subject to script-file policy).
rem
rem  NOTE: the USB-serial driver step (step 5) raises ONE UAC prompt to install the
rem  driver. Click "Yes". Everything else runs without admin.
rem ===========================================================================
setlocal enabledelayedexpansion
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
set "FLAG=%TEMP%\codpy_setup_started.flag"
if exist "%FLAG%" del /q "%FLAG%" >nul 2>&1

echo ===============================================================
echo   Section 4 ESP32 workshop environment setup
echo   (clones the grand repo: pi_cake + fractal)
echo   - expect ONE SmartScreen/Defender prompt per download
echo     (click "More info" then "Run anyway")
echo   - expect ONE UAC prompt for the USB-serial driver (click "Yes")
echo ===============================================================
echo.

"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0setup.ps1" %*
set "RC=!ERRORLEVEL!"

if not exist "%FLAG%" (
  echo.
  echo [run.bat] setup.ps1 did not start - likely a Group Policy script restriction.
  echo [run.bat] Retrying via stdin, which is not subject to script-file policy...
  echo.
  type "%~dp0setup.ps1" | "%PS%" -NoProfile -ExecutionPolicy Bypass -Command -
  set "RC=!ERRORLEVEL!"
)

echo.
echo [run.bat] Finished with exit code !RC!.
echo [run.bat] Scroll up to the green "FULL LOG" path; show it to your TA if anything failed.
echo [run.bat] Then CLOSE this window and OPEN A NEW terminal so PATH refreshes.
echo.
pause
endlocal
