@echo off
chcp 936 >nul 2>&1
cd /d "%~dp0"
title 打包成 EXE
echo ==================================================
echo   把刷机工具打包成单文件 EXE
echo   需要联网一次，用来下载 PS2EXE 模块
echo ==================================================
echo.

powershell -NoProfile -ExecutionPolicy Bypass -Command "if (-not (Get-Module -ListAvailable PS2EXE)) { Write-Host '正在安装 PS2EXE ...'; try { Install-Module PS2EXE -Scope CurrentUser -Force -AllowClobber -ErrorAction Stop } catch { Write-Host ('安装失败：' + $_.Exception.Message); exit 2 } } else { Write-Host 'PS2EXE 已就绪' }"
if errorlevel 2 goto FAIL

powershell -NoProfile -ExecutionPolicy Bypass -Command "Invoke-PS2EXE -InputFile '%~dp0CM201-2刷机工具.ps1' -OutputFile '%~dp0CM201-2刷机工具.exe' -Version '2.2.0.0' -Description 'CM201-2 Flasher'"
if not exist "CM201-2刷机工具.exe" goto FAIL

echo.
echo [OK] 已生成 CM201-2刷机工具.exe
echo      双击它就能用，不再需要 bat 启动器
pause
exit /b 0

:FAIL
echo.
echo [失败] 没能生成 exe。
echo        不影响使用，直接双击 启动工具.bat 效果完全一样。
pause
exit /b 1
