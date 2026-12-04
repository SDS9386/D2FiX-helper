@echo off
rem Launcher for D2SteamFixHelper.ps1
rem Keep this file ASCII-only: cmd.exe reads it using the OEM code page.
setlocal DisableDelayedExpansion
set "SCRIPT=%~dp0D2SteamFixHelper.ps1"
set "PSARGS=-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File"

if not exist "%SCRIPT%" (
    echo D2SteamFixHelper.ps1 not found next to this file.
    echo Keep both files in the same folder.
    pause
    exit /b 1
)

set "CONHOST=%SystemRoot%\System32\conhost.exe"
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
set "CONHOST_PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if defined PROCESSOR_ARCHITEW6432 (
    if exist "%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe" set "PS=%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe"
    if exist "%SystemRoot%\Sysnative\conhost.exe" (
        set "CONHOST=%SystemRoot%\Sysnative\conhost.exe"
    ) else if exist "%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe" (
        set "CONHOST_PS=%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe"
    )
)

rem conhost.exe expands %ENVVAR% tokens in its command line.
rem When the folder path contains %, bypass conhost.exe and invoke PowerShell directly.
set "USE_CONHOST=1"
if not exist "%CONHOST%" set "USE_CONHOST="
for /f "eol=? tokens=1,* delims=%%" %%A in ("%SCRIPT%") do if not "%%B"=="" set "USE_CONHOST="

rem On Windows 11 the default console host is Windows Terminal, which ignores
rem -WindowStyle Hidden. Launched plainly, that terminal window sits behind the
rem GUI for the whole session. Routing through conhost.exe gives a classic
rem console window instead, which the script hides for itself on startup.
if defined USE_CONHOST (
    start "" "%CONHOST%" "%CONHOST_PS%" %PSARGS% "%SCRIPT%"
) else (
    start "" "%PS%" %PSARGS% "%SCRIPT%"
)

endlocal
