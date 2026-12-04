@echo off
:: Shortcut: build.bat [example] [-release] builds tools\tk and forwards to tk build.
cd /D "%~dp0"
if not exist build mkdir build
formula --collection gt=src --out build build tools\tk\build.fm
if errorlevel 1 exit /b %errorlevel%
build\tk.exe build %*
