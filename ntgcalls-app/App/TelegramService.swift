import Foundation
import Observation
import TDLibKit

// TDLibKit has types called Text, Error, User and so on, which would clash with SwiftUI's and Swift's. Only this file
// imports it; the rest of the app uses the types below.

enum LoginStep: Equatable {
    case starting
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
    let canUnmuteSelf: Bool
    let isSpeaking: Bool
    /// The number under which Telegram expects this person's sound.
    let audioSource: Int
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
            self.videoChats[value.chat.id] = value.chat.videoChat
            self.updateCalls()
        case let .updateChatTitle(value):
            self.titles[value.chatId] = value.title
            self.updateCalls()
        case let .updateChatVideoChat(value):
            self.videoChats[value.chatId] = value.videoChat
            self.updateCalls()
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
            self.calls = []
            self.connect()
        }
    }

    private func sendParameters() async {
        let info = Bundle.main.infoDictionary ?? [:]
        guard let apiId = Int(info["TelegramApiId"] as? String ?? ""), let apiHash = info["TelegramApiHash"] as? String, !apiHash.isEmpty else {
            self.loginStep = .unsupported("This build has no Telegram API keys. Add them as secrets on GitHub and build again.")
            return
        }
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
                    apiHash: apiHash,
                    apiId: apiId,
                    applicationVersion: info["CFBundleShortVersionString"] as? String ?? "1.0",
                    databaseDirectory: folder.path,
                    databaseEncryptionKey: Foundation.Data(),
                    deviceModel: "iPhone",
                    filesDirectory: folder.appendingPathComponent("files").path,
                    systemLanguageCode: Locale.current.language.languageCode?.identifier ?? "en",
                    systemVersion: ProcessInfo.processInfo.operatingSystemVersionString,
                    useChatInfoDatabase: true,
                    useFileDatabase: false,
                    useMessageDatabase: false,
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
        for _ in 0 ..< 10 {
            do {
                try await self.request { try await $0.loadChats(chatList: .chatListMain, limit: 100) }
            } catch {
                // Telegram answers with an error once there are no more.
                break
            }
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

    func setVideoEnabled(_ groupCallId: Int, _ isEnabled: Bool) async throws {
        try await self.request { try await $0.toggleGroupCallIsMyVideoEnabled(groupCallId: groupCallId, isMyVideoEnabled: isEnabled) }
    }

    func setMuted(_ groupCallId: Int, participantId: Int64, _ isMuted: Bool) async throws {
        let sender: MessageSender = participantId > 0
            ? .messageSenderUser(MessageSenderUser(userId: participantId))
            : .messageSenderChat(MessageSenderChat(chatId: participantId))
        try await self.request { try await $0.toggleGroupCallParticipantIsMuted(groupCallId: groupCallId, isMuted: isMuted, participantId: sender) }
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
            allParticipantsLoaded: call.loadedAllParticipants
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
            canUnmuteSelf: value.canUnmuteSelf,
            isSpeaking: value.isSpeaking,
            audioSource: value.audioSourceId,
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
