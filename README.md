# Sonohop for macOS

A SwiftUI menu bar app that watches only the explicitly selected Safari tab and coordinates music with video playback. Choose the tab under **Safari tab to monitor**; videos in other Safari tabs do not affect music. Profile changes are always manual: choose Study, Gaming, or Work from the menu bar.

## Behavior

- When a video in Safari's selected tab is playing, the helper pauses the selected music app.
- Other Safari tabs are ignored. The selected tab stays monitored when its URL changes; use **Reload tabs** after opening or closing tabs.
- When that video is paused, the helper resumes the current song at its paused position. After navigation to a different URL, it waits until the new video has played before treating a paused player as a user pause. It starts the selected playlist when monitoring first sees an already-paused video or the selected profile changes.
- Pages without a ready video and unavailable Safari state do not change music.
- Safari identifies tabs by their current window and position in its scripting interface. If tabs are rearranged, use **Reload tabs** and reselect the target if needed.
- Pause in the menu suspends automation until Resume is selected.
- Each profile stores one Spotify or Apple Music playlist choice locally.
- Profile choices and playlist selections are saved locally and restored when the app opens; the settings section follows the active profile and shows its saved playlist.

Use the **Playlist settings** section in the menu bar window to choose a profile and music app. Spotify accepts a playlist URL/URI. Apple Music loads the playlists in your Music library and displays them alphabetically for selection; use **Reload** if the library changes while the app is open.

## macOS permissions

Enable **Safari → Settings → Advanced → Show features for web developers**, then enable **Develop → Allow JavaScript from Apple Events**. On first use, allow the app to control Safari, Spotify, and Music in the macOS Automation permission prompt. The app does not change these settings or install a login item.

The app requires macOS 13 or later. Its Swift source is `SonohopApp.swift`; the media detector, rule engine, and action executor are separate types in that source file for a simple 1.0 distribution. They can be moved into separate source files when the project gains an Xcode project or Swift package.

## Build from source

Install Xcode Command Line Tools, then run:

```sh
./build-app.sh
```

The script builds a universal app for Apple silicon and Intel Macs, signs it locally with an ad hoc signature, and creates `Sonohop.app` in this directory. The generated app bundle and legacy launch scripts are excluded from the GitHub source repository; the Swift source, build script, plist, and this README are the project files. The bundle identifier stays `local.yusuf.UdemyMusicHelper` so existing saved profiles and playlist settings are retained.
