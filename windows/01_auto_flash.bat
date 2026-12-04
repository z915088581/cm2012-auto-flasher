@echo off
setlocal EnableDelayedExpansion
chcp 936 >nul 2>&1
title CM201-2 全自动刷机（双击即用）
color 0A

set "ROOT=%~dp0"
set "PAY=%ROOT%payload"
set "BAK=%ROOT%backup"
set "T1=%TEMP%\cm201_out.txt"
set "LOG=%ROOT%log.txt"
set "IP=192.168.3.185:5555"
set "BN=/dev/block/platform/soc/by-name"

if not exist "%BAK%" mkdir "%BAK%"
if not exist "%PAY%" mkdir "%PAY%"

echo ==== %DATE% %TIME% ==== >> "%LOG%"

rem ---------- 找 adb ----------
set "ADB=%ROOT%adb.exe"
if not exist "%ADB%" set "ADB=%ROOT%tools\adb.exe"
if not exist "%ADB%" set "ADB=%ROOT%..\adb.exe"
if exist "%ROOT%config.txt" for /f "usebackq tokens=1,* delims==" %%A in ("%ROOT%config.txt") do (
  if /i "%%A"=="ADB" set "ADB=%%B"
  if /i "%%A"=="IP" set "IP=%%B"
)
if not exist "%ADB%" (
  set "ADB2="
  for /f "delims=" %%A in ('where adb 2^>nul') do if not defined ADB2 set "ADB2=%%A"
  if defined ADB2 set "ADB=!ADB2!"
)
if not exist "%ADB%" goto E_ADB

rem ---------- 找 update.zip ----------
set "ZIP="
if exist "%ROOT%update.zip" set "ZIP=%ROOT%update.zip"
if not defined ZIP for %%D in (D E F G H I) do (
  if not defined ZIP if exist "%%D:\update.zip" set "ZIP=%%D:\update.zip"
  if not defined ZIP if exist "%%D:\upgrade\update.zip" set "ZIP=%%D:\upgrade\update.zip"
)
if not defined ZIP goto E_ZIP

cls
echo ==================================================
echo         CM201-2 全自动刷机
echo ==================================================
echo   adb  : !ADB!
echo   包   : !ZIP!
echo   盒子 : %IP%
echo --------------------------------------------------
echo   流程：连接 → 备份 → 校验内核 → 写 boot → 部署 system → 重启
echo.
echo   10 秒后自动开始，要取消就现在按 Ctrl+C
echo ==================================================
ping -n 10 127.0.0.1 >nul

rem ---------- 1 连接 ----------
echo.
echo [1/6] 连接盒子 ...
"%ADB%" kill-server >nul 2>&1
"%ADB%" start-server >nul 2>&1
"%ADB%" connect %IP% >nul 2>&1
"%ADB%" devices > "%T1%" 2>&1
findstr /R /C:"%IP%.*device" "%T1%" >nul
if errorlevel 1 goto E_CONN
echo       [OK]

"%ADB%" shell id > "%T1%" 2>&1
findstr /C:"uid=0" "%T1%" >nul
if errorlevel 1 goto E_ROOT
echo       [OK] root

rem ---------- 2 备份 ----------
echo.
echo [2/6] 备份 boot / logo / misc ...
"%ADB%" shell "ls -l /data/bak_boot.img" > "%T1%" 2>&1
findstr /C:"16777216" "%T1%" >nul
if not errorlevel 1 (
  echo       [跳过] 已经有备份
) else (
  "%ADB%" shell "dd if=%BN%/boot of=/data/bak_boot.img" > "%T1%" 2>&1
  findstr /C:"records out" "%T1%" >nul
  if errorlevel 1 goto E_BAK
  "%ADB%" shell "dd if=%BN%/logo of=/data/bak_logo.img" > "%T1%" 2>&1
  "%ADB%" shell "dd if=%BN%/misc of=/data/bak_misc.img" > "%T1%" 2>&1
  "%ADB%" shell "ls -l /data/bak_boot.img" > "%T1%" 2>&1
  findstr /C:"16777216" "%T1%" >nul
  if errorlevel 1 goto E_BAK
  echo       [OK]
)
"%ADB%" pull /data/bak_boot.img "%BAK%" >nul 2>&1

rem ---------- 3 解包 ----------
echo.
echo [3/6] 从包里取出 boot.img / logo.img ...
if exist "%PAY%\boot.img" (
  echo       [跳过] 已存在
) else (
  powershell -NoProfile -ExecutionPolicy Bypass -File "%ROOT%unpack.ps1" -Zip "!ZIP!" -Out "%PAY%" -Items boot.img,logo.img > "%T1%" 2>&1
)
if not exist "%PAY%\boot.img" goto E_UNPACK
echo       [OK]

rem ---------- 4 校验内核 ----------
echo.
echo [4/6] 比对内核标识 ...
if not exist "%BAK%\bak_boot.img" "%ADB%" pull /data/bak_boot.img "%BAK%" >nul 2>&1
set "K1="
set "K2="
for /f "usebackq delims=" %%A in (`powershell -NoProfile -Command "$b=[IO.File]::ReadAllBytes('%BAK%\bak_boot.img');$s=[Text.Encoding]::ASCII.GetString($b);[regex]::Matches($s,'Linux-[0-9A-Za-z_.]+')|Select -First 1|%%{$_.Value}"`) do set "K1=%%A"
for /f "usebackq delims=" %%A in (`powershell -NoProfile -Command "$b=[IO.File]::ReadAllBytes('%PAY%\boot.img');$s=[Text.Encoding]::ASCII.GetString($b);[regex]::Matches($s,'Linux-[0-9A-Za-z_.]+')|Select -First 1|%%{$_.Value}"`) do set "K2=%%A"
echo       原机 : !K1!
echo       新包 : !K2!
if "!K1!"=="" goto E_KERNEL
if not "!K1!"=="!K2!" goto E_MISMATCH
echo       [OK]

rem ---------- 5 写 boot ----------
echo.
echo [5/6] 写入 boot 与 logo ...
"%ADB%" push "%PAY%\boot.img" /data/new_boot.img > "%T1%" 2>&1
for %%F in ("%PAY%\boot.img") do set "LSZ=%%~zF"
"%ADB%" shell "wc -c < /data/new_boot.img" > "%T1%" 2>&1
set "RSZ="
for /f "tokens=1 delims= " %%A in ('type "%T1%"') do if not defined RSZ set "RSZ=%%A"
if not "!RSZ!"=="!LSZ!" goto E_PUSH

"%ADB%" shell "dd if=/data/new_boot.img of=%BN%/boot" > "%T1%" 2>&1
findstr /C:"records out" "%T1%" >nul
if errorlevel 1 goto E_WRITE

if exist "%PAY%\logo.img" (
  "%ADB%" push "%PAY%\logo.img" /data/new_logo.img >nul 2>&1
  "%ADB%" shell "dd if=/data/new_logo.img of=%BN%/logo" > "%T1%" 2>&1
  findstr /C:"records out" "%T1%" >nul
  if errorlevel 1 goto E_WRITE
)
echo       [OK]

rem ---------- 6 部署 system ----------
echo.
echo [6/6] 部署 system ...
"%ADB%" shell "ls /system/bin/unzip" > "%T1%" 2>&1
findstr /C:"unzip" "%T1%" >nul
if not errorlevel 1 goto SYS_LOCAL

echo       盒子没有 unzip，走电脑推送（比较慢，别关窗口）
if not exist "%PAY%\system" (
  echo       正在解压 system 目录树 ...
  powershell -NoProfile -ExecutionPolicy Bypass -File "%ROOT%unpack.ps1" -Zip "!ZIP!" -Out "%PAY%" -Items system > "%T1%" 2>&1
)
if not exist "%PAY%\system" goto E_UNPACK
"%ADB%" shell "mount -o remount,rw /system" > "%T1%" 2>&1
"%ADB%" push "%PAY%\system" /system
if errorlevel 1 goto E_PUSH
powershell -NoProfile -ExecutionPolicy Bypass -File "%ROOT%make_perm.ps1" -Zip "!ZIP!" -Out "%ROOT%fixperm.sh" >nul 2>&1
"%ADB%" push "%ROOT%fixperm.sh" /data/fixperm.sh >nul 2>&1
"%ADB%" shell "sh /data/fixperm.sh" >nul 2>&1
"%ADB%" shell "rm -f /data/fixperm.sh" >nul 2>&1
goto SYS_DONE

:SYS_LOCAL
echo       盒子里有 unzip，直接读 U 盘解压（权限自动保留）
set "UPATH="
"%ADB%" shell "ls /mnt" > "%T1%" 2>&1
findstr /C:"sda" "%T1%" >nul
if not errorlevel 1 set "UPATH=/mnt/sda/sda1"
if not defined UPATH goto SYS_FALLBACK

"%ADB%" shell "ls -l !UPATH!/upgrade/update.zip" > "%T1%" 2>&1
findstr /C:"update.zip" "%T1%" >nul
if errorlevel 1 goto SYS_FALLBACK

"%ADB%" shell "mount -o remount,rw /system" > "%T1%" 2>&1
echo       开始解压，几分钟，别断电 ...
"%ADB%" shell "cd / && unzip -o '!UPATH!/upgrade/update.zip' 'system/*'"
goto SYS_DONE

:SYS_FALLBACK
echo       U 盘没找到包，改走电脑推送
if not exist "%PAY%\system" (
  powershell -NoProfile -ExecutionPolicy Bypass -File "%ROOT%unpack.ps1" -Zip "!ZIP!" -Out "%PAY%" -Items system > "%T1%" 2>&1
)
if not exist "%PAY%\system" goto E_UNPACK
"%ADB%" shell "mount -o remount,rw /system" > "%T1%" 2>&1
"%ADB%" push "%PAY%\system" /system
if errorlevel 1 goto E_PUSH
powershell -NoProfile -ExecutionPolicy Bypass -File "%ROOT%make_perm.ps1" -Zip "!ZIP!" -Out "%ROOT%fixperm.sh" >nul 2>&1
"%ADB%" push "%ROOT%fixperm.sh" /data/fixperm.sh >nul 2>&1
"%ADB%" shell "sh /data/fixperm.sh" >nul 2>&1
"%ADB%" shell "rm -f /data/fixperm.sh" >nul 2>&1

:SYS_DONE
"%ADB%" shell sync >nul 2>&1
echo       [OK]

echo.
echo ==================================================
echo   全部写完，5 秒后重启盒子
echo   要取消按 Ctrl+C，之后可以手动 adb reboot
echo ==================================================
ping -n 5 127.0.0.1 >nul
"%ADB%" reboot
echo.
echo   已重启。屏幕出画面大约 1 到 2 分钟。
echo   如果黑屏超过 3 分钟，说明 boot 不匹配，需要短接救砖。
echo.
pause
exit /b


:E_ADB
color 0C
echo   [错误] 找不到 adb.exe
echo   把 adb.exe 放到本目录，或用记事本改本文件里的 ADB 路径
pause
exit /b 1

:E_ZIP
color 0C
echo   [错误] 找不到 update.zip
echo   会自动搜 D 到 I 盘的 update.zip 和 upgrade\update.zip
echo   都没找到的话，把 update.zip 拷到本工具目录
pause
exit /b 1

:E_CONN
color 0C
echo   [失败] 连不上 %IP%
echo   检查：盒子已开机 / 同一局域网 / USB 调试已开
pause
exit /b 1

:E_ROOT
color 0C
echo   [失败] 盒子 shell 不是 root
pause
exit /b 1

:E_BAK
color 0C
echo   [失败] 备份没成功，已停止，没做任何写入
type "%T1%"
pause
exit /b 1

:E_UNPACK
color 0C
echo   [失败] 从 zip 里解不出文件
echo   确认 update.zip 里有 boot.img / system 目录
type "%T1%"
pause
exit /b 1

:E_KERNEL
color 0C
echo   [失败] 读不出内核标识，已停止
pause
exit /b 1

:E_MISMATCH
color 0C
echo   [中止] 内核标识不一致，这个 boot.img 不是给这台机器的
echo   已停止，没有做任何写入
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
echo   可用 一键刷机工具.bat 的 [6] 回滚
pause
exit /b 1
