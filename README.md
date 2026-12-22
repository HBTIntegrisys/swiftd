# SwiftD

A small Mac app that downloads files and whole folders from shared Google Drive links, and checks that everything arrived.

**[Download the latest version](https://github.com/HBTIntegrisys/swiftd/releases/latest)** (macOS 13 or later, Intel and Apple chips)

## Install

1. Download `SwiftD-<version>.dmg` from the link above and open it.
2. Drag **SwiftD** onto **Applications**.
3. Open **SwiftD** from Applications. The first time, macOS blocks it; the next section shows how to allow it.

### Why macOS asks for verification

The first time you open SwiftD, macOS says it **could not verify** that the app is free of malware. It says this about any app whose developer hasn't registered it with Apple, and SwiftD isn't registered. It doesn't mean that something harmful was found.

Only continue if you downloaded SwiftD from this page.

**macOS 15 or later**

1. On the message, click **Done**. Don't click **Move to Trash**.
2. Open **System Settings → Privacy & Security** and scroll down to **Security**.
3. Next to the message that SwiftD was blocked, click **Open Anyway**. If it isn't there, try to open SwiftD again first.
4. Click **Open Anyway** again, then enter your Mac password or use Touch ID.

**macOS 13 or 14**

1. In Applications, hold **Control** and click **SwiftD**, then choose **Open**.
2. Click **Open** on the message.

You do this once on each Mac. On a work Mac, your administrator may have turned this option off.

### Other questions macOS may ask

When you save to Documents, Desktop, Downloads or an external disk, macOS may ask whether SwiftD can access that folder. Click **Allow**, or SwiftD can't save your files there.

### Check your download (optional)

To confirm the installer is the one published here, run this in Terminal and compare the result with `SHA256SUMS.txt` on the release page:

```bash
shasum -a 256 ~/Downloads/SwiftD-*.dmg
```

## Use

1. Paste a Google Drive link.
2. Choose where to save.
3. Click **Start download**.

You can pause, resume or stop at any time. Stopping keeps what you have, so you can continue later.

| Step | What happens |
|---|---|
| Find files | Scans the folder to the very end |
| Check space | Adds up the sizes and checks your disk has room |
| Download | Saves the files without overwriting anything |
| Verify | Compares every file with Drive |

### Sign in with Google (optional)

Without signing in, SwiftD downloads anything shared as **Anyone with the link**. To also download private files and subfolders that your Google account can open, sign in with your own Google Cloud client:

1. Create a free Desktop app client in your Google account. [GOOGLE-SETUP.md](GOOGLE-SETUP.md) has the steps, including three that Google's own guide leaves out: turning on the Drive API, adding the `drive.readonly` permission, and publishing your app so that sign-in doesn't end every 7 days.
   - **Use a new Google Cloud project just for SwiftD.** A project shared with another app shows that app's name and can block you.
   - **Add yourself as a test user,** or choose **Internal** if you have a Google Workspace account. Otherwise Google shows "Access blocked". See [Troubleshooting](GOOGLE-SETUP.md#troubleshooting).
2. In SwiftD, click the gear at the top right, choose **Account**, paste the client ID and secret, and click **Save**.
3. Click **Sign in with Google** and finish in your browser.

SwiftD can only view and download. It can't change, move, share or delete anything. The client and your sign-in stay in your Mac's Keychain; after an update, macOS may ask once to let SwiftD use them. See [PRIVACY.md](PRIVACY.md).

### Continue a download

Click the arrow in the link field to see your last 3 downloads, then choose one. Pasting a link you used before works too.

| Download | What SwiftD offers |
|---|---|
| Unfinished | **Continue** downloads only what is left, or **Start over** in a new folder |
| Finished | **Check for new files** downloads only what is new or changed on Drive |
| Files moved or deleted | **Download again** |

SwiftD never deletes or overwrites your finished files. If one has changed, the new copy is saved beside it.

To continue later, SwiftD keeps the full Drive links of these downloads in `~/Library/Application Support/SwiftD/Recent.json`, which only your Mac account can read, and hidden unfinished files in the download folder. **Clear recent downloads** removes both.

### Speed booster

Drag the pointer to choose how many files download together, from 1 to 8. You can change it before you start or while the download is paused. Start with 4; more helps most in folders with many small files. A single large file won't download faster.

If you lower it while paused, the files at the top of the list go first. The others show **On hold** and continue by themselves.

### If Google limits a download

- **Google's limit for this file:** Google blocks a shared file for a while, often up to 24 hours, after it has been downloaded a lot by anyone with the link. Try again later, or ask the owner for a fresh copy.
- **Google is busy:** too many requests in a short time. SwiftD waits, slows down and carries on by itself.

### If a file fails

SwiftD goes on to the next file, then retries the failed one up to 2 times. If it still fails, click **Retry** beside that file, or **Retry** at the top for all of them.

### Logs

Click **Logs** to see what SwiftD has done. You can search, show only problems, and export to a text or CSV file. Logs are kept for 14 days in `~/Library/Application Support/SwiftD/Logs` and stay on your Mac. They shorten Drive links but do include file and folder names, so check them before sharing.

### Updates

SwiftD checks GitHub for a new version once a day and offers to install it. You can also choose **SwiftD → Check for Updates**. Nothing about you or your downloads is sent. After an update, macOS may ask again for access to your folders. Version 1.0.0 doesn't have this, so install a newer version by hand once.

## Good to know

- It works with links shared as **Anyone with the link**, or with anything your Google account can open if you sign in.
- It only reads from Drive. It can't change, move, share or delete anything there.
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
