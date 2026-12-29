# Apple: the App Store and a notarized Mac app

You don't need any of this to use VPN Sync. Today the iPhone app is built and installed from Xcode with a free personal team (it has to be reinstalled every 7 days), and the Mac app is signed with your own certificate or ad hoc, and macOS asks once to allow it.
A paid [Apple Developer Program](https://developer.apple.com/programs/) account changes three things, and the files for all of them are in the repository, waiting:

- the Mac and iPhone apps **connecting the device they run on** by WireGuard. That is built but switched off: [The day you have the account](#the-day-you-have-the-account-the-vpn-on-this-mac-and-iphone);
- the iPhone and iPad app on **TestFlight and the App Store**: no 7-day reinstall, and others can install it (`ios/store/`);
- the Mac app **notarized by Apple**: a downloaded copy opens without the "can't be checked for malware" warning (`app/notarize.sh`, and the release workflow).

Nothing here is used until you set it up. Without a paid account everything builds and installs exactly as before, and `ios/Local.xcconfig` (your own team and icon) keeps working.

## What you do, in order

1. **Enroll.** [developer.apple.com/programs/enroll](https://developer.apple.com/programs/enroll/). Check the yearly fee and the steps there; they change.
   - As an **individual**, the store shows your legal name as the seller. As an **organization**, the company's name, and Apple wants a legal entity and a D-U-N-S number (free to ask for, and it takes days). This can't be changed to the other kind later without a new enrolment.
   - Guideline 5.4 of the App Review Guidelines says apps *offering VPN services* must use `NEVPNManager` and "may only be offered by developers enrolled as an organization". Today's build offers no VPN service (see [Review](#review)), so it should not fall under that. A build with `VPNSYNC_TUNNEL` connects the device, so it does. A reviewer may read today's build that way too, and an organization account is the answer that always works. Weigh that when you choose.
2. **Choose the iPhone app's bundle ID.** The one in use, `local.vpnsync.phone`, is for the free team; a paid team has to register an ID of its own. Suggested: `net.bionicloud.vpnsync` (you own that domain). Only the store build uses it: nothing changes in the project.
   A new bundle ID is a **new app on the phone**: the copy from Xcode and the copy from TestFlight sit side by side, and the new one starts empty. Import the servers again from the Mac's export (Settings → Other Devices → Export to Other Devices…). Keep the ID once it is on the store.
3. **Make the App Store Connect API key.** [appstoreconnect.apple.com](https://appstoreconnect.apple.com/) → Users and Access → Integrations → App Store Connect API → Team Keys → add. Role: **App Manager** (or Admin). Download the `AuthKey_<KEY_ID>.p8` file: Apple lets you download it once. Note the Key ID and the Issuer ID above the list.
4. **Make the certificate for the Mac app.** [developer.apple.com/account/resources/certificates](https://developer.apple.com/account/resources/certificates/list) → add → **Developer ID Application**. (Xcode: Settings → Accounts → Manage Certificates → + → Developer ID Application does the same.) Only the account holder can make this kind. For the iPhone app you make no certificate: `ios/store/upload.sh` lets Xcode make the distribution one through the API key.
5. **Register the app.** App Store Connect → Apps → + → New App: iOS, name, language, the bundle ID from step 2 (it is listed after you register it at developer.apple.com → Identifiers, or `upload.sh` registers it when it signs), an SKU of your own. Names are unique in the store; if "VPN Sync" is taken, `ios/store/metadata/answers.md` has some ways out.
6. **Fill in the settings file.** Make the folder and the file private, and keep the key out of the repository:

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

   (The values above are examples.) The Team ID is under Membership details at developer.apple.com. Both scripts refuse a folder or file that others can read, and never print what's in them.
7. **Check, then upload the iPhone app.**

   ```bash
   ios/store/upload.sh --check      # reads the file, archives, signs; uploads nothing
   ios/store/upload.sh              # the same, then uploads to App Store Connect
   ios/store/upload.sh --build 31   # with a build number of your own
   ```

   The build number is `CURRENT_PROJECT_VERSION` in the project (`ios/VPNSyncPhone.xcodeproj`) unless you give `--build`. App Store Connect takes each number once for a version: raise it for every upload. The store build always has the public icon, never the one in `ios/Local.xcconfig`. The archive is left in `ios/build/store`.
8. **TestFlight.** The build shows in App Store Connect → your app → TestFlight after Apple has processed it (minutes to an hour). Answer the encryption question (below), add yourself under Internal Testing, and install TestFlight on the phone. An internal build needs no review. Once you install from TestFlight, the 7-day reinstall is over (a TestFlight build lasts 90 days: upload a newer one before that).
9. **The store page.** The text for each field is in `ios/store/metadata/` (English and Chinese). The pictures: `ios/store/screenshots.sh OUTDIR` takes them from the simulator's demo (iPhone 6.9" and iPad 13", both languages, 9:41 clock). The privacy page is the website's `/privacy/` and `/zh/privacy/` (`ios/store/privacy.md` says what it promises): the store needs it to be live. The answers for the age rating and App Privacy are in `ios/store/metadata/answers.md`.
10. **Review notes and the test server.** See [Review](#review).
11. **Countries.** See [Countries](#countries).
12. **Submit** the build for review from the app's page (the same build you tested). The first review takes a day or two, often longer.

### The Mac app

1. Add the certificate (step 4) to your keychain: it comes with its private key on the Mac that made it.
2. Build and notarize:

   ```bash
   app/build.sh --no-install
   app/notarize.sh                 # signs with Developer ID (hardened runtime, secure timestamp), sends it to Apple, waits, staples, checks
   ```

   It takes the API key from `apple.conf` (the same file), or `--profile NAME` for a login kept by `xcrun notarytool store-credentials NAME`. `app/notarize.sh --sign-only` signs and checks the signature with any certificate and stops there: it is how to try it without an account.
3. **For releases, GitHub does it.** Add these five secrets in the repository (Settings → Secrets and variables → Actions):

   | Secret | What |
   |---|---|
   | `APPLE_DEVELOPER_ID_P12_BASE64` | the Developer ID Application certificate and its key, exported from Keychain Access as a `.p12`, then `base64 -i cert.p12 \| pbcopy` |
   | `APPLE_DEVELOPER_ID_P12_PASSWORD` | the password you gave the `.p12` when exporting |
   | `APPLE_API_KEY_P8_BASE64` | `base64 -i AuthKey_<KEY_ID>.p8 \| pbcopy` |
   | `APPLE_API_KEY_ID` | the key's ID |
   | `APPLE_API_ISSUER_ID` | the issuer ID |

   With all five, the Mac job of the release workflow puts the certificate in a keychain of its own, notarizes and staples the app before the zip and the DMG are made, and removes the keychain and the key files at the end. With fewer than five it does what it did before (signed ad hoc), and says so in the log. Delete the `.p12` and the downloaded key once they are in the secrets.
   The DMG is not notarized by itself; the app inside it is, with its ticket stapled, and that is what Gatekeeper looks at.

What the app needs for this: no entitlements. It isn't sandboxed, and the hardened runtime doesn't stop anything it does (it runs `/usr/bin/ssh`, `ssh-keygen`, `security` and `scutil` as separate programs, and loads no plug-ins). Checked here with an ordinary certificate: a build signed with the hardened runtime starts and runs. What Apple's notary says about it can't be checked without an account: if it refuses, `app/notarize.sh` prints Apple's own list of what it found.

## The day you have the account: the VPN on this Mac and iPhone

The Mac and iPhone apps have **Use the VPN on This Computer** and **This Phone** in them, as the Android, Windows and Linux apps do, behind one compile condition, `VPNSYNC_TUNNEL`. Without it, which is how everything is built today, the apps have no code of it (only its sentences are in the translations, and they are never shown). A free Apple ID can't sign the part that connects (a Network Extension), so it has **only been compiled and unit-tested, never run**: not one connection, on any Mac or iPhone.

Read this before you start: **the App Store takes VPN apps [only from organisations](https://developer.apple.com/app-store/review/guidelines/#vpn-apps)**. A personal account covers the Mac download and your own iPhone.

1. **Register the IDs** at [developer.apple.com → Identifiers](https://developer.apple.com/account/resources/identifiers/list), each with the **Network Extensions** capability. It is one switch there; that it is a packet tunnel is in the entitlements files in the project.
   - iPhone: `<your bundle ID>` and `<your bundle ID>.tunnel` (step 2 above; say `net.bionicloud.vpnsync`).
   - Mac: `local.vpn-sync` and `local.vpn-sync.tunnel`, the IDs in `app/Info.plist`; the app also needs **System Extension**. Whether Apple lets your team register these two names isn't known. If it refuses, change the bundle ID in `app/Info.plist`: `app/build-tunnel.sh` takes it from there.
   - Two things the builds use need nothing on the site, as far as we know: the keychain group the iPhone app and its extension share (`<your bundle ID>.link`), and the Mac's app group `TEAM.local.vpn-sync`. Both begin with your team's ID, which every profile of the team allows; the site has no Keychain Sharing switch, and registers only groups that begin with `group.`. If signing complains about either, that is where to look.
2. **Put your team in the settings.** `ios/Local.xcconfig`:

   ```
   DEVELOPMENT_TEAM = ABCDE12345
   VPNSYNC_BUNDLE_ID = net.bionicloud.vpnsync
   ```

   and `apple.conf` as in step 6 above. The bundle ID in that file changes today's scheme too: the next copy Xcode installs is a new app on the phone and starts empty (step 2 above says how to bring the servers over).
3. **Certificate and profiles.** A **Developer ID Application** certificate (step 4 above), and under Profiles one **Developer ID** provisioning profile for each of the two Mac IDs. Download both `.provisionprofile` files. For the iPhone, Xcode makes the profiles itself.
4. **Build the iPhone app** with the second scheme, which has the extension in it (open the project in Xcode, choose **VPNSyncPhoneTunnel** and your iPhone, and Run), or from the command line:

   ```bash
   xcodebuild -project ios/VPNSyncPhone.xcodeproj -scheme VPNSyncPhoneTunnel -configuration Release \
     -destination 'generic/platform=iOS' -allowProvisioningUpdates build
   ```

   It needs Go, which builds WireGuard's library. `ios/store/upload.sh` still builds today's scheme, without the VPN.
5. **Build the Mac app** and notarize it:

   ```bash
   VPNSYNC_TUNNEL=1 VPNSYNC_SIGN_ID="Developer ID Application: …" \
     VPNSYNC_APP_PROFILE=app.provisionprofile VPNSYNC_TUNNEL_PROFILE=tunnel.provisionprofile \
     app/build.sh --no-install --out ~/vpnsync-tunnel
   app/notarize.sh --app "$HOME/vpnsync-tunnel/VPN Sync.app"
   ```

   Then move **VPN Sync.app** to Applications yourself: macOS loads a system extension only from there. The release workflow doesn't build this yet. `app/notarize.sh` refuses a build that has the part that connects but was signed without the two profiles: macOS wouldn't load it. Each build with `VPNSYNC_TUNNEL` gives the part that connects a number of its own (the app's build number, a dot, and the time), so macOS installs a rebuilt one instead of keeping the one it has.
6. **Approve the part that connects.** On the Mac, the first **Connect** asks: allow VPN Sync in System Settings (**General → Login Items & Extensions → Network Extensions**; on macOS 14 it is under **Privacy & Security**, we believe, and the button may open the wrong page there; the card has **Open System Settings**), press **Connect** again, and allow the VPN configuration. On the iPhone, allow the VPN configuration with your passcode.
7. **Try it, on a real Mac and a real iPhone.** Nothing below has been seen to work:
   - Set Up, Connect, and a page that shows your server's address; Disconnect.
   - Quit the app while connected (the connection should stay), and open it again: it should show what's there.
   - Restart the device with **Connect when this computer / phone starts** on.
   - **Connect away from Wi-Fi you trust**: turn it on while on a trusted Wi-Fi and while not; then move between a trusted Wi-Fi, another one and, on the iPhone, mobile data. On the Mac check in particular that a connection the system makes by itself, when the switch was turned on at home, has a profile.
   - Switch servers while connected; with **Block the internet without the VPN** on as well, and watch that nothing gets out in between.
   - The block: that nothing else gets out, what Apple's exceptions let through, and what happens when the part that connects is ended (Activity Monitor).
   - Replace this device's keys, remove it on the server, and **Get Its Profile Again**.
   - A wrong profile, a server that is off, and another VPN app taking over: that the card says what happened, with the reason (the reasons come from the part that connects, and whether they reach the app isn't known).
   - **Stop Using the VPN on This Computer / Phone**: the VPN entry is gone from System Settings, and on the Mac the profile from the System keychain. Forget one of two servers: its profile should be gone too. On the Mac, deleting the VPN entry in System Settings yourself leaves the profile in the System keychain, and the app can't find it any more: use **Stop Using** instead.
   - **IPv6**, with a server that has only an IPv4 address: open a page that shows your IPv6 address, with the block on and off. It should show none. If it shows your own, IPv6 goes past the VPN.
   - **An update while connected with the block on**: build again, replace the app, and see whether the device still has internet and the connection comes back.
   - Add a Wi-Fi you trust while connected: the connection should stay as it is.
   - Switch from a server that is off to one known by a name.
   - Sleep for more than three minutes, then wake.
   - Connect, Disconnect, Connect again.
   - iPhone: restart it and see whether it connects by itself before and after the first unlock; run a speed test and a large download (iOS gives the part that connects little memory).
   - Mac: update the app and check that it still reads and removes its profile in the System keychain; a second user account; an Intel Mac.
   - Stop Using and removing a server on the Mac wait for an answer from the part that connects. If **Stop Using** always says the profile couldn't be removed, that answer isn't arriving. With another VPN app chosen in System Settings, forget one of two servers and see which VPN is the chosen one afterwards: VPN Sync un-chooses its own again, and whether macOS then goes back to the other app's isn't known.
   - Press **Disconnect** while it is switching servers and the connection doesn't answer: the card says **Not connected** at once, and the stop itself can take up to 40 seconds.
   - Close the app in the seconds while it connects with **Connect when this computer / phone starts** or **Connect away from Wi-Fi you trust** on, and open it again: connecting by itself should be on again. After **Disconnect** it should not be.
   - If macOS's installer never answers, **Connect** waits about a minute and a half before the card says it didn't connect.
   - After a failed start with **Connect when this computer / phone starts** on, the card says the system keeps trying and offers only **Connect**: switching that choice off is how to stop it. See whether that is enough.
   - **Three sentences in the app say what we expect, not what was seen.** "If the part that connects stops unexpectedly, the block ends too": end it in Activity Monitor with the block on and see whether the internet is open or shut. "On a Wi-Fi you trust it stays off": press Connect at home with **Connect away from Wi-Fi you trust** on and see whether it stays up. And the list of what Apple lets past the block. Correct the sentences if the device does otherwise.
8. **Rewrite what says it isn't a VPN app**: the [review notes and the store description](#review) in `ios/store/metadata/`, and the privacy text if the App Store is where it goes. The guide then has to say how to remove it: press **Stop Using the VPN on This Computer…** before deleting the Mac app, because deleting the app alone leaves this computer's profile in the System keychain and in your own keychain.

## Review

What App Review will make of an app that manages VPN servers over SSH:

- **A build with `VPNSYNC_TUNNEL` is a VPN app**: it connects the iPhone and has a Network Extension. Guideline 5.4 then applies, and only an organisation can submit it. The points below are about today's build.
- **Today's build isn't a VPN app.** It does not connect a device to a VPN, has no Network Extension, and sells no VPN. The first lines of the review notes say so, and so does the store description. That keeps it out of Guideline 5.4. The word "VPN" in the name and the keywords will still make a reviewer look closer.
- **The reviewer has to be able to use it** (Guideline 2.1: a demo account, "or fully-featured demo mode" with Apple's prior approval, "plus any other hardware or resources that might be needed to review your app"). The iPhone app has **sample servers a person can reach**: **Try It With Sample Servers** on the first screen opens made-up servers, and nothing leaves the device. Whether Apple takes that as the demo mode is theirs to say, so the notes offer both: the sample, and a real test server, kept running during the review, with a `.vpnsync` file attached to the submission. `ios/store/metadata/review_notes.txt` is written for that; fill in the passphrase and the address. Make that file from a throwaway server with its own key, and delete the server when the review is done.
- **Privacy** (Guideline 5.1.1): a privacy policy link is needed **in the store listing and inside the app**. The listing's is in the metadata. The app's is **Settings → Privacy**, which opens `/privacy/` on the website.
- **It runs commands as root on servers** over SSH. That is its purpose and the person chose to install the tools, but say it plainly in the notes (done).
- **Minimum functionality** (4.2): it's a full app with a lot in it, not a web page. Low risk.
- **Where it is sold** matters for the law (Guideline 5: "Apps must comply with all legal requirements in any location where you make them available"). See below.
- Features that read as getting round network blocks (the Reality cover site, "blocked networks") are described neutrally in the store text, and the Chinese text doesn't use words for circumvention. Keep them that way in the screenshots' captions and the notes.

Beyond this, how a reviewer will treat it can't be known without submitting. Expect one round of questions.

## Countries

In App Store Connect → the app → Pricing and Availability, you choose the countries. **Leave mainland China out, at least at first.** Apple takes down apps in that storefront that help people get round the network there, and the guidelines make the developer responsible for each country's laws; a VPN-related app has been a reason for removal there, and you would be asking Apple to take a legal position for you. Your Chinese-language users outside China, and those with an account in another country's store, can still get the app. This is general knowledge, not a legal opinion: ask someone who knows the rules if the question matters to you. Other countries where VPN software is restricted are your decision too (5.4 asks for licence details in the notes where a country needs a VPN licence; this app offers no VPN service, but a reviewer may still ask).

## The encryption question

When you upload a build, App Store Connect asks whether the app uses encryption. What the app does, to answer from:

- an SSH client (Apple's swift-nio-ssh library, using swift-crypto) to talk to the person's own servers: Ed25519 keys, a key exchange and a session cipher;
- HTTPS (URLSession) to cloud providers' APIs;
- keys and tokens in the Keychain.

It doesn't invent an encryption of its own and uses it for nothing but talking to servers. **How to answer is your decision**, and it can depend on where you are. This isn't a claim that the app is exempt from anything: read Apple's page "Complying with Encryption Export Regulations" and the U.S. export rules, and ask a lawyer if you're not sure. `ios/store/metadata/answers.md` says where to save the answer once you have it (`ITSAppUsesNonExemptEncryption`), so it isn't asked on each upload. It is left out of the project on purpose until you have decided.
France and some other countries have their own rules about encryption in apps sold there.

## What was and wasn't checked

Checked here, with no account: the scripts' syntax (`shellcheck`) and their refusals (no settings file, a settings file or key others can read, the free team's bundle ID); that the project takes its bundle ID from `VPNSYNC_BUNDLE_ID` (default `local.vpnsync.phone`) and builds and archives with another; that a store build has the public icon even when `ios/Local.xcconfig` names another; that a build signed with the hardened runtime starts; that the release workflow is valid and changes nothing without the secrets; the screenshot script on the simulators.
**Not checked, because it needs the account:** signing with a distribution or Developer ID certificate, the upload, what Apple's notary and App Review answer, the exact fields of App Store Connect (Apple moves them), and the fees and wait times. If one of these steps behaves differently from this page, trust Apple's page and tell us.
