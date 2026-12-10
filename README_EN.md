<div align="center">
  <img src="Resources/Screenshots/app-icon-rounded.png" width="128" alt="Koban icon" />
  <h1>Koban (小判)</h1>
  <p><strong>Market prices in the macOS menu bar: stocks, FX, crypto, indices and commodities.</strong></p>
  <p>A native, lightweight menu bar ticker with a multi-currency converter and watchlist charts.</p>
  <p><a href="README.md">简体中文</a> · English · <a href="README_JA.md">日本語</a></p>
  <p>
    <img src="https://img.shields.io/badge/macOS-15%2B-black?style=flat-square&logo=apple" alt="macOS 15+" />
    <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue?style=flat-square" alt="MIT License" /></a>
    <a href="https://x.com/zerah_eth"><img src="https://img.shields.io/badge/follow-%40zerah__eth-111111?style=flat-square&logo=x&logoColor=white" alt="Follow @zerah_eth on X" /></a>
  </p>
</div>

<p align="center">
  <img src="Resources/Screenshots/popover.png" width="820" alt="Tickers in the menu bar and the panel below them: a multi-currency converter, a watchlist with sparklines, and an asset opened to its chart" />
</p>

<p align="center">
  <img src="Resources/Screenshots/settings.png" width="820" alt="Settings: the data sources in price order, and the panel's layout and chart options" />
</p>

## Features

- **Menu bar tickers.** Pin a few assets to the menu bar, side by side, rotating, or on two lines.
- **US extended and overnight hours.** Live pre-market, after-hours and overnight prices, changes and intraday charts.
- **Multi-currency converter.** Type one amount and every row converts, fiat and crypto mixed.
- **Watchlist and charts.** A sparkline of the day for each asset; open it for charts from 1 hour to 1 year.
- **Search.** Stocks, FX, crypto, indices, futures and funds in one search, Chinese names included.
- **Several data sources.** Switch TradingView, Tencent and Longbridge on or off and put them in order; each asset takes the first source with a live price.
- **Proxy.** HTTP or SOCKS5, and logos through a mirror.
- **Watchlist import.** From a TradingView export (`.txt`), or by signing in to your TradingView account.
- Red-up or green-up colors, launch at login, safe Sparkle updates, and Chinese, English and Japanese throughout.

## What it doesn't do

- No sign-up, no trading, no usage data collected.
- Not investment advice: prices can be delayed or wrong.

## Data sources

- **TradingView** (default): prices, charts, search and logos come from its public endpoints, which are undocumented and can break at any time. Without an account some exchanges are delayed 15–20 minutes, and Koban marks them; crypto's daily change counts from 00:00 UTC.
- **Tencent**: no sign-in, and reachable from mainland China. US, Hong Kong, A-share and Japanese stocks, 17 currencies and gold; no crypto, no charts for Japanese stocks, gold or most currencies, and no word on whether prices are delayed.
- **Longbridge**: sign in with a Longbridge account (OpenAPI access required); as real-time as its quote permissions allow. Koban reads quotes only.
- **TradingView account** (optional): through TradingView's official MCP server, which needs a paid plan; watchlists are read only when you press sync. TradingView's terms limit it to personal use.
- When the logo server is unreachable, logos come through images.weserv.nl.
- Koban is an independent project, not affiliated with TradingView, Tencent or Longbridge.

## Install

Requires macOS 15 or later.

```bash
brew tap qzz0518/tap
brew trust qzz0518/tap   # older Homebrew has no such command; skip it
brew install --cask koban
```

Or download the DMG from [Releases](https://github.com/qzz0518/Koban/releases) and drag Koban into Applications. Both are the same Apple-notarized Universal 2 build, and the app offers updates through Sparkle.

## Privacy

| Data | What Koban does with it |
|---|---|
| Watchlist and settings | Stored on this Mac only |
| Prices and search | Symbols go to the data sources you turned on; search words go to Tencent and, while connected, TradingView; nothing that identifies you goes with them |
| Account sign-ins | TradingView and Longbridge sign-ins stay in the macOS keychain; Longbridge sees only the US, Hong Kong and A-share symbols you follow |
| Analytics and tracking | None |
| Network | Only the sources above, images.weserv.nl, and GitHub for updates; a proxy can be set |
| Sandbox | The whole app runs sandboxed; it listens on 127.0.0.1 only for a moment during sign-in, for the authorization callback |

## Contributing

- [Report an issue](https://github.com/qzz0518/Koban/issues)
- [Follow @zerah_eth on X](https://x.com/zerah_eth)

## License

[MIT](LICENSE)
