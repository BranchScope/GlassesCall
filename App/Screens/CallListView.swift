import SwiftUI

struct CallListView: View {
    let telegram: TelegramService
    let glasses: GlassesCamera

    @Environment(\.scenePhase) private var scenePhase
    @State private var session: CallSession?
    @State private var isShowingSettings = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if let first = self.telegram.calls.first, first.hasParticipants {
                        self.button(for: first) {
                            LargeCall(call: first, telegram: self.telegram)
                        }
                    }
                    VStack(spacing: 0) {
                        ForEach(self.otherCalls) { call in
                            self.button(for: call) {
                                CallRow(call: call, telegram: self.telegram)
                            }
                            if call.id != self.otherCalls.last?.id {
                                Divider()
                            }
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 24)
            }
            .background(Color.paper)
            .overlay {
                if self.telegram.calls.isEmpty {
                    self.nothing
                }
            }
            .refreshable {
                await self.telegram.refreshCalls()
            }
            .navigationTitle("Video chats")
            .toolbar {
                if let battery = self.glasses.battery {
                    ToolbarItem(placement: .topBarLeading) {
                        HStack(spacing: 7) {
                            Image(systemName: "eyeglasses")
                            Text("\(battery.level)%")
                                .monospacedDigit()
                        }
                        .font(.callout.weight(.semibold))
                        .padding(.horizontal, 6)
                        .fixedSize()
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Glasses connected, battery \(battery.level) %")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Settings", systemImage: "gearshape") {
                        self.isShowingSettings = true
                    }
                }
            }
            .sheet(isPresented: self.$isShowingSettings) {
                SettingsView {
                    Task {
                        try? await self.telegram.logOut()
                    }
                }
            }
        }
        // Only while the list is on the screen: a call needs the connection for itself.
        .task(id: self.isInFront) {
            if self.isInFront {
                await self.telegram.watchCalls()
            }
        }
        .task(id: self.isInFront) {
            if self.isInFront {
                await self.glasses.watchBattery()
            }
        }
        .fullScreenCover(item: self.$session) { session in
            CallView(session: session) {
                self.session = nil
            }
        }
    }

    private var isInFront: Bool {
        return self.session == nil && self.scenePhase == .active
    }

    /// All but the one that is shown large. Those with people in them come first.
    private var otherCalls: [CallInfo] {
        let calls = self.telegram.calls
        return calls.first?.hasParticipants == true ? Array(calls.dropFirst()) : calls
    }

    private func button(for call: CallInfo, @ViewBuilder label: () -> some View) -> some View {
        Button {
            self.session = CallSession(call: call, telegram: self.telegram, glasses: self.glasses)
        } label: {
            label()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(call.title). \(call.status)")
        .accessibilityHint("Joins the video chat")
    }

    @ViewBuilder
    private var nothing: some View {
        if self.telegram.isLoadingChats {
            ProgressView()
                .controlSize(.large)
                .accessibilityLabel("Looking for video chats")
        } else {
            VStack(spacing: 20) {
                Rings()
                    .frame(width: 150)
                Text("No video chats right now")
                    .font(.title2.bold())
                Text("When one starts in your groups or channels, it appears here. Pull down to look again.")
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 36)
            .allowsHitTesting(false)
        }
    }
}

private extension CallInfo {
    var status: String { return self.hasParticipants ? "People are in" : "Open, nobody yet" }
}

/// The first video chat with people in it, with the group's picture.
private struct LargeCall: View {
    let call: CallInfo
    let telegram: TelegramService

    var body: some View {
        let outline = RoundedRectangle(cornerRadius: 36, style: .continuous)

        TelegramPhoto(telegram: self.telegram, id: self.call.chatId, name: self.call.title, isLarge: true)
            .frame(height: 320)
            .overlay(alignment: .bottom) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(self.call.title)
                            .font(.title3.bold())
                            .lineLimit(2)
                        LiveLabel(text: self.call.status)
                            .font(.callout)
                    }
                    .foregroundStyle(.white)
                    Spacer(minLength: 8)
                    Text("Join")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 24)
                        .frame(minHeight: 50)
                        .background(Color.white, in: Capsule())
                }
                .padding(.leading, 20)
                .padding([.vertical, .trailing], 13)
                .darkGlass(in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                .padding(10)
            }
            .clipShape(outline)
            .contentShape(outline)
    }
}

private struct CallRow: View {
    let call: CallInfo
    let telegram: TelegramService

    @ScaledMetric(relativeTo: .body) private var pictureSize = 56.0

    var body: some View {
        HStack(spacing: 14) {
            Avatar(telegram: self.telegram, id: self.call.chatId, name: self.call.title, size: min(self.pictureSize, 80))
            VStack(alignment: .leading, spacing: 2) {
                Text(self.call.title)
                    .font(.headline)
                    .lineLimit(2)
                if self.call.hasParticipants {
                    LiveLabel(text: self.call.status)
                } else {
                    Text(self.call.status)
                }
            }
            .foregroundStyle(.primary)
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.body.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }
}
