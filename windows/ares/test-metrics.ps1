# Run with pwsh on any host. Exercise the embedded collector without hardware or network.
$ErrorActionPreference = 'Stop'
$config = (Get-Content -Raw -LiteralPath "$PSScriptRoot/metrics.dsc.yaml").Replace([string][char]13, '')
$script = ($config.Split([string[]]@('$collector = @'''), 2, 'None')[1] -split "\n          '@")[0].TrimStart([char]10) -replace '(?m)^          ', ''
$hash = [Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($script))
if (!$config.Contains([BitConverter]::ToString($hash).Replace('-', '').ToLowerInvariant())) {
  throw 'Task drift check does not match the installed script'
}
$script = $script.Replace("[IO.DriveInfo]::new('C')", '@{ AvailableFreeSpace = 500; TotalSize = 1000 }')
$script = $script.Replace('while ($true) {', 'while ($script:iterations++ -lt 3) {')
$script:iterations = 0
$script:cimCalls = 0
$script:counterCalls = 0
$script:sleeps = 0
$script:failures = New-Object System.Collections.Generic.List[string]
function Start-Sleep {
  param($Seconds)
  if ($Seconds -ne 15) { $script:failures.Add("Unexpected sleep $Seconds") }
  $script:sleeps++
}
function Get-CimInstance {
  $script:cimCalls++
  if ($script:cimCalls -eq 1) { throw 'Transient CIM error' }
  @{ TotalVisibleMemorySize = 1024 }
}
function Get-Partition { @{ DiskNumber = 0 } }
function Get-Disk { @{ BusType = 'NVMe' } }
function Get-StorageReliabilityCounter {
  if ($script:step -gt 1) { throw 'Access denied' }
  @{ Wear = 12; Temperature = 37 }
}
function Get-DiscreteGpuMetrics {
  if ($script:step -eq 1) {
    @{
      gpu_temperature_celsius = 27
      gpu_hotspot_temperature_celsius = 29
      gpu_power_watts = 13
      gpu_fan_rpm = 0
    }
  } elseif ($script:step -eq 2) {
    @{ gpu_temperature_celsius = 58; gpu_fan_rpm = 1450 }
  } elseif ($script:step -eq 3) {
    throw 'ADLX unavailable'
  } else {
    $null
  }
}
function Get-Process {
  if ($script:step -lt 4) {
    @{ Id = 23; WorkingSet64 = 1234; TotalProcessorTime = [TimeSpan]::FromSeconds($script:step * 30) }
  }
}
function Get-Counter {
  param($Counter, $SampleInterval, $MaxSamples)
  $script:counterCalls++
  if ($Counter.Count -ne 9 -or $SampleInterval -ne 15 -or $MaxSamples -le 0) {
    $script:failures.Add('Unexpected counter query')
    return
  }
  if ($script:counterCalls -eq 1) { throw 'Transient counter error' }
  $script:step = 0
  foreach ($offset in 0,15,75,90) {
    $script:step++
    $items = foreach ($i in 8..0) {
      if ($i -eq 5 -and $script:step -eq 4) { continue }
      @{ Path = '\\ares' + $Counter[$i].ToLowerInvariant(); Status = 0; CookedValue = @(75,400,123,456,30,0.04,2,4700,110)[$i] }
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
  if (($script:step -lt 4) -ne ($values.ares_disk_latency_seconds -eq 0.04)) { $script:failures.Add('Invalid latency') }
  if ($values.ares_cpu_usage_ratio -ne 0.75 -or
      $values.ares_disk_queue_depth -ne 2 -or $values.ares_disk_iops -ne 30 -or
      $values.ares_disk_write_bytes_per_second -ne 456) { $script:failures.Add('Invalid host values') }
  if ([Math]::Abs($values.ares_cpu_performance_ratio - 1.1) -gt 1e-9 -or
      [Math]::Abs($values.ares_cpu_frequency_hertz - 5170000000) -gt 1) { $script:failures.Add('Invalid CPU frequency') }
  if (($script:step -lt 3) -ne ($values.ares_disk_wear_percent -eq 12)) { $script:failures.Add('Invalid health cache') }
  if (($script:step -lt 3) -ne ($values.ares_disk_temperature_celsius -eq 37)) { $script:failures.Add('Invalid disk temp cache') }
  if (($script:step -eq 2) -ne ($values.ares_wsl_cpu_cores -eq 2)) { $script:failures.Add('Invalid VM CPU rate') }
  if (($script:step -lt 4) -ne ($values.ares_wsl_memory_bytes -eq 1234)) { $script:failures.Add('Invalid VM memory') }
  if ($script:step -eq 1) {
    if ($values.ares_gpu_temperature_celsius -ne 27 -or
        $values.ares_gpu_hotspot_temperature_celsius -ne 29 -or
        $values.ares_gpu_power_watts -ne 13 -or
        -not $values.ContainsKey('ares_gpu_fan_rpm') -or $values.ares_gpu_fan_rpm -ne 0) {
      $script:failures.Add('Invalid step 1 GPU values (including 0 RPM idle)')
    }
  } elseif ($script:step -eq 2) {
    if ($values.ares_gpu_temperature_celsius -ne 58 -or $values.ares_gpu_fan_rpm -ne 1450 -or
        $values.ContainsKey('ares_gpu_hotspot_temperature_celsius') -or $values.ContainsKey('ares_gpu_power_watts')) {
      $script:failures.Add('Invalid step 2 partial GPU values')
    }
  } else {
    if ($values.ContainsKey('ares_gpu_temperature_celsius') -or $values.ContainsKey('ares_gpu_power_watts') -or
        $values.ContainsKey('ares_gpu_fan_rpm')) {
      $script:failures.Add('Unexpected GPU values after failure')
    }
  }
  $script:passed++
}
$script:passed = 0
& ([scriptblock]::Create($script))
if ($script:failures.Count -gt 0) { throw ($script:failures -join '; ') }
if ($script:sleeps -ne 2) { throw "Expected 2 retry sleeps, got $($script:sleeps)" }
if ($script:passed -ne 4) { throw 'Missing or invalid reports' }
Write-Output 'All four simulated Windows reports passed (with CIM, counter retry, NVMe temp, CPU freq, and ADLX GPU)'
