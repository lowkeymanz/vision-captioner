@echo off
setlocal

REM Portable launcher: uses the embedded runtime\ Python, no installation needed.
REM Copy the whole project folder (venv + models included) to any Win10/11 x64 machine.
REM Chinese UI via launcher.py; change launcher.py to main.py for the English UI.

set "SCRIPT_DIR=%~dp0"
cd /d "%SCRIPT_DIR%"

title Launching VisionCaptioner (Portable)...

echo.
echo ------------------------------------------
echo   STARTING VISION CAPTIONER (Portable)
echo ------------------------------------------
echo.

REM Bypass the venv redirector: embedded Python + PYTHONPATH to venv site-packages
set "PYTHONPATH=%SCRIPT_DIR%venv\Lib\site-packages"
REM Defense: a system-wide PYTHONHOME would break stdlib resolution of the embedded interpreter
set "PYTHONHOME="

if not exist "logs" mkdir "logs"
set "LOG=logs\launcher.log"
echo [%date% %time%] run_portable.bat >> "%LOG%"

if not exist "runtime\pythonw.exe" (
    echo [%date% %time%] ERROR: runtime\pythonw.exe not found >> "%LOG%"
    echo.
    echo 启动失败：缺少 runtime 目录，请重新解压完整压缩包。
    echo 日志：%SCRIPT_DIR%%LOG%
    pause
    exit /b 1
)

REM Preflight: catch missing VC++ DLL / broken site-packages before silent pythonw launch
"%~dp0runtime\python.exe" -c "import sys, PySide6; print('preflight OK', sys.version.split()[0], PySide6.__version__)" >> "%LOG%" 2>&1
if errorlevel 1 (
    echo.
    echo 启动环境检查失败，请查看日志：
    echo %SCRIPT_DIR%%LOG%
    echo.
    pause
    exit /b 1
)

start "" "runtime\pythonw.exe" launcher.py

endlocal
