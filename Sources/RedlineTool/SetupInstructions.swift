#if os(macOS)
import AppKit
import SwiftUI

struct SetupInstructions: View {
    let manual: Bool
    @State private var showCommands = false
    @State private var showRules = false

    static let rules = """
        ## Simulator runs

        \(VerificationHook.instructions)

        Use Redline for simulator work in this project. Check redline sim catalog and redline sim status first. Reuse matching managed simulators. Ask before creating a simulator, changing limits or using another tool.

        Use redline sim run with a unique request ID and a session name. Request one device or a pair per run. Use separate runs for three or more devices. If queued, wait with the same request. Use only the devices returned for a running job. Leave personal simulators alone.

        Finish each run with redline sim finish and check the reset result. Report any failures. End the session with redline sim end after all its jobs finish.
        """

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if manual {
                VStack(spacing: 0) {
                    HStack {
                        RunDetail("1. Check your simulators", "Reuse managed devices. Create only missing models.")
                        Button("Command reference") { showCommands = true }.runButton()
                    }
                    Divider()
                    RunDetail(
                        "2. Start a run from your project",
                        "Use a session name and a unique request ID. Request an iPhone and Watch together for a paired run."
                    )
                    Divider()
                    RunDetail(
                        "3. Finish the run",
                        "Check that each simulator resets. End the session separately to clean up registered files if enabled."
                    )
                }.runGroup()
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("Optional setup prompt").font(.headline)
                        Spacer()
                        SetupCopyButton(title: "Copy prompt", text: RunWorkflow.prompt, primary: false)
                    }
                    Text(RunWorkflow.prompt).font(.system(size: 14)).lineSpacing(3).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Divider()
                    Text("Connected agents get routing instructions automatically. Use this prompt for manual setup.")
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 17).runGroup()
            }
            HStack {
                RunDetail("Project instructions", "Optional rules for future chats. Agents can still use other tools.")
                Button("View instructions") { showRules = true }.runButton()
            }.runGroup()
        }
        .sheet(isPresented: $showRules) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Project instructions").font(.title2.bold())
                Text(
                    "Add this section to AGENTS.md for Codex or CLAUDE.md for Claude Code. Keep your existing rules. Redline does not write to your project."
                )
                Text(Self.rules).textSelection(.enabled).lineSpacing(4).padding().runSurface()
                HStack {
                    Spacer()
                    Button("Done") { showRules = false }.keyboardShortcut(.cancelAction)
                    SetupCopyButton(title: "Copy instructions", text: Self.rules, primary: true)
                }
            }.frame(width: 560).padding(24)
        }
        .sheet(isPresented: $showCommands) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Command reference").font(.title2.bold())
                Text("Run these commands in your project folder. Use a separate request ID for each job.")
                ScrollView {
                    Text(SimulatorCommand.help).font(.body.monospaced()).textSelection(.enabled)
                        .padding().frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 304).background(.quaternary, in: .rect(cornerRadius: 8))
                HStack {
                    Spacer()
                    Button("Done") { showCommands = false }.keyboardShortcut(.cancelAction)
                }
            }.frame(width: 686).padding(24)
        }
    }

}

struct SetupCopyButton: View {
    let title: String
    let text: String
    let primary: Bool
    @State private var copied = false
    @State private var copyFailed = false

    var body: some View {
        Button {
            let board = NSPasteboard.general
            board.clearContents()
            copyFailed = !board.setString(text, forType: .string)
            copied = true
        } label: {
            Label {
                Text(copied ? (copyFailed ? "Copy failed" : "Copied") : title)
            } icon: {
                if copied && !copyFailed { Image(systemName: "checkmark") } else { RunIcon.copy }
            }
        }.runButton(primary: primary)
            .task(id: copied) {
                guard copied else { return }
                do { try await Task.sleep(for: .seconds(1.6)) } catch { return }
                copied = false
            }
    }
}
#endif
