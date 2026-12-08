# ServiceSwitch

ServiceSwitch runs saved CLI commands from the macOS menu bar. Open the app, click the terminal icon, then click **+** to open the new service settings.

Enter the name you want to see in the menu, then choose a template. For a local website, choose the npm development server template and browse to your project folder. Each dropdown row shows the service name and the same stateful power button as Settings. Use the power button to start an off service, stop a running service, or retry after a failure. Gray indicates off, green indicates running, red indicates failure, and amber indicates a transition or sign-in. In Settings, click the pencil beside a service to edit it. To delete a service, stop it first, then choose **Actions → Remove Service** in its editor and confirm. Turn off **Show in menu bar** to keep a saved service out of the dropdown. You can still start or stop a hidden service from **Actions** in its editor.

On macOS 26 or later, **Add with Apple Intelligence** uses the on-device Apple Intelligence model when available. Describe the service without including credentials. Review the suggested template and fields, then choose **Use Draft** to populate the editor. Complete missing fields and review the generated command before testing or saving. You can also choose a template manually or use **Custom Command**.

In the editor, use **Test → Check Configuration** to validate the draft without executing a command. **Run Live Test** uses the draft’s configured directory, sign-in and service commands. Use a disposable project for commands that can change existing resources. A startup check passes when the command stays running for three seconds, then ServiceSwitch stops its process group. This check does not verify endpoint readiness. **View Test Output** shows a bounded excerpt of locally captured output with the configured credential redacted. Terminal sign-in output stays in Terminal. During Terminal sign-in, **Stop Waiting** ends the test in ServiceSwitch. Press Control-C in Terminal to stop the sign-in command.

The built-in **Static File Server** listens on IPv4 loopback and serves the selected working folder. Open its **Local address** in a browser. Directories use `index.html` when the URL ends in a slash. The server does not list directories or follow symbolic links. Existing commands saved by the former Python Static File Server template use the built-in server. For **Custom Command**, use a foreground command. ServiceSwitch tracks that process and stops its process group when you switch it off or quit. It uses a zsh login shell, so command paths can be configured in your login shell files. A blank working directory uses your home folder.

For CLIs that need sign-in, enter their interactive login command. If they also have a status command, enter it as the sign-in check. A zero exit code skips sign-in. Otherwise, ServiceSwitch runs the sign-in command and starts the service after it exits successfully. Choose **Terminal** for prompts or **Browser** for a CLI login command that opens a browser and waits for the authentication callback. The CLI selects the browser, which is typically the macOS default. With no check, sign-in runs on each start. Turning the switch off while signing in cancels the pending service start. Use Control-C in Terminal to end an active sign-in command. ServiceSwitch stops waiting after five minutes.

“Running” indicates the foreground process is alive. Use the command’s own output to confirm when it is ready to accept connections.

## SSH tunnels

In **Add Service → Template**, select **SSH Local Tunnel** to enter a forward directly, or **SSH from Config** to use a host alias with a forward defined in your SSH config. Fill in the connection fields and review the generated command before saving. ServiceSwitch starts the tunnel in the background without an open Terminal window and stops it when you toggle the service off.

The templates use SSH key or agent authentication and fail immediately when SSH would otherwise prompt interactively. Verify new host keys through your usual SSH workflow. If needed, add an interactive sign-in command such as ssh-add to unlock a key before the managed tunnel starts.

## Startup settings

Click the **gear** at the bottom of the menu to see all saved services and startup preferences. **Add Service** includes SSH, Kubernetes, Docker Compose, development servers, AWS SSM, and Cloud SQL templates with configuration fields and a command preview. Choose **Custom Command** to enter any foreground command directly. Reorder services with their drag handles or context menus. Use **Start on launch** in each service’s editor to choose whether it starts when ServiceSwitch opens. Enable **Open ServiceSwitch at login** to run them automatically after signing in to macOS.

## Run-on-demand commands

In the direct-download edition, use **Settings → Run-on-demand Commands → Add Command** for a CLI that exits on its own. Set its name, command and working folder. For example, use `snow connection test -c topgolf` with your configured Snowflake CLI connection. If the CLI opens a browser for sign-in, finish signing in there while the command runs.

Run a command from Settings, the menu bar, or its assigned keyboard shortcut. Press the shortcut again while it runs to view its output. Use **Cancel** in the result window to stop the managed process group. When the command ends, click its completion notification, **Last Result…** in the menu bar, or **View Result** in Settings. The most recent result for each command is saved locally. The window shows the last 50 lines by default and can show the rest of the captured output, up to 16 KiB. Notification banners contain the command name and outcome.

## Global keyboard shortcuts

Turn on **Enable service shortcuts** under **Settings → Keyboard Shortcuts**. The default base is **Control–Shift**. Pick a different base if a combination is unavailable. Hold the base and press the service’s key to toggle it while ServiceSwitch is running, even in another app.

Set an explicit **Shortcut key** in a service’s editor, or leave it on **Automatic**. Explicit keys are reserved first. Automatic assignments follow the service list from **1–9, 0, A–Z**, skipping reserved keys. Hidden services can still have shortcuts. Shortcut settings and key overrides are local to each Mac.

## Shortcuts

Search for ServiceSwitch in the Shortcuts action library. **Start Service**, **Stop Service**, **Restart Service**, and **Get Service Status** select a saved service and return a status you can branch on. Hidden services are available, and a saved selection follows the service after a rename.

Start and Stop are idempotent. Restart first waits for shutdown. Start can return **Starting**, and Stop or Restart can return **Stopping**, if the operation is still in progress after a brief wait. If restart returns **Stopping**, wait for **Off** before starting the service. Unattended starts use the configured sign-in check when present and return **Sign-in Required** when interactive login is needed. Start the service from ServiceSwitch to complete interactive sign-in. **Running** means the command process is alive.

## Notifications

Allow notifications when macOS prompts. ServiceSwitch reports failed automatic starts and unexpected exits of managed commands. Stopping a service or quitting ServiceSwitch is silent. For a connection such as SSH, the alert is triggered when the CLI exits. If the CLI stays running through an outage, that outage does not trigger an alert.

## Local integration tests

Run `./scripts/test-local-services.sh` to test Python, Custom Command, JavaScript, both SSH templates, Docker Compose, and Kubernetes port forwarding. The suite uses the same template generation and service runner as the app. Each case starts a service, checks the HTTP response, stops it, and verifies that the local port no longer responds. It uses temporary settings and SSH keys and leaves your saved services untouched.

Use `./scripts/test-local-services.sh ssh` to run an individual family. Other selectors are `python`, `custom`, `javascript`, `compose`, and `kubernetes`. Missing prerequisites are reported as skips. Add `--require-all` to treat skips as failures. The container cases require a running local Docker engine, Compose for the Compose case, and kind and kubectl for the Kubernetes case. They may download container images and remove their temporary project or cluster after the test.

## Opt-in cloud integration tests

- **Cloudflare Quick Tunnel** — Put `cloudflared` on your PATH and run `./scripts/test-local-services.sh --require-all cloudflare`. The test exposes a disposable page through a random public hostname during the run, checks the page through that hostname, and stops the managed tunnel. It does not require Cloudflare authentication.
- **Neon PostgreSQL** — Run `neonctl auth` if you are not already signed in. With `neonctl` and `psql` on your PATH, run `SERVICESWITCH_NEON_PROJECT_ID=<project-id> ./scripts/test-local-services.sh --require-all neon`. The test creates a schema-only branch with a one-hour expiration as a fallback, verifies the managed PostgreSQL session starts and disappears after stop, and deletes the branch. It requires permission to create and delete branches in the selected project.

## Build locally

Open `ServiceSwitch.xcodeproj` in Xcode 26 or later. Both editions support macOS 13 and later.

| Xcode scheme | Edition | Bundle identifier |
|---|---|---|
| **ServiceSwitch Lite** | Sandboxed Mac App Store edition | `hgc.serviceswitch.app` |
| **ServiceSwitch** | Direct-download edition with all templates and Custom Command | `local.serviceswitch.app` |

Select the scheme, choose **My Mac**, then choose **Product → Run**. For a local direct-download build with ad hoc signing, run `./scripts/build-app.sh` and open `dist/ServiceSwitch.app`. The two editions use separate settings locations. Lite can import supported entries from a trusted ServiceSwitch configuration.

## Export, import, and iCloud sync

In Settings, use **Transfer → Export Services…** to save a readable JSON backup, including to iCloud Drive. **Import Services…** previews additions and updates, then merges by service ID. It skips unsupported entries and entries that are running. An export contains names, commands, and menu visibility. It omits working-folder paths, bookmarks, private keys, Keychain credentials, sign-in commands, and start-on-launch settings. Remove any secrets written directly into command text before exporting or syncing.

Automatic sync is opt-in in **Settings → iCloud**. It uses the private database of CloudKit container `iCloud.hgc.serviceswitch.app`, one record per service, and syncs while ServiceSwitch is running. Local edits take precedence if both Macs change the same service between syncs. A new or changed command arrives with Start on launch off and needs any machine-local authorization again. Running services keep their configuration until they stop. You can use Lite on one Mac and the direct-download edition on another with the same iCloud account. Lite shows supported services and leaves Full-only services in iCloud. Reordering in Lite rearranges the shared services in their existing slots, preserving the positions of Full-only services. If a service changes to a Full-only command, it disappears from Lite after it stops.

To enable the control in a signed build, register the shared CloudKit container in the Apple Developer account and enable it for the edition's app ID. Use a provisioning profile that grants the container and point that configuration's `CODE_SIGN_ENTITLEMENTS` at `ServiceSwitch.Lite.CloudKit.entitlements` or `ServiceSwitch.Direct.CloudKit.entitlements`. Initialize the `ServiceDefinition` record type with a development sync and deploy the schema before distribution. For direct download, set `SERVICESWITCH_CLOUDKIT_PROFILE` to the Developer ID provisioning profile for `local.serviceswitch.app` when running `scripts/build-release.sh`. The build embeds the profile and signs the app for the production CloudKit environment. The default builds keep iCloud sync disabled until provisioned.

## Credentials and logs

Edit a service and enable **Use a Keychain credential** to store one credential in the macOS Keychain. Reference the `SERVICESWITCH_SECRET` environment variable in service commands, sign-in checks, and Browser sign-in commands. For Terminal sign-in, use your CLI’s normal prompt or authentication. Existing commands are still editable. If one contains a credential, move it to Keychain or your CLI’s credential store and remove it from the command.

Service logs are capped at 1 MiB and replaced on each command phase. The exact Keychain credential is redacted from captured output. Output that encodes or transforms a credential can still contain sensitive data.

## App Sandbox compatibility

ServiceSwitch Lite supports **Static File Server** and **SSH Local Tunnel**. Its template picker, setup assistant, and Shortcuts only expose supported services. Existing external-command entries can be reviewed or removed in Lite Settings. Use the direct-download edition to run those entries.

For a Lite tunnel, enter `user@hostname`, the SSH port, and the destination and local ports. Select a private key that can authenticate without an interactive passphrase and a known_hosts file containing the verified host key. Lite uses macOS OpenSSH with strict host-key checking and binds forwards to IPv4 loopback. It does not load SSH configuration directives or use agent authentication. **SSH from Config** remains in the direct-download edition.

## Working folder access

Use **Browse…** in a service editor to select its working folder, then save the service. For an existing path without a saved grant, **Authorize Folder…** starts the picker at that path. If you edit the path manually or import a service, select the folder again to grant access. ServiceSwitch reopens saved folder permissions for starts and tests.

The grant applies to ServiceSwitch. Commands and any subprocesses remain subject to their macOS sandbox restrictions, including executable launch and network access.

## Distribute a release

For the Mac App Store, select the **ServiceSwitch Lite** scheme and choose **Product → Archive**. This uses the sandboxed **Lite Release** configuration. Verify the registered bundle ID and select App Store Connect distribution in Organizer.

### Direct distribution


Run `./scripts/build-release.sh` with `SERVICESWITCH_DEVELOPER_ID` set to a Developer ID Application identity and `SERVICESWITCH_NOTARY_PROFILE` set to an existing notarytool Keychain profile. The script signs with the hardened runtime, submits for notarization, staples and verifies the result, and produces `dist/ServiceSwitch.zip`.


### Publish a direct-download update

The direct-download app uses Sparkle. **Settings → Software Update** lets users check manually or opt in to automatic installation. The Mac App Store manages updates for Lite.

The first Sparkle-enabled version must be downloaded and installed manually. For every later release, advance the direct edition’s build number in Xcode and run the Developer ID build and notarization process above. Sparkle compares build numbers to determine which release is newer.

Keep a release folder containing the ZIPs you intend to offer. Give each ZIP a versioned filename, such as `ServiceSwitch-1.1.zip`, so earlier appcast entries remain valid. From the project folder, run Sparkle’s appcast generator against that folder after adding the notarized ZIP:

```sh
.build/xcode/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_appcast \
  --account ServiceSwitch \
  --download-url-prefix 'https://highgravityconsulting.com/ServiceSwitch/updates/' \
  --maximum-deltas 0 /path/to/release-folder
```

The `ServiceSwitch` Sparkle signing key is stored in the release Mac's Keychain. The generator signs the ZIPs using that key. Publish the ZIPs first, then publish the generated `appcast.xml` at `https://highgravityconsulting.com/ServiceSwitch/updates/appcast.xml`. The feed URL and public key are configured in `scripts/Info-Direct.plist`. Retain a secure backup of the signing key for future releases.
