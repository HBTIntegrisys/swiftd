# Changelog

Versions follow `major.minor.patch`: patch for fixes, minor for new features, major for big changes.

## 1.1.0

- **Logs:** SwiftD now keeps a log of what it does. Click **Logs** to search it, show only problems, or export it as a text or CSV file.
- **Updates:** SwiftD checks for a new version once a day and can install it for you. There's also **Check for Updates** in the SwiftD menu.
- **Automatic retry:** if a file fails, SwiftD goes on to the next one, then retries the failed file up to 2 times.
- **Retry one file:** each failed file has its own **Retry** button, also while other files are still downloading.
- If your internet connection drops, SwiftD waits for it and carries on.

Version 1.0.0 can't update itself, so install this one by hand. Later versions can be installed from inside the app.

## 1.0.0

First release.

- Download a file or a whole folder, with its subfolders, from a shared Google Drive link.
- Scrolls large folders to the very end, so nothing past the first 50 items is missed.
- Checks disk space first, then compares every file's size, and its contents when Drive provides a checksum.
- Pause, resume and stop. Dropped connections continue from where they stopped.
- Retry only the files that failed. Existing files are never overwritten.
- One app for Intel and Apple chips, macOS 13 or later.
