# Setting up Google sign-in for SwiftD

Signing in is optional. Without it, SwiftD downloads anything shared as "Anyone with the link". With it, SwiftD can also download private files and subfolders that your Google account can open.

SwiftD doesn't come with a Google client of its own. You use your own, from a Google Cloud project in your Google account. That keeps your sign-in independent of anyone else: no shared limits and no one else's project in between. It's free and takes about 10 minutes, once.

## 1. Create a project and turn on the Drive API

1. Go to [console.cloud.google.com](https://console.cloud.google.com) and sign in.
2. Click the project picker at the top, then **New project**. Name it `SwiftD` and click **Create**. Make sure it's selected.
3. Open **APIs and services → Library**, search for **Google Drive API**, open it and click **Enable**.

## 2. Set up the sign-in screen

Open **Google Auth Platform** (search for it at the top if you don't see it).

1. **Branding:** app name `SwiftD`, and your email for support and developer contact.
2. **Audience:**
   - **If you use Google Workspace** (a work or school account), choose **Internal**. Sign-in then lasts and shows no warning.
   - **Otherwise** choose **External**, add your own Google account under **Test users**, then click **Publish app**. If you leave it in Testing, Google ends your sign-in every 7 days.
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
