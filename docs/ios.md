# The iPhone app

`ios/` holds a native Swift port of the Android app. It uses the same catalogues, packages, and
[synchronization rules](sync-correction.md), and has the same screens in English and German. It
needs iOS 17 or later and has no third-party dependencies.

**It has not been tested on an iPhone yet.** The biggest open question comes
[first in the checklist below](#1-bluetooth-and-the-microphone).

## Structure

| Folder | Contents |
| --- | --- |
| `ios/InKinoCore/` | Swift package without any user interface: fingerprint, matcher, film clock, subtitles, catalogue, and downloads |
| `ios/InKino/Playback/` | The film session (`PlaybackSession`), microphone, AD player, and audio routes |
| `ios/InKino/Screens/`, `Theme/` | SwiftUI screens and the shared look |
| `ios/InKinoTests/` | Film session tests with a pretend phone |
| `ios/InKinoUITests/` | Walks through the app in the simulator, watches a generated film, and runs Apple's accessibility audit |

`InKinoCore` parses catalogues behind the `CatalogFormat` protocol and stores each film with a
list of tracks under `<publisher>/<version ID>`, so that a later package format can be added
without moving existing downloads. The publisher is `unknown` for `in-kino.catalog.v1`.

The texts in `Localizable.xcstrings` use the same keys as the Android app's `strings.xml`.

## Build and test

Open `ios/InKino.xcodeproj` in Xcode 26 or later, or:

```sh
swift test --package-path ios/InKinoCore      # the core, on the Mac
xcodebuild test -project ios/InKino.xcodeproj -scheme InKino \
  -destination 'platform=iOS Simulator,name=iPhone 17'
xcrun swift-format format --in-place --recursive ios
```

The simulator can show every screen but can't play a film through real headphones.

To install on an iPhone, connect it to the Mac and create `ios/Config/Local.xcconfig` with your
Apple developer team:

```
DEVELOPMENT_TEAM = ABCDE12345
```

A free Apple account works too. It may need its own `PRODUCT_BUNDLE_IDENTIFIER` in the same file,
and the app stops opening after 7 days until you install it again. Plain HTTP servers only work in
debug builds, as on Android.

### Without a Mac

Every CI run of the **iPhone app** workflow builds the app as `in-kino-iphone-unsigned`. iPhones
only open signed apps, so it has to be signed while installing:

- With a free Apple account, a third-party tool such as [Sideloadly](https://sideloadly.io) can
  sign and install the file from a Windows PC over USB. The tool asks for an Apple account, so use
  a separate one. The app stops opening after 7 days until it is installed again.
- With the paid Apple Developer Program, CI could send builds to testers through TestFlight. This
  isn't set up yet.

## How playback works on an iPhone

- The audio session is `playAndRecord` with only `allowBluetoothA2DP`, Bluetooth's music mode.
  Allowing the hands-free mode as well would let iOS switch the headphones to telephone quality
  and listen through their microphone, which filters out the room sound the app needs.
- `defaultToSpeaker` is not set. Without headphones, anything that slipped through would play on
  the quiet earpiece, not the loudspeaker.
- AD only becomes audible once iOS reports headphones, Bluetooth, USB audio, or a hearing device as
  the only output. It is muted as soon as iOS reports another output. iOS can't tell Bluetooth
  headphones from Bluetooth speakers either, so the player shows the device's name.
- With the screen off, the app keeps running as background audio (`UIBackgroundModes`). The
  session belongs to the app, not to the player screen, and ends when the player is left.
- Phone calls stop the microphone and AD. The film clock keeps running and AD continues at the
  current film position afterwards. If iOS doesn't allow that in the background, it happens when
  the app is opened again.
- Instead of a notification, the lock screen shows the film. Play and pause there, and on the
  headphones, switch AD on and off.

## Checklist for a real iPhone

Record the iPhone model, iOS version, and headphones for each run. Debug builds show the
microphone, output, and matches in the player under **Show advanced controls**.

### 1. Bluetooth and the microphone

This decides whether the approach works, so test it first, on several iPhones and headphones.
Developers have reported different results
([works](https://developer.apple.com/forums/thread/741513),
[wrong microphone](https://developer.apple.com/forums/thread/784318),
[plays on the speaker](https://developer.apple.com/forums/thread/745993)).

1. Connect Bluetooth headphones, open the demo film, and play it on another device.
2. The advanced controls show `MicrophoneBuiltIn` as the microphone and `BluetoothA2DPOutput` as
   the output.
3. Put the phone near the film's loudspeaker and the headphones far away. The microphone level
   follows the film, and the film is recognized. This is the real proof: iOS has been reported to
   name the built-in microphone while recording from the headphones.
4. AD plays in full quality, not like a telephone call.
5. Repeat with wired headphones, USB-C headphones, and hearing aids.

### 2. Everything else

1. Disconnect the headphones, or take the earbuds out, during AD. Nothing is heard from the phone.
2. Turn the screen off for ten minutes. AD continues and stays in sync.
3. Take a phone call and use Siri during a film. AD continues at the right place afterwards.
4. Switch between two pairs of headphones during a film.
5. The phone vibrates when the film is recognized, also with the screen off.
6. Small speed corrections can't be heard in speech.
7. With VoiceOver: every screen, AD and VoiceOver at the same time, and where VoiceOver's voice
   comes from without headphones, because it may move to the earpiece.
8. Fullscreen subtitles turn to landscape, also with the rotation lock on.

The [general checklist](device-testing.md) applies as well, apart from its Android-only parts.
