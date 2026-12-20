# Changelog

Versions follow `major.minor.patch`: patch for fixes, minor for new features, major for big changes.

## 1.4.0

- **Sign in with Google (optional):** download private files and subfolders that your Google account can open. Click the gear at the top right, then **Account**, and enter your own Google Cloud client ID and secret. See [GOOGLE-SETUP.md](GOOGLE-SETUP.md). SwiftD asks only to view and download, never to change anything, and keeps everything in your Mac's Keychain.
- When signed in, SwiftD uses Google's Drive API, which lists every subfolder your account can open and follows shortcuts. Files are checked against Drive's MD5 checksum.
- **Can't open a link?** SwiftD now says so in a popup and offers to set up sign-in or sign in. Files inside a folder that need access are marked, with a button to sign in and retry them.
- **Settings:** the gear also opens **General**, where you can turn off the daily update check or keeping the Mac awake.

## 1.3.0

- **Recent downloads:** click the arrow in the link field to see your last 3 downloads. Choosing one fills in the link, the folder and the booster setting.
- **Continue where you left off:** after Stop, after quitting, or after a restart, SwiftD skips the files you already have and continues the rest, even from the middle of a file. For a finished download, it can fetch only what is new or changed on Drive.
- **Elapsed time:** shown beside the time left. It doesn't count pauses.
- **Stop** now keeps unfinished files, hidden in the download folder, so that you can continue. They're removed when the download finishes, when it drops off the recent list, or when you clear the list.
- "Scrolling" is now "Scanning".

## 1.2.0

- **Speed booster:** download up to 8 files at once. Drag the pointer before you start or while paused. In our tests with Google Drive, a folder of 51 tiny files took 3 seconds instead of 23, and large videos downloaded about 45% faster with 4 at once. Your results depend on your internet connection.
- **On hold:** if you lower the booster while paused, the files at the top of the list go first. The others wait on hold, then continue by themselves from where they stopped.
- **Clearer Google limits:** SwiftD now tells apart a file that Google has blocked for a while and Google asking for fewer requests. For the second, it slows down by itself and carries on. Google's reply is written to the log.
- Each file is now requested in full only once, instead of up to three times, which helps to stay under Google's limits. Verify is faster too.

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
