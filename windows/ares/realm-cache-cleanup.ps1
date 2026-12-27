# Install once as the Ares user. Without switches, only report candidates.
[CmdletBinding()]
param([switch]$Install, [switch]$Apply)

$ErrorActionPreference = 'Stop'
$name = 'realm-cache-cleanup'
$base = Join-Path $env:LOCALAPPDATA 'RealmCacheCleanup'
if ($Install) {
    $null = New-Item -ItemType Directory -Force -Path $base
    $path = Join-Path $base "$name.ps1"
    Copy-Item -LiteralPath $PSCommandPath -Destination $path -Force
    $action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" `
        -Argument "-NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File `"$path`" -Apply"
    $principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType S4U -RunLevel Limited
    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 30)
    Register-ScheduledTask -TaskName $name -Action $action -Principal $principal -Settings $settings `
        -Trigger (New-ScheduledTaskTrigger -Daily -At '05:30') -Force
    return
}

function Test-PlainDirectory($Path) {
    if (!(Test-Path -LiteralPath $Path -PathType Container)) { return $false }
    return !((Get-Item -LiteralPath $Path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)
}

function Clear-Profile($Path, $Now) {
    if (!(Test-PlainDirectory "$Path\.fingerprint")) { return }
    $locks = @()
    try {
        # Open existing lock files only. A sharing violation means Cargo is busy.
        foreach ($file in '.cargo-lock', '.cargo-build-lock', '.cargo-artifact-lock') {
            try {
                $locks += [IO.File]::Open("$Path\$file", 'Open', 'ReadWrite', 'None')
            } catch [IO.IOException] {
                return
            }
        }
        $items = @(Get-ChildItem -LiteralPath $Path -Force)
        foreach ($sub in 'deps', 'incremental', 'examples') {
            $dir = "$Path\$sub"
            if (!(Test-PlainDirectory $dir)) { continue }
            $items += @(Get-ChildItem -LiteralPath $dir -Force)
        }
        $latest = ($items | Measure-Object LastWriteTimeUtc -Maximum).Maximum
        if ($latest -gt $Now.AddDays(-3)) { return }

        $incremental = "$Path\incremental"
        if (Test-PlainDirectory $incremental) {
            foreach ($crate in (Get-ChildItem -LiteralPath $incremental -Directory -Force)) {
                if ($crate.Name -notmatch '^[a-z0-9_]+-[a-z0-9]{10,}$' -or !(Test-PlainDirectory $crate.FullName)) { continue }
                # Rust stores sessions one level below each crate. Never follow junctions.
                $children = @(Get-ChildItem -LiteralPath $crate.FullName -Force)
                if ($children | Where-Object { $_.Attributes -band [IO.FileAttributes]::ReparsePoint }) { continue }
                $files = foreach ($child in $children) {
                    if ($child.PSIsContainer) { Get-ChildItem -LiteralPath $child.FullName -Force } else { $child }
                }
                if ($files | Where-Object { $_.PSIsContainer -or ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $_.LastWriteTimeUtc -gt $Now.AddDays(-3) }) { continue }
                if ($Apply) { [IO.Directory]::Delete($crate.FullName, $true) }
                $crate.FullName
            }
        }
        if ($latest -gt $Now.AddDays(-7)) { return }
        foreach ($file in $items) {
            if ($file.PSIsContainer -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) { continue }
            if ($file.DirectoryName -notin "$Path\deps", "$Path\examples") { continue }
            if ($file.Name -notmatch '[-_][0-9a-f]{16}\.(d|o|rlib|rmeta|pdb|lib|exp|exe|dll|wasm)$|\.rcgu\.o$') { continue }
            if ($Apply) { [IO.File]::Delete($file.FullName) }
            $file.FullName
        }
    } finally {
        foreach ($lock in $locks) { $lock.Dispose() }
    }
}

function Invoke-Cleanup($Root) {
    $now = [datetime]::UtcNow
    if (!(Test-PlainDirectory $Root)) { return }
    if (Get-Process cargo,rustc,rust-analyzer -ErrorAction SilentlyContinue) { return }
    $running = @(Get-Process | ForEach-Object { $_.Path } | Where-Object { $_ })
    # The target tree also contains recordings, source checkouts and packaged games.
    foreach ($rel in '.', 'practice', 'work', 'work2', 'dbg-sh', 'mp-dbg', 'mp-web', 'partner-room', 'mp', 'shadows\target\practice', 'shadows\multiplayer\target') {
        $basePath = $Root
        foreach ($part in ($rel -split '\\')) {
            if ($part -ne '.') { $basePath = Join-Path $basePath $part }
            if (!(Test-PlainDirectory $basePath)) { $basePath = $null; break }
        }
        if (!$basePath) { continue }
        foreach ($target in $basePath, "$basePath\wasm32-unknown-unknown") {
            if (!(Test-PlainDirectory $target)) { continue }
            foreach ($kind in 'debug', 'release') {
                $profile = "$target\$kind"
                if ($rel -eq 'mp' -and $kind -eq 'release') { continue }
                if (!(Test-PlainDirectory $profile) -or ($running | Where-Object { $_.StartsWith("$profile\", 'OrdinalIgnoreCase') })) { continue }
                Clear-Profile $profile $now
            }
        }
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    $root = "$HOME\Documents\git\realm-sidecar\target"
    if ($Apply) {
        $null = New-Item -ItemType Directory -Force -Path $base
        $count = (Invoke-Cleanup $root | Measure-Object).Count
        "$(Get-Date -Format o) removed $count compiler files or incremental directories" | Set-Content "$base\last-run.log"
    } else {
        Invoke-Cleanup $root
    }
}
