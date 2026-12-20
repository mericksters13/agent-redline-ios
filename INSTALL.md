# Installing Redline for the user's task

Use these instructions when a user asks a coding agent to install or [update Redline](#updating-redline). The [README](https://github.com/mericksters13/agent-redline-ios#readme) is the guide for users.

A fresh install sets up the Mac app, the `redline` command and a local demo. It opens **Quick setup** in the foreground. By default it leaves agent settings, login items and the iOS project alone. Updates keep existing connections.

## Choose the task

Append the matching options to the installer command below. Run it from the project folder when using `.`, or supply a quoted path to a folder, project or workspace. Leave the options out if the user only asked to install Redline.

| The user wants to | Installer options |
|---|---|
| Try the bundled demo | `--goal demo` |
| Run an app in Simulator | `--goal run --project .` |
| Run on two devices | `--goal pair --project .` |
| Send an in-app report from Simulator | `--goal report --project .` |
| Send an in-app report from an iPhone | `--goal phone --project .` |
| Connect an agent for automatic tracking | `--goal track` |
| Manage cleanup | `--goal clean` |

These choices select a task. They do not authorize a build, file change, download or report. For simulator runs, leave the app code unchanged. Check `redline sim catalog` and `redline sim status` before creating devices. See the [simulator guide](docs/SIMULATOR-RUNS.md).

Use `--login` only when the user asks to start Redline at login. Use `--setup-agents` only when they request the Codex report hook and Claude Code MCP server. This is separate from automatic tracking. The user can choose a single agent in **Connect an agent**.

## Rules

- **The user's request is the approval.** "Install Redline" or "update Redline" approves running Redline's installer on this Mac. You run it; you don't hand it to the user, unless your own safety check refuses to run it (see step 1).
- **Never ask for, type or handle credentials.** Signing in the `claude` command (`claude auth login`) and trusting the Codex hook are the user's to do.
- **Never run `sudo`.** When the installer stops with a `sudo` command, give that command to the user, then run the installer again once they say it's done.
- **Never add the Claude Code permission rule yourself.** Only the user can approve automatic updates in `redline setup`. Do not edit their settings or answer that question for them.
- **Don't run the installer as root**, and don't pass it `--no-start`: that option is for tests and CI.
- **Change only what these steps name** in the user's project: the package dependency and the `.redline()` line. No Info.plist keys, permissions, build settings or build phases are needed.

## 1. Run the Mac installer

Tell the user which task you are setting up. Redline builds from source with Xcode, so the first run takes a few minutes. Run the installer in the background and wait for it to exit.

For an unreleased build, run `bash install.sh --no-input` from this checkout with the options above. Use an absolute path for another project. The npm command below installs the latest published release. Version 0.3.0 predates Quick setup and the task options.

```sh
npx --yes agent-redline-ios@latest --no-input
```

`npx` needs Node.js 18 or later. Without it, run this instead, which downloads the same installer and runs it only when the download worked:

```sh
(f="$(mktemp)" && trap 'rm -f "$f"' EXIT && curl -fsSL https://raw.githubusercontent.com/mericksters13/agent-redline-ios/main/install.sh -o "$f" && bash "$f" --no-input)
```

Only in-app reports need the Swift package and `.redline()`. Quick setup previews supported project changes for the user to approve. Until a release includes **Send test**, the preview offers the bundled package in a new Redline folder beside the project. This local copy does not update automatically. Use steps 2 to 5 if the user asked you to integrate the kit directly or their project needs manual changes. Check for an existing integration first. Never edit the same files while Quick setup is applying changes.

**If your safety check refuses to run it**, do not work around the check. Explain why and give the user the installer command with the selected task to run in their own terminal. Check the result when they say it finished.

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
- The published 0.3.0 kit supports regular notes. **Send test** requires a newer kit. The bundled demo uses the kit included with your Mac build.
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

If the installer stopped, say why and give the exact fix. Otherwise, give only the next action for the selected task. Resolve any **Needs you** item you can first. Use `~/.local/bin/redline` until a new shell picks up the updated path.

- **Demo or simulator runs.** Confirm the requested app launched if you ran it. Leave chat setup and phone permissions out.
- **In-app reports.** Run `redline doctor --project <app-project-folder>` to diagnose Mac issues. Address only checks the selected route needs. Let the user choose their project chat. In the Debug app, they can tap the Redline button and an element, review the screenshot, note and recipient, then tap **Send test**. Distinguish a report saved on the Mac from a report waiting for the next message. Confirm delivery only when the note and screenshot reach the selected chat.
- **iPhone.** Check Xcode pairing and Developer Mode only for a physical device. Let the user approve device trust and Local Network access when prompted.
- **Agent connections.** Tell the user about trust only for the hooks they chose. The **Report delivery** hook in Codex supports delivery on the next message. Automatic session tracking has separate hooks. A new Claude Code chat loads the MCP server when it starts. Only ask the user to sign in when Redline requires it for the chosen chat.
- **Cleanup.** Review the proposed files with the user. Opening setup does not authorize deletion.

To remove Redline later, the user runs `npx agent-redline-ios uninstall`. Saved reports stay in `~/Library/Application Support/Redline`.
