# VoIP.ms SMS for iPad

Read and send the texts of your [VoIP.ms](https://voip.ms) phone numbers on an iPad.

This is a native SwiftUI port of [VoIP.ms SMS](https://github.com/michaelkourlas/voipms-sms-client), the Android
app by Michael Kourlas. It is an unofficial project, not affiliated with VoIP.ms.

<p align="center">
  <img src="ios/docs/all-numbers.png" width="410" alt="Conversations of all numbers beside an open conversation">
  <img src="ios/docs/one-number.png" width="410" alt="The conversations of one number">
</p>
<p align="center"><sub>All numbers together, and just one of them. The people and messages are made up.</sub></p>

## Status

This is a first version that is still being tested. It needs iPadOS 26. It is also built for iPhones with
iOS 26, but hasn't been tried on one yet.

## Features

- **All your numbers in one place.** See the conversations of every number, newest first, or tap a number to see
  only its own. Each conversation shows which of your numbers it belongs to, and replies go out from that one.
- **Texts and pictures.** Texts longer than 160 characters are split into several, like in the Android app.
- **Names** from your contacts for the people you text, and names of your own for your numbers.
- **Search, archive, drafts** and unread marks.
- **Notifications** when new messages are found, for the numbers you choose.
- **Backups** that are interchangeable with the Android app: either one can import the other's export.
- **Keyboard:** Return sends, Shift-Return starts a new line, Command-N starts a new message.

### What to expect from notifications

There is no push server, so messages don't arrive instantly while the app is in the background:

| The app is | It checks for messages |
| --- | --- |
| Open | Every 20 seconds |
| In the background | When iOS allows it: at the soonest every 15 minutes, sometimes only every few hours |
| Closed in the app switcher | Not until you open it again |

*Settings > Recent checks* shows when iOS let it check.

## Installing

Every change is built on GitHub as an unsigned `.ipa`, so you don't need a Mac:

1. Sign in to GitHub and open the newest successful **iPad app** run under [Actions](../../actions/workflows/ios.yml).
2. Download **VoipMsSms-unsigned** at the bottom of the page and unzip it.
3. Sign the `.ipa` with your own certificate and install it. You can change the bundle ID, and no special
   entitlements are needed.

With a Mac, open `ios/VoipMsSms.xcodeproj` in Xcode 26, choose your team under *Signing & Capabilities*, and run it.

## Setting it up

1. Open the [API settings at VoIP.ms](https://voip.ms/m/api.php) and turn on API access.
2. Set an API password there. Make it long, and different from your account password.
3. Add `0.0.0.0` to the allowed IP addresses, so the app works from any network. This allows every address, so
   the API password is then all that protects your account.
4. Make sure SMS is turned on for your numbers, under *DID Numbers > Manage DIDs*.
5. Sign in to the app with your account e-mail and the API password. Your numbers appear by themselves, with the
   messages of the last 30 days. You can choose an earlier date in the settings.

VoIP.ms limits how many texts an account can send through its API, by default to 100 a day. Its support can raise
that.

## Privacy

Messages are stored on the device, and the API password in its keychain. The app talks to voip.ms and to the
servers that hold the pictures people send you; loading those automatically can be turned off. Contacts never leave
the device. *Settings > Log* has times and errors, but no messages, names or phone numbers.

Deleting something in the app deletes it on the device only. VoIP.ms keeps its copy.

## Development

| Folder | |
| --- | --- |
| `ios/Core` | The VoIP.ms API, the database and syncing. Has no UI, and also builds on Linux |
| `ios/VoipMsSms` | The app |
| `ios/VoipMsSmsTests` | Tests of the app against a made-up server |
| Everything else | The Android app, unchanged. See its [README](README-Android.md) |

```bash
swift test --package-path ios/Core
```

Start the app with the arguments `-demo YES` to use it with made-up messages. Nothing is sent then, and your
account isn't touched. The screenshots are made this way.

## Licence

[Apache License 2.0](LICENSE), like the Android app this is based on. Parts of the interface and the background
checks are adapted from SwiftGMessages by Max Weinbach (MIT License). See [third-party code](ios/THIRD-PARTY.md).
