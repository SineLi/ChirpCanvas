<#
.SYNOPSIS
Builds an unsigned ARM64 HAP for testing HarmonyOS hosted privacy before release.
.EXAMPLE
./App/tool/build_harmony_privacy_test.ps1 -PrivacyStatementUrl 'https://example.com/privacy'
.NOTES
Requires the pinned Flutter OH SDK and DevEco Studio. The output is an unsigned
HAP. Use a separate checkout for concurrent App builds.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][uri]$PrivacyStatementUrl,
    [switch]$RecordPairing
)

$ErrorActionPreference = 'Stop'
if (!$PrivacyStatementUrl.IsAbsoluteUri -or $PrivacyStatementUrl.Scheme -ne 'https' -or
    !$PrivacyStatementUrl.Host -or $PrivacyStatementUrl.UserInfo) {
    throw 'Use an HTTPS privacy statement URL without credentials.'
}

$app = Split-Path -Parent $PSScriptRoot
$workspace = Split-Path -Parent $app
$localTools = Join-Path $workspace '.toolchains'
$sdk = Join-Path $localTools 'flutter-ohos'
$ohos = Join-Path $app 'ohos'
$devEco = $env:CHIRP_DEVECO_HOME
if (!$devEco) { $devEco = Join-Path $env:ProgramFiles 'Huawei/DevEco Studio' }
$hvigor = Join-Path $devEco 'tools/hvigor/bin/hvigorw.bat'
if (!(Test-Path -LiteralPath $hvigor -PathType Leaf)) { throw 'Set CHIRP_DEVECO_HOME to the DevEco Studio installation.' }

$target = if ($RecordPairing) { 'lib/harmony_review_recording.dart' } else { 'lib/main.dart' }
$variant = if ($RecordPairing) { 'privacy-recording' } else { 'privacy-test' }
$package = Join-Path $app "build/ohos/hap/ChirpCanvas-harmony-$variant-arm64-unsigned.hap"
$manifest = Join-Path $ohos 'entry/src/main/module.json5'
$hvigorProject = Join-Path $ohos 'hvigorfile.ts'
$buildFiles = @(
    $manifest
    $hvigorProject
    (Join-Path $ohos 'AppScope/app.json5')
    (Join-Path $ohos 'build-profile.json5')
    (Join-Path $ohos 'oh-package.json5')
    (Join-Path $ohos 'entry/oh-package.json5')
    (Join-Path $ohos 'entry/src/main/resources/base/profile/buildinfo.json5')
)
$buildLock = [IO.File]::Open((Join-Path $localTools 'harmony-privacy-test.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
$original = @{}
$pluginName = "flutter-hvigor-privacy-aot-$([guid]::NewGuid().ToString('N'))"
$nodeModules = Join-Path $ohos 'node_modules'
$plugin = Join-Path $nodeModules $pluginName
$har = Join-Path $ohos 'har'
$hadHar = Test-Path -LiteralPath $har
$previousEnv = @{}

try {
    foreach ($file in $buildFiles) {
        $original[$file] = if (Test-Path -LiteralPath $file) { [IO.File]::ReadAllBytes($file) } else { $null }
    }
    $manifestJson = [Text.Encoding]::UTF8.GetString([byte[]]$original[$manifest]) | ConvertFrom-Json
    $metadata = @($manifestJson.module.metadata | Where-Object { $_ })
    if ($metadata.name -like 'appgallery_privacy_*') { throw 'The entry module already contains hosted privacy metadata.' }
    $metadata += @{ name = 'appgallery_privacy_hosted'; value = '1' }
    $metadata += @{ name = 'appgallery_privacy_link_privacy_statement'; value = $PrivacyStatementUrl.AbsoluteUri }
    $manifestJson.module | Add-Member -Force NoteProperty metadata $metadata

    # Prepare SDK paths, local packages and the matching release engine with the normal builder.
    & (Join-Path $app 'flutter.ps1') build hap --release --no-pub --no-codesign --target-platform ohos-arm64 --target $target
    if ($LASTEXITCODE) { throw "Flutter release preparation failed ($LASTEXITCODE)." }

    # The pinned Flutter OH plugin normally takes both modes from Hvigor. Use a local
    # copy so Hvigor can emit the debug manifest while Flutter uses its release engine.
    $pluginSource = Join-Path $sdk 'packages/flutter_tools/hvigor'
    New-Item -ItemType Directory -Path $plugin | Out-Null
    Copy-Item -LiteralPath @("$pluginSource/index.ts", "$pluginSource/package.json") -Destination $plugin
    Copy-Item -LiteralPath "$pluginSource/src" -Destination $plugin -Recurse
    $pluginFile = Join-Path $plugin 'src/plugin/flutter-hvigor-plugin.ts'
    $pluginCode = [IO.File]::ReadAllText($pluginFile)
    $buildMode = 'const buildMode = buildModeFor(appContext.getBuildMode())'
    $hvigorCode = [IO.File]::ReadAllText($hvigorProject)
    $pluginImport = "from 'flutter-hvigor-plugin'"
    if (!$pluginCode.Contains($buildMode) -or !$hvigorCode.Contains($pluginImport)) {
        throw 'The Flutter OH plugin changed. Review the AOT mode override before building again.'
    }
    [IO.File]::WriteAllText($pluginFile, $pluginCode.Replace($buildMode, "const buildMode = 'release'"))
    [IO.File]::WriteAllText($hvigorProject, $hvigorCode.Replace($pluginImport, "from '$pluginName'"))
    [IO.File]::WriteAllText($manifest, ($manifestJson | ConvertTo-Json -Depth 40))

    $profile = Join-Path $localTools 'profile'
    $buildEnv = @{
        DEVECO_SDK_HOME = Join-Path $devEco 'sdk'
        JAVA_HOME = Join-Path $devEco 'jbr'
        NODE_HOME = Join-Path $devEco 'tools/node'
        PATH = "$(Join-Path $devEco 'tools/node');$(Join-Path $devEco 'tools/ohpm/bin');$(Join-Path $sdk 'bin');$env:PATH"
        USERPROFILE = $profile
        APPDATA = Join-Path $profile 'AppData/Roaming'
        PUB_CACHE = Join-Path $localTools 'pub-cache'
    }
    foreach ($name in $buildEnv.Keys) {
        $previousEnv[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
        [Environment]::SetEnvironmentVariable($name, $buildEnv[$name], 'Process')
    }
    Push-Location -LiteralPath $ohos
    try {
        & $hvigor assembleHap -p 'product=default' -p 'buildMode=debug' -p 'TARGET_PLATFORM=ohos-arm64' `
            -p "FLUTTER_TARGET=$target" --no-daemon
        if ($LASTEXITCODE) { throw "HarmonyOS debug packaging failed ($LASTEXITCODE)." }
    } finally { Pop-Location }

    $built = Join-Path $ohos 'entry/build/default/outputs/default/entry-default-unsigned.hap'
    $archive = [IO.Compression.ZipFile]::OpenRead($built)
    try {
        $reader = [IO.StreamReader]::new($archive.GetEntry('module.json').Open())
        try { $builtManifest = $reader.ReadToEnd() | ConvertFrom-Json } finally { $reader.Dispose() }
        $builtMetadata = @{}
        foreach ($entry in $builtManifest.module.metadata) { $builtMetadata[$entry.name] = $entry.value }
        if (!$builtManifest.app.debug -or $builtManifest.app.buildMode -ne 'debug' -or
            $builtMetadata['appgallery_privacy_hosted'] -ne '1' -or
            $builtMetadata['appgallery_privacy_link_privacy_statement'] -cne $PrivacyStatementUrl.AbsoluteUri -or
            !$archive.GetEntry('libs/arm64-v8a/libapp.so') -or $archive.Entries.Name -contains 'kernel_blob.bin') {
            throw 'The HAP must contain the Harmony debug manifest, privacy URL and Flutter AOT library.'
        }
    } finally { $archive.Dispose() }
    Copy-Item -LiteralPath $built -Destination $package
    Write-Output $package
} finally {
    foreach ($file in $original.Keys) {
        if ($null -ne $original[$file]) { [IO.File]::WriteAllBytes($file, [byte[]]$original[$file]) }
        elseif (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file }
    }
    foreach ($name in $previousEnv.Keys) { [Environment]::SetEnvironmentVariable($name, $previousEnv[$name], 'Process') }
    foreach ($directory in @($plugin, $(if (!$hadHar) { $har }))) {
        if ($directory -and (Test-Path -LiteralPath $directory)) {
            $resolved = (Resolve-Path -LiteralPath $directory).Path
            if ($resolved -ne $directory) { throw "Unexpected generated directory path: $resolved" }
            Remove-Item -LiteralPath $resolved -Recurse
        }
    }
    $buildLock.Dispose()
}
