# Run with pwsh on any host. Exercise the embedded collector without hardware or network.
$ErrorActionPreference = 'Stop'
$config = (Get-Content -Raw -LiteralPath "$PSScriptRoot/metrics.dsc.yaml").Replace([string][char]13, '')
$script = ($config.Split([string[]]@('$collector = @'''), 2, 'None')[1] -split "\n          '@")[0].TrimStart([char]10) -replace '(?m)^          ', ''
$hash = [Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($script))
if (!$config.Contains([BitConverter]::ToString($hash).Replace('-', '').ToLowerInvariant())) {
  throw 'Task drift check does not match the installed script'
}
$script = $script.Replace("[IO.DriveInfo]::new('C')", '@{ AvailableFreeSpace = 500; TotalSize = 1000 }')
function Get-CimInstance { @{ TotalVisibleMemorySize = 1024 } }
function Get-Partition { @{ DiskNumber = 0 } }
function Get-Disk { @{ BusType = 'NVMe' } }
function Get-StorageReliabilityCounter {
  if ($script:step -gt 1) { throw 'Access denied' }
  @{ Wear = 12 }
}
function Get-Process {
  if ($script:step -lt 4) {
    @{ Id = 23; WorkingSet64 = 1234; TotalProcessorTime = [TimeSpan]::FromSeconds($script:step * 30) }
  }
}
function Get-Counter {
  param($Counter, $SampleInterval, [switch]$Continuous)
  if ($Counter.Count -ne 7 -or $SampleInterval -ne 15) { throw 'Unexpected counter set' }
  $script:step = 0
  foreach ($offset in 0,15,3650,3665) {
    $script:step++
    $items = foreach ($i in 6..0) {
      if ($i -eq 5 -and $script:step -eq 4) { continue }
      @{ Path = '\\ares' + $Counter[$i].ToLowerInvariant(); Status = 0; CookedValue = @(75,400,123,456,30,0.04,2)[$i] }
    }
    @{ Timestamp = [DateTimeOffset]::FromUnixTimeSeconds(1700000000 + $offset)
       CounterSamples = $items }
  }
}
function Invoke-RestMethod {
  param($Body)
  $values = @{}
  foreach ($metric in ($Body | ConvertFrom-Json).resourceMetrics[0].scopeMetrics[0].metrics) {
    $values[$metric.name] = $metric.gauge.dataPoints[0].asDouble
  }
  if (($script:step -lt 4) -ne ($values.ares_disk_latency_seconds -eq 0.04)) { throw 'Invalid latency' }
  if ($values.ares_cpu_usage_ratio -ne 0.75 -or
      $values.ares_disk_queue_depth -ne 2 -or $values.ares_disk_iops -ne 30 -or
      $values.ares_disk_write_bytes_per_second -ne 456) { throw 'Invalid host values' }
  if (($script:step -lt 3) -ne ($values.ares_disk_wear_percent -eq 12)) { throw 'Invalid health cache' }
  if (($script:step -eq 2) -ne ($values.ares_wsl_cpu_cores -eq 2)) { throw 'Invalid VM CPU rate' }
  if (($script:step -lt 4) -ne ($values.ares_wsl_memory_bytes -eq 1234)) { throw 'Invalid VM memory' }
  $script:passed++
}
$script:passed = 0
& ([scriptblock]::Create($script))
if ($script:passed -ne 4) { throw 'Missing or invalid reports' }
Write-Output 'All four simulated Windows reports passed'
