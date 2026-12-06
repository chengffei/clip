<p align="center">
  <a href="README.md">English</a> · <a href="README.zh-CN.md">简体中文</a> · <a href="README.zh-TW.md">繁體中文</a> · <b>日本語</b>
</p>

<p align="center">
  <img src="docs/images/icon.png" width="112" alt="Clip">
</p>

<h1 align="center">Clip</h1>

<p align="center">
  <b>⌘を2回タップ。それで撮れます。</b><br>
  無料でオープンソースの、Mac用スクリーンショット・画面収録・テキスト認識ツール。<br>
  すべてMacの中で完結。アカウントもアップロードもありません。
</p>

<p align="center">
  <a href="https://github.com/chengffei/clip/releases/latest"><img src="https://img.shields.io/github/v/release/chengffei/clip?label=release&color=007aff" alt="最新リリース"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-1d1d1f" alt="macOS 14以降">
  <img src="https://img.shields.io/badge/Apple%20silicon%20%2B%20Intel-universal-1d1d1f" alt="ユニバーサル">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-1d1d1f" alt="GPL-3.0"></a>
</p>

<p align="center">
  <a href="https://github.com/chengffei/clip/releases/latest/download/Clip-0.12.1.dmg"><b>ダウンロード</b></a> ·
  <a href="https://chengffei.github.io/clip/">ウェブサイトとデモ</a> ·
  <a href="#ソースからビルド">ソースからビルド</a>
</p>

<p align="center">
  <img src="docs/images/hero.png" width="760" alt="選択範囲とツールバーを表示したClipのキャプチャ画面">
</p>

## AIに画面を見せる

ClipはMCPサーバーを内蔵しています。Claude CodeなどのAIクライアントが、あなたの見ているものをそのまま見られます。撮って、保存して、チャットにドラッグする手間はもういりません。

- **「さっき撮ったスクショを見て」** いつもどおり⌘⌘で撮って書き込むだけ。AIが受け取るのはその画像そのもの、矢印も含めて。
- **「ここを囲んで見せるね」** AIがもっと見たいとき、Clipのキャプチャ画面が開き、あなたが範囲を囲みます。座標の当て推量も、余計な個人情報の写り込みもありません。
- **「おかしいところに印をつけて」** AIがスクリーンショットに枠、矢印、メモを描き、画面にピン留めします。
- **「このウインドウを読んで」** ボタン、入力欄、テキストを位置つきで。OCRより正確で、画像よりずっと小さく済みます。

つなぐのは2ステップ。「Settings › General › Allow AI Clients (MCP)」をオンにして、次を実行します。

```sh
claude mcp add clip -- /Applications/Clip.app/Contents/MacOS/Clip mcp
```

ほかのクライアントには「Copy MCP Config」のJSONを使います。ツール：`get_latest_capture` と `list_recent_captures`（直近10枚。`clip://captures/` リソースとしても提供）、`capture_interactive`（`mode: "scrolling"` で長いスクリーンショットを依頼）、`capture` と `capture_frames`（画面、ウインドウ、範囲、前回の範囲）、`list_targets`、`recognize_text`（行ごとの位置つきも可）、`read_window_ui`（専用スイッチが必要）、`show_to_user`。画像は初期設定でJPEG。`format`、`max_side`、`include_image` で精細さとコンテキスト量を調整できます。

書き込み画像をピン留めする以外はすべて読み取り専用で、クリックも入力もしません。キャプチャと認識はMac上で完結し、スイッチは初期設定でオフ、接続できるのはあなたのユーザーだけ。パスワード欄は決して読みません。

## 特長

- **⌘⌘から始まる。** 1回目の⌘を離した瞬間にキャプチャを開始。2回目を押すころには、静止した画面が用意できています。もう一度⌘を2回押せば、クリップボードへ。
- **狙いどおりに囲める。** ウインドウにポインタを合わせると、ピクセル単位で縁取り。端をドラッグするとルーペが出て、矢印キーで1ポイントずつ微調整。Lキーで前回の範囲を呼び出せます。
- **要点が伝わる。** 矢印、四角、番号、テキスト、モザイク。コピーするまでどれも直せて、各ツールに1キーのショートカットがあります。
- **ページ全体を撮れる。** 長いページや会話を自分のペースでスクロールするだけ。Clipがつなぎ合わせ、固定ヘッダーは一度だけ。
- **Visionが読めない文字も。** まずApple Visionが読み、読めなければ内蔵モデルがもう一度。どちらもMac上で動きます。
- **参考画像をいつも手前に。** キャプチャやクリップボードの画像を全ウインドウの上にピン留め。半透明にしてクリックを素通りさせれば、デザインと重ねて見比べられます。
- **やって見せる。** 範囲をMP4で録画。チャットでそのまま再生できるGIFにも。停止するとファイルはコピー済み。「キーとクリックを表示」でショートカットとクリックを動画に描き込めます。
- **AIにも見せられる。** Claude CodeなどのMCPクライアントが、Clip経由でスクリーンショット、ウインドウ一覧、テキスト認識を使えます。読み取り専用、Mac上で完結、初期設定はオフ。
- **Macのために。** ネイティブAppKit、約15 MB。AppleシリコンとIntelに対応。よく使うツールはツールバーに、残りは「More」へ。

まずはブラウザで試せます。[ウェブサイト](https://chengffei.github.io/clip/#features)に、機能ごとに操作できるデモがあります。

## プライバシー

スクリーンショットには何でも写ります。個人的なメッセージ、銀行の残高、まだ送っていないメール。だからClipは、1枚残らずあなたのMacの中に置いておきます。

- **アカウントなし、アップロードなし、分析なし。** キャプチャはクリップボードか、選んだフォルダにだけ保存されます。
- **ネットにつなぐのはアップデート確認のときだけ。** 「Check for Updates」を押したときだけ、GitHubとjsDelivrに最新版を問い合わせます。それ以外はMacから出ていきません。
- **AIからの利用は初期設定でオフ。** MCPはあなたのユーザーだけが開けるローカルの通信路を使い、設定でオンにするまで動きません。

## インストール

1. [Clip-0.12.1.dmg](https://github.com/chengffei/clip/releases/latest/download/Clip-0.12.1.dmg)をダウンロードし、Clipを「アプリケーション」にドラッグします。
2. Clipは署名済みですがAppleの公証を受けていないため、初回起動時にmacOSにブロックされます。一度開いて警告を閉じたあと、「システム設定 › プライバシーとセキュリティ」で「このまま開く」をクリックしてください。または「ターミナル」で次のコマンドを一度実行します。

   ```sh
   xattr -dr com.apple.quarantine /Applications/Clip.app
   ```
3. 求められる2つのアクセス権を許可します。⌘の2回押しには「アクセシビリティ」、キャプチャには「画面収録」が必要です。

Homebrew でも入れられます：`brew tap chengffei/tap && brew trust chengffei/tap && brew install --cask clip`。インストール後は手順2と同じく許可してください。

macOS 14以降が必要です。インターフェイスは日本語、英語、簡体字・繁体字中国語、韓国語、ドイツ語、フランス語、スペイン語に対応しています。

## 使いかた

1. **⌘を2回タップ。** 画面が静止します。範囲をドラッグするか、ウインドウをクリック。
2. **必要なら書き込み。** ツールバーから選ぶか、1キーのショートカットで。
3. **仕上げ。** もう一度⌘を2回押してコピー。ツールバーから保存、ピン留め、録画、スクロールキャプチャ、テキストのコピーもできます。

<details>
<summary><b>ショートカット</b></summary>

| 操作 | デフォルト |
|---|---|
| 範囲のスクリーンショット | ⌘を2回 |
| クリップボードへコピー | もう一度⌘を2回 |
| 前回の範囲 | L |
| 縦横比の切り替え | R |
| 範囲の微調整 | 矢印キー、⇧で10ポイント |
| ピンの不透明度 | 1–9、0で100% |
| 収録、OCR、画像内テキストのコピー、ピン、クリップボード画像のピン、全画面、カラーピッカー | Settings › Shortcuts で設定 |

エディタの各ツールには1キーのショートカットがあります。たとえばRは四角形、Aは矢印、Tはテキスト。ツールにポインタを合わせると確認できます。

</details>

## ほかのツールとの違い

Shottrは小さいけれど録画できません。CleanShot Xはいちばん多機能で35ドル。PixPinは無料で多機能ですが、ソースは非公開で127 MB。Clipは無料、オープンソースで、ふだんはオフライン。詳しい比較は[ウェブサイト](https://chengffei.github.io/clip/#compare)で。

## ソースからビルド

Xcode 26以降が必要です。Command Line Toolsだけでは、アクセス権パネルで使っているSwiftUIマクロをビルドできません。

```sh
bash scripts/rebuild-and-open.sh   # ビルド、署名、/Applicationsにインストールして起動
bash scripts/make-release.sh       # ユニバーサル版 → dist/Clip-<バージョン>.dmg と .zip
swift test                         # 230以上のテスト。CLIP_SNAPSHOT_DIR=ディレクトリ でツールバー、選択範囲、設定画面のPNGも出力
```

トリガーの診断ログは `~/Library/Logs/Clip/clip.log` に書き出されます。`Clip --diagnose` でアクセス権の状態を表示できます（画面収録の状態はFinderから起動したときのみ正確です）。

## コントリビューション

- **バグを見つけたら。** macOSのバージョン、Clipのバージョン、再現手順を添えて[Issueを作成](https://github.com/chengffei/clip/issues/new?labels=bug)してください。
- **アイデアがあれば。** コードを書く前に[提案](https://github.com/chengffei/clip/issues/new?labels=enhancement)して、進め方をすり合わせましょう。
- **コードを送るなら。** バグ修正のプルリクエストはいつでも歓迎です。コードを送る前に[コントリビューターライセンス契約](CLA.md)への同意が必要です。

## クレジット

内蔵のテキスト認識モデルは、[PaddleOCR](https://github.com/PaddlePaddle/PaddleOCR)のPP-OCRv6 small（Apache-2.0）をCore MLに変換したものです。詳しくは `Resources/OCRModels/NOTICE` をご覧ください。

## ライセンス

[GPL-3.0](LICENSE)。Clipはcapcap（MIT）のフォークから始まりました。[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)を参照してください。

---

<sub>Made by Felix Atelier</sub>
