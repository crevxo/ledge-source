# Ledge

Ledge turns the top edge of a Mac display into a compact control panel. It is a
standalone app with its own bundle, settings, storage, and permissions.

## What ships

- System-wide media controls with artwork, seek, source filtering, volume,
  shuffle, repeat, and closed-panel now-playing activity.
- Closed-notch activities for music, microphone and camera use, and transfers
  into Downloads. Short alerts cover battery, Bluetooth, Caps Lock, track
  changes, and completed transfers.
- Glass-pill alerts below the notch or alerts inside it, selectable in settings.
- Optional volume and brightness HUD replacement.
- Hover, click, keyboard shortcut, and trackpad gestures.
- Multiple displays and a virtual cutout on displays without a hardware notch.
- A playback waveform driven by live system audio (or animated),
  output-device picker, and opt-in synced lyrics.
- Optional missing-artwork lookup and release-based update checking.

## Privacy and file access

Ledge does not move or delete your files. Local artwork lookup may request
Music or Downloads access when a track has no cover. The waveform follows
live system audio by default, so macOS asks once for system-audio capture
permission; pick Animated or Off in Media settings to skip it. Bluetooth activity
is off until enabled. HUD replacement is off by default because it needs
Accessibility access. Microphone and camera activity reads system usage
metadata, not audio or video content. macOS does not identify the camera owner
through that metadata, so Ledge labels camera use without naming an app.

## Build

```sh
swift build
./scripts/build-app.sh
```

The app bundle is written to `dist/Ledge.app`.

## Credits

The original Atoll copyright and license notice is preserved in `LICENSE`.
The media layer uses the pinned `mediaremote-adapter` dependency.
