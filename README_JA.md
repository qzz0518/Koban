<div align="center">
  <img src="Resources/Screenshots/app-icon-rounded.png" width="128" alt="Koban のアイコン" />
  <h1>Koban（小判）</h1>
  <p><strong>macOS のメニューバーで相場をチェック：株式、為替、暗号資産、指数、商品。</strong></p>
  <p>通貨換算とウォッチリストのチャートを備えた、ネイティブで軽量なメニューバー相場アプリです。</p>
  <p><a href="README.md">简体中文</a> · <a href="README_EN.md">English</a> · 日本語</p>
  <p>
    <img src="https://img.shields.io/badge/macOS-15%2B-black?style=flat-square&logo=apple" alt="macOS 15+" />
    <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue?style=flat-square" alt="MIT License" /></a>
    <a href="https://x.com/zerah_eth"><img src="https://img.shields.io/badge/follow-%40zerah__eth-111111?style=flat-square&logo=x&logoColor=white" alt="X で @zerah_eth をフォロー" /></a>
  </p>
</div>

<p align="center">
  <img src="Resources/Screenshots/popover.png" width="820" alt="メニューバーの相場と、その下のパネル：通貨換算、ミニチャート付きのウォッチリスト、展開したチャート" />
</p>

<p align="center">
  <img src="Resources/Screenshots/settings.png" width="820" alt="設定：価格の取得順に並ぶデータソースと、パネルのレイアウトやチャートのオプション" />
</p>

## 機能

- **メニューバーの相場**：いくつかの銘柄を常に表示。横並び、切り替え、2行から選べます。
- **米国株のプレ・アフター・夜間取引**：リアルタイムの価格、騰落、日中チャート。
- **通貨換算**：金額を一つ入れると、法定通貨も暗号資産もまとめて換算。
- **ウォッチリストとチャート**：銘柄ごとに当日のミニチャート。開くと 1 時間から 1 年までのチャート。
- **検索**：株式、為替、暗号資産、指数、先物、ファンドをまとめて検索。
- **複数のデータソース**：TradingView、Tencent、Longbridge を個別にオン・オフし、順番を決められます。各銘柄は順番の中でリアルタイム価格のある最初のソースを使います。
- **プロキシ**：HTTP と SOCKS5。アイコンはミラー経由にもできます。
- **ウォッチリストの読み込み**：TradingView から書き出した `.txt`、または TradingView アカウントへのログインで。
- 騰落の配色（赤上昇・緑上昇）、ログイン時の起動、Sparkle による安全なアップデート。表示は中国語、英語、日本語に対応。

## しないこと

- 登録不要。取引はできず、利用データも一切収集しません。
- 投資助言ではありません。価格は遅延したり誤っていたりすることがあります。

## データソース

- **TradingView**（既定）：価格、チャート、検索、アイコンは公開エンドポイントから取得します。ドキュメントのない非公式なもので、いつ使えなくなってもおかしくありません。アカウントなしでは一部の取引所が 15〜20 分遅れ、Koban はそれを表示します。暗号資産の日次騰落は UTC 0 時起点です。
- **Tencent**：ログイン不要で、中国本土のネットワークからも使えます。米国株、香港株、中国 A 株、日本株、17 通貨、金に対応。暗号資産はなく、日本株・金・多くの通貨はチャートがなく、遅延の有無もわかりません。
- **Longbridge**：Longbridge の証券アカウントでログイン（OpenAPI の利用登録が必要）。リアルタイム性はアカウントの相場権限によります。読むのは相場だけです。
- **TradingView アカウント**（任意）：公式の MCP サービス経由で、有料プランが必要です。ウォッチリストは同期を押したときだけ読みます。TradingView の規約では個人利用に限られます。
- アイコンのサーバーにつながらないときは images.weserv.nl を経由します。
- Koban は独立したプロジェクトで、TradingView、Tencent、Longbridge とは提携していません。

## インストール

macOS 15 以降が必要です。

```bash
brew tap qzz0518/tap
brew trust qzz0518/tap   # 古い Homebrew にはこのコマンドがないので飛ばしてください
brew install --cask koban
```

[Releases](https://github.com/qzz0518/Koban/releases) から DMG をダウンロードし、「アプリケーション」にドラッグしても構いません。どちらも Apple の公証を受けた同じ Universal 2 ビルドで、以後のアップデートはアプリが Sparkle で知らせます。

## プライバシー

| データ | Koban での扱い |
|---|---|
| ウォッチリストと設定 | この Mac にのみ保存 |
| 相場と検索 | 銘柄コードはオンのデータソースへ、検索語は Tencent と接続中の TradingView へ送ります。個人を特定する情報は付けません |
| アカウントのログイン | TradingView と Longbridge のログイン情報は macOS のキーチェーンに保存。Longbridge に送るのはウォッチリスト内の米国株・香港株・A 株のコードだけです |
| 解析とトラッキング | なし |
| ネットワーク | 上記のデータソース、images.weserv.nl、GitHub（アップデート）のみ。プロキシも設定できます |
| サンドボックス | アプリ全体がサンドボックス内で動作。ログイン時の一瞬だけ 127.0.0.1 で認可コールバックを待ち受けます |

## 参加する

- [問題を報告](https://github.com/qzz0518/Koban/issues)
- [X で @zerah_eth をフォロー](https://x.com/zerah_eth)

## ライセンス

[MIT](LICENSE)
