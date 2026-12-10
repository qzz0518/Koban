<div align="center">
  <img src="Resources/Screenshots/app-icon-rounded.png" width="128" alt="Koban 图标" />
  <h1>Koban（小判）</h1>
  <p><strong>在 macOS 菜单栏看行情：股票、外汇、加密货币、指数和大宗商品。</strong></p>
  <p>原生、轻量的菜单栏行情工具，附多币种换算和自选走势图。</p>
  <p>简体中文 · <a href="README_EN.md">English</a> · <a href="README_JA.md">日本語</a></p>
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
  <img src="Resources/Screenshots/settings.png" width="820" alt="设置：按取价顺序排列的数据源，以及面板布局和走势图选项" />
</p>

## 功能

- **菜单栏行情**：几个品种常驻菜单栏，并排、轮播或双行显示。
- **美股盘前、盘后与夜盘**：实时价格、涨跌和日内走势图。
- **多币种换算**：输入一个数，法币和加密货币同时换算。
- **自选与走势图**：每个品种带当日迷你走势，点开看 1 小时到 1 年的走势图。
- **搜索**：股票、外汇、加密货币、指数、期货、基金一起搜，支持中文名。
- **多个数据源**：TradingView、腾讯、长桥可分别开关、排序，每个品种取第一个有实时价的源。
- **代理**：支持 HTTP 和 SOCKS5，图标可改走镜像。
- **导入自选表**：读取 TradingView 导出的 `.txt`，或登录 TradingView 账户导入。
- 红涨绿跌或绿涨红跌、开机启动、Sparkle 安全更新，界面有中文、English 和日本語。

## 它不做什么

- 不用注册，不能交易，不收集任何使用数据。
- 不构成投资建议：价格可能延迟或出错。

## 数据来源

- **TradingView**（默认）：行情、走势图、搜索和图标来自它的公开接口，接口没有文档，随时可能失效。匿名访问时部分交易所延迟 15 到 20 分钟，Koban 会标出；加密货币的日涨跌从 UTC 0 点算起。
- **腾讯**：不用登录，中国大陆网络可用。覆盖美股、港股、A 股、日股、17 种外汇和金价；没有加密货币，日股、金价和多数外汇没有走势图，也不标明是否延迟。
- **长桥**：用长桥证券账号登录（需开通 OpenAPI），实时程度取决于账号的行情权限；只读取行情。
- **TradingView 账户**（可选）：走官方 MCP 服务，需要付费订阅，只在你点同步时读取自选表。TradingView 条款限个人使用。
- 图标服务器连不上时，图标经 images.weserv.nl 转发。
- Koban 是独立项目，与 TradingView、腾讯、长桥均无关联。

## 安装

需要 macOS 15 或更高版本。

```bash
brew tap qzz0518/tap
brew trust qzz0518/tap   # 旧版 Homebrew 没有这条命令，跳过即可
brew install --cask koban
```

也可以在 [Releases](https://github.com/qzz0518/Koban/releases) 下载 DMG，拖进「应用程序」。两者是同一份经 Apple 公证的 Universal 2 安装包；之后 App 会通过 Sparkle 提示更新。

## 隐私

| 数据 | Koban 的处理方式 |
|---|---|
| 自选和设置 | 只存在本机 |
| 行情和搜索 | 代码发给开着的数据源，搜索词发给腾讯和连着的 TradingView；不附带身份信息 |
| 账户登录 | TradingView 和长桥的凭证存在系统钥匙串；长桥只收到自选里美股、港股、A 股的代码 |
| 统计与追踪 | 没有 |
| 网络 | 只连上述数据源、images.weserv.nl 和 GitHub（软件更新）；可走代理 |
| 沙盒 | 整个 App 在沙盒里运行；只在登录时短暂监听 127.0.0.1，接收授权回调 |

## 参与项目

- [报告问题](https://github.com/qzz0518/Koban/issues)
- [在 X 关注 @zerah_eth](https://x.com/zerah_eth)

## 许可证

[MIT](LICENSE)
