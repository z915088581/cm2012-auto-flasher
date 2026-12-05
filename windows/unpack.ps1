param(
  [Parameter(Mandatory=$true)][string]$Zip,
  [Parameter(Mandatory=$true)][string]$Out,
  [Parameter(Mandatory=$true)][string]$Items
)

Add-Type -AssemblyName System.IO.Compression.FileSystem

if (-not (Test-Path $Zip)) { Write-Host "zip not found"; exit 1 }
if (-not (Test-Path $Out)) { New-Item -ItemType Directory -Path $Out -Force | Out-Null }

$want = $Items.Split(',')
$z = [System.IO.Compression.ZipFile]::OpenRead($Zip)
$n = 0

foreach ($e in $z.Entries) {
  if ($e.FullName.EndsWith('/')) { continue }
  $hit = $false
  foreach ($w in $want) {
    if ($w -eq 'system') {
      if ($e.FullName -like 'system/*') { $hit = $true }
    } elseif ($e.FullName -eq $w) {
      $hit = $true
    } elseif ($e.Name -eq $w -and $e.FullName -eq $e.Name) {
      $hit = $true
    }
  }
  if (-not $hit) { continue }

  $dest = Join-Path $Out $e.FullName
  $dir = Split-Path $dest -Parent
  if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
  [System.IO.Compression.ZipFileExtensions]::ExtractToFile($e, $dest, $true)
  $n++
}

$z.Dispose()
Write-Host "extracted $n files"
