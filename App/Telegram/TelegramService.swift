import Foundation
import Observation
import TDLibKit

// TDLibKit has types called Text, Error, User and so on, which would clash with SwiftUI's and Swift's. Only this file
// imports it; the rest of the app uses the types below.

enum LoginStep: Equatable {
    case starting
    /// The app does not have its keys for Telegram yet.
    case keys
    case phoneNumber
    case code
    case password(hint: String)
    case ready
    case unsupported(String)
}

struct CallInfo: Identifiable, Hashable {
    let chatId: Int64
    let title: String
    let groupCallId: Int
    let hasParticipants: Bool

    var id: Int { return self.groupCallId }
}

struct RemoteVideo: Equatable {
    let endpoint: String
    let groups: [Group]

    struct Group: Equatable {
        let semantics: String
        let sources: [UInt32]
    }
}

struct Participant: Identifiable, Equatable {
    let id: Int64
    let isMe: Bool
    let isMuted: Bool
    /// Only we do not hear them.
    let isMutedForMe: Bool
    let canUnmuteSelf: Bool
    /// What we may do. For everyone only if we manage the call.
    let canBeMutedForEveryone: Bool
    let canBeUnmutedForEveryone: Bool
    let canBeMutedForMe: Bool
    let canBeUnmutedForMe: Bool
    /// In percent, from 0 to 200.
    let volume: Int
    /// Telegram puts whoever has the greatest first.
    let order: String
    /// The number under which Telegram expects this person's sound.
    let audioSource: Int
    /// The number of the sound that comes with a shared screen, or 0.
    let screenAudioSource: Int
    let camera: RemoteVideo?
    let screen: RemoteVideo?
    /// Telegram reports people who leave as participants without a place in the list.
    let hasLeft: Bool
}

struct CallState: Equatable {
    let isActive: Bool
    let isJoined: Bool
    let needsRejoin: Bool
    let isBroadcast: Bool
    let canEnableVideo: Bool
    let allParticipantsLoaded: Bool
    let participantCount: Int
    /// Then muting someone and changing their volume counts for everyone.
    let canBeManaged: Bool
}

struct TelegramError: LocalizedError {
    let errorDescription: String?
}

/// The connection to Telegram: login, chats and the signalling of group calls. Sound and pictures go through ntgcalls.
@MainActor
@Observable
final class TelegramService {
    private(set) var loginStep: LoginStep = .starting
    private(set) var calls: [CallInfo] = []
    private(set) var isLoadingChats = false

    @ObservationIgnored var callHandler: ((Int, CallState) -> Void)?
    @ObservationIgnored var participantHandler: ((Int, Participant) -> Void)?

    @ObservationIgnored private let manager = TDLibClientManager()
    @ObservationIgnored private var client: TDLibClient?
    @ObservationIgnored private var titles: [Int64: String] = [:]
    @ObservationIgnored private var videoChats: [Int64: VideoChat] = [:]
    @ObservationIgnored private var names: [Int64: String] = [:]
    /// Files on this iPhone, by person or group and size.
    @ObservationIgnored private var photos: [String: String] = [:]
    /// Groups and channels, as opposed to people.
    @ObservationIgnored private var groups: Set<Int64> = []
    @ObservationIgnored private var watchedChats: [Int64] = []
    /// The latest chats are there. The others can still be on their way.
    @ObservationIgnored private var hasLatestChats = false
    @ObservationIgnored private var readyTime = 0.0
    @ObservationIgnored private var hasLoggedFirstCall = false
    /// Chats that had a video chat before, the latest first. They are the likeliest to have one again.
    @ObservationIgnored private var chatsWithCalls = (UserDefaults.standard.array(forKey: TelegramService.chatsWithCallsKey) as? [NSNumber] ?? []).map(\.int64Value)

    private static let chatsWithCallsKey = "TelegramService.chatsWithCalls"
    private static let maximumWatchedChats = 15

    init() {
        self.connect()
    }

    private func connect() {
        self.client = self.manager.createClient(updateHandler: { [weak self] data, client in
            guard let update = try? client.decoder.decode(Update.self, from: data) else {
                return
            }
            // Not a Task: the order of the updates matters.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.handle(update)
                }
            }
        })
    }

    private func handle(_ update: Update) {
        switch update {
        case let .updateAuthorizationState(value):
            self.handle(value.authorizationState)
        case let .updateNewChat(value):
            self.titles[value.chat.id] = value.chat.title
            switch value.chat.type {
            case .chatTypeBasicGroup, .chatTypeSupergroup:
                self.groups.insert(value.chat.id)
            default:
                break
            }
            self.update(value.chat.videoChat, of: value.chat.id)
        case let .updateChatTitle(value):
            self.titles[value.chatId] = value.title
            if self.videoChats[value.chatId] != nil {
                self.updateCalls()
            }
        case let .updateChatVideoChat(value):
            self.update(value.videoChat, of: value.chatId)
        case let .updateGroupCall(value):
            self.callHandler?(value.groupCall.id, Self.state(value.groupCall))
        case let .updateGroupCallParticipant(value):
            self.participantHandler?(value.groupCallId, Self.participant(value.participant))
        default:
            break
        }
    }

    // MARK: - Login

    private func handle(_ state: AuthorizationState) {
        switch state {
        case .authorizationStateWaitTdlibParameters:
            self.loginStep = .starting
            Task {
                await self.sendParameters()
            }
        case .authorizationStateWaitPhoneNumber:
            self.loginStep = .phoneNumber
        case .authorizationStateWaitCode:
            self.loginStep = .code
        case let .authorizationStateWaitPassword(value):
            self.loginStep = .password(hint: value.passwordHint)
        case .authorizationStateReady:
            self.loginStep = .ready
            self.readyTime = ProcessInfo.processInfo.systemUptime
            Task {
                await self.loadChats()
            }
        case .authorizationStateWaitRegistration:
            self.loginStep = .unsupported("This number has no Telegram account yet. Create it in the Telegram app first.")
        case .authorizationStateWaitEmailAddress, .authorizationStateWaitEmailCode:
            self.loginStep = .unsupported("Telegram wants to confirm an email address. Set one in the Telegram app under Settings > Privacy and Security, then try again.")
        case .authorizationStateWaitPremiumPurchase:
            self.loginStep = .unsupported("Telegram does not let this number log in here. Log in with the Telegram app first.")
        case .authorizationStateWaitOtherDeviceConfirmation:
            self.loginStep = .unsupported("Confirm the login on your other device.")
        case .authorizationStateLoggingOut, .authorizationStateClosing:
            self.loginStep = .starting
        case .authorizationStateClosed:
            self.loginStep = .starting
            self.titles = [:]
            self.videoChats = [:]
            self.names = [:]
            self.photos = [:]
            self.groups = []
            self.watchedChats = []
            self.hasLatestChats = false
            self.hasLoggedFirstCall = false
            self.chatsWithCalls = []
            UserDefaults.standard.removeObject(forKey: Self.chatsWithCallsKey)
            self.calls = []
            self.connect()
        }
    }

    func use(_ keys: TelegramKeys) async throws {
        try keys.save()
        self.loginStep = .starting
        await self.sendParameters()
    }

    /// Telegram takes new keys only on a new connection. Once the old one is closed, the app asks for them.
    func changeKeys() async throws {
        TelegramKeys.remove()
        try await self.request { try await $0.close() }
    }

    private func sendParameters() async {
        guard let keys = TelegramKeys.load() else {
            self.loginStep = .keys
            return
        }
        let info = Bundle.main.infoDictionary ?? [:]
        do {
            var folder = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                .appendingPathComponent("telegram", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // The login must not travel to another phone in a backup.
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)

            _ = try? await self.request { try await $0.setLogVerbosityLevel(newVerbosityLevel: 1) }
            try await self.request {
                try await $0.setTdlibParameters(
                    apiHash: keys.hash,
                    apiId: keys.id,
                    applicationVersion: info["CFBundleShortVersionString"] as? String ?? "1.0",
                    databaseDirectory: folder.path,
                    databaseEncryptionKey: Foundation.Data(),
                    deviceModel: "iPhone",
                    filesDirectory: folder.appendingPathComponent("files").path,
                    systemLanguageCode: Locale.current.language.languageCode?.identifier ?? "en",
                    systemVersion: ProcessInfo.processInfo.operatingSystemVersionString,
                    useChatInfoDatabase: true,
                    useFileDatabase: true,
                    // Without it, TDLib asks the server for the whole list of chats at every start.
                    useMessageDatabase: true,
                    useSecretChats: false,
                    useTestDc: false
                )
            }
        } catch {
            self.loginStep = .unsupported(error.localizedDescription)
        }
    }

    func send(phoneNumber: String) async throws {
        try await self.request { try await $0.setAuthenticationPhoneNumber(phoneNumber: phoneNumber, settings: nil) }
    }

    func send(code: String) async throws {
        try await self.request { try await $0.checkAuthenticationCode(code: code) }
    }

    func send(password: String) async throws {
        try await self.request { try await $0.checkAuthenticationPassword(password: password) }
    }

    func logOut() async throws {
        try await self.request { try await $0.logOut() }
    }

    // MARK: - Chats

    /// Telegram sends the chats themselves as updates.
    func loadChats() async {
        guard !self.isLoadingChats else {
            return
        }
        self.isLoadingChats = true
        defer {
            self.isLoadingChats = false
        }
        let start = ProcessInfo.processInfo.systemUptime
        for page in 0 ..< 12 {
            do {
                // The first ones quickly: a video chat brings its group to the top.
                try await self.request { try await $0.loadChats(chatList: .chatListMain, limit: page == 0 ? 40 : 100) }
                self.hasLatestChats = true
            } catch {
                // Telegram answers with an error once there are no more.
                self.hasLatestChats = true
                break
            }
        }
        let seconds = ProcessInfo.processInfo.systemUptime - start
        CallLog.shared.write(.telegram, String(format: "Loaded %d chats in %.1f seconds, %d with a video chat.", self.titles.count, seconds, self.calls.count))
    }

    /// Keeps the list of calls up to date until the task is cancelled.
    ///
    /// Telegram tells only about some groups at once when a video chat starts there. For a chat that is open, TDLib asks
    /// the server by itself, right away and then again and again. So open those that matter. This marks nothing as read.
    func watchCalls() async {
        self.watchedChats = []
        var opened: [Int64] = []
        while !Task.isCancelled {
            let hadLatestChats = self.hasLatestChats
            let new = await self.chatsToWatch().filter { !opened.contains($0) }.prefix(Self.maximumWatchedChats - opened.count)
            if !new.isEmpty {
                opened += await self.open(Array(new))
                self.watchedChats = opened
            }
            // Soon again at the start, when the chats are only just coming in.
            try? await Task.sleep(for: hadLatestChats && !opened.isEmpty ? .seconds(5) : .milliseconds(200))
        }
        for chatId in opened {
            _ = try? await self.request { try await $0.closeChat(chatId: chatId) }
        }
    }

    /// Asks about the watched chats now. What has changed arrives as updates.
    func refreshCalls() async {
        let chatIds = self.watchedChats
        for chatId in chatIds {
            _ = try? await self.request { try await $0.closeChat(chatId: chatId) }
        }
        _ = await self.open(chatIds)
        try? await Task.sleep(for: .seconds(1))
    }

    /// All at the same time. Returns those that worked.
    private func open(_ chatIds: [Int64]) async -> [Int64] {
        return await withTaskGroup(of: Int64?.self) { group in
            for chatId in chatIds {
                group.addTask {
                    return await self.open(chatId) ? chatId : nil
                }
            }
            var opened: [Int64] = []
            for await case let chatId? in group {
                opened.append(chatId)
            }
            return opened
        }
    }

    private func open(_ chatId: Int64) async -> Bool {
        do {
            // After a start, TDLib knows a chat only once it has been asked for or loaded.
            let chat = try await self.request { try await $0.getChat(chatId: chatId) }
            try await self.request { try await $0.openChat(chatId: chatId) }
            // The full description names the video chat. Otherwise TDLib waits a second before it asks for that itself.
            switch chat.type {
            case let .chatTypeSupergroup(group):
                _ = try? await self.request { try await $0.getSupergroupFullInfo(supergroupId: group.supergroupId) }
            case let .chatTypeBasicGroup(group):
                _ = try? await self.request { try await $0.getBasicGroupFullInfo(basicGroupId: group.basicGroupId) }
            default:
                break
            }
            return true
        } catch {
            return false
        }
    }

    /// The chats that had a video chat before, then the groups with the latest messages.
    private func chatsToWatch() async -> [Int64] {
        guard self.loginStep == .ready else {
            return []
        }
        var chatIds = Array(self.chatsWithCalls.prefix(Self.maximumWatchedChats))
        if chatIds.count < Self.maximumWatchedChats, self.hasLatestChats {
            let latest = try? await self.request { try await $0.getChats(chatList: .chatListMain, limit: 40) }
            for chatId in latest?.chatIds ?? [] where self.groups.contains(chatId) && !chatIds.contains(chatId) {
                chatIds.append(chatId)
                if chatIds.count == Self.maximumWatchedChats {
                    break
                }
            }
        }
        return chatIds
    }

    private func remember(_ calls: [CallInfo]) {
        let new = calls.map(\.chatId).filter { !self.chatsWithCalls.contains($0) }
        guard !new.isEmpty else {
            return
        }
        self.chatsWithCalls = Array((new + self.chatsWithCalls).prefix(Self.maximumWatchedChats))
        UserDefaults.standard.set(self.chatsWithCalls.map { NSNumber(value: $0) }, forKey: Self.chatsWithCallsKey)
    }

    /// Keeps only chats with a video chat: there can be a thousand others, and all of them come in at the start.
    private func update(_ videoChat: VideoChat, of chatId: Int64) {
        let isKnown = self.videoChats[chatId] != nil
        guard videoChat.groupCallId != 0 || isKnown else {
            return
        }
        self.videoChats[chatId] = videoChat.groupCallId != 0 ? videoChat : nil
        self.updateCalls()
        if !self.hasLoggedFirstCall, !self.calls.isEmpty {
            self.hasLoggedFirstCall = true
            CallLog.shared.write(.telegram, String(format: "Found the first video chat after %.1f seconds.", ProcessInfo.processInfo.systemUptime - self.readyTime))
        }
    }

    private func updateCalls() {
        let calls = self.videoChats.compactMap { chatId, videoChat -> CallInfo? in
            guard videoChat.groupCallId != 0 else {
                return nil
            }
            return CallInfo(chatId: chatId, title: self.titles[chatId] ?? "", groupCallId: videoChat.groupCallId, hasParticipants: videoChat.hasParticipants)
        }.sorted { lhs, rhs in
            if lhs.hasParticipants != rhs.hasParticipants {
                return lhs.hasParticipants
            }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
        if self.calls != calls {
            self.calls = calls
            self.remember(calls)
        }
    }

    /// People have positive numbers, groups and channels that take part in a call have negative ones.
    func name(of participantId: Int64) async -> String {
        if let name = self.names[participantId] {
            return name
        }
        var name = ""
        if participantId > 0 {
            if let user = try? await self.request({ try await $0.getUser(userId: participantId) }) {
                name = [user.firstName, user.lastName].filter { !$0.isEmpty }.joined(separator: " ")
            }
        } else if let chat = try? await self.request({ try await $0.getChat(chatId: participantId) }) {
            name = chat.title
        }
        if !name.isEmpty {
            self.names[participantId] = name
        }
        return name
    }

    /// The picture of a person, or with a negative number of a group or channel, as a file. nil if there is none.
    func photo(of id: Int64, isLarge: Bool) async -> String? {
        let key = "\(id) \(isLarge)"
        if let path = self.photos[key] {
            return path
        }
        let file: File?
        if id > 0 {
            let photo = (try? await self.request { try await $0.getUser(userId: id) })?.profilePhoto
            file = isLarge ? photo?.big : photo?.small
        } else {
            let photo = (try? await self.request { try await $0.getChat(chatId: id) })?.photo
            file = isLarge ? photo?.big : photo?.small
        }
        guard let file else {
            return nil
        }
        var local = file.local
        if !local.isDownloadingCompleted {
            let fileId = file.id
            guard let loaded = try? await self.request({ try await $0.downloadFile(fileId: fileId, limit: 0, offset: 0, priority: 16, synchronous: true) }) else {
                return nil
            }
            local = loaded.local
        }
        guard local.isDownloadingCompleted, !local.path.isEmpty else {
            return nil
        }
        self.photos[key] = local.path
        return local.path
    }

    // MARK: - Group calls

    func callState(_ groupCallId: Int) async throws -> CallState {
        return Self.state(try await self.request { try await $0.getGroupCall(groupCallId: groupCallId) })
    }

    /// Returns Telegram's answer for ntgcalls.
    func join(_ groupCallId: Int, payload: String, audioSource: Int, isMuted: Bool, isVideoEnabled: Bool) async throws -> String {
        let parameters = GroupCallJoinParameters(audioSourceId: audioSource, isMuted: isMuted, isMyVideoEnabled: isVideoEnabled, payload: payload)
        return try await self.request {
            try await $0.joinVideoChat(groupCallId: groupCallId, inviteHash: "", joinParameters: parameters, participantId: nil)
        }.text
    }

    func leave(_ groupCallId: Int) async {
        _ = try? await self.request { try await $0.leaveGroupCall(groupCallId: groupCallId) }
    }

    func loadParticipants(_ groupCallId: Int) async {
        _ = try? await self.request { try await $0.loadGroupCallParticipants(groupCallId: groupCallId, limit: 100) }
    }

    /// Telegram hands them out in pages. They arrive as updates.
    func loadAllParticipants(_ groupCallId: Int) async {
        for _ in 0 ..< 50 where !Task.isCancelled {
            guard
                let state = try? await self.callState(groupCallId), !state.allParticipantsLoaded,
                (try? await self.request({ try await $0.loadGroupCallParticipants(groupCallId: groupCallId, limit: 100) })) != nil
            else {
                return
            }
        }
    }

    func setVideoEnabled(_ groupCallId: Int, _ isEnabled: Bool) async throws {
        try await self.request { try await $0.toggleGroupCallIsMyVideoEnabled(groupCallId: groupCallId, isMyVideoEnabled: isEnabled) }
    }

    func setMuted(_ groupCallId: Int, participantId: Int64, _ isMuted: Bool) async throws {
        let sender = Self.sender(participantId)
        try await self.request { try await $0.toggleGroupCallParticipantIsMuted(groupCallId: groupCallId, isMuted: isMuted, participantId: sender) }
    }

    /// In percent. Telegram remembers it, also for the next call.
    func setVolume(_ groupCallId: Int, participantId: Int64, _ volume: Int) async throws {
        let sender = Self.sender(participantId)
        // Telegram counts in hundredths of a percent and has no 0.
        let level = min(max(volume * 100, 1), 20_000)
        try await self.request { try await $0.setGroupCallParticipantVolumeLevel(groupCallId: groupCallId, participantId: sender, volumeLevel: level) }
    }

    private static func sender(_ participantId: Int64) -> MessageSender {
        return participantId > 0
            ? .messageSenderUser(MessageSenderUser(userId: participantId))
            : .messageSenderChat(MessageSenderChat(chatId: participantId))
    }

    // MARK: - Helpers

    @discardableResult
    private func request<Result>(_ body: (TDLibClient) async throws -> Result) async throws -> Result {
        guard let client = self.client else {
            throw TelegramError(errorDescription: "Not connected to Telegram")
        }
        do {
            return try await body(client)
        } catch let error as TDLibKit.Error {
            throw TelegramError(errorDescription: Self.explain(error.message))
        }
    }

    private static func explain(_ message: String) -> String {
        switch message {
        case "PHONE_NUMBER_INVALID":
            return "This phone number is not valid. Include the country code, for example +39."
        case "API_ID_INVALID", "API_ID_PUBLISHED_FLOOD":
            return "Telegram does not accept your api_id and api_hash. Change them below."
        case "PHONE_CODE_INVALID":
            return "This code is not right."
        case "PHONE_CODE_EXPIRED":
            return "This code has expired. Start again."
        case "PASSWORD_HASH_INVALID":
            return "This password is not right."
        default:
            return message
        }
    }

    private static func state(_ call: GroupCall) -> CallState {
        return CallState(
            isActive: call.isActive,
            isJoined: call.isJoined,
            needsRejoin: call.needRejoin,
            isBroadcast: call.isRtmpStream,
            canEnableVideo: call.canEnableVideo,
            allParticipantsLoaded: call.loadedAllParticipants,
            participantCount: call.participantCount,
            canBeManaged: call.canBeManaged
        )
    }

    private static func participant(_ value: GroupCallParticipant) -> Participant {
        let id: Int64
        switch value.participantId {
        case let .messageSenderUser(user):
            id = user.userId
        case let .messageSenderChat(chat):
            id = chat.chatId
        }
        return Participant(
            id: id,
            isMe: value.isCurrentUser,
            isMuted: value.isMutedForAllUsers || value.isMutedForCurrentUser,
            isMutedForMe: value.isMutedForCurrentUser,
            canUnmuteSelf: value.canUnmuteSelf,
            canBeMutedForEveryone: value.canBeMutedForAllUsers,
            canBeUnmutedForEveryone: value.canBeUnmutedForAllUsers,
            canBeMutedForMe: value.canBeMutedForCurrentUser,
            canBeUnmutedForMe: value.canBeUnmutedForCurrentUser,
            volume: Int((Double(value.volumeLevel) / 100).rounded()),
            order: value.order,
            audioSource: value.audioSourceId,
            screenAudioSource: value.screenSharingAudioSourceId,
            camera: Self.video(value.videoInfo),
            screen: Self.video(value.screenSharingVideoInfo),
            hasLeft: value.order.isEmpty
        )
    }

    private static func video(_ info: GroupCallParticipantVideoInfo?) -> RemoteVideo? {
        guard let info, !info.isPaused else {
            return nil
        }
        return RemoteVideo(endpoint: info.endpointId, groups: info.sourceGroups.map { group in
            // Telegram counts these with a sign, ntgcalls without.
            RemoteVideo.Group(semantics: group.semantics, sources: group.sourceIds.map { UInt32(bitPattern: Int32(truncatingIfNeeded: $0)) })
        })
    }
}
