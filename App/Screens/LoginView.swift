import SwiftUI

struct LoginView: View {
    private enum Field {
        case apiId
        case apiHash
        case phoneNumber
        case code
        case password
    }

    let telegram: TelegramService

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    @FocusState private var focused: Field?

    @State private var apiId = ""
    @State private var apiHash = ""
    @State private var phoneNumber = ""
    @State private var code = ""
    @State private var password = ""
    @State private var isSending = false
    @State private var problem: String?
    /// Back from the code to the number, for when it was mistyped.
    @State private var isChangingNumber = false
    @State private var isLogoJoined = false

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 0) {
                    self.top
                    Spacer(minLength: 32)
                    self.panel
                }
                .frame(minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            .defaultScrollAnchor(.bottom)
            // The panel goes on to the edge of the screen.
            .background(alignment: .bottom) {
                Color.primary
                    .frame(height: 100)
                    .ignoresSafeArea(.container, edges: .bottom)
            }
        }
        .background(Color.paper)
        .onAppear {
            if self.reducesMotion {
                self.isLogoJoined = true
            } else {
                withAnimation(.spring(duration: 0.8, bounce: 0.25).delay(0.25)) {
                    self.isLogoJoined = true
                }
            }
        }
        .onChange(of: self.telegram.loginStep) {
            self.problem = nil
            self.code = ""
            self.password = ""
            self.apiId = ""
            self.apiHash = ""
            self.isChangingNumber = false
        }
    }

    private var top: some View {
        VStack(alignment: .leading, spacing: 36) {
            Rings(isJoined: self.isLogoJoined)
                .frame(maxWidth: 420)
            Text("Show your friends what you see")
                .font(.largeTitle.bold())
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 26)
        .padding(.top, 44)
    }

    /// Black on the white screen, and the other way round in dark mode.
    private var panel: some View {
        VStack(alignment: .leading, spacing: 14) {
            self.step
            if let problem = self.problem {
                Label(problem, systemImage: "exclamationmark.circle.fill")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(Color.readableSignal)
            }
            Label(self.telegram.loginStep == .keys ? "Your keys stay on this iPhone" : "Your login stays on this iPhone", systemImage: "lock.fill")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.top, 4)
        }
        .foregroundStyle(Color.primary)
        .padding(.horizontal, 22)
        .padding(.top, 28)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.paper, in: UnevenRoundedRectangle(topLeadingRadius: 40, topTrailingRadius: 40, style: .continuous))
        .environment(\.colorScheme, self.colorScheme == .dark ? .light : .dark)
    }

    @ViewBuilder
    private var step: some View {
        switch self.telegram.loginStep {
        case .starting, .ready:
            ProgressView()
                .controlSize(.large)
                .frame(maxWidth: .infinity, minHeight: 160)
                .accessibilityLabel("Connecting to Telegram")
        case .keys:
            self.keysStep
        case .phoneNumber:
            self.phoneStep
            self.smallButton("Change the Telegram keys") {
                Task {
                    do {
                        try await self.telegram.changeKeys()
                    } catch {
                        self.problem = error.localizedDescription
                    }
                }
            }
        case .code:
            if self.isChangingNumber {
                self.phoneStep
            } else {
                self.explanation("Enter the code", "Telegram sent it to your other Telegram app, or by SMS.")
                self.field(
                    TextField("Code", text: self.$code, prompt: Text("Code"))
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode),
                    .code
                )
                self.button("Log in", isEnabled: !self.code.isEmpty) {
                    try await self.telegram.send(code: self.code)
                }
                self.otherNumber
            }
        case let .password(hint):
            if self.isChangingNumber {
                self.phoneStep
            } else {
                self.explanation("Enter your password", hint.isEmpty ? "The one you chose for two-step verification in Telegram." : "The one for two-step verification. Your hint: \(hint)")
                self.field(
                    SecureField("Password", text: self.$password, prompt: Text("Password"))
                        .textContentType(.password),
                    .password
                )
                self.button("Log in", isEnabled: !self.password.isEmpty) {
                    try await self.telegram.send(password: self.password)
                }
                self.otherNumber
            }
        case let .unsupported(message):
            self.explanation("You cannot log in yet", message)
        }
    }

    /// Only once: they stay when the app is installed again over the old one.
    @ViewBuilder
    private var keysStep: some View {
        self.explanation("Connect the app to Telegram", "Telegram gives everyone a pair of keys for their own app. Log in at my.telegram.org, open API development tools, and copy both here. You only do this once.")
        Link(destination: URL(string: "https://my.telegram.org/apps")!) {
            Label("Open my.telegram.org", systemImage: "safari")
                .font(.body.weight(.semibold))
                .frame(minHeight: 44)
        }
        self.field(
            TextField("api_id", text: self.$apiId, prompt: Text(verbatim: "api_id"))
                .keyboardType(.numberPad),
            .apiId
        )
        self.field(
            SecureField("api_hash", text: self.$apiHash, prompt: Text(verbatim: "api_hash"))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(),
            .apiHash
        )
        self.button("Continue", isEnabled: !self.apiId.isEmpty && !self.apiHash.isEmpty) {
            guard let keys = TelegramKeys(id: self.apiId, hash: self.apiHash) else {
                throw TelegramError(errorDescription: "Check both keys: api_id is a number, and api_hash has 32 characters from 0 to 9 and a to f.")
            }
            try await self.telegram.use(keys)
        }
    }

    @ViewBuilder
    private var phoneStep: some View {
        self.explanation("Log in with Telegram", "Enter your phone number with the country code. Telegram sends you a code.")
        self.field(
            TextField("Phone number", text: self.$phoneNumber, prompt: Text("+39 345 678 9012"))
                .keyboardType(.phonePad)
                .textContentType(.telephoneNumber),
            .phoneNumber
        )
        self.button("Continue", isEnabled: !self.phoneNumber.isEmpty) {
            try await self.telegram.send(phoneNumber: self.phoneNumber)
            self.isChangingNumber = false
        }
    }

    private var otherNumber: some View {
        self.smallButton("Use another number") {
            self.problem = nil
            self.isChangingNumber = true
        }
    }

    private func smallButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.body.weight(.medium))
            .foregroundStyle(Color.primary)
            .frame(maxWidth: .infinity, minHeight: 44)
            .disabled(self.isSending)
    }

    private func explanation(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            Text(text)
                .font(.body)
                .foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func field(_ content: some View, _ field: Field) -> some View {
        let isTyping = self.focused == field

        return content
            .font(.title2.weight(.medium))
            .focused(self.$focused, equals: field)
            .padding(.horizontal, 18)
            .frame(minHeight: 60)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.primary.opacity(isTyping ? 0.9 : 0.35), lineWidth: isTyping ? 2 : 1)
            }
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
                    .tint(Color.paper)
            } else {
                Text(title)
            }
        }
        .buttonStyle(WideButtonStyle())
        .disabled(!isEnabled || self.isSending)
    }
}
