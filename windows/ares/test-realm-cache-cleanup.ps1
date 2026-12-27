$ErrorActionPreference = 'Stop'
$config = (Get-Content -Raw -LiteralPath "$PSScriptRoot/cleanup.dsc.yaml").Replace([string][char]13, '')
$script = ($config.Split([string[]]@('$cleanup = @'''), 2, 'None')[1] -split "\n          '@")[0].TrimStart([char]10) -replace '(?m)^          ', ''
$hash = [Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($script))
if (!$config.Contains([BitConverter]::ToString($hash).Replace('-', '').ToLowerInvariant())) {
  throw 'Task drift check does not match the installed cleanup script'
}

. ([scriptblock]::Create($script))
$root = Join-Path $env:TEMP ([guid]::NewGuid().ToString())
$profileDir = "$root\work\debug"
$dep = "$profileDir\deps\libtest-0123456789abcdef.rlib"
$crate = "$profileDir\incremental\test-123456789abc"
$now = [datetime]::UtcNow
try {
    foreach ($dir in "$profileDir\.fingerprint", "$profileDir\deps", "$crate\s-123") {
        $null = New-Item -ItemType Directory -Force -Path $dir
    }
    foreach ($file in 'deps\notes.txt', 'test.exe') {
        Set-Content "$profileDir\$file" 'fixture'
    }
    Set-Content "$crate\s-123\cache.bin" 'fixture'
    Set-Content $dep 'fixture'
    function Assert-Count($days, $expected) {
        $found = @(Clear-Profile $profileDir $now.AddDays($days))
        if ($found.Count -ne $expected) { throw "At $days days expected $expected items, got $found" }
    }
    Assert-Count 8 0
    Set-Content "$profileDir\.cargo-lock" 'fixture'
    Assert-Count 1 0
    Assert-Count 4 1
    Assert-Count 8 2
    $lock = [IO.File]::Open("$profileDir\.cargo-lock", 'Open','ReadWrite','None')
    try { Assert-Count 8 0 } finally { $lock.Dispose() }
    foreach ($file in '.cargo-build-lock', '.cargo-artifact-lock') {
        Set-Content "$profileDir\$file" 'fixture'
        $lock = [IO.File]::Open("$profileDir\$file", 'Open','ReadWrite','None')
        try { Assert-Count 8 0 } finally { $lock.Dispose() }
        Assert-Count 8 2
    }
    if (!(Test-Path $dep) -or !(Test-Path $crate)) { throw 'Dry run modified files' }
    $Apply = $true
    Assert-Count 8 2
    if ((Test-Path $dep) -or (Test-Path $crate)) { throw 'Cleanup missed old files' }
    if (!(Test-Path "$profileDir\deps\notes.txt") -or !(Test-Path "$profileDir\test.exe")) { throw 'Removed unrelated files' }
    Assert-Count 8 0
    'Realm cleanup tests passed'
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force
}
