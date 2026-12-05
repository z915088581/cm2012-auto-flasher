@echo off
setlocal EnableDelayedExpansion
chcp 936 >nul 2>&1
title CM201-2 刷机工具箱 v2.0
color 0A

set "ROOT=%~dp0"
set "PAY=%ROOT%payload"
set "BAK=%ROOT%backup"
set "T1=%TEMP%\cm201_out.txt"
set "T2=%TEMP%\cm201_rec.txt"
set "LOG=%ROOT%log.txt"
set "IP=192.168.3.185:5555"
set "BN=/dev/block/platform/soc/by-name"
set "REC=%BN%/recovery"
set "PARTSZ=16777216"
set "CUSTOM_REC="

if not exist "%BAK%" mkdir "%BAK%"
if not exist "%PAY%" mkdir "%PAY%"
echo ==== %DATE% %TIME% ==== >> "%LOG%"

set "ADB=%ROOT%adb.exe"
if not exist "%ADB%" set "ADB=%ROOT%tools\adb.exe"
if not exist "%ADB%" set "ADB=%ROOT%..\adb.exe"
if exist "%ROOT%config.txt" for /f "usebackq tokens=1,* delims==" %%A in ("%ROOT%config.txt") do (
  if /i "%%A"=="ADB" set "ADB=%%B"
  if /i "%%A"=="IP" set "IP=%%B"
  if /i "%%A"=="CUSTOM_REC" set "CUSTOM_REC=%%B"
)
if not exist "%ADB%" (
  set "ADB2="
  for /f "delims=" %%A in ('where adb 2^>nul') do if not defined ADB2 set "ADB2=%%A"
  if defined ADB2 set "ADB=!ADB2!"
)
if not exist "%ADB%" goto E_ADB

call :MAIN
exit /b


:MAIN
cls
echo ==================================================
echo        CM201-2 刷机工具箱  v2.0
echo ==================================================
echo   adb  : %ADB%
echo   盒子 : %IP%
echo   包   : %PAY%
echo --------------------------------------------------
echo   [1] 环境检测（连接 / root / 分区 / 备份状态）
echo   [2] 一键完整刷机  boot+logo+system，最后重启
echo   [3] 只刷 boot + logo
echo   [4] 只刷 recovery
echo   [5] 只部署 system
echo   [6] 备份全部分区 boot/logo/misc/recovery
echo   [7] 回滚 boot / logo / recovery
echo   [0] 退出
echo --------------------------------------------------
set /p "OPT=请选择: "
if "%OPT%"=="1" ( call :ENV & goto MAIN )
if "%OPT%"=="2" ( call :FULL & goto MAIN )
if "%OPT%"=="3" ( call :BOOTONLY & goto MAIN )
if "%OPT%"=="4" ( call :RECFLASH & goto MAIN )
if "%OPT%"=="5" ( call :SYSFLASH & goto MAIN )
if "%OPT%"=="6" ( call :BACKUPALL & goto MAIN )
if "%OPT%"=="7" ( call :RESTORE & goto MAIN )
if "%OPT%"=="0" exit /b
goto MAIN


:CONNECT
"%ADB%" kill-server >nul 2>&1
"%ADB%" start-server >nul 2>&1
"%ADB%" connect %IP% >nul 2>&1
"%ADB%" devices > "%T1%" 2>&1
findstr /R /C:"%IP%.*device" "%T1%" >nul
if errorlevel 1 exit /b 1
"%ADB%" shell id > "%T1%" 2>&1
findstr /C:"uid=0" "%T1%" >nul
if errorlevel 1 exit /b 2
exit /b 0


:ENV
cls
echo ===== 环境检测 =====
call :CONNECT
if errorlevel 2 goto E_ROOT
if errorlevel 1 goto E_CONN
echo   [OK] 已连接，root 权限正常
echo.
echo ---- /system 容量 ----
"%ADB%" shell df /system > "%T1%" 2>&1
type "%T1%"
echo.
echo ---- 分区映射 ----
"%ADB%" shell "ls -l %BN%" > "%T1%" 2>&1
findstr /C:"system " "%T1%"
findstr /C:" boot " "%T1%"
findstr /C:"logo " "%T1%"
findstr /C:"recovery " "%T1%"
findstr /C:"misc " "%T1%"
echo.
echo ---- 盒子内备份 ----
"%ADB%" shell "ls -l /data/bak_boot.img /data/bak_logo.img /data/bak_misc.img /data/bak_recovery.img" > "%T1%" 2>&1
type "%T1%"
echo.
pause
exit /b


:BACKUPALL
cls
echo ===== 备份全部分区 =====
call :CONNECT
if errorlevel 2 goto E_ROOT
if errorlevel 1 goto E_CONN

echo   备份 boot ...
"%ADB%" shell "dd if=%BN%/boot of=/data/bak_boot.img" > "%T1%" 2>&1
findstr /C:"records out" "%T1%" >nul
if errorlevel 1 goto E_BAK
echo   备份 logo ...
"%ADB%" shell "dd if=%BN%/logo of=/data/bak_logo.img" > "%T1%" 2>&1
findstr /C:"records out" "%T1%" >nul
if errorlevel 1 goto E_BAK
echo   备份 misc ...
"%ADB%" shell "dd if=%BN%/misc of=/data/bak_misc.img" > "%T1%" 2>&1
findstr /C:"records out" "%T1%" >nul
if errorlevel 1 goto E_BAK
echo   备份 recovery ...
"%ADB%" shell "dd if=%REC% of=/data/bak_recovery.img" > "%T1%" 2>&1
findstr /C:"records out" "%T1%" >nul
if errorlevel 1 goto E_BAK

echo   校验大小 ...
"%ADB%" shell "ls -l /data/bak_boot.img /data/bak_logo.img /data/bak_misc.img /data/bak_recovery.img" > "%T1%" 2>&1
type "%T1%"
findstr /C:"16777216" "%T1%" >nul
if errorlevel 1 goto E_BAK

echo   回传电脑 ...
"%ADB%" pull /data/bak_boot.img "%BAK%" >nul 2>&1
"%ADB%" pull /data/bak_logo.img "%BAK%" >nul 2>&1
"%ADB%" pull /data/bak_misc.img "%BAK%" >nul 2>&1
"%ADB%" pull /data/bak_recovery.img "%BAK%" >nul 2>&1
echo.
echo   [OK] 备份完成，已存到 %BAK%
echo.
pause
exit /b


:BOOTONLY
cls
echo ===== 刷写 boot + logo =====
call :PREP_BOOT
if errorlevel 1 exit /b
call :WRITE_BOOT
if errorlevel 1 exit /b
echo.
echo   [OK] boot 与 logo 已写入，system 未改动
pause
exit /b


:FULL
cls
echo ===== 一键完整刷机 =====
echo.
echo   流程：备份 → boot+logo → system → 重启
echo   中途失败会停下，不会带着半成品开机
echo.
set /p "GO=继续？输入 YES : "
if /I not "!GO!"=="YES" exit /b

call :CONNECT
if errorlevel 2 goto E_ROOT
if errorlevel 1 goto E_CONN

echo.
echo [1] 备份关键分区
"%ADB%" shell "ls -l /data/bak_boot.img" > "%T1%" 2>&1
findstr /C:"16777216" "%T1%" >nul
if not errorlevel 1 (
  echo     [跳过] 已有备份
) else (
  "%ADB%" shell "dd if=%BN%/boot of=/data/bak_boot.img" > "%T1%" 2>&1
  "%ADB%" shell "dd if=%BN%/logo of=/data/bak_logo.img" > "%T1%" 2>&1
  "%ADB%" shell "dd if=%BN%/misc of=/data/bak_misc.img" > "%T1%" 2>&1
  "%ADB%" shell "dd if=%REC% of=/data/bak_recovery.img" > "%T1%" 2>&1
  "%ADB%" shell "ls -l /data/bak_boot.img" > "%T1%" 2>&1
  findstr /C:"16777216" "%T1%" >nul
  if errorlevel 1 goto E_BAK
  echo     [OK]
)
"%ADB%" pull /data/bak_boot.img "%BAK%" >nul 2>&1

echo.
echo [2] 取出 boot.img / logo.img
call :PREP_BOOT
if errorlevel 1 exit /b

echo.
echo [3] 校验内核并写入
call :WRITE_BOOT
if errorlevel 1 exit /b

echo.
echo [4] 部署 system
call :DO_SYSTEM
if errorlevel 1 exit /b

"%ADB%" shell sync >nul 2>&1
echo.
echo ==================================================
echo   全部完成，5 秒后重启
echo   取消按 Ctrl+C
echo ==================================================
ping -n 5 127.0.0.1 >nul
"%ADB%" reboot
echo.
echo   已重启。出画面 1-2 分钟；黑屏超过 3 分钟需要短接救砖。
echo.
pause
exit /b


:PREP_BOOT
if exist "%PAY%\boot.img" (
  echo     [跳过] 本地已有 boot.img
  exit /b 0
)
set "ZIP="
if exist "%ROOT%update.zip" set "ZIP=%ROOT%update.zip"
if not defined ZIP for %%D in (D E F G H I) do (
  if not defined ZIP if exist "%%D:\update.zip" set "ZIP=%%D:\update.zip"
  if not defined ZIP if exist "%%D:\upgrade\update.zip" set "ZIP=%%D:\upgrade\update.zip"
)
if not defined ZIP (
  echo     [错误] 找不到 update.zip，也没有本地 payload\boot.img
  pause
  exit /b 1
)
echo     从包里解出 boot.img / logo.img ...
powershell -NoProfile -ExecutionPolicy Bypass -File "%ROOT%unpack.ps1" -Zip "!ZIP!" -Out "%PAY%" -Items boot.img,logo.img > "%T1%" 2>&1
if not exist "%PAY%\boot.img" (
  echo     [错误] 解包失败
  type "%T1%"
  pause
  exit /b 1
)
echo     [OK]
exit /b 0


:WRITE_BOOT
if not exist "%BAK%\bak_boot.img" "%ADB%" pull /data/bak_boot.img "%BAK%" >nul 2>&1
if not exist "%BAK%\bak_boot.img" (
  echo     [错误] 没有原机 boot 备份，无法比对内核
  pause
  exit /b 1
)
set "K1="
set "K2="
for /f "usebackq delims=" %%A in (`powershell -NoProfile -Command "$b=[IO.File]::ReadAllBytes('%BAK%\bak_boot.img');$s=[Text.Encoding]::ASCII.GetString($b);[regex]::Matches($s,'Linux-[0-9A-Za-z_.]+')|Select -First 1|%%{$_.Value}"`) do set "K1=%%A"
for /f "usebackq delims=" %%A in (`powershell -NoProfile -Command "$b=[IO.File]::ReadAllBytes('%PAY%\boot.img');$s=[Text.Encoding]::ASCII.GetString($b);[regex]::Matches($s,'Linux-[0-9A-Za-z_.]+')|Select -First 1|%%{$_.Value}"`) do set "K2=%%A"
echo     原机 : !K1!
echo     新包 : !K2!
if "!K1!"=="" (
  echo     [错误] 读不出原机内核标识
  pause
  exit /b 1
)
if not "!K1!"=="!K2!" (
  color 0C
  echo     [中止] 内核标识不一致，这个 boot.img 不是给这台机器的
  echo     没有做任何写入
  pause
  exit /b 1
)
color 0A

"%ADB%" push "%PAY%\boot.img" /data/new_boot.img > "%T1%" 2>&1
for %%F in ("%PAY%\boot.img") do set "LSZ=%%~zF"
"%ADB%" shell "wc -c < /data/new_boot.img" > "%T1%" 2>&1
set "RSZ="
for /f "tokens=1 delims= " %%A in ('type "%T1%"') do if not defined RSZ set "RSZ=%%A"
if not "!RSZ!"=="!LSZ!" (
  echo     [错误] 推送不完整 本地 !LSZ! / 盒子 !RSZ!
  pause
  exit /b 1
)
"%ADB%" shell "dd if=/data/new_boot.img of=%BN%/boot" > "%T1%" 2>&1
findstr /C:"records out" "%T1%" >nul
if errorlevel 1 goto E_WRITE

if exist "%PAY%\logo.img" (
  "%ADB%" push "%PAY%\logo.img" /data/new_logo.img >nul 2>&1
  "%ADB%" shell "dd if=/data/new_logo.img of=%BN%/logo" > "%T1%" 2>&1
  findstr /C:"records out" "%T1%" >nul
  if errorlevel 1 goto E_WRITE
)
echo     [OK] boot + logo 已写入
exit /b 0


:DO_SYSTEM
"%ADB%" shell "ls /system/bin/unzip" > "%T1%" 2>&1
findstr /C:"unzip" "%T1%" >nul
if not errorlevel 1 goto SYS_LOCAL
echo     盒子没有 unzip，走电脑推送（较慢）
call :PREP_SYS
if errorlevel 1 exit /b 1
"%ADB%" shell "mount -o remount,rw /system" > "%T1%" 2>&1
"%ADB%" push "%PAY%\system" /system
if errorlevel 1 goto E_PUSH
powershell -NoProfile -ExecutionPolicy Bypass -File "%ROOT%make_perm.ps1" -Zip "!ZIP!" -Out "%ROOT%fixperm.sh" >nul 2>&1
"%ADB%" push "%ROOT%fixperm.sh" /data/fixperm.sh >nul 2>&1
"%ADB%" shell "sh /data/fixperm.sh" >nul 2>&1
"%ADB%" shell "rm -f /data/fixperm.sh" >nul 2>&1
exit /b 0

:SYS_LOCAL
set "UPATH="
"%ADB%" shell "ls /mnt" > "%T1%" 2>&1
findstr /C:"sda" "%T1%" >nul
if not errorlevel 1 set "UPATH=/mnt/sda/sda1"
if not defined UPATH goto SYS_PUSH
"%ADB%" shell "ls -l !UPATH!/upgrade/update.zip" > "%T1%" 2>&1
findstr /C:"update.zip" "%T1%" >nul
if errorlevel 1 goto SYS_PUSH
"%ADB%" shell "mount -o remount,rw /system" > "%T1%" 2>&1
echo     盒内解压 system 目录树，几分钟，别断电 ...
"%ADB%" shell "cd / && unzip -o '!UPATH!/upgrade/update.zip' 'system/*'"
if errorlevel 1 goto E_PUSH
exit /b 0

:SYS_PUSH
echo     U 盘里没有包，改走电脑推送
call :PREP_SYS
if errorlevel 1 exit /b 1
"%ADB%" shell "mount -o remount,rw /system" > "%T1%" 2>&1
"%ADB%" push "%PAY%\system" /system
if errorlevel 1 goto E_PUSH
powershell -NoProfile -ExecutionPolicy Bypass -File "%ROOT%make_perm.ps1" -Zip "!ZIP!" -Out "%ROOT%fixperm.sh" >nul 2>&1
"%ADB%" push "%ROOT%fixperm.sh" /data/fixperm.sh >nul 2>&1
"%ADB%" shell "sh /data/fixperm.sh" >nul 2>&1
"%ADB%" shell "rm -f /data/fixperm.sh" >nul 2>&1
exit /b 0

:PREP_SYS
if exist "%PAY%\system" exit /b 0
if not defined ZIP (
  if exist "%ROOT%update.zip" set "ZIP=%ROOT%update.zip"
  if not defined ZIP for %%D in (D E F G H I) do (
    if not defined ZIP if exist "%%D:\update.zip" set "ZIP=%%D:\update.zip"
    if not defined ZIP if exist "%%D:\upgrade\update.zip" set "ZIP=%%D:\upgrade\update.zip"
  )
)
if not defined ZIP (
  echo     [错误] 找不到 update.zip
  pause
  exit /b 1
)
echo     正在解压 system 目录树，约一分钟 ...
powershell -NoProfile -ExecutionPolicy Bypass -File "%ROOT%unpack.ps1" -Zip "!ZIP!" -Out "%PAY%" -Items system > "%T1%" 2>&1
if not exist "%PAY%\system" (
  echo     [错误] 解包失败
  pause
  exit /b 1
)
exit /b 0


:SYSFLASH
cls
echo ===== 只部署 system =====
call :CONNECT
if errorlevel 2 goto E_ROOT
if errorlevel 1 goto E_CONN
set /p "GO=确认覆盖 /system？输入 YES : "
if /I not "!GO!"=="YES" exit /b
call :DO_SYSTEM
if errorlevel 1 exit /b
"%ADB%" shell sync >nul 2>&1
echo.
echo   [OK] system 已部署，可回菜单用 [2] 或手动 adb reboot 重启
pause
exit /b


:RECFLASH
cls
echo ===== 刷写 recovery =====
echo   只动 mmcblk0p3（16MB），不碰 boot / system
call :CONNECT
if errorlevel 2 goto E_ROOT
if errorlevel 1 goto E_CONN

echo.
echo [1] 备份原机 recovery
"%ADB%" shell "ls -l /data/bak_recovery.img" > "%T1%" 2>&1
findstr /C:"%PARTSZ%" "%T1%" >nul
if not errorlevel 1 (
  echo     [跳过] 已有备份
) else (
  "%ADB%" shell "dd if=%REC% of=/data/bak_recovery.img" > "%T1%" 2>&1
  findstr /C:"records out" "%T1%" >nul
  if errorlevel 1 goto E_BAK
  echo     [OK]
)
"%ADB%" pull /data/bak_recovery.img "%BAK%" >nul 2>&1

echo.
echo [2] 定位镜像
set "IMG="
if defined CUSTOM_REC if exist "!CUSTOM_REC!" set "IMG=!CUSTOM_REC!"
if not defined IMG if exist "%PAY%\recovery.img" set "IMG=%PAY%\recovery.img"
if not defined IMG (
  if not defined ZIP (
    if exist "%ROOT%update.zip" set "ZIP=%ROOT%update.zip"
    if not defined ZIP for %%D in (D E F G H I) do (
      if not defined ZIP if exist "%%D:\update.zip" set "ZIP=%%D:\update.zip"
      if not defined ZIP if exist "%%D:\upgrade\update.zip" set "ZIP=%%D:\upgrade\update.zip"
    )
  )
  if defined ZIP (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%ROOT%unpack.ps1" -Zip "!ZIP!" -Out "%PAY%" -Items recovery.img > "%T1%" 2>&1
    if exist "%PAY%\recovery.img" set "IMG=%PAY%\recovery.img"
  )
)
if not defined IMG goto E_IMG
echo     镜像 : !IMG!

echo.
echo [3] 校验镜像
powershell -NoProfile -ExecutionPolicy Bypass -File "%ROOT%rec_check.ps1" -Img "!IMG!" -Ref "%BAK%\bak_recovery.img" -PartSize %PARTSZ% > "%T2%" 2>&1
type "%T2%"
findstr /C:"OK=1" "%T2%" >nul
if errorlevel 1 goto E_CHK
findstr /C:"KERNEL_MISMATCH=1" "%T2%" >nul
if not errorlevel 1 (
  color 0C
  echo.
  echo   [警告] 内核标识与原型机 rec 不一致
  set /p "GO=仍然继续？输入 FORCE : "
  if /I not "!GO!"=="FORCE" ( echo   已取消 & pause & exit /b )
  color 0A
)
for /f "tokens=1,* delims==" %%A in ('findstr /C:"SIZE=" "%T2%"') do set "RSIZE=%%B"
for /f "tokens=1,* delims==" %%A in ('findstr /C:"MD5=" "%T2%"') do set "RMD5=%%B"
echo     [OK] !RSIZE! 字节，MD5 !RMD5!

echo.
echo [4] 写入
"%ADB%" push "!IMG!" /data/new_recovery.img > "%T1%" 2>&1
"%ADB%" shell "wc -c < /data/new_recovery.img" > "%T1%" 2>&1
set "PSZ="
for /f "tokens=1 delims= " %%A in ('type "%T1%"') do if not defined PSZ set "PSZ=%%A"
if not "!PSZ!"=="!RSIZE!" goto E_PUSH
"%ADB%" shell "dd if=/data/new_recovery.img of=%REC%" > "%T1%" 2>&1
findstr /C:"records out" "%T1%" >nul
if errorlevel 1 goto E_WRITE
"%ADB%" shell sync >nul 2>&1
echo     [OK] 已写入

echo.
echo [5] 回读校验
"%ADB%" shell "head -c %RSIZE% %REC% > /data/rb_rec.bin" > "%T1%" 2>&1
"%ADB%" shell "wc -c < /data/rb_rec.bin" > "%T1%" 2>&1
set "BSZ="
for /f "tokens=1 delims= " %%A in ('type "%T1%"') do if not defined BSZ set "BSZ=%%A"
set "BACKMD5="
if "!BSZ!"=="!RSIZE!" (
  "%ADB%" shell "md5sum /data/rb_rec.bin" > "%T1%" 2>&1
  for /f "tokens=1 delims= " %%A in ('type "%T1%"') do if not defined BACKMD5 set "BACKMD5=%%A"
)
if "!BACKMD5!"=="" (
  echo     [跳过] 盒子缺 head 或 md5sum，回读校验未执行
) else (
  if "!BACKMD5:~31,1!"=="" (
    echo     [跳过] 取到的不是 md5 值
  ) else (
    if /I "!BACKMD5!"=="!RMD5!" (
      echo     [OK] 回读一致
    ) else (
      color 0C
      echo     [警告] 回读 MD5 不一致，建议立即回滚
      pause
    )
  )
)
"%ADB%" shell "rm -f /data/rb_rec.bin /data/new_recovery.img" >nul 2>&1
echo.
echo   验证：  adb reboot recovery
echo   回滚：  菜单 [7]
echo.
pause
exit /b


:RESTORE
cls
echo ===== 回滚 =====
call :CONNECT
if errorlevel 2 goto E_ROOT
if errorlevel 1 goto E_CONN
echo   将用 /data 下的备份覆盖 boot / logo / recovery
set /p "GO=确认？输入 YES : "
if /I not "!GO!"=="YES" exit /b

"%ADB%" shell "dd if=/data/bak_boot.img of=%BN%/boot" > "%T1%" 2>&1
findstr /C:"records out" "%T1%" >nul
if errorlevel 1 goto E_WRITE
"%ADB%" shell "dd if=/data/bak_logo.img of=%BN%/logo" > "%T1%" 2>&1
"%ADB%" shell "dd if=/data/bak_recovery.img of=%REC%" > "%T1%" 2>&1
"%ADB%" shell sync >nul 2>&1
echo.
echo   [OK] 已回滚，重启生效
pause
exit /b


:E_ADB
color 0C
echo   [错误] 找不到 adb.exe
echo   把 adb.exe 放到本目录，或写进 config.txt 的 ADB=
pause
exit /b 1

:E_CONN
color 0C
echo   [失败] 连不上 %IP%
echo   检查：盒子开机 / 同一局域网 / USB 调试已开
pause
exit /b 1

:E_ROOT
color 0C
echo   [失败] 盒子 shell 不是 root
pause
exit /b 1

:E_BAK
color 0C
echo   [失败] 备份没有成功，已停止
type "%T1%"
pause
exit /b 1

:E_PUSH
color 0C
echo   [失败] 推送不完整或被中断
type "%T1%"
pause
exit /b 1

:E_WRITE
color 0C
echo   [失败] 写入报错，立即停止
type "%T1%"
pause
exit /b 1

:E_IMG
color 0C
echo   [错误] 找不到 recovery.img
echo   放到 payload\recovery.img，或 config.txt 里写 CUSTOM_REC=
pause
exit /b 1

:E_CHK
color 0C
echo   [失败] 镜像校验未通过，未做任何写入
type "%T2%"
pause
exit /b 1
