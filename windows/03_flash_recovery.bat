@echo off
setlocal EnableDelayedExpansion
chcp 936 >nul 2>&1
title CM201-2 刷写 Recovery
color 0E

set "ROOT=%~dp0"
set "PAY=%ROOT%payload"
set "BAK=%ROOT%backup"
set "T1=%TEMP%\cm201_out.txt"
set "LOG=%ROOT%log.txt"
set "IP=192.168.3.185:5555"
set "BN=/dev/block/platform/soc/by-name"
set "REC=%BN%/recovery"
set "PARTSZ=16777216"
set "CUSTOM_REC="

if not exist "%BAK%" mkdir "%BAK%"
if not exist "%PAY%" mkdir "%PAY%"
echo ==== %DATE% %TIME% ==== >> "%LOG%"

rem ---------- adb ----------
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

cls
echo ==================================================
echo         CM201-2 刷写 Recovery
echo ==================================================
echo   分区 : %REC%  (mmcblk0p3  16MB)
echo   只动 recovery，不碰 boot / system / userdata
echo ==================================================
echo.
echo   10 秒后开始，取消请按 Ctrl+C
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
"%ADB%" shell id > "%T1%" 2>&1
findstr /C:"uid=0" "%T1%" >nul
if errorlevel 1 goto E_ROOT
echo       [OK]

rem ---------- 2 备份 ----------
echo.
echo [2/6] 备份原机 recovery ...
"%ADB%" shell "ls -l /data/bak_recovery.img" > "%T1%" 2>&1
findstr /C:"%PARTSZ%" "%T1%" >nul
if not errorlevel 1 (
  echo       [跳过] 已有备份
) else (
  "%ADB%" shell "dd if=%REC% of=/data/bak_recovery.img" > "%T1%" 2>&1
  findstr /C:"records out" "%T1%" >nul
  if errorlevel 1 goto E_BAK
  "%ADB%" shell "ls -l /data/bak_recovery.img" > "%T1%" 2>&1
  findstr /C:"%PARTSZ%" "%T1%" >nul
  if errorlevel 1 goto E_BAK
  echo       [OK] 已备份
)
"%ADB%" pull /data/bak_recovery.img "%BAK%" >nul 2>&1

rem ---------- 3 找镜像 ----------
echo.
echo [3/6] 定位 recovery.img ...
set "IMG="
if defined CUSTOM_REC if exist "!CUSTOM_REC!" set "IMG=!CUSTOM_REC!"
if not defined IMG if exist "%PAY%\recovery.img" set "IMG=%PAY%\recovery.img"
if not defined IMG (
  set "ZIP="
  if exist "%ROOT%update.zip" set "ZIP=%ROOT%update.zip"
  if not defined ZIP for %%D in (D E F G H I) do (
    if not defined ZIP if exist "%%D:\update.zip" set "ZIP=%%D:\update.zip"
    if not defined ZIP if exist "%%D:\upgrade\update.zip" set "ZIP=%%D:\upgrade\update.zip"
  )
  if defined ZIP (
    echo       从包里解出 recovery.img ...
    powershell -NoProfile -ExecutionPolicy Bypass -File "%ROOT%unpack.ps1" -Zip "!ZIP!" -Out "%PAY%" -Items recovery.img > "%T1%" 2>&1
    if exist "%PAY%\recovery.img" set "IMG=%PAY%\recovery.img"
  )
)
if not defined IMG goto E_IMG
echo       镜像 : !IMG!

rem ---------- 4 校验 ----------
echo.
echo [4/6] 校验镜像 ...
set "CHK=%TEMP%\cm201_rec.txt"
powershell -NoProfile -ExecutionPolicy Bypass -File "%ROOT%rec_check.ps1" -Img "!IMG!" -Ref "%BAK%\bak_recovery.img" -PartSize %PARTSZ% > "%CHK%" 2>&1
type "%CHK%"
findstr /C:"OK=1" "%CHK%" >nul
if errorlevel 1 goto E_CHK

set "MISMATCH="
findstr /C:"KERNEL_MISMATCH=1" "%CHK%" >nul
if not errorlevel 1 set "MISMATCH=1"

if defined MISMATCH (
  color 0C
  echo.
  echo   [警告] 这个 recovery 的内核标识和原机不一致！
  echo   可能不是给 Hi3798MV300 的，刷进去可能进不了 recovery。
  echo.
  set /p "GO=仍然继续？输入 FORCE : "
  if /I not "!GO!"=="FORCE" ( echo   已取消，没有做任何写入 & pause & exit /b )
  color 0E
)

for /f "tokens=1,* delims==" %%A in ('findstr /C:"SIZE=" "%CHK%"') do set "RSIZE=%%B"
for /f "tokens=1,* delims==" %%A in ('findstr /C:"MD5=" "%CHK%"') do set "RMD5=%%B"
echo       [OK] 大小 !RSIZE! 字节，MD5 !RMD5!

rem ---------- 5 写入 ----------
echo.
echo [5/6] 写入 recovery 分区 ...
"%ADB%" push "!IMG!" /data/new_recovery.img > "%T1%" 2>&1
"%ADB%" shell "wc -c < /data/new_recovery.img" > "%T1%" 2>&1
set "PSZ="
for /f "tokens=1 delims= " %%A in ('type "%T1%"') do if not defined PSZ set "PSZ=%%A"
if not "!PSZ!"=="!RSIZE!" goto E_PUSH

"%ADB%" shell "dd if=/data/new_recovery.img of=%REC%" > "%T1%" 2>&1
findstr /C:"records out" "%T1%" >nul
if errorlevel 1 goto E_WRITE
"%ADB%" shell sync >nul 2>&1
echo       [OK] 已写入

rem ---------- 6 回读校验 ----------
echo.
echo [6/6] 回读校验 ...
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
  echo       [跳过] 盒子缺 head 或 md5sum，回读校验无法执行
) else (
  if "!BACKMD5:~31,1!"=="" (
    echo       [跳过] 取到的不是 md5 值，跳过回读校验
  ) else (
    echo       分区 MD5 : !BACKMD5!
    if /I "!BACKMD5!"=="!RMD5!" (
      echo       [OK] 写入内容与源文件一致
    ) else (
      color 0C
      echo       [警告] 回读 MD5 不一致！
      echo       立即回滚：用 02 分步工具 dd 回 bak_recovery.img
      pause
    )
  )
)
"%ADB%" shell "rm -f /data/rb_rec.bin /data/new_recovery.img" >nul 2>&1

echo.
echo ==================================================
echo   recovery 已刷入
echo   验证：  adb reboot recovery        （看能否进菜单）
echo   回滚：  adb shell dd if=/data/bak_recovery.img of=%REC%
echo ==================================================
echo.
pause
exit /b


:E_ADB
color 0C
echo   [错误] 找不到 adb.exe
pause
exit /b 1

:E_CONN
color 0C
echo   [失败] 连不上 %IP%
pause
exit /b 1

:E_ROOT
color 0C
echo   [失败] 盒子 shell 不是 root
pause
exit /b 1

:E_BAK
color 0C
echo   [失败] 备份 recovery 没成功，已停止
type "%T1%"
pause
exit /b 1

:E_IMG
color 0C
echo   [错误] 找不到 recovery.img
echo   放到 payload\recovery.img，或在 config.txt 写 CUSTOM_REC=路径
pause
exit /b 1

:E_CHK
color 0C
echo   [失败] 镜像校验没通过，已停止，未做任何写入
echo   可能原因：超过 16MB / 太小 / 不是 boot 或 uImage 格式
type "%CHK%"
pause
exit /b 1

:E_PUSH
color 0C
echo   [失败] 推送不完整
type "%T1%"
pause
exit /b 1

:E_WRITE
color 0C
echo   [失败] 写入报错，立即停止
type "%T1%"
pause
exit /b 1
