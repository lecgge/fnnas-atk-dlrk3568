param(
  [string]$Port = "COM3",
  [int]$Baud = 1500000,
  [int]$Seconds = 45,
  [string]$OutFile = "com3-boot.log",
  [string]$Send = ""
)
$ErrorActionPreference = 'Stop'
$sp = New-Object System.IO.Ports.SerialPort $Port,$Baud,None,8,One
$sp.ReadTimeout = 200
$sp.WriteTimeout = 1000
$sp.DtrEnable = $false
$sp.RtsEnable = $false
$sp.Open()
Write-Host "OPENED $Port @ $Baud -> $OutFile (listening ${Seconds}s)"
$fs = [System.IO.File]::Open($OutFile, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write, [System.IO.FileShare]::ReadWrite)
$buf = New-Object byte[] 8192
if ($Send -ne "") {
  $bytes = [System.Text.Encoding]::ASCII.GetBytes($Send)
  $sp.Write($bytes, 0, $bytes.Length)
}
$end = (Get-Date).AddSeconds($Seconds)
$total = 0
try {
  while ((Get-Date) -lt $end) {
    $avail = $sp.BytesToRead
    if ($avail -gt 0) {
      $toRead = [Math]::Min($avail, $buf.Length)
      $n = $sp.Read($buf, 0, $toRead)
      if ($n -gt 0) {
        $fs.Write($buf, 0, $n)
        $fs.Flush()
        $total += $n
      }
    } else {
      Start-Sleep -Milliseconds 30
    }
  }
} finally {
  $fs.Close()
  $sp.Close()
}
Write-Host "CLOSED $Port, total bytes=$total"
