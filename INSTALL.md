# Installing Redline: instructions for coding agents

This file is for a coding agent, such as Claude Code or Codex, that a user asked to "install Redline and add it to this app", or to "update Redline" (see [Updating Redline](#updating-redline)). Follow the steps in order. The user's own guide is the [README](https://github.com/mericksters13/agent-redline-ios#readme).

Redline has two parts: a Mac side (the `redline` command and the `Redline.app` desktop app) that one installer sets up, and a Swift package, `Redline`, that goes into the user's iOS app with one line, `.redline()`.

### If the user only needs simulator runs

Install the Mac app and command using step 1. Leave the iOS project unchanged. Open Redline and select **Agent workflow > Guided setup**. Check `redline sim catalog` and `redline sim status` before creating any devices. Use the [simulator guide](docs/SIMULATOR-RUNS.md) for reservations, paired runs and cleanup.

Use the remaining project steps only when the user asks for in-app reports. The setup prompt and optional project instructions do not force other tools to use Redline.

## Rules

- **The user's request is the approval.** "Install Redline" or "update Redline" approves running Redline's installer on this Mac. You run it; you don't hand it to the user, unless your own safety check refuses to run it (see step 1).
- **Never ask for, type or handle credentials.** Signing in the `claude` command (`claude auth login`) and trusting the Codex hook are the user's to do.
- **Never run `sudo`.** When the installer stops with a `sudo` command, give that command to the user, then run the installer again once they say it's done.
- **Never add the Claude Code permission rule yourself.** The installer and `redline setup` ask the user, in their own terminal, whether Claude Code may run `redline update` without asking. Don't edit `~/.claude/settings.json` or answer that question for them.
- **Don't run the installer as root**, and don't pass it `--no-start`: that option is for tests and CI.
- **Change only what these steps name** in the user's project: the package dependency and the `.redline()` line. No Info.plist keys, permissions, build settings or build phases are needed.

## 1. Run the Mac installer

Before changing anything, say which of these tasks the user requested. For in-app reports, find the app first (step 2).

- install the Mac side (the `redline` command and the Redline desktop app), which builds from source with Xcode, so the first run takes a few minutes;
- only for in-app reports, add the `Redline` package to the app target and `.redline()` to the root view.

Then run the installer in the background, since it can take longer than a foreground command may run:

```sh
npx --yes agent-redline-ios@latest --no-input
```

`npx` needs Node.js 18 or later. Without it, run this instead, which downloads the same installer and runs it only when the download worked:

```sh
(f="$(mktemp)" && trap 'rm -f "$f"' EXIT && curl -fsSL https://raw.githubusercontent.com/mericksters13/agent-redline-ios/main/install.sh -o "$f" && bash "$f" --no-input)
```

For in-app reports, continue with steps 2 to 5 while the installer runs. For simulator runs alone, skip those steps. In both cases, check the result below when the installer exits.

**If your safety check refuses to run it**, such as Claude Code's auto mode blocking a command that downloads and runs code, don't try another way around the check. Give the user the command to run in their own terminal (`npx agent-redline-ios`, or the curl command above without `--no-input`), say why, and carry on with steps 2 to 5. Then check the result the same way, once they say it finished.

**Checking it finished.** The installer writes `~/Library/Application Support/Redline/install-report.txt`. An install that stops while replacing the earlier version, Agentic Debugging, writes it to `~/Library/Caches/Redline/install-report.txt` instead, so check both and use the newer. A report counts only when the file was modified after the installer started: compare its modification time, to the second (`stat -f '%Sm' -t '%Y-%m-%d %H:%M:%S' <file>`), with the time you started it. An older report is from an earlier run.

- It worked when the report starts with `Redline install checklist`. Items marked Needs you, Optional or Later don't mean it failed.
- It stopped when the report starts with `Redline is not installed.`: the Stopped line names the problem and its one fix. When the fix is yours to make, make it and run the installer again. When it needs `sudo`, such as `sudo xcodebuild -license accept`, or the App Store, give the user the fix, and run the installer again once they say it's done.

## Updating Redline

When the user asks you to update Redline, run this in the background and wait for it to exit:

```sh
redline update
```

It installs the latest release when it is newer than the installed one, the same way the installer does, and changes no settings that aren't Redline's. It prints the installer's checklist, which it also saves to `install-report.txt`. If `redline` isn't on `PATH` yet, run `~/.local/bin/redline update`. If Redline isn't installed, follow step 1 instead.

When the user has allowed it in `redline setup`, Claude Code runs `redline update` without a permission prompt. Otherwise Claude Code may ask the user first; if your safety check refuses the command, give it to the user to run. The desktop app also updates itself once a day, so an update is rarely needed by hand.

If the user also wants to upgrade the Swift package, look for a dependency limited to 0.1.x or 0.2.x. Change its minimum to `0.3.0` with the same up-to-next-minor rule, resolve dependencies and rebuild the Debug app. Updating the Mac alone leaves the project unchanged.

## 2. Find the app's project

Look in the user's project folder for, in this order:

| Found | Project type |
|---|---|
| `project.yml` | XcodeGen |
| `Project.swift` or a `Tuist/` folder | Tuist |
| `*.xcodeproj` (with or without an `*.xcworkspace`) | Plain Xcode project |
| Only a `Package.swift` with an iOS app product | Swift package app |

Find the iOS app target and its `@main` `App` struct. Redline needs an app that targets iOS 18 or later and uses SwiftUI. If the deployment target is older, or the app has no SwiftUI root view, stop and tell the user rather than changing the deployment target.

The package details, for every project type:

- URL: `https://github.com/mericksters13/agent-redline-ios.git`
- Version: up to the next minor version from `0.3.0`, so 0.4.0 requires a deliberate upgrade
- Product: `Redline`; package identity: `agent-redline-ios`

## 3. Add the package to the app target

### XcodeGen (`project.yml`)

Add the package and the dependency, then regenerate the project:

```yaml
packages:
  Redline:
    url: https://github.com/mericksters13/agent-redline-ios.git
    minorVersion: 0.3.0
targets:
  YourApp:
    dependencies:
      - package: Redline
        product: Redline
```

```sh
xcodegen generate
```

Merge these into the existing `packages:` and the app target's `dependencies:`; don't add second copies of those keys.

### Tuist

If the project lists its packages in `Tuist/Package.swift`, add the dependency there:

```swift
.package(url: "https://github.com/mericksters13/agent-redline-ios.git", .upToNextMinor(from: "0.3.0")),
```

and add `.external(name: "Redline")` to the app target's `dependencies` in `Project.swift`. Then:

```sh
tuist install
tuist generate --no-open
```

If the project lists packages in `Project.swift` instead, add `.remote(url: "https://github.com/mericksters13/agent-redline-ios.git", requirement: .upToNextMinor(from: "0.3.0"))` to its `packages:` and `.package(product: "Redline")` to the app target's dependencies, then run `tuist generate --no-open`.

### Swift package app (`Package.swift`)

```swift
.package(url: "https://github.com/mericksters13/agent-redline-ios.git", .upToNextMinor(from: "0.3.0"))
// in the app target's dependencies:
.product(name: "Redline", package: "agent-redline-ios")
```

### Plain Xcode project (`.xcodeproj`)

Adding a package means editing `project.pbxproj`, which Xcode normally writes itself. A mistake there can stop the project from opening. Work like this:

1. If the project folder is a git repository, check that `project.pbxproj` has no uncommitted changes, so your edit can be undone with `git checkout -- <path>/project.pbxproj`. Otherwise copy the file first.
2. If the `xcodeproj` Ruby gem is installed (`gem list xcodeproj`), use it to add the package; it writes the file the way Xcode does. Otherwise edit the file by hand. You need three new objects, each with a new unique 24-character hexadecimal ID: an `XCRemoteSwiftPackageReference` (the URL, with `requirement = { kind = upToNextMinorVersion; minimumVersion = 0.3.0; }`), an `XCSwiftPackageProductDependency` (`package` set to that reference, `productName = Redline`), and a `PBXBuildFile` with `productRef` set to the product dependency. Then add the reference to the project's `packageReferences`, the product dependency to the app target's `packageProductDependencies`, and the build file to the `files` of the app target's Frameworks build phase.
3. Check the result: `xcodebuild -list -project <App>.xcodeproj` must succeed, and so must the build in step 5.
4. If anything fails, or you are not confident in the edit, restore the file and ask the user to add the package in Xcode instead: File > Add Package Dependencies, enter `https://github.com/mericksters13/agent-redline-ios.git`, choose Up to Next Minor Version from `0.3.0`, and add the `Redline` library to the app target. Tell them you will do the rest when they are done.

## 4. Add `.redline()` to the root view

In the file with the app's `@main` `App` struct, import Redline and add `.redline()` to the root view inside `WindowGroup`:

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

Don't wrap it in `#if DEBUG`: in Release builds `.redline()` returns the view unchanged and the package compiles to an empty module. Add it once, on the outermost view of the main window.

## 5. Build Debug to confirm

Build the app's scheme in Debug for the simulator, with `-project` or `-workspace` as the project uses:

```sh
xcodebuild -scheme <AppScheme> -configuration Debug -destination 'generic/platform=iOS Simulator' build
```

If the project has its own build instructions (a Makefile, a script, or rules in its `AGENTS.md` or `CLAUDE.md`), follow those instead. Fix any error that comes from your change. You don't need to run the app.

## 6. Tell the user what is left

End with a short message that gives only the steps the user must take, each with its exact command or click:

1. Every **Needs you** item from the installer's checklist (`install-report.txt`). These are typically:
   - `claude update`, when the `claude` command is too old for the Claude app.
   - In Codex, open `/hooks` and trust "Report delivery".
   - Open a new terminal window, when the installer added `~/.local/bin` to `PATH`.
2. The **Optional** item, when the checklist has it: to let Claude Code update Redline without asking, the user runs `~/.local/bin/redline setup` in their own terminal and answers yes.
3. Start a new Claude Code chat in the project, or restart this one: a chat loads Redline's MCP server when it starts. A Codex chat registers the next time the user sends it a message.
4. Allow Redline's macOS prompts: Local Network and, when projects are there, Documents access. If Local Network was denied, enable Redline in System Settings > Privacy & Security > Local Network. Notifications are optional.
5. Run the Debug build on a simulator or a physical iPhone. For an iPhone, pair it with Xcode, accept trust prompts, and enable Developer Mode in Settings > Privacy & Security; restart and confirm Enable. Keep it on the Mac's local network and allow the app's Local Network prompt. If denied, enable the app in Settings > Privacy & Security > Local Network. Redline finds the first install on the iPhone by itself, within two minutes of Xcode's build.
6. Tap the floating Redline button, tap an element, write a note and tap Send. The first time, pick this chat in Send to. Confirm the note and snapshot arrive; neither the installer checklist nor doctor proves delivery.

Before you send that message, run `redline doctor --project <app-project-folder>` yourself (or `~/.local/bin/redline doctor` if PATH is not ready). It checks the running Mac app, project access, report storage, Local Network access and a chat for the app, including chats in other checkouts. Fix the **Incomplete** items you can, rerun doctor after each fix, and pass on the rest. For a macOS permission prompt, tell the user which access Redline needs and let them approve it; an agent cannot grant that access. Exit `0` means the Mac checks passed; exit `1` means a step remains. Doctor uses a temporary storage probe without changing agent settings, contacting an iOS app or sending a report.

Don't list `claude auth login`. Open chats take reports without it. When a report needs a new or closed Claude Code chat, Redline asks the user to run it, and the report waits until then.

If the installer stopped, or the user still has to run it because your safety check refused it, say that first, with the command or the fix.

To remove Redline later, the user runs `npx agent-redline-ios uninstall`. Saved reports stay in `~/Library/Application Support/Redline`.
