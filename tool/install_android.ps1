# 在已准备好依赖和生成代码的工作区，构建当前手机的单 ABI Release 包。
[CmdletBinding()]
param(
    [string]$Serial = $env:ANDROID_SERIAL,
    [switch]$BuildOnly
)

$ErrorActionPreference = 'Stop'
$package = 'com.example.aetherlink_flutter'

function Get-InstalledVersionCode {
    $info = adb -s $Serial shell dumpsys package $package
    if ($LASTEXITCODE -ne 0) { throw '无法读取手机上的应用版本。' }
    $match = [regex]::Match(($info -join "`n"), '(?m)^\s*versionCode=(\d+)\b')
    if ($match.Success) { return [int]$match.Groups[1].Value }
    if ($info -match 'Unable to find package') { return 0 }
    throw '无法确认已安装的版本号，请检查设备连接和包管理器。'
}

Push-Location -LiteralPath (Split-Path -Parent $PSScriptRoot)
try {
    if (-not $Serial) {
        $devices = @(adb devices | ForEach-Object {
            if ($_ -match '^(\S+)\s+device\s*$') { $Matches[1] }
        })
        if ($LASTEXITCODE -ne 0 -or $devices.Count -ne 1) {
            throw '需要一台已授权的在线设备。多台设备请用 -Serial 指定 adb devices 中的序列号。'
        }
        $Serial = $devices[0]
    }

    $abi = adb -s $Serial shell getprop ro.product.cpu.abi
    if ($LASTEXITCODE -ne 0 -or -not $abi) { throw "无法读取设备 $Serial 的 ABI。" }
    $abi = $abi.Trim()
    # Flutter Gradle 插件为分包的 versionCode 叠加 ABI 编号 × 1000。
    $target, $offset = switch ($abi) {
        'arm64-v8a'   { 'android-arm64'; 2000 }
        'armeabi-v7a' { 'android-arm'; 1000 }
        'x86_64'      { 'android-x64'; 4000 }
        default       { throw "Flutter 不支持此 ABI（$abi）。" }
    }
    $version = Get-Content -LiteralPath pubspec.yaml -Raw -Encoding UTF8
    if ($version -notmatch '(?m)^version:\s*\S+\+(\d+)\b') {
        throw '无法读取 pubspec.yaml 的构建号。'
    }
    $base = [int]$Matches[1]
    $installed = Get-InstalledVersionCode
    $number = [Math]::Max($base, ($installed + 1 - $offset))
    $expected = $offset + $number
    Write-Host "设备 $Serial  |  $abi  |  versionCode $installed -> $expected  |  构建号 $number"

    flutter build apk --release --no-pub --split-per-abi --target-platform $target --build-number $number
    if ($LASTEXITCODE -ne 0) { throw '构建失败，未安装。' }

    $apk = Get-Item -LiteralPath "build/app/outputs/flutter-apk/app-$abi-release.apk"
    $metadata = Get-Content -LiteralPath 'build/app/outputs/apk/release/output-metadata.json' -Raw | ConvertFrom-Json
    $output = @($metadata.elements | Where-Object { $_.outputFile -eq $apk.Name })
    if ($metadata.applicationId -ne $package -or $output.Count -ne 1 -or $output[0].versionCode -ne $expected) {
        throw 'APK 包名或版本号与预期不符，未安装。'
    }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [System.IO.Compression.ZipFile]::OpenRead($apk.FullName)
    try {
        $abis = @($archive.Entries | ForEach-Object {
            if ($_.FullName -match '^lib/([^/]+)/.+\.so$') { $Matches[1] }
        } | Sort-Object -Unique)
        if ($abis.Count -ne 1 -or $abis[0] -ne $abi -or -not $archive.GetEntry("lib/$abi/libapp.so")) {
            throw 'APK 内的原生库与目标 ABI 不符，未安装。'
        }
    } finally {
        $archive.Dispose()
    }
    Write-Host "已验证单 ABI 包 $($apk.FullName)"
    if ($BuildOnly) { return }

    adb -s $Serial install -r $apk.FullName
    if ($LASTEXITCODE -ne 0) { throw '覆盖安装失败，未尝试卸载或清除数据。' }
    if ((Get-InstalledVersionCode) -ne $expected) { throw '手机回读的版本号不符合预期。' }
    Write-Host "已确认安装 $package ($expected)  |  $abi"
} finally {
    Pop-Location
}
