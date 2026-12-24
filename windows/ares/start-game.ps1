#Requires -Version 7.0
# Run in a foreground PowerShell on Ares. Ctrl+C tears down this session only.
[CmdletBinding()]
param([string] $Checkout = "$HOME\Documents\git\realm-sidecar")

$ErrorActionPreference = 'Stop'
$server = (Resolve-Path -LiteralPath "$Checkout\target\mp\release\realm-room.exe").Path
$tailscale = (Get-Command tailscale.exe -CommandType Application).Source
$ip = & $tailscale ip -4
if ($LASTEXITCODE -ne 0 -or $ip -ne '100.64.0.27') {
    throw 'Expected Ares at 100.64.0.27 on the tailnet.'
}
foreach ($package in 'pkg', 'pkg-gl') {
    foreach ($file in 'realm_room.js', 'realm_room_bg.wasm') {
        if (!(Test-Path -LiteralPath "$Checkout\multiplayer\web\$package\$file" -PathType Leaf)) {
            throw "Build the browser packages first. Missing $package/$file."
        }
    }
}

# Don't take over another game or forward an unrelated loopback listener.
$routes = & $tailscale serve status --json | ConvertFrom-Json
if ($LASTEXITCODE -ne 0 -or $routes.TCP.'18080' -or
    (Get-NetTCPConnection -State Listen -LocalPort 18080 -ErrorAction SilentlyContinue) -or
    (Get-NetUDPEndpoint -LocalAddress $ip -LocalPort 5000 -ErrorAction SilentlyContinue)) {
    throw 'Check Tailscale Serve and stop any previous room on UDP 5000 or TCP 18080 first.'
}

$room = $null
$forward = $null
try {
    $room = Start-Process -FilePath $server -WindowStyle Hidden -PassThru `
        -WorkingDirectory "$Checkout\multiplayer" -ArgumentList @(
            'server', '--bind', $ip, '--port', '5000', '--http', '18080',
            '--site', 'https://game.miksu.app/', '--no-telemetry', '--tailnet-game-art'
        )
    $deadline = [DateTime]::UtcNow.AddSeconds(90)
    while (!(Get-NetTCPConnection -State Listen -LocalAddress 127.0.0.1 -LocalPort 18080 `
            -OwningProcess $room.Id -ErrorAction SilentlyContinue)) {
        if ($room.HasExited -or [DateTime]::UtcNow -gt $deadline) {
            throw 'The room did not start its loopback web server.'
        }
        Start-Sleep -Milliseconds 500
    }
    $info = Invoke-RestMethod 'http://127.0.0.1:18080/room-info' -TimeoutSec 5
    if ($info -notmatch '^server=100\.64\.0\.27:5000&cert=[0-9a-f]{64}$') {
        throw 'Unexpected room endpoint.'
    }

    # A foreground Serve rule disappears when its CLI process exits. Never
    # reset Serve here, as it also carries the two T3 environments.
    $forward = Start-Process -FilePath $tailscale -WindowStyle Hidden -PassThru `
        -ArgumentList 'serve --yes --tcp=18080 tcp://127.0.0.1:18080'
    Write-Host 'Starting https://game.miksu.app/ on the tailnet. Press Ctrl+C to stop.'
    while (!$room.HasExited -and !$forward.HasExited) { Start-Sleep -Seconds 1 }
    if ($forward.HasExited) { throw 'Tailscale Serve stopped.' }
    if ($room.ExitCode -ne 0) { throw "Room exited with code $($room.ExitCode)." }
} finally {
    foreach ($process in $forward, $room) {
        if ($process -and !$process.HasExited) { Stop-Process -InputObject $process }
    }
}
