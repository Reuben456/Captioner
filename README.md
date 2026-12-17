# Captioner

Live captions for everything your Mac plays, in a floating window that stays on top of any app, even full-screen video.

- Captures system audio with a Core Audio process tap, no virtual audio driver needed
- On-device transcription with Apple's SpeechAnalyzer; audio never leaves the Mac
- Borderless caption panel: drag to move, resize from the corner, optional click-through
- Menu bar app with a global `⌥⇧C` shortcut; follows headphone and AirPods switches

**Built with:** Swift · AppKit / SwiftUI · Core Audio · Speech

## Build

```
./build.sh
```

Builds `Captioner.app` in the parent folder. Needs macOS 26 and the Xcode Command Line Tools. macOS asks once for System Audio Recording permission.
