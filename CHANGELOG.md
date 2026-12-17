# Changelog

Versions follow `major.minor.patch`: patch for fixes, minor for new features, major for big changes.

## 1.0.0

First release.

- Download a file or a whole folder, with its subfolders, from a shared Google Drive link.
- Scrolls large folders to the very end, so nothing past the first 50 items is missed.
- Checks disk space first, then compares every file's size, and its contents when Drive provides a checksum.
- Pause, resume and stop. Dropped connections continue from where they stopped.
- Retry only the files that failed. Existing files are never overwritten.
- One app for Intel and Apple chips, macOS 13 or later.
