# Lunette

Lunette turns the top edge of a Mac display into a compact control panel. It is a
standalone app with its own bundle, settings, storage, and permissions.

## What ships

- System-wide media controls with artwork, seek, source filtering, volume,
  shuffle, repeat, and closed-panel now-playing activity.
- A day calendar with calendar selection, day navigation, event filters, and
  links back to Calendar.
- A persistent file shelf with multi-file drops, stacking, Quick Look,
  selection, copy, paste, drag-out, and AirDrop for files, links, and text.
- Camera mirror with camera selection and horizontal flip.
- macOS Shortcuts launcher.
- Notes, countdown timer, stopwatch, and to-dos with favorites and archiving.
- Battery, charging, Bluetooth, calendar, timer, media, and to-do activities
  while the panel is closed.
- Optional volume and brightness HUD replacement.
- Hover, click, keyboard shortcut, and trackpad gestures.
- Multiple displays and a virtual cutout on displays without a hardware notch.
- A responsive playback waveform, optional live system-audio levels,
  output-device picker, and opt-in synced lyrics.
- Local clipboard history with search, pins, a sensitive-data guard, and a hard cap.
- Apple Reminders, Keep Awake, and a global command palette (`⌃⌥K`).
- Opt-in weather, event-driven screenshot/download shelf intake, and a read-only
  lock-screen companion.
- An optional system-stat pane. It is off by default and samples only while visible.

## File safety

A normal shelf drop copies the file into
`~/Library/Application Support/Lunette/ShelfStorage`. The original stays where it
is. Holding Option requests a move: Lunette verifies the private copy first, then
removes the source. If that removal fails, the shelf reports that it copied the
file and kept the original.

Removing a shelf item deletes only Lunette's private shelf copy. Calendar,
camera, reminders, location, and system-audio permissions are requested only
when their corresponding features are used. Bluetooth and folder monitoring stay
off until enabled. HUD replacement is off by default because it needs
Accessibility access.

## Build

```sh
swift build
./scripts/build-app.sh
```

The app bundle is written to `dist/Lunette.app`.

## Credits

Lunette began from the MIT-licensed Atoll clean-room implementation. The original
copyright and license are preserved in `LICENSE`. The media layer uses the
MIT-licensed `mediaremote-adapter` package. The lock screen uses the
MIT-licensed [SkyLightWindow](https://github.com/Lakr233/SkyLightWindow), which
is the only way to render there — macOS marks an ordinary window occluded the
moment the session locks, whatever window level it is given.
