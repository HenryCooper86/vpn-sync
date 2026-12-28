# Privacy

The privacy policy is the website's page: https://vpnsync.bionicloud.net/privacy/ (Chinese: https://vpnsync.bionicloud.net/zh/privacy/).
Its source is in the website's own repository, not here. Change it there when what the apps keep or whom they talk to changes, and
keep the answers below in step with it. App Store Connect needs the page to be live before the first submission.

## App Store Connect: App Privacy

- **Data collection:** "No, we do not collect data from this app." The app has no server of ours. What it reads from your own servers,
  and the keys it keeps, stay on the device; Apple's definition of "collect" is data sent off the device to the developer or partners.
- **Privacy Policy URL:** https://vpnsync.bionicloud.net/privacy/
- **Tracking:** none, so no App Tracking Transparency prompt.

Points the page makes that a reviewer may ask about:

- Keys and tokens are in the Keychain, readable only while the phone is unlocked and never in a backup
  (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, ios/VPNSyncPhone/Model/Keychain.swift). Face ID locks the app; it doesn't guard the
  Keychain items themselves.
- The app connects to the servers the user adds (SSH), to the cloud provider whose key the user adds, and, from links, to websites
  in the browser. **Am I Protected?**, only when it is opened, asks Cloudflare (1.1.1.1), Amazon (checkip.amazonaws.com) and, for IPv6,
  ipify.org which address they see. **Send to TV** sends to the person's own TV, over their own network. The iPhone and iPad app never checks for a newer version; the Android, Windows
  and Linux app asks GitHub's public list of releases once a day, and says nothing else there (a switch in its Settings turns it off).
- iOS may keep Keychain items after the app is deleted, so the page asks people to remove servers and cloud keys in the app first.
