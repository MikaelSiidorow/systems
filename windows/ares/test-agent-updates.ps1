# Run with pwsh or Windows PowerShell on any host. Exercises the embedded
# t3-agent-updates script without invoking real CLI updaters or network.
$ErrorActionPreference = 'Stop'
$config = (Get-Content -Raw -LiteralPath "$PSScriptRoot/t3.dsc.yaml").Replace([string][char]13, '')
$script = ($config.Split([string[]]@('$updater = @'''), 2, 'None')[1] -split "\n          '@")[0].TrimStart([char]10) -replace '(?m)^          ', ''
$hash = [Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($script))
if (!$config.Contains([BitConverter]::ToString($hash).Replace('-', '').ToLowerInvariant())) {
  throw 'Task drift check does not match the installed updater script'
}

$tmpRoot = Join-Path ([IO.Path]::GetTempPath()) ('ares-agent-updates-test-' + [guid]::NewGuid())
$stateDir = Join-Path $tmpRoot 'state'
$localApp = Join-Path $tmpRoot 'localapp'
$userHome = Join-Path $tmpRoot 'home'
New-Item -ItemType Directory -Force (Join-Path $localApp 'agy\bin'), (Join-Path $userHome '.local\bin'), (Join-Path $localApp 'Programs\OpenAI\Codex\bin') | Out-Null
[IO.File]::WriteAllText((Join-Path $localApp 'agy\bin\agy.exe'), 'stub')
[IO.File]::WriteAllText((Join-Path $userHome '.local\bin\claude.exe'), 'stub')
[IO.File]::WriteAllText((Join-Path $localApp 'Programs\OpenAI\Codex\bin\codex.exe'), 'stub')

$origLocal = $env:LOCALAPPDATA
$origHome = $env:USERPROFILE
$origState = $env:T3_AGENT_UPDATE_STATE_DIR
$env:LOCALAPPDATA = $localApp
$env:USERPROFILE = $userHome
$env:T3_AGENT_UPDATE_STATE_DIR = $stateDir

# Replace `exit 1` with throwing a sentinel so we can assert exit status in-process.
$runnable = $script -replace 'if \(\$failed\) \{ exit 1 \}', 'if ($failed) { $script:exitCode = 1 } else { $script:exitCode = 0 }'

try {
  # Pass 1: agy succeeds, claude is busy (skipped, no failure), codex fails (exit 1 -> retryable).
  $script:invoked = New-Object System.Collections.Generic.List[string]
  $script:busyProcs = @('claude')
  $script:failExe = 'codex.exe'
  $script:testNowUtc = [DateTime]::SpecifyKind([DateTime]'2026-12-25T10:00:00', [DateTimeKind]::Utc)
  $script:exitCode = -1

  function Get-Process {
    param([string]$Name)
    if ($script:busyProcs -contains $Name) { return @(@{ Name = $Name; Id = 42 }) }
    return @()
  }
  function Invoke-AgentUpdater {
    param([string]$FilePath, [string]$Arguments, [int]$TimeoutSeconds)
    $leaf = Split-Path -Leaf $FilePath
    $script:invoked.Add("$leaf $Arguments")
    if ($leaf -eq $script:failExe) { return @{ ExitCode = 1; Output = 'network unreachable' } }
    return @{ ExitCode = 0; Output = 'updated' }
  }

  & ([scriptblock]::Create($runnable))
  if ($script:exitCode -ne 1) { throw "Pass 1: expected exitCode 1 on codex failure, got $($script:exitCode)" }
  if (($script:invoked -join ',') -ne 'agy.exe update,codex.exe update') {
    throw "Pass 1: unexpected invocations: $($script:invoked -join ',')"
  }
  if (!(Test-Path (Join-Path $stateDir 'agy.stamp'))) { throw 'Pass 1: agy.stamp missing' }
  if (Test-Path (Join-Path $stateDir 'claude.stamp')) { throw 'Pass 1: claude.stamp should not be written when busy' }
  if (Test-Path (Join-Path $stateDir 'codex.stamp')) { throw 'Pass 1: codex.stamp should not be written on failure' }

  # Pass 2 (2 min later, retry): agy is fresh (skipped), claude still busy (skipped), codex succeeds -> exit 0.
  $script:invoked.Clear()
  $script:failExe = ''
  $script:testNowUtc = $script:testNowUtc.AddMinutes(2)
  & ([scriptblock]::Create($runnable))
  if ($script:exitCode -ne 0) { throw "Pass 2: expected exitCode 0, got $($script:exitCode)" }
  if (($script:invoked -join ',') -ne 'codex.exe update') {
    throw "Pass 2: unexpected invocations: $($script:invoked -join ',')"
  }
  if (!(Test-Path (Join-Path $stateDir 'codex.stamp'))) { throw 'Pass 2: codex.stamp missing' }

  # Pass 3 (6 hours later, claude now idle): agy & codex fresh, claude updates -> exit 0.
  $script:invoked.Clear()
  $script:busyProcs = @()
  $script:testNowUtc = $script:testNowUtc.AddHours(6)
  & ([scriptblock]::Create($runnable))
  if ($script:exitCode -ne 0) { throw "Pass 3: expected exitCode 0, got $($script:exitCode)" }
  if (($script:invoked -join ',') -ne 'claude.exe update') {
    throw "Pass 3: unexpected invocations: $($script:invoked -join ',')"
  }
  if (!(Test-Path (Join-Path $stateDir 'claude.stamp'))) { throw 'Pass 3: claude.stamp missing' }

  # Pass 4 (21 hours after Pass 1): agy & codex are due again; claude is still <20h fresh.
  $script:invoked.Clear()
  $script:testNowUtc = [DateTime]::SpecifyKind([DateTime]'2026-12-26T07:05:00', [DateTimeKind]::Utc)
  & ([scriptblock]::Create($runnable))
  if ($script:exitCode -ne 0) { throw "Pass 4: expected exitCode 0, got $($script:exitCode)" }
  if (($script:invoked -join ',') -ne 'agy.exe update,codex.exe update') {
    throw "Pass 4: unexpected invocations: $($script:invoked -join ',')"
  }

  $logText = Get-Content -Raw -LiteralPath (Join-Path $stateDir 'update.log')
  if ($logText -notmatch 'claude: skipped \(busy: 1 running\)' -or $logText -notmatch 'codex: failed \(exit 1\)') {
    throw "Unexpected update.log contents:`n$logText"
  }
  Write-Output 'All four simulated agent-update passes succeeded'
} finally {
  $env:LOCALAPPDATA = $origLocal
  $env:USERPROFILE = $origHome
  $env:T3_AGENT_UPDATE_STATE_DIR = $origState
  Remove-Item -Recurse -Force $tmpRoot -ErrorAction SilentlyContinue
}
