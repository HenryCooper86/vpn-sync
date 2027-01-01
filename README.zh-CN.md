[English](README.md) | 简体中文

<p align="center">
  <img src="docs/images/icon.webp" width="96" height="96" alt="VPN Sync">
</p>

<h1 align="center">VPN Sync</h1>

<p align="center">
  <b>在 Mac、iPhone、iPad、Android 手机或电视以及 Windows 或 Linux 电脑上查看并控制你自己的 VPN 服务器。</b><br>
  支持 OpenVPN、WireGuard 和 VLESS + Reality。免费开源。
</p>

<p align="center">
  <a href="#功能">功能</a> ·
  <a href="#安装">安装</a> ·
  <a href="#上手">上手</a> ·
  <a href="#截图">截图</a> ·
  <a href="docs/guide.zh-CN.md">指南</a> ·
  <a href="docs/architecture.zh-CN.md">工作原理</a> ·
  <a href="https://vpnsync.bionicloud.net/zh/">网站</a>
</p>

<p align="center">
  <a href="https://github.com/HenryCooper86/vpn-sync/releases/latest"><img src="https://img.shields.io/github/v/release/HenryCooper86/vpn-sync?label=release" alt="最新版本"></a>
  <a href="https://github.com/HenryCooper86/vpn-sync/actions/workflows/tests.yml"><img src="https://github.com/HenryCooper86/vpn-sync/actions/workflows/tests.yml/badge.svg?branch=main" alt="测试"></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/HenryCooper86/vpn-sync" alt="MIT 许可"></a>
</p>

<p align="center">
  <img src="docs/images/zh/hero.jpg" alt="Mac 和 iPhone 上的 VPN Sync" width="820">
</p>

一键安装脚本几分钟就能把 VPN 跑起来。之后就只剩 SSH 和文本菜单：看不到谁在连接、用了多少流量，也不知道哪个配置文件已经过期。VPN Sync 保留你现有的安装，或者全新安装一套，并把所有服务器和设备放进一个窗口。

## 功能

|  |  |
|---|---|
| **查看** | 谁在线、用哪种 VPN、来自哪里、速度多快。每台设备和每个人按小时、按天、按月的流量，还有趋势和 24 小时报告。 |
| **控制** | 在所有 VPN 上一次添加、暂停或删除设备。为设备或人员设置限额、最后一天、上网时段和限速，限制同时使用的地点数，还有访客通行证。 |
| **配置文件** | 随服务器 IP 变化的二维码和文件。每台设备一个订阅地址和一次性设置链接，外出时自动连接，还可以选择哪些网站使用 VPN。 |
| **被封锁的网络** | 查出你的网络封锁了哪种 VPN、哪种仍然可用。可添加 VLESS + Reality、AmneziaWG、Hysteria2、Shadowsocks 2022 或 TUIC。 |
| **服务器维护** | 负载、提醒、更新、加密备份、AdGuard Home 和 Pocket ID（用通行密钥登录）等附加组件、隐私开关和安全审计。访问家里：通过 VPN 打开家里的文件夹、打印机或摄像头。 |
| **云服务器** | 在 AWS Lightsail、Hetzner、DigitalOcean、Vultr、腾讯云、阿里云和华为云上创建、启动、停止、做快照和删除服务器，并留意流量额度。 |
| **所有平台** | Mac、iPhone 和 iPad、Android、Windows 和 Linux 通过 SSH 管理同样的服务器，互不依赖。在 Android、Windows 和 Linux 上，应用还能用 WireGuard 让手机或电脑自己连接 VPN（Android 上也可以用 AmneziaWG、Reality、Hysteria2、Shadowsocks 和 OpenVPN）。iPhone 上支持快捷指令和 Siri。 |
| **Android TV** | 让电视自己连接，只有一个按钮。配置由你的手机或电脑发送。输入 PIN 码后还能管理你的服务器。[使用方法](docs/guide.zh-CN.md#发送到电视) |
| **终端** | `vpn-sync` 命令：菜单（`vpn-sync tui`）、供脚本使用的 `--json`，以及浏览器中的小页面（`vpn-sync web`）。 |

<details>
<summary><b>只在 Mac 上</b>（大多也可用命令）</summary>

创建和删除云服务器、快照和静态 IP、自动停止闲置的服务器、附加组件和端口跳跃、更改端口、IPv6、开启订阅并选择分流方式、恢复备份和定时备份、自动删除过期的访客通行证、服务器互相监视、重命名和卸载服务器、通知和菜单栏。

</details>

每项功能的详细说明见[**指南**](docs/guide.zh-CN.md)。从应用到服务器再到发布，内部如何工作见[**架构说明**](docs/architecture.zh-CN.md)。

## 安装

|  | 需要 | 获取 |
|---|---|---|
| **Mac** | macOS 14 或更高版本，Apple 芯片或 Intel | [最新版本](https://github.com/HenryCooper86/vpn-sync/releases/latest)里的 `VPN-Sync-….dmg`。它自带 `vpn-sync` 命令 |
| **只要命令** | Mac，或带有 bash、python3、OpenSSH 和 curl 的 Linux | Mac 上 `brew install HenryCooper86/vpn-sync/vpn-sync`，Linux 上 `./install-linux.sh` |
| **iPhone 和 iPad** | iOS 17 或更高版本 | 用 Xcode 从 `ios/` 构建 |
| **Android** | Android 8 或更高版本 | `VPN-Sync-….apk` |
| **Android TV、Google TV** | Android 8 或更高版本 | `VPN-Sync-…-android-tv.apk` |
| **Windows** | Windows 10 或更高版本，x64 | `VPN-Sync-…-windows-x64.msi` |
| **Linux 应用** | x64 或 arm64 | `.deb`、`.rpm` 或 `.tar.gz` |
| **服务器** | Ubuntu、Debian、AlmaLinux、Rocky Linux、CentOS Stream 或 Fedora，带 SSH 和 `sudo` | 应用会安装所需的一切 |

所有文件都在[最新版本](https://github.com/HenryCooper86/vpn-sync/releases/latest)里，也在网站的[下载页面](https://vpnsync.bionicloud.net/zh/download/)上。

<details>
<summary><b>每个平台的详细步骤</b>：第一次打开时的警告、校验下载的文件、自己构建，以及服务器怎样进入其他应用</summary>

**Mac**：macOS 14 或更高版本，Apple 芯片或 Intel。从[最新发布](https://github.com/HenryCooper86/vpn-sync/releases/latest)下载 `VPN-Sync-….dmg`（或 `.zip`），打开后把 **VPN Sync** 移到“应用程序”。这个应用没有经过 Apple 公证，所以 macOS 会询问一次：打开它，然后到**系统设置 → 隐私与安全性 → 仍要打开**。它自带 `vpn-sync` 命令。用下载页上的 `SHA256SUMS` 运行 `shasum -a 256 -c SHA256SUMS`，可以核对文件就是该发布生成的那一个。

只要命令的话，用 [Homebrew](https://brew.sh)：

```bash
brew install HenryCooper86/vpn-sync/vpn-sync
```

或者自己编译，需要 Xcode 26 或更高版本，或其 Command Line Tools：

```bash
git clone https://github.com/HenryCooper86/vpn-sync.git
cd vpn-sync
./install-mac.sh
```

**Linux**，只装命令（没有 Mac 应用）：需要 bash 3.2 或更高版本、python3、OpenSSH 和 curl。

```bash
git clone https://github.com/HenryCooper86/vpn-sync.git
cd vpn-sync
./install-linux.sh
```

哪些能用、哪些不能：[在 Linux 上](docs/guide.zh-CN.md#在-linux-上)

**iPhone 和 iPad**：iOS 17 或更高版本。在 `ios/Local.xcconfig` 中填入你的开发团队（`DEVELOPMENT_TEAM = …`），用 Xcode 打开 `ios/VPNSyncPhone.xcodeproj` 并在手机上运行。使用免费 Apple ID 时，每 7 天需要重新安装一次。

**Android**：8 或更高版本。在手机上从[最新发布](https://github.com/HenryCooper86/vpn-sync/releases/latest)下载 `VPN-Sync-….apk` 并打开；Android 会询问一次是否允许从浏览器或"文件"安装。之后的更新可以直接覆盖安装。

**Android TV 和 Google TV**：8 或更高版本，下载 `VPN-Sync-…-android-tv.apk`。电视没有自带浏览器：可以在电视的 Play 商店安装 Downloader 之类的应用，在其中输入[最新发布](https://github.com/HenryCooper86/vpn-sync/releases/latest)里这个文件的地址，或者在电脑上用 `adb install` 安装。之后只要按**更新**，应用就会自己更新。

**Windows**：10 或更高版本，x64，下载 `VPN-Sync-…-windows-x64.msi`。它没有签名，SmartScreen 会提示：点 **更多信息 → 仍要运行**。要[让电脑自己连接 VPN](docs/guide.zh-CN.md#在-windows-电脑上使用-vpn)，第一次点**连接**时 Windows 会再请求一次权限，并显示发布者未知。目前只在 GitHub 的 Windows Server 上试过。

**Linux** 应用，x64 或 arm64：`VPN-Sync-…-linux-….deb`（Debian、Ubuntu）或 `.rpm`（Fedora、RHEL 等），其他发行版用 `.tar.gz`：解压后运行 `vpn-sync-app/vpn-sync-app`。它能读取你的 `vpn-sync` 命令已有的服务器（**文件 → 这台电脑的 vpn-sync…**）。

服务器可以通过 `.vpnsync` 文件导入：Mac 可以导出它（**设置 → 其他设备 → 导出到其他设备…**），电脑上的这个应用也可以（**文件 → 导出到其他设备…**）；也可以用 **添加服务器…** 输入地址和密钥。服务器上的工具可以由这个应用或 Mac 应用安装，也可以用 `vpn-sync server install` 安装。

**服务器**：Ubuntu 22.04 至 26.04、Debian 12 或 13、AlmaLinux、Rocky Linux 或 CentOS Stream 9 或 10，或 Fedora，需有 SSH 和 `sudo`。所需的工具由应用安装。

**只想看看？** `demo/run-mac-demo.sh` 会用虚构的服务器运行应用，不会碰你自己的服务器。

</details>

## 上手

1. **添加服务器…**：填写地址、SSH 用户和密钥。
2. **配置…**：保留已有的 VPN，或安装新的。
3. **添加设备**：扫描它的二维码，或从桌面导入它的文件。
4. **其他设备**（iPhone、iPad、Android、Windows、Linux）：在 Mac 上点击**设置 → 其他设备 → 导出到其他设备…**，然后在那台设备上用 VPN Sync 打开该文件。

## 截图

所有应用的外观一致，有深色（这里的 Mac 截图）和浅色：Mac、iPhone 和 iPad、Android、Windows 和 Linux。

<sub>图中的服务器、设备和地址都是虚构的。</sub>

### Mac

<table>
  <tr>
    <td width="50%"><img src="docs/images/zh/mac-devices.webp" alt="设备"></td>
    <td width="50%"><img src="docs/images/zh/mac-traffic.webp" alt="流量"></td>
  </tr>
  <tr>
    <td align="center"><b>设备</b>：每台设备如何连接、速度多快、限额多少</td>
    <td align="center"><b>流量</b>：今天、本月、速度和流量额度</td>
  </tr>
</table>

<details>
<summary><b>Mac 应用的更多截图</b>：动态、所有服务器、菜单栏、访问家里、选择网站、两台服务器、伪装、隐私、审计、访客通行证、附加组件等</summary>
<br>

<b>查看</b>

<table>
  <tr>
    <td width="50%"><img src="docs/images/zh/mac-activity.webp" alt="动态"></td>
    <td width="50%"><img src="docs/images/zh/mac-fleet.webp" alt="全部服务器概览"></td>
  </tr>
  <tr>
    <td align="center"><b>动态</b>：每次连接、断开和限额提醒，最新的在最前</td>
    <td align="center"><b>全部服务器</b>：并排显示，以及现在最好的一台</td>
  </tr>
  <tr>
    <td><img src="docs/images/zh/mac-menubar.webp" alt="菜单栏"></td>
    <td><img src="docs/images/zh/mac-report.webp" alt="24 小时报告"></td>
  </tr>
  <tr>
    <td align="center"><b>菜单栏</b>：一眼看清所有服务器</td>
    <td align="center"><b>24 小时报告</b>：连接、掉线及原因</td>
  </tr>
</table>

<b>更进一步</b>

<table>
  <tr>
    <td width="50%"><img src="docs/images/zh/mac-home.webp" alt="访问家里"></td>
    <td width="50%"><img src="docs/images/zh/mac-sites.webp" alt="选择网站"></td>
  </tr>
  <tr>
    <td align="center"><b>访问家里</b>：无论在哪里，都能打开家里的东西</td>
    <td align="center"><b>选择网站</b>：每台设备哪些网站使用 VPN</td>
  </tr>
  <tr>
    <td><img src="docs/images/zh/mac-two.webp" alt="两台服务器串联"></td>
    <td><img src="docs/images/zh/mac-disguise.webp" alt="更强的伪装"></td>
  </tr>
  <tr>
    <td align="center"><b>两台服务器串联</b>：从一台进，从另一台出</td>
    <td align="center"><b>更强的伪装</b>：适合会屏蔽普通伪装的网络</td>
  </tr>
  <tr>
    <td><img src="docs/images/zh/mac-auto.webp" alt="自动连接"></td>
    <td><img src="docs/images/zh/mac-tv.webp" alt="发送到电视"></td>
  </tr>
  <tr>
    <td align="center"><b>自动连接</b>：设备的 VPN 何时自动开启</td>
    <td align="center"><b>发送到电视</b>：把配置发到电视上，不用在电视上输入</td>
  </tr>
</table>

<b>保护</b>

<table>
  <tr>
    <td width="50%"><img src="docs/images/zh/mac-privacy.webp" alt="隐私与防护"></td>
    <td width="50%"><img src="docs/images/zh/mac-protected.webp" alt="我受到保护了吗？"></td>
  </tr>
  <tr>
    <td align="center"><b>隐私与防护</b>：谁能访问谁，服务器保留什么</td>
    <td align="center"><b>我受到保护了吗？</b>互联网能看到这台 Mac 的什么</td>
  </tr>
  <tr>
    <td><img src="docs/images/zh/mac-audit.webp" alt="安全审计"></td>
    <td><img src="docs/images/zh/mac-check.webp" alt="检查"></td>
  </tr>
  <tr>
    <td align="center"><b>安全审计</b>：服务器上需要收紧的地方，以及安全加固</td>
    <td align="center"><b>检查</b>：同步之前，先看会改变什么</td>
  </tr>
</table>

<b>设置</b>

<table>
  <tr>
    <td width="50%"><img src="docs/images/zh/mac-guest.webp" alt="访客通行证"></td>
    <td width="50%"><img src="docs/images/zh/mac-addons.webp" alt="添加 VPN 或服务"></td>
  </tr>
  <tr>
    <td align="center"><b>访客通行证</b>：访客的设备、最后一天、限额和设置链接，一步完成</td>
    <td align="center"><b>附加组件</b>：在现有服务旁边添加更多 VPN 和服务</td>
  </tr>
  <tr>
    <td><img src="docs/images/zh/mac-ports.webp" alt="更改端口"></td>
    <td><img src="docs/images/zh/mac-people.webp" alt="人员"></td>
  </tr>
  <tr>
    <td align="center"><b>更改端口</b>：配置文件和防火墙随之更新</td>
    <td align="center"><b>人员</b>：一个人的所有设备共用一个限额</td>
  </tr>
</table>

</details>

### iPhone 和 iPad

<p align="center">
  <img src="docs/images/zh/iphone-tour.gif" alt="iPhone 应用" width="195">
  &nbsp;
  <img src="docs/images/zh/iphone-server.webp" alt="iPhone 上的服务器" width="195">
  &nbsp;
  <img src="docs/images/zh/iphone-traffic.webp" alt="iPhone 上的流量" width="195">
  &nbsp;
  <img src="docs/images/zh/iphone-networks.webp" alt="每个网络上哪些可用" width="195">
</p>

<details>
<summary><b>iPhone 应用的更多截图</b>：访问家里、哪些网站使用 VPN、更强的伪装、两台服务器串联、更好的伪装站点、示例服务器、“我受到保护了吗？”和自动连接</summary>
<br>

<p align="center">
  <img src="docs/images/zh/iphone-home.webp" alt="访问家里" width="195">
  &nbsp;
  <img src="docs/images/zh/iphone-sites.webp" alt="选择网站" width="195">
  &nbsp;
  <img src="docs/images/zh/iphone-disguise.webp" alt="更强的伪装" width="195">
  &nbsp;
  <img src="docs/images/zh/iphone-two.webp" alt="两台服务器串联" width="195">
  <br>
  <sub>通过 VPN 访问家里的东西、选择哪些网站使用 VPN、AmneziaWG 更强的伪装，以及两台服务器串联</sub>
</p>

<p align="center">
  <img src="docs/images/zh/iphone-cover-site.webp" alt="为 Reality 查找更好的伪装网站" width="195">
  &nbsp;
  <img src="docs/images/zh/iphone-sample.webp" alt="用示例服务器试用应用" width="195">
  &nbsp;
  <img src="docs/images/zh/iphone-protected.webp" alt="我受到保护了吗？" width="195">
  &nbsp;
  <img src="docs/images/zh/iphone-auto.webp" alt="自动连接" width="195">
  <br>
  <sub>为 Reality 查找更好的伪装网站；还没有服务器时先用示例服务器看看；互联网能看到这台 iPhone 的什么；以及会自动开启的 VPN</sub>
</p>

</details>

### Android、Windows 和 Linux

<p align="center">
  <img src="docs/images/zh/android-servers.webp" alt="Android 上的服务器列表" width="195">
  &nbsp;
  <img src="docs/images/zh/android-server.webp" alt="Android 上的服务器" width="195">
  &nbsp;
  <img src="docs/images/zh/android-devices.webp" alt="Android 上的设备" width="195">
  &nbsp;
  <img src="docs/images/zh/android-traffic.webp" alt="Android 上的流量" width="195">
</p>

<p align="center">
  <img src="docs/images/zh/android-connect.webp" alt="Android 上的连接方式：六种可选" width="195">
  <br>
  <sub><b>连接方式</b>：手机自己连接，不需要其他应用，可以用 WireGuard、AmneziaWG、Reality、Hysteria2、Shadowsocks 或 OpenVPN</sub>
</p>

<table>
  <tr>
    <td width="50%"><img src="docs/images/zh/desktop.webp" alt="Windows 和 Linux 上的应用"></td>
    <td width="50%"><img src="docs/images/zh/desktop-device.webp" alt="一台设备，深色模式"></td>
  </tr>
  <tr>
    <td align="center"><b>Windows 和 Linux</b>：服务器列在旁边</td>
    <td align="center"><b>设备</b>：连接、流量、配置文件和二维码</td>
  </tr>
</table>

### Android TV 和 Google TV

<table>
  <tr>
    <td width="50%"><img src="docs/images/zh/tv.webp" alt="电视上的 VPN Sync"></td>
    <td width="50%"><img src="docs/images/zh/tv-server.webp" alt="电视上的服务器"></td>
  </tr>
  <tr>
    <td align="center"><b>在电视上</b>：按一下就连接，旁边是你的服务器</td>
    <td align="center"><b>电视上的服务器</b>：用遥控器查看负载、VPN、更新和设备</td>
  </tr>
</table>

### 网站

<p align="center">
  <a href="https://vpnsync.bionicloud.net/zh/"><img src="docs/images/zh/site-home.webp" alt="网站首页" width="820"></a><br>
  <sub><a href="https://vpnsync.bionicloud.net/zh/">vpnsync.bionicloud.net</a>，有中文和英文：下载、指南，以及每种设备用哪个应用连接</sub>
</p>

<table>
  <tr>
    <td width="50%"><img src="docs/images/zh/site-try.webp" alt="网站上的 Mac 应用玩具版"></td>
    <td width="50%"><img src="docs/images/zh/site-providers.webp" alt="网站上的服务器运行位置表"></td>
  </tr>
  <tr>
    <td align="center"><b>试用</b>：在网页里运行的 Mac 应用玩具版</td>
    <td align="center"><b>服务器可以放在哪里</b>：各家云服务商支持哪些功能</td>
  </tr>
</table>

<details>
<summary><b>网站的更多截图</b>：逐项介绍功能</summary>
<br>

<p align="center">
  <img src="docs/images/zh/site-features.webp" alt="网站上的功能介绍" width="820"><br>
  <sub><b>功能</b>：每项功能一句话或一张图</sub>
</p>

</details>

### 命令行

Mac 应用能做的事，`vpn-sync` 命令也能做：直接输入、写进脚本、用菜单，或者在浏览器的小页面里。

<p align="center">
  <img src="docs/images/cli-online.webp" alt="vpn-sync live" width="820"><br>
  <sub><b><code>vpn-sync live</code></b>：服务器的负载和谁在连接，每隔几秒刷新一次</sub>
</p>

<details>
<summary><b>命令的更多截图</b>：流量、检查配置、菜单和浏览器中的页面</summary>
<br>

<p align="center">
  <img src="docs/images/cli-usage.webp" alt="vpn-sync usage" width="820"><br>
  <sub><b><code>vpn-sync usage</code></b>：每台设备今天和本月的流量，按人员分组，带限额</sub>
</p>

<p align="center">
  <img src="docs/images/cli-doctor.webp" alt="vpn-sync doctor" width="820"><br>
  <sub><b><code>vpn-sync doctor</code></b>：检查这台 Mac 和每台服务器；标有 <code>!!</code> 的每一行都附带修复它的命令</sub>
</p>

<p align="center">
  <img src="docs/images/zh/cli-menu.webp" alt="vpn-sync tui" width="820"><br>
  <sub><b><code>vpn-sync tui</code></b>：用菜单做同样的事，有中文和英文。每一项运行前都会显示它对应的命令</sub>
</p>

<p align="center">
  <img src="docs/images/cli-web.webp" alt="vpn-sync web" width="820"><br>
  <sub><b><code>vpn-sync web</code></b>：浏览器中的小页面，只在这台电脑上</sub>
</p>

</details>

### 图标

<p align="center">
  <img src="docs/images/zh/icon-styles.webp" alt="图标的默认、深色、透明和着色样式" width="620"><br>
  <sub><b>图标</b>在 iPhone 和 Mac 的默认、深色、透明和着色样式中的样子。打开 Android 的主题图标后，启动器会用它自己的颜色绘制图标。</sub>
</p>

## 连接设备

VPN Sync 管理服务器；每台设备用一个免费的、专门用于这种 VPN 的应用来连接。发给它一个**一次性设置链接**（在设备的菜单里，或者用访客通行证）：在哪个系统上打开，页面就显示那个系统该装的应用和配置。

装了 VPN Sync 的 Android 手机、Windows 或 Linux 电脑使用 WireGuard 时不需要其他应用，Android 手机使用 AmneziaWG、Reality、Hysteria2、Shadowsocks 或 OpenVPN 时也不需要：[**在这台手机上使用 VPN**](docs/guide.zh-CN.md#在-android-手机上使用-vpn)，以及**在这台电脑上使用 VPN**（[Windows](docs/guide.zh-CN.md#在-windows-电脑上使用-vpn)、[Linux](docs/guide.zh-CN.md#在-linux-电脑上使用-vpn)）。Mac 和 iPhone 应用[还不能连接自己所在的设备](docs/guide.zh-CN.md#在-mac-和-iphone-上使用-vpn)。

| | iPhone、iPad | 安卓 | Mac | Windows、Linux |
|---|---|---|---|---|
| **WireGuard** | [WireGuard](https://www.wireguard.com/install/) | VPN Sync 本身，或 WireGuard | WireGuard | VPN Sync 本身，或 WireGuard |
| **订阅地址**（Reality、Hysteria2、Shadowsocks、TUIC） | Streisand、V2Box、Shadowrocket | VPN Sync 本身（TUIC 除外），或 [Hiddify](https://hiddify.com)、V2Box | Hiddify、Streisand、V2Box | Hiddify |
| **AmneziaWG** | [AmneziaWG](https://amnezia.org) | VPN Sync 本身，或 AmneziaWG | AmneziaWG | AmneziaVPN |
| **OpenVPN** | [OpenVPN Connect](https://openvpn.net/client/) | VPN Sync 本身，或 OpenVPN Connect | OpenVPN Connect | OpenVPN Connect，Linux 上用 `openvpn` |

用哪一种、电视、中国大陆区 App Store：见[应用页面](https://vpnsync.bionicloud.net/zh/apps/)。

## 使用须知

- **隐私：** 通过 SSH 连接你自己的服务器，主机密钥固定。无需在我们这里注册账号，没有遥测。[它还会连接什么](docs/guide.zh-CN.md#隐私与安全)
- **限额**统计 OpenVPN、WireGuard、Reality 和 AmneziaWG 的流量；为服务器开启统计后，也统计 Hysteria2、Shadowsocks 和 TUIC（服务器上要运行一个小程序，约占 20 MB 内存）。暂停对它们全部有效。
- **IP 变化后，** 手机和电视需要重新导入配置文件。使用静态 IP 或动态 DNS 可以避免。
- **删除设备**会吊销它的 OpenVPN 证书，无法撤销。应用会先询问。
- **遇到问题？** `vpn-sync doctor`（在应用中：**工具 → 检查设置…**）会检查这台 Mac 和每台服务器，并告诉你哪里需要处理、怎么处理。
- **应用、菜单或命令：** Mac 应用、`vpn-sync tui` 的终端菜单（有中文）和命令行能做同样的事。[各自在哪里](docs/guide.zh-CN.md#三种用法)
- **IKEv2（IPsec）** 已不再支持。[如果你的服务器仍在运行它](docs/guide.zh-CN.md#ikev2ipsec)

## 这个仓库里有什么

| 文件夹 | 内容 |
|---|---|
| [`app/`](app)、[`shared/`](shared) | Mac 应用，以及它和 iPhone 应用共用的 Swift 代码 |
| [`ios/`](ios) | iPhone 和 iPad 应用 |
| [`multiplatform/`](multiplatform) | Android、Android TV、Windows 和 Linux 应用（Kotlin，Compose Multiplatform） |
| [`vpn-sync`](vpn-sync) | 命令：一个 bash 文件 |
| [`server/`](server) | 应用安装到服务器上的工具，以及附加组件 |
| [`homegate/`](homegate) | “访问家里”背后的小程序（Go） |
| [`tests/`](tests) | 对命令、应用共用代码和服务器工具（在容器里）的测试 |
| [`docs/`](docs) | 指南、工作原理、各个应用的说明，以及这些图片 |
| [`demo/`](demo)、[`examples/`](examples) | 虚构的服务器，用来随便看看，也用来截图；以及一份服务器配置示例 |
| [`install-mac.sh`](install-mac.sh)、[`install-linux.sh`](install-linux.sh) | 从克隆的仓库构建并安装 |
| [`packaging/`](packaging)、[`.github/`](.github) | 发布：签名、Homebrew，以及 GitHub 构建和测试的内容 |

## 了解更多

|  |  |
|---|---|
| [指南](docs/guide.zh-CN.md) | 每项功能、设置、云服务商的密钥、命令行 |
| [工作原理](docs/architecture.zh-CN.md) | 从应用到服务器再到发布 |
| [iPhone 应用](docs/ios-app.md) | 设计与安全说明（英文） |
| [Android、Windows 和 Linux 应用](docs/multiplatform-app.md) | 它是怎样构建的、共用了什么（英文） |
| [电视应用](docs/tv-app.md) | Android TV 和 Google TV 上的应用（英文） |
| [更新](docs/updates.md) | 应用怎样自行更新（英文） |
| [Apple 的商店和公证](docs/apple-release.zh-CN.md) | 付费的 Apple 开发者账号能带来什么 |
| [更新日志](CHANGELOG.md) | 每个版本改了什么（英文） |
| [参与贡献](CONTRIBUTING.md) · [安全](SECURITY.md) | 构建、测试和报告漏洞（英文） |
| [网站](https://vpnsync.bionicloud.net/zh/) | 下载，以及可以在浏览器里试用的玩具版 |

基于 [Nyr](https://github.com/Nyr) 的安装脚本、[Xray](https://github.com/XTLS/Xray-core)、[sing-box](https://github.com/SagerNet/sing-box)、[swift-nio-ssh](https://github.com/apple/swift-nio-ssh)、[Lucide](https://lucide.dev) 和 [ip-location-db](https://github.com/sapics/ip-location-db)。让 Windows 电脑连接 VPN 的部分基于 [WireGuard for Windows](https://git.zx2c4.com/wireguard-windows/about/) 和 [wf](https://github.com/tailscale/wf)，并原样附带 WireGuard 签名的驱动库 `wireguard.dll`，按[它自己的许可证](wintunnel/wireguard-dll-LICENSE.txt)分发，许可证全文随它一起提供；[编进这部分程序的代码的许可证](wintunnel/vpn-sync-tunnel-LICENSES.txt)也一并提供。让 Mac 或 iPhone 自己连接的部分（处于关闭状态，从来没有运行过）基于 [WireGuardKit](https://github.com/WireGuard/wireguard-apple)（MIT 许可证；[许可证全文](apple/WireGuardKit/VPNSyncTunnel-LICENSES.txt)）。Android 应用的 VPN 连接部分包含 [`androidtunnel/LICENSES.txt`](androidtunnel/LICENSES.txt) 和 [`androidopenvpn/LICENSES.txt`](androidopenvpn/LICENSES.txt) 中列出的组件，可在应用的“设置 → 许可证”中查看。这些组件大多采用 MIT、BSD、Apache 和 Boost 许可证，另有一个头文件带 Unicode 声明。采用 Mozilla 公共许可证 2.0 的是：[Xray-core](https://github.com/XTLS/Xray-core)、它的 REALITY 代码和 gopher-luar（原样使用、未作修改），以及 [openvpn3](https://github.com/OpenVPN/openvpn3)（做了[一处小改动](androidopenvpn/patches/openvpn3-nonblocking.patch)）。其中没有任何 GPL 或 LGPL 许可的代码。VPN Sync 本身采用 [MIT 许可证](LICENSE)；它安装的软件沿用各自的许可证。
