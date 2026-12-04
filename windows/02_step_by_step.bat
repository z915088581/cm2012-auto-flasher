@echo off
setlocal EnableDelayedExpansion
chcp 936 >nul 2>&1
title CM201-2 一键刷机工具 v1.0
color 0E

set "ROOT=%~dp0"
set "PAY=%ROOT%payload"
set "BAK=%ROOT%backup"
set "LOG=%ROOT%log.txt"
set "T1=%TEMP%\cm201_out.txt"
set "IP=192.168.3.185:5555"
set "BN=/dev/block/platform/soc/by-name"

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
if not exist "%ADB%" (
  color 0C
  echo.
  echo   [错误] 找不到 adb.exe
  echo.
  echo   请把 adb.exe 放进本工具目录，或用记事本编辑本文件
  echo   顶部的 ADB 路径，改成你自己的 adb 位置。
  echo.
  pause
  exit /b 1
)
if not exist "%BAK%" mkdir "%BAK%"
if not exist "%PAY%" mkdir "%PAY%"

echo ==== %DATE% %TIME% ==== >> "%LOG%"
call :MAIN
exit /b


:MAIN
cls
echo ==================================================
echo          CM201-2 一键刷机工具  v1.0
echo ==================================================
echo   adb  : %ADB%
echo   盒子 : %IP%
echo   包   : %PAY%
echo --------------------------------------------------
echo   [1] 环境检测（连接 / root / 分区 / 空间）
echo   [2] 备份  boot + logo + misc（并回传到电脑）
echo   [3] 校验内核后写入 boot.img + logo.img
echo   [4] 部署 system 目录树（自动选模式）
echo   [5] 重启盒子
echo   [6] 用备份回滚 boot + logo
echo   [0] 退出
echo --------------------------------------------------
set /p "OPT=请选择: "
if "%OPT%"=="1" ( call :ENV   & goto MAIN )
if "%OPT%"=="2" ( call :BACKUP & goto MAIN )
if "%OPT%"=="3" ( call :WRITEBOOT & goto MAIN )
if "%OPT%"=="4" ( call :DEPLOY & goto MAIN )
if "%OPT%"=="5" ( call :REBOOT & goto MAIN )
if "%OPT%"=="6" ( call :RESTORE & goto MAIN )
if "%OPT%"=="0" exit /b
goto MAIN


:CONN
"%ADB%" kill-server >nul 2>&1
"%ADB%" start-server >nul 2>&1
"%ADB%" connect %IP% >nul 2>&1
"%ADB%" devices > "%T1%" 2>&1
findstr /R /C:"%IP%.*device" "%T1%" >nul
if errorlevel 1 exit /b 1
exit /b 0


:ENV
cls
echo ===== 环境检测 =====
call :CONN
if errorlevel 1 (
  echo.
  echo   [失败] 连不上 %IP%
  echo   检查三点：盒子已开机 / 和电脑同一局域网 / USB调试已开
  echo.
  pause
  exit /b
)

"%ADB%" shell id > "%T1%" 2>&1
findstr /C:"uid=0" "%T1%" >nul
if errorlevel 1 (
  echo   [警告] 当前 shell 不是 root，写分区会失败
) else (
  echo   [OK] root 权限已确认
)

echo.
echo ---- /system 容量 ----
"%ADB%" shell df /system > "%T1%" 2>&1
type "%T1%"

echo.
echo ---- 关键分区映射 ----
"%ADB%" shell "ls -l %BN%" > "%T1%" 2>&1
findstr /C:"system " "%T1%"
findstr /C:"boot " "%T1%"
findstr /C:"logo " "%T1%"
findstr /C:"recovery " "%T1%"

echo.
echo ---- 盒子内备份文件 ----
"%ADB%" shell "ls -l /data/bak_boot.img /data/bak_logo.img /data/bak_misc.img" > "%T1%" 2>&1
type "%T1%"
echo.
pause
exit /b


:BACKUP
cls
echo ===== 备份 boot / logo / misc =====
call :CONN
if errorlevel 1 ( echo. & echo   [失败] 连接失败 & pause & exit /b )

echo   备份 boot ...
"%ADB%" shell "dd if=%BN%/boot of=/data/bak_boot.img" > "%T1%" 2>&1
findstr /C:"records out" "%T1%" >nul
if errorlevel 1 goto BKFAIL

echo   备份 logo ...
"%ADB%" shell "dd if=%BN%/logo of=/data/bak_logo.img" > "%T1%" 2>&1
findstr /C:"records out" "%T1%" >nul
if errorlevel 1 goto BKFAIL

echo   备份 misc ...
"%ADB%" shell "dd if=%BN%/misc of=/data/bak_misc.img" > "%T1%" 2>&1
findstr /C:"records out" "%T1%" >nul
if errorlevel 1 goto BKFAIL

echo   校验大小 ...
"%ADB%" shell "ls -l /data/bak_boot.img /data/bak_logo.img /data/bak_misc.img" > "%T1%" 2>&1
type "%T1%"
findstr /C:"16777216" "%T1%" >nul
if errorlevel 1 goto BKFAIL
findstr /C:"8388608" "%T1%" >nul
if errorlevel 1 goto BKFAIL
findstr /C:"2097152" "%T1%" >nul
if errorlevel 1 goto BKFAIL

echo   回传到电脑 ...
"%ADB%" pull /data/bak_boot.img "%BAK%" >nul 2>&1
"%ADB%" pull /data/bak_logo.img "%BAK%" >nul 2>&1
"%ADB%" pull /data/bak_misc.img "%BAK%" >nul 2>&1
echo.
echo   [OK] 备份完成，已存到 %BAK%
echo.
pause
exit /b

:BKFAIL
echo.
echo   [失败] 备份没成功，别往下走。
type "%T1%"
pause
exit /b


:WRITEBOOT
cls
echo ===== 写入 boot.img + logo.img =====
if not exist "%PAY%\boot.img" (
  echo.
  echo   [错误] 缺少 %PAY%\boot.img
  echo   请把 update.zip 里的 boot.img、logo.img 解压到 payload 目录
  pause
  exit /b
)
call :CONN
if errorlevel 1 ( echo. & echo   [失败] 连接失败 & pause & exit /b )

if not exist "%BAK%\bak_boot.img" (
  echo   取回原机 boot 用于比对 ...
  "%ADB%" pull /data/bak_boot.img "%BAK%" >nul 2>&1
)
if not exist "%BAK%\bak_boot.img" (
  echo   [错误] 没有原机 boot 备份，先执行菜单 [2]
  pause
  exit /b
)

echo   提取内核标识比对 ...
set "K1="
set "K2="
for /f "usebackq delims=" %%A in (`powershell -NoProfile -Command "$b=[IO.File]::ReadAllBytes('%BAK%\bak_boot.img');$s=[Text.Encoding]::ASCII.GetString($b);[regex]::Matches($s,'Linux-[0-9A-Za-z_.]+')|Select -First 1|%%{$_.Value}"`) do set "K1=%%A"
for /f "usebackq delims=" %%A in (`powershell -NoProfile -Command "$b=[IO.File]::ReadAllBytes('%PAY%\boot.img');$s=[Text.Encoding]::ASCII.GetString($b);[regex]::Matches($s,'Linux-[0-9A-Za-z_.]+')|Select -First 1|%%{$_.Value}"`) do set "K2=%%A"

echo.
echo      原机 : !K1!
echo      新包 : !K2!
echo.
if "!K1!"=="" (
  echo   [错误] 读不出原机内核标识，脚本停止
  pause
  exit /b
)
if not "!K1!"=="!K2!" (
  color 0C
  echo   [中止] 内核标识不一致！
  echo   这个 boot.img 不是给这台机器的，写入会黑屏。
  echo   当前没有做任何写入。
  pause
  exit /b
)
echo   [OK] 内核匹配，可以写

echo.
echo   推送 boot.img ...
"%ADB%" push "%PAY%\boot.img" /data/new_boot.img > "%T1%" 2>&1
for %%F in ("%PAY%\boot.img") do set "LSZ=%%~zF"
"%ADB%" shell "wc -c < /data/new_boot.img" > "%T1%" 2>&1
set "RSZ="
for /f "tokens=1 delims= " %%A in ('type "%T1%"') do if not defined RSZ set "RSZ=%%A"
if not "!RSZ!"=="!LSZ!" (
  echo   [错误] 推送不完整 本地 !LSZ! / 盒子 !RSZ!
  pause
  exit /b
)
echo   [OK] 推送完整 !LSZ! 字节

echo   写入 boot 分区 ...
"%ADB%" shell "dd if=/data/new_boot.img of=%BN%/boot" > "%T1%" 2>&1
findstr /C:"records out" "%T1%" >nul
if errorlevel 1 goto WFAIL

if exist "%PAY%\logo.img" (
  echo   写入 logo 分区 ...
  "%ADB%" push "%PAY%\logo.img" /data/new_logo.img > "%T1%" 2>&1
  "%ADB%" shell "dd if=/data/new_logo.img of=%BN%/logo" > "%T1%" 2>&1
  findstr /C:"records out" "%T1%" >nul
  if errorlevel 1 goto WFAIL
) else (
  echo   [提示] 没有 logo.img，跳过
)

"%ADB%" shell sync >nul 2>&1
echo.
echo   [OK] boot 已写入。system 还没动，先别重启。
echo.
pause
exit /b

:WFAIL
echo.
echo   [失败] 写入报错，立即停止
type "%T1%"
pause
exit /b


:DEPLOY
cls
echo ===== 部署 system =====
call :CONN
if errorlevel 1 ( echo. & echo   [失败] 连接失败 & pause & exit /b )

"%ADB%" shell "ls /system/bin/unzip" > "%T1%" 2>&1
findstr /C:"unzip" "%T1%" >nul
if not errorlevel 1 goto DEP_UNZIP
goto DEP_PUSH

:DEP_UNZIP
echo.
echo   模式 A：盒子内解压（文件权限自动保留，最稳）
"%ADB%" shell "ls /mnt" > "%T1%" 2>&1
echo   ---- 当前 U 盘挂载点 ----
type "%T1%"
echo.
set /p "USBPATH=输入 U 盘分区路径（直接回车用 /mnt/sda/sda1）: "
if "!USBPATH!"=="" set "USBPATH=/mnt/sda/sda1"

"%ADB%" shell "ls -l !USBPATH!/upgrade/update.zip" > "%T1%" 2>&1
findstr /C:"update.zip" "%T1%" >nul
if errorlevel 1 (
  echo   [错误] U 盘里没有 upgrade/update.zip
  type "%T1%"
  pause
  exit /b
)

echo.
echo   即将把 update.zip 里的 system 目录写入 /system
echo   这一步会覆盖系统文件，写一半断电会开不了机
set /p "CFM=确认继续？输入 YES : "
if /I not "!CFM!"=="YES" ( echo   已取消 & pause & exit /b )

"%ADB%" shell "mount -o remount,rw /system" > "%T1%" 2>&1
type "%T1%"

echo   开始解压，大约几分钟，别断电 ...
"%ADB%" shell "cd / && unzip -o '!USBPATH!/upgrade/update.zip' 'system/*'"
echo.
"%ADB%" shell sync >nul 2>&1
echo.
echo   [完成] system 已部署。现在可以执行菜单 [5] 重启
pause
exit /b

:DEP_PUSH
echo.
echo   模式 B：电脑推送 + 权限修复
if not exist "%PAY%\system" (
  echo   [错误] 盒子没有 unzip，需要电脑推送
  echo   请把 update.zip 里的 system 文件夹解压到 %PAY% 目录，
  echo   并把 update.zip 整个文件也放进 %ROOT%
  pause
  exit /b
)
if not exist "%ROOT%update.zip" (
  echo   [错误] 缺少 %ROOT%update.zip（用来读取文件权限）
  pause
  exit /b
)
set /p "CFM=确认覆盖 /system？输入 YES : "
if /I not "!CFM!"=="YES" ( echo   已取消 & pause & exit /b )

"%ADB%" shell "mount -o remount,rw /system" > "%T1%" 2>&1
type "%T1%"

echo   生成权限修复脚本 ...
powershell -NoProfile -ExecutionPolicy Bypass -File "%ROOT%make_perm.ps1" -ZipPath "%ROOT%update.zip" -Out "%ROOT%fixperm.sh"
if not exist "%ROOT%fixperm.sh" (
  echo   [错误] 权限脚本生成失败
  pause
  exit /b
)

echo   推送 system 目录树 ...
"%ADB%" push "%PAY%\system" /system
echo.
echo   推送权限脚本并执行 ...
"%ADB%" push "%ROOT%fixperm.sh" /data/fixperm.sh >nul 2>&1
"%ADB%" shell "sh /data/fixperm.sh" >nul 2>&1
"%ADB%" shell "rm -f /data/fixperm.sh" >nul 2>&1
"%ADB%" shell sync >nul 2>&1
echo.
echo   [完成] 现在可以执行菜单 [5] 重启
pause
exit /b


:REBOOT
cls
echo ===== 重启 =====
set /p "CFM=确认重启盒子？输入 YES : "
if /I not "!CFM!"=="YES" ( exit /b )
"%ADB%" reboot
echo   已发送重启命令
timeout /t 3 >nul
exit /b


:RESTORE
cls
echo ===== 回滚 boot / logo =====
call :CONN
if errorlevel 1 ( echo. & echo   [失败] 连接失败 & pause & exit /b )
"%ADB%" shell "ls -l /data/bak_boot.img" > "%T1%" 2>&1
findstr /C:"bak_boot.img" "%T1%" >nul
if errorlevel 1 ( echo   [错误] 盒子里没有备份文件 & pause & exit /b )

set /p "CFM=确认用备份覆盖 boot / logo？输入 YES : "
if /I not "!CFM!"=="YES" ( exit /b )

"%ADB%" shell "dd if=/data/bak_boot.img of=%BN%/boot" > "%T1%" 2>&1
findstr /C:"records out" "%T1%" >nul
if errorlevel 1 ( echo   [失败] & type "%T1%" & pause & exit /b )

"%ADB%" shell "dd if=/data/bak_logo.img of=%BN%/logo" > "%T1%" 2>&1
"%ADB%" shell sync >nul 2>&1
echo.
echo   [OK] 已回滚，重启即可
pause
exit /b
