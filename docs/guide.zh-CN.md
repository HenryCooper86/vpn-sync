[English](guide.md) | 简体中文

# VPN Sync 指南

[查看](#查看) · [控制](#控制) · [配置文件](#配置文件与-ip-变化) · [被封锁的网络](#被封锁的网络) · [附加组件](#附加组件) · [订阅](#订阅) · [备份](#备份与迁移) · [Lightsail](#aws-lightsail) · [iPhone](#iphone) · [设置](#设置) · [命令行](#命令行) · [工作原理](#工作原理) · [隐私](#隐私与安全) · [限制](#需要知道的限制)

## 查看

- **所有服务器：** 可以切换，也可以在菜单栏中同时查看。防火墙后面的服务器可通过另一台服务器，经由私有网络访问。
- **实时视图：** 谁在连接、使用哪种 VPN、来自哪个国家和端口、连接了多久、速度多快；每次连接和断开都有日志和通知。
- **流量：** 速度曲线、每台设备和每种协议的流量，以及服务器每天的流量。
- **服务器状态：** CPU、内存、磁盘和负载。内存或磁盘超过 90% 时提醒。
- **维护**（流量标签页）：服务器是否需要重启、待安装的安全更新，以及 Xray 和 sing-box 的新版本。**更新**会下载新版本、校验其校验和，用它测试你的设置，如果 VPN 没有恢复就退回旧版本。不会自动更新。服务器自带的工具比应用旧时也会提示；在那里点**更新**会替换它们，VPN 保持不变。
- **网络**（24 小时报告）：最近 7 天在每个网络上哪些 VPN 可用。如果某个 VPN 多次在连接后 5 分钟内没有响应，会指出它在那里很可能被封锁，并说明哪些可用。只保留网段（203.0.113.0）。Reality 在一次连接持续 5 分钟后才算可用，且从不判为切断：它看不出为什么停下来。附加组件中只记录 AmneziaWG。
- **测速：** 经过你的网络以及你正在使用的 VPN 的延迟、下载和上传速度。
- **24 小时报告**（动态 → **24 小时报告…**，或设备菜单中的**最近 24 小时…**）：每台设备何时在线、掉线几次及原因、被拒绝的证书、VPN 和服务器故障，以及从你的 Mac 的网络没有响应的 VPN 端口。每台设备都有一个结论：良好、不稳定、有问题、已暂停或未连接。
  - 由服务器每分钟记录，应用关闭时也会记录，保留 7 天。
  - 反复重连的设备会标为有问题，并说明附近的其他设备是否一直保持连接。
  - OpenVPN 掉线时通常会说明原因；WireGuard 不会，最近一次握手 3 分钟后即视为断开，AmneziaWG 也一样。Reality 只在使用时显示，所以闲置的手机不算掉线。其他附加组件只显示是否在运行。
  - 被网络封锁的设备到不了服务器，因此服务器看不到。“可能被封锁”来自 Mac 或 iPhone 在其所在网络上的检查。

## 控制

- **设备：** 在所有 VPN 上一次添加或删除一台或多台设备，会先检查名称。
- **用量限额：** 为每台设备设置每日或每月限额，用量达到 80% 和 100% 时提醒，也可以同时暂停。还可以手动暂停：设备保持连接，不会吊销任何东西。
- **最后一天：** 设备可以上网的最后一天，适合访客或试用。过后设备会在所有 VPN 上暂停，直到你更改日期；不会吊销任何东西，配置文件也不变。
- **人员：** 把设备分给一个人。这些设备合并计算，共用一个限额和最后一天，可一键暂停。设备自己的限额仍然有效。
- **标签：** 为设备起一个自己的名字。设备的真实名称和配置文件不变。
- **限速：** 设备在 WireGuard 和 OpenVPN 上的最高下载和上传速度。
- **上网时段：** 设备可以上网的时间，每周最多 7 段。时段之外会暂停，到时间自动恢复。**恢复**可让它上网到下一个时段开始。
- **更换密钥：** 手机丢失时使用。旧配置文件、订阅地址和设置链接会立即在所有 VPN 上失效；限额、人员、标签等保留。
- **服务：** 启动、停止或重启每种 VPN，或重启服务器。每次都会先询问。
- **端口：** 将 OpenVPN、WireGuard 或 Reality 换到其他端口。服务器、防火墙、所有配置文件和 Lightsail 防火墙会一并修改。
- **OpenVPN 第二个端口：** 例如在 TCP 443 之外再加 UDP 1194。新的配置文件会同时列出两个端口，第一个没有响应时，客户端可以尝试第二个。旧的配置文件仍然可用。
- **服务器提醒**（设置 → 提醒）：每台服务器可以自行通过 ntfy、Telegram 或 Webhook 给你发消息，Mac 和 iPhone 关机时也可以：VPN 故障或恢复、服务器重启、IP 变化、内存或磁盘超过 90%、设备达到限额或最后一天，以及订阅停止或其证书未能续期。设置之前保持关闭。

## 配置文件与 IP 变化

- **文件：** `.ovpn`，以及带二维码的 WireGuard `.conf`。Reality 和附加 VPN 提供链接和二维码。它们保存在 `~/Desktop/<server>-<ip>/`。
- **检查**会对比服务器上的配置文件与你的副本，并列出同步会改动什么。
- **新 IP：** 服务器会在开机时以及每 15 分钟自行重写配置文件。Mac 会拉取新副本并修复 OpenVPN Connect。配置了 Lightsail 密钥时，它会自动找到新 IP。
- **中国直连**（设备菜单中的**生成中国直连配置文件…**，或 `vpn-sync split`）：生成一份 WireGuard 和一份 OpenVPN 配置，让大部分中国地址（约 90%）不经过 VPN，依据 Mac 上的国家数据表。它们是文件，内容太大，无法用二维码；同步时会自动更新。使用其中的 WireGuard 配置时，无法通过 VPN 访问其他私有网络。
- **每台设备一个地址：** 见[订阅](#订阅)。

## 被封锁的网络

- **封锁提醒：** Mac 每隔几分钟以及网络变化时，会通过 Wi-Fi 或以太网（而不是经过 VPN）向每个 VPN 端口发送真实的握手。如果某个端口没有响应，而同一服务器的其他端口有响应，它会告诉你哪个可能被封锁、哪个可用。iPhone 会在打开服务器时检查。Hysteria2 和 TUIC 无法用这种方式检查。
- **VLESS + Reality：** 看起来像在访问普通的 HTTPS 网站，因此很难被封锁。Xray 从官方发布版下载并校验其校验和。可用于 V2Box、Streisand、FoXray 或 Shadowrocket。**更改端口…** 中还可以选择它伪装的网站，以及开启 XHTTP：每台设备的第二个链接，用 HTTP 请求代替一条长连接，适合会切断第一个的网络（TCP 8448）。不是所有应用都支持 XHTTP；Clash 配置中不包含它。
- **SSH 第二端口**（Mac 上的**编辑服务器…**，iPhone 上的服务器页面）：网络切断 SSH 时，应用会改用这个端口，并记住哪个可用。默认关闭，因为它会向互联网多开放一个端口（TCP 8447）。只接受密钥登录，与服务器自己的 SSH 分开运行，不会改动后者。

## 附加组件

服务旁的 **+** 可以在服务器上安装更多内容：

| VPN | 服务 |
|---|---|
| Hysteria2 | AdGuard Home，作为 VPN 的去广告 DNS |
| Shadowsocks 2022 | 用于 SSH 的 fail2ban |
| TUIC v5 | 自动安全更新 |
| AmneziaWG | TCP BBR |
| | Netdata |
| | 交换文件，适合内存只有 512 MB 或 1 GB 的服务器 |

- **交换文件：** 适合内存只有 512 MB 或 1 GB 且没有交换空间的服务器。用 1 GB 磁盘空间充当内存，服务器自身的更新就不会把内存用完而导致服务器停止响应。服务器需要它时，“维护”中会有提示。服务器原有的交换空间不会被改动。
- **AmneziaWG** 是更难被识别的 WireGuard，每台设备有用于 AmneziaWG 应用的配置文件和二维码。需要 Ubuntu 22.04 或更新版本、900 MB 内存（含交换空间），且未启用 Secure Boot。安装时会编译内核模块，约需 5 分钟，期间对该服务器的其他更改会等待或提示稍后再试。
- Hysteria2、Shadowsocks 和 TUIC 由 sing-box 运行，每台设备都有链接和二维码。Hysteria2 和 TUIC 的链接会跳过证书检查。
- **端口跳跃**（**+** 中 Hysteria2 一栏）：一段 UDP 端口（默认 20000-20199）都通向 Hysteria2 自己的端口，并写在它的链接里，适合会对单个端口限速的网络。开启之前保持关闭。不在 Lightsail 上时，请在服务商的防火墙中开放这段端口。
- **你自己的脚本：** 以 root 身份运行之前会先给你看。之后 VPN Sync 会管理它添加的服务和端口。
- 移除附加组件会删除它安装的内容，并恢复它改过的设置。它带来的软件包可能会留下，自定义脚本的文件也会保留。

## 订阅

每台设备一个 https 地址，包含它的 Reality、Hysteria2、Shadowsocks 和 TUIC 服务器。Shadowrocket、Stash、Hiddify、Streisand 或 V2Box 会自动重新读取，新增的服务器和更改的链接无需再发送。读取 Clash 配置的应用还会让中国网站直连。

- **开启**（每台服务器）：点按服务旁边的 **+**，选择**订阅** → **开启…**。服务器会创建 Let's Encrypt 账户并为其 IP 获取证书。需要 TCP 80 和 8446，在 Lightsail 上会自动开放。
- **设备的地址：** 在 Mac 上选择设备菜单中的**订阅地址…**，或在 iPhone 上打开设备页面：二维码、复制，以及**新地址…**（旧地址随即失效）。
- 地址中带有服务器的 IP。使用静态 IP 时保持不变；否则 IP 变化后地址也会改变。
- **一次性设置链接**（Mac 上与地址在一起，iPhone 上在设备页面）：一个包含设备配置文件、二维码和所需应用的页面，支持中英文。在 1 小时到 7 天内可以打开一次，打开后保留 15 分钟。打开需要点按，因此聊天应用的预览不会用掉它。**收回**会使其失效。
- **一个地址包含多台服务器**需在终端操作，因为持有者也能使用那些服务器：`vpn-sync sub <server> push <device> <other server>`。

## 备份与迁移

在 Mac 应用的**设置 → 备份**中选择文件夹、口令（保存在这台 Mac 的钥匙串中）、每天或每周，以及保留几份。应用打开时运行，错过的会在下次补上。**恢复…** 也在那里。也可以在终端中操作：

```
vpn-sync backup tokyo ~/tokyo.vpnbackup
vpn-sync restore osaka ~/tokyo.vpnbackup
```

- **包含：** OpenVPN 证书、WireGuard 对端、设备的配置文件，Reality、Hysteria2、Shadowsocks 2022 和 TUIC 及其用户，以及限额、最后一天、暂停状态和用量。安全更新、fail2ban 和 BBR 会重新安装。
- **不包含：** 订阅地址（其中带有服务器的 IP）、服务器提醒、AdGuard Home、Netdata、AmneziaWG、你自己的脚本和 24 小时报告。它会列出你原来用过哪些，方便重新设置。
- **口令**不会保存在服务器或文件中（如果在“设置”里使用，Mac 的钥匙串中有一份），没有它就无法打开文件。如果文件被改动或口令错误，会在解密之前就拒绝。
- **恢复**需要一台已添加到 VPN Sync 的服务器。它会在相同端口上安装相同的 VPN，放回密钥和设备，并把新 IP 写入每个配置文件。如果有 VPN 无法启动，服务器会恢复原状。
- **设备会自动重连**的情况：新服务器接管了原来的静态 IP（如 Lightsail 或 EC2），或配置文件使用域名并且你在一周内将它指向新服务器。否则设备需要新的配置文件。如果 IP 直接设在服务器自己的网卡上，请在恢复之前先迁移 IP。
- **已有 VPN 的服务器**不会被改动，除非加上 `--replace`。之后它的设备以备份为准：备份之后添加的设备会失效，之后删除的设备会重新可用。备份中没有的 Reality 和附加组件会保留现有用户。原有内容保存在 `/root/vpn-sync-backups/before-restore-….tar.gz`（未加密，仅 root 可读；可在服务器上用 `vpn-backup restore` 恢复）。
- 新服务器正常后，请关闭旧服务器。两台同时运行时，同一组密钥对两台都有效。

## AWS Lightsail

使用 Lightsail 密钥后（所需策略见**设置 → Lightsail**）：

- **启动和停止：** 在 Mac、菜单栏或 iPhone 上操作。停止时会在 Lightsail 防火墙中关闭它的 VPN 端口（SSH 保持开放），启动时再开放。
- **设为静态 IP：** 一键完成。地址会变一次，之后不再变。
- **流量额度：** 本月流量与套餐的对比，以及到月底的预计用量。
- **快照：** 安装或更改端口之前创建一个，只保留最新完成的。回滚需要在 Lightsail 控制台手动操作。Lightsail 会对快照收费。
- **防火墙：** 安装、迁移或移除 VPN 时，端口会随之开放和关闭。

这个密钥可以读取实例及其流量、启动和停止实例、更改防火墙端口、绑定静态 IP，以及创建和删除快照。它不能创建或删除实例。

## iPhone

无需 Mac，通过 SSH 管理同样的服务器：实时视图、24 小时报告、端口、流量额度、服务器状态、测速、限额、设备与配置文件、服务、启动与停止。**检查配置文件**会告诉你配置文件是否使用当前 IP，以及自上次以来有什么变化。

**快捷指令和 Siri：** “谁在线”“暂停设备”“恢复设备”和“打开服务器”。应用锁开启时会要求 Face ID，暂停前会先询问。没有小组件：它们需要付费的 Apple 账户。

在 Mac 上通过**设置 → iPhone → 为 iPhone 导出…** 完成设置。要使用 Lightsail 功能，请勾选**包含 Lightsail 密钥**。更多内容见 [iPhone 说明（英文）](ios-app.md)。

如需使用 Mac 应用的图标（`app/logo.local.png`），请在 `ios/` 中运行 `swift make-local-icon.swift`，并在 `ios/Local.xcconfig` 中添加 `VPNSYNC_APP_ICON = AppIconLocal`。

## 设置

点击齿轮或按 ⌘, 打开，包括通知、限额提醒、外观、Lightsail 密钥和 iPhone 导出。两个应用都支持英文和简体中文。单独选择语言：在 Mac 上打开**设置 → 外观 → 语言**；在 iPhone 上打开**设置 → 语言**。

## 命令行

```
vpn-sync [server...]                       sync profiles to the Desktop
vpn-sync --check [server]                  what a sync would change (changes nothing)
vpn-sync --add a,b,c <server>              add devices
vpn-sync --remove a,b <server>             remove devices
vpn-sync status | watch <server>           who's connected, once or live
vpn-sync usage | limits [server...]        data per device; only those with a limit
vpn-sync limit <server> <device> --daily 2GB --monthly 50GB --action alert|pause
vpn-sync expire <server> <device> <yyyy-mm-dd | 30d | never>    its last day with internet
vpn-sync pause | resume <server> <device>
vpn-sync alerts <server> set ntfy|telegram|webhook | status | test | off
vpn-sync label <server> <device> <text> | --clear         the name shown for it
vpn-sync person <server> list | set | limit | expire | pause | resume …
vpn-sync cap <server> <device> --down 20 --up 5 | --clear    Mbit/s
vpn-sync hours <server> <device> "1-5 07:00-22:00" | always  when it has internet
vpn-sync rekey <server> <device>           new keys on every VPN, settings kept
vpn-sync networks <server>                 what worked on each network, 7 days
vpn-sync split <server> <device>           profiles with Chinese addresses direct
vpn-sync update <server> status | check | apply xray|sing-box|all | tools
vpn-sync reality <server> status | site HOST | xhttp on [port] | off
vpn-sync ssh-port <server> status | on [port] | off
vpn-sync sub <server> invite <device> [--hours N] | uninvite <device> | invites
vpn-sync ports [server...]                 ports, and each device's port
vpn-sync ports set <server> openvpn <port> [tcp|udp] | wireguard <port> | reality <port>
vpn-sync ports fallback <server> on | off  OpenVPN's second port
vpn-sync speed <server>                    latency, download, upload
vpn-sync report <server> [device]          the last 24 hours: connects, drops and why, faults
vpn-sync backup <server> <file>            an encrypted backup: keys, devices, limits
vpn-sync backup --show <file>              when it was made, and what's in it
vpn-sync restore <server> <file> [--replace]    set up a server from it
vpn-sync addon <server> catalog | install <id> | uninstall <id>
vpn-sync addon <server> hop hysteria2 on [from-to] | off
vpn-sync sub <server> on --accept-tos | off | link <device>
vpn-sync service <server> <openvpn|wireguard|reality|all> <start|stop|restart|status>
vpn-sync server add | edit | install | list | remove | rename
vpn-sync server install <server> --reality also install VLESS + Reality
vpn-sync aws state | stop | start | allowance | static-ip | snapshot <server>
vpn-sync reboot <server>
vpn-sync doctor [server...]                this Mac's setup and each server, checked
vpn-sync completion zsh                    completion for zsh
vpn-sync version
```

`vpn-sync help` 会列出全部命令。`install-mac.sh` 会把它安装到 `~/.local/bin`，请将其加入 `PATH`。

- **`vpn-sync doctor`**：出问题时先运行它。它会检查这台 Mac（命令、应用、AWS 密钥）和每台服务器：SSH 密钥和已固定的主机密钥、是否有响应、服务器工具的版本、已停止的服务、磁盘是否已满、时钟是否偏差、内存小且没有交换空间，以及待安装的更新。标有 `!!` 的行需要处理，行尾给出对应的命令；`--` 是建议。它不会做任何更改。
- **补全：** 在 `~/.zshrc` 的 `compinit` 之后加上 `source <(vpn-sync completion zsh)`，按 Tab 即可补全命令、你的服务器，以及服务器上的设备（以最近一次同步为准）。

## 工作原理

| 位置 | 作用 |
|---|---|
| `vpn-sync` | Mac 上的命令。查找每台服务器，并使用固定的主机密钥通过 SSH 连接；共享一个连接，多数操作约需一秒 |
| `app/` | Mac 应用（SwiftUI）。调用 `vpn-sync`，命令记录在 `~/.config/vpn-sync/history.log` |
| `ios/` | iPhone 应用（SwiftUI），自带基于 swift-nio-ssh 的 SSH 客户端 |
| `shared/` | 两个应用共用的代码：实时数据、探测、Lightsail、加密导出 |
| `server/install.sh` | 安装工具，以及缺少的 VPN |
| `server/bin/` | 服务器上的小工具：状态、用量、设备、配置文件、端口、附加组件 |
| `server/addons/` | 每个附加组件一个脚本 |

VPN 的安装保持脚本原样，VPN Sync 只在旁边加上自己的工具。被删除的配置文件保存在服务器的 `/root/vpn-sync-backups/`。

## 隐私与安全

- **只连接你的服务器：** 使用固定主机密钥的 SSH。VPN Sync 没有账号，没有自己的服务器，也没有遥测。
- **它还会连接：** 添加密钥后的 Lightsail。服务器会向公共服务查询自己的 IP（checkip.amazonaws.com，其次是 ipify.org 或 no-ip.com），并从其开发者和 GitHub 下载你安装的软件。订阅使用 Let's Encrypt。Mac 大约每月从 GitHub 更新一次国家数据表。
- **国旗**来自这个离线数据表，不会在线查询任何设备地址。
- **密钥：** 在 Mac 上保存在 `~/.config/vpn-sync/`，仅你可读；Lightsail 密钥保存在钥匙串。在 iPhone 上保存在钥匙串，仅限该设备；Face ID 锁定的是应用，而不是钥匙串中的项目。
- **iPhone 导出**经过加密（AES-GCM），口令只显示一次。
- **备份**在 Mac 上加密（AES-256，配合 HMAC-SHA256 和 PBKDF2），其中包含服务器的全部密钥。
- **标签和人员姓名**只保存在你的服务器和应用中。
- **设置链接**包含设备的 VPN 密钥：先打开的人就能得到。服务器只保存链接的哈希，页面不会从其他地方加载任何内容。
- **更新**：Xray 和 sing-box 来自其 GitHub 发布版。服务器每天查询一次最新版本。
- **封锁提醒**会在每台服务器上使用一个专用的 WireGuard 对端。它不是设备，也不传输流量。
- **24 小时报告**在服务器上保留 7 天，仅 root 可读。设备地址只保留所在网段（203.0.113.0）；完整地址只在 OpenVPN 连接期间及断开后 15 分钟内保留。移除设备时，它的记录也会删除。
- **服务器提醒**通过你选择的服务发送，该服务可以读到内容：其中有服务器和设备的名称，但没有设备的连接位置。地址保存在服务器上，仅 root 可读，不保存在 Mac 上。
- **订阅地址**包含设备的 VPN 密钥，请像密码一样对待；**新地址…** 或 `vpn-sync sub <server> rotate <device>` 可以更换。

## 需要知道的限制

- **用量和限额**统计 OpenVPN、WireGuard、Reality 和 AmneziaWG 的流量。Hysteria2、Shadowsocks、TUIC 和你自己脚本安装的 VPN 不计算在内；设置限额的窗口会列出服务器上的这些 VPN。Xray 重启时（添加或删除设备、暂停），Reality 上最多一分钟的流量不会计入。暂停（手动、达到限额或过了最后一天）也会把设备从 Reality 和附加 VPN 中移出，这会让它们短暂重启。你自己的脚本安装的 VPN 不受影响；要切断它，请删除该设备。
- **限速**只适用于 WireGuard 和 OpenVPN。**AmneziaWG** 不限速，也不经 AdGuard Home 过滤；暂停对它有效。
- **删除设备**会吊销它的 OpenVPN 证书，无法撤销，并立即停用它的订阅地址。如果它正通过 OpenVPN 连接，OpenVPN 会重启几秒以立即切断它；其他设备会自动重连。
- **原有的内容保持不变：** 不是由 VPN Sync 安装的 Xray 或 AdGuard Home，以及同一文件夹中其他服务器的配置文件，都不会改动。
- **订阅**需要 TCP 80。如果被 AdGuard Home 占用，请先移除它，开启订阅后再重新安装（面板会改用 3001 端口）。
- **OpenVPN 速度**随状态文件每分钟更新一次，连接则在几秒内显示。
- **WireGuard 设备**最近一次握手距今不到 3 分钟时，视为已连接。
- **手机和电视**无法远程更新：IP 变化后需要重新导入配置文件。
- **macOS** 会请求一次访问桌面文件夹和发送通知的权限。

### IKEv2（IPsec）

支持截至 2026 年 11 月。仍在运行 IKEv2 的服务器会保留它，但 VPN Sync 不再管理：在那里删除设备不会吊销它的 IKEv2 证书。VPN Sync 会提醒你，并给出相应的命令。
