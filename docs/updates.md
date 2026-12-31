# How the apps update themselves — design

The Mac, Android, Android TV, Windows and Linux apps install a newer VPN Sync by themselves: the line "VPN Sync 1.15.0 is out" has an
**Update** button, which downloads the new version, checks it, installs it and opens the app again. Nothing is downloaded and
nothing changes until you press it. The iPhone and iPad app can't do this (Apple allows it only through TestFlight and the App
Store, see [apple-release.md](apple-release.md)).

The apps are native programs, so an update is the whole new app (Mac about 22 MB, Android and the TV about 43 MB each, Windows and Linux 75 to 90 MB),
not a small patch.

The first version with the button has to be installed the old way. From then on the button does it.

## What an app trusts

Not GitHub, not the network: one Ed25519 key. Its private half is on the maintainer's Mac only, never in the repository, in
GitHub's secrets or in a workflow. Its public half is in the apps (`shared/SignedRelease.swift`, `model/SignedRelease.kt`), in a
list, so that a later key can be added before an old one goes. `packaging/update-keys.txt` has the same list, for
`packaging/sign-release.sh`; tests check that the three agree.

A release has `SHA256SUMS`, made by the release workflow, with the SHA-256 and the name of each file. The maintainer's Mac
signs it, and puts the signature beside it as `SHA256SUMS.sig`:

- the message: the line `vpn-sync release` and a newline (so the key's signatures can't stand for anything else), then the bytes of
  `SHA256SUMS` as they are;
- the file: the 64-byte signature in base64, on one line.

The version is in each file's name (`VPN-Sync-1.15.0.zip`), so the signature covers it too.

## What happens when Update is pressed

1. Both small files are downloaded from `https://github.com/HenryCooper86/vpn-sync/releases/download/v<version>/`. The address is made
   in the app from the version, never taken from an answer. `SHA256SUMS` may be 64 KB at most, the signature 1 KB.
2. The signature is checked against the app's public keys. Not signed, or signed by another key: nothing more is downloaded, and
   the app says so.
3. The app looks for exactly one line with the name of *its* file for *that* version. The version has to be newer than the app's
   own: an old, really signed release can't be put back over a newer one.
4. That file is downloaded to the app's own folder, with progress and **Cancel**, over HTTPS only (redirects too), 300 MB at most.
5. Its SHA-256 has to be the signed one. Otherwise it is deleted.
6. The system's own installer takes it:

| | File | Installed by |
|---|---|---|
| Mac | `.zip` | the app: unpacked beside the installed one, checked (signature whole, the same bundle ID, the version asked for), then the two change places; the old one is put back if that fails |
| Android, Android TV | `.apk`, `-android-tv.apk` | Android's package installer, which also wants the same release key and a higher version. The first time, Android asks to allow VPN Sync to install apps |
| Windows | `.msi` | Windows Installer, for this user only, after the app has closed |
| Linux | `.deb`, `.rpm` | `apt-get`, `dnf` or `zypper` (else `dpkg` or `rpm`), through the system's password question (`pkexec`); the file is copied to a folder only root can write to and its SHA-256 checked again there |
| Linux | `.tar.gz` | the app: the folder is unpacked beside the old one and they change places |

7. The app opens again. On Android it doesn't: Android ends the app while it replaces it, and an install the app asked for itself
   has no **Open** button, so the person opens it from the launcher. What was downloaded is deleted, also after a failure or Cancel.

On Linux an update leaves the computer's own connection up, and what it keeps (the profile, connecting at the start, the trusted Wi-Fi). A
package brings the new helper with it. After a `.tar.gz` whose helper is another, once you disconnect the card says so, and the next **Connect** asks for
the password once to put it in.

On Windows an update leaves the computer's own connection up too, and the part that connects stays the installed one. When the new
version brings another, once you disconnect the card says so, and the next **Connect** asks for Windows' permission once more to
install it.

Where an app can't replace itself (a Mac app run from the disk image or from Downloads, a folder that can't be written to, a Linux
app that came some other way), the button is **Release Page**, as before. While the app is doing something on a server,
Update waits for it: on the Mac any server command, in the other apps a server being set up.

The TV app has the same button as a row of its own (`tv/TvUpdate.kt`), and the same check: both use `UpdateWork` in
`store/Update.kt`. It asks for the newest version when its screen opens, once a day at most. When Android has replaced the app,
`StartReceiver` connects again if the TV was connected.

The app lock covers all of this: a locked app shows no Update button.

## The words

The apps say the same things, from `shared/Localizable.xcstrings`: **Update**, "Downloading VPN Sync %@…" with a progress bar and
**Cancel**, "Checking the download…", "Installing VPN Sync %@…", and when it doesn't work, one of: "The update to %@ isn't ready yet.
Try again in a while." (no signature on the release yet), "This update isn't signed by VPN Sync, so it wasn't installed.", "The
download isn't the signed release, so it wasn't installed.", "The download failed. Check the connection and try again.", "The update
couldn't be installed. VPN Sync is as it was.", "This copy of VPN Sync can't replace itself. Download the new version from the release
page." Before the button is pressed, where it helps: "Move VPN Sync to the Applications folder to update it from here." (Mac),
"Allow VPN Sync to install apps, then press Update again." (Android), "VPN Sync closes, installs %@ and opens again." (Windows), "The
system asks for your password to install it." (Linux, `.deb` and `.rpm`).

## Tests

`tests/updates/` has a `SHA256SUMS` signed with a throwaway key (`test-public.txt`; its private half was deleted), the signature
(`SHA256SUMS.sig`) and one over the same bytes without the `vpn-sync release` line (`SHA256SUMS.no-prefix.sig`), which every check
has to refuse. The Swift, Kotlin and shell tests all check these same files.

## What it doesn't protect against

- Someone with the private key, or with the maintainer's Mac.
- A release whose files were changed on GitHub before they were signed. `packaging/sign-release.sh` downloads every file, checks it
  against `SHA256SUMS`, against GitHub's record of the build, and the Mac app's and APK's own signatures, before it signs.
- Someone who can stop the request: the app then just doesn't learn of a newer version.

## Releasing

After the release workflow is done: `packaging/sign-release.sh v1.15.0`. Until then the apps say the update isn't ready yet.
Running the workflow again for a release makes a new `SHA256SUMS`: sign again. (The workflow deletes the old `SHA256SUMS.sig` when
it uploads the new `SHA256SUMS`, because it no longer matches, and says in its log that the release has to be signed again.)

`packaging/sign-release.sh --check v1.15.0` does every check below and signs and uploads nothing. Before signing, the script
downloads all the release's files into a private temporary folder and checks that:

- the key's public half is in `packaging/update-keys.txt`;
- `SHA256SUMS` is well-formed, lists exactly the `VPN-Sync-*` files of the release (none missing, none extra, none twice), each
  name has the version, and every file matches its line;
- GitHub's own SHA-256 of each file is the same as its line;
- the Mac zip holds exactly one `VPN Sync.app`, whose signature is whole, whose bundle ID is `local.vpn-sync` and whose version is
  the tag's;
- both APKs are signed with the release certificate (SHA-256 `ea4e6731...4236cd`), checked with `apksigner` from the newest
  build-tools of the Android SDK, and are what their names say: `local.vpnsync.android` and `local.vpnsync.tv`, of this version.

Then it signs, uploads `SHA256SUMS.sig`, downloads both files again and checks the pair once more. It never prints the key.
`packaging/sign-release.sh --public` prints the key's public half.

The key is made once with `packaging/sign-release.sh --new-key` and kept in `~/.config/vpn-sync/update-signing/key` (only you can read
it). **Keep a copy somewhere safe.** Without it no installed app takes another update, and everyone has to download the app once more.
