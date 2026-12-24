# 第三方组件与引用说明 / Third-Party Notices

本仓库（`w-noah/portable-edge-tool`）**自身编写的代码**以 [MIT](LICENSE) 发布。
下面列出的上游项目与服务的权利归各自作者所有，本仓库与发布的 exe **不包含、也不重新分发**这些组件，只在运行时下载或仅作设计参考。

## 一、运行时下载的分发件

**1. Chrome++ — [Bush2021/chrome_plus](https://github.com/Bush2021/chrome_plus)** · GPL-3.0（v1.6.0 起）

- 用途：以 DLL 劫持方式注入浏览器，实现便携化数据目录与标签页增强。本项目在界面上提供的 `open_url_new_tab`、`open_bookmark_new_tab`、`new_tab_disable`、`new_tab_disable_name` 四个配置项，名称与语义完全沿用上游 `chrome++.ini`。
- 获取方式：工具从上游 Releases 下载 `Chrome++.7z`，解出 `version.dll` 后按上游规则改名注入 `msedge.exe`：1.21.0 起注入名是 `lz32.dll`，之前是 `version-<arch>.dll`。
- 本仓库不包含该 DLL，也不包含其源码；本项目的补丁分支见第三节。

**2. setdll.exe — Microsoft Detours** · MIT · <https://github.com/microsoft/Detours>

- 用途：把 DLL 写进 PE 导入表。`msedge.exe` 只静态导入 `msedge_elf.dll` / `kernel32` / `ntdll`，单把 `version.dll` 放进目录不会被加载，必须用 setdll 写入导入表。
- 获取方式：随 Chrome++ 的 `setdll.7z` 资产下载，来源是 Detours 提供的工具。

**3. 7zr.exe — 7-Zip** · LGPL-2.1-or-later（含 unRAR 限制） · <https://www.7-zip.org/>

- 用途：解开微软官方 Edge 安装包内的 `MSEDGE.7z`。
- 获取方式：优先使用本机已安装的 7-Zip，找不到才从 7-zip.org 下载 `7zr.exe`。

## 二、设计参考（未复制代码）

**4. MyChrome — [drsamonline/MyChrome](https://github.com/drsamonline/MyChrome)** · GPL-3.0

- 参考内容：界面布局与操作流程（选安装目录 / 选通道 / 一键部署 / 启动浏览器）、`App\` + `Data\` + `Cache\` 的便携目录结构，以及「自动从官方更新服务下载浏览器包再解包」这一整体思路。
- 本项目为独立实现：C# 启动器 + PowerShell 核心逻辑，接口调用、解包流程、注入方式均自行编写，未包含或改写 MyChrome 的任何源代码。
- `1.3.0` 起的"单一入口"结构借鉴了它 `MyBrowser.exe` 的做法（一个 exe 充当浏览器入口：转发命令行参数、读窗口的 AppUserModelID、据此整理任务栏固定项）。这部分同样是按它的**行为**用 C# 重写的（`src/BrowserEntry.cs`），没有搬运 AutoIt 源码。如果你认为存在实质性代码重合，请开 issue，我会核对后修正署名或调整实现。

**5. Chrome++ 原始作者 shuax**

- Chrome++ 最初由 shuax 发起，现由 Bush2021 维护。本项目的 Edge 标签栏补丁是在其源码基础上修改 `src/uia.cc` 得到的增量补丁，不是独立实现，补丁本身以上游 GPL-3.0 为前提使用。

## 三、补丁分支

`w-noah/chrome_plus` fork 中的 `.github/edge-uia.patch` 与 `.github/workflows/edge-patch-build.yml` 由本项目作者添加：把 Edge 的 `EdgeTabStripRegionView`、`EdgeTabContainerImpl`、`EdgeTab` 类名并入 UI Automation 匹配集合，在上游发版后自动打补丁、编译并发布 `edge-<版本>` release。

该 fork、其构建产物（`ChromePlus_edge_<版本>_x64.7z`）以及其中包含的 `version.dll` 均遵循上游 **GPL-3.0**，源码公开在同一 fork 中。本工具只是这个产物的下载方。

## 四、服务、接口与商标

**6. 微软 Edge 更新服务**（`msedge.api.cdp.microsoft.com` 等）

- 用途：以 Edge 更新程序的身份向微软的接口查询最新版本并取得官方安装包。这是**未公开文档化的接口**，微软随时可能更改或限制，届时下载功能可能失效。
- Edge、Microsoft Edge 名称与图标是 Microsoft Corporation 的商标，相关版权归微软。本项目仅对官方安装包做解包与本地注入，与微软无任何关联，也未获其认可或授权。

**7. GitHub 镜像加速服务**（`ghfast.top`、`gh-proxy.com`、`ghproxy.net`、`github.moeyy.xyz`）

- 用途：下载 GitHub 资源失败时按顺序重试的第三方公共加速前缀。本项目不对这些服务的可用性、内容与隐私策略负责。

## 五、再分发注意

- 本仓库的代码可以按 MIT 自由使用。
- 但如果你把自己**注入好 Chrome++ 的 Edge 目录**打包分发（里面含注入用的 `lz32.dll`、`setdll-x64.exe`），这个组合受 **GPL-3.0** 约束：需要一并提供 Chrome++ 的对应源码，并保留其版权声明。Edge 本体也不允许随意再分发，请只用自己的机器。