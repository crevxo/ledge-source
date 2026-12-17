# Ledge

Ledge turns the top edge of a Mac display into a compact control panel.

## What ships

- System-wide media controls with artwork, seek, source filtering, volume,
  shuffle, repeat, and closed-panel now-playing activity.
- Closed-notch activities for music and transfers
  into Downloads. Short alerts cover battery, Bluetooth, Caps Lock, track
  changes, and completed transfers.
- Glass-pill alerts below the notch or alerts inside it, selectable in settings.
- Optional volume and brightness HUD replacement.
- Hover, click, keyboard shortcut, and trackpad gestures.
- Multiple displays and a virtual cutout on displays without a hardware notch.
- A playback waveform driven by live system audio (or animated),
  output-device picker, and opt-in synced lyrics. On macOS 15 or later, enable Synced lyrics in Media settings to choose side-by-side or translation-only lyrics and a target language. Ledge searches LRCLIB for a timed translation first and falls back to installed Apple language packs.
- Optional missing-artwork lookup and release-based update checking.

## Saved lyrics

Ledge keeps up to 512 song results on this Mac, including translations.
It checks songs without synced lyrics again after a day. In Settings → Media,
choose **Clear Lyrics Cache…** to remove those saved results. Lyrics already
on screen stay visible. Replaying a song will require an internet connection
to fetch its lyrics again. Music files, artwork, and preferences are unaffected.

## Getting started

Play a song, then hover over the notch or press ⌥⌘N. Right-click the notch for
Settings. Quick Start is also available from Ledge’s menu bar icon.

The second page of Quick Start lets you enable the live waveform, grant
Accessibility, or choose Music and Downloads individually for local artwork.
If a local Spotify track has no cover and Spotlight cannot find it, Ledge may ask
for Downloads access. Granting access retries the current track immediately.
Play audio while setting up the live waveform so Ledge can verify the signal.
Skip for Now leaves any choices you already made in place.

On new installs, the waveform is animated. Song changes, Caps Lock alerts,
and handling AirDrop requests and calls are opt-in under Live Activities.
Music in the notch works independently of song-change alerts.

## Privacy and file access

Live audio uses macOS audio capture. Local artwork lookup may request Music
or Downloads access. Optional synced lyrics use LRCLIB and optional online
artwork lookup uses MusicBrainz and the Cover Art Archive.

Bluetooth alerts, HUD replacement and Smart Reveal are off by default.
HUD replacement and call or AirDrop request handling require Accessibility.
Smart Reveal checks for overlapping menu items using Accessibility on macOS 27.
If Ledge cannot confirm an overlap, the wings stay visible. Hold Option over
a wing in Smart Reveal or Hold Option mode to reveal it manually.

## Build

```sh
swift build
./scripts/build-app.sh
```

The app bundle is written to `dist/Ledge.app`.

## Credits

The original Atoll copyright and license notice is preserved in `LICENSE`.
The media layer uses the pinned `mediaremote-adapter` dependency.
