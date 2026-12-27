# Local simulator runs

Open Redline from Applications, the Dock or the menu bar.
Closing the dashboard leaves Redline running. Choose **Window > Show Dashboard** to return.
The window and the `redline sim`
command share one queue for the current Mac user. No cloud runner or account is required.
The agent still runs its own tools. A project can still download its package dependencies.

[Watch a paired run](images/redline-demo.mp4) or [install Redline](../README.md#install-on-the-mac) first.

## Guided setup

A fresh install opens **Quick setup**. You can run the bundled demo or your own app without connecting an agent.
**Finish later** opens the dashboard. Choose **Resume setup** in the sidebar to return.
Redline restores the simulators you chose if they are still available and compatible.
You can also reopen Quick setup from **Agent workflow > Guided setup**.

### First run

Choose your starting point.

- **Try the demo** uses the bundled recipe app and matching local package. Redline builds a writable copy.
- **Run my app** lets you drop in an Xcode project, workspace or folder. You can also use **Choose project**. If several apps match, choose the app. Check the project and scheme. For an unrecognized layout, choose the project directly or use the [command guide](#connect-an-agent).

1. Review the suggested simulator and limits. If the runtime is missing, **Download iOS runtime** asks Xcode to install it. Allow several gigabytes of disk space. If Xcode needs attention, finish its setup and select **Check again**.
2. To change a limit, select **Edit limits**, adjust the value and select **Save limits**. Redline returns to your setup with the same devices. **Cancel** discards the edit.
3. Select **Run demo** or **Run my app**. Redline applies the displayed limits, reuses a matching dedicated simulator or creates one, and builds the app. If you see a queue reason, wait or choose **Cancel request**.
4. Check the app in **Runs**. Finish the run when you are done. Redline saves drafts and reports before erasing the reserved simulator. Your own simulators stay separate.

Redline aims for at most three actions per instruction. Starting a complete project can take several instructions.
Use a drop or the installer’s `--project` option to skip browsing folders. A deeply nested folder, a sign-in,
a manual Xcode fix or an external permission review can take more actions.

### Run a pair

Choose **Run on two devices** and select a project. You can keep the suggested pair or select a row in each list.
For a Watch companion, use an iPhone app with an embedded Watch app. Install watchOS if prompted.
Use **Edit limits** if you only have one simulator slot. Choose **Run on both devices** to approve the run.
Xcode checks whether the two devices can pair. See [supported combinations and recovery](#two-devices-in-one-run).

### Optional setup

- **Send a report** checks your app before proposing changes. Review the changes and choose the project chat yourself. Follow [the first report guide](../README.md#send-your-first-report) to verify delivery.
- **Use my iPhone** requires a physical phone paired with Xcode. You approve device trust, signing, Developer Mode and Local Network access as needed. A simulator run cannot verify this.
- **Connect an agent** adds [session tracking hooks](#track-sessions-and-temporary-files) only for the selected agent.
- **Manage cleanup** offers file review and optional cleanup when space runs low. Check the setting before saving. If space is already low, saving can remove eligible builds immediately.

### Suggested limits

Redline suggests one simulator by default, two with at least 16 GB of memory and six cores,
or three with at least 32 GB of memory and ten cores. A paired run needs at least two slots.
The suggested CPU threshold is 75% below eight cores and 85% otherwise.
Redline samples CPU use for one second. At or above the limit, it defers new simulator starts.
Active runs continue. The CPU setting does not apply to Simless. A compatible check can still use Simless.
The app retries queued agent starts every ten seconds. An interrupted turn cancels pending starts.
If the app closes, its waiting requests lose priority over other callers after 15 seconds.

Redline suggests a cleanup target of 20 GB, or 30 GB when at least 100 GB is free.
The target only controls [optional cleanup](#optional-cleanup). Low or unknown free space never
reduces simulator slots or puts a run in the queue.

![Limits shows the cleanup target separately from the simulator and CPU limits.](images/redline-limits.png)

## Track sessions and temporary files

Choose **Connect an agent** in Quick setup or open **Connections**. Select **Connect** for each agent you want to use.
Redline adds hooks to that agent’s user settings. It keeps other hooks and settings. You grant permissions inside each agent.
Redline checks again when you return. A pending connection does not block local runs.

Codex uses nine tracking hooks. Claude Code uses eleven. Codex may ask you to review each hook separately.
A single review can be short, while the complete set takes more than three clicks.
The optional Codex **Report delivery** hook is separate. It lets Codex receive a report on the next message.

1. Review permissions in each agent you connect.
   - In [Codex](https://developers.openai.com/codex/hooks/#review-and-trust-hooks), open **Settings > Hooks**.
     In the CLI, choose **Review hooks** at startup if offered, or enter `/hooks`.
     Only approve a group if you have checked and trust every pending command. Codex remembers each
     unchanged approval. A new or changed hook needs review. **Review required** shows which hooks still need attention.
   - For [Claude Code](https://code.claude.com/docs/en/security), use the default profile or select **Choose profile**
     before connecting. Choose the configuration folder you use with [CLAUDE_CONFIG_DIR](https://code.claude.com/docs/en/env-vars).
     Redline connects one Claude Code profile at a time. Start an interactive chat in a project you trust.
     Claude can ask again in a new project. Starting in your home folder can prompt every time.
2. If you see **Awaiting activity**, select **Copy test prompt** and paste it into a new chat with that agent.
   The prompt asks it to run `pwd` and report the current folder. Redline sends no message.
   Setup checks for a chat start, a prompt, a tool start and finish, and a reply. You can leave the chat open.
   Redline reuses events from the same connection across chats. This cannot verify every project or confirm a subscription.
   **Connections** also checks for a session end before showing **Hooks verified**.
   **Repair** restores missing Redline hooks and requires fresh activity.
   **Request failed** shows the last error category Claude Code sent. A successful turn clears that warning.
3. To manage temporary files, turn on **Clean up temporary files from commands**.
   The switch saves immediately in setup and **Connections**. Under **Cleanup**, choose **Save settings**.
4. Check **Recent sessions** in **Connections**. Use [Files by session](#review-files-by-session) in **Cleanup** for disk use.
   Redline shows the session status, edits the agent reported, and counts of tracked and removed files.
   **Disconnect** removes that connection's hooks and leaves unfinished work in place.

### Simulator starts in connected chats

Create a dedicated iPhone in **Simulators** once. Connect the agent and start a new chat.
There is no special launch prompt. Redline checks supported starts before the tool runs
using the [Claude Code](https://code.claude.com/docs/en/hooks#pretooluse) or
[Codex](https://developers.openai.com/codex/hooks/) hook. It never grants tool permissions.
On launch the app updates intact older Redline connections. Custom hooks stay unchanged.
An agent can require another review after a hook changes.

- For Claude Code's iOS Simulator `control` tool with action `attach`, or a direct
  `open -a Simulator`, Redline uses a managed iPhone by default. An explicit device must match.
- For a simple `xcrun simctl boot <device>`, Redline looks up the requested device in the pool.
- XcodeBuildMCP often sends `boot_sim` with empty arguments. Redline uses the simulator ID returned by
  `session_set_defaults`, `session_use_defaults_profile` or `session_show_defaults` in that chat.
  Changing or clearing the profile invalidates the last ID. If the server does not confirm the new ID,
  call `session_show_defaults` again. Redline blocks unknown devices and can suggest available managed devices.
  The agent must select a matching device. Redline never takes over a personal simulator.
- Redline checks the active session, CPU, memory warnings, queue and simulator slots.
  If it can start the device, it reserves it and boots it through Xcode. The agent sees a denial
  for the duplicate launch with the reserved device ID. This boots the device in the background.
  It does not attach the original controller, show a window or guarantee screenshots.
- If the slots are full, the requested device is busy or CPU use reaches the limit,
  Redline saves a supported start in **Runs > Waiting**. The hook stops the original launch and
  returns the reason and run ID. Repeating the same request does not add another entry.
  Keep the chat and Redline open. The app rechecks the queue after a reset and retries while
  resource limits prevent a start. A queued request holds no device. An explicit device ID stays pinned.
- With two slots and three separate iPhone requests, the third waits until a slot is free.
  If the same session holds both slots, finish one run when its work is done. The third can start
  after the reset succeeds and the Mac meets the limits. Redline never ends a running job to make room.
  **Cancel request**, ending the session or disconnecting the agent cancels pending starts.
- A memory warning or a missing CPU reading blocks the initial request.
  Check **Recent sessions** for the reason. The app checks for normal session ends once a minute
  and resets devices that it started this way. Interrupted runs need review.
  Existing build runs still use **Finish run**.

### Idle simulators

Redline checks simulator starts from connected chats once a minute. After a completed turn, it can
reset a managed simulator if both the session and the device have been idle for at least 30 minutes.
A prompt, reply, observed tool call, command, or subagent event restarts the timer for the whole chat.
A queued simulator gets a full interval from boot. The agent never has to send a keepalive.

An open turn, pending tool, unfinished subagent or reported background task holds the reservation.
Claude Code reports its background tasks when a turn or subagent stops. If that information is missing,
Redline keeps the device. Codex tracks supported commands through their completion events.
For delegated Codex requests without a typed prompt, Redline matches the first tool call from the
main agent to the end of the same turn. A tool result alone cannot start the idle countdown.
An unobserved detached process or a tool that bypasses hooks can escape tracking.
Use **Finish run** after checking any work Redline could not verify.

The reset rechecks ownership under the reservation lock. It saves reports and drafts, then erases
the simulator's apps and data. Disk thresholds do not delay this reset. The chat stays open.
Its temporary files still need a normal session end. Manual builds and personal devices are excluded.

Redline blocks recognized compound boot commands and simulator creation requests.
Subsequent simulator controls need a reservation in the same session. For supported XcodeBuildMCP
install, open, build-and-run, test and launch calls, Redline checks the explicit ID or the confirmed profile ID.
The hooks cannot control a command hidden inside a script, an unrecognized tool,
another application or a client that skips the hook. This is not a system-wide block.

### What Redline can see

The hooks also report prompts, turn completion, interrupted work and subagent starts and stops.
Redline stores session, simulator and tool identifiers, the project folder name, reported edit paths and file metadata locally.
For Claude Code, it keeps a failure category without the error text. Codex trust comes from its local `hooks/list` check.
It does not store prompts, command text, tool output or file contents in the session log.
**Connections** shows up to ten recent sessions and 50 edit paths per session. Shell commands can write files without reporting an edit.
Redline never uses an edit path alone as permission to delete the file.

With temporary cleanup enabled, Redline sets `TMPDIR` to a new private folder for each supported command.
It keeps the working directory unchanged. This applies to simple foreground invocations of
`mktemp`, `python3`, `node`, `swift`, `swiftc`, `xcodebuild` and `xcrun` through the agent's Bash tool.
Compound commands, shell expansion, quoted arguments, explicit `TMPDIR` assignments and background requests are skipped.
A tool can ignore `TMPDIR`. Automatic cleanup skips explicit output paths, nested folders and files created after the tool returns.
Redline limits this feature to 128 calls and 256 tracked files per session. These limits apply to automatic cleanup.

After a matched tool call, Redline records regular files directly inside its private folder.
It waits for the session end and release of all linked simulator reservations before checking them again.
A quiet chat or a finished answer does not end a session. A missing end event can leave a session open.
Redline keeps interrupted work, changed files and links. On macOS 26 and later, the system checks for
open files at deletion. On macOS 15, Redline checks before deletion and can miss a file another process opens.
A reference saved for future use is invisible to this check. Keep lasting outputs outside the temporary folder.

For a command that supplies a matching session ID, `redline scratch <filename> < input` creates a new registered file.
**Registered temporary files** controls automatic cleanup for these files and registered simulator scratch files.
Simulator reservations can link to a chat when the command provides one matching active session ID.
If the agent omits the ID, use the normal simulator commands below.

## Connect an agent

Open **Agent workflow > Open Connections** and [connect the agents you use](#track-sessions-and-temporary-files).
Start a new chat after approving the hooks. Connected agents receive guidance automatically.
The optional setup prompt does not install hooks or change project files.

### Automatic checks

Redline provides routing instructions when a session or subagent starts and in the Redline MCP server.
The pre-tool hook handles direct, foreground shell commands in connected Codex and Claude Code sessions.

| Check | Where it runs |
| --- | --- |
| Selected unit tests for the default target in a matching `.simless.json` project | Try Simless first. Try a managed simulator if Simless is busy or unavailable. |
| A supported Xcode test command with a project or workspace, scheme and selected suites or methods | Try the simulator pool first. Try Simless only for the same portable tests. |
| UI tests selected through Redline, simulator-only tests, and projects without a matching Simless configuration | Use a managed simulator. |
| One PNG from a registered Simless screen | Try the same fixture, appearance, size and delay on the other runner when needed. |
| Simless reloads, actions, batches, JSON output, UI translations and test options | Keep the Simless interface and arguments. |
| Interactive simulator runs, explicit device or OS requirements, and physical hardware checks | Keep the requested environment. |

The hook rewrites supported direct commands and rejects unsafe Simless combinations such as shared cleanup.
A bare `simless test` selects the configured default unit target. Native `simless test all` retains Simless's own suite and skip rules.
A test marked simulator-only at runtime can move to the pool. A failed build or test ends the check.
Redline checks that each requested selection produced a passing result before reporting success.

Open **Runs > Agent routing** to see saved Simless builds, running hosts and simulator usage.
Each recent check shows the destination, the reason for the choice and its outcome.
When a fourth check arrives, **View all** opens the last 40 checks.

### Adjust Simless limits

Under **Limits**, type a value from 1 to 32 or use the arrows, then select **Save settings**.

| Setting | Default | What counts |
| --- | --- | --- |
| Simless build limit | 2 | Saved build folders. Each checkout keeps its own changes. |
| Simless host limit | 4 | Running copies of the app, including test workers and copies launched by scripts. |

A checkout can serve several hosts from one build. A command can finish while its host stays available.
Simless reuses a checkout's build and removes the least recently used idle build when it needs a new folder.
A smaller limit preserves running work. The dashboard can show more than the new limit until those users finish.
New hosts and new builds wait for capacity. Stopping a host releases its reservation, even after a crash.
A direct request to a running host uses that host's existing reservation. It creates no separate command history entry.

### Install managed Simless

These limits require the matching Simless command, runtime and debug build templates.
The [patch](../scripts/simless/managed.patch) adds admission checks to [Simless](https://github.com/abacusai/simless)
from Abacus.AI. The installation keeps the upstream license files and notices.
From a Redline source checkout, use a fresh folder to build the same revision as CI.

```sh
git clone --no-checkout https://github.com/abacusai/simless.git .build/simless
git -C .build/simless checkout --detach d734944eae0452e58150ea582291a44014de5d9b
git -C .build/simless apply "$PWD/scripts/simless/managed.patch"
swift build --package-path .build/simless -c release
scripts/install-managed-simless.sh "$PWD/.build/simless"
```

The installer checks the protocol version and keeps the previous launcher for rollback.
The managed command routes supported scripts through the local Redline command.
The runtime checks each host again before accepting work. The build and host checks still apply when a client skips the routing hook.
Update both tools together. Older releases and independent binaries do not implement this protocol.

The simulator pool retains its CPU, memory and build limits. The disk target triggers cleanup only.

To run the same checks directly from the project folder, use any of these commands.

```sh
redline verify test AppTests/Parser
redline verify test AppTests/Parser --prefer simulator --wait 60
redline verify test AppUITests/Launch --project App.xcodeproj --scheme App --require simulator
redline verify render Welcome --idiom phone --settle 500 --png welcome.png
redline verify render Welcome --png welcome.png --prefer simulator
```

For a screenshot, the Debug simulator app must register the fixture and start its SimlessKit listener.
Redline checks the launched process and fixture name before it accepts the image.
The simulator can render different text and safe areas. Use `--require simulator` when checking simulator behavior.
The first Simless screenshot prepares a missing render host. Use reload or rebuild after source edits.

The default wait is 30 seconds for admission. Use `--wait 0` to check once. Exit 75 means capacity was busy.
This wait only covers admission. Redline also stops its own Xcode process after 30 minutes without build log activity.
If a simulator fails to start, Redline checks whether it can safely release the device before trying another.
If Xcode cannot confirm ownership or another process started the device, Redline isolates it without resetting it.
If a reset fails, the device stays isolated until the reset can be retried. Redline never reassigns it automatically.
Routing messages go to standard error. Test failures stay visible. Redline releases its simulator after testing.
It never creates a simulator for a check or takes over a personal device.

Redline reads piped test lists before reserving Simless and stops after 30 seconds without input.
Managed Simless allows two minutes for a test worker to start the next case or finish the run.
Running cases keep their own deadlines. A frozen render host exits if its main thread ignores a check for five minutes.
These timeouts report failures. Redline does not repeat a failed test on another device.

The routing hook covers commands the connected agent presents to Redline. The managed Simless installation also
checks calls from scripts and background processes on this Mac. Other installations, remote machines and raw Xcode
builds outside these tools remain independent. These limits do not restrict an account that can replace the installation.
A hook cannot translate an arbitrary render fixture into a simulator screen or a hardware check into a unit test.

### Manual simulator runs

**Set up manually** includes a command reference.

1. Open **Simulators** and check the devices Redline already manages. Choose **Create simulator**
   only when you need a missing model, runtime or extra slot. The sheet shows how many matching
   devices Redline already tracks. Redline never adopts personal simulators.
2. Give each agent a session name and each job a unique request ID.
   Run the command in the checkout that contains the project.
3. Read the JSON response. Work on the returned device only when the phase is `running`.
   Keep the run UUID for finishing. A request ID identifies the job across retries.
   A run UUID identifies its entire reservation, including a second device when requested.
4. Finish the run when the agent stops using the simulator. End the session when all its jobs have finished.

For example, from this repository with the matching runtime installed, use the following commands.
Skip creation if a matching device already exists in the pool.

```sh
redline sim catalog
redline sim create --type iPhone-17-Pro --runtime iOS-26-4
redline sim run --id review-1 --session review --agent Codex --task "Check recipes" \
  --project Examples/RedlineDemo/RedlineDemo.xcodeproj --scheme RedlineDemo \
  --type iPhone-17-Pro --runtime iOS-26-4 --wait 120
redline sim status
```

The command returns `run` and `folder`. The run includes its phase, request, UUID,
assigned device UUID and any reason for waiting or failing. The run folder holds the build logs,
private DerivedData, Scratch and any archived reports. The folder exists only after assignment.

| Phase | Agent action |
|---|---|
| `queued` | Redline retries intercepted starts. For CLI builds, retry the same command, use `--wait` or cancel. |
| `building` | A worker already owns this request. Read status. |
| `running` | The app launched. Use only the returned device. |
| `resetting` | Wait for report backup and reset. |
| `isolated` | Inspect the reason and check Xcode before retrying the reset. |
| `finished`, `failed`, `cancelled` | Read the result and logs. Use a new request ID for another job. |

`--wait` sets how long the calling command retries a queued job in seconds. It defaults to zero.
It does not time out a build. A waiting command has priority over later requests for the same model.
When it stops waiting, the request stays visible until retried or cancelled. The hub never runs project
code in the background. Changing a request while reusing its ID fails. A successful command returns a
status record. Check the phase and any `buildError` even if the command exited successfully.

Use the returned `run.id` as `RUN_ID` below. A job may optionally write a temporary file
directly inside its Scratch folder and register its name after its last edit.

```sh
redline sim track "$RUN_ID" check-layout.sh
redline sim finish "$RUN_ID"
redline sim end review
```

Use `redline sim cancel "$RUN_ID"` for a queued job. Use `redline sim retry "$RUN_ID"` only
after inspecting an isolated run and confirming that nothing else uses the device.
The Mac window also offers cancellation, finish and reset retry.

## Supported builds

The selected Xcode supplies installed iPhone, iPad and Apple Watch models and runtimes, including iPhone Duo
where available. Duo is one simulator. The project or workspace must offer the exact simulator as
a destination and build one compatible Debug app in the standard products folder.
The app must declare the requested device family. If Xcode omits a requested destination,
Redline asks once more before building. Both logs stay in the run folder when it retries.
There is no fallback to a different OS or model.
Physical devices and custom product locations are outside this workflow.
Existing report delivery from physical devices continues separately.

## Two devices in one run

For Quick setup, use [Run a pair](#run-a-pair). For a command-line run, add `--companion-type` and `--companion-runtime` to the run command.
Create both simulators first. If the agent cannot reserve both, neither becomes busy.
A run supports one device or a pair. Use separate runs for three or more devices. A pair uses two simulator slots and one build. A second run can use two other slots if the
limit allows it. A single iPhone Duo uses one slot.

| Requested devices | Scheme and behavior |
|---|---|
| iPhone and Apple Watch | Use the phone scheme. Redline checks the embedded Watch app, pairs these two devices through Xcode, boots them, then installs and launches both apps. |
| Two iPhones, or an iPhone and iPad | Use one scheme that supports both devices. Each receives the same app in a separate simulator. Redline does not link their data. |
| One Apple Watch | Use a Watch-only scheme with a standalone simulator app and no companion identifier. |

![The phone and Watch show the same lap in the Runs window.](images/redline-paired-light.png)

The catalog lists installed models and runtimes individually. Only Xcode can confirm that a particular
iPhone and Watch can pair. Redline checks the embedded app's companion identifier, platform and minimum
OS version. If pairing fails twice, it holds both devices for review. An unexpected existing pair
blocks the operation. Redline never unpairs a device from an unrelated partner.

The JSON response keeps `run.device` and `run.bundle` for the primary simulator. It adds
`run.companionDevice`, `run.companionBundle` and, for a Watch pair, `run.pairID`.
A running reservation means the apps launched. It does not establish successful data delivery.
The inspector shows separate snapshots. Refresh each independently, or capture a PNG in the
reservation folder with either command.

```sh
redline sim snapshot "$RUN_ID" primary
redline sim snapshot "$RUN_ID" companion
```

Finish the whole run with its single run UUID. Redline shuts both simulators down and copies
their reports and unsent drafts before unpairing or erasing either one. If backup or reset
fails twice, both stay isolated, even if one erase succeeded. Inspect the error, resolve it and retry the
reset. A retry can leave another copy of a previously saved report. The shared build becomes
eligible for removal only after both resets succeed.

![After the run, Redline shows both simulators erased and the Watch unpaired.](images/redline-reset.png)

### Verify a real Watch action

The [paired example](../Examples/PairedDemo/project.yml) builds a small test app separate from
the annotation kit. Generate its project in a temporary directory with XcodeGen. Use installed
models from the catalog if the examples below are unavailable. Allow at least two simulators in **Limits**.
Skip each creation command when a matching managed simulator is already available.

```sh
demo="$(mktemp -d)"
cp -R Examples/PairedDemo "$demo/"
xcodegen generate --spec "$demo/PairedDemo/project.yml"
redline sim catalog
redline sim status
redline sim create --type iPhone-17-Pro --runtime iOS-27-0
redline sim create --type Apple-Watch-Series-11-46mm --runtime watchOS-27-0
redline sim run --id lap-1 --session laps --agent "Local test" --task "Record a lap from the Watch" \
  --project "$demo/PairedDemo/PairDemo.xcodeproj" --scheme PairDemo \
  --type iPhone-17-Pro --runtime iOS-27-0 \
  --companion-type Apple-Watch-Series-11-46mm --companion-runtime watchOS-27-0 --wait 120
```

The Watch tries to send a lap to the iPhone in the foreground. Check the count and receipt on both
screens. The Watch only shows a receipt after the phone replies. A retry uses the same event ID.
Use **Add lap** to send another event. Set `RUN_ID` to the value of `run.id` from the paired request. Finish the run to erase both devices.

```sh
redline sim finish "$RUN_ID"
redline sim end laps
```

A successful foreground exchange does not test offline delivery. Apple documents that
[queued user information transfers](https://developer.apple.com/documentation/watchconnectivity/wcsession/transferuserinfo(_:))
require physical devices for testing. Redline never resets a physical device.

## What the Mac controls

The sidebar shows active runs, CPU use, free space and the saved cleanup target. **Runs** separates
active requests, waiting requests, devices that need attention and history. Select a run to inspect
its devices. Select a device in **Simulators** to open the run that holds it. **Reports** shows recent reports. **Open inbox** opens the folder in Finder.

- **Limits** allows one to four active simulators and one build at a time. The defaults are
  two simulators, a 20 GB cleanup target and an 85% CPU threshold. Redline samples CPU use for one
  second before a new start. The running hub listens for macOS memory warnings. Active runs continue.
  These checks cannot enforce a system-wide quota or stop other tools from using the same Mac.
- **Runs** shows a snapshot from the selected simulator. Refresh it on demand.
  **Reports** lists the latest reports. **Show run folder** opens the separate backup of the run's
  files, including any pending reports. Backup does not deliver drafts to an agent.
- **Finish run** always shuts down the dedicated simulator, copies report folders and drafts,
  then asks Xcode to erase all apps and data on that simulator. A copy or reset failure gets one
  retry. A persistent failure isolates the device. The next request can use a clean matching spare.
  Otherwise it waits. Redline never creates extra devices automatically.
- Redline records the simulator identifier, generated name, model, runtime and last use reported by Xcode.
  A missing or changed device cannot start a run. A worker that disappears during build or reset
  leaves the device isolated and its build pinned. If the Mac cannot save the final reset status,
  free disk space and open **Runs** again. Check the reservation before retrying the reset.
  Interrupted runs keep their reservations for review. Check them before choosing **Finish run**.

## Clear screenshot reports

In **Reports**, use the trash button beside a delivered report, or choose **Clear reports**.
The menu includes delivered reports older than 7 or 30 days and all delivered reports, including
those beyond the 30 most recent rows. Age starts when Redline received the report.
Confirm the count to move those local report folders, screenshots and notes to macOS Trash.
Pending deliveries, new arrivals, chats and simulator backups stay in place. Emptying Trash frees the disk space.

## Review files by session

Open **Cleanup > Files by session** to compare all open sessions and recent sessions by space on disk.
The list refreshes every 30 seconds while visible. Choose **Review files** for paths, individual sizes and
a button to show each file in Finder. **Refresh** checks for new files and clears your selection.
Shared disk blocks, snapshots and other copies can affect how much space you recover.

1. Check individual files or choose **Select All** to select every removable file across all pages.
2. To narrow the list, choose a location or search by name or path. **Select All Results** adds only matches.
   Changing the filter keeps earlier selections. **Deselect All** clears the whole selection.
3. Choose **Delete**. Review every selected path, including matches from earlier searches.
4. **Cancel** keeps every file. **Delete permanently** cannot be undone and can break a task in progress.
   Redline checks the files again, skips files that changed or are in use, and refreshes the totals.
   It leaves the session running. These choices do not change automatic cleanup.

Redline scans nested files in private temporary folders, linked run folders and Codex export folders
with the matching chat identifier. While a managed simulator is reserved, Redline also checks the
app's Documents, temporary files and caches. For a chat that booted a simulator without specifying
an app, it checks non-system app data created since that boot. It never scans personal simulators.

A matching pair of tool events can identify a new file or output folder that did not exist before the call.
Redline recognizes direct writes, patches and simple shell destinations such as a new directory or redirected output.
It records up to 256 destinations per session. Files inside known folders have no such limit.
The list can miss hidden files, links, unsupported commands, unreported paths and files outside known folders.
A folder identifies a session but cannot prove which process wrote each file.
Redline protects Git checkouts, saved reports, package sources and active or pinned builds.
It skips files created in a retained build after the run released it.

## Optional cleanup

All cleanup switches start off. Choose **Save settings** to apply changes. The disk check also runs
when you save. A reset always clears the simulator regardless of those settings.

| Switch | What Redline can remove |
|---|---|
| Released builds | Only the private DerivedData for a run after a successful reset. |
| Below the cleanup target | Oldest eligible released builds, one at a time. Redline checks free space before each removal, before new runs and once a minute while the hub runs. |
| Registered temporary files | Unchanged files registered with Redline, when free space falls below the target. |
| Clean up temporary files from commands | Unchanged files from [supported commands](#track-sessions-and-temporary-files) in private temporary folders below the same target. |

Xcode can download Swift packages even when it only lists destinations. Redline reuses one
package folder per primary simulator across probes, builds and tests. Separate simulators
use separate folders. Package checkouts stay outside the private build directory, so their
Git metadata cannot prevent cleanup. Test result bundles and build logs stay in the run folder.

After a successful reset, the same cleanup rules apply to failed and successful runs.
Redline checks the private files again before removal. If it finds a Git checkout, a saved
report or a changed file, **Cleanup > Retained builds** explains why it kept the build.
Older runs without a record of their files at release still need review. Redline cannot
tell whether someone edited them after the run ended.

### Session files

The two temporary file switches use **Limits > Cleanup target** independently of build cleanup.
Redline waits for the session to end and for its last simulator reservation to finish or cancel.
An agent hook ends a connected chat. For a standalone simulator run, use `redline sim end`.

With 83 GB free and a 20 GB target, Redline keeps the files. It also keeps them at exactly 20 GB
or when free space is unknown. The next low disk check can clean eligible files even if their
sessions have left the dashboard. Redline checks at session end, on release, when you save settings,
before new runs and once a minute while the hub runs. It checks the target before each file removal.
The relevant switch must be on at session end and when cleanup runs.

Choose **Cleanup > Clean up now** to remove eligible temporary files from ended sessions immediately,
even when automatic cleanup is off. This action applies to all eligible sessions and reports how many
files Redline removed. It skips open or interrupted sessions, disconnected agents and changed or linked files.
It leaves builds and simulator data alone.

Pin a build with **Keep build** before finishing. Use **Cleanup** to review retained builds and confirm
an individual removal. A changed build, a replaced directory, a Git checkout inside the build, or
an unreadable folder can prevent removal. Redline never sweeps worktrees, shared caches or system
temporary folders. It cannot discover arbitrary files an agent writes elsewhere. Logs, reports and
unregistered files stay available. If cleanup fails or frees too little space, Redline still allows new runs.

![Cleanup shows which files Redline can remove below the target.](images/redline-cleanup.png)

## Verification

Run `swift test --filter RunStoreTests` for concurrency, ownership, failure, report and cleanup cases.

### Check Quick setup on a Mac

Run `swift test --filter firstLaunchProof` from a graphical login with `REDLINE_SETUP_PROOF` set to an empty, absolute output directory. Without that variable the interactive test exits. It sends mouse events to a 1120 by 760 point window and checks the resulting setup choices. It writes screenshots in the output directory. Use an English system with an installed iPhone simulator runtime.

- For the test chat and both agent connections, set `HOME` to a new directory named `Sandbox-1` inside the output directory. Set `CLAUDE_CONFIG_DIR` to its empty `.claude` folder. Set `REDLINE_KIT_PROOF` to the packaged app’s `Contents/Resources/Demo` folder. The test writes disposable agent settings and simulates a device and chat receipt. It never sends a real message.
- In a separate run, set `REDLINE_DEMO_PROOF` to that packaged demo folder. The test launches the demo and checks both reset buttons. To run a local fixture instead, also set `REDLINE_PROJECT_PROOF` to a trusted sample folder containing one supported Xcode project. Set `REDLINE_PAIR_PROOF=1` for two iPhone simulators. These tests create and reset disposable simulators.
- For the first report, the demo UI test `testFirstReportInThreeTaps` uses an isolated local server. Build the demo and its tests with `-DREDLINE_FIRST_REPORT_UI_TEST` in the Swift flags. Check real device pairing and live chat delivery separately.

### Check independent runs

For a live check, create disposable devices, start two requests and queue a third. Record both run
folders. Finish one, check that the app data container disappeared, then verify the other run still
owns its simulator. Check the copied report before removing your test fixtures.
To render the window locally, use only a disposable demo account folder as `HOME` and name it
`home` inside a private evidence directory. Set `REDLINE_DEMO_PROOF` to that parent directory
and run `swift test --filter RunWindowTests` while the demo runs. The test opens a dashboard, checks window reuse and the Dock reopen handler, and saves a capture of each page.
The images can include job names, reports, connection details and simulator screens. Review them before sharing.
