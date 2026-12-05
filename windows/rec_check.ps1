param(
  [Parameter(Mandatory=$true)][string]$Img,
  [string]$Ref = "",
  [int]$PartSize = 16777216
)

$ErrorActionPreference = "Stop"

if (-not (Test-Path $Img)) { Write-Host "ERR=MISSING"; exit 2 }
$fi = Get-Item $Img

if ($fi.Length -gt $PartSize) { Write-Host "ERR=TOO_BIG"; Write-Host "SIZE=$($fi.Length)"; exit 3 }
if ($fi.Length -lt 4194304)  { Write-Host "ERR=TOO_SMALL"; Write-Host "SIZE=$($fi.Length)"; exit 3 }

$fs = [System.IO.File]::OpenRead($Img)
$buf = New-Object byte[] 64
[void]$fs.Read($buf, 0, 64)
$fs.Close()

$ascii8 = [System.Text.Encoding]::ASCII.GetString($buf, 0, 8)
$u32 = [BitConverter]::ToUInt32($buf, 0)

$isBoot = $ascii8.StartsWith("ANDROID!")
$isUimg = ($u32 -eq 0x27051956)
$fmt = ""
if ($isBoot) { $fmt = "boot_v0" }
elseif ($isUimg) { $fmt = "uimage" }
else { Write-Host "ERR=BAD_MAGIC"; exit 4 }

$bytes = [System.IO.File]::ReadAllBytes($Img)
$text = [System.Text.Encoding]::ASCII.GetString($bytes)
$m = [regex]::Matches($text, "Linux-[0-9A-Za-z_.]+")
$kernel = ""
if ($m.Count -gt 0) { $kernel = $m[0].Value }

$md5 = (Get-FileHash -Algorithm MD5 -Path $Img).Hash.ToLower()

Write-Host "OK=1"
Write-Host "SIZE=$($fi.Length)"
Write-Host "FORMAT=$fmt"
Write-Host "KERNEL=$kernel"
Write-Host "MD5=$md5"

if ($Ref -ne "" -and (Test-Path $Ref)) {
  $rb = [System.IO.File]::ReadAllBytes($Ref)
  $rt = [System.Text.Encoding]::ASCII.GetString($rb)
  $rm = [regex]::Matches($rt, "Linux-[0-9A-Za-z_.]+")
  $rk = ""
  if ($rm.Count -gt 0) { $rk = $rm[0].Value }
  Write-Host "REF_KERNEL=$rk"
  if ($rk -ne "" -and $kernel -ne "" -and $rk -ne $kernel) {
    Write-Host "KERNEL_MISMATCH=1"
  } else {
    Write-Host "KERNEL_MISMATCH=0"
  }
}

exit 0
