#requires -version 5.1
<#
    便携版 Edge —— 命令行入口
    作用：自动从微软 Edge 更新服务下载最新版 Edge，解包成便携目录，
          再装上 Chrome++（chrome_plus）实现地址栏/书签新标签页打开，
          并可选注册为系统默认浏览器。

    例：
      .\EdgePortable.ps1                          # 部署/更新到脚本所在目录
      .\EdgePortable.ps1 -Root E:\PortableEdge     # 换安装目录
      .\EdgePortable.ps1 -Register                 # 注册为可选浏览器
      .\EdgePortable.ps1 -OpenUrlNewTab 2          # 地址栏回车改为后台新标签页
      .\EdgePortable.ps1 -ChromePlusOnly           # 只更新 Chrome++ 和配置
#>
[CmdletBinding()]
param(
    [ValidateSet('Stable', 'Beta', 'Dev', 'Canary')]
    [string]$Channel = 'Stable',

    [ValidateSet('x64', 'x86', 'arm64')]
    [string]$Arch = '',

    [string]$Root = '',

    [switch]$EdgeOnly,
    [switch]$ChromePlusOnly,
    [switch]$Force,

    # 默认保留已装的自定义/补丁 DLL（例如 Edge 标签栏 UIA 补丁）；加这个开关才换回官方 DLL
    [switch]$ReplaceChromePlusDll,

    # 自己的补丁包仓库（GitHub Actions 会在上游发版后自动编出 edge-<版本> 的 release）
    # 传空字符串 = 不用自有补丁包，直接走上游
    [string]$EdgePatchRepo = 'w-noah/chrome_plus',

    # 不指定就沿用 chrome++.ini 里现有的值（更新时不会覆盖你手改的设置）
    [ValidateSet('', 0, 1, 2)][string]$OpenUrlNewTab = '',
    [ValidateSet('', 0, 1, 2)][string]$OpenBookmarkNewTab = '',
    [ValidateSet('', 0, 1)][string]$NewTabDisable = '',
    [string]$NewTabDisableName = '',

    [string[]]$GhMirror = @(),

    # 注册 / 注销系统默认浏览器
    [switch]$Register,
    [switch]$Unregister,
    [switch]$Launch
)

. (Join-Path $PSScriptRoot 'core.ps1')

# 没给 -Root 就沿用上次部署的目录（注册表登记的、或上次成功部署记下的），
# 都没有就报错，绝不在 %LOCALAPPDATA% 里凭空装一份 Edge
if (-not $Root) {
    foreach ($cand in @((Get-LastRootPath), (Get-RegisteredRootPath))) {
        if ($cand -and (Test-Path -LiteralPath (Join-Path $cand 'APP'))) { $Root = $cand; break }
    }
}
if (-not $Root) {
    throw '没有指定安装目录。请用 -Root "D:\Program Files\edge" 指定，或先双击 exe 打开界面部署一次。'
}

Write-Host ''
Write-Host '===== 便携版 Edge =====' -ForegroundColor Cyan

Set-EdgeContext -RootPath $Root -Mirrors $GhMirror -ReplaceChromePlusDll:$ReplaceChromePlusDll -EdgePatchRepo $EdgePatchRepo

if (-not $Arch) {
    $Arch = switch ($env:PROCESSOR_ARCHITECTURE) {
        'AMD64' { 'x64' }
        'ARM64' { 'arm64' }
        'x86'   { 'x86' }
        default { 'x64' }
    }
    if ($Arch -eq 'x86' -and $env:PROCESSOR_ARCHITEW6432) { $Arch = 'x64' }
}

try {
    if ($Register -and -not $Unregister) {
        Write-Step '注册为系统默认浏览器候选'
        Register-DefaultBrowser
        Start-Process 'ms-settings:defaultapps'
        Write-Info '在打开的「默认应用」里找到「便携版 Edge」，点「设为默认」即可。'
    }
    elseif ($Unregister) {
        Write-Step '注销默认浏览器候选'
        Unregister-DefaultBrowser
    }
    else {
        # 空字符串 = 用户没指定 = 不要动 ini
        $pUrl  = if ($OpenUrlNewTab -ne '') { [int]$OpenUrlNewTab } else { $null }
        $pBm   = if ($OpenBookmarkNewTab -ne '') { [int]$OpenBookmarkNewTab } else { $null }
        $pNtd  = if ($NewTabDisable -ne '') { [int]$NewTabDisable } else { $null }
        $pName = if ($NewTabDisableName -ne '') { $NewTabDisableName } else { $null }

        Invoke-Deploy -Channel $Channel -Arch $Arch -EdgeOnly:$EdgeOnly -ChromePlusOnly:$ChromePlusOnly `
            -Force:$Force -OpenUrlNewTab $pUrl -OpenBookmarkNewTab $pBm `
            -NewTabDisable $pNtd -NewTabDisableName $pName

        if ($Launch) {
            Write-Step '启动'
            Start-PortableEdge
        }
    }
}
catch {
    Write-Host ''
    Write-Err $_.Exception.Message
    exit 1
}

Write-Host ''
Write-Host '完成。' -ForegroundColor Green