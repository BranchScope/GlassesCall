import SwiftUI

@main
struct GlassesCallApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var telegram = TelegramService()
    @State private var glasses = GlassesCamera()

    var body: some Scene {
        WindowGroup {
            Group {
                if self.telegram.loginStep == .ready {
                    CallListView(telegram: self.telegram, glasses: self.glasses)
                } else {
                    LoginView(telegram: self.telegram)
                }
            }
            .onAppear {
                ScreenWatch.shared.start()
                self.glasses.prepare()
            }
            .onOpenURL { url in
                self.glasses.handle(url)
            }
        }
    }
}
