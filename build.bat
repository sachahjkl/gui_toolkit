@echo off
:: Shortcut: build.bat [example] [-debug] is trame build (tools/trame). Every other command: build\trame.exe <command>.
cd /D "%~dp0"
if not exist build mkdir build
formula build --emit-obj --target windows --collection trame=src --collection vendor=vendor tools\trame -o build\trame.obj
if errorlevel 1 exit /b 1
lld-link build\trame.obj kernel32.lib user32.lib advapi32.lib shell32.lib ws2_32.lib bcrypt.lib ole32.lib winhttp.lib /SUBSYSTEM:CONSOLE /OUT:build\trame.exe
if errorlevel 1 exit /b 1
del /q build\trame.obj
build\trame.exe build %*
