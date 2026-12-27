@echo off
setlocal EnableExtensions DisableDelayedExpansion
for %%I in (node.exe) do set "ZHIJIAN_NODE=%%~$PATH:I"
if not defined ZHIJIAN_NODE (
  echo Install Node.js 22.13 or newer, then reopen this launcher.
  pause
  exit /b 1
)
if not "%~2"=="" (
  echo Usage: Start-Zhijian.cmd "D:\Projects\My Project"
  pause
  exit /b 1
)
set "ZHIJIAN_FOLDER=%~1"
"%ZHIJIAN_NODE%" "%~dp0Bridge\windows-start.mjs"
if errorlevel 1 (
  pause
  exit /b 1
)
exit /b 0
