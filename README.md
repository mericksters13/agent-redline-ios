<p align="center">
  <img src="https://raw.githubusercontent.com/mericksters13/agent-redline-ios/main/docs/images/redline-icon.png" width="80" height="80" alt="Redline icon: a phone with one element outlined in red and numbered">
</p>

# Redline

Run coding agents side by side on local Apple simulators. Redline gives each job its own devices and build folder. Open the Mac app to see what’s running, why a job is waiting and which builds you can remove.

You can also [send annotated screenshots](#add-redline-to-your-project) from a Debug build to Codex or Claude Code. The Swift package is optional for simulator runs.

[Install on your Mac](#install-on-the-mac) · [Upgrade to 0.3.0](#update) · [Run two devices together](https://github.com/mericksters13/agent-redline-ios/blob/main/docs/SIMULATOR-RUNS.md#two-devices-in-one-run) · [Control cleanup](https://github.com/mericksters13/agent-redline-ios/blob/main/docs/SIMULATOR-RUNS.md#optional-cleanup)

<p align="center">
  <a href="https://github.com/mericksters13/agent-redline-ios/raw/refs/heads/main/docs/images/redline-demo.mp4">
    <img src="https://raw.githubusercontent.com/mericksters13/agent-redline-ios/main/docs/images/redline-desktop.gif" width="960" alt="Redline setup, a matching lap on an iPhone and Apple Watch, a second job waiting for CPU, both devices erased and the finished build removed.">
  </a>
</p>

[Watch the 41-second demo in HD](https://github.com/mericksters13/agent-redline-ios/raw/refs/heads/main/docs/images/redline-demo.mp4). The demo shows a local run with two simulators. After both resets, we manually removed 218 MiB of build files.

## Requirements

- **Mac app**. Use macOS 15 or later with Xcode 26 or later. The installer checks for at least 3 GB free. Simulator runtimes and builds need additional space. Install the runtimes you want in Xcode.
- **In-app reports**. Use a SwiftUI app targeting iOS 18 or later. Open Codex or Claude Code in the folder with your Xcode project or XcodeGen `project.yml`. Redline reads the app identifiers there.
- **Reports from a physical iPhone**. Pair it with Xcode on this Mac. Connect both to the same local network or use [Tailscale](#send-from-another-network-with-tailscale).

## Install on the Mac

To use Quick setup before it ships, run `bash install.sh` from this checkout. The command below installs the latest published version with Node.js 18 or later. The installer builds the Mac app from source with Xcode. The first build can take a few minutes.

```sh
npx agent-redline-ios@latest
```

A fresh install opens **Quick setup**. Choose **Run demo** to try the bundled recipe app. The installer leaves your project, agent settings and login items alone by default. [See what the installer changes](#what-the-installer-changes).

### Ask your agent to install Redline

Paste this into Codex or Claude Code to set up simulators without changing your project.

```text
Follow INSTALL.md at https://github.com/mericksters13/agent-redline-ios to install Redline for local simulator runs only. Leave my project unchanged.
```

For in-app reports, use this prompt instead.

```text
Install Redline from https://github.com/mericksters13/agent-redline-ios and add it to this app.
```

The [agent instructions](INSTALL.md) cover the Mac installer, the Swift package and the Debug build. The installer leaves a checklist for steps that need you.

### Install without Node.js

This command builds the latest source from `main`.

```sh
(f="$(mktemp)" && trap 'rm -f "$f"' EXIT && curl -fsSL https://raw.githubusercontent.com/mericksters13/agent-redline-ios/main/install.sh -o "$f" && bash "$f")
```

To build another branch, tag or commit, put `REDLINE_REF=<ref>` before `bash`.

With `--no-input`, or when a coding agent or CI runs it, the installer never prompts and lists the remaining steps instead.

### After installing

Choose the task you need. **Finish later** saves your place. Use **Resume setup** in the sidebar to return.

| Task | What to do |
|---|---|
| **Try the demo** | Review the suggested iPhone, then choose **Run demo**. The demo includes its own Swift package. |
| **Run my app** | Drop your Xcode project or workspace into Redline. Review the app and simulator, then choose **Run my app**. |
| **Run on two devices** | Choose the second device, then **Run on both devices**. A pair needs two simulator slots. |
| **Send a report** | Choose your project and review any [changes to your app](#add-redline-to-your-project). Choose a project chat for the [test report](#send-your-first-report). |
| **Use my iPhone** | Pair the phone with Xcode. Check signing, trust and Local Network access before sending a test. |
| **Connect an agent** | Choose which agent should [track sessions](docs/SIMULATOR-RUNS.md#track-sessions-and-temporary-files). Review its hooks in that agent. |
| **Manage cleanup** | Review eligible files or opt into cleanup when disk space runs low. |

To select a task at install time, append `--goal run --project .` to the installer command in your app folder. The [agent guide](INSTALL.md#choose-the-task) lists all task names.

The design target is at most three actions for each instruction in Redline. A full task can have several instructions. Browsing folders, reviewing individual hooks, signing in, pairing devices and resolving Xcode errors can take more actions in other apps.

## Manage local simulator runs

You can run an app without an agent, tracking hooks or changes to your source. See [guided setup](docs/SIMULATOR-RUNS.md#guided-setup) for runtime downloads and suggested limits.

1. **Choose a project.** Drop in an Xcode project, workspace or folder. If Redline finds several apps, pick one.
2. **Review the run.** Redline suggests a compatible simulator. Use **Edit limits** to adjust simulator slots, CPU use and the cleanup target. The disk target only controls optional cleanup.
3. **Start the run.** Redline reuses a matching dedicated simulator or creates one for you. Personal simulators stay separate.
4. **Inspect the run.** Open **Runs** to see each screen or find out why a job has to wait. [Connected chats](docs/SIMULATOR-RUNS.md#simulator-starts-in-connected-chats) can also request simulators.
5. **Finish the run.** Redline saves reports and drafts, then erases all apps and data on the reserved simulators. A device that fails twice stays out of the queue. A clean matching spare can take the next job.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/mericksters13/agent-redline-ios/main/docs/images/redline-paired-dark.png">
    <img src="https://raw.githubusercontent.com/mericksters13/agent-redline-ios/main/docs/images/redline-paired-light.png" width="960" alt="Runs shows the lap counter on both devices in one reservation. A second request waits.">
  </picture>
</p>

**Idle simulators.** After a completed turn and at least 30 minutes of inactivity, Redline can reset a simulator it started for a connected chat. The chat stays open. [See when Redline keeps the simulator reserved](docs/SIMULATOR-RUNS.md#idle-simulators).

**Route agent checks automatically.** Connected Codex and Claude Code sessions and subagents get the same [routing rules](docs/SIMULATOR-RUNS.md#automatic-checks). Redline tries Simless or a managed simulator for compatible unit tests and single screenshots. If one is busy or unavailable, it tries the other before waiting. No project prompt is required.

**Track agent sessions.** Choose **Connect an agent** in Quick setup or open **Connections**. Connect only the agents you want to track. Redline checks their permissions and recent activity. See [how to review hooks and test each connection](docs/SIMULATOR-RUNS.md#track-sessions-and-temporary-files).

**Review files while a session runs.** Open [Cleanup > Files by session](docs/SIMULATOR-RUNS.md#review-files-by-session) to compare disk use. Choose **Review files** to search by path, see sizes and show files in Finder. Deleting files can break an ongoing task. Redline shows your selection and asks for confirmation before permanent removal.

**Build cleanup is optional.** All automatic cleanup switches start off. Use **Cleanup** to remove a finished run’s private build, clean when free space runs low, or remove unchanged files the agent registered in its Scratch folder. Redline leaves worktrees and shared build caches alone. [See what qualifies for cleanup](https://github.com/mericksters13/agent-redline-ios/blob/main/docs/SIMULATOR-RUNS.md#optional-cleanup).

## Try the demo

- **Pair an iPhone and Apple Watch.** [Run the lap counter](https://github.com/mericksters13/agent-redline-ios/blob/main/docs/SIMULATOR-RUNS.md#verify-a-real-watch-action) with XcodeGen. Check that the two devices show the same receipt after a lap. This example works without the annotation kit.
- **Try the recipe app.** Choose **Try the demo** in Quick setup. The [demo guide](Examples/RedlineDemo/README.md) also covers sending reports from a checkout. The example has three UI bugs to find.

<details>
<summary>Watch the annotation example with Claude Code</summary>

<p align="center">
  <img src="https://raw.githubusercontent.com/mericksters13/agent-redline-ios/main/docs/images/redline-demo.gif" width="880" alt="Two notes from the recipe app reach Claude Code. The session edits the views, rebuilds and shows the corrected layouts.">
</p>

This earlier recording shows the in-app reporting workflow at 2.5× speed.

</details>

## Add Redline to your project

Only in-app reports need the Swift package. Choose **Send a report** or **Use my iPhone** and select your project. Review the proposed package and SwiftUI changes before applying them. Redline checks for an existing integration and stops if the files it needs have conflicting changes.

**Manual setup.** Use the steps below for unsupported project layouts, a partial integration or a project managed by Tuist. For generated projects, update the source manifest so the changes survive regeneration. Skip files that already have the required changes.

1. **Add the package.** In Xcode, choose File > Add Package Dependencies and enter `https://github.com/mericksters13/agent-redline-ios.git`. Choose Up to Next Minor Version from `0.3.0`, and add the `Redline` library to your app target.

   In a `Package.swift`, the dependency is:

   ```swift
   .package(url: "https://github.com/mericksters13/agent-redline-ios.git", .upToNextMinor(from: "0.3.0"))
   // in the app target's dependencies:
   .product(name: "Redline", package: "agent-redline-ios")
   ```

   For XcodeGen and Tuist, see [INSTALL.md](INSTALL.md#3-add-the-package-to-the-app-target).

2. **Add `.redline()` to your root view.**

   ```swift
   import SwiftUI
   import Redline

   @main
   struct SampleApp: App {
       var body: some Scene {
           WindowGroup {
               ContentView()
                   .redline()
           }
       }
   }
   ```

The kit needs no Info.plist keys, build settings or build phases. Don't wrap the call in `#if DEBUG`: in Release builds, `.redline()` returns the view unchanged (see [What compiles into your build](#what-compiles-into-your-build)).

iOS can ask for Local Network access when the app connects to the Mac. Allow it for local delivery. To customize the prompt, add `NSLocalNetworkUsageDescription` to your Info.plist.

## Send your first report

1. Open a Codex or Claude Code chat in the same checkout as your app.
2. In Redline, choose **Send a report** for Simulator or **Use my iPhone**. Select the project.
3. Review any proposed app changes. Choose **Apply changes** only if they look right. You can undo those changes before starting the test.
4. Choose your project chat. Check the destination shown on the Mac.
5. Start your Debug app.
   - **Simulator.** Choose **Use running app** if available, or **Run my app**.
   - **iPhone.** Choose **Connect iPhone** to enable discovery. Unlock the phone and pair it with Xcode. Approve trust on the phone if requested.
   - If Xcode requires Developer Mode, enable it in **Settings > Privacy & Security** on the phone. Restart and confirm.
   - If the app is missing, choose **Open project in Xcode**. Select your signing team if needed. Run the Debug app on the phone.
   - Allow Local Network access when prompted. Select the phone in Redline.
6. In the app, tap the floating Redline button and an element. Review the test note, marked screenshot and recipient. Tap **Send test** to send them.
7. Check the result on the Mac. **Received on this Mac** means the chat has yet to collect it. Follow any [delivery instructions](#report-setup-and-checks). Once the chat takes the report, verify both items there before choosing **I see the note and screenshot**.

The published 0.3.0 kit lacks **Send test**. For new integrations with this preview, Quick setup offers a local package from the Mac app. Review the files before applying. The copy lives in your project’s Redline folder and does not update automatically. For existing integrations, check that the selected package supports **Send test**. Update to a kit that includes it and rebuild. To send a regular note with an older kit, choose **Add note**, open the notes tray, then choose **Send**. Review **Send to** before confirming. This does not complete the automatic test.

## How it works

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/mericksters13/agent-redline-ios/main/docs/images/redline-hero-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="https://raw.githubusercontent.com/mericksters13/agent-redline-ios/main/docs/images/redline-hero-light.svg">
    <img src="https://raw.githubusercontent.com/mericksters13/agent-redline-ios/main/docs/images/redline-hero-light.svg" width="880" alt="An iPhone in Redline's annotate mode, with the Save button outlined in red and numbered 1 and the Title field numbered 2. An arrow runs through the Redline desktop app to a Claude Code or Codex chat, which shows the report: the snapshot with the same two outlines, then note 1, Save (Button, editor.save): The button sits under the keyboard on small phones, and note 2, Title (Text field, editor.title): Placeholder is hard to read in dark mode.">
  </picture>
</p>

For in-app reports, two parts work together.

- **The kit**: the `Redline` Swift package, which provides the `.redline()` modifier for your root view. It compiles into Debug builds only.
- **The Mac side**: `Redline.app`, a desktop app (the hub in the figures), and the `redline` command. Your sessions run it as an MCP server or hook, and you run it in Terminal.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/mericksters13/agent-redline-ios/main/docs/images/redline-how-it-works-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="https://raw.githubusercontent.com/mericksters13/agent-redline-ios/main/docs/images/redline-how-it-works-light.svg">
    <img src="https://raw.githubusercontent.com/mericksters13/agent-redline-ios/main/docs/images/redline-how-it-works-light.svg" width="880" alt="Two dashed zones, iPhone or simulator on the left and Mac on the right. On the left, your app's Debug build with the Redline kit inside. On the Mac, the Redline hub, a desktop app with an inbox folder, and a Claude Code or Codex chat in your project. Four numbered arrows: 1, the chat registers its app with the hub; 2, the hub gives the app the Mac's address and a token; 3, the app sends a report to the hub; 4, the hub hands the report and its snapshots to the chat.">
  </picture>
</p>

1. **Your session registers its bundle IDs.** Redline reads them from the app targets of the Xcode project, or XcodeGen `project.yml`, in the session's working directory. It accepts reports only for registered bundle IDs, and keeps them registered after the session closes.
2. **Redline sets up the build.** It writes the Mac's address and a token to `hub.json` in the data container for the build's bundle ID. On an iPhone, it uses Xcode's device link, because a build can't find the Mac on its own.
3. **You send a report.** Tap the floating button to enter annotate mode, then tap elements or draw around them, add notes and tap Send. On an iPhone, the build saves the report and sends it to the Mac over the local network, or over Tailscale when the Mac and the iPhone both have it. On a simulator, Redline copies it out of the data container.
4. **Redline delivers it to your session.** It files the report in its inbox, then sends it with each snapshot's path.

Steps 2 and 3 on a device and on a simulator:

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/mericksters13/agent-redline-ios/main/docs/images/redline-phone-and-simulator-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="https://raw.githubusercontent.com/mericksters13/agent-redline-ios/main/docs/images/redline-phone-and-simulator-light.svg">
    <img src="https://raw.githubusercontent.com/mericksters13/agent-redline-ios/main/docs/images/redline-phone-and-simulator-light.svg" width="880" alt="Steps 2 and 3, drawn twice. Physical iPhone: the hub, on the Mac, puts hub.json in the app over Xcode's device link, and the app sends the report to the hub over the local network. Simulator: the app and the hub are both on the Mac; the hub writes hub.json with 127.0.0.1, used only to list chats, and copies the finished report from the app's folder itself.">
  </picture>
</p>

[How Redline works](docs/HOW-IT-WORKS.md) covers when Redline scans for devices and new installs, how it chooses and reaches a session, and what each report file holds.

## What your agent receives

A report arrives in your session as a message like this one. Notes 1 and 2 match the Save and Title example above. Note 3 is on an attached photo.

```text
UI report from Alex's iPhone · Sample Notes

/Users/alex/Library/Application Support/Redline/inbox/com.example.notes/20261004-142233-0E12001C/5E0C2A4B-7F1D-4C39-9A0E-2B6D8F41C3A7.jpg
1. Save (Button, editor.save): The button sits under the keyboard on small phones
2. Title (Text field, editor.title): Placeholder is hard to read in dark mode

/Users/alex/Library/Application Support/Redline/inbox/com.example.notes/20261004-142233-0E12001C/C81D3F07-52B6-4E8A-B19C-6A04D7E2F915.jpg
3. Photo: This is how it looked in the last build
```

Each snapshot's path comes first, then its notes, numbered like its outlines. A note reads `Label (Role, identifier): note`. An element without a label is named by its identifier. Any named ancestors follow, such as `in Cell "Milestones" (today.list)`, so your agent can tell apart elements that share a label. A drawing's snapshot shows its strokes instead of an outline, and its note lists up to 12 named elements inside it, such as `Drawing around Growth and 2 more, enclosing Text "Growth", Button "Weight" (growth.weight), Button "Length": Too cramped`.

When a report goes through the Codex app, its snapshots arrive as attachments. Claude Code reads them from their paths. Each report folder also holds `report.md` with a summary and `report.json` with everything the kit read about each element, such as its frame, value and class.

## Using Redline

### In the build

- **Floating button.** Tap it to enter annotate mode. Drag it anywhere; it snaps to the nearest edge. Press and hold it to list the reports sent from this device.
- **Annotate mode.** Routes taps to Redline instead of the build, and draws a light red border around the screen. Its controls sit in a black bar at the top. The bar hides while your finger is on the screen, so you can see what is under it: touch anywhere and slide onto the element.
  - Tap an element to select it. The note card identifies that element and offers View hierarchy.
  - Tap View hierarchy to browse the nearest captured owner and its children, with your selected component highlighted inside it. This includes the owner of a group you tapped. The tree stops at that owner; when none is captured or it covers almost the whole screen, the selected element is the root. Indentation and vertical lines show which nodes own their children; arrows fold and unfold branches. Tap a row to move the outline and note target, then Done to return to your draft. Browsing keeps the same tree and excludes unrelated sections. Only children exposed in the captured accessibility tree appear. To expose a card or section, see [Make containers pickable](#make-containers-pickable).
  - Write a note and tap Add note. Notes collect across screens until you send them.
  - Tap the pen in the bar to draw instead, for example to circle a gap or a group of elements. While you draw, the bar shows Undo and Done, and its close button discards the drawing. Tap Done to number the drawing and write its note. The note card lists the named elements inside the drawing; its Cancel returns to the drawing with your strokes kept.
  - Tap the close button in the bar to exit annotate mode. Unsent notes stay.
- **Notes tray.** Lists unsent notes; tap the screen name in the bar to open it. Tap a note to view it full screen with its snapshot, or tap its trash button to delete it. Unsent notes persist on the device, across a killed process and a reinstall from a rebuild.
- **Screenshots and photos.**
  - Take a screenshot. A thumbnail appears beside the floating button; tap it to add a note and send. Redline captures the build's own windows at that moment, so its overlay never appears in the snapshot. With Photos access, the thumbnail switches to the screenshot you saved once it reaches Photos, so a crop or markup from the system's editor is what you send. That one is the system's screenshot, with Redline's button or bar where they were on screen.
  - In annotate mode, the capture button attaches a snapshot of the whole screen, and the paperclip opens a photo panel. Without Photos access, the panel offers `PhotosPicker`, which needs no permission.
  - If your Info.plist has `NSPhotoLibraryUsageDescription`, the panel can show recent photos: tap Show recent photos to request access. With access, Redline also offers screenshots you took in other apps when you return to the build, and the saved copy of one you took in the build.
  - Element notes and attachments go out together in one report.
- **Send to.** The Send to row in the notes tray sets where reports go. Tap it, choose an agent, then one of its sessions that work on this bundle ID, or New chat. The picker lists open Claude Code sessions and Codex sessions used in the last 14 days. The session in the build's worktree comes first, tagged "This build", and is selected. The first Send from a worktree asks you to pick; later builds from it keep the pick. [Where reports go](#where-reports-go) explains each choice.
- **Delivery.** After Send, a toast says whether the report reached the Mac. Undelivered reports stay on the device, and the build retries them on launch, on each return to the foreground, and with the next Send. The sent reports list marks each report "On the Mac" or gives the reason it isn't there yet.

### Make containers pickable

Redline picks from your build's accessibility tree. Buttons, text and controls are always in it. A card, section or custom component built from stacks usually isn't, so it's missing from the path in the note card. One modifier makes it pickable, and a second names it.

<details>
<summary><b>The accessibility tree, accessibility identifiers, and how to expose a container</b></summary>

<br>

**The accessibility tree.** iOS describes each screen to assistive technologies such as VoiceOver as a tree of elements. Each element has a frame, a label (what VoiceOver reads), traits such as Button or Header, and optionally an identifier. SwiftUI builds this tree from your view hierarchy, but not one to one: layout containers such as `VStack`, `HStack` and `Grid` get no element of their own, so their children sit directly under the nearest element above them. In Debug builds the kit turns on the automation mode XCUITest uses, so SwiftUI builds the tree even with VoiceOver off.

**Accessibility identifiers.** An `accessibilityIdentifier` is a string for code, not for people. VoiceOver never reads it, and it doesn't change when your copy or language does. UI tests use it to find elements. Redline puts it in each note, `Label (Role, identifier)`, so your agent searches your source for it instead of guessing from display text that can repeat or be localized.

**What you can pick.** A tap selects the innermost element under your finger. View hierarchy opens its nearest captured group; tap a row in that tree to select it. A container with no element of its own isn't in the tree.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/mericksters13/agent-redline-ios/main/docs/images/redline-accessibility-tree-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="https://raw.githubusercontent.com/mericksters13/agent-redline-ios/main/docs/images/redline-accessibility-tree-light.svg">
    <img src="https://raw.githubusercontent.com/mericksters13/agent-redline-ios/main/docs/images/redline-accessibility-tree-light.svg" width="880" alt="Earlier compact-path UI illustrating container ownership. Without .contain, the two texts have no captured group. With .contain and identifier detail.titles, the group owns both texts.">
  </picture>
</p>

**Give a container an element of its own.** Add both modifiers to the container:

```swift
VStack(alignment: .leading) {
    Text(recipe.name)
    Text(recipe.summary)
}
.accessibilityElement(children: .contain)
.accessibilityIdentifier("detail.titles")
```

`.contain` makes the stack an element that keeps its children pickable, and the identifier names it. Tap a child, then View hierarchy to browse `detail.titles`; tap its group row to select the whole stack.

With `.contain` alone, the stack is pickable but has no name of its own, so Redline names it after what it holds, such as `"Lemon Herb Chicken" and "Weeknight dinner…"`, and the report lists those names for your agent to search for. The identifier gives your agent something exact. The earlier compact-path UI in the [demo](Examples/RedlineDemo), with and without the two modifiers:

<p align="center">
  <img src="https://raw.githubusercontent.com/mericksters13/agent-redline-ios/main/docs/images/redline-container-before-after.jpg" width="880" alt="Earlier compact-path UI. Without the modifiers, only the summary is selected. With the named group selected, the outline covers the title and summary.">
</p>

**When `.contain` adds no element.** SwiftUI creates a new element when the container holds several elements, none, or one element with no children. When it wraps exactly one element that already has children, such as a single card that is already a container, SwiftUI changes that element instead, so the hierarchy gains no new level. Put the modifiers on that inner element.

**These modifiers ship in your Release build.** Redline is Debug-only, but the modifiers are part of your views. `.contain` makes VoiceOver move through the container's children together before the next element, so add it where the views form one group, such as a card or a form section, and check the order with VoiceOver. An identifier changes nothing VoiceOver reads.

**Set both, not just the identifier.** On a container with no element of its own, SwiftUI copies the identifier onto each child instead of naming the container. In the demo, `.accessibilityIdentifier("detail.stats")` alone on the stats grid left the grid out of the path and gave every stat cell the identifier `detail.stats`.

**What merges or hides elements:**

- `.accessibilityElement(children: .combine)` merges a container's children into one element. The demo's stat cells use it, so a tap selects the whole cell, not its title or value.
- `.accessibilityElement(children: .ignore)` replaces the children with one element that you label.
- A `Button` or `NavigationLink` can merge its label into one element. The demo keeps its custom `RecipeRow` outside a `NavigationLink` label and uses `.accessibilityElement(children: .contain)` on the cell itself. Each row exposes its icon, a nested title-and-summary group, and its duration. Tapping the row opens the recipe; the title also has a default accessibility action and button trait so assistive technologies can open it.
- `.accessibilityHidden(true)` removes a view and its children. Redline also skips views that are hidden, nearly transparent, or clipped out of view.
- `Canvas`, Metal and custom drawing have no child elements. To make their parts pickable, give the view synthetic children with `accessibilityChildren(children:)`, such as one per bar of a chart, or replace its elements with `accessibilityRepresentation(representation:)`. Redline outlines each synthetic child at the frame of the view that describes it, and the path leads out to the drawing. Otherwise, pick the enclosing view, or attach a snapshot of the whole screen with the capture button.

**UIKit.** Set `accessibilityIdentifier` on the view. A view with an identifier or a label becomes a group in the path; set `isAccessibilityElement = true` to make it one element instead.

**Apple's documentation:** [Accessibility fundamentals](https://developer.apple.com/documentation/swiftui/accessibility-fundamentals), [`accessibilityIdentifier(_:)`](https://developer.apple.com/documentation/swiftui/view/accessibilityidentifier(_:)), [`accessibilityElement(children:)`](https://developer.apple.com/documentation/swiftui/view/accessibilityelement(children:)), [`AccessibilityChildBehavior`](https://developer.apple.com/documentation/swiftui/accessibilitychildbehavior), [`accessibilityChildren(children:)`](https://developer.apple.com/documentation/swiftui/view/accessibilitychildren(children:)), [`accessibilityRepresentation(representation:)`](https://developer.apple.com/documentation/swiftui/view/accessibilityrepresentation(representation:)), and UIKit's [`accessibilityIdentifier`](https://developer.apple.com/documentation/uikit/uiaccessibilityidentification/accessibilityidentifier).

</details>

### On the Mac

Open Redline from Applications, the Dock or its menu bar icon. New users see [guided setup](https://github.com/mericksters13/agent-redline-ios/blob/main/docs/SIMULATOR-RUNS.md#guided-setup). Choose **Finish later** to open the dashboard without completing setup. Select **Resume setup** to return.
With the optional login item, Redline starts in the background at login. An agent can also start it when needed.

- **Runs** shows active and waiting jobs. **Simulators** lists the simulators Redline manages.
- **Reports** lists the 30 newest reports with their screenshots, notes and destinations. Click one to review it or open its chat. **Open inbox** opens the folder in Finder.
- **Connections** shows recent agent sessions, paired iPhones, running simulators with watched builds, Tailscale setup and agent delivery checks. If a device or agent needs attention, its row explains what to do.
- **Agent workflow** links to Connections and includes optional instructions for manual setup.
- **Limits** and **Cleanup** control new runs and optional file removal.

Use the **View** menu or Command-1 through Command-7 to switch pages. Command-0 brings back the dashboard.
Closing the window keeps report delivery and simulator monitoring running. Choose **Redline > Quit Redline** or press Command-Q to stop the app.

Redline asks for notification access when it has a report to announce. If allowed, the notification tells you where the report went.

## Report setup and checks

For a test, choose an existing chat in the same checkout as your Debug build. You can use reports independently of automatic session tracking.

- **Codex.** If the report is waiting for the next message, send a message in the selected chat. If needed, choose **Enable report delivery** first. Review the **Report delivery** hook in `/hooks` before trusting it. [Session tracking](docs/SIMULATOR-RUNS.md#track-sessions-and-temporary-files) uses different hooks.
- **Claude Code.** An open chat can take reports without a separate command sign-in. Starting or resuming a closed chat may require `claude auth login`. In **Connections**, use **Sign in** if Redline requests it.
- **Access.** Allow project folder access for the selected app. Phone reports can require Local Network access on the Mac and iPhone. Notifications are optional.

### Check what is still missing

Run `redline doctor` from your app's project folder after installing, after an update, or when reports do not arrive. Use `--project <folder>` to select another project, and `--agent claude` or `--agent codex` to check a specific destination. By default, one working agent is enough. If this terminal cannot find `redline`, use `~/.local/bin/redline doctor` first.

Doctor checks the Mac requirements for your first report:

- The Redline Mac app is installed and running.
- Redline can read the project's app targets, including their build-settings files.
- Redline can write, read and remove a temporary file in its report inbox.
- Redline can start its Bonjour discovery operation, which requires Local Network access.
- A chat whose project builds the app is available through Codex's delivery handshake or a running Claude Code session's socket. A chat in another checkout of the same app counts too, just as it does in the report's chat picker. Connection failures are reported separately from a missing project chat.

File and network checks run inside the Redline Mac app, using that app's access. They do not borrow Terminal's permissions. Doctor creates and removes a temporary storage probe; it does not contact an iOS app, submit a report, send a chat message, change agent settings, or install anything. macOS may show an access prompt during a check. Allow it and rerun doctor. If access is blocked, doctor gives the relevant setting or file-access fix. An unavailable check stays incomplete.

Completed checks show a green check mark and **Done**; missing or incomplete steps show a red x and **Incomplete**, with an action. Notifications, login at startup and device connection are excluded.

Piped output keeps the marks and labels without color codes. Set `NO_COLOR=1` to disable color in a terminal.

Doctor exits with `1` when a Mac requirement is incomplete and `0` when its Mac checks pass. It checks Mac setup; it does not verify iOS app integration, iOS permissions or report delivery. Once the Mac checks pass, send a note from your Debug app.

## Send from another network with Tailscale

Install Tailscale on the Mac and on the iPhone, and sign in to the same account on both. There is nothing to set in Redline: it finds the Mac's Tailscale address by itself and gives it to the build with the Mac's other addresses. Connections then says "Apps reach it at 192.168.1.24 and over Tailscale". Redline does not install or configure Tailscale.

Open **Connections** and look under **Tailscale**. "Set up Tailscale" opens a window with three steps, each marked done by what Redline sees:

1. **Tailscale on this Mac.** "Download for Mac" downloads Tailscale's standalone app, which Tailscale recommends; the Mac App Store has the other version. The step is done once the Mac has a Tailscale address.
2. **Tailscale on your iPhone.** Scan the QR code with the iPhone's camera to open Tailscale in the App Store, then sign in with the same account. Redline makes the code on the Mac from Tailscale's App Store link. A hint says whether Tailscale on the Mac lists an iPhone on your account and whether it is online. The hint comes from `tailscale status --json`, whose format Tailscale says can change, so it only picks the fix to suggest.
3. **Check from your app.** "Check" opens your app on the iPhone over Xcode's device link, so the iPhone must be on the cable or the Mac's Wi-Fi, and unlocked. The app connects to the Mac's Tailscale address, which only Tailscale carries, and proves it reached Redline. The app shows the result, and the setup window and **Connections** show the result for each iPhone. When the check fails, the window shows the most likely fix: turn Tailscale on, sign in to the same account, unlock the iPhone, or update the Redline package in an app too old to check. A report that came over Tailscale also counts as a pass.

Redline gives the build the address over Xcode's device link, so the iPhone must be near the Mac once after Tailscale connects: on the cable or on the same Wi-Fi. A build installed later also needs that once. Keep the Mac awake with Redline running. The build tries the Mac's local addresses and its Tailscale address at the same time and uses the first that answers, so a send takes no longer at home or away. If none answers, the report stays on the iPhone, and the build retries it on launch, on return to the foreground and with the next Send. A report that came over Tailscale says "over Tailscale" in **Reports**. Xcode's device link doesn't work over Tailscale, so **Connections** shows an iPhone that is away as "Away, sends over Tailscale" once a report has come that way, and a new build can't be installed on it until it is back.

Redline's own connection isn't encrypted. Over Tailscale, Tailscale's tunnel encrypts it; don't open Redline's port with Tailscale Funnel or any other public address. The build and Redline still prove to each other that they hold the build's token before a report is sent.

## Where reports go

A report goes to the session you picked in Send to. With no pick, Redline uses the build's worktree, found from the `#filePath` that `.redline()` captures at compile time:

- **One session works there:** the report goes to it.
- **No session works there:** Redline starts a new one.
- **Several sessions work there, or the worktree isn't on this Mac**, such as for a build made on another Mac: the report waits in the inbox until a session takes it (see [Troubleshooting](#troubleshooting)).

**New sessions.** Redline creates a worktree from your repository's main branch, on a branch named `report/<report ID>`, and starts the session there. A new Codex session uses `codex exec` in a read-only sandbox only to create the chat, then releases it before the Codex app opens it and receives the report with its snapshots. Without the Codex app, the command looks into the report before opening the session in Terminal. A new Claude Code session opens in the Claude app and receives the report there, with your usual permission settings. Without its agent's app, a new session opens in Terminal.

- A new session starts from main, not from the build's branch. When the build's worktree isn't on main, the picker says so under New chat, such as "Built from feature/growth-card. A new chat starts from main." If the bug exists only on that branch, pick that branch's session instead.
- With no pick, Redline uses the agent you last used for this bundle ID, or else the first agent that can start a session. Picking New chat lets you choose the agent, and later reports with that pick go to the same session. Picking New chat again starts another.
- A new session needs its agent's command, `claude` or `codex`, and a main branch to start from. When no session can start, the report waits in the inbox.

**How each agent receives a report.**

- **Claude Code.** The report starts a turn in the session, even when it is idle. If the session has closed, Redline first resumes it with `claude --resume`, in the Claude app or in Terminal.
- **Codex.** Redline tries to start a turn through the Codex app. If Codex is unavailable, the optional **Report delivery** hook can add the report to your next message in that session. Redline uses an unpublished interface to reach the Codex app, so a Codex update can interrupt direct delivery.

## What compiles into your build

- **Debug builds only.** `Package.swift` defines the kit's `REDLINE` compile flag for the Debug configuration only. Release builds, including TestFlight and App Store builds, get an empty module: `.redline()` returns the view unchanged, and your source file path isn't kept in the binary.
- **A private API, in Debug only.** SwiftUI builds its accessibility tree only while an assistive technology is connected. To read accessibility labels and roles, the kit enables the automation mode XCUITest uses, through the private function `AXSSetAutomationEnabled`, resolved with `dlsym` at run time. Release builds don't contain it.
- **No Mac code.** The `redline` executable, which `Redline.app` wraps, is a separate product in the same package. Your app target links only the `Redline` library.

## Privacy and security

- **Local network, or your own Tailscale.** Redline has no cloud service and no account. An iPhone sends reports to your Mac over your local network, on TCP port 47361, or over [Tailscale](#send-from-another-network-with-tailscale) when both have it. On a simulator, Redline copies them out of the data container on the same Mac. To fill Send to, Redline sends the build the sessions that work on its bundle ID (titles, folder names and last activity) and the branch of its worktree.
- **Plain TCP, with a token per iPhone and bundle ID.** The connection isn't encrypted, so others on your local network could read a report in transit; over Tailscale, its tunnel encrypts it. Redline generates a random token for each bundle ID on each iPhone and writes it to the data container over Xcode's device link, which only a Mac paired with that iPhone can use. Both sides prove they hold the token with an HMAC-SHA256 challenge-response, so the token itself never crosses the network. The build sends reports only to the Mac that set it up, and Redline rejects anything else. Tokens live in `~/Library/Application Support/Redline/hub/tokens.json`, with mode 0600.
- **Internet use.** Redline checks GitHub for updates and fetches your repository’s main branch when creating a worktree for a new chat. Xcode may download project dependencies or a simulator runtime you select. The bundled demo uses the local package. Agents use the network as they normally do.
- **Where reports are kept.** On the device, in the data container under `Library/Application Support/Redline`. The build keeps every report the Mac hasn't confirmed, plus the 20 newest confirmed ones. On the Mac, in `~/Library/Application Support/Redline/inbox`, never deleted automatically. A new Claude Code session also gets a copy of its report in its worktree's `.redline` folder, which git ignores.
- **What your agent sees.** A delivered report enters the session's context like any other message. Snapshots show whatever was on screen, so don't annotate screens with personal data you don't want in a session.

## Installation details

### What the installer changes

The installer is safe to rerun and never runs `sudo`. When a step needs you first, such as accepting the Xcode license, it stops and prints the command. Run it, then rerun the installer.

- Installs the `redline` command in `~/.local/bin`. If that folder isn't on your `PATH`, it adds a line to `~/.zprofile` for zsh. For other shells, the checklist gives the line to add.
- Installs `Redline.app` in `~/Applications`. It bundles the recipe demo and matching package. Leave the app there.
- Keeps its source and build cache in `~/Library/Caches/Redline`, and its log, reports and settings in `~/Library/Application Support/Redline`.
- With `--goal` or `--project`, saves the requested task for Quick setup. This does not run your app or edit the project.
- With `--login`, registers a login item in `~/Library/LaunchAgents/com.agentredline.hub.plist`. Ordinary updates preserve your login settings.
- With `--setup-agents`, checks the Claude Code command and registers Redline’s MCP server for Claude Code. It adds the **Report delivery** hook for Codex when installed. In an interactive terminal it may update the Claude Code command and ask whether to allow `redline update` without a prompt. You can decline. The installer also migrates integrations when replacing its command from before the rename.

The installer ends with a checklist, each item marked Done, Needs you, Optional, Later or Skipped, and saves it to `~/Library/Application Support/Redline/install-report.txt`.

## Update and uninstall

### Update

Update the Mac first, then your projects. An older Redline on the Mac still delivers reports from a newer kit, but may not read them fully.

- **Mac.** Redline updates itself. The desktop app looks for a newer release when it starts and once a day, and also when a build sends a newer kit than the Mac has. It then runs `redline update` in the background, which rebuilds and restarts Redline. The output is in `~/Library/Application Support/Redline/hub/update.log`.

  To update now, run `redline update`, or ask your agent to "update Redline". It installs the latest release the same way the installer does, asks nothing, and changes no settings that aren't Redline's. Rerunning your install command also works; with npx, request `@latest`, or npx may reuse its cached copy:

  ```sh
  npx agent-redline-ios@latest
  ```

- **Project with in-app reports.** If the package rule limits Redline to 0.1.x or 0.2.x, change it to **Up to Next Minor Version** from **0.3.0**. In Xcode, choose File > Packages > Update to Latest Package Versions, then rebuild. Simulator-only projects need no change.

### Uninstall

Run either command:

```sh
npx agent-redline-ios uninstall
```

```sh
(f="$(mktemp)" && trap 'rm -f "$f"' EXIT && curl -fsSL https://raw.githubusercontent.com/mericksters13/agent-redline-ios/main/install.sh -o "$f" && bash "$f" uninstall)
```

Uninstalling removes the `redline` command, `Redline.app`, the login item, Redline's hooks and MCP entry, the line it added to `~/.zprofile`, and its cache in `~/Library/Caches/Redline`. The checklist lists anything it couldn't remove. Other tools' hooks and MCP servers stay, as do:

- your reports and retained run files in `~/Library/Application Support/Redline` and the dedicated simulators in Xcode
- the `.before-redline` backups, next to the files they copied
- the worktrees and `report/` branches made for new sessions, and the line Redline added to each repository's `.git/info/exclude`

If you added the kit, remove the `.redline()` call and the package.

## Troubleshooting

Start with `redline status` and the dashboard. Both show each iPhone's state and the reports in the inbox. Redline logs to `~/Library/Application Support/Redline/hub/hub.log`.

**The build shows "Saved on this iPhone. Couldn't reach the Mac".**
The build couldn't connect to Redline: Redline isn't running, the Mac is asleep or on a different network from the iPhone without [Tailscale](#send-from-another-network-with-tailscale) connected on both, or the build's Local Network access is off (turn it on in Settings > Privacy & Security > Local Network). The report stays on the iPhone, and the build retries it on launch, on return to the foreground and with the next Send. `redline status` shows the addresses builds use to reach the Mac.

**Connections shows an iPhone as Not reachable.**
Redline couldn't reach the iPhone over Xcode's device link: it is asleep, out of range or on a different network. Wake it. Redline keeps retrying, and retries immediately when the iPhone wakes.

**The build shows "Not on the Mac yet: no Mac has set up this app", or Connections shows No watched app installed.**
Open **Send a report** or **Use my iPhone** and choose the correct project chat. On an iPhone, choose **Connect iPhone** and confirm that Xcode can reach the phone. Run the Debug build and choose **Check again** if necessary. Check that the installed app uses the same bundle identifier as the chosen target.

**Annotate mode says "SwiftUI elements may not be pickable".**
The kit couldn't enable the automation mode SwiftUI needs (see [What compiles into your build](#what-compiles-into-your-build)), most likely because this iOS version removed the private function it uses. You can still select UIKit views, and the capture button still attaches a snapshot of the whole screen.

**macOS asks about your Documents folder again after you update Redline.**
The installer signs Redline with your Apple Development certificate when it can use one. Without one, Redline is signed ad hoc, so macOS may ask again after each rebuild. Allow it.

**Reports for a Codex session wait for your next message.**
The Codex app isn't installed, isn't running or doesn't respond. The Agents section in Connections says which. Open the Codex app. If it still doesn't respond after you reopen it, a Codex update may have changed how Redline reaches it: [update Redline](#update). If reports never arrive at all, open `/hooks` in Codex and trust "Report delivery". If you installed Codex after Redline, run `~/.local/bin/redline setup`.

**A notification says to run `claude auth login`.**
The report needs a new Claude Code session, or a closed one resumed, and the `claude` command, which does that, isn't signed in or is too old for the Claude app. Open sessions don't need it. The report waits in the inbox, and Redline delivers it once the command is ready. Click **Sign in** or **Update** under **Connections**. Redline opens Terminal running `claude auth login` or `claude update`, and you finish signing in in your browser. Redline never sees your sign-in. You can also run the command yourself.

**A report waits in the inbox.**
Check **Reports** for the reason. For example, several chats may be working in the same checkout. Pick the intended chat in **Send to** for the next report. To collect a waiting report, ask a chat to run `redline check` in the project folder. Claude Code chats with the Redline MCP server can also use `check_messages`.

**"Couldn't find devicectl."**
Install Xcode and select it: `sudo xcode-select -s /Applications/Xcode.app`.

## Command reference

| Command | What it does |
|---|---|
| `redline doctor [--project <folder>] [--agent claude \| codex]` | Checks the Mac requirements for a first report and lists missing steps with actions. |
| `redline sim help` | Lists the commands for [local simulator runs](docs/SIMULATOR-RUNS.md). |
| `redline status` | Shows whether Redline is running, the bundle IDs it accepts, the addresses and port builds connect to, each iPhone's state and the inbox. |
| `redline check` | Prints the reports waiting for this project's bundle IDs. Printing claims them, so no other session receives them. |
| `redline wait` | Waits for the next report for this project's bundle IDs, then prints it. |
| `redline setup` | Checks the `claude` command, adds the Codex hook, and asks once whether Claude Code may run `redline update` without asking. With `--no-input`, or without a terminal, it lists the commands for you to run instead of running them. |
| `redline update` | Installs the latest release when it is newer than the installed one, the same way the installer does. Asks nothing and changes no settings that aren't Redline's. |
| `redline remove` | Removes Redline's hooks and its Claude Code permission rule. Other hooks and rules stay. |
| `redline mcp` | Runs the MCP server for Claude Code sessions, with the `check_messages` and `wait_for_message` tools. |
| `redline hub` | Runs Redline without the desktop app. |
| `redline app` | Runs the desktop app, as opening `Redline.app` does. |

`check`, `wait` and `mcp` take `--project <folder>`, and `--app <bundle ID>` when the bundle ID can't be read from the project. `hub` and `app` take `--app <bundle ID>` to accept reports for a bundle ID no session works on.

## Contributing

[CONTRIBUTING.md](CONTRIBUTING.md) covers building, testing, installing your own checkout and sending a change. [docs/CODE_STYLE.md](docs/CODE_STYLE.md) sets the code style.

## Acknowledgements

The kit's accessibility tree traversal and its automation switch follow the approach of [AnnotateKit](https://github.com/Connected-Mate/AnnotateKit) (MIT).

## License

Redline is released under the [MIT License](LICENSE).
