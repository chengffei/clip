<p align="center">
  <a href="README.md">English</a> · <a href="README.zh-CN.md">简体中文</a> · <b>繁體中文</b> · <a href="README.ja.md">日本語</a>
</p>

<p align="center">
  <img src="docs/images/icon.png" width="112" alt="Clip">
</p>

<h1 align="center">Clip</h1>

<p align="center">
  <b>按兩下 ⌘，截圖就到手。</b><br>
  免費開源的 Mac 截圖、錄影與文字辨識工具。<br>
  全程在你的 Mac 上完成，不登入，不上傳。
</p>

<p align="center">
  <a href="https://github.com/chengffei/clip/releases/latest"><img src="https://img.shields.io/github/v/release/chengffei/clip?label=release&color=007aff" alt="最新版本"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-1d1d1f" alt="macOS 14 或以上版本">
  <img src="https://img.shields.io/badge/Apple%20silicon%20%2B%20Intel-universal-1d1d1f" alt="通用二進位檔">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-1d1d1f" alt="GPL-3.0"></a>
</p>

<p align="center">
  <a href="https://github.com/chengffei/clip/releases/latest/download/Clip-0.12.0.dmg"><b>下載</b></a> ·
  <a href="https://chengffei.github.io/clip/zh/">官網與線上示範</a> ·
  <a href="#從原始碼建置">從原始碼建置</a>
</p>

<p align="center">
  <img src="docs/images/hero.png" width="760" alt="Clip 截圖介面：一個選取範圍和一條工具列">
</p>

## 讓 AI 看你的螢幕

Clip 內建 MCP 服務。Claude Code 等 AI 用戶端可以直接看到你看到的東西，不用再截圖、儲存、拖進對話框。

- **「看我剛截的圖」** 照常按兩下 ⌘ 截圖、標註，AI 拿到的就是這張，連你畫的箭頭一起。
- **「我框給你看」** AI 需要細看時，跳出 Clip 的截圖浮層，由你框選。不用猜座標，也不會多截到隱私內容。
- **「哪裡不對，圈出來」** AI 在截圖上畫框、箭頭和文字，釘在你的螢幕上。
- **「讀一下這個視窗」** 讀出按鈕、輸入框和文字的位置，比辨識截圖更準，也更省對話額度。

兩步接上：開啟「設定 › 通用 › 允許 AI 用戶端呼叫（MCP）」，再執行

```sh
claude mcp add clip -- /Applications/Clip.app/Contents/MacOS/Clip mcp
```

其他用戶端使用「複製 MCP 設定」得到的 JSON。工具：`get_latest_capture` 與 `list_recent_captures`（最近 10 張，也以 `clip://captures/` 資源提供）、`capture_interactive`（`mode: "scrolling"` 時請你截長圖）、`capture` 與 `capture_frames`（螢幕、視窗、範圍或上次選取範圍）、`list_targets`、`recognize_text`（可附每行位置）、`read_window_ui`（需單獨開關）、`show_to_user`。圖片預設以 JPEG 回傳，可用 `format`、`max_side`、`include_image` 在清晰度和額度之間取捨。

除了把標註圖釘給你，所有工具都唯讀，不能點按或輸入。截圖和辨識都在本機完成，開關預設關閉，只有你的帳號能連線，密碼框永遠不讀。

## 特色

- **從 ⌘⌘ 開始。** 第一下 ⌘ 放開時就開始截圖，第二下按下，定格的畫面已經準備好。再按兩下 ⌘，截圖就進了剪貼簿。
- **框得準。** 指標移到視窗上，沿邊緣描出來，精確到像素，哪部顯示器都一樣。拖曳邊緣時有放大鏡，方向鍵逐點微調，按 L 套用上次的選取範圍。
- **講得清。** 箭頭、方框、步驟編號、文字和馬賽克。拷貝之前每一筆都能再改，每個工具都有單鍵快速鍵。
- **截得長。** 長網頁、長聊天紀錄按自己的節奏往下捲，Clip 邊捲邊拼接，置頂的標題列只出現一次。
- **認得出。** Apple Vision 先讀，讀不出來再由內建模型試一次。兩個引擎都在本機執行。
- **釘得住。** 把截圖或剪貼簿裡的圖釘在所有視窗上方。調成半透明再開啟滑鼠穿透，就能蓋在頁面上對照設計稿。
- **錄得明白。** 把選取範圍錄成 MP4，或錄成能在聊天裡直接播放的 GIF，停止後檔案已拷貝。「顯示按鍵與點按」會把快速鍵和點按畫進影片。
- **AI 看得見。** Claude Code 等 MCP 用戶端可以透過 Clip 截圖、列出視窗、辨識文字。唯讀，在本機，預設關閉。
- **為 Mac 而做。** 原生 AppKit，約 15 MB，Apple 晶片和 Intel 通用。常用工具放在工具列，其餘的收進「更多」。

每個功能都能先在瀏覽器裡試：[官網](https://chengffei.github.io/clip/zh/#features)為每個功能準備了可以動手的示範。

## 隱私

截圖裡什麼都可能有：私訊、銀行餘額、還沒寄出的郵件。所以 Clip 把每一張都留在你的 Mac 上。

- **不登入，不上傳，不統計。** 截圖只去剪貼簿，或你選的資料夾。
- **只在檢查更新時連網。** 你按「檢查更新」，Clip 才會連到 GitHub 和 jsDelivr 查看最新版本，其餘內容都不會離開你的 Mac。
- **AI 介面預設關閉。** MCP 走只有你的帳號能開啟的本機通道，而且要你在設定裡開啟才生效。

## 安裝

1. 下載 [Clip-0.12.0.dmg](https://github.com/chengffei/clip/releases/latest/download/Clip-0.12.0.dmg)，把 Clip 拖進「應用程式」。
2. Clip 已簽署但未經 Apple 公證，首次開啟會被 macOS 擋下。先開啟一次並關閉提示，再到「系統設定 › 隱私權與安全性」按「強制打開」。也可以在「終端機」裡執行一次：

   ```sh
   xattr -dr com.apple.quarantine /Applications/Clip.app
   ```
3. Clip 會要求兩項權限，都要允許：「輔助使用」用於連按 ⌘ 觸發，「螢幕錄製」用於截圖和錄影。

也可以用 Homebrew 安裝：`brew tap chengffei/tap && brew trust chengffei/tap && brew install --cask clip`，裝好後照第 2 步放行。

需要 macOS 14 或以上版本。介面支援繁體中文、簡體中文、英文、日文、韓文、德文、法文和西班牙文。

## 開始使用

1. **按兩下 ⌘。** 螢幕定格。拖出一個範圍，或點一下視窗。
2. **需要就標註。** 在工具列選工具，或直接按它的單鍵。
3. **完成。** 再按兩下 ⌘ 拷貝；也可以在工具列裡儲存、釘選、錄影、長截圖或拷貝圖中文字。

<details>
<summary><b>快速鍵</b></summary>

| 動作 | 預設 |
|---|---|
| 範圍截圖 | 連按兩下 ⌘ |
| 拷貝到剪貼簿 | 再連按兩下 ⌘ |
| 套用上次選取範圍 | L |
| 切換截圖比例 | R |
| 微調選取範圍 | 方向鍵，⇧ 一次 10 點 |
| 釘選不透明度 | 1–9，0 回到 100% |
| 錄影、OCR、拷貝圖中文字、釘選、釘選剪貼簿圖片、全螢幕、取色 | 在「設定 › 快捷鍵」中設定 |

編輯器裡的工具都有單鍵快速鍵，例如 R 是矩形，A 是箭頭，T 是文字。滑鼠停在工具上就能看到。

</details>

## 比較

Shottr 小巧，但不能錄影。CleanShot X 功能最全，售價 35 美元。PixPin 免費、功能多，但閉源，安裝包 127 MB。Clip 免費、開源，平時也不連網。完整比較見[官網](https://chengffei.github.io/clip/zh/#compare)。

## 從原始碼建置

需要 Xcode 26 或以上版本。只裝 Command Line Tools 無法編譯權限面板用到的 SwiftUI 巨集。

```sh
bash scripts/rebuild-and-open.sh   # 編譯、簽署、裝到 /Applications 並啟動
bash scripts/make-release.sh       # 通用發行版 → dist/Clip-<版本>.dmg 和 .zip
swift test                         # 230 多個測試；設定 CLIP_SNAPSHOT_DIR=資料夾 還會輸出工具列、選取範圍、設定頁截圖
```

觸發診斷記錄寫在 `~/Library/Logs/Clip/clip.log`。`Clip --diagnose` 會印出權限狀態（從 Finder 啟動時，螢幕錄製的狀態才準確）。

## 參與貢獻

- **遇到問題？** [提交 Issue](https://github.com/chengffei/clip/issues/new?labels=bug)，寫上 macOS 版本、Clip 版本和重現步驟。
- **有新想法？** 寫程式之前先[提建議](https://github.com/chengffei/clip/issues/new?labels=enhancement)，方案對齊了再動手。
- **提交程式碼？** 修 bug 的 PR 隨時歡迎。提交程式碼前需要同意[貢獻者授權協議](CLA.md)。

## 致謝

內建的文字辨識模型是 [PaddleOCR](https://github.com/PaddlePaddle/PaddleOCR) 的 PP-OCRv6 small（Apache-2.0），已轉換為 Core ML，詳見 `Resources/OCRModels/NOTICE`。

## 授權

[GPL-3.0](LICENSE)。Clip 由 capcap（MIT）分支而來，見 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

---

<sub>Made by Felix Atelier</sub>
