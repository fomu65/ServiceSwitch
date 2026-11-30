# ServiceSwitch

ServiceSwitch runs saved CLI commands from the macOS menu bar. Open the app, click the terminal icon, then click **+** to open the new service settings.

Enter the name you want to see in the menu, then choose a template. For a local website, choose the npm development server template and browse to your project folder. Each dropdown row shows the service name and the same stateful power button as Settings. Use the power button to start an off service, stop a running service, or retry after a failure. Gray indicates off, green indicates running, red indicates failure, and amber indicates a transition or sign-in. In Settings, click the pencil beside a service to edit it. To delete a service, stop it first, then choose **Actions → Remove Service** in its editor and confirm. Turn off **Show in menu bar** to keep a saved service out of the dropdown. You can still start or stop a hidden service from **Actions** in its editor.

On macOS 26 or later, **Add with Apple Intelligence** uses the on-device Apple Intelligence model when available. Describe the service without including credentials. Review the suggested template and fields, then choose **Use Draft** to populate the editor. Complete missing fields and review the generated command before testing or saving. You can also choose a template manually or use **Custom Command**.

In the editor, use **Test → Check Configuration** to validate the draft without executing a command. **Run Live Test** uses the draft’s configured directory, sign-in and service commands. Use a disposable project for commands that can change existing resources. A startup check passes when the command stays running for three seconds, then ServiceSwitch stops its process group. This check does not verify endpoint readiness. **View Test Output** shows a bounded excerpt of locally captured output with the configured credential redacted. Terminal sign-in output stays in Terminal. During Terminal sign-in, **Stop Waiting** ends the test in ServiceSwitch. Press Control-C in Terminal to stop the sign-in command.

Use a foreground command. The Python Static File Server template requires a working folder. ServiceSwitch tracks that process and stops its process group when you switch it off or quit. It uses a zsh login shell, so command paths can be configured in your login shell files. A blank working directory uses your home folder.

For CLIs that need sign-in, enter their interactive login command. If they also have a status command, enter it as the sign-in check. A zero exit code skips sign-in. Otherwise, ServiceSwitch runs the sign-in command and starts the service after it exits successfully. Choose **Terminal** for prompts or **Browser** for a CLI login command that opens a browser and waits for the authentication callback. The CLI selects the browser, which is typically the macOS default. With no check, sign-in runs on each start. Turning the switch off while signing in cancels the pending service start. Use Control-C in Terminal to end an active sign-in command. ServiceSwitch stops waiting after five minutes.

“Running” indicates the foreground process is alive. Use the command’s own output to confirm when it is ready to accept connections.

## SSH tunnels

In **Add Service → Template**, select **SSH Local Tunnel** to enter a forward directly, or **SSH from Config** to use a host alias with a forward defined in your SSH config. Fill in the connection fields and review the generated command before saving. ServiceSwitch starts the tunnel in the background without an open Terminal window and stops it when you toggle the service off.

The templates use SSH key or agent authentication and fail immediately when SSH would otherwise prompt interactively. Verify new host keys through your usual SSH workflow. If needed, add an interactive sign-in command such as ssh-add to unlock a key before the managed tunnel starts.

## Startup settings

Click the **gear** at the bottom of the menu to see all saved services and startup preferences. **Add Service** includes SSH, Kubernetes, Docker Compose, development servers, AWS SSM, and Cloud SQL templates with configuration fields and a command preview. Choose **Custom Command** to enter any foreground command directly. Reorder services with their drag handles or context menus. Use **Start on launch** in each service’s editor to choose whether it starts when ServiceSwitch opens. Enable **Open ServiceSwitch at login** to run them automatically after signing in to macOS.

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

Open `ServiceSwitch.xcodeproj` in Xcode 26 or later for Icon Composer support. Select the shared **ServiceSwitch** scheme and **My Mac**, then choose **Product → Run**. The app supports macOS 13 and later.

For a local build without selecting a signing team, run `./scripts/build-app.sh` and open `dist/ServiceSwitch.app`. The script builds the same Xcode target and signs it ad hoc by default.

## Credentials and logs

Edit a service and enable **Use a Keychain credential** to store one credential in the macOS Keychain. Reference the `SERVICESWITCH_SECRET` environment variable in service commands, sign-in checks, and Browser sign-in commands. For Terminal sign-in, use your CLI’s normal prompt or authentication. Existing commands are still editable. If one contains a credential, move it to Keychain or your CLI’s credential store and remove it from the command.

Service logs are capped at 1 MiB and replaced on each command phase. The exact Keychain credential is redacted from captured output. Output that encodes or transforms a credential can still contain sensitive data.

## Distribute a release

In Xcode, select the **ServiceSwitch** target. Set your Apple Developer team and registered bundle identifier under **Signing & Capabilities**, and check the version and build number under **General**. Choose **Product → Archive** to open the release in Organizer. The project uses `local.serviceswitch.app` for local builds. Changing the identifier can affect access to existing preferences, Keychain items, and login-item registration.

An unsigned archive verifies the build and packaging. Distribution requires signing for the chosen channel. Mac App Store submission requires App Sandbox, and ServiceSwitch’s arbitrary CLI execution and working-directory access still need a sandbox compatibility review.

### Direct distribution


Run `./scripts/build-release.sh` with `SERVICESWITCH_DEVELOPER_ID` set to a Developer ID Application identity and `SERVICESWITCH_NOTARY_PROFILE` set to an existing notarytool Keychain profile. The script signs with the hardened runtime, submits for notarization, staples and verifies the result, and produces `dist/ServiceSwitch.zip`.
