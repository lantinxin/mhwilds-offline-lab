@echo off
rem ============================================================
rem  MHWilds Ascendance OBT - offline kit launcher (English UI)
rem
rem  This file is pure ASCII on purpose. cmd.exe decodes script
rem  bytes with the active console code page, so an ASCII-only
rem  file parses correctly under 936 (GBK), 437, 65001 and every
rem  other code page. That is why this launcher needs no UTF-8
rem  bootstrap block, unlike the Chinese Start.cmd.
rem
rem  The code page is still switched to 65001, because the
rem  PowerShell sub-scripts print UTF-8 text and Python is called
rem  with PYTHONIOENCODING=utf-8 (handover doc, section 14.4).
rem
rem  KEEP THIS FILE ASCII-ONLY. Adding non-ASCII text here would
rem  reintroduce the mis-decoding bug that this design avoids.
rem ============================================================

setlocal EnableDelayedExpansion
chcp 65001 >nul 2>&1
title MHWilds Ascendance - Offline Kit (EN)

cd /d "%~dp0"

set "PS=powershell -NoProfile -ExecutionPolicy Bypass -File"

rem ---- Locate the core folder: works from the root and from _kit\ ----
set "KITPS="
set "CORE="
if exist "%~dp0_b\stub\stub_server.py" (
  set "CORE=%~dp0_b"
  set "KITPS=%~dp0_kit\kit"
) else if exist "%~dp0..\_b\stub\stub_server.py" (
  set "CORE=%~dp0..\_b"
  set "KITPS=%~dp0kit"
)

if not defined CORE (
  cls
  echo ============================================================
  echo   Core folder _b not found
  echo ============================================================
  echo.
  echo   Script location : %~dp0
  echo   Tried           : %~dp0_b
  echo                     %~dp0..\_b
  echo.
  echo   Extract the archive completely. The _b folder must sit
  echo   next to this script, or one level above it.
  echo.
  pause
  exit /b 1
)
if not exist "%KITPS%\status.ps1" (
  cls
  echo ============================================================
  echo   kit script folder not found
  echo ============================================================
  echo.
  echo   Tried: %KITPS%
  echo.
  pause
  exit /b 1
)

:menu
cls
call :banner
call :quickstatus
echo.
echo   [1]  Install        Generate certs, trust the CA, redirect hosts
echo   [2]  Start stub     Start the local stub only (no game launch)
echo   [3]  Stop           Shut the stub down
echo   [4]  Status         Stub / hosts / CA / processes
echo   [5]  Steam spoof    steamclient mode: check / launch / uninstall
echo   [6]  Time and OBT   Ignore time zone and expiry windows
echo   [7]  Uninstall      Remove hosts / CA
echo   [8]  Open log folder
echo   [9]  Convert saves  Steam online-era saves -^> offline kit (auto SteamID)
echo.
echo   To play:  [2] start stub  -^>  [5] check  -^>  launch
echo   After setup: double-click Launch Game.cmd (one-click launcher)
echo   [0]  Exit
echo.
echo   Note: the PowerShell sub-scripts still print in Chinese.
echo.
set "SEL="
set /p "SEL=  Select: "
set "SEL=!SEL: =!"

if "!SEL!"=="1" goto do_install
if "!SEL!"=="2" goto do_start
if "!SEL!"=="3" goto do_stop
if "!SEL!"=="4" goto do_status
if "!SEL!"=="5" goto do_steam
if "!SEL!"=="6" goto do_time
if "!SEL!"=="7" goto do_uninstall
if "!SEL!"=="8" goto do_logs
if "!SEL!"=="9" goto do_transfer
if "!SEL!"=="0" goto do_exit
goto menu

rem ------------------------------------------------------------
:banner
echo ============================================================
echo   MHWilds Ascendance OBT  -  Offline Kit  (English)
echo ============================================================
exit /b 0

:quickstatus
set "ST_STUB=not running"
set "ST_HOSTS=not configured"
set "ST_CA=not installed"
rem Fresh temp names per call, so two open windows never collide.
set "ST_PS=%TEMP%\_kit_st_en_%RANDOM%%RANDOM%.ps1"
set "ST_OUT=%TEMP%\_kit_st_en_%RANDOM%%RANDOM%.txt"
rem The path travels via an environment variable, so no path text
rem lands in the generated script (paths may contain parentheses).
set "KIT_COMMON=%KITPS%\common.ps1"
>"%ST_PS%" echo . $env:KIT_COMMON
>>"%ST_PS%" echo if (Test-StubRunning) { "STUB=running (PID " + (Get-StubPid) + ")" } else { "STUB=not running" }
>>"%ST_PS%" echo if (Test-HostsConfigured) { "HOSTS=configured" } else { "HOSTS=not configured" }
>>"%ST_PS%" echo if (Test-CaInstalled) { "CA=installed" } else { "CA=not installed" }
%PS% "%ST_PS%" >"%ST_OUT%" 2>nul
if exist "%ST_OUT%" (
  for /f "usebackq tokens=1,* delims==" %%a in ("%ST_OUT%") do (
    if "%%a"=="STUB"  set "ST_STUB=%%b"
    if "%%a"=="HOSTS" set "ST_HOSTS=%%b"
    if "%%a"=="CA"    set "ST_CA=%%b"
  )
  del "%ST_OUT%" >nul 2>&1
)
del "%ST_PS%" >nul 2>&1
echo.
echo   Status:  stub !ST_STUB!   ^|   hosts !ST_HOSTS!   ^|   CA !ST_CA!
exit /b 0

rem ------------------------------------------------------------
:pause_en
echo.
echo   Press any key to return to the menu . . .
pause >nul
exit /b 0

rem ------------------------------------------------------------
:do_install
cls
%PS% "%KITPS%\install.ps1"
call :pause_en
goto menu

:do_start
cls
%PS% "%KITPS%\start.ps1"
call :pause_en
goto menu

:do_stop
cls
%PS% "%KITPS%\stop.ps1"
timeout /t 2 >nul
goto menu

:do_status
cls
%PS% "%KITPS%\status.ps1"
call :pause_en
goto menu

:do_steam
cls
%PS% "%KITPS%\steam.ps1"
call :pause_en
goto menu

:do_time
cls
%PS% "%KITPS%\time.ps1"
call :pause_en
goto menu

:do_uninstall
cls
%PS% "%KITPS%\uninstall.ps1"
call :pause_en
goto menu

:do_logs
if exist "%CORE%\logs" (
  start "" "%CORE%\logs"
) else (
  echo   Log folder does not exist yet. Run the kit once first.
  timeout /t 2 >nul
)
goto menu

:do_transfer
cls
call :transfer_menu
goto menu

:transfer_menu
echo ============================================================
echo   Convert saves  (Steam online era  ^<^->  offline kit)
echo ============================================================
echo.
echo   Both sides use the same DSSS container; only the encryption
echo   key differs (it is bound to the SteamID of the writing account).
echo   Conversion re-keys the save and backs up the target first.
echo.
%PS% "%KITPS%\transfer.ps1" -Status
echo.
echo   [1]  Import: Steam online era  -^>  offline kit
echo   [2]  Export: offline kit       -^>  Steam online era
echo   [0]  Back to main menu
echo.
set "TSEL="
set /p "TSEL=  Select: "
if "!TSEL!"=="1" (
  cls
  %PS% "%KITPS%\transfer.ps1" -Steam2Gse
  call :pause_en
  goto transfer_menu
)
if "!TSEL!"=="2" (
  cls
  %PS% "%KITPS%\transfer.ps1" -Gse2Steam
  call :pause_en
  goto transfer_menu
)
exit /b 0

:do_exit
endlocal
exit /b 0
