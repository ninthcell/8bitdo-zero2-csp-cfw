# Build the custom firmware from keymap.json and install it on the Zero 2 over USB.
#   .\firmware\update.ps1            build + flash
#   .\firmware\update.ps1 -Restore   put the official 1.08 firmware back
# Needs the official firmware 1.08 at firmware/official/zero2_v108.dat (see tools/prepare.py).
param([switch]$Restore)
$ErrorActionPreference = 'Stop'
$fw = $PSScriptRoot
$py = Join-Path $fw '.venv\Scripts\python.exe'
if (-not (Test-Path $py)) {
    python -m venv (Join-Path $fw '.venv')
    & $py -m pip install -q -r (Join-Path $fw 'requirements.txt')
}

# 8BitDo's firmware is not in the repository: derive what the build needs from your own copy of
# the official 1.08 (firmware/official/zero2_v108.dat), checked by SHA-256.
& $py -I (Join-Path $fw 'tools\prepare.py')
if ($LASTEXITCODE -ne 0) { throw 'preparation failed: see the message above' }

if (-not $Restore) {
    & $py -I (Join-Path $fw 'build.py')
    if ($LASTEXITCODE -ne 0) { throw 'build failed' }
}

Write-Host ''
Write-Host 'Put the pad in bootloader mode:'
Write-Host '  1) unplug the USB cable   2) hold START 3 s to turn it off'
Write-Host '  3) hold L + R, press START until the LED keeps blinking   4) plug the cable in'
while ($true) {
    & $py -I (Join-Path $fw 'flash.py') probe 2>$null | Out-Null
    if ($LASTEXITCODE -eq 0) { break }
    Start-Sleep -Seconds 1
}

if ($Restore) {
    & $py -I (Join-Path $fw 'flash.py') restore
} else {
    & $py -I (Join-Path $fw 'flash.py') flash (Join-Path $fw 'out\zero2_v108_csp.dat')
}
if ($LASTEXITCODE -ne 0) { throw 'flash failed (the bootloader stays; run this again or use -Restore)' }
