<div align="center">
  <img src="Resources/Screenshots/app-icon-rounded.png" width="128" alt="Koban 图标" />
  <h1>Koban（小判）</h1>
  <p><strong>在 macOS 菜单栏看行情：股票、外汇、加密货币、指数和大宗商品，TradingView 上有的都能放上去。</strong></p>
  <p>原生、轻量的菜单栏行情工具，附多币种换算和自选走势图。</p>
  <p>简体中文 · <a href="README_EN.md">English</a></p>
  <p>
    <img src="https://img.shields.io/badge/macOS-15%2B-black?style=flat-square&logo=apple" alt="macOS 15+" />
    <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue?style=flat-square" alt="MIT License" /></a>
    <a href="https://x.com/zerah_eth"><img src="https://img.shields.io/badge/follow-%40zerah__eth-111111?style=flat-square&logo=x&logoColor=white" alt="在 X 关注 @zerah_eth" /></a>
  </p>
</div>

<p align="center">
  <img src="Resources/Screenshots/popover.png" width="820" alt="菜单栏里的行情，和它下面的面板：多币种换算、带迷你走势的自选列表，以及展开后的走势图" />
</p>

<p align="center">
  <img src="Resources/Screenshots/settings.png" width="820" alt="设置：颜色方案、涨跌颜色、面板布局和图表样式" />
</p>

## 背景

Koban 的前身是 CNYJPYRate，一个只看人民币兑日元和十几种币价的菜单栏小工具。汇率、币价之外想看的东西越来越多：美股、A 股、港股、日股、指数、黄金，还有冷门的货币对，它都放不下。

Koban 换成 TradingView 的行情数据，TradingView 上能搜到的品种都能放进菜单栏，换算、自选和走势图也一并重做。小判是江户时代的金币，图标是一只额头顶着小判的招财猫。

## 功能

- **菜单栏行情**：选几个品种常驻菜单栏，并排显示或按设定的秒数轮播；可显示图标、名称和涨跌幅。
- **美股盘前、盘后与夜盘**：美股支持盘前、盘后与 24 小时夜盘（Blue Ocean ATS）实时价格、涨跌及扩展时段 1 日走势图，可在设置中随时开关。
- **多币种换算**：弹出面板里输入一个数，各行货币同时换算，法币和加密货币可以混着用。
- **自选列表**：每个品种带一条当日迷你走势，点开看 1 日、1 周、1 月、3 月、1 年和全部的走势图。
- **跨品种搜索**：股票、外汇、加密货币、指数、期货、基金一起搜，中文名也能搜（比如「茅台」）。
- **导入自选表**：直接读 TradingView 导出的自选表 `.txt`。
- **TradingView 账户（可选）**：登录自己的 TradingView 账户后，可以把账户里的自选表导进来。只在你点同步时读取，不登录也不影响其他功能。
- **涨跌颜色**：红涨绿跌或绿涨红跌，随你习惯。
- **开机启动**、**安全更新**：Sparkle 只安装签名过的新版本，只从 GitHub Release 下载。
- **中英日三语**：界面、菜单和提示都有简体中文、English 和日本語。

## 它不做什么

- 不需要注册账户，不能交易，不连接券商。
- 不收集使用数据，没有统计、没有崩溃上报。
- 不构成投资建议。显示的价格可能延迟或出错，不要拿它做交易决定。

## 数据来源

- 行情、K 线、代码搜索和品种图标来自 TradingView 的公开接口。这些接口没有公开文档，也不是给第三方用的，TradingView 一改就可能失效。
- 匿名访问时，不少交易所的行情是延迟的（比如东京、上海、香港的股票延迟 15 到 20 分钟），Koban 会标出延迟；加密货币的日涨跌从 UTC 0 点算起，不是滚动 24 小时。
- 可选的账户连接走 TradingView 官方的 MCP 服务，用 OAuth 授权，需要 TradingView 付费订阅；TradingView 按订阅档位限制每天的调用次数，所以 Koban 不会自动同步。Koban 这一侧只读，不改账户里的任何东西。TradingView 的条款把 MCP 访问限定为个人使用。
- Koban 是独立项目，与 TradingView 无关联、未获其背书。

## 快速开始

### 系统要求

- macOS 15 或更高版本

### Homebrew

```bash
brew tap qzz0518/tap
brew trust qzz0518/tap
brew install --cask koban
```

新版 Homebrew 要先信任第三方 tap 才会加载其中的 cask；旧版没有 `brew trust` 这条命令，跳过即可。

后续更新用 `brew upgrade --cask koban`，或者等 App 自己通过 Sparkle 提示。

### DMG 安装

前往 [Releases](https://github.com/qzz0518/Koban/releases) 下载最新的 `Koban-*.dmg`，打开后将 Koban 拖入 Applications。Homebrew 与 Releases 是同一份经过 Developer ID 签名和 Apple 公证的 Universal 2 DMG。

## 隐私

| 数据 | Koban 的处理方式 |
|---|---|
| 自选和设置 | 只存在本机 |
| 行情和搜索 | 关注的代码和搜索词发给 TradingView，用来取行情；不附带任何身份信息 |
| TradingView 账户（可选） | 登录凭证存在系统钥匙串里；自选表只在你点同步时读取，缓存在本机 |
| 导入的自选表文件 | 只读取你选中的那一个文件 |
| 统计与追踪 | 没有 |
| 网络 | TradingView 的行情与账户服务，以及软件更新（只从 GitHub Release 下载） |
| 沙盒 | 整个 App 在沙盒里运行；唯一的监听端口只在登录时短暂打开在 127.0.0.1 上，接收 TradingView 的授权回调 |

## 参与项目

- [报告问题](https://github.com/qzz0518/Koban/issues)
- [在 X 关注 @zerah_eth](https://x.com/zerah_eth)

## 许可证

[MIT](LICENSE)
