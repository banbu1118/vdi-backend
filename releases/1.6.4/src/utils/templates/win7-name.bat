@echo off
chcp 65001 >nul 2>&1
setlocal

:: New computer name
set NEW_NAME=#{computername}

:: Check administrator privileges
net session >nul 2>&1
if not "%errorlevel%"=="0" (
    echo Please run as Administrator
    exit /b 1
)

:: Get current computer name
for /f "tokens=2 delims==" %%A in ('
    wmic computersystem get Name /value
') do (
    if not "%%A"=="" set OLD_NAME=%%A
)

if not defined OLD_NAME (
    echo Failed to get current computer name
    exit /b 1
)

if /i "%OLD_NAME%"=="%NEW_NAME%" (
    echo Computer name is already %NEW_NAME%
    exit /b 0
)

echo Current computer name: %OLD_NAME%
echo New computer name: %NEW_NAME%

:: Rename computer
wmic computersystem where "name='%OLD_NAME%'" call rename name="%NEW_NAME%" >nul 2>&1

if not "%errorlevel%"=="0" (
    echo Failed to change computer name
    exit /b 1
)

echo.
echo Computer name changed successfully
echo Please restart Windows to apply changes

exit /b 0