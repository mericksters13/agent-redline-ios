#if os(macOS)
import SwiftUI

extension SimulatorProfile {
    static func preferred(in installed: [Self], managed: [ManagedSimulator]) -> Self? {
        if let existing = managed.first(where: { installed.contains($0.profile) }) { return existing.profile }
        let phones = installed.filter { $0.type.hasPrefix("iPhone-") }
        let numbered = phones.filter { $0.phoneNumber > 0 }
        return (numbered.isEmpty ? phones : numbered).max { a, b in
            if a.runtime != b.runtime {
                return a.runtime.localizedStandardCompare(b.runtime) == .orderedAscending
            }
            return a.phoneNumber < b.phoneNumber
        } ?? installed.first
    }

    private var phoneNumber: Int {
        Int(type.dropFirst("iPhone-".count).prefix(while: \.isNumber)) ?? 0
    }
}

struct SimulatorPicker: View {
    @Bindable var model: RunModel

    var body: some View {
        if let current = model.profile {
            let systems = Set(model.profiles.map(\.systemName)).sorted {
                $0.localizedStandardCompare($1) == .orderedDescending
            }
            let matches = model.profiles.filter { $0.systemName == current.systemName }
            VStack(alignment: .leading, spacing: 12) {
                Picker(
                    "Runtime",
                    selection: Binding(
                        get: { current.systemName },
                        set: { system in
                            let available = model.profiles.filter { $0.systemName == system }
                            model.profile =
                                available.first(where: { $0.type == current.type })
                                ?? SimulatorProfile.preferred(in: available, managed: model.ledger.devices)
                        }
                    )
                ) {
                    ForEach(systems, id: \.self) { Text($0) }
                }
                Picker("Model", selection: $model.profile) {
                    ForEach(matches, id: \.self) { profile in
                        let known = model.ledger.devices.contains { $0.profile == profile }
                        Text(known ? "\(profile.modelName) · Managed" : profile.modelName).tag(Optional(profile))
                    }
                }
            }
        }
    }
}
#endif
