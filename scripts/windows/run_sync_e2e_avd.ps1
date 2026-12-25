<#
.SYNOPSIS
  InkPaper Windows + Android Emulator (AVD) WebDAV V2 双端联调测试脚本。

.DESCRIPTION
  流程：
    1. 参数化读取 WebDAV 地址、账号、密码（严禁硬编码，密码只来自参数或环境变量）。
    2. 前置自检：ADB 设备在线状态、远端 WebDAV URL + SyncPath 连通性与认证。
    3. 构建部署（可 -SkipBuild 跳过）：
       - 在主仓构建 Android Debug APK 并安装到指定 AVD；
       - 在 InkPaper-Windows 构建 Windows Release（或 Debug）可执行文件。
    4. 清空并后台抓取 logcat，启动双端应用，进入定时自动观察或交互式验证阶段，
       定期抓取 AVD 截图。
    5. 日志与截图统一写入被 .gitignore（/build/）忽略的 build/e2e-logs/<timestamp>/ 下。
       结束时扫描全部日志：命中 FormatException 或 "local file image error" 返回非 0 退出码。

.PARAMETER 环境变量约定
  -WebDavUrl  <- INKPAPER_WEBDAV_URL
  -WebDavUser <- INKPAPER_WEBDAV_USER（亦兼容 INKPAPER_WEBDAV_USERNAME）
  -WebDavPass <- INKPAPER_WEBDAV_PASS（亦兼容 INKPAPER_WEBDAV_PASSWORD）

.PARAMETER AutoStartAvd
  可选开关：当目标 AVD 不在线时，自动调用本机
  F:\wibeCoding 开发文档\安卓虚拟机\android-emulator.ps1 quick -SkipInstall -SkipLaunch 启动后再复检。
  不加此开关时保持默认行为：打印启动提示并返回非 0 退出码。

.PARAMETER AvdName
  预期 AVD 名称（默认 IntPaper_API34_AOSP_QB），脚本会比对 ro.boot.qemu.avd_name，
  避免序列号被其他模拟器或真机占用时误操作。

.EXAMPLE
  $env:INKPAPER_WEBDAV_URL  = 'https://your-webdav-host.example.com/dav/'
  $env:INKPAPER_WEBDAV_USER = 'your-username'
  $env:INKPAPER_WEBDAV_PASS = 'your-app-password'
  pwsh -File .\scripts\windows\run_sync_e2e_avd.ps1 -SyncPath '/InkPaperSyncTest/' -ObservationSeconds 120

.EXAMPLE
  # 已构建并安装好双端时跳过构建，进入 5 分钟交互式验证（按 Enter 提前结束并扫描）：
  pwsh -File .\scripts\windows\run_sync_e2e_avd.ps1 -SkipBuild -InteractivePause
#>

[CmdletBinding()]
param(
  [string]$WebDavUrl = $env:INKPAPER_WEBDAV_URL,
  [string]$WebDavUser = $(if ($env:INKPAPER_WEBDAV_USER) { $env:INKPAPER_WEBDAV_USER } else { $env:INKPAPER_WEBDAV_USERNAME }),
  [string]$WebDavPass = $(if ($env:INKPAPER_WEBDAV_PASS) { $env:INKPAPER_WEBDAV_PASS } else { $env:INKPAPER_WEBDAV_PASSWORD }),
  [string]$SyncPath = '/InkPaperSyncTest/',
  [string]$AvdSerial = 'emulator-5554',
  [string]$AdbPath = 'Z:\Android\sdk\platform-tools\adb.exe',
  [switch]$SkipBuild,
  [ValidateSet('release', 'debug')]
  [string]$WindowsBuildMode = 'release',
  [string]$AndroidRepoPath = 'F:\VibeCoding Project\InkPaper',
  [string]$WindowsRepoPath = '',
  [string]$AndroidPackage = 'com.didichou.inkpaper',
  [int]$ObservationSeconds = 60,
  [int]$ScreenshotIntervalSeconds = 20,
  [switch]$InteractivePause,
  [switch]$CaptureWindowsDesktop,
  [switch]$AutoStartAvd,
  [string]$AvdName = 'IntPaper_API34_AOSP_QB',
  [string]$EmulatorScriptPath = 'F:\wibeCoding 开发文档\安卓虚拟机\android-emulator.ps1'
)

$ErrorActionPreference = 'Stop'

# ---------- 通用辅助函数（避免密码写入输出或日志） ----------
function Protect-SensitiveText {
  param([AllowNull()][string]$Text)
  if ($null -eq $Text) { return '' }
  $safe = $Text
  if (-not [string]::IsNullOrEmpty($WebDavPass)) {
    $safe = $safe.Replace($WebDavPass, '***')
  }
  return $safe
}

function Invoke-Adb {
  param([string[]]$Arguments)
  # 局部避免 NativeCommandError 在 ErrorActionPreference=Stop 下中断 stderr 合并输出。
  & {
    $ErrorActionPreference = 'Continue'
    $output = & $AdbPath -s $AvdSerial @Arguments 2>&1
    return $output
  }
}

function Save-AvdScreenshot {
  param([string]$DestinationPath)
  try {
    # 通过 cmd.exe 做原始字节重定向，避免 PowerShell 把 PNG 字节当文本转码损坏。
    $cmdLine = '"{0}" -s {1} exec-out screencap -p > "{2}"' -f $AdbPath, $AvdSerial, $DestinationPath
    & cmd.exe /c $cmdLine
    if ((Test-Path -LiteralPath $DestinationPath) -and ((Get-Item -LiteralPath $DestinationPath).Length -gt 0)) {
      Write-Host "  [截图] $DestinationPath"
    }
  }
  catch {
    Write-Warning "截图失败：$($_.Exception.Message)"
  }
}

function Save-WindowsDesktopScreenshot {
  param([string]$DestinationPath)
  try {
    Add-Type -AssemblyName System.Drawing
    Add-Type -AssemblyName System.Windows.Forms
    $bounds = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
    $bmp = New-Object System.Drawing.Bitmap $bounds.Width, $bounds.Height
    try {
      $g = [System.Drawing.Graphics]::FromImage($bmp)
      try {
        $g.CopyFromScreen($bounds.Location, [System.Drawing.Point]::Empty, $bounds.Size)
      } finally { $g.Dispose() }
      $bmp.Save($DestinationPath, [System.Drawing.Imaging.ImageFormat]::Png)
    } finally { $bmp.Dispose() }
    Write-Host "  [Windows 截图] $DestinationPath"
  }
  catch {
    Write-Warning "Windows 桌面截图跳过：$($_.Exception.Message)"
  }
}

# ---------- 脚本级共享状态（供 finally 清理后台进程） ----------
$script:logcatProc = $null
$script:winProc = $null
$logDir = ''
$rawLogPath = ''
$winOutLog = ''
$winErrLog = ''
$stageExitCode = 0

if ([string]::IsNullOrWhiteSpace($WindowsRepoPath)) {
  $WindowsRepoPath = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
}

try {
  & {
    # ================= 0. 参数完整性检查 =================
    if ([string]::IsNullOrWhiteSpace($WebDavUrl)) {
      Write-Host '[前置检查失败] 缺少 WebDAV 地址。请通过 -WebDavUrl 或环境变量 INKPAPER_WEBDAV_URL 传入。' -ForegroundColor Red
      $script:stageExitCode = 1
      return
    }
    if ([string]::IsNullOrWhiteSpace($WebDavUser) -or [string]::IsNullOrWhiteSpace($WebDavPass)) {
      Write-Warning '未完整提供 -WebDavUser / -WebDavPass（或环境变量 INKPAPER_WEBDAV_USER / INKPAPER_WEBDAV_PASS）。若服务器要求 Basic Auth，探针将以 401 判定失败。'
    }
    if (-not (Test-Path -LiteralPath $AdbPath -PathType Leaf)) {
      Write-Host "[前置检查失败] 未找到 ADB：$AdbPath（可通过 -AdbPath 指定）" -ForegroundColor Red
      $script:stageExitCode = 1
      return
    }
    if ($ObservationSeconds -le 0) { $script:ObservationSeconds = 60 }
    if ($ScreenshotIntervalSeconds -le 0) { $script:ScreenshotIntervalSeconds = 20 }

    # ================= 1. ADB 设备在线自检 =================
    Write-Host "=== [1/4] 检查 ADB 设备在线状态：$AvdSerial ==="
    & { $ErrorActionPreference = 'Continue'; & $AdbPath start-server 2>&1 | Out-Null }
    $state = (& { $ErrorActionPreference = 'Continue'; & $AdbPath -s $AvdSerial get-state 2>$null } | Out-String).Trim()
    if ($state -ne 'device') {
      if ($AutoStartAvd -and (Test-Path -LiteralPath $EmulatorScriptPath -PathType Leaf)) {
        Write-Host "AVD 当前 '$state'，按 -AutoStartAvd 调用本机脚本启动（quick -SkipInstall -SkipLaunch）：$EmulatorScriptPath"
        & $EmulatorScriptPath quick -SkipInstall -SkipLaunch
        $state = (& $AdbPath -s $AvdSerial get-state 2>$null | Out-String).Trim()
      }
    }
    if ($state -ne 'device') {
      Write-Host "[前置检查失败] AVD 设备 $AvdSerial 不在线（当前状态：'$state'）。" -ForegroundColor Red
      Write-Host '请先启动安卓虚拟机，可直接在 PowerShell 执行以下命令后重试：' -ForegroundColor Yellow
      Write-Host '  F:\wibeCoding 开发文档\安卓虚拟机\android-emulator.ps1 quick -SkipInstall -SkipLaunch' -ForegroundColor Cyan
      Write-Host '  （若恢复旧快照后 ADB 长时间 offline，请先 stop 再 cold 冷启动；也可给本脚本加 -AutoStartAvd）'
      $script:stageExitCode = 1
      return
    }
    $bootCompleted = (& $AdbPath -s $AvdSerial shell getprop sys.boot_completed 2>$null | Out-String).Trim()
    if ($bootCompleted -ne '1') {
      Write-Host "[前置检查失败] ADB 在线但系统尚未完成开机（sys.boot_completed='$bootCompleted'）。" -ForegroundColor Red
      $script:stageExitCode = 1
      return
    }
    $actualAvdName = (& $AdbPath -s $AvdSerial shell getprop ro.boot.qemu.avd_name 2>$null | Out-String).Trim()
    if (-not [string]::IsNullOrWhiteSpace($actualAvdName) -and $actualAvdName -ne $AvdName) {
      Write-Host "[前置检查失败] 序列号 $AvdSerial 对应的 AVD 是 '$actualAvdName'，不是预期的 '$AvdName'。为防止误操作其他模拟器，脚本退出。" -ForegroundColor Red
      $script:stageExitCode = 1
      return
    }
    Write-Host "ADB 设备在线且已完成开机（boot_completed=1，AVD=$actualAvdName）。" -ForegroundColor Green

    # ================= 2. WebDAV URL + SyncPath 连通性自检 =================
    Write-Host "=== [2/4] 验证 WebDAV 连通性（URL + SyncPath）==="
    $baseUrl = $WebDavUrl.TrimEnd('/')
    $subPath = $SyncPath.TrimStart('/')
    $targetUrl = if ([string]::IsNullOrEmpty($subPath)) { "$baseUrl/" } else { "$baseUrl/$subPath" }

    if ($targetUrl -match '^https?://(localhost|127\.0\.0\.1)(:\d+)?') {
      Write-Host '提示：检测到本机回环 WebDAV 地址。PC 直连自检使用 localhost/127.0.0.1；' -ForegroundColor Yellow
      Write-Host '      在安卓虚拟机（AVD）内访问宿主机服务时请填 http://10.0.2.2:<端口>/...（本机环回映射）。' -ForegroundColor Yellow
    }
    Write-Host "目标同步目录：$targetUrl"
    Write-Host "账号：$(if ($WebDavUser) { $WebDavUser } else { '<anonymous>' })（密码不回显、不落盘）"

    $httpClient = $null
    try {
      $httpClient = [System.Net.Http.HttpClient]::new()
      $httpClient.Timeout = [TimeSpan]::FromSeconds(15)
      $req = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::new('PROPFIND'), $targetUrl)
      $req.Headers.TryAddWithoutValidation('Depth', '0') | Out-Null
      if (-not [string]::IsNullOrEmpty($WebDavUser) -or -not [string]::IsNullOrEmpty($WebDavPass)) {
        $pair = '{0}:{1}' -f $WebDavUser, $WebDavPass
        $token = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($pair))
        $req.Headers.TryAddWithoutValidation('Authorization', "Basic $token") | Out-Null
      }
      $req.Content = [System.Net.Http.StringContent]::new(
        '<?xml version="1.0" encoding="utf-8"?><d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/></d:prop></d:propfind>',
        [System.Text.Encoding]::UTF8,
        'application/xml'
      )
      $resp = $httpClient.SendAsync($req).GetAwaiter().GetResult()
      try {
        $status = [int]$resp.StatusCode
        if ($status -in @(200, 204, 207, 301, 302, 405)) {
          Write-Host "WebDAV 目录连通正常（HTTP $status）。" -ForegroundColor Green
        } elseif ($status -eq 401 -or $status -eq 403) {
          Write-Host "WebDAV 认证失败（HTTP $status），请检查账号密码或目录权限。" -ForegroundColor Red
          $script:stageExitCode = 1
          return
        } else {
          $bodyPreview = Protect-SensitiveText ($resp.Content.ReadAsStringAsync().GetAwaiter().GetResult())
          if ($bodyPreview.Length -gt 300) { $bodyPreview = $bodyPreview.Substring(0, 300) }
          Write-Host "WebDAV 探针返回非预期状态码 HTTP $status：$bodyPreview" -ForegroundColor Red
          $script:stageExitCode = 1
          return
        }
      } finally { $resp.Dispose() }
      $req.Dispose()
    } catch {
      Write-Host "WebDAV 网络连接异常：$(Protect-SensitiveText $_.Exception.Message)" -ForegroundColor Red
      $script:stageExitCode = 1
      return
    } finally {
      if ($null -ne $httpClient) { $httpClient.Dispose() }
    }

    # ================= 3. 构建与部署 =================
    Write-Host "=== [3/4] 构建与部署（SkipBuild=$SkipBuild）==="
    if (-not (Test-Path -LiteralPath (Join-Path $WindowsRepoPath 'pubspec.yaml'))) {
      Write-Host "[失败] Windows 工程目录无效：$WindowsRepoPath" -ForegroundColor Red
      $script:stageExitCode = 1
      return
    }

    if (-not $SkipBuild) {
      if (-not (Test-Path -LiteralPath (Join-Path $AndroidRepoPath 'pubspec.yaml'))) {
        Write-Host "[失败] Android 主仓目录无效：$AndroidRepoPath" -ForegroundColor Red
        $script:stageExitCode = 1
        return
      }

      Write-Host "在主仓构建 Android Debug APK：$AndroidRepoPath"
      Push-Location -LiteralPath $AndroidRepoPath
      try {
        & flutter build apk --debug
        if ($LASTEXITCODE -ne 0) {
          Write-Host "Android Debug APK 构建失败（exit=$LASTEXITCODE）。" -ForegroundColor Red
          $script:stageExitCode = $LASTEXITCODE
          return
        }
      } finally { Pop-Location }

      $apkPath = Join-Path $AndroidRepoPath 'build\app\outputs\flutter-apk\app-debug.apk'
      if (-not (Test-Path -LiteralPath $apkPath -PathType Leaf)) {
        Write-Host "未找到 APK 产物：$apkPath" -ForegroundColor Red
        $script:stageExitCode = 1
        return
      }
      Write-Host "安装 APK 到 $AvdSerial：$apkPath"
      & $AdbPath -s $AvdSerial install -r $apkPath
      if ($LASTEXITCODE -ne 0) {
        Write-Host "adb install 失败（exit=$LASTEXITCODE）。" -ForegroundColor Red
        $script:stageExitCode = $LASTEXITCODE
        return
      }

      $winFlag = if ($WindowsBuildMode -eq 'debug') { '--debug' } else { '--release' }
      Write-Host "在 Windows 工程构建 ($winFlag)：$WindowsRepoPath"
      Push-Location -LiteralPath $WindowsRepoPath
      try {
        & flutter build windows $winFlag
        if ($LASTEXITCODE -ne 0) {
          Write-Host "Windows $WindowsBuildMode 构建失败（exit=$LASTEXITCODE）。" -ForegroundColor Red
          $script:stageExitCode = $LASTEXITCODE
          return
        }
      } finally { Pop-Location }
    } else {
      Write-Host '已跳过构建（-SkipBuild），使用现有 APK 与已安装的 Windows 构建产物。'
    }

    $configDirName = if ($WindowsBuildMode -eq 'debug') { 'Debug' } else { 'Release' }
    $winExe = Join-Path $WindowsRepoPath "build\windows\x64\runner\$configDirName\inkpaper.exe"
    if (-not (Test-Path -LiteralPath $winExe -PathType Leaf)) {
      # -SkipBuild 时若所选模式未构建过，自动回退到已存在的另一个模式。
      $altDirName = if ($WindowsBuildMode -eq 'debug') { 'Release' } else { 'Debug' }
      $altExe = Join-Path $WindowsRepoPath "build\windows\x64\runner\$altDirName\inkpaper.exe"
      if ($SkipBuild -and (Test-Path -LiteralPath $altExe -PathType Leaf)) {
        Write-Warning "未找到 $winExe，改用已存在的产物 $altExe"
        $winExe = $altExe
      } else {
        Write-Host "未找到 Windows 可执行文件：$winExe（请先构建或调整 -WindowsBuildMode）" -ForegroundColor Red
        $script:stageExitCode = 1
        return
      }
    }

    # ================= 4. 日志与截图采集 + 双端启动与校验 =================
    $script:logDir = Join-Path $WindowsRepoPath "build\e2e-logs\$(Get-Date -Format 'yyyyMMdd_HHmmss')"
    New-Item -ItemType Directory -Force -Path $script:logDir | Out-Null
    $script:rawLogPath = Join-Path $script:logDir 'logcat-raw.log'
    $logcatErrPath = Join-Path $script:logDir 'logcat-stderr.log'
    $script:winOutLog = Join-Path $script:logDir 'windows-stdout.log'
    $script:winErrLog = Join-Path $script:logDir 'windows-stderr.log'

    Write-Host "=== [4/4] 日志、截图采集与双端验证（输出目录：$logDir）==="
    $runInfo = @(
      "Timestamp: $(Get-Date -Format o)"
      "WebDavTarget: $targetUrl"
      "AvdSerial: $AvdSerial"
      "AndroidPackage: $AndroidPackage"
      "WindowsExe: $winExe"
      'Note: password is never written to this file.'
    )
    Set-Content -LiteralPath (Join-Path $logDir 'run-info.txt') -Value $runInfo -Encoding UTF8

    & $AdbPath -s $AvdSerial logcat -c
    if ($LASTEXITCODE -ne 0) {
      Write-Warning "adb logcat -c 返回非 0：$LASTEXITCODE"
    }

    Write-Host '启动后台 logcat 持续采集...'
    $script:logcatProc = Start-Process -FilePath $AdbPath `
      -ArgumentList @('-s', $AvdSerial, 'logcat', '-v', 'threadtime') `
      -RedirectStandardOutput $rawLogPath `
      -RedirectStandardError $logcatErrPath `
      -WindowStyle Hidden -PassThru

    # 启动 Android 端：按 AVD 踩坑记录指定 --display 0 与 --ez enable-impeller false，
    # 不使用 -W 阻塞等待（首次冷启动 am start -W 约 10.8s 返回 Status: timeout 属已知现象）。
    Invoke-Adb @('shell', 'am', 'force-stop', $AndroidPackage) | Out-Null
    $startOut = Invoke-Adb @('shell', 'am', 'start', '--display', '0', '--ez', 'enable-impeller', 'false', '-n', "$AndroidPackage/.MainActivity") | Out-String
    if ($LASTEXITCODE -ne 0 -or $startOut -match 'Error:') {
      Invoke-Adb @('shell', 'monkey', '-p', $AndroidPackage, '-c', 'android.intent.category.LAUNCHER', '1') | Out-Null
    }
    Start-Sleep -Seconds 12
    $pidText = (Invoke-Adb @('shell', 'pidof', $AndroidPackage) | Out-String).Trim()
    if ([string]::IsNullOrWhiteSpace($pidText)) {
      Write-Warning "Android App 启动后未查到 pidof（$AndroidPackage），请人工检查界面。"
    } else {
      Write-Host "Android 端已启动并运行（pid=$pidText）：$AndroidPackage"
    }

    Write-Host "启动 Windows 端：$winExe"
    $script:winProc = Start-Process -FilePath $winExe `
      -WorkingDirectory (Split-Path -Parent $winExe) `
      -RedirectStandardOutput $winOutLog `
      -RedirectStandardError $winErrLog `
      -PassThru

    Write-Host ''
    Write-Host '================ 双端手动/自动校验清单 ================' -ForegroundColor Cyan
    Write-Host "1. Android 端：设置 → WebDAV，确认服务器地址指向 $targetUrl（AVD 内访问宿主机回环请改用 10.0.2.2），并开启「双向同步 V2（实验性）」，手动触发一次首次绑定探针。"
    Write-Host '2. Windows 端：设置 → WebDAV 同步，开启 V2 开关并手动同步；若未绑定自动跳转 WebDAV 设置页，属预期引导。'
    Write-Host '3. Android 端新建带图片笔记并同步 → 等待 Windows 端自动或手动拉取 → 在 Windows 编辑区点「眼睛」切换 edit → split → preview。'
    Write-Host '4. 反向在 Windows 端插入/同步图片笔记 → Android 端预览确认无 FormatException、无破图（无 local file image error）。'
    Write-Host '注意：Windows 端默认使用本机真实用户数据目录（%APPDATA%\com.didichou\inkpaper），请勿对重要笔记做破坏性测试。'
    Write-Host '=======================================================' -ForegroundColor Cyan
    Write-Host "日志目录：$logDir"

    if ($InteractivePause) {
      Save-AvdScreenshot (Join-Path $logDir 'avd-initial.png')
      if ($CaptureWindowsDesktop) { Save-WindowsDesktopScreenshot (Join-Path $logDir 'windows-initial.png') }
      Read-Host '请完成上述双端同步与预览验证；按 Enter 结束采集并扫描错误关键字' | Out-Null
      Save-AvdScreenshot (Join-Path $logDir 'avd-final.png')
    } else {
      Write-Host "进入定时观察阶段：共 $ObservationSeconds 秒，每 $ScreenshotIntervalSeconds 秒自动截一次 AVD 图。"
      $elapsed = 0
      $index = 1
      Save-AvdScreenshot (Join-Path $logDir ('avd-{0:D2}.png' -f $index))
      $index++
      $interval = [Math]::Min($ScreenshotIntervalSeconds, $ObservationSeconds)
      while ($elapsed -lt $ObservationSeconds) {
        $sleep = [Math]::Min($interval, $ObservationSeconds - $elapsed)
        Start-Sleep -Seconds $sleep
        $elapsed += $sleep
        Save-AvdScreenshot (Join-Path $logDir ('avd-{0:D2}.png' -f $index))
        if ($CaptureWindowsDesktop) {
          Save-WindowsDesktopScreenshot (Join-Path $logDir ('windows-{0:D2}.png' -f $index))
        }
        Write-Host ("  已观察 {0}/{1} 秒" -f $elapsed, $ObservationSeconds)
        $index++
      }
    }

    Write-Host '验证阶段结束，正在收尾日志采集...'
  }
} catch {
  Write-Host "联调脚本执行异常：$(Protect-SensitiveText $_.Exception.ToString())" -ForegroundColor Red
  if ($script:stageExitCode -eq 0) { $script:stageExitCode = 1 }
} finally {
  if ($null -ne $script:logcatProc) {
    try {
      if (-not $script:logcatProc.HasExited) {
        $script:logcatProc.Kill()
        $script:logcatProc.WaitForExit(5000) | Out-Null
      }
    } catch {
      Write-Warning "停止后台 logcat 进程时忽略异常：$($_.Exception.Message)"
    } finally {
      $script:logcatProc.Dispose()
    }
  }
}

# ---------- 日志汇总、过滤与关键字扫描 ----------
if ([string]::IsNullOrWhiteSpace($logDir) -or -not (Test-Path -LiteralPath $logDir)) {
  exit $script:stageExitCode
}

$filteredLogPath = Join-Path $logDir 'logcat-filtered.log'
$rawLogExists = Test-Path -LiteralPath $rawLogPath
if ($rawLogExists) {
  $filterRegex = '(?i)flutter|inkpaper|WebDAV|FormatException|local file image error'
  Get-Content -LiteralPath $rawLogPath -ErrorAction SilentlyContinue |
    Where-Object { $_ -match $filterRegex } |
    Set-Content -LiteralPath $filteredLogPath -Encoding UTF8
}

$hitKeywordRegex = '(?i)FormatException|local file image error'
$hits = New-Object System.Collections.Generic.List[string]
$scanFiles = @($rawLogPath, $winOutLog, $winErrLog)
foreach ($file in $scanFiles) {
  if (Test-Path -LiteralPath $file) {
    $fileHits = Get-Content -LiteralPath $file -ErrorAction SilentlyContinue |
      Where-Object { $_ -match $hitKeywordRegex } |
      ForEach-Object { Protect-SensitiveText $_ }
    foreach ($line in $fileHits) {
      $hits.Add("$([IO.Path]::GetFileName($file)): $line")
    }
  }
}

if ($hits.Count -gt 0) {
  $errorLogPath = Join-Path $logDir 'error-keywords.log'
  Set-Content -LiteralPath $errorLogPath -Value $hits -Encoding UTF8
  Write-Host '' -NoNewline
  Write-Host "❌ 检测到同步/预览错误关键字（命中 $($hits.Count) 行），联调未通过：" -ForegroundColor Red
  $hits | Select-Object -First 10 | ForEach-Object { Write-Host "  $_" -ForegroundColor Red }
  Write-Host "完整命中行已写入：$errorLogPath" -ForegroundColor Yellow
  if ($script:stageExitCode -eq 0) { exit 2 }
  exit $script:stageExitCode
}

if ($script:stageExitCode -ne 0) {
  Write-Host "脚本阶段提前退出（exit=$($script:stageExitCode)），未命中 FormatException / local file image error。日志目录：$logDir" -ForegroundColor Yellow
  exit $script:stageExitCode
}

Write-Host "✅ 联调日志扫描通过：未命中 FormatException 或 local file image error。" -ForegroundColor Green
Write-Host "日志与截图目录：$logDir"
exit 0
