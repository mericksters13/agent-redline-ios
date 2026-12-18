#if os(macOS)
import SwiftUI

struct RunWorkflow: View {
    let model: RunModel
    @State private var manual = false

    static let prompt = """
        Set up Redline for this project. Check Xcode with redline sim catalog. Use redline sim status to find managed simulators. Reuse matching Redline devices. Ask before creating missing ones or editing files or settings.

        Leave personal simulators alone. Request one device or a pair per run. Request an iPhone and its Watch together. Use separate runs for three or more devices. Use redline sim run and wait if busy. When done, use redline sim finish for each run. Verify each reset before ending the session with redline sim end.
        """

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("Use Redline with your agent").font(.title.weight(.semibold))
                    Spacer()
                    Button("Guided setup") { model.showingSetup = true }.runButton()
                }
                Text("Use these instructions in the project you want to run on this Mac.")
                    .foregroundStyle(.secondary).padding(.top, 7)
                Picker("Setup method", selection: $manual) {
                    Text("Use an agent").tag(false)
                    Text("Set up manually").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 267).padding(.vertical, 24)
                SetupInstructions(manual: manual)
                Text("Run management").font(.headline).padding(.top, 28).padding(.bottom, 10)
                VStack(spacing: 0) {
                    Button {
                        model.page = .runs
                    } label: {
                        HStack(spacing: 14) {
                            RunIcon.layersDetail
                            RunDetail(
                                "Simulator access",
                                "Connected agents can queue supported simulator starts automatically."
                            )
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
    }
}
#endif
