# Answers for App Store Connect

What goes into the fields that are not text files. Each answer is checked against the iPhone app's code (ios/VPNSyncPhone and
shared/) as of 1.22.0. Check again if the app changes: a new network call or library changes the privacy answer.

## App information

- Name: `VPN Sync` (up to 30 characters). Names are unique across the store: if it is taken, App Store Connect says so when the
  app record is made. Try `VPN Sync for Servers`, or put "VPN Sync" first and a word after it.
- Subtitle: see `en-US/subtitle.txt` (up to 30).
- Primary category: Utilities. Secondary: Developer Tools, or none.
- Price: Free. No in-app purchases, no subscriptions.
- Content rights: the app contains no third-party content. The icon and the pictures are the project's own.
- Languages: English (U.S.) and Chinese (Simplified); the app is translated into both.
- Copyright: `2026 <your name or company>` (it is yours to fill in).

## Age rating

The questionnaire has the same answers all the way down: None for violence, sexual content, profanity, horror, drugs, gambling, contests; no
unrestricted web access (the app opens only the project's website, a device's own page on the person's server and what they share at home with Reach Home, in the browser or the Files app), no user-generated content shared between users,
no messaging between users, no ads, no loot boxes. The result should be 4+ (the new scheme may show it as "All Ages" or 4+).
If the questionnaire asks about "medical or wellness" or "parental controls", the answer is No.

## App Privacy ("nutrition label")

**Data Not Collected.** In the questionnaire: "Do you or your third-party partners collect data from this app?" -> No.

Why this is true (checked in the code):
- The app has no analytics, no crash-reporting library, no advertising ID, no accounts and no server of the developer's.
  Its only libraries are Apple's swift-nio, swift-nio-ssh and swift-crypto.
- Its network traffic is: SSH to the servers the person added, and a handshake to each of their VPN ports to see whether it answers;
  HTTPS to AWS Lightsail, Hetzner Cloud, DigitalOcean, Vultr, Tencent Cloud, Alibaba Cloud or Huawei Cloud, only when
  the person gave that provider's key or token, with that key, about the person's own server; a plain request to Cloudflare (1.1.1.1),
  Amazon (checkip.amazonaws.com) and, for IPv6, ipify.org, only when the person opens Am I Protected?, to learn which address they see
  (nothing about the person or their servers is in it, and the answer stays on the device); the person's own TV over their own
  network, when they press Send to TV; and the project's website when the person taps a help link (it opens in the browser, not
  inside the app). Whether the three address services change the label is yours to decide: they are neither the developer nor a
  partner, and get what any website gets.
- What the person types or imports (servers, keys, tokens) stays on the device, in the Keychain (this device only) and the app's storage.
  Nothing is sent to the developer. "Collect" means data sent off the device to the developer or a partner in a way that lets it be
  kept longer than needed to serve the request; the person's own servers and cloud accounts are the person's own, not a partner.
- Apple's own TestFlight and App Store crash reports are shared only by people who turn that on in iOS settings, and reach the
  developer through Apple; they are not the app's collection.

If this changes (an update checker, analytics, a crash reporter), change the label before shipping it.

## Privacy policy

`privacy_url.txt` points at `https://vpnsync.bionicloud.net/privacy/`, the website's page (in English and, at `/zh/privacy/`, Chinese).
`../privacy.md` says what that page promises. The page has to be live before the app is submitted for review.

## Export compliance (encryption)

The app uses encryption: an SSH client (Apple's swift-nio-ssh, with swift-crypto/CryptoKit for Ed25519 signatures, key exchange
and the session cipher) and HTTPS (URLSession) for the cloud providers' APIs. It does no encryption of its own design, and uses it
to talk to servers, not for anything else; keys are kept in the Keychain.

How Apple's question is answered is **your decision**, and it can depend on where you and the app are. This file doesn't say that the app is exempt.
Read Apple's page "Complying with Encryption Export Regulations" and the U.S. export rules (the EAR, Category 5 Part 2; the
"mass market" and "authentication/standard" provisions are what apps like this look at), and ask a lawyer if you're not sure.
The facts to answer with are above. Two ways it goes in App Store Connect:
- "Yes, it uses encryption that is exempt or standard" and no document; or
- "Yes, it uses encryption" and a self-classification report (annual, to the U.S. BIS) and, for France, a declaration, if you offer it there.
Either way the answer can be saved in the app so it isn't asked at each upload: `ITSAppUsesNonExemptEncryption` in ios/Info.plist
(NO if the answer is "exempt"). It is left out on purpose, so each upload asks until you've decided.

## Review information

- Notes: `review_notes.txt` (paste it after filling in the passphrase and the address of the test server).
- Attachment: the `.vpnsync` file for the test server. Make it on the Mac (Settings -> Other Devices -> Export to Other Devices…), from a throwaway
  server that you keep running until the review is over, with a passphrase you put in the notes.
- Sign-in required: No.
- Contact (name, phone, email): yours. They are not kept in this repository.
