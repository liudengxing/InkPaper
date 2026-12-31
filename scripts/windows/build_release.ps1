<#
.SYNOPSIS
    一键构建 InkPaper Windows Release：pub get -> 修复插件 Junction -> analyze -> 核心桌面/同步测试 -> build windows --release。

.DESCRIPTION
    串联执行 Windows 桌面端发布构建前的全部质量门禁，任何一步失败立即停止并以非 0 退出：

      1. `flutter pub get`
      2. `scripts\windows\setup_symlinks.ps1`（把缺失/损坏的 `.plugin_symlinks` 重建为 NTFS Junction）
      3. `flutter analyze`（门禁：0 error；既有 info/warning 不阻塞，但会打印计数）
      4. `flutter test` 核心桌面与 WebDAV 同步测试
      5. `flutter build windows --release`（门禁：无 MSVC C4819/C2220 编码告警，产物 exe 存在）

    所有步骤输出会同步写入 `build\windows\logs\build_release_<时间戳>.log`。

.PARAMETER ProjectRoot
    Flutter 工程根目录（含 pubspec.yaml）。默认取脚本所在目录的上两级。

.PARAMETER SkipPubGet
    跳过 `flutter pub get`（依赖已解析时使用）。

.PARAMETER SkipAnalyze
    跳过 `flutter analyze`。

.PARAMETER SkipTests
    跳过 `flutter test`。

.PARAMETER TestFiles
    自定义测试文件列表；默认 `test/widget_tests/desktop_shell_test.dart`、`test/unit/webdav_folder_sync_test.dart` 与 `test/services/mcp`。

.EXAMPLE
    pwsh -NoProfile -File scripts\windows\build_release.ps1
    pwsh -NoProfile -File scripts\windows\build_release.ps1 -SkipPubGet -SkipAnalyze
#>
[CmdletBinding()]
param(
    [string]$ProjectRoot = '',
    [switch]$SkipPubGet,
    [switch]$SkipAnalyze,
    [switch]$SkipTests,
    [string[]]$TestFiles = @(
        'test/widget_tests/desktop_shell_test.dart',
        'test/unit/webdav_folder_sync_test.dart',
        'test/services/mcp'
    )
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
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

function Resolve-FlutterExe {
    $cmd = Get-Command flutter -ErrorAction SilentlyContinue
    if ($null -eq $cmd) {
        throw '未找到 flutter 命令，请确认已安装 Flutter SDK 并加入 PATH。'
    }
    if (-not [string]::IsNullOrWhiteSpace($cmd.Source)) { return $cmd.Source }
    return $cmd.Path
}

function Add-LogLine {
    param([string]$Text)
    Add-Content -LiteralPath $script:LogFile -Value $Text -Encoding UTF8
}

function Invoke-FlutterStep {
    param(
        [string]$Label,
        [string[]]$Arguments
    )
    Write-Host ''
    Write-Host "==> $Label" -ForegroundColor Cyan
    Add-LogLine ''
    Add-LogLine "==> $Label"
    # Windows PowerShell 5.1 在 ErrorActionPreference=Stop 时会把原生命令写入 stderr 的
    # 普通进度信息（如 flutter 的 assets 下载提示）当成终止错误；执行期间临时放回 Continue，
    # 以真实退出码作为唯一失败判据。
    $previousPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $lines = @(& $script:FlutterExe @Arguments 2>&1 | ForEach-Object { "$_" })
        $code = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previousPreference
    }
    foreach ($line in $lines) {
        Write-Host $line
        Add-LogLine $line
    }
    Write-Host "<== $Label 退出码：$code" -ForegroundColor $(if ($code -eq 0) { 'Green' } else { 'Red' })
    return [pscustomobject]@{
        ExitCode = $code
        Lines    = $lines
    }
}

try {
    $root = Resolve-ProjectRoot -Root $ProjectRoot
    $script:FlutterExe = Resolve-FlutterExe

    $logDir = Join-Path $root 'build\windows\logs'
    if (-not (Test-Path -LiteralPath $logDir)) {
        New-Item -ItemType Directory -Path $logDir -Force | Out-Null
    }
    $script:LogFile = Join-Path $logDir ("build_release_{0}.log" -f (Get-Date -Format 'yyyyMMdd_HHmmss'))

    Push-Location -LiteralPath $root
    try {
        Write-Host "InkPaper Windows Release 构建" -ForegroundColor Cyan
        Write-Host "ProjectRoot : $root"
        Write-Host "Flutter     : $script:FlutterExe"
        Write-Host "Log         : $script:LogFile"
        Add-LogLine "ProjectRoot : $root"
        Add-LogLine "Flutter     : $script:FlutterExe"

        $symlinkScript = Join-Path $PSScriptRoot 'setup_symlinks.ps1'
        if (-not (Test-Path -LiteralPath $symlinkScript)) {
            throw "缺少脚本：$symlinkScript"
        }

        # ---- 1. flutter pub get ------------------------------------------------
        if (-not $SkipPubGet) {
            $pubGet = Invoke-FlutterStep -Label 'flutter pub get' -Arguments @('pub', 'get')
            if ($pubGet.ExitCode -ne 0) {
                $outputText = ($pubGet.Lines -join "`n")
                $symlinkSymptom = $outputText -match 'Failed to create a link|Cannot create link|plugin_symlinks'
                if ($symlinkSymptom) {
                    Write-Host '[build_release] pub get 因插件符号链接创建失败（无管理员权限/未开启开发者模式时常见），先重建 Junction 后重试 pub get…' -ForegroundColor Yellow
                    Add-LogLine '[build_release] pub get 命中符号链接失败，先重建 Junction 并重试。'
                    & $symlinkScript -ProjectRoot $root
                    if ($LASTEXITCODE -ne 0) {
                        throw "setup_symlinks.ps1 失败（exit $LASTEXITCODE）"
                    }
                    $pubGet = Invoke-FlutterStep -Label 'flutter pub get (retry)' -Arguments @('pub', 'get')
                }
                if ($pubGet.ExitCode -ne 0) {
                    throw "flutter pub get 失败（exit $($pubGet.ExitCode)）"
                }
            }
        }
        else {
            Write-Host ''
            Write-Host '==> 跳过 flutter pub get（-SkipPubGet）' -ForegroundColor DarkYellow
        }

        # ---- 2. 修复插件 Junction ---------------------------------------------
        Write-Host ''
        Write-Host '==> setup_symlinks.ps1' -ForegroundColor Cyan
        Add-LogLine ''
        Add-LogLine '==> setup_symlinks.ps1'
        & $symlinkScript -ProjectRoot $root
        if ($LASTEXITCODE -ne 0) {
            throw "setup_symlinks.ps1 失败（exit $LASTEXITCODE）"
        }

        # ---- 3. flutter analyze ----------------------------------------------
        if (-not $SkipAnalyze) {
            $analyze = Invoke-FlutterStep -Label 'flutter analyze' -Arguments @('analyze', '--no-fatal-infos', '--no-fatal-warnings')
            Write-Host "[build_release] analyze 退出码=$($analyze.ExitCode)"
            Add-LogLine "[build_release] analyze 退出码=$($analyze.ExitCode)"
            if ($analyze.ExitCode -ne 0) {
                throw "flutter analyze 失败（exit $($analyze.ExitCode)），构建中止。"
            }
        }
        else {
            Write-Host ''
            Write-Host '==> 跳过 flutter analyze（-SkipAnalyze）' -ForegroundColor DarkYellow
        }

        # ---- 4. 核心桌面 / 同步单元测试 ---------------------------------------
        if (-not $SkipTests) {
            $existingTests = @()
            foreach ($tf in $TestFiles) {
                $fullTest = Join-Path $root $tf
                if (-not (Test-Path -LiteralPath $fullTest)) {
                    throw "测试文件不存在：$tf"
                }
                $existingTests += $tf
            }
            $testArgs = @('test') + $existingTests
            $test = Invoke-FlutterStep -Label "flutter test ($($existingTests -join ', '))" -Arguments $testArgs
            if ($test.ExitCode -ne 0) {
                throw "flutter test 失败（exit $($test.ExitCode)）"
            }
        }
        else {
            Write-Host ''
            Write-Host '==> 跳过 flutter test（-SkipTests）' -ForegroundColor DarkYellow
        }

        # ---- 5. flutter build windows --release -------------------------------
        $build = Invoke-FlutterStep -Label 'flutter build windows --release' -Arguments @('build', 'windows', '--release')
        if ($build.ExitCode -ne 0) {
            throw "flutter build windows --release 失败（exit $($build.ExitCode)）"
        }

        $encodingHits = @($build.Lines | Where-Object { $_ -match 'C4819|C2220' })
        if ($encodingHits.Count -gt 0) {
            Write-Host '[build_release] 检测到 MSVC 编码告警（C4819/C2220）：' -ForegroundColor Red
            foreach ($hit in $encodingHits) { Write-Host "  $hit" -ForegroundColor Red }
            throw 'MSVC 编码门禁未通过：windows/runner/*.cpp|*.h 禁止出现非 ASCII 字符。'
        }

        $exe = Join-Path $root 'build\windows\x64\runner\Release\inkpaper.exe'
        if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) {
            throw "构建命令成功但未找到产物：$exe"
        }

        # ---- 6. 编译 MCP stdio 桥接器并附带配套 SKILL.md -----------------------
        $releaseDir = Split-Path -Parent $exe
        $mcpBridgeSrc = Join-Path $root 'tool\inkpaper_mcp_bridge.dart'
        $mcpBridgeExe = Join-Path $releaseDir 'inkpaper-mcp.exe'
        if (Test-Path -LiteralPath $mcpBridgeSrc -PathType Leaf) {
            $dartCmd = Get-Command dart -ErrorAction SilentlyContinue
            if ($null -eq $dartCmd) {
                throw '未找到 dart 命令，无法编译 inkpaper-mcp.exe。'
            }
            $dartExe = if (-not [string]::IsNullOrWhiteSpace($dartCmd.Source)) { $dartCmd.Source } else { $dartCmd.Path }
            Write-Host ''
            Write-Host '==> dart compile exe tool\inkpaper_mcp_bridge.dart' -ForegroundColor Cyan
            Add-LogLine ''
            Add-LogLine '==> dart compile exe tool\inkpaper_mcp_bridge.dart'
            $prevPref = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            try {
                $mcpLines = @(& $dartExe 'compile' 'exe' $mcpBridgeSrc '-o' $mcpBridgeExe 2>&1 | ForEach-Object { "$_" })
                $mcpCode = $LASTEXITCODE
            }
            finally {
                $ErrorActionPreference = $prevPref
            }
            foreach ($line in $mcpLines) {
                Write-Host $line
                Add-LogLine $line
            }
            if ($mcpCode -ne 0 -or -not (Test-Path -LiteralPath $mcpBridgeExe -PathType Leaf)) {
                throw "编译 inkpaper-mcp.exe 失败（exit $mcpCode）"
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

        $exeItem = Get-Item -LiteralPath $exe
        $elapsed = (Get-Date) - $script:StartedAt

        Write-Host ''
        Write-Host '================ 构建成功 ================' -ForegroundColor Green
        Write-Host "产物：$($exeItem.FullName)"
        Write-Host ("大小：{0:N0} 字节（{1:N2} MB）" -f $exeItem.Length, ($exeItem.Length / 1MB))
        Write-Host ("耗时：{0:mm\:ss}" -f $elapsed)
        Write-Host "日志：$script:LogFile"
        Add-LogLine ''
        Add-LogLine '================ 构建成功 ================'
        Add-LogLine "产物：$($exeItem.FullName)（$($exeItem.Length) 字节）"
        Add-LogLine ("耗时：{0:mm\:ss}" -f $elapsed)
        exit 0
    }
    finally {
        Pop-Location
    }
}
catch {
    Write-Host ''
    Write-Host "[build_release] 失败：$($_.Exception.Message)" -ForegroundColor Red
    if ($script:LogFile) {
        Add-LogLine "[build_release] 失败：$($_.Exception.Message)"
        Write-Host "日志：$($script:LogFile)" -ForegroundColor Red
    }
    exit 1
}