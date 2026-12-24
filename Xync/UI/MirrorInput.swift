import AppKit
import UniformTypeIdentifiers
import XyncCore

// MARK: - Keyboard

/// The Mac's keyboard types into the phone (PROTOCOL.md §6.9). Going through macOS's text input means every keyboard
/// layout, dead key and input method (Hindi, Gujarati, Pinyin…) works, with the user's own key bindings.
extension MirrorVideoView: NSTextInputClient {
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, !hasMarkedText() { feature?.key("back"); return } // Esc
        interpretKeyEvents([event])
    }

    /// The Edit menu's shortcuts. Handled here because there's no text view for the menu to talk to.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.isKeyWindow == true, window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        switch (flags, event.charactersIgnoringModifiers?.lowercased()) {
        case (.command, "v"): paste()
        case (.command, "c"): feature?.edit("copy")
        case (.command, "x"): feature?.edit("cut")
        case (.command, "a"): feature?.edit("select_all")
        case (.command, "z"): feature?.edit("undo")
        case ([.command, .shift], "z"): feature?.edit("redo")
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    private func paste() {
        if let text = NSPasteboard.general.string(forType: .string), !text.isEmpty { feature?.type(text) }
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        markedText = ""
        let text = (string as? NSAttributedString)?.string ?? string as? String ?? ""
        if !text.isEmpty { feature?.type(text) }
    }

    /// What the user's key bindings turn a key into → what the phone does.
    private static let commands: [Selector: (action: String, by: String?, shift: Bool)] = {
        var c: [Selector: (String, String?, Bool)] = [
            #selector(insertNewline(_:)): ("enter", nil, false),
            #selector(insertLineBreak(_:)): ("enter", nil, true),
            #selector(insertNewlineIgnoringFieldEditor(_:)): ("enter", nil, true),
            #selector(insertTab(_:)): ("tab", nil, false),
            #selector(insertBacktab(_:)): ("tab", nil, true),
            #selector(deleteBackward(_:)): ("backspace", nil, false),
            #selector(deleteWordBackward(_:)): ("backspace", "word", false),
            #selector(deleteToBeginningOfLine(_:)): ("backspace", "line", false),
            #selector(deleteForward(_:)): ("delete", nil, false),
            #selector(deleteWordForward(_:)): ("delete", "word", false),
            #selector(deleteToEndOfLine(_:)): ("delete", "line", false),
            #selector(deleteToEndOfParagraph(_:)): ("delete", "line", false),
        ]
        for (name, action, by) in [("moveLeft", "left", nil), ("moveRight", "right", nil), ("moveUp", "up", nil), ("moveDown", "down", nil),
                                   ("moveBackward", "left", nil), ("moveForward", "right", nil),
                                   ("moveWordLeft", "left", "word"), ("moveWordRight", "right", "word"),
                                   ("moveToLeftEndOfLine", "left", "line"), ("moveToRightEndOfLine", "right", "line"),
                                   ("moveToBeginningOfLine", "left", "line"), ("moveToEndOfLine", "right", "line"),
                                   ("moveToBeginningOfParagraph", "left", "line"), ("moveToEndOfParagraph", "right", "line"),
                                   ("moveToBeginningOfDocument", "up", "line"), ("moveToEndOfDocument", "down", "line")] as [(String, String, String?)] {
            c[NSSelectorFromString("\(name):")] = (action, by, false)
            c[NSSelectorFromString("\(name)AndModifySelection:")] = (action, by, true)
        }
        return c
    }()

    override func doCommand(by selector: Selector) {
        guard let c = Self.commands[selector] else { return } // no beep for keys the phone has no use for
        // Shift-Return arrives as a plain newline
        let shift = c.shift || (c.action == "enter" && NSApp.currentEvent?.modifierFlags.contains(.shift) == true)
        feature?.edit(c.action, by: c.by, shift: shift)
    }

    // Text still being composed stays on the Mac until it's final.
    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        markedText = (string as? NSAttributedString)?.string ?? string as? String ?? ""
    }
    func unmarkText() {
        if !markedText.isEmpty { feature?.type(markedText) }
        markedText = ""
    }
    func hasMarkedText() -> Bool { !markedText.isEmpty }
    func markedRange() -> NSRange { markedText.isEmpty ? NSRange(location: NSNotFound, length: 0) : NSRange(location: 0, length: markedText.utf16.count) }
    func selectedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }
    /// Where the list of candidates opens: at the last click, which is usually the text field.
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        window?.convertToScreen(NSRect(origin: lastClick, size: CGSize(width: 1, height: 20))) ?? .zero
    }
}

// MARK: - Dragging items off the phone

/// Follows one drag from the phone's screen onto the Mac: when the pointer leaves the window with an item, the phone
/// hands it over and it becomes a normal Mac drag.
@MainActor
final class PhoneDragOut: NSObject, NSDraggingSource {
    private enum Stage { case idle, asking, dragging(PhoneDrag) }
    private unowned let view: MirrorVideoView
    private var stage = Stage.idle
    private var lastEvent: NSEvent?
    /// The phone says an item is being dragged.
    var phoneHasItem = false

    init(view: MirrorVideoView) { self.view = view }

    /// The phone has let go of the item: the mouse no longer moves its finger.
    var owns: Bool { if case .idle = stage { false } else { true } }

    /// Call for every mouse drag. True = the item is on its way off the phone.
    func moved(_ event: NSEvent) -> Bool {
        lastEvent = event
        if owns { return true }
        guard phoneHasItem, let feature = view.feature, !view.bounds.contains(view.convert(event.locationInWindow, from: nil)) else { return false }
        stage = .asking
        phoneHasItem = false
        feature.takeDrag { [weak self] result in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.received(result) } }
        }
        return true
    }

    /// Mouse button released. True = nothing to tell the phone.
    func released() -> Bool {
        defer { stage = .idle }
        return owns
    }

    private func received(_ result: Result<PhoneDrag, PhoneDrag.Failure>) {
        guard let drag = try? result.get() else {
            if case .asking = stage { NSSound.beep() }
            return // the stage ends with the mouse button
        }
        guard case .asking = stage, NSEvent.pressedMouseButtons & 1 == 1, let event = lastEvent, view.window != nil else {
            view.feature?.cancelDrag(drag) // let go before the item was here
            stage = .idle
            return
        }
        stage = .dragging(drag)
        let at = view.convert(event.locationInWindow, from: nil)
        let items = drag.items.indices.map { i in
            let file = DraggedPhoneFile(drag: drag, index: i)
            let item = NSDraggingItem(pasteboardWriter: file)
            let icon = NSWorkspace.shared.icon(for: file.contentType)
            item.setDraggingFrame(NSRect(x: at.x - 32, y: at.y - 32, width: 64, height: 64), contents: icon)
            return item
        }
        let session = view.beginDraggingSession(with: items, event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = false // its place is on the phone
        session.draggingFormation = items.count > 1 ? .pile : .none
        for i in drag.items.indices where drag.items[i].mime.hasPrefix("image/") { showPicture(i, of: drag, in: session) }
    }

    /// Swaps a photo's icon for the photo itself once it has arrived.
    private func showPicture(_ index: Int, of drag: PhoneDrag, in session: NSDraggingSession) {
        drag.whenReady(index) { [weak self, weak session] result in
            guard let url = try? result.get(), let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                      kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                      kCGImageSourceThumbnailMaxPixelSize: 320] as CFDictionary) else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let session, case .dragging(let current) = self.stage, current === drag else { return }
                    let scale = 130 / CGFloat(max(cg.width, cg.height))
                    let size = CGSize(width: CGFloat(cg.width) * scale, height: CGFloat(cg.height) * scale)
                    session.enumerateDraggingItems(options: [], for: self.view, classes: [NSPasteboardItem.self], searchOptions: [:]) { item, i, _ in
                        guard i == index else { return }
                        let f = item.draggingFrame
                        item.setDraggingFrame(NSRect(x: f.midX - size.width / 2, y: f.midY - size.height / 2, width: size.width, height: size.height),
                                              contents: NSImage(cgImage: cg, size: size))
                    }
                }
            }
        }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if case .dragging(let drag) = stage, operation == [] { view.feature?.cancelDrag(drag) }
        stage = .idle
    }
}

/// One dragged item on the pasteboard. Finder and Apple's apps take the promise and wait for it themselves; apps that
/// only know files ask for a file URL when it's dropped, and get it as soon as the copy is complete.
private final class DraggedPhoneFile: NSFilePromiseProvider, NSFilePromiseProviderDelegate {
    /// Above this an app asking for the file itself would have to wait too long.
    private static let largestDirect: Int64 = 100 << 20
    private static let queue: OperationQueue = { let q = OperationQueue(); q.qualityOfService = .userInitiated; return q }()

    private var drag: PhoneDrag!
    private var index = 0
    private(set) var contentType = UTType.data

    convenience init(drag: PhoneDrag, index: Int) {
        let item = drag.items[index]
        let ext = (item.name as NSString).pathExtension
        let type = UTType(filenameExtension: ext) ?? UTType(mimeType: item.mime) ?? .data
        self.init()
        self.drag = drag
        self.index = index
        contentType = type
        fileType = type.identifier
        delegate = self
    }

    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        super.writableTypes(for: pasteboard) + (drag.totalSize <= Self.largestDirect ? [.fileURL] : [])
    }

    override func writingOptions(forType type: NSPasteboard.PasteboardType, pasteboard: NSPasteboard) -> NSPasteboard.WritingOptions {
        type == .fileURL ? .promised : super.writingOptions(forType: type, pasteboard: pasteboard)
    }

    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        guard type == .fileURL else { return super.pasteboardPropertyList(forType: type) }
        return drag.wait(index, timeout: 15).flatMap { ($0 as NSURL).pasteboardPropertyList(forType: .fileURL) }
    }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        FilesFeature.sanitize(drag.items[index].name)
    }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping ((any Error)?) -> Void) {
        drag.whenReady(index) { result in
            do { try FileManager.default.copyItem(at: result.get(), to: url); completionHandler(nil) }
            catch { completionHandler(error) }
        }
    }

    func operationQueue(for provider: NSFilePromiseProvider) -> OperationQueue { Self.queue }
}
