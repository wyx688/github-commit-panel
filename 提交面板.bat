@echo off
chcp 65001 >nul
cd /d "%~dp0"
powershell -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0commit-panel.ps1" %*
if errorlevel 1 pause
