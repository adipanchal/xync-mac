import AppKit
import XyncCore
import SwiftUI

// MARK: - Calls (recent calls from the phone's call log)

/// Calls in a row with the same number, shown once: "Keval (2)". Missed ones are kept apart from the others.
struct CallGroup: Identifiable {
    /// Newest first, never empty.
    var calls: [CallLogEntry]
    var latest: CallLogEntry { calls[0] }
    var count: Int { calls.count }
    var id: String { latest.callId }

    static func isMissed(_ c: CallLogEntry) -> Bool { ["missed", "rejected", "blocked"].contains(c.kind) }

    /// The first `limit` groups.
    static func make(_ calls: [CallLogEntry], limit: Int = .max) -> [CallGroup] {
        var groups: [CallGroup] = []
        for c in calls {
            if let last = groups.last?.latest, let n = c.number, n == last.number, isMissed(c) == isMissed(last) {
                groups[groups.count - 1].calls.append(c)
            } else if groups.count == limit {
                break
            } else {
                groups.append(CallGroup(calls: [c]))
            }
        }
        return groups
    }
}

/// How a call went, in words and as a symbol.
extension CallLogEntry {
    var symbol: String {
        switch kind {
        case "outgoing": return "phone.arrow.up.right"
        case "rejected": return "phone.down"
        case "blocked": return "nosign"
        case "voicemail": return "recordingtape"
        default: return "phone.arrow.down.left"
        }
    }

    var kindTitle: String {
        switch kind {
        case "outgoing": return "Outgoing"
        case "missed": return "Missed"
        case "rejected": return "Declined"
        case "blocked": return "Blocked"
        case "voicemail": return "Voicemail"
        default: return "Incoming"
        }
    }

    /// "12m 34s", or nil for a call that never connected.
    var durationText: String? {
        let s = durationSec
        guard s > 0 else { return nil }
        return s >= 3600 ? "\(s / 3600)h \(s % 3600 / 60)m" : s >= 60 ? "\(s / 60)m \(s % 60)s" : "\(s)s"
    }
}

/// Calls page, laid out like the Mac's Phone app: favourites and recent calls on the left, the person's card
/// with their call history on the right. The keypad button beside the search field opens a dialer (tap the keys or type).
struct CallsPage: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.controlActiveState) private var windowState
    @State private var search = ""
    @State private var showDialer = false
    @State private var dialed = ""
    /// A callId, or "fav:<contactId>" for a favourite.
    @State private var selection: String?
    @State private var rowTops: [String: CGFloat] = [:]
    @State private var barBottom: CGFloat = 0
    @FocusState private var listFocused: Bool

    var body: some View {
        let pb = model.state.phoneBook
        let groups = CallGroup.make(filtered(pb.recents))
        let favourites = search.isEmpty ? pb.contacts.filter(\.starred) : []
        let scrolled = (rowTops.values.min() ?? .infinity) < barBottom - 1
        HSplitView {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if !favourites.isEmpty {
                            FavouritesStrip(contacts: favourites, selection: selection) { selection = "fav:" + $0.contactId }
                                .reportsTop("calls")
                        }
                        ForEach(Array(groups.enumerated()), id: \.element.id) { i, g in
                            RecentRow(group: g, selected: isSelected(g), divider: i < groups.count - 1)
                                .id(g.id)
                                .reportsTop("calls")
                                .onTapGesture { selection = g.id; listFocused = true }
                        }
                        if pb.recentsHasMore && search.isEmpty {
                            Button(pb.loadingRecents ? "Loading…" : "Load older calls") { model.phoneBook.refreshRecents(older: true) }
                                .buttonStyle(.link).disabled(pb.loadingRecents)
                                .padding(.horizontal, 18).padding(.vertical, 12)
                        }
                    }
                    .padding(.top, 4).padding(.bottom, 10)
                }
                .onPreferenceChange(RowTops.self) { rowTops = $0 }
                .softHeaderBar {
                    FrostedListHeader(search: $search, prompt: "Search", current: nil, scrolled: softEdgeAvailable ? false : scrolled,
                                      showsSection: false, accessory: AnyView(keypadButton))
                }
                .onPreferenceChange(BarBottom.self) { barBottom = $0 }
                .focusable()
                .focused($listFocused)
                .focusEffectDisabled()
                .onKeyPress(.downArrow) { step(1, groups, proxy); return .handled }
                .onKeyPress(.upArrow) { step(-1, groups, proxy); return .handled }
            }
            .overlay {
                if groups.isEmpty {
                    if !pb.recents.isEmpty {
                        Text("No Results").font(.title3.weight(.semibold)).foregroundStyle(.secondary)
                    } else {
                        EmptyState(loading: pb.loadingRecents, error: pb.recentsError, loaded: pb.recentsLoaded,
                                   empty: "No recent calls. If you expected some, on your phone open Xync → Texts & calls → Turn on, and allow Call logs.") {
                            model.phoneBook.refreshRecents()
                        }
                    }
                }
            }
            .coordinateSpace(name: listSpace)
            .frame(minWidth: 240, idealWidth: 300, maxWidth: 380)

            detail(pb, groups).frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Calls")
        .transparentToolbar()
        .toolbar {
            ToolbarItem {
                Button { model.phoneBook.refreshRecents() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Refresh").disabled(pb.loadingRecents)
            }
        }
        .onAppear {
            model.phoneBook.refreshRecents()
            // names, photos and favourites come from Contacts
            if !pb.contactsLoaded { model.phoneBook.refreshContacts() }
        }
        .onChange(of: model.connectedPhone?.id) { _, id in
            guard id != nil else { return }
            model.phoneBook.refreshRecents()
            if !pb.contactsLoaded { model.phoneBook.refreshContacts() }
        }
        .onChange(of: groups.first?.id, initial: true) { _, first in if selection == nil { selection = first } }
        // looking at the list (active window) = missed calls are seen, on the phone too
        .onChange(of: SeenKey(newest: pb.recents.first?.callId, active: windowState != .inactive), initial: true) { _, k in
            if k.active && k.newest != nil { model.phoneBook.markCallsSeen() }
        }
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: .xyncDebugDialer)) { n in // xync://debug?dialer=<digits>
            dialed = (n.object as? String) ?? ""
            showDialer = true
        }
        #endif
    }

    private var keypadButton: some View {
        HeaderButton(symbol: "circle.grid.3x3.fill", help: "Keypad", label: "Keypad") { showDialer.toggle() }
            .popover(isPresented: $showDialer, arrowEdge: .bottom) {
                DialerPad(number: $dialed, canCall: model.connectedPhone != nil,
                          name: { contactMatching($0, in: model.state.phoneBook.contacts)?.name }) { n in
                    model.calls.dial(n)
                    dialed = ""
                    showDialer = false
                }
            }
    }

    private struct SeenKey: Equatable { let newest: String?; let active: Bool }

    @ViewBuilder private func detail(_ pb: PhoneBookState, _ groups: [CallGroup]) -> some View {
        if let s = selection, s.hasPrefix("fav:"), let c = pb.contacts.first(where: { "fav:" + $0.contactId == s }) {
            PersonCard(contact: c, name: c.name, number: nil).id(s)
        } else if let call = pb.recents.first(where: { $0.callId == selection }) {
            let contact = contactMatching(call.number, in: pb.contacts)
            PersonCard(contact: contact, name: contact?.name ?? call.contactName, number: call.number, only: call.number == nil ? call : nil)
                .id(call.number ?? call.callId)
        } else {
            ZStack {
                ContactBackdrop(photo: nil)
                Text(pb.recents.isEmpty ? "" : "Choose a call").foregroundStyle(.secondary)
            }
        }
    }

    /// The group may have grown a newer call since it was clicked.
    private func isSelected(_ g: CallGroup) -> Bool { g.calls.contains { $0.callId == selection } }

    private func step(_ d: Int, _ groups: [CallGroup], _ proxy: ScrollViewProxy) {
        guard !groups.isEmpty else { return }
        let i = groups.firstIndex(where: isSelected).map { $0 + d } ?? 0
        let id = groups[max(0, min(groups.count - 1, i))].id
        selection = id
        proxy.scrollTo(id)
    }

    /// Name or number contains the search (digits match anywhere in the number).
    private func filtered(_ all: [CallLogEntry]) -> [CallLogEntry] {
        let q = search.trimmingCharacters(in: .whitespaces)
        let digits = q.filter(\.isNumber)
        return all.filter { c in
            q.isEmpty || (c.contactName?.localizedCaseInsensitiveContains(q) ?? false)
                || (digits.count >= 2 && (c.number?.filter(\.isNumber).contains(digits) ?? false))
        }
    }
}

/// Starred contacts above the recent calls. A click shows the card; calling is a button there.
private struct FavouritesStrip: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var photos: ContactPhotos
    let contacts: [Contact]
    let selection: String?
    let select: (Contact) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 6) {
                ForEach(contacts, id: \.contactId) { c in
                    let on = selection == "fav:" + c.contactId
                    Button { select(c) } label: {
                        VStack(spacing: 5) {
                            PersonAvatar(name: c.name, size: 52, photo: photos.small[c.contactId])
                            Text(c.name.split(separator: " ").first.map(String.init) ?? c.name)
                                .font(.system(size: 11)).lineLimit(1).foregroundStyle(on ? .primary : .secondary)
                        }
                        .frame(width: 64).padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(on ? 0.1 : 0)))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help(c.name)
                    .task { if c.hasPhoto == true { model.phoneBook.requestPhotos([c.contactId], large: false) } }
                }
            }
            .padding(.horizontal, 12)
        }
        .padding(.bottom, 6)
    }
}

/// The phone keypad in a (Liquid Glass) popover: round keys with letters, a green call button.
/// Typing works too: digits, * # +, Backspace, ⌘V to paste, Return to call; Esc closes it.
private struct DialerPad: View {
    @Binding var number: String
    let canCall: Bool
    let name: (String) -> String?
    let call: (String) -> Void
    @FocusState private var focused: Bool

    private static let keys: [(String, String)] = [
        ("1", ""), ("2", "ABC"), ("3", "DEF"), ("4", "GHI"), ("5", "JKL"), ("6", "MNO"),
        ("7", "PQRS"), ("8", "TUV"), ("9", "WXYZ"), ("*", ""), ("0", "+"), ("#", ""),
    ]

    var body: some View {
        VStack(spacing: 18) {
            VStack(spacing: 4) {
                Text(number.isEmpty ? "Type or tap a number" : prettyNumber(number))
                    .font(.system(size: number.isEmpty ? 15 : 28, weight: .regular))
                    .foregroundStyle(number.isEmpty ? .secondary : .primary)
                    .lineLimit(1).minimumScaleFactor(0.5)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 30)
                    .overlay(alignment: .trailing) {
                        if !number.isEmpty {
                            Button { number.removeLast() } label: {
                                Image(systemName: "delete.left.fill").font(.system(size: 18)).foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain).help("Delete")
                        }
                    }
                Text(name(number) ?? " ").font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(height: 56)

            LazyVGrid(columns: Array(repeating: GridItem(.fixed(70), spacing: 18), count: 3), spacing: 14) {
                ForEach(Self.keys, id: \.0) { key in
                    DialKey(digit: key.0, letters: key.1, tap: { number.append(key.0) },
                            longPress: key.0 == "0" ? { number.append("+") } : nil)
                }
            }

            Button { if canCall && !number.isEmpty { call(number) } } label: {
                Image(systemName: "phone.fill")
                    .font(.system(size: 26, weight: .medium)).foregroundStyle(.white)
                    .frame(width: 66, height: 66)
                    .background(Circle().fill(LinearGradient(colors: [Color(red: 0.25, green: 0.78, blue: 0.35), Color(red: 0.13, green: 0.62, blue: 0.24)],
                                                             startPoint: .top, endPoint: .bottom)))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.25), lineWidth: 0.5))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .opacity(canCall && !number.isEmpty ? 1 : 0.45)
            .help(canCall ? "Call from your phone (Return)" : "Connect your phone to call")
        }
        .padding(.horizontal, 28).padding(.vertical, 26)
        .frame(width: 310)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onAppear { focused = true }
        .onKeyPress(phases: .down) { press in
            if press.key == .delete || press.key == .deleteForward {
                if !number.isEmpty { number.removeLast() }
                return .handled
            }
            if press.key == .return {
                if canCall && !number.isEmpty { call(number) }
                return .handled
            }
            if press.modifiers.contains(.command) {
                guard press.characters == "v", let s = NSPasteboard.general.string(forType: .string) else { return .ignored }
                number += s.filter { $0.isNumber || "+*#".contains($0) }
                return .handled
            }
            let typed = press.characters.filter { $0.isNumber || "+*#".contains($0) }
            guard !typed.isEmpty else { return .ignored }
            number += typed
            return .handled
        }
    }
}

/// One round keypad key; `longPress` (for 0) types "+".
private struct DialKey: View {
    let digit: String
    let letters: String
    let tap: () -> Void
    var longPress: (() -> Void)?

    var body: some View {
        let face = VStack(spacing: -1) {
            Text(digit).font(.system(size: digit == "*" ? 34 : 30, weight: .regular))
                .offset(y: digit == "*" ? 5 : 0)
            if !letters.isEmpty {
                Text(letters).font(.system(size: 9, weight: .bold)).tracking(1.5)
            }
        }
        .foregroundStyle(.primary)
        .frame(width: 70, height: 70)
        .contentShape(Circle())
        .liquidGlass(in: Circle(), interactive: true)
        .onTapGesture(perform: tap)
        if let longPress {
            face.onLongPressGesture(minimumDuration: 0.45, perform: longPress)
        } else {
            face
        }
    }
}

/// A caller: photo or monogram, name with the number of calls in a row, how the last one went, when.
private struct RecentRow: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var photos: ContactPhotos
    let group: CallGroup
    let selected: Bool
    let divider: Bool
    @State private var hover = false

    var body: some View {
        let call = group.latest
        let contact = contactMatching(call.number, in: model.state.phoneBook.contacts)
        let name = contact?.name ?? call.contactName
        let missed = CallGroup.isMissed(call)
        HStack(spacing: 11) {
            PersonAvatar(name: name, size: 40, photo: contact.flatMap { photos.small[$0.contactId] })
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(name ?? call.number.map(prettyNumber) ?? "Private Number").lineLimit(1)
                    if group.count > 1 { Text("(\(group.count))").layoutPriority(1) }
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(selected ? Color.white : missed ? Color.red : Color.primary)
                HStack(spacing: 4) {
                    Image(systemName: call.symbol).font(.system(size: 10, weight: .semibold))
                    Text(call.kindTitle).font(.system(size: 12))
                }
                .foregroundStyle(selected ? Color.white.opacity(0.85) : .secondary)
            }
            Spacer(minLength: 6)
            if hover, let n = call.number {
                Button { model.calls.dial(n) } label: {
                    Image(systemName: "phone.fill").font(.system(size: 14))
                        .foregroundStyle(selected ? Color.white : Color.accentColor)
                        .frame(width: 28, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Call back from your phone").disabled(model.connectedPhone == nil)
            } else {
                Text(messageDate(call.date)).font(.system(size: 12)).lineLimit(1).layoutPriority(1)
                    .foregroundStyle(selected ? Color.white.opacity(0.8) : .secondary)
            }
        }
        .padding(.horizontal, 10).frame(height: 56)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(selected ? Color.accentColor : hover ? Color.primary.opacity(0.06) : .clear)
        }
        .overlay(alignment: .bottom) { // inset separator from the name onwards
            if divider && !selected { Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 0.5).padding(.leading, 61).padding(.trailing, 10) }
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .padding(.horizontal, 8)
        .task(id: contact?.contactId) {
            if let c = contact, c.hasPhoto == true { model.phoneBook.requestPhotos([c.contactId], large: false) }
        }
        .contextMenu {
            if let n = call.number {
                Button("Call \(prettyNumber(n))") { model.calls.dial(n) }.disabled(model.connectedPhone == nil)
                Button("Send Message") { model.compose(to: n) }
                Divider()
                Button("Copy Number") { copyToPasteboard(n) }
            }
        }
    }
}

// MARK: - Contacts (laid out like macOS Contacts)

/// Contacts page, styled after macOS Contacts: a list with a glass search field on the left (favourites
/// on top, then A–Z), and the contact's card on the right with Liquid Glass Message / Call buttons.
struct ContactsPage: View {
    @EnvironmentObject var model: AppModel
    @State private var selection: String?
    @State private var search = ""
    @FocusState private var listFocused: Bool
    /// Where each letter section's top loaded row is, and the bottom of the header bar (both in the list pane):
    /// the letter shown in the header is the last section that has scrolled under it.
    @State private var rowTops: [String: CGFloat] = [:]
    @State private var barBottom: CGFloat = 0

    var body: some View {
        let pb = model.state.phoneBook
        let shown = filtered(pb.contacts)
        let order = Self.ordered(shown, favouritesFirst: search.isEmpty)
        let groups = Self.letters(shown)
        let current = groups.map(\.letter).last { (rowTops[$0] ?? .infinity) < barBottom - 1 }
        let scrolled = (rowTops.values.min() ?? .infinity) < barBottom - 1 // something is under the header
        HSplitView {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            if search.isEmpty {
                                let favs = shown.filter(\.starred)
                                ForEach(Array(favs.enumerated()), id: \.element.contactId) { i, c in
                                    row(c, key: "fav:" + c.contactId, subtitle: "Favourite", divider: i < favs.count - 1)
                                        .reportsTop("★")
                                }
                            }
                            ForEach(groups, id: \.letter) { group in
                                LetterHeader(letter: group.letter)
                                ForEach(Array(group.contacts.enumerated()), id: \.element.contactId) { i, c in
                                    row(c, key: c.contactId, subtitle: nil, divider: i < group.contacts.count - 1)
                                        .reportsTop(group.letter)
                                }
                            }
                        }
                        .padding(.bottom, 10)
                    }
                    .onPreferenceChange(RowTops.self) { rowTops = $0 }
                    .noTopScrollEdgeEffect()
                    .safeAreaInset(edge: .top, spacing: 0) {
                        FrostedListHeader(search: $search, prompt: "Search", current: current, scrolled: scrolled)
                    }
                    .onPreferenceChange(BarBottom.self) { barBottom = $0 }
                    .focusable()
                    .focused($listFocused)
                    .focusEffectDisabled()
                    #if DEBUG
                    // xync://debug?contactsLetter=B scrolls to that letter's first contact (testing the header letter)
                    .onReceive(NotificationCenter.default.publisher(for: .xyncDebugContactsLetter)) { n in
                        if let l = n.object as? String, let c = groups.first(where: { $0.letter == l })?.contacts.first {
                            proxy.scrollTo(c.contactId, anchor: .top)
                        }
                    }
                    #endif
                    .onKeyPress(.downArrow) { step(1, order, proxy); return .handled }
                    .onKeyPress(.upArrow) { step(-1, order, proxy); return .handled }
                    .onKeyPress(.return) { if let c = selected(pb), let n = c.numbers.first { model.calls.dial(n.number) }; return .handled }
                }
                .overlay {
                    if shown.isEmpty {
                        if !search.isEmpty && !pb.contacts.isEmpty {
                            Text("No Results").font(.title3.weight(.semibold)).foregroundStyle(.secondary)
                        } else {
                            EmptyState(loading: pb.loadingContacts, error: pb.contactsError, loaded: pb.contactsLoaded,
                                       empty: "No contacts. If you expected some, on your phone open Xync → Texts & calls → Turn on, and allow Contacts.") {
                                model.phoneBook.refreshContacts()
                            }
                        }
                    }
                }
            }
            .coordinateSpace(name: listSpace)
            .frame(minWidth: 240, idealWidth: 300, maxWidth: 380)

            Group {
                if let c = selected(pb) {
                    PersonCard(contact: c, name: c.name, number: nil).id(c.contactId)
                } else {
                    Text(pb.contacts.isEmpty ? "" : "\(pb.contacts.count) contacts").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(ContactBackdrop(photo: nil))
                }
            }
            .frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Contacts")
        .transparentToolbar() // the list's header and the card's gradient reach the window top
        .toolbar {
            ToolbarItem { // top right, where Contacts has Edit
                Button { model.phoneBook.refreshContacts() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Refresh").disabled(pb.loadingContacts)
            }
        }
        .onAppear { if !pb.contactsLoaded { model.phoneBook.refreshContacts() } }
        .onChange(of: model.connectedPhone?.id) { _, id in // opened before the phone (re)connected
            if id != nil && (!pb.contactsLoaded || pb.contactsError != nil) { model.phoneBook.refreshContacts() }
        }
        .onChange(of: pb.contacts.count) { _, _ in if selection == nil { selection = order.first?.key } }
        .onAppear { if selection == nil { selection = order.first?.key } }
    }

    private func row(_ c: Contact, key: String, subtitle: String?, divider: Bool) -> some View {
        ContactListRow(contact: c, subtitle: subtitle, selected: selection == key, divider: divider)
            .id(key)
            .onTapGesture { selection = key; listFocused = true }
            .contextMenu {
                ForEach(c.numbers, id: \.number) { n in
                    Button("Call \(n.label.map { "\($0.lowercased()) " } ?? "")\(n.number)") { model.calls.dial(n.number) }
                        .disabled(model.connectedPhone == nil)
                }
                if let n = c.numbers.first { Button("Send Message") { model.compose(to: n.number) } }
                Divider()
                Button("Copy Name and Number") { copyToPasteboard(([c.name] + c.numbers.map(\.number)).joined(separator: "\n")) }
            }
    }

    private func selected(_ pb: PhoneBookState) -> Contact? {
        guard let s = selection else { return nil }
        let id = s.hasPrefix("fav:") ? String(s.dropFirst(4)) : s
        return pb.contacts.first { $0.contactId == id }
    }

    /// Up / down arrows move through the list in display order.
    private func step(_ d: Int, _ order: [(key: String, contact: Contact)], _ proxy: ScrollViewProxy) {
        guard !order.isEmpty else { return }
        let i = order.firstIndex { $0.key == selection }.map { $0 + d } ?? 0
        let key = order[max(0, min(order.count - 1, i))].key
        selection = key
        proxy.scrollTo(key)
    }

    private func filtered(_ all: [Contact]) -> [Contact] {
        let q = search.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return all }
        let digits = q.filter(\.isNumber)
        return all.filter { c in
            c.name.localizedCaseInsensitiveContains(q)
                || (digits.count >= 3 && c.numbers.contains { $0.number.filter(\.isNumber).contains(digits) })
        }
    }

    /// Selection keys in the order the list shows them.
    static func ordered(_ shown: [Contact], favouritesFirst: Bool) -> [(key: String, contact: Contact)] {
        (favouritesFirst ? shown.filter(\.starred).map { ("fav:" + $0.contactId, $0) } : [])
            + letters(shown).flatMap { $0.contacts.map { ($0.contactId, $0) } }
    }

    struct LetterGroup { let letter: String; let contacts: [Contact] }

    /// A–Z sections in the phone's order; names not starting with a letter go under "#".
    static func letters(_ contacts: [Contact]) -> [LetterGroup] {
        var out: [LetterGroup] = []
        for c in contacts {
            let first = c.name.first.map { String($0).uppercased() } ?? "#"
            let letter = first.first?.isLetter == true ? first : "#"
            if let i = out.firstIndex(where: { $0.letter == letter }) {
                out[i] = LetterGroup(letter: letter, contacts: out[i].contacts + [c])
            } else {
                out.append(LetterGroup(letter: letter, contacts: [c]))
            }
        }
        return out
    }
}

extension View {
    /// A header bar over a scroll view. On macOS 26 it uses the system's soft scroll edge (the progressive blur
    /// System Settings has under its search field); earlier, a plain inset (the header draws its own background).
    @ViewBuilder func softHeaderBar<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        if #available(macOS 26.0, *) {
            self.scrollEdgeEffectStyle(.soft, for: .top).safeAreaBar(edge: .top, spacing: 0, content: content)
        } else {
            self.safeAreaInset(edge: .top, spacing: 0, content: content)
        }
    }

    /// Turns off macOS 26's automatic blur at a scroll view's top edge (we draw our own header, or none).
    @ViewBuilder func noTopScrollEdgeEffect() -> some View {
        if #available(macOS 26.0, *) { self.scrollEdgeEffectHidden(true, for: .top) } else { self }
    }

    /// Hides the window toolbar's background where macOS allows it (15+), so the list's own header and
    /// the card's gradient reach the top of the window. The "Contacts" title stays, above the search bar.
    @ViewBuilder func transparentToolbar() -> some View {
        if #available(macOS 15.0, *) { self.toolbarBackgroundVisibility(.hidden, for: .windowToolbar) } else { self }
    }
}

/// The rounded search field at the top of the list (Liquid Glass on macOS 26).
struct SearchCapsule: View {
    @Binding var text: String
    var prompt = "Search"
    @FocusState private var focused: Bool
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .focused($focused)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).help("Clear")
            }
        }
        .font(.system(size: 14))
        .padding(.horizontal, 12).frame(height: 34)
        .liquidGlass(in: Capsule())
        .background(KeyboardShortcutCatcher { focused = true })
    }
}

/// Cmd-F focuses the search field.
private struct KeyboardShortcutCatcher: View {
    let action: () -> Void
    var body: some View {
        Button("", action: action).keyboardShortcut("f", modifiers: .command).opacity(0).allowsHitTesting(false)
    }
}

/// "A" with a hairline under it, at the start of each section.
private struct LetterHeader: View {
    let letter: String
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(letter).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 0.5)
        }
        .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 2)
    }
}

/// The header over the Contacts and Calls lists: a glass search field and, below it, the section the
/// list is scrolled into ("A", "Today"). It is frosted (with a hairline) only while rows are under it,
/// and the frost reaches up under the toolbar, like Contacts.
/// True where softHeaderBar uses the system's soft scroll edge (macOS 26).
var softEdgeAvailable: Bool { if #available(macOS 26.0, *) { return true } else { return false } }

struct FrostedListHeader: View {
    @Binding var search: String
    let prompt: String
    let current: String?
    let scrolled: Bool
    /// false for lists without sections (Messages): no row for the section name.
    var showsSection = true
    /// Adds a New Message button beside the search field (Messages).
    var onCompose: (() -> Void)? = nil
    /// Any other button beside the search field (the keypad in Calls).
    var accessory: AnyView? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                SearchCapsule(text: $search, prompt: prompt)
                if let onCompose {
                    HeaderButton(symbol: "square.and.pencil", help: "New message", label: "New Message", action: onCompose)
                }
                accessory
            }
            if showsSection {
                Text(current ?? " ").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                    .padding(.leading, 6).frame(height: 15)
                    .opacity(current == nil ? 0 : 1)
            }
        }
        .padding(.horizontal, 12).padding(.top, 4).padding(.bottom, 4)
        .background(GeometryReader { g in
            Color.clear.preference(key: BarBottom.self, value: g.frame(in: .named(listSpace)).maxY)
        })
        .background {
            Rectangle().fill(.thinMaterial)
                .overlay(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.14)).frame(height: 0.5) }
                .ignoresSafeArea(.container, edges: .top)
                .opacity(scrolled ? 1 : 0)
                .animation(.easeOut(duration: 0.15), value: scrolled)
        }
    }
}

/// The round glass button beside the search field.
private struct HeaderButton: View {
    let symbol: String
    let help: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium))
                .frame(width: 34, height: 34).contentShape(Circle())
        }
        .buttonStyle(.plain).focusEffectDisabled()
        .liquidGlass(in: Circle(), interactive: true)
        .help(help).accessibilityLabel(label)
    }
}

extension View {
    /// Reports this row's top under `section`, for FrostedListHeader.
    func reportsTop(_ section: String) -> some View {
        background(GeometryReader { g in Color.clear.preference(key: RowTops.self, value: [section: g.frame(in: .named(listSpace)).minY]) })
    }
}

/// The list pane's own coordinates: window ones go stale when the pane moves after its first layout.
let listSpace = "listPane"

/// Top of the first loaded row of each letter section (smallest = nearest the section start).
struct RowTops: PreferenceKey {
    static var defaultValue: [String: CGFloat] = [:]
    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: min)
    }
}

struct BarBottom: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct ContactListRow: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var photos: ContactPhotos
    let contact: Contact
    let subtitle: String?
    let selected: Bool
    let divider: Bool
    @State private var hover = false

    var body: some View {
        HStack(spacing: 11) {
            PersonAvatar(name: contact.name, size: 36, photo: photos.small[contact.contactId])
                .onAppear { // fetched as rows scroll into view, in batches
                    if contact.hasPhoto == true { model.phoneBook.requestPhotos([contact.contactId], large: false) }
                }
            VStack(alignment: .leading, spacing: 1) {
                Text(contact.name).font(.system(size: 14)).lineLimit(1)
                if let subtitle {
                    Text(subtitle).font(.system(size: 12)).foregroundStyle(selected ? Color.white.opacity(0.8) : .secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(selected ? Color.white : .primary)
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(selected ? Color.accentColor : hover ? Color.primary.opacity(0.06) : .clear)
        }
        .overlay(alignment: .bottom) { // inset separator, from the name onwards (like Contacts)
            if divider && !selected {
                Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 0.5).padding(.leading, 57).padding(.trailing, 10)
            }
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .padding(.horizontal, 8)
    }
}

/// What is behind a person's card: the main colour of their photo fading down, or the monogram's blue-grey without one.
private struct ContactBackdrop: View {
    let photo: NSImage?
    /// Only its top colour, fading out: laid over the card, so that it disappears under the toolbar's buttons.
    var topFade = false
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        if topFade {
            LinearGradient(stops: [.init(color: colors[0], location: 0), .init(color: colors[0], location: 0.6), .init(color: colors[0].opacity(0), location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea(.container, edges: .top)
        } else {
            LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom).ignoresSafeArea()
        }
    }

    private var colors: [Color] {
        if let photo {
            let tint = WallpaperTint.of(photo)
            return scheme == .dark ? [tint.soft.color(brightness: 0.44), tint.soft.color(brightness: 0.18)]
                : [tint.pastel(0.34), tint.pastel(0.12)]
        }
        return scheme == .dark ? [Color(red: 0.33, green: 0.32, blue: 0.41), Color(red: 0.17, green: 0.165, blue: 0.21)]
            : [Color(red: 0.83, green: 0.84, blue: 0.89), Color(red: 0.94, green: 0.94, blue: 0.96)]
    }
}

/// A person, as in Contacts and Calls: big photo, name, Message and Call, then their numbers and the calls with them.
struct PersonCard: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var photos: ContactPhotos
    /// nil for a caller who isn't in Contacts.
    let contact: Contact?
    let name: String?
    /// The number that called, when the card is opened from a call.
    let number: String?
    /// A call without a number (private): the only one to list, since nothing ties it to others.
    var only: CallLogEntry? = nil
    @State private var vcard: URL?
    private static let shownCalls = 10

    var body: some View {
        let online = model.connectedPhone != nil
        let numbers = contact?.numbers ?? number.map { [ContactNumber(number: $0)] } ?? []
        let main = number ?? numbers.first?.number
        let photo = contact.flatMap { photos.large[$0.contactId] ?? photos.small[$0.contactId] }
        let calls = history(numbers)
        ZStack {
            ContactBackdrop(photo: photo)
            card(numbers: numbers, main: main, photo: photo, calls: calls, online: online)
        }
        .task(id: contact?.contactId) {
            guard let contact else { return }
            vcard = writeVCard(contact)
            if contact.hasPhoto == true { model.phoneBook.requestPhotos([contact.contactId], large: true) }
        }
    }

    private func card(numbers: [ContactNumber], main: String?, photo: NSImage?, calls: [CallLogEntry], online: Bool) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                PersonAvatar(name: name, size: 136, photo: photo)
                    .shadow(color: .black.opacity(0.22), radius: 14, y: 6)
                    .padding(.top, 20)
                HStack(spacing: 6) {
                    Text(name ?? number.map(prettyNumber) ?? "Private Number").font(.system(size: 26, weight: .bold)).textSelection(.enabled)
                    if contact?.starred == true { Image(systemName: "star.fill").font(.system(size: 14)).foregroundStyle(.yellow) }
                }
                .multilineTextAlignment(.center)
                .padding(.top, 16)
                if let main {
                    HStack(spacing: 22) {
                        action("message.fill", "Message", help: "Message") { model.compose(to: main) }
                        action("phone.fill", "Call", help: "Call from your phone") { model.calls.dial(main) }.disabled(!online)
                    }
                    .padding(.top, 16)
                }

                VStack(spacing: 14) {
                    if !numbers.isEmpty {
                        group {
                            ForEach(Array(numbers.enumerated()), id: \.offset) { i, n in
                                NumberRow(number: n, online: online)
                                if i < numbers.count - 1 { line }
                            }
                        }
                    }
                    if !calls.isEmpty {
                        group(title: "Recent Calls") {
                            ForEach(Array(calls.enumerated()), id: \.element.callId) { i, c in
                                HistoryRow(call: c)
                                if i < calls.count - 1 { line.padding(.leading, 28) }
                            }
                        }
                    }
                    if let vcard {
                        group {
                            ShareLink(item: vcard) {
                                Label("Share Contact", systemImage: "square.and.arrow.up").font(.system(size: 14))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 16).frame(height: 44).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxWidth: 420)
                .padding(.top, 24)
                if main != nil {
                    Text("Calls are placed by your phone. You talk on the phone or its earbuds.")
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.top, 14)
                }
            }
            .padding(.horizontal, 24).padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
        .noTopScrollEdgeEffect()
        .overlay(alignment: .top) { ContactBackdrop(photo: photo, topFade: true).frame(height: 14).allowsHitTesting(false) }
    }

    /// The loaded calls with any of these numbers, newest first.
    private func history(_ numbers: [ContactNumber]) -> [CallLogEntry] {
        if let only { return [only] }
        let keys = Set(numbers.map { String($0.number.filter(\.isNumber).suffix(10)) }).filter { !$0.isEmpty }
        return Array(model.state.phoneBook.recents.lazy
            .filter { c in c.number.map { keys.contains(String($0.filter(\.isNumber).suffix(10))) } ?? false }
            .prefix(Self.shownCalls))
    }

    private func action(_ symbol: String, _ title: String, help: String, run: @escaping () -> Void) -> some View {
        VStack(spacing: 5) {
            GlassCircleButton(symbol: symbol, size: 46, help: help, action: run)
            Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
        }
    }

    private var line: some View { Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 0.5).padding(.leading, 16) }

    private func group<C: View>(title: String? = nil, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            if let title { Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, 16) }
            VStack(spacing: 0, content: content).modifier(CardFill())
        }
    }

    /// A .vcf in the temporary folder, for Share Contact (AirDrop, Messages, Mail…).
    private func writeVCard(_ contact: Contact) -> URL? {
        func esc(_ s: String) -> String { s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: ",", with: "\\,").replacingOccurrences(of: ";", with: "\\;") }
        var lines = ["BEGIN:VCARD", "VERSION:3.0", "FN:\(esc(contact.name))", "N:;\(esc(contact.name));;;"]
        for n in contact.numbers {
            let type = n.label?.lowercased() == "home" ? "HOME" : n.label?.lowercased() == "work" ? "WORK" : "CELL"
            lines.append("TEL;TYPE=\(type):\(n.number)")
        }
        lines.append("END:VCARD")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(FilesFeature.sanitize(contact.name)).vcf")
        do { try (lines.joined(separator: "\r\n") + "\r\n").write(to: url, atomically: true, encoding: .utf8); return url } catch { return nil }
    }
}

/// The see-through white group on a person's card.
private struct CardFill: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content.background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(scheme == .dark ? 0.1 : 0.6)))
    }
}

/// "mobile / +91 …" with small Message and Call buttons, like a phone field in Contacts.
private struct NumberRow: View {
    @EnvironmentObject var model: AppModel
    let number: ContactNumber
    let online: Bool
    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text((number.label ?? "phone").lowercased()).font(.system(size: 12)).foregroundStyle(.secondary)
                Text(prettyNumber(number.number)).font(.system(size: 15)).textSelection(.enabled)
            }
            Spacer()
            GlassCircleButton(symbol: "message.fill", size: 30, light: true, help: "Message \(number.number)") { model.compose(to: number.number) }
            GlassCircleButton(symbol: "phone.fill", size: 30, light: true, help: "Call \(number.number) from your phone") { model.calls.dial(number.number) }
                .disabled(!online)
        }
        .padding(.leading, 16).padding(.trailing, 12).padding(.vertical, 10)
        .contentShape(Rectangle())
        .contextMenu {
            Button("Call") { model.calls.dial(number.number) }.disabled(!online)
            Button("Send Message") { model.compose(to: number.number) }
            Divider()
            Button("Copy Number") { copyToPasteboard(number.number) }
        }
    }
}

/// One past call on a person's card: how it went, when, how long.
private struct HistoryRow: View {
    let call: CallLogEntry
    var body: some View {
        let d = Date(timeIntervalSince1970: Double(call.date) / 1000)
        let missed = CallGroup.isMissed(call)
        HStack(spacing: 10) {
            Image(systemName: call.symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(missed ? Color.red : .secondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(call.kindTitle + (call.kind == "voicemail" ? "" : " Call")).font(.system(size: 13)).foregroundStyle(missed ? Color.red : .primary)
                Text(dayTitle(d) + " at " + d.formatted(date: .omitted, time: .shortened)).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 6)
            if let t = call.durationText { Text(t).font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit() }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }
}

/// "Today", "Yesterday", the weekday this past week, else "25 November" (with the year when it isn't this one).
func dayTitle(_ d: Date) -> String {
    let cal = Calendar.current
    if cal.isDateInToday(d) { return "Today" }
    if cal.isDateInYesterday(d) { return "Yesterday" }
    if let days = cal.dateComponents([.day], from: d, to: Date()).day, days < 6 { return d.formatted(.dateTime.weekday(.wide)) }
    return cal.isDate(d, equalTo: Date(), toGranularity: .year) ? d.formatted(.dateTime.day().month(.wide)) : d.formatted(.dateTime.day().month(.wide).year())
}

/// A round Liquid Glass button with an SF Symbol (a soft translucent circle before macOS 26).
/// `light`: the pale, white-tinted glass with a dark glyph that Contacts uses inside a field's card.
private struct GlassCircleButton: View {
    let symbol: String
    let size: CGFloat
    var light = false
    let help: String
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        Button(action: action) {
            let icon = Image(systemName: symbol)
                .font(.system(size: size * 0.4, weight: light ? .semibold : .medium))
                .foregroundStyle(light ? Color(white: 0.35) : Color.primary)
                .frame(width: size, height: size)
                .contentShape(Circle())
            if light { // pale, nearly solid, like the call button in a Contacts phone field
                icon.background(Circle().fill(Color(white: 0.93).opacity(0.92)).shadow(color: .black.opacity(0.12), radius: 1, y: 0.5))
            } else {
                icon.liquidGlass(in: Circle(), interactive: true)
            }
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.4)
        .help(help)
    }
}

// MARK: - Shared bits

/// Loading / error / empty message with a retry button, shown over an empty list.
private struct EmptyState: View {
    let loading: Bool
    let error: String?
    let loaded: Bool
    let empty: String
    let retry: () -> Void
    var body: some View {
        VStack(spacing: 8) {
            if loading {
                ProgressView()
                Text("Loading from your phone…").font(.callout).foregroundStyle(.secondary)
            } else if let error {
                Text(error).font(.callout).foregroundStyle(.secondary)
                Button("Try Again", action: retry)
            } else if loaded {
                Text(empty).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
        .padding(24)
        .frame(maxWidth: 360)
    }
}

/// Contact circle with initials (one for a one-word name, two otherwise) or a person glyph, in the
/// monogram colours of macOS Contacts.
struct PersonAvatar: View {
    let name: String?
    let size: CGFloat
    /// The contact's photo, when the phone sent one; else the monogram.
    var photo: NSImage? = nil
    /// A bank or shop: a building instead of a person.
    var business = false
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        if let photo {
            Image(nsImage: photo).resizable().interpolation(.high).scaledToFill()
                .frame(width: size, height: size).clipShape(Circle())
        } else {
            monogram
        }
    }

    private var monogram: some View {
        Circle()
            .fill(LinearGradient(colors: scheme == .dark
                                     ? [Color(red: 0.47, green: 0.45, blue: 0.58), Color(red: 0.33, green: 0.31, blue: 0.43)]
                                     : [Color(red: 0.66, green: 0.67, blue: 0.73), Color(red: 0.53, green: 0.54, blue: 0.60)],
                                 startPoint: .top, endPoint: .bottom))
            .frame(width: size, height: size)
            .overlay {
                if let initials { Text(initials).font(.system(size: size * 0.42, weight: .semibold)).foregroundStyle(.white) }
                else { Image(systemName: business ? "building.2.fill" : "person.fill").font(.system(size: size * (business ? 0.4 : 0.48))).foregroundStyle(.white) }
            }
    }

    private var initials: String? {
        guard let name, name.first?.isLetter == true else { return nil }
        let parts = name.split(separator: " ").filter { $0.first?.isLetter == true }.prefix(2)
        return parts.compactMap { $0.first.map(String.init) }.joined().uppercased()
    }
}

/// The contact that has this phone number (same last 10 digits), if any.
func contactMatching(_ number: String?, in contacts: [Contact]) -> Contact? {
    guard let n = number?.filter(\.isNumber).suffix(10), n.count >= 6 else { return nil }
    return contacts.first { $0.numbers.contains { $0.number.filter(\.isNumber).suffix(10) == n } }
}

/// Contact photos from the phone (§6.10), decoded once, in memory only: small for lists, large for the card.
@MainActor
final class ContactPhotos: ObservableObject {
    @Published private(set) var small: [String: NSImage] = [:]
    @Published private(set) var large: [String: NSImage] = [:]

    func reset() { small = [:]; large = [:] }

    func add(_ photos: [String: Data], large isLarge: Bool) {
        var images: [String: NSImage] = [:]
        for (id, data) in photos { if let i = NSImage(data: data) { images[id] = i } }
        if isLarge { large.merge(images) { $1 } } else { small.merge(images) { $1 } }
    }
}

/// For display only: "+919510354682" → "+91 95103 54682", "9510354682" → "95103 54682" (Indian mobile
/// numbers, like Contacts shows them). Anything else is returned as it is.
func prettyNumber(_ n: String) -> String {
    let t = n.trimmingCharacters(in: .whitespaces)
    guard t.allSatisfy({ $0.isNumber || " +-()".contains($0) }) else { return n }
    let d = t.filter(\.isNumber)
    func split(_ s: Substring) -> String { "\(s.prefix(5)) \(s.suffix(5))" }
    if t.hasPrefix("+"), d.count == 12, d.hasPrefix("91"), let f = d.dropFirst(2).first, "6789".contains(f) { return "+91 " + split(d.dropFirst(2)) }
    if !t.hasPrefix("+"), d.count == 10, let f = d.first, "6789".contains(f) { return split(Substring(d)) }
    return n
}

func copyToPasteboard(_ s: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(s, forType: .string)
}

#if DEBUG
extension Notification.Name {
    static let xyncDebugContactsLetter = Notification.Name("xyncDebugContactsLetter")
    static let xyncDebugDialer = Notification.Name("xyncDebugDialer")
}
#endif
