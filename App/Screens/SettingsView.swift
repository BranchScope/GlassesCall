import SwiftUI

/// What the settings screen changes. A call takes it over when you join, and when you close the screen during the call.
struct CallSettings: Equatable {
    static let cameraKey = "CallSettings.camera"
    static let sizeKey = "CallSettings.size"
    static let soundKey = "CallSettings.sound"
    static let soundRateKey = "CallSettings.soundRate"
    static let removesEchoKey = "CallSettings.removesEcho"
    static let soundBitrateKey = "CallSettings.soundBitrate"
    static let isLowPowerKey = "CallSettings.isLowPower"

    /// The most our sound may use on its way to Telegram, in bits a second.
    enum SoundBitrate: Int {
        case high = 192_000
        case medium = 96_000
        /// What WebRTC takes when nobody asks for anything.
        case low = 32_000
    }

    var camera = CameraSource.glasses
    /// Of the glasses' video.
    var size = GlassesCamera.Size.smooth
    /// The sound to use while the glasses film.
    var sound = CallAudio.Microphone.stream
    /// Of the glasses' studio sound.
    var soundRate = GlassesCamera.SoundRate.rate48000
    /// From the glasses' studio sound. The iPhone's own microphone always has it.
    var removesEcho = true
    var soundBitrate = SoundBitrate.high
    var isLowPower = false

    /// Of the others' videos.
    var receivedVideoHeight: Int { return self.isLowPower ? 360 : 720 }

    /// What counts for the call. Low power mode does not change what was chosen, only what is made of it.
    static var saved: CallSettings {
        var settings = self.chosen
        if settings.isLowPower {
            settings.size = .saver
            settings.soundRate = .rate16000
            settings.soundBitrate = .low
        }
        return settings
    }

    private static var chosen: CallSettings {
        let defaults = UserDefaults.standard
        var settings = CallSettings()
        settings.isLowPower = defaults.bool(forKey: self.isLowPowerKey)
        if let camera = defaults.string(forKey: self.cameraKey).flatMap(CameraSource.init(rawValue:)) {
            settings.camera = camera
        }
        if let size = defaults.string(forKey: self.sizeKey).flatMap(GlassesCamera.Size.init(rawValue:)) {
            settings.size = size
        }
        if let sound = defaults.string(forKey: self.soundKey).flatMap(CallAudio.Microphone.init(rawValue:)) {
            settings.sound = sound
        }
        if let soundRate = GlassesCamera.SoundRate(rawValue: defaults.integer(forKey: self.soundRateKey)) {
            settings.soundRate = soundRate
        }
        if let removesEcho = defaults.object(forKey: self.removesEchoKey) as? Bool {
            settings.removesEcho = removesEcho
        }
        if let soundBitrate = SoundBitrate(rawValue: defaults.integer(forKey: self.soundBitrateKey)) {
            settings.soundBitrate = soundBitrate
        }
        return settings
    }
}

struct SettingsView: View {
    /// The call that goes on behind this screen, if there is one.
    let session: CallSession?
    /// Only outside of a call.
    let logOut: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var isConfirmingLogOut = false
    @AppStorage(CallSettings.isLowPowerKey) private var isLowPower = CallSettings().isLowPower
    @AppStorage(CallSettings.cameraKey) private var camera = CallSettings().camera
    @AppStorage(CallSettings.sizeKey) private var size = CallSettings().size
    @AppStorage(CallSettings.soundKey) private var sound = CallSettings().sound

    init(session: CallSession? = nil, logOut: (() -> Void)? = nil) {
        self.session = session
        self.logOut = logOut
    }

    private static let cameras = [
        Choice(CameraSource.glasses.title, "What you see", CameraSource.glasses),
        Choice(CameraSource.front.title, "Your face", CameraSource.front),
        Choice(CameraSource.back.title, "Sharper than the glasses, but you hold it", CameraSource.back),
        Choice(CameraSource.glassesAndFront.title, "One is a small picture inside the other", CameraSource.glassesAndFront),
        Choice(CameraSource.glassesAndBack.title, "One is a small picture inside the other", CameraSource.glassesAndBack),
    ]

    private static let sizes = [
        Choice("Smoother", "Best when you or things around you move. 360 x 640, 30 pictures a second.", GlassesCamera.Size.smooth),
        Choice("Sharper", "Best for details. 504 x 896, 15 pictures a second.", GlassesCamera.Size.sharp),
        Choice("Saver", "The battery lasts longer. 360 x 640, 15 pictures a second.", GlassesCamera.Size.saver, isLowPower: true),
    ]

    private static let sounds = [
        Choice("Glasses, studio", "The best sound. The others also hear what is around you", CallAudio.Microphone.stream),
        Choice("Glasses, voice", "Like a phone call. Keeps the sounds around you out", CallAudio.Microphone.bluetooth),
        Choice("iPhone, call in the glasses", "You speak into the iPhone and hear the others in the glasses. Turn the microphone on yourself", CallAudio.Microphone.phoneWithHeadset),
        Choice("iPhone only", "Nothing but the video uses the glasses", CallAudio.Microphone.phone),
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle(isOn: self.$isLowPower) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Low power mode")
                                Text("Longer battery, less smooth video, simpler sound")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "leaf.fill")
                        }
                    }
                    .tint(Color.signal)
                } footer: {
                    if self.isLowPower {
                        Text("Uses every choice that has a leaf, whatever you picked. The others' videos arrive smaller, and the screen may switch itself off during a call.")
                    }
                }

                Section {
                    NavigationLink {
                        ChoicePage(title: "Camera", choices: Self.cameras, selection: self.$camera, footer: "In a call, hold the camera button to switch. Drag the small picture to the corner you like. Two cameras at once use up both batteries faster.")
                    } label: {
                        self.row("Camera", image: self.camera.image, value: self.camera.title)
                    }
                    NavigationLink {
                        ChoicePage(title: "Microphone", choices: Self.sounds, selection: self.$sound, footer: "Used while the glasses film. Without them, the sound is the iPhone's.")
                    } label: {
                        self.row("Microphone", image: "mic.fill", value: Self.sounds.first { $0.value == self.sound }?.title ?? "")
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Video from the glasses")
                        Segments(choices: Self.sizes, selection: self.shownSize)
                            .disabled(self.isLowPower)
                            .opacity(self.isLowPower ? 0.6 : 1)
                        Text(Self.sizes.first { $0.value == self.shownSize.wrappedValue }?.explanation ?? "")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                } footer: {
                    if self.session != nil {
                        Text("Changes count once you close this screen. Another video or microphone makes your video start again, which takes a few seconds.")
                    }
                }

                Section {
                    NavigationLink {
                        SoundSettingsView()
                    } label: {
                        self.row("Advanced sound", image: "slider.horizontal.3")
                    }
                    NavigationLink {
                        LogView(session: self.session)
                    } label: {
                        self.row("Help and log", image: "questionmark.circle")
                    }
                }

                if self.logOut != nil {
                    Section {
                        Button {
                            self.isConfirmingLogOut = true
                        } label: {
                            self.row("Log out", image: "rectangle.portrait.and.arrow.right")
                                .foregroundStyle(Color.readableSignal)
                        }
                    }
                }
            }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        self.dismiss()
                    }
                }
            }
            .confirmationDialog("Log out of Telegram in this app?", isPresented: self.$isConfirmingLogOut, titleVisibility: .visible) {
                Button("Log out", role: .destructive) {
                    self.dismiss()
                    self.logOut?()
                }
            }
        }
    }

    /// Low power mode shows what it uses, and leaves alone what was chosen.
    private var shownSize: Binding<GlassesCamera.Size> {
        return self.isLowPower ? .constant(.saver) : self.$size
    }

    private func row(_ title: String, image: String, value: String = "") -> some View {
        LabeledContent {
            Text(value)
        } label: {
            Label(title, systemImage: image)
        }
    }
}

/// What few people need to change.
private struct SoundSettingsView: View {
    @AppStorage(CallSettings.isLowPowerKey) private var isLowPower = CallSettings().isLowPower
    @AppStorage(CallSettings.soundKey) private var sound = CallSettings().sound
    @AppStorage(CallSettings.soundRateKey) private var soundRate = CallSettings().soundRate
    @AppStorage(CallSettings.removesEchoKey) private var removesEcho = CallSettings().removesEcho
    @AppStorage(CallSettings.soundBitrateKey) private var soundBitrate = CallSettings().soundBitrate

    private static let rates = [
        Choice("48 kHz", "", GlassesCamera.SoundRate.rate48000),
        Choice("44.1 kHz", "", GlassesCamera.SoundRate.rate44100),
        Choice("16 kHz", "", GlassesCamera.SoundRate.rate16000, isLowPower: true),
    ]

    private static let bitrates = [
        Choice("High", "192 kbps", CallSettings.SoundBitrate.high),
        Choice("Medium", "96 kbps", CallSettings.SoundBitrate.medium),
        Choice("Low", "32 kbps", CallSettings.SoundBitrate.low, isLowPower: true),
    ]

    var body: some View {
        let shownRate = self.isLowPower ? Binding.constant(GlassesCamera.SoundRate.rate16000) : self.$soundRate
        let shownBitrate = self.isLowPower ? Binding.constant(CallSettings.SoundBitrate.low) : self.$soundBitrate

        Form {
            if self.sound == .stream {
                Section {
                    Segments(choices: Self.rates, selection: shownRate)
                        .disabled(self.isLowPower)
                        .opacity(self.isLowPower ? 0.6 : 1)
                    Toggle("Remove echo", isOn: self.$removesEcho)
                        .tint(Color.signal)
                } header: {
                    Text("Studio sound of the glasses")
                } footer: {
                    Text("Higher sounds fuller. Removing the echo keeps the others from hearing themselves; turn it off if your voice sounds cut off while they speak.")
                }
            }
            Section {
                Segments(choices: Self.bitrates, selection: shownBitrate)
                    .disabled(self.isLowPower)
                    .opacity(self.isLowPower ? 0.6 : 1)
            } header: {
                Text("Your sound to Telegram")
            } footer: {
                Text("\(Self.bitrates.first { $0.value == shownBitrate.wrappedValue }?.explanation ?? ""), over the iPhone's internet connection.")
            }
        }
        .navigationTitle("Advanced sound")
        .navigationBarTitleDisplayMode(.inline)
    }
}
