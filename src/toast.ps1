param(
    [string]$Aumid = 'WNoah.PortableEdge',
    [string]$Exe = '',
    [string]$AppName = 'Microsoft Edge',
    [string]$Title = 'Microsoft Edge 有新版本',
    [string]$Latest = '',
    [string]$Installed = '',
    [string]$Protocol = 'portableedge'
)

# 发一条真正的 Windows 通知（跟 Edge 自己弹的那个一样的外观），
# 里面带「立即更新 / 跳过这个版本 / 下次再说」三个按钮。
#
# 未打包的桌面程序要发通知，得满足两件事：
#   1. 开始菜单里有一个带 AppUserModelID 的快捷方式，通知才知道自己是谁发的；
#   2. 按钮点了以后要有人接。这里用协议激活（protocol activation），
#      不用注册 COM 激活器，按钮直接调起 PortableEdge.exe --toast "<uri>"。
$ErrorActionPreference = 'Stop'

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public static class LnkAumid
{
    [StructLayout(LayoutKind.Sequential, Pack = 4)]
    public struct PROPERTYKEY { public Guid fmtid; public int pid; }

    [StructLayout(LayoutKind.Explicit)]
    public struct PROPVARIANT
    {
        [FieldOffset(0)] public short vt;
        [FieldOffset(8)] public IntPtr p;
    }

    [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IPropertyStore
    {
        void GetCount(out uint c);
        void GetAt(uint i, out PROPERTYKEY k);
        void GetValue(ref PROPERTYKEY k, out PROPVARIANT v);
        void SetValue(ref PROPERTYKEY k, ref PROPVARIANT v);
        void Commit();
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
    static extern void SHGetPropertyStoreFromParsingName(string path, IntPtr bag, int flags, ref Guid riid, out IPropertyStore store);

    static PROPERTYKEY Key()
    {
        PROPERTYKEY k = new PROPERTYKEY();
        k.fmtid = new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3");
        k.pid = 5;
        return k;
    }

    static IPropertyStore Open(string path)
    {
        Guid iid = typeof(IPropertyStore).GUID;
        IPropertyStore st;
        SHGetPropertyStoreFromParsingName(path, IntPtr.Zero, 2, ref iid, out st);
        return st;
    }

    public static void Set(string path, string aumid)
    {
        IPropertyStore st = Open(path);
        try
        {
            PROPERTYKEY k = Key();
            PROPVARIANT v = new PROPVARIANT();
            v.vt = 31;
            v.p = Marshal.StringToCoTaskMemUni(aumid);
            st.SetValue(ref k, ref v);
            st.Commit();
        }
        finally { Marshal.FinalReleaseComObject(st); }
    }

    public static string Get(string path)
    {
        IPropertyStore st = Open(path);
        try
        {
            PROPERTYKEY k = Key();
            PROPVARIANT v;
            st.GetValue(ref k, out v);
            if (v.vt == 31 && v.p != IntPtr.Zero) return Marshal.PtrToStringUni(v.p);
            return "";
        }
        finally { Marshal.FinalReleaseComObject(st); }
    }
}
'@

try {
    if (-not $Exe -or -not (Test-Path -LiteralPath $Exe)) { throw "exe 路径不对：$Exe" }

    # 开始菜单里那个带 AUMID 的快捷方式，缺了通知发不出去
    $programs = [Environment]::GetFolderPath('Programs')
    $lnk = Join-Path $programs ($AppName + '.lnk')
    $need = $true
    if (Test-Path -LiteralPath $lnk) {
        try { if ([LnkAumid]::Get($lnk) -eq $Aumid) { $need = $false } } catch { }
    }
    if ($need) {
        $wsh = New-Object -ComObject WScript.Shell
        $sc = $wsh.CreateShortcut($lnk)
        $sc.TargetPath = $Exe
        $sc.Arguments = ''
        $sc.WorkingDirectory = Split-Path -Parent $Exe
        $sc.IconLocation = $Exe + ',0'
        $sc.Description = $AppName
        $sc.Save()
        [LnkAumid]::Set($lnk, $Aumid)
    }

    $head = [System.Security.SecurityElement]::Escape($Title)
    $l2 = [System.Security.SecurityElement]::Escape("最新版本 $Latest    当前版本 $Installed")
    $l3 = [System.Security.SecurityElement]::Escape('点「立即更新」会自动下载并替换，Data 与 chrome++.ini 设置都保留')

    $xmlText = @"
<toast activationType="protocol" launch="${Protocol}:update?action=open">
  <visual>
    <binding template="ToastGeneric">
      <text>$head</text>
      <text>$l2</text>
      <text>$l3</text>
    </binding>
  </visual>
  <actions>
    <action content="立即更新" activationType="protocol" arguments="${Protocol}:update?action=yes"/>
    <action content="跳过这个版本" activationType="protocol" arguments="${Protocol}:update?action=no"/>
    <action content="下次再说" activationType="protocol" arguments="${Protocol}:update?action=later"/>
  </actions>
</toast>
"@

    [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] > $null
    [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom, ContentType = WindowsRuntime] > $null

    $doc = New-Object Windows.Data.Xml.Dom.XmlDocument
    $doc.LoadXml($xmlText)
    $toast = New-Object Windows.UI.Notifications.ToastNotification $doc
    $toast.Tag = 'edge-update'
    $toast.Group = 'portableedge'

    $notifier = [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($Aumid)
    # 0 = 已启用；1 应用被关、2 用户全关、3 组策略、4 清单禁用（PS 里拿不到枚举名，只能比数值）
    $setting = 0
    try { $setting = [int]$notifier.Setting } catch { }
    if ($setting -ne 0) {
        Write-Output "disabled:$setting"
        exit 2
    }
    $notifier.Show($toast)
    Write-Output 'shown'
    exit 0
}
catch {
    Write-Output ("failed:" + $_.Exception.Message)
    exit 1
}
