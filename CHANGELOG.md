# Changelog

## 2.2.0

- Add mobile camera video capture with a 10-second maximum duration.
- Keep camera capture limited to Android and iOS; desktop attachment workflows remain unchanged.


## 2.1.0

- Improve Windows desktop window border and system accent-color synchronization.
- Refine Windows desktop chat panel and message bubble colors for better visual consistency and readability.
- Fix image preview dismissal across platforms by using the root Navigator dialog route.
- Consolidate attachment sending into one entry with single-file selection for images, videos, and files.
- Improve received-file handling with streamed downloads, system-app opening where supported, and a platform save-as fallback.
- Preserve the existing Linux, macOS, Android, and iOS platform-specific UI behavior outside the shared image-preview dismissal fix.

