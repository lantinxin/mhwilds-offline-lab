@echo off
rem ============================================================
rem  MHWilds Ascendance OBT - one-click game launcher
rem
rem  [UTF-8 BOOTSTRAP - keep this block pure ASCII]
rem  Same reason as Start.cmd: cmd.exe parses this file with the
rem  active code page (936 / GBK on a Chinese Windows), which
rem  mangles the UTF-8 Chinese text below into broken commands.
rem  Fix: switch to 65001 first, then re-enter this same file
rem  once with a sentinel argument so it is parsed as UTF-8.
rem ============================================================
if /i "%~1"=="--utf8" goto utf8_ready
chcp 65001 >nul 2>&1
"%ComSpec%" /c ""%~f0" --utf8"
exit /b %ERRORLEVEL%

:utf8_ready
chcp 65001 >nul 2>&1
setlocal EnableDelayedExpansion
title MHWilds Ascendance - 启动游戏
cd /d "%~dp0"

set "PS=powershell -NoProfile -ExecutionPolicy Bypass -File"

rem ---- 与 Start.cmd 相同的路径自适应：放在根目录或 _kit\ 都能用 ----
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
  echo   找不到核心目录 _b
  echo ============================================================
  echo.
  echo   请确认压缩包已完整解压，_b 目录与本文件同级或在其上一层。
  echo.
  pause
  exit /b 1
)
if not exist "%KITPS%\launch.ps1" (
  cls
  echo ============================================================
  echo   找不到 _kit\kit\launch.ps1
  echo ============================================================
  echo.
  echo   旧版本的包里没有这个文件，请更新到最新版再试。
  echo.
  pause
  exit /b 1
)

cls
echo ============================================================
echo   MHWilds Ascendance OBT  -  启动游戏
echo ============================================================
echo.
echo   前置条件：已经用 Start.cmd 的 [1] 一键安装 完成安装。
echo   没装过不会启动，程序会直接告诉你去装，也不会改任何系统设置。
echo.
echo   接下来自动做三件事：
echo     1) 检查安装状态（根证书 / hosts / Python / 模拟层文件）
echo     2) 桩没在运行就起桩（已在运行则跳过）
echo     3) 用 steamclient 模式启动游戏
echo.
%PS% "%KITPS%\launch.ps1"
set "RC=%ERRORLEVEL%"
echo.
pause
endlocal & exit /b %RC%
