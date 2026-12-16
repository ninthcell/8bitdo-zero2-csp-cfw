# Build the firmware (zigfw/) and install it on the Zero 2 over USB.
#
#   .\firmware\update.ps1            build + install
#   .\firmware\update.ps1 -Restore   put the official 1.08 firmware back
#
# Put the pad in update mode first:
#   running Zig firmware : hold SELECT + START for 1 s (yellow strobe), then plug USB in
#   anything else        : USB unplugged, pad off, hold L + R and press START until the LED blinks,
#                          then plug USB in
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

Write-Host 'Waiting for the bootloader (USB 2dc8:3208)...'
while ($true) {
    & $py -I (Join-Path $fw 'flash.py') probe 2>$null | Out-Null
    if ($LASTEXITCODE -eq 0) { break }
    Start-Sleep -Seconds 1
}

if ($Restore) {
    & $py -I (Join-Path $fw 'flash.py') restore
    if ($LASTEXITCODE -ne 0) { throw 'restore failed (the bootloader stays; run this again)' }
    Write-Host 'Done. The official firmware is back.'
    exit 0
}

& $py -I (Join-Path $fw 'tools\gen_keymap.py')
if ($LASTEXITCODE -ne 0) { throw 'keymap generation failed' }

Push-Location (Join-Path $fw 'zigfw')
try { zig build; if ($LASTEXITCODE -ne 0) { throw 'zig build failed' } } finally { Pop-Location }

$dat = Join-Path $fw 'out\zigfw.dat'
& $py -I (Join-Path $fw 'pack.py') (Join-Path $fw 'zigfw\zig-out\bin\zero2.bin') -o $dat
if ($LASTEXITCODE -ne 0) { throw 'pack failed' }
& $py -I (Join-Path $fw 'flash.py') flash $dat --custom --no-backup
if ($LASTEXITCODE -ne 0) { throw 'flash failed (the bootloader stays; run this again)' }
Write-Host 'Done. Press START to start the pad (with USB connected it waits in charging mode).'
