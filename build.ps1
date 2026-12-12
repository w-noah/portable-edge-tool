# 编译单文件版：把 startfiles 作为内嵌资源编进 exe
# 用法： powershell -ExecutionPolicy Bypass -File build.ps1 [-OutDir <目录>]
param(
    [string]$OutDir = ''
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
if (-not $OutDir) { $OutDir = Join-Path $root 'dist' }
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path -LiteralPath $csc)) { throw '找不到 csc.exe（需要 .NET Framework 4.x）' }

$icon = Join-Path $root 'assets\edge.ico'
if (-not (Test-Path -LiteralPath $icon)) { $icon = Join-Path $root 'src\edge.ico' }

$scripts = @('core.ps1', 'EdgePortable.ps1', 'EdgePortable-GUI.ps1', 'toast.ps1')
$args = @('/nologo', '/target:winexe', '/platform:anycpu', '/optimize+', '/codepage:65001')
if (Test-Path -LiteralPath $icon) { $args += "/win32icon:$icon" }
foreach ($s in $scripts) {
    $p = Join-Path $root "src\$s"
    if (-not (Test-Path -LiteralPath $p)) { throw "缺少 $p" }
    $args += "/resource:$p,$s"
}
$out = Join-Path $OutDir '便携Edge.exe'
$args += "/out:$out"
$args += (Join-Path $root 'src\Launcher.cs')
$args += (Join-Path $root 'src\BrowserEntry.cs')
$args += (Join-Path $root 'src\UpdateCheck.cs')
$args += (Join-Path $root 'src\AssemblyInfo.cs')
$args += (Join-Path $root 'src\UpdateBubble.cs')

$log = & $csc $args 2>&1
if ($log) { $log | ForEach-Object { Write-Host $_ } }
if (-not (Test-Path -LiteralPath $out)) { throw '编译失败' }

$item = Get-Item -LiteralPath $out
Write-Host ("已生成 {0}（{1:N0} 字节）" -f $item.FullName, $item.Length)