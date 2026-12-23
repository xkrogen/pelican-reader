# Automatic renewal for one or two iPhones

These experimental scripts assume the repository’s default bundle and group identifiers. Forks that change them must also update the corresponding constants and tests in `Scripts/`. Back up the library before trying automatic installation.

Each enrolled phone has its own Mac LaunchAgent. The primary checks every 15 minutes and the optional secondary every 14 minutes to stagger signing attempts. Both check on login. Automatic renewal requires at least 24 hours since the last successful installation on that phone and six days or less remaining on the earlier of its app and Share extension profiles. Until then the job reads only local state. Failed attempts can retry on the next check. Explicit deployments and forced renewals bypass the wait. [Apple gives Personal Team profiles seven days](https://developer.apple.com/help/account/basics/about-your-developer-account/). A week between successful connections leaves no margin.

The Mac must be awake with your user logged in, Xcode signed in, signing keys accessible, Apple reachable and the paired phone reachable by Xcode. Use a connection that Xcode recognizes. Remote access and unattended renewal with the Mac locked are unverified. The job never launches Pelican, deletes the app, or asks for Apple credentials. If iOS reports a running Reader or Share process without requiring a passcode, the job defers installation. A suspended app may also trigger this check. Lock the phone or close Pelican if that happens repeatedly.

## Check the installed version

Scroll to **Pelican Reader** at the bottom of Settings. Version includes the short Git revision. Published is the commit timestamp, which stays the same when that revision is renewed. Built is the time Xcode packaged the app, which can precede installation. Dates use the phone’s local time.

Signing expires and Time remaining use the earlier expiry of the app and Share extension profiles. Rebuilding may reuse a profile. If either embedded profile is missing or unreadable, the app shows no countdown. Simulators have no signing deadline.

The app target runs `Config/BuildInfo.sh` on each build. Git expands `Config/Revision.txt` in commit archives through `.gitattributes`, so the renewal source retains its identity without a checkout. A source copy without Git metadata or an archive stamp shows an unavailable publication date.

## Status and controls

```sh
state="$HOME/Library/Application Support/PelicanRenewal"
label=io.github.xkrogen.PelicanReader.renew
domain="gui/$(id -u)"
plist="$HOME/Library/LaunchAgents/$label.plist"
/usr/bin/python3 -B "$state/pelican_renew.py" --status
launchctl print "$domain/$label"
```

The status shows the latest attempt and earliest recorded installed expiry in local time. It does not query the phone. Within 48 hours of expiry, failed checks attempt a local macOS notification at most daily. Notification delivery depends on macOS permissions. Check the private `agent-error.log` for launch errors and `signing-build.log` for Xcode failures. Keep these files private.

- Retry when due with `launchctl kickstart "$domain/$label"`. To deliberately refresh early, run `/usr/bin/python3 -B "$state/pelican_renew.py" --force`. The latter can install a build. Both use the same lock and safety checks.
- Pause between runs with `launchctl bootout "$domain/$label"`. Move the plist outside LaunchAgents to keep it paused across logins. Restore the plist and run `launchctl bootstrap "$domain" "$plist"` to resume.
- If provisioning expires, reconnect and retry. Keep the app installed. Deleting it risks losing the local library. Export the library regularly from Settings.

## Enrollment and version changes

The job uses a snapshot of a specific commit and its local signing configuration. Editing or pulling the working tree does not change what gets installed. After a new manual install, renewal pauses on an unexpected installation path. This also handles ambiguous install timeouts conservatively. Check the installation before enrolling again.

1. For replacement, stop the previous job between runs. Move the old plist and private state directory out of their original locations into a private backup. Resolve any `signing-profile-backup` recovery first.
2. From a clean commit, build the Debug app for the paired device using automatic signing and the [local configuration](setup.md#signing-for-a-device). Install that exact app in place. Save the successful install receipt to a new private file via `xcrun devicectl device install app --device "$udid" "$app" --json-output "$receipt"`. The receipt identifies the installed location. The operator is responsible for matching it to the build and commit.
3. In the repository run `/usr/bin/python3 -B Scripts/setup_renewal.py "$app" "$receipt"`. This verifies the phone, receipt, and signed bundles, exports the app sources, resolves locked packages and prepares the job. Run `launchctl bootstrap "$domain" "$plist"` and check status. For script-only updates, pause the job, copy the two reviewed `Scripts/pelican_*.py` files to the state directory and resume.

## Optional second phone

The original enrollment, config, state and LaunchAgent work independently. Leave them in place. The second uses its own Apple Personal Team, bundle identifiers, App Group, build directory, pinned commit, keychain authorization in the app, receipts and warning history. No data is synced between the devices. The agents use separate locks. The second takes the primary lock only during signing to protect Xcode’s shared provisioning cache. A busy signer defers the competing operation. The staggered intervals prevent lockstep retries.

1. Pair the other iPhone in Xcode, enable Developer Mode, and sign in to its owner's Apple Account under Xcode Settings → Apple Accounts. Check the Personal Team ID. Use the physical device identifier from `xcrun devicectl list devices`. Xcode and Apple must be reachable. A USB data cable works if Wi-Fi isolates clients.
2. Configure a separate Google iOS OAuth client for `io.github.xkrogen.PelicanReader.Secondary`. In the ignored file `.private/secondary/Local.xcconfig`, set only `PELICAN_GMAIL_CLIENT_ID_STEM` as in [setup](setup.md). Leave `Config/Local.xcconfig` for the primary. The build derives the second Share identifier by appending `.Share` and the group by prepending `group.`.
3. From a clean checkout run the command below after setting the two shell variables. It rejects reuse of the first phone or team and refuses to adopt an existing install. Xcode may ask for the new account's approval. The script exports HEAD, resolves dependencies, registers the device, builds and checks both signed targets and the Google callback, installs in place and starts the second job. No second job runs until enrollment.

```sh
/usr/bin/python3 -B Scripts/deploy_phone.py --secondary --device "$device" --team "$team"
```

Open the app, connect Gmail with the intended account, share a link from Safari and check offline reading. Check both signing deadlines. Verify each phone renews when due with the other disconnected.

Use the same status and pause instructions above with `state="$HOME/Library/Application Support/PelicanRenewal-secondary"` and `label=io.github.xkrogen.PelicanReader.Secondary.renew`. The repository helper also accepts `--secondary --status`. If bootstrap fails after installation, check the receipt and installed app before manually bootstrapping the saved plist. Avoid reinstalling over an ambiguous receipt.

### Deploy a new revision

For these Gmail-enabled enrollments the following commands update one phone at a time. Choose only the enrollment you intend to update. Each builds the current clean commit, verifies the current phone and profiles and pins the installed commit. The automatic agents only renew the pinned build. Keep each client ID stable across releases. A change of client or an upgrade from a version without an OAuth client binding requires a fresh Google sign-in. Messages already stored remain local.

```sh
/usr/bin/python3 -B Scripts/deploy_phone.py
/usr/bin/python3 -B Scripts/deploy_phone.py --secondary
```

A release update saves the preceding source, local configuration and receipt under `before-deploy-*` inside that enrollment. To return to a previous version, use the saved revision and its matching private configuration to build and deploy again against the current receipt. Do not restore an old installation URL. If stopped during an install, compare the device path, receipt and source revision before retrying. Keep all state and logs private. Never remove the app as a recovery step.

## Signing and recovery

An ordinary rebuild can reuse the old expiration. Following [Apple’s automatic signing guidance](https://developer.apple.com/help/account/provisioning-profiles/edit-download-or-delete-profiles/), the job temporarily moves only matching profiles for the enrolled team, device and bundle IDs from Xcode’s local cache. It uses Xcode’s signed-in account and automatic provisioning. Avoid concurrent Pelican signing builds. Backup and cache must share a volume. Failed builds restore cached files. After interruption, the next signing attempt recovers from `signing-profile-backup`. A conflict preserves both files for inspection. The last successful rotation keeps one generation in `signing-profile-previous`.

Both embedded profiles must advance, cover this phone, include the shared App Group and have at least five days left. The job checks both signatures and verifies the installation path again before updating. A failed install leaves the validated build staged for retry. On success it records the new receipt and checks that the phone lists the new path. It never reads the library.

Run the isolated tests with `/usr/bin/python3 -B -m unittest discover -s Scripts -p 'test_*.py'`. These use temporary directories and fake signing and device responses.
