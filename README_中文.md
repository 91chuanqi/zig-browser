# Zig Browser（Windows x64）

这是 Zig + Win32 + WebView2 浏览器原型工程。品牌为 Zig Browser，首页为深灰主题，原生窗口包含地址栏和可折叠侧栏。

## 不想在自己电脑安装编译环境？使用云端构建

本项目提供 GitHub Actions 云端 Windows 构建流程。编译在 GitHub 的 Windows 虚拟机完成，你的电脑不需要安装 Zig、Python 或 Visual Studio。

1. 登录 GitHub，创建一个空仓库（例如 `zig-browser`）。
2. 将本目录中的全部文件上传到仓库根目录（包括隐藏的 `.github` 文件夹）。
3. 打开仓库的 **Actions** 页面；如果出现提示，点击启用 Actions。
4. 在左侧选择 **Build Zig Browser for Windows**，点击 **Run workflow**，再点绿色的 **Run workflow**。
5. 等待任务完成。进入成功的运行记录，在页面底部 **Artifacts** 区域下载 `ZigBrowser-Windows-x64`。
6. 解压下载的 ZIP，双击 `ZigBrowser.exe`。

如果 Actions 失败，打开失败步骤并把红色错误内容发回来；这会给出真实编译错误，不需要你本机配置环境。

## 本机编译（备用）

Windows 10/11 x64 安装 Python 3 后，运行 `get-webview2.bat`，再运行 `build.bat`。产物为 `out\\ZigBrowser.exe`。

## 运行依赖

交付包包含 `components\\WebView2Loader.dll`。它不是完整浏览器运行时；电脑还需要 Microsoft Edge WebView2 Evergreen Runtime：
https://go.microsoft.com/fwlink/p/?LinkId=2124703

## 当前功能边界

- 已有：WebView2 网页显示、地址栏导航/搜索、深灰首页、原生深色窗口、可折叠侧栏。
- 侧栏中的书签/历史/下载/设置仍是界面原型，不是完整数据功能。
- 多标签页管理尚未实现。
- 本工程目前尚未有成功的 Windows 云端构建记录；只有 GitHub Actions 成功后，Artifacts 中的 ZIP 才是实际编译产物。
