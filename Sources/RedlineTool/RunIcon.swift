#if os(macOS)
import AppKit
import SwiftUI

/// Cache the template images once so status changes can tint the same artwork.
@MainActor
enum RunIcon {
    private static func image(_ bytes: [UInt8]) -> Image {
        guard let source = NSImage(data: Data(bytes)) else { return Image(systemName: "questionmark.square") }
        return Image(nsImage: source).renderingMode(.template)
    }

    static let layers = image(PackageResources.layers_svg)
    static let phone = image(PackageResources.phone_svg)
    static let inbox = image(PackageResources.inbox_svg)
    static let external = image(PackageResources.external_svg)
    static let terminal = image(PackageResources.terminal_svg)
    static let sliders = image(PackageResources.sliders_svg)
    static let disk = image(PackageResources.disk_svg)
    static let monitor = image(PackageResources.monitor_svg)
    static let layersTitle = image(PackageResources.layersTitle_svg)
    static let phoneSmall = image(PackageResources.phoneSmall_svg)
    static let activity = image(PackageResources.activity_svg)
    static let clock = image(PackageResources.clock_svg)
    static let alert = image(PackageResources.alert_svg)
    static let finished = image(PackageResources.finished_svg)
    static let terminalSmall = image(PackageResources.terminalSmall_svg)
    static let chevron = image(PackageResources.chevron_svg)
    static let runningSmall = image(PackageResources.runningSmall_svg)
    static let refresh = image(PackageResources.refresh_svg)
    static let link = image(PackageResources.link_svg)
    static let folder = image(PackageResources.folder_svg)
    static let archive = image(PackageResources.archive_svg)
    static let phoneTitle = image(PackageResources.phoneTitle_svg)
    static let plus = image(PackageResources.plus_svg)
    static let devicePhone = image(PackageResources.devicePhone_svg)
    static let deviceWatch = image(PackageResources.deviceWatch_svg)
    static let devicePad = image(PackageResources.devicePad_svg)
    static let alertInfo = image(PackageResources.alertInfo_svg)
    static let terminalTitle = image(PackageResources.terminalTitle_svg)
    static let copy = image(PackageResources.copy_svg)
    static let layersDetail = image(PackageResources.layersDetail_svg)
    static let disclosure = image(PackageResources.disclosure_svg)
    static let diskDetail = image(PackageResources.diskDetail_svg)
    static let command = image(PackageResources.command_svg)
    static let limitsTitle = image(PackageResources.limitsTitle_svg)
    static let phoneDetail = image(PackageResources.phoneDetail_svg)
    static let cpu = image(PackageResources.cpu_svg)
    static let diskTitle = image(PackageResources.diskTitle_svg)
    static let padDetail = image(PackageResources.padDetail_svg)
    static let warning = image(PackageResources.warning_svg)
    static let alertSmall = image(PackageResources.alertSmall_svg)
    static let finishedSmall = image(PackageResources.finishedSmall_svg)
    static let clockSmall = image(PackageResources.clockSmall_svg)
    static let watchSmall = image(PackageResources.watchSmall_svg)
    static let slidersSmall = image(PackageResources.slidersSmall_svg)
}
#endif
