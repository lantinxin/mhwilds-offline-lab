@echo off
rem ============================================================
rem  MHWilds Ascendance OBT - one-click game launcher (English UI)
rem
rem  This file is pure ASCII on purpose. cmd.exe decodes script
rem  bytes with the active console code page, so an ASCII-only file
rem  parses correctly under 936 (GBK), 437, 65001 and every other
rem  code page. That is why this launcher needs no UTF-8 bootstrap
rem  block, unlike the Chinese one.
rem
rem  KEEP THIS FILE ASCII-ONLY. Adding non-ASCII text here would
rem  reintroduce the mis-decoding bug that this design avoids.
rem ============================================================

setlocal EnableDelayedExpansion
chcp 65001 >nul 2>&1
title MHWilds Ascendance - Launch Game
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
  echo   Extract the archive completely. The _b folder must sit
  echo   next to this file, or one level above it.
  echo.
  pause
  exit /b 1
)
if not exist "%KITPS%\launch.ps1" (
  cls
  echo ============================================================
  echo   _kit\kit\launch.ps1 not found
  echo ============================================================
  echo.
  echo   Older packages do not contain this file.
  echo   Please update to the latest version.
  echo.
  pause
  exit /b 1
)

cls
echo ============================================================
echo   MHWilds Ascendance OBT  -  Launch Game
echo ============================================================
echo.
echo   Requirement: run the [1] Install step in Start.cmd first.
echo   Nothing is launched and no system setting is touched until
echo   that installation is detected.
echo.
echo   This launcher then does three things automatically:
echo     1) verify the install (root CA / hosts / Python / emulator files)
echo     2) start the local stub if it is not already running
echo     3) launch the game in steamclient mode
echo.
%PS% "%KITPS%\launch.ps1"
set "RC=%ERRORLEVEL%"
echo.
pause
endlocal & exit /b %RC%
