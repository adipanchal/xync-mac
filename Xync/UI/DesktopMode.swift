import AppKit
import SwiftUI

/// Desktop Mode (advanced, in Settings only): the phone runs a desktop-size second display, shown in a
/// window on this Mac. Samsung phones bring up DeX there, Android 16 its desktop windowing.
/// A normal app can't create such a display, so this goes through Android's Wireless debugging:
/// the Mac pairs once with `adb pair`, then scrcpy makes the display and shows it.
@MainActor
final class DesktopMode: ObservableObject {
    static let shared = DesktopMode()

    enum Stage: Equatable {
        case checking
        /// adb or scrcpy isn't on this Mac.
        case needsTools
        /// Not paired yet; the phone's "Pair device with pairing code" service once it's open.
        case needsPairing(service: String?)
        case ready(serial: String)
        case running
    }

    @Published private(set) var stage: Stage = .checking
    @Published private(set) var busy = false
    @Published var error: String?
    private var desktop: Process?

    /// Bundled first, then the usual install places.
    static func tool(_ name: String) -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [Bundle.main.resourcePath.map { "\($0)/bin/\(name)" },
                "\(home)/Library/Application Support/Xync/bin/\(name)",
                "/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)",
                "\(home)/Library/Android/sdk/platform-tools/\(name)"]
            .compactMap { $0 }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    func refresh() async {
        guard !busy else { return }
        guard let adb = Self.tool("adb"), Self.tool("scrcpy") != nil else { stage = .needsTools; return }
        if desktop?.isRunning == true { stage = .running; return }
        if let serial = await device(adb) { stage = .ready(serial: serial); return }
        let services = await Self.run(adb, ["mdns", "services"])
        // paired before but not connected (new Wi-Fi port): adb connect brings it back
        if let connect = Self.service(services, "_adb-tls-connect") {
            _ = await Self.run(adb, ["connect", connect])
            if let serial = await device(adb) { stage = .ready(serial: serial); return }
        }
        stage = .needsPairing(service: Self.service(services, "_adb-tls-pairing"))
    }

    func pair(code: String) async {
        guard case .needsPairing(let service?) = stage, let adb = Self.tool("adb") else { return }
        busy = true
        error = nil
        let out = await Self.run(adb, ["pair", service, code.trimmingCharacters(in: .whitespaces)], timeout: 20)
        busy = false
        if out.contains("Successfully paired") {
            try? await Task.sleep(for: .seconds(1.5))
            await refresh()
        } else {
            error = out.contains("Wrong password") || out.contains("protocol fault")
                ? "That code didn't work. Check it on your phone and try again."
                : "Couldn't pair. Keep the pairing code open on your phone and try again."
        }
    }

    func open(title: String) {
        guard case .ready(let serial) = stage, let scrcpy = Self.tool("scrcpy"), let adb = Self.tool("adb") else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: scrcpy)
        p.arguments = ["-s", serial, "--new-display=1920x1080", "--window-title=\(title)", "--no-audio"]
        var env = ProcessInfo.processInfo.environment
        env["ADB"] = adb
        p.environment = env
        p.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        p.standardError = errors
        p.terminationHandler = { [weak self] proc in
            let tail = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            Task { @MainActor in
                guard let self else { return }
                self.desktop = nil
                if proc.terminationStatus != 0, proc.terminationReason == .exit, !tail.isEmpty {
                    self.error = "The desktop closed: \(tail.split(separator: "\n").last(where: { $0.contains("ERROR") }) ?? "the phone stopped it")"
                }
                await self.refresh()
            }
        }
        do {
            try p.run()
            desktop = p
            error = nil
            stage = .running
        } catch {
            self.error = "Couldn't start scrcpy: \(error.localizedDescription)"
        }
    }

    func close() { desktop?.terminate() }

    // MARK: adb

    /// A connected, authorised device: the Wi-Fi one first.
    private func device(_ adb: String) async -> String? {
        let lines = await Self.run(adb, ["devices"]).split(separator: "\n").dropFirst()
        let ready = lines.compactMap { line -> String? in
            let f = line.split(separator: "\t")
            return f.count == 2 && f[1] == "device" ? String(f[0]) : nil
        }
        return ready.first { $0.contains("_adb-tls-connect") || $0.contains(":") } ?? ready.first
    }

    /// `adb mdns services` lines are "name<TAB>_adb-tls-…._tcp<TAB>ip:port".
    private static func service(_ out: String, _ type: String) -> String? {
        out.split(separator: "\n").lazy.map { $0.split(separator: "\t") }
            .first { $0.count >= 3 && $0[1].hasPrefix(type) }.map { String($0[2]) }
    }

    private static func run(_ tool: String, _ args: [String], timeout: TimeInterval = 8) async -> String {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: tool)
                p.arguments = args
                let out = Pipe()
                p.standardOutput = out
                p.standardError = out
                do { try p.run() } catch { done.resume(returning: ""); return }
                let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                killer.cancel()
                done.resume(returning: String(data: data, encoding: .utf8) ?? "")
            }
        }
    }
}

/// Settings → Advanced. Walks through the one-time setup, then opens the desktop.
struct DesktopModeSection: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var mode = DesktopMode.shared
    @State private var code = ""

    var body: some View {
        Section {
            LabeledContent {
                trailing
            } label: {
                RowLabel(symbol: "macwindow.on.rectangle", color: .indigo, title: "Desktop Mode", beta: true)
            }
            switch mode.stage {
            case .needsTools:
                VStack(alignment: .leading, spacing: 6) {
                    Text("Desktop Mode uses scrcpy. Install it with Homebrew, then come back here:").foregroundStyle(.secondary)
                    HStack {
                        Text("brew install scrcpy").font(.system(.body, design: .monospaced)).textSelection(.enabled)
                        Spacer()
                        Button("Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString("brew install scrcpy", forType: .string)
                        }
                    }
                }
            case .needsPairing(let service):
                VStack(alignment: .leading, spacing: 8) {
                    Step(n: 1, text: "On your phone, open Settings → About phone → Software information and tap Build number 7 times.")
                    Step(n: 2, text: "Open Settings → Developer options and turn on Wireless debugging. Your phone must be on the same Wi-Fi as this Mac.")
                    Step(n: 3, text: "Tap Wireless debugging, then Pair device with pairing code.")
                    if service != nil {
                        HStack {
                            TextField("6-digit code from your phone", text: $code).textFieldStyle(.roundedBorder).frame(maxWidth: 220)
                                .onSubmit(pair)
                            Button("Pair", action: pair).disabled(code.filter(\.isNumber).count != 6 || mode.busy)
                            if mode.busy { ProgressView().controlSize(.small) }
                        }
                    } else {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Waiting for the pairing code on your phone…").foregroundStyle(.secondary)
                        }
                    }
                }
            default:
                EmptyView()
            }
            if let e = mode.error { Text(e).foregroundStyle(.red).font(.caption) }
        } header: {
            Text("Advanced")
        } footer: {
            Footer("Shows your phone as a desktop in a window on this Mac: Samsung DeX on Galaxy phones, desktop windows on Android 16. It uses Android's Wireless debugging, which you turn on once in Developer options.")
        }
        .task {
            // keep the state fresh while Settings is open: pairing appears, Wi-Fi changes, the window closes
            while !Task.isCancelled {
                await mode.refresh()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    @ViewBuilder private var trailing: some View {
        switch mode.stage {
        case .checking: ProgressView().controlSize(.small)
        case .needsTools: Text("Needs scrcpy").foregroundStyle(.secondary)
        case .needsPairing: Text("Not Set Up").foregroundStyle(.secondary)
        case .ready: Button("Open Desktop") { mode.open(title: "\(model.phoneName) — Desktop") }.buttonStyle(.borderedProminent)
        case .running: Button("Close Desktop") { mode.close() }
        }
    }

    private func pair() {
        let c = code.filter(\.isNumber)
        guard c.count == 6 else { return }
        Task { await mode.pair(code: c); if mode.error == nil { code = "" } }
    }

    private struct Step: View {
        let n: Int
        let text: String
        var body: some View {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(n)").font(.caption.weight(.bold)).foregroundStyle(.white)
                    .frame(width: 18, height: 18).background(Circle().fill(Color.indigo))
                Text(text).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
