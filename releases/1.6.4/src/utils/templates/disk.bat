
@echo off
setlocal EnableExtensions EnableDelayedExpansion

:: ==================================================
:: 1. Initialize
:: ==================================================

set "TEMP_VBS=%TEMP%\diskinfo_%RANDOM%_%RANDOM%.vbs"
set "TEMP_INFO=%TEMP%\diskinfo_%RANDOM%_%RANDOM%.txt"

set "TEMP_CD_DP=%TEMP%\cd_%RANDOM%_%RANDOM%.txt"
set "TEMP_CD_LOG=%TEMP%\cd_%RANDOM%_%RANDOM%.log"

set "TEMP_DP=%TEMP%\diskpart_%RANDOM%_%RANDOM%.txt"
set "TEMP_LOG=%TEMP%\diskpart_%RANDOM%_%RANDOM%.log"

set "TARGET_DISK="
set "CD_OLD_LETTER="
set "CD_NEW_LETTER="
set "DISK_LETTER="
set "DRIVE_LETTER="
set "VBS_LINE="

:: ==================================================
:: 2. Check administrator privileges
:: ==================================================

fltmc >nul 2>&1
if errorlevel 1 (
    echo ERROR: Administrator privileges required.
    goto :fail
)

:: ==================================================
:: 3. Extract embedded VBScript
:: ==================================================

for /f "tokens=1 delims=:" %%A in (
    'findstr /n /x "#VBScript" "%~f0"'
) do (
    set "VBS_LINE=%%A"
)

if not defined VBS_LINE (
    echo ERROR: Embedded VBScript not found.
    goto :fail
)

more +!VBS_LINE! "%~f0" > "%TEMP_VBS%"

if not exist "%TEMP_VBS%" (
    echo ERROR: Cannot extract VBScript.
    goto :fail
)

:: ==================================================
:: 4. Detect target disk and drive letters
:: ==================================================

echo.
echo [1/5] Detecting target disk and drive letters...

cscript //nologo "%TEMP_VBS%" prepare > "%TEMP_INFO%" 2>&1

if errorlevel 1 (
    type "%TEMP_INFO%"
    goto :fail
)

for /f "usebackq tokens=1,2 delims==" %%A in ("%TEMP_INFO%") do (
    if /i "%%A"=="DISK" set "TARGET_DISK=%%B"
    if /i "%%A"=="CD_OLD" set "CD_OLD_LETTER=%%B"
    if /i "%%A"=="CD_NEW" set "CD_NEW_LETTER=%%B"
)

if not defined TARGET_DISK (
    echo ERROR: Cannot determine target disk.
    goto :fail
)

if not defined CD_OLD_LETTER (
    echo ERROR: Cannot determine current CD-ROM drive letter.
    goto :fail
)

if not defined CD_NEW_LETTER (
    echo ERROR: Cannot determine available CD-ROM drive letter.
    goto :fail
)

:: The new disk uses the CD-ROM's original drive letter.
set "DISK_LETTER=!CD_OLD_LETTER!"

echo Target disk: !TARGET_DISK!
echo Current CD-ROM: !CD_OLD_LETTER!:
echo New CD-ROM: !CD_NEW_LETTER!:
echo New disk: !DISK_LETTER!:

:: ==================================================
:: 5. Move CD-ROM drive to next available letter
:: ==================================================

echo.
echo [2/5] Changing CD-ROM drive letter...

(
    echo select volume=!CD_OLD_LETTER!
    echo remove letter=!CD_OLD_LETTER!
    echo assign letter=!CD_NEW_LETTER!
    echo exit
) > "%TEMP_CD_DP%"

diskpart /s "%TEMP_CD_DP%" > "%TEMP_CD_LOG%" 2>&1

if errorlevel 1 (
    type "%TEMP_CD_LOG%"
    goto :fail
)

:: Verify CD-ROM drive letter change

cscript //nologo "%TEMP_VBS%" verifycd !CD_NEW_LETTER! > "%TEMP_INFO%" 2>&1

if errorlevel 1 (
    type "%TEMP_CD_LOG%"
    type "%TEMP_INFO%"
    goto :fail
)

echo CD-ROM drive successfully moved to !CD_NEW_LETTER!:

:: ==================================================
:: 6. Generate DiskPart initialization script
:: ==================================================

echo.
echo [3/5] Generating disk initialization script...

(
    echo select disk !TARGET_DISK!
    echo convert gpt
    echo create partition primary
    echo format fs=ntfs quick
    echo assign letter=!DISK_LETTER!
    echo exit
) > "%TEMP_DP%"

:: ==================================================
:: 7. Execute DiskPart
:: ==================================================

echo.
echo [4/5] Initializing disk...

diskpart /s "%TEMP_DP%" > "%TEMP_LOG%" 2>&1

if errorlevel 1 (
    type "%TEMP_LOG%"
    goto :fail
)

:: ==================================================
:: 8. Verify disk and volume
:: ==================================================

echo.
echo [5/5] Verifying disk...

cscript //nologo "%TEMP_VBS%" verify !TARGET_DISK! !DISK_LETTER! > "%TEMP_INFO%" 2>&1

if errorlevel 1 (
    type "%TEMP_LOG%"
    type "%TEMP_INFO%"
    goto :fail
)

for /f "usebackq tokens=1,2 delims==" %%A in ("%TEMP_INFO%") do (
    if /i "%%A"=="DRIVE" set "DRIVE_LETTER=%%B"
)

if /i not "!DRIVE_LETTER!"=="!DISK_LETTER!:" (
    echo ERROR: Unexpected drive letter.
    goto :fail
)

:: ==================================================
:: 9. Cleanup
:: ==================================================

call :cleanup

echo.
echo ==========================================
echo Disk initialization completed successfully.
echo ==========================================
echo Disk: !TARGET_DISK!
echo New disk: !DRIVE_LETTER!
echo CD-ROM: !CD_NEW_LETTER!:
echo.

exit /b 0

:: ==================================================
:: Failure handler
:: ==================================================

:fail
call :cleanup

echo.
echo ==========================================
echo Disk initialization failed.
echo ==========================================
echo.

exit /b 1

:: ==================================================
:: Cleanup function
:: ==================================================

:cleanup
del /q "%TEMP_VBS%" "%TEMP_INFO%" "%TEMP_CD_DP%" "%TEMP_CD_LOG%" "%TEMP_DP%" "%TEMP_LOG%" >nul 2>&1
exit /b


#VBScript

Option Explicit

Dim svc, args, action

Dim systemDrive, systemParts, part
Dim systemDisk, systemCount

Dim disks, disk
Dim targetDisk, targetCount

Dim diskNumber
Dim partitions, logicalDisks
Dim logicalDisk, driveLetter, expectedLetter

Dim retryCount

Dim cdDrives, cdDrive
Dim cdOldLetter, cdNewLetter, cdCount

Dim usedLetters, logicals, logical
Dim volumes, volume

Dim candidate, i

' ==================================================
' Initialize
' ==================================================

Set args = WScript.Arguments

If args.Count < 1 Then
    WScript.Quit 1
End If

action = LCase(args(0))

Set svc = GetObject("winmgmts:\\.\root\cimv2")


' ==================================================
' ACTION: PREPARE
' Detect system disk, target disk and drive letters
' ==================================================

If action = "prepare" Then

    ' Get system drive

    systemDrive = CreateObject("WScript.Shell").ExpandEnvironmentStrings("%SystemDrive%")

    Set systemParts = svc.ExecQuery( _
        "ASSOCIATORS OF {Win32_LogicalDisk.DeviceID='" & systemDrive & "'} " & _
        "WHERE AssocClass=Win32_LogicalDiskToPartition")

    systemCount = 0
    systemDisk = -1

    For Each part In systemParts
        systemCount = systemCount + 1
        systemDisk = part.DiskIndex
    Next

    If systemCount <> 1 Then
        WScript.Echo "ERROR=Cannot determine system disk"
        WScript.Quit 1
    End If


    ' Find exactly one unpartitioned non-system disk

    Set disks = svc.ExecQuery( _
        "SELECT Index,Partitions,Size FROM Win32_DiskDrive " & _
        "WHERE Partitions=0 AND Size>0")

    targetCount = 0
    targetDisk = -1

    For Each disk In disks

        If disk.Index <> systemDisk Then
            targetCount = targetCount + 1
            targetDisk = disk.Index
        End If

    Next

    If targetCount <> 1 Then
        WScript.Echo "ERROR=Expected exactly one unpartitioned data disk"
        WScript.Quit 1
    End If


    ' Detect current CD-ROM drive letter dynamically

    Set cdDrives = svc.ExecQuery( _
        "SELECT * FROM Win32_CDROMDrive")

    cdCount = 0
    cdOldLetter = ""

    For Each cdDrive In cdDrives

        If Not IsNull(cdDrive.Drive) Then

            If Trim(CStr(cdDrive.Drive)) <> "" Then

                cdCount = cdCount + 1
                cdOldLetter = UCase(Trim(CStr(cdDrive.Drive)))

            End If

        End If

    Next

    If cdCount <> 1 Then
        WScript.Echo "ERROR=Expected exactly one assigned CD-ROM drive"
        WScript.Quit 1
    End If

    If Len(cdOldLetter) <> 2 Or Right(cdOldLetter, 1) <> ":" Then
        WScript.Echo "ERROR=Invalid CD-ROM drive letter"
        WScript.Quit 1
    End If


    ' Collect all occupied drive letters

    Set usedLetters = CreateObject("Scripting.Dictionary")
    usedLetters.CompareMode = 1

    Set logicals = svc.ExecQuery( _
        "SELECT DeviceID FROM Win32_LogicalDisk")

    For Each logical In logicals

        If Not IsNull(logical.DeviceID) Then
            usedLetters(UCase(logical.DeviceID)) = True
        End If

    Next


    ' Also check all mounted volumes

    Set volumes = svc.ExecQuery( _
        "SELECT DriveLetter FROM Win32_Volume")

    For Each volume In volumes

        If Not IsNull(volume.DriveLetter) Then

            If volume.DriveLetter <> "" Then
                usedLetters(UCase(volume.DriveLetter)) = True
            End If

        End If

    Next


    ' Find next available letter starting from E:

    cdNewLetter = ""

    For i = Asc("E") To Asc("Z")

        candidate = Chr(i) & ":"

        If Not usedLetters.Exists(candidate) Then

            cdNewLetter = Chr(i)
            Exit For

        End If

    Next

    If cdNewLetter = "" Then
        WScript.Echo "ERROR=No available drive letter for CD-ROM"
        WScript.Quit 1
    End If


    ' Output preparation information

    WScript.Echo "DISK=" & targetDisk
    WScript.Echo "CD_OLD=" & Left(cdOldLetter, 1)
    WScript.Echo "CD_NEW=" & cdNewLetter

    WScript.Quit 0


' ==================================================
' ACTION: VERIFYCD
' Verify CD-ROM drive letter change
' ==================================================

ElseIf action = "verifycd" Then

    If args.Count < 2 Then
        WScript.Quit 1
    End If

    cdNewLetter = UCase(args(1)) & ":"

    For retryCount = 1 To 30

        Set cdDrives = svc.ExecQuery( _
            "SELECT * FROM Win32_CDROMDrive WHERE Drive='" & cdNewLetter & "'")

        If cdDrives.Count = 1 Then
            WScript.Echo "CD_NEW=" & cdNewLetter
            WScript.Quit 0
        End If

        WScript.Sleep 1000

    Next

    WScript.Echo "ERROR=CD-ROM drive letter change verification failed"
    WScript.Quit 1


' ==================================================
' ACTION: VERIFY
' Verify initialized disk and NTFS volume
' ==================================================

ElseIf action = "verify" Then

    If args.Count < 3 Then
        WScript.Quit 1
    End If

    diskNumber = CInt(args(1))
    expectedLetter = UCase(args(2)) & ":"

    ' Wait for partition and volume recognition

    For retryCount = 1 To 30

        Set partitions = svc.ExecQuery( _
            "SELECT * FROM Win32_DiskPartition WHERE DiskIndex=" & diskNumber)

        If partitions.Count = 1 Then
            Exit For
        End If

        WScript.Sleep 1000

    Next

    If partitions.Count <> 1 Then
        WScript.Echo "ERROR=Partition verification failed"
        WScript.Quit 1
    End If


    ' Get associated logical disk

    Set logicalDisks = svc.ExecQuery( _
        "ASSOCIATORS OF {" & GetPartPath(partitions) & "} " & _
        "WHERE AssocClass=Win32_LogicalDiskToPartition")

    If logicalDisks.Count <> 1 Then
        WScript.Echo "ERROR=Drive letter verification failed"
        WScript.Quit 1
    End If


    For Each logicalDisk In logicalDisks

        driveLetter = UCase(logicalDisk.DeviceID)

        If driveLetter <> expectedLetter Then
            WScript.Echo "ERROR=Unexpected drive letter"
            WScript.Quit 1
        End If

        If IsNull(logicalDisk.FileSystem) Then
            WScript.Echo "ERROR=File system verification failed"
            WScript.Quit 1
        End If

        If UCase(logicalDisk.FileSystem) <> "NTFS" Then
            WScript.Echo "ERROR=NTFS verification failed"
            WScript.Quit 1
        End If

        If IsNull(logicalDisk.Size) Then
            WScript.Echo "ERROR=Volume size verification failed"
            WScript.Quit 1
        End If

        If CDbl(logicalDisk.Size) <= 0 Then
            WScript.Echo "ERROR=Volume size verification failed"
            WScript.Quit 1
        End If

    Next

    WScript.Echo "DRIVE=" & driveLetter
    WScript.Quit 0


Else

    WScript.Echo "ERROR=Unknown action"
    WScript.Quit 1

End If


' ==================================================
' Helper function
' ==================================================

Function GetPartPath(collection)

    Dim item

    For Each item In collection

        GetPartPath = item.Path_.RelPath
        Exit Function

    Next

    GetPartPath = ""

End Function
