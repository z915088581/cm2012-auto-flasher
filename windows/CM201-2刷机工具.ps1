# CM201-2 刷机工具 v4.0  （重做版：不依赖 rec 卡刷，系统/恢复双模式直写分区）
# PowerShell 5.1 + .NET 自带，无外部依赖。UTF-8 with BOM。

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName Microsoft.VisualBasic

$script:AppDir = Split-Path -Parent $MyInvocation.MyCommand.Definition
if (-not $script:AppDir) { $script:AppDir = (Get-Location).Path }

$script:CfgFile = Join-Path $script:AppDir 'config.txt'
$script:Cfg = @{
    Serial   = '192.168.3.185:5555'
    Adb      = ''
    Zip      = ''
    Rec      = ''
    Root     = $script:AppDir
    Payload  = (Join-Path $script:AppDir 'payload')
    Backup   = (Join-Path $script:AppDir 'backup')
}
Get-ChildItem -Path $script:AppDir -Filter '*.txt' -ErrorAction SilentlyContinue | Out-Null
if (Test-Path $script:CfgFile) {
    foreach ($line in (Get-Content -LiteralPath $script:CfgFile -Encoding UTF8)) {
        if ($line -match '^\s*#' -or $line -notmatch '=') { continue }
        $k, $v = $line.Split('=', 2)
        $k = $k.Trim(); $v = $v.Trim()
        if ($k -and $v) { switch ($k.ToUpper()) {
            'IP'         { $script:Cfg.Serial = $v }
            'ADB'        { $script:Cfg.Adb = $v }
            'CUSTOM_REC' { $script:Cfg.Rec = $v }
            'ZIP'        { $script:Cfg.Zip = $v }
        } }
    }
}
foreach ($d in @($script:Cfg.Payload, $script:Cfg.Backup)) { if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null } }

$script:Sync = [hashtable]::Synchronized(@{
    LogQueue = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'
    Done     = $false
    Ok       = $false
    Result   = ''
    Why      = ''
    Cancel   = $false
    Pct      = 0
    PctText  = ''
    Connected = $false
    Mode     = ''
})

# ======================= 引擎 =======================
$script:Engine = @'
param($Sync, $Cfg)
function OutL {
    param([string]$Msg, [string]$Kind = 'i')
    $Sync.LogQueue.Enqueue(('{0}|{1}|{2}' -f (Get-Date -Format 'HH:mm:ss'), $Kind, $Msg))
    if ($Kind -eq 'e') { $Sync.LastErr = $Msg }
}
function Pct {
    param([int]$Value, [string]$Text = '')
    if ($Value -lt 0) { $Value = 0 }
    if ($Value -gt 100) { $Value = 100 }
    $Sync.Pct = $Value
    if ($Text) { $Sync.PctText = $Text }
}
function NeedCancel {
    if ($Sync.Cancel) { throw '用户已点停止' }
}
function FindAdb {
    if ($Cfg.Adb -and (Test-Path -LiteralPath $Cfg.Adb)) { return $Cfg.Adb }
    $cands = @(
        (Join-Path $env:USERPROFILE 'Downloads\开心电视助手9.1极速版BY剑心\Release\adb.exe'),
        (Join-Path $env:USERPROFILE 'Downloads\platform-tools\adb.exe'),
        'C:\platform-tools\adb.exe'
    )
    foreach ($c in $cands) { if (Test-Path -LiteralPath $c) { return $c } }
    $w = Get-Command adb -ErrorAction SilentlyContinue
    if ($w) { return $w.Source }
    $hit = Get-ChildItem -Path (Join-Path $env:USERPROFILE 'Downloads') -Filter 'adb.exe' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($hit) { return $hit.FullName }
    return ''
}
function AdbT {
    param([string[]]$ArgList, [int]$Ms = 8000)
    $exe = $Cfg.Adb
    if (-not $exe) { return '' }
    $so = [System.IO.Path]::GetTempFileName()
    $se = [System.IO.Path]::GetTempFileName()
    try {
        $p = Start-Process -FilePath $exe -ArgumentList $ArgList -NoNewWindow -PassThru -RedirectStandardOutput $so -RedirectStandardError $se
        if (-not $p.WaitForExit($Ms)) { try { $p.Kill() } catch { }; return '' }
        $t1 = ''; try { $t1 = [System.IO.File]::ReadAllText($so) } catch { }
        $t2 = ''; try { $t2 = [System.IO.File]::ReadAllText($se) } catch { }
        return (($t1 + $t2).Trim())
    } catch { return '' }
    finally {
        try { Remove-Item $so -Force } catch { }
        try { Remove-Item $se -Force } catch { }
    }
}
function AdbR {
    param([string[]]$ArgList)
    $all = @('-s', $Cfg.Serial) + $ArgList
    $o = & $Cfg.Adb @all 2>&1
    return (($o | Out-String).Trim())
}
function AdbS {
    param([string]$Cmd)
    $o = & $Cfg.Adb -s $Cfg.Serial shell $Cmd 2>&1
    return (($o | Out-String).Trim())
}
function ConnectBox {
    if (-not $Cfg.Adb) { throw '找不到 adb.exe，请把 adb 路径写进 config.txt 的 ADB=' }
    if ($Cfg.Serial -match ':') {
        $null = AdbT @('start-server') 8000
        $c = AdbT @('connect', $Cfg.Serial) 8000
        if ($c) { OutL "adb connect：$c" }
        Start-Sleep -Milliseconds 300
    } else {
        $null = AdbT @('start-server') 8000
    }
    $d = AdbT @('devices') 8000
    if ($d -notmatch ([regex]::Escape($Cfg.Serial) + '\s+device')) {
        throw "连不上 $($Cfg.Serial)：adb devices 里没有它（检查盒子是否开机、IP 是否变了、是否插在同一 WiFi）"
    }
    $id = (AdbS 'id').Trim()
    if ($id -notmatch 'uid=0') { throw "adb 能连但 shell 不是 root：$id" }
    $Sync.Connected = $true
    OutL "已连接 $($Cfg.Serial)" 's'
}
function DetectMode {
    $m = ''
    try { $m = (AdbS 'getprop ro.boot.mode').Trim() } catch { }
    $svc = ''
    try { $svc = (AdbS 'getprop init.svc.recovery').Trim() } catch { }
    if ($svc -eq 'running' -or $m -match 'recovery') { $Sync.Mode = 'recovery'; OutL '当前处于 recovery 模式（可直写分区，但 /system 需手动挂载）' 'w' }
    else { $Sync.Mode = 'system'; OutL '当前处于系统模式（可直接刷写）' 's' }
}
function GetBlk {
    param([string]$Name)
    $map = @{ boot = 9; logo = 7; misc = 10; recovery = 3; system = 15 }
    $o = AdbS ("ls -l /dev/block/platform/soc/by-name/$Name")
    if ($o -match '->\s*(\S+)') { return $Matches[1] }
    if ($map.ContainsKey($Name)) { return ('/dev/block/mmcblk0p' + $map[$Name]) }
    throw "找不到分区 $Name"
}
function GetSize {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { throw "文件不存在：$Path" }
    return (Get-Item -LiteralPath $Path).Length
}
function PushOne {
    param([string]$Local, [string]$Remote)
    $o = & $Cfg.Adb -s $Cfg.Serial push $Local $Remote 2>&1
    $t = ($o | Out-String)
    if ($t -notmatch '1 file pushed|files pushed|bytes in') { throw "推送失败：$($t.Trim())" }
}
function WritePartition {
    param([string]$Local, [string]$Name)
    $size = GetSize $Local
    $blk = GetBlk $Name
    OutL ("写入 $Name → $blk（{0:N1} MB）" -f ($size / 1MB))
    $tmp = "/data/local/tmp/w_$Name.img"
    PushOne $Local $tmp
    NeedCancel
    $o = AdbS ("dd if=$tmp of=$blk bs=4096 2>&1")
    $n = -1
    if ($o -match '(\d+)\s+bytes') { $n = [int64]$Matches[1] }
    if ($n -ne $size) { throw "dd 写 $Name 失败（写入 $n 字节，应为 $size）：$o" }
    $null = AdbS 'sync'
    $null = AdbS ("rm -f $tmp")
    OutL "$Name 写入完成并已 sync" 's'
}
function MountSystemRW {
    $blk = GetBlk 'system'
    $m = AdbS 'mount'
    $mounted = ($m -match '\s/system\s')
    if (-not $mounted) {
        OutL 'system 未挂载，尝试挂载 ...' 'w'
        $o = AdbS "mount -t ext4 $blk /system 2>&1"
        if ($o -match 'fail|denied|No such') { OutL "挂载返回：$o" 'w' }
    }
    $o2 = AdbS 'mount -o rw,remount /system 2>&1'
    if ($o2 -match 'read-only|denied|failed') { throw "system 无法改为可写：$o2" }
    if (-not ((AdbS 'mount') -match '\s/system\s')) { throw 'system 仍未挂载，无法写入' }
    OutL 'system 已挂载为可写' 's'
}
function SystemFreeMB {
    $o = AdbS 'df /system'
    if ($o -match '(\d+)\s+(\d+)\s+(\d+)\s+(\d+)%\s+/system') {
        $freeKB = [int64]$Matches[3]
        return [int]($freeKB / 1024)
    }
    return -1
}
function FlashSystemTree {
    param([string]$SrcDir)
    $files = @(Get-ChildItem -LiteralPath $SrcDir -Recurse -File -ErrorAction Stop)
    $bytes = ($files | Measure-Object -Property Length -Sum).Sum
    OutL ("待推送 {0} 个文件，共 {1:N1} MB" -f $files.Count, ($bytes / 1MB))
    $free = SystemFreeMB
    if ($free -ge 0) {
        OutL "system 剩余 $free MB"
        if ($bytes / 1MB -gt ($free - 20)) { throw ("system 只剩 {0} MB，放不下 {1:N0} MB 的 system，先清空或换小包" -f $free, ($bytes / 1MB)) }
    }
    MountSystemRW
    $top = Get-ChildItem -LiteralPath $SrcDir
    $i = 0
    foreach ($t in $top) {
        NeedCancel
        $i++
        Pct ([int](10 + 60 * $i / [Math]::Max(1, $top.Count))) ("推送 /system/" + $t.Name)
        $o = & $Cfg.Adb -s $Cfg.Serial push $t.FullName '/system/' 2>&1
        $s = ($o | Out-String)
        if ($s -notmatch 'file pushed|files pushed|bytes in|skipped') { throw "推送 $($t.Name) 失败：$($s.Trim())" }
    }
    OutL 'system 目录推送完成' 's'
}
function FixPerm {
    OutL '修正权限 ...'
    $null = AdbS 'chmod 755 /system'
    $null = AdbS 'chmod -R 755 /system/bin'
    $null = AdbS 'chmod -R 755 /system/xbin'
    $null = AdbS 'chmod -R 644 /system/app /system/priv-app /system/framework /system/etc /system/lib /system/usr /system/media /system/fonts'
    $null = AdbS 'chown -R 0:0 /system'
    $null = AdbS 'sync'
    OutL '权限修正完成' 's'
}
function OpenZip {
    param([string]$Path)
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    return [System.IO.Compression.ZipFile]::OpenRead($Path)
}
function FindEntry {
    param($Zip, [string]$Name)
    $hit = $Zip.Entries | Where-Object { $_.FullName -match ('^[^/]+/' + [regex]::Escape($Name) + '$') -or $_.FullName -eq $Name } | Select-Object -First 1
    return $hit
}
function ExtractEntry {
    param($Entry, [string]$Dest)
    $dir = Split-Path -Parent $Dest
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [System.IO.Compression.ZipFileExtensions]::ExtractToFile($Entry, $Dest, $true)
}
function ExtractSystemTree {
    param($Zip, [string]$Dest)
    if (Test-Path -LiteralPath $Dest) { Remove-Item -LiteralPath $Dest -Recurse -Force -ErrorAction SilentlyContinue }
    New-Item -ItemType Directory -Path $Dest -Force | Out-Null
    $entries = $Zip.Entries | Where-Object { $_.FullName -like 'system/*' -and $_.FullName -notlike '*/' }
    $total = $entries.Count
    OutL "解压 system 目录树，共 $total 个文件 ..."
    $i = 0
    foreach ($e in $entries) {
        NeedCancel
        $rel = $e.FullName.Substring(7)
        $out = Join-Path $Dest $rel
        $od = Split-Path -Parent $out
        if (-not (Test-Path -LiteralPath $od)) { New-Item -ItemType Directory -Path $od -Force | Out-Null }
        [System.IO.Compression.ZipFileExtensions]::ExtractToFile($e, $out, $true)
        $i++
        if ($i % 200 -eq 0) { Pct ([int](5 + 15 * $i / [Math]::Max(1, $total))) ("解压 system $i/$total") }
    }
    OutL "system 解压完成（$i 个文件）" 's'
}
function FindPackage {
    if ($Cfg.Zip -and (Test-Path -LiteralPath $Cfg.Zip)) { return $Cfg.Zip }
    $cands = @(
        (Join-Path $Cfg.Root 'update.zip'),
        (Join-Path $Cfg.Root 'payload\update.zip'),
        (Join-Path $Cfg.Root 'upgrade\update.zip')
    )
    foreach ($c in $cands) { if (Test-Path -LiteralPath $c) { return $c } }
    foreach ($d in (Get-PSDrive -PSProvider FileSystem | Where-Object { $_.Root -match '^[D-Z]:' })) {
        $p1 = Join-Path $d.Root 'update.zip'
        $p2 = Join-Path $d.Root 'upgrade\update.zip'
        if (Test-Path -LiteralPath $p1) { return $p1 }
        if (Test-Path -LiteralPath $p2) { return $p2 }
    }
    return ''
}
function DoBackup {
    $names = @('boot', 'logo', 'misc', 'recovery')
    $i = 0
    $bad = 0
    foreach ($n in $names) {
        NeedCancel
        $i++
        $blk = GetBlk $n
        $tmp = "/data/local/tmp/bak_$n.img"
        $o = AdbS ("dd if=$blk of=$tmp bs=4096 2>&1")
        $size = -1
        if ($o -match '(\d+)\s+bytes') { $size = [int64]$Matches[1] }
        if ($size -le 0) { OutL "备份 $n 失败：$o" 'e'; $bad++; continue }
        $local = Join-Path $Cfg.Backup ("bak_$n.img")
        $o2 = & $Cfg.Adb -s $Cfg.Serial pull $tmp $local 2>&1
        $null = AdbS ("rm -f $tmp")
        if (-not (Test-Path -LiteralPath $local)) { OutL "拉取 $n 失败：$o2" 'e'; continue }
        $ls = (Get-Item -LiteralPath $local).Length
        if ($size -gt 0 -and $ls -ne $size) { OutL "备份 $n 字节不符（盒子 $size / 电脑 $ls）" 'e'; continue }
        OutL ("备份 $n 完成（{0:N1} MB）" -f ($ls / 1MB)) 's'
        Pct ([int](20 * $i / 4)) ("备份 $i/4")
    }
    if ($bad -gt 0) { throw "$bad 个分区备份失败，看上面红字" }
}
function DoFlash {
    param([string]$Mode)
    $zip = FindPackage
    if (-not $zip) { throw '没找到刷机包，点【选择刷机包】指定 update.zip' }
    OutL "刷机包：$zip"
    $z = OpenZip $zip
    try {
        $bootE = FindEntry $z 'boot.img'
        $logoE = FindEntry $z 'logo.img'
        $hasSys = ($z.Entries | Where-Object { $_.FullName -like 'system/*' } | Select-Object -First 1) -ne $null
        OutL ("包内：boot={0} logo={1} system={2}" -f [bool]$bootE, [bool]$logoE, $hasSys)
        if ($Mode -eq 'full' -and -not $hasSys) { throw '包里没有 system/ 目录，无法直刷系统' }

        if ($bootE) {
            $bp = Join-Path $Cfg.Payload 'boot.img'
            ExtractEntry $bootE $bp
            WritePartition $bp 'boot'
            Pct 45 'boot 已写入'
        }
        if ($logoE) {
            $lp = Join-Path $Cfg.Payload 'logo.img'
            ExtractEntry $logoE $lp
            WritePartition $lp 'logo'
            Pct 55 'logo 已写入'
        }
        if ($Mode -eq 'full') {
            $sysDir = Join-Path $Cfg.Payload 'system'
            ExtractSystemTree $z $sysDir
            FlashSystemTree $sysDir
            FixPerm
            Pct 100 'system 已写入'
        }
        $Sync.Ok = $true
    } finally {
        $z.Dispose()
    }
}
function DoRec {
    $rec = $Cfg.Rec
    if (-not $rec -or -not (Test-Path -LiteralPath $rec)) { throw '没选 recovery 镜像，点【选择 rec 镜像】' }
    $size = GetSize $rec
    if ($size -lt 4MB -or $size -gt 16MB) { throw ("recovery 大小异常：{0:N1} MB" -f ($size / 1MB)) }
    WritePartition $rec 'recovery'
    $Sync.Ok = $true
}
function DoRestoreRec {
    $src = Join-Path $Cfg.Backup 'bak_recovery.img'
    if (-not (Test-Path -LiteralPath $src)) { throw '电脑 backup 目录里没有 bak_recovery.img，无法恢复原厂 rec' }
    WritePartition $src 'recovery'
    $Sync.Ok = $true
}
function DoBoot {
    $mode = $Cfg.BootMode
    switch ($mode) {
        'system'     { $null = AdbS 'reboot'; OutL '已下发重启指令' 's' }
        'recovery'   { $null = AdbS 'reboot recovery'; OutL '已下发重启到 recovery' 's' }
        'bootloader' { $null = AdbS 'reboot bootloader'; OutL '已下发重启到 bootloader' 's' }
        'fastboot'   { $null = AdbS 'reboot fastboot'; OutL '已下发重启到 fastboot' 's' }
        'off'        { $null = AdbS 'reboot -p'; OutL '已下发关机' 's' }
        default      { throw "未知重启模式：$mode" }
    }
    $Sync.Ok = $true
}
function DoEnv {
    ConnectBox
    DetectMode
    OutL '—— 基本信息 ——' 'sep'
    OutL ("机型：" + (AdbS 'getprop ro.product.model'))
    OutL ("版本：" + (AdbS 'getprop ro.build.version.release'))
    OutL ("内核：" + ((AdbS 'cat /proc/version') -replace '\s+', ' '))
    OutL '—— 分区 ——' 'sep'
    foreach ($n in @('boot', 'logo', 'misc', 'recovery', 'system')) {
        $blk = GetBlk $n
        $sz = AdbS ("ls -l $blk")
        $bytes = 0
        if ($sz -match '(\d{6,})') { $bytes = [int64]$Matches[1] }
        if ($bytes -gt 0) { OutL ("{0,-9} {1,-24} {2:N1} MB" -f $n, $blk, ($bytes / 1MB)) }
        else { OutL ("{0,-9} {1}" -f $n, $blk) }
    }
    OutL '—— 空间 ——' 'sep'
    $sys = AdbS 'df /system'
    if ($sys -match '(\d+)\s+(\d+)\s+(\d+)\s+(\d+)%\s+/system') {
        OutL ("/system 总 {0} MB · 已用 {1} MB · 剩余 {2} MB" -f ([int]([int64]$Matches[1] / 1024)), ([int]([int64]$Matches[2] / 1024)), ([int]([int64]$Matches[3] / 1024)))
    } else { OutL "/system：$sys" 'w' }
    $dat = AdbS 'df /data'
    if ($dat -match '(\d+)\s+(\d+)\s+(\d+)\s+(\d+)%\s+/data') {
        OutL ("/data 总 {0} MB · 已用 {1} MB · 剩余 {2} MB" -f ([int]([int64]$Matches[1] / 1024)), ([int]([int64]$Matches[2] / 1024)), ([int]([int64]$Matches[3] / 1024)))
    }
    OutL '—— 命令 ——' 'sep'
    foreach ($c in @('dd', 'sync', 'tar', 'chmod')) {
        $r = AdbS ("($c) >/dev/null 2>&1; echo RC=`$?")
        if ($r -match 'RC=0') { OutL ("{0,-8} 可用" -f $c) 's' } else { OutL ("{0,-8} 缺失" -f $c) 'w' }
    }
    $Sync.Ok = $true
}

# ---------- 主流程 ----------
$Action = $Cfg.Action
try {
    switch ($Action) {
        'connect' { ConnectBox; DetectMode; $Sync.Ok = $true }
        'env'     { DoEnv }
        'backup'  { ConnectBox; DoBackup; $Sync.Ok = $true }
        'full'    { ConnectBox; $Sync.PctText = '准备'; DoFlash 'full' }
        'bootonly'{ ConnectBox; DoFlash 'bootonly' }
        'rec'     { ConnectBox; DoRec }
        'restorerec' { ConnectBox; DoRestoreRec }
        'boot'    { ConnectBox; DoBoot }
        default   { throw "未知动作：$Action" }
    }
} catch {
    $Sync.Why = $_.Exception.Message
    OutL $Sync.Why 'e'
}
finally {
    if ($Sync.Ok) { OutL '—— 本次任务结束：全部步骤成功 ——' 's'; $Sync.Result = 'ok' }
    else {
        if (-not $Sync.Why) { $Sync.Why = '任务中途停止' }
        OutL '—— 本次任务结束：中途停止 ——' 'e'
        $Sync.Result = 'fail'
    }
    $Sync.Done = $true
}
'@

# ======================= 界面 =======================
$form = New-Object System.Windows.Forms.Form
$form.Text = 'CM201-2 刷机工具  v4.0'
$form.Size = New-Object System.Drawing.Size(1150, 780)
$form.MinimumSize = New-Object System.Drawing.Size(1000, 680)
$form.StartPosition = 'CenterScreen'
$form.BackColor = [System.Drawing.Color]::FromArgb(18, 22, 28)
$form.ForeColor = [System.Drawing.Color]::FromArgb(220, 226, 235)
$form.Font = New-Object System.Drawing.Font('微软雅黑', 9)

$lblTitle = New-Object System.Windows.Forms.Label
$lblTitle.Text = 'CM201-2 直刷工具'
$lblTitle.Font = New-Object System.Drawing.Font('微软雅黑', 15, [System.Drawing.FontStyle]::Bold)
$lblTitle.ForeColor = [System.Drawing.Color]::FromArgb(120, 190, 255)
$lblTitle.Location = New-Object System.Drawing.Point(18, 14)
$lblTitle.Size = New-Object System.Drawing.Size(240, 32)
$form.Controls.Add($lblTitle)

$lblMode = New-Object System.Windows.Forms.Label
$lblMode.Text = '未连接'
$lblMode.ForeColor = [System.Drawing.Color]::FromArgb(150, 158, 170)
$lblMode.Location = New-Object System.Drawing.Point(268, 22)
$lblMode.Size = New-Object System.Drawing.Size(280, 20)
$form.Controls.Add($lblMode)

$cmbDev = New-Object System.Windows.Forms.ComboBox
$cmbDev.DropDownStyle = 'DropDown'
$cmbDev.Location = New-Object System.Drawing.Point(560, 18)
$cmbDev.Size = New-Object System.Drawing.Size(250, 26)
$form.Controls.Add($cmbDev)

$btnAddDev = New-Object System.Windows.Forms.Button
$btnAddDev.Text = '添加设备'
$btnAddDev.Location = New-Object System.Drawing.Point(818, 16)
$btnAddDev.Size = New-Object System.Drawing.Size(86, 28)
$form.Controls.Add($btnAddDev)

$btnDelDev = New-Object System.Windows.Forms.Button
$btnDelDev.Text = '删除'
$btnDelDev.Location = New-Object System.Drawing.Point(910, 16)
$btnDelDev.Size = New-Object System.Drawing.Size(56, 28)
$form.Controls.Add($btnDelDev)

function New-Btn {
    param([string]$Text, [int]$X, [int]$Y, [int]$W = 268, [int]$H = 44, [string]$Color = '#1d2732')
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $Text
    $b.Location = New-Object System.Drawing.Point($X, $Y)
    $b.Size = New-Object System.Drawing.Size($W, $H)
    $b.FlatStyle = 'Flat'
    $b.FlatAppearance.BorderSize = 1
    $b.FlatAppearance.BorderColor = [System.Drawing.Color]::FromArgb(48, 60, 76)
    if (-not $Color) { $Color = '#1d2732' }
    $b.BackColor = [System.Drawing.ColorTranslator]::FromHtml($Color)
    $b.ForeColor = [System.Drawing.Color]::FromArgb(226, 232, 240)
    $b.Font = New-Object System.Drawing.Font('微软雅黑', 10)
    $b.TextAlign = 'MiddleLeft'
    $b.Padding = New-Object System.Windows.Forms.Padding(12, 0, 0, 0)
    return $b
}

$btnConnect = New-Btn '① 连接盒子' 18 60 268 46 '#1e2a3a'
$form.Controls.Add($btnConnect)
$btnEnv = New-Btn '② 检查环境（只读）' 18 112 268 46
$form.Controls.Add($btnEnv)
$btnFull = New-Btn '③ 一键刷机（从 update.zip）' 18 164 268 50 '#20402c'
$form.Controls.Add($btnFull)

$btnBackup = New-Btn '备份四个分区' 18 226 130 38 ''
$form.Controls.Add($btnBackup)
$btnRecOnly = New-Btn '只刷 recovery' 154 226 132 38 ''
$form.Controls.Add($btnRecOnly)

$btnZip = New-Btn '选择刷机包' 18 272 130 38 ''
$form.Controls.Add($btnZip)
$btnRec = New-Btn '选择 rec 镜像' 154 272 132 38 ''
$form.Controls.Add($btnRec)

$btnRestore = New-Btn '恢复原厂 recovery' 18 318 268 38 '#3a2a1e'
$form.Controls.Add($btnRestore)

$lblBoot = New-Object System.Windows.Forms.Label
$lblBoot.Text = '重启'
$lblBoot.ForeColor = [System.Drawing.Color]::FromArgb(150, 158, 170)
$lblBoot.Location = New-Object System.Drawing.Point(18, 366)
$form.Controls.Add($lblBoot)

$cmbBoot = New-Object System.Windows.Forms.ComboBox
$cmbBoot.DropDownStyle = 'DropDownList'
$cmbBoot.Location = New-Object System.Drawing.Point(58, 362)
$cmbBoot.Size = New-Object System.Drawing.Size(150, 26)
foreach ($x in @('重启进系统', '重启到 recovery', '重启到 bootloader', '重启到 fastboot', '关机')) { $null = $cmbBoot.Items.Add($x) }
$cmbBoot.SelectedIndex = 0
$form.Controls.Add($cmbBoot)

$btnBoot = New-Btn '执行' 214 360 72 30 ''
$form.Controls.Add($btnBoot)

$btnStop = New-Btn '停止' 18 408 130 34 '#4a1f1f'
$form.Controls.Add($btnStop)
$btnDiag = New-Btn '导出诊断' 154 408 132 34 ''
$form.Controls.Add($btnDiag)

$lblTip = New-Object System.Windows.Forms.Label
$lblTip.Text = "支持系统模式和 recovery 模式；`r`n两者都不走 rec 的 install zip，`r`n直接从 PC 写 boot/logo/system。"
$lblTip.ForeColor = [System.Drawing.Color]::FromArgb(130, 140, 155)
$lblTip.Location = New-Object System.Drawing.Point(18, 452)
$lblTip.Size = New-Object System.Drawing.Size(268, 70)
$form.Controls.Add($lblTip)

$rtb = New-Object System.Windows.Forms.RichTextBox
$rtb.Location = New-Object System.Drawing.Point(300, 60)
$rtb.Size = New-Object System.Drawing.Size(820, 620)
$rtb.Anchor = 'Top,Left,Bottom,Right'
$rtb.BackColor = [System.Drawing.Color]::FromArgb(10, 13, 17)
$rtb.ForeColor = [System.Drawing.Color]::FromArgb(210, 218, 228)
$rtb.Font = New-Object System.Drawing.Font('Consolas', 9)
$rtb.ReadOnly = $true
$rtb.BorderStyle = 'None'
$rtb.HideSelection = $false
$form.Controls.Add($rtb)

$bar = New-Object System.Windows.Forms.ProgressBar
$bar.Location = New-Object System.Drawing.Point(18, 700)
$bar.Size = New-Object System.Drawing.Size(1102, 12)
$bar.Anchor = 'Left,Right,Bottom'
$bar.Minimum = 0
$bar.Maximum = 100
$form.Controls.Add($bar)

$lblStatus = New-Object System.Windows.Forms.Label
$lblStatus.Text = '就绪'
$lblStatus.ForeColor = [System.Drawing.Color]::FromArgb(150, 158, 170)
$lblStatus.Location = New-Object System.Drawing.Point(18, 718)
$lblStatus.Size = New-Object System.Drawing.Size(1102, 20)
$lblStatus.Anchor = 'Left,Right,Bottom'
$form.Controls.Add($lblStatus)

# ---- 设备列表 ----
$script:DevFile = Join-Path $script:AppDir 'devices.txt'
function Load-Devices {
    $cmbDev.Items.Clear()
    $def = $script:Cfg.Serial
    if (Test-Path $script:DevFile) {
        foreach ($l in (Get-Content -LiteralPath $script:DevFile -Encoding UTF8)) {
            $l = $l.Trim()
            if (-not $l -or $l.StartsWith('#')) { continue }
            $null = $cmbDev.Items.Add($l)
        }
    }
    if ($cmbDev.Items.Count -eq 0) { $null = $cmbDev.Items.Add("盒子|$def") }
    $cmbDev.SelectedIndex = 0
}
function Save-Devices {
    $lines = @('# 每行一台：名字|IP:端口', '# 例：客厅盒子|192.168.3.185:5555')
    foreach ($i in $cmbDev.Items) { $lines += [string]$i }
    [System.IO.File]::WriteAllLines($script:DevFile, $lines, (New-Object System.Text.UTF8Encoding($true)))
}
Load-Devices

$cmbDev.Add_SelectedIndexChanged({
    $t = [string]$cmbDev.SelectedItem
    if ($t -match '\|') { $script:Cfg.Serial = $t.Split('|')[1].Trim() }
    else { $script:Cfg.Serial = $t.Trim() }
})

$btnAddDev.Add_Click({
    $v = [Microsoft.VisualBasic.Interaction]::InputBox('输入 名字|IP:5555', '添加设备', '新盒子|192.168.3.185:5555')
    if ($v) { $null = $cmbDev.Items.Add($v); $cmbDev.SelectedIndex = $cmbDev.Items.Count - 1; Save-Devices }
})
$btnDelDev.Add_Click({
    if ($cmbDev.Items.Count -gt 1) { $cmbDev.Items.RemoveAt($cmbDev.SelectedIndex); Save-Devices }
})

# ---- 后台执行 ----
$script:PS = $null
$script:RS = $null
function Start-Action {
    param([string]$Action, [string]$Label)
    if ($script:PS -and $script:PS.InvocationStateInfo.State -eq 'Running') {
        [System.Windows.Forms.MessageBox]::Show('上一个任务还在跑，等它结束或点【停止】', '提示'); return
    }
    $rtb.Clear()
    $script:Sync.Done = $false; $script:Sync.Ok = $false; $script:Sync.Why = ''; $script:Sync.Cancel = $false
    $script:Sync.Pct = 0; $script:Sync.PctText = ''
    $bar.Value = 0; $lblStatus.Text = $Label
    $cfg = @{}
    foreach ($k in $script:Cfg.Keys) { $cfg[$k] = $script:Cfg[$k] }
    $cfg['Action'] = $Action
    $cfg['BootMode'] = @('system', 'recovery', 'bootloader', 'fastboot', 'off')[$cmbBoot.SelectedIndex]
    $cfg['Adb'] = Find-AdbPath
    $script:RS = [runspacefactory]::CreateRunspace()
    $script:RS.ApartmentState = 'STA'
    $script:RS.ThreadOptions = 'ReuseThread'
    $script:RS.Open()
    $script:PS = [powershell]::Create()
    $script:PS.Runspace = $script:RS
    $null = $script:PS.AddScript($script:Engine).AddArgument($script:Sync).AddArgument($cfg)
    $null = $script:PS.BeginInvoke()
    $lblMode.Text = '任务运行中 ...'
}
function Find-AdbPath {
    if ($script:Cfg.Adb -and (Test-Path -LiteralPath $script:Cfg.Adb)) { return $script:Cfg.Adb }
    $c = Join-Path $env:USERPROFILE 'Downloads\开心电视助手9.1极速版BY剑心\Release\adb.exe'
    if (Test-Path -LiteralPath $c) { return $c }
    $w = Get-Command adb -ErrorAction SilentlyContinue
    if ($w) { return $w.Source }
    return ''
}

$btnConnect.Add_Click({ Start-Action 'connect' '正在连接 ...' })
$btnEnv.Add_Click({ Start-Action 'env' '正在检查环境 ...' })
$btnFull.Add_Click({
    $z = $script:Cfg.Zip
    if (-not $z) { $z = Join-Path $script:AppDir 'update.zip' }
    $msg = "将从包里的 boot.img / logo.img 直接 dd 写分区，把 system 目录树推送到 /system。`n不经过 recovery 的 install zip，不需要包签名。`n`n继续吗？"
    if ([System.Windows.Forms.MessageBox]::Show($msg, '确认刷机', 'YesNo', 'Warning') -ne 'Yes') { return }
    Start-Action 'full' '正在刷机 ...'
})
$btnBackup.Add_Click({ Start-Action 'backup' '正在备份四个分区 ...' })
$btnRecOnly.Add_Click({ Start-Action 'rec' '正在写入 recovery ...' })
$btnRestore.Add_Click({
    if ([System.Windows.Forms.MessageBox]::Show('把 backup 目录里的 bak_recovery.img 写回 recovery 分区？', '恢复原厂 rec', 'YesNo', 'Warning') -ne 'Yes') { return }
    Start-Action 'restorerec' '正在恢复原厂 recovery ...'
})
$btnBoot.Add_Click({
    if ([System.Windows.Forms.MessageBox]::Show('执行重启操作？盒子会立刻断开连接。', '重启', 'YesNo', 'Warning') -ne 'Yes') { return }
    Start-Action 'boot' '正在下发重启 ...'
})
$btnStop.Add_Click({ $script:Sync.Cancel = $true; $lblStatus.Text = '正在停止 ...' })

$btnZip.Add_Click({
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Filter = '刷机包 (*.zip)|*.zip|所有文件|*.*'
    if ($dlg.ShowDialog() -eq 'OK') {
        $script:Cfg.Zip = $dlg.FileName
        $lblStatus.Text = '刷机包：' + (Split-Path -Leaf $dlg.FileName)
    }
})
$btnRec.Add_Click({
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Filter = '镜像 (*.img)|*.img|所有文件|*.*'
    if ($dlg.ShowDialog() -eq 'OK') {
        $script:Cfg.Rec = $dlg.FileName
        $lblStatus.Text = 'rec：' + (Split-Path -Leaf $dlg.FileName)
    }
})
$btnDiag.Add_Click({
    $p = Join-Path $script:AppDir ('diagnose_' + (Get-Date -Format 'yyyyMMdd_HHmmss') + '.txt')
    [System.IO.File]::WriteAllText($p, $rtb.Text, (New-Object System.Text.UTF8Encoding($true)))
    $lblStatus.Text = '已导出：' + $p
})

# ---- 日志与刷新 ----
$script:Colors = @{
    i = [System.Drawing.Color]::FromArgb(205, 213, 224)
    s = [System.Drawing.Color]::FromArgb(110, 210, 140)
    w = [System.Drawing.Color]::FromArgb(240, 190, 90)
    e = [System.Drawing.Color]::FromArgb(255, 110, 110)
    sep = [System.Drawing.Color]::FromArgb(110, 150, 200)
}
$script:Timer = New-Object System.Windows.Forms.Timer
$script:Timer.Interval = 120
$script:Timer.Add_Tick({
    $line = ''
    while ($script:Sync.LogQueue.TryDequeue([ref]$line)) {
        $lvl = 'i'; $txt = $line
        if ($line -match '^([0-9:]{8})\|([iswe])\|(.*)$') { $lvl = $Matches[2]; $txt = $Matches[1] + '  ' + $Matches[3] }
        $rtb.SelectionStart = $rtb.TextLength
        $rtb.SelectionLength = 0
        $rtb.SelectionColor = $script:Colors[$lvl]
        $rtb.AppendText($txt + "`r`n")
        $rtb.ScrollToCaret()
        $line = ''
    }
    if ($script:Sync.Pct -ne $bar.Value) { $bar.Value = [Math]::Min(100, [Math]::Max(0, $script:Sync.Pct)) }
    if ($script:Sync.PctText) { $lblStatus.Text = $script:Sync.PctText }
    if ($script:Sync.Done) {
        $script:Timer.Stop()
        $script:Sync.Done = $false
        $script:Sync.PctText = ''
        if ($script:Sync.Result -eq 'ok') {
            $lblMode.Text = '上一次任务：成功'
            $lblStatus.Text = '完成'
            $bar.Value = 100
            $null = [System.Windows.Forms.MessageBox]::Show('全部步骤成功。', '完成', 'OK', 'Information')
        } else {
            $lblMode.Text = '上一次任务：失败'
            $lblStatus.Text = '已停止'
            $null = [System.Windows.Forms.MessageBox]::Show((('停止原因：' + $script:Sync.Why) + "`n`n日志最后一行是原因，可点【导出诊断】。"), '已停止', 'OK', 'Warning')
        }
        $script:Timer.Start()
    }
})
$script:Timer.Start()

$null = $form.ShowDialog()
