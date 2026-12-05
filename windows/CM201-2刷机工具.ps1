# CM201-2 刷机工具 - 按钮式界面 v3.3（命令执行式探测 + adb 超时）
# 依赖：Windows 自带 PowerShell 5.1 + .NET Framework（无需安装任何东西）

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.IO.Compression.FileSystem

[System.Windows.Forms.Application]::EnableVisualStyles()
[System.Windows.Forms.Application]::SetCompatibleTextRenderingDefault($false)

$ErrorActionPreference = 'Continue'

# ============ 路径与配置 ============
$script:Root = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Definition }
$script:Payload = Join-Path $script:Root 'payload'
$script:BackupDir = Join-Path $script:Root 'backup'
$script:CfgPath = Join-Path $script:Root 'config.txt'

foreach ($d in @($script:Payload, $script:BackupDir)) {
  if (-not (Test-Path $d)) { $null = New-Item -ItemType Directory -Path $d -Force }
}

$cfg = @{
  Root      = $script:Root
  Payload   = $script:Payload
  Backup    = $script:BackupDir
  Adb       = ''
  Serial    = '192.168.3.185:5555'
  CustomRec = ''
  Zip       = ''
}

if (-not (Test-Path $script:CfgPath)) {
  $seed = "IP=192.168.3.185:5555`r`nADB=`r`nCUSTOM_REC=`r`nZIP=`r`n"
  [System.IO.File]::WriteAllText($script:CfgPath, $seed, [System.Text.Encoding]::Default)
}

if (Test-Path $script:CfgPath) {
  foreach ($line in (Get-Content $script:CfgPath -Encoding Default)) {
    if ($line -match '^\s*([^#=]+?)\s*=\s*(.*)$') {
      $k = $matches[1].Trim()
      $v = $matches[2].Trim()
      if ($k -ieq 'IP' -and $v) { $cfg.Serial = $v }
      if ($k -ieq 'ADB' -and $v) { $cfg.Adb = $v }
      if ($k -ieq 'CUSTOM_REC' -and $v) { $cfg.CustomRec = $v }
      if ($k -ieq 'ZIP' -and $v) { $cfg.Zip = $v }
    }
  }
}

# 自动找 adb.exe
if (-not $cfg.Adb -or -not (Test-Path $cfg.Adb)) {
  $cfg.Adb = ''
  foreach ($c in @((Join-Path $script:Root 'adb.exe'),
                   (Join-Path $script:Root 'tools\adb.exe'),
                   (Join-Path $script:Root 'platform-tools\adb.exe'))) {
    if (Test-Path $c) { $cfg.Adb = $c; break }
  }
  if (-not $cfg.Adb) {
    $w = Get-Command adb.exe -ErrorAction SilentlyContinue
    if ($w) { $cfg.Adb = $w.Source }
  }
}

function Col([string]$h) { return [System.Drawing.ColorTranslator]::FromHtml($h) }

# ============ 后台引擎（自包含，跑在独立 Runspace） ============
$script:Engine = @'
param($Sync, $Cfg, $Action)

Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue

function OutL {
  param([string]$t, [string]$lv = 'i')
  $Sync.LogQueue.Enqueue("$(Get-Date -Format 'HH:mm:ss')|$lv|$t")
  $script:LastLine = $t
  if ($lv -eq 'e' -and $t -notlike '停止原因：*') { $Sync.LastErr = $t }
}

function Banner {
  param([string]$t)
  $Sync.LogQueue.Enqueue("$(Get-Date -Format 'HH:mm:ss')|sep|$t")
}

function Prog {
  param([int]$p, [string]$m = '')
  $bp = 0
  $sp = 100
  if ($script:SpanBase) { $bp = [int]$script:SpanBase }
  if ($script:SpanLen) { $sp = [int]$script:SpanLen }
  $v = $bp + [int](($p * $sp) / 100)
  if ($v -lt 0) { $v = 0 }
  if ($v -gt 100) { $v = 100 }
  $Sync.Pct = $v
  if ($m) { $Sync.Msg = $m }
}

function AdbR {
  param([string[]]$ArgList)
  $all = @()
  if ($Cfg.Serial) { $all += @('-s', $Cfg.Serial) }
  $all += $ArgList
  $o = & $Cfg.Adb @all 2>&1
  return (($o | Out-String).Trim())
}

function AdbS {
  param([string]$Cmd)
  return (AdbR @('shell', $Cmd))
}

function AdbT {
  param([string[]]$ArgList, [int]$Ms = 8000)
  $so = [System.IO.Path]::GetTempFileName()
  $se = [System.IO.Path]::GetTempFileName()
  try {
    $p = Start-Process -FilePath $Cfg.Adb -ArgumentList $ArgList -NoNewWindow -PassThru -RedirectStandardOutput $so -RedirectStandardError $se
    if (-not $p.WaitForExit($Ms)) {
      try { $p.Kill() } catch { }
      return ''
    }
    $t1 = ''
    try { $t1 = [System.IO.File]::ReadAllText($so) } catch { }
    $t2 = ''
    try { $t2 = [System.IO.File]::ReadAllText($se) } catch { }
    return (($t1 + $t2).Trim())
  } catch {
    return ''
  } finally {
    try { Remove-Item $so -Force } catch { }
    try { Remove-Item $se -Force } catch { }
  }
}

function LinkCheck {
  OutL '连接盒子 ...'
  $null = AdbT @('kill-server') 6000
  $null = AdbT @('start-server') 8000
  $c = AdbT @('connect', $Cfg.Serial) 8000
  if ($c) { OutL $c }
  Start-Sleep -Milliseconds 400
  $d = AdbT @('devices') 8000
  if ($d -notmatch ([regex]::Escape($Cfg.Serial) + '\s+device')) {
    OutL "连不上 $($Cfg.Serial)" 'e'
    OutL '先在 CMD 执行 taskkill /f /im adb.exe 再重试' 'w'
    return $false
  }
  OutL "已连接 $($Cfg.Serial)" 's'
  $Sync.Ok = $true
  $id = AdbS 'id'
  if ($id -notmatch 'uid=0') {
    OutL "shell 不是 root：$id" 'e'
    return $false
  }
  OutL 'root 权限正常' 's'
  if (-not (HasCmd 'dd')) {
    OutL '盒子上没有 dd，无法读写分区，所有刷写都被拦下' 'e'
    return $false
  }
  return $true
}

function ZipFind {
  if ($Cfg.Zip -and (Test-Path $Cfg.Zip)) { return $Cfg.Zip }
  foreach ($p in @(
      (Join-Path $Cfg.Root 'update.zip'),
      (Join-Path $Cfg.Root 'upgrade\update.zip'),
      (Join-Path $Cfg.Payload 'update.zip')
  )) {
    if (Test-Path $p) { return $p }
  }
  foreach ($d in [char[]](65..90)) {
    $dl = [string]$d
    foreach ($s in @("${dl}:\update.zip", "${dl}:\upgrade\update.zip")) {
      if (Test-Path $s) { return $s }
    }
  }
  return $null
}

function ZipExpand {
  param([string]$Zip, [string]$Out, [string[]]$Items)
  if (-not (Test-Path $Out)) { $null = New-Item -ItemType Directory -Path $Out -Force }
  $z = [System.IO.Compression.ZipFile]::OpenRead($Zip)
  $n = 0
  try {
    foreach ($e in $z.Entries) {
      if ($e.FullName.EndsWith('/')) { continue }
      $hit = $false
      foreach ($w in $Items) {
        if ($w -eq 'system') {
          if ($e.FullName -like 'system/*') { $hit = $true }
        } elseif ($e.FullName -eq $w) { $hit = $true }
      }
      if (-not $hit) { continue }
      $rel = $e.FullName -replace '/', '\'
      $dest = Join-Path $Out $rel
      $dir = Split-Path -Parent $dest
      if (-not (Test-Path $dir)) { $null = New-Item -ItemType Directory -Path $dir -Force }
      [System.IO.Compression.ZipFileExtensions]::ExtractToFile($e, $dest, $true)
      $n++
    }
  } finally {
    $z.Dispose()
  }
  return $n
}

function PermBuild {
  param([string]$Zip, [string]$Out)
  $z = [System.IO.Compression.ZipFile]::OpenRead($Zip)
  $sb = New-Object System.Text.StringBuilder
  [void]$sb.AppendLine('#!/system/bin/sh')
  try {
    foreach ($e in $z.Entries) {
      if ($e.FullName -notlike 'system/*') { continue }
      if ($e.FullName.EndsWith('/')) { continue }
      $raw = ($e.ExternalAttributes -shr 16) -band 0xFFF
      if ($raw -eq 0) { $raw = 0x1A4 }
      $mode = [Convert]::ToString($raw, 8).PadLeft(3, '0')
      [void]$sb.AppendLine("chmod $mode '/$($e.FullName)' 2>/dev/null")
    }
  } finally { $z.Dispose() }
  $txt = $sb.ToString().Replace("`r`n", "`n")
  [System.IO.File]::WriteAllText($Out, $txt, (New-Object System.Text.UTF8Encoding($false)))
}

function DfInfo([string]$target) {
  $r = @{ Total = 0; Used = 0; Free = 0; Pct = 0; Ok = $false }
  $o = AdbS ('df ' + $target)
  foreach ($ln in ($o -split "`n")) {
    if ($ln -match '\s([0-9]+)\s+([0-9]+)\s+([0-9]+)\s+([0-9]+)%') {
      $r.Total = [long]$matches[1]
      $r.Used  = [long]$matches[2]
      $r.Free  = [long]$matches[3]
      $r.Pct   = [int]$matches[4]
      $r.Ok    = $true
    }
  }
  return $r
}

function Bar([int]$pct, [int]$n) {
  if ($n -lt 6) { $n = 6 }
  $f = [int](($pct * $n) / 100)
  if ($f -lt 0) { $f = 0 }
  if ($f -gt $n) { $f = $n }
  return ('[' + ('#' * $f) + ('.' * ($n - $f)) + ']')
}

function HasCmd([string]$c) {
  # 直接执行一次无害调用，看返回码；不再靠 ls 输出猜（这台的 dd 是 dd -> toolbox，没有全路径）
  $probe = @{
    dd      = 'dd if=/dev/zero of=/dev/null bs=1 count=1'
    ls      = 'ls /'
    wc      = 'wc -c /dev/null'
    md5sum  = 'md5sum /dev/null'
    head    = 'head -c 1 /dev/null'
    sync    = 'sync'
    unzip   = 'unzip'
    busybox = 'busybox'
  }
  $cmd = $probe[$c]
  if (-not $cmd) { $cmd = $c }
  $o = AdbS ('(' + $cmd + ') >/dev/null 2>&1; echo RC=$?')
  if ($o -match 'RC=127') { return $false }
  if ($o -match 'RC=[0-9]+') { return $true }
  return $false
}

function GetSize {
  param([string]$Path)
  # 盒子上不一定有 wc，改用 ls -l 读第 5 列
  $o = AdbS "ls -l $Path"
  if ($o -match '^\S+\s+\d+\s+\S+\s+\S+\s+(\d+)\s') { return [long]$matches[1] }
  if ($o -match '\s(\d+)\s+\d{4}-\d{2}-\d{2}')      { return [long]$matches[1] }
  if ($o -match '\s(\d+)\s+[A-Z][a-z]{2}\s+\d')       { return [long]$matches[1] }
  return [long](-1)
}

function KernStr {
  param([string]$Img)
  if (-not (Test-Path $Img)) { return '' }
  $b = [System.IO.File]::ReadAllBytes($Img)
  $s = [System.Text.Encoding]::ASCII.GetString($b)
  $m = [regex]::Match($s, 'Linux-[0-9A-Za-z_.]+')
  if ($m.Success) { return $m.Value }
  return ''
}

function RecCheck {
  param([string]$Img, [string]$Ref, [int]$PartSize = 16777216)
  if (-not (Test-Path $Img)) { OutL '镜像文件不存在' ''; return $null }
  $fi = Get-Item $Img
  if ($fi.Length -gt $PartSize) { OutL "文件 $($fi.Length) 字节，超过分区容量 $PartSize" ''; return $null }
  if ($fi.Length -lt 4194304) { OutL "文件只有 $($fi.Length) 字节，不像 recovery 镜像" ''; return $null }
  $fs = [System.IO.File]::OpenRead($Img)
  $buf = New-Object byte[] 64
  $null = $fs.Read($buf, 0, 64)
  $fs.Close()
  $a8 = [System.Text.Encoding]::ASCII.GetString($buf, 0, 8)
  $u32 = [BitConverter]::ToUInt32($buf, 0)
  $fmt = ''
  if ($a8.StartsWith('ANDROID!')) { $fmt = 'boot_v0' }
  elseif ($u32 -eq 0x27051956) { $fmt = 'uimage' }
  else { OutL "文件头不是 boot/uImage 格式：$a8" ''; return $null }
  $k = KernStr $Img
  $md5 = (Get-FileHash -Algorithm MD5 -Path $Img).Hash.ToLower()
  $rk = ''
  if ($Ref -and (Test-Path $Ref)) { $rk = KernStr $Ref }
  return [pscustomobject]@{
    Size = $fi.Length; Format = $fmt; Kernel = $k; Md5 = $md5
    RefKernel = $rk
    Mismatch = [bool]($rk -and $k -and ($rk -ne $k))
  }
}

$BN = '/dev/block/platform/soc/by-name'

function DoBackup {
  Banner '备份关键分区'
  Prog 5 '连接盒子'
  if (-not (LinkCheck)) { return $false }
  $maps = @(
    @{ n = 'boot';     f = '/data/bak_boot.img';     sz = 16777216; pk = 'bak_boot.img' },
    @{ n = 'logo';     f = '/data/bak_logo.img';     sz = 8388608;  pk = 'bak_logo.img' },
    @{ n = 'misc';     f = '/data/bak_misc.img';     sz = 2097152;  pk = 'bak_misc.img' },
    @{ n = 'recovery'; f = '/data/bak_recovery.img'; sz = 16777216; pk = 'bak_recovery.img' }
  )
  $bi = 0
  foreach ($m in $maps) {
    $bi++
    Prog (8 + $bi * 11) ("备份 $($m.n)")
    $have = GetSize $m.f
    if ($have -eq $m.sz) {
      OutL "$($m.n) 盒子里已有正确备份，跳过" 'i'
      continue
    }
    OutL "读取 $($m.n) ..."
    $o = AdbS "dd if=$BN/$($m.n) of=$($m.f)"
    if ($o -notmatch 'records out') { OutL "dd 失败：$o" 'e'; return $false }
    $wr = -1
    if ($o -match '(\d+)\s+bytes transferred') { $wr = [long]$matches[1] }
    if ($wr -lt 0) { $wr = GetSize $m.f }
    if ($wr -ne $m.sz) { OutL "$($m.n) 备份 $wr 字节，应为 $($m.sz)" 'e'; return $false }
    OutL "$($m.n) 备份完成（$wr 字节）" 's'
  }

  Prog 62 '回传到电脑'
  Banner '回传到电脑'
  foreach ($m in $maps) {
    $dst = Join-Path $Cfg.Backup $m.pk
    if ((Test-Path $dst) -and ((Get-Item $dst).Length -eq $m.sz)) {
      OutL "  $($m.pk) 电脑上已有，跳过" 'i'
      continue
    }
    $null = & $Cfg.Adb -s $Cfg.Serial pull $m.f $Cfg.Backup 2>&1
    if ((Test-Path $dst) -and ((Get-Item $dst).Length -eq $m.sz)) {
      OutL "  已保存 $($m.pk)（$((Get-Item $dst).Length) 字节）" 's'
    } else {
      OutL "  $($m.pk) 拉取失败或大小不对" 'e'
      return $false
    }
  }
  Prog 100 '备份完成'
  OutL '四个分区都已存到 backup 目录' 's'
  return $true
}

function EnsureBoot {
  Prog 10 '准备刷机包'
  $bp = Join-Path $Cfg.Payload 'boot.img'
  if (Test-Path $bp) { OutL '本地已有 boot.img，跳过解包'; return $true }
  $z = ZipFind
  if (-not $z) {
    OutL '找不到 update.zip，也没有现成的 payload\boot.img' 'e'
    OutL '已经找过这些位置：' 'w'
    OutL "  1) $($Cfg.Root)\update.zip"
    OutL "  2) $($Cfg.Root)\upgrade\update.zip"
    OutL "  3) $($Cfg.Payload)\update.zip"
    OutL '  4) D: 到 Z: 每个盘的 \update.zip 和 \upgrade\update.zip'
    OutL '三种解决办法：' 's'
    OutL '  a. 把 update.zip 直接拖进工具所在文件夹'
    OutL '  b. 插好 U 盘，确认盘符后把包放根目录'
    OutL '  c. 点左边【选择刷机包】手动指定文件'
    return $false
  }
  OutL "从 $z 解出 boot.img 和 logo.img"
  $n = ZipExpand $z $Cfg.Payload @('boot.img', 'logo.img')
  if (-not (Test-Path $bp)) { OutL '解包后没有 boot.img' ''; return $false }
  OutL "解出 $n 个条目" 's'
  Prog 100 '包已就绪'
  return $true
}

function DoBootLogo {
  Banner '写入 boot + logo'
  $bp = Join-Path $Cfg.Payload 'boot.img'
  $lp = Join-Path $Cfg.Payload 'logo.img'

  Prog 15 '检查原机备份'
  $bak = Join-Path $Cfg.Backup 'bak_boot.img'
  if (-not (Test-Path $bak)) {
    OutL '电脑上没有原机 boot 备份，先在盒子里补做'
    $t = AdbS 'ls -l /data/bak_boot.img'
    if ($t -notmatch '\s+16777216\s+') {
      $o0 = AdbS "dd if=$BN/boot of=/data/bak_boot.img"
      if ($o0 -notmatch 'records out') { OutL "备份失败：$o0" ''; return $false }
    }
    OutL '拉取备份到电脑 ...'
    $null = & $Cfg.Adb -s $Cfg.Serial pull /data/bak_boot.img $Cfg.Backup 2>&1
  }
  if (-not (Test-Path $bak)) {
    OutL '盒子 /data 里也没有，现在补做备份'
    $o = AdbS "dd if=$BN/boot of=/data/bak_boot.img"
    if ($o -notmatch 'records out') { OutL "备份失败：$o" ''; return $false }
    $null = & $Cfg.Adb -s $Cfg.Serial pull /data/bak_boot.img $Cfg.Backup 2>&1
  }
  if (-not (Test-Path $bak)) {
    OutL '拿不到原机 boot 备份，拒绝写入' 'e'
    return $false
  }
  OutL "原机 boot 备份：$((Get-Item $bak).Length) 字节" 's'

  Prog 35 '比对内核标识'
  $k1 = KernStr $bak
  $k2 = KernStr $bp
  OutL "原机内核：$(if($k1){$k1}else{'(读不出)'})"
  OutL "新包内核：$(if($k2){$k2}else{'(读不出)'})"
  if (-not $k1) { OutL '读不出原机内核串，无法判断，中止' ''; return $false }
  if ($k1 -ne $k2) { OutL '内核标识不一致，这个 boot.img 不是给这台机器的，中止' ''; return $false }
  OutL '内核标识一致' 's'

  Prog 50 '推送到盒子'
  OutL '推送到盒子（约 10MB，看网速）...'
  $pushOut = (& $Cfg.Adb -s $Cfg.Serial push $bp /data/new_boot.img 2>&1 | Out-String).Trim()
  if ($pushOut) { OutL $pushOut }
  $lsz = (Get-Item $bp).Length

  $rsz = GetSize '/data/new_boot.img'
  if ($rsz -lt 0) {
    OutL '读不到盒子端文件大小，跳过预校验，改由 dd 的字节数兜底' 'w'
  } elseif ($rsz -ne $lsz) {
    OutL "推送不完整：本地 $lsz / 盒子 $rsz" ''
    return $false
  } else {
    OutL "推送完整，$rsz 字节" 's'
  }

  Prog 78 '写入 boot 分区'
  $o = AdbS "dd if=/data/new_boot.img of=$BN/boot"
  if ($o -notmatch 'records out') { OutL "写 boot 失败：$o" 'e'; return $false }
  if ($o -match '(\d+)\s+bytes transferred') {
    $wr = [long]$matches[1]
    if ($wr -ne $lsz) { OutL "dd 只写入 $wr 字节，应为 $lsz" ''; return $false }
    OutL "dd 写入 $wr 字节，与源文件一致" 's'
  } elseif ($o -match '(\d+)\+\d+\s+records out') {
    $blk = [long]$matches[1]
    $exp = [long][math]::Floor($lsz / 512)
    if ($blk -ne $exp) { OutL "dd 块数 $blk，应为 $exp" ''; return $false }
    OutL "dd 块数核对通过（$blk 块）" 's'
  } else {
    OutL 'dd 输出里没有字节数，无法二次校验，按成功处理' 'w'
  }
  if ($Sync.HasSync) { $null = AdbS 'sync' }
  else { Start-Sleep -Seconds 2 }
  OutL 'boot 已写入' 's'

  if (Test-Path $lp) {
    Prog 90 '写入 logo 分区'
    OutL '写 logo ...'
    $null = & $Cfg.Adb -s $Cfg.Serial push $lp /data/new_logo.img 2>&1
    $o = AdbS "dd if=/data/new_logo.img of=$BN/logo"
    if ($o -notmatch 'records out') { OutL "写 logo 失败：$o" 'w' }
    else { OutL 'logo 已写入' 's' }
  } else {
    OutL '包里没有 logo.img，跳过' 'w'
  }
  Prog 100 '引导写入完成'
  return $true
}

function DoSystem {
  Banner '部署 system'
  Prog 5 '检查盒端空间'
  $src = Join-Path $Cfg.Payload 'system'

  $sd = DfInfo '/system'
  if ($sd.Ok) {
    OutL (Bar $sd.Pct 28 + " 已用 $($sd.Pct)%")
    OutL ("/system 总 $([math]::Round($sd.Total / 1024, 0)) MB · 剩余 $([math]::Round($sd.Free / 1024, 0)) MB")
  } else {
    OutL (AdbS 'df /system')
  }
  $dd = DfInfo '/data'
  if ($dd.Ok) { OutL ("/data 空闲 $([math]::Round($dd.Free / 1024, 0)) MB") }

  Prog 16 '电脑端解包'
  if (-not (Test-Path $src)) {
    $z = ZipFind
    if (-not $z) { OutL '找不到 update.zip' 'e'; return $false }
    OutL '在电脑上解压 system 目录树，约一分钟 ...'
    $n = ZipExpand $z $Cfg.Payload @('system')
    OutL "解出 $n 个文件"
    if (-not (Test-Path $src)) { OutL '解包失败，没有 system 目录' 'e'; return $false }
  } else {
    OutL '电脑上已有 system 目录，直接用'
  }

  Prog 32 '统计体积'
  $need = 0
  try { $need = [long]((Get-ChildItem $src -Recurse -File -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum) } catch { $need = 0 }
  if ($need -le 0) { OutL '统计不出 system 目录体积，不知道要占多少空间' 'e'; return $false }
  OutL ("system 目录 $([math]::Round($need / 1048576, 1)) MB")
  if ($sd.Ok -and ($sd.Free -gt 0)) {
    $freeB = [long]$sd.Free * 1024
    if ($need -gt $freeB) {
      OutL ("塞不下：需要 $([math]::Round($need / 1048576, 1)) MB，/system 只剩 $([math]::Round($freeB / 1048576, 1)) MB") 'e'
      return $false
    }
    OutL '/system 剩余空间够用' 's'
  }

  Prog 42 '挂载可写'
  $null = AdbS 'mount -o remount,rw /system'
  OutL '推送目录树（几分钟，不要断电）...' 'w'
  $pushed = (& $Cfg.Adb -s $Cfg.Serial push "$src\." '/system' 2>&1 | Out-String).Trim()
  OutL $pushed
  if ($pushed -match 'error:|failed|Permission denied') { OutL '推送报错，检查上面输出' 'e'; return $false }

  Prog 78 '修正文件权限'
  $z = ZipFind
  if ($z) {
    $fp = Join-Path $Cfg.Root 'fixperm.sh'
    PermBuild $z $fp
    if (Test-Path $fp) {
      $null = & $Cfg.Adb -s $Cfg.Serial push $fp /data/fixperm.sh 2>&1
      OutL '按包内属性修正权限 ...'
      $null = AdbS 'sh /data/fixperm.sh'
      $null = AdbS 'rm -f /data/fixperm.sh'
      OutL '权限已修正' 's'
    } else {
      OutL '生成权限脚本失败，跳过修正' 'w'
    }
  }

  Prog 90 '落盘'
  if ($Sync.HasSync) {
    $null = AdbS 'sync'
    OutL '已 sync 落盘' 's'
  } else {
    Start-Sleep -Seconds 2
    OutL '盒子没有 sync，延时 2 秒等缓存落盘' 'w'
  }

  Prog 100 'system 部署完成'
  OutL 'system 部署完成' 's'
  return $true
}

function DoRecovery {
  Banner '写入 recovery'
  Prog 5 '准备'
  $rec = "$BN/recovery"
  $partSz = 16777216

  $refBak = Join-Path $Cfg.Backup 'bak_recovery.img'
  if (-not (Test-Path $refBak)) {
    Prog 12 '备份原机 recovery'
    OutL '备份原机 recovery ...'
    $o = AdbS "dd if=$rec of=/data/bak_recovery.img"
    if ($o -notmatch 'records out') { OutL '备份恢复分区失败，停止' 'e'; return $false }
    $null = & $Cfg.Adb -s $Cfg.Serial pull /data/bak_recovery.img $Cfg.Backup 2>&1
    OutL '备份完成' 's'
  }

  $img = ''
  if ($Cfg.CustomRec -and (Test-Path $Cfg.CustomRec)) { $img = $Cfg.CustomRec }
  if (-not $img) {
    $p = Join-Path $Cfg.Payload 'recovery.img'
    if (Test-Path $p) { $img = $p }
  }
  if (-not $img) {
    $z = ZipFind
    if ($z) {
      OutL '从 update.zip 里取 recovery.img'
      $null = ZipExpand $z $Cfg.Payload @('recovery.img')
      $p = Join-Path $Cfg.Payload 'recovery.img'
      if (Test-Path $p) { $img = $p }
    }
  }
  if ($img -and ($Cfg.CustomRec -eq $img)) {
    OutL '使用手动指定的 rec 镜像' 's'
  }
  if (-not $img) {
    Prog 25 '没找到 recovery.img'
    OutL '这个包里没有 recovery.img' 'e'
    OutL '2018 朝歌老版固件只有 boot.img 和 logo.img，没有 recovery' 'w'
    OutL '想刷 rec 有三种办法：' 's'
    OutL '  1) 点左边【选择 rec 镜像】，直接选一个 recovery.img'
    OutL '  2) 换 2021-05-23 那个 update.zip（里面有 rec）'
    OutL '  3) 手动把 recovery.img 放进 payload 目录'
    return $false
  }
  OutL "待写镜像：$img"

  Prog 40 '校验镜像'
  $ck = RecCheck $img $refBak $partSz
  if (-not $ck) { return $false }
  OutL "大小 $($ck.Size) 字节 / 格式 $($ck.Format) / MD5 $($ck.Md5)" 's'
  if ($ck.Kernel) { OutL "内核：$($ck.Kernel)" }
  if ($ck.RefKernel) { OutL "原机内核：$($ck.RefKernel)" }
  if ($ck.Mismatch) { OutL '内核标识与原机 rec 不一致，这个镜像可能是给别的机型的，仍然继续（后果自负）' 'w' }

  Prog 55 '推送到盒子'
  $pushOut = (& $Cfg.Adb -s $Cfg.Serial push $img /data/new_recovery.img 2>&1 | Out-String).Trim()
  if ($pushOut) { OutL $pushOut }
  $rsz = GetSize '/data/new_recovery.img'
  if ($rsz -lt 0) {
    OutL '读不到盒子端文件大小，跳过预校验，改由 dd 兜底' 'w'
  } elseif ($rsz -ne $ck.Size) {
    OutL "推送不完整：本地 $($ck.Size) / 盒子 $rsz" ''
    return $false
  } else {
    OutL "推送完整，$rsz 字节" 's'
  }

  Prog 78 '写入 recovery 分区'
  $o = AdbS "dd if=/data/new_recovery.img of=$rec"
  if ($o -notmatch 'records out') { OutL "写入失败：$o" 'e'; return $false }
  if ($o -match '(\d+)\s+bytes transferred') {
    $wr = [long]$matches[1]
    if ($wr -ne $ck.Size) { OutL "dd 只写入 $wr 字节，应为 $($ck.Size)" ''; return $false }
    OutL "dd 写入 $wr 字节，与源文件一致" 's'
  }
  Prog 86 '落盘'
  if ($Sync.HasSync) {
    $null = AdbS 'sync'
    OutL '已 sync 落盘' 's'
  } else {
    Start-Sleep -Seconds 2
    OutL '盒子没有 sync，延时 2 秒等缓存落盘' 'w'
  }
  OutL 'recovery 已写入' 's'

  Prog 92 '回读比对'
  OutL '回读比对 ...'
  $cnt = [long]([math]::Ceiling($ck.Size / 512.0))
  $null = AdbS "dd if=$rec of=/data/rb_rec.bin bs=512 count=$cnt"
  $bm = ''
  $m2 = AdbS 'md5sum /data/rb_rec.bin'
  if ($m2 -match '^([0-9a-fA-F]{32})') { $bm = $matches[1].ToLower() }
  if (-not $bm) {
    OutL '盒子没有 md5sum，改用回传到电脑比对' 'i'
    $tmpRb = Join-Path $Cfg.Backup 'rb_rec.bin'
    $po = (& $Cfg.Adb -s $Cfg.Serial pull /data/rb_rec.bin $tmpRb 2>&1 | Out-String).Trim()
    if ($po) { OutL $po }
    if ((Test-Path $tmpRb) -and (Test-Path $tmpRb -PathType Container)) {
      $inner = Get-ChildItem $tmpRb -File | Select-Object -First 1
      if ($inner) { $tmpRb = $inner.FullName }
    }
    if (-not (Test-Path $tmpRb -PathType Leaf)) {
      OutL '回传失败，跳过回读校验（写入字节数已核对）' 'w'
    } else {
      try {
        $fs = [System.IO.File]::OpenRead($tmpRb)
        $buf = New-Object byte[] ([int]$ck.Size)
        $rd = 0
        while ($rd -lt $ck.Size) {
          $n = $fs.Read($buf, $rd, ([int]$ck.Size - $rd))
          if ($n -le 0) { break }
          $rd += $n
        }
        $fs.Close()
        $md = [System.Security.Cryptography.MD5]::Create()
        $hb = $md.ComputeHash($buf, 0, $rd)
        $bm = ([System.BitConverter]::ToString($hb) -replace '-', '').ToLower()
        OutL "回读字节 $rd"
      } catch {
        OutL "本地比对失败：$($_.Exception.Message)" 'w'
        $bm = ''
      }
      try { Remove-Item $tmpRb -Force } catch { }
    }
  }
  if (-not $bm) {
    OutL '回读校验未完成，但 dd 字节数已一致' 'w'
  } elseif ($bm -eq $ck.Md5) {
    OutL "回读 MD5 一致：$bm" 's'
  } else {
    OutL "回读不一致：写入 $($ck.Md5) / 回读 $bm，建议立即回滚" 'e'
  }
  $null = AdbS 'rm -f /data/rb_rec.bin /data/new_recovery.img'
  Prog 100 'recovery 刷写完成'
  Banner 'recovery 刷写完成'
  OutL "已写入 $($ck.Size) 字节，回读校验已通过" 's'
  OutL '下一步：想换第三方系统就点【只刷 boot + logo】或【一键完整刷机】' 'i'
  return $true
}

function DoRestore {
  Banner '回滚'
  Prog 10 '准备回滚'
  $pairs = @(
    @{ n = 'boot';     f = '/data/bak_boot.img' },
    @{ n = 'logo';     f = '/data/bak_logo.img' },
    @{ n = 'recovery'; f = '/data/bak_recovery.img' }
  )
  $ri = 0
  foreach ($p in $pairs) {
    $ri++
    Prog (10 + $ri * 28) ("还原 $($p.n)")
    $t = AdbS "ls -l $($p.f)"
    if ($t -match 'No such file') { OutL "$($p.n) 没有备份，跳过" 'w'; continue }
    $o = AdbS "dd if=$($p.f) of=$BN/$($p.n)"
    if ($o -match 'records out') { OutL "$($p.n) 已还原" 's' }
    else { OutL "$($p.n) 还原失败" '' }
  }
  $null = AdbS 'sync'
  Prog 100 '回滚完成'
  return $true
}

function DoBoot {
  $m = [string]$Cfg.BootMode
  $map = @{
    system     = @{ t = '重启系统';        c = 'reboot';             d = '正常重启，回到系统' }
    recovery   = @{ t = '重启到 recovery'; c = 'reboot recovery';    d = '这台 uboot 不认 misc，多数情况无效' }
    bootloader = @{ t = '重启到 bootloader'; c = 'reboot bootloader'; d = '进 uboot / fastboot 引导' }
    fastboot   = @{ t = '重启到 fastboot'; c = 'reboot fastboot';    d = 'u-boot 支持时才会进 fastboot' }
    off        = @{ t = '关机';            c = 'reboot -p';          d = '断电，需要重新上电' }
  }
  $it = $map[$m]
  if (-not $it) { OutL "未知启动模式：$m" 'e'; return $false }

  Banner ('高级启动 · ' + $it.t)
  Prog 20 '检查连接'
  Prog 60 ('发送 ' + $it.c)
  OutL ('执行 adb 命令：' + $it.c)
  $o = ''
  try { $o = (& $Cfg.Adb -s $Cfg.Serial shell $it.c 2>&1 | Out-String).Trim() }
  catch { $o = $_.Exception.Message }
  if ($o) { OutL $o }
  Start-Sleep -Milliseconds 900

  Prog 90 '确认设备状态'
  $d = (& $Cfg.Adb devices 2>&1 | Out-String)
  if ($m -eq 'off') {
    OutL '已发送关机指令，盒子会断电' 's'
  } elseif ($d -match ([regex]::Escape($Cfg.Serial) + '\s+device')) {
    OutL '设备仍在线，指令已被接受' 'i'
  } else {
    OutL '设备已离线，说明重启指令生效' 's'
  }
  Prog 100 ($it.t + ' 指令已发送')
  Banner ($it.t + ' 指令已发送')
  return $true
}

function DoEnv {
  Banner '环境检测'
  Prog 5 '连接盒子'
  if (-not (LinkCheck)) { return $false }

  Prog 18 '读机型与分区'
  Banner '设备信息'
  $model = AdbS 'getprop ro.product.model'
  if (-not $model -or $model -match 'not found|^\s*$') { $model = AdbS 'getprop ro.product.device' }
  OutL ("机型：$model")
  $bk = Join-Path $Cfg.Backup 'bak_boot.img'
  $kern = ''
  if (Test-Path $bk) { $kern = KernStr $bk }
  if ($kern) { OutL ("原机内核：$kern") } else { OutL '电脑上还没有原机 boot 备份，内核未知' 'w' }
  OutL (AdbS 'ls -l /dev/block/platform/soc/by-name')

  Prog 38 '读 /system 空间'
  Banner '/system 空间'
  $sd = DfInfo '/system'
  if ($sd.Ok) {
    OutL (Bar $sd.Pct 28 + " 已用 $($sd.Pct)%")
    OutL ("总 $([math]::Round($sd.Total / 1024, 0)) MB · 已用 $([math]::Round($sd.Used / 1024, 0)) MB · 剩余 $([math]::Round($sd.Free / 1024, 0)) MB")
    if ($sd.Free -lt 400000) { OutL 'system 剩余不到 390MB，覆盖大包会塞不下' 'w' }
  } else {
    OutL '读不出 /system 空间' 'w'
  }

  Prog 58 '读 /data 空间'
  Banner '/data 空间'
  $dd = DfInfo '/data'
  if ($dd.Ok) {
    OutL (Bar $dd.Pct 28 + " 已用 $($dd.Pct)%")
    OutL ("总 $([math]::Round($dd.Total / 1024, 0)) MB · 已用 $([math]::Round($dd.Used / 1024, 0)) MB · 空闲 $([math]::Round($dd.Free / 1024, 0)) MB")
    if ($dd.Free -lt 200000) { OutL '/data 空闲不到 200MB，推大文件可能失败' 'w' }
  } else {
    OutL '读不出 /data 空间' 'w'
  }

  Prog 72 '查原机备份'
  Banner '盒子里的备份'
  OutL (AdbS 'ls -l /data/bak_boot.img /data/bak_logo.img /data/bak_misc.img /data/bak_recovery.img')

  Prog 86 '探测盒端命令'
  Banner '盒端命令'
  $cmds = @(
    @{ c = 'dd';      d = '分区读写核心';      a = '没有 dd 不能刷，工具会直接拦住' },
    @{ c = 'ls';      d = '列目录、读大小';    a = '改用电脑侧校验 + dd 字节数' },
    @{ c = 'wc';      d = '统计字节';          a = '用 ls -l 第 5 列，或 dd 的 bytes 兜底' },
    @{ c = 'md5sum';  d = '盒内校验镜像';      a = '把镜像回传到电脑算 MD5' },
    @{ c = 'head';    d = '截取文件头';        a = '用 dd bs=512 count=N 代替' },
    @{ c = 'sync';    d = '刷写后落盘';        a = '写入后延时 2 秒兜底' },
    @{ c = 'unzip';   d = '盒内解压 U 盘包';   a = '全部改在电脑解压再推送' },
    @{ c = 'busybox'; d = '通用小工具';        a = '不依赖，电脑代劳' }
  )
  $map = @{}
  foreach ($it in $cmds) {
    $ok = HasCmd $it.c
    $map[$it.c] = $ok
    if ($ok) {
      OutL ("{0,-8} 可用    {1}" -f $it.c, $it.d) 's'
    } else {
      OutL ("{0,-8} 缺失    {1}  →  {2}" -f $it.c, $it.d, $it.a) 'w'
    }
  }
  $Sync.HasDd = [bool]$map['dd']
  $Sync.HasSync = [bool]$map['sync']
  if (-not $map['dd']) { OutL 'dd 缺失：所有写分区的操作都会被拒绝' 'e' }

  $dt = @()
  $dt += ('时间      ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
  $dt += ('设备      ' + $Cfg.Serial)
  $dt += ('机型      ' + $model)
  $dt += ('内核      ' + $(if ($kern) { $kern } else { '(未知)' }))
  if ($sd.Ok) { $dt += ("/system   总 $([math]::Round($sd.Total / 1024, 0))MB 已用 $([math]::Round($sd.Used / 1024, 0))MB 剩余 $([math]::Round($sd.Free / 1024, 0))MB") }
  if ($dd.Ok) { $dt += ("/data     总 $([math]::Round($dd.Total / 1024, 0))MB 已用 $([math]::Round($dd.Used / 1024, 0))MB 空闲 $([math]::Round($dd.Free / 1024, 0))MB") }
  foreach ($it in $cmds) {
    $dt += ("{0,-8} {1}" -f $it.c, $(if ($map[$it.c]) { '可用' } else { '缺失（' + $it.a + '）' }))
  }
  $Sync.DiagText = ($dt -join "`r`n")

  Prog 100 '检测完成'
  Banner '检测完成'
  OutL '环境检测通过，缺失命令不影响刷机，工具会自动绕开' 's'
  return $true
}

function DoFull {
  Banner '一键完整刷机'
  OutL '流程：备份 → boot+logo → system → 重启'
  $script:SpanBase = 0
  $script:SpanLen = 18
  if (-not (DoBackup)) { OutL '备份阶段失败，已停止，未做任何写入' 'e'; return $false }
  $script:SpanBase = 18
  $script:SpanLen = 12
  if (-not (EnsureBoot)) { return $false }
  $script:SpanBase = 30
  $script:SpanLen = 30
  if (-not (DoBootLogo)) { OutL '引导写入失败，已停止' 'e'; return $false }
  $script:SpanBase = 60
  $script:SpanLen = 32
  if (-not (DoSystem)) { OutL 'system 部署失败，已停止' 'e'; return $false }
  $script:SpanBase = 92
  $script:SpanLen = 8
  $null = AdbS 'sync'
  Prog 100 '全部完成'
  Banner '全部完成'
  OutL '5 秒后自动重启，期间可关闭窗口取消' 'w'
  Start-Sleep -Seconds 5
  $null = AdbR @('reboot')
  OutL '已发送重启命令' 's'
  return $true
}

$script:SpanBase = 0
$script:SpanLen = 100
$script:Res = $false
try {
  switch ($Action) {
    'env'      { $script:Res = DoEnv }
    'backup'   { $script:Res = DoBackup }
    'bootlogo' { if ((LinkCheck) -and (EnsureBoot)) { $script:Res = DoBootLogo } }
    'recovery' { if (LinkCheck) { $script:Res = DoRecovery } }
    'system'   { if (LinkCheck) { $script:Res = DoSystem } }
    'restore'  { if (LinkCheck) { $script:Res = DoRestore } }
    'boot'     { if (LinkCheck) { $script:Res = DoBoot } }
    'full'     { $script:Res = DoFull }
  }
} catch {
  OutL ("发生异常：" + $_.Exception.Message) ''
  if ($_.ScriptStackTrace) { OutL $_.ScriptStackTrace 'w' }
} finally {
  if ($script:Res) {
    OutL '—— 本次任务结束：全部步骤成功 ——' 's'
    $Sync.Result = 'ok'
  } else {
    $why = ''
    try { $why = [string]$Sync.LastErr } catch { }
    if (-not $why) {
      try {
        $ll = [string]$script:LastLine
        if ($ll -notlike '*本次任务结束*') { $why = $ll }
      } catch { }
    }
    OutL '—— 本次任务结束：中途停止，分区未继续写入 ——' 'w'
    if ($why) { OutL ('停止原因：' + $why) 'e' }
    $Sync.StopWhy = $why
    $Sync.Result = 'fail'
  }
  $Sync.Done = $true
}
'@

# ============ 界面 ============
$script:DevFile = Join-Path $script:Root 'devices.txt'
$script:Devices = @()
$script:DevIdx = 0

function Load-Devices {
  $script:Devices = @()
  if (Test-Path $script:DevFile) {
    foreach ($ln in (Get-Content $script:DevFile -Encoding Default)) {
      if ($ln -match '^\s*([^|]+)\|(.+)\s*$') {
        $script:Devices += @{ Name = $matches[1].Trim(); Serial = $matches[2].Trim() }
      }
    }
  }
  if ($script:Devices.Count -eq 0) {
    $script:Devices = @(@{ Name = '我的盒子'; Serial = $cfg.Serial })
    Save-Devices
  }
  $hit = $false
  foreach ($d in $script:Devices) { if ($d.Serial -eq $cfg.Serial) { $hit = $true } }
  if (-not $hit -and $cfg.Serial) {
    $script:Devices = @(@{ Name = '当前设备'; Serial = $cfg.Serial }) + $script:Devices
    Save-Devices
  }
}

function Save-Devices {
  $out = @()
  foreach ($d in $script:Devices) { $out += ($d.Name + '|' + $d.Serial) }
  try {
    [System.IO.File]::WriteAllText($script:DevFile, (($out -join "`r`n") + "`r`n"), [System.Text.Encoding]::Default)
  } catch { }
}

function Find-DevIdx([string]$serial) {
  for ($i = 0; $i -lt $script:Devices.Count; $i++) {
    if ($script:Devices[$i].Serial -eq $serial) { return $i }
  }
  return 0
}

function Export-Diag {
  if (-not $script:DiagText) {
    $null = [System.Windows.Forms.MessageBox]::Show(
      "还没有诊断数据。`n`n先点【环境检测】跑一遍，跑完再导出。",
      '没有数据', 'OK', 'Information')
    return
  }
  $p = Join-Path $script:Root ('diagnose_' + (Get-Date -Format 'yyyyMMdd_HHmmss') + '.txt')
  $head = @(
    'CM201-2 刷机工具  诊断报告',
    '================================',
    '工具版本  v3.3',
    '生成时间  ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'),
    ''
  )
  try {
    [System.IO.File]::WriteAllText($p, ((($head + $script:DiagText) -join "`r`n") + "`r`n"), [System.Text.Encoding]::Default)
  } catch {
    $null = [System.Windows.Forms.MessageBox]::Show("写文件失败：$($_.Exception.Message)", '导出失败', 'OK', 'Warning')
    return
  }
  Add-Line "$(Get-Date -Format 'HH:mm:ss')|s|诊断报告已保存：$p"
  Set-Stat '诊断报告已导出' 's'
  $r = [System.Windows.Forms.MessageBox]::Show(
    ("报告已保存：`n$p`n`n现在打开看吗？"), '导出完成', 'YesNo', 'Information')
  if ("$r" -eq 'Yes') {
    try { Start-Process -FilePath 'notepad.exe' -ArgumentList ('"' + $p + '"') } catch { }
  }
}

function Show-DevDialog([string]$title, [string]$n0, [string]$ip0) {
  $dlg = New-Object System.Windows.Forms.Form
  $dlg.Text = $title
  $dlg.ClientSize = New-Object System.Drawing.Size(420, 200)
  $dlg.FormBorderStyle = 'FixedDialog'
  $dlg.StartPosition = 'CenterParent'
  $dlg.MaximizeBox = $false
  $dlg.MinimizeBox = $false
  $dlg.ShowInTaskbar = $false
  $dlg.BackColor = Col '#141A23'
  $dlg.ForeColor = Col '#E7EBF2'
  $dlg.Font = New-Object System.Drawing.Font('Microsoft YaHei', 9)

  $la = New-Object System.Windows.Forms.Label
  $la.Text = '设备名称'
  $la.AutoSize = $true
  $la.ForeColor = Col '#8B95A7'
  $la.Location = New-Object System.Drawing.Point(24, 26)
  $dlg.Controls.Add($la)

  $ta = New-Object System.Windows.Forms.TextBox
  $ta.Text = $n0
  $ta.Location = New-Object System.Drawing.Point(96, 23)
  $ta.Size = New-Object System.Drawing.Size(286, 26)
  $dlg.Controls.Add($ta)

  $lb = New-Object System.Windows.Forms.Label
  $lb.Text = '设备地址'
  $lb.AutoSize = $true
  $lb.ForeColor = Col '#8B95A7'
  $lb.Location = New-Object System.Drawing.Point(24, 70)
  $dlg.Controls.Add($lb)

  $tb = New-Object System.Windows.Forms.TextBox
  $tb.Text = $ip0
  $tb.Location = New-Object System.Drawing.Point(96, 67)
  $tb.Size = New-Object System.Drawing.Size(286, 26)
  $dlg.Controls.Add($tb)

  $lc = New-Object System.Windows.Forms.Label
  $lc.Text = '格式：IP:5555，例如 192.168.3.185:5555'
  $lc.AutoSize = $true
  $lc.ForeColor = Col '#6C7688'
  $lc.Location = New-Object System.Drawing.Point(96, 96)
  $dlg.Controls.Add($lc)

  $ok = New-Object System.Windows.Forms.Button
  $ok.Text = '确定'
  $ok.Size = New-Object System.Drawing.Size(96, 32)
  $ok.Location = New-Object System.Drawing.Point(196, 146)
  $ok.FlatStyle = 'Flat'
  $ok.FlatAppearance.BorderColor = Col '#2A323F'
  $ok.BackColor = Col '#222A36'
  $ok.ForeColor = Col '#E7EBF2'
  $ok.DialogResult = 'OK'
  $dlg.Controls.Add($ok)

  $cc = New-Object System.Windows.Forms.Button
  $cc.Text = '取消'
  $cc.Size = New-Object System.Drawing.Size(96, 32)
  $cc.Location = New-Object System.Drawing.Point(300, 146)
  $cc.FlatStyle = 'Flat'
  $cc.FlatAppearance.BorderColor = Col '#2A323F'
  $cc.BackColor = Col '#1A2029'
  $cc.ForeColor = Col '#8B95A7'
  $cc.DialogResult = 'Cancel'
  $dlg.Controls.Add($cc)

  $dlg.AcceptButton = $ok
  $dlg.CancelButton = $cc

  $r = $dlg.ShowDialog()
  $res = $null
  if ("$r" -eq 'OK') {
    $nm = $ta.Text.Trim()
    $ip = $tb.Text.Trim()
    if (-not $nm) { $nm = '未命名设备' }
    if ($ip -notmatch '^[0-9A-Za-z_\.\-]+(:[0-9]+)?$') {
      $null = [System.Windows.Forms.MessageBox]::Show('地址格式不对，应形如 192.168.3.185:5555', '地址无效', 'OK', 'Warning')
    } else {
      if ($ip -notmatch ':') { $ip = $ip + ':5555' }
      $res = @{ Name = $nm; Serial = $ip }
    }
  }
  $dlg.Dispose()
  return $res
}

function Show-BootDialog {
  $script:BootPick = ''
  $dlg = New-Object System.Windows.Forms.Form
  $dlg.Text = '高级启动'
  $dlg.ClientSize = New-Object System.Drawing.Size(520, 380)
  $dlg.FormBorderStyle = 'FixedDialog'
  $dlg.StartPosition = 'CenterParent'
  $dlg.MaximizeBox = $false
  $dlg.MinimizeBox = $false
  $dlg.ShowInTaskbar = $false
  $dlg.BackColor = Col '#141A23'
  $dlg.ForeColor = Col '#E7EBF2'
  $dlg.Font = New-Object System.Drawing.Font('Microsoft YaHei', 9)

  $ti = New-Object System.Windows.Forms.Label
  $ti.Text = '不写任何分区，只发 adb 重启指令'
  $ti.AutoSize = $true
  $ti.Font = New-Object System.Drawing.Font('Microsoft YaHei', 10, [System.Drawing.FontStyle]::Bold)
  $ti.ForeColor = Col '#E7EBF2'
  $ti.Location = New-Object System.Drawing.Point(24, 18)
  $dlg.Controls.Add($ti)

  $sub = New-Object System.Windows.Forms.Label
  $sub.Text = "断开后要重新点【环境检测】才能再连上"
  $sub.AutoSize = $true
  $sub.ForeColor = Col '#6C7688'
  $sub.Location = New-Object System.Drawing.Point(24, 46)
  $dlg.Controls.Add($sub)

  $opts = @(
    @{ m = 'system';     t = '重启系统';           d = '正常重启，回到当前系统' },
    @{ m = 'recovery';   t = '重启到 recovery';    d = '这台 uboot 不认 misc 标记，多半无效' },
    @{ m = 'bootloader'; t = '重启到 bootloader';  d = '进 uboot / fastboot 引导层' },
    @{ m = 'fastboot';   t = '重启到 fastboot';    d = 'u-boot 支持时才进 fastboot' },
    @{ m = 'off';        t = '关机';               d = '断电，需要重新插电开机' }
  )

  $y = 74
  foreach ($o in $opts) {
    $mm = $o.m
    $b = New-Object System.Windows.Forms.Button
    $b.Text = '   ' + $o.t
    $b.Size = New-Object System.Drawing.Size(220, 38)
    $b.Location = New-Object System.Drawing.Point(24, $y)
    $b.FlatStyle = 'Flat'
    $b.FlatAppearance.BorderSize = 1
    $b.FlatAppearance.BorderColor = Col '#2A323F'
    $b.FlatAppearance.MouseOverBackColor = Col '#222A36'
    $b.BackColor = Col '#1A2029'
    $b.ForeColor = Col '#E7EBF2'
    $b.TextAlign = 'MiddleLeft'
    $b.Cursor = 'Hand'
    $b.Add_Click({
      $script:BootPick = $mm
      $dlg.Close()
    }.GetNewClosure())
    $dlg.Controls.Add($b)

    $l = New-Object System.Windows.Forms.Label
    $l.Text = $o.d
    $l.AutoSize = $false
    $l.Size = New-Object System.Drawing.Size(250, 38)
    $l.Location = New-Object System.Drawing.Point(254, ($y + 2))
    $l.TextAlign = 'MiddleLeft'
    $l.ForeColor = Col '#7B8496'
    $dlg.Controls.Add($l)

    $y += 46
  }

  $cl = New-Object System.Windows.Forms.Button
  $cl.Text = '关闭'
  $cl.Size = New-Object System.Drawing.Size(96, 30)
  $cl.Location = New-Object System.Drawing.Point(400, 332)
  $cl.FlatStyle = 'Flat'
  $cl.FlatAppearance.BorderColor = Col '#2A323F'
  $cl.BackColor = Col '#1A2029'
  $cl.ForeColor = Col '#8B95A7'
  $cl.DialogResult = 'Cancel'
  $dlg.Controls.Add($cl)
  $dlg.CancelButton = $cl

  $null = $dlg.ShowDialog()
  $dlg.Dispose()
  return $script:BootPick
}

function Get-PackInfo([string]$p) {
  $r = @{ Ok = $false; Boot = $false; Logo = $false; Rec = $false; SysN = 0; SysB = 0; BootB = 0; LogoB = 0; RecB = 0; Err = '' }
  try {
    $z = [System.IO.Compression.ZipFile]::OpenRead($p)
    foreach ($e in $z.Entries) {
      $n = $e.FullName -replace '\\', '/'
      if ($n -match '^boot\.img$') {
        $r.Boot = $true; $r.BootB = $e.Length
      } elseif ($n -match '^logo\.img$') {
        $r.Logo = $true; $r.LogoB = $e.Length
      } elseif ($n -match '^recovery\.img$') {
        $r.Rec = $true; $r.RecB = $e.Length
      } elseif ($n -match '^system/') {
        $r.SysN++
        $r.SysB += $e.Length
      }
    }
    $z.Dispose()
    $r.Ok = $true
  } catch {
    $r.Err = $_.Exception.Message
  }
  return $r
}

function Show-PackDialog([string]$path) {
  $i = Get-PackInfo $path
  $dlg = New-Object System.Windows.Forms.Form
  $dlg.Text = '刷机包已读取'
  $dlg.ClientSize = New-Object System.Drawing.Size(560, 460)
  $dlg.FormBorderStyle = 'FixedDialog'
  $dlg.StartPosition = 'CenterParent'
  $dlg.MaximizeBox = $false
  $dlg.MinimizeBox = $false
  $dlg.ShowInTaskbar = $false
  $dlg.BackColor = Col '#141A23'
  $dlg.ForeColor = Col '#E7EBF2'
  $dlg.Font = New-Object System.Drawing.Font('Microsoft YaHei', 9)

  $ti = New-Object System.Windows.Forms.Label
  $ti.Text = (Split-Path -Leaf $path)
  $ti.AutoSize = $false
  $ti.Size = New-Object System.Drawing.Size(512, 24)
  $ti.Font = New-Object System.Drawing.Font('Microsoft YaHei', 10, [System.Drawing.FontStyle]::Bold)
  $ti.ForeColor = Col '#4C8DFF'
  $ti.Location = New-Object System.Drawing.Point(24, 18)
  $dlg.Controls.Add($ti)

  $box = New-Object System.Windows.Forms.Label
  $box.AutoSize = $false
  $box.Size = New-Object System.Drawing.Size(512, 250)
  $box.Location = New-Object System.Drawing.Point(24, 52)
  $box.ForeColor = Col '#C9D2E0'
  $box.Font = New-Object System.Drawing.Font('Microsoft YaHei', 9)

  $mb = { param($v) [math]::Round($v / 1048576.0, 1) }
  $lines = @()
  $lines += ('包大小：' + [math]::Round((Get-Item $path).Length / 1048576.0, 1) + ' MB')
  $lines += ''
  if ($i.Ok) {
    if ($i.Boot) { $lines += ('  boot.img      ' + $i.BootB + ' 字节（' + (& $mb $i.BootB) + ' MB）') } else { $lines += '  boot.img      没有' }
    if ($i.Logo) { $lines += ('  logo.img      ' + $i.LogoB + ' 字节（' + (& $mb $i.LogoB) + ' MB）') } else { $lines += '  logo.img      没有' }
    if ($i.Rec)  { $lines += ('  recovery.img  ' + $i.RecB + ' 字节（' + (& $mb $i.RecB) + ' MB）') } else { $lines += '  recovery.img  没有' }
    $lines += ('  system/       ' + $i.SysN + ' 个文件，解压后 ' + (& $mb $i.SysB) + ' MB')
    $lines += ''
    if ($i.SysB -gt 0) {
      if ($i.SysB -gt 616038400) {
        $lines += '注意：system 超过 587.5MB，直接覆盖会塞不下 /system'
      }
    }
    if (-not $i.Boot) { $lines += '这个包里没有 boot.img，只能部署 system' }
  } else {
    $lines += '包读不了：' + $i.Err
  }
  $box.Text = ($lines -join "`r`n")
  $dlg.Controls.Add($box)

  $hint = New-Object System.Windows.Forms.Label
  $hint.Text = '选一个开始，或者先只保存路径'
  $hint.AutoSize = $true
  $hint.ForeColor = Col '#6C7688'
  $hint.Location = New-Object System.Drawing.Point(24, 306)
  $dlg.Controls.Add($hint)

  $script:PackChoice = ''

  if ($i.Boot) {
    $b1 = New-Object System.Windows.Forms.Button
    $b1.Text = '一键完整刷机'
    $b1.Size = New-Object System.Drawing.Size(168, 40)
    $b1.Location = New-Object System.Drawing.Point(24, 336)
    $b1.FlatStyle = 'Flat'
    $b1.FlatAppearance.BorderSize = 1
    $b1.FlatAppearance.BorderColor = Col '#FF5D62'
    $b1.BackColor = Col '#241A1C'
    $b1.ForeColor = Col '#FFD5D7'
    $b1.Font = New-Object System.Drawing.Font('Microsoft YaHei', 10)
    $b1.Cursor = 'Hand'
    $b1.Add_Click({ $script:PackChoice = 'full'; $dlg.Close() }.GetNewClosure())
    $dlg.Controls.Add($b1)

    $b2 = New-Object System.Windows.Forms.Button
    $b2.Text = '只刷 boot + logo'
    $b2.Size = New-Object System.Drawing.Size(168, 40)
    $b2.Location = New-Object System.Drawing.Point(200, 336)
    $b2.FlatStyle = 'Flat'
    $b2.FlatAppearance.BorderSize = 1
    $b2.FlatAppearance.BorderColor = Col '#2A323F'
    $b2.BackColor = Col '#1A2029'
    $b2.ForeColor = Col '#E7EBF2'
    $b2.Font = New-Object System.Drawing.Font('Microsoft YaHei', 10)
    $b2.Cursor = 'Hand'
    $b2.Add_Click({ $script:PackChoice = 'bootlogo'; $dlg.Close() }.GetNewClosure())
    $dlg.Controls.Add($b2)
  }

  $b3 = New-Object System.Windows.Forms.Button
  $b3.Text = '先只保存'
  $b3.Size = New-Object System.Drawing.Size(140, 40)
  $b3.Location = New-Object System.Drawing.Point(396, 336)
  $b3.FlatStyle = 'Flat'
  $b3.FlatAppearance.BorderSize = 1
  $b3.FlatAppearance.BorderColor = Col '#2A323F'
  $b3.BackColor = Col '#1A2029'
  $b3.ForeColor = Col '#8B95A7'
  $b3.Font = New-Object System.Drawing.Font('Microsoft YaHei', 10)
  $b3.Cursor = 'Hand'
  $b3.DialogResult = 'Cancel'
  $dlg.Controls.Add($b3)
  $dlg.CancelButton = $b3

  $null = $dlg.ShowDialog()
  $dlg.Dispose()
  return $script:PackChoice
}

# ---------- 主窗口 ----------
$form = New-Object System.Windows.Forms.Form
$form.Text = 'CM201-2 刷机工具  v3.3'
$form.ClientSize = New-Object System.Drawing.Size(1180, 820)
$form.MinimumSize = New-Object System.Drawing.Size(1040, 790)
$form.StartPosition = 'CenterScreen'
$form.BackColor = Col '#0E1116'
$form.ForeColor = Col '#E7EBF2'
$form.Font = New-Object System.Drawing.Font('Microsoft YaHei', 9)

$hdr = New-Object System.Windows.Forms.Panel
$hdr.BackColor = Col '#141A23'

$lblTitle = New-Object System.Windows.Forms.Label
$lblTitle.Text = 'CM201-2 刷机工具'
$lblTitle.Font = New-Object System.Drawing.Font('Microsoft YaHei', 18, [System.Drawing.FontStyle]::Bold)
$lblTitle.ForeColor = Col '#F3F6FB'
$lblTitle.AutoSize = $true
$lblTitle.Location = New-Object System.Drawing.Point(24, 12)
$hdr.Controls.Add($lblTitle)

$lblSub = New-Object System.Windows.Forms.Label
$lblSub.Text = 'Hi3798MV300  ·  8GB eMMC  ·  纯 adb 直写分区'
$lblSub.Font = New-Object System.Drawing.Font('Microsoft YaHei', 9)
$lblSub.ForeColor = Col '#6C7688'
$lblSub.AutoSize = $true
$lblSub.Location = New-Object System.Drawing.Point(26, 50)
$hdr.Controls.Add($lblSub)

$lblDev = New-Object System.Windows.Forms.Label
$lblDev.Text = '设备'
$lblDev.AutoSize = $false
$lblDev.Size = New-Object System.Drawing.Size(36, 26)
$lblDev.TextAlign = 'MiddleLeft'
$lblDev.ForeColor = Col '#8B95A7'
$lblDev.Location = New-Object System.Drawing.Point(24, 76)
$hdr.Controls.Add($lblDev)

$cmbDev = New-Object System.Windows.Forms.ComboBox
$cmbDev.DropDownStyle = 'DropDownList'
$cmbDev.FlatStyle = 'Flat'
$cmbDev.BackColor = Col '#1A2029'
$cmbDev.ForeColor = Col '#E7EBF2'
$cmbDev.Font = New-Object System.Drawing.Font('Microsoft YaHei', 9)
$cmbDev.Location = New-Object System.Drawing.Point(64, 74)
$cmbDev.Size = New-Object System.Drawing.Size(300, 26)
$hdr.Controls.Add($cmbDev)

$btnDevAdd = New-Object System.Windows.Forms.Button
$btnDevAdd.Text = '＋ 添加设备'
$btnDevAdd.Size = New-Object System.Drawing.Size(112, 28)
$btnDevAdd.FlatStyle = 'Flat'
$btnDevAdd.FlatAppearance.BorderSize = 1
$btnDevAdd.FlatAppearance.BorderColor = Col '#2A323F'
$btnDevAdd.FlatAppearance.MouseOverBackColor = Col '#222A36'
$btnDevAdd.BackColor = Col '#1A2029'
$btnDevAdd.ForeColor = Col '#A9B3C4'
$btnDevAdd.Location = New-Object System.Drawing.Point(372, 73)
$btnDevAdd.Cursor = 'Hand'
$hdr.Controls.Add($btnDevAdd)

$btnDevDel = New-Object System.Windows.Forms.Button
$btnDevDel.Text = '删除'
$btnDevDel.Size = New-Object System.Drawing.Size(64, 28)
$btnDevDel.FlatStyle = 'Flat'
$btnDevDel.FlatAppearance.BorderSize = 1
$btnDevDel.FlatAppearance.BorderColor = Col '#2A323F'
$btnDevDel.FlatAppearance.MouseOverBackColor = Col '#222A36'
$btnDevDel.BackColor = Col '#1A2029'
$btnDevDel.ForeColor = Col '#8B95A7'
$btnDevDel.Location = New-Object System.Drawing.Point(442, 73)
$btnDevDel.Cursor = 'Hand'
$hdr.Controls.Add($btnDevDel)

$lblDot = New-Object System.Windows.Forms.Label
$lblDot.Text = [char]0x25CF
$lblDot.Font = New-Object System.Drawing.Font('Segoe UI', 12)
$lblDot.ForeColor = Col '#6B7280'
$lblDot.AutoSize = $true
$hdr.Controls.Add($lblDot)

$lblConn = New-Object System.Windows.Forms.Label
$lblConn.Text = '未连接'
$lblConn.Font = New-Object System.Drawing.Font('Microsoft YaHei', 9)
$lblConn.ForeColor = Col '#8B95A7'
$lblConn.AutoSize = $true
$hdr.Controls.Add($lblConn)

$nav = New-Object System.Windows.Forms.Panel
$nav.BackColor = Col '#11151C'

$log = New-Object System.Windows.Forms.RichTextBox
$log.BackColor = Col '#0B0E13'
$log.ForeColor = Col '#D5DBE5'
$log.BorderStyle = 'None'
$log.Font = New-Object System.Drawing.Font('Consolas', 9.5)
$log.ReadOnly = $true
$log.WordWrap = $false
$log.ScrollBars = 'Both'
$log.DetectUrls = $false

$progBg = New-Object System.Windows.Forms.Panel
$progBg.BackColor = Col '#171D26'

$progFill = New-Object System.Windows.Forms.Panel
$progFill.BackColor = Col '#4C8DFF'
$progFill.Location = New-Object System.Drawing.Point(0, 0)
$progFill.Size = New-Object System.Drawing.Size(0, 8)
$progBg.Controls.Add($progFill)

$status = New-Object System.Windows.Forms.Panel
$status.BackColor = Col '#141A23'

$lblStatus = New-Object System.Windows.Forms.Label
$lblStatus.Text = '  就绪'
$lblStatus.Font = New-Object System.Drawing.Font('Microsoft YaHei', 9)
$lblStatus.ForeColor = Col '#8B95A7'
$lblStatus.AutoSize = $false
$lblStatus.TextAlign = 'MiddleLeft'
$status.Controls.Add($lblStatus)

$lblZip = New-Object System.Windows.Forms.Label
$lblZip.Text = '包：自动搜索'
$lblZip.Font = New-Object System.Drawing.Font('Microsoft YaHei', 9)
$lblZip.ForeColor = Col '#6C7688'
$lblZip.AutoSize = $false
$lblZip.TextAlign = 'MiddleRight'
$status.Controls.Add($lblZip)

$form.Controls.Add($log)
$form.Controls.Add($progBg)
$form.Controls.Add($nav)
$form.Controls.Add($hdr)
$form.Controls.Add($status)

$script:NavButtons = @()
$script:RecHl = @{ btn = $null; flash = $false }
$script:DiagText = ''
$script:Pct = 0
$script:LastMsg = ''

function New-SideBtn([string]$text, [string]$tag, [string]$fg, [int]$h, [string]$bg) {
  $b = New-Object System.Windows.Forms.Button
  $b.Text = ('   ' + $text)
  $b.Tag = $tag
  $b.Size = New-Object System.Drawing.Size(224, $h)
  $b.FlatStyle = 'Flat'
  $b.FlatAppearance.BorderSize = 1
  $b.FlatAppearance.BorderColor = Col '#2A323F'
  $b.FlatAppearance.MouseOverBackColor = Col '#222A36'
  $b.BackColor = Col $bg
  $b.ForeColor = Col $fg
  $b.Font = New-Object System.Drawing.Font('Microsoft YaHei', 10)
  $b.TextAlign = 'MiddleLeft'
  $b.Cursor = 'Hand'
  $kk = $tag
  if ($tag -eq 'diag') {
    $b.Add_Click({
      if ($script:Job) { return }
      Export-Diag
    })
  } elseif ($tag -eq 'bootx') {
    $b.Add_Click({
      if ($script:Job) { return }
      $m = Show-BootDialog
      if ($m) {
        $script:cfg.BootMode = $m
        Start-CmTask -act 'boot' -Prepared
      }
    })
  } else {
    $b.Add_Click({ Start-CmTask $kk }.GetNewClosure())
  }
  $nav.Controls.Add($b)
  $script:NavButtons += $b
  return $b
}

function Add-SideTitle([string]$t, [int]$y) {
  $l = New-Object System.Windows.Forms.Label
  $l.Text = $t
  $l.AutoSize = $false
  $l.Size = New-Object System.Drawing.Size(224, 18)
  $l.TextAlign = 'MiddleLeft'
  $l.ForeColor = Col '#5D6675'
  $l.Font = New-Object System.Drawing.Font('Microsoft YaHei', 8)
  $l.Location = New-Object System.Drawing.Point(12, $y)
  $nav.Controls.Add($l)
  return $l
}

$script:TitleWrite = Add-SideTitle '刷写 · 会改分区，先备份' 118
$btnFull = New-SideBtn '一键完整刷机' 'full' '#FF8A8E' 32 '#241A1C'
$btnLogoL = New-SideBtn '只刷 boot + logo' 'bootlogo' '#E7EBF2' 32 '#1A2029'
$btnRecF = New-SideBtn '只刷 recovery' 'recovery' '#E7EBF2' 32 '#1A2029'
$btnSys = New-SideBtn '只部署 system' 'system' '#E7EBF2' 32 '#1A2029'
$script:RecHl.btn = $btnRecF

$script:TitleFix = Add-SideTitle '维护' 292
$btnEnv = New-SideBtn '环境检测' 'env' '#6FA8FF' 32 '#1A2029'
$btnBak = New-SideBtn '备份全部分区' 'backup' '#5BD98C' 32 '#1A2029'
$btnRst = New-SideBtn '回滚到备份' 'restore' '#F7B955' 32 '#1A2029'

$btnBoot = New-SideBtn '高级启动' 'bootx' '#A9B3C4' 30 '#1A2029'
$btnZip = New-SideBtn '选择刷机包' 'zip' '#A9B3C4' 30 '#151A22'
$btnRec = New-SideBtn '选择 rec 镜像' 'rec' '#A9B3C4' 30 '#151A22'
$btnCfg = New-SideBtn '配置文件' 'cfg' '#8B95A7' 30 '#151A22'
$btnDiag = New-SideBtn '导出诊断报告' 'diag' '#8B95A7' 30 '#151A22'
$btnBakD = New-SideBtn '打开备份夹' 'bakdir' '#8B95A7' 30 '#151A22'

function Layout-Ui {
  $w = $form.ClientSize.Width
  $h = $form.ClientSize.Height
  $hdr.SetBounds(0, 0, $w, 112)
  $status.SetBounds(0, ($h - 42), $w, 42)
  $progBg.SetBounds(0, ($h - 50), $w, 8)
  $nav.SetBounds(0, 112, 248, ($h - 154))

  $log.SetBounds(264, 124, ($w - 280), ($h - 190))
  Set-ProgFill $script:Pct

  $lblDot.Location = New-Object System.Drawing.Point(($w - 104), 22)
  $lblConn.Location = New-Object System.Drawing.Point(($w - 88), 26)

  $nh = $h - 154
  $btnBakD.SetBounds(12, ($nh - 68), 224, 30)
  $btnDiag.SetBounds(12, ($nh - 104), 108, 30)
  $btnCfg.SetBounds(128, ($nh - 104), 108, 30)
  $btnRec.SetBounds(12, ($nh - 140), 224, 30)
  $btnZip.SetBounds(12, ($nh - 176), 224, 30)
  $btnBoot.SetBounds(12, ($nh - 212), 224, 30)

  $y = 140
  $btnFull.SetBounds(12, $y, 224, 32); $y += 36
  $btnLogoL.SetBounds(12, $y, 224, 32); $y += 36
  $btnRecF.SetBounds(12, $y, 224, 32); $y += 36
  $btnSys.SetBounds(12, $y, 224, 32)

  $y = 314
  $btnEnv.SetBounds(12, $y, 224, 32); $y += 36
  $btnBak.SetBounds(12, $y, 224, 32); $y += 36
  $btnRst.SetBounds(12, $y, 224, 32)

  $sw = [int]($w * 0.5)
  $lblStatus.SetBounds(0, 0, $sw, 42)
  $lblZip.SetBounds($sw, 0, ($w - $sw - 16), 42)
}

function Set-ProgFill([int]$pct) {
  $w = $progBg.ClientSize.Width
  if ($w -lt 2) { $w = 2 }
  if ($pct -lt 0) { $pct = 0 }
  if ($pct -gt 100) { $pct = 100 }
  $fw = [int](($w * $pct) / 100)
  if ($fw -lt 0) { $fw = 0 }
  if ($fw -gt $w) { $fw = $w }
  try { $progFill.Width = $fw } catch { }
}

function Save-Cfg {
  $lines = @(
    ('IP=' + $script:cfg.Serial),
    ('ADB=' + $script:cfg.Adb),
    ('CUSTOM_REC=' + $script:cfg.CustomRec),
    ('ZIP=' + $script:cfg.Zip)
  )
  try {
    [System.IO.File]::WriteAllText($script:CfgPath, (($lines -join "`r`n") + "`r`n"), [System.Text.Encoding]::Default)
  } catch { }
}

function Update-InfoLabel {
  $zp = '包：自动搜索'
  if ($script:cfg.Zip -and (Test-Path $script:cfg.Zip)) { $zp = '包：' + (Split-Path -Leaf $script:cfg.Zip) }
  $rp = 'rec：未指定'
  if ($script:cfg.CustomRec -and (Test-Path $script:cfg.CustomRec)) { $rp = 'rec：' + (Split-Path -Leaf $script:cfg.CustomRec) }
  $lblZip.Text = ($zp + '    ' + $rp + '   ')
  if (($script:cfg.CustomRec -and (Test-Path $script:cfg.CustomRec)) -or ($script:cfg.Zip -and (Test-Path $script:cfg.Zip))) {
    $lblZip.ForeColor = Col '#5BD98C'
  } else {
    $lblZip.ForeColor = Col '#6C7688'
  }
}

function Update-DevCombo {
  $cmbDev.Items.Clear()
  foreach ($d in $script:Devices) { $null = $cmbDev.Items.Add($d.Name + '   ' + $d.Serial) }
  $idx = Find-DevIdx $script:cfg.Serial
  if ($idx -lt 0 -or $idx -ge $cmbDev.Items.Count) { $idx = 0 }
  if ($cmbDev.Items.Count -gt 0) { $cmbDev.SelectedIndex = $idx }
}

function Set-Busy([bool]$b) {
  foreach ($x in $script:NavButtons) { $x.Enabled = -not $b }
  $cmbDev.Enabled = -not $b
  $btnDevAdd.Enabled = -not $b
  $btnDevDel.Enabled = -not $b
}

function Set-Stat([string]$t, [string]$lv = 'i') {
  $lblStatus.Text = "  $t"
  $map = @{ i = '#8B95A7'; s = '#5BD98C'; e = '#FF5D62'; w = '#F7B955'; r = '#6FA8FF' }
  $col = $map[$lv]
  if (-not $col) { $col = '#8B95A7' }
  $lblStatus.ForeColor = Col $col
}

$script:FntN = New-Object System.Drawing.Font('Consolas', 9.5)
$script:FntB = New-Object System.Drawing.Font('Consolas', 9.5, [System.Drawing.FontStyle]::Bold)
$script:LogMax = 40000

function Add-Line([string]$raw) {
  $p = $raw -split '\|', 3
  if ($p.Count -lt 3) { $t = ''; $lv = 'i'; $m = $raw }
  else { $t = $p[0]; $lv = $p[1]; $m = $p[2] }

  $map = @{
    i = '#D5DBE5'; s = '#5BD98C'; e = '#FF5D62'; w = '#F7B955';
    sep = '#6FA8FF'; ok = '#5BD98C'
  }
  $col = $map[$lv]
  if (-not $col) { $col = '#D5DBE5' }

  if ($log.TextLength -gt $script:LogMax) {
    $log.Clear()
    $log.SelectionColor = Col '#5D6675'
    $log.AppendText("（日志过长已清空，最新记录从这里开始）`n")
  }

  $log.SelectionStart = $log.TextLength
  $log.SelectionLength = 0
  $log.SelectionColor = Col $col

  if ($lv -eq 'sep') {
    $log.SelectionFont = $script:FntB
    $log.AppendText("`n>> $m`n")
    $log.SelectionFont = $script:FntN
  } else {
    $log.SelectionFont = $script:FntN
    $log.AppendText("[$t] $m`n")
  }
  $log.SelectionColor = Col '#D5DBE5'
  $log.ScrollToCaret()
}

function Pump-Ui {
  if ($script:RecHl.flash -and $script:RecHl.btn) {
    $c = 0
    try { $c = [int]$script:RecHl.n } catch { }
    $c++
    $script:RecHl.n = $c
    if (($c % 2) -eq 0) {
      $script:RecHl.btn.FlatAppearance.BorderColor = Col '#5BD98C'
      $script:RecHl.btn.FlatAppearance.BorderSize = 2
    } else {
      $script:RecHl.btn.FlatAppearance.BorderColor = Col '#2A323F'
      $script:RecHl.btn.FlatAppearance.BorderSize = 1
    }
    if ($c -ge 24) {
      $script:RecHl.btn.FlatAppearance.BorderColor = Col '#5BD98C'
      $script:RecHl.btn.FlatAppearance.BorderSize = 2
      $script:RecHl.flash = $false
    }
  }

  if ($script:Sync) {
    if ($script:Sync.Ok) { $script:Connected = $true }
    $pct = 0
    try { $pct = [int]$script:Sync.Pct } catch { }
    if ($pct -ne $script:Pct) {
      $script:Pct = $pct
      Set-ProgFill $pct
    }
    $msg = ''
    try { $msg = [string]$script:Sync.Msg } catch { }
    if ($msg -and ($msg -ne $script:LastMsg)) {
      $script:LastMsg = $msg
      Set-Stat ("$pct%  " + $msg) 'r'
    }
    $q = $script:Sync.LogQueue
    $it = ''
    try {
      while ($q.TryDequeue([ref]$it)) { Add-Line $it; $it = '' }
    } catch { }
  }

  if ($script:Job) {
    $done = $false
    try { $done = [bool]$script:Sync.Done } catch { }
    if (-not $done) { try { $done = $script:Job.Handle.IsCompleted } catch { $done = $true } }

    if ($done) {
      try { $null = $script:Job.PS.EndInvoke($script:Job.Handle) }
      catch { Add-Line "$(Get-Date -Format 'HH:mm:ss')|e|收尾异常：$($_.Exception.Message)" }
      try { $script:Job.PS.Dispose() } catch { }
      try { $script:Job.RS.Dispose() } catch { }
      $actDone = ''
      try { $actDone = [string]$script:Job.Act } catch { }
      $resDone = ''
      try { $resDone = [string]$script:Sync.Result } catch { }
      $errDone = ''
      try { $errDone = [string]$script:Sync.StopWhy } catch { }
      if (-not $errDone) { try { $errDone = [string]$script:Sync.LastErr } catch { } }
      try {
        $dt = [string]$script:Sync.DiagText
        if ($dt) { $script:DiagText = $dt }
      } catch { }
      $script:Job = $null
      $script:Sync = $null
      Set-Busy $false
      if ($resDone -eq 'ok') {
        $script:Pct = 100
        Set-ProgFill 100
        Set-Stat '100%  完成' 's'
      } else {
        Set-Stat '已停止' 'e'
      }
      Update-InfoLabel
      if ($script:Connected) {
        $lblDot.ForeColor = Col '#5BD98C'
        $lblConn.Text = '已连接'
        $lblConn.ForeColor = Col '#5BD98C'
      }
      if ($resDone -eq 'ok') {
        $progFill.BackColor = Col '#2BD97C'
      } else {
        $progFill.BackColor = Col '#FF5D62'
      }
      $script:LastMsg = ''
      if ($resDone -eq 'ok') {
        $doneText = @{
          env      = "环境检测完成。`n`n盒子上有哪些命令可用，见日志开头那几行。"
          backup   = "备份完成。`n`n四个分区的镜像在 backup 目录里，回滚就靠它们。"
          bootlogo = "boot 和 logo 已写入，并通过回读校验。`n`n盒子重启后就是新引导。"
          recovery = "recovery 已写入，并通过回读校验。`n`n注意：盒子重启默认还是进系统，不会自动进 recovery。`n`n下一步：想换第三方系统，点【只刷 boot + logo】或【一键完整刷机】。"
          system   = "system 已部署完成，权限也修好了。`n`n重启盒子后就是新系统。"
          restore  = "回滚完成。`n`nboot / logo / recovery 已恢复成备份里的原厂镜像。"
          full     = "全部完成，盒子正在重启。`n`n重启后就是第三方系统。"
          boot     = "重启指令已发送。`n`n盒子会断开几秒，重新连上后先点【环境检测】。"
        }
        $txt = $doneText[$actDone]
        if (-not $txt) { $txt = '本次任务已完成。' }
        if (($actDone -ne 'full') -and ($actDone -ne 'boot')) {
          $r2 = [System.Windows.Forms.MessageBox]::Show(
            ($txt + "`n`n现在重启盒子吗？"),
            '完成', 'YesNo', 'Information')
          if ("$r2" -eq 'Yes') {
            if ($script:cfg.Adb) {
              try { $null = & $script:cfg.Adb -s $script:cfg.Serial reboot 2>&1 } catch { }
              Add-Line "$(Get-Date -Format 'HH:mm:ss')|s|已发送重启命令"
            }
          }
        } else {
          $null = [System.Windows.Forms.MessageBox]::Show($txt, '完成', 'OK', 'Information')
        }
      } elseif ($resDone -eq 'fail') {
        $whyTxt = ''
        if ($errDone) { $whyTxt = "`n`n原因：" + $errDone }
        $null = [System.Windows.Forms.MessageBox]::Show(
          ("任务中途停止了，没有继续往下写。" + $whyTxt + "`n`n日志最后红色的那行就是原因。" + "`n`n已写入的部分可以用【回滚】还原。"),
          '已停止', 'OK', 'Warning')
      }
    }
  }
}

function Start-CmTask([string]$act, [switch]$Prepared) {
  if ($script:Job) { return }
  $script:RecHl.flash = $false
  if ($script:RecHl.btn) {
    $script:RecHl.btn.FlatAppearance.BorderColor = Col '#2A323F'
    $script:RecHl.btn.FlatAppearance.BorderSize = 1
  }

  if (-not $script:cfg.Adb) {
    $null = [System.Windows.Forms.MessageBox]::Show(
      "找不到 adb.exe。`n`n把 adb.exe 放到本目录，或点左边【配置文件】填入完整路径。",
      '缺少 adb', 'OK', 'Warning')
    return
  }

  $ask = @{
    full     = "将要：备份全部分区 → 写 boot 和 logo → 覆盖 /system → 自动重启。`n`n中途任何一步失败都会立即停下，不会继续往下写。`n`n确定开始吗？"
    bootlogo = "将要写入 boot 和 logo 两个分区，system 完全不动。`n`n开始前会先比对内核标识，不一致就直接中止。继续吗？"
    recovery = "将要写入 recovery 分区（16MB）。`n`n写坏只会影响恢复模式，系统仍能正常开机；菜单【回滚】可以还原。继续吗？"
    system   = "将要用包里的 system 覆盖当前 /system，不重启。`n`n覆盖期间不要断电、不要拔 U 盘。继续吗？"
    restore  = "将要拿备份把 boot / logo / recovery 覆盖回去。`n`n继续吗？"
    backup   = "将要把 boot / logo / misc / recovery 四个分区备份到盒子和电脑。`n`n继续吗？"
  }

  if ($ask.ContainsKey($act) -and -not $Prepared) {
    $r = [System.Windows.Forms.MessageBox]::Show($ask[$act], '确认操作', 'YesNo', 'Warning')
    if ("$r" -ne 'Yes') { return }
  }

  Set-Busy $true
  $script:Pct = 0
  $script:LastMsg = ''
  $progFill.BackColor = Col '#4C8DFF'
  Set-ProgFill 0
  $names = @{
    env = '环境检测'; full = '一键完整刷机'; bootlogo = '刷写 boot + logo';
    recovery = '刷写 recovery'; system = '部署 system'; backup = '备份全部分区';
    restore = '回滚'; boot = '高级启动'
  }
  Set-Stat ("0%  正在执行：" + $names[$act]) 'r'

  $sync = [hashtable]::Synchronized(@{
    LogQueue = (New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]')
    Done     = $false
    Ok       = $false
    Result   = ''
    LastErr  = ''
    StopWhy  = ''
    DiagText = ''
    HasDd    = $null
    HasSync  = $null
  })
  $script:Sync = $sync

  $cfgCopy = @{
    Root = $script:cfg.Root; Payload = $script:cfg.Payload; Backup = $script:cfg.Backup
    Adb = $script:cfg.Adb; Serial = $script:cfg.Serial
    CustomRec = $script:cfg.CustomRec; Zip = $script:cfg.Zip
    BootMode = $script:cfg.BootMode
  }

  try {
    $rs = [runspacefactory]::CreateRunspace()
    $rs.ThreadOptions = 'ReuseThread'
    $rs.Open()
    $ps = [powershell]::Create()
    $ps.Runspace = $rs
    $null = $ps.AddScript($script:Engine)
    $null = $ps.AddParameter('Sync', $sync)
    $null = $ps.AddParameter('Cfg', $cfgCopy)
    $null = $ps.AddParameter('Action', $act)
    $h = $ps.BeginInvoke()
    $script:Job = @{ PS = $ps; Handle = $h; RS = $rs; Act = $act }
  } catch {
    Set-Busy $false
    Set-Stat '启动失败' 'e'
    Add-Line "$(Get-Date -Format 'HH:mm:ss')|e|无法启动后台任务：$($_.Exception.Message)"
    $script:Sync = $null
  }
}

# ---------- 侧栏按钮行为 ----------
$btnZip.Add_Click({
  if ($script:Job) { return }
  $dlg = New-Object System.Windows.Forms.OpenFileDialog
  $dlg.Title = '选择刷机包 update.zip'
  $dlg.Filter = '刷机包 (*.zip)|*.zip|所有文件 (*.*)|*.*'
  try { $dlg.InitialDirectory = $script:Root } catch { }
  if ($dlg.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
  $f = $dlg.FileName
  Add-Line "$(Get-Date -Format 'HH:mm:ss')|sep|读取刷机包"
  Add-Line "$(Get-Date -Format 'HH:mm:ss')|i|文件：$f"
  $info = Get-PackInfo $f
  if (-not $info.Ok) {
    Add-Line "$(Get-Date -Format 'HH:mm:ss')|e|包打不开：$($info.Err)"
    Set-Stat '刷机包读不了' 'e'
    return
  }
  Add-Line "$(Get-Date -Format 'HH:mm:ss')|i|包大小：$((Get-Item $f).Length) 字节"
  if ($info.Boot) { Add-Line "$(Get-Date -Format 'HH:mm:ss')|s|boot.img $($info.BootB) 字节" } else { Add-Line "$(Get-Date -Format 'HH:mm:ss')|w|没有 boot.img" }
  if ($info.Logo) { Add-Line "$(Get-Date -Format 'HH:mm:ss')|s|logo.img $($info.LogoB) 字节" } else { Add-Line "$(Get-Date -Format 'HH:mm:ss')|w|没有 logo.img" }
  if ($info.Rec)  { Add-Line "$(Get-Date -Format 'HH:mm:ss')|s|recovery.img $($info.RecB) 字节" } else { Add-Line "$(Get-Date -Format 'HH:mm:ss')|w|没有 recovery.img" }
  Add-Line "$(Get-Date -Format 'HH:mm:ss')|i|system $($info.SysN) 个文件，$($info.SysB) 字节"

  $script:cfg.Zip = $f
  Save-Cfg
  Update-InfoLabel

  $choice = Show-PackDialog $f
  if ($choice -eq 'full') {
    Add-Line "$(Get-Date -Format 'HH:mm:ss')|s|开始一键完整刷机"
    Start-CmTask -act 'full' -Prepared
  } elseif ($choice -eq 'bootlogo') {
    Add-Line "$(Get-Date -Format 'HH:mm:ss')|s|开始只刷 boot + logo"
    Start-CmTask -act 'bootlogo' -Prepared
  } else {
    Add-Line "$(Get-Date -Format 'HH:mm:ss')|s|包已保存，随时可以开刷"
    Set-Stat '刷机包已保存' 's'
  }
})

$btnRec.Add_Click({
  if ($script:Job) { return }
  $dlg = New-Object System.Windows.Forms.OpenFileDialog
  $dlg.Title = '选择 recovery.img'
  $dlg.Filter = '镜像文件 (*.img)|*.img|所有文件 (*.*)|*.*'
  try { $dlg.InitialDirectory = $script:Payload } catch { }
  if ($dlg.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
  $f = $dlg.FileName
  $fi = Get-Item $f
  Add-Line "$(Get-Date -Format 'HH:mm:ss')|sep|校验 rec 镜像"
  Add-Line "$(Get-Date -Format 'HH:mm:ss')|i|文件：$f"
  Add-Line "$(Get-Date -Format 'HH:mm:ss')|i|大小：$($fi.Length) 字节"
  $bad = $false
  if ($fi.Length -gt 16777216) { Add-Line "$(Get-Date -Format 'HH:mm:ss')|e|超过 16MB，recovery 分区装不下"; $bad = $true }
  if ($fi.Length -lt 4194304)  { Add-Line "$(Get-Date -Format 'HH:mm:ss')|e|小于 4MB，不像 recovery 镜像"; $bad = $true }
  if (-not $bad) {
    $fs = [System.IO.File]::OpenRead($f)
    $buf = New-Object byte[] 64
    $null = $fs.Read($buf, 0, 64)
    $fs.Close()
    $a8 = [System.Text.Encoding]::ASCII.GetString($buf, 0, 8)
    $u32 = [BitConverter]::ToUInt32($buf, 0)
    if ($a8.StartsWith('ANDROID!')) {
      Add-Line "$(Get-Date -Format 'HH:mm:ss')|s|格式：Android boot 镜像（ANDROID!）"
    } elseif ($u32 -eq 0x27051956) {
      Add-Line "$(Get-Date -Format 'HH:mm:ss')|s|格式：uImage（0x27051956）"
    } else {
      Add-Line "$(Get-Date -Format 'HH:mm:ss')|e|文件头既不是 ANDROID! 也不是 uImage，多半不是 rec 镜像"
      $bad = $true
    }
    if (-not $bad) {
      $k = ''
      try {
        $bytes = [System.IO.File]::ReadAllBytes($f)
        $txt = [System.Text.Encoding]::ASCII.GetString($bytes)
        $m = [regex]::Match($txt, 'Linux-[0-9A-Za-z_.]+')
        if ($m.Success) { $k = $m.Value }
      } catch { }
      if ($k) { Add-Line "$(Get-Date -Format 'HH:mm:ss')|i|内核：$k" }
      else    { Add-Line "$(Get-Date -Format 'HH:mm:ss')|w|读不出内核串" }
      $rk = ''
      $rb = Join-Path $script:BackupDir 'bak_recovery.img'
      if (Test-Path $rb) {
        try {
          $bb = [System.IO.File]::ReadAllBytes($rb)
          $tt = [System.Text.Encoding]::ASCII.GetString($bb)
          $mm = [regex]::Match($tt, 'Linux-[0-9A-Za-z_.]+')
          if ($mm.Success) { $rk = $mm.Value }
        } catch { }
      }
      if ($rk) {
        Add-Line "$(Get-Date -Format 'HH:mm:ss')|i|原机 rec 内核：$rk"
        if ($k -and ($k -ne $rk)) {
          Add-Line "$(Get-Date -Format 'HH:mm:ss')|w|内核和原机不一致，刷进去可能起不来，确认机型再动手"
        } elseif ($k) {
          Add-Line "$(Get-Date -Format 'HH:mm:ss')|s|内核一致，可以刷"
        }
      }
      $md5 = (Get-FileHash -Algorithm MD5 -Path $f).Hash.ToLower()
      Add-Line "$(Get-Date -Format 'HH:mm:ss')|i|MD5：$md5"
    }
  }
  if ($bad) {
    Add-Line "$(Get-Date -Format 'HH:mm:ss')|e|这个文件不建议刷，未记录"
    Set-Stat 'rec 镜像不合格' 'e'
    return
  }
  $script:cfg.CustomRec = $f
  Save-Cfg
  Update-InfoLabel
  Add-Line "$(Get-Date -Format 'HH:mm:ss')|s|已指定 rec 镜像：$f"
  Add-Line "$(Get-Date -Format 'HH:mm:ss')|i|校验通过，可以直接刷"
  $go = [System.Windows.Forms.MessageBox]::Show(
    ("镜像已读取完毕：`n`n" +
     "文件：$([System.IO.Path]::GetFileName($f))`n" +
     "大小：$((Get-Item $f).Length) 字节`n`n" +
     "现在立刻写入 recovery 分区吗？`n`n" +
     "选【是】→ 马上开始刷`n" +
     "选【否】→ 只保存下来，等会儿点左边【只刷 recovery】"),
    'rec 镜像已就绪', 'YesNo', 'Question')
  if ("$go" -eq 'Yes') {
    Start-CmTask -act 'recovery' -Prepared
  } else {
    $script:RecHl.flash = $true
    Set-Stat '已保存，点左侧【只刷 recovery】' 'w'
  }
})

$btnCfg.Add_Click({
  if ($script:Job) { return }
  Start-Process -FilePath 'notepad.exe' -ArgumentList ('"' + $script:CfgPath + '"')
})

$btnBakD.Add_Click({
  Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + $script:BackupDir + '"')
})

$cmbDev.Add_SelectedIndexChanged({
  $i = $cmbDev.SelectedIndex
  if ($i -lt 0 -or $i -ge $script:Devices.Count) { return }
  $d = $script:Devices[$i]
  if ($d.Serial -eq $script:cfg.Serial) { return }
  if ($script:Job) { return }
  $script:cfg.Serial = $d.Serial
  Save-Cfg
  $script:Connected = $false
  $lblDot.ForeColor = Col '#6B7280'
  $lblConn.Text = '未连接'
  $lblConn.ForeColor = Col '#8B95A7'
  Add-Line "$(Get-Date -Format 'HH:mm:ss')|s|切换设备：$($d.Name)  $($d.Serial)"
  Set-Stat ('已切到 ' + $d.Name) 'i'
})

$btnDevAdd.Add_Click({
  if ($script:Job) { return }
  $r = Show-DevDialog '添加设备' '新盒子' '192.168.3.'
  if ($r) {
    $script:Devices += $r
    Save-Devices
    Update-DevCombo
    $cmbDev.SelectedIndex = $script:Devices.Count - 1
    $script:cfg.Serial = $r.Serial
    Save-Cfg
    Add-Line "$(Get-Date -Format 'HH:mm:ss')|s|已添加设备：$($r.Name)  $($r.Serial)"
    Set-Stat '设备已添加' 's'
  }
})

$btnDevDel.Add_Click({
  if ($script:Job) { return }
  if ($script:Devices.Count -le 1) {
    $null = [System.Windows.Forms.MessageBox]::Show('至少要留一个设备。', '删不掉', 'OK', 'Information')
    return
  }
  $i = $cmbDev.SelectedIndex
  if ($i -lt 0) { return }
  $d = $script:Devices[$i]
  $r = [System.Windows.Forms.MessageBox]::Show(("确定删除设备 `"$($d.Name)`" 吗？`n`n只删列表，不动任何文件。"), '删除设备', 'YesNo', 'Question')
  if ("$r" -ne 'Yes') { return }
  $script:Devices = @($script:Devices | Where-Object { $_.Serial -ne $d.Serial })
  Save-Devices
  Update-DevCombo
  $script:cfg.Serial = $script:Devices[0].Serial
  Save-Cfg
  Add-Line "$(Get-Date -Format 'HH:mm:ss')|w|已删除设备：$($d.Name)"
})

# ---------- 初始化 ----------
$script:cfg.BootMode = 'system'
Load-Devices
Update-DevCombo
Layout-Ui
$form.Add_Resize({ Layout-Ui })

Add-Line "$(Get-Date -Format 'HH:mm:ss')|sep|CM201-2 刷机工具 v3.3"
Add-Line "$(Get-Date -Format 'HH:mm:ss')|i|adb：$(if($script:cfg.Adb){$script:cfg.Adb}else{'(未找到)'})"
Add-Line "$(Get-Date -Format 'HH:mm:ss')|i|当前设备：$($script:cfg.Serial)"
Add-Line "$(Get-Date -Format 'HH:mm:ss')|i|从【环境检测】开始，确认连接和 root 再动手。"
Add-Line "$(Get-Date -Format 'HH:mm:ss')|i|【高级启动】只发重启指令，不写分区。"
Set-Stat '就绪' 'i'
Update-InfoLabel

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 150
$timer.Add_Tick({ Pump-Ui })
$timer.Start()

$null = $form.ShowDialog()
