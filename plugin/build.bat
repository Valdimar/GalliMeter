@echo off
rem Builds ..\libs\_gallimeter.dll with MSYS2's 32-bit MinGW (see build.sh).
rem Needs MSYS2 (msys2.org) and, once, in "MSYS2 MINGW32":  pacman -S mingw-w64-i686-gcc
rem Unload the addon first (//lua unload GalliMeter): the game locks a loaded DLL.
setlocal
if "%MSYS2_ROOT%"=="" set MSYS2_ROOT=C:\msys64
if not exist "%MSYS2_ROOT%\usr\bin\bash.exe" (
    echo MSYS2 was not found at %MSYS2_ROOT%.
    echo Install it from https://www.msys2.org/ or set MSYS2_ROOT to where it is.
    pause
    exit /b 1
)
cd /d "%~dp0"
set MSYSTEM=MINGW32
set CHERE_INVOKING=1
"%MSYS2_ROOT%\usr\bin\bash.exe" -lc "sh ./build.sh"
pause
