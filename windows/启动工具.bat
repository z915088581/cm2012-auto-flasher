@echo off
chcp 936 >nul 2>&1
cd /d "%~dp0"
if not exist "CM201-2刷机工具.ps1" (
  echo 找不到 CM201-2刷机工具.ps1
  echo 请把本文件和 ps1 放在同一个文件夹
  pause
  exit /b 1
)
start "" /b powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0CM201-2刷机工具.ps1"
exit
