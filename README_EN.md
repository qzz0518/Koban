<div align="center">
  <img src="Resources/Screenshots/app-icon-rounded.png" width="128" alt="Koban icon" />
  <h1>Koban (小判)</h1>
  <p><strong>Market prices in the macOS menu bar: stocks, FX, crypto, indices and commodities — anything TradingView lists.</strong></p>
  <p>A native, lightweight menu bar ticker with a multi-currency converter and watchlist charts.</p>
  <p><a href="README.md">简体中文</a> · English</p>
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
  <img src="Resources/Screenshots/settings.png" width="820" alt="Settings: color scheme, up/down colors, panel layout and chart style" />
</p>

## Background

Koban replaces CNYJPYRate, a menu bar tool that showed the yuan–yen rate and a dozen coin prices. Over time there was more to watch than it could hold: US, Chinese, Hong Kong and Japanese stocks, indices, gold, and less common currency pairs.

Koban takes its market data from TradingView, so anything you can find on TradingView can sit in the menu bar; the converter, the watchlist and the charts were rebuilt along with it. A koban is an Edo-period gold coin, and the icon is a lucky cat carrying one on its forehead.

## Features

- **Menu bar tickers.** Pin a few assets to the menu bar, side by side or rotating every few seconds, with an optional logo, name and change.
- **US extended & overnight hours.** Live pre-market, after-hours, and 24-hour overnight (Blue Ocean ATS) prices, changes, and intraday charts for US equities, toggleable in Settings.
- **Multi-currency converter.** Type an amount in the popover and every row converts at once, fiat and crypto mixed.
- **Watchlist.** Each asset has a sparkline of the day; open it for charts over 1H, 4H, 1D, 1W, 1M, 3M, 1Y and All, and pick in Settings which ranges sit above the chart.
- **Search across asset classes.** Stocks, FX, crypto, indices, futures and funds in one search, by ticker or by name, Chinese names included (茅台 finds Kweichow Moutai).
- **Watchlist import.** Reads a TradingView watchlist export (`.txt`) as is.
- **TradingView account (optional).** Sign in to your own TradingView account to bring in its watchlists. Koban reads them only when you press sync; everything else works without an account.
- **Several data sources.** TradingView, Tencent and Longbridge side by side, each switched on or off and dragged into order. Each asset takes its price from the first source that has it live, and moves down the list if not; charts too. Turn on just one to use only that one. Tencent needs no sign-in and works on networks in mainland China; Longbridge signs in with your own brokerage account, as real-time as its quote permissions allow.
- **Proxy.** If your network can't reach TradingView, set an HTTP or SOCKS5 proxy in Settings; logos can also come through the images.weserv.nl mirror.
- **Up/down colors.** Red for up and green for down, or the other way round.
- **Launch at login** and **safe updates**: Sparkle installs only signed releases, downloaded only from GitHub Releases.
- **Simplified Chinese, English and Japanese** throughout.

## What it does not do

- No account to create, no trading, no broker connection.
- No usage data collected: no analytics, no crash reporting.
- Not investment advice. Prices can be delayed or wrong; do not trade on them.

## Data sources

- Prices, candles, symbol search and logos come from TradingView's public endpoints. They are undocumented and not meant for third parties, so they may stop working whenever TradingView changes them.
- Without an account many exchanges are delayed (stocks in Tokyo, Shanghai and Hong Kong by 15 to 20 minutes, for example), and Koban marks the delay. Crypto's daily change counts from 00:00 UTC, not over a rolling 24 hours.
- Tencent prices come from Tencent's public quote pages (qt.gtimg.cn and others), also undocumented: US, Hong Kong, A-share and Tokyo stocks, 17 currencies and gold; no crypto, and no charts for Japanese stocks, gold or most currencies.
- Longbridge prices use the Longbridge OpenAPI (OAuth, needs OpenAPI access). Koban reads quotes and candles only, never your account or trades.
- When TradingView's logo server can't be reached, logos come through the images.weserv.nl image proxy.
- The optional account link uses TradingView's official MCP server with OAuth and needs a paid TradingView plan. TradingView caps the number of calls per day by plan, so Koban never syncs on its own. Koban only reads; it changes nothing in your account. TradingView's terms describe MCP access as for personal use.
- Koban is an independent project, not affiliated with or endorsed by TradingView, Tencent or Longbridge.

## Getting started

### Requirements

- macOS 15 or later

### Homebrew

```bash
brew tap qzz0518/tap
brew trust qzz0518/tap
brew install --cask koban
```

Recent Homebrew loads casks from a third-party tap only after you trust it. Older versions have no `brew trust` command; skip that line.

Update later with `brew upgrade --cask koban`, or let the app offer the update itself through Sparkle.

### DMG

Download the latest `Koban-*.dmg` from [Releases](https://github.com/qzz0518/Koban/releases), open it and drag Koban into Applications. Homebrew and Releases serve the same Developer ID-signed, Apple-notarized Universal 2 DMG.

## Privacy

| Data | What Koban does with it |
|---|---|
| Watchlist and settings | Stored on this Mac only |
| Prices and search | The symbols you follow go to the data sources you turned on, to fetch prices; the words you search for go to Tencent, and to TradingView while it's connected; nothing that identifies you goes with them |
| TradingView account (optional) | The sign-in is kept in the macOS keychain; watchlists are read only when you sync and cached on this Mac |
| Longbridge account (optional) | The sign-in is kept in the macOS keychain; only the US, Hong Kong and A-share symbols you follow go to Longbridge, to fetch their prices |
| Imported watchlist file | Only the one file you pick is read |
| Analytics and tracking | None |
| Network | TradingView's market data and account services, Tencent's search and optional prices, optional Longbridge prices, the images.weserv.nl logo mirror, and software updates (downloaded only from GitHub Releases); a proxy can be set in Settings |
| Sandbox | The whole app runs sandboxed; its only listening port opens on 127.0.0.1 for a moment during sign-in, to receive TradingView's or Longbridge's authorization callback |

## Contributing

- [Report an issue](https://github.com/qzz0518/Koban/issues)
- [Follow @zerah_eth on X](https://x.com/zerah_eth)

## License

[MIT](LICENSE)
