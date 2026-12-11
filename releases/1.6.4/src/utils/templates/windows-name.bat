@echo off
@chcp 65001 >nul 2>&1
setlocal enabledelayedexpansion

set NEW_NAME=#{computername}

:: Check administrator privileges
net session >nul 2>&1
if not "%errorlevel%"=="0" (
    echo Administrator privileges required.
    exit /b 1
)

:: Get current computer name
set "OLD_NAME="
for /f "delims=" %%A in ('hostname') do (
    set "OLD_NAME=%%A"
)

if not defined OLD_NAME (
    echo Failed to get current computer name.
    exit /b 1
)

if /i "!OLD_NAME!"=="%NEW_NAME%" (
    echo Computer name is already configured.
    exit /b 0
)

:: Rename computer
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "Rename-Computer -NewName '%NEW_NAME%' -Force -ErrorAction Stop" >nul 2>&1

if errorlevel 1 (
    echo Failed to change computer name.
    exit /b 1
)

echo Computer name changed successfully.
echo Old name: !OLD_NAME!
echo New name: %NEW_NAME%
echo Please restart Windows to apply changes.

exit /b 0