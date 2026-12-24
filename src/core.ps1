#requires -version 5.1
<#
    core.ps1 —— 便携版 Edge 部署核心库
    CLI（EdgePortable.ps1）和 GUI（EdgePortable-GUI.ps1）都 dot-source 这个文件。

    对外入口：
      Set-EdgeContext -RootPath <目录> [-Mirrors <镜像前缀数组>]
      Invoke-Deploy  -Channel <Stable|Beta|Dev|Canary> -Arch <x64|x86|arm64> [-EdgeOnly|-ChromePlusOnly|-Force]
      Register-DefaultBrowser / Unregister-DefaultBrowser / Test-DefaultBrowserRegistered
      Start-PortableEdge [-Arguments <string[]>]
      Get-EdgeInstalledVersion / Get-ChromePlusState
#>

$ErrorActionPreference = 'Stop'
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }
try { Add-Type -AssemblyName System.Net.Http -ErrorAction Stop } catch { }

# 工具自身所在目录（core.ps1 所在的文件夹），启动器用得到。
# exe 改过布局后这里就是 <exe 所在目录>\PortableEdge，exe 本身在它的上一级。
$script:ToolDir = $PSScriptRoot
$script:ToolParent = Split-Path -Parent $script:ToolDir

$script:EdgeApiBase = 'https://msedge.api.cdp.microsoft.com'
$script:EdgeUa      = 'Microsoft Edge Update/1.3.183.29;winhttp'
$script:CpRepo      = 'https://github.com/Bush2021/chrome_plus'
$script:BrowserKey  = 'PortableEdge'
$script:BrowserName = '便携版 Edge'

# Chromium 启动开关。RendererAppContainer 必须关掉：Edge 的「渲染进程 AppContainer 沙箱」
# 不允许加载注入进去的 Chrome++（1.21.0 起注入名是 lz32.dll，旧版是 version-<arch>.dll），渲染进程起不来时页面会报 STATUS_ACCESS_DENIED。
# 换过数据目录的 profile 更容易触发，因为 AppContainer 的灰度状态记在 <数据目录>\Local State 里。
$script:ExtraSwitches = '--disable-features=WinSboxNoFakeGdiInit,RendererAppContainer'
$script:LogSink     = $null
$script:ProgressSink = $null
$script:SevenZip    = $null

# ---------------------------------------------------------------- 上次的安装目录

# 记住上次部署到哪，避免不带参数时把 Edge 装进脚本自己的文件夹
function Get-LastRootPath {
    try {
        $f = Join-Path $script:ToolDir 'last-root.txt'
        if (Test-Path -LiteralPath $f) {
            $v = (Get-Content -LiteralPath $f -Raw)
            if ($v) { return $v.Trim() }
        }
    } catch { }
    return ''
}

function Set-LastRootPath([string]$Path) {
    if (-not $Path) { return }
    try {
        $d = $script:ToolDir
        if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Force -Path $d | Out-Null }
        [IO.File]::WriteAllText((Join-Path $d 'last-root.txt'), $Path, (New-Object Text.UTF8Encoding($false)))
    } catch { }
}

# 注册表里登记过的安装目录（HKCU\Software\Clients\StartMenuInternet\PortableEdge）
function Get-RegisteredRootPath {
    try {
        $cmd = (Get-ItemProperty -LiteralPath 'HKCU:\Software\Clients\StartMenuInternet\PortableEdge\shell\open\command' -ErrorAction Stop).'(default)'
        if ($cmd -match '"([^"]+?\\msedge\.exe)"') {
            return (Split-Path -Parent (Split-Path -Parent $Matches[1]))
        }
    } catch { }
    return ''
}

# ---------------------------------------------------------------- 上下文

function Set-EdgeContext {
    param(
        [Parameter(Mandatory)][string]$RootPath,
        [string[]]$Mirrors,
        [switch]$ReplaceChromePlusDll,
        [string]$EdgePatchRepo = 'w-noah/chrome_plus'
    )

    $script:ReplaceDll = [bool]$ReplaceChromePlusDll
    $script:EdgePatchRepo = $EdgePatchRepo

    $script:Root     = [IO.Path]::GetFullPath($RootPath)
    $script:AppDir   = Join-Path $script:Root 'App'
    $script:DataDir  = Join-Path $script:Root 'Data'
    $script:CacheDir = Join-Path $script:Root 'Cache'
    $script:ToolsDir = Join-Path $script:Root 'tools'
    $script:PkgCache = Join-Path $script:Root 'packages'
    $script:VerFile  = Join-Path $script:AppDir '.edge-version'
    $script:CpMarker = Join-Path $script:AppDir '.chromeplus'

    # 浏览器入口：优先用安装目录里的单文件 exe（MyChrome 的 MyBrowser.exe 那种角色），
    # 所有快捷方式、协议关联、默认浏览器都指它，再由它去拉 msedge.exe
    $script:LauncherExe = ''
    foreach ($cand in @(
        (Join-Path $script:Root 'PortableEdge.exe'),
        (Join-Path $script:Root '便携Edge.exe'),
        (Join-Path $script:ToolDir 'PortableEdge.exe'),
        (Join-Path $script:ToolDir '便携Edge.exe'),
        (Join-Path $script:ToolParent 'PortableEdge.exe'),
        (Join-Path $script:ToolParent '便携Edge.exe')
    )) {
        if (Test-Path -LiteralPath $cand) { $script:LauncherExe = $cand; break }
    }

    if ($Mirrors -and $Mirrors.Count -gt 0) { $script:GhMirror = $Mirrors }
    elseif (-not $script:GhMirror) {
        $script:GhMirror = @('', 'https://ghfast.top/', 'https://gh-proxy.com/', 'https://ghproxy.net/', 'https://github.moeyy.xyz/')
    }

    foreach ($d in @($script:Root, $script:AppDir, $script:CacheDir, $script:ToolsDir, $script:PkgCache)) {
        if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Force -Path $d | Out-Null }
    }
}

# ---------------------------------------------------------------- 输出

function Out-Log {
    param([string]$Level, [string]$Message)

    if ($script:LogSink) { & $script:LogSink $Level $Message; return }

    switch ($Level) {
        'step' { Write-Host ''; Write-Host "▶ $Message" -ForegroundColor Cyan }
        'ok'   { Write-Host "  ✔ $Message" -ForegroundColor Green }
        'warn' { Write-Host "  ! $Message" -ForegroundColor Yellow }
        'err'  { Write-Host "  × $Message" -ForegroundColor Red }
        default { Write-Host "  · $Message" -ForegroundColor Gray }
    }
}

function Write-Step($msg) { Out-Log 'step' $msg }
function Write-Ok($msg)   { Out-Log 'ok' $msg }
function Write-Info($msg) { Out-Log 'info' $msg }
function Write-Warn2($msg){ Out-Log 'warn' $msg }
function Write-Err($msg)  { Out-Log 'err' $msg }

function Report-Progress([int]$pct, $status) {
    if ($null -eq $status) { $status = '' }
    if ($script:ProgressSink) { & $script:ProgressSink $pct $status; return }
    # Write-Progress 不接受空字符串的 -Status，这里兜一个占位文字
    if (-not $status) { $status = if ($pct -lt 0) { ' ' } else { '处理中…' } }
    if ($pct -lt 0) { Write-Progress -Activity 'EdgePortable' -Status $status -Completed }
    else { Write-Progress -Activity 'EdgePortable' -Status $status -PercentComplete $pct }
}

# ---------------------------------------------------------------- HTTP

function New-HttpClient([string]$ua, [int]$timeoutMin = 30) {
    $c = New-Object System.Net.Http.HttpClient
    $c.Timeout = [TimeSpan]::FromMinutes($timeoutMin)
    # .NET 的 User-Agent 校验不认 Edge 更新服务那种带分号的 UA，跳过校验直接写
    if ($ua) { [void]$c.DefaultRequestHeaders.TryAddWithoutValidation('User-Agent', $ua) }
    return $c
}

function Get-RemoteFile([string]$url, [string]$outFile, [string]$ua = 'Mozilla/5.0') {
    $client = New-HttpClient $ua 60
    try {
        $resp = $client.GetAsync($url, [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult()
        if (-not $resp.IsSuccessStatusCode) {
            throw "HTTP $([int]$resp.StatusCode) $($resp.ReasonPhrase) :: $url"
        }
        $total = 0
        if ($resp.Content.Headers.ContentLength) { $total = [int64]$resp.Content.Headers.ContentLength }
        $stream = $resp.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
        $fs = [IO.File]::Create($outFile)
        try {
            $buf = New-Object byte[] (1MB)
            $done = 0L
            $lastShown = -1
            while (($n = $stream.Read($buf, 0, $buf.Length)) -gt 0) {
                $fs.Write($buf, 0, $n)
                $done += $n
                if ($total -gt 0) {
                    $pct = [int](($done * 100) / $total)
                    if ($pct -ne $lastShown) {
                        Report-Progress $pct ("{0:N1} / {1:N1} MB" -f ($done / 1MB), ($total / 1MB))
                        $lastShown = $pct
                    }
                } else {
                    Report-Progress -1 ("已下载 {0:N1} MB" -f ($done / 1MB))
                }
            }
        } finally {
            $fs.Dispose()
            $stream.Dispose()
            Report-Progress -1 ''
        }
        return (Get-Item -LiteralPath $outFile).Length
    } catch {
        # 半截文件留着会被下次当成“已下载”复用，失败就清掉
        try { if (Test-Path -LiteralPath $outFile) { Remove-Item -LiteralPath $outFile -Force } } catch { }
        throw
    } finally {
        $client.Dispose()
    }
}

# 微软 CDN 对单条连接限速（实测每个连接只有 0.3~0.6 MB/s），多开几条连接各取一段能成倍提速。
# 只有知道总大小、且服务端支持 Range 时才走这条；失败自动退回单连接。
function Get-RemoteFileMulti([string]$url, [string]$outFile, [int64]$size, [string]$ua = 'Mozilla/5.0', [int]$connections = 32) {
    if ($size -lt 8MB -or $connections -lt 2) { return (Get-RemoteFile $url $outFile $ua) }

    $parts   = New-Object System.Collections.ArrayList
    $clients = New-Object System.Collections.ArrayList
    $tasks   = New-Object System.Collections.ArrayList
    $files   = New-Object System.Collections.ArrayList
    try {
        $chunk = [int64][Math]::Ceiling($size / $connections)
        $n = 0
        for ($i = 0; $i -lt $connections; $i++) {
            $from = [int64]($i * $chunk)
            if ($from -ge $size) { break }
            $to = [int64][Math]::Min($from + $chunk - 1, $size - 1)
            $pf = "$outFile.$i.part"
            if (Test-Path -LiteralPath $pf) { Remove-Item -LiteralPath $pf -Force }
            [void]$parts.Add($pf)
            $cl = New-HttpClient $ua 20
            [void]$clients.Add($cl)
            $req = New-Object System.Net.Http.HttpRequestMessage([System.Net.Http.HttpMethod]::Get, $url)
            $req.Headers.Range = New-Object System.Net.Http.Headers.RangeHeaderValue($from, $to)
            [void]$files.Add([IO.File]::Create($pf))
            [void]$tasks.Add($cl.SendAsync($req, [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead))
            $n++
        }

        # 先把响应头都等到，拿到流的连接才参与读取
        $live = New-Object System.Collections.ArrayList
        for ($i = 0; $i -lt $n; $i++) {
            $resp = $tasks[$i].GetAwaiter().GetResult()
            $code = [int]$resp.StatusCode
            if ($code -ne 206 -and $code -ne 200) { throw "分段请求返回 HTTP $code" }
            [void]$live.Add(@{ Idx = $i; Stream = $resp.Content.ReadAsStreamAsync().GetAwaiter().GetResult() })
        }

        $buf = New-Object byte[] (1MB)
        $done = 0L
        $lastShown = -1
        while ($live.Count -gt 0) {
            $next = New-Object System.Collections.ArrayList
            foreach ($it in $live) {
                $got = 0
                try { $got = $it.Stream.Read($buf, 0, $buf.Length) } catch { $got = 0 }
                if ($got -gt 0) {
                    $files[$it.Idx].Write($buf, 0, $got)
                    $done += $got
                    [void]$next.Add($it)
                } else {
                    try { $it.Stream.Dispose() } catch { }
                }
            }
            $live = $next
            $pct = [int](($done * 100) / $size)
            if ($pct -ne $lastShown) {
                Report-Progress $pct ("{0:N1} / {1:N1} MB（{2} 线程）" -f ($done / 1MB), ($size / 1MB), $n)
                $lastShown = $pct
            }
        }

        foreach ($fs in $files) { try { $fs.Dispose() } catch { } }
        $files.Clear()

        $out = [IO.File]::Create($outFile)
        try {
            foreach ($pf in $parts) {
                $in = [IO.File]::OpenRead($pf)
                try { $in.CopyTo($out, 1MB) } finally { $in.Dispose() }
            }
        } finally { $out.Dispose() }
        foreach ($pf in $parts) { Remove-Item -LiteralPath $pf -Force -ErrorAction SilentlyContinue }
        Report-Progress -1 ''
        return (Get-Item -LiteralPath $outFile).Length
    } catch {
        foreach ($fs in $files) { try { $fs.Dispose() } catch { } }
        foreach ($pf in $parts) { try { Remove-Item -LiteralPath $pf -Force } catch { } }
        try { if (Test-Path -LiteralPath $outFile) { Remove-Item -LiteralPath $outFile -Force } } catch { }
        Write-Warn2 ("分段下载没成（{0}），改用单连接重试" -f $_.Exception.Message)
        return (Get-RemoteFile $url $outFile $ua)
    } finally {
        foreach ($cl in $clients) { try { $cl.Dispose() } catch { } }
        Report-Progress -1 ''
    }
}

# 官方接口给了包的 SHA256（base64），拿来核对下载结果对不对
function Get-Sha256Base64([string]$path) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $fs = [IO.File]::OpenRead($path)
        try { return [Convert]::ToBase64String($sha.ComputeHash($fs)) } finally { $fs.Dispose() }
    } finally { $sha.Dispose() }
}

function Get-HttpText([string]$url, [string]$ua = 'Mozilla/5.0') {
    $client = New-HttpClient $ua 30
    try { return $client.GetStringAsync($url).GetAwaiter().GetResult() }
    finally { $client.Dispose() }
}

# ---------------------------------------------------------------- 7-Zip

function Get-SevenZip {
    if ($script:SevenZip) { return $script:SevenZip }

    foreach ($name in @('7z.exe', '7za.exe', '7zr.exe')) {
        $p = Join-Path $script:ToolsDir $name
        if (Test-Path -LiteralPath $p) { $script:SevenZip = $p; return $p }
    }
    foreach ($p in @("$env:ProgramFiles\7-Zip\7z.exe", "${env:ProgramFiles(x86)}\7-Zip\7z.exe")) {
        if ($p -and (Test-Path -LiteralPath $p)) { $script:SevenZip = $p; return $p }
    }

    Write-Info '工具目录里没有 7-Zip，正在下载 7zr.exe ...'
    $dst = Join-Path $script:ToolsDir '7zr.exe'
    foreach ($u in @('https://www.7-zip.org/a/7zr.exe', 'https://sparanoid.com/lab/7z/7zr.exe')) {
        try {
            Get-RemoteFile $u $dst 'Mozilla/5.0' | Out-Null
            if ((Get-Item -LiteralPath $dst).Length -gt 100KB) {
                Write-Ok '7zr.exe 就绪'
                $script:SevenZip = $dst
                return $dst
            }
        } catch {
            Write-Warn2 "下载失败：$u"
        }
    }
    throw '拿不到 7-Zip。请手动放一个 7z.exe 到 tools 目录后重试。'
}

function Expand-SevenZip([string]$archive, [string]$dest) {
    $sz = Get-SevenZip
    if (-not (Test-Path -LiteralPath $dest)) { New-Item -ItemType Directory -Force -Path $dest | Out-Null }
    Write-Info "解压 $(Split-Path $archive -Leaf) ..."
    $out = & $sz x $archive "-o$dest" -y -bso0 -bsp0 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw ("7-Zip 解压失败（exit $LASTEXITCODE）：`n" + ($out | Out-String).Trim())
    }
}

# ---------------------------------------------------------------- PE 导入表

# 读 PE 的导入表，返回被导入的 DLL 名列表（解析失败就返回空数组）
function Get-PeImportNames([string]$Path) {
    try {
        $b = [IO.File]::ReadAllBytes($Path)
        if ($b.Length -lt 0x40) { return @() }
        $pe = [BitConverter]::ToInt32($b, 0x3C)
        if ($pe -le 0 -or ($pe + 24) -ge $b.Length) { return @() }
        if ([BitConverter]::ToUInt32($b, $pe) -ne 0x00004550) { return @() }   # 'PE\0\0'

        $numSec  = [BitConverter]::ToUInt16($b, $pe + 6)
        $optSize = [BitConverter]::ToUInt16($b, $pe + 20)
        $optOff  = $pe + 24
        $magic   = [BitConverter]::ToUInt16($b, $optOff)
        $ddOff   = $optOff + $(if ($magic -eq 0x20B) { 112 } else { 96 })     # PE32+ / PE32
        if (($ddOff + 16) -ge $b.Length) { return @() }
        $impRva  = [BitConverter]::ToUInt32($b, $ddOff + 8)                   # Import Directory RVA
        if ($impRva -eq 0) { return @() }

        $secOff = $optOff + $optSize
        $rva2off = {
            param([int]$rva)
            for ($i = 0; $i -lt $numSec; $i++) {
                $s   = $secOff + $i * 40
                $vs  = [BitConverter]::ToUInt32($b, $s + 8)
                $va  = [BitConverter]::ToUInt32($b, $s + 12)
                $rs  = [BitConverter]::ToUInt32($b, $s + 16)
                $raw = [BitConverter]::ToUInt32($b, $s + 20)
                $span = [Math]::Max($vs, $rs)
                if ($rva -ge $va -and $rva -lt ($va + $span)) { return [int]($raw + ($rva - $va)) }
            }
            return -1
        }

        $names = New-Object System.Collections.Generic.List[string]
        $off = & $rva2off $impRva
        while ($off -gt 0 -and ($off + 20) -le $b.Length) {
            $nameRva = [BitConverter]::ToUInt32($b, $off + 12)
            if ($nameRva -eq 0) { break }
            $no = & $rva2off $nameRva
            if ($no -lt 0 -or $no -ge $b.Length) { break }
            $end = $no
            while ($end -lt $b.Length -and $b[$end] -ne 0) { $end++ }
            if ($end -gt $no) { $names.Add([Text.Encoding]::ASCII.GetString($b, $no, $end - $no)) }
            $off += 20
        }
        return $names.ToArray()
    } catch { return @() }
}

function Test-PeImports([string]$Path, [string]$DllName) {
    if (-not (Test-Path -LiteralPath $Path)) { return $false }
    $names = @(Get-PeImportNames $Path)
    foreach ($n in $names) { if ($n -ieq $DllName) { return $true } }
    return $false
}

# ---------------------------------------------------------------- 运行状态

function Test-EdgeRunning {
    # 判断这个安装目录里的 Edge 是否还开着（开着就没法替换 msedge.exe / 注入的 DLL）
    $count = 0
    foreach ($cp in @(Get-CimInstance Win32_Process -Filter "Name='msedge.exe'" -ErrorAction SilentlyContinue)) {
        if ($cp.ExecutablePath -and $cp.ExecutablePath.StartsWith($script:AppDir, 'OrdinalIgnoreCase')) { $count++ }
    }
    return $count
}

function Assert-EdgeClosed {
    $n = Test-EdgeRunning
    if ($n -gt 0) {
        throw "便携版 Edge 还开着（$n 个进程）。请把它完全退出（任务栏图标右键退出，或等几秒让后台进程结束）后再更新，否则文件被占用会失败。"
    }
}
# ---------------------------------------------------------------- Edge 官方包

function Resolve-EdgePackage {
    param([string]$Channel, [string]$Arch)

    $app = "msedge-$($Channel.ToLower())-win-$Arch"
    $body = @{
        targetingAttributes = @{
            AppAp = ''; AppCohort = ''; AppLang = 'de-de'; AppRollout = '1.0'
            AppVersion = ''; IsMachine = '0'; OsArch = $Arch; OsPlatform = 'win'
            OsVersion = ''; Updater = 'MicrosoftEdgeUpdate'; UpdaterVersion = '1.3.183.29'
        }
    } | ConvertTo-Json -Compress -Depth 5

    $client = New-HttpClient $script:EdgeUa 30
    try {
        $lastErr = $null
        for ($i = 1; $i -le 3; $i++) {
            try {
                $selUrl = "$($script:EdgeApiBase)/api/v1.1/contents/Browser/namespaces/Default/names/$app/versions/latest?action=select"
                $content = New-Object System.Net.Http.StringContent($body, [Text.Encoding]::UTF8, 'application/json')
                $resp = $client.PostAsync($selUrl, $content).GetAwaiter().GetResult()
                $json = $resp.Content.ReadAsStringAsync().GetAwaiter().GetResult()
                if (-not $resp.IsSuccessStatusCode) { throw "HTTP $([int]$resp.StatusCode) :: $json" }
                $ver = ($json | ConvertFrom-Json).ContentId.Version
                if (-not $ver) { throw "响应里没有版本号：$json" }

                Write-Info "官方最新 $Channel/$Arch 版本：$ver"

                $filesUrl = "$($script:EdgeApiBase)/api/v1.1/internal/contents/Browser/namespaces/Default/names/$app/versions/$ver/files?action=GenerateDownloadInfo&foregroundPriority=true"
                $c2 = New-Object System.Net.Http.StringContent('{}', [Text.Encoding]::UTF8, 'application/json')
                $resp2 = $client.PostAsync($filesUrl, $c2).GetAwaiter().GetResult()
                $json2 = $resp2.Content.ReadAsStringAsync().GetAwaiter().GetResult()
                if (-not $resp2.IsSuccessStatusCode) { throw "HTTP $([int]$resp2.StatusCode) :: $json2" }

                # 完整包文件名形如 MicrosoftEdge_X64_1.2.3.4.exe（两个下划线），增量包是三个下划线
                # PowerShell 5.1 的 ConvertFrom-Json 会把整个数组当一个对象输出，用类型转换强制摊平
                $list = [object[]]($json2 | ConvertFrom-Json)
                $full = $list | Where-Object {
                    $_.FileId -like '*.exe' -and (@($_.FileId -split '_').Count -eq 3)
                } | Select-Object -First 1
                if (-not $full) { throw "没找到完整安装包（返回 $($list.Count) 个文件）" }

                $dl = $full.Url
                # 微软 CDN 给完整包的是明文 http 链接，这些主机多数不开 TLS，
                # 把 http 硬改写成 https 只会握手失败——就是那句「HTTPS 取包失败」。
                # 所以按原样下载；真下不动时再反过来试 https。
                if ($dl -match '^http://') {
                    return [pscustomobject]@{
                        Version = $ver; App = $app; FileId = $full.FileId
                        Size = [int64]$full.SizeInBytes; Sha256 = $full.Hashes.Sha256
                        Url = $dl; FallbackUrl = ('https://' + $dl.Substring(7))
                    }
                }
                                return [pscustomobject]@{
                    Version = $ver; App = $app; FileId = $full.FileId
                    Size = [int64]$full.SizeInBytes; Sha256 = $full.Hashes.Sha256
                    Url = $dl; FallbackUrl = $null
                }
            } catch {
                $lastErr = $_
                if ($i -lt 3) { Start-Sleep -Milliseconds (400 * $i) }
            }
        }
        throw $lastErr
    } finally {
        $client.Dispose()
    }
}

function Get-EdgeInstalledVersion {
    if (Test-Path -LiteralPath $script:VerFile) {
        return (Get-Content -LiteralPath $script:VerFile -Raw).Trim()
    }
    return ''
}

function Install-Edge {
    param($Package, [switch]$Force)

    $installed = Get-EdgeInstalledVersion
    $exe = Join-Path $script:AppDir 'msedge.exe'

    if ((Test-Path -LiteralPath $exe) -and $installed -eq $Package.Version -and -not $Force) {
        Write-Ok "Edge $installed 已是最新，跳过下载"
        return
    }
    if ($installed -and $installed -ne $Package.Version) {
        Write-Info "检测到已安装 $installed，将升级到 $($Package.Version)"
    }
    if ($installed -ne $Package.Version -or $Force) { Assert-EdgeClosed }

    $pkgFile = Join-Path $script:PkgCache $Package.FileId
    $needDownload = $true
    if ((Test-Path -LiteralPath $pkgFile) -and -not $Force) {
        $len = (Get-Item -LiteralPath $pkgFile).Length
        if ($len -gt 50MB) {
            Write-Info "复用已下载的安装包（$([math]::Round($len / 1MB)) MB）"
            $needDownload = $false
        }
    }

    if ($needDownload) {
        Write-Step "下载 Edge $($Package.Version) 安装包"
        $dlUa = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64)'
        try {
            $size = Get-RemoteFileMulti $Package.Url $pkgFile $Package.Size $dlUa
        } catch {
            if ($Package.FallbackUrl) {
                Write-Warn2 '取包失败，换同一文件的反向协议再试一次'
                $size = Get-RemoteFileMulti $Package.FallbackUrl $pkgFile $Package.Size $dlUa
            } else { throw }
        }
        Write-Ok ("下载完成：{0:N1} MB" -f ($size / 1MB))
        if ($size -lt 50MB) { throw "安装包太小（$size 字节），八成被拦截或返回了错误页。" }

        # 对不上官方哈希就是坏包，删掉重下，别拿去解包
        if ($Package.Sha256) {
            $got = Get-Sha256Base64 $pkgFile
            if ($got -ne $Package.Sha256) {
                Remove-Item -LiteralPath $pkgFile -Force -ErrorAction SilentlyContinue
                throw '安装包校验失败（SHA256 与官方值不符），已删除，请重试。'
            }
            Write-Ok '安装包校验通过（SHA256）'
        }
    }

    Write-Step '解包'
    $tmp = Join-Path $script:PkgCache ('x_' + $Package.Version)
    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null

    Expand-SevenZip $pkgFile $tmp
    $inner = Join-Path $tmp 'MSEDGE.7z'
    if (-not (Test-Path -LiteralPath $inner)) {
        throw "安装包里没有 MSEDGE.7z，结构可能变了：$((Get-ChildItem -LiteralPath $tmp | Select-Object -ExpandProperty Name) -join ', ')"
    }
    Expand-SevenZip $inner $tmp
    $srcExe = Get-ChildItem -LiteralPath (Join-Path $tmp 'Chrome-bin') -Recurse -Filter 'msedge.exe' -File -ErrorAction SilentlyContinue |
              Select-Object -First 1
    if (-not $srcExe) { throw '解包后没找到 msedge.exe，Edge 的打包结构可能又改了。' }
    $srcDir = $srcExe.Directory.FullName
    Write-Ok ("程序目录：Chrome-bin\{0}（{1} 个文件）" -f $srcExe.Directory.Name, (Get-ChildItem -LiteralPath $srcDir -File).Count)

    Write-Step '写入 App 目录'
    $keep = Join-Path $script:PkgCache 'keep_app'
    if (Test-Path -LiteralPath $keep) { Remove-Item -LiteralPath $keep -Recurse -Force }
    New-Item -ItemType Directory -Force -Path $keep | Out-Null
    foreach ($pat in @('version-*.dll', 'chrome++.ini', '.chromeplus')) {
        Get-ChildItem -LiteralPath $script:AppDir -Filter $pat -File -ErrorAction SilentlyContinue |
            ForEach-Object { Move-Item -LiteralPath $_.FullName -Destination $keep -Force }
    }

    $rc = Start-Process -FilePath "$env:SystemRoot\System32\robocopy.exe" `
        -ArgumentList @("`"$srcDir`"", "`"$($script:AppDir)`"", '/MIR', '/NFL', '/NDL', '/NJH', '/NJS', '/R:1', '/W:1') `
        -Wait -PassThru -NoNewWindow
    if ($rc.ExitCode -ge 8) { throw "复制 Edge 程序文件失败（robocopy exit $($rc.ExitCode)）" }

    Get-ChildItem -LiteralPath $keep -File -ErrorAction SilentlyContinue |
        ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination $script:AppDir -Force }

    Set-Content -LiteralPath $script:VerFile -Value $Package.Version -Encoding ASCII
    Write-Ok "Edge 已部署到 $($script:AppDir)"

    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $keep -Recurse -Force -ErrorAction SilentlyContinue
}

# ---------------------------------------------------------------- Chrome++

function Save-ReleaseAsset {
    param([string]$Tag, [string]$Name)

    $dest = Join-Path $script:PkgCache (($Tag + '_' + $Name) -replace '[^\w\.\-]', '_')
    # 先看安装目录，再看工具自身的 packages（一次下载可以被多个安装目录复用）
    $lookIn = @($script:PkgCache)
    $toolPkg = Join-Path $script:ToolDir 'packages'
    if ($toolPkg -ne $script:PkgCache) { $lookIn += $toolPkg }
    foreach ($dir in $lookIn) {
        $probe = Join-Path $dir (($Tag + '_' + $Name) -replace '[^\w\.\-]', '_')
        if (Test-Path -LiteralPath $probe) {
            if ((Get-Item -LiteralPath $probe).Length -gt 50KB) {
                Write-Info "复用已下载：$Name"
                return $probe
            }
            if ($probe -eq $dest) { Remove-Item -LiteralPath $dest -Force }
        }
    }
    foreach ($m in $script:GhMirror) {
        try {
            Write-Info ("下载 {0}（{1}）" -f $Name, $(if ($m) { $m } else { '直连 GitHub' }))
            Get-RemoteFile ($m + "$($script:CpRepo)/releases/download/$Tag/$Name") $dest 'Mozilla/5.0' | Out-Null
            if ((Get-Item -LiteralPath $dest).Length -gt 50KB) { return $dest }
        } catch {
            Write-Info '  失败，换下一个地址'
        }
    }
    if (Test-Path -LiteralPath $dest) { Remove-Item -LiteralPath $dest -Force }
    throw "下载失败：$Name（可以换镜像，或手动下载后放进 packages 目录）"
}

function Get-ChromePlusTag {
    foreach ($m in $script:GhMirror) {
        try {
            $html = Get-HttpText ($m + "$($script:CpRepo)/releases/latest")
            $mm = [regex]::Match($html, 'releases/tag/([0-9][^"''<>/\s]*)')
            if ($mm.Success) { return $mm.Groups[1].Value }
        } catch {
            Write-Info ("镜像不可用：{0}" -f $(if ($m) { $m } else { '直连' }))
        }
    }
    throw '所有 GitHub 地址都取不到 Chrome++ 版本号（网络被墙可以多配镜像）。'
}

function Read-ChromePlusIni {
    param([string]$Path)

    if (-not $Path) { $Path = Join-Path $script:AppDir 'chrome++.ini' }
    $res = [pscustomobject]@{
        Exists   = $false
        Path     = $Path
        Values   = @{}
        Lines    = @()
        NewLine  = "`r`n"
        Encoding = 'unicode'
    }
    if (-not (Test-Path -LiteralPath $Path)) { return $res }

    $bytes = [IO.File]::ReadAllBytes($Path)
    $enc = 'utf8'
    if ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) { $enc = 'unicode' }
    elseif ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { $enc = 'utf8bom' }

    $txt = switch ($enc) {
        'unicode' { [Text.Encoding]::Unicode.GetString($bytes) }
        'utf8bom' { [Text.Encoding]::UTF8.GetString($bytes, 3, $bytes.Length - 3) }
        default   { [Text.Encoding]::UTF8.GetString($bytes) }
    }

    $res.Encoding = $enc
    $res.NewLine = if ($txt.Contains("`r`n")) { "`r`n" } else { "`n" }
    $res.Lines = @($txt -split "`r?`n")

    $sec = ''
    $vals = @{}
    foreach ($ln in $res.Lines) {
        $m = [regex]::Match($ln, '^\s*\[([^\]]+)\]')
        if ($m.Success) { $sec = $m.Groups[1].Value.Trim().ToLower(); continue }
        $kv = [regex]::Match($ln, '^\s*([^;#=\s][^=]*?)\s*=\s*(.*)$')
        if ($kv.Success) { $vals["$sec|" + $kv.Groups[1].Value.Trim().ToLower()] = $kv.Groups[2].Value.Trim() }
    }
    $res.Values = $vals
    $res.Exists = $true
    return $res
}

function Get-ChromePlusTabSettings {
    # 读出当前 ini 里的四项，GUI 用它回填界面
    $info = Read-ChromePlusIni
    $pick = @{ Exists = $info.Exists }
    foreach ($k in @('open_url_new_tab', 'open_bookmark_new_tab', 'new_tab_disable', 'new_tab_disable_name')) {
        $v = $info.Values["tabs|$k"]
        $pick[$k] = if ($null -ne $v) { $v } else { $null }
    }
    return [pscustomobject]$pick
}

function Write-ChromePlusIni {
    param(
        $OpenUrlNewTab = $null,
        $OpenBookmarkNewTab = $null,
        $NewTabDisable = $null,
        $NewTabDisableName = $null
    )

    $iniPath = Join-Path $script:AppDir 'chrome++.ini'
    $info = Read-ChromePlusIni -Path $iniPath

    # 只处理显式传进来的项，没传的保持原文件里的值
    $tabUpdates = [ordered]@{}
    if ($null -ne $OpenUrlNewTab)      { $tabUpdates['open_url_new_tab'] = [string]$OpenUrlNewTab }
    if ($null -ne $OpenBookmarkNewTab) { $tabUpdates['open_bookmark_new_tab'] = [string]$OpenBookmarkNewTab }
    if ($null -ne $NewTabDisable)      { $tabUpdates['new_tab_disable'] = [string]$NewTabDisable }
    if ($null -ne $NewTabDisableName -and "$NewTabDisableName".Trim() -ne '') {
        $tabUpdates['new_tab_disable_name'] = [string]$NewTabDisableName
    }

    # ---------- 没有现成配置：按模板生成一份 ----------
    if (-not $info.Exists) {
        $v1 = if ($tabUpdates.Contains('open_url_new_tab')) { $tabUpdates['open_url_new_tab'] } else { '1' }
        $v2 = if ($tabUpdates.Contains('open_bookmark_new_tab')) { $tabUpdates['open_bookmark_new_tab'] } else { '1' }
        $v3 = if ($tabUpdates.Contains('new_tab_disable')) { $tabUpdates['new_tab_disable'] } else { '1' }
        $v4 = if ($tabUpdates.Contains('new_tab_disable_name')) { $tabUpdates['new_tab_disable_name'] } else { '"about:blank","新标签页"' }
        $ini = @"
; Chrome++ 配置（由 EdgePortable 生成，改完重启浏览器生效）
; %app% = msedge.exe 所在目录
; 这个文件只会在第一次部署时生成；以后更新只改下面 [tabs] 里的对应行，其余内容原样保留。

[general]
data_dir=%app%\..\Data
cache_dir=%app%\..\Cache
command_line=--no-first-run --no-default-browser-check --disable-features=WinSboxNoFakeGdiInit,RendererAppContainer
suppress_false_upgrade_notification=1
ignore_policies=0

[tabs]
double_click_close=1
right_click_close=0
keep_last_tab=1
wheel_tab=1
wheel_tab_when_press_right_button=1

; 1 = 前台新标签页，2 = 后台新标签页，0 = 关闭
open_url_new_tab=$v1
open_bookmark_new_tab=$v2

; 当前标签页本身就是新标签页时，上面两项不生效
new_tab_disable=$v3
; 额外算作「新标签页」的标签页名称，逗号分隔，加引号
new_tab_disable_name=$v4
"@
        # Chrome++ 读 ini 走 Win32 Profile API，必须是 UTF-16LE + BOM
        [IO.File]::WriteAllText($iniPath, $ini, (New-Object System.Text.UnicodeEncoding($false, $true)))
        Write-Ok "已生成 chrome++.ini（回车=$v1 / 书签=$v2 / 新标签页禁用=$v3）"
        return
    }

    # ---------- 已有配置：原地改，注释、其它节（如 keymapping）全部保留 ----------
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($l in $info.Lines) { $lines.Add($l) }

    $hit = @{}
    $changed = @()
    $sec = ''
    $tabsLast = -1
    $genLast = -1
    for ($idx = 0; $idx -lt $lines.Count; $idx++) {
        $ln = $lines[$idx]
        $m = [regex]::Match($ln, '^\s*\[([^\]]+)\]')
        if ($m.Success) { $sec = $m.Groups[1].Value.Trim().ToLower(); continue }

        $kv = [regex]::Match($ln, '^(\s*)([^;#=\s][^=]*?)(\s*=\s*)(.*)$')
        if (-not $kv.Success) { continue }
        if ($sec -eq 'tabs') { $tabsLast = $idx }
        elseif ($sec -eq 'general') { $genLast = $idx }
        if ($sec -ne 'tabs') { continue }

        $key = $kv.Groups[2].Value.Trim().ToLower()
        if (-not $tabUpdates.Contains($key)) { continue }

        # 行尾注释（; 或 #）保留
        $rest = $kv.Groups[4].Value
        $cm = [regex]::Match($rest, '^(.*?)(\s+[;#].*)$')
        $comment = if ($cm.Success) { $cm.Groups[2].Value } else { '' }
        $cur = if ($cm.Success) { $cm.Groups[1].Value.Trim() } else { $rest.Trim() }
        $hit[$key] = $true
        if ($cur -eq $tabUpdates[$key]) { continue }   # 值没变就不动这一行
        $lines[$idx] = $kv.Groups[1].Value + $kv.Groups[2].Value + $kv.Groups[3].Value + $tabUpdates[$key] + $comment
        $changed += "$key=$($tabUpdates[$key])"
    }

    $missing = @($tabUpdates.Keys | Where-Object { -not $hit.ContainsKey($_) })
    if ($missing.Count -gt 0) {
        if ($tabsLast -ge 0) {
            $pos = $tabsLast + 1
            foreach ($k in $missing) {
                $lines.Insert($pos, "$k=$($tabUpdates[$k])")
                $pos++
                $changed += "$k=$($tabUpdates[$k])"
            }
        } else {
            if ($lines.Count -gt 0 -and $lines[$lines.Count - 1] -ne '') { $lines.Add('') }
            $lines.Add('[tabs]')
            foreach ($k in $missing) {
                $lines.Add("$k=$($tabUpdates[$k])")
                $changed += "$k=$($tabUpdates[$k])"
            }
        }
    }

    # 便携目录没写才补，已有的一律不动
    $genNeed = @()
    if (-not $info.Values.ContainsKey('general|data_dir')) { $genNeed += 'data_dir=%app%\..\Data' }
    if (-not $info.Values.ContainsKey('general|cache_dir')) { $genNeed += 'cache_dir=%app%\..\Cache' }
    if ($genNeed.Count -gt 0) {
        if ($genLast -ge 0) {
            $pos = $genLast + 1
            foreach ($g in $genNeed) { $lines.Insert($pos, $g); $pos++ }
        } else {
            $lines.Insert(0, '[general]')
            $pos = 1
            foreach ($g in $genNeed) { $lines.Insert($pos, $g); $pos++ }
        }
        $changed += 'data_dir/cache_dir（补齐）'
    }

    if ($changed.Count -eq 0) {
        Write-Info 'chrome++.ini 未改动（没有指定要修改的项，原有设置全部保留）'
        return
    }

    $text = ($lines -join $info.NewLine)
    $encoding = switch ($info.Encoding) {
        'unicode' { New-Object System.Text.UnicodeEncoding($false, $true) }
        'utf8bom' { New-Object System.Text.UTF8Encoding($true) }
        default   { New-Object System.Text.UTF8Encoding($false) }
    }
    [IO.File]::WriteAllText($iniPath, $text, $encoding)
    Write-Ok ("chrome++.ini 已就地更新：{0}" -f ($changed -join '，'))
    Write-Info '其余设置（注释、keymapping 等）原样保留'
}
function Get-ChromePlusDllName {
    param([string]$Tag, [string]$Arch = 'x64')
    # 上游 1.21.0 的 Action Required：注入名由 version-<arch>.dll 改成 lz32.dll。
    # 装进导入表后，子进程由 System32 里的同名 DLL 顶替，我们这份只留在浏览器主进程。
    try { $v = [version]$Tag } catch { $v = $null }
    if ($v -and $v -ge [version]'1.21.0') { return 'lz32.dll' }
    return "version-$Arch.dll"
}
function Install-ChromePlus {
    param(
        [string]$Arch,
        $OpenUrlNewTab = $null,
        $OpenBookmarkNewTab = $null,
        $NewTabDisable = $null,
        $NewTabDisableName = $null
    )

    Write-Step '准备 Chrome++（chrome_plus）'
    Assert-EdgeClosed
    $tag = Get-ChromePlusTag
    Write-Ok "Chrome++ 最新版本：$tag"

    # 注入名按上游规则：1.21.0 起是 lz32.dll，之前是 version-<arch>.dll
    $dllName = Get-ChromePlusDllName -Tag $tag -Arch $Arch

    $tmp = Join-Path $script:PkgCache 'x_chrome_plus'
    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null

    # ① 先找「自己仓库里已经打好 Edge 补丁的那份」
    #    GitHub Actions 会在上游发版后自动编一个 release: edge-<版本>，资产 ChromePlus_edge_<版本>_<arch>.7z
    #    里面就是打过 src/uia.cc 补丁的 version.dll，升级时直接取，不用在本机重打补丁
    $dllSrc  = $null
    $srcKind = 'upstream'
    if ($script:EdgePatchRepo) {
        $assetName = "ChromePlus_edge_{0}_{1}.7z" -f $tag, $Arch
        $relPath   = "https://github.com/$($script:EdgePatchRepo)/releases/download/edge-$tag/$assetName"
        foreach ($m in $script:GhMirror) {
            $probe = Join-Path $script:PkgCache $assetName
            try {
                Get-RemoteFile ($m + $relPath) $probe | Out-Null
                if ((Test-Path -LiteralPath $probe) -and (Get-Item -LiteralPath $probe).Length -gt 10KB) {
                    Write-Ok ("用你自己的补丁包：{0}（{1:N0} KB，来自 {2}）" -f `
                        $assetName, ((Get-Item -LiteralPath $probe).Length / 1KB), $script:EdgePatchRepo)
                    Expand-SevenZip $probe $tmp
                    # 包内布局按上游 setdll.7z 规则：1.21.0 起是 <arch>\lz32.dll，旧版是 x64\App\version.dll
                    $f = Get-ChildItem -LiteralPath $tmp -Recurse -File -ErrorAction SilentlyContinue |
                         Where-Object { $_.Name -ieq $dllName } | Select-Object -First 1
                    if (-not $f) {
                        $f = Get-ChildItem -LiteralPath $tmp -Recurse -Filter 'version.dll' -File -ErrorAction SilentlyContinue |
                             Select-Object -First 1
                    }
                    if ($f) { $dllSrc = $f; $srcKind = 'edge' }
                    break
                }
            } catch { }
            Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
        }
        if (-not $dllSrc) {
            Write-Info ("{0} 里还没有 {1} 的补丁包，回退到上游 Chrome++（已有补丁 DLL 会保留）" -f $script:EdgePatchRepo, $tag)
        }
    }

    # ② 回退：上游 Chrome++ 官方包
    $assets = @()
    if (-not $dllSrc) {
        foreach ($m in $script:GhMirror) {
            try {
                $html = Get-HttpText ($m + "$($script:CpRepo)/releases/expanded_assets/$tag")
                $assets = [regex]::Matches($html, '/releases/download/[^"]+/([^"/]+\.7z)') |
                          ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique
                if ($assets) { break }
            } catch {
                Write-Info ("镜像不可用：{0}" -f $(if ($m) { $m } else { '直连' }))
            }
        }
        $cpAsset = $assets | Where-Object { $_ -like 'Chrome++*' } | Select-Object -First 1
        if (-not $cpAsset) { throw '找不到 Chrome++ 的下载文件，发布页结构可能变了。' }

        $cpPkg = Save-ReleaseAsset -Tag $tag -Name $cpAsset
        Write-Ok ("Chrome++ 官方包：{0:N0} KB" -f ((Get-Item -LiteralPath $cpPkg).Length / 1KB))
        Expand-SevenZip $cpPkg $tmp

        $archDir = Join-Path $tmp $Arch
        if (-not (Test-Path -LiteralPath $archDir)) {
            $cands = Get-ChildItem -LiteralPath $tmp -Directory | Select-Object -ExpandProperty Name
            throw "包里没有 $Arch 目录（实际有：$($cands -join ', ')）"
        }
        # 上游包里的文件名仍叫 version.dll（1.21.0 的 lz32 改名只发生在 setdll.7z 里），装的时候由我们改成 $dllName
        $dllSrc = Get-ChildItem -LiteralPath $archDir -Recurse -Filter 'version.dll' -File | Select-Object -First 1
        if (-not $dllSrc) { throw '包里没找到 version.dll' }
    }

    # msedge.exe 只静态导入 msedge_elf/kernel32/ntdll，光把 DLL 放同目录不会被加载，必须用 setdll 写进导入表
    $dstDll  = Join-Path $script:AppDir $dllName
    $upHash  = (Get-FileHash -LiteralPath $dllSrc.FullName -Algorithm SHA256).Hash
    $stamp   = Get-Date -Format 'yyyyMMdd-HHmmss'

    if ($srcKind -eq 'edge') {
        # 自有补丁包：直接替换，但先把现役 DLL 备份一份
        if (Test-Path -LiteralPath $dstDll) {
            $curHash = (Get-FileHash -LiteralPath $dstDll -Algorithm SHA256).Hash
            if ($curHash -ne $upHash) { Copy-Item -LiteralPath $dstDll -Destination "$dstDll.prev-$stamp" -Force }
        }
        Copy-Item -LiteralPath $dllSrc.FullName -Destination $dstDll -Force
        Write-Ok ("已装上 Edge 补丁版 DLL（{0:N0} 字节）" -f (Get-Item -LiteralPath $dstDll).Length)
    }
    else {
        # 上游包：已经装的是自行编译 / 打过补丁的 DLL 时默认保留，不再被官方文件冲掉
        $keepCustom = $false
        if ((Test-Path -LiteralPath $dstDll) -and (-not $script:ReplaceDll)) {
            $curHash = (Get-FileHash -LiteralPath $dstDll -Algorithm SHA256).Hash
            if ($curHash -ne $upHash) {
                $keepCustom = $true
                Copy-Item -LiteralPath $dllSrc.FullName -Destination "$dstDll.official-$tag" -Force
                Copy-Item -LiteralPath $dstDll -Destination "$dstDll.custom-$stamp" -Force
                Write-Warn2 ("当前 $dllName 是自定义/补丁版本（{0:N0} 字节，与官方 {1:N0} 字节不同），已按你的设置保留" -f `
                    (Get-Item -LiteralPath $dstDll).Length, (Get-Item -LiteralPath $dllSrc.FullName).Length)
                Write-Info  ("官方同名文件已存为 {0}.official-{1}；如确实想换成官方版，加 -ReplaceChromePlusDll 重跑" -f $dllName, $tag)
            }
        }
        if (-not $keepCustom) {
            Copy-Item -LiteralPath $dllSrc.FullName -Destination $dstDll -Force
        }
    }

    Write-ChromePlusIni -OpenUrlNewTab $OpenUrlNewTab -OpenBookmarkNewTab $OpenBookmarkNewTab `
        -NewTabDisable $NewTabDisable -NewTabDisableName $NewTabDisableName

    $edgeExe = Join-Path $script:AppDir 'msedge.exe'
    if (-not (Test-Path -LiteralPath $edgeExe)) {
        Write-Warn2 'App 里还没有 msedge.exe，先跳过注入；装好 Edge 后再跑一次即可自动完成。'
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
        return
    }
    # setdll 始终来自上游发布页（补丁包不带它），没取过资产列表就在这里补一次
    $sdAsset = $assets | Where-Object { $_ -like 'setdll*' } | Select-Object -First 1
    if (-not $sdAsset) {
        foreach ($m in $script:GhMirror) {
            try {
                $html = Get-HttpText ($m + "$($script:CpRepo)/releases/expanded_assets/$tag")
                $all  = [regex]::Matches($html, '/releases/download/[^"]+/([^"/]+\.7z)') |
                        ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique
                $sdAsset = $all | Where-Object { $_ -like 'setdll*' } | Select-Object -First 1
                if ($sdAsset) { break }
            } catch { }
        }
    }
    if (-not $sdAsset) {
        Write-Warn2 '发布页里没找到 setdll.7z，无法自动注入。'
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
        return
    }

    $sdPkg = Save-ReleaseAsset -Tag $tag -Name $sdAsset
    $sdTmp = Join-Path $script:PkgCache 'x_setdll'
    if (Test-Path -LiteralPath $sdTmp) { Remove-Item -LiteralPath $sdTmp -Recurse -Force }
    New-Item -ItemType Directory -Force -Path $sdTmp | Out-Null
    Expand-SevenZip $sdPkg $sdTmp

    $setdll = Join-Path $sdTmp "setdll-$Arch.exe"
    if (-not (Test-Path -LiteralPath $setdll)) {
        $f = Get-ChildItem -LiteralPath $sdTmp -Filter 'setdll*.exe' -File | Select-Object -First 1
        if ($f) { $setdll = $f.FullName } else { throw 'setdll 包里没找到可用的 setdll.exe' }
    }
    Copy-Item -LiteralPath $setdll -Destination (Join-Path $script:ToolsDir "setdll-$Arch.exe") -Force
    $setdll = Join-Path $script:ToolsDir "setdll-$Arch.exe"

    Write-Info '正在把 DLL 写入 msedge.exe 导入表 ...'
    # setdll 会 LoadLibrary 读导出表，必须在 msedge.exe 所在目录执行（换目录 error 126）。
    # 但它的 stdout 在隐藏窗口/无控制台的进程里可能整段丢失，退出码又恒为 0，
    # 所以成败一律以「msedge.exe 的导入表里有没有这个 DLL」为准，不看它说了什么。
    # 从旧注入名升级（1.20.x 的 version-<arch>.dll → 1.21.0 的 lz32.dll）：
    # 两个名字同时留在导入表里会加载两份 Chrome++，必须先用 setdll /r 把旧导入卸掉
    $oldName = "version-$Arch.dll"
    if ($oldName -ieq $dllName) { $oldName = '' }
    if ($oldName -and (Test-PeImports $edgeExe $oldName)) {
        $bakOld = "$edgeExe.oldimport-$stamp"
        Copy-Item -LiteralPath $edgeExe -Destination $bakOld -Force
        Push-Location $script:AppDir
        try { & $setdll '/r' 'msedge.exe' 2>&1 | Out-Null } finally { Pop-Location }
        if (Test-PeImports $edgeExe $oldName) {
            Copy-Item -LiteralPath $bakOld -Destination $edgeExe -Force
            throw ("卸不掉旧注入项 $oldName（setdll /r 没生效），msedge.exe 已还原。请手动在 App 目录执行 setdll /r msedge.exe 后重试。")
        }
        Remove-Item -LiteralPath $bakOld -Force -ErrorAction SilentlyContinue
        $staleDll = Join-Path $script:AppDir $oldName
        if (Test-Path -LiteralPath $staleDll) {
            Move-Item -LiteralPath $staleDll -Destination "$staleDll.unused-$stamp" -Force
            Write-Info "旧 DLL 已改名留档：$oldName.unused-$stamp"
        }
        Write-Ok "已卸掉旧注入项 $oldName，改用 $dllName"
    }

    if (Test-PeImports $edgeExe $dllName) {
        Write-Ok "$dllName 早已在 msedge.exe 的导入表里，本次跳过注入"
    }
    else {
        $bak = "$edgeExe.bak-$stamp"
        Copy-Item -LiteralPath $edgeExe -Destination $bak -Force
        $injectOut = ''
        $done = $false
        for ($try = 1; $try -le 3; $try++) {
            Push-Location $script:AppDir
            try {
                $injectOut = (& $setdll "/d:$dllName" 'msedge.exe' 2>&1 | Out-String)
            } catch {
                $injectOut = '调起 setdll 失败：' + $_.Exception.Message
            } finally {
                Pop-Location
            }
            $done = Test-PeImports $edgeExe $dllName
            if ($done) { break }
            Start-Sleep -Milliseconds 900
        }
        if (-not $done) {
            # 注入没成，把 exe 还原回去，别留一个动过导入表的半成品
            Copy-Item -LiteralPath $bak -Destination $edgeExe -Force
            $hint = '常见原因：Edge 没完全退出（还有 msedge 进程占用）、杀毒软件拦了对 msedge.exe 的写入、或者 setdll 文件被杀软隔离。'
            throw ("setdll 注入失败：msedge.exe 的导入表里没有 $dllName`n" +
                   "setdll 输出：" + $injectOut.Trim() + "`n" + $hint +
                   "`n原 msedge.exe 已从 $bak 还原。")
        }
        Remove-Item -LiteralPath $bak -Force -ErrorAction SilentlyContinue
        Write-Ok "已注入 $dllName（重启浏览器后生效；Edge 更新后重跑会自动重注）"
    }

    # 记下注入标记，GUI 用来显示状态（第 4 段记 DLL 来源：edge=自有补丁包，upstream=官方包）
    $h = (Get-FileHash -LiteralPath $edgeExe -Algorithm SHA256).Hash
    Set-Content -LiteralPath $script:CpMarker -Value ("$tag|$Arch|$h|$srcKind") -Encoding ASCII

    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $sdTmp -Recurse -Force -ErrorAction SilentlyContinue
}

function Get-ChromePlusState {
    $none = [pscustomobject]@{ Installed = $false; Stale = $false; Tag = ''; DllKind = '' }
    $edgeExe = Join-Path $script:AppDir 'msedge.exe'
    if (-not (Test-Path -LiteralPath $edgeExe)) { return $none }
    if (-not (Test-Path -LiteralPath $script:CpMarker)) { return $none }

    $raw = (Get-Content -LiteralPath $script:CpMarker -Raw).Trim()
    $parts = $raw -split '\|'
    $tag = if ($parts.Count -ge 1) { $parts[0] } else { '' }
    $hash = if ($parts.Count -ge 3) { $parts[2] } else { '' }
    $now = (Get-FileHash -LiteralPath $edgeExe -Algorithm SHA256).Hash

    # DLL 来源：自有补丁包 / 自行编译打过补丁的（与官方文件哈希不同）/ 官方原版
    $dllKind = '官方版'
    $dllName = 'version-x64.dll'
    if ($parts.Count -ge 2 -and $parts[1]) { $dllName = Get-ChromePlusDllName -Tag $tag -Arch $parts[1] }

    # 真凭实据：导入表里没这个名字，就等于没注入（marker 只说明"曾经注入成功过"）
    if (-not (Test-PeImports $edgeExe $dllName)) {
        return [pscustomobject]@{ Installed = $false; Stale = $false; Tag = $tag; DllKind = '' }
    }
    if ($parts.Count -ge 4 -and $parts[3] -eq 'edge') {
        $dllKind = '自有补丁版'
    } else {
        $dllPath = Join-Path $script:AppDir $dllName
        $offPath = Join-Path $script:AppDir "$dllName.official-$tag"
        if ((Test-Path -LiteralPath $dllPath) -and (Test-Path -LiteralPath $offPath)) {
            if ((Get-FileHash -LiteralPath $dllPath -Algorithm SHA256).Hash -ne
                (Get-FileHash -LiteralPath $offPath -Algorithm SHA256).Hash) { $dllKind = '自定义/补丁版' }
        }
    }
    return [pscustomobject]@{ Installed = $true; Stale = ($hash -ne $now); Tag = $tag; DllKind = $dllKind }
}

# ---------------------------------------------------------------- 启动 / 快捷方式

function Start-PortableEdge {
    param([string[]]$Arguments = @())

    $exe = Join-Path $script:AppDir 'msedge.exe'
    if (-not (Test-Path -LiteralPath $exe)) { throw '还没有安装 Edge，请先部署。' }

    # 一律从单文件入口进（跟快捷方式、协议关联、默认浏览器同一条路），
    # 这样边栏/标签页/任务栏看到的是同一个浏览器实例
    if ($script:LauncherExe) {
        if ($Arguments -and $Arguments.Count -gt 0) {
            Start-Process -FilePath $script:LauncherExe -ArgumentList $Arguments | Out-Null
        } else {
            Start-Process -FilePath $script:LauncherExe | Out-Null
        }
        return
    }

    # 没有单文件 exe（直接在源码目录跑 ps1）时的兜底
    # 路径里可能带空格（例如 D:\Program Files\edge），Start-Process 的数组形式不会自动加引号，
    # 不加就会被 Edge 截断成 D:\Program，白建一个配置目录，所以这里自己带引号
    $q = { param($v) '"' + $v + '"' }
    $base = @(
        "--user-data-dir=$(& $q $script:DataDir)",
        "--disk-cache-dir=$(& $q $script:CacheDir)",
        "--profile-directory=$(& $q 'Default')",
        '--no-first-run',
        '--no-default-browser-check',
        $script:ExtraSwitches
    )
    $all = @($base + $Arguments)
    Start-Process -FilePath $exe -ArgumentList $all | Out-Null
}

function Write-Launcher {
    # .cmd 里带中文，用系统 ANSI（中文机是 GBK）保存，双击运行不会乱码
    $gbk = [Text.Encoding]::GetEncoding(936)

    # 任务栏显示名：默认跟原版一致，免得看出是套壳；想改就编辑这个 ini
    $iniFile = Join-Path $script:Root 'portableedge.ini'
    if (-not (Test-Path -LiteralPath $iniFile)) {
        $iniText = @"
; 便携版 Edge 的少量设置（其余设置都在 App\chrome++.ini 里）
[Taskbar]
; 任务栏按钮 / 右键跳转列表上显示的名字
DisplayName=Microsoft Edge

[Update]
; 多久查一次 Edge 有没有新版本（小时）。0 = 每次启动都查，写 -1 关闭检测
; 检测是在浏览器起来之后另起一个隐藏进程做的，不占启动时间
CheckIntervalHours=24
"@
        [IO.File]::WriteAllText($iniFile, $iniText, (New-Object Text.UTF8Encoding($true)))
    }

    $entry = if ($script:LauncherExe) { $script:LauncherExe } else { '' }

    $cmd = Join-Path $script:Root '启动 Edge.cmd'
    if ($entry) {
        $content = @"
@echo off
setlocal
if not exist "$($script:AppDir)\msedge.exe" (
    echo 还没有安装 Edge，请先运行「便携 Edge 控制台」。
    pause
    exit /b 1
)
start "" "$entry" %*
"@
    } else {
        $content = @"
@echo off
setlocal
set "HERE=%~dp0"
if not exist "%HERE%App\msedge.exe" (
    echo 还没有安装 Edge，请先运行「便携 Edge 控制台」。
    pause
    exit /b 1
)
start "" "%HERE%App\msedge.exe" --user-data-dir="%HERE%Data" --disk-cache-dir="%HERE%Cache" --profile-directory="Default" --no-first-run --no-default-browser-check --disable-features=WinSboxNoFakeGdiInit,RendererAppContainer %*
"@
    }
    [IO.File]::WriteAllText($cmd, $content, $gbk)

    # 快捷方式：直接指向单文件入口（不经过 cmd，双击不会闪黑框）
    if (Test-Path -LiteralPath (Join-Path $script:AppDir 'msedge.exe')) {
        try {
            $sh = New-Object -ComObject WScript.Shell
            $lnk = Join-Path $script:Root '启动 Edge.lnk'
            $s = $sh.CreateShortcut($lnk)
            if ($entry) {
                $s.TargetPath = $entry
                $s.Arguments = ''
                $s.WorkingDirectory = $script:Root
                $s.IconLocation = "$entry,0"
            } else {
                $s.TargetPath = Join-Path $script:AppDir 'msedge.exe'
                $s.Arguments = '--user-data-dir="{0}" --disk-cache-dir="{1}" --profile-directory="Default" --no-first-run --no-default-browser-check --disable-features=WinSboxNoFakeGdiInit,RendererAppContainer' -f $script:DataDir, $script:CacheDir
                $s.WorkingDirectory = $script:AppDir
                $s.IconLocation = "$($script:AppDir)\msedge.exe,0"
            }
            $s.Description = '便携版 Edge'
            $s.Save()

            # 顺手把「直接拖 msedge.exe 出来生成的那种」快捷方式改成走入口，
            # 否则它们会绕过入口，看上去就像另一个浏览器
            foreach ($stray in @((Join-Path $script:Root 'msedge.exe.lnk'), (Join-Path $script:Root 'edge.lnk'))) {
                if (Test-Path -LiteralPath $stray) {
                    $ss = $sh.CreateShortcut($stray)
                    if ($entry) {
                        $ss.TargetPath = $entry
                        $ss.Arguments = ''
                        $ss.WorkingDirectory = $script:Root
                        $ss.IconLocation = "$entry,0"
                    } else {
                        $ss.Arguments = $s.Arguments
                        $ss.WorkingDirectory = $s.WorkingDirectory
                        $ss.IconLocation = $s.IconLocation
                    }
                    $ss.Save()
                }
            }
        } catch { Write-Info "快捷方式没建成：$($_.Exception.Message)" }
    }

    # 部署脚本：安装目录和工具目录不一定相同，用绝对路径更稳
    $ps1 = if ($script:ToolDir -eq $script:Root) { '%~dp0EdgePortable.ps1' } else { Join-Path $script:ToolDir 'EdgePortable.ps1' }
    $deploy = Join-Path $script:Root '部署 Edge.cmd'
    $dgui = if ($script:ToolDir -eq $script:Root) { '%~dp0EdgePortable-GUI.ps1' } else { Join-Path $script:ToolDir 'EdgePortable-GUI.ps1' }
    $dcontent = @"
@echo off
setlocal
echo 1 = 命令行部署（适合排查问题）
echo 2 = 图形界面
choice /c 12 /n /m "请选择 [1/2]: "
if errorlevel 2 goto gui
powershell -NoProfile -ExecutionPolicy Bypass -File "$ps1" %*
goto end
:gui
if exist "%~dp0PortableEdge.exe" (
    start "" "%~dp0PortableEdge.exe" -Gui
) else (
    start "" powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "$dgui"
)
:end
echo.
pause
"@
    [IO.File]::WriteAllText($deploy, $dcontent, $gbk)

    # 单独的控制台入口（直接开图形界面）：走同一个 exe，只是带 -Gui
    if ($entry) {
        try {
            $lnk2 = Join-Path $script:Root '便携 Edge 控制台.lnk'
            $sh  = New-Object -ComObject WScript.Shell
            $s2  = $sh.CreateShortcut($lnk2)
            $s2.TargetPath = $entry
            $s2.Arguments = '-Gui'
            $s2.WorkingDirectory = $script:Root
            $s2.IconLocation = "$entry,0"
            $s2.Description = '便携版 Edge 控制台'
            $s2.Save()
        } catch { Write-Info "控制台快捷方式没建成：$($_.Exception.Message)" }
    }
    elseif (Test-Path -LiteralPath (Join-Path $script:ToolDir 'EdgePortable-GUI.ps1')) {
        $guiCmd = Join-Path $script:Root '便携 Edge 控制台.cmd'
        $gcontent = @"
@echo off
start "" powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "$dgui"
"@
        [IO.File]::WriteAllText($guiCmd, $gcontent, $gbk)
    }
}

# ---------------------------------------------------------------- 注册为默认浏览器

function Get-BrowserCommand {
    # 统一入口：注册表里只出现本工具的 exe，参数由它自己补（便携目录、profile 都在里面）
    # 这样系统、其它程序、.url、快捷方式，全都会走到同一个进程，不会再"有的开系统 Edge"
    if ($script:LauncherExe) {
        return '"{0}" "%1"' -f $script:LauncherExe
    }
    # 没有单文件 exe（例如直接跑 ps1）才退回旧写法
    $exe = Join-Path $script:AppDir 'msedge.exe'
    return '"{0}" --user-data-dir="{1}" --disk-cache-dir="{2}" --profile-directory="Default" --no-first-run --no-default-browser-check --disable-features=WinSboxNoFakeGdiInit,RendererAppContainer "%1"' -f `
        $exe, $script:DataDir, $script:CacheDir
}

function Register-DefaultBrowser {
    $exe = Join-Path $script:AppDir 'msedge.exe'
    if (-not (Test-Path -LiteralPath $exe)) { throw '还没装 Edge，装好之后再注册。' }

    $key  = $script:BrowserKey
    $name = $script:BrowserName
    $cmd  = Get-BrowserCommand
    # 有单文件 exe 就用它自己的图标（内嵌的 Edge 图标），没有才用 msedge.exe 的
    $icon = if ($script:LauncherExe) { "$($script:LauncherExe),0" } else { "$exe,0" }

    # 1. StartMenuInternet（Windows「默认应用」里靠这一项列出浏览器）
    $sm = "HKCU:\Software\Clients\StartMenuInternet\$key"
    New-Item -Path $sm -Force | Out-Null
    Set-ItemProperty -Path $sm -Name '(default)' -Value $name
    New-Item -Path "$sm\DefaultIcon" -Force | Out-Null
    Set-ItemProperty -Path "$sm\DefaultIcon" -Name '(default)' -Value $icon
    New-Item -Path "$sm\shell\open\command" -Force | Out-Null
    Set-ItemProperty -Path "$sm\shell\open\command" -Name '(default)' -Value $cmd

    # 2. Capabilities：声明能打开 http/https 和网页文件
    $cap = "$sm\Capabilities"
    New-Item -Path $cap -Force | Out-Null
    Set-ItemProperty -Path $cap -Name 'ApplicationName'        -Value $name
    Set-ItemProperty -Path $cap -Name 'ApplicationDescription' -Value '便携版 Microsoft Edge（含 Chrome++ 标签页增强）'
    Set-ItemProperty -Path $cap -Name 'ApplicationIcon'        -Value $icon

    New-Item -Path "$cap\URLAssociations" -Force | Out-Null
    Set-ItemProperty -Path "$cap\URLAssociations" -Name 'http'  -Value "${key}URL"
    Set-ItemProperty -Path "$cap\URLAssociations" -Name 'https' -Value "${key}URL"

    $fileMap = @{
        '.htm' = "${key}HTML"; '.html' = "${key}HTML"; '.xht' = "${key}HTML"; '.xhtml' = "${key}HTML"
        '.shtml' = "${key}HTML"; '.svg' = "${key}HTML"; '.webp' = "${key}HTML"
    }
    New-Item -Path "$cap\FileAssociations" -Force | Out-Null
    foreach ($ext in $fileMap.Keys) {
        Set-ItemProperty -Path "$cap\FileAssociations" -Name $ext -Value $fileMap[$ext]
    }

    # 3. ProgId：真正被调用的命令行
    foreach ($progId in @("${key}URL", "${key}HTML")) {
        $p = "HKCU:\Software\Classes\$progId"
        New-Item -Path $p -Force | Out-Null
        Set-ItemProperty -Path $p -Name '(default)' -Value ("$name " + $(if ($progId -like '*URL') { '网址' } else { '网页文件' }))
        New-Item -Path "$p\DefaultIcon" -Force | Out-Null
        Set-ItemProperty -Path "$p\DefaultIcon" -Name '(default)' -Value $icon
        New-Item -Path "$p\shell\open\command" -Force | Out-Null
        Set-ItemProperty -Path "$p\shell\open\command" -Name '(default)' -Value $cmd
    }

    # 4. RegisteredApplications：让系统知道这个能力清单存在
    $ra = 'HKCU:\Software\RegisteredApplications'
    if (-not (Test-Path -LiteralPath $ra)) { New-Item -Path $ra -Force | Out-Null }
    Set-ItemProperty -Path $ra -Name $key -Value "Software\Clients\StartMenuInternet\$key\Capabilities"

    Write-Ok "已注册为「$name」，去系统设置里点一下就能设为默认"
}

function Unregister-DefaultBrowser {
    $key = $script:BrowserKey
    foreach ($p in @(
        "HKCU:\Software\Clients\StartMenuInternet\$key",
        "HKCU:\Software\Classes\${key}URL",
        "HKCU:\Software\Classes\${key}HTML"
    )) {
        if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Recurse -Force }
    }
    $ra = 'HKCU:\Software\RegisteredApplications'
    if (Test-Path -LiteralPath $ra) {
        $prop = (Get-ItemProperty -Path $ra).PSObject.Properties | Where-Object { $_.Name -eq $key }
        if ($prop) { Remove-ItemProperty -Path $ra -Name $key -Force }
    }
    Write-Ok '已从系统中移除注册'
}

function Test-DefaultBrowserRegistered {
    return (Test-Path -LiteralPath "HKCU:\Software\Clients\StartMenuInternet\$($script:BrowserKey)")
}

# ---------------------------------------------------------------- 总流程

function Invoke-Deploy {
    param(
        [ValidateSet('Stable', 'Beta', 'Dev', 'Canary')][string]$Channel = 'Stable',
        [ValidateSet('x64', 'x86', 'arm64')][string]$Arch = 'x64',
        [switch]$EdgeOnly,
        [switch]$ChromePlusOnly,
        [switch]$Force,
        $OpenUrlNewTab = $null,
        $OpenBookmarkNewTab = $null,
        $NewTabDisable = $null,
        $NewTabDisableName = $null
    )

    Write-Info "安装目录：$($script:Root)"
    Write-Info "通道：$Channel    架构：$Arch"

    Get-SevenZip | Out-Null

    if (-not $ChromePlusOnly) {
        Write-Step '查询 Edge 官方最新版本'
        $pkg = Resolve-EdgePackage -Channel $Channel -Arch $Arch
        Install-Edge -Package $pkg -Force:$Force
    }

    if (-not $EdgeOnly) {
        Install-ChromePlus -Arch $Arch -OpenUrlNewTab $OpenUrlNewTab -OpenBookmarkNewTab $OpenBookmarkNewTab `
            -NewTabDisable $NewTabDisable -NewTabDisableName $NewTabDisableName
    }

    Write-Launcher

    # 自检：标签页增强到底有没有真的挂上去，别让人以为成功了
    if (-not $EdgeOnly) {
        $st = Get-ChromePlusState
        if (-not $st.Installed) {
            Write-Err '标签页增强没有装上：Chrome++ 没下载成功，或 msedge.exe 没写进导入表。'
            Write-Err '这种情况下 Edge 能正常用，但 open_url_new_tab / open_bookmark_new_tab 不会生效。'
            Write-Err '处理：关掉 Edge 再点一次「仅更新 Chrome++」；网络不通就手动把 Chrome++.7z 和 setdll.7z 放进 packages 目录。'
        } elseif ($st.Stale) {
            Write-Err 'msedge.exe 换过之后没有重新注入，标签页增强不会生效。请点「仅更新 Chrome++」。'
        } else {
            Write-Ok "标签页增强已就绪（Chrome++ $($st.Tag)）"
        }
    }

    if (Test-DefaultBrowserRegistered) {
        # 路径可能变了，顺手刷新注册信息
        Register-DefaultBrowser | Out-Null
    }

    Set-LastRootPath $script:Root
    Write-Ok '完成。'
}
