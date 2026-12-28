import SwiftUI

/// What the settings screen changes. A call takes it over when you join, and when you close the screen during the call.
struct CallSettings: Equatable {
    static let sizeKey = "CallSettings.size"
    static let soundKey = "CallSettings.sound"
    static let soundRateKey = "CallSettings.soundRate"
    static let removesEchoKey = "CallSettings.removesEcho"
    static let soundBitrateKey = "CallSettings.soundBitrate"

    /// The most our sound may use on its way to Telegram, in bits a second.
    enum SoundBitrate: Int {
        case high = 192_000
        case medium = 96_000
        /// What WebRTC takes when nobody asks for anything.
        case low = 32_000
    }

    var size = GlassesCamera.Size.smooth
    /// The sound to use while the glasses film.
    var sound = CallAudio.Microphone.stream
    /// Of the glasses' studio sound.
    var soundRate = GlassesCamera.SoundRate.rate48000
    /// From the glasses' studio sound. The iPhone's own microphone always has it.
    var removesEcho = true
    var soundBitrate = SoundBitrate.high

    static var saved: CallSettings {
        let defaults = UserDefaults.standard
        var settings = CallSettings()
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
    @AppStorage(CallSettings.sizeKey) private var size = CallSettings().size
    @AppStorage(CallSettings.soundKey) private var sound = CallSettings().sound
    @AppStorage(CallSettings.soundRateKey) private var soundRate = CallSettings().soundRate
    @AppStorage(CallSettings.removesEchoKey) private var removesEcho = CallSettings().removesEcho
    @AppStorage(CallSettings.soundBitrateKey) private var soundBitrate = CallSettings().soundBitrate

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Video", selection: self.$size) {
                        ForEach(GlassesCamera.Size.allCases, id: \.self) { size in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(size == .smooth ? "Smoother (default)" : "Sharper")
                                Text("\(size.width) x \(size.height), \(size.rate) pictures a second")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            .tag(size)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text("Video")
                } footer: {
                    Text("Each is the most that Bluetooth carries for that size. The glasses can still go lower when the connection is bad. In a call, changes count once you close this screen. Another video or microphone makes the video start again, which takes a few seconds.")
                }

                Section {
                    Picker("Microphone", selection: self.$sound) {
                        self.choice("Glasses, studio (default)", "Best sound, up to 48 kHz", .stream)
                        self.choice("Glasses, voice", "16 kHz, as in a phone call. Keeps the sounds around you out", .bluetooth)
                        self.choice("iPhone, call in the glasses", "You turn the microphone on yourself", .phoneWithHeadset)
                        self.choice("iPhone only", "Most room for the video", .phone)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text("Sound while the glasses film")
                }

                if self.sound == .stream {
                    Section {
                        Picker("Quality", selection: self.$soundRate) {
                            Text("48 kHz (default)").tag(GlassesCamera.SoundRate.rate48000)
                            Text("44.1 kHz").tag(GlassesCamera.SoundRate.rate44100)
                            Text("16 kHz").tag(GlassesCamera.SoundRate.rate16000)
                        }
                        Toggle("Remove echo", isOn: self.$removesEcho)
                    } header: {
                        Text("Studio sound")
                    } footer: {
                        Text("Removing the echo keeps the others from hearing themselves. Turn it off if your voice sounds cut off while they speak.")
                    }
                }

                Section {
                    Picker("Quality", selection: self.$soundBitrate) {
                        Text("High, 192 kbps (default)").tag(CallSettings.SoundBitrate.high)
                        Text("Medium, 96 kbps").tag(CallSettings.SoundBitrate.medium)
                        Text("Low, 32 kbps").tag(CallSettings.SoundBitrate.low)
                    }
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

    private func choice(_ title: String, _ explanation: String, _ sound: CallAudio.Microphone) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(explanation)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .tag(sound)
    }
}
