#if os(macOS)
import AppKit
import SwiftUI

struct RunWorkflow: View {
    let model: RunModel
    @State private var manual = false
    @State private var reference = false
    @State private var copied = false

    static let prompt = """
        Set up Redline for this project. Check Xcode with redline sim catalog. Use redline sim status to find managed simulators. Reuse matching Redline devices. Ask before creating missing ones or editing files or settings.

        Leave personal simulators alone. Reserve all required devices together, including a paired Watch if needed. Use redline sim run and wait if busy. When done, use redline sim finish for each run. Verify each reset before ending the session with redline sim end.
        """

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("Use Redline with your agent").font(.title.weight(.semibold))
                    Spacer()
                    if manual {
                        Button {
                            reference = true
                        } label: {
                            Label {
                                Text("Command reference")
                            } icon: {
                                RunIcon.command
                            }
                        }.runButton()
                    }
                }
                Text("Use these instructions in the project you want to run on this Mac.")
                    .foregroundStyle(.secondary).padding(.top, 7)
                Picker("Setup method", selection: $manual) {
                    Text("Use an agent").tag(false)
                    Text("Set up manually").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 267).padding(.vertical, 24)
                if manual { instructions } else { promptCard }
                Text("Run management").font(.headline).padding(.top, 28).padding(.bottom, 10)
                VStack(spacing: 0) {
                    Button {
                        model.page = .runs
                    } label: {
                        HStack(spacing: 14) {
                            RunIcon.layersDetail
                            RunDetail("Simulator access", "Only requests sent through Redline enter its queue.")
                            RunIcon.disclosure
                        }.contentShape(.rect)
                    }
                    Divider()
                    Button {
                        model.page = .cleanup
                    } label: {
                        HStack(spacing: 14) {
                            RunIcon.diskDetail
                            RunDetail("Automatic cleanup", "Choose when to remove builds and registered files.")
                            RunIcon.disclosure
                        }.contentShape(.rect)
                    }
                }.buttonStyle(.plain).runGroup()
            }.runColumn()
        }
        .sheet(isPresented: $reference) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Command reference").font(.title2.bold())
                Text("Run these commands in the checkout for your app. Use a separate request ID for each job.")
                ScrollView {
                    Text(SimulatorCommand.help).font(.body.monospaced()).textSelection(.enabled)
                        .padding().frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 304).background(.quaternary, in: .rect(cornerRadius: 8))
                HStack {
                    Spacer()
                    Button("Done") { reference = false }.keyboardShortcut(.cancelAction)
                }
            }.frame(width: 686).padding(24)
        }
    }

    private var promptCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Setup prompt").font(.headline)
                Spacer()
                Button {
                    let board = NSPasteboard.general
                    board.clearContents()
                    copied = board.setString(Self.prompt, forType: .string)
                    if !copied { model.error = "Could not copy the prompt. Select the text and copy it manually." }
                } label: {
                    Label {
                        Text(copied ? "Copied" : "Copy prompt")
                    } icon: {
                        if copied { Image(systemName: "checkmark") } else { RunIcon.copy }
                    }
                }.runButton(primary: true)
            }
            Text(Self.prompt).font(.system(size: 14)).lineSpacing(4).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            Text("Paste this into a project chat in Codex or Claude Code.").foregroundStyle(.secondary)
        }
        .padding(.vertical, 20).runGroup()
        .task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(for: .seconds(1.6)) } catch { return }
            copied = false
        }
    }

    private var instructions: some View {
        VStack(spacing: 0) {
            HStack {
                RunDetail(
                    "1. Check your simulators",
                    "Reuse matching Redline simulators. Create only the missing ones."
                )
                Button("Simulators") { model.page = .simulators }.runButton()
            }
            Divider()
            RunDetail(
                "2. Start the run from your project",
                "Give the agent a session name and use a unique request ID. Reserve the phone and Watch together if your app needs both."
            )
            Divider()
            RunDetail(
                "3. Finish the run",
                "Redline saves reports and resets each simulator. End the session separately to clean up registered temporary files."
            )
        }.runGroup()
    }
}
#endif
