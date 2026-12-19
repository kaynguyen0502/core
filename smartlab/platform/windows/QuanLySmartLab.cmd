@echo off
rem SmartLab - quan ly may chu (trang thai / khoi dong / dung / khoi dong lai). Tu xin quyen Administrator.
rem Dung: QuanLySmartLab.cmd [status^|start^|stop^|restart^|restart-web]
net session >nul 2>&1
if errorlevel 1 (
  if "%~1"=="" (
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
  ) else (
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -ArgumentList '%*' -Verb RunAs"
  )
  exit /b
)
chcp 65001 >nul
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0QuanLySmartLab.ps1" %*
if not "%~1"=="" pause
