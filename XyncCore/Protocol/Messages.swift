// Typed models for every message in protocol/PROTOCOL.md §6 (generated once from protocol/schema.json,
// now maintained by hand: change PROTOCOL.md + schema.json + fixtures first, then this file and the Kotlin twin).
// The wire "type" is each struct's static `type`; see Wire.swift for encoding/decoding.

import Foundation

// MARK: - Shared objects

public struct MediaItem: Codable, Equatable, Hashable, Sendable {
    public var mediaId: String
    public var name: String
    public var mime: String
    public var video: Bool
    public var size: Int64
    public var taken: Int64
    public var width: Int
    public var height: Int
    public var albumId: String
    public var durationMs: Int64?

    public init(mediaId: String, name: String, mime: String, video: Bool, size: Int64, taken: Int64, width: Int, height: Int, albumId: String, durationMs: Int64? = nil) {
        self.mediaId = mediaId
        self.name = name
        self.mime = mime
        self.video = video
        self.size = size
        self.taken = taken
        self.width = width
        self.height = height
        self.albumId = albumId
        self.durationMs = durationMs
    }
}

public struct MediaAlbum: Codable, Equatable, Hashable, Sendable {
    public var albumId: String
    public var name: String
    public var count: Int
    public var coverId: String

    public init(albumId: String, name: String, count: Int, coverId: String) {
        self.albumId = albumId
        self.name = name
        self.count = count
        self.coverId = coverId
    }
}

public struct MediaThumb: Codable, Equatable, Sendable {
    public var mediaId: String
    public var length: Int

    public init(mediaId: String, length: Int) {
        self.mediaId = mediaId
        self.length = length
    }
}

public struct NotificationData: Codable, Equatable, Sendable {
    public var key: String
    public var packageName: String
    public var appName: String
    public var title: String
    public var text: String
    public var canReply: Bool
    public var postedAt: Int64
    public var iconPng: String?

    public init(key: String, packageName: String, appName: String, title: String, text: String, canReply: Bool, postedAt: Int64, iconPng: String? = nil) {
        self.key = key
        self.packageName = packageName
        self.appName = appName
        self.title = title
        self.text = text
        self.canReply = canReply
        self.postedAt = postedAt
        self.iconPng = iconPng
    }
}

public struct DndView: Codable, Equatable, Sendable {
    public var on: Bool

    public init(on: Bool) {
        self.on = on
    }
}

public struct BatteryView: Codable, Equatable, Sendable {
    public var level: Int
    public var charging: Bool

    public init(level: Int, charging: Bool) {
        self.level = level
        self.charging = charging
    }
}

public struct CallView: Codable, Equatable, Sendable {
    public var state: String
    public var number: String?
    public var contactName: String?
    public var muted: Bool?

    public init(state: String, number: String? = nil, contactName: String? = nil, muted: Bool? = nil) {
        self.state = state
        self.number = number
        self.contactName = contactName
        self.muted = muted
    }
}

public struct ClipboardView: Codable, Equatable, Sendable {
    public var hash: String
    public var ts: Int64

    public init(hash: String, ts: Int64) {
        self.hash = hash
        self.ts = ts
    }
}

public struct SmsThread: Codable, Equatable, Sendable {
    public var threadId: String
    public var addresses: [String]
    public var contactName: String?
    public var snippet: String
    public var date: Int64
    public var unreadCount: Int

    public init(threadId: String, addresses: [String], contactName: String? = nil, snippet: String, date: Int64, unreadCount: Int) {
        self.threadId = threadId
        self.addresses = addresses
        self.contactName = contactName
        self.snippet = snippet
        self.date = date
        self.unreadCount = unreadCount
    }
}

public struct CallLogEntry: Codable, Equatable, Sendable {
    public var callId: String
    public var number: String?
    public var contactName: String?
    public var date: Int64
    public var durationSec: Int
    public var kind: String

    public init(callId: String, number: String? = nil, contactName: String? = nil, date: Int64, durationSec: Int, kind: String) {
        self.callId = callId
        self.number = number
        self.contactName = contactName
        self.date = date
        self.durationSec = durationSec
        self.kind = kind
    }
}

public struct ContactNumber: Codable, Equatable, Sendable {
    public var number: String
    public var label: String?

    public init(number: String, label: String? = nil) {
        self.number = number
        self.label = label
    }
}

public struct Contact: Codable, Equatable, Sendable {
    public var contactId: String
    public var name: String
    public var numbers: [ContactNumber]
    public var starred: Bool
    public var hasPhoto: Bool?

    public init(contactId: String, name: String, numbers: [ContactNumber], starred: Bool, hasPhoto: Bool? = nil) {
        self.contactId = contactId
        self.name = name
        self.numbers = numbers
        self.starred = starred
        self.hasPhoto = hasPhoto
    }
}

/// An app on the phone, for the per-app notification switches.
public struct NotifApp: Codable, Equatable, Sendable {
    public var packageName: String
    public var name: String
    /// Base64 PNG of the app's own icon.
    public var iconPng: String?

    public init(packageName: String, name: String, iconPng: String? = nil) {
        self.packageName = packageName
        self.name = name
        self.iconPng = iconPng
    }
}

public struct ContactPhoto: Codable, Equatable, Sendable {
    public var contactId: String
    /// Base64 JPEG.
    public var jpeg: String

    public init(contactId: String, jpeg: String) {
        self.contactId = contactId
        self.jpeg = jpeg
    }
}

public struct FsVolume: Codable, Equatable, Sendable {
    public var label: String
    public var kind: String
    public var total: Int64
    public var free: Int64
    public var writable: Bool

    public init(label: String, kind: String, total: Int64, free: Int64, writable: Bool) {
        self.label = label
        self.kind = kind
        self.total = total
        self.free = free
        self.writable = writable
    }
}

public struct FsEntry: Codable, Equatable, Sendable {
    public var name: String
    public var dir: Bool
    public var size: Int64
    public var modified: Int64
    /// Only on top-level entries (§6.11), where `name` is the volume id.
    public var volume: FsVolume?

    public init(name: String, dir: Bool, size: Int64, modified: Int64, volume: FsVolume? = nil) {
        self.name = name
        self.dir = dir
        self.size = size
        self.modified = modified
        self.volume = volume
    }
}

public struct SmsMessage: Codable, Equatable, Sendable {
    public var msgId: String
    public var threadId: String
    public var address: String
    public var contactName: String?
    public var body: String
    public var date: Int64
    public var box: String
    public var read: Bool

    public init(msgId: String, threadId: String, address: String, contactName: String? = nil, body: String, date: Int64, box: String, read: Bool) {
        self.msgId = msgId
        self.threadId = threadId
        self.address = address
        self.contactName = contactName
        self.body = body
        self.date = date
        self.box = box
        self.read = read
    }
}

// MARK: - Messages

public struct HelloCommit: XyncMessage {
    public static let type = "hello.commit"
    public var id: String
    public var ts: Int64
    public var commit: String

    public init(commit: String, id: String = newId(), ts: Int64 = nowMs()) {
        self.commit = commit
        self.id = id
        self.ts = ts
    }
}

public struct Hello: XyncMessage {
    public static let type = "hello"
    public var id: String
    public var ts: Int64
    public var deviceId: String
    public var name: String
    public var platform: String
    public var protocolVersion: Int
    public var identityPub: String
    public var ephemeralPub: String

    public init(deviceId: String, name: String, platform: String, protocolVersion: Int, identityPub: String, ephemeralPub: String, id: String = newId(), ts: Int64 = nowMs()) {
        self.deviceId = deviceId
        self.name = name
        self.platform = platform
        self.protocolVersion = protocolVersion
        self.identityPub = identityPub
        self.ephemeralPub = ephemeralPub
        self.id = id
        self.ts = ts
    }
}

public struct ErrorMsg: XyncMessage {
    public static let type = "error"
    public var id: String
    public var ts: Int64
    public var code: String
    public var message: String?

    public init(code: String, message: String? = nil, id: String = newId(), ts: Int64 = nowMs()) {
        self.code = code
        self.message = message
        self.id = id
        self.ts = ts
    }
}

/// The phone's user asked to connect: ends a "Disconnect" on the Mac (§4.11).
public struct SessionResume: XyncMessage {
    public static let type = "session.resume"
    public var id: String
    public var ts: Int64

    public init(id: String = newId(), ts: Int64 = nowMs()) {
        self.id = id
        self.ts = ts
    }
}

public struct PairRequest: XyncMessage {
    public static let type = "pair.request"
    public var id: String
    public var ts: Int64
    /// Phone only: proof that it scanned this Mac's QR code (§4.12).
    public var proof: String?

    public init(proof: String? = nil, id: String = newId(), ts: Int64 = nowMs()) {
        self.proof = proof
        self.id = id
        self.ts = ts
    }
}

public struct PairConfirm: XyncMessage {
    public static let type = "pair.confirm"
    public var id: String
    public var ts: Int64

    public init(id: String = newId(), ts: Int64 = nowMs()) {
        self.id = id
        self.ts = ts
    }
}

public struct PairReject: XyncMessage {
    public static let type = "pair.reject"
    public var id: String
    public var ts: Int64
    public var reason: String?

    public init(reason: String? = nil, id: String = newId(), ts: Int64 = nowMs()) {
        self.reason = reason
        self.id = id
        self.ts = ts
    }
}

public struct Ping: XyncMessage {
    public static let type = "ping"
    public var id: String
    public var ts: Int64

    public init(id: String = newId(), ts: Int64 = nowMs()) {
        self.id = id
        self.ts = ts
    }
}

public struct Pong: XyncMessage {
    public static let type = "pong"
    public var id: String
    public var ts: Int64
    public var refId: String

    public init(refId: String, id: String = newId(), ts: Int64 = nowMs()) {
        self.refId = refId
        self.id = id
        self.ts = ts
    }
}

public struct Ack: XyncMessage {
    public static let type = "ack"
    public var id: String
    public var ts: Int64
    public var refId: String
    public var ok: Bool
    public var error: String?

    public init(refId: String, ok: Bool, error: String? = nil, id: String = newId(), ts: Int64 = nowMs()) {
        self.refId = refId
        self.ok = ok
        self.error = error
        self.id = id
        self.ts = ts
    }
}

public struct SyncSnapshot: XyncMessage {
    public static let type = "sync.snapshot"
    public var id: String
    public var ts: Int64
    public var notifications: [NotificationData]
    public var dnd: DndView
    public var battery: BatteryView?
    public var call: CallView?
    public var clipboard: ClipboardView?

    public init(notifications: [NotificationData], dnd: DndView, battery: BatteryView? = nil, call: CallView? = nil, clipboard: ClipboardView? = nil, id: String = newId(), ts: Int64 = nowMs()) {
        self.notifications = notifications
        self.dnd = dnd
        self.battery = battery
        self.call = call
        self.clipboard = clipboard
        self.id = id
        self.ts = ts
    }
}

public struct BatteryMsg: XyncMessage {
    public static let type = "battery"
    public var id: String
    public var ts: Int64
    public var level: Int
    public var charging: Bool

    public init(level: Int, charging: Bool, id: String = newId(), ts: Int64 = nowMs()) {
        self.level = level
        self.charging = charging
        self.id = id
        self.ts = ts
    }
}

public struct ClipboardMsg: XyncMessage {
    public static let type = "clipboard"
    public var id: String
    public var ts: Int64
    public var text: String
    public var hash: String
    public var origin: String

    public init(text: String, hash: String, origin: String, id: String = newId(), ts: Int64 = nowMs()) {
        self.text = text
        self.hash = hash
        self.origin = origin
        self.id = id
        self.ts = ts
    }
}

/// One piece of a picture on the clipboard (PROTOCOL.md §6.3).
public struct ClipboardImage: XyncMessage {
    public static let type = "clipboard.image"
    public var id: String
    public var ts: Int64
    public var hash: String
    public var origin: String
    public var mime: String
    public var size: Int
    public var offset: Int
    public var payloadSize: Int

    public init(hash: String, origin: String, mime: String, size: Int, offset: Int, payloadSize: Int, id: String = newId(), ts: Int64 = nowMs()) {
        self.hash = hash
        self.origin = origin
        self.mime = mime
        self.size = size
        self.offset = offset
        self.payloadSize = payloadSize
        self.id = id
        self.ts = ts
    }
}

public struct NotifPosted: XyncMessage {
    public static let type = "notif.posted"
    public var id: String
    public var ts: Int64
    public var key: String
    public var packageName: String
    public var appName: String
    public var title: String
    public var text: String
    public var canReply: Bool
    public var postedAt: Int64
    public var iconPng: String?

    public init(key: String, packageName: String, appName: String, title: String, text: String, canReply: Bool, postedAt: Int64, iconPng: String? = nil, id: String = newId(), ts: Int64 = nowMs()) {
        self.key = key
        self.packageName = packageName
        self.appName = appName
        self.title = title
        self.text = text
        self.canReply = canReply
        self.postedAt = postedAt
        self.iconPng = iconPng
        self.id = id
        self.ts = ts
    }
}

public struct NotifRemoved: XyncMessage {
    public static let type = "notif.removed"
    public var id: String
    public var ts: Int64
    public var key: String

    public init(key: String, id: String = newId(), ts: Int64 = nowMs()) {
        self.key = key
        self.id = id
        self.ts = ts
    }
}

public struct NotifReply: XyncMessage {
    public static let type = "notif.reply"
    public var id: String
    public var ts: Int64
    public var key: String
    public var text: String

    public init(key: String, text: String, id: String = newId(), ts: Int64 = nowMs()) {
        self.key = key
        self.text = text
        self.id = id
        self.ts = ts
    }
}

public struct NotifDismiss: XyncMessage {
    public static let type = "notif.dismiss"
    public var id: String
    public var ts: Int64
    public var key: String

    public init(key: String, id: String = newId(), ts: Int64 = nowMs()) {
        self.key = key
        self.id = id
        self.ts = ts
    }
}

public struct NotifAppsGet: XyncMessage {
    public static let type = "notif.apps.get"
    public var id: String
    public var ts: Int64
    public var limit: Int
    public var offset: Int?

    public init(limit: Int, offset: Int? = nil, id: String = newId(), ts: Int64 = nowMs()) {
        self.limit = limit
        self.offset = offset
        self.id = id
        self.ts = ts
    }
}

public struct NotifApps: XyncMessage {
    public static let type = "notif.apps"
    public var id: String
    public var ts: Int64
    public var refId: String
    public var apps: [NotifApp]
    public var hasMore: Bool

    public init(refId: String, apps: [NotifApp], hasMore: Bool, id: String = newId(), ts: Int64 = nowMs()) {
        self.refId = refId
        self.apps = apps
        self.hasMore = hasMore
        self.id = id
        self.ts = ts
    }
}

public struct FileOffer: XyncMessage {
    public static let type = "file.offer"
    public var id: String
    public var ts: Int64
    public var fileId: String
    public var name: String
    public var size: Int64
    public var mime: String
    /// PROTOCOL.md §6.11: the fs.pull this file answers, and its path inside the pulled item (P→M).
    public var pullId: String?
    public var relPath: String?
    /// PROTOCOL.md §6.11: phone folder to save into (M→P).
    public var destDir: String?

    public init(fileId: String, name: String, size: Int64, mime: String, pullId: String? = nil, relPath: String? = nil,
                destDir: String? = nil, id: String = newId(), ts: Int64 = nowMs()) {
        self.fileId = fileId
        self.name = name
        self.size = size
        self.mime = mime
        self.pullId = pullId
        self.relPath = relPath
        self.destDir = destDir
        self.id = id
        self.ts = ts
    }
}

public struct FileAccept: XyncMessage {
    public static let type = "file.accept"
    public var id: String
    public var ts: Int64
    public var fileId: String
    public var offset: Int64

    public init(fileId: String, offset: Int64, id: String = newId(), ts: Int64 = nowMs()) {
        self.fileId = fileId
        self.offset = offset
        self.id = id
        self.ts = ts
    }
}

public struct FileReject: XyncMessage {
    public static let type = "file.reject"
    public var id: String
    public var ts: Int64
    public var fileId: String
    public var reason: String?

    public init(fileId: String, reason: String? = nil, id: String = newId(), ts: Int64 = nowMs()) {
        self.fileId = fileId
        self.reason = reason
        self.id = id
        self.ts = ts
    }
}

public struct FileChunk: XyncMessage {
    public static let type = "file.chunk"
    public var id: String
    public var ts: Int64
    public var fileId: String
    public var offset: Int64
    public var payloadSize: Int

    public init(fileId: String, offset: Int64, payloadSize: Int, id: String = newId(), ts: Int64 = nowMs()) {
        self.fileId = fileId
        self.offset = offset
        self.payloadSize = payloadSize
        self.id = id
        self.ts = ts
    }
}

public struct FileDone: XyncMessage {
    public static let type = "file.done"
    public var id: String
    public var ts: Int64
    public var fileId: String
    public var sha256: String

    public init(fileId: String, sha256: String, id: String = newId(), ts: Int64 = nowMs()) {
        self.fileId = fileId
        self.sha256 = sha256
        self.id = id
        self.ts = ts
    }
}

public struct FileCancel: XyncMessage {
    public static let type = "file.cancel"
    public var id: String
    public var ts: Int64
    public var fileId: String
    public var reason: String?
    public var pullId: String?

    public init(fileId: String, reason: String? = nil, id: String = newId(), ts: Int64 = nowMs(), pullId: String? = nil) {
        self.fileId = fileId
        self.reason = reason
        self.pullId = pullId
        self.id = id
        self.ts = ts
    }
}

public struct SmsThreadsGet: XyncMessage {
    public static let type = "sms.threads.get"
    public var id: String
    public var ts: Int64
    public var limit: Int
    public var before: Int64?

    public init(limit: Int, before: Int64? = nil, id: String = newId(), ts: Int64 = nowMs()) {
        self.limit = limit
        self.before = before
        self.id = id
        self.ts = ts
    }
}

public struct SmsThreads: XyncMessage {
    public static let type = "sms.threads"
    public var id: String
    public var ts: Int64
    public var refId: String
    public var threads: [SmsThread]
    public var hasMore: Bool

    public init(refId: String, threads: [SmsThread], hasMore: Bool, id: String = newId(), ts: Int64 = nowMs()) {
        self.refId = refId
        self.threads = threads
        self.hasMore = hasMore
        self.id = id
        self.ts = ts
    }
}

public struct SmsMessagesGet: XyncMessage {
    public static let type = "sms.messages.get"
    public var id: String
    public var ts: Int64
    public var threadId: String
    public var limit: Int
    public var before: Int64?

    public init(threadId: String, limit: Int, before: Int64? = nil, id: String = newId(), ts: Int64 = nowMs()) {
        self.threadId = threadId
        self.limit = limit
        self.before = before
        self.id = id
        self.ts = ts
    }
}

public struct SmsMessages: XyncMessage {
    public static let type = "sms.messages"
    public var id: String
    public var ts: Int64
    public var refId: String
    public var threadId: String
    public var messages: [SmsMessage]
    public var hasMore: Bool

    public init(refId: String, threadId: String, messages: [SmsMessage], hasMore: Bool, id: String = newId(), ts: Int64 = nowMs()) {
        self.refId = refId
        self.threadId = threadId
        self.messages = messages
        self.hasMore = hasMore
        self.id = id
        self.ts = ts
    }
}

public struct SmsReceived: XyncMessage {
    public static let type = "sms.received"
    public var id: String
    public var ts: Int64
    public var message: SmsMessage

    public init(message: SmsMessage, id: String = newId(), ts: Int64 = nowMs()) {
        self.message = message
        self.id = id
        self.ts = ts
    }
}

public struct SmsSend: XyncMessage {
    public static let type = "sms.send"
    public var id: String
    public var ts: Int64
    public var address: String
    public var body: String

    public init(address: String, body: String, id: String = newId(), ts: Int64 = nowMs()) {
        self.address = address
        self.body = body
        self.id = id
        self.ts = ts
    }
}

public struct SmsRead: XyncMessage {
    public static let type = "sms.read"
    public var id: String
    public var ts: Int64
    public var threadId: String
    public var upTo: Int64

    public init(threadId: String, upTo: Int64, id: String = newId(), ts: Int64 = nowMs()) {
        self.threadId = threadId
        self.upTo = upTo
        self.id = id
        self.ts = ts
    }
}

public struct CallsRead: XyncMessage {
    public static let type = "calls.read"
    public var id: String
    public var ts: Int64
    public var upTo: Int64

    public init(upTo: Int64, id: String = newId(), ts: Int64 = nowMs()) {
        self.upTo = upTo
        self.id = id
        self.ts = ts
    }
}

public struct CallsLogGet: XyncMessage {
    public static let type = "calls.log.get"
    public var id: String
    public var ts: Int64
    public var limit: Int
    public var before: Int64?

    public init(limit: Int, before: Int64? = nil, id: String = newId(), ts: Int64 = nowMs()) {
        self.limit = limit
        self.before = before
        self.id = id
        self.ts = ts
    }
}

public struct CallsLog: XyncMessage {
    public static let type = "calls.log"
    public var id: String
    public var ts: Int64
    public var refId: String
    public var calls: [CallLogEntry]
    public var hasMore: Bool

    public init(refId: String, calls: [CallLogEntry], hasMore: Bool, id: String = newId(), ts: Int64 = nowMs()) {
        self.refId = refId
        self.calls = calls
        self.hasMore = hasMore
        self.id = id
        self.ts = ts
    }
}

public struct ContactsGet: XyncMessage {
    public static let type = "contacts.get"
    public var id: String
    public var ts: Int64
    public var limit: Int
    public var offset: Int?

    public init(limit: Int, offset: Int? = nil, id: String = newId(), ts: Int64 = nowMs()) {
        self.limit = limit
        self.offset = offset
        self.id = id
        self.ts = ts
    }
}

public struct ContactsMsg: XyncMessage {
    public static let type = "contacts"
    public var id: String
    public var ts: Int64
    public var refId: String
    public var contacts: [Contact]
    public var hasMore: Bool

    public init(refId: String, contacts: [Contact], hasMore: Bool, id: String = newId(), ts: Int64 = nowMs()) {
        self.refId = refId
        self.contacts = contacts
        self.hasMore = hasMore
        self.id = id
        self.ts = ts
    }
}

public struct ContactsPhotosGet: XyncMessage {
    public static let type = "contacts.photos.get"
    public var id: String
    public var ts: Int64
    public var contactIds: [String]
    public var size: String

    public init(contactIds: [String], size: String, id: String = newId(), ts: Int64 = nowMs()) {
        self.contactIds = contactIds
        self.size = size
        self.id = id
        self.ts = ts
    }
}

public struct ContactsPhotos: XyncMessage {
    public static let type = "contacts.photos"
    public var id: String
    public var ts: Int64
    public var refId: String
    public var size: String
    public var photos: [ContactPhoto]

    public init(refId: String, size: String, photos: [ContactPhoto], id: String = newId(), ts: Int64 = nowMs()) {
        self.refId = refId
        self.size = size
        self.photos = photos
        self.id = id
        self.ts = ts
    }
}

public struct FsList: XyncMessage {
    public static let type = "fs.list"
    public var id: String
    public var ts: Int64
    public var path: String

    public init(path: String, id: String = newId(), ts: Int64 = nowMs()) {
        self.path = path
        self.id = id
        self.ts = ts
    }
}

public struct FsListing: XyncMessage {
    public static let type = "fs.listing"
    public var id: String
    public var ts: Int64
    public var refId: String
    public var path: String
    public var entries: [FsEntry]
    public var error: String?

    public init(refId: String, path: String, entries: [FsEntry], error: String? = nil, id: String = newId(), ts: Int64 = nowMs()) {
        self.refId = refId
        self.path = path
        self.entries = entries
        self.error = error
        self.id = id
        self.ts = ts
    }
}

public struct FsPull: XyncMessage {
    public static let type = "fs.pull"
    public var id: String
    public var ts: Int64
    public var path: String

    public init(path: String, id: String = newId(), ts: Int64 = nowMs()) {
        self.path = path
        self.id = id
        self.ts = ts
    }
}

public struct FsPulling: XyncMessage {
    public static let type = "fs.pulling"
    public var id: String
    public var ts: Int64
    public var refId: String
    public var files: Int
    public var bytes: Int64
    public var error: String?

    public init(refId: String, files: Int, bytes: Int64, error: String? = nil, id: String = newId(), ts: Int64 = nowMs()) {
        self.refId = refId
        self.files = files
        self.bytes = bytes
        self.error = error
        self.id = id
        self.ts = ts
    }
}

public struct FsMkdir: XyncMessage {
    public static let type = "fs.mkdir"
    public var id: String
    public var ts: Int64
    public var path: String

    public init(path: String, id: String = newId(), ts: Int64 = nowMs()) {
        self.path = path
        self.id = id
        self.ts = ts
    }
}

public struct FsCopy: XyncMessage {
    public static let type = "fs.copy"
    public var id: String
    public var ts: Int64
    public var paths: [String]
    public var destDir: String
    public var move: Bool

    public init(paths: [String], destDir: String, move: Bool, id: String = newId(), ts: Int64 = nowMs()) {
        self.paths = paths
        self.destDir = destDir
        self.move = move
        self.id = id
        self.ts = ts
    }
}

public struct FsDelete: XyncMessage {
    public static let type = "fs.delete"
    public var id: String
    public var ts: Int64
    public var paths: [String]

    public init(paths: [String], id: String = newId(), ts: Int64 = nowMs()) {
        self.paths = paths
        self.id = id
        self.ts = ts
    }
}

public struct FsChanged: XyncMessage {
    public static let type = "fs.changed"
    public var id: String
    public var ts: Int64
    public var refId: String
    public var error: String?

    public init(refId: String, error: String? = nil, id: String = newId(), ts: Int64 = nowMs()) {
        self.refId = refId
        self.error = error
        self.id = id
        self.ts = ts
    }
}

// MARK: - Photos & videos (§6.12)

public struct MediaGet: XyncMessage {
    public static let type = "media.get"
    public var id: String
    public var ts: Int64
    public var limit: Int
    public var offset: Int?
    public var albumId: String?
    public var kind: String?

    public init(limit: Int, offset: Int? = nil, albumId: String? = nil, kind: String? = nil, id: String = newId(), ts: Int64 = nowMs()) {
        self.limit = limit
        self.offset = offset
        self.albumId = albumId
        self.kind = kind
        self.id = id
        self.ts = ts
    }
}

/// Wire type "media".
public struct MediaList: XyncMessage {
    public static let type = "media"
    public var id: String
    public var ts: Int64
    public var refId: String
    public var items: [MediaItem]
    public var hasMore: Bool
    public var total: Int
    public var limited: Bool?
    public var error: String?

    public init(refId: String, items: [MediaItem], hasMore: Bool, total: Int, limited: Bool? = nil, error: String? = nil, id: String = newId(), ts: Int64 = nowMs()) {
        self.refId = refId
        self.items = items
        self.hasMore = hasMore
        self.total = total
        self.limited = limited
        self.error = error
        self.id = id
        self.ts = ts
    }
}

public struct MediaAlbumsGet: XyncMessage {
    public static let type = "media.albums.get"
    public var id: String
    public var ts: Int64

    public init(id: String = newId(), ts: Int64 = nowMs()) {
        self.id = id
        self.ts = ts
    }
}

public struct MediaAlbums: XyncMessage {
    public static let type = "media.albums"
    public var id: String
    public var ts: Int64
    public var refId: String
    public var albums: [MediaAlbum]
    public var error: String?

    public init(refId: String, albums: [MediaAlbum], error: String? = nil, id: String = newId(), ts: Int64 = nowMs()) {
        self.refId = refId
        self.albums = albums
        self.error = error
        self.id = id
        self.ts = ts
    }
}

public struct MediaThumbsGet: XyncMessage {
    public static let type = "media.thumbs.get"
    public var id: String
    public var ts: Int64
    public var mediaIds: [String]
    public var size: String

    public init(mediaIds: [String], size: String, id: String = newId(), ts: Int64 = nowMs()) {
        self.mediaIds = mediaIds
        self.size = size
        self.id = id
        self.ts = ts
    }
}

public struct MediaThumbs: XyncMessage {
    public static let type = "media.thumbs"
    public var id: String
    public var ts: Int64
    public var refId: String
    public var size: String
    public var thumbs: [MediaThumb]
    public var missing: [String]?
    public var payloadSize: Int

    public init(refId: String, size: String, thumbs: [MediaThumb], missing: [String]? = nil, payloadSize: Int, id: String = newId(), ts: Int64 = nowMs()) {
        self.refId = refId
        self.size = size
        self.thumbs = thumbs
        self.missing = missing
        self.payloadSize = payloadSize
        self.id = id
        self.ts = ts
    }
}

public struct MediaPull: XyncMessage {
    public static let type = "media.pull"
    public var id: String
    public var ts: Int64
    public var mediaIds: [String]

    public init(mediaIds: [String], id: String = newId(), ts: Int64 = nowMs()) {
        self.mediaIds = mediaIds
        self.id = id
        self.ts = ts
    }
}

public struct MediaPulling: XyncMessage {
    public static let type = "media.pulling"
    public var id: String
    public var ts: Int64
    public var refId: String
    public var files: Int
    public var bytes: Int64
    public var error: String?

    public init(refId: String, files: Int, bytes: Int64, error: String? = nil, id: String = newId(), ts: Int64 = nowMs()) {
        self.refId = refId
        self.files = files
        self.bytes = bytes
        self.error = error
        self.id = id
        self.ts = ts
    }
}

public struct MediaChanged: XyncMessage {
    public static let type = "media.changed"
    public var id: String
    public var ts: Int64

    public init(id: String = newId(), ts: Int64 = nowMs()) {
        self.id = id
        self.ts = ts
    }
}

public struct WallpaperGet: XyncMessage {
    public static let type = "wallpaper.get"
    public var id: String
    public var ts: Int64

    public init(id: String = newId(), ts: Int64 = nowMs()) {
        self.id = id
        self.ts = ts
    }
}

public struct WallpaperChanged: XyncMessage {
    public static let type = "wallpaper.changed"
    public var id: String
    public var ts: Int64

    public init(id: String = newId(), ts: Int64 = nowMs()) {
        self.id = id
        self.ts = ts
    }
}

public struct Wallpaper: XyncMessage {
    public static let type = "wallpaper"
    public var id: String
    public var ts: Int64
    public var refId: String
    public var screenWidth: Int
    public var screenHeight: Int
    public var width: Int?
    public var height: Int?
    public var error: String?
    public var payloadSize: Int

    public init(refId: String, screenWidth: Int, screenHeight: Int, width: Int? = nil, height: Int? = nil, error: String? = nil,
                payloadSize: Int, id: String = newId(), ts: Int64 = nowMs()) {
        self.refId = refId
        self.screenWidth = screenWidth
        self.screenHeight = screenHeight
        self.width = width
        self.height = height
        self.error = error
        self.payloadSize = payloadSize
        self.id = id
        self.ts = ts
    }
}

public struct WallpaperMac: XyncMessage {
    public static let type = "wallpaper.mac"
    public var id: String
    public var ts: Int64
    public var width: Int?
    public var height: Int?
    public var payloadSize: Int

    public init(width: Int? = nil, height: Int? = nil, payloadSize: Int, id: String = newId(), ts: Int64 = nowMs()) {
        self.width = width
        self.height = height
        self.payloadSize = payloadSize
        self.id = id
        self.ts = ts
    }
}

// MARK: - Now playing (§6.14)

public struct PlayerState: XyncMessage {
    public static let type = "player.state"
    public var id: String
    public var ts: Int64
    public var active: Bool
    public var app: String?
    public var appName: String?
    public var title: String?
    public var artist: String?
    public var album: String?
    public var playing: Bool?
    public var positionMs: Int64?
    public var durationMs: Int64?
    public var speed: Double?
    public var actions: [String]?
    public var volume: Int?
    public var artKey: String?
    public var payloadSize: Int

    public init(active: Bool, app: String? = nil, appName: String? = nil, title: String? = nil, artist: String? = nil, album: String? = nil,
                playing: Bool? = nil, positionMs: Int64? = nil, durationMs: Int64? = nil, speed: Double? = nil, actions: [String]? = nil,
                volume: Int? = nil, artKey: String? = nil, payloadSize: Int = 0, id: String = newId(), ts: Int64 = nowMs()) {
        self.active = active
        self.app = app
        self.appName = appName
        self.title = title
        self.artist = artist
        self.album = album
        self.playing = playing
        self.positionMs = positionMs
        self.durationMs = durationMs
        self.speed = speed
        self.actions = actions
        self.volume = volume
        self.artKey = artKey
        self.payloadSize = payloadSize
        self.id = id
        self.ts = ts
    }
}

public struct PlayerControl: XyncMessage {
    public static let type = "player.control"
    public var id: String
    public var ts: Int64
    public var action: String
    public var positionMs: Int64?
    public var volume: Int?

    public init(action: String, positionMs: Int64? = nil, volume: Int? = nil, id: String = newId(), ts: Int64 = nowMs()) {
        self.action = action
        self.positionMs = positionMs
        self.volume = volume
        self.id = id
        self.ts = ts
    }
}

public struct PhoneRing: XyncMessage {
    public static let type = "phone.ring"
    public var id: String
    public var ts: Int64
    public var on: Bool

    public init(on: Bool, id: String = newId(), ts: Int64 = nowMs()) {
        self.on = on
        self.id = id
        self.ts = ts
    }
}

public struct CallState: XyncMessage {
    public static let type = "call.state"
    public var id: String
    public var ts: Int64
    public var state: String
    public var number: String?
    public var contactName: String?
    public var muted: Bool?

    public init(state: String, number: String? = nil, contactName: String? = nil, muted: Bool? = nil, id: String = newId(), ts: Int64 = nowMs()) {
        self.state = state
        self.number = number
        self.contactName = contactName
        self.muted = muted
        self.id = id
        self.ts = ts
    }
}

public struct CallAction: XyncMessage {
    public static let type = "call.action"
    public var id: String
    public var ts: Int64
    public var action: String

    public init(action: String, id: String = newId(), ts: Int64 = nowMs()) {
        self.action = action
        self.id = id
        self.ts = ts
    }
}

public struct CallDial: XyncMessage {
    public static let type = "call.dial"
    public var id: String
    public var ts: Int64
    public var number: String

    public init(number: String, id: String = newId(), ts: Int64 = nowMs()) {
        self.number = number
        self.id = id
        self.ts = ts
    }
}

public struct DndState: XyncMessage {
    public static let type = "dnd.state"
    public var id: String
    public var ts: Int64
    public var on: Bool
    public var origin: String

    public init(on: Bool, origin: String, id: String = newId(), ts: Int64 = nowMs()) {
        self.on = on
        self.origin = origin
        self.id = id
        self.ts = ts
    }
}

public struct DndSet: XyncMessage {
    public static let type = "dnd.set"
    public var id: String
    public var ts: Int64
    public var on: Bool

    public init(on: Bool, id: String = newId(), ts: Int64 = nowMs()) {
        self.on = on
        self.id = id
        self.ts = ts
    }
}

public struct MirrorStart: XyncMessage {
    public static let type = "mirror.start"
    public var id: String
    public var ts: Int64
    public var maxHeight: Int?
    public var fps: Int?

    public init(maxHeight: Int? = nil, fps: Int? = nil, id: String = newId(), ts: Int64 = nowMs()) {
        self.maxHeight = maxHeight
        self.fps = fps
        self.id = id
        self.ts = ts
    }
}

public struct MirrorStop: XyncMessage {
    public static let type = "mirror.stop"
    public var id: String
    public var ts: Int64
    public var reason: String?

    public init(reason: String? = nil, id: String = newId(), ts: Int64 = nowMs()) {
        self.reason = reason
        self.id = id
        self.ts = ts
    }
}

public struct MirrorConfig: XyncMessage {
    public static let type = "mirror.config"
    public var id: String
    public var ts: Int64
    public var width: Int
    public var height: Int
    public var canControl: Bool?

    public init(width: Int, height: Int, canControl: Bool? = nil, id: String = newId(), ts: Int64 = nowMs()) {
        self.width = width
        self.height = height
        self.canControl = canControl
        self.id = id
        self.ts = ts
    }
}

public struct MirrorFrame: XyncMessage {
    public static let type = "mirror.frame"
    public var id: String
    public var ts: Int64
    public var keyframe: Bool
    public var ptsUs: Int64
    public var payloadSize: Int

    public init(keyframe: Bool, ptsUs: Int64, payloadSize: Int, id: String = newId(), ts: Int64 = nowMs()) {
        self.keyframe = keyframe
        self.ptsUs = ptsUs
        self.payloadSize = payloadSize
        self.id = id
        self.ts = ts
    }
}

public struct DragItem: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var size: Int64
    public var mime: String

    public init(name: String, size: Int64, mime: String) {
        self.name = name
        self.size = size
        self.mime = mime
    }
}

public struct MirrorDrag: XyncMessage {
    public static let type = "mirror.drag"
    public var id: String
    public var ts: Int64
    public var active: Bool

    public init(active: Bool, id: String = newId(), ts: Int64 = nowMs()) {
        self.active = active
        self.id = id
        self.ts = ts
    }
}

public struct MirrorDragTake: XyncMessage {
    public static let type = "mirror.drag.take"
    public var id: String
    public var ts: Int64

    public init(id: String = newId(), ts: Int64 = nowMs()) {
        self.id = id
        self.ts = ts
    }
}

public struct MirrorDragItems: XyncMessage {
    public static let type = "mirror.drag.items"
    public var id: String
    public var ts: Int64
    public var refId: String
    public var items: [DragItem]
    public var error: String?

    public init(refId: String, items: [DragItem], error: String? = nil, id: String = newId(), ts: Int64 = nowMs()) {
        self.refId = refId
        self.items = items
        self.error = error
        self.id = id
        self.ts = ts
    }
}

public struct InputText: XyncMessage {
    public static let type = "input.text"
    public var id: String
    public var ts: Int64
    public var text: String

    public init(text: String, id: String = newId(), ts: Int64 = nowMs()) {
        self.text = text
        self.id = id
        self.ts = ts
    }
}

public struct InputEdit: XyncMessage {
    public static let type = "input.edit"
    public var id: String
    public var ts: Int64
    public var action: String
    public var by: String?
    public var shift: Bool?

    public init(action: String, by: String? = nil, shift: Bool? = nil, id: String = newId(), ts: Int64 = nowMs()) {
        self.action = action
        self.by = by
        self.shift = shift
        self.id = id
        self.ts = ts
    }
}

public struct MirrorKeyframe: XyncMessage {
    public static let type = "mirror.keyframe"
    public var id: String
    public var ts: Int64

    public init(id: String = newId(), ts: Int64 = nowMs()) {
        self.id = id
        self.ts = ts
    }
}

public struct InputTap: XyncMessage {
    public static let type = "input.tap"
    public var id: String
    public var ts: Int64
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double, id: String = newId(), ts: Int64 = nowMs()) {
        self.x = x
        self.y = y
        self.id = id
        self.ts = ts
    }
}

public struct InputSwipe: XyncMessage {
    public static let type = "input.swipe"
    public var id: String
    public var ts: Int64
    public var x1: Double
    public var y1: Double
    public var x2: Double
    public var y2: Double
    public var durationMs: Int

    public init(x1: Double, y1: Double, x2: Double, y2: Double, durationMs: Int, id: String = newId(), ts: Int64 = nowMs()) {
        self.x1 = x1
        self.y1 = y1
        self.x2 = x2
        self.y2 = y2
        self.durationMs = durationMs
        self.id = id
        self.ts = ts
    }
}

public struct InputKey: XyncMessage {
    public static let type = "input.key"
    public var id: String
    public var ts: Int64
    public var key: String

    public init(key: String, id: String = newId(), ts: Int64 = nowMs()) {
        self.key = key
        self.id = id
        self.ts = ts
    }
}

public struct InputTouch: XyncMessage {
    public static let type = "input.touch"
    public var id: String
    public var ts: Int64
    public var action: String
    public var x: Double
    public var y: Double

    public init(action: String, x: Double, y: Double, id: String = newId(), ts: Int64 = nowMs()) {
        self.action = action
        self.x = x
        self.y = y
        self.id = id
        self.ts = ts
    }
}

/// Every message type, for decoding by `type`.
public let allMessageTypes: [any XyncMessage.Type] = [
    HelloCommit.self,
    Hello.self,
    ErrorMsg.self,
    SessionResume.self,
    PairRequest.self,
    PairConfirm.self,
    PairReject.self,
    Ping.self,
    Pong.self,
    Ack.self,
    SyncSnapshot.self,
    BatteryMsg.self,
    ClipboardMsg.self,
    ClipboardImage.self,
    NotifPosted.self,
    NotifRemoved.self,
    NotifReply.self,
    NotifDismiss.self,
    NotifAppsGet.self,
    NotifApps.self,
    FileOffer.self,
    FileAccept.self,
    FileReject.self,
    FileChunk.self,
    FileDone.self,
    FileCancel.self,
    SmsThreadsGet.self,
    SmsThreads.self,
    SmsMessagesGet.self,
    SmsMessages.self,
    SmsReceived.self,
    SmsSend.self,
    SmsRead.self,
    CallState.self,
    CallAction.self,
    CallDial.self,
    CallsLogGet.self,
    CallsLog.self,
    CallsRead.self,
    ContactsGet.self,
    ContactsMsg.self,
    ContactsPhotosGet.self,
    ContactsPhotos.self,
    FsList.self,
    FsListing.self,
    FsPull.self,
    FsPulling.self,
    FsMkdir.self,
    FsCopy.self,
    FsDelete.self,
    FsChanged.self,
    MediaGet.self,
    MediaList.self,
    MediaAlbumsGet.self,
    MediaAlbums.self,
    MediaThumbsGet.self,
    MediaThumbs.self,
    MediaPull.self,
    MediaPulling.self,
    MediaChanged.self,
    WallpaperGet.self,
    WallpaperChanged.self,
    Wallpaper.self,
    WallpaperMac.self,
    PlayerState.self,
    PlayerControl.self,
    PhoneRing.self,
    DndState.self,
    DndSet.self,
    MirrorStart.self,
    MirrorStop.self,
    MirrorConfig.self,
    MirrorFrame.self,
    MirrorKeyframe.self,
    InputTap.self,
    InputSwipe.self,
    InputKey.self,
    InputTouch.self,
    InputText.self,
    InputEdit.self,
    MirrorDrag.self,
    MirrorDragTake.self,
    MirrorDragItems.self,
]
