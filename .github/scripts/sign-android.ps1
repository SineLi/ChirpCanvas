$ErrorActionPreference = 'Stop'

if (!$env:ANDROID_KEYSTORE_BASE64 -or !$env:ANDROID_KEYSTORE_PASSWORD -or
    !$env:ANDROID_KEY_ALIAS -or $env:ANDROID_SIGNER_SHA256 -notmatch '^[0-9a-fA-F]{64}$') {
    throw 'Set both Android signing secrets and the alias and SHA-256 fingerprint variables.'
}
$sdk = $env:ANDROID_HOME
if (!$sdk) { throw 'ANDROID_HOME is missing.' }
$extension = if ($IsWindows) { '.bat' } else { '' }
$signer = Join-Path $sdk "build-tools/36.0.0/apksigner$extension"
if (!(Test-Path -LiteralPath $signer)) {
    & (Join-Path $sdk "cmdline-tools/latest/bin/sdkmanager$extension") 'build-tools;36.0.0'
    if ($LASTEXITCODE) { throw 'Android Build Tools installation failed.' }
}
$keystore = Join-Path $env:RUNNER_TEMP ('chirpcanvas-' + [Guid]::NewGuid().ToString('N') + '.p12')
$destination = Join-Path $env:RUNNER_TEMP 'chirpcanvas-apk-signed'
New-Item -ItemType Directory -Path $destination -Force | Out-Null
try {
    [IO.File]::WriteAllBytes($keystore, [Convert]::FromBase64String($env:ANDROID_KEYSTORE_BASE64))
    Remove-Item Env:ANDROID_KEYSTORE_BASE64
    $version = (Select-String -LiteralPath 'App/pubspec.yaml' -Pattern '^version:\s*([0-9]+\.[0-9]+\.[0-9]+)').Matches[0].Groups[1].Value
    $checksums = [System.Collections.Generic.List[string]]::new()
    foreach ($abi in 'armeabi-v7a', 'arm64-v8a', 'x86_64') {
        $inputApk = "App/build/app/outputs/flutter-apk/app-$abi-release.apk"
        $fileName = "ChirpCanvas-$version-$abi.apk"
        $outputApk = Join-Path $destination $fileName
        & $signer sign --ks $keystore --ks-key-alias $env:ANDROID_KEY_ALIAS --ks-pass env:ANDROID_KEYSTORE_PASSWORD --key-pass env:ANDROID_KEYSTORE_PASSWORD --out $outputApk $inputApk
        if ($LASTEXITCODE) { throw "Signing failed for $abi." }
        $verification = & $signer verify --verbose --print-certs $outputApk
        if ($LASTEXITCODE) { throw "APK verification failed for $abi." }
        $pattern = 'Signer #1 certificate SHA-256 digest: ' + $env:ANDROID_SIGNER_SHA256
        if (!($verification -match "^$pattern$")) { throw "Unexpected signing certificate for $abi." }
        $hash = (Get-FileHash -LiteralPath $outputApk -Algorithm SHA256).Hash.ToLowerInvariant()
        $checksums.Add("$hash  $fileName")
        Write-Output "Verified release certificate for $abi."
    }
    $checksumPath = Join-Path $destination 'SHA256SUMS.txt'
    [IO.File]::WriteAllText($checksumPath, ($checksums -join "`n") + "`n", [Text.UTF8Encoding]::new($false))
    Write-Output "Wrote SHA-256 checksums to $checksumPath."
} finally {
    Remove-Item Env:ANDROID_KEYSTORE_PASSWORD -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $keystore) { Remove-Item -LiteralPath $keystore -Force }
}
