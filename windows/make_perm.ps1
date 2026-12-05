param(
  [Parameter(Mandatory=$true)][Alias('Zip','ZipPath')][string]$ZipPath,
  [Parameter(Mandatory=$true)][string]$Out
)

Add-Type -AssemblyName System.IO.Compression.FileSystem

if (-not (Test-Path $ZipPath)) {
  Write-Host "update.zip not found: $ZipPath"
  exit 1
}

$zip = [System.IO.Compression.ZipFile]::OpenRead($ZipPath)
$sb = New-Object System.Text.StringBuilder
[void]$sb.AppendLine("#!/system/bin/sh")

foreach ($e in $zip.Entries) {
  if ($e.FullName -notlike 'system/*') { continue }
  if ($e.FullName.EndsWith('/')) { continue }
  $modeRaw = ($e.ExternalAttributes -shr 16) -band 0xFFF
  if ($modeRaw -eq 0) { $modeRaw = 0x1A4 }   # 0644 default
  $mode = [Convert]::ToString($modeRaw, 8).PadLeft(3, '0')
  [void]$sb.AppendLine("chmod $mode '/" + $e.FullName + "' 2>/dev/null")
}

$zip.Dispose()

$text = $sb.ToString().Replace("`r`n", "`n")
$enc = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText($Out, $text, $enc)

Write-Host "permission script written: $Out"
