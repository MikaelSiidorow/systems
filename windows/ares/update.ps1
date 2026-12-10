# Lists or installs ares's pending Windows security fixes; see update.sh,
# which runs this as SYSTEM: Windows Update refuses to download or install
# for a remote (SSH) session. Writes its log next to itself.
param(
  [ValidateSet('list', 'install')] [string] $Mode = 'list'
)
$ErrorActionPreference = 'Stop'
$log = Join-Path $PSScriptRoot 'update.log'
function Say($s) { Add-Content -Path $log -Value $s; $s }

try {
  $session = New-Object -ComObject Microsoft.Update.Session
  $searcher = $session.CreateUpdateSearcher()
  # Software only: no drivers. Not hidden, not yet installed.
  $found = $searcher.Search("IsInstalled=0 and IsHidden=0 and Type='Software'").Updates

  # Only security and critical fixes. Never feature upgrades or previews.
  # Classifications by ID: their names are localized.
  $security = '0fa1201d-4330-4fa8-8ae9-b877473b6441'
  $critical = 'e6cf1350-c01b-414d-a61f-263d14d133b4'
  $upgrades = '3689bdc8-b205-4af4-8d4a-a63924c5e9d5'
  $wanted = New-Object -ComObject Microsoft.Update.UpdateColl
  foreach ($u in $found) {
    $cats = @($u.Categories | ForEach-Object { $_.Name })
    $ids = @($u.Categories | ForEach-Object { $_.CategoryID })
    $fix = $ids -contains $security -or $ids -contains $critical
    $skip = $ids -contains $upgrades -or $u.Title -match 'Preview'
    $kb = ($u.KBArticleIDs | ForEach-Object { "KB$_" }) -join ','
    if ($fix -and -not $skip) {
      [void]$wanted.Add($u)
      Say ("  take  {0}  {1}" -f $kb, $u.Title)
    } else {
      Say ("  skip  {0}  {1}  [{2}]" -f $kb, $u.Title, ($cats -join ', '))
    }
  }
  if ($wanted.Count -eq 0) { Say 'Nothing to install.'; exit 0 }
  if ($Mode -eq 'list') { Say "$($wanted.Count) to install with: update.sh install"; exit 0 }

  # A restore point first, and check it exists: Windows skips one silently
  # when another was made recently (power.dsc.yaml lifts that limit). Compare
  # sequence numbers, not counts: when the storage is full, a new point
  # deletes the oldest. Get-CimInstance can't read this class (access
  # denied); Get-ComputerRestorePoint can.
  function Newest { [uint32](@(Get-ComputerRestorePoint) | Measure-Object SequenceNumber -Maximum).Maximum }
  $before = Newest
  $sr = Get-CimClass -Namespace root/default -ClassName SystemRestore
  $r = Invoke-CimMethod -CimClass $sr -MethodName CreateRestorePoint -Arguments @{
    Description = 'Before update.sh install'; RestorePointType = [uint32]12; EventType = [uint32]100
  }
  # The new point shows up a little after the call returns.
  for ($i = 0; $i -lt 24 -and ($after = Newest) -le $before; $i++) { Start-Sleep 5 }
  if ($r.ReturnValue -ne 0 -or $after -le $before) {
    Say "No restore point was made (code $($r.ReturnValue), newest $before -> $after); not installing."
    Say 'Is System Protection on for C:? Turn it on with: Enable-ComputerRestore C:\'; exit 1
  }
  Say "Restore point $after made."

  foreach ($u in $wanted) { if (-not $u.EulaAccepted) { $u.AcceptEula() } }
  $dl = $session.CreateUpdateDownloader(); $dl.Updates = $wanted
  $d = $dl.Download()
  Say "Download result: $($d.ResultCode) (2 = succeeded)"
  $inst = $session.CreateUpdateInstaller(); $inst.Updates = $wanted
  $res = $inst.Install()
  for ($i = 0; $i -lt $wanted.Count; $i++) {
    $ur = $res.GetUpdateResult($i)
    Say ("  {0}  result {1}  hresult 0x{2:X8}" -f $wanted.Item($i).Title, $ur.ResultCode, $ur.HResult)
  }
  Say "Install result: $($res.ResultCode) (2 = succeeded, 3 = some failed, 4 = failed)"
  Say "Reboot required: $($res.RebootRequired). update.sh doesn't reboot; do it when it suits you."
  if ($res.ResultCode -ne 2) { exit 1 }
} catch {
  Say "Error: $($_.Exception.Message)"
  exit 1
} finally {
  Add-Content -Path $log -Value "==done=="
}
