# Changelog

Notable changes to Redline. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/).

## [Unreleased]

## [0.3.0] - 2026-12-20

### Added

- Connect Codex or Claude Code in guided setup. **Connections** shows missing permissions and which session events Redline has received. You can choose a Claude Code profile.
- Start a managed simulator from a connected chat with [supported tools](docs/SIMULATOR-RUNS.md#simulator-starts-in-connected-chats), including XcodeBuildMCP. Redline queues supported starts when the device is busy, all slots are full or CPU use reaches the limit.
- Compare tracked disk use in **Cleanup > Files by session**. Search by path, review file sizes and confirm which files to delete. Deleting a file from an active session can interrupt its work. [See what Redline can track](docs/SIMULATOR-RUNS.md#review-files-by-session).
- Turn on automatic cleanup for temporary files from supported commands. Redline checks eligible files from ended sessions when free space falls below your minimum. Choose **Clean up now** to check earlier.
- Type or paste simulator, disk and CPU limits. See when each run last changed status and move old screenshot reports to the Trash.

### Changed

- After a chat finishes a turn, Redline checks once a minute for [idle simulators](docs/SIMULATOR-RUNS.md#idle-simulators). After at least 30 minutes without activity, it can erase a simulator it started for that chat and release the slot. The chat stays open. Pending tools, subagents and reported background work keep the reservation.
- Redline recognizes completed delegated Codex turns even when no one typed a prompt.

### Upgrade

Run `redline update` on the Mac. Open **Connections** to review any missing permissions. Codex may ask you to review new or changed hooks. Simulator management needs no project changes. For in-app reports, update the Swift package requirement to **Up to Next Minor Version** from **0.3.0** and rebuild the Debug app.

## [0.2.0] - 2026-12-13

### Added

- Reserve a dedicated simulator from your project with `redline sim run`. Run jobs side by side with separate build folders. Redline starts one build at a time and queues work when capacity runs out.
- Reserve an iPhone and Apple Watch together for a companion app. Inspect both screens in one run. You can also use two iPhones, an iPhone and iPad, or one supported device.
- Set limits for CPU use, simultaneous simulators and free disk space. Redline also checks memory pressure before starting a job.
- Finish a run to save reports and drafts, then erase the managed devices. If a reset fails twice, Redline holds the devices for review. It can use a clean spare or wait.
- Choose when to remove finished builds or registered temporary files. File cleanup starts off. Redline leaves personal simulators, worktrees and shared caches alone.

### Changed

- Redline opens a full Mac window from the Dock or the menu bar. **Reports** and **Connections** replace the old popup. Closing the window keeps the local service running.
- New users can copy an agent prompt or follow manual instructions. Guided setup suggests limits, checks local agent access and tests one reservation. Reopen it from **Agent workflow**.

### Upgrade

Run `redline update` on the Mac first. Simulator management works without adding code to your app. For in-app reports, change any Swift package requirement limited to 0.1.x to **Up to Next Minor Version** from **0.2.0**. Resolve packages and rebuild your Debug app.

[Watch the demo](docs/images/redline-demo.mp4) · [Read the simulator guide](docs/SIMULATOR-RUNS.md)

## [0.1.11] - 2026-12-01

### Added

- The menu bar panel has a Tailscale row, and "Set up Tailscale" opens a window with three steps that each check themselves: Tailscale on this Mac, with a direct download of Tailscale's standalone app; Tailscale on the iPhone, with a QR code for its App Store page; and a check from your app. "Check" opens the app on the iPhone over Xcode's device link, and the app connects to the Mac's Tailscale address and proves it reached Redline. The app, the window and the panel show the result. A failed check shows the most likely fix, such as turning Tailscale on, signing in to the same account or unlocking the iPhone. A build or a Mac without the check keeps working with the other as before.
- `redline update` installs the latest release when it is newer than the installed one, the same way the installer does. It asks nothing and changes no settings that aren't Redline's.
- Redline updates itself. The menu bar app looks for a newer release when it starts and once a day, and runs `redline update` in the background when there is one. A build now sends its kit version to the Mac, and a kit newer than the Mac's also starts that look. Older builds and older Macs still work with each other.
- In a terminal, the installer and `redline setup` ask once whether Claude Code may run `redline update` without asking. On yes they add one permission rule, `Bash(redline update)`, to Claude Code's user settings. `redline remove` and the uninstaller take it out. Without a terminal, as when an agent installs Redline, the checklist lists it as Optional for you to do.
- Redline notices when Xcode builds a watched app for iPhones and looks for the install on the paired iPhones 20 and 90 seconds later. Until now a first install on an iPhone waited for the next 30-minute scan, or for Redline to be quit and opened again.
- The Claude Code row in Redline's menu has a **Sign in** button when the `claude` command isn't signed in, and an **Update** button when it is too old. The button opens Terminal running `claude auth login` or `claude update`, with the same `claude` command and `CLAUDE_CONFIG_DIR` that delivery uses. You finish signing in in your browser; Redline never sees it. The command to copy stays.

### Changed

- Coding agents now run the Mac installer themselves when you ask them to install or update Redline. INSTALL.md treats your request as the approval, and the agent hands you the command only when its own safety check refuses to run it. Until now the agent always handed you the command.
- The installer and `redline setup` no longer ask you to sign in the `claude` command. Open Claude Code chats take reports without it. When a report needs a new or closed chat, Redline asks you to run `claude auth login`, as before, and the report waits until then. The checklist marks the sign-in as Later.

## [0.1.10] - 2026-12-01

### Added

- An iPhone can send reports from another network, such as cellular, when Tailscale is connected on the Mac and the iPhone. There is nothing to set in Redline: it finds the Mac's Tailscale address by itself and gives it to the build over Xcode's device link, so the iPhone must be near the Mac once after Tailscale connects. The panel says "over Tailscale" where apps reach the Mac and on each report that came that way, and shows an iPhone that is away as "Away, sends over Tailscale". A report that can't reach the Mac either way stays on the iPhone, as before.

### Changed

- A build tries all of the Mac's addresses at the same time and uses the first that answers. Until now it tried them one after another, so an address that didn't answer held up the next one.

## [0.1.9] - 2026-10-14

### Changed

- In annotate mode the bar hides while your finger is on the screen, picking or drawing, and returns when you lift it. What the bar covers can now be seen and picked: touch anywhere and slide onto it. Until now an element under the bar could be neither seen nor circled, since the build does not scroll in annotate mode.
- After a system screenshot, the thumbnail switches to the screenshot you saved once it reaches Photos, so a crop or markup from the system's editor is what you send. This needs Photos access; without it Redline offers its own capture, as before. The saved screenshot is the system's, so it shows Redline's button or bar where they were on screen. Until now the saved copy was never offered.

### Fixed

- Claude Code shows as Ready once the `claude` command is signed in. Since 0.1.6, Redline checked the sign-in without passing on its environment, so the menu bar panel and `redline setup` said "Not signed in" after a successful `claude auth login`, and reports for new or closed chats waited in the inbox.

## [0.1.8] - 2026-10-12

### Added

- Layout rows can be included in a note. The note card's Layout panel lists the selected component's frame, stack and priority settings and its parents' settings; tap a row to send it with the note. Until now these could be read on the phone but never sent.
- The hierarchy can widen. An up row above the tree shows one more enclosing element and what it holds, so a row or card can be selected after touching something inside it.
- What a note includes is drawn on the captured screen behind the card: included padding shaded red, an included frame as a dashed box, and a tag with their values.

### Changed

- The note card opens with the note field under the element's name and the keyboard up, for layout-inspected elements too. Round controls in the header open one panel at a time under the note field: Padding, Layout and Hierarchy. The name, the note field, Cancel and Add note stay in place whatever is open.
- Padding edges are chosen with one control per side around the component snapshot, replacing the red dimension lines.
- A note keeps only what you typed. Included padding and layout rows are stored beside it, and the report puts them after the note under "Layout context", so the notes list no longer shows them as the note. The list ends a note's caption with what it includes, such as "with left padding".
- An element whose layout could not be verified shows the plain note card, without layout controls or a status line. The reason is logged.
- The hierarchy opens without replacing the element's name or the footer, and its rows show each element's role.

## [0.1.7] - 2026-10-11

### Added

- Experimental SwiftUI layout inspection in Debug builds. Supported selections show readable padding, frame, alignment, and parent layout settings. RedlineDemo enables inspection before its first render on Recipes and the Layout samples; other apps remain opt-in. Inspection uses underscored runtime APIs, and ambiguous or unsupported selections keep measurements unavailable.
- A component snapshot inside the annotation form, cropped to the component and its own padding. Tap a red padding measurement to include that edge and its value in the note. Padding measurements stay hidden when their geometry cannot be verified.

### Changed

- The component snapshot starts collapsed and remembers its disclosure state during the session. Expanding or collapsing preserves the draft and selected padding, and keeps the snapshot and measurement lines inside the disclosure region throughout the animation.
- A larger layers icon opens the component hierarchy. Briefly hold a row, then drag across visible rows to select components with live outline feedback. Tapping, branch folding, and scrolling remain available.
- The annotation form fits above or below the selected component, scrolling excess content while keeping its footer visible. Collapsed forms keep their natural height without extra blank space. The form overlaps the component only when neither side has enough room.

## [0.1.6] - 2026-10-10

### Added

- Browse the selected element's nearby accessibility hierarchy. Tap the downward chevron beside its name to see the owning component and its children, with the selected element highlighted. Indented rows and vertical lines show ownership, and branch arrows expand or collapse children.
- `redline doctor` checks Mac setup for your first report: the running app, project access, report storage, Local Network access and a chat for the app. Access checks run in the Redline Mac app without contacting an iOS app. Completed checks have a green check mark; incomplete steps have a red x and a next action. Use `--project` and `--agent` to select the project and destination. Chats in another checkout of the same app count, and connection failures are distinguished from a missing chat.

### Changed

- The hierarchy replaces the note card's ancestor path and "Nothing larger to select" message. It stays anchored to the component originally touched while you browse, and Done restores the note editor without losing its draft or selected target.
- Opening, closing and folding the hierarchy animate only the container height. Reduce Motion disables the animation.

## [0.1.5] - 2026-10-10

### Fixed

- New Codex report chats open in the desktop app before the agent investigates the report, so you can answer questions and continue in the same chat. This fixes the "This is open in another app" lock during report delivery.

## [0.1.4] - 2026-10-09

### Fixed

- Opening the note keyboard keeps the captured app behind the selected element or drawing. The outline stays with the capture while the host app resizes, including when Cancel or Add note dismisses the keyboard.
- The Send to > Codex picker includes chats created through Codex. Internal reviews, automations and subagents remain excluded.

## [0.1.3] - 2026-10-07

### Added

- Draw on the screen to annotate. The pen in the annotate bar switches touches to drawing, with Undo and Done in the bar. Done numbers the drawing and opens the note card, which lists the named elements inside it. The report shows the strokes in the snapshot and lists those elements for the agent.
- A container with `.accessibilityElement(children: .contain)` and no identifier or label can be picked. It is named after what it holds, such as `"Beyond the sky" and 2 more`, in the note card and the report.

### Changed

- The note card shows the path from the outermost element enclosing your pick to the element you tapped, and tapping a step selects that element. It replaces the Larger and Smaller buttons, which showed only when there was somewhere to go. When nothing encloses the pick, the card says "Nothing larger to select".

## [0.1.2] - 2026-10-06

### Added

- A demo app in `Examples/RedlineDemo`: an Xcode project with `.redline()` on its root view, a UIKit screen and three planted UI bugs. It builds the kit from the same checkout and isn't part of the npm package.

### Fixed

- Redline picks up a simulator install as it happens. Every install moves the app's data container, so a first install, a reinstall or a Run from Xcode left the build without the hub's address, or the hub watching the old container. Send then saved the report on the simulator, and it reached your session only at Redline's next scan, up to 30 minutes later.

## [0.1.1] - 2026-10-06

### Added

- The menu bar panel has an Agents section. It shows whether reports can reach Claude Code and Codex right now, and what to do when they can't.
- When the build's worktree isn't on main, the phone's Send to picker says so under New chat.
- Annotate mode says "SwiftUI elements may not be pickable" when the kit can't turn on the accessibility mode SwiftUI needs.

### Changed

- Redline needs Xcode 26 or later (Swift 6.2); Xcode 16 couldn't build it. The installer stops on an older Swift and says how to fix it.
- Add the package up to the next minor version, so a breaking 0.2 isn't picked up.
- The README is rewritten for developers and matches the code. Deeper detail moved to [docs/HOW-IT-WORKS.md](docs/HOW-IT-WORKS.md).

### Fixed

- `redline` exits cleanly on SIGINT, SIGTERM and SIGHUP instead of crashing, including when the installer restarts the menu bar app.
- Scrolling the menu bar panel's report list is smoother: rows no longer carry tooltips, whose tracking areas were rebuilt on every frame.

## [0.1.0] - 2026-10-05

First public release.

[Unreleased]: https://github.com/mericksters13/agent-redline-ios/compare/0.2.0...HEAD
[0.2.0]: https://github.com/mericksters13/agent-redline-ios/compare/0.1.11...0.2.0
[0.1.11]: https://github.com/mericksters13/agent-redline-ios/compare/0.1.10...0.1.11
[0.1.10]: https://github.com/mericksters13/agent-redline-ios/compare/0.1.9...0.1.10
[0.1.9]: https://github.com/mericksters13/agent-redline-ios/compare/0.1.8...0.1.9
[0.1.8]: https://github.com/mericksters13/agent-redline-ios/compare/0.1.7...0.1.8
[0.1.7]: https://github.com/mericksters13/agent-redline-ios/compare/0.1.6...0.1.7
[0.1.6]: https://github.com/mericksters13/agent-redline-ios/compare/0.1.5...0.1.6
[0.1.5]: https://github.com/mericksters13/agent-redline-ios/compare/0.1.4...0.1.5
[0.1.4]: https://github.com/mericksters13/agent-redline-ios/compare/0.1.3...0.1.4
[0.1.3]: https://github.com/mericksters13/agent-redline-ios/compare/0.1.2...0.1.3
[0.1.2]: https://github.com/mericksters13/agent-redline-ios/compare/0.1.1...0.1.2
[0.1.1]: https://github.com/mericksters13/agent-redline-ios/compare/0.1.0...0.1.1
[0.1.0]: https://github.com/mericksters13/agent-redline-ios/releases/tag/0.1.0
