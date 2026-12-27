<#
.SYNOPSIS
    修复 Windows 构建所需的 Flutter 插件符号链接目录（.plugin_symlinks）。

.DESCRIPTION
    在无管理员权限 / 未开启「开发者模式」的 Windows 上，`flutter pub get` 或
    `flutter build windows` 创建 `windows\flutter\ephemeral\.plugin_symlinks\<插件>`
    符号链接时常失败，导致 CMake 找不到插件目录而构建崩溃。

    本脚本读取 `flutter pub get` 生成的 `.flutter-plugins-dependencies`，把缺失、
    指向错误或目标已不存在的插件链接逐一重建为 NTFS Junction（不需要管理员权限），
    并对照 `windows\flutter\generated_plugins.cmake` 校验所有必需插件都可用。

.PARAMETER ProjectRoot
    Flutter 工程根目录（含 pubspec.yaml）。默认取脚本所在目录的上两级。

.PARAMETER VerifyOnly
    只检查不修复；缺失/损坏的链接会以非 0 退出码报告。

.EXAMPLE
    pwsh -NoProfile -File scripts\windows\setup_symlinks.ps1
    pwsh -NoProfile -File scripts\windows\setup_symlinks.ps1 -VerifyOnly
#>
[CmdletBinding()]
param(
    [string]$ProjectRoot = '',
    [switch]$VerifyOnly
)

$ErrorActionPreference = 'Stop'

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

function Test-IsReparsePoint {
    param([System.IO.FileSystemInfo]$Item)
    return (($Item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)
}

function Get-LinkTargetOrNull {
    param([System.IO.FileSystemInfo]$Item)
    $prop = $Item.PSObject.Properties['Target']
    if ($null -eq $prop -or $null -eq $prop.Value) {
        return $null
    }
    $value = @($prop.Value)[0]
    if ([string]::IsNullOrWhiteSpace([string]$value)) {
        return $null
    }
    $text = [string]$value
    if ($text.StartsWith('\??\')) { $text = $text.Substring(4) }
    elseif ($text.StartsWith('\\?\')) { $text = $text.Substring(4) }
    return $text.TrimEnd('\', '/')
}

function Test-SamePath {
    param([string]$Left, [string]$Right)
    if ([string]::IsNullOrWhiteSpace($Left) -or [string]::IsNullOrWhiteSpace($Right)) {
        return $false
    }
    $l = $Left.TrimEnd('\', '/')
    $r = $Right.TrimEnd('\', '/')
    return [string]::Equals($l, $r, [System.StringComparison]::OrdinalIgnoreCase)
}

function Remove-LinkOnly {
    param([string]$LinkPath)
    # 只删除链接本身（Junction / Symlink），不递归触碰目标目录内容。
    try {
        [System.IO.Directory]::Delete($LinkPath, $false)
        return
    }
    catch {
        # 退回 cmd rmdir：对 Junction 同样只移除链接。/d /s 保证带空格路径的引号不被误剥离。
        & cmd.exe /d /s /c "rmdir `"$LinkPath`"" | Out-Null
        if (Test-Path -LiteralPath $LinkPath) {
            throw "无法移除失效链接：$LinkPath"
        }
    }
}

function New-JunctionLink {
    param([string]$LinkPath, [string]$TargetPath)
    try {
        New-Item -ItemType Junction -Path $LinkPath -Target $TargetPath | Out-Null
    }
    catch {
        & cmd.exe /d /s /c "mklink /J `"$LinkPath`" `"$TargetPath`"" | Out-Null
        if ($LASTEXITCODE -ne 0) {
            throw "创建 Junction 失败：$LinkPath -> $TargetPath（$($_.Exception.Message)）"
        }
    }
    $item = Get-Item -LiteralPath $LinkPath -Force
    if (-not (Test-IsReparsePoint $item)) {
        throw "创建后仍不是链接：$LinkPath"
    }
}

function Get-RequiredPluginsFromCmake {
    param([string]$CmakePath)
    $required = New-Object System.Collections.Generic.List[string]
    if (-not (Test-Path -LiteralPath $CmakePath)) {
        return $required
    }
    $raw = Get-Content -LiteralPath $CmakePath -Raw -Encoding UTF8
    $pattern = 'list\s*\(\s*APPEND\s+FLUTTER_(?:FFI_)?PLUGIN_LIST\s+([^)]*)\)'
    foreach ($m in [regex]::Matches($raw, $pattern)) {
        foreach ($name in ($m.Groups[1].Value -split '\s+')) {
            $trimmed = $name.Trim()
            if ($trimmed.Length -gt 0 -and -not $required.Contains($trimmed)) {
                $required.Add($trimmed)
            }
        }
    }
    return $required
}

try {
    $root = Resolve-ProjectRoot -Root $ProjectRoot
    $linkDir = Join-Path $root 'windows\flutter\ephemeral\.plugin_symlinks'
    $depsFile = Join-Path $root '.flutter-plugins-dependencies'
    $cmakeFile = Join-Path $root 'windows\flutter\generated_plugins.cmake'

    Write-Host "[setup_symlinks] ProjectRoot : $root"
    Write-Host "[setup_symlinks] Link dir    : $linkDir"

    if (-not (Test-Path -LiteralPath (Join-Path $root 'windows\flutter'))) {
        throw "未找到 windows/flutter 目录，确认这是已启用 Windows 桌面的 Flutter 工程。"
    }

    if (-not (Test-Path -LiteralPath $depsFile)) {
        Write-Host "[setup_symlinks] 未找到 .flutter-plugins-dependencies，请先执行：flutter pub get" -ForegroundColor Red
        exit 2
    }

    $deps = Get-Content -LiteralPath $depsFile -Raw -Encoding UTF8 | ConvertFrom-Json
    $windowsPlugins = @()
    if ($null -ne $deps.plugins -and $null -ne $deps.plugins.windows) {
        $windowsPlugins = @($deps.plugins.windows)
    }
    Write-Host "[setup_symlinks] Windows 插件数：$($windowsPlugins.Count)"

    if ($VerifyOnly) {
        Write-Host "[setup_symlinks] 仅校验模式（不修改文件系统）"
    }
    elseif (-not (Test-Path -LiteralPath $linkDir)) {
        New-Item -ItemType Directory -Path $linkDir -Force | Out-Null
    }

    $targets = @{}
    $created = 0
    $repaired = 0
    $healthy = 0
    $skipped = 0
    $failed = New-Object System.Collections.Generic.List[string]

    foreach ($plugin in $windowsPlugins) {
        $name = [string]$plugin.name
        $rawPath = [string]$plugin.path
        if ([string]::IsNullOrWhiteSpace($name) -or [string]::IsNullOrWhiteSpace($rawPath)) {
            continue
        }
        $target = [System.IO.Path]::GetFullPath($rawPath.TrimEnd('\', '/')).TrimEnd('\', '/')
        $targets[$name] = $target
        $link = Join-Path $linkDir $name

        if (-not (Test-Path -LiteralPath $target -PathType Container)) {
            Write-Host "[skip] $name : pub 缓存目标不存在 $target" -ForegroundColor Yellow
            $skipped++
            continue
        }

        $existing = $null
        if (Test-Path -LiteralPath $link) {
            $existing = Get-Item -LiteralPath $link -Force
        }

        if ($null -ne $existing) {
            if (-not (Test-IsReparsePoint $existing)) {
                Write-Host "[skip] $name : 已存在同名普通目录（非链接），请手动确认后移除：$link" -ForegroundColor Yellow
                $skipped++
                continue
            }

            $linkTarget = Get-LinkTargetOrNull -Item $existing
            $resolves = Test-Path -LiteralPath (Join-Path $link 'pubspec.yaml')
            $sameTarget = if ($null -ne $linkTarget) { Test-SamePath $linkTarget $target } else { $resolves }
            if ($resolves -and $sameTarget) {
                Write-Host "[ok]   $name"
                $healthy++
                continue
            }

            if ($VerifyOnly) {
                Write-Host "[fail] $name : 链接已损坏或指向错误（$linkTarget）" -ForegroundColor Red
                $failed.Add($name)
                continue
            }

            Remove-LinkOnly -LinkPath $link
            try {
                New-JunctionLink -LinkPath $link -TargetPath $target
                Write-Host "[fix]  $name -> $target"
                $repaired++
            }
            catch {
                Write-Host "[fail] $name : $($_.Exception.Message)" -ForegroundColor Red
                $failed.Add($name)
            }
            continue
        }

        if ($VerifyOnly) {
            Write-Host "[fail] $name : 缺少插件链接" -ForegroundColor Red
            $failed.Add($name)
            continue
        }

        try {
            New-JunctionLink -LinkPath $link -TargetPath $target
            Write-Host "[new]  $name -> $target"
            $created++
        }
        catch {
            Write-Host "[fail] $name : $($_.Exception.Message)" -ForegroundColor Red
            $failed.Add($name)
        }
    }

    # 对照 generated_plugins.cmake 校验：CMake 真正 add_subdirectory 的插件必须全部就位。
    $missingRequired = New-Object System.Collections.Generic.List[string]
    $required = Get-RequiredPluginsFromCmake -CmakePath $cmakeFile
    foreach ($name in $required) {
        $link = Join-Path $linkDir $name
        $pluginCmake = Join-Path $link 'windows\CMakeLists.txt'
        if (-not (Test-Path -LiteralPath $pluginCmake -PathType Leaf)) {
            $missingRequired.Add($name)
        }
    }

    Write-Host ''
    Write-Host "[setup_symlinks] 结果：新建 $created，修复 $repaired，已有正常 $healthy，跳过 $skipped，失败 $($failed.Count)"
    if ($required.Count -gt 0) {
        Write-Host "[setup_symlinks] generated_plugins.cmake 必需插件：$($required -join ', ')"
    }

    if ($failed.Count -gt 0) {
        Write-Host "[setup_symlinks] 失败插件：$($failed -join ', ')" -ForegroundColor Red
        exit 1
    }
    if ($missingRequired.Count -gt 0) {
        Write-Host "[setup_symlinks] 以下必需插件链接不可用：$($missingRequired -join ', ')" -ForegroundColor Red
        Write-Host "[setup_symlinks] 请先执行 flutter pub get 并确认 pub 缓存完整，再重试本脚本。" -ForegroundColor Red
        exit 1
    }

    Write-Host "[setup_symlinks] 全部 Windows 插件链接就绪。"
    exit 0
}
catch {
    Write-Host "[setup_symlinks] 异常：$($_.Exception.Message)" -ForegroundColor Red
    exit 1
}