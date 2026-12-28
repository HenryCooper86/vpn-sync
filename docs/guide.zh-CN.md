[English](guide.md) | 简体中文

# VPN Sync 指南

[查看](#查看) · [控制](#控制) · [配置文件](#配置文件与-ip-变化) · [被封锁的网络](#被封锁的网络) · [附加组件](#附加组件) · [订阅](#订阅) · [备份](#备份与迁移) · [Lightsail](#aws-lightsail) · [Hetzner、DigitalOcean、Vultr](#hetznerdigitalocean-和-vultr) · [iPhone 和 iPad](#iphone-和-ipad) · [设置](#设置) · [命令行](#命令行) · [三种用法](#三种用法) · [工作原理](#工作原理) · [隐私](#隐私与安全) · [限制](#需要知道的限制)

## 查看

- **所有服务器：** 可以切换（在 Mac 上它们在窗口的标题栏里：每台一个按钮，窗口较窄时合成一个菜单），也可以在菜单栏中同时查看。防火墙后面的服务器可通过另一台服务器，经由私有网络访问。菜单栏面板里的端口标签在服务器端口很多时会换到更多行，面板还会列出这台 Mac 在“系统设置”里的 VPN，并带有连接它们的按钮。想把所有服务器并排看，见[一次看全部服务器](#一次看全部服务器)。
- **实时视图：** 谁在连接、使用哪种 VPN、来自哪个国家和端口、连接了多久、速度多快；每次连接都有日志和通知（断开也有，如果你在[设置](#设置)里打开）。在较宽的 Mac 窗口里，日志是设备列表右侧的一栏；窗口较窄时，它是**动态**标签页。这里显示 OpenVPN 和 WireGuard。使用 Reality 和附加组件的设备不在其中：它们的流量在**用量**里，使用 Reality 的设备还会出现在 24 小时报告里。
- **流量：** 速度曲线、每台设备和每种协议的流量，以及服务器每天的流量。
  - 数据圆环可以显示**今天**、**本月**或**实时**。服务器网卡的流量明显多于各 VPN 统计的总和时，会出现一块**其他**：服务器自己的更新、其他服务、没有统计的附加组件。
  - 点击**按设备**下的某台设备，只看它的速度。**用量**可以按人员显示。
  - **链路质量：** 服务器最近 15 分钟里重发了多少数据包、从这里到服务器要多久得到响应，以及在这个网络上哪些 VPN 被封锁，旁边有**更改端口…**。
  - **今日按小时流量**，并指出最忙的那一小时。
  - 每日图表把进出流量分开，并画出本月按当前速度会用到的量与流量额度的对比。CPU 和内存有最近几分钟的小图。
  - **趋势：** 本月和上月同期相比、照最近几天的速度到月底会用多少、过去半年每一天的日历、一周中每天通常用多少，以及每个月的用量和用得最多的设备。可以看所有设备、一个人或一台设备；有每月限额时，还会说明大约哪天用完。数据来自服务器保存的每日记录（约一年），所以新服务器一开始内容不多。
  - Mac 上的**导出 CSV…** 和**导出 JSON…**，iPhone 和 iPad 上的**分享 CSV**：保存每台设备今天和本月的流量、今天每小时的流量，以及服务器最近 30 天的流量。
- **服务器状态：** CPU、内存、磁盘和负载。内存或磁盘超过 90% 时提醒。
- **维护**（流量标签页）：服务器是否需要重启、待安装的安全更新，以及 Xray 和 sing-box 的新版本。**更新**会下载新版本、校验其校验和，用它测试你的设置，如果 VPN 没有恢复就退回旧版本。不会自动更新。服务器自带的工具比应用旧时也会提示；在那里点**更新**会替换它们，VPN 保持不变。安全更新旁边的**立即安装…**（iPhone 上是**安装…**，命令行是 `vpn-sync update <server> security`）让服务器马上获取并安装它们，不用等“安全更新”附加组件每天的那一次：不升级别的软件，也不重启服务器，但有更新的服务可能会重启。
- **网络**（24 小时报告）：最近 7 天在每个网络上哪些 VPN 可用。如果某个 VPN 多次在连接后 5 分钟内没有响应，会指出它在那里很可能被封锁，并说明哪些可用。只保留网段（203.0.113.0）。Reality 在一次连接持续 5 分钟后才算可用，且从不判为切断：它看不出为什么停下来。附加组件中只记录 AmneziaWG。
- **设备换了 VPN**（24 小时报告，开启提醒时也会发提醒）：设备在最近 24 小时之前的 6 天里至少有 3 天用某个 VPN 连接，最近 24 小时一次也没有，却用另一个 VPN 连接过。那个 VPN 在设备现在所在的网络可能被封锁；如果其他设备也离开了它，请给它们换一个。每台设备、每个 VPN 每周只提醒一次。
- **测速：** 经过你的网络以及你正在使用的 VPN 的延迟、下载和上传速度。
- **24 小时报告**（动态 → **24 小时报告…**，或设备菜单中的**最近 24 小时…**）：每台设备何时在线、掉线几次及原因、被拒绝的证书、VPN 和服务器故障，以及从你的 Mac 的网络没有响应的 VPN 端口。每台设备都有一个结论：良好、不稳定、有问题、已暂停或未连接。
  - 由服务器每分钟记录，应用关闭时也会记录，保留 7 天。
  - 反复重连的设备会标为有问题，并说明附近的其他设备是否一直保持连接。
  - OpenVPN 掉线时通常会说明原因；WireGuard 不会，最近一次握手 3 分钟后即视为断开，AmneziaWG 也一样。Reality 只在使用时显示，所以闲置的手机不算掉线。其他附加组件只显示是否在运行。
  - 被网络封锁的设备到不了服务器，因此服务器看不到。“可能被封锁”来自应用（Mac、iPhone、iPad、Android、Windows 或 Linux）在其所在网络上的检查。

### 一次看全部服务器

**全部服务器概览…**（**工具**，⇧⌘A，或**管理服务器**里的按钮）显示每台服务器的在线设备、速度、CPU 和内存、流量额度，以及从这里能连通哪些端口。

- 命令行里两样都有：`vpn-sync overview` 把每台服务器列出来（在线设备、CPU 和内存、今天的流量、本月的流量额度，以及 `vpn-sync reach` 的握手结果）并标出最佳的一台；`vpn-sync best` 只打印那一台，规则和**检测最佳服务器**相同：先看能否从这个网络连通，再看有没有 VPN 端口应答，被拦截的端口最少（你特意停掉的 VPN 不算被拦截），最快，最后按名字。两者都有 `--json`；没有任何服务器应答时 `best` 以状态 1 结束。它们和 `reach` 一样需要 Mac 应用的握手；`vpn-sync overview --no-reach` 不需要，但也就没有最佳服务器。应用显示的是实时看到的速度，列表里显示的是今天的流量。
- **检测最佳服务器**会逐台试一遍，并提议切换到最快且没有被封锁的那台。在 iPhone 和 iPad 上，服务器列表会显示总速度、每台服务器的响应时间，以及一行“当前最佳”。
- **多服务器合并链接…**（**工具**）把一台设备在每台服务器上的 Reality、Hysteria2、Shadowsocks 和 TUIC 链接放进同一个列表，方便一次粘贴，每条以服务器命名；也可以放进某台服务器的订阅里。
- **空闲自动关机**默认关闭，在概览里选择 2、4、8 或 24 小时后才生效。任何 VPN 上都没有设备、也没有流量达到这么久时，它会停止你当前所选之外的云服务器。VPN 端口保持开放，所以再启动就一切恢复。它不会省钱：见[限制](#需要知道的限制)。`vpn-sync idle` 在终端或定时任务里做同样的事：见[命令行里的空闲自动关机](#命令行里的空闲自动关机)。

### 我受到保护了吗？

Mac 上的**工具 → 我受到保护了吗？**，iPhone 服务器列表顶部的盾牌，以及其他应用服务器列表上方的**我受到保护了吗？**，会检查你手上的这台设备，给出一个答案：

- **你的地址：** 公共服务（1.1.1.1 和 checkip.amazonaws.com；IPv6 则是 Cloudflare 和 api6.ipify.org）说出它们看到的地址。它应该是你某台服务器的地址。
- **网站名称：** 这台设备使用的 DNS 服务器应当经过 VPN 访问。如果其中一个是你的路由器，你所在的网络就能看到你打开了哪些网站。
- **绕过 VPN 的流量：** VPN 配置文件设为直连的网站（例如“中国直连”），从别的路出去的 IPv6，或者只设置代理的 VPN 应用，有些程序不使用代理。

没有开启 VPN，但设备就在服务器自己的网络里，或路由器在使用 VPN 时，看到的也是服务器的地址，答案会说明这一点。发现泄露时，**修复**会列出该怎么做。发给这些服务的只是普通请求，不含任何关于你或你服务器的信息。它检查的是设备现在的设置；浏览器如果有自己的 DNS 设置，它看不出来。

## 控制

- **设备：** 在所有 VPN 上一次添加或删除一台或多台设备，会先检查名称。
- **用量限额：** 为每台设备设置每日或每月限额，用量达到 80% 和 100% 时提醒，也可以同时暂停。还可以手动暂停：设备保持连接，不会吊销任何东西。暂停可以在下个月开始时自动解除（`vpn-sync pause <server> <device> --until-next-month`）。在 Mac 上，较宽的窗口里每台设备的那一行有**暂停**和**限额**；无论窗口多宽，它们都在设备的 ⋯ 菜单里。
- **超额保护**（在流量额度卡片里，或 `vpn-sync guard <server> on`；默认关闭）：用到服务商每月额度的 95% 时，暂停所有你没有置顶的设备，直到下个月开始。这由服务器自己完成，Mac 关机时也一样：它统计经过自己网络接口的流量，Mac 读到服务商的数字时会转告它。服务器上没有服务商的任何密钥。你手动恢复的设备，当月不会再被暂停。服务商按 UTC 计算月份，你按自己的时区，两边都进入新的月份后暂停才会解除。请先置顶你自己的设备。它需要 1.12.0 的服务器工具；工具较旧时，由 Mac 应用在运行期间完成。
- **最后一天：** 设备可以上网的最后一天，适合访客或试用。过后设备会在所有 VPN 上暂停，直到你更改日期；不会吊销任何东西，配置文件也不变。
- **人员：** 把设备分给一个人。这些设备合并计算，共用一个限额和最后一天，可一键暂停。设备自己的限额仍然有效。
- **标签：** 为设备起一个自己的名字。设备的真实名称和配置文件不变。
- **限速：** 设备在 WireGuard 和 OpenVPN 上的最高下载和上传速度。
- **上网时段：** 设备可以上网的时间，每周最多 7 段。时段之外会暂停，到时间自动恢复。**恢复**可让它上网到下一个时段开始。
- **同时使用的地方**和**同时使用的设备：** 设备的 VPN 最多可以同时在几个地方使用，或者一个人最多可以有几台设备同时在使用，用来防止分享链接。见[下文](#同时使用的地方)。
- **更换密钥：** 手机丢失时使用。旧配置文件、订阅地址和设置链接会立即在所有 VPN 上失效；限额、人员、标签等保留。
- **设备丢失 — 吊销并重新签发…**（Mac 上右键点按设备；iPhone 和 iPad 上在设备的菜单里）：同样的事，一步完成，并为替换的设备生成新的订阅地址和新的设置链接。丢失的那台设备立即被切断，且无法恢复。
- **服务：** 启动、停止或重启每种 VPN，或重启服务器。每次都会先询问。
- **端口：** 将 OpenVPN、WireGuard 或 Reality 换到其他端口。服务器、防火墙、所有配置文件和云服务商的防火墙（Lightsail、Hetzner、DigitalOcean、Vultr、腾讯云、阿里云或华为云）会一并修改。
- **OpenVPN 第二个端口：** 例如在 TCP 443 之外再加 UDP 1194。新的配置文件会同时列出两个端口，第一个没有响应时，客户端可以尝试第二个。旧的配置文件仍然可用。
- **服务器提醒**（设置 → 提醒）：每台服务器可以自行通过 ntfy、Telegram 或 Webhook 给你发消息，Mac、iPhone 和 iPad 关机时也可以：VPN 故障或恢复、服务器重启、IP 变化、内存或磁盘超过 90%、设备用到限额的 80% 和 100%、设备到了最后一天、设备从一个 VPN 换到另一个（前一个在它所在的网络可能被封锁），以及订阅停止或其证书未能续期；还有设备同时在太多地方使用，或某人同时使用的设备太多：“pixel-8 同时在 3 个地方使用，上限是 2 个。”或“Alex 有 3 台设备同时在使用，上限是 2 台。”，被暂停时后面还有“已暂停至少一小时。”或“已暂停，最早午夜恢复。”（对人员是“这些设备已暂停……”）。每台设备或每个人每天发一次，第二次暂停持续到午夜时再发一次；延续到第二天的暂停不再重复提醒。开启了限额提醒的 Mac 应用每天也会通知一次：设备超出上限或因此被暂停时，以及某人的设备因此被暂停时。设置之前保持关闭。服务器挂起或断网时无法自己说一声，所以一台服务器可以**监视**另一台（每台服务器一个勾选框，“… 停止响应时也通知我”，或 `vpn-sync alerts <server> watch <other>`）：它每分钟敲一次对方的 SSH 端口，连续 3 次没有响应时，通过自己的提醒告诉你，恢复响应时也会说。私有网络上的服务器由它所经由的那台来监视。**心跳**（`vpn-sync alerts <server> heartbeat <https address>`）让服务器每 5 分钟获取一次某个地址，适合 healthchecks.io 或 Uptime Kuma 推送监控这类在心跳停止时通知你的服务；不设置提醒也能用。`vpn-sync doctor` 会发现地址已过期的监视，以及设有提醒的服务器之间没有互相监视的情况。

### 同时使用的地方

配置文件或链接一旦转给别人，拿到的人都能用。**同时使用的地方**限制一台设备的 VPN 最多可以同时在几个地方使用（1 到 20）。对人员来说，**同时使用的设备**限制他最多可以有几台设备同时在使用；一台设备同时在两个地方使用，算两台。只要连着 VPN，没有人在用的设备也算：很多 WireGuard 配置会自动保持连接。所以在其中一台设备上关掉 VPN 之前，此人的设备可能一直处于暂停状态。

一个**地方**指一个网络，而不是一个地址：前两段数字相同的 IPv4 地址算一个地方，前两组相同的 IPv6 地址也算一个地方。同时有 IPv4 和 IPv6 的设备只算一次：取两者中较大的数。所以同一个路由器后面的人算一个地方，手机从 Wi-Fi 换到移动数据不会算成两个。总是来回切换的手机可能看起来像两个地方，因此默认值是 2。服务器只看实际发出的数据，要 10 到 40 分钟才能确定。设备同时在两个或更多地方使用时，它那一行和它的页面上会写明，并列出这些网络，没有设上限时也一样；24 小时报告会写明它最多同时在几个地方使用过。

在哪里设置：

| | 设备 | 人员 |
|---|---|---|
| Mac | 设备的 **…** 菜单 → **同时使用的地方…** | **人员…** → 此人的 **…** 菜单 → **同时使用的设备…** |
| iPhone 和 iPad | 设备页面 → **名称与规则** → **同时使用的地方** | 人员页面 → **同时使用的设备…** |
| Android、Windows、Linux | 设备页面 → **名称与规则** → **同时使用的地方** | 人员页面 → **同时使用的设备…** |
| Android TV | 设备页面 → **管理此设备…** → **同时使用的地方** | **管理此服务器…** → **人员** → 该人员 → **同时使用的设备…** |
| 命令 | `vpn-sync places <server> <device> [N \| none] [--action alert\|pause]` | `vpn-sync person <server> places <person> N \| none [--action alert\|pause]` |

`vpn-sync places <server> <device>` 不带数字时，会说出现在的设置，以及它正在几个地方使用。不写 `--action` 时，只改数字，超出时的处理方式保持原样；新设的上限只提醒你。

超出上限时，可以只提醒你（**只提醒我**，默认），或者暂停（**暂停它**；对人员是**暂停这些设备**，会暂停此人的全部设备）：

- 一次暂停至少一小时。同一天的第二次最早到午夜才解除。
- 暂停会自动解除。在 WireGuard 和 OpenVPN 上，被暂停的设备保持连接，服务器仍能看到它，所以只要它还从太多地方连着，或者此人还有太多设备开着 VPN，暂停就会继续：请在不需要的地方关掉 VPN。被暂停的设备会从 AmneziaWG、Reality 和其他附加 VPN 中移出，在那里看不到它，所以对它们只看时间。
- 因其他原因暂停的设备（手动暂停、流量限额、最后一天、上网时段）保留原来的原因，也不计入此人同时使用的设备数。
- 把上限提高到看到的数量、移除上限，或改成**只提醒我**，会立即解除暂停。修改上限会让当天的暂停次数重新计算。
- **恢复**让这台设备（或此人的设备）重新上网，并且这条规则到午夜前不再管它们。

设备自己的页面会说明暂停原因。这一切都由服务器自己完成，应用全部关闭时也一样；需要 1.23.0 的服务器工具。

### 访客通行证

**访客通行证**一步为来访的人创建一台设备。在 Mac 上，它在设备的 **…** 菜单里；在 iPhone 和 iPad 上，在服务器的 **…** 菜单里；Siri 和快捷指令里有**创建访客通行证**（会先询问）。

- 它会询问最后一天（今天、3 天、7 天或 30 天），以及你需要的话，每月的流量上限（5 到 50 GB，达到后设备暂停）。设备名为 `guest-1`、`guest-2`，依此类推。
- 它会给出一个一次性设置链接和二维码，24 小时内有效。没有订阅时，改为显示 WireGuard 二维码。
- **自动清理访客**（**工具 → 隐私与防护… → 安全**，或 `vpn-sync guest-cleanup <server> status|off|DAYS`）：访客在最后一天过后若干天被删除（应用里可选 3、7 或 30 天）。默认关闭。只有以访客通行证创建的设备才会被删除，你自己起名为 `guest-…` 的设备绝不会。手动创建的设备可以用 `vpn-sync guest <server> <device>` 标记；`--clear` 取消标记。
- **在命令行里**，`vpn-sync guest-pass <server> [device] [--days N] [--limit SIZE] [--cap MBIT] [--label TEXT]` 一步完成：创建设备（不指定名字就叫 `guest-1`、`guest-2`……），把它标记为访客通行证，设置最后一天（默认从今天起 7 天，`--days` 可改，`--days 0` 表示今天），并按需设置每月流量上限（达到后暂停，`--limit 5GB`）、最高速度（`--cap 20`，单位 Mbit/s）和标签。随后告诉你配置文件和二维码在哪里；开启了订阅时还会给出设置链接。某一步失败时，它会说明已完成的部分和需要手动完成的命令，不会撤销任何东西。`--json` 以一份文档输出。

### 隐私

**隐私与防护…**（Mac 上在**工具**里；iPhone 上在**服务器维护**里的**隐私**；其他应用在**服务器维护**里的**隐私与防护**；或 `vpn-sync privacy <server>`）为每台服务器提供四个开关。每个开关互不影响，几秒钟生效，设备保持连接，继续使用现有的配置文件。

- **隔离设备：** 不开启时，VPN 上的设备可以互相访问，跨 VPN 也可以。开启后，访客的手机打不开你电脑的共享文件夹。**允许同一个人的设备互访**（默认开启）会放过属于同一[人员](#控制)的设备。`vpn-sync privacy <server> apart on|off [--same-person on|off]`。
- **加密 DNS：** 不管配置文件里写的是哪个 DNS 服务器，都由服务器替设备查询域名，并通过 TLS 发给 Quad9、Cloudflare、Mullvad 或 AliDNS（在中国境内可用的是这一个）。这样，服务器所在的网络和服务商就看不到查询了哪些网站；你选的 DNS 服务商能看到。服务器上运行着 AdGuard Home 时，由它为所有 VPN 查询，向谁查询在它的面板里设置（它默认的每秒 20 次限制会解除一次；如果你自己设了限制，Reality 和附加组件就不经过它）；如果没有加密，应用会说明。开启或关闭时，Hysteria2、Shadowsocks 和 TUIC 会重启一次，只需一两秒。`vpn-sync privacy <server> dns quad9|cloudflare|mullvad|alidns|off`。
- **少留日志：** 服务器的系统日志（journal）会记下设备何时、从哪里连接；开启后这些日志在 1 到 30 天后删除，更早的会立即删除，无法恢复。`/var/log` 文本文件里各 VPN 的记录也会清除。你自己的 SSH 登录记录仍留在系统的登录日志里。VPN Sync 自己保存的用量和连接报告不变。`vpn-sync privacy <server> logs DAYS|off`。
- **隐藏服务器内部信息：** 云服务商会在一个只有服务器能访问的地址上回答关于这台服务器的问题，有时答案里还有密钥。VPN 上的设备本来也能去问，开启后就不能了。`vpn-sync privacy <server> internals on|off`。

用这个版本的工具设置的新服务器，从一开始就开启第一项和最后一项。原有的服务器只有在你打开开关后才会改变。`vpn-sync privacy <server> off` 关闭全部四项。备份中包含这些设置。

### 访问家里

**访问家里…**（Mac 上在**工具**里；其他应用在**服务器维护**里的**访问家里**；或 `vpn-sync at-home <server>`）让你的设备在外面也能打开家里的东西：共享文件夹、打印机、摄像头、媒体播放器。由家里一台一直开着的设备主动连接服务器，所以不需要在家里的路由器上开放端口；宽带没有公网地址时也能用。

- **设置**时，从三种一直放在家里的设备中选一种：树莓派或其他 Linux 电脑（你会得到一条命令，粘贴到那里运行）、你正在用的这台 Mac（由 VPN Sync 完成，不需要密码，在你登录期间有效），或支持 WireGuard 设置的路由器。
- **选择共享什么。** 应用会在家里查找，并列出找到的东西，每一项都有一个开关。打开之前，什么都不共享。共享后会得到一个名字，例如 `nas.home`；应用知道怎么打开的，还会有**打开**按钮。
- **选择谁能访问：** 指定的设备，或某个人的全部设备。在你指定之前，谁都不能访问。家里的设备不能反过来连接服务器或你的设备。
- 适用于 WireGuard、OpenVPN 和 AmneziaWG。Reality 和以程序形式运行的附加组件无法告诉服务器这是谁的连接，所以不能通过它们访问家里。
- 服务器需要多开放一个 UDP 端口（51822，或下一个空闲端口）。VPN Sync 会尽可能在服务商的防火墙里放行；不能时，应用会告诉你是哪一个。
- **找不到名字时：** Android 的“私人 DNS”和浏览器自带的“安全 DNS”会去问别的服务器，它们不认识你的 `.home` 名字。请为此关闭它们，或使用应用显示的地址。
- 在设置“访问家里”之前生成的[中国直连](#配置文件与-ip-变化) WireGuard 配置文件不能通往家里；Mac 上的 VPN Sync 得知家里的网络后会重新生成，设备需要换用新的。
- **关闭“访问家里”…** 会从服务器上删除家里的密钥，家里原来设置的设备就再也连不上了。

### 两台服务器串联

设备菜单里的**两台服务器串联…**（或 `vpn-sync two-servers <server> on DEVICE OTHER_SERVER`）让一台设备从你的一台服务器进，从另一台出。第一台服务器知道设备的地址，但看不到它打开了哪些网站；第二台看得到网站，但只看到第一台服务器的地址。网站看到的是第二台。

- 使用 WireGuard。设备需要换一次新的配置文件或二维码。
- 第一台服务器只转发加密的数据包，没有打开它们的密钥。每台第二服务器要多用一个 UDP 端口（从 51841 开始），VPN Sync 会尽可能在服务商的防火墙里放行。
- 第二台服务器最好在另一个国家：两台在同一个国家时，网站看到的仍是那个国家。Mac 应用会提醒你。
- 速度会慢一些，因为数据要走更远的路；流量在两台服务器上都会计算。
- 暂停设备和限额在每台服务器上各自生效：要停止这条连接，请在第二台上操作。
- 第二台服务器上的设备是为此创建的，关闭时会删除。原来就有的设备会保留。
- 在第一台服务器上移除设备或更换它的密钥时，第二台上也会一并处理。如果那台连不上，会告诉你：在你处理之前，它在那里的密钥仍然有效。访客通行证自动到期后，`vpn-sync two-servers <server>` 会显示第二台上还留着什么，`off <device>` 会清除它。

### 发送到电视

Android TV 和 Google TV 版 VPN Sync（[安装方法](../README.zh-CN.md#安装)）让电视自己用 WireGuard 连接。不必用遥控器输入密钥，就能把设备的配置放到电视上：

1. 在电视上打开 VPN Sync，选择**从手机或电脑添加**。它会显示一个地址、一个代码和一个二维码。
2. 在装有 VPN Sync 的 iPhone 或 Android 手机上，用相机扫描二维码，选择设备，然后点按**发送**。或者对设备选择**发送到电视…**（Mac、Windows 和 Linux 上在它的 **…** 菜单里；手机上在它的配置文件处），输入地址和代码。在终端里：`vpn-sync to-tv <server> <device>`。
3. 在电视上按**连接**。第一次时，Android 会在电视上询问是否允许 VPN Sync 设置 VPN。

- 给电视单独建一个设备：两台设备不能同时使用同一个配置。
- 两边必须在同一个网络上，发送时电视上的其他 VPN 应用必须关闭，否则 Android 会挡住配置。iPhone 会询问一次是否允许 VPN Sync 使用本地网络。
- 配置直接发送到电视，并用代码加密。代码只能用一次，10 分钟内有效。
- 使用更强伪装的设备不能发送：电视应用还不支持它。
- 电视卖掉或丢失时：和其他设备一样，用 **更换密钥…** 或 **移除设备…**。

#### 在电视上管理服务器

电视还可以显示服务器的状态，并完成日常操作：暂停和恢复设备、重启某个 VPN、重启服务器、安装更新（安全更新、较新的 VPN 程序，以及 VPN Sync 在服务器上的工具）。**管理此服务器…** 会打开其他应用里的其余功能：添加设备和访客、限额、人员、隐私、网络、端口和服务器维护。

1. 在电视上选择**从手机或电脑添加**。
2. 发送服务器：在 Mac 上用**设置 → 其他设备 → 将服务器发送到电视…**；在手机、Windows 和 Linux 上用**设置 → 将服务器发送到电视…**，或者扫描电视上的二维码并选择**要管理的服务器**。在终端里：`vpn-sync to-tv --servers`。
3. 在电视上设置 6 位 PIN 码。之后电视的首页会出现**管理服务器**。

- 拿到遥控器的人都可以查看服务器、设备名称和地址。更改和**管理此服务器…** 会询问 PIN 码；输入后，在你离开服务器页面之前一直有效，5 分钟没有按键也会失效。连接和断开从不询问。
- 其他应用里拷贝、分享或保存的内容，在电视上显示为二维码：用需要它的设备扫描即可。OpenVPN 配置是文件，没有二维码；设备的设置链接会带上它。能看到屏幕的人也能扫描二维码。
- 在文本框里，按**确定**键打开键盘，按**返回**键关闭键盘。
- 只能在手机和电脑上进行的操作：添加服务器、导入和导出、备份，以及在服务商处停止或启动服务器。
- 输错 5 次后，电视会等待一分钟，之后每错一次等待更久。
- 忘记 PIN 码？重新发送服务器，再设置新的。发送的服务器总是取代电视上已有的服务器。
- 此时电视上存有服务器的 SSH 密钥。**管理服务器 → 移除…** 可以删除它们，不需要 PIN 码。如果存有服务器的电视丢失或被盗，请为这些服务器更换 SSH 密钥。

### 安全审计

**安全**（**工具 → 隐私与防护…** 的第二个标签页，或 `vpn-sync audit <server>`）检查 SSH 的密码登录和 root 登录、fail2ban、自动更新、谁能读取 VPN 密钥和机密、密钥有多旧，以及哪些 TCP 端口对互联网开放。它本身不会改动任何东西。如果 Reality 不在 TCP 443 上、伪装成了苹果的网站，或内核开启了 MPTCP，它也会指出。这里没有任何 VPN 需要 MPTCP：2026 年 12 月公布的一个漏洞（CVE-2026-98432）可能让陌生人经由它在装有旧版 Xray 的服务器上取得 root 权限。

**应用安全加固**（会先询问；命令行里是 `--harden`）做三件事：让保存机密的文件只有 root 可读，在内核中关闭 MPTCP（仍在用它监听的服务会短暂重启），并关闭 SSH 密码登录，但只在已设置密钥登录时才关闭，随后会确认 sshd 确实采用了这项更改。文件夹、sing-box 附加组件的文件（它们的用户组要读取）、防火墙、端口和所有 VPN 设置都保持不变。`vpn-sync server uninstall` 会把 SSH 和 MPTCP 的这两项设置撤销。

## 配置文件与 IP 变化

- **文件：** `.ovpn`，以及带二维码的 WireGuard `.conf`。Reality 和附加 VPN 提供链接和二维码。它们保存在 `~/Desktop/<server>-<ip>/`。
- **同步与检查：** 窗口的标题栏里只有一个状态按钮。它显示**已是最新**、**需要同步**之类的状态，点按即同步（⌘R）。**检查**会对比服务器上的配置文件与你的副本，并列出同步会改动什么；它在这个按钮的右键菜单里，也在**工具 → 检查**（⇧⌘R）。
- **新 IP：** 服务器会在开机时以及每 15 分钟自行重写配置文件。Mac 会拉取新副本并修复 OpenVPN Connect。配置了 Lightsail 密钥时，它会自动找到新 IP。
- **动态 DNS**（Mac 上的**编辑服务器…**，或 `vpn-sync ddns`）：配置文件和链接里用域名代替 IP，域名来自 [DuckDNS](https://www.duckdns.org) 或你自己放在 Cloudflare 上的域名。服务器会在开机时以及每 15 分钟把域名指向它的新 IP，所以 IP 变化后，设备继续使用已有的配置文件，不需要重写任何东西。开启时，服务器先把域名指向自己，等到这台服务器的解析器和一个公共解析器都确认之后，才会让每个配置文件、链接、设置页面和订阅地址都用上这个域名，要么全部，要么都不改。在 IP 变化之前，设备继续使用已有的配置文件，之后每台设备需要一次新的配置文件。**关闭**会把 IP 放回所有地方（每台设备又需要一次配置文件），域名指向哪里就保持原样。令牌保存在服务器上，仅 root 可读。如果移动域名失败，服务器每 15 分钟重试一次，并只提醒你一次。在中国的某些网络上，duckdns.org 的域名不一定能解析；用你自己的域名在那里更可靠。
- **IPv6**（Mac 上的**编辑服务器…** → IPv6，菜单里的*服务器* → IPv6，或 `vpn-sync ipv6`）：默认关闭。开启时，服务器会找到自己的公网 IPv6 地址，并确认它是服务器自己的全球地址；它的每个 VPN 也会监听 IPv6（OpenVPN 同时监听两种地址；WireGuard、AmneziaWG 和 sing-box 附加组件本来就支持；Xray/Reality 改为监听所有地址），服务器的防火墙会为 IPv6 放行 VPN 端口。在 Lightsail 上，VPN Sync 还会在 Lightsail 单独的 IPv6 防火墙里放行同样的端口，**关闭**时再关上。**没有动态 DNS 时**，OpenVPN 配置文件会多一行 IPv6 地址的 `remote`，在 IPv4 地址之后尝试，每台设备需要换一次新的 OpenVPN 配置文件。WireGuard 配置文件以及 VLESS、Hysteria2、TUIC、Shadowsocks 和 AmneziaWG 的链接只能写一个地址，所以仍用 IPv4。**有动态 DNS 时**，域名会在 IPv4 记录旁多一条 IPv6（AAAA）记录并保持更新，所有配置文件都不用改：域名同时指向两个地址，每个配置文件和链接都可以用任意一个。开启会让 OpenVPN 和 Xray 各重启一次，已连接的设备会重新连接。要么全部完成，要么全部不做：某一步失败时，一切都会恢复原状。**关闭**会撤销所有这些：AAAA 记录被删除，OpenVPN 恢复原来的监听方式，配置文件又只用 IPv4。没有公网 IPv6 地址的服务器无法开启，也照常使用。服务器的 IPv6 地址变化时，它会像处理 IPv4 一样，每 15 分钟自己重写配置文件（或 AAAA 记录）；IPv6 已开启但地址不再一致时，`vpn-sync doctor` 会提示。服务商的防火墙必须放行 VPN 端口的 IPv6；在 Lightsail 上 VPN Sync 会替你放行，其他地方需要你自己放行。
- **中国直连**（设备菜单中的**生成中国直连配置文件…**，或 `vpn-sync split`）：生成一份 WireGuard 和一份 OpenVPN 配置，让大部分中国地址（约 90%）不经过 VPN，依据 Mac 上的国家数据表。它们是文件，内容太大，无法用二维码；同步时会自动更新。使用其中的 WireGuard 配置时，除了用[访问家里](#访问家里)共享的东西，无法通过 VPN 访问其他私有网络。
- **每台设备一个地址：** 见[订阅](#订阅)。

## 被封锁的网络

- **封锁提醒：** Mac 每隔几分钟以及网络变化时，会通过 Wi-Fi 或以太网（而不是经过 VPN）向每个 VPN 端口发送真实的握手。如果某个端口没有响应，而同一服务器的其他端口有响应，它会告诉你哪个可能被封锁、哪个可用。iPhone、Android、Windows 和 Linux 应用会在打开服务器时检查。Hysteria2 和 TUIC 无法用这种方式检查。
- **VLESS + Reality：** 看起来像在访问普通的 HTTPS 网站，因此很难被封锁。Xray 从官方发布版下载并校验其校验和。可用于 V2Box、Streisand、FoXray 或 Shadowrocket，请保持应用为最新版本：Xray 从 26.9.8 起只接受新的密钥交换（X25519MLKEM768），内置 sing-box 早于 1.14.5 的应用得不到回应。**更改端口…** 中还可以选择它伪装的网站，以及开启 XHTTP：每台设备的第二个链接，用 HTTP 请求代替一条长连接，适合会切断第一个的网络（TCP 8448）。不是所有应用都支持 XHTTP；Clash 配置中不包含它。**查找更好的网站…**（在网站旁边）会从服务器试连大约二十个大型网站，并按速度从快到慢列出：合适的网站要能用 TLS 1.3、HTTP/2、有效证书和 X25519 密钥交换应答，离服务器机房近的最快。选定一个后 Reality 会重启，每台设备的链接都会改变（订阅会自动跟上）。不再提供苹果的网站：Xray 的作者提醒，伪装成它们的服务器更容易被封锁。在 iPhone、iPad 以及 Android、Windows 和 Linux 应用中，它在服务器的**端口**卡片里的 **Reality 的伪装网站**下。
- **Reality 应当用 TCP 443**，普通的 HTTPS 网站都在这个端口；用其他端口，服务器更容易被封锁。新服务器会把它装在这里，OpenVPN 则用 UDP 1194。1.12.0 之前设置的服务器保持原样（多半是 OpenVPN 用 TCP 443，Reality 用 8443），因为更改后每台设备都需要新的配置文件。要更改：在**更改端口…** 中先把 OpenVPN 移到 UDP 1194，再把 Reality 移到 443；或运行 `vpn-sync ports set <server> openvpn 1194 udp`，然后 `vpn-sync ports set <server> reality 443`。如果你所在的网络只放行 TCP 443，就让 OpenVPN 留在那里。
- **SSH 第二端口**（Mac 上的**编辑服务器…**，iPhone 上的服务器页面）：网络切断 SSH 时，应用会改用这个端口，并记住哪个可用。默认关闭，因为它会向互联网多开放一个端口（TCP 8447）。只接受密钥登录，与服务器自己的 SSH 分开运行，不会改动后者。

- **更强的伪装**（Mac 上的**工具 → 更强的伪装…**；其他应用在**服务器维护**里；或 `vpn-sync disguise <server>`）：用于连 AmneziaWG 也能识别的网络。它使用 AmneziaWG 3.1，会加密数据包的头部，并让长度不断变化；它与标准伪装同时运行，所以可以一台一台地切换设备。设备需要新的配置文件，以及 AmneziaVPN 5.0.1.5 或 AmneziaWG 3.1 或更高版本；在设备用新的配置文件连接之前，原来的仍然有效。应用会显示哪些设备已经用它连接过。需要先安装 AmneziaWG 附加组件。网络会不断学习：据 AmneziaWG 的开发者说，2026 年起有些网络已能屏蔽它的 1.5 和 2 版。仍在用第 2 版的服务器会有提示，**更新伪装**（`vpn-sync disguise <server> renew`）会换成 3.1；之后这些设备要再导入一次新的配置文件，在此之前标准的配置文件照常可用。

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

- **交换文件：** 适合内存只有 512 MB 或 1 GB 且没有交换空间的服务器。用 1 GB 磁盘空间充当内存，服务器自身的更新就不会把内存用完而导致服务器停止响应。服务器需要它时，“维护”中会有提示。服务器原有的交换空间不会被改动。在内存不到约 1.2 GB 且没有交换空间的服务器上，**配置…** 和更新服务器工具时会在安装其他东西之前自动添加它，所以 512 MB 的最小套餐也足够运行 OpenVPN、WireGuard 和 Reality。它需要 2 GB 空闲磁盘；不够时，配置过程会说明并继续。在附加组件里移除后，不会再自动添加。
- **AmneziaWG** 是更难被识别的 WireGuard，每台设备有用于 AmneziaWG 应用的配置文件和二维码。需要 Ubuntu 22.04 或更新版本、900 MB 内存（含交换空间），且未启用 Secure Boot。安装时会编译内核模块，约需 5 分钟，期间对该服务器的其他更改会等待或提示稍后再试。
- Hysteria2、Shadowsocks 和 TUIC 由 sing-box 运行，每台设备都有链接和二维码。Hysteria2 和 TUIC 使用服务器自己的证书，没有任何机构认识它，所以它们的链接会让应用跳过这项检查。链接里同时写明了证书本身（`pinSHA256`）：能把服务器与它绑定的应用，不会把别的服务器当成你的。Hysteria 自己的应用可以，使用订阅配置文件的基于 Clash Meta 的应用也可以；做不到的应用照旧。基于 Xray 的应用（例如 v2rayNG）已经完全不能跳过这项检查：它们只认链接里写明的证书，所以链接在这些应用里可以直接使用。TUIC 需要基于 sing-box 或 Clash Meta 的应用，因为 Xray 没有 TUIC。无论如何，Hysteria2 的混淆密码都能挡住陌生人。
- **端口跳跃**（**+** 中 Hysteria2 一栏）：一段 UDP 端口（默认 20000-20199）都通向 Hysteria2 自己的端口，并写在它的链接里，适合会对单个端口限速的网络。开启之前保持关闭。在 Lightsail、Hetzner、DigitalOcean 和 Vultr 上，这段端口会自动在它们的防火墙中开放；在其他服务商那里，请自己开放。
- **每台设备的流量**（Hysteria2、Shadowsocks 和 TUIC；**+** 中的 **统计流量**，或 `vpn-sync addon <server> count on`）：和其他 VPN 一样统计，计入用量、限额、暂停、提醒和两个应用。开启之前保持关闭，因为它要占用内存：服务器上的一个小程序（约 20 MB，最多 64 MB）一直连着 sing-box，sing-box 会告诉它每个连接的情况，它再按设备加总。只有装了这三者之一时它才运行。开启或关闭会让它们短暂重启；关闭后所有相关的东西都会被拿掉。无论哪一方重启、服务器重启、sing-box 更新，还是附加组件增减，它都会接着统计，而且不会重复计算。它可能漏掉的：sing-box 停止时每个仍打开的连接的最后一秒（添加、删除或暂停设备以及更新时它都会重启）；计数程序本身没有运行期间结束、而 sing-box 已经忘掉的连接（计数程序出错后几秒内会重新启动，sing-box 每次整理内存时都会忘掉已结束的连接；这样的连接最多漏掉最后约 12 秒）；服务器忙到计数程序跟不上每秒数千个连接时，sing-box 来不及等待的部分；以及偶尔，连接刚发完数据就关闭时的最后一点数据，因为 sing-box 有时在加完之前就报告连接结束（测试中，大约每一百个极短的连接里有一个少算了一次 82 字节的请求）。`vpn-sync addon <server> count status` 会按 sing-box 自己的总数说明漏掉了多少。
- **你自己的脚本：** 以 root 身份运行之前会先给你看。之后 VPN Sync 会管理它添加的服务和端口。
- 移除附加组件会删除它安装的内容，并恢复它改过的设置。它带来的软件包可能会留下，自定义脚本的文件也会保留。

## 订阅

每台设备一个 https 地址，包含它的 Reality、Hysteria2、Shadowsocks 和 TUIC 服务器。Shadowrocket、Stash、Hiddify、Streisand 或 V2Box 会自动重新读取，新增的服务器和更改的链接无需再发送。读取 Clash 配置的应用还会让中国网站直连。

- **开启**（每台服务器）：点按服务旁边的 **+**，选择**订阅** → **开启…**。服务器会创建 Let's Encrypt 账户并为其 IP 获取证书。需要 TCP 80 和 8446，在 Lightsail、Hetzner、DigitalOcean 和 Vultr 上会自动开放。
- **设备的地址：** 在 Mac 上选择设备菜单中的**订阅地址…**，或在 iPhone 上打开设备页面：二维码、复制，以及**新地址…**（旧地址随即失效）。
- 地址中带有服务器的 IP。使用静态 IP 时保持不变；否则 IP 变化后地址也会改变。开启动态 DNS 后，地址里是域名，并带有该域名的证书，不会再变。开启或关闭动态 DNS 会让每个地址变一次（新证书就位后，旧地址失效）。
- **一次性设置链接**（Mac 上与地址在一起，iPhone 上在设备页面）：一个包含设备配置文件、二维码和所需应用的页面，支持中英文。在 1 小时到 7 天内可以打开，打开后 15 分钟内有效，任何拿到链接的人都能用：请发给一个人，不要发到群里。打开需要点按，因此聊天应用的预览不会用掉它。**收回**会使其失效。这个页面会判断它是在什么设备上打开的，并把那个系统的指南放在最前面。在微信、QQ、钉钉、Line、Facebook、Instagram 或 Telegram 里打开时，它会说明：这些应用的浏览器无法把配置文件交给 VPN 应用。设备上装了 Hiddify 的话，**添加到 Hiddify** 一步就能把订阅地址添加进去。各个系统用哪个应用：见[应用页面](https://vpnsync.bionicloud.net/zh/apps/)。
- **自动连接…**（Mac 上在设备的 **…** 菜单里，其他应用与设置链接在一起）为需要自动开启 VPN 的设备生成这样一个页面：**外出时**（使用移动数据，或连上你没有列出的任何 Wi-Fi 时）、**始终**，或**仅移动数据**。只需三步：安装免费的 WireGuard 应用，下载描述文件，在“设置”里允许（然后打开一次 WireGuard）。适用于 iPhone、iPad 和 Mac；在 Mac 上，以太网算作外出。在 Android 上，页面会说明如何打开“始终开启的 VPN”，它没有信任的 Wi-Fi 列表。Wi-Fi 只按名称识别，别人也可以起同样的名称，所以不要信任“Free WiFi”这类常见名称。要更改时再发一个新链接，新的描述文件会取代旧的。`vpn-sync sub <server> invite DEVICE --auto away|always|mobile [--trust WIFI]...`。
- **选择网站…**（在设备菜单里，或 `vpn-sync sub <server> sites <device>`）：这一台设备上哪些网站使用 VPN：**全部**、**除部分外全部**（选中的直连）或**仅部分**（其余直连）。可以选择分组（中国网站、流媒体、AI 应用、社交媒体），也可以输入网站，它下面的所有网址都算在内。适用于使用该设备订阅的 Clash 类应用，例如 Clash Verge、FlClash 或 Mihomo Party，应用刷新订阅后生效。WireGuard 和 OpenVPN 配置文件只认地址、不认网站，它们可以使用中国直连。
- **还剩多少：** 设备有每月或每日限额、或者有最后一天时，会告诉它的应用还剩多少流量和多少天（`subscription-userinfo` 头，Hiddify、Clash 和 mihomo 类应用、v2rayN 以及基于 sing-box 的应用会显示），设置页面上也会写出来，例如“本月还剩 3.2 GB（共 10 GB），最后一天是12月31日”。算的是设备自己的限额，不是它所属人员的；数字最多晚一分钟。
- **设备自己的页面：** 给设备使用者看的长期页面，支持中英文：是否正在使用、通过哪种 VPN（或者上次是什么时候），为什么被暂停、什么时候恢复，还剩多少，今天和本月用了多少，最近 30 天每天和今天每小时的图表，以及上网时段。上面只有这台设备在这台服务器上的用量，每分钟更新；数字过时的话会写明。设置页面上有它的链接，订阅也会把它告诉应用（`profile-web-page-url` 头，Hiddify 会显示），`vpn-sync sub <server> page DEVICE` 会显示它的地址。它有自己的密钥：只能打开这个页面，不能用 VPN。给设备换新地址（**换一个新地址…**）时，页面地址也会随之更换。**订阅地址…** 里可以**打开**它或**拷贝链接**。
- **给所有人留言：** Mac 上分流模式旁边的**留言…**，其他应用在服务器的 **…** 菜单里（或 `vpn-sync sub <server> notice set "周日换新地址" --days 7`）会在每台设备的页面和设置页面顶部显示一段留言，最多 500 个字符，直到你移除它，或只显示几天。**在哪里可以找你**（`vpn-sync sub <server> contact ADDRESS`）会在每个页面底部放上联系你的链接：网址或邮箱地址。如果是网址，能显示联系方式的 VPN 应用也会得到它（`support-url` 头）。有页面地址的人都能看到这两项。
- **分流模式**（在订阅的设置里，或 `vpn-sync sub <server> routing china-direct|global|streaming|status`）：**中国直连**（和以前一样）、**全局代理**或**流媒体与 AI**。要一直直连的域名用 `vpn-sync sub <server> bypass list|add DOMAIN|remove DOMAIN|clear` 管理。
- 服务器开启 IPv6 后，订阅也通过 IPv6 提供。
- **一个地址包含多台服务器**需在终端操作，因为持有者也能使用那些服务器：`vpn-sync sub <server> push <device> <other server>`。

## 备份与迁移

在 Mac 应用的**设置 → 备份**中选择文件夹、口令（保存在这台 Mac 的钥匙串中）、每天或每周，以及保留几份。应用打开时运行，错过的会在下次补上。**恢复…** 也在那里。也可以在终端中操作：

```
vpn-sync backup tokyo ~/tokyo.vpnbackup
vpn-sync restore osaka ~/tokyo.vpnbackup
```

- **包含：** OpenVPN 证书、WireGuard 对端、设备的配置文件，Reality、Hysteria2、Shadowsocks 2022、TUIC 和 AmneziaWG 及其用户，AdGuard Home 的设置，服务器提醒及所监视的服务器和心跳，带令牌的动态 DNS，IPv6 是否开启，Hysteria2、Shadowsocks 和 TUIC 上每台设备的流量是否统计，以及限额（包括同时使用的地方和设备的上限）、最后一天、暂停状态和用量。安全更新、fail2ban、BBR 和 Netdata 会重新安装。
- **不包含：** 订阅地址（其中带有服务器的地址）、你自己的脚本、24 小时报告，以及 AdGuard Home 的统计和查询日志。它会列出你原来用过哪些，方便重新设置。
- **口令**不会保存在服务器或文件中（如果在“设置”里使用，Mac 的钥匙串中有一份），没有它就无法打开文件。如果文件被改动或口令错误，会在解密之前就拒绝。
- **恢复**需要一台已添加到 VPN Sync 的服务器。它会在相同端口上安装相同的 VPN，放回密钥和设备，并把新 IP 写入每个配置文件。如果有 VPN 无法启动，服务器会恢复原状。
- **设备会自动重连**的情况：新服务器接管了原来的静态 IP（如 Lightsail 或 EC2），或配置文件使用域名并且你在一周内将它指向新服务器。否则设备需要新的配置文件。如果 IP 直接设在服务器自己的网卡上，请在恢复之前先迁移 IP。
- **备份中有动态 DNS** 时，新服务器会在恢复的最后一步接管域名（需几分钟），设备用已有的配置文件重新连接。请在旧服务器上关闭动态 DNS，或将它关机：只要它开着动态 DNS，就会在 15 分钟内把域名抢回去。如果域名无法移动，配置文件会改用新 IP，恢复时会说明；再用同一个域名开启后，设备的配置文件无需更改即可使用。
- **备份中开启了 IPv6** 时，恢复会在动态 DNS 之前重新开启它，之后域名也会指向新服务器的 IPv6 地址。没有公网 IPv6 地址的服务器会说明这一点，恢复照常继续。
- **AmneziaWG** 最先安装（需要编译模块的服务器上约 5 分钟）。在不支持它的服务器上，其余内容照常恢复，并说明原因；以后再安装时，它的设备会得到新的配置文件。**AdGuard Home** 如果能用备份的设置响应，就采用这些设置；否则保留自己的设置，并说明。备份里有它的设置和登录信息，没有它下载的列表和统计数据：恢复之后列表需要重新下载，在面板的拦截列表页面点**检查更新**可以立刻下载。**提醒**由新服务器以它自己的名称发出。
- 含有 AmneziaWG、AdGuard Home、Netdata、提醒、心跳、动态 DNS 或 IPv6 的备份，需要 VPN Sync 1.6.0 或更高版本才能恢复；旧版本会在做任何更改之前拒绝它。VPN Sync 1.6.0 恢复含有 IPv6 的备份时，IPv6 保持关闭。
- **已有 VPN 的服务器**不会被改动，除非加上 `--replace`。之后它的设备以备份为准：备份之后添加的设备会失效，之后删除的设备会重新可用。备份中没有的 Reality 和附加组件会保留现有用户。原有内容保存在 `/root/vpn-sync-backups/before-restore-….tar.gz`（未加密，仅 root 可读；可在服务器上用 `vpn-backup restore` 恢复）。
- 新服务器正常后，请关闭旧服务器。两台同时运行时，同一组密钥对两台都有效。

## AWS Lightsail

使用 Lightsail 密钥后（所需策略见**设置 → 云服务 → Lightsail**）：

- **启动和停止：** 在 Mac、菜单栏或 iPhone 上操作。Lightsail 防火墙保持不变。
- **设为静态 IP：** 一键完成。地址会变一次，之后不再变。
- **流量额度：** 本月流量与套餐的对比，以及到月底的预计用量。**超额保护**就在这张卡片里（见[控制](#控制)）。
- **快照：** 安装或更改端口之前创建一个，只保留最新完成的。回滚需要在 Lightsail 控制台手动操作。Lightsail 会对快照收费。
- **防火墙：** 安装、迁移或移除 VPN 时，端口会随之开放和关闭。

这个密钥可以读取实例及其流量、启动和停止实例、更改防火墙端口、绑定静态 IP，以及创建和删除快照。它不能创建或删除实例。

**添加服务器…** 和**编辑服务器…** 可以填 Lightsail 实例名（命令行是 `--instance`）。

## Hetzner、DigitalOcean 和 Vultr

在 Hetzner Cloud、DigitalOcean 或 Vultr 上的服务器，也能得到和 Lightsail 上一样的帮助：在 Mac 应用里、在 iPhone 上，以及通过命令行。告诉 VPN Sync 服务器在哪里，再给它一个该服务商的 API 令牌。

在 Mac 应用里：打开**设置 → 云服务**，在顶部选择服务商，粘贴令牌，点击**存储令牌**（**删除令牌**会再把它从钥匙串中删除；页面上也会说明令牌需要哪些权限）。然后在**管理服务器**中点击 **添加服务器…** 或 **编辑…**，在**云服务商**一栏选择服务商，再从它的列表中选择服务器：VPN Sync 会向服务商查询令牌能碰到的服务器，所以不需要手动输入 ID。之后，服务器的**电源**菜单里有停止、启动、重启服务器和打开 Hetzner 控制台（或 DigitalOcean、Vultr 的），**端口**菜单里有在 Hetzner 防火墙中放行这些端口，流量标签页会显示 Hetzner 和 Vultr 上本月的流量。

通过命令行：

```
vpn-sync cloud token set hetzner                 asks for the token (or reads it from stdin)
vpn-sync cloud list hetzner                      the servers the token reaches, with their ids
vpn-sync server edit tokyo --provider hetzner --provider-id 42
```

`vpn-sync cloud policy hetzner`（或 `digitalocean`、`vultr`）会说明令牌需要哪些权限，以及在哪里创建。每家服务商一个令牌，和 Lightsail 密钥一样保存在钥匙串中。它不会写进文件，不会显示出来，也不会出现在其他程序看得到的命令行里。保存之前，VPN Sync 会先问服务商是否接受它；被拒绝的令牌不会保存，之前保存的令牌保持不变。（Vultr 会拒绝来自其访问控制列表之外地址的正确密钥；这时它也会说明。）

之后，`vpn-sync cloud` 对这台服务器做的事，和 `vpn-sync aws` 在 Lightsail 上做的一样，用的词也一样。对 Lightsail 上的服务器，`vpn-sync cloud` 直接运行 `vpn-sync aws`：

- **启动和停止：** `cloud stop`、`cloud start`、`cloud restart`、`cloud state`。服务商的防火墙保持不变。服务器 2 分钟后还没关机，重启会直接切断电源。在 Vultr 上，停止总是强制停止：它的 API 没有别的方式。
- **地址不变：** 这三家在停止和启动之后都保留地址，所以不需要设置静态 IP。`cloud static-ip` 会这样说明；VPN Sync 查到的 IP 只在旧地址没有响应时才用。
- **快照：** 和 Lightsail 一样，安装或更改端口之前创建一个，只保留最新完成的。回滚需要在服务商的控制台手动操作。服务商会对快照收费。
- **流量额度：** 在 Hetzner 和 Vultr 上，本月出站流量与套餐的对比。那里只有出站流量计入额度。Hetzner 按它的计费月计算，VPN Sync 把它当作日历月。DigitalOcean 的额度是整个账户共用的，它的 API 没有单个 droplet 的额度，所以 `cloud allowance` 会这样说明。
- **防火墙：** 安装、迁移或移除 VPN 时，端口会在服务商放在服务器前面的防火墙中随之开放和关闭（Hetzner 防火墙、DigitalOcean 云防火墙、Vultr 防火墙组）。`cloud firewall` 会列出这些防火墙、它们的规则，以及它们还保护哪些服务器。
- **删除服务器：** `cloud delete <server>` 会在服务商那里彻底删除服务器本身，连同它的磁盘和上面的一切，然后把它从这台 Mac 上移除。Lightsail 上的服务器也一样。在 Mac 应用里：**管理服务器**，⋯ 菜单，**在 Lightsail 上删除…**（或 Hetzner、DigitalOcean、Vultr）。它先列出会删除什么、保留什么（`--dry-run` 只列出这些），在你输入服务器的名称之前什么都不会删除（脚本里用 `--confirm NAME`；`--yes` 不够）。服务器本身最先删除，所以无权删除的密钥或令牌什么都不会改动。Lightsail 的静态 IP 会一起释放，因为没有挂到任何实例上的静态 IP 会计费。VPN Sync 为它创建的快照会保留，服务商会继续收费，除非你勾选**同时删除快照**（`--snapshots`）。它在那里的其他东西都会保留：额外的磁盘、手动创建的快照、保留的地址。还有别的服务器经由它连接，或这台 Mac 上还有另一个条目指向同一台服务器时，会被拒绝。如果删除请求的回应没有收到，VPN Sync 会再问一次服务商它是否还在，而不是猜测。通常的 Lightsail 密钥策略特意不允许删除：`vpn-sync aws policy --delete` 会打印加上了 `lightsail:DeleteInstance`、`lightsail:ReleaseStaticIp` 和 `lightsail:GetStaticIps` 的策略；使用自定义权限的 DigitalOcean 令牌需要 `droplet:delete`。没有这些权限时 VPN Sync 会说明，你可以改在服务商的控制台里删除。

VPN Sync 在服务商防火墙中做的事被限制得很窄：

- 它只会删除 VPN Sync 自己添加的规则。在 Hetzner 和 Vultr 上，这些规则的说明里写着；DigitalOcean 的规则没有地方写，所以这台 Mac 把自己添加的规则记在 `~/.config/vpn-sync/cloud-rules` 中；其中的规则只有在和添加时完全一样（来源是所有地址，没有别的）时，才算作 VPN Sync 的规则。
- 有规则放行全部 IPv4（服务器开启 IPv6 后还要放行全部 IPv6：只对 IPv4 开放的端口会补上 IPv6 那一半）时，端口才算已放行。如果某条规则正好针对这个端口，却只放行部分地址，那是你的选择：VPN Sync 保持原样，不添加任何规则，并会说明（Lightsail 防火墙也是这样）。`report` 会把这样的端口显示为受限。
- 它从不碰 SSH 用来进入的规则，也不碰第二个 SSH 端口的规则。
- 服务器在服务商那里没有防火墙时，保持原样：VPN Sync 不会创建防火墙。
- 防火墙同时保护其他服务器时（Vultr 防火墙组、按标签应用的 DigitalOcean 防火墙、用在几台服务器上或按标签应用的 Hetzner 防火墙；按标签应用的即使现在只有这台服务器带着标签也算），它会先说出是哪些服务器，并在更改之前询问。脚本里可以加 `--yes`，事先对所有这样的防火墙表示同意；`VPNSYNC_FW_OK="ID ID"` 只对这些防火墙表示同意（它们的 ID 见 `vpn-sync cloud firewall`），其他的防火墙就像没有同意一样保持原样。没有同意时，这个防火墙里什么都不会变：更改端口会在开始之前停下（也在创建快照之前，所以不会为它付费），并会说明。你在它后面的另一台服务器还在用的端口，会保持开放。Mac 应用会对每个这样的防火墙在单独的窗口中问同样的问题，并说出其他服务器；在你点击**也为它们更改**之前，那里什么都不会变，点“取消”则防火墙保持原样。安装、恢复或安装附加组件之后，如果共享的防火墙让它们的端口保持关闭，同意后会在这个防火墙里放行这台服务器的全部 VPN 端口（就像 `vpn-sync ports open`）。iPhone 从不更改这样的防火墙：它会说明是哪一个，并交给 Mac 处理。

令牌能碰到什么：Hetzner 令牌能碰到它所在项目的所有服务器，Vultr 密钥能碰到整个账户。DigitalOcean 令牌可以只给 VPN Sync 需要的权限范围（`vpn-sync cloud policy digitalocean` 会列出）。Vultr 的密钥只能从它的访问控制中列出的地址使用，所以要把这台 Mac 的地址加进去。

### 腾讯云、阿里云和华为云

它们的轻量服务器用法相同：腾讯云的**轻量应用服务器（Lighthouse）**、阿里云的**轻量应用服务器**，以及华为云的
**Flexus L 实例**（和它的其他云服务器）。与上面几家相比，有三点不同。

- **用访问密钥，不用令牌。** 每家的密钥都由一个 ID 和一个密钥组成（腾讯云叫 SecretId 和 SecretKey，阿里云叫
  AccessKey ID 和 AccessKey Secret，华为云叫 AK 和 SK）。在 Mac 应用中：**设置 → 云服务**，选 Tencent、Alibaba 或
  Huawei，两项都填好，点**存储密钥**。在命令行中，`vpn-sync cloud token set tencent`（或 `alibaba`、`huawei`）会
  依次询问这两项。保存之前会先问服务商是否接受这个密钥；页面上（或 `vpn-sync cloud policy tencent`）会说明密钥需要
  哪些权限。请用子用户的密钥，只给这些权限，不要用主账号的。
- **服务器由地区和 ID 表示。** 这几家把各个地区分开管理，所以 VPN Sync 把服务器的 ID 写成“地区:ID”，例如
  `ap-singapore:lhins-abc12345`。Mac 应用的 **添加服务器…** 和 **编辑…** 会列出你的服务器供你选择；
  `vpn-sync cloud list tencent` 会打印这些 ID，用于 `--provider tencent --provider-id …`。
- **服务器按月购买。** **创建云服务器…** 和 `vpn-sync cloud create tencent`（或 `alibaba`）会从服务商读取地区、套餐
  和价格，把套餐和费用给你看，在你同意之前什么都不买。同意后会立即从你在那里的账户支付一个月的费用。新的 SSH 密钥
  是 RSA 的（这几家不接受别的），在服务器运行后绑定，这会让它重启一次；整个过程需要几分钟，最后服务器会被添加到
  VPN Sync。

各家支持的功能：

| | 腾讯云 | 阿里云 | 华为云 |
|---|---|---|---|
| 停止、启动、重启、状态和地址 | 支持 | 支持 | 支持 |
| 防火墙端口 | 服务器自己的防火墙 | 服务器自己的防火墙 | 它的安全组，可能与其他服务器共用 |
| 快照 | 支持 | 支持 | 不支持 |
| 流量额度（出站流量） | 支持 | 支持 | 不支持 |
| 购买服务器 | 支持 | 支持 | 不支持：在控制台购买后再添加 |
| 在服务商处删除 | 支持：先退还（按腾讯云的规则退款），再销毁 | 不支持：API 没有这个功能，请在控制台退订 | 支持 Flexus L 实例：为它办理退订 |

在华为云上，同一地区的所有 Flexus L 实例都放在同一个安全组里，所以在那里放行一个端口，其他实例也会放行：VPN Sync
会列出它们并先征求你的同意，和任何共用的防火墙一样。iPhone、Android、Windows 和 Linux 应用在 Mac 的导出文件包含
密钥（**包含 Tencent Cloud 密钥**等）之后，可以停止和启动这些服务器、显示流量额度并放行端口；它们不能购买或删除
服务器。

这部分是根据服务商公开的 API 说明编写的，并用模拟的服务商测试过，没有在真实账户上运行过。在那里搭建 VPN 之前，请
先查看各服务商的条款是否允许：有些不允许，尤其是在中国大陆的地区。

### 创建云服务器

**创建云服务器…**（**工具**）在 Lightsail、Hetzner、DigitalOcean、Vultr、腾讯云或阿里云上创建一台新的 Ubuntu 24.04 服务器，并生成一把新的 SSH 密钥。它会先给你看区域、套餐和价格，你同意之后才会创建。512 MB 内存的套餐足够运行这些 VPN：Lightsail 和 DigitalOcean 在列出的每个区域都有，Vultr 只在 New Jersey 提供。服务器是空的：之后照常用**添加服务器…** 和**配置…**。同名的服务器它不会再建第二台。如果请求发出后服务商没有应答，它会保留密钥，并提示你去服务商的控制台查看。

在命令行里，`vpn-sync cloud create <provider> <name> --region REGION --size SIZE` 做同样的事，支持 `lightsail`、`hetzner`、`digitalocean`、`vultr`、`tencent` 和 `alibaba`：

```
vpn-sync cloud regions hetzner                 the regions, with the word --region takes
vpn-sync cloud sizes hetzner --region fsn1     the sizes with their monthly prices, as the provider gives them
vpn-sync cloud create hetzner tokyo2 --region fsn1 --size cx22 --dry-run     only show the plan and the price
vpn-sync cloud create hetzner tokyo2 --region fsn1 --size cx22 --install     make it, then install the VPNs on it
```

- 区域和规格会向服务商核对，并显示方案和每月价格（Hetzner 的是含税价，按该区域计）。创建之前会先询问；`--yes` 表示事先同意，供脚本使用；没有终端又没有 `--yes` 时什么也不会创建。`--dry-run` 在显示方案后停止。
- 创建服务器的请求只发送一次，绝不重发。如果应答丢了，就向服务商查询这个名字的服务器：有就接着用，没有就告诉你它可能仍在创建中。
- 新的 ed25519 密钥保存在 `~/.config/vpn-sync/keys/`。令牌和其他 `cloud` 命令一样通过 curl 的标准输入传递，绝不出现在命令行里。
- 服务器启动后，会连同它出示的主机密钥一起加入 VPN Sync 的服务器列表，并打印密钥指纹（此时还没有别的办法核对它）。`--install` 随后运行 `vpn-sync server install`；否则会询问或提示你去运行。
- 某一步失败时，它会说明服务商那里现在有什么、到哪里去删除。VPN Sync 绝不会自己删除任何东西。`--json` 输出一份文档，说明做了什么、还剩什么。

### 命令行里的空闲自动关机

`vpn-sync idle` 是应用里**空闲自动关机**的终端或定时任务版本，设置相同：`vpn-sync idle set 4` 保存的设置就是应用概览里显示的，反过来也一样。

```
vpn-sync idle                          the setting, the timer, and each server's clock
vpn-sync idle set 4                    stop a cloud server after 4 hours with no use (off, 2, 4, 8 or 24)
vpn-sync idle check --dry-run          look once and say what it would stop, saving and stopping nothing
vpn-sync idle check                    look once: stop what has been idle long enough
vpn-sync idle watch --interval 300     look again and again, until Ctrl-C
vpn-sync idle auto on                  a timer that looks every 5 minutes, also when the Mac app is closed
vpn-sync idle keep tokyo on            never stop this one (the app never stops the server that is chosen)
```

- 停止服务器用 `cloud stop --keep-ports`（Lightsail 上是 `aws stop --keep-ports`）：VPN 端口保持开放，所以再启动就一切恢复。和应用里一样，它不会省钱。
- 每次 `idle check` 对每台服务器看一次。只有彼此相隔不超过 10 分钟的检查才连续计时，所以睡眠一夜、断线或定时器没有运行，都会让计时重新开始。一台服务器的第一次检查只是开始计时。
- 有设备通过 OpenVPN 或 WireGuard 在线、它统计的用量增加了，或自上次检查以来经过它的流量超过 300,000 字节，都算在使用。流量计数器回退也算使用。如果 Reality 或附加组件没有统计用量，已连接但几乎没有流量的设备就和没人使用分不清：请保留这样的服务器（`idle keep`），或开启用量统计。
- 它绝不会停止：在保留名单上的服务器；其他服务器经由它连接的服务器；这里没有保存云令牌或密钥的服务器；无法通过 SSH 读取的服务器；没有流量计数器或计数器停住不动的服务器（没有 `vnstat` 就看不到使用情况）；以及你唯一的一台服务器。被另一台用 `alerts` 监视的服务器停止后，那一台会提醒说它不再应答。
- `--json` 输出每台服务器的处理结果。`--hours N` 用保存值之外的时限检查；没有设置小时数时，`idle check` 什么也不做。停止失败会说明，以状态 1 结束，并在下一次检查时重试。
- `auto on` 在 Mac 上是 LaunchAgent，在 Linux 上是 systemd 用户定时器；没有用户管理器时，会打印做同样事情的那一行 crontab。它的输出记录在 `~/.config/vpn-sync/idle.log`。

## iPhone 和 iPad

同一个应用在两者上运行。无需 Mac，通过 SSH 管理同样的服务器：实时视图、24 小时报告、端口、流量额度、服务器状态、测速、限额、设备与配置文件、服务、启动与停止。**检查配置文件**会告诉你配置文件是否使用当前 IP，以及自上次以来有什么变化。

- 还没有服务器时，首屏的**用示例服务器试试**会打开虚构的服务器，供你四处看看；顶部的**离开示例**返回。不会动到你自己的服务器、密钥和设置。Android、Windows 和 Linux 应用也一样。
- **无需 Mac 配置新服务器**（Android、Windows 和 Linux 应用）：手动添加服务器后，**配置此服务器…** 会检查它上面已有的内容，按与 Mac 相同的默认值提供 OpenVPN、WireGuard 和 VLESS + Reality，上传服务器工具并运行安装程序，同时显示它的输出。它会说明哪些端口必须开放；应用保存了服务商的密钥或令牌时，会在服务商的防火墙中替你开放。服务器工具比应用旧时，维护卡片里的**更新工具…** 做同样的事。
- **设置**里有网站、工作原理和隐私页面（应用保存什么、和谁通信）的链接。
- **访客通行证**在服务器的 **…** 菜单里，**设备丢失 — 吊销并重新签发…** 在设备的菜单里。
- **服务器维护**（服务器页面上的一张卡片；工具早于 1.12.0 的服务器会提示，需要在 Mac 上“设置”）：**安全审计**（`vpn-audit`：每项检查标为正常、警告或问题，以及**应用安全加固**：收紧机密文件的权限，存在密钥登录时关闭 SSH 密码登录，并关闭 MPTCP）；**服务器提醒**（ntfy、Telegram 或 Webhook，中文或英文，测试、关闭，以及心跳地址）；**动态 DNS**（DuckDNS 或 Cloudflare，或关闭）；以及**备份**：用输入两次的口令加密成一个文件（没有口令，文件毫无用处），交给分享面板或“文件”。它与 `vpn-sync backup` 做出的文件相同。恢复仍在电脑上进行。令牌和地址通过 SSH 发给服务器，不会再次显示，也不会保存在手机上。
- **超额保护**开关在流量额度卡片里：开启时会让你选择要保留的设备（手机上没有置顶），每次读取额度后，也会把服务商给出的已用流量告诉服务器。
- 服务器列表会显示总速度、每台服务器的响应时间，以及一行“当前最佳”。
- 速度可以用 MB/s 或 Mbit/s（**设置 → 显示**）。报告可以看 24 小时、3 天或 7 天。**全部更新…** 会更新服务器上的程序。iPhone 也支持横屏。
- 连接时，应用会并行尝试服务器的各个地址和 SSH 端口，每次间隔 2.5 秒，使用第一个能登录的。没有已知的第二个 SSH 端口时，也会试 8447 端口，可用就记住它。服务商告知服务器地址变了时，会立即重新连接。下一次连接建立期间，应用会先显示上一次连接时的设备和端口。

**在 iPad 上**，服务器列在侧边栏，所选服务器的页面在旁边；应用打开时显示你上次看的服务器。窗口很窄时（Slide Over、窄的分屏），它的用法与 iPhone 相同：先是列表，再是服务器。四个方向都可以使用，各个表单以面板形式显示在屏幕中央。

**快捷指令和 Siri：** **谁在线**、**最佳 VPN 服务器**、**创建访客通行证**、**启动或停止服务器**（云服务器）、**暂停设备**、**恢复设备**和**打开服务器**。应用锁开启时会要求 Face ID，暂停、停止服务器和创建访客通行证前会先询问。没有小组件：它们需要付费的 Apple 账户。

在 Mac 上通过**设置 → 其他设备 → 导出到其他设备…** 完成设置。要使用 Lightsail 功能，请勾选**包含 Lightsail 密钥**；服务器在 Hetzner（或 DigitalOcean、Vultr）上时，勾选**包含 Hetzner 令牌**。每一项都单独询问，并且只放进加密文件。同一个文件也可以设置 Android、Windows 和 Linux 应用：**复制到 Android 手机**会把它放进用数据线连接的手机的“下载”文件夹。这需要在手机的开发者选项中打开 USB 调试，并在 Mac 上安装 Google 的 `adb`（`brew install android-platform-tools`）；也可以用任何其他方式发送这个文件。更多内容见 [iPhone 和 iPad 说明（英文）](ios-app.md)。

应用的图标是 VPN Sync 的图片 `app/logo.png`。如果想让自己构建的版本使用你自己的图片，请把它放在 `app/logo.local.png`（不进入 git）：Mac 应用会自动使用它。iPhone 上，请在 `ios/` 中运行 `swift make-local-icon.swift`，并在 `ios/Local.xcconfig` 中添加 `VPNSYNC_APP_ICON = AppIconLocal`；Android 上，请运行 `multiplatform/scripts/android-icon.sh --mine`，并在 `multiplatform/local.properties` 中添加 `vpnsync.icon=mine`。

## 设置

点击齿轮或按 ⌘, 打开，包括通知、限额提醒、外观、iPhone 导出，以及**云服务**中的 Lightsail 密钥，Hetzner、DigitalOcean、Vultr 令牌，以及腾讯云、阿里云和华为云的密钥。

**通知**（**设置 → 通用**）：**设备动态**可选**仅服务器提醒**、**仅连接**或**连接和断开**，断开通知默认关闭。**重复通知冷却时间**（关闭、5 分钟、15 分钟或 1 小时）避免同一件事反复弹出。横幅会说明设备是谁的、从哪里连接（以及之前从哪里连接）、有多少设备在线，以及今天的流量。15 秒内的重新连接、Mac 唤醒后的前 45 秒，以及冷却时间内重复的同一件事，都不会弹出横幅。

**通用**中还有两个开关，决定更改时顺带做什么：更新这台 Mac 上 OpenVPN Connect 里保存的配置文件，以及在安装或更改端口前先在服务商处创建快照。那里还有一个输入框，可以查询某个地址属于哪个国家或地区。两个应用都支持英文和简体中文。单独选择语言：在 Mac 上打开**设置 → 外观 → 语言**；在 iPhone 上打开**设置 → 语言**。

**外观**可选自动、浅色或深色。深色是从靛蓝到紫色的暮色背景，浅色是它的浅色版本；两者都以紫色为强调色，所有应用的外观一致：Mac、iPhone 和 iPad、Android、Windows 和 Linux。自动则跟随系统。

**锁定 VPN Sync**（**设置 → 通用**，默认关闭）：打开后，VPN Sync 会在以下时候要求 Touch ID、Apple Watch 或这台 Mac 的密码：应用打开时，Mac 锁定、睡眠或切换到其他用户之后，闲置一段时间之后（1、5、15 分钟或 1 小时，默认 15 分钟），以及选择 **VPN Sync → 立即锁定 VPN Sync** 之后。在此之前，它的窗口会被收起，窗口上打开的表单或询问也一起收起，主窗口的位置上只显示一把锁（最小化的窗口留在程序坞中，缩略图换成一把锁）；菜单栏面板只显示锁，菜单栏里的数字消失，菜单中的命令变为灰色。它自己在后台做的事照常进行：监控、通知、限额提醒和定时备份。通知仍会像以前一样显示设备名称；如果不想这样，可以把**设备动态**设为**仅服务器提醒**。关闭锁时也会询问。没有密码的 Mac 账户无法打开它，设置中会说明原因。
Windows 应用的**设置**中有同样的锁，使用 Windows Hello（面部、指纹或 PIN；有 PIN 就够了）。Linux 应用没有锁：不安装以 root 身份运行的辅助程序，就没有可靠的方式让它询问你的密码，所以它的设置会说明这一点，而不是提供一把锁不住的锁。
这把锁是什么：盖在应用上的一层遮挡。它不加密任何东西，`vpn-sync` 命令和 `~/.config/vpn-sync` 中的文件也不受它保护，所以能使用你账户的人仍然可以读取这些文件，或者在应用保存的设置里把锁关掉。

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
vpn-sync pause <server> <device> [--until-next-month]    with the option, it has internet again next month
vpn-sync resume <server> <device>
vpn-sync guard <server> status | off | used [SIZE]      the overage guard, on the server itself
vpn-sync guard <server> on [--allowance SIZE] [--counts both|out] [--used SIZE] [--keep a,b]
vpn-sync guest <server> <device> [--clear]   mark a device as a guest pass, or not any more
vpn-sync guest-cleanup <server> status | off | DAYS    remove guest passes DAYS after their last day
vpn-sync guest-pass <server> [device] [--days N] [--limit SIZE] [--cap MBIT] [--label TEXT] [--json]    a visitor in one step
vpn-sync audit <server> [--harden]         security audit; --harden: apply safe hardening
vpn-sync web [--port N]                    a page in the browser, on this computer only (default port 8765)
vpn-sync alerts <server> set ntfy|telegram|webhook | status | test | off
vpn-sync alerts <server> watch <other server> | unwatch <other server>   tells when the other stops answering
vpn-sync alerts <server> heartbeat [<https address>] | heartbeat off      fetched every 5 minutes
vpn-sync label <server> <device> <text> | --clear         the name shown for it
vpn-sync person <server> list | set | limit | expire | pause | resume …
vpn-sync person <server> places <person> N | none [--action alert|pause]    此人最多几台设备同时在使用
vpn-sync cap <server> <device> --down 20 --up 5 | --clear    Mbit/s
vpn-sync hours <server> <device> "1-5 07:00-22:00" | always  when it has internet
vpn-sync places <server> <device> [N | none] [--action alert|pause]    最多同时在几个地方使用（1 到 20）
vpn-sync rekey <server> <device>           new keys on every VPN, settings kept
vpn-sync networks <server>                 what worked on each network, 7 days
vpn-sync split <server> <device>           profiles with Chinese addresses direct
vpn-sync to-tv <server> <device> [ADDRESS] its WireGuard profile, to the VPN Sync app on a TV
vpn-sync to-tv --servers [SERVER...]      your servers (or these), to manage them from that TV
vpn-sync update <server> status | check [--now] | apply xray|sing-box|all | security | tools
vpn-sync reality <server> status | site HOST | xhttp on [port] | off
vpn-sync reality <server> sites [HOST...] [--json]    从服务器试连几个网站，看哪些适合让 Reality 伪装，最快的在前
vpn-sync ssh-port <server> status | on [port] | off
vpn-sync ddns <server> status | duckdns <name> | cloudflare <host name> | off    a name that follows the IP
vpn-sync ipv6 <server> status | on | off     also reachable over the server's IPv6 address
vpn-sync sub <server> invite <device> [--hours N] | uninvite <device> | invites
vpn-sync sub <server> sites <device> [everything | but ITEM... | only ITEM... | server]    which sites use the VPN on it
vpn-sync sub <server> routing china-direct | global | streaming | status
vpn-sync sub <server> bypass list | add DOMAIN | remove DOMAIN | clear    domains that always go direct
vpn-sync at-home <server> [status] | setup linux|mac|router [--lan NETWORK] | code | scan | off    things at home, through the VPN
vpn-sync at-home <server> share NAME|ADDRESS on|off [NEW NAME] | who DEVICE|@PERSON...|none
vpn-sync disguise <server> [status] | stronger DEVICE... | standard DEVICE...    AmneziaWG's stronger disguise
vpn-sync two-servers <server> [status] | on DEVICE OTHER_SERVER | off DEVICE...    in through one server, out through another
vpn-sync ports [server...]                 ports, and each device's port
vpn-sync ports set <server> openvpn <port> [tcp|udp] | wireguard <port> | reality <port>
vpn-sync ports fallback <server> on | off  OpenVPN's second port
vpn-sync speed <server>                    latency, download, upload
vpn-sync report <server> [device] [--hours N]    the last 24 hours (up to 7 days): connects, drops and why, faults
vpn-sync backup <server> <file>            an encrypted backup: keys, devices, limits
vpn-sync backup --show <file>              when it was made, and what's in it
vpn-sync restore <server> <file> [--replace]    set up a server from it
vpn-sync addon <server> catalog | install <id> | uninstall <id>
vpn-sync addon <server> hop hysteria2 on [from-to] | off
vpn-sync addon <server> count on | off | status    Hysteria2、Shadowsocks 和 TUIC 上每台设备的流量
vpn-sync sub <server> on --accept-tos | off | link <device> | rotate <device> | push <device> <other-server>
vpn-sync sub <server> page <device>     设备自己的页面：用了多少、还剩多少
vpn-sync sub <server> notice [set TEXT [--days N] | clear]    每台设备页面上的留言
vpn-sync sub <server> contact [ADDRESS | clear]    每台设备页面上的联系方式
vpn-sync service <server> <openvpn|wireguard|reality|all> <start|stop|restart|status>
vpn-sync server add | edit | install | list | remove | rename    add and edit take --instance for Lightsail
vpn-sync server edit <server> --provider hetzner|digitalocean|vultr|none --provider-id <id>    where it is
vpn-sync server uninstall <server> [--dry-run] [--with-addons]    take VPN Sync off a server; its VPNs stay
vpn-sync server install <server> --reality also install VLESS + Reality
vpn-sync aws state | stop | start | allowance | static-ip | snapshot <server>
vpn-sync aws restart | console <server>    stop it and start it again; its page at Lightsail
vpn-sync aws policy [--delete]             the permissions the Lightsail key needs (--delete: with those for cloud delete)
vpn-sync cloud token set | remove <provider> | status    a provider's token (or its access key), in the Keychain
vpn-sync cloud regions <provider> [--json]    the regions to make a server in
vpn-sync cloud sizes <provider> [--region R] [--json]    the sizes with their monthly prices
vpn-sync cloud create <provider> <name> --region R --size S [--dry-run] [--install] [--yes] [--json]    make a billed server
vpn-sync overview [server...] [--no-reach] [--no-allowance] [--json]    all servers in one list
vpn-sync idle [status] | set off|2|4|8|24 | keep [server on|off] | check | watch | auto on|off|status    idle auto-stop
vpn-sync best [server...] [--json]         the server to use right now
vpn-sync cloud list | policy <provider>    the servers a token reaches; what it needs
vpn-sync cloud delete <server> [--snapshots] [--dry-run] [--confirm NAME]    delete it at its provider, for good (Lightsail too)
vpn-sync cloud state | stop | start | restart | allowance | snapshot | snapshots | firewall <server>
vpn-sync reboot <server>
vpn-sync tui                               every command here from menus, in the terminal
vpn-sync live <server> [--once]            who's connected and how fast, as a table that updates
vpn-sync traffic <server> [--days N]       data a day
vpn-sync trends <server> [device...] [--json]    本月和上月相比、平常的一周、每个月、谁用得最多
vpn-sync show <server> <device> [--open | --qr | --copy | --import]    its profiles, QR codes and links on this Mac
vpn-sync history [N] [--all]               the commands that were run from this Mac, and when
vpn-sync events <server> [--notify]        a line when a device connects or leaves, a VPN stops, memory runs low
vpn-sync online [server...]                how many devices are connected, in one line
vpn-sync reach [server...] [--interval SECONDS] [--notify]    which VPN ports answer from the network you're on
vpn-sync backups | backups now [server...] every server into the backups folder
vpn-sync backups set [--folder DIR] [--every day|week|off] [--keep N]    the plan
vpn-sync backups passphrase | backups auto on|off    their passphrase; by themselves every hour
vpn-sync iphone [server...] [--to FILE] [--airdrop] [--android] [--show]    the servers in a file for the iPhone, Android, Windows or Linux app
vpn-sync iphone --send FILE                copy that file to the Android phone on the cable
vpn-sync app [open|quit]                   is the Mac app running; open it; have it quit
vpn-sync prefs [language|appearance|units|group|warn|notify|limit-notify|menubar|live|pin|kind ...]    the app's choices, here and in the app
vpn-sync doctor [server...]                this Mac's setup and each server, checked
vpn-sync completion bash | zsh | install   tab completion; install adds the zsh lines to ~/.zshrc
vpn-sync version [--latest]                this version; --latest: whether GitHub has a newer one
vpn-sync server list | usage | limits | online | ports | doctor | version | update <server> status --json    one JSON document, for scripts
```

`vpn-sync help` 会列出全部命令。`install-mac.sh` 会把它安装到 `~/.local/bin`，请将其加入 `PATH`。

- **`vpn-sync doctor`**：出问题时先运行它。它会检查这台 Mac（命令、应用、AWS 密钥）和每台服务器：SSH 密钥和已固定的主机密钥、是否有响应、服务器工具的版本、已停止的服务、磁盘是否已满、时钟是否偏差、内存小且没有交换空间，以及待安装的更新。标有 `!!` 的行需要处理，行尾给出对应的命令；`--` 是建议。它不会做任何更改。有更新的 VPN Sync 发布时，它也会以建议的形式告诉你（见**它还会连接**）。
- **`vpn-sync version --latest`** 告诉你这是不是最新的 VPN Sync：它向 GitHub 的公开发布列表查询最新的一版，限时 6 秒，并说明哪个版本已发布、它的发布页面，以及如何更新（按你当初的安装方式：从那个页面下载应用，或 `brew upgrade vpn-sync`，或在 VPN Sync 的文件夹中运行 `git pull`，然后 `./install-mac.sh`）。离线时它会显示版本、说明无法查询，并以 1 退出。加 `--json` 时：`{version, latest, newer, url, error}`；已是最新时，`newer` 和 `url` 为 `null`；无法查询 GitHub 时，`latest`、`newer` 和 `url` 为 `null`，并带有 `error`。
- **`vpn-sync cloud`** 输出应用能读取的内容：和 `vpn-sync aws` 一样的 `STATE=`、`IP=`、`STATIC_IP=`、`REQUESTED=`、`PORTS_CLOSED=` 等，以及字段之间用制表符分隔的 `SERVER`、`SNAPSHOT`、`FIREWALL`、`RULE` 和 `TOKEN` 行（`RULE` 行最后一项是它放行谁：`open` 为全部 IPv4 和 IPv6，`open4`、`open6`，或 `restricted` 只放行部分地址）；服务商没有的功能输出 `UNSUPPORTED=static-ip`（或 `allowance`、`list`）。防火墙同时保护其他服务器而又没有得到同意时，会输出 `FIREWALL_SHARED=`，带上它的 ID、名称和其他服务器；这时更改端口以退出码 3 结束。
- **`vpn-sync server uninstall <server>`** 把 VPN Sync 从服务器上撤下，设备正在使用的连接一个都不会断。OpenVPN 和 WireGuard 原样保留，配置文件也在。VLESS + Reality 和 VPN Sync 安装的附加组件也一样：它们继续运行，只是不再有人管理。被拿掉的是 VPN Sync 加在它们周围的东西：它的工具和定时任务、防火墙拦截和限速（已暂停和已限速的设备恢复自由）、计数器（包括 sing-box 附加组件的流量计数程序；保留下来的附加组件会去掉 sing-box 的 API 并短暂重启）、限额和报告数据、第二个 SSH 端口、提醒设置、用于端口检查的 WireGuard 对端，以及它的设置。**订阅也会一起去掉：每个订阅地址都会失效。** `--dry-run` 列出会拿掉什么、保留什么，不做任何更改；在终端里它会显示这份清单，并在继续之前询问（`--yes` 则不问；但同时保护其他服务器的服务商防火墙，仍会保留 VPN Sync 在其中开放的端口，除非它自己的询问得到同意）。`--with-addons` 还会移除 Reality 和 VPN Sync 安装的附加组件，各自用它自己的卸载方式（绝不动 OpenVPN 或 WireGuard）。`/root/vpn-sync-backups` 中的备份保留。这台 Mac 保留服务器的条目和配置文件：`vpn-sync server remove` 会忘掉它，**配置…** 或 `vpn-sync server install` 会把工具装回去。可以重复运行；有东西没能拿掉时它会说明，这个工具会留着以便再试。
- **`--json`** 与 `server list`、`usage`、`limits`、`online`、`ports`、`doctor`、`version` 和 `update <server> status` 一起使用时，会在标准输出打印一个 JSON 文档，供脚本使用：名称用 snake_case，大小以字节为单位，时间用纪元秒，未知的内容为 `null`。消息和进度输出到 stderr，退出码与不加该选项时相同：有多台服务器时，没有响应的那台在原位显示为 `{"name", "error"}`，退出码为 1。
  - `server list`：`{"servers": [{name, host, last_ip, user, jump, provider, provider_id}]}`：`provider` 是
    `lightsail`、`hetzner`、`digitalocean`、`vultr` 或 `null`
  - `usage`：`{"servers": [{name, at, day, devices, people, uncounted}]}`，`at` 是报告的时间，`day` 是服务器的日期。设备是 `{name, label, person, today_down_bytes, today_up_bytes, month_down_bytes, month_up_bytes, limit, paused, expires, expires_of_person, hours, cap, places}`：`limit` 是 `{daily_bytes, monthly_bytes, action}`（0：没有），`paused` 是 `{reason, since, person}`，`cap` 是 `{down_kbit, up_kbit}`，`expires` 是它的最后一天或其所属人员的最后一天，以先到者为准（此时 `expires_of_person` 说明是谁的）。`places` 是 `{now, networks, limit, action}`：正在几个地方使用（两个或更多时才有，否则为 `null` 和 `[]`），以及它的上限（`null`：没有）；两者都没有时，整个 `places` 是 `null`。人员是 `{name, limit, expires, places}`，其中 `places` 是 `{limit, action}` 或 `null`；`uncounted` 列出流量不在数字中的 VPN。`limits` 相同，只包含有限额、暂停、最后一天、上网时段、限速或地点数上限的设备。
  - `online`：`{online, paused, servers: [{name, online, paused}]}`
  - `ports`：`{"servers": [{name, listens, devices}]}`：`listens` 是 `{vpn, proto, from, to}`（单个端口：两者相同），`devices` 是当前已连接设备的 `{name, vpn, from_ip, from_port}`。
  - `doctor`：`{ok, problems, sections: [{name, checks: [{status, text}]}]}`：`status` 是 `ok`、`problem`（标有 `!!` 的行）或 `note`（`--`）；第一个部分是这台 Mac，其余是服务器。
  - `version`：`{version}`；服务器上没有它所带的服务器工具时为 `null`
  - `update <server> status`：`{name, reboot, security_updates, uptime_seconds, tools_version, tools_this_mac, memory_bytes, swap_bytes, updates: [{id, name, installed, newest, newer, urgent}]}`
  - `guard <server> status`：`{name, on, allowance_bytes, counts, used_bytes, month, provider_read_at, paused, kept}`
- **补全：** 运行 `vpn-sync completion install`（在应用中：**工具 → 为 zsh 设置 Tab 补全**），它会把所需内容加入 `~/.zshrc`，只加一次。之后按 Tab 即可补全命令、你的服务器，以及服务器上的设备（以最近一次同步为准）。bash 用户把 `source <(vpn-sync completion bash)` 放进 `~/.bashrc`。Homebrew 的安装公式也会装上补全。
- **`vpn-sync web`** 为这台电脑的浏览器打开一个小页面，里面有每台服务器、同步、用量、安全审计和 doctor。`--port N` 指定端口。它打印的地址带有一个每次启动都会更新的密钥，没有这个密钥，页面什么都不回答。见[隐私与安全](#隐私与安全)。
- **`vpn-sync audit <server>`** 打印安全审计：每项检查的结果是正常、警告或失败。加 `--harden` 会先应用安全加固，再把审计重新打印一遍。它需要 1.8.0 的服务器工具；工具较旧时，它会提示运行 `vpn-sync server install <server>`。
- **`vpn-sync guest <server> <device>`** 把设备标记为访客通行证，供 `vpn-sync guest-cleanup <server> status|off|DAYS` 使用；后者在最后一天过后 DAYS 天（1 到 365）删除访客，而且只删除这样标记过的设备。应用里的**访客通行证**会替你做标记。
- **`vpn-sync guard <server> on`** 开启超额保护。Lightsail、Hetzner 和 Vultr 会给出额度和已用流量；其他服务商请加上 `--allowance 1TB`，只计算流出流量的再加 `--counts out`。`--keep` 指定从不暂停的设备（省略时为已置顶的设备）。`guard <server> used` 再次转告服务商的数字，适合没有 Mac 应用照看的服务器。
- **`vpn-sync pause <server> <device> --until-next-month`** 把设备暂停到下个月开始（按服务器的时区），或直到你恢复它。
- **`vpn-sync live`**：终端里的实时视图。每台设备使用的 VPN、从哪里连接、连接了多久、当前速度，上方是服务器的状态。加 `--once` 只显示一次。
- **`vpn-sync show`**：列出某台设备在桌面文件夹中的内容。只有一个链接时会直接复制；`--qr` 打开二维码，`--open` 打开文件夹，`--copy wireguard` 把配置文件放到剪贴板，`--import wireguard`（或 `openvpn`）在这台 Mac 上用对应的 App 打开配置文件。
- **`vpn-sync history`**：这台 Mac 上运行过的命令，包括应用和终端运行的，最新的在最后。加 `--all` 还会显示应用自动进行的检查。
- **`vpn-sync backups now`**：把每台服务器备份到**设置 → 备份**中选择的文件夹，使用这台 Mac 钥匙串中的密码（macOS 会先询问是否允许），并删除每台服务器超出保留数量的旧备份。没有应用时：加 `--folder DIR`，它会询问密码。
- **不用应用也能自动备份：** `vpn-sync backups set --folder DIR --every day --keep 5` 设置的就是**设置 → 备份**中显示的计划，`backups passphrase` 把密码存入钥匙串，`backups auto on` 让这台 Mac 每小时完成到期的备份，应用关闭时也会进行（应用中的 **VPN Sync 关闭时也备份**）。应用和命令共用同一份计划，所以不会重复备份。
- **`vpn-sync events <server>`**：设备连接或离开、VPN 停止或启动、内存或磁盘超过 90%、服务器无法连接时各显示一行，直到按 Ctrl-C。加 `--notify` 还会像应用一样发出通知。**`vpn-sync online`** 就是应用菜单栏里的数字：`4 devices online (tokyo 2, usa 2), 1 paused`。
- **`vpn-sync reach`**：从你当前的网络对每个 VPN 端口做一次真实握手，告诉你哪些有应答、哪些在途中被拦截。加 `--interval 300 --notify` 会像应用每 5 分钟做的那样持续检查，并在有变化时告诉你。**`vpn-sync iphone`** 生成给 iPhone、Android、Windows 或 Linux 应用用的文件；加 `--airdrop` 会像应用里的“隔空投送…”按钮那样为它打开隔空投送窗口，加 `--android` 会把它放进用数据线连接的 Android 手机的“下载”文件夹，加 `--show` 会在访达中显示它。这两个命令借用 Mac 应用里的程序，所以需要先安装应用。
- **`vpn-sync prefs`**：就是应用自己保存的选择：语言、外观、MB/s 或 Mbit/s、设备按人员归类、置顶的设备、设备类型、用到限额的多少时提醒（`prefs warn 70`；`vpn-sync usage` 会标出“near its limit”）、应用的通知、菜单栏图标里的限额、实时监控。在这里设置，应用里随之改变，反过来也一样。`vpn-sync live`、`vpn-sync usage` 和终端菜单都会遵循这些选择。浅色和深色也会给 `vpn-sync tui` 的菜单上色。`vpn-sync prefs kind <服务器> <设备>` 不带类型时，会说出这台设备显示为什么，以及是你指定的，还是像应用那样根据它的名称和 OpenVPN 应用推断出来的。

## 在 Linux 上

`vpn-sync` 也能在 Linux 电脑上运行，只是不涉及 Mac 应用的部分。它需要 bash 3.2 或更高版本、python3（在 `/usr/bin/python3`）、OpenSSH 和 curl，备份还需要 openssl。Debian、Ubuntu、Fedora 和 Arch 都有。

```bash
git clone https://github.com/HenryCooper86/vpn-sync.git
cd vpn-sync
./install-linux.sh
```

它把 `vpn-sync` 放进 `~/.local/bin`，把要上传的服务器工具放进 `~/.local/share/vpn-sync/server`，把 zsh 补全放进 `~/.local/share/zsh/site-functions`。以 root 运行，或加 `--system`，则改用 `/usr/local`。它从不调用 sudo。缺少程序时，它会说明缺哪个，并给出 apt 和 dnf 的软件包名，什么也不安装。它还会说明 `~/.local/bin` 是否在你的 PATH 里。`./install-linux.sh --uninstall` 会删除这些文件，但不动 `~/.config/vpn-sync`。`vpn-sync doctor` 会像在 Mac 上一样检查这台电脑。

- **能用的：** 命令里所有与 Mac 应用无关的功能：服务器、同步、设备、用量与限额、端口、附加组件、备份与恢复、提醒、云服务商、菜单（`vpn-sync tui`）、`doctor`、`--json` 和补全。配置文件放在 `~/Desktop/<服务器>-<IP>/`，与 Mac 上一样；文件夹不存在时会创建。
- **不能用的：** 菜单栏应用、`vpn-sync app`、`vpn-sync iphone` 和 `vpn-sync reach` 用的是 Mac 应用自带的程序，所以在 Linux 上只会说“that needs the Mac app”，菜单里也不再列出它们。`vpn-sync show <服务器> <设备> --import` 没有 OpenVPN Connect 或 WireGuard 应用可以打开配置文件：它会说明文件在哪里，由你手动导入。IP 变化后，其他程序自己保存的配置文件不会被改写，也没有可用来 AirDrop 的 Mac。
- **剪贴板、文件夹、通知：** `show --copy` 用 `wl-copy`、`xclip` 或 `xsel`，`show --open` 和 `--qr` 用 `xdg-open`，`events --notify` 用 `notify-send`。缺少它们时，对应的命令会说明，其余照常运行。
- **机密：** AWS 密钥、服务商令牌和备份口令，在安装了 `secret-tool` 且它能回应（有桌面会话、钥匙环已解锁）时，保存到桌面的钥匙环。否则每个机密一个文件，放在 `~/.config/vpn-sync/secrets/`：文件夹只有你能打开，文件只有你能读。那里的文件和 SSH 密钥或 `~/.aws/credentials` 一样受保护，仅此而已：能读你主目录的人就能读它。机密不会被打印，也不会出现在 `ps` 看得到的命令行里。`vpn-sync doctor` 和 `vpn-sync aws status` 会说明用的是哪一种。在环境中设置 `VPNSYNC_SECRET_STORE=file` 可以指定用文件。第一个保存的机密会把用的是哪一种记录在 `~/.config/vpn-sync/secret-store` 中，此后一直用它：记录的是钥匙环而它不回应（已锁定，或没有桌面会话）时，需要机密的命令会用一行说明后停下，而不会去文件里找。解锁它，或者带上 `VPNSYNC_SECRET_STORE=file`（或 `secret-tool`）运行一次命令，此后就记录为那一种。
- **设置：** Mac 上与应用共用的设置（`vpn-sync prefs`：语言、单位、置顶设备……）在 Linux 上是一个文件 `~/.config/vpn-sync/prefs`，每行 `键=值`。这里没有可以共用的 Mac 应用。
- **自动备份：** `vpn-sync backups auto on` 会在 `~/.config/systemd/user/` 里加一个 systemd 用户定时器和它的服务，登录期间每小时做一次到期的备份（用 `loginctl enable-linger` 可以让它在你未登录时也运行）。`auto off` 只删除这两个文件。如果 `systemctl --user` 没有回应（容器，或没有用户会话的服务器），它什么也不安装，只打印一行效果相同的 crontab。

## 三种用法

所有事情都由同一个程序 `vpn-sync` 完成。Mac 应用替你运行它，终端菜单根据你的回答拼出命令，你也可以自己输入。所以三者能做的事情相同，并且有一项测试让它们保持一致：`vpn-sync help` 中的每个命令和选项都必须出现在菜单里，并且由 Mac 应用运行，或在应用中有明确对应的位置。

**终端菜单：** 运行 `vpn-sync tui`，或在应用中选择**工具 → 在“终端”中打开菜单**。用方向键或 `j` `k` 移动，回车打开，`←` 或 Esc 返回，`/` 按名称查找，`q` 退出。最后一行显示这一项会运行的命令；运行之后，会显示替你输入的完整命令，所以菜单也能帮你学会命令。Ctrl-C 停止当前命令并回到菜单。菜单有英文和中文，跟随应用的语言（`vpn-sync prefs language`）；用 `/` 查找时，中文名和英文名都可以。命令输出的内容是英文。

**应用中的“工具”菜单：** **检查设置…**（即 `vpn-sync doctor`，每一行都有标记）、**我受到保护了吗？**、**隐私与防护…**、**检查**（⇧⌘R）、**全部服务器概览…**（⇧⌘A）、**创建云服务器…**、**多服务器合并链接…**、**同步所有服务器**、**检查所有服务器**、**命令历史…**、**迁移或恢复服务器…**、**在“终端”中打开菜单**、**命令参考…**（即 `vpn-sync help` 的内容，可以查找词语）和**为 zsh 设置 Tab 补全**。

**应用中的“帮助”菜单：** **VPN Sync 工作原理**打开网站上讲各部分如何配合的页面（技术版见[架构说明](architecture.zh-CN.md)），**VPN Sync 网站**打开网站首页，语言与应用一致。iPhone 上这两项在**设置**里；Windows 和 Linux 上在**帮助**菜单里。

| 要做的事 | Mac 应用 | 菜单（`vpn-sync tui`） | 命令 |
|---|---|---|---|
| 同步配置文件，或查看会有哪些变化 | 标题栏里的状态按钮（⌘R），右键菜单里有检查；**工具 → 检查**、**同步所有服务器**、**检查所有服务器** | *服务器* → 同步、检查 | `vpn-sync`、`vpn-sync --check` |
| 谁在线、速度多快 | “设备”和“流量”标签页 | *服务器* → 实时 | `vpn-sync live`、`watch`、`status` |
| 每天的流量 | “流量”标签页 | *服务器* → 流量 | `vpn-sync traffic` |
| 本月和上月相比、平常的一周、每个月 | “流量”标签页 → **趋势** | *服务器* → 趋势；*设备* → 它的趋势 | `vpn-sync trends` |
| 添加、删除设备，更换密钥 | **+**、设备的菜单 | *服务器* → 设备、*设备* | `--add`、`--remove`、`rekey` |
| 设备的二维码、链接和文件 | 设备卡片 | *设备* → 它的配置文件、链接和二维码 | `vpn-sync show` |
| 限额、最后一天、上网时段、限速、暂停 | 设备的设置 | *设备* | `limit`、`expire`、`hours`、`cap`、`pause` |
| 人员 | **人员…** | *服务器* → 人员 | `vpn-sync person` |
| 同时使用的地方，以及某人同时使用的设备 | 设备的 **…** 菜单 → **同时使用的地方…**；**人员…** → 此人的 **…** 菜单 → **同时使用的设备…** | *设备* → 同时使用的地点数…；*服务器* → 某人同时使用的设备数… | `vpn-sync places`、`vpn-sync person … places` |
| 连接报告，最长 7 天 | **24 小时报告…**，可选 24 小时、3 天或 7 天 | *服务器* → 报告 | `vpn-sync report --hours N` |
| 端口和云服务商的防火墙 | **端口** → 更改端口…、在 Lightsail（Hetzner、DigitalOcean、Vultr）防火墙中放行这些端口 | *服务器* → 端口 | `vpn-sync ports` |
| 动态 DNS：随 IP 变化的域名 | **管理服务器**（服务器名称旁边的按钮） → 编辑… → 动态 DNS | *服务器* → 动态 DNS | `vpn-sync ddns` |
| 同时通过 IPv6 连接服务器 | **管理服务器** → 编辑… → IPv6 | *服务器* → IPv6 | `vpn-sync ipv6` |
| 启动、停止、重启某个 VPN 或附加组件的服务 | VPN 的菜单；**电源** | *服务器* → 服务 | `vpn-sync service` |
| 附加组件 | VPN 旁边的 **+** | *服务器* → 附加组件 | `vpn-sync addon` |
| 订阅地址、设置链接、多台服务器共用一个地址 | **订阅地址…** | *设备* → 它的地址、把它加到另一台服务器上的地址里… | `vpn-sync sub` |
| 让设备的 VPN 自动开启 | 设备的 **…** 菜单 → **自动连接…** | *设备* → 自动连接… | `sub invite --auto` |
| 这台 Mac 是否受到保护 | **工具 → 我受到保护了吗？** | | |
| 订阅的分流模式 | 订阅的设置 | *服务器* → 订阅分流模式… | `sub routing`、`sub bypass` |
| 设备自己的页面；所有页面上的留言和联系方式 | **订阅地址…** → 打开、拷贝链接、**留言…** | *设备* → 它自己的页面；*服务器* → 订阅 | `sub page`、`sub notice`、`sub contact` |
| 为来访的人创建设备；自动清理访客 | 设备的 **…** 菜单里的**访客通行证…**；**工具 → 隐私与防护… → 安全** | *设备* → 设为访客通行证；*服务器* → 新建访客通行证…、访客通行证自动清理… | `guest-pass`、`guest`、`guest-cleanup` |
| 超额保护 | **流量** → 流量额度卡片 | *服务器* → 超额保护、开启超额保护… | `vpn-sync guard` |
| 隔离设备、加密 DNS、少留日志、隐藏服务商的内部地址 | **工具 → 隐私与防护…** | *服务器* → 隐私 | `vpn-sync privacy` |
| 通过 VPN 访问家里的东西 | **工具 → 访问家里…** | *服务器* → 访问家里 | `vpn-sync at-home` |
| 从一台服务器进，从另一台出 | 设备的 **…** 菜单 → **两台服务器串联…** | *服务器* → 两台服务器 | `vpn-sync two-servers` |
| 把配置发送到电视 | 设备的 **…** 菜单 → **发送到电视…** | *设备* → 发送到电视… | `vpn-sync to-tv` |
| AmneziaWG 更强的伪装 | **工具 → 更强的伪装…** | *服务器* → 伪装 | `vpn-sync disguise` |
| 设备上哪些网站使用 VPN | 设备的 **…** 菜单 → **选择网站…** | *服务器* → 订阅 | `sub sites` |
| 安全审计、安全加固 | **工具 → 隐私与防护… → 安全** | *服务器* → 安全检查… | `vpn-sync audit`、`audit --harden` |
| 更新：服务器工具、Xray、sing-box，或全部一起 | “流量”标签页 → **维护** | *服务器* → 更新 | `vpn-sync update` |
| 备份与恢复 | **设置 → 备份** | 备份；*服务器* → 备份 | `backup`、`backups`、`restore` |
| 自动备份 | **设置 → 备份**：自动备份、VPN Sync 关闭时也备份 | 备份 → 自动进行 | `backups set --every`、`backups auto on` |
| 服务器自己发出的提醒、服务器互相监视、心跳 | **设置 → 提醒** | *服务器* → 提醒 | `vpn-sync alerts` |
| 发生了什么，以通知的形式 | **设置 → 通用** → 通知 | *服务器* → 随时报告发生的事 | `vpn-sync events --notify` |
| 一眼看到多少设备在线 | 菜单栏 | 多少设备在线 | `vpn-sync online` |
| 当前网络下哪些端口可以连通 | **端口**，每 5 分钟检查一次 | 从这里能连上 VPN 端口吗？、持续检查端口… | `vpn-sync reach`、`--interval 300` |
| 打开 Mac 应用、退出它 | 菜单栏图标 → 打开 VPN Sync、退出 | Mac 上的 App… | `vpn-sync app open`、`app quit` |
| 给其他设备（iPhone、Android、Windows、Linux）用的服务器文件 | **设置 → 其他设备** → 导出到其他设备…，然后隔空投送…、复制到 Android 手机或在访达中显示 | 导出到其他设备… | `vpn-sync iphone`、`--airdrop`、`--android`、`--show` |
| 语言、外观、单位、设备按人员归类 | **设置 → 外观**；图表的单位；按人员分组 | 显示方式 | `vpn-sync prefs` |
| 何时提醒限额、通知、菜单栏里的限额、实时监控 | **设置 → 限额**和**通用** | 显示方式 | `prefs warn`、`prefs notify`、`prefs limit-notify`、`prefs menubar`、`prefs live` |
| 把配置文件导入这台 Mac 上的 OpenVPN Connect 或 WireGuard | 设备菜单 → 在这台 Mac 上导入配置文件 | *设备* → 用对应的 App 打开配置文件… | `show <server> <device> --import` |
| 置顶设备、指定设备类型 | 设备的菜单 | *设备* → 置顶、设备类型… | `prefs pin`、`prefs kind` |
| 停止服务器或改用静态 IP 会做什么 | **停止服务器…** 和**设为静态 IP…** 的确认框里会说明 | *服务器* → Lightsail，勾选 `--dry-run` | `aws stop --dry-run` |
| Tab 补全 | **工具 → 为 zsh 设置 Tab 补全** | 为 zsh 设置补全 | `vpn-sync completion install` |
| 命令本身 | **工具 → 命令参考…** | 所有命令 | `vpn-sync help` |
| 停止、启动、重启服务器；静态 IP；控制台 | **电源** | *服务器* → Lightsail | `vpn-sync aws`、`reboot` |
| 在 Hetzner、DigitalOcean 或 Vultr 上做同样的事；它的防火墙 | **电源**和**端口** | *服务器* → 云 | `vpn-sync cloud` |
| 服务商的令牌，以及它能碰到的服务器 | **设置 → 云服务**；**管理服务器** → 编辑… 里的列表 | 云令牌 | `vpn-sync cloud token`、`cloud list` |
| 停止没人使用的云服务器 | **全部服务器概览…** → 空闲自动关机 | 空闲自动关机 | `vpn-sync idle set`、`idle check`、`idle auto on` |
| 所有服务器列在一起；现在最佳的一台 | **工具 → 全部服务器概览…**（⇧⌘A）、**检测最佳服务器** | 所有服务器总览、现在最佳的服务器 | `vpn-sync overview`、`vpn-sync best` |
| 在服务商那里创建服务器，先看价格 | **工具 → 创建云服务器…** | 创建服务器 | `vpn-sync cloud regions`、`cloud sizes`、`cloud create` |
| 检查整套配置 | **工具 → 检查设置…** | 体检 | `vpn-sync doctor` |
| 有没有更新的 VPN Sync，并安装它 | **设置 → 通用**和服务器的**维护**卡片，其中有**更新**和**发布页面**；**检查新版本**可将其关闭 | 有新版本吗？（Android、Windows 和 Linux 上有**更新**） | `vpn-sync version --latest` |
| 运行过哪些命令 | **工具 → 命令历史…** | 历史记录 | `vpn-sync history` |
| 添加、编辑、安装、重命名、删除服务器；把 VPN Sync 从服务器上撤下 | **管理服务器**（⋯ 菜单：撤下 VPN Sync…） | 添加服务器…；*服务器* → 它在这台 Mac 上的条目 | `vpn-sync server` |
| 在服务商处彻底删除服务器 | **管理服务器**（⋯ 菜单：在 Lightsail 上删除…） | *服务器* → Lightsail，或云 → 删除这台服务器… | `vpn-sync cloud delete` |

三者的差别在于呈现方式，而不在于能做什么：

- 应用里的图表，在终端里用字符画出：`vpn-sync traffic` 每天画一条横条，`vpn-sync live` 在每台设备的当前速度旁边画出它最近速度的小图。
- 浅色或深色（`vpn-sync prefs appearance`）对应用的窗口和终端菜单同样生效。设为自动时，应用跟随 Mac，菜单跟随所在的终端。
- iPhone 和 iPad 应用，以及 Android、Windows 和 Linux 应用，都用于查看和控制，也能照看服务器（审计、提醒、动态 DNS、备份、超额保护），但不在 Mac 上做任何安装。[iPhone 应用能做什么](ios-app.md)、[Android、Windows 和 Linux 应用](multiplatform-app.md)
- `--raw`、`status`、`watch` 和 `probe-info` 输出的是应用读取的内容；在应用里，它们就是各个视图本身。

## 工作原理

| 位置 | 作用 |
|---|---|
| `vpn-sync` | Mac 上的命令。查找每台服务器，并使用固定的主机密钥通过 SSH 连接；共享一个连接，多数操作约需一秒 |
| `app/` | Mac 应用（SwiftUI）。调用 `vpn-sync`，命令记录在 `~/.config/vpn-sync/history.log` |
| `ios/` | iPhone 和 iPad 应用（SwiftUI），自带基于 swift-nio-ssh 的 SSH 客户端 |
| `shared/` | 两个应用共用的代码：实时数据、探测、Lightsail、加密导出 |
| `server/install.sh` | 安装工具，以及缺少的 VPN |
| `server/bin/` | 服务器上的小工具：状态、用量、设备、配置文件、端口、附加组件 |
| `server/addons/` | 每个附加组件一个脚本 |

VPN 的安装保持脚本原样，VPN Sync 只在旁边加上自己的工具，`vpn-sync server uninstall` 会再把它们拿掉。被删除的配置文件保存在服务器的 `/root/vpn-sync-backups/`。

## 隐私与安全

- **只连接你的服务器：** 使用固定主机密钥的 SSH。VPN Sync 没有账号，没有自己的服务器，也没有遥测。
- **它还会连接：** 添加密钥后的 Lightsail，以及添加了令牌或密钥的 Hetzner、DigitalOcean、Vultr、腾讯云、阿里云或华为云。没有给令牌或密钥的服务商，不会收到任何内容。服务器会向公共服务查询自己的 IP（checkip.amazonaws.com，其次是 ipify.org 或 no-ip.com），并从其开发者和 GitHub 下载你安装的软件。订阅使用 Let's Encrypt。Mac 大约每月从 GitHub 更新一次国家数据表。被你设为监视另一台服务器的服务器，每分钟会连接那台服务器的 SSH 端口（不发送任何内容），设有心跳的服务器每 5 分钟获取你给它的地址。开启动态 DNS 后，服务器会在 IP 变化时以及每天一次与它的提供商（DuckDNS 或 Cloudflare 的 API）通信，开启时还会向公共 DNS 解析器（Cloudflare 和 Google 的，经 HTTPS）询问域名是否指向它。开启 IPv6 后，服务器还会经 IPv6 向公共地址服务（api6.ipify.org，其次是 ipv6.icanhazip.com）询问自己的 IPv6 地址。开启加密 DNS 后，服务器会把设备查询的网站名称发给你选的服务（Quad9、Cloudflare、Mullvad 或 AliDNS）。**我受到保护了吗？** 只在你打开它时向公共服务询问它们看到的地址：1.1.1.1 和 checkip.amazonaws.com，IPv6 则是 Cloudflare 和 api6.ipify.org。
- **更新的 VPN Sync：** Mac 应用打开时每天一次，向 GitHub 的公开发布列表（api.github.com）询问最新一版的编号，以便在有新版本时告诉你。除这个请求外不发送任何东西：没有账号，没有令牌，没有关于你或你的服务器的任何信息。**设置 → 通用 → 检查新版本**可以把它关掉：应用不再询问，它替你运行的命令也不再询问。在终端里，`vpn-sync version --latest` 和 `vpn-sync doctor` 在你运行时才询问；`doctor` 3 秒后放弃，无法询问时不显示任何内容。Android、Windows 和 Linux 应用的做法相同：打开时每天询问一次，开关在**设置 → 检查新版本**；它的示例从不询问。iPhone 和 iPad 应用从不询问。电视应用在你打开它时询问，每天最多一次；它没有这个开关。
- **更新：** 在你按下新版本旁的**更新**之前，什么都不会下载。按下后，应用从 github.com 下载该发布版的文件列表及其签名，然后下载它自己的文件。只有当列表由 VPN Sync 的密钥签名、且文件与列表中的一致时才会安装；否则删除文件并说明原因。在 Mac 上，应用替换自身后重新打开。在 Android 上，Android 会先询问（第一次还会请你允许 VPN Sync 安装应用），之后需要你自己重新打开应用；在电视上，VPN 会断开片刻，然后自己恢复。在 Windows 上，应用关闭、安装更新后重新打开。在 Linux 上，`.deb` 或 `.rpm` 会要求输入密码；`.tar.gz` 的文件夹会被替换。不能替换自身的副本（放在“下载”文件夹或磁盘映像中的 Mac 应用、以其他方式安装的 Linux 应用）只有**发布页面**。iPhone 和 iPad 应用没有更新按钮。
- **国旗**来自这个离线数据表，不会在线查询任何设备地址。
- **设备上的记录：** 出问题时（命令失败、连接被拒绝、备份没有做成），应用会向这台 Mac 或 iPhone 的系统日志写一行。服务器名称在那里标为私密，不会写入任何密钥、口令或地址。没有任何内容离开设备。在 Mac 上：`log show --last 1h --info --predicate 'subsystem == "local.vpn-sync"'`，或用“控制台”。在 iPhone 上：用线缆连接的 Mac 上的“控制台”，在搜索栏中输入 `subsystem:local.vpnsync.phone`。
- **密钥：** 在 Mac 上保存在 `~/.config/vpn-sync/`，仅你可读；Lightsail 密钥和各服务商的令牌保存在钥匙串，令牌通过输入交给 curl，从不出现在它的命令行里。在 Linux 上它们保存在桌面的钥匙环，没有钥匙环时保存在只有你能读的文件里（[在 Linux 上](#在-linux-上)）。从 Mac 应用导出到其他设备时，只有你勾选了（**包含 Lightsail 密钥**、**包含 Hetzner 令牌**等）才会带上 Lightsail 密钥或服务商的令牌；`vpn-sync iphone` 默认会带上已保存的，加 `--no-key` 则不带。在 iPhone 或 iPad 上保存在钥匙串，仅限该设备；Face ID 锁定的是应用，而不是钥匙串中的项目。
- **应用锁**（Mac、iPhone、iPad、Android、Windows）只遮挡应用，不保护你的数据：它不加密任何东西。在电脑上，`vpn-sync` 命令和 `~/.config/vpn-sync` 中的文件（以及 Windows 应用自己的文件夹）不受它保护，Mac 应用锁定时通知仍会显示设备名称。Linux 应用没有锁（[设置](#设置)）。
- **iPhone 导出**经过加密（AES-GCM），口令只显示一次。
- **备份**在 Mac 上加密（AES-256，配合 HMAC-SHA256 和 PBKDF2），其中包含服务器的全部密钥。
- **标签和人员姓名**只保存在你的服务器和应用中。
- **设置链接**包含设备的 VPN 密钥：先打开的人就能得到。服务器只保存链接的哈希，页面不会从其他地方加载任何内容。
- **更新**：Xray 和 sing-box 来自其 GitHub 发布版。服务器每天查询一次最新版本。
- **封锁提醒**会在每台服务器上使用一个专用的 WireGuard 对端。它不是设备，也不传输流量。
- **24 小时报告**在服务器上保留 7 天，仅 root 可读。设备地址只保留所在网段（203.0.113.0）；完整地址只在 OpenVPN 连接期间及断开后 15 分钟内保留。移除设备时，它的记录也会删除。
- **服务器提醒**通过你选择的服务发送，该服务可以读到内容：其中有服务器和设备的名称，但没有设备的连接位置。地址保存在服务器上，仅 root 可读，不保存在 Mac 上。心跳地址同样保存，它也是机密，显示时只露出主机部分。关于被监视服务器的提醒，用的是它在 VPN Sync 中的名称，而不是它的地址。
- **网页**（`vpn-sync web`）只监听 127.0.0.1，所以你的网络和互联网上的任何人都访问不到它。每个请求还必须以 127.0.0.1 或 localhost 作为 Host，这样你打开的某个网页就无法借一个指回你电脑的域名来操控它；并且必须带上页面自己地址里的密钥，这个密钥每次启动都会更新。它只能运行同步、用量列表、安全审计和 doctor，别的都不行。
- **安全加固**（**应用安全加固**，`vpn-sync audit <server> --harden`）让保存密钥和机密的文件只有 root 可读，在内核里关闭 MPTCP，并在已设置密钥登录时关闭 SSH 密码登录。它不碰防火墙、端口、文件夹和 VPN 设置；除了 SSH、fail2ban、更新、权限、密钥年龄、MPTCP 和开放的 TCP 端口，它不检查别的东西。服务器照旧下载软件；从 1.8.0 起的下载在到达时会核对 SHA-256。
- **创建云服务器…** 用你在那里保存的令牌或密钥与你选的服务商通信，并把新的 SSH 密钥保存在 `~/.config/vpn-sync/keys/`，仅你可读。
- **订阅地址**包含设备的 VPN 密钥，请像密码一样对待；**新地址…** 或 `vpn-sync sub <server> rotate <device>` 可以更换。

## 需要知道的限制

- **用量和限额**统计 OpenVPN、WireGuard、Reality 和 AmneziaWG 的流量。Hysteria2、Shadowsocks 和 TUIC 在为服务器开启统计后计算（**+** 中的 **统计流量**），它们重启时每个打开的连接会漏掉最后一秒。你自己脚本安装的 VPN 不计算在内。设置限额的窗口会列出服务器上没有统计的 VPN。Xray 重启时（添加或删除设备、暂停），Reality 上最多一分钟的流量不会计入。暂停（手动、达到限额或过了最后一天）也会把设备从 Reality 和附加 VPN 中移出，这会让它们重启。这时所有使用 Reality 的设备会中断约 6 秒，正在进行的下载也会断开：Xray 启动时要先查看它的伪装网站。添加或删除设备时也一样。Reality 上的设备无法访问任何主机的 29810 到 29899 端口：统计程序在那里与 sing-box 通信。你自己的脚本安装的 VPN 不受影响；要切断它，请删除该设备。
- **同时使用的地方**可能漏掉分享，也可能（较少见）在没有分享时认为有：
  - 同一个路由器后面的人，或者使用同一服务商相近地址的人，算一个地方。
  - 拿到配置文件但没有在用的人看不到。
  - WireGuard 和 AmneziaWG 每台设备只记一个地址：用得很少的第二个人可能被漏掉，三个人可能看起来像两个。
  - 服务商如果让手机在相距很远的地址段之间切换，它可能看起来像两个地方。
  - Hysteria2、Shadowsocks 和 TUIC 需要开启**统计流量**。你自己脚本安装的 VPN，以及经另一台服务器进来的设备（**两台服务器串联**），不计算在内。
  - 暂停会把设备从 Reality 和附加 VPN 中移出，这会让它们重启：上面的所有人都会重新连接。

  已经因别的原因暂停的设备，不计入此人的设备数。服务器只用模拟环境和测试客户端试过，没有在真实运营商网络上对真实的分享试过：请先用**只提醒我**。
- **限速**只适用于 WireGuard 和 OpenVPN。**AmneziaWG** 不限速，也不经 AdGuard Home 过滤；暂停对它有效。
- **删除设备**会吊销它的 OpenVPN 证书，无法撤销，并立即停用它的订阅地址。如果它正通过 OpenVPN 连接，OpenVPN 会重启几秒以立即切断它；其他设备会自动重连。
- **原有的内容保持不变：** 不是由 VPN Sync 安装的 Xray 或 AdGuard Home，以及同一文件夹中其他服务器的配置文件，都不会改动。
- **订阅**需要 TCP 80。如果被 AdGuard Home 占用，请先移除它，开启订阅后再重新安装（面板会改用 3001 端口）。
- **OpenVPN 速度**随状态文件每分钟更新一次，连接则在几秒内显示。
- **WireGuard 设备**最近一次握手距今不到 3 分钟时，视为已连接。
- **手机和电视**无法远程更新：IP 变化后需要重新导入配置文件，除非开启了动态 DNS 且它们的配置文件里是域名。
- **IPv6 与配置文件：** 没有动态 DNS 时，只有 OpenVPN 配置文件带有 IPv6 地址（作为第二个地址，排在 IPv4 地址之后）。WireGuard 配置文件和链接仍只用 IPv4。
- **空闲自动关机**不会省钱：服务商对已停止的服务器照样收费，没有静态 IP 的 Lightsail 服务器再启动时会得到新地址，除非开了动态 DNS。它只统计这台 Mac 不间断监视服务器的时间，所以睡眠一夜或断开连接后，会重新开始计时。
- **云服务商：** 只有 Lightsail 用真实账户运行过。Hetzner、DigitalOcean、Vultr、腾讯云、阿里云和华为云是根据它们的文档编写的，并用模拟的服务商测试过，所以在那里改动之后，请到服务商的控制台确认。
- **创建云服务器…** 只会创建一台空的 Ubuntu 24.04 服务器。用**添加服务器…** 加进来，再用**配置…** 设置。它还没有对真实的服务商账户运行过，所以请到服务商的控制台确认它实际创建了什么。
- **链路质量**和**今日按小时流量**需要 1.8.0 的服务器工具。请先更新服务器上的工具（**维护 → 更新**，或 `vpn-sync server install <server>`）。
- **macOS** 会请求一次访问桌面文件夹和发送通知的权限。

### IKEv2（IPsec）

支持截至 2026 年 11 月。仍在运行 IKEv2 的服务器会保留它，但 VPN Sync 不再管理：在那里删除设备不会吊销它的 IKEv2 证书。VPN Sync 会提醒你，并给出相应的命令。
