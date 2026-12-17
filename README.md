# Drive Downloader

A small Mac app that downloads files and whole folders from shared Google Drive links, and checks that everything arrived.

**[Download the latest version](https://github.com/HBTIntegrisys/drive-downloader/releases/latest)** (macOS 13 or later, Intel and Apple chips)

## Install

1. Download `Drive-Downloader-<version>.dmg` from the link above and open it.
2. Drag **Drive Downloader** onto **Applications**.
3. Open it from Applications.

The app isn't registered with Apple, so macOS blocks it the first time. To allow it, click **Done** on the message, go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway**. You do this once on each Mac. Only do it for a copy downloaded from this page.

## Use

1. Paste a Google Drive link.
2. Choose where to save.
3. Click **Start download**.

You can pause, resume or stop at any time. Stopping keeps the files that are finished.

| Step | What happens |
|---|---|
| Find files | Reads the folder and scrolls it to the very end |
| Check space | Adds up the sizes and checks your disk has room |
| Download | Saves the files without overwriting anything |
| Verify | Compares every file with Drive |

## Good to know

- It works with links shared as **Anyone with the link**. It never asks you to sign in.
- It only reads from Drive. It can't change, move or delete anything there.
- Google Docs, Sheets, Slides and Drawings are saved as Word, Excel, PowerPoint and PNG files.
- Files whose owner has turned off downloading can't be downloaded.
- It reads Drive's public web pages, so a change by Google can break it until the app is updated.

## Build it yourself

Needs only Apple's Command Line Tools (`xcode-select --install`).

```bash
./build.sh
```

The installer appears in `dist/`. Run the tests with `./test.sh`.

## Release a new version

Update `VERSION` and add a matching section to `CHANGELOG.md`, then push a tag such as `v1.0.1`. GitHub tests, builds and publishes it.

## License

[MIT](LICENSE). Not affiliated with or endorsed by Google. Google Drive is a trademark of Google LLC.
