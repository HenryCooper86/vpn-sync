# Apple：App Store 和经过公证的 Mac 应用

用 VPN Sync 并不需要这些。现在 iPhone 应用用免费的个人团队从 Xcode 构建和安装（每 7 天要重装一次），Mac 应用用你自己的证书或临时签名，macOS 会问一次是否允许打开。
付费的 [Apple Developer Program](https://developer.apple.com/programs/) 账号会改变两件事，两者需要的文件都已经放在仓库里等着：

- iPhone 和 iPad 应用上 **TestFlight 和 App Store**：不用每 7 天重装，别人也能安装（`ios/store/`）；
- Mac 应用**经 Apple 公证**：下载的副本打开时不会出现“无法检查是否包含恶意软件”的警告（`app/notarize.sh` 和发布工作流）。

在你设置之前，这些都不会被用到。没有付费账号时，一切仍像以前一样构建和安装，`ios/Local.xcconfig`（你自己的团队和图标）照常有效。

## 按顺序要做的事

1. **注册。** [developer.apple.com/programs/enroll](https://developer.apple.com/programs/enroll/)。费用和步骤以那里为准，它们会变。
   - **个人**账号，商店里显示的卖家是你的法定姓名。**组织**账号显示公司名称，Apple 要求有法律实体和 D-U-N-S 编号（可免费申请，需要几天）。以后不能直接改成另一种，只能重新注册。
   - App 审核指南 5.4 说，*提供 VPN 服务*的应用必须使用 `NEVPNManager`，并且“只能由以组织身份注册的开发者提供”。VPN Sync 不提供 VPN 服务（见[审核](#审核)），所以应该不适用。但如果审核员这样理解，组织账号是总能解决问题的办法。选择时请考虑这一点。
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

## 审核

App 审核会怎样看一个通过 SSH 管理 VPN 服务器的应用：

- **它不是 VPN 应用。** 它不会把设备连到 VPN，没有 Network Extension，也不出售 VPN。审核备注的头几行和商店描述都这样说。这样它不属于指南 5.4。不过名称和关键词里的“VPN”仍会让审核员看得更仔细。
- **审核员必须能用它**（指南 2.1：演示账号，或经 Apple 事先同意的“功能完整的演示模式”，“以及审核应用可能需要的其他硬件或资源”）。iPhone 应用里**没有用户能打开的演示**：它的演示（虚构的服务器，用于截图）只能用启动参数打开。所以备注里请求提供一台真实的测试服务器，审核期间一直开着，并把一个 `.vpnsync` 文件作为附件随提交一起交上。`ios/store/metadata/review_notes.txt` 就是为此写的；请填上口令和地址。这个文件要用一台专用的临时服务器、它自己的密钥来制作，审核结束后删除这台服务器。如果你更想在应用里放一个演示，那是对应用的改动（还要 Apple 同意）：这里没有做。
- **隐私**（指南 5.1.1）：需要隐私政策链接，**商店页面里和应用里都要有**。商店页面的链接在元数据里。**应用里还没有隐私页面的链接**（设置里有“How VPN Sync Works”和网站）：提交前请在那里加一个，指向 `/privacy/`。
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
