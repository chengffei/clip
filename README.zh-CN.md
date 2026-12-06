<p align="center">
  <a href="README.md">English</a> · <b>简体中文</b> · <a href="README.zh-TW.md">繁體中文</a> · <a href="README.ja.md">日本語</a>
</p>

<p align="center">
  <img src="docs/images/icon.png" width="112" alt="Clip">
</p>

<h1 align="center">Clip</h1>

<p align="center">
  <b>按两下 ⌘，截图就到手。</b><br>
  免费开源的 Mac 截图、录屏与文字识别工具。<br>
  全程在你的 Mac 上完成，不登录，不上传。
</p>

<p align="center">
  <a href="https://github.com/chengffei/clip/releases/latest"><img src="https://img.shields.io/github/v/release/chengffei/clip?label=release&color=007aff" alt="最新版本"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-1d1d1f" alt="macOS 14 或更高版本">
  <img src="https://img.shields.io/badge/Apple%20silicon%20%2B%20Intel-universal-1d1d1f" alt="通用二进制">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-1d1d1f" alt="GPL-3.0"></a>
</p>

<p align="center">
  <a href="https://github.com/chengffei/clip/releases/latest/download/Clip-0.12.1.dmg"><b>下载</b></a> ·
  <a href="https://chengffei.github.io/clip/zh/">官网与在线演示</a> ·
  <a href="#从源码构建">从源码构建</a>
</p>

<p align="center">
  <img src="docs/images/hero.png" width="760" alt="Clip 截图界面：一个选区和一条工具栏">
</p>

## 让 AI 看你的屏幕

Clip 内置 MCP 服务。Claude Code 等 AI 客户端可以直接看到你看到的东西，不用再截图、保存、拖进对话框。

- **「看我刚截的图」** 照常按两下 ⌘ 截图、标注，AI 拿到的就是这张，连你画的箭头一起。
- **「我框给你看」** AI 需要细看时，弹出 Clip 的截图浮层，由你框选。不用猜坐标，也不会多截到隐私内容。
- **「哪里不对，圈出来」** AI 在截图上画框、箭头和文字，钉在你的屏幕上。
- **「读一下这个窗口」** 读出按钮、输入框和文字的位置，比识别截图更准，也更省对话额度。

两步接上：打开「设置 › 通用 › 允许 AI 客户端调用（MCP）」，再运行

```sh
claude mcp add clip -- /Applications/Clip.app/Contents/MacOS/Clip mcp
```

其他客户端用「复制 MCP 配置」得到的 JSON。工具：`get_latest_capture` 与 `list_recent_captures`（最近 10 张，也以 `clip://captures/` 资源提供）、`capture_interactive`（`mode: "scrolling"` 时请你截长图）、`capture` 与 `capture_frames`（屏幕、窗口、区域或上次选区）、`list_targets`、`recognize_text`（可带每行位置）、`read_window_ui`（需单独开关）、`show_to_user`。图片默认以 JPEG 返回，可用 `format`、`max_side`、`include_image` 在清晰度和额度之间取舍。

除了把标注图钉给你，所有工具都只读，不能点击或输入。截图和识别都在本机完成，开关默认关闭，只有你的账户能连接，密码框永远不读。

## 特性

- **从 ⌘⌘ 开始。** 第一下 ⌘ 抬起时就开始截屏，第二下落下，定格的画面已经准备好。再按两下 ⌘，截图就进了剪贴板。
- **框得准。** 指针移到窗口上，沿边缘描出来，精确到像素，哪块屏幕都一样。拖边时有放大镜，方向键逐点微调，按 L 套用上次的选区。
- **讲得清。** 箭头、方框、步骤序号、文字和马赛克。复制之前每一笔都能再改，每个工具都有单键快捷键。
- **截得长。** 长网页、长聊天记录按自己的节奏往下滚，Clip 边滚边拼，吸顶的标题栏只出现一次。
- **认得出。** Apple Vision 先读，读不出来再由内置模型试一次。两个引擎都在本机运行。
- **钉得住。** 把截图或剪贴板里的图钉在所有窗口上方。调成半透明再开鼠标穿透，就能盖在页面上对照设计稿。
- **录得明白。** 把选区录成 MP4，或录成在聊天里直接播放的 GIF，停止后文件已复制。「显示按键与点击」会把快捷键和点击画进视频。
- **AI 看得见。** Claude Code 等 MCP 客户端可以通过 Clip 截屏、列出窗口、识别文字。只读，在本机，默认关闭。
- **为 Mac 而做。** 原生 AppKit，约 15 MB，Apple 芯片和 Intel 通用。常用工具放在工具栏，其余的收进「更多」。

每个功能都能先在浏览器里试：[官网](https://chengffei.github.io/clip/zh/#features)为每个功能准备了可以动手的演示。

## 隐私

截图里什么都可能有：私信、银行余额、还没发出去的邮件。所以 Clip 把每一张都留在你的 Mac 上。

- **不登录，不上传，不统计。** 截图只去剪贴板，或你选的文件夹。
- **只在检查更新时联网。** 你点「检查更新」，Clip 才会访问 GitHub 和 jsDelivr 查看最新版本，其余内容都不会离开你的 Mac。
- **AI 接口默认关闭。** MCP 走只有你的账户能打开的本机通道，而且要你在设置里打开才生效。

## 安装

1. 下载 [Clip-0.12.1.dmg](https://github.com/chengffei/clip/releases/latest/download/Clip-0.12.1.dmg)，把 Clip 拖进「应用程序」。
2. Clip 已签名但未经 Apple 公证，首次打开会被 macOS 拦下。先打开一次并关掉提示，再到「系统设置 › 隐私与安全性」点「仍要打开」。也可以在「终端」里运行一次：

   ```sh
   xattr -dr com.apple.quarantine /Applications/Clip.app
   ```
3. Clip 会申请两项权限，都要允许：「辅助功能」用于连按 ⌘ 触发，「屏幕录制」用于截图和录屏。

也可以用 Homebrew 安装：`brew tap chengffei/tap && brew trust chengffei/tap && brew install --cask clip`，装好后照第 2 步放行。

需要 macOS 14 或更高版本。界面支持简体中文、繁体中文、英文、日文、韩文、德文、法文和西班牙文。

## 开始使用

1. **按两下 ⌘。** 屏幕定格。拖出一个区域，或点一下窗口。
2. **需要就标注。** 在工具栏选工具，或直接按它的单键。
3. **完成。** 再按两下 ⌘ 复制；也可以在工具栏里保存、钉图、录屏、长截图或复制图中文字。

<details>
<summary><b>快捷键</b></summary>

| 操作 | 默认 |
|---|---|
| 区域截图 | 连按两下 ⌘ |
| 复制到剪贴板 | 再连按两下 ⌘ |
| 套用上次选区 | L |
| 切换截图比例 | R |
| 微调选区 | 方向键，⇧ 一次 10 点 |
| 钉图不透明度 | 1–9，0 回到 100% |
| 录屏、OCR、复制图中文字、贴图、钉住剪贴板图片、全屏、取色 | 在「设置 › 快捷键」中设置 |

编辑器里的工具都有单键快捷键，比如 R 是矩形，A 是箭头，T 是文字。鼠标停在工具上就能看到。

</details>

## 对比

Shottr 小巧，但不能录屏。CleanShot X 功能最全，售价 35 美元。PixPin 免费、功能多，但闭源，安装包 127 MB。Clip 免费、开源，平时也不联网。完整对比见[官网](https://chengffei.github.io/clip/zh/#compare)。

## 从源码构建

需要 Xcode 26 或更高版本。只装 Command Line Tools 无法编译权限面板用到的 SwiftUI 宏。

```sh
bash scripts/rebuild-and-open.sh   # 编译、签名、装到 /Applications 并启动
bash scripts/make-release.sh       # 通用发行包 → dist/Clip-<版本>.dmg 和 .zip
swift test                         # 230 多个测试；设置 CLIP_SNAPSHOT_DIR=目录 还会输出工具栏、选区、设置页截图
```

触发诊断日志写在 `~/Library/Logs/Clip/clip.log`。`Clip --diagnose` 会打印权限状态（从 Finder 启动时，屏幕录制的状态才准确）。

## 参与贡献

- **遇到问题？** [提交 Issue](https://github.com/chengffei/clip/issues/new?labels=bug)，写上 macOS 版本、Clip 版本和复现步骤。
- **有新想法？** 写代码之前先[提建议](https://github.com/chengffei/clip/issues/new?labels=enhancement)，方案对齐了再动手。
- **提交代码？** 修 bug 的 PR 随时欢迎。提交代码前需要同意[贡献者许可协议](CLA.md)。

## 致谢

内置的文字识别模型是 [PaddleOCR](https://github.com/PaddlePaddle/PaddleOCR) 的 PP-OCRv6 small（Apache-2.0），已转换为 Core ML，详见 `Resources/OCRModels/NOTICE`。

## 许可

[GPL-3.0](LICENSE)。Clip 由 capcap（MIT）分叉而来，见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

---

<sub>Made by Felix Atelier</sub>
