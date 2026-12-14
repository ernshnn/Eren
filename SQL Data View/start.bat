@echo off
rem SQL Data View - salt okunur WinCC/MS SQL goruntuleyici
cd /d "%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0server.ps1" %*
if errorlevel 1 pause
