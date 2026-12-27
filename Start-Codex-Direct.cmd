@echo off
setlocal EnableExtensions DisableDelayedExpansion
for %%I in (node.exe) do set "ZHIJIAN_NODE=%%~$PATH:I"
if not defined ZHIJIAN_NODE (
  echo Install Node.js 22.13 or newer, then reopen this launcher.
  pause
  exit /b 1
)
"%ZHIJIAN_NODE%" "%~dp0Bridge\direct.mjs"
if errorlevel 1 (
  pause
  exit /b 1
)
exit /b 0
