# Setting up Google sign-in for SwiftD

SwiftD's sign-in needs a Google Cloud project owned by whoever publishes SwiftD. You do this once. It's free.

## 1. Create the project

1. Go to [console.cloud.google.com](https://console.cloud.google.com) and sign in with the Google account that should own SwiftD's sign-in.
2. Click the project picker at the top, then **New project**. Name it `SwiftD` and click **Create**. Make sure it's selected.

## 2. Turn on the Drive API

1. Open **APIs and services → Library**.
2. Search for **Google Drive API**, open it and click **Enable**.

## 3. Describe the app

Open **Google Auth Platform** (search for it at the top if you don't see it).

1. **Branding:**
   - App name: `SwiftD`
   - User support email: your email
   - Application home page: `https://github.com/HBTIntegrisys/swiftd`
   - Privacy policy: `https://github.com/HBTIntegrisys/swiftd/blob/main/PRIVACY.md`
   - Developer contact email: your email
2. **Audience:** choose **External**.
   - **Test users:** add the Google accounts that should be able to sign in, up to 100.
   - **Publishing status:** leave it as **Testing** for the first test. Before sharing SwiftD widely, click **Publish app**. In Testing, Google ends every sign-in after 7 days, so people would have to sign in again each week. Published but not yet verified, sign-ins last, but Google still limits you to 100 users and shows a "Google hasn't verified this app" screen.
3. **Data access:** click **Add or remove scopes** and add:
   - `openid`
   - `.../auth/userinfo.email`
   - `.../auth/drive.readonly` (shown as "See and download all your Google Drive files")

## 4. Create the sign-in ID

1. Open **Clients → Create client**.
2. Application type: **Desktop app**. Name: `SwiftD for Mac`. Click **Create**.
3. Click **Download JSON**. You get a file named like `client_secret_….json`.

Keep that file. For a desktop app, Google doesn't treat this "secret" as confidential, because it is built into every copy of the app. It still stays out of the source code.

## 5. Put it into SwiftD

- **For releases:** in GitHub, open the repository's **Settings → Secrets and variables → Actions** and add two secrets, `GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET`, with the values from the file.
- **For a local build:** save the file as `Packaging/google-oauth.json` and run `./build.sh`.

## Going beyond 100 users

Reading Drive files is a "restricted" permission. To remove the 100-user limit and the warning screen, Google must verify the app, which includes a yearly security assessment by an approved company. See [Restricted scope verification](https://support.google.com/cloud/answer/13464325).
