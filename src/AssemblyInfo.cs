using System.Reflection;

// 版本资源：编进 exe 的 Win32 版本信息。
// 1.5.2 及以前这里什么都没有，Windows 属性对话框里"文件说明/产品名称"是空的，
// 任务栏、任务管理器、快捷方式属性里就显示成一堆不成样的名字
// （用户看到的"Microsoft Edge Internal"就是这么来的）。
// 这里统一成 Microsoft Edge，跟浏览器本体（App\msedge.exe 的 FileDescription）一致。

[assembly: AssemblyTitle("Microsoft Edge")]
[assembly: AssemblyDescription("Microsoft Edge")]
[assembly: AssemblyProduct("Microsoft Edge")]
[assembly: AssemblyCompany("Portable Edge Tool")]
[assembly: AssemblyCopyright("Portable Edge Tool, MIT License. Microsoft Edge is a trademark of Microsoft Corporation.")]
[assembly: AssemblyVersion("1.7.0.0")]
[assembly: AssemblyFileVersion("1.7.0.0")]
[assembly: AssemblyInformationalVersion("1.7.0")]