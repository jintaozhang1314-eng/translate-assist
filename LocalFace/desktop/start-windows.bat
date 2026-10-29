@echo off
setlocal
cd /d "%~dp0"
.venv\Scripts\python server.py
if errorlevel 1 echo Startup failed. Check NVIDIA driver, models, and FFmpeg above.
pause
