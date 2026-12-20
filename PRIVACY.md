# SwiftD privacy policy

Last updated: 20 December 2026

SwiftD is a Mac app that downloads files and folders from Google Drive links that you give it. This policy explains what it does with your information.

## What SwiftD accesses

- **Without signing in:** only files and folders shared as "Anyone with the link".
- **If you sign in with Google:** you use your own Google Cloud client, so the permission is between your Google account and your own Google project; the developers of SwiftD have no part in it. SwiftD asks for permission to **view and download** your Google Drive files (`drive.readonly`) and to see your email address. It uses this only to list and download the files and folders whose links you give it, and to show which account is signed in. It can't change, move, share or delete anything in your Drive.

## Where your information goes

- Files are downloaded straight from Google to the folder you choose on your Mac.
- Your client ID, client secret and sign-in are kept in your Mac's Keychain. Recent downloads and logs stay in `~/Library/Application Support/SwiftD` on your Mac.
- SwiftD has no servers. It sends nothing about you, your files or your use of the app to the developers or to anyone else. The only other place it contacts is GitHub, to check for new versions of SwiftD.

## Google user data

SwiftD's use of information received from Google APIs follows the [Google API Services User Data Policy](https://developers.google.com/terms/api-services-user-data-policy), including the Limited Use requirements. Data from Google is used only to provide SwiftD's download features to you. It isn't transferred, sold, used for advertising, or read by people.

## Removing access

- In SwiftD, open the gear menu, choose **Account**, then **Sign out** or **Remove client**. This removes them from your Mac and tells Google to end SwiftD's access.
- You can also remove SwiftD at [myaccount.google.com/permissions](https://myaccount.google.com/permissions).
- To remove everything else, choose **Clear recent downloads** in the link field's menu, and delete `~/Library/Application Support/SwiftD`.

## Contact

Questions: open an issue at [github.com/HBTIntegrisys/swiftd/issues](https://github.com/HBTIntegrisys/swiftd/issues).
