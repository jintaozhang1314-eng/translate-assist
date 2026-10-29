@echo off
setlocal
cd /d "%~dp0"
py -3.11 -m venv .venv
if errorlevel 1 goto fail
.venv\Scripts\python -m pip install -r requirements.txt
if errorlevel 1 goto fail
.venv\Scripts\python prepare.py
if errorlevel 1 goto fail
echo Setup complete. Install FFmpeg and ensure ffmpeg.exe and ffprobe.exe are on PATH.
pause
exit /b 0
:fail
echo Setup failed. Read the error above. Python 3.11 x64 and network access are required.
pause
exit /b 1
