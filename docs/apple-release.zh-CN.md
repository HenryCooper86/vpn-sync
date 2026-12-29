# Apple：App Store 和经过公证的 Mac 应用

用 VPN Sync 并不需要这些。现在 iPhone 应用用免费的个人团队从 Xcode 构建和安装（每 7 天要重装一次），Mac 应用用你自己的证书或临时签名，macOS 会问一次是否允许打开。
付费的 [Apple Developer Program](https://developer.apple.com/programs/) 账号会改变三件事，需要的文件都已经放在仓库里等着：

- Mac 和 iPhone 应用可以用 WireGuard **连接自己所在的设备**。这部分已经做好但处于关闭状态：[有了账号的那一天](#有了账号的那一天这台-mac-和-iphone-上的-vpn)；
- iPhone 和 iPad 应用上 **TestFlight 和 App Store**：不用每 7 天重装，别人也能安装（`ios/store/`）；
- Mac 应用**经 Apple 公证**：下载的副本打开时不会出现“无法检查是否包含恶意软件”的警告（`app/notarize.sh` 和发布工作流）。

在你设置之前，这些都不会被用到。没有付费账号时，一切仍像以前一样构建和安装，`ios/Local.xcconfig`（你自己的团队和图标）照常有效。

## 按顺序要做的事

1. **注册。** [developer.apple.com/programs/enroll](https://developer.apple.com/programs/enroll/)。费用和步骤以那里为准，它们会变。
   - **个人**账号，商店里显示的卖家是你的法定姓名。**组织**账号显示公司名称，Apple 要求有法律实体和 D-U-N-S 编号（可免费申请，需要几天）。以后不能直接改成另一种，只能重新注册。
   - App 审核指南 5.4 说，*提供 VPN 服务*的应用必须使用 `NEVPNManager`，并且“只能由以组织身份注册的开发者提供”。现在的版本不提供 VPN 服务（见[审核](#审核)），所以应该不适用。用 `VPNSYNC_TUNNEL` 构建的版本会连接设备，所以适用。审核员也可能认为现在的版本同样适用，这时组织账号是总能解决问题的办法。选择时请考虑这一点。
2. **决定 iPhone 应用的 bundle ID。** 现在用的 `local.vpnsync.phone` 属于免费团队；付费团队要注册自己的 ID。建议用 `net.bionicloud.vpnsync`（这个域名是你的）。只有商店版本用它：项目里的其他东西不变。
   新的 bundle ID 在手机上是**一个新的应用**：Xcode 装的和 TestFlight 装的会并存，新的那个是空的。请从 Mac 的导出（设置 → 其他设备 → 导出到其他设备…）重新导入服务器。ID 一旦上了商店就不要再改。
3. **创建 App Store Connect API 密钥。** [appstoreconnect.apple.com](https://appstoreconnect.apple.com/) → 用户和访问 → 集成 → App Store Connect API → 团队密钥 → 添加。角色选 **App 管理** (或管理员)。下载 `AuthKey_<KEY_ID>.p8`：Apple 只让下载一次。记下列表上方的密钥 ID 和 Issuer ID。
4. **创建 Mac 应用用的证书。** [developer.apple.com/account/resources/certificates](https://developer.apple.com/account/resources/certificates/list) → 添加 → **Developer ID Application**。（在 Xcode 里：设置 → 账户 → 管理证书 → + → Developer ID Application，效果相同。）这种证书只有账号持有人能创建。iPhone 应用不用自己创建证书：`ios/store/upload.sh` 会让 Xcode 通过 API 密钥创建分发证书。
5. **登记应用。** App Store Connect → App → + → 新建 App：iOS，名称，语言，第 2 步的 bundle ID（在 developer.apple.com → 标识符里注册后才会出现在列表里，或者由 `upload.sh` 在签名时注册），再给一个你自己的 SKU。商店里的名称不能重复；如果“VPN Sync”已被占用，`ios/store/metadata/answers.md` 里有几种办法。
6. **填写设置文件。** 让文件夹和文件只有你能读，密钥不要放进仓库：

   ```bash
   mkdir -p -m 700 ~/.config/vpn-sync/apple
   mv ~/Downloads/AuthKey_ABC1234567.p8 ~/.config/vpn-sync/apple/ && chmod 600 ~/.config/vpn-sync/apple/AuthKey_*.p8
   cat > ~/.config/vpn-sync/apple/apple.conf <<'CONF'
   TEAM_ID=ABCDE12345
   BUNDLE_ID=net.bionicloud.vpnsync
   KEY_ID=ABC1234567
   ISSUER_ID=69a6de70-03db-47e3-e053-5b8c7c11a4d1
   KEY_PATH=~/.config/vpn-sync/apple/AuthKey_ABC1234567.p8
   CONF
   chmod 600 ~/.config/vpn-sync/apple/apple.conf
   ```

   （上面的值只是示例。）Team ID 在 developer.apple.com 的会员资格详细信息里。两个脚本都会拒绝别人可读的文件夹或文件，也从不打印其中的内容。
7. **检查，然后上传 iPhone 应用。**

   ```bash
   ios/store/upload.sh --check      # 读取设置、归档、签名；不上传
   ios/store/upload.sh              # 同上，然后上传到 App Store Connect
   ios/store/upload.sh --build 31   # 用你自己的构建号
   ```

   构建号默认取项目里的 `CURRENT_PROJECT_VERSION`（`ios/VPNSyncPhone.xcodeproj`），除非你给 `--build`。App Store Connect 对同一个版本的每个构建号只接受一次：每次上传都要加大。商店版本始终用公开的图标，不用 `ios/Local.xcconfig` 里的。归档留在 `ios/build/store`。
8. **TestFlight。** Apple 处理完（几分钟到一小时）后，构建会出现在 App Store Connect → 你的应用 → TestFlight。回答加密问题（见下），把自己加到内部测试，并在手机上安装 TestFlight。内部构建不用审核。从 TestFlight 安装后，每 7 天重装的麻烦就结束了（TestFlight 构建有效 90 天：到期前上传更新的）。
9. **商店页面。** 每个字段的文字在 `ios/store/metadata/`（英文和中文）。图片：`ios/store/screenshots.sh OUTDIR` 从模拟器的演示里截取（iPhone 6.9 英寸和 iPad 13 英寸，两种语言，时间 9:41）。隐私页面是网站的 `/privacy/` 和 `/zh/privacy/`（`ios/store/privacy.md` 说明它承诺了什么）：商店要求这个页面已经可以访问。年龄分级和 App 隐私的答案在 `ios/store/metadata/answers.md`。
10. **审核备注和测试服务器。** 见[审核](#审核)。
11. **国家和地区。** 见[国家和地区](#国家和地区)。
12. **提交**审核，从应用页面提交（用你测试过的同一个构建）。第一次审核要一两天，常常更久。

### Mac 应用

1. 把第 4 步的证书放进你的钥匙串：在创建它的那台 Mac 上，它连同私钥一起在钥匙串里。
2. 构建并公证：

   ```bash
   app/build.sh --no-install
   app/notarize.sh                 # 用 Developer ID 签名（强化运行时、安全时间戳），发给 Apple，等待，装订，检查
   ```

   它从 `apple.conf`（同一个文件）读取 API 密钥，也可以用 `--profile NAME`，使用 `xcrun notarytool store-credentials NAME` 保存的登录信息。`app/notarize.sh --sign-only` 用任何证书签名并检查签名，然后停止：没有账号时可以用它试一试。
3. **发布时由 GitHub 来做。** 在仓库里添加这五个密钥（Settings → Secrets and variables → Actions）：

   | 密钥 | 内容 |
   |---|---|
   | `APPLE_DEVELOPER_ID_P12_BASE64` | Developer ID Application 证书和它的私钥，在“钥匙串访问”里导出成 `.p12`，再 `base64 -i cert.p12 \| pbcopy` |
   | `APPLE_DEVELOPER_ID_P12_PASSWORD` | 导出 `.p12` 时设的密码 |
   | `APPLE_API_KEY_P8_BASE64` | `base64 -i AuthKey_<KEY_ID>.p8 \| pbcopy` |
   | `APPLE_API_KEY_ID` | 密钥 ID |
   | `APPLE_API_ISSUER_ID` | Issuer ID |

   五个都有时，发布工作流的 Mac 任务会把证书放进一个专用的钥匙串，在制作 zip 和 DMG 之前公证并装订应用，最后删除钥匙串和密钥文件。少于五个时，它和以前一样（临时签名），并在日志里说明。密钥放进 Secrets 后，请删除 `.p12` 和下载的密钥文件。
   DMG 本身没有公证；里面的应用已经公证并装订了票据，Gatekeeper 看的是它。

这个应用不需要任何 entitlements：它没有沙盒，强化运行时也不会阻止它做的任何事（它把 `/usr/bin/ssh`、`ssh-keygen`、`security` 和 `scutil` 当作独立程序运行，也不加载插件）。在这里用普通证书检查过：用强化运行时签名的构建可以启动并运行。Apple 的公证服务会怎么说，没有账号无法检查：如果被拒绝，`app/notarize.sh` 会打印 Apple 列出的原因。

## 有了账号的那一天：这台 Mac 和 iPhone 上的 VPN

Mac 和 iPhone 应用里有**在这台电脑上使用 VPN**和**在这台手机上使用 VPN**，和 Android、Windows、Linux 应用一样，由一个编译条件 `VPNSYNC_TUNNEL` 控制。不加它（现在一切都是这样构建的），应用里就没有它的代码（只有它的文字在翻译文件里，从不显示）。免费的 Apple ID 无法给负责连接的部分（Network Extension）签名，所以它**只编译过、做过单元测试，从来没有运行过**：在任何 Mac 或 iPhone 上一次都没有连接过。

开始之前请先看清：**App Store [只接受组织提交的 VPN 应用](https://developer.apple.com/app-store/review/guidelines/#vpn-apps)**。个人账号可以用于 Mac 版的下载和你自己的 iPhone。

1. **注册 ID**：在 [developer.apple.com → 标识符](https://developer.apple.com/account/resources/identifiers/list)里注册，每个都开启 **Network Extensions** 能力。网站上它只是一个开关；它是 packet tunnel 这一点写在项目的 entitlements 文件里。
   - iPhone：`<你的 bundle ID>` 和 `<你的 bundle ID>.tunnel`（见上面第 2 步，例如 `net.bionicloud.vpnsync`）。
   - Mac：`local.vpn-sync` 和 `local.vpn-sync.tunnel`，即 `app/Info.plist` 里的 ID；应用本身还需要 **System Extension**。Apple 是否允许你的团队注册这两个名字还不知道。如果被拒绝，改 `app/Info.plist` 里的 bundle ID：`app/build-tunnel.sh` 从那里读取。
   - 据我们所知，构建用到的两样东西不需要在网站上做任何事：iPhone 应用和扩展共用的钥匙串组（`<你的 bundle ID>.link`），以及 Mac 的 app group `TEAM.local.vpn-sync`。两者都以你的团队 ID 开头，团队的每个描述文件都允许；网站上没有 Keychain Sharing 开关，也只能注册以 `group.` 开头的组。如果签名时对其中一项报错，就从这里查起。
2. **把团队填进设置。** `ios/Local.xcconfig`：

   ```
   DEVELOPMENT_TEAM = ABCDE12345
   VPNSYNC_BUNDLE_ID = net.bionicloud.vpnsync
   ```

   以及上面第 6 步的 `apple.conf`。这个文件里的 bundle ID 也会改变现在的 scheme：Xcode 下一次安装的是手机上的一个新应用，里面是空的（上面第 2 步说了怎样把服务器带过去）。
3. **证书和描述文件。** 一个 **Developer ID Application** 证书（见上面第 4 步），再在 Profiles 里给 Mac 的两个 ID 各建一个 **Developer ID** 描述文件，把两个 `.provisionprofile` 下载下来。iPhone 的描述文件由 Xcode 自己创建。
4. **构建 iPhone 应用**，用带扩展的第二个 scheme（在 Xcode 里打开项目，选 **VPNSyncPhoneTunnel** 和你的 iPhone，运行），或者用命令行：

   ```bash
   xcodebuild -project ios/VPNSyncPhone.xcodeproj -scheme VPNSyncPhoneTunnel -configuration Release \
     -destination 'generic/platform=iOS' -allowProvisioningUpdates build
   ```

   需要 Go，用来构建 WireGuard 的库。`ios/store/upload.sh` 构建的仍是现在的 scheme，不带 VPN。
5. **构建 Mac 应用**并公证：

   ```bash
   VPNSYNC_TUNNEL=1 VPNSYNC_SIGN_ID="Developer ID Application: …" \
     VPNSYNC_APP_PROFILE=app.provisionprofile VPNSYNC_TUNNEL_PROFILE=tunnel.provisionprofile \
     app/build.sh --no-install --out ~/vpnsync-tunnel
   app/notarize.sh --app "$HOME/vpnsync-tunnel/VPN Sync.app"
   ```

   然后自己把 **VPN Sync.app** 移到“应用程序”：macOS 只从那里加载系统扩展。发布工作流还不会构建这个版本。如果构建里带有负责连接的部分，签名时却没有用那两个描述文件，`app/notarize.sh` 会拒绝：macOS 不会加载它。每次用 `VPNSYNC_TUNNEL` 构建，负责连接的部分都会得到一个自己的编号（应用的构建号、一个点，再加上时间），这样 macOS 会安装重新构建的那个，而不是继续用原有的。
6. **批准负责连接的部分。** 在 Mac 上，第一次按**连接**时会要求：在系统设置里允许 VPN Sync（**通用 → 登录项与扩展 → 网络扩展**；在 macOS 14 上我们认为是在**隐私与安全性**里，按钮在那里可能打开错误的页面；卡片上有**打开系统设置**），再按一次**连接**，然后允许添加 VPN 配置。在 iPhone 上，用锁屏密码允许添加 VPN 配置。
7. **在真的 Mac 和 iPhone 上试一遍。** 下面的每一项都还没有人见过它能用：
   - 配置、连接，打开一个显示服务器地址的网页；断开连接。
   - 连接时退出应用（连接应该保持），再打开：应该显示现有的状态。
   - 开启**这台电脑 / 这台手机启动时自动连接**后重启设备。
   - **离开受信任的 Wi-Fi 时自动连接**：分别在信任的 Wi-Fi 上和其他网络上打开它；然后在信任的 Wi-Fi、另一个 Wi-Fi 以及（iPhone 上）蜂窝数据之间切换。在 Mac 上尤其要检查：在家里打开开关后，系统自己建立的连接是否拿到了配置文件。
   - 连接时切换服务器；同时开启**未连接 VPN 时阻止上网**再试一次，确认中间没有流量漏出。
   - 阻止功能：确认其他流量出不去、Apple 的例外放行了什么，以及负责连接的部分被结束时（用“活动监视器”）会怎样。
   - 更换这台设备的密钥、在服务器上删除它，以及**重新获取配置**。
   - 配置文件有问题、服务器关机、另一个 VPN 应用接管：卡片是否说清楚了发生了什么，并给出原因（原因来自负责连接的部分，它们能否传到应用还不知道）。
   - **停止在这台电脑 / 这台手机上使用 VPN**：系统设置里的 VPN 条目消失，Mac 上系统钥匙串里的配置文件也被删掉。忘记两台服务器中的一台：它的配置文件也应该消失。在 Mac 上，如果你自己在系统设置里删除 VPN 条目，配置文件会留在系统钥匙串里，应用也再找不到它：请改用**停止使用**。
   - **IPv6**，服务器只有 IPv4 地址时：打开一个显示你的 IPv6 地址的网页，开着和关着阻止各试一次。应该什么都不显示。如果显示的是你自己的地址，IPv6 就绕过了 VPN。
   - **开着阻止、连接着的时候更新应用**：重新构建、替换应用，看设备是否还能上网，连接是否恢复。
   - 连接时添加一个受信任的 Wi-Fi：连接应该保持原样。
   - 从一台已关机的服务器切换到一台用域名的服务器。
   - 睡眠三分钟以上，再唤醒。
   - 连接、断开连接、再连接。
   - iPhone：重启，看第一次解锁之前和之后它是否自己连接；做一次测速和一次大文件下载（iOS 给负责连接的部分的内存很少）。
   - Mac：更新应用后，确认它仍能读取和删除系统钥匙串里的配置文件；第二个用户账户；Intel 的 Mac。
   - 在 Mac 上，停止使用和移除服务器都要等负责连接的部分回答。如果**停止使用**总是说配置无法删除，就是这个回答没有传到。在系统设置里选中另一个 VPN 应用时，忘记两台服务器中的一台，看之后选中的是哪个 VPN：VPN Sync 会重新取消选中自己的，但 macOS 是否会回到那个应用的配置还不知道。
   - 正在切换服务器、而连接没有回答时按**断开连接**：卡片立刻显示**未连接**，真正停下可能要等最多 40 秒。
   - 开着**这台电脑 / 这台手机启动时自动连接**或**离开受信任的 Wi-Fi 时自动连接**，在它连接的那几秒里关闭应用，再打开：自动连接应该重新生效。按过**断开连接**之后则不应该。
   - 如果 macOS 的安装程序一直不回答，**连接**要等大约一分半钟，卡片才会说没有连上。
   - 开着**这台电脑 / 这台手机启动时自动连接**而启动失败后，卡片说系统会继续尝试，却只提供**连接**：要让它停下，只能关掉这个选项。看看这样是否够用。
   - **应用里有三句话说的是我们预期的情况，不是见过的情况。**“如果负责连接的部分意外停止，阻止也随之失效”：开着阻止时在“活动监视器”里结束它，看网络是通的还是断的。“在你信任的 Wi-Fi 上它保持关闭”：开着**离开受信任的 Wi-Fi 时自动连接**时在家里按连接，看连接是否保持。还有 Apple 允许绕过阻止的那份清单。如果设备的表现不同，就改正这些句子。
8. **改掉“它不是 VPN 应用”的说法**：`ios/store/metadata/` 里的[审核备注和商店描述](#审核)，如果要上 App Store，还有隐私说明。到那时使用指南还要说明怎样移除它：删除 Mac 应用之前先点击**停止在这台电脑上使用 VPN…**，因为只删除应用会把这台电脑的配置文件留在系统钥匙串和你自己的钥匙串里。

## 审核

App 审核会怎样看一个通过 SSH 管理 VPN 服务器的应用：

- **用 `VPNSYNC_TUNNEL` 构建的版本是 VPN 应用**：它连接 iPhone，带有 Network Extension。这时指南 5.4 适用，只有组织能提交。下面几条说的是现在的版本。
- **现在的版本不是 VPN 应用。** 它不会把设备连到 VPN，没有 Network Extension，也不出售 VPN。审核备注的头几行和商店描述都这样说。这样它不属于指南 5.4。不过名称和关键词里的“VPN”仍会让审核员看得更仔细。
- **审核员必须能用它**（指南 2.1：演示账号，或经 Apple 事先同意的“功能完整的演示模式”，“以及审核应用可能需要的其他硬件或资源”）。iPhone 应用里**有用户能打开的示例服务器**：第一个画面上的**用示例服务器试试**会打开虚构的服务器，没有任何东西离开设备。Apple 是否把它当作演示模式由他们决定，所以备注里两样都提供：示例，以及一台审核期间一直开着的真实测试服务器，并把一个 `.vpnsync` 文件作为附件随提交一起交上。`ios/store/metadata/review_notes.txt` 就是为此写的；请填上口令和地址。这个文件要用一台专用的临时服务器、它自己的密钥来制作，审核结束后删除这台服务器。
- **隐私**（指南 5.1.1）：需要隐私政策链接，**商店页面里和应用里都要有**。商店页面的链接在元数据里。应用里的链接是**设置 → 隐私**，它会打开网站上的 `/privacy/`。
- **它在服务器上以 root 运行命令**，通过 SSH。这正是它的用途，也是装了这些工具的人自己的选择，但要在备注里直说（已经写了）。
- **最低功能要求**（4.2）：它是功能齐全的应用，不是网页。风险低。
- **在哪里销售**关系到法律（指南第 5 节：“应用必须遵守其上架地区的所有法律要求”）。见下。
- 那些听起来像绕过网络封锁的功能（Reality 的伪装站点、“被封锁的网络”）在商店文字里用中性的话描述，中文文字也没有用表示翻墙的词。截图说明和备注里也请保持。

除此之外，审核员会怎么看，不提交就无法知道。预计会有一轮提问。

## 国家和地区

在 App Store Connect → 应用 → 价格与销售范围里选择国家和地区。**至少一开始，请不要选中国大陆。** Apple 会下架该区商店里帮助人们绕过当地网络限制的应用，指南也让开发者自己负责各国的法律；与 VPN 有关的应用在那里曾是被下架的原因，而上架就是请 Apple 替你对法律作出判断。在中国大陆以外的中文用户，以及使用其他国家商店账号的用户，仍然可以获取应用。这是常识性的说明，不是法律意见：如果这件事对你重要，请问了解规则的人。其他限制 VPN 软件的国家也由你决定（5.4 要求在需要 VPN 许可证的地区在备注里提供许可证信息；这个应用不提供 VPN 服务，但审核员仍可能询问）。

## 加密问题

上传构建时，App Store Connect 会问应用是否使用加密。回答时可依据：

- 一个 SSH 客户端（Apple 的 swift-nio-ssh 库，使用 swift-crypto），用来连接用户自己的服务器：Ed25519 密钥、密钥交换和会话加密；
- 用 HTTPS（URLSession）访问云服务商的 API；
- 钥匙串里的密钥和令牌。

它没有自己发明的加密，也只用于和服务器通信。**怎么回答由你决定**，而且可能取决于你所在的地方。这不是说应用可以免于任何要求：请阅读 Apple 的页面“Complying with Encryption Export Regulations”和美国的出口规定，没把握就问律师。`ios/store/metadata/answers.md` 说明了决定后把答案存在哪里（`ITSAppUsesNonExemptEncryption`），这样每次上传就不用再问。在你决定之前，项目里有意没有写它。
法国和一些其他国家对在当地销售的应用里的加密有自己的规定。

## 检查过什么，没检查什么

在这里没有账号也检查过的：脚本的语法（`shellcheck`）和它们的拒绝情形（没有设置文件，设置文件或密钥别人可读，用了免费团队的 bundle ID）；项目的 bundle ID 取自 `VPNSYNC_BUNDLE_ID`（默认 `local.vpnsync.phone`），换成别的也能构建和归档；即使 `ios/Local.xcconfig` 指定了别的图标，商店构建也用公开的图标；用强化运行时签名的构建能启动；发布工作流有效，没有密钥时行为不变；模拟器上的截图脚本。
**因为需要账号而没有检查的：** 用分发证书或 Developer ID 证书签名、上传、Apple 公证服务和 App 审核的回答、App Store Connect 的具体字段（Apple 会改）、费用和等待时间。如果哪一步和本页不一致，请以 Apple 的页面为准，并告诉我们。
