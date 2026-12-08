# pasteNick

pasteNick 是一款原生 macOS 菜单栏剪贴板工具。它自动记录复制历史，支持文字、富文本、链接、图片、文件、颜色和 PDF。可以搜索内容或来源应用，把常用条目收藏起来，也可以用键盘快速取用。

**[下载最新版（通用 ZIP）](https://github.com/fanchaot/pasteNick/releases/latest/download/pasteNick-macOS-universal.zip)** · [查看所有版本](https://github.com/fanchaot/pasteNick/releases)

支持 **macOS 14 及以上**，适用于 Apple 芯片和 Intel Mac。

## 安装

1. 下载 ZIP 并解压，把 `pasteNick.app` 拖到「应用程序」文件夹。
2. 双击打开。点击菜单栏的叠方块图标，或按 **⇧⌘V**，打开剪贴板历史。
3. 复制一段文字试试。若 macOS 询问是否允许 pasteNick 读取从其他应用复制的内容，允许后再复制一次。

当前发布包尚未经过 Apple 公证。首次打开若被 macOS 拦截，先尝试打开一次，再到「系统设置 → 隐私与安全性」选择「仍要打开」。[Apple 官方说明](https://support.apple.com/zh-cn/102445)

## 常用操作

| 操作 | 用法 |
| --- | --- |
| 打开或关闭面板 | **⇧⌘V**，也可以点击菜单栏图标 |
| 搜索 | 打开面板后直接输入正文或来源应用名 |
| 取用条目 | 点击条目，或用 **↑ / ↓** 选择后按 **Return**。**⌘1–⌘9** 取用前九项，**⌘0** 取用第十项 |
| 预览 | 先用方向键选择条目，再按 **空格**。按 **Esc** 返回 |
| 收藏和删除 | 使用条目右侧的星标和垃圾桶 |
| 拖动和暂停 | 拖动面板标题可调整位置。点右上角的「暂停记录」可暂停收录 |

取用条目会把内容放回系统剪贴板，可以按 **⌘V** 粘贴。想在选择后直接粘贴到原输入位置，可以在「设置 → 通用」启用直接粘贴，并授予「辅助功能」权限。图片和文件的粘贴效果取决于目标应用支持的格式。

## 设置与本地数据

- **通用**可设置直接粘贴和自动清理。自动清理默认关闭，可设为 7、30 或 90 天。
- **外观**有 13 种主题色，默认「青翠」。**快捷键**可更换全局唤出组合。
- **历史数据库**支持按内容或类型查找、预览原文和按日期清理普通历史。
- 普通历史最多保留 500 条，收藏单独保留。重复复制会把原条目移到顶部。
- 历史存在本机的 `~/Library/Application Support/pasteNick/history.sqlite`，剪贴板附件放在同目录的 `Payloads`。文件条目保存原文件引用，移动或删除源文件会影响再次取用。
- 从旧版升级时，应用会自动导入旧历史，并将迁移备份存入同目录的 `MigrationBackup`。

## 从源码构建

在 Mac 上安装 Xcode 或 Swift 工具链，然后运行：

```bash
git clone https://github.com/fanchaot/pasteNick.git
cd pasteNick
swift test
./scripts/build-app.sh
open dist/pasteNick.app
```

项目使用 SwiftPM、SwiftUI 和 AppKit。构建脚本默认生成适用于本机架构的应用。可用 `PASTENICK_SIGN_IDENTITY` 或本地 `.pastenick-signing-identity` 文件指定签名身份。未指定时使用临时签名，重建后可能需要重新授予辅助功能权限。

## 许可证

[MIT](LICENSE)
