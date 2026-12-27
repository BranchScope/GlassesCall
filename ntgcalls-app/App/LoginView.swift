import SwiftUI

struct LoginView: View {
    let telegram: TelegramService

    @State private var phoneNumber = ""
    @State private var code = ""
    @State private var password = ""
    @State private var isSending = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Form {
                switch self.telegram.loginStep {
                case .starting:
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                case .phoneNumber:
                    Section {
                        TextField("+39 …", text: self.$phoneNumber)
                            .keyboardType(.phonePad)
                            .textContentType(.telephoneNumber)
                    } header: {
                        Text("Phone number")
                    } footer: {
                        Text("The number of your Telegram account, with the country code.")
                    }
                    self.button("Continue", isEnabled: !self.phoneNumber.isEmpty) {
                        try await self.telegram.send(phoneNumber: self.phoneNumber)
                    }
                case .code:
                    Section {
                        TextField("Code", text: self.$code)
                            .keyboardType(.numberPad)
                            .textContentType(.oneTimeCode)
                    } footer: {
                        Text("Telegram sends the code to your other Telegram app, or by SMS.")
                    }
                    self.button("Log in", isEnabled: !self.code.isEmpty) {
                        try await self.telegram.send(code: self.code)
                    }
                case let .password(hint):
                    Section {
                        SecureField("Password", text: self.$password)
                            .textContentType(.password)
                    } header: {
                        Text("Two-step verification")
                    } footer: {
                        Text(hint.isEmpty ? "The password you chose in Telegram." : "Hint: \(hint)")
                    }
                    self.button("Log in", isEnabled: !self.password.isEmpty) {
                        try await self.telegram.send(password: self.password)
                    }
                case let .unsupported(message):
                    Text(message)
                case .ready:
                    EmptyView()
                }

                if let problem = self.problem {
                    Text(problem)
                        .foregroundStyle(.red)
                }
            }
            .navigationTitle("Glasses Call")
        }
        .onChange(of: self.telegram.loginStep) {
            self.problem = nil
            self.code = ""
            self.password = ""
        }
        #if DEBUG
        // Tells ci/simulator-test.sh how far the app got.
        .onChange(of: self.telegram.loginStep, initial: true) { _, step in
            let file = URL.documentsDirectory.appendingPathComponent("login-step.txt")
            try? "\(step)".write(to: file, atomically: true, encoding: .utf8)
        }
        #endif
    }

    private func button(_ title: String, isEnabled: Bool, action: @escaping () async throws -> Void) -> some View {
        Button {
            self.isSending = true
            self.problem = nil
            Task {
                do {
                    try await action()
                } catch {
                    self.problem = error.localizedDescription
                }
                self.isSending = false
            }
        } label: {
            if self.isSending {
                ProgressView()
            } else {
                Text(title)
            }
        }
        .disabled(!isEnabled || self.isSending)
    }
}
