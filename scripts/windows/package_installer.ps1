<#
.SYNOPSIS
    Package the InkPaper Windows Release output: verify build artifacts, compile
    the Inno Setup installer, produce a portable ZIP, and write SHA256SUMS.txt.

.DESCRIPTION
    Pipeline (any failure stops with a non-zero exit code):

      1. Verify `build\windows\x64\runner\Release` contains inkpaper.exe,
         flutter_windows.dll and the data\ directory.
      2. Locate ISCC.exe and compile scripts\windows\inkpaper_setup.iss into
         `InkPaper-Setup-<version>.exe` (skipped with -SkipIss).
      3. Compress the Release directory into `InkPaper-Portable-<version>.zip`
         (skipped with -SkipZip).
      4. Compute SHA256 for the installer and portable ZIP and write
         `SHA256SUMS.txt` in the standard `hash  filename` two-space format
         (skipped with -SkipSha256).

    Compatible with Windows PowerShell 5.1 and PowerShell 7.

.PARAMETER ProjectRoot
    Flutter project root (containing pubspec.yaml). Default: two levels above
    this script.

.PARAMETER Version
    Release version, e.g. `1.1.159`. Default: parsed from the `version:` field
    of pubspec.yaml (build suffix after `+` is stripped).

.PARAMETER Configuration
    Build configuration tag carried in output names; defaults to `Release`.

.PARAMETER OutputDir
    Directory for the installer, ZIP and checksum file. Default:
    `build\windows\installer`.

.PARAMETER IsccPath
    Explicit path to ISCC.exe. Falls back to $env:ISCC_PATH, PATH, then the
    default Inno Setup 6 install locations.

.PARAMETER SkipIss
    Skip the Inno Setup compile step (no installer produced).

.PARAMETER SkipZip
    Skip the portable ZIP step.

.PARAMETER SkipSha256
    Skip SHA256SUMS.txt generation.

.PARAMETER Clean
    Delete existing files in OutputDir before packaging.

.EXAMPLE
    pwsh -NoProfile -File scripts\windows\package_installer.ps1

.EXAMPLE
    pwsh -NoProfile -File scripts\windows\package_installer.ps1 -Version 1.1.159 `
        -IsccPath "C:\Program Files (x86)\Inno Setup 6\ISCC.exe"

.EXAMPLE
    # CI: verify artifacts, skip local packaging, only checksum what exists.
    pwsh -NoProfile -File scripts\windows\package_installer.ps1 -SkipIss -SkipZip
#>
[CmdletBinding()]
param(
    [string]$ProjectRoot = '',
    [string]$Version = '',
    [string]$Configuration = 'Release',
    [string]$OutputDir = '',
    [string]$IsccPath = '',
    [switch]$SkipIss,
    [switch]$SkipZip,
    [switch]$SkipSha256,
    [switch]$Clean
)

$ErrorActionPreference = 'Stop'
$script:StartedAt = Get-Date

function Resolve-ProjectRoot {
    param([string]$Root)
    if ([string]::IsNullOrWhiteSpace($Root)) {
        $candidate = Join-Path $PSScriptRoot '..\..'
    }
    else {
        $candidate = $Root
    }
    $full = [System.IO.Path]::GetFullPath($candidate)
    if (-not (Test-Path -LiteralPath (Join-Path $full 'pubspec.yaml'))) {
        throw "ProjectRoot 不是 Flutter 工程（缺少 pubspec.yaml）：$full"
    }
    return (Get-Item -LiteralPath $full).FullName
}

function Resolve-Version {
    param([string]$Explicit, [string]$PubspecPath)
    if (-not [string]::IsNullOrWhiteSpace($Explicit)) {
        return $Explicit.Trim()
    }
    if (-not (Test-Path -LiteralPath $PubspecPath)) {
        throw "无法读取 pubspec.yaml 解析版本：$PubspecPath"
    }
    $line = Select-String -LiteralPath $PubspecPath -Pattern '^version:\s*(.+?)\s*$' |
        Select-Object -First 1
    if ($null -eq $line) {
        throw 'pubspec.yaml 中未找到 version: 字段。'
    }
    $raw = $line.Matches[0].Groups[1].Value.Trim()
    # 形如 1.1.159+10262 或 1.1.159-beta.1+10262：去掉 +build 后缀，保留预发布后缀。
    $raw = $raw.Split('+')[0].Trim()
    if ($raw -notmatch '^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$') {
        throw "pubspec.yaml 版本号无法识别：$raw"
    }
    return $raw
}

function Find-Iscc {
    param([string]$Explicit)
    if (-not [string]::IsNullOrWhiteSpace($Explicit)) {
        if (Test-Path -LiteralPath $Explicit) { return $Explicit }
        throw "指定的 IsccPath 不存在：$Explicit"
    }
    if (-not [string]::IsNullOrWhiteSpace($env:ISCC_PATH)) {
        if (Test-Path -LiteralPath $env:ISCC_PATH) { return $env:ISCC_PATH }
        throw "环境变量 ISCC_PATH 指向的 ISCC.exe 不存在：$env:ISCC_PATH"
    }
    $cmd = Get-Command ISCC.exe -ErrorAction SilentlyContinue
    if ($null -ne $cmd) {
        if (-not [string]::IsNullOrWhiteSpace($cmd.Source)) { return $cmd.Source }
        return $cmd.Path
    }
    $candidates = @(
        "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe",
        "$env:ProgramFiles\Inno Setup 6\ISCC.exe"
    )
    foreach ($candidate in $candidates) {
        if (-not [string]::IsNullOrWhiteSpace($candidate) -and
            (Test-Path -LiteralPath $candidate)) {
            return $candidate
        }
    }
    return $null
}

function Invoke-Iscc {
    param([string]$Iscc, [string]$IssFile, [string]$AppVersion, [string]$OutDir)
    $trimmedOutDir = $OutDir.TrimEnd('\', '/')
    $arguments = @(
        '/Q',
        "/DMyAppVersion=$AppVersion",
        "/DMyOutputDir=$trimmedOutDir",
        $IssFile
    )
    Write-Host "==> ISCC 编译安装包" -ForegroundColor Cyan
    Write-Host "    ISCC : $Iscc"
    Write-Host "    脚本 : $IssFile"
    # PS 5.1 在 ErrorActionPreference=Stop 时会把原生命令写入 stderr 的进度信息
    # 当成终止错误；执行期间临时放回 Continue，以真实退出码作为失败判据。
    $previousPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $lines = @(& $Iscc @arguments 2>&1 | ForEach-Object { "$_" })
        $code = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previousPreference
    }
    foreach ($line in $lines) { Write-Host $line }
    if ($code -ne 0) {
        throw "ISCC 编译失败（exit $code）。"
    }
}

try {
    $root = Resolve-ProjectRoot -Root $ProjectRoot
    $pubspec = Join-Path $root 'pubspec.yaml'
    $version = Resolve-Version -Explicit $Version -PubspecPath $pubspec

    $releaseDir = Join-Path $root "build\windows\x64\runner\$Configuration"
    if ([string]::IsNullOrWhiteSpace($OutputDir)) {
        $outDir = (Join-Path $root 'build\windows\installer').TrimEnd('\', '/')
    }
    else {
        $outDir = [System.IO.Path]::GetFullPath($OutputDir).TrimEnd('\', '/')
    }

    Write-Host 'InkPaper Windows 安装包打包' -ForegroundColor Cyan
    Write-Host "ProjectRoot : $root"
    Write-Host "Version     : $version"
    Write-Host "ReleaseDir  : $releaseDir"
    Write-Host "OutputDir   : $outDir"

    # ---- 1. 校验 Release 产物 ----------------------------------------------
    $exe = Join-Path $releaseDir 'inkpaper.exe'
    $runnerDll = Join-Path $releaseDir 'flutter_windows.dll'
    $dataDir = Join-Path $releaseDir 'data'
    foreach ($required in @($exe, $runnerDll)) {
        if (-not (Test-Path -LiteralPath $required -PathType Leaf)) {
            throw "缺少 Release 产物：$required"
        }
    }
    if (-not (Test-Path -LiteralPath $dataDir -PathType Container)) {
        throw "缺少 Release 数据目录：$dataDir"
    }

    # ---- 1.5 确保 MCP stdio 桥接器与配套 SKILL.md 随包分发 ------------------
    # CI（release.yml / windows-desktop.yml）直接跑 `flutter build windows --release`
    # 后进入本脚本，若 Release 目录尚未包含 inkpaper-mcp.exe，在此自动补编译。
    $mcpBridgeSrc = Join-Path $root 'tool\inkpaper_mcp_bridge.dart'
    $mcpBridgeExe = Join-Path $releaseDir 'inkpaper-mcp.exe'
    if (Test-Path -LiteralPath $mcpBridgeSrc -PathType Leaf) {
        if (-not (Test-Path -LiteralPath $mcpBridgeExe -PathType Leaf)) {
            $dartCmd = Get-Command dart -ErrorAction SilentlyContinue
            if ($null -eq $dartCmd) {
                throw '未找到 dart 命令，无法编译 inkpaper-mcp.exe。'
            }
            $dartExe = if (-not [string]::IsNullOrWhiteSpace($dartCmd.Source)) { $dartCmd.Source } else { $dartCmd.Path }
            Write-Host ''
            Write-Host '==> 编译 MCP stdio 桥接器 (inkpaper-mcp.exe)' -ForegroundColor Cyan
            $prevPref = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            try {
                $mcpLines = @(& $dartExe 'compile' 'exe' $mcpBridgeSrc '-o' $mcpBridgeExe 2>&1 | ForEach-Object { "$_" })
                $mcpCode = $LASTEXITCODE
            }
            finally {
                $ErrorActionPreference = $prevPref
            }
            foreach ($line in $mcpLines) { Write-Host $line }
            if ($mcpCode -ne 0 -or -not (Test-Path -LiteralPath $mcpBridgeExe -PathType Leaf)) {
                throw "编译 inkpaper-mcp.exe 失败（exit $mcpCode）。"
            }
        }
    }
    $mcpSkillSrc = Join-Path $root 'skills\inkpaper\SKILL.md'
    if (Test-Path -LiteralPath $mcpSkillSrc -PathType Leaf) {
        $mcpSkillDestDir = Join-Path $releaseDir 'skills\inkpaper'
        if (-not (Test-Path -LiteralPath $mcpSkillDestDir)) {
            New-Item -ItemType Directory -Path $mcpSkillDestDir -Force | Out-Null
        }
        Copy-Item -LiteralPath $mcpSkillSrc -Destination (Join-Path $mcpSkillDestDir 'SKILL.md') -Force
    }

    if (-not (Test-Path -LiteralPath $outDir)) {
        New-Item -ItemType Directory -Path $outDir -Force | Out-Null
    }
    elseif ($Clean) {
        Get-ChildItem -LiteralPath $outDir -Force | Remove-Item -Recurse -Force
    }

    $produced = @()

    # ---- 2. Inno Setup 安装包 ---------------------------------------------
    $installerExe = Join-Path $outDir "InkPaper-Setup-$version.exe"
    if (-not $SkipIss) {
        $issFile = Join-Path $root 'scripts\windows\inkpaper_setup.iss'
        if (-not (Test-Path -LiteralPath $issFile)) {
            throw "缺少 Inno Setup 脚本：$issFile"
        }
        $iscc = Find-Iscc -Explicit $IsccPath
        if ($null -eq $iscc) {
            throw ('未找到 ISCC.exe。请安装 Inno Setup 6（https://jrsoftware.org/isdl.php），' +
                '或通过 -IsccPath / $env:ISCC_PATH 指定；若要跳过安装包编译请加 -SkipIss。')
        }
        Invoke-Iscc -Iscc $iscc -IssFile $issFile -AppVersion $version -OutDir $outDir
        if (-not (Test-Path -LiteralPath $installerExe -PathType Leaf)) {
            throw "ISCC 完成但未找到安装包：$installerExe"
        }
        $produced += $installerExe
    }
    else {
        Write-Host ''
        Write-Host '==> 跳过 Inno Setup 编译（-SkipIss）' -ForegroundColor DarkYellow
    }

    # ---- 3. 便携 ZIP --------------------------------------------------------
    $portableZip = Join-Path $outDir "InkPaper-Portable-$version.zip"
    if (-not $SkipZip) {
        if (Test-Path -LiteralPath $portableZip) {
            Remove-Item -LiteralPath $portableZip -Force
        }
        Write-Host ''
        Write-Host '==> 生成便携 ZIP' -ForegroundColor Cyan
        Compress-Archive -Path (Join-Path $releaseDir '*') -DestinationPath $portableZip
        if (-not (Test-Path -LiteralPath $portableZip -PathType Leaf)) {
            throw "便携 ZIP 未生成：$portableZip"
        }
        $produced += $portableZip
    }
    else {
        Write-Host ''
        Write-Host '==> 跳过便携 ZIP（-SkipZip）' -ForegroundColor DarkYellow
    }

    # ---- 4. SHA256 ----------------------------------------------------------
    if (-not $SkipSha256) {
        if ($produced.Count -gt 0) {
            $sumsPath = Join-Path $outDir 'SHA256SUMS.txt'
            $lines = @()
            Write-Host ''
            Write-Host '==> 计算 SHA256' -ForegroundColor Cyan
            foreach ($file in $produced) {
                $hash = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLower()
                $name = [System.IO.Path]::GetFileName($file)
                $lines += "$hash  $name"
                $size = (Get-Item -LiteralPath $file).Length
                Write-Host ("    {0}  {1}  ({2:N0} 字节)" -f $hash, $name, $size)
            }
            # 无 BOM 的 UTF-8，避免 sha256sum 类工具把首行 BOM 当成哈希的一部分。
            $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
            [System.IO.File]::WriteAllLines($sumsPath, $lines, $utf8NoBom)
            $produced += $sumsPath
        }
        else {
            Write-Host '==> 没有可校验的产物，跳过 SHA256SUMS.txt' -ForegroundColor DarkYellow
        }
    }
    else {
        Write-Host ''
        Write-Host '==> 跳过 SHA256（-SkipSha256）' -ForegroundColor DarkYellow
    }

    # ---- 汇总 ---------------------------------------------------------------
    $elapsed = (Get-Date) - $script:StartedAt
    Write-Host ''
    Write-Host '================ 打包完成 ================' -ForegroundColor Green
    foreach ($file in $produced) {
        if (Test-Path -LiteralPath $file) {
            $item = Get-Item -LiteralPath $file
            Write-Host ("{0}  ({1:N0} 字节 / {2:N2} MB)" -f $item.FullName, $item.Length, ($item.Length / 1MB))
        }
    }
    Write-Host ("耗时：{0:mm\:ss}" -f $elapsed)
    exit 0
}
catch {
    Write-Host ''
    Write-Host "[package_installer] 失败：$($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
