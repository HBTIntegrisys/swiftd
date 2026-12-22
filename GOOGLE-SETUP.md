# Setting up Google sign-in for SwiftD

Signing in is optional. Without it, SwiftD downloads anything shared as "Anyone with the link". With it, SwiftD can also download private files and subfolders that your Google account can open.

SwiftD doesn't come with a Google client of its own. You use your own, from a Google Cloud project in your Google account. That keeps your sign-in independent of anyone else: no shared limits and no one else's project in between. It's free and takes about 10 minutes, once.

> **Use a new project just for SwiftD.** Don't add SwiftD's client to a project that already has another app, such as one Google made for you automatically (named like `gen-lang-client-…`). The sign-in screen's app name, test users and Testing or Published setting belong to the whole project, so Google would show the other app's name and its settings would block you. See [Troubleshooting](#troubleshooting).

## 1. Create a project and turn on the Drive API

1. Go to [console.cloud.google.com](https://console.cloud.google.com) and sign in.
2. Click the project picker at the top, then **New project**. Name it `SwiftD` and click **Create**. Make sure it's selected, so that the next steps change this project and not another one. If Google won't let you create a project on a work account, ask your Google Workspace admin to allow it.
3. Open **APIs and services → Library**, search for **Google Drive API**, open it and click **Enable**.

## 2. Set up the sign-in screen

Open **Google Auth Platform** (search for it at the top if you don't see it).

1. **Branding:** app name `SwiftD`, and your email for support and developer contact.
2. **Audience:**
   - **If you use Google Workspace** (a work or school account), choose **Internal** (recommended). Anyone in your organization can then sign in without being added as a test user, there's no warning screen, and sign-in doesn't end after 7 days.
   - **Otherwise** choose **External**, and **add your own Google account under Test users**. If you skip this, Google blocks you with "Access blocked". Then click **Publish app**; if you leave it in Testing, Google ends your sign-in every 7 days.
3. **Data access:** click **Add or remove scopes** and add `openid`, `.../auth/userinfo.email` and `.../auth/drive.readonly` ("See and download all your Google Drive files").

## 3. Create the client

1. Open **Clients → Create client**.
2. Application type: **Desktop app**. Name: `SwiftD`. Click **Create**.
3. Copy the **Client ID** and **Client secret**. Google's own guide to this step: [Create a Desktop app client](https://developers.google.com/workspace/guides/create-credentials#desktop-app).

## 4. Add it to SwiftD

1. In SwiftD, click the gear at the top right, then **Account**.
2. Paste the client ID and secret, then click **Save**.
3. Click **Sign in with Google** and finish in your browser.

Because the app is yours and unpublished, Google shows "Google hasn't verified this app". That's expected: click **Continue**. Leave **See and download all your Google Drive files** ticked.

SwiftD keeps the client and your sign-in in your Mac's Keychain. To remove them, choose **Remove client** in **Account**.

## Troubleshooting

### "Access blocked: … has not completed the Google verification process" (Error 403: access_denied)

The project's sign-in screen is set to **External** and **Testing**, and the account you're signing in with isn't on its test user list.

- **Quick fix:** in Google Cloud, select the project, open **Google Auth Platform → Audience**, click **Add users** under **Test users**, add your account and save. Then click **Sign in with Google** in SwiftD again. In Testing, sign-in ends after 7 days.
- **Better fix, for Google Workspace accounts:** create a separate `SwiftD` project with **Internal** audience, as described above, and enter its new client in SwiftD (**Account → Change client**).

Don't switch a project used by another app to Internal: anyone outside your organization using that app would be blocked.

### Google's page shows another app's name instead of SwiftD

The client is in a project that belongs to another app, and the name comes from that project's **Branding**. Create a separate project for SwiftD and use its client. Changing the shared project's branding would rename the other app too.

### "Google hasn't verified this app"

Expected for your own unpublished app. Click **Continue**, and leave **See and download all your Google Drive files** ticked. Choosing **Internal** for a Workspace account avoids this screen.

### Sign-in ends after a week

The project is still in **Testing**. In **Google Auth Platform → Audience**, click **Publish app**, or use **Internal** if you have a Workspace account. Then sign in again in SwiftD.

### SwiftD says it needs permission to view your Drive files

The **See and download all your Google Drive files** box was unticked on Google's page. Sign in again and leave it ticked. If the box doesn't appear at all, add `.../auth/drive.readonly` under **Google Auth Platform → Data access**.
