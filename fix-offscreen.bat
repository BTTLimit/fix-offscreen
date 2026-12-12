@echo off
chcp 65001 >nul
setlocal
title Fix off-screen windows

net session >nul 2>&1
if errorlevel 1 (
  echo Requesting administrator rights... click YES on the UAC prompt.
  powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
  exit /b
)

powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0fix-offscreen.ps1" %*
echo.
pause
