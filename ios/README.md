# VoIP.ms SMS for iPad

Read and send the texts of your [VoIP.ms](https://voip.ms) numbers on an iPad or iPhone. This is a port of the
Android app in the rest of this repository, written in SwiftUI. It isn't affiliated with VoIP.ms.

Needs iPadOS or iOS 26.

## What it does

- All conversations, newest first and marked with your number, or one number's at a tap
- The list beside the open thread, search, archive, drafts, unread marks, names from your contacts
- Sends texts and pictures; long texts are split into several, like in the Android app
- Several numbers: name them, reply from the one that was texted, and choose for each whether to download, show and notify
- Checks for new messages every 20 seconds while it's open, and now and then in the background
- Exports and imports the same database file as the Android app, in both directions
- Everything stays on the device; it talks only to voip.ms, plus the servers that hold pictures sent to you

### Different from the Android app

- **No instant notifications.** The Android app gets them from its developer's server, which only works with
  that app. Here iOS decides when the app may check in the background: from every 15 minutes to every few
  hours, and not at all after you close the app in the app switcher.
- No quick reply from a notification, no custom colours, and no app lock.

## Setting it up

1. Open the [API settings at VoIP.ms](https://voip.ms/m/api.php) and turn on API access.
2. Set an API password. Make it long and different from your account password.
3. Add `0.0.0.0` to the allowed IP addresses, so the app works from any network. This allows every address, so
   the API password is then all that protects your account.
4. Turn on SMS for your number under *DID Numbers > Manage DIDs*.
5. Sign in to the app with your account e-mail and the API password.

VoIP.ms limits how many texts can be sent through its API per day. The app shows its answer if you reach that limit.

## Installing

GitHub Actions builds an unsigned `.ipa` on every push: open the newest **iPad app** run under *Actions* and
download **VoipMsSms-unsigned**. Sign it with your own certificate to install it. The bundle ID can be changed
while signing; no special entitlements are needed.

Or open `VoipMsSms.xcodeproj` in Xcode 26, choose your team under *Signing & Capabilities*, and run it.

## Working on it

| Folder | |
| --- | --- |
| `Core` | The VoIP.ms API, the database and syncing. No UI, and also builds on Linux |
| `VoipMsSms` | The app |
| `VoipMsSmsTests` | Tests of the app's model, against a made-up server |

```bash
swift test --package-path Core
```

Start the app with `-demo YES` to see it with made-up messages. Nothing is sent then, and your account isn't used.

## Licence

Apache License 2.0, like the Android app. Parts are adapted from SwiftGMessages (MIT). See
[THIRD-PARTY.md](THIRD-PARTY.md).
