# Build the companion app without Gradle: javac -> d8 -> aapt2 -> zipalign -> apksigner.
#
#   .\app\build.ps1             build app\out\zero2.apk
#   .\app\build.ps1 -Install    also install it on the device connected with adb
#
# Needs a JDK (17) and the Android SDK (ANDROID_HOME) with a platform and build-tools.
param([switch]$Install)
$ErrorActionPreference = 'Stop'
$app = $PSScriptRoot
$sdk = if ($env:ANDROID_HOME) { $env:ANDROID_HOME } else { Join-Path $env:LOCALAPPDATA 'Android\Sdk' }
$bt = (Get-ChildItem (Join-Path $sdk 'build-tools') | Sort-Object { [version]$_.Name } | Select-Object -Last 1).FullName
$jar = Join-Path (Get-ChildItem (Join-Path $sdk 'platforms') | Sort-Object { [int]($_.Name -replace '\D') } | Select-Object -Last 1).FullName 'android.jar'
$out = Join-Path $app 'out'
Remove-Item $out -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force (Join-Path $out 'classes') | Out-Null

function Run([string]$exe, [string[]]$a) {
    & $exe @a
    if ($LASTEXITCODE -ne 0) { throw "$exe failed" }
}

$src = (Get-ChildItem (Join-Path $app 'src') -Recurse -Filter *.java).FullName
Run 'javac' (@('-nowarn', '-source', '11', '-target', '11', '-encoding', 'UTF-8', '-classpath', $jar, '-d', (Join-Path $out 'classes')) + $src)
$classes = (Get-ChildItem (Join-Path $out 'classes') -Recurse -Filter *.class).FullName
Run (Join-Path $bt 'd8.bat') (@('--lib', $jar, '--min-api', '31', '--output', $out) + $classes)
Run (Join-Path $bt 'aapt2.exe') @('link', '-o', (Join-Path $out 'base.apk'), '-I', $jar, '--manifest', (Join-Path $app 'AndroidManifest.xml'))
Push-Location $out
try { Run 'jar' @('-uf', 'base.apk', 'classes.dex') } finally { Pop-Location }
Run (Join-Path $bt 'zipalign.exe') @('-f', '4', (Join-Path $out 'base.apk'), (Join-Path $out 'zero2.apk'))

$ks = Join-Path $app 'debug.keystore'
if (-not (Test-Path $ks)) {
    Run 'keytool' @('-genkeypair', '-keystore', $ks, '-storepass', 'android', '-keypass', 'android', '-alias', 'debug',
        '-keyalg', 'RSA', '-keysize', '2048', '-validity', '10000', '-dname', 'CN=Zero2 Debug')
}
Run (Join-Path $bt 'apksigner.bat') @('sign', '--ks', $ks, '--ks-pass', 'pass:android', '--key-pass', 'pass:android', (Join-Path $out 'zero2.apk'))
Write-Host "built $(Join-Path $out 'zero2.apk')"
if ($Install) {
    Run 'adb' @('install', '-r', (Join-Path $out 'zero2.apk'))
    adb shell pm grant dev.zero2.companion android.permission.BLUETOOTH_SCAN
    adb shell pm grant dev.zero2.companion android.permission.BLUETOOTH_CONNECT
}
