# XiaoQiang Passcode Tool · macOS 版源码

官方原版中枢 · 取码页一键刷入工具的 macOS 原生版（Swift + AppKit），与 Windows 版（C# WinForms）功能逐步骤一致。

## 目录

```
macos/
├── swift/main.swift     主程序（界面 + SSH/SCP + 扫描与部署逻辑）
├── assets/page.html     内嵌取码页素材（与 Windows 版逐字节一致）
├── assets/AppIcon.icns  应用图标
└── build_macos.sh       一键打包脚本（.app + .dmg，ad-hoc 签名）
```

## 编译打包

前置条件：macOS 上装有 Xcode Command Line Tools（自带 `swiftc`、`codesign`、`hdiutil`），目标架构 arm64。

```
./build_macos.sh
```

脚本流程：

1. `swiftc -O -target arm64-apple-macosx12.0 -framework Cocoa` 编译 `swift/main.swift`
2. 组装 `dist/XiaoQiangPasscodeTool.app`（Info.plist + AppIcon.icns + page.html）
3. `xattr -cr` + `codesign --force --deep --sign -` ad-hoc 签名
4. `hdiutil create -format UDZO` 生成含 Applications 快捷方式的 dmg，并 `hdiutil verify`

调试入口：`--selftest`（校验内嵌素材）、`--snapshot <png> --dump`（渲染界面帧与控件树）。

## 功能（与 Windows 版逐步骤一致）

- **扫描局域网**：并发探测网关网段 1–254 与 192.168.31.1 的 TCP 8086（900 ms 超时），再只读 GET 首页，响应含「米家自动化极客版」或 `x-mijia-geek-version` 头判定为中枢设备；顺带探测 8087 标注取码页是否已部署。扫描不会使旧登录码作废。
- **一键刷入**六步：SSH 登录测试 → 依赖与中枢容器检查 → 上传 `97-cg8087.conf` / `index.html` / `cgi-bin/code` → 安装 nginx 配置并 `nginx -t && reload`（校验失败自动撤销）→ 可选重启自愈（`/data/auto_run` 或 crontab）→ curl 本机取码接口验证并回显登录码。
- **辅助按钮**：仅验证取码（只调一次取码接口，不改动文件）、打开取码页（浏览器打开 `http://IP:8087/`）、卸载（移除 nginx 配置与自愈任务，`/data` 文件保留，可随时重刷）。

## 依赖与安全

- 仅需系统自带 OpenSSH 客户端（`/usr/bin/ssh`、`/usr/bin/scp`），启动时自检并在日志提示。
- 密码经 `SSH_ASKPASS` 临时脚本（0700）传递，用后即删，不落盘、不出现在命令行参数里。
- 取码页与 nginx 配置、取码脚本内容与 Windows 版一致；临时文件统一 LF + UTF-8 无 BOM。
- 路由器多为 dropbear（无 sftp-server），scp 走 `-O` 传统协议，老版本 OpenSSH 不支持时自动去掉重试。

## 首次打开

ad-hoc 签名未公证，被 Gatekeeper 拦时：右键图标 → 打开，或

```
xattr -dr com.apple.quarantine XiaoQiangPasscodeTool.app
```

## 与 Windows 版的差异

Windows 版依赖系统 OpenSSH 客户端的可选功能安装；macOS 版用系统内置 OpenSSH，无需额外安装。其余（扫描逻辑、六步刷入、自愈、取码页与 nginx 配置、安全说明）完全一致。
