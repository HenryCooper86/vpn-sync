# VPN Sync 的工作原理

这是给想修改 VPN Sync、或想核实它做了什么的人看的内部说明。内容包括：什么在哪里运行、应用如何连接服务器、服务器每分钟做什么、订阅和设备自己的页面如何工作、每个机密保存在哪里，以及一次改动如何从拉取请求变成发布版并装到服务器上。
各项功能的作用和用法，见[指南](guide.zh-CN.md)。English: [architecture.md](architecture.md)。

- [整体概览](#整体概览)
- [仓库里有什么](#仓库里有什么)
- [应用如何连接服务器](#应用如何连接服务器)
- [在服务器上](#在服务器上)
- [数据如何流动](#数据如何流动)
- [安全模型](#安全模型)
- [构建、测试和发布](#构建测试和发布)

## 整体概览

VPN Sync 没有自己的服务：没有账号，没有云，没有遥测。一切都只发生在你的设备和你自己的服务器之间。一共有三类机器：

- **你的 Mac、iPhone、Android 手机或 PC**，VPN Sync 在这里运行，通过 SSH 管理服务器。把服务器发送给 Android TV 之后，电视也能管理它们。
- **你的服务器**（任何能用 SSH 登录的 Linux 机器：Lightsail、Hetzner、DigitalOcean、Vultr、腾讯云、阿里云、华为云，或家里的一台机器）。它们运行各种 VPN，以及一小组负责统计、限制和报告的 VPN Sync 工具。
- **连接的设备**（手机、笔记本、电视），使用普通的 VPN 应用：WireGuard、OpenVPN Connect、AmneziaWG、Hiddify、Shadowrocket 等。它们完全不需要 VPN Sync。装了 VPN Sync 的 Android 手机也可以直接用它连接，用 WireGuard、AmneziaWG、Reality、Hysteria2、Shadowsocks 或 OpenVPN：应用通过 SSH 获取自己的配置，并像电视应用一样用自己的 VPN 服务和库建立隧道（[两个库共用一个服务](#android-上一个-vpn-服务里的两个库)）。第一个库（[androidtunnel/](../androidtunnel/README.md)）有三个内核：WireGuard 的代码、AmneziaWG 的代码，以及 Reality、Hysteria2 和 Shadowsocks 所需的那部分 Xray（kind 3）。kind 3 的设置是 JSON，库会严格读取它，再据此构造 Xray 的配置。应用根据服务器的链接生成这份 JSON（[`link/ShareLink.kt` 和 `link/XrayConfig.kt`](../multiplatform/shared/src/jvmShared/kotlin/local/vpnsync/link/)）。`androidtunnel/testdata/xray/` 里的标准样例文件保存着链接及其转换出的设置，Kotlin 测试、Go 测试和服务器测试都用它们。WireGuard 配置保存为机密项 `this.<server>`，其他方式的保存为 `this/<type>/<server>`，所选方式记在设置 `this.types` 里（[详情（英文）](multiplatform-app.md#connecting-this-phone)）。TUIC 仍需要它自己的应用。装了应用的 Linux 电脑也可以，用的是内核自带的 WireGuard（[见下](#linux-电脑上以-root-运行的部分)）；Windows 电脑也可以，用的是 WireGuard 的驱动（[见下](#windows-电脑上以-system-运行的部分)）。Mac 和 iPhone 应用现在还不行：让它们连接的部分（`apple/`，放在 Network Extension 里的 WireGuardKit）只在定义了 `VPNSYNC_TUNNEL` 时才编译，任何下载版本里都没有，只编译过、从来没有运行过，因为给它签名需要付费的 Apple 账号（[到时候的步骤](apple-release.zh-CN.md#有了账号的那一天这台-mac-和-iphone-上的-vpn)）。

```mermaid
flowchart LR
    subgraph you["你管理的地方"]
        mac["Mac 应用"] --> cli["vpn-sync 命令"]
        term["终端（Mac 或 Linux）"] --> cli
        phone["iPhone 和 iPad 应用"]
        kmp["Android、Windows 和 Linux 应用"]
        tv["Android TV 应用"]
    end
    subgraph server["你的每台服务器"]
        tools["服务器工具<br/>/usr/local/sbin/vpn-*"]
        vpns["各种 VPN<br/>OpenVPN、WireGuard、AmneziaWG、<br/>Xray Reality、sing-box 附加组件"]
        sub["HTTPS 文件服务器<br/>订阅和页面"]
        tools --> vpns
        tools --> sub
    end
    cli -- "SSH" --> tools
    phone -- "SSH" --> tools
    kmp -- "SSH" --> tools
    tv -- "SSH" --> tools
    devices["使用普通 VPN 应用的设备"] -- "VPN 流量" --> vpns
    devices -- "HTTPS：订阅、<br/>设置页面、设备自己的页面" --> sub
```

服务器工具是唯一知道如何在服务器上做事的地方。每个客户端，无论是命令、Mac 应用还是手机应用，都向它们提出请求；没有谁直接修改服务器上的文件。所以 Mac 应用、iPhone 应用和 Android/桌面应用能做同样的事，看到的也一致。

## 仓库里有什么

| 文件夹或文件 | 是什么 | 语言 |
|---|---|---|
| `vpn-sync` | Mac 和 Linux 上的命令。同步、设备、限额、服务器、备份、云服务商、`tui` 菜单、本地 `web` 面板和 `doctor` | bash 3.2 |
| `app/` | Mac 应用：一个窗口和一个菜单栏面板。它做的每件事都是运行 `vpn-sync` 命令 | SwiftUI |
| `ios/` | iPhone 和 iPad 应用，自带 SSH 客户端（`ios/VPNSyncPhone/SSH/`，基于 swift-nio-ssh） | SwiftUI |
| `shared/` | Mac 应用、iPhone 应用和演示共用的 Swift 代码：服务器工具输出的解析器、云服务商 API、加密的导出文件、中英文字符串 | Swift |
| `apple/` | 让 Mac 和 iPhone 自己连接的部分，只在定义了 `VPNSYNC_TUNNEL` 时编译，从来没有运行过：WireGuard 的 Apple 库（`WireGuardKit/`）、隧道扩展（`Tunnel/`、`Mac/`、`Phone/`）、应用向系统下达指令的部分（`Engine/`）和应用与扩展共用的部分（`Link/`） | Swift, C, Go |
| `multiplatform/` | Android、Windows 和 Linux 应用以及 Android TV 应用，同一套代码（`shared/`、`androidApp/`、`desktopApp/`、`tvApp/`），自带 SSH 客户端（sshj） | Kotlin, Compose Multiplatform |
| `androidtunnel/` | 让 Android 手机和电视应用连接 VPN 的库，包含 WireGuard 和 AmneziaWG 的代码以及 Xray 的部分代码 | Go, C |
| `androidopenvpn/` | 这两个应用的第二个库：OpenVPN 的客户端内核（openvpn3）和 OpenSSL，以及从 Java 调用它的入口 | C++, bash |
| `wintunnel/` | 让 Windows 应用所在电脑连接 VPN 的 Windows 服务，基于 WireGuard 自己的隧道代码和签名驱动 | Go |
| `homegate/` | 让这台 Mac 充当“访问家里”中家里那一端的程序 | Go |
| `server/` | 所有要放到服务器上的东西：`install.sh`、`bin/` 里的工具、`lib/` 里的库、`addons/` 里的附加组件、`systemd/` 里的 systemd 单元 | bash, Python |
| `install-mac.sh`, `install-linux.sh` | 把命令和服务器安装包放到这台电脑上，并构建 Mac 应用 | bash |
| `packaging/` | Homebrew 的 formula 和 cask | Ruby |
| `demo/` | 用于截图和 Mac 应用按钮测试的虚构服务器 | Swift |
| `tests/` | 所有被测试的内容；见[构建、测试和发布](#构建测试和发布) | Python, bash, Swift |
| `docs/` | 指南、手机应用说明和本文件 | Markdown |

## 应用如何连接服务器

有两条路径，最后都到达同样的服务器工具。

**Mac 应用运行命令。** 每个操作它都用相应的参数启动 `~/.local/bin/vpn-sync`（`app/VPNSync.swift` 里的 `runCLI`），并显示命令的输出。所以应用做的一切都能在终端里做，应用、`tui` 菜单和命令保持一致；`tests/test_cli.py` 和按钮测试会检查这一点。

**手机和桌面应用自己使用 SSH。** iPhone 应用（swift-nio-ssh）和 Android/Windows/Linux 应用（sshj）登录服务器，以 `sudo -n /usr/local/sbin/<tool>` 直接运行工具（以 root 登录时不加 sudo）。服务器设置好之后不再需要 Mac；Mac 通过一个加密文件把它的服务器交给 iPhone（`vpn-sync iphone`）。

**命令**用 OpenSSH 登录：只用密钥（`BatchMode`、`IdentitiesOnly`），服务器的主机密钥固定在它自己的 `~/.config/vpn-sync/known_hosts` 里，并设置 `StrictHostKeyChecking=yes`，每台服务器共用一个连接，保持两分钟（`ControlMaster`）。找服务器时，它依次尝试：服务器设在另一台后面时，经由那台连接它的内网 IP（`JUMP`，一个 SSH `-W` 跳转）；上次看到的 IP；配置的地址；云服务商给出的地址；VPN 隧道地址。每个地址都先试常用的 SSH 端口，再试第二个。

### Android 上一个 VPN 服务里的两个库

Android 手机和电视应用只有一个 `VpnService`，即 `TunnelService`，背后有两个原生库：Go 写的那个（[androidtunnel/](../androidtunnel/README.md)）负责 OpenVPN 以外的所有方式，C++ 写的那个（[androidopenvpn/](../androidopenvpn/README.md)）负责 OpenVPN。C++ 库不带自己的运行时，所以两个库可以在同一个进程里。`AndroidTunnel.kt` 同一时间最多保有一条隧道，建立和拆除都在同一把锁下进行，所以一个库里还有隧道时，另一个库不会拿到新的。任何连接开始之前，tun 就已经建好。Go 库的几种方式用的就是最终的 tun。OpenVPN 的 tun 应该是什么样要由服务器说了算，所以先建一个占位的 tun：它接走全部 IPv4，但没有人读它（`TunSpec.meanwhile`；它完全不含 IPv6，所以 Android 会直接拒绝 IPv6；带 IPv6 的服务器随后会给出自己的）。真正的 tun 在占位的还在时建好。之后服务器给出另一个地址时（例如改走 TCP 端口），Android 会用新的 tun 替换旧的，在几毫秒里可能有数据包漏到外面：每毫秒发一个包的测试中漏出 1 到 8 个，只有 Android 自带的阻止功能能挡住。应用对交给 openvpn3 的每个 tun 都另留一个编号（`dup`）。所以已经连上的连接彻底结束、openvpn3 关闭自己的编号时，tun 仍然在，没有人读它，也没有流量漏出去，直到断开，或有另一条隧道接替它。`LinkStats.over` 把这一点告诉模型，模型显示**没有应答**和原因。第一次连接就彻底失败时，连接直接结束。能结束这种保持状态的有：连接成功；另一种方式的隧道已经建好；断开；**重新获取配置**或更换密钥（会先提醒）；停止使用，或移除服务器，或从服务器上移除这台设备；打开了相应设置、又没有打开 Android 的始终开启的 VPN 时，连上受信任的 Wi-Fi（`Away.kt`）；以及另一个 VPN 应用。重新获取的配置，以及这种状态结束之后的任何连接，都算第一次连接。

设置 `this.reached`（`tv.reached`）表示连接曾经连上。Android 结束应用并重新启动它时，或设备重启后应当连接时，OpenVPN 会先建空的 tun（`LinkEngine.shutAgain`），然后才读取配置、查服务器的域名。配置无法读取时，仍保持这种状态，并以此为原因。其他方式没有这一步：服务器写的是地址时，隧道一建好就没有流量能出去，而隧道马上就会建好；写的是域名时，先照常查域名，查到之前所有流量都不经过 VPN。如果在这种状态下换了另一种方式，找不到它的服务器的域名，随后应用被结束，那么应用回来后不再处于这种状态。对 OpenVPN 来说，只有一件事在空的 tun 之前：设备的时钟早于服务器上次应答的时间时，先等时钟校准，最多 2 分钟，这期间所有流量都不经过 VPN，因为 tun 不通向任何地方时，Android 的网络时间也进不来（在模拟器上试过）。凡是让应用处于关闭状态的操作，都会清除这个设置。

从这种状态出发，无论接下来是哪台服务器、哪种方式、选了哪些应用，应用自己做的任何事都不会放开它（`LinkEngine.shut`、`OneTunnel.shut`）。库停下，tun 留着。这一直管到下一条隧道为止。OpenVPN 的隧道在连上之前都保持这种状态。Go 库的几种方式没有这种状态：其中一种的隧道一建好，不管有没有应答，就是那种方式的连接。隧道还在时没有流量漏出去，但在那之后的选择就是普通的切换，和任意两种方式之间一样：域名通过这条隧道去查，查不到就拆除隧道，所以可能有几秒钟流量漏出去，**重新获取配置**也不会先提醒。

服务器的域名没法通过一个不通向任何地方的 tun 去查，所以改在 VPN 下面的网络上查（`Network.getAllByName`）。Android 允许作为 VPN 的应用自己这样做，其他应用的数据包不会因此出去。每个网络上 5 秒内查不到时，用这个域名上次解析到的地址，在应用运行期间有效（`TunSpec.kt` 里的 `Names`）；没有这样的地址、域名服务器又一直不回应时，应用连试几次，约 50 秒后显示找不到域名。在这种状态下，域名可以指向哪里，与该方式平时的规定相同：在电视上，WireGuard 或 AmneziaWG 的服务器可以在家庭网络里，其他方式的不可以。

处于这种状态并反复尝试时，应用每秒一次、并在每次尝试之前，查看自己的 tun 是否仍是当前的 VPN（`LinkModel.up`）。向 Android 请求 VPN 会把它从别的应用手里夺过来，所以一旦另一个 VPN 应用接管，就不再请求：这种状态随之结束，应用会说明另一个应用已接管，在你点按连接之前不再尝试；打开了**离开受信任的 Wi-Fi 时自动连接**时，到了下一个未受信任的网络，如果那时没有其他 VPN 在连接，也会连接。这一查看也会得知始终开启的 VPN 是否打开，因此那时受信任的 Wi-Fi 不会结束这种状态，通知也不提供断开。

查询无法中止，所以它有自己的线程，不再需要时就由它去。断开，或期间要求的任何别的操作，都会取消这次连接（`LinkEngine.callOff`）：tun 立即拆除（测试中为按下后 0.05 到 0.4 秒），之后才到的结果不会启动任何东西。如果现有的 tun 已经接走所有应当使用 VPN 的应用，openvpn3 就从它开始，这样 Android 只替换一次，换成服务器自己的 tun。中途出任何错，tun 都留在原处。在模拟器上每毫秒发一个包时，漏出去的有：

| | 数据包 |
|---|---|
| 保持这种状态，以及没有成功的**连接**：证书不对、域名不存在、域名服务器停了 | 0 |
| 成功的**连接**，用 OpenVPN 或 WireGuard | 3 到 10 个，Android 替换时 |
| 同上，但使用 VPN 的应用比之前少 | 89 个；没有成功时为 0 |
| 使用 VPN 的应用比之前多 | 80 个，没有成功时也一样：这些应用立即被接入 |
| 应用的进程被结束，到 Android 重新启动它为止 | 1,658 个；半秒到两秒 |
| 从那时起，使用 OpenVPN，保持这种状态，且找不到域名 | 0 |
| **重新获取配置**（会先说明），服务器在半秒内回应 | 1,028 个 |

应用不同时，Android 无法一步完成替换，所以需要约十分之一秒。只有 Android 自带的阻止功能能堵上这些空隙。

如果因为对 Android 的某个调用卡住而无法停止 openvpn3，在它放手之前，任何方式的隧道都不会建立，因为那个调用建出的 tun 会取代新的（`OneTunnel.kt`）。openvpn3 自己从不放弃，所以由应用计时（`OpenVpnLink.kt`）：第一次应答等 15 秒，配置里有两个或三个地址时等 27 或 39 秒；已经连上的连接重新建立时，也等这么久。之后应用显示**没有应答**，库继续尝试，直到断开。

### Linux 电脑上以 root 运行的部分

Linux 应用以你的身份运行。要让电脑自己连接 VPN 需要 root，为此只有一个辅助程序 `vpn-sync-link`（`multiplatform/desktopApp/linux/link/`）。`.deb` 和 `.rpm` 自带它；`.tar.gz` 里的应用用你的密码安装它。

| 文件 | 是什么 |
|---|---|
| `/usr/lib/vpn-sync-link/vpn-sync-link` | 辅助程序：`up`、`down`、`start on\|off`、`trust on\|off`、`network`、`boot`、`remove` 都以 root 运行；`here`（当前是哪个网络）不需要 |
| `/usr/share/polkit-1/actions/local.vpnsync.link.policy` | 谁可以用 `pkexec` 运行它：任何人，但需要管理员密码。在屏幕前输入后，几分钟内不会再问 |
| `/usr/share/polkit-1/rules.d/50-local.vpnsync.link.rules` | 例外：坐在屏幕前的管理员（`sudo` 或 `wheel` 组的成员）完全不会被询问 |
| `vpn-sync-link-block.service`、`vpn-sync-link.service` | 先在有网络之前生效的阻止，然后是隧道；只有**这台电脑启动时自动连接**打开且处于连接状态时才启用 |
| `90-vpn-sync-link`，在 NetworkManager 的 dispatcher 脚本里 | 网络出现或消失时由 NetworkManager 以 root 运行；在辅助程序自己负责连接或阻止生效期间，它启动 `network`，不传递任何内容 |
| `/var/lib/vpn-sync-link/` | 仅 root 可读：配置、选项、服务器上次的地址、受信任的 Wi-Fi 名称 |
| `/run/vpn-sync-link/status` | 所有人可读：连接状态，不含机密 |

- **谁能做什么。** 连接、阻止和它们的移除对使用这台电脑的所有人都有效，所以要求和 Ubuntu 上 NetworkManager 的全系统连接一样：需要管理员。坐在屏幕前的管理员不会被询问；屏幕前的其他人需要管理员密码，通过 SSH 登录的所有人也需要，包括管理员。0.106 之前的 polkit（Ubuntu 22.04）不读取这条规则：在那里，`.deb` 用旧版 polkit 自己的格式写入同样的内容（`/var/lib/polkit-1/localauthority/10-vendor.d/local.vpnsync.link.pkla`）；使用 `.tar.gz` 时则所有人都会被询问。
- **它不信任收到的任何内容。** 你的任何程序都可以调用它，所以它按一份很短的键名列表读取配置，检查每个值，再写出一份新的：`PostUp` 行会成为以 root 运行的命令，因此会被拒绝。Wi-Fi 名称可以由附近的任何人随意取，所以以十六进制传递和保存，并且只用来比较。
- **隧道**是 NetworkManager 的一个连接，保存在 `/run`；没有运行 NetworkManager，或者它被设置为不管理网络时（以服务器方式安装的 Ubuntu），由 `wg-quick` 建立。网络关闭再打开后，NetworkManager 会恢复它；`wg-quick` 的路由规则带有标记，systemd-networkd 不会动它们。
- **阻止**是 nftables 里一张单独的表（`inet vpn_sync_link`）。它只放行隧道、隧道发往服务器的数据包、DHCP 和寻找路由器的流量，从 `up` 到 `down` 一直存在，不管隧道或应用怎样。`nftables.service` 在启动、重新加载或停止时会清空整个防火墙；随后 systemd 会运行辅助程序，片刻之后重新加上阻止（`/run/systemd/system/nftables.service.d/90-vpn-sync-link.conf`，只在阻止生效期间存在）。状态文件在阻止生效之前就写入 `block=yes`，直到它被解除。只有 `nft` 能解除阻止，所以安装包依赖 `nftables`；如果它还是不见了，`down` 和 `remove` 会以 12 结束并说明情况，重启电脑即可解除阻止。
- **IPv6**：配置里有 `::/0` 时，IPv6 只会走隧道，否则哪里也去不了；即使用 sysctl 关闭了 IPv6 也是如此，因为 NetworkManager 和 systemd-networkd 会为它们设置的网络接口重新打开它。
- `down` 在没有网络、服务器不可用时也能用，并把路由、规则、防火墙和域名设置恢复原样。

### Windows 电脑上以 SYSTEM 运行的部分

Windows 应用以你的身份运行。要让电脑自己连接 VPN，只有一个程序 `vpn-sync-tunnel.exe`（[wintunnel/](../wintunnel/README.md)）：它既是一个以 SYSTEM（Windows 自身使用的账户，拥有全部权限）运行的 Windows 服务，也是应用用来安装它、告诉它做什么的几个命令。服务名叫 **VPN Sync Tunnel**（`WireGuardTunnel$vpnsync`）。隧道用的是 WireGuard 自己的服务代码和签名驱动 `wireguard.dll`。

| 位置 | 里面是什么 | 谁可以 |
|---|---|---|
| `C:\Program Files\VPN Sync Tunnel` | 程序、驱动和它的许可证、编进程序里的代码的许可证、连接状态（`status`）、对上一个请求的答复（`result`） | 管理员可写，所有人可读 |
| 其中的 `…\Data` | 配置、日志、安装它的人是谁 | SYSTEM 和管理员 |
| 其中的 `…\Requests` | 投递文件夹：发给服务的请求 | 安装它的人可写可读；SYSTEM 和管理员 |
| 服务本身 | | 安装它的人可以启动和停止；只有管理员能修改 |

- **为什么让它以 SYSTEM 运行是安全的。** `install` 弹出一次 Windows 的权限询问，然后把正在运行的程序和驱动复制到 Program Files，驱动只有校验和与内置的一致才复制。之后只有安装它的人能启动、停止服务，并把配置交给它。它按一份很短的检查过的值列表重新写出配置（`PostUp` 之类会被拒绝），从不运行其中的命令。它只从自己的文件夹加载驱动，且校验和必须一致。在 Windows 询问*之前*就被掉包的程序，无法与正确的程序区分开：只有签名能分辨，而它没有签名。
- **应用怎样交出配置。** 应用以当前用户身份运行 `connect`，配置通过标准输入传入，从不出现在参数里。这个命令把请求文件放进投递文件夹，并启动服务。服务在没有别人打开该文件时打开它一次，检查它属于谁、确实是个文件、没有第二个名字，读取后删除。不符合要求的留在原处并记入日志，下一个请求会取代它。改动任何已建立的连接之前，先检查配置，并按电脑下次启动时的读法读回一遍。被拒绝的配置不会影响原有连接。`connect`、`disconnect` 和 `start` 在 75 秒内给出答复；应用等 90 秒。
- **投递文件夹为什么守得住。** 这是 SYSTEM 与没有它那种权限的人能改动的东西相遇的地方。通向它的路径上任何一段都不能是链接：服务从磁盘的第一层文件夹开始打开它，不跟随任何链接，里面的文件则在这个打开的文件夹里按名字打开。文件夹里有一个只有管理员能删除的文件，使那个人无法把文件夹本身变成链接。`install` 每次重新创建这个文件夹；如果通向 Program Files 要经过链接，它会拒绝安装。里面的任何东西都不会留到下次重启时删除。
- **阻止**是 WireGuard 自己的：当配置的 `AllowedIPs` 里有完整的 `/0` 时，它在 Windows 的过滤器里加上阻止。开启阻止时服务就交给它这样的值，否则交给它两个半段。旁边还有本程序自己的一组规则，它随进程存在而存在：WireGuard 的规则随隧道消失，这一组要等下一条隧道建好才消失。它们只放行这台电脑与自身的通信、隧道、服务本身（而不是它的程序的任何一次运行）、DHCP 和寻找路由器。服务每十秒检查一次这些规则是否还在 Windows 的过滤器里；不在的话，它像崩溃一样结束，再被重新启动。WireGuard 的服务出错结束时，仍在阻止的进程会重新启动服务，最多尝试 45 秒。进程被强行结束时，在 Windows 启动下一个进程之前（大约一秒）没有任何阻止。没有让所有流量都走 VPN 的配置，在开启阻止时会被拒绝。
- **IPv6 和域名。** 所有 IPv4 都走 VPN 时，所有 IPv6 也走 VPN，反过来也一样。没有阻止时，域名查询仍然只发给配置里的 DNS 服务器。
- **启动时**，服务随 Windows 一起启动，早于任何人登录；没有可连接的内容时立即结束。开启**这台电脑启动时自动连接**时，它用保存的配置连接；在那之前没有任何阻止。没有阻止时，它先重新查询服务器域名；有阻止或查询不到时，沿用原来的地址。Windows 还没为新网络适配器准备好时，它最多再试三次；出错的服务由 Windows 再次启动。
- **应用不在了的时候。** 电脑启动时，以及服务在无事可做的情况下被启动时，它查看安装它的应用是否还在；连接期间不查。**不在了**（应用或它的文件夹没有了，而再上一层文件夹还在）：它不连接，所以什么都不阻止，并移除自己，即使开着**这台电脑启动时自动连接**。**无法判断**（缺的不止这些、所在磁盘不在、某处无法查看；用户文件夹可能要到登录时才从另一台电脑或一个单独的文件里出现）：这次启动它不连接，保留配置，什么都不移除。在这样的电脑上，只要启动时文件夹还不在，开机自动连接就不起作用；应用删掉之后，只能用 `remove` 移除服务。开着 Windows 的快速启动时，**关机**对服务来说不算重新启动。
- **它怎样移除自己。** `remove`（在 Windows 询问权限之后），以及应用不在时的服务自己：停止并删除服务，卸掉 WireGuard 的驱动（除非别的 WireGuard 还需要它），删除文件夹。正在使用的文件（例如服务移除自己时它自己的程序）会移进旁边的 `VPN Sync Tunnel.old-…` 文件夹，在下次重启时删除。只有这样移走的文件才会登记为重启时删除，所以重启之前重新安装也是安全的。`remove` 之后，Windows 里停止状态的 `WireGuard` 驱动条目会留下。

**工具的输出**是一种简单的按行协议：每行一条记录，用制表符分隔，开头是一个大写单词。例如 `vpn-update status` 输出的内容里有

```
TOOLS	1.24.0
UPDATE	xray	Xray	26.10.2	26.11.9	1	urgent
```

`vpn-status` 持续输出 `SNAPSHOT`、`WG`、`OVPN`、`USAGE`、`LIMIT`、`PAUSED` 等行，并以 `END` 结束一份快照；`vpn-status --watch 3` 每 3 秒再发一份，实时视图用的就是它。每个工具的头部注释定义了它的各种行和退出码（64 用法错误，65 被拒绝，66 未安装，69 没有响应，70 失败，75 忙）。`shared/` 里的 Swift 解析器（`Snapshot.swift`、`UsageModel.swift`、`Report.swift`、`Upkeep.swift`）和它们对应的 Kotlin 版本读取这些输出。需要脚本处理时，命令也能输出 JSON（`--json`）。

**版本。** 服务器工具有自己的版本（`server/lib/VERSION`，在服务器上是 `/usr/local/lib/vpn-sync/VERSION`）。每个客户端都知道自己构建时对应的版本（`shared/ServerTools.swift`、`ServerTools.kt`），并在服务器的工具更旧或更新时告诉你。

## 在服务器上

`install.sh` 以 root 身份运行。它用 Nyr 的安装脚本安装 OpenVPN 和 WireGuard（固定到某个提交，运行前核对 SHA-256，由 `expect` 驱动），已有时保留原样，然后复制工具并启用定时器。其他 VPN 之后用各自的工具添加。

| 什么 | 怎样运行 |
|---|---|
| OpenVPN, WireGuard | Nyr 的 road-warrior 设置：`openvpn-server@server`、`wg-quick@wg0` |
| VLESS + Reality | Xray，`xray.service`，由 `vpn-reality` 设置 |
| Hysteria2, Shadowsocks 2022, TUIC | sing-box，每个一个 `vpnsync-<id>.service`，以 `nobody` 运行，由 `vpn-addon` 管理 |
| AmneziaWG、AdGuard Home、Netdata、Pocket ID、fail2ban、swap、BBR、自动安全更新 | 附加组件，`vpn-addon install <id>` |
| 工具 | `/usr/local/sbin/vpn-*`，库在 `/usr/local/lib/vpn-sync/` |
| 设置 | `/etc/vpn-sync.conf`、`/etc/vpn-sync/`（附加组件、订阅、提醒、动态 DNS、IPv6、第二个 SSH 端口） |
| 状态 | `/var/lib/vpn-sync/`（用量、24 小时报告、提醒状态、维护），`/var/lib/vpn-sync-sub/`（订阅的网站根目录） |

**自动运行的内容：**

| 单元 | 何时 | 做什么 |
|---|---|---|
| `vpn-usage.timer` | 每分钟 | `vpn-usage collect`（统计、执行限额、暂停和上网时段），然后 `vpn-report collect`（连接和掉线，以及每台设备正在几个地方使用），再 `vpn-notify check`（提醒） |
| `vpn-endpoint-sync.timer` | 每 15 分钟 | 服务器的公网 IP 变化时重写配置文件里的地址，并更新动态 DNS |
| `vpn-upkeep.timer` | 每天 | `vpn-update check`：Xray 和 sing-box 是不是最新，有没有待装的安全更新或待重启。不做任何更改 |
| `vpnsync-sub.service` | 一直运行，订阅开启时 | 订阅和页面的 HTTPS 文件服务器 |
| `vpnsync-sub-renew.timer` | 每 6 小时 | 证书到期时续期 Let's Encrypt 证书，写出文件，并在代码更新后重启文件服务器 |
| `vpnsync-count.service` | 一直运行，统计开启时 | 按设备统计 sing-box 附加组件的流量 |
| `vpnsync-ssh.service` | 一直运行，第二个 SSH 端口开启时 | 另一个端口上的第二个 sshd，与主 sshd 保持一致 |

## 数据如何流动

### 同步：把配置文件放到 Mac 上

`vpn-sync`（或 **Sync Now**）找到服务器，IP 变化时修正配置文件里的地址，并把每台设备的配置文件复制到 `~/Desktop/<server>-<ip>/`（OpenVPN、WireGuard、Reality、链接）。它还会重写已经保存在 OpenVPN Connect 里的配置文件，让它们跟上服务器的新 IP。`--check` 只查看，不做更改。

### 用量、限额和暂停

```mermaid
flowchart LR
    t["vpn-usage.timer<br/>每分钟"] --> c["vpn-usage collect"]
    c --> r1["读取计数器：<br/>OpenVPN 状态、WireGuard、<br/>Xray 统计、AmneziaWG、<br/>sing-box 经由 vpnsync-count"]
    r1 --> d["把变化加到<br/>日、小时和每台设备的<br/>小时文件里"]
    d --> e{"已暂停、过了最后一天、<br/>超过限额、在上网<br/>时段之外？"}
    e -- "是" --> b["阻止该设备：<br/>防火墙链 VPNSYNC-BLOCK；<br/>从 Reality 和 sing-box 中<br/>移除，直到恢复"]
    e -- "否" --> u["放行"]
    d --> s["订阅信息文件<br/>（还剩多少、设备自己的页面）"]
    c --> rep["vpn-report collect"] --> n["vpn-notify check<br/>ntfy、Telegram、Webhook"]
```

- 统计数据在 `/var/lib/vpn-sync/usage/`：每天一个文件（`day-YYYY-MM-DD.tsv`），每小时一个，每台设备每小时一个，另有 `seen.tsv`（设备上次用的是哪种 VPN，从什么时候开始）。小时文件 2 天后删除，日文件 400 天后删除。`vpn-usage history` 把日文件加总：每一天，以及每台设备的每个月。应用据此算出趋势（`UsageHistory`），Swift、Kotlin 和命令三处算法相同（`tests/parity/history.txt`）。
- 限额按天或按月，按设备或按人员（其所有设备之和），超过时提醒或暂停。最后一天、上网时段（最多 7 条规则，按所有者的时区）和手动暂停的工作方式相同。每次运行都重新计算，顺序是：手动暂停、最后一天、限额、上网时段、同时使用的地方。
- 同时使用的地方：`vpn-report collect` 把最近 30 分钟里看到每台设备的情况（只有网络）记在 `/var/lib/vpn-sync/report/places.json`，并每分钟用计数结果替换旁边的 `places.tsv`。下一分钟的 `vpn-usage collect` 把它和上限（`/var/lib/vpn-sync/usage/` 中的 `places.tsv` 和 `pplaces.tsv`）比较，进行中的暂停记在 `places-held.tsv`，超出上限的记在 `places-over.tsv`（`vpn-notify` 读它）。超过 3 分钟的旧计数不会暂停任何人。Reality 的时间来自 Xray 的在线列表，附加组件的网络来自 `vpnsync-count`。
- 暂停不会吊销任何东西：设备的 VPN 地址会被放进 `VPNSYNC-BLOCK` 链丢弃，这条链在 `FORWARD` 中排第一，IPv4 和 IPv6 都是如此。在 Reality、AmneziaWG 和 sing-box 附加组件上，设备会从运行中的配置里移除，直到恢复。
- 限速是 WireGuard 和 OpenVPN 上的 `tc` policer。
- `vpn-notify` 通过 ntfy、Telegram 或 Webhook 发送提醒：VPN 故障或恢复、重启、新 IP、内存或磁盘超过 90%、暂停、最后一天临近、证书或动态 DNS 问题、被监视的服务器停止响应。发送失败的会重试一天。一台服务器可以监视其他服务器（`vpn-notify watch`），也可以发送心跳。

### 订阅、设置页面和设备自己的页面

订阅开启后，服务器用 `lego` 为它的 IP（或它的动态 DNS 域名）获取 Let's Encrypt 证书，`subserve.py` 以自己的无特权用户提供 HTTPS，默认在 TCP 8446。它响应三类地址，每个地址里都带一个机密：

| 地址 | 是什么 | 它的密钥 |
|---|---|---|
| `/s/TOKEN` | 订阅：设备的 VLESS + Reality、Hysteria2、Shadowsocks 和 TUIC 链接，或为需要它的应用提供的 Clash 配置 | 43 个随机字符。它包含设备的 VPN 密钥，要像密码一样对待；`vpn-sync sub <server> rotate <device>` 会替换它 |
| `/p/TOKEN` | 一次性设置页面：适合所打开系统的应用、配置文件和二维码、“添加到 Hiddify” | 按一下按钮才会打开（所以聊天预览不会用掉它），之后 15 分钟内仍可读取。除非另行设置，24 小时后过期 |
| `/u/PAGE` | 设备自己的页面：是否在使用、为什么被暂停、还剩多少、今天和最近 30 天的用量，以及服务器主人的留言和联系方式（网站根目录里的 `notice.json`） | 由订阅令牌单向派生（SHA-256），无法还原成令牌。只能打开这个页面，不能用 VPN |

```mermaid
sequenceDiagram
    participant D as 设备上的应用（如 Hiddify）
    participant S as 你的服务器上的文件服务器
    participant U as vpn-usage（每分钟）
    U->>S: 信息文件：已用、总量、最后一天、页面数据
    D->>S: GET /s/TOKEN
    S-->>D: 链接或 Clash 配置<br/>subscription-userinfo: upload, download, total, expire<br/>profile-web-page-url: https://…/u/PAGE<br/>support-url: 主人的联系方式
    D->>S: GET /u/PAGE（使用者打开它时）
    S-->>D: 设备自己的页面（没有脚本，每分钟更新）
```

网站根目录里的文件以每个令牌的 SHA-256 命名，而不是令牌本身，日志里也不会写入任何令牌。

### 提醒、维护和其他

- **维护：** `vpn-update check`（每天）和 `vpn-update apply`（你点**更新**时）：新的 Xray 或 sing-box 发布版会被下载，用 GitHub 的 SHA-256 校验，先试用，无法启动就回滚。安全更新来自系统的软件包管理器。
- **备份：** 服务器上用 `vpn-backup`；命令在你的电脑上加密这份副本（AES-256 配合 HMAC-SHA256，密钥由口令经 PBKDF2 得出），也可以每小时自动做一次。
- **动态 DNS**（DuckDNS、Cloudflare、自己的域名）、**IPv6**、**第二个 SSH 端口**、**安全审计**（`vpn-audit`、`--harden`）和**服务器互相监视**，各自是服务器上的一个工具。
  用自己的域名时（`vpn-ddns set own`），`/etc/vpn-sync/ddns.conf` 里没有令牌，`update` 只查询域名，域名没指向服务器时以状态 1 退出。这时 `vpn-notify` 发送 `ddnsown` 提醒，IP 刚变化时则发送 `ipown`；域名重新指向服务器时再说一次。
- **隐私**（`vpn-privacy`）：隔离设备、阻止访问云服务商元数据地址的防火墙规则，通过 TLS 转发的 DNS，以及系统日志保留多久。各自是一个开关，都可以撤销。
- **访问家里**（`vpn-home`）：一个单独的 WireGuard 接口（`wghome`），由家里的设备主动连接；代表共享设备的地址（10.80-111.77.0/24）；只让指定的设备通过、不允许反向连接的防火墙规则；以及只向这些设备回答 `.home` 名字的解析器。家里那一端：Linux 上是一个脚本，Mac 应用里是 `homegate/`（把 WireGuard 和网络栈放进一个程序，不需要 root），或路由器自带的 WireGuard。
- **两台服务器串联**（`vpn-relay`）：第一台服务器把设备的 WireGuard 数据包转发到第二台的端口，自己没有密钥；设备的配置文件写的是第一台的地址和第二台的密钥。域名指向变化时，一分钟内跟上。
- **更强的伪装**（`vpn-addon strong`）：第二个 AmneziaWG 接口，使用 3.1 版的设置（1.19 之前建立的服务器在更新前仍是第 2 版），与第一个并存。
- **选择网站**（`vpn-sub sites`）：写在一台设备的订阅的 Clash 配置里的规则，由 `lib/subrender.py` 生成。
- **自动连接：** `vpn-sub invite --auto` 生成一个设置页面，其中有给 WireGuard 应用的描述文件，按需连接的规则写在里面（`lib/subauto.py`）。设备何时连接，不由服务器决定。
- **我受到保护了吗？** 只在应用里、在设备上运行：向两个公共服务询问它们看到的地址，并查出访问 DNS 服务器走的是哪个网络接口。
- **云服务商：** 应用向 Lightsail、Hetzner、DigitalOcean、Vultr、腾讯云、阿里云或华为云查询服务器的地址、流量额度和防火墙，也可以停止和启动服务器；Mac 应用和命令还可以创建和删除服务器。VPN Sync 只会移除它自己添加的防火墙规则。

## 安全模型

**机密保存在哪里：**

| 机密 | Mac | iPhone 和 iPad | Android | Windows、Linux | 服务器上 |
|---|---|---|---|---|---|
| SSH 密钥 | `~/.config/vpn-sync/keys/`（仅你可读） | 钥匙串，仅限这台设备，解锁时可用 | 由 Android Keystore 包裹；应用私有存储 | 凭据管理器；Secret Service（或只有你能读的文件） | 你的公钥在 `authorized_keys` 里 |
| Lightsail 密钥、服务商令牌 | 钥匙串；通过输入交给 curl，从不出现在命令行里 | 钥匙串 | 同 SSH 密钥 | 同 SSH 密钥 | 不在服务器上 |
| 备份口令 | 钥匙串 | 没有 | 没有 | 没有 | 没有 |
| 订阅令牌 | 需要时向服务器询问 | 同左 | 同左 | 同左 | `/etc/vpn-sync/sub/tokens.tsv`（仅 root） |
| 设备的 VPN 密钥 | 在你同步到桌面的配置文件里 | 显示时从服务器读取 | 同左 | 同左 | 在每个 VPN 的配置里 |

- **应用会上锁：** Mac 上用触控 ID 或密码，iPhone 上用 Face ID，Android 上用生物识别提示，Windows 上用 Windows Hello。电视在更改前会询问 PIN 码。
- **自己连接 VPN 的 Linux 电脑**把它的 WireGuard 配置保存在应用存放 SSH 密钥的地方；从**连接**到**断开**（以及设为自动连接期间），还会在 `/var/lib/vpn-sync-link` 里另存一份，仅 root 可读。如果电脑在连接时断电或关机，这份配置连同其中的密钥会留在那里，即使没有设为启动时连接：直到下一次**断开**，或者应用被移除。
- **自己连接 VPN 的 Windows 电脑**把它的 WireGuard 配置保存在应用存放 SSH 密钥的地方；连接期间（或设为自动连接期间）还会在 `C:\Program Files\VPN Sync Tunnel\Data` 里另存一份，只有 SYSTEM 和管理员能打开。**断开**会删除这份副本。电脑关机时仍在连接、又没有设为启动时连接的副本，在服务下次启动时删除。
- **电视**把自己的配置，以及发送给它的服务器的 SSH 密钥，保存在应用的私有存储里，由 Android Keystore 加密保护；它不会拿到云密钥。
- **主机密钥会被固定**，在添加服务器时完成；密钥变化会阻止所有连接，直到你信任新的密钥（**Fetch New Host Key…**）。iPhone 从 Mac 的导出里得到固定好的密钥；Android 和桌面应用在第一次连接时显示指纹并固定它。
- **iPhone 导出**用口令加密（AES-GCM），口令只显示一次。从 Mac 应用导出时，只有你勾选了才带上 Lightsail 密钥或服务商的令牌；`vpn-sync iphone` 默认带上已保存的，加 `--no-key` 则不带。
- **一个机密能打开什么：** 订阅地址或设置链接会把 VPN 交给持有它的人；设备页面的地址只显示该设备的用量，别的什么都没有；本地的 `vpn-sync web` 面板只监听 127.0.0.1，并且带一个每次启动都会更新的密钥。
- **下载都会校验：** Nyr 的安装脚本固定到某个提交并核对 SHA-256；Xray、sing-box、lego、Pocket ID 和 AdGuard Home 按它们 GitHub 发布版里公布的 SHA-256 核对（能发现损坏或被替换的下载，但发现不了本身被篡改的发布版）。AmneziaWG 通过系统的包管理器从它的软件源安装。
- **在服务器上**，含有机密的文件仅 root 可读（以 umask 077 写入）；`vpn-audit --harden` 还会在已设置密钥登录时关闭 SSH 密码登录。24 小时报告只保留设备所在的 /24（或 /48）网段，不保留它的地址。
- **离开你的设备的内容：** 通往你的服务器的 SSH；你的云服务商的 API；每天一次向 GitHub 的 API 询问最新版本号（可以关闭）；Let's Encrypt；一个 IP 查询服务；你的动态 DNS 提供商；你的提醒服务。除此之外没有别的。完整列表见指南的[隐私与安全](guide.zh-CN.md#隐私与安全)。

如何报告问题：[SECURITY.md](../SECURITY.md)。

## 构建、测试和发布

```mermaid
flowchart LR
    pr["拉取请求"] --> ci["Tests 工作流"]
    ci --> m["main<br/>（只接受拉取请求，<br/>必需的检查通过）"]
    m --> rel["GitHub 发布版 vX.Y.Z"]
    rel --> rw["Release 工作流：<br/>Mac zip 和 dmg、APK（手机、电视）、<br/>Windows msi、Linux deb、rpm、<br/>tar.gz（x64、arm64）、SHA256SUMS"]
    rw -.->|据此更新| site["网站下载页面"]
    rw -.->|据此更新| brew["Homebrew tap"]
    m --> mac["你的 Mac：install-mac.sh"]
    mac --> srv["你的服务器：<br/>vpn-sync update SERVER tools"]
    m --> ios["iPhone：在 Xcode 中从源码构建"]
```

**代码扫描**（`.github/workflows/codeql.yml`）是 GitHub 的 CodeQL，检查工作流、C、Go、Kotlin、Python、Ruby 和 Swift：每个拉取请求、每次推送到 `main`，以及每周一次；结果在 GitHub 的 **Security** 页面。Kotlin 和 Swift 在那里用本项目自己的步骤编译，所以 GitHub 代码扫描的“默认设置”保持关闭。Swift 需要 Mac，因此拉取请求只有在改动 Swift 时才扫描它。

**测试**（`.github/workflows/tests.yml`）在每个拉取请求和每次推送到 `main` 时运行。`main` 只接受拉取请求，并且要求 `server`、`mac` 和 `mac-controls` 检查通过。每周一 `server`、`multiplatform` 和 `real` 会单独再运行一次：

| 任务 | 运行于 | 检查什么 |
|---|---|---|
| `server` | Ubuntu | ShellCheck；Python 测试（订阅、报告、提醒、计数器、网页面板、文档、版本）；在一次性的 Docker 容器里测试服务器工具，使用真实的 WireGuard、OpenVPN、iptables 和 `tc` |
| `linux` | Ubuntu | 命令（`tests/test_cli.py`，用替身代替 ssh、云和钥匙串）以及 Linux 安装 |
| `mac` | macOS | 再测一遍命令、共享的 Swift、iPhone 应用的逻辑、为 Apple 芯片和 Intel 构建的 Mac 应用、为模拟器构建的 iPhone 应用、用最旧的受支持 Xcode 构建、“访问家里”的 Go 辅助程序，以及发布签名脚本 |
| `mac-controls (1)`–`(4)` | macOS | 在虚构的服务器上逐个按下 Mac 应用自己的按钮（`tests/app-buttons.txt`）：每个按钮必须恰好运行它那一行写明的命令，菜单也必须一样 |
| `multiplatform` | Ubuntu | Kotlin 测试、Android 应用、电视应用和桌面应用；安卓应用里 VPN（`androidtunnel/`）的 Go 测试和它的库；OpenVPN 库（`androidopenvpn/`）和它的检查；每个 APK 里没有清单以外的原生库，也没有应用自己以外的 VPN 服务 |
| `desktop` | Ubuntu, Windows | 打包、安装并启动桌面应用（`.msi`、`.deb`、`.rpm`、`.tar.gz`）；`.msi` 带有负责连接的组件，与构建出来的逐字节一致 |
| `wintunnel` | Windows | 让 Windows 应用所在电脑连接 VPN 的部分，在改动它的拉取请求上以及勾选了它时运行：构建、为普通账户安装、连接同一台机器上的服务器、阻止、第二个账户、移除、删掉应用；把每一道防护从一份副本里拿掉，必须有测试因此失败；然后由应用这一侧驱动同一个程序 |
| `real` | Ubuntu | 每周或按需运行：在 Debian、Ubuntu、AlmaLinux、Rocky、Fedora 和 CentOS Stream 上真实安装，真实的 Reality、AmneziaWG、AdGuard 和证书 |

**版本**在 `app/Info.plist`（Mac 应用；安卓、电视和桌面应用也从这里取版本）、iPhone 项目的 `MARKETING_VERSION`、`vpn-sync` 的 `VPN_SYNC_VERSION` 行（命令）和 `server/lib/VERSION`（服务器工具，也在 `shared/ServerTools.swift` 和 `ServerTools.kt` 里）。`tests/test_version.py` 让它们保持一致：Mac 应用和命令的版本相同，服务器工具与 `ServerTools.swift` 一致，应用与服务器工具的主版本号和次版本号相同、并且不比它旧，`CHANGELOG.md` 里每个版本都有一节。

**发布**在 GitHub 上进行，以更新日志的那一节作为说明。随后 `.github/workflows/release.yml` 构建并附上这些文件：Mac 应用的 zip 和 dmg（临时签名，所以 macOS 会询问一次）、手机和电视的 Android APK（用 VPN Sync 自己的密钥签名，该密钥保存在 GitHub secrets 里，所以更新能覆盖旧版本安装）、Windows 的 `.msi`，以及 Linux 的 `.deb`、`.rpm` 和 `.tar.gz`（x64 和 arm64），最后对所有文件生成一个 `SHA256SUMS`。构建任何东西之前，它会先检查标签与应用的版本是否一致。

**发布之后：**

- 在维护者的 Mac 上运行 `packaging/sign-release.sh vX.Y.Z`，为 `SHA256SUMS` 签名。在此之前，应用的**更新**按钮会说更新还没准备好（[updates.md](updates.md)）。
- 网站的下载页面根据这个发布版填写，每个文件都带着大小和 SHA-256（用网站自己仓库里的一个脚本）。
- Homebrew tap（`HenryCooper86/homebrew-vpn-sync`）用 `packaging/homebrew/update-formula.sh` 换上新标签的 URL 和 SHA-256；发布工作流会打印公式和 cask 以便对照，但不推送任何东西。
- 服务器用 `vpn-sync update <server> tools`（或应用里的**更新**）得到新工具：命令打包服务器安装包，经 SSH 管道传到服务器上的一个私有文件夹，用 sudo 在那里运行 `install.sh`，然后删除它。`install.sh` 最后才写入版本，所以中途停止的安装仍被算作旧版本。
- iPhone 应用不在发布版里：它用 Xcode 从源码构建（[ios-app.md](ios-app.md)）。

如何做出修改，以及一个新命令需要什么（帮助、补全、菜单项、在 Mac 应用里的位置、两种语言、一个测试）：[CONTRIBUTING.md](../CONTRIBUTING.md)。
