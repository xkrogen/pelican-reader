# Optional setup

The simulator can save public pages without any of these steps.

## Signing for a device

1. In Xcode, choose your development team for both **PelicanReader** and **PelicanShare**. Use unique bundle identifiers for your builds, such as `com.example.Reader` and `com.example.Reader.Share`.
2. Set the project’s `PELICAN_BUNDLE_ID`. The Share identifier and `APP_GROUP_IDENTIFIER` derive from it. Register the same App Group for both targets. The entitlements and Info plists read that setting. Keep the same team and identifiers across updates to preserve access to the library and shared inbox.
3. To keep the team local, put `DEVELOPMENT_TEAM = YOUR_TEAM_ID` in the ignored file `Config/Local.xcconfig`. Choose a paired iPhone as the destination and run the app. Verify that sharing a public URL from Safari creates a library entry.

Signing can expire. Export your library before experimenting with reinstalls. The [optional Mac renewal scripts](renewal.md) are specific to the original identifiers and require separate enrollment.

## Gmail newsletters

1. In [Google Cloud](https://console.cloud.google.com/), enable the Gmail API for your project. Configure the consent screen and authorize the account you plan to test. Create an [iOS OAuth client](https://developers.google.com/identity/sign-in/ios/start-integrating) for the app’s exact bundle identifier.
2. Create or edit `Config/Local.xcconfig`. For an ID of `123-example.apps.googleusercontent.com`, add the following line and preserve existing signing settings.

   ```xcconfig
   PELICAN_GMAIL_CLIENT_ID_STEM = 123-example
   ```

3. Rebuild the app. In **Settings → Subscriptions → newsletters**, save the exact label name, choose **Connect Gmail** and grant read access. A dedicated label with one recent newsletter makes a useful first test.
4. Open the imported message, refresh to check for duplicates, then disconnect and reopen the downloaded copy.

For two iOS bundle IDs, use a separate client per ID in the same Google project. Google's [audience settings](https://support.google.com/cloud/answer/15549945) distinguish Personal (creator only), External Testing (seven-day Gmail grants) and External Production (no test-user allowlist). A [limited-audience app](https://support.google.com/cloud/answer/13464323) can show an unverified app warning. Production status is separate from OAuth verification. Use your own project for forks. See [second phone enrollment](renewal.md#optional-second-phone).

The Google permission covers reading the mailbox. Pelican checks each subscribed label on the connected account for messages from the last seven days. Use **Add subscription** to add another label or a direct RSS, Atom or JSON Feed URL. Choose **Fetch history** on a subscription to import a custom number of days or all available history once. Changing the label or aging out of the window leaves existing entries in the library. Fetching an older entry again needs the original account and message. Keep OAuth configuration, credentials, backups and email exports out of Git.
