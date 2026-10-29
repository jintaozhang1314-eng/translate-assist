@echo off
setlocal
cd /d "%~dp0"
echo SINGLE SUBJECT MODE: use only when the video contains the same person throughout.
echo Create a NEW phone task. Existing tasks keep their original mode.
.venv\Scripts\python server.py --single-subject
if errorlevel 1 echo Startup failed. Read the error above.
pause
