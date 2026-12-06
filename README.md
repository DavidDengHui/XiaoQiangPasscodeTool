# XiaoQiang Passcode Tool

官方原版中枢 · 取码页一键刷入工具 v2.0。

不依赖米家手机 App，在浏览器里随时获取中枢网关极客版（8086 端口）的 6 位登录码。本工具把手工部署取码页的流程打包成一个桌面小程序，局域网内点选设备、填密码即可一键完成。

## 功能

- **自动扫描**：并发探测本网段开放 8086 端口的设备，读取极客页首页确认是否中枢，并标注取码页是否已部署。扫描只抓首页，不调用取码接口，**不会作废旧登录码**。
- **手动指定**：IP（支持域名）、SSH 端口、root 密码均可手填；扫描结果点选自动回填。
- **一键刷入**：六步自动完成 —— SSH 测试 → 依赖 / 容器检查 → 上传取码页 → nginx 安装（配置校验失败自动回滚）→ 可选重启自愈 → 取码验证。
- **辅助按钮**：仅验证取码（不改动任何文件，只调一次取码接口）、打开取码页、卸载（移除 nginx 配置与自愈任务，`/data` 文件保留，可随时重刷）。
- **安全传递密码**：密码经环境变量传给 SSH_ASKPASS 临时批处理，用后即删，不落盘、不出现在命令行；不修改路由器 root 密码，不改既有服务配置。

## 适用设备

- **仅适用**：自带官方中枢且已在米家中启用的路由器（如 BE3600 家庭套装版 / RN04，真机验证）。
- 自建移植版离线中枢（如 RD15 上的离线中枢）通常已随部署包自带取码页，一般无需刷入；工具同样能识别它们，便于快速定位设备。
- 依赖路由器自带的 `fcgi-cgi` / `spawn-fcgi` / nginx / 中枢容器；缺失时会明确提示并停止，不强行改动系统。

## 下载成品

见 [Releases](../../releases)：提供 Windows 与 macOS（Apple Silicon）两个平台的成品包，解压即用，无需安装。

## 从源码编译（Windows）

前置条件：

- .NET Framework 4.x（系统自带 `csc.exe`，无需另装开发环境）
- 系统 OpenSSH 客户端（设置 → 应用 → 可选功能）

进入 `windows/` 目录，双击 `build.bat` 即可，产出 `XiaoQiangPasscodeTool.exe`。

> 程序未做代码签名，首次运行 SmartScreen 提示时选「更多信息 → 仍要运行」。

## 从源码编译（macOS）

前置条件：macOS + Xcode Command Line Tools（自带 `swiftc`），目标 arm64。

进入 `macos/` 目录执行：

```
./build_macos.sh
```

脚本完成 `swiftc` 编译、组装 `.app`、ad-hoc 签名并打包 dmg；详见 `macos/README.md`。

> macOS 为 ad-hoc 签名未公证，被 Gatekeeper 拦时右键图标 → 打开即可。

## 目录结构

```
XiaoQiangPasscodeTool/
├── README.md                  本说明
├── windows/                   Windows 版源码与素材（C# WinForms，单文件）
│   ├── Program.cs            主程序（界面 + SSH/SCP + 部署逻辑）
│   ├── page.html             内嵌取码页素材（深浅色跟随系统、手机自适应）
│   ├── app.ico                程序图标
│   ├── app.manifest           程序清单
│   ├── build.bat             一键编译脚本（系统 csc.exe）
│   └── icon-preview.png       图标预览
└── macos/                     macOS 版源码与素材（Swift + AppKit）
    ├── swift/main.swift      主程序（界面 + SSH/SCP + 扫描与部署逻辑）
    ├── assets/page.html      内嵌取码页素材（与 Windows 版逐字节一致）
    ├── assets/AppIcon.icns    应用图标
    ├── build_macos.sh         一键打包脚本（.app + .dmg）
    └── README.md             macOS 版说明
```

两个平台的成品包见 [Releases](../../releases)；源码均在本仓库对应平台目录下。

## 使用步骤

1. 电脑与路由器处于同一网络，路由器已开启 SSH。
2. 运行程序：点「扫描局域网」，约 10–20 秒列出中枢设备，点选自动填入 IP；也可直接手填 IP / 域名。
3. 填写 SSH 端口（默认 22）与 root 密码，按需勾选「重启自愈（推荐）」。
4. 点「一键刷入」，等待日志跑完。
5. 浏览器打开 `http://<设备IP>:8087/` 取码 → `http://<设备IP>:8086/` 登录极客版。

## 安全说明

- 取码页是极客页的钥匙，建议仅在局域网内使用；不要随意把 8087 / 8086 端口暴露到公网。
- 每次取码都会生成新码、旧码立即作废，属官方机制；取到后尽快使用。
- 本工具仅用于你自己拥有的设备。
