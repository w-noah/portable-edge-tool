# 便携 Edge 控制台（PortableEdge）

[![build](https://github.com/w-noah/portable-edge-tool/actions/workflows/build.yml/badge.svg)](https://github.com/w-noah/portable-edge-tool/actions/workflows/build.yml)
[![release](https://img.shields.io/github/v/release/w-noah/portable-edge-tool)](https://github.com/w-noah/portable-edge-tool/releases/latest)

Windows 上的「便携版 Edge 套壳」工具：自动下载官方 Edge 安装包并解包成绿色版，注入 [Chrome++](https://github.com/Bush2021/chrome_plus) 的标签页增强，注册成系统可选的默认浏览器。整个工具只有一个 exe。

界面参考 [MyChrome](https://github.com/drsamonline/MyChrome) 的布局，功能上补了 Chrome++ 在 Edge 上缺失的部分。

入口结构也照它的做法：系统里所有入口都指向本 exe（相当于 MyChrome 的 `MyBrowser.exe`），由它带着便携参数去拉起 `App\msedge.exe`，所以不会出现"换个地方打开就变成另一个浏览器"的情况。

## 功能

- **自动下载 / 更新 Edge**：直接走微软 Edge 更新服务的官方接口取包，支持稳定版 / 测试版 / 开发版 / 金丝雀，x64 / x86 / arm64，解包成 `App\` + `Data\` + `Cache\` 的便携结构
- **标签页增强（Chrome++）**：
  - 地址栏回车在新前台 / 新后台标签打开，或不拦截
  - 点书签在新前台 / 新后台标签打开，或不拦截
  - 当前就在新标签页时上面两项不生效，可自定义额外视为新标签页的标题
- **单一入口**：快捷方式、桌面 `.url`、`http/https` 协议关联、默认浏览器命令全部指向 `PortableEdge.exe`；它负责补上 `--user-data-dir` / `--disk-cache-dir` / `--profile-directory` 再启动 `App\msedge.exe`，并把传进来的网址原样转过去
- **任务栏名字固定**：Chrome++ 会给窗口设一个带哈希的 AppUserModelID（`ChromePlusNext.xxxx`），系统里没登记显示名时任务栏会退回 Edge 内部的品牌串（就是那个 `Microsoft Edge Internal`）。工具启动后读窗口真实 AUMID 并在 `HKCU\Software\Classes\AppUserModelId` 下登记显示名（默认 `Microsoft Edge`，可在 `portableedge.ini` 改），同时把指向 `msedge.exe` 的任务栏固定项改指向入口 exe
- **设为默认浏览器**：只写 `HKCU`，不需要管理员；卸载时点「取消注册」即可
- **更新不覆盖你的配置**：`chrome++.ini` 就地增量修改，注释、`[keymapping]` 等自定义节全部保留
- **优先使用打好的补丁 DLL**：从 [w-noah/chrome_plus](https://github.com/w-noah/chrome_plus) 的 `edge-<版本>` release 拉取，取不到才回退上游官方包

## 为什么需要 Edge 补丁

上游 Chrome++ 只匹配 Chrome 的标签栏 UI 类名（`HorizontalTabStripRegionViewOld`、`TabContainerImpl`、`Tab`），而 Edge 用的是 `EdgeTabStripRegionView`、`EdgeTabContainerImpl`、`EdgeTab`。类名对不上，标签栏那一整组功能在 Edge 上会直接失效——包括 `new_tab_disable` 的判定，结果是连地址栏回车开新标签也一起被禁掉。

补丁只改 `src/uia.cc`，把这些类名并进匹配集合，见 [w-noah/chrome_plus](https://github.com/w-noah/chrome_plus) 的 `.github/edge-patch-build.yml`：上游发版后自动打补丁、编译、发 release。

## 使用

从 [Releases](https://github.com/w-noah/portable-edge-tool/releases/latest) 下载 `PortableEdge.exe`，双击即可，不需要安装，不写注册表（除非你点「设为默认浏览器」）。本地自己构建的产物名是 `dist\便携Edge.exe`，内容一样。

首次运行会把 PowerShell 脚本释放到 **exe 同级的 `PortableEdge` 文件夹**（例如 `C:\ruanjian\edge\PortableEdge\`），之后每次启动只在内容变化时重写。那个文件夹写不进去时（例如装在 `Program Files` 下没有管理员权限）才退回 `%LOCALAPPDATA%\PortableEdgeTool`。

界面里选好安装目录（例如 `D:\Program Files\edge`）→「一键部署 / 更新」。已经装过的话它会认得现有配置，回填到界面上。

装好之后：**双击 exe 就是打开浏览器**（没装 Edge 时才退回界面）；要改设置，双击 `便携 Edge 控制台.lnk`，也就是 `PortableEdge.exe -Gui`。

### 命令行

同一个 exe 带参数就是命令行模式：

```powershell
.\PortableEdge.exe -Gui          # 打开图形界面
.\PortableEdge.exe https://example.com   # 用便携版打开（系统调默认浏览器走的就是这条）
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
src/Launcher.cs             单文件启动器：分辨"开浏览器 / 开界面 / 管理命令"，释放内嵌脚本
src/BrowserEntry.cs         浏览器入口：拼便携参数拉起 msedge.exe、登记任务栏 AUMID、整理任务栏固定项
src/core.ps1                核心：下载/解包 Edge、注入 Chrome++、改 ini、写注册表
src/EdgePortable-GUI.ps1    WinForms 界面
src/EdgePortable.ps1        命令行入口
src/UpdateCheck.cs          新版本检测：本地/云端版本比对 + 托盘气泡，藏在启动路径之外
assets/edge.ico             图标（从 msedge.exe 资源里提取）
build.ps1                   编译脚本
（运行后生成）PortableEdge\  exe 同级目录，放释放出来的 ps1、version.txt、last-root.txt、update.state、packages\
```

## 变更记录

**1.9.7**

- 跟随上游 Chrome++ 1.21.0 的注入名规则：注入项从 `version-<arch>.dll` 改成 `lz32.dll`（子进程由 System32 同名 DLL 顶替，我们这份只留在浏览器主进程）。从旧版升级时会先 `setdll /r` 卸掉旧导入，再把旧 DLL 改名留档，避免两份 Chrome++ 同时加载。
- 自建补丁包布局照上游 `setdll.7z`：`x64/lz32.dll` + `chrome++.ini` + 许可证，安装时按注入名自动找 DLL，不再只认 `version.dll`。

**1.9.6**

- 下载提速：微软 Edge 的下载主机对**单条连接**限速，实测一条连接只有 0.02~0.6 MB/s，整包（约 274 MB）单线程 70 秒只下了 16 MB。现在改成把文件按大小切成 32 段、各开一条连接并发拉取（`Range` 请求 206），下完顺序合并；本机实测整包 274 MB 用时 22.8 秒（约 12 MB/s）。分段失败会自动退回单连接，不会卡死。
- 下载完整性校验：接口返回里带 `SizeInBytes` 和 `Hashes.Sha256`，下完按 SHA256 对一遍，不符就删包报错重来，不再拿坏包去解压。

**1.9.5**

- 修「HTTPS 取包失败」：微软 CDN 返回的完整包是明文 `http://` 链接，那些下载主机多数不开 TLS，脚本原来把 `http` 改写成 `https` 去取，必然握手失败再回退。现在按接口给的链接原样下载，真下不动才反过来试 `https`。
- 下载失败时删掉半截文件，避免下次被当成「已下载」复用而装出坏包。
- 仓库加 `.gitattributes`（`*.ps1`/`*.cs` 统一 CRLF 存储），以后改动不再出现整文件换行差异。

**1.9.4**

- 修卡片内按钮描边发黑：`PeCard` 自己是透明背景，子控件按 `Parent.BackColor` 清屏会拿到 `Color.Transparent`，GDI 按黑色处理，于是按钮外围糊上一圈黑边，看着像老式方角按钮。新增 `Surface()` 逐级向上找真实底色。
- 圆角描边改成「外层填边框色 + 内层填面色」两刀画，1px 描边不再被抗锯齿摊成两行半透明。
- 自绘控件统一设 `PixelOffsetMode.Half`，直边与圆角都落在整像素上，线条不再发灰发虚。
- 次按钮 hover 时描边同步加深，悬停反馈更明确。

**1.9.3**

- 进程声明 DPI 感知（per-monitor v2），125%/175% 缩放下字体不再被系统整窗拉伸，文字变清晰。
- 布局按 `DPI/96 × 0.8`（限 1.0~1.6）等比放大：窗口更大，行高更松，12px 内边距接近原生观感。
- 缩放时临时摘掉锚点，缩放完再还原，避免卡片被锚点二次拉宽、按钮跑出卡片。
- 字体固定 9pt（物理尺寸不变），只放布局，避免大字号挤在一起。

**1.9.2**

- 卡片和按钮的 1px 描边改成半像素对齐，四个直边不再被抗锯齿吃掉一半（原来只剩四个角看得出来）。
- 进度条换成自绘的 6px 圆角细条（`PeBar`），跟随浅色/深色主题；系统 ProgressBar 在深色下是一条白杠。
- 工作态用不定进度（`Indeterminate`）走蓝色滑块，不再依赖系统 Marquee。

**1.9.1**

- 次按钮（下载 / 更新 Edge、仅更新 Chrome++）在白色卡片上的描边太淡，看过去只剩四个角，把边框加深到 `#BABABA`（深色模式 `#606060`）。

**1.9.0**

- 控制台界面换成 Windows 11 那套：窗体底色 `#F3F3F3`，各个分组从 GroupBox 的方框改成**圆角卡片**（10px 圆角、1px 细边框、白色填充，标题正常排在卡片里），所有按钮改成**圆角按钮**（主按钮 accent 蓝填充、次按钮白底细边，带悬停和按下反馈），日志收进一张独立卡片里，边框去掉。
- 跟随系统深色模式：读 `HKCU\...\Themes\Personalize\AppsUseLightTheme`，深色下换 `#202020` 底 / `#2B2B2B` 卡片 / 浅色文字，日志的四种颜色也各配一套。
- 字号、间距、控件位置一个没动，还是原来那套布局，只是外观换了。

**1.8.1**

- 通知里的按钮改成「跳过」（原文案「跳过这个版本」太长），三个按钮是**立即更新 / 跳过 / 下次再说**。
- 兜底的自绘卡片整体收小一档：404×178 → 380×164，图标 26 → 22，标题和正文各降半号，三个按钮改 30 高。

**1.8.0**

- 升级提示改回**真正的系统通知**（就是最早那版气泡的样子，Windows 自己画的卡片、自己弹、自己收进通知中心），但这次气泡里带三个按钮：**立即更新 / 跳过这个版本 / 下次再说**，直接在气泡里点，不用回头找控制台。
- 按钮点下去怎么回到程序：用协议激活，不注册 COM。`HKCU\Software\Classes\portableedge` 指向 `PortableEdge.exe --toast "<uri>"`，通知里的按钮各带一个 `action=yes|no|later`，点正文是 `action=open`（打开界面）。协议在启动时自动登记，值不对才写，不需要管理员。
- 系统通知要求"有个带 AppUserModelID 的开始菜单快捷方式"，所以首次发通知时会补一个 `开始菜单\程序\Microsoft Edge.lnk`（AUMID `WNoah.PortableEdge`），通知上显示的名字和图标就来自它。
- 通知发不出去时（系统把通知关了，`ToastNotifier.Setting` 不是 0）自动退回 1.7.1 那张自绘卡片，再不行退回普通对话框，三层兜底，不会把提示吞掉。

**1.7.1**

- 气泡照 Windows 11 通知卡片重画：圆角 12px + 细边框 + `CS_DROPSHADOW` 投影，左上 26px 图标，标题 10.5pt 粗体，两行版本号 + 一行"更新会保留 Data 与 chrome++.ini 设置"，底部三个圆角胶囊按钮（立即更新 / 跳过这个版本 / 下次再说），按钮有悬停和按下的反馈。
- 跟随系统深色模式（读 `HKCU\...\Themes\Personalize\AppsUseLightTheme`），深色下换深灰卡片和浅色文字。
- 1.7.0 那版是把矩形白框直接摞上去，边角生硬、按钮是系统默认方角，确实比原来的气泡难看，这版改掉了。

**1.7.0**

- 升级提示改成**自绘托盘气泡**：贴在任务栏右上方，图标 + "Microsoft Edge 有新版本" + 两个版本号，下面是「立即更新 / 跳过这个版本 / 下次再说」三个按钮，**直接在气泡里点**，30 秒没人理等于「下次再说」。窗口带 `WS_EX_NOACTIVATE`，弹出来不抢焦点、不进 Alt+Tab。
- 为什么不用系统气泡：`NotifyIcon.ShowBalloonTip` 在 Win10/11 会被转成 toast，**正文能显示但没有按钮**，`BalloonTipClicked` 也常常收不到，所以点了没反应。
- 为什么不用真 toast（`Windows.UI.Notifications`）：未打包的桌面程序要发带按钮的 toast，得有带 AUMID 的开始菜单快捷方式，按钮点击还要靠 COM 激活器（`INotificationActivationCallback`）或协议激活注册，注册表要写不少东西，不同 Windows 版本行为还不太一样。自己画一个几百行就够，还能保证一定画得出来。
- 语义不变：是=立即更新（打开控制台并自动开始一键部署 / 更新）、否=跳过这个版本、取消=下次再说。画不出来时退回普通 `MessageBox`，不会把提示吞掉。

**1.6.1**

- 用绝对路径调用 `powershell.exe`（`%WINDIR%\System32\WindowsPowerShell\v1.0\powershell.exe`）。以前是直接写文件名靠 PATH 找，遇到 PATH 里没有 `System32` 的启动环境（精简过的 shell、某些软件拉起来的进程）就"启动失败"，控制台和自动更新都起不来，界面上只闪一下错误框。
- 顺手把 `-Gui` 开关不再往界面脚本里转发：界面脚本 1.6.0 起有了 `param()` 块，多传一个 `-Gui` 会变成它不认识的命名参数，PowerShell 直接报参数绑定失败。

**1.6.0**

- 升级提示改成选项框（跟 MyChrome 的 `MsgBox(64+3)` 一个意思）：**是** = 立即更新，直接打开控制台并自动开始「一键部署 / 更新」；**否** = 跳过这个版本，以后不再提它（换下一个版本照常提示）；**取消** = 这次不动，下次检查到再问。
- 托盘气泡那种做法在 Win10/11 上行不通：系统把气泡换成了 toast，`BalloonTipClicked` 基本收不到，点了就是没反应——这就是之前「提示了但打不开控制台」的原因，已经整套换掉。
- 检查子进程不再用 `SW_HIDE` 启动，否则它弹出来的对话框会一开始就是隐藏的。
- 新增 `PortableEdge.exe -Gui -AutoUpdate` 开关，界面会跳过"等你点按钮"直接开始更新。

**1.5.3**

- 给入口 exe 补上 Windows 版本资源（`FileDescription` / `ProductName` = `Microsoft Edge`、文件版本 = 工具版本）。1.5.2 及以前的 exe 这三项是空的，属性对话框、任务栏悬停提示、任务管理器里就显示成一串不成样子的名字，这也是同一份 Edge 在有些地方显示 `Microsoft Edge`、有些地方显示 `Microsoft Edge Internal` 的直接原因：浏览器本体 `App\msedge.exe` 的 `FileDescription` 是 `Microsoft Edge`，空描述的入口 exe 则由系统按 AUMID 回退去猜。
- 顺带记一下试过又放弃的路子：把 `App\msedge.exe` 改名为 `PortableEdgeCore.exe` 想让"进程本体就是入口"。实测这个 Edge 版本改名后进程直接退出（独立 `--user-data-dir` 也是 0 进程、无窗口），说明它按镜像文件名做了自检，改名这条路在本版行不通，所以入口 + `App\msedge.exe` 的分层结构保持不变。

**1.5.2**

- 固定项的 AUMID 丢了会被补回来：Explorer 重启后任务栏固定项会重建，`PortableEdge.lnk` 上的 `System.AppUserModel.ID` 可能变成空值，这样它跟运行中窗口（`ChromePlusNext.<哈希>`）对不上，任务栏就会多出一个按钮。以前只要目标路径已经是入口 exe 就直接跳过，现在会读一遍固定项上的实际 AUMID，不一致才重写。

**1.5.1**

- 修掉"任务栏固定项被临时副本顶掉"的坑：以前只要当前跑的 exe 不是安装目录里的那个（比如从下载目录双击一份副本），`RetargetPinned` 会把任务栏上指向安装目录的固定项改写到这份副本的路径上，副本一删图标就点不开了。现在只有"本 exe 就在安装目录里"才会去整理固定项，目标已经是它自己的也不重复写。
- 任务栏该钉的就是入口 `PortableEdge.exe`（或安装目录里的 `启动 Edge.lnk`），钉 `App\msedge.exe` 会变成另一个按钮。

**1.5.0**

- 加了**新版本检测**（思路照 MyChrome）：本地版本读 `App\.edge-version`（没有就看 `msedge.dll` 的文件版本），云端版本问微软 Edge Update 的官方接口，两者不一致就在托盘弹气泡「Edge 有新版本 x.y.z」，点气泡直接开控制台更新。
- **不占启动时间**：浏览器照样由 exe 立刻拉起、exe 立刻退出；只有「上次检查距今超过间隔」时，才另起一个隐藏的 `-checkupdate` 子进程去查，那个进程 4 秒超时、查完写 `PortableEdge\update.state` 和 `update.log` 就退出。双击到浏览器出来这一段，唯一多出来的动作是读一次几十字节的 `update.state`。
- 间隔在 `portableedge.ini` 的 `[Update] CheckIntervalHours`（默认 24 小时；`0` = 每次启动都查；负数 = 关掉）。同一个版本只提醒一次。
- 老版本 ini 没有这个段也不影响，按默认 24 小时走。

**1.4.0**

- 脚本目录从 `%LOCALAPPDATA%\PortableEdgeTool`（藏得深，找不着也赖着 C 盘）换到 **exe 同级的 `PortableEdge` 文件夹**：`PortableEdge.exe` 旁边直接多一个 `PortableEdge\`，里面是 `core.ps1`、`EdgePortable.ps1`、`EdgePortable-GUI.ps1`、`version.txt`、`last-root.txt`、`packages\`。
- 旧目录里的 `last-root.txt`（上次装在哪个盘）会自动搬过来，升级后不用重新选安装目录；旧目录本身不再写入，可以手动删掉。
- exe 所在目录不可写时（例如装进 `Program Files`）仍旧退回 `%LOCALAPPDATA%\PortableEdgeTool`，不会因为写不进去而打不开。
- 界面里默认安装目录改成脚本目录的上一级（也就是 exe 所在目录），不再默认往工具自己身上装。

**1.3.2**

- 直接双击 exe 打开浏览器时，如果脚本目录里的脚本还是旧版本，会顺手按本 exe 的内嵌副本刷新一遍。以前只有打开界面或走命令行才会释放脚本，只点浏览器入口的用户换了新版 exe 后，脚本会一直停在旧版本。
- 刷新失败不影响启动。

**1.3.1**

- 修掉页面整片报 `STATUS_ACCESS_DENIED`（Edge 错误页「无法打开此页」）：Edge 有一条灰度策略会把渲染进程放进 **AppContainer** 沙箱，而 AppContainer 不允许加载注入进去的 Chrome++（`version-x64.dll`），渲染进程起不来，所有网页都会打不开。现在启动时统一带 `--disable-features=WinSboxNoFakeGdiInit,RendererAppContainer`：单文件入口、`启动 Edge.cmd`、快捷方式、注册表命令，以及新生成的 `chrome++.ini` 里的 `command_line` 都带上了。
- 这个故障**只在某些数据目录上出现**，跟安装无关：是否启用 AppContainer 记在 `<数据目录>\Local State` 的 `edge.mitigation_manager` 里（`renderer_app_container_compatible_count` 累积到一定次数就会打开），所以"换个别人的 Data 过来"才会踩到，旧数据、全新目录都是好的。换数据目录后如果又出现同样的错误页，就是这个开关被别的途径覆盖了，先确认进程命令行里有 `RendererAppContainer`。
- 已有配置的 `chrome++.ini` 不会被改动，用户自己的设置与注释原样保留。

**1.3.0**

- 改成 MyChrome 那种**单一入口**：`HKCU\Software\Clients\StartMenuInternet\PortableEdge`、`PortableEdgeURL` / `PortableEdgeHTML` 两个 ProgId、`启动 Edge.lnk`、`启动 Edge.cmd`、`msedge.exe.lnk` 全部指向 `PortableEdge.exe`，注册表里不再出现 `msedge.exe` 的路径。系统、其它程序、桌面 `.url`、快捷方式现在走的是同一条链路。
- 参数原样转发：`PortableEdge.exe <网址/文件>` 会把网址交给 `App\msedge.exe`，`--restore-last-session` 之类开关也照转。
- 双击 exe 的行为改成**打开浏览器**（只有还没装 Edge 时才打开界面）；图形界面入口改成 `-Gui`，`便携 Edge 控制台.lnk` 已带上该参数。
- 修掉任务栏/跳转列表一会儿 `Microsoft Edge`、一会儿 `Microsoft Edge Internal`：启动后读取窗口真实 AUMID（实测是 Chrome++ 设的 `ChromePlusNext.<哈希>`），在 `HKCU\Software\Classes\AppUserModelId\<AUMID>` 下登记 `DisplayName`（默认 `Microsoft Edge`，写在 `portableedge.ini` 的 `[Taskbar] DisplayName`）和 `IconUri`；并把任务栏上指向安装目录内 `msedge.exe` 的固定项改指向入口 exe、写上同一个 AUMID，窗口才会和固定项合成一个按钮。
- 部署时自动生成 `portableedge.ini`（已存在则不覆盖）。

**1.1.2**

- 所有启动入口（快捷方式、`启动 Edge.cmd`、注册表默认浏览器命令、界面里的「启动」）统一带上 `--profile-directory="Default"`，不再出现"从这个入口开是 用户配置 1、从那个入口开是 用户配置 2"、看起来像数据被重置的情况。
- 部署时会顺手给 `msedge.exe.lnk` / `edge.lnk` 这类"直接拖 exe 出来"的无参数快捷方式补上与主快捷方式相同的参数。
- 无参数快捷方式原先会绕过配置目录，被 Edge 记成另一个 profile；现在统一。

**1.1.1**

- 修掉「明明注入成功却报 `setdll 注入失败：`」的误报：setdll 的 stdout 在隐藏窗口里会整段丢失、退出码又恒为 0，现在改成直接解析 `msedge.exe` 的 PE 导入表判断结果，导入表里有 `version-x64.dll` 才算成功。
- 已注入过的不再重复注入（`setdll` 只在不含该导入时调用）。
- 真失败时先用 `msedge.exe.bak-<时间>` 还原，再报错，并提示占用/杀软两类常见原因，不会留下动过导入表的半成品。
- 界面状态栏也改看导入表，不再只信 `.chromeplus` 标记文件。
- 不带 `-Root` 且上次部署过时，自动沿用上次的安装目录（先读 `last-root.txt`，再读注册表登记的路径），不会再往 `%LOCALAPPDATA%\PortableEdgeTool` 里凭空装一份 Edge。

**1.0.0**

- 首个开源版本。

## 引用与致谢

这个工具本身不实现标签增强，也不自己写解包器，主要靠下面几个上游项目和服务，说明见 [NOTICE.md](NOTICE.md)：

- **[Bush2021/chrome_plus](https://github.com/Bush2021/chrome_plus)（GPL-3.0）** —— 标签页增强的核心 DLL。界面里 `open_url_new_tab`、`open_bookmark_new_tab`、`new_tab_disable`、`new_tab_disable_name` 四个选项的名称和语义直接沿用它的 `chrome++.ini`；工具在运行时从它的 Releases 取 `Chrome++.7z`，本仓库不转发该 DLL。
- **[shuax](https://github.com/shuax)** —— Chrome++ 的原始作者，现在由 Bush2021 接手维护。Edge 的标签栏补丁是在其源码上改 `src/uia.cc`，属于衍生作品，所以 [w-noah/chrome_plus](https://github.com/w-noah/chrome_plus) 的补丁构建产物同样是 GPL-3.0。
- **[drsamonline/MyChrome](https://github.com/drsamonline/MyChrome)（GPL-3.0）** —— 界面布局、`App/Data/Cache` 便携目录结构、以及"从官方更新服务取包再解包"的整体思路参考了它；`1.3.0` 的单一入口（一个 exe 当浏览器入口、转发参数、读窗口 AppUserModelID 再整理任务栏固定项）也是照它的 `MyBrowser.exe` 逻辑做的，用 C# 重写，没有复制其 AutoIt 代码。
- **Microsoft Detours（MIT）** —— `setdll.exe` 来自 Detours，用于把 DLL 写进 `msedge.exe` 导入表；工具从 Chrome++ 的 `setdll.7z` 资产里取。
- **7-Zip（LGPL-2.1+）** —— 解 `MSEDGE.7z` 用，优先用本机已装的 7-Zip，没有才下载 `7zr.exe`。
- **微软 Edge 更新服务** —— 取官方安装包用的是 Edge 更新程序的非公开接口，可能失效；Edge 的名称与图标归 Microsoft 所有，本项目与微软无关。

## 说明

- 只支持 Windows 10/11，PowerShell 5.1 与 7 都能跑（核心逻辑按 5.1 写，避免新语法）
- 默认浏览器那条 `UserChoice` 无法程序化设置（Windows 的保护机制），注册完之后还需要在「默认应用」里点一次
- 下载走 `github.com`，失败会自动试几个公共镜像；Edge 官方包走微软自己的 CDN
- 本项目与 Microsoft 无关，Edge 是微软的商标，这里只是把官方安装包解包成便携形式
- 许可：本项目代码 [MIT](LICENSE)；运行时下载的 Chrome++ / setdll / 7-Zip 分别受 GPL-3.0、MIT、LGPL-2.1+ 约束，详见 [NOTICE.md](NOTICE.md)
- 如需再分发注入好的 Edge 目录（含 `version-x64.dll`），该组合受 GPL-3.0 约束，请一并提供 Chrome++ 对应源码