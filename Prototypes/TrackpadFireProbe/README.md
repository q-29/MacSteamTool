# Trackpad Fire Probe

Standalone prototype for testing the keyboard-to-mouse-button idea:

- aim with the trackpad
- press a key to hold the left mouse button
- optionally use another key for right-click/aim
- hold or toggle firing mode

This is intentionally separate from MacSteamTool. It does not read or write game files, Wine prefixes, or macSteam configuration.

## Build

```sh
./build_app.sh
```

The app is written to `../../outputs/TrackpadFireProbe.app`.

## Run

```sh
open ../../outputs/TrackpadFireProbe.app
```

1. Grant Accessibility access when asked.
2. Enable the bridge.
3. Click the click-test area or switch to a game.
4. Hold the fire key (default `F`) or use toggle mode.

## Important

- The probe needs Accessibility permission because it uses a `CGEventTap` and posts synthetic mouse events.
- Rebuilding and re-signing the app can require granting Accessibility again.
- If macOS disables the event tap, the probe tries to re-enable it and shows a status message.
- This tests the core interaction only. It does not restrict mapping to the frontmost game yet, so disable the bridge before typing in other apps.
