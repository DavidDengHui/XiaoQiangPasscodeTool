@echo off
REM ============================================================
REM  Build XiaoQiang Passcode Tool (no extra install required)
REM  Uses the .NET Framework built-in compiler csc.exe
REM  Output: XiaoQiangPasscodeTool.exe (double-click to run)
REM ============================================================
chcp 936 >nul
cd /d "%~dp0"
setlocal

set CSC=%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe
if not exist "%CSC%" set CSC=%WINDIR%\Microsoft.NET\Framework\v4.0.30319\csc.exe
if not exist "%CSC%" (
    echo [X] csc.exe not found. Enable ".NET Framework 3.5" or install .NET 4.8
    pause
    exit /b 1
)

echo [1/2] compiling...
"%CSC%" /nologo /target:winexe /platform:anycpu /win32manifest:app.manifest ^
  /win32icon:app.ico ^
  /r:System.dll /r:System.Core.dll /r:System.Drawing.dll /r:System.Windows.Forms.dll ^
  /resource:page.html,page.html ^
  /out:XiaoQiangPasscodeTool.exe Program.cs
if errorlevel 1 (
    echo.
    echo [X] Build failed. Check the error CSxxxx line above.
    pause
    exit /b 1
)

echo [2/2] done
if exist XiaoQiangPasscodeTool.exe (
    for %%F in (XiaoQiangPasscodeTool.exe) do echo     XiaoQiangPasscodeTool.exe  ^(%%~zF bytes^)
    echo.
    echo     Unsigned: SmartScreen may warn - More info - Run anyway
    echo     Requires OpenSSH client: Settings - Apps - Optional features
)

endlocal
pause
