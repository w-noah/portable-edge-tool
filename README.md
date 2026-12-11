# 便携 Edge 控制台（PortableEdge）

[![build](https://github.com/w-noah/portable-edge-tool/actions/workflows/build.yml/badge.svg)](https://github.com/w-noah/portable-edge-tool/actions/workflows/build.yml)
[![release](https://img.shields.io/github/v/release/w-noah/portable-edge-tool)](https://github.com/w-noah/portable-edge-tool/releases/latest)

Windows 上的「便携版 Edge 套壳」工具：自动下载官方 Edge 安装包并解包成绿色版，注入 [Chrome++](https://github.com/Bush2021/chrome_plus) 的标签页增强，注册成系统可选的默认浏览器。整个工具只有一个 exe。

界面参考 [MyChrome](https://github.com/drsamonline/MyChrome) 的布局，功能上补了 Chrome++ 在 Edge 上缺失的部分。

## 功能

- **自动下载 / 更新 Edge**：直接走微软 Edge 更新服务的官方接口取包，支持稳定版 / 测试版 / 开发版 / 金丝雀，x64 / x86 / arm64，解包成 `App\` + `Data\` + `Cache\` 的便携结构
- **标签页增强（Chrome++）**：
  - 地址栏回车在新前台 / 新后台标签打开，或不拦截
  - 点书签在新前台 / 新后台标签打开，或不拦截
  - 当前就在新标签页时上面两项不生效，可自定义额外视为新标签页的标题
- **设为默认浏览器**：只写 `HKCU`，不需要管理员；卸载时点「取消注册」即可
- **更新不覆盖你的配置**：`chrome++.ini` 就地增量修改，注释、`[keymapping]` 等自定义节全部保留
- **优先使用打好的补丁 DLL**：从 [w-noah/chrome_plus](https://github.com/w-noah/chrome_plus) 的 `edge-<版本>` release 拉取，取不到才回退上游官方包

## 为什么需要 Edge 补丁

上游 Chrome++ 只匹配 Chrome 的标签栏 UI 类名（`HorizontalTabStripRegionViewOld`、`TabContainerImpl`、`Tab`），而 Edge 用的是 `EdgeTabStripRegionView`、`EdgeTabContainerImpl`、`EdgeTab`。类名对不上，标签栏那一整组功能在 Edge 上会直接失效——包括 `new_tab_disable` 的判定，结果是连地址栏回车开新标签也一起被禁掉。

补丁只改 `src/uia.cc`，把这些类名并进匹配集合，见 [w-noah/chrome_plus](https://github.com/w-noah/chrome_plus) 的 `.github/edge-patch-build.yml`：上游发版后自动打补丁、编译、发 release。

## 使用

从 [Releases](https://github.com/w-noah/portable-edge-tool/releases/latest) 下载 `PortableEdge.exe`，双击即可，不需要安装，不写注册表（除非你点「设为默认浏览器」）。本地自己构建的产物名是 `dist\便携Edge.exe`，内容一样。

首次运行会把 PowerShell 脚本释放到 `%LOCALAPPDATA%\PortableEdgeTool`，之后每次启动只在内容变化时重写。

界面里选好安装目录（例如 `D:\Program Files\edge`）→「一键部署 / 更新」。已经装过的话它会认得现有配置，回填到界面上。

### 命令行

同一个 exe 带参数就是命令行模式：

```powershell
.\PortableEdge.exe -Root "D:\Program Files\edge" -Channel Stable -Arch x64
.\PortableEdge.exe -OpenUrlNewTab 2 -OpenBookmarkNewTab 1 -NewTabDisable 1
.\PortableEdge.exe -ChromePlusOnly -Force
.\PortableEdge.exe -ChromePlusOnly -ReplaceChromePlusDll   # 换回官方 DLL
.\PortableEdge.exe -Register      # 注册为可选默认浏览器
.\PortableEdge.exe -Unregister
.\PortableEdge.exe -Launch
```

## 构建

需要 .NET Framework 4.x（Windows 自带）和 PowerShell 5.1+，没有其他依赖：

```powershell
powershell -ExecutionPolicy Bypass -File build.ps1
```

产物在 `dist\便携Edge.exe`，脚本以资源形式编进 exe，所以只有一个文件。CI 在 [.github/workflows/build.yml](.github/workflows/build.yml)，push 或打 tag 时自动构建，打 tag 会发 release。

## 结构

```
src/Launcher.cs             单文件启动器：释放内嵌脚本 → 拉起 PowerShell
src/core.ps1                核心：下载/解包 Edge、注入 Chrome++、改 ini、写注册表
src/EdgePortable-GUI.ps1    WinForms 界面
src/EdgePortable.ps1        命令行入口
assets/edge.ico             图标（从 msedge.exe 资源里提取）
build.ps1                   编译脚本
```

## 说明

- 只支持 Windows 10/11，PowerShell 5.1 与 7 都能跑（核心逻辑按 5.1 写，避免新语法）
- 默认浏览器那条 `UserChoice` 无法程序化设置（Windows 的保护机制），注册完之后还需要在「默认应用」里点一次
- 下载走 `github.com`，失败会自动试几个公共镜像；Edge 官方包走微软自己的 CDN
- 本项目与 Microsoft 无关，Edge 是微软的商标，这里只是把官方安装包解包成便携形式
- 许可：[MIT](LICENSE)