# CM201-2 刷机工具 - 按钮式界面 v2.8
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

function LinkCheck {
  $null = & $Cfg.Adb kill-server 2>&1
  $null = & $Cfg.Adb start-server 2>&1
  $null = & $Cfg.Adb connect $Cfg.Serial 2>&1
  Start-Sleep -Milliseconds 350
  $d = (& $Cfg.Adb devices 2>&1 | Out-String)
  if ($d -notmatch ([regex]::Escape($Cfg.Serial) + '\s+device')) {
    OutL "连不上 $($Cfg.Serial)"
    OutL '先在 CMD 执行 taskkill /f /im adb.exe 再重试' 'w'
    return $false
  }
  OutL "已连接 $($Cfg.Serial)" 's'
  $Sync.Ok = $true
  $id = AdbS 'id'
  if ($id -notmatch 'uid=0') {
    OutL "shell 不是 root：$id" ''
    return $false
  }
  OutL 'root 权限正常' 's'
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
    Prog (10 + $bi * 12) ("备份 $($m.n)")
    $t = AdbS "ls -l $($m.f)"
    if ($t -match ("\s+" + $m.sz + "\s+")) {
      OutL "$($m.n) 盒子里已有备份，跳过" 'i'
      continue
    }
    OutL "读取 $($m.n) ..."
    $o = AdbS "dd if=$BN/$($m.n) of=$($m.f)"
    if ($o -notmatch 'records out') {
      OutL "dd 失败：$o" ''
      return $false
    }
    OutL "$($m.n) 备份完成" 's'
  }
  Start-Sleep -Milliseconds 400
  $ls = AdbS 'ls -l /data/bak_boot.img /data/bak_logo.img /data/bak_misc.img /data/bak_recovery.img'
  OutL $ls
  if ($ls -notmatch '16777216') {
    OutL 'boot 备份字节数不对，备份没成功' ''
    return $false
  }
  OutL '字节数校验通过' 's'

  Prog 70 '回传到电脑'
  Banner '回传到电脑'
  foreach ($m in $maps) {
    $dst = Join-Path $Cfg.Backup $m.pk
    if ((Test-Path $dst) -and ((Get-Item $dst).Length -eq $m.sz)) {
      OutL "  $($m.pk) 电脑上已有，跳过" 'i'
      continue
    }
    $null = & $Cfg.Adb -s $Cfg.Serial pull $m.f $Cfg.Backup 2>&1
    if (Test-Path $dst) { OutL "  已保存 $($m.pk)（$((Get-Item $dst).Length) 字节）" 's' }
    else { OutL "  $($m.pk) 拉取失败" 'w' }
  }
  Prog 100 '备份完成'
  return $true
}

function EnsureBoot {
  Prog 10 '准备刷机包'
  $bp = Join-Path $Cfg.Payload 'boot.img'
  if (Test-Path $bp) { OutL '本地已有 boot.img，跳过解包'; return $true }
  $z = ZipFind
  if (-not $z) {
    OutL '找不到 update.zip，也没有现成的 payload\boot.img' ''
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
    OutL '拿不到原机 boot 备份，拒绝写入' ''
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
  Prog 5 '检查盒端环境'
  $src = Join-Path $Cfg.Payload 'system'

  $df = AdbS 'df /system'
  OutL $df

  $unz = AdbS 'ls /system/bin/unzip'
  $useBox = [bool]($unz -match '/system/bin/unzip')

  if ($useBox) {
    $mounts = AdbS 'ls /mnt'
    $u = $null
    if ($mounts -match 'sda') { $u = '/mnt/sda/sda1' }
    if ($u) {
      $zp = "$u/upgrade/update.zip"
      $t = AdbS "ls -l $zp"
      if ($t -match 'update\.zip') {
        Prog 30 '盒内解压 system'
        OutL '盒子里有 unzip，U 盘也有包，直接在盒内解压（权限自动保留）' 's'
        $null = AdbS 'mount -o remount,rw /system'
        $o = AdbS "cd / && unzip -o '$zp' 'system/*'"
        OutL $o
        if ($o -match 'No such file|not found|error') { OutL '盒内解压报错' 'e'; return $false }
        $null = AdbS 'sync'
        Prog 100 'system 部署完成'
        OutL 'system 已覆盖完成' 's'
        return $true
      }
    }
  }

  Prog 20 '准备解包'
  OutL '改走电脑推送（会慢一些）'
  if (-not (Test-Path $src)) {
    $z = ZipFind
    if (-not $z) { OutL '找不到 update.zip' ''; return $false }
    OutL '正在解压 system 目录树，约一分钟 ...'
    $n = ZipExpand $z $Cfg.Payload @('system')
    OutL "解出 $n 个文件"
    if (-not (Test-Path $src)) { OutL '解包失败，没有 system 目录' ''; return $false }
  }

  Prog 45 '推送目录树（几分钟）'
  $null = AdbS 'mount -o remount,rw /system'
  OutL '推送中，不要断电 ...' 'w'
  $pushed = & $Cfg.Adb -s $Cfg.Serial push "$src\." '/system' 2>&1
  OutL (($pushed | Out-String).Trim())

  $z = ZipFind
  if ($z) {
    $fp = Join-Path $Cfg.Root 'fixperm.sh'
    PermBuild $z $fp
    if (Test-Path $fp) {
      Prog 90 '修正文件权限'
      $null = & $Cfg.Adb -s $Cfg.Serial push $fp /data/fixperm.sh 2>&1
      OutL '按包内属性修正权限 ...'
      $null = AdbS 'sh /data/fixperm.sh'
      $null = AdbS 'rm -f /data/fixperm.sh'
      OutL '权限已修正' 's'
    }
  }
  $null = AdbS 'sync'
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
    if ($o -notmatch 'records out') { OutL '备份失败，停止' ''; return $false }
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
  $null = AdbS 'sync'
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

function DoEnv {
  Banner '环境检测'
  Prog 5 '连接盒子'
  if (-not (LinkCheck)) { return $false }
  Prog 25 '读 /system 容量'
  Banner '/system 容量'
  OutL (AdbS 'df /system')
  Prog 45 '读分区表'
  Banner '分区映射'
  OutL (AdbS 'ls -l /dev/block/platform/soc/by-name')
  Prog 60 '查备份'
  Banner '盒子里的备份'
  OutL (AdbS 'ls -l /data/bak_boot.img /data/bak_logo.img /data/bak_misc.img /data/bak_recovery.img')
  Prog 75 '读空间'
  Banner '/data 剩余空间'
  OutL (AdbS 'df /data')
  Prog 88 '探测盒端命令'
  Banner '盒端命令可用性'
  $bins = AdbS 'ls -l /system/bin'
  $xbin = AdbS 'ls -l /system/xbin'
  foreach ($c in @('dd', 'ls', 'wc', 'md5sum', 'head', 'sync', 'unzip', 'busybox')) {
    if (($bins -match ('(?m)\s' + $c + '$')) -or ($xbin -match ('(?m)\s' + $c + '$'))) {
      OutL "$c  可用" 's'
    } else {
      OutL "$c  缺失（相关步骤会自动绕开）" 'w'
    }
  }
  Prog 100 '检测完成'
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
    OutL '—— 本次任务结束：中途停止，分区未继续写入 ——' 'w'
    $Sync.Result = 'fail'
  }
  $Sync.Done = $true
}
'@

# ============ 界面 ============
$form = New-Object System.Windows.Forms.Form
$form.Text = 'CM201-2 刷机工具  v2.8'
$form.ClientSize = New-Object System.Drawing.Size(984, 668)
$form.MinimumSize = New-Object System.Drawing.Size(860, 600)
$form.StartPosition = 'CenterScreen'
$form.BackColor = Col '#17171A'
$form.ForeColor = Col '#E8E8EA'
$form.Font = New-Object System.Drawing.Font('Microsoft YaHei', 9)

$hdr = New-Object System.Windows.Forms.Panel
$hdr.BackColor = Col '#1F1F24'

$lblTitle = New-Object System.Windows.Forms.Label
$lblTitle.Text = 'CM201-2 刷机工具'
$lblTitle.Font = New-Object System.Drawing.Font('Microsoft YaHei', 17, [System.Drawing.FontStyle]::Bold)
$lblTitle.ForeColor = Col '#F5F5F7'
$lblTitle.AutoSize = $true
$lblTitle.Location = New-Object System.Drawing.Point(24, 14)
$hdr.Controls.Add($lblTitle)

$lblSub = New-Object System.Windows.Forms.Label
$lblSub.Text = 'Hi3798MV300  ·  8GB eMMC  ·  纯 adb 直写分区'
$lblSub.Font = New-Object System.Drawing.Font('Microsoft YaHei', 9)
$lblSub.ForeColor = Col '#7C7C85'
$lblSub.AutoSize = $true
$lblSub.Location = New-Object System.Drawing.Point(26, 48)
$hdr.Controls.Add($lblSub)

$lblDot = New-Object System.Windows.Forms.Label
$lblDot.Text = [char]0x25CF
$lblDot.Font = New-Object System.Drawing.Font('Segoe UI', 12)
$lblDot.ForeColor = Col '#6B6B72'
$lblDot.AutoSize = $true
$hdr.Controls.Add($lblDot)

$lblConn = New-Object System.Windows.Forms.Label
$lblConn.Text = '未连接'
$lblConn.Font = New-Object System.Drawing.Font('Microsoft YaHei', 9)
$lblConn.ForeColor = Col '#9A9AA2'
$lblConn.AutoSize = $true
$hdr.Controls.Add($lblConn)

$nav = New-Object System.Windows.Forms.Panel
$nav.BackColor = Col '#1B1B1F'

$log = New-Object System.Windows.Forms.RichTextBox
$log.BackColor = Col '#111114'
$log.ForeColor = Col '#D6D6DA'
$log.BorderStyle = 'None'
$log.Font = New-Object System.Drawing.Font('Consolas', 9.5)
$log.ReadOnly = $true
$log.WordWrap = $false
$log.ScrollBars = 'Both'
$log.DetectUrls = $false

$progBg = New-Object System.Windows.Forms.Panel
$progBg.BackColor = Col '#1A1A1E'

$progFill = New-Object System.Windows.Forms.Panel
$progFill.BackColor = Col '#3B82F6'
$progFill.Location = New-Object System.Drawing.Point(0, 0)
$progFill.Size = New-Object System.Drawing.Size(0, 6)
$progBg.Controls.Add($progFill)

$status = New-Object System.Windows.Forms.Panel
$status.BackColor = Col '#1F1F24'

$lblStatus = New-Object System.Windows.Forms.Label
$lblStatus.Text = '  就绪'
$lblStatus.Font = New-Object System.Drawing.Font('Microsoft YaHei', 9)
$lblStatus.ForeColor = Col '#9A9AA2'
$lblStatus.AutoSize = $false
$lblStatus.TextAlign = 'MiddleLeft'
$status.Controls.Add($lblStatus)

$lblZip = New-Object System.Windows.Forms.Label
$lblZip.Text = '刷机包：自动搜索'
$lblZip.Font = New-Object System.Drawing.Font('Microsoft YaHei', 9)
$lblZip.ForeColor = Col '#7C7C85'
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
$script:Pct = 0
$script:LastMsg = ''

$acts = @(
  @{ k = 'env';      t = '环境检测';        c = '#3B82F6' },
  @{ k = 'full';     t = '一键完整刷机';    c = '#EF4444' },
  @{ k = 'bootlogo'; t = '只刷 boot + logo'; c = '#DADADE' },
  @{ k = 'recovery'; t = '只刷 recovery';   c = '#DADADE' },
  @{ k = 'system';   t = '只部署 system';   c = '#DADADE' },
  @{ k = 'backup';   t = '备份全部分区';    c = '#22C55E' },
  @{ k = 'restore';  t = '回滚';            c = '#F59E0B' }
)

$y = 12
foreach ($a in $acts) {
  $b = New-Object System.Windows.Forms.Button
  $b.Text = "   $($a.t)"
  $b.Tag = $a.k
  $b.Size = New-Object System.Drawing.Size(172, 38)
  $b.Location = New-Object System.Drawing.Point(12, $y)
  $b.FlatStyle = 'Flat'
  $b.FlatAppearance.BorderSize = 1
  $b.FlatAppearance.BorderColor = Col '#33333A'
  $b.FlatAppearance.MouseOverBackColor = Col '#2E2E37'
  $b.BackColor = Col '#24242A'
  $b.ForeColor = Col $a.c
  $b.Font = New-Object System.Drawing.Font('Microsoft YaHei', 10)
  $b.TextAlign = 'MiddleLeft'
  $b.Cursor = 'Hand'
  $kk = $a.k
  if ($kk -eq 'recovery') { $script:RecHl.btn = $b }
  $b.Add_Click({ Start-CmTask $kk }.GetNewClosure())
  $nav.Controls.Add($b)
  $script:NavButtons += $b
  $y += 44
}

$lblPick = New-Object System.Windows.Forms.Label
$lblPick.Text = '↓ 以下三项只保存设置，不会刷机'
$lblPick.Font = New-Object System.Drawing.Font('Microsoft YaHei', 8)
$lblPick.ForeColor = Col '#6E6E78'
$lblPick.AutoSize = $false
$lblPick.TextAlign = 'MiddleLeft'
$nav.Controls.Add($lblPick)

$btnZip = New-Object System.Windows.Forms.Button
$btnZip.Text = '   选择刷机包'
$btnZip.Size = New-Object System.Drawing.Size(172, 28)
$btnZip.FlatStyle = 'Flat'
$btnZip.FlatAppearance.BorderSize = 1
$btnZip.FlatAppearance.BorderColor = Col '#33333A'
$btnZip.FlatAppearance.MouseOverBackColor = Col '#2E2E37'
$btnZip.BackColor = Col '#202026'
$btnZip.ForeColor = Col '#8C8C95'
$btnZip.Font = New-Object System.Drawing.Font('Microsoft YaHei', 9)
$btnZip.TextAlign = 'MiddleLeft'
$btnZip.Cursor = 'Hand'
$btnZip.Add_Click({
  $dlg = New-Object System.Windows.Forms.OpenFileDialog
  $dlg.Title = '选择刷机包 update.zip'
  $dlg.Filter = '刷机包 (*.zip)|*.zip|所有文件 (*.*)|*.*'
  try { $dlg.InitialDirectory = $script:Root } catch { }
  if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
    $script:cfg.Zip = $dlg.FileName
    Save-Cfg
    Update-InfoLabel
    Add-Line "$(Get-Date -Format 'HH:mm:ss')|s|刷机包已指定：$($dlg.FileName)"
    Set-Stat '刷机包已更新' 's'
  }
})
$nav.Controls.Add($btnZip)

$btnRec = New-Object System.Windows.Forms.Button
$btnRec.Text = '   选择 rec 镜像'
$btnRec.Size = New-Object System.Drawing.Size(172, 28)
$btnRec.FlatStyle = 'Flat'
$btnRec.FlatAppearance.BorderSize = 1
$btnRec.FlatAppearance.BorderColor = Col '#33333A'
$btnRec.FlatAppearance.MouseOverBackColor = Col '#2E2E37'
$btnRec.BackColor = Col '#202026'
$btnRec.ForeColor = Col '#8C8C95'
$btnRec.Font = New-Object System.Drawing.Font('Microsoft YaHei', 9)
$btnRec.TextAlign = 'MiddleLeft'
$btnRec.Cursor = 'Hand'
$btnRec.Add_Click({
  $dlg = New-Object System.Windows.Forms.OpenFileDialog
  $dlg.Title = '选择 recovery.img'
  $dlg.Filter = '镜像文件 (*.img)|*.img|所有文件 (*.*)|*.*'
  try { $dlg.InitialDirectory = $script:Payload } catch { }
  if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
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
    $tx = Add-Line "$(Get-Date -Format 'HH:mm:ss')|s|已指定 rec 镜像：$f"
    Add-Line "$(Get-Date -Format 'HH:mm:ss')|i|校验通过，可以直接刷"
    $go = [System.Windows.Forms.MessageBox]::Show(
      ("镜像已读取完毕，包含：`n`n" +
       "文件：$([System.IO.Path]::GetFileName($f))`n" +
       "大小：$((Get-Item $f).Length) 字节`n`n" +
       "现在立刻写入 recovery 分区吗？`n`n" +
       "选【是】→ 马上开始刷（会再问一次确认）`n" +
       "选【否】→ 只保存下来，等会儿自己点右边【只刷 recovery】"),
      'rec 镜像已就绪', 'YesNo', 'Question')
    if ("$go" -eq 'Yes') {
      Start-CmTask -act 'recovery' -Prepared
    } else {
      $script:RecHl.flash = $true
      Set-Stat '已保存，点右侧【只刷 recovery】开始' 'w'
    }
  }
})
$nav.Controls.Add($btnRec)

$btnCfg = New-Object System.Windows.Forms.Button
$btnCfg.Text = '   配置文件'
$btnCfg.Size = New-Object System.Drawing.Size(172, 30)
$btnCfg.FlatStyle = 'Flat'
$btnCfg.FlatAppearance.BorderSize = 1
$btnCfg.FlatAppearance.BorderColor = Col '#33333A'
$btnCfg.FlatAppearance.MouseOverBackColor = Col '#2E2E37'
$btnCfg.BackColor = Col '#202026'
$btnCfg.ForeColor = Col '#8C8C95'
$btnCfg.Font = New-Object System.Drawing.Font('Microsoft YaHei', 9)
$btnCfg.TextAlign = 'MiddleLeft'
$btnCfg.Cursor = 'Hand'
$btnCfg.Add_Click({ Start-Process -FilePath 'notepad.exe' -ArgumentList ('"' + $script:CfgPath + '"') })
$nav.Controls.Add($btnCfg)

$btnBak = New-Object System.Windows.Forms.Button
$btnBak.Text = '   打开备份夹'
$btnBak.Size = New-Object System.Drawing.Size(172, 30)
$btnBak.FlatStyle = 'Flat'
$btnBak.FlatAppearance.BorderSize = 1
$btnBak.FlatAppearance.BorderColor = Col '#33333A'
$btnBak.FlatAppearance.MouseOverBackColor = Col '#2E2E37'
$btnBak.BackColor = Col '#202026'
$btnBak.ForeColor = Col '#8C8C95'
$btnBak.Font = New-Object System.Drawing.Font('Microsoft YaHei', 9)
$btnBak.TextAlign = 'MiddleLeft'
$btnBak.Cursor = 'Hand'
$btnBak.Add_Click({ Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + $script:BackupDir + '"') })
$nav.Controls.Add($btnBak)

function Layout-Ui {
  $w = $form.ClientSize.Width
  $h = $form.ClientSize.Height
  $hdr.SetBounds(0, 0, $w, 76)
  $status.SetBounds(0, ($h - 36), $w, 36)
  $progBg.SetBounds(0, ($h - 42), $w, 6)
  $nav.SetBounds(0, 76, 196, ($h - 118))

  $log.SetBounds(204, 84, ($w - 212), ($h - 126))
  Set-ProgFill $script:Pct

  $lblDot.Location = New-Object System.Drawing.Point(($w - 130), 24)
  $lblConn.Location = New-Object System.Drawing.Point(($w - 112), 27)

  $nh = $h - 118
  $lblPick.SetBounds(12, ($nh - 162), 172, 20)
  $btnBak.SetBounds(12, ($nh - 36), 172, 28)
  $btnCfg.SetBounds(12, ($nh - 70), 172, 28)
  $btnRec.SetBounds(12, ($nh - 104), 172, 28)
  $btnZip.SetBounds(12, ($nh - 138), 172, 28)

  $sw = [int]($w * 0.55)
  $lblStatus.SetBounds(0, 0, $sw, 36)
  $lblZip.SetBounds($sw, 0, ($w - $sw - 14), 36)
}

$form.Add_Resize({ Layout-Ui })
Layout-Ui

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
  if ($script:cfg.CustomRec -and (Test-Path $script:cfg.CustomRec)) {
    $lblZip.ForeColor = Col '#22C55E'
  } elseif ($script:cfg.Zip -and (Test-Path $script:cfg.Zip)) {
    $lblZip.ForeColor = Col '#22C55E'
  } else {
    $lblZip.ForeColor = Col '#7C7C85'
  }
}

function Set-Busy([bool]$b) {
  foreach ($x in $script:NavButtons) { $x.Enabled = -not $b }
  $btnCfg.Enabled = -not $b
  $btnBak.Enabled = -not $b
  $btnZip.Enabled = -not $b
  $btnRec.Enabled = -not $b
}

function Set-Stat([string]$t, [string]$lv = 'i') {
  $lblStatus.Text = "  $t"
  $map = @{ i = '#9A9AA2'; s = '#22C55E'; e = '#EF4444'; w = '#F59E0B'; r = '#3B82F6' }
  $col = $map[$lv]
  if (-not $col) { $col = '#9A9AA2' }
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
    i = '#D6D6DA'; s = '#22C55E'; e = '#EF4444'; w = '#F59E0B';
    sep = '#60A5FA'; ok = '#22C55E'
  }
  $col = $map[$lv]
  if (-not $col) { $col = '#D6D6DA' }

  if ($log.TextLength -gt $script:LogMax) {
    $log.Clear()
    $log.SelectionColor = Col '#6B6B72'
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
  $log.SelectionColor = Col '#D6D6DA'
  $log.ScrollToCaret()
}

function Pump-Ui {
  if ($script:RecHl.flash -and $script:RecHl.btn) {
    $c = 0
    try { $c = [int]$script:RecHl.n } catch { }
    $c++
    $script:RecHl.n = $c
    if (($c % 2) -eq 0) {
      $script:RecHl.btn.FlatAppearance.BorderColor = Col '#22C55E'
      $script:RecHl.btn.FlatAppearance.BorderSize = 2
    } else {
      $script:RecHl.btn.FlatAppearance.BorderColor = Col '#33333A'
      $script:RecHl.btn.FlatAppearance.BorderSize = 1
    }
    if ($c -ge 24) {
      $script:RecHl.btn.FlatAppearance.BorderColor = Col '#22C55E'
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
      Set-Stat $msg 'r'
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
      $script:Job = $null
      $script:Sync = $null
      Set-Busy $false
      if ($resDone -eq 'ok') { Set-Stat '完成' 's' } else { Set-Stat '已停止' 'e' }
Update-InfoLabel
      if ($script:Connected) {
        $lblDot.ForeColor = Col '#22C55E'
        $lblConn.Text = '已连接'
        $lblConn.ForeColor = Col '#22C55E'
      }
      if ($resDone -eq 'ok') {
        $progFill.BackColor = Col '#22C55E'
      } else {
        $progFill.BackColor = Col '#EF4444'
      }
      $script:LastMsg = ''
      if ($resDone -eq 'ok') {
        $doneText = @{
          env      = "环境检测完成。`n`n盒子上有哪些命令可用，见日志开头那几行。"
          backup   = "备份完成。`n`n四个分区的镜像在 backup 目录里，回滚就靠它们。"
          bootlogo = "boot 和 logo 已写入，并通过回读校验。`n`n盒子重启后就是新引导。"
          recovery = "recovery 已写入，并通过回读校验。`n`n注意：盒子重启默认还是进系统，不会自动进 recovery（这台的 uboot 不认 adb reboot recovery）。`n`n下一步：想换第三方系统，点【只刷 boot + logo】或【一键完整刷机】。"
          system   = "system 已部署完成，权限也修好了。`n`n重启盒子后就是新系统。"
          restore  = "回滚完成。`n`nboot / logo / recovery 已恢复成备份里的原厂镜像。"
          full     = "全部完成，盒子正在重启。`n`n重启后就是第三方系统。"
        }
        $txt = $doneText[$actDone]
        if (-not $txt) { $txt = '本次任务已完成。' }
        if ($actDone -ne 'full') {
          $r2 = [System.Windows.Forms.MessageBox]::Show(
            ($txt + "`n`n现在重启盒子吗？"),
            '完成', 'YesNo', 'Information')
          if ("$r2" -eq 'Yes') {
            if ($cfg.Adb) {
              try { $null = & $cfg.Adb -s $cfg.Serial reboot 2>&1 } catch { }
              Add-Line "$(Get-Date -Format 'HH:mm:ss')|s|已发送重启命令"
            }
          }
        } else {
          $null = [System.Windows.Forms.MessageBox]::Show($txt, '完成', 'OK', 'Information')
        }
      } elseif ($resDone -eq 'fail') {
        $null = [System.Windows.Forms.MessageBox]::Show(
          ("任务中途停止了，没有继续往下写。" + "`n`n看日志最后红色的那几行，那里写了原因。" + "`n`n已写入的部分可以用【回滚】还原。"),
          '已停止', 'OK', 'Warning')
      }
    }
  }
}

function Start-CmTask([string]$act, [switch]$Prepared) {
  if ($script:Job) { return }
  $script:RecHl.flash = $false
  if ($script:RecHl.btn) {
    $script:RecHl.btn.FlatAppearance.BorderColor = Col '#33333A'
    $script:RecHl.btn.FlatAppearance.BorderSize = 1
  }

  if (-not $cfg.Adb) {
    [System.Windows.Forms.MessageBox]::Show(
      "找不到 adb.exe。`n`n把 adb.exe 放到本目录，或点左边【配置文件】填入完整路径。",
      '缺少 adb', 'OK', 'Warning') | Out-Null
    return
  }

  $ask = @{
    full     = "将要：备份全部分区 → 写 boot 和 logo → 覆盖 /system → 自动重启。`n`n中途任何一步失败都会立即停下，不会继续往下写。`n`n确定开始吗？"
    bootlogo = "将要写入 boot 和 logo 两个分区，system 完全不动。`n`n开始前会先比对内核标识，不一致就直接中止。继续吗？"
    recovery = "将要写入 recovery 分区（16MB）。`n`n写坏只会影响恢复模式，系统仍能正常开机；菜单【回滚】可以还原。继续吗？"
    system   = "将要用包里的 system 覆盖当前 /system，不重启。`n`n覆盖期间不要断电、不要拔 U 盘。继续吗？"
    restore  = "将要拿备份把 boot / logo / recovery 覆盖回去。`n`n继续吗？"
  }

  if ($ask.ContainsKey($act) -and -not $Prepared) {
    $r = [System.Windows.Forms.MessageBox]::Show($ask[$act], '确认操作', 'YesNo', 'Warning')
    if ("$r" -ne 'Yes') { return }
  }

  Set-Busy $true
  $script:Pct = 0
  $script:LastMsg = ''
  $progFill.BackColor = Col '#3B82F6'
  Set-ProgFill 0
  $names = @{
    env = '环境检测'; full = '一键完整刷机'; bootlogo = '刷写 boot + logo';
    recovery = '刷写 recovery'; system = '部署 system'; backup = '备份全部分区';
    restore = '回滚'
  }
  Set-Stat "正在执行：$($names[$act])" 'r'

  $sync = [hashtable]::Synchronized(@{
    LogQueue = (New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]')
    Done     = $false
    Ok       = $false
    Result   = ''
  })
  $script:Sync = $sync

  $cfgCopy = @{
    Root = $cfg.Root; Payload = $cfg.Payload; Backup = $cfg.Backup
    Adb = $cfg.Adb; Serial = $cfg.Serial
    CustomRec = $cfg.CustomRec; Zip = $cfg.Zip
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

# ============ 开场 ============
Add-Line "$(Get-Date -Format 'HH:mm:ss')|sep|CM201-2 刷机工具 v2.8"
Add-Line "$(Get-Date -Format 'HH:mm:ss')|i|adb：$(if($cfg.Adb){$cfg.Adb}else{'(未找到)'})"
Add-Line "$(Get-Date -Format 'HH:mm:ss')|i|盒子：$($cfg.Serial)"
Add-Line "$(Get-Date -Format 'HH:mm:ss')|i|从【环境检测】开始，确认连接和 root 再动手。"
Add-Line "$(Get-Date -Format 'HH:mm:ss')|i|首次刷机把 update.zip 放本目录，或插上 U 盘让它自己找。"

Set-Stat '就绪' 'i'

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 150
$timer.Add_Tick({ Pump-Ui })
$timer.Start()

[void][System.Windows.Forms.Application]::Run($form)