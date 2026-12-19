import AppKit
import XyncCore
import SwiftUI

/// The "Xync" window: a sidebar with the everyday pages. While it is open Xync also shows in the Dock.
struct MainWindow: View {
    @EnvironmentObject var model: AppModel

    @State private var sidebarShown = true

    private var sidebar: some View {
        List(AppModel.Section.allCases, selection: Binding(get: { model.section }, set: { if let s = $0 { model.section = s } })) { s in
            Label(s.title, systemImage: s.symbol)
                .badge(s == .messages ? model.state.sms.threads.reduce(0) { $0 + $1.unreadCount } : 0)
                .tag(s)
        }
        .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 240)
    }

    var body: some View {
        content
            .sheet(isPresented: Binding(get: { model.licenseSheet != nil }, set: { if !$0 { model.licenseSheet = nil } })) {
                LicenseSheet(license: model.license, key: model.licenseSheet ?? "")
                    .environmentObject(model)
            }
    }

    @ViewBuilder private var content: some View {
        if model.license.status.locked {
            TrialEndedView(license: model.license)
                .frame(minWidth: 760, minHeight: 500)
                .onAppear {
                    NSApp.setActivationPolicy(.regular)
                    DispatchQueue.main.async { NSApp.activate() }
                }
                .onDisappear { NSApp.setActivationPolicy(.accessory) }
        } else if model.showSetup {
            SetupWizard()
                .frame(minWidth: 760, minHeight: 560)
                .onAppear {
                    NSApp.setActivationPolicy(.regular)
                    DispatchQueue.main.async { NSApp.activate() }
                }
                .onDisappear { NSApp.setActivationPolicy(.accessory) }
        } else {
            pages.id(model.state.selectionID)
        }
    }

    private var pages: some View {
        NavigationSplitView(columnVisibility: Binding(get: { sidebarShown ? .all : .detailOnly },
                                                      set: { sidebarShown = $0 != .detailOnly })) {
            sidebar
        } detail: {
            switch model.section {
            case .home: HomePage(sidebarShown: sidebarShown)
            case .messages: MessagesPane()
            case .calls: CallsPage()
            case .contacts: ContactsPage()
            case .photos: PhotosPage(lib: model.photoLibrary)
            case .files: PhoneFilesPage()
            case .notifications: NotificationsPage()
            case .settings: SettingsPage(sidebarShown: sidebarShown)
            }
        }
        .frame(minWidth: 760, minHeight: 500)
        .background(SidebarToggleLabel(shown: sidebarShown, page: model.section))
        .onAppear {
            NSApp.setActivationPolicy(.regular)
            DispatchQueue.main.async { NSApp.activate() }
        }
        .onDisappear { NSApp.setActivationPolicy(.accessory) }
    }
}

/// macOS leaves the sidebar button labelled "Hide Sidebar" when the sidebar is already hidden.
/// This keeps its tooltip and accessibility label right.
private struct SidebarToggleLabel: NSViewRepresentable {
    let shown: Bool
    /// Switching pages refreshes the toolbar, so the label is set again.
    let page: AppModel.Section

    func makeNSView(context: Context) -> LabelView { LabelView() }

    func updateNSView(_ view: LabelView, context: Context) {
        view.text = shown ? "Hide Sidebar" : "Show Sidebar"
        // now, and again after the column animation and SwiftUI's own toolbar refreshes, which put the old label back
        for delay in [0, 0.6, 1.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak view] in view?.apply() }
        }
    }

    final class LabelView: NSView {
        var text = ""

        func apply() {
            let item = window?.toolbar?.items.first { $0.itemIdentifier.rawValue.localizedCaseInsensitiveContains("toggleSidebar") }
            item?.toolTip = text
            item?.label = text
        }
    }
}

extension AppModel.Section {
    var title: String {
        switch self {
        case .home: return "Home"
        case .messages: return "Messages"
        case .calls: return "Calls"
        case .contacts: return "Contacts"
        case .photos: return "Photos"
        case .files: return "Files"
        case .notifications: return "Notifications"
        case .settings: return "Settings"
        }
    }
    var symbol: String {
        switch self {
        case .home: return "house"
        case .messages: return "message"
        case .calls: return "phone"
        case .contacts: return "person.crop.circle"
        case .photos: return "photo.on.rectangle"
        case .files: return "folder"
        case .notifications: return "bell.badge"
        case .settings: return "gearshape"
        }
    }
}
