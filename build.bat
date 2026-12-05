@echo off
:: Shortcut: build.bat [example] [-debug] is tk build (tools/tk). Every other command: build\tk.exe <command>.
cd /D "%~dp0"
if not exist build mkdir build
formula build --emit-obj --target windows --collection trame=src --collection vendor=vendor tools\tk -o build\tk.obj
if errorlevel 1 exit /b 1
lld-link build\tk.obj kernel32.lib user32.lib advapi32.lib shell32.lib ws2_32.lib bcrypt.lib ole32.lib winhttp.lib /SUBSYSTEM:CONSOLE /OUT:build\tk.exe
if errorlevel 1 exit /b 1
del /q build\tk.obj
build\tk.exe build %*
