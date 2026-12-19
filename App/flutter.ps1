# Use the pinned Flutter SDK and project-local state for this invocation.
$ErrorActionPreference = 'Stop'

function Set-ProcessVariable($Name, $Value) {
    if ($null -eq $Value) {
        Remove-Item -LiteralPath "Env:$Name" -ErrorAction SilentlyContinue
    } else {
        [Environment]::SetEnvironmentVariable($Name, $Value, 'Process')
    }
}

$workspace = Split-Path -Parent $PSScriptRoot
$localTools = Join-Path $workspace '.toolchains'
$sdk = Join-Path $localTools 'flutter-ohos'
$flutter = Join-Path $sdk $(if ($IsLinux -or $IsMacOS) { 'bin/flutter' } else { 'bin/flutter.bat' })
$pathSeparator = [IO.Path]::PathSeparator
$pin = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'flutter-sdk.json') | ConvertFrom-Json
$setup = $args.Count -ge 1 -and $args[0] -eq 'setup'
$setupWithoutOhos = $setup -and $args.Count -eq 2 -and $args[1] -eq '--no-ohos'
if ($setup -and $args.Count -gt 1 -and !$setupWithoutOhos) {
    throw 'Usage: flutter.ps1 setup [--no-ohos]'
}

if (!(Test-Path -LiteralPath $flutter -PathType Leaf)) {
    if (!$setup) { throw 'Run .\App\flutter.ps1 setup to install the pinned SDK first.' }
    if (Test-Path -LiteralPath $sdk) { throw "The SDK directory is incomplete: $sdk" }
    New-Item -ItemType Directory -Force -Path $localTools | Out-Null
    git -c core.longpaths=true clone --depth 1 --single-branch --branch $pin.tag $pin.repository $sdk
    if ($LASTEXITCODE -ne 0) { throw 'Could not clone Flutter OH.' }
}
$revision = git -C $sdk rev-parse HEAD
if ($LASTEXITCODE -ne 0 -or $revision -ne $pin.revision) {
    throw "Expected Flutter OH $($pin.tag) at $($pin.revision) in $sdk."
}

$profileDir = Join-Path $localTools 'profile'
$roamingDir = Join-Path $profileDir 'AppData\Roaming'
New-Item -ItemType Directory -Force -Path $roamingDir | Out-Null
$processEnv = @{
    FLUTTER_ROOT = $sdk
    PUB_CACHE = Join-Path $localTools 'pub-cache'
    GRADLE_USER_HOME = Join-Path $localTools 'gradle'
    NPM_CONFIG_CACHE = Join-Path $localTools 'npm-cache'
    USERPROFILE = $profileDir
    APPDATA = $roamingDir
    FLUTTER_SUPPRESS_ANALYTICS = 'true'
    PATH = "$(Join-Path $sdk 'bin')$pathSeparator$env:PATH"
}

# Pub checks out Git dependencies inside the project cache on Windows.
$gitConfigIndex = [int]$env:GIT_CONFIG_COUNT
$processEnv["GIT_CONFIG_KEY_$gitConfigIndex"] = 'core.longpaths'
$processEnv["GIT_CONFIG_VALUE_$gitConfigIndex"] = 'true'
$processEnv.GIT_CONFIG_COUNT = [string]($gitConfigIndex + 1)

# Keep ADB keys and Android debug signing in the user's Android SDK home.
# Resolve it before replacing USERPROFILE for Flutter's project-local state.
if (!$env:ANDROID_USER_HOME -and $env:USERPROFILE) {
    $processEnv.ANDROID_USER_HOME = Join-Path $env:USERPROFILE '.android'
}

$devEco = $env:CHIRP_DEVECO_HOME
if (!$devEco -and $env:ProgramFiles) { $devEco = Join-Path $env:ProgramFiles 'Huawei\DevEco Studio' }
$devEcoSdk = if ($devEco) { Join-Path $devEco 'sdk' }
if ($devEcoSdk -and (Test-Path -LiteralPath $devEcoSdk -PathType Container)) {
    $processEnv.DEVECO_SDK_HOME = $devEcoSdk
    $processEnv.OHOS_HOME = $null
    $processEnv.OHOS_SDK_HOME = $null
    $processEnv.HOS_SDK_HOME = $null
    $processEnv.JAVA_HOME = Join-Path $devEco 'jbr'
    $processEnv.NODE_HOME = Join-Path $devEco 'tools\node'
    $devEcoBins = @(
        $processEnv.NODE_HOME
        (Join-Path $devEco 'tools\ohpm\bin')
        (Join-Path $devEco 'tools\hvigor\bin')
    )
    $processEnv.PATH = ($devEcoBins + @($processEnv.PATH)) -join $pathSeparator
} elseif ($env:CHIRP_DEVECO_HOME) {
    throw "DevEco SDK not found: $devEcoSdk"
}

$flutterArgs = $args
if ($args.Count -ge 2 -and $args[0] -eq 'build' -and $args[1] -in @('hap', 'app')) {
    # Flutter OH otherwise derives both versions from pubspec.yaml and overwrites AppScope.
    $harmonyVersion = (Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'ohos/AppScope/app.json5') | ConvertFrom-Json).app
    if (!($args -match '^--build-name(?:=|$)')) {
        $flutterArgs += "--build-name=$($harmonyVersion.versionName)"
    }
    if (!($args -match '^--build-number(?:=|$)')) {
        $flutterArgs += "--build-number=$($harmonyVersion.versionCode)"
    }

    $sdkLocation = $processEnv.DEVECO_SDK_HOME
    if (!$sdkLocation) { $sdkLocation = $env:DEVECO_SDK_HOME }
    if ($sdkLocation) {
        $sdkInfo = Join-Path $sdkLocation 'default\sdk-pkg.json'
        if (Test-Path -LiteralPath $sdkInfo -PathType Leaf) {
            $platform = (Get-Content -Raw -LiteralPath $sdkInfo | ConvertFrom-Json).data.platformVersion
            $installedSdk = $null
            if ([version]::TryParse($platform, [ref]$installedSdk) -and $installedSdk -lt [version]'26.0.0') {
                throw "HarmonyOS SDK $platform is too old for Flutter OH $($pin.tag). Install DevEco Studio 26.0.0 Release with its HarmonyOS SDK."
            }
        }
    }
}

$previousEnv = @{}
Push-Location -LiteralPath $PSScriptRoot
try {
    foreach ($name in $processEnv.Keys) {
        $previousEnv[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
        Set-ProcessVariable $name $processEnv[$name]
    }
    if ($setup) {
        & $flutter --version
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
        if ($setupWithoutOhos) {
            & $flutter config --no-enable-ohos
            if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
        }
        & $flutter pub get --enforce-lockfile
    } else {
        & $flutter @flutterArgs
    }
    exit $LASTEXITCODE
} finally {
    foreach ($name in $previousEnv.Keys) {
        Set-ProcessVariable $name $previousEnv[$name]
    }
    Pop-Location
}
