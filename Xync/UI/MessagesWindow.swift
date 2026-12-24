import XyncCore
import SwiftUI

/// Messages page, styled like Contacts / macOS Messages: conversations on the left under a frosted
/// search header, the chat (or a new message) on the right.
/// Laid out like ContactsPage, inside the window's one split view, so hiding the sidebar works the same.
struct MessagesPane: View {
    @EnvironmentObject var model: AppModel
    @State private var selection: String?
    @State private var composingNew = false
    @State private var composeNumber = ""
    /// Text typed in New Message before it turned out there already is a conversation with that person.
    @State private var carriedDraft = ""
    @State private var search = ""
    @State private var rowTops: [String: CGFloat] = [:]
    @State private var barBottom: CGFloat = 0
    @FocusState private var listFocused: Bool

    var body: some View {
        let sms = model.state.sms
        let shown = filtered(sms.threads)
        let scrolled = (rowTops.values.min() ?? .infinity) < barBottom - 1
        HSplitView {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(shown.enumerated()), id: \.element.threadId) { i, t in
                            ThreadRow(thread: t, selected: !composingNew && selection == t.threadId, divider: i < shown.count - 1)
                                .id(t.threadId)
                                .reportsTop("threads")
                                .onTapGesture { open(t.threadId); listFocused = true }
                        }
                        if sms.threadsHasMore && search.isEmpty {
                            Button(sms.loadingThreads ? "Loading…" : "Load more") { model.sms.refreshThreads(older: true) }
                                .buttonStyle(.link).disabled(sms.loadingThreads)
                                .padding(.horizontal, 18).padding(.vertical, 12)
                        }
                    }
                    .padding(.top, 4).padding(.bottom, 10)
                }
                .onPreferenceChange(RowTops.self) { rowTops = $0 }
                .softHeaderBar {
                    FrostedListHeader(search: $search, prompt: "Search", current: nil, scrolled: softEdgeAvailable ? false : scrolled, showsSection: false,
                                      onCompose: { composeNumber = ""; composingNew = true })
                }
                .onPreferenceChange(BarBottom.self) { barBottom = $0 }
                .focusable()
                .focused($listFocused)
                .focusEffectDisabled()
                .onKeyPress(.downArrow) { step(1, shown, proxy); return .handled }
                .onKeyPress(.upArrow) { step(-1, shown, proxy); return .handled }
            }
            .overlay {
                if shown.isEmpty {
                    if !search.isEmpty && !sms.threads.isEmpty {
                        Text("No Results").font(.title3.weight(.semibold)).foregroundStyle(.secondary)
                    } else {
                        VStack(spacing: 6) {
                            if sms.loadingThreads { ProgressView() }
                            Text(sms.loadingThreads ? "Loading…" : sms.error ?? "No conversations. If you expected some, open Xync on your phone, go to Features and switch on Messages.")
                                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
                        }
                    }
                }
            }
            .coordinateSpace(name: listSpace)
            .frame(minWidth: 240, idealWidth: 300, maxWidth: 380)

            Group {
                if composingNew {
                    NewMessageView(selection: model.state.selectionID, number: composeNumber, cancel: { composingNew = false }, openExisting: openExisting).id(composeNumber)
                } else if let id = selection, let t = sms.threads.first(where: { $0.threadId == id }) {
                    ChatView(selection: model.state.selectionID, thread: t, draft: carriedDraft).id(id)
                } else {
                    Text(sms.threads.isEmpty ? "" : "Choose a conversation").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Messages")
        .transparentToolbar() // the list and the chat reach the window top
        .toolbar {
            if !composingNew, let n = openNumber(sms) {
                ToolbarItem {
                    Button { model.calls.dial(n) } label: { Image(systemName: "phone") }
                        .help("Call \(prettyNumber(n)) from your phone").disabled(model.connectedPhone == nil)
                }
            }
            ToolbarItem {
                Button { model.sms.refreshThreads() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Refresh").disabled(sms.loadingThreads)
            }
        }
        .onAppear {
            model.sms.refreshThreads()
            // names and photos in the list come from Contacts
            if model.state.phoneBook.contactsNeeded { model.phoneBook.refreshContacts() }
        }
        .onChange(of: model.connectedPhone?.id) { _, id in
            if id != nil { model.sms.refreshThreads(selection: model.state.selectionID) }
        }
        .onAppear(perform: openRequestedConversation)
        .onChange(of: model.composeTo) { _, _ in openRequestedConversation() }
    }

    private func filtered(_ all: [SmsThread]) -> [SmsThread] {
        let q = search.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return all }
        let digits = q.filter(\.isNumber)
        return all.filter { t in
            (t.contactName?.localizedCaseInsensitiveContains(q) ?? false) || t.snippet.localizedCaseInsensitiveContains(q)
                || (digits.count >= 2 && t.addresses.contains { $0.filter(\.isNumber).contains(digits) })
        }
    }

    private func open(_ threadId: String, draft: String = "") {
        carriedDraft = draft
        composingNew = false
        selection = threadId
    }

    /// Opens the conversation with this number, if there is one.
    private func openExisting(_ number: String, _ draft: String) -> Bool {
        guard let t = model.state.sms.threads.first(where: { $0.matchesRecipient(number) }) else { return false }
        open(t.threadId, draft: draft)
        return true
    }

    /// The open conversation's number, if it is one that can be called (not "JX-SBIUPI-S").
    private func openNumber(_ sms: SmsState) -> String? {
        guard let a = sms.threads.first(where: { $0.threadId == selection })?.directAddress, !isBusinessSender(a) else { return nil }
        return a
    }

    private func step(_ d: Int, _ shown: [SmsThread], _ proxy: ScrollViewProxy) {
        guard !shown.isEmpty else { return }
        let i = shown.firstIndex { $0.threadId == selection }.map { $0 + d } ?? 0
        let id = shown[max(0, min(shown.count - 1, i))].threadId
        open(id)
        proxy.scrollTo(id)
    }
}

/// Banks and shops write from a name ("JX-SBIUPI-S"), not a number.
func isBusinessSender(_ address: String) -> Bool { address.contains(where: \.isLetter) }

extension MessagesPane {
    /// From the call card's Message button: open that person's conversation, or a new message to them.
    private func openRequestedConversation() {
        guard let number = model.composeTo else { return }
        model.composeTo = nil
        if !openExisting(number, "") {
            composeNumber = number
            composingNew = true
        }
    }
}

/// When a message was sent, the way Messages lists it: time today, "Yesterday", weekday this week, else a date.
func messageDate(_ ms: Int64) -> String {
    let d = Date(timeIntervalSince1970: Double(ms) / 1000)
    let cal = Calendar.current
    if cal.isDateInToday(d) { return d.formatted(date: .omitted, time: .shortened) }
    if cal.isDateInYesterday(d) { return "Yesterday" }
    if let days = cal.dateComponents([.day], from: d, to: Date()).day, days < 7 { return d.formatted(.dateTime.weekday(.wide)) }
    return d.formatted(date: .numeric, time: .omitted)
}

/// A conversation: blue dot if unread, photo or monogram, name, two lines of the latest message, date.
private struct ThreadRow: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var photos: ContactPhotos
    let thread: SmsThread
    let selected: Bool
    let divider: Bool
    @State private var hover = false

    private var contact: Contact? { contactMatching(thread.addresses.first, in: model.state.phoneBook.contacts) }
    private var title: String {
        thread.contactName ?? contact?.name ?? thread.addresses.map(prettyNumber).joined(separator: ", ")
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Circle().fill(thread.unreadCount > 0 ? (selected ? Color.white : Color.accentColor) : .clear)
                .frame(width: 8, height: 8).padding(.top, 18)
            PersonAvatar(name: thread.contactName ?? contact?.name, size: 44, photo: contact.flatMap { photos.small[$0.contactId] },
                         business: isBusinessSender(thread.addresses.first ?? ""))
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 6)
                    Text(messageDate(thread.date)).font(.system(size: 12))
                        .foregroundStyle(selected ? Color.white.opacity(0.8) : .secondary)
                }
                Text(thread.snippet).font(.system(size: 13)).lineLimit(2)
                    .foregroundStyle(selected ? Color.white.opacity(0.85) : .secondary)
            }
        }
        .foregroundStyle(selected ? Color.white : .primary)
        .padding(.leading, 4).padding(.trailing, 10).padding(.vertical, 8)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(selected ? Color.accentColor : hover ? Color.primary.opacity(0.06) : .clear)
        }
        .overlay(alignment: .bottom) {
            if divider && !selected {
                Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 0.5).padding(.leading, 68).padding(.trailing, 10)
            }
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .padding(.horizontal, 8)
        .task(id: contact?.contactId) {
            if let c = contact, c.hasPhoto == true { model.phoneBook.requestPhotos([c.contactId], large: false) }
        }
        .contextMenu {
            if let a = thread.addresses.first {
                if !isBusinessSender(a) {
                    Button("Call \(prettyNumber(a))") { model.calls.dial(a) }.disabled(model.connectedPhone == nil)
                    Divider()
                }
                Button(isBusinessSender(a) ? "Copy Sender" : "Copy Number") { copyToPasteboard(a) }
            }
        }
    }
}

/// The open conversation, like Messages: the person centred on top, grouped bubbles with the time only where there
/// was a pause, and a Liquid Glass field to type in.
private struct ChatView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.controlActiveState) private var windowState
    @EnvironmentObject var photos: ContactPhotos
    let selection: UUID
    let thread: SmsThread
    @State var draft = ""

    private var contact: Contact? { contactMatching(thread.addresses.first, in: model.state.phoneBook.contacts) }

    var body: some View {
        let sms = model.state.sms
        let messages = sms.messages[thread.threadId] ?? []
        let address = thread.addresses.first ?? ""
        let name = contact?.name ?? thread.contactName
        Transcript(messages: messages, loading: sms.loadingThread == thread.threadId,
                   loadEarlier: sms.hasMore[thread.threadId] == true ? { model.sms.loadMessages(thread.threadId, older: true, selection: selection) } : nil)
            .softHeaderBar {
                VStack(spacing: -6) {
                    PersonAvatar(name: name, size: 42, photo: contact.flatMap { photos.small[$0.contactId] }, business: isBusinessSender(address))
                    Text(name ?? prettyNumber(address)).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                        .padding(.horizontal, 10).frame(height: 22)
                        .liquidGlass(in: Capsule())
                }
                .padding(.top, -46) // up beside the toolbar's buttons, like Messages
                .padding(.horizontal, 24).padding(.bottom, 6)
                .frame(maxWidth: .infinity)
                .chatBarBackground(.top)
                .allowsHitTesting(false)
            }
            .softFooterBar {
                if thread.directAddress == nil {
                    Text("Open this conversation on your phone to reply.").font(.callout).padding()
                } else {
                    Composer(text: $draft, send: send)
                }
            }
            .onAppear { model.sms.loadMessages(thread.threadId, selection: selection) }
            .onChange(of: model.connectedPhone?.id) { _, id in
                if id != nil { model.sms.loadMessages(thread.threadId, selection: selection) }
            }
            .task(id: contact?.contactId) {
                if let c = contact, c.hasPhoto == true { model.phoneBook.requestPhotos([c.contactId], large: false) }
            }
            // messages on screen in the active window = read, on the phone too
            .onChange(of: thread.unreadCount > 0 && !messages.isEmpty && windowState != .inactive, initial: true) { _, reading in
                if reading { model.sms.markRead(thread.threadId, selection: selection) }
            }
    }

    private func send(_ text: String) {
        guard let address = thread.directAddress else { return }
        model.sms.send(to: address, body: text, threadId: thread.threadId, selection: selection)
    }
}

/// The bubbles, newest at the bottom.
private struct Transcript: View {
    let messages: [ChatMessage]
    var loading = false
    var loadEarlier: (() -> Void)? = nil

    var body: some View {
        let lines = Line.make(messages)
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    if let loadEarlier {
                        Button("Load Earlier Messages", action: loadEarlier).disabled(loading).buttonStyle(.link).font(.system(size: 12)).padding(.vertical, 8)
                    }
                    if loading && messages.isEmpty { ProgressView().padding() }
                    ForEach(lines) { l in
                        VStack(spacing: 0) {
                            if let t = l.time { TimeMark(date: t) }
                            Bubble(message: l.message, tail: l.tail, newest: l.newest)
                        }
                        .padding(.top, l.time == nil ? (l.opens ? 10 : 2) : 0)
                        .id(l.id)
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
            }
            .opensAtNewest()
            .onChange(of: messages.last?.id) { _, last in if let last { withAnimation { proxy.scrollTo(last, anchor: .bottom) } } }
            .onAppear { if let last = messages.last?.id { proxy.scrollTo(last, anchor: .bottom) } }
        }
    }

    /// A message and how it sits among its neighbours.
    private struct Line: Identifiable {
        let message: ChatMessage
        /// Shown above it after a pause of an hour.
        let time: Date?
        /// First / last of a run from the same side.
        let opens: Bool
        let tail: Bool
        let newest: Bool
        var id: String { message.id }

        static func make(_ all: [ChatMessage]) -> [Line] {
            func paused(_ a: ChatMessage, _ b: ChatMessage) -> Bool { b.date.timeIntervalSince(a.date) > 3600 }
            return all.enumerated().map { i, m in
                let before = i > 0 ? all[i - 1] : nil, after = i + 1 < all.count ? all[i + 1] : nil
                let pause = before.map { paused($0, m) } ?? true
                return Line(message: m, time: pause ? m.date : nil, opens: pause || before?.outgoing != m.outgoing,
                            tail: after.map { $0.outgoing != m.outgoing || paused(m, $0) } ?? true, newest: after == nil)
            }
        }
    }
}

/// "Today 8:19 PM" in the middle of the conversation.
private struct TimeMark: View {
    let date: Date
    var body: some View {
        (Text(dayTitle(date)).fontWeight(.semibold) + Text(" " + date.formatted(date: .omitted, time: .shortened)))
            .font(.system(size: 11)).foregroundStyle(.secondary)
            .padding(.top, 16).padding(.bottom, 8)
    }
}

private struct Bubble: View {
    let message: ChatMessage
    /// The last of a run has the tail.
    let tail: Bool
    /// "Sent" is shown under the newest message only.
    let newest: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let out = message.outgoing
        HStack(spacing: 0) {
            if out { Spacer(minLength: 70) }
            VStack(alignment: out ? .trailing : .leading, spacing: 3) {
                if Self.bigEmoji(message.body) {
                    Text(message.body).font(.system(size: 42)).padding(.vertical, 2)
                } else {
                    Text(Self.linked(message.body, outgoing: out))
                        .font(.system(size: 14))
                        .textSelection(.enabled)
                        .foregroundStyle(out ? .white : .primary)
                        .tint(out ? .white : .accentColor)
                        .padding(.leading, out ? 12 : 17).padding(.trailing, out ? 17 : 12).padding(.vertical, 8)
                        .background {
                            BubbleShape(outgoing: out, tail: tail)
                                .fill(out ? AnyShapeStyle(LinearGradient(colors: [Color(red: 0.17, green: 0.55, blue: 1), Color(red: 0.03, green: 0.46, blue: 0.98)],
                                                                         startPoint: .top, endPoint: .bottom))
                                          : AnyShapeStyle(Color(white: scheme == .dark ? 0.235 : 0.91)))
                        }
                }
                status
            }
            .help(message.date.formatted(date: .abbreviated, time: .shortened))
            if !out { Spacer(minLength: 70) }
        }
    }

    @ViewBuilder private var status: some View {
        Group {
            switch message.status {
            case .sending: Text("Sending…").foregroundStyle(.secondary)
            case .failed(let why):
                Label("Not Delivered" + (why.isEmpty ? "" : " · " + why), systemImage: "exclamationmark.circle.fill").foregroundStyle(.red)
            case .sent: if newest { Text("Sent").foregroundStyle(.secondary) }
            case .received: EmptyView()
            }
        }
        .font(.system(size: 11, weight: .medium)).padding(.horizontal, 8)
    }

    /// One to three emoji and nothing else: shown large, without a bubble.
    static func bigEmoji(_ s: String) -> Bool {
        let t = s.filter { !$0.isWhitespace }
        return (1...3).contains(t.count) && t.allSatisfy { c in
            guard let u = c.unicodeScalars.first else { return false }
            return u.properties.isEmojiPresentation || (u.properties.isEmoji && c.unicodeScalars.contains { $0.value == 0xFE0F })
        }
    }

    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// Web addresses underlined and clickable.
    static func linked(_ s: String, outgoing: Bool) -> AttributedString {
        var a = AttributedString(s)
        for m in detector?.matches(in: s, range: NSRange(s.startIndex..., in: s)) ?? [] {
            guard let url = m.url, let r = Range(m.range, in: s), let ar = Range(r, in: a) else { continue }
            a[ar].link = url
            a[ar].underlineStyle = .single
            if outgoing { a[ar].foregroundColor = .white }
        }
        return a
    }
}

/// A message bubble with the little tail at the bottom on its sender's side. The tail's 5 pt are part of every bubble's
/// width, so bubbles with and without one line up.
private struct BubbleShape: Shape {
    let outgoing: Bool
    let tail: Bool

    func path(in rect: CGRect) -> Path {
        let w = rect.width - 5, h = rect.height, r = min(17, h / 2) // drawn with the tail on the right
        guard tail else { return placed(Path(roundedRect: CGRect(x: 0, y: 0, width: w, height: h), cornerRadius: r, style: .continuous), rect) }
        let k = r * 0.4477 // for round corners
        var p = Path()
        p.move(to: CGPoint(x: w - r, y: h))
        p.addLine(to: CGPoint(x: r, y: h))
        p.addCurve(to: CGPoint(x: 0, y: h - r), control1: CGPoint(x: k, y: h), control2: CGPoint(x: 0, y: h - k))
        p.addLine(to: CGPoint(x: 0, y: r))
        p.addCurve(to: CGPoint(x: r, y: 0), control1: CGPoint(x: 0, y: k), control2: CGPoint(x: k, y: 0))
        p.addLine(to: CGPoint(x: w - r, y: 0))
        p.addCurve(to: CGPoint(x: w, y: r), control1: CGPoint(x: w - k, y: 0), control2: CGPoint(x: w, y: k))
        p.addLine(to: CGPoint(x: w, y: h - r * 0.65))
        p.addCurve(to: CGPoint(x: w + 5, y: h), control1: CGPoint(x: w, y: h - 2), control2: CGPoint(x: w + 5, y: h))
        p.addCurve(to: CGPoint(x: w - 7, y: h - 4), control1: CGPoint(x: w + 1, y: h + 0.5), control2: CGPoint(x: w - 4, y: h - 1.5))
        p.addCurve(to: CGPoint(x: w - r, y: h), control1: CGPoint(x: w - 11, y: h - 0.5), control2: CGPoint(x: w - r + 2, y: h))
        p.closeSubpath()
        return placed(p, rect)
    }

    private func placed(_ p: Path, _ rect: CGRect) -> Path {
        let side = outgoing ? CGAffineTransform.identity : CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: rect.width, ty: 0)
        return p.applying(side.concatenating(CGAffineTransform(translationX: rect.minX, y: rect.minY)))
    }
}

/// The glass field at the bottom, with the send button inside it once there is something to send.
private struct Composer: View {
    @Binding var text: String
    var focusOnAppear = true
    var canSend = true
    let send: (String) -> Void
    @FocusState private var typing: Bool

    var body: some View {
        let ready = canSend && !trimmed.isEmpty
        HStack(alignment: .bottom, spacing: 4) {
            TextField("Text Message", text: $text, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 14)).lineLimit(1...6)
                .focused($typing)
                .onSubmit(submit)
                .padding(.vertical, 9)
            Button(action: submit) {
                Image(systemName: "arrow.up").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Color.accentColor))
            }
            .buttonStyle(.plain)
            .opacity(ready ? 1 : 0).scaleEffect(ready ? 1 : 0.6)
            .disabled(!ready)
            .keyboardShortcut(.return, modifiers: .command)
            .help("Send (Return)").accessibilityLabel("Send")
            .padding(.bottom, 4.5)
        }
        .padding(.leading, 14).padding(.trailing, 5)
        .liquidGlass(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .padding(.horizontal, 14).padding(.top, 6).padding(.bottom, 12)
        .chatBarBackground(.bottom)
        .animation(.snappy(duration: 0.18), value: ready)
        .onAppear { if focusOnAppear { typing = true } }
    }

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func submit() {
        guard canSend, !trimmed.isEmpty else { return }
        send(trimmed)
        text = ""
    }
}

extension View {
    /// Like softHeaderBar, at the bottom.
    @ViewBuilder fileprivate func softFooterBar<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        if #available(macOS 26.0, *) {
            self.scrollEdgeEffectStyle(.soft, for: .bottom).safeAreaBar(edge: .bottom, spacing: 0, content: content)
        } else {
            self.safeAreaInset(edge: .bottom, spacing: 0, content: content)
        }
    }

    /// Opens at the bottom and stays there when earlier messages load; a short conversation starts at the top (macOS 15+).
    @ViewBuilder fileprivate func opensAtNewest() -> some View {
        if #available(macOS 15.0, *) {
            self.defaultScrollAnchor(.bottom, for: .initialOffset).defaultScrollAnchor(.bottom, for: .sizeChanges)
        } else {
            self.defaultScrollAnchor(.bottom)
        }
    }

    /// Before macOS 26 there is no soft scroll edge: the chat's bars get a frosted background.
    @ViewBuilder fileprivate func chatBarBackground(_ edge: VerticalEdge) -> some View {
        if softEdgeAvailable { self } else { self.background { Rectangle().fill(.thinMaterial).ignoresSafeArea(.container, edges: edge == .top ? .top : .bottom) } }
    }
}

// MARK: - New message

/// A new conversation, written in place like in Messages: To (names from Contacts are suggested), then the text.
/// Once the phone has sent it, the page moves on to the conversation.
private struct NewMessageView: View {
    @EnvironmentObject var model: AppModel
    /// Filled in when it was opened for someone.
    let selection: UUID
    let number: String
    let cancel: () -> Void
    /// Opens the conversation with this number (and puts the text typed so far in it); false if there is none.
    let openExisting: (String, String) -> Bool
    @State private var query = ""
    @State private var to: (name: String?, number: String)?
    @State private var draft = ""
    @FocusState private var typingTo: Bool

    var body: some View {
        let sent = to.flatMap { model.state.sms.messages["new:\($0.number)"] } ?? []
        Transcript(messages: sent)
            .overlay(alignment: .top) { if to == nil { suggestions } }
            .softHeaderBar {
                HStack(spacing: 8) {
                    Text("To:").foregroundStyle(.secondary)
                    if let to {
                        HStack(spacing: 5) {
                            Text(to.name ?? prettyNumber(to.number)).lineLimit(1)
                            if sent.isEmpty {
                                Button { self.to = nil; typingTo = true } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                                    .buttonStyle(.plain).help("Remove").accessibilityLabel("Remove")
                            }
                        }
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 10).frame(height: 24)
                        .background(Capsule().fill(Color.accentColor.opacity(0.16)))
                        .help(to.number)
                    } else {
                        TextField("Name or phone number", text: $query).textFieldStyle(.plain)
                            .focused($typingTo)
                            .onSubmit(choose)
                    }
                    Spacer(minLength: 0)
                    Button("Cancel", action: cancel).buttonStyle(.plain).foregroundStyle(Color.accentColor).keyboardShortcut(.cancelAction)
                }
                .font(.system(size: 14))
                .padding(.horizontal, 14).frame(height: 40)
                .liquidGlass(in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .padding(.horizontal, 14).padding(.vertical, 4)
                .chatBarBackground(.top)
            }
            .softFooterBar {
                Composer(text: $draft, focusOnAppear: !number.isEmpty, canSend: to != nil) { text in
                    if let to { model.sms.send(to: to.number, body: text, threadId: nil, selection: selection) }
                }
            }
            .onAppear {
                if number.isEmpty { typingTo = true } else { to = (contactMatching(number, in: model.state.phoneBook.contacts)?.name, number) }
            }
            // the phone has sent it: ask for the list, which then has this conversation, and move there
            .onChange(of: sent.last?.status) { _, s in if s == .sent { model.sms.refreshThreads() } }
            .onChange(of: model.state.sms.threads.map(\.threadId)) { _, _ in
                if let to, !sent.isEmpty { _ = openExisting(to.number, draft) }
            }
    }

    private struct Match: Identifiable {
        let name: String, number: ContactNumber, contact: Contact
        var id: String { contact.contactId + number.number }
    }

    private var matches: [Match] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        let digits = q.filter(\.isNumber)
        return Array(model.state.phoneBook.contacts.lazy
            .filter { c in c.name.localizedCaseInsensitiveContains(q) || (digits.count >= 3 && c.numbers.contains { $0.number.filter(\.isNumber).contains(digits) }) }
            .flatMap { c in c.numbers.map { Match(name: c.name, number: $0, contact: c) } }
            .prefix(7))
    }

    @ViewBuilder private var suggestions: some View {
        let found = matches
        if !found.isEmpty {
            VStack(spacing: 0) {
                ForEach(found) { m in SuggestionRow(contact: m.contact, number: m.number) { pick(m.name, m.number.number) } }
            }
            .padding(6)
            .liquidGlass(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .padding(.horizontal, 14).padding(.top, 6)
        }
    }

    /// Return in the To field: the number that was typed, else the first suggestion.
    private func choose() {
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.filter(\.isNumber).count >= 3, q.allSatisfy({ $0.isNumber || " +-()".contains($0) }) {
            pick(contactMatching(q, in: model.state.phoneBook.contacts)?.name, q)
        } else if let m = matches.first {
            pick(m.name, m.number.number)
        }
    }

    private func pick(_ name: String?, _ number: String) {
        if openExisting(number, draft) { return }
        to = (name, number)
        query = ""
    }
}

private struct SuggestionRow: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var photos: ContactPhotos
    let contact: Contact
    let number: ContactNumber
    let pick: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: pick) {
            HStack(spacing: 10) {
                PersonAvatar(name: contact.name, size: 30, photo: photos.small[contact.contactId])
                VStack(alignment: .leading, spacing: 1) {
                    Text(contact.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Text([number.label?.lowercased(), prettyNumber(number.number)].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(hover ? 0.08 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hover = $0 }
        .task { if contact.hasPhoto == true { model.phoneBook.requestPhotos([contact.contactId], large: false) } }
    }
}
