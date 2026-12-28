import SwiftUI

struct CallListView: View {
    let telegram: TelegramService
    let glasses: GlassesCamera

    @Environment(\.scenePhase) private var scenePhase
    @State private var session: CallSession?
    @State private var isConfirmingLogOut = false
    @State private var isShowingLog = false
    @State private var isShowingSettings = false

    var body: some View {
        NavigationStack {
            List(self.telegram.calls) { call in
                Button {
                    self.session = CallSession(call: call, telegram: self.telegram, glasses: self.glasses)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(call.title)
                            .foregroundStyle(.primary)
                        Text(call.hasParticipants ? "Video chat in progress" : "Nobody is there yet")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .overlay {
                if self.telegram.calls.isEmpty {
                    if self.telegram.isLoadingChats {
                        ProgressView()
                    } else {
                        ContentUnavailableView(
                            "No video chats",
                            systemImage: "video.slash",
                            description: Text("When a video chat starts in one of your groups or channels, it appears here.")
                        )
                    }
                }
            }
            .refreshable {
                await self.telegram.refreshCalls()
            }
            .navigationTitle("Video chats")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Log", systemImage: "list.bullet.rectangle") {
                        self.isShowingLog = true
                    }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button("Settings", systemImage: "gearshape") {
                        self.isShowingSettings = true
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Log out") {
                        self.isConfirmingLogOut = true
                    }
                }
            }
            .sheet(isPresented: self.$isShowingLog) {
                LogView()
            }
            .sheet(isPresented: self.$isShowingSettings) {
                SettingsView()
            }
            .confirmationDialog("Log out of Telegram in this app?", isPresented: self.$isConfirmingLogOut, titleVisibility: .visible) {
                Button("Log out", role: .destructive) {
                    Task {
                        try? await self.telegram.logOut()
                    }
                }
            }
        }
        // Only while the list is on the screen: a call needs the connection for itself.
        .task(id: self.session == nil && self.scenePhase == .active) {
            if self.session == nil, self.scenePhase == .active {
                await self.telegram.watchCalls()
            }
        }
        .fullScreenCover(item: self.$session) { session in
            CallView(session: session) {
                self.session = nil
            }
        }
    }
}
