param(
  [Parameter(Mandatory=$true)][string]$Img
)
# 读 boot/recovery 镜像里的内核版本串 Linux-x.x.x，用于判断镜像是否匹配本机
# 输出：第一行即内核串，读不到则输出空

if (-not (Test-Path $Img)) { exit 1 }
$b = [System.IO.File]::ReadAllBytes($Img)
$s = [System.Text.Encoding]::ASCII.GetString($b)
$m = [regex]::Match($s, "Linux-[0-9A-Za-z_.]+")
if ($m.Success) {
  [Console]::WriteLine($m.Value)
} else {
  [Console]::WriteLine("")
}