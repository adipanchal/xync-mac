import AppKit
import XyncCore
import SwiftUI

extension LicenseStatus {
    /// Headline while locked.
    var lockedTitle: String {
        switch self {
        case .storageUnavailable: return "Xync can’t access your Keychain"
        case .checkNeeded: return "Xync needs to check your license"
        case .expired(let revoked?) where revoked.revoked: return "Your license is no longer active"
        default: return "Your free trial has ended"
        }
    }

    var lockedDetail: String {
        switch self {
        case .storageUnavailable:
            return "Xync needs your login Keychain to read or save your trial or license. Unlock it and allow Xync access, then try again."
        case .checkNeeded:
            return "Xync couldn't reach the license server for \(LicenseConfig.offlineGraceDays) days. Connect this Mac to the internet, then check again."
        case .expired(let revoked?) where revoked.revoked:
            return "This happens after a refund, or when the key is disabled or deactivated. Enter another key, or buy Xync again."
        default:
            return "Thanks for trying Xync. Buy a license to keep using your phone with this Mac. Your phone stays paired, and the Android app stays free."
        }
    }

    /// The menu bar's one-line version.
    var lockedShort: String {
        switch self {
        case .storageUnavailable: return "Allow Keychain access and try again."
        case .checkNeeded: return "Connect to the internet so Xync can check your license."
        case .expired(let revoked?) where revoked.revoked: return "Your license is no longer active."
        default: return "Buy a license to keep using your phone with this Mac."
        }
    }

    var trialLeft: String? {
        guard case .trial(_, let days) = self else { return nil }
        return days == 1 ? "Last day of trial" : "\(days) days left"
    }
}

/// Fills the window once the trial is over (or the license stopped holding): what happened, and the way out.
struct TrialEndedView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var license: LicenseManager
    @State private var checkFailed = false

    var body: some View {
        let status = license.status
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage).resizable().interpolation(.high).frame(width: 104, height: 104)
            Text(status.lockedTitle).font(.system(size: 26, weight: .bold)).padding(.top, 20)
            Text(status.lockedDetail)
                .font(.system(size: 14)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 440).padding(.top, 10)
            HStack(spacing: 12) {
                if status != .storageUnavailable {
                    Button("Enter License Key…") { model.licenseSheet = "" }
                }
                if status == .storageUnavailable {
                    Button("Try Again", action: license.retryStorage).buttonStyle(.borderedProminent)
                } else if needsCheck {
                    Button(action: check) { Text("Check Again").frame(minWidth: 120) }.buttonStyle(.borderedProminent)
                } else {
                    Button { model.openBuyPage() } label: { Text("Buy Xync").frame(minWidth: 120) }.buttonStyle(.borderedProminent)
                }
            }
            .controlSize(.large).padding(.top, 28)
            if revoked {
                Button("Check Again", action: check).buttonStyle(.link).padding(.top, 16)
            }
            Group {
                if license.checking {
                    ProgressView().controlSize(.small)
                } else if checkFailed {
                    Text("Couldn't reach the license server. Check your internet connection.").foregroundStyle(.red)
                }
            }
            .font(.callout).frame(height: 20).padding(.top, 10)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .hiddenWindowTitle("Xync")
    }

    private var needsCheck: Bool {
        if case .checkNeeded = license.status { return true }
        return false
    }

    /// Dodo turned the key down; it may hold again (re-enabled in Dodo), so a check is offered.
    private var revoked: Bool {
        if case .expired(let l?) = license.status { return l.revoked }
        return false
    }

    private func check() {
        checkFailed = false
        Task { checkFailed = !(await license.check()) }
    }
}

/// "Activate Xync": type or paste the key from the purchase email.
struct LicenseSheet: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var license: LicenseManager
    @State var key: String
    @State private var busy = false
    @State private var error: String?
    @State private var done = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().interpolation(.high).frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 3) {
                    Text(done ? "Thanks for buying Xync" : "Activate Xync").font(.system(size: 15, weight: .semibold))
                    Text(done ? activatedText : "Enter the license key from the email you got after buying.")
                        .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if !done {
                VStack(alignment: .leading, spacing: 6) {
                    TextField("License key", text: $key)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 13, design: .monospaced))
                        .disabled(busy)
                        .onSubmit(activate)
                    if let error {
                        Text(error).font(.system(size: 11)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            HStack {
                if !done {
                    Button("Buy Xync…") { model.openBuyPage() }.buttonStyle(.link)
                }
                Spacer()
                if done {
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                } else {
                    if busy { ProgressView().controlSize(.small).padding(.trailing, 4) }
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
                    Button("Activate", action: activate).keyboardShortcut(.defaultAction)
                        .disabled(busy || key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding(20)
        .frame(width: 440)
        .interactiveDismissDisabled(busy)
    }

    private var activatedText: String {
        let who = license.status.license?.customerEmail.map { " to \($0)" } ?? ""
        return "Xync is licensed\(who) on this Mac. Your phone connects again within a few seconds."
    }

    private func activate() {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            do {
                try await license.activate(key)
                done = true
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}
