@echo off
title Larptweaks
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Larptweaks.ps1" %*
if errorlevel 1 (
  echo.
  echo Larptweaks exited with an error. The message above is the reason.
  pause
)
