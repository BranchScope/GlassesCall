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
    @Environment(\.dismiss) private var dismiss
    @AppStorage(CallSettings.isLowPowerKey) private var isLowPower = CallSettings().isLowPower
    @AppStorage(CallSettings.cameraKey) private var camera = CallSettings().camera
    @AppStorage(CallSettings.sizeKey) private var size = CallSettings().size
    @AppStorage(CallSettings.soundKey) private var sound = CallSettings().sound
    @AppStorage(CallSettings.soundRateKey) private var soundRate = CallSettings().soundRate
    @AppStorage(CallSettings.removesEchoKey) private var removesEcho = CallSettings().removesEcho
    @AppStorage(CallSettings.soundBitrateKey) private var soundBitrate = CallSettings().soundBitrate

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle(isOn: self.$isLowPower) {
                        Label("Low power mode", systemImage: "leaf.fill")
                    }
                    .tint(.green)
                } footer: {
                    Text("Uses every choice below that has a leaf, whatever you picked. The others' videos also arrive smaller, and the screen may switch itself off while the call goes on.")
                }

                Section {
                    Picker("Camera", selection: self.$camera) {
                        ForEach(CameraSource.allCases) { source in
                            Label(source.title, systemImage: source.image).tag(source)
                        }
                    }
                } footer: {
                    Text("In a call, hold the camera button to switch. With two cameras, one is a small picture inside the other, and both batteries last less long.")
                }

                Section {
                    Picker("Glasses' video", selection: self.isLowPower ? .constant(.saver) : self.$size) {
                        self.choice("Smoother (default)", "360 x 640, 30 pictures a second", GlassesCamera.Size.smooth)
                        self.choice("Sharper", "504 x 896, 15 pictures a second", GlassesCamera.Size.sharp)
                        self.choice("Low power", "360 x 640, 15 pictures a second", GlassesCamera.Size.saver, isLowPower: true)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    .disabled(self.isLowPower)
                } header: {
                    Text("Glasses' video")
                } footer: {
                    Text("The first two are the most that Bluetooth carries for their size. The glasses can still go lower when the connection is bad. In a call, changes count once you close this screen. Another video or microphone makes the video start again, which takes a few seconds.")
                }

                Section {
                    Picker("Microphone", selection: self.$sound) {
                        self.choice("Glasses, studio (default)", "Best sound, up to 48 kHz", CallAudio.Microphone.stream)
                        self.choice("Glasses, voice", "16 kHz, as in a phone call. Keeps the sounds around you out", CallAudio.Microphone.bluetooth)
                        self.choice("iPhone, call in the glasses", "You turn the microphone on yourself", CallAudio.Microphone.phoneWithHeadset)
                        self.choice("iPhone only", "Most room for the video", CallAudio.Microphone.phone)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text("Sound while the glasses film")
                }

                if self.sound == .stream {
                    Section {
                        Picker("Quality", selection: self.isLowPower ? .constant(.rate16000) : self.$soundRate) {
                            Text("48 kHz (default)").tag(GlassesCamera.SoundRate.rate48000)
                            Text("44.1 kHz").tag(GlassesCamera.SoundRate.rate44100)
                            Label("16 kHz, low power", systemImage: "leaf.fill").tag(GlassesCamera.SoundRate.rate16000)
                        }
                        .disabled(self.isLowPower)
                        Toggle("Remove echo", isOn: self.$removesEcho)
                    } header: {
                        Text("Studio sound")
                    } footer: {
                        Text("Removing the echo keeps the others from hearing themselves. Turn it off if your voice sounds cut off while they speak.")
                    }
                }

                Section {
                    Picker("Quality", selection: self.isLowPower ? .constant(.low) : self.$soundBitrate) {
                        Text("High, 192 kbps (default)").tag(CallSettings.SoundBitrate.high)
                        Text("Medium, 96 kbps").tag(CallSettings.SoundBitrate.medium)
                        Label("Low power, 32 kbps", systemImage: "leaf.fill").tag(CallSettings.SoundBitrate.low)
                    }
                    .disabled(self.isLowPower)
                } header: {
                    Text("Your sound to Telegram")
                } footer: {
                    Text("Uses the iPhone's internet connection, not Bluetooth.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button("Done") {
                    self.dismiss()
                }
            }
        }
    }

    private func choice<Value: Hashable>(_ title: String, _ explanation: String, _ value: Value, isLowPower: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(title)
                if isLowPower {
                    Image(systemName: "leaf.fill")
                        .foregroundStyle(.green)
                }
            }
            Text(explanation)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .tag(value)
    }
}
