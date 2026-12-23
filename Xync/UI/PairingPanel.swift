import AppKit
import XyncCore
import SwiftUI

/// Floating window with the 6-digit code, shown even when the menu bar popover is closed.
@MainActor
final class PairingPanelController: NSObject, NSWindowDelegate {
    private var panel: NSPanel?
    private var shownFor: UUID?
    private var rejectPrompt: ((UUID) -> Void)?

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // Closing the title bar must release the code, just like the Cancel button.
        if sender === panel, let shownFor { rejectPrompt?(shownFor) }
        return true
    }

    /// `confirm` / `reject` get the connection id of the code the panel shows (§4.8).
    func show(prompt: XyncState.PairingPrompt?, confirm: @escaping (UUID) -> Void, reject: @escaping (UUID) -> Void) {
        guard let prompt else {
            panel?.close(); panel = nil; shownFor = nil; rejectPrompt = nil
            return
        }
        rejectPrompt = reject
        let view = PairingView(prompt: prompt, confirm: confirm, reject: reject)
        if let panel, shownFor == prompt.connectionId {
            (panel.contentView as? FirstClickHostingView<PairingView>)?.rootView = view
            return
        }
        panel?.close()
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 280),
                        styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        p.title = "Connect phone"
        p.delegate = self
        p.titlebarAppearsTransparent = true
        p.isReleasedWhenClosed = false
        p.level = .floating
        p.contentView = FirstClickHostingView(rootView: view)
        p.center()
        NSApp.activate()
        p.makeKeyAndOrderFront(nil)
        p.orderFrontRegardless()
        panel = p
        shownFor = prompt.connectionId
    }
}

struct PairingView: View {
    let prompt: XyncState.PairingPrompt
    let confirm: (UUID) -> Void
    let reject: (UUID) -> Void

    var body: some View {
        VStack(spacing: 14) {
            Text("Connect \(prompt.phoneName)?").font(.title3.weight(.semibold)).lineLimit(1)
            Text("Make sure your phone shows the same number:").font(.callout).foregroundStyle(.secondary)
            Text(String(prompt.code.prefix(3)) + " " + String(prompt.code.suffix(3)))
                .font(.system(size: 40, weight: .bold, design: .monospaced))
                .padding(.horizontal, 22).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.accentColor.opacity(0.18)))
            Text(prompt.localConfirmed && !prompt.phoneConfirmed ? "Now tap \u{201C}Yes, connect\u{201D} on your phone…"
                 : prompt.phoneConfirmed && !prompt.localConfirmed ? "Your phone said yes. Click Connect if the numbers match."
                 : "Only connect if the numbers match. This keeps strangers out.")
                .font(.caption).foregroundStyle(.secondary)
            if prompt.othersTried > 0 {
                Label("Another device also tried to connect. If this isn\u{2019}t the number on your phone, click Cancel.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange).multilineTextAlignment(.center)
            }
            HStack {
                Button("Cancel", role: .cancel) { reject(prompt.connectionId) }
                Button("Connect") { confirm(prompt.connectionId) }.keyboardShortcut(.defaultAction).disabled(prompt.localConfirmed)
            }
        }
        .padding(24)
        .frame(width: 360)
    }
}

/// Buttons react to the first click even when the (menu bar) app isn't active yet.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
