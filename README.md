# Glasses Call

A small iPhone app that joins Telegram group video chats with your Ray-Ban Meta glasses as the camera. You log in with your own account, pick a video chat and join it as yourself. The Telegram app is not changed and not needed. A free Apple account is enough, and you do not need a Mac.

> **Status:** tried on an iPhone. The video from the glasses and the sound through them work, also with the app in the background.

## What you need

- An iPhone with iOS 17.2 or later, and a Windows PC or Mac
- Ray-Ban Meta glasses on software V130 or later, and the Meta AI app V302 or later
- An Apple account. With the free kind the app has to be installed again every 7 days
- A GitHub account, whose Macs build the app

## Get the app

### 1. Telegram

Go to https://my.telegram.org/apps, create an app and keep the `api_id` and `api_hash`.

### 2. Meta

Apps that Meta has not approved work only in Developer Mode, and Meta gives that only to verified developers.

1. Register at https://wearables.developer.meta.com and create an organization.
2. Verify your identity with a photo ID and a selfie. You must be 18 or older, and the ID has to be of a type Meta accepts for your country.
3. In **Team > Members**, press **Connect** on your row and enter the Meta account you use in the Meta AI app.
4. In Meta AI on the iPhone, open **Settings > App Info**, tap the version number five times and turn on **Developer Mode**.

### 3. Build

1. In your copy of this repository, open **Settings > Secrets and variables > Actions** and add two secrets from step 1: `TELEGRAM_API_ID` and `TELEGRAM_API_HASH`.
2. Open **Actions > Build app > Run workflow**. Later, a push that changes the app starts a build by itself.
3. Download **GlassesCall** at the bottom of the finished run and unzip it to get `GlassesCall.ipa`. It contains your `api_id` and `api_hash`, like every Telegram app contains its own, so people you give it to only have to log in. The two do not open your account, but someone could take them out of the app and use them for an app of their own.

### 4. Install

1. Install [Sideloadly](https://sideloadly.io) on the PC. On Windows it also needs iTunes and iCloud from Apple's website, not from the Microsoft Store.
2. Connect the iPhone, drop `GlassesCall.ipa` into Sideloadly, enter your Apple account and start. Sideloadly signs the app with that account, so consider using a second one instead of your main one.
3. On the iPhone, turn on **Settings > Privacy & Security > Developer Mode**.
4. If iOS says the developer is not trusted, trust your account in **Settings > General > VPN & Device Management**.

After 7 days the app stops opening. Install it again the same way, with the same Apple account and without deleting it first, and you stay logged in. Sideloadly can also do this by itself. A free account can have 3 such apps at a time.

## Use it

1. Log in with your phone number. Telegram sends the code to your other Telegram app. The login stays on the phone; type it only into the app.
2. Pick a video chat. The list shows the groups and channels where one is open. It follows the groups that had one before and your latest groups, 15 in all, closely; others can take longer to appear. Pull down to ask Telegram at once.
3. Press the **Glasses** button. The first time, Meta AI opens twice, once to link the app and once to allow the camera. Come back each time.

The others see your video once the picture from the glasses arrives.

You join muted, with the iPhone's sound. Turning on the glasses switches the sound and the microphone to them and turns the microphone on; turning them off goes back to the iPhone, muted.

In the call:

- **People:** the button with the number of people opens a list of everyone. Tap someone there to change their volume, from 0 to 200 %, or to mute them. Telegram remembers the volume. If you manage the call, both count for everyone; otherwise only for you. Whoever is speaking has a thick ring.
- **Videos:** whoever speaks has the whole screen, and the others are small below. Tap a small one to keep it on the screen, and **Unpin** to let go of it. The button with the four squares shows all of them in the same size. While one is large, you can also turn the iPhone sideways, if its rotation lock is off. A tap shows or hides the buttons and the other videos, a double tap switches between the whole picture and a full screen.
- **Other apps:** their sound plays along with the call. If something like a phone call takes the sound away, the app gets it back by itself, at the latest when you open it again.
- **Camera:** a tap on the camera button turns it on or off. Hold it, or tap the button on your own video while that is large, to choose the glasses, the iPhone's front or back camera, or the glasses together with one of them. With two, drag the small picture to the corner you like; the others see it there, too. If the glasses disconnect meanwhile, the iPhone's camera goes on alone. iOS pauses the iPhone's camera while you are in another app; the glasses go on.
- **Battery:** the charge of the glasses is below the camera button, and at the top of the list of video chats, once they are connected.

The gear opens the settings, on the list of video chats and in a call. If you change the video or the microphone in a call, the video starts again, which takes a few seconds.

| Setting | Choice | What it does |
| --- | --- | --- |
| Low power mode | On or off | Uses all the choices marked with a leaf: the glasses' video at 360 x 640 and 15 pictures a second, studio sound at 16 kHz, 32 kbps to Telegram. The others' videos arrive smaller, and the screen may switch itself off |
| Camera | Glasses, front, back, or two | Two cameras become one video, with the second as a small picture in it |
| Video from the glasses | Smoother (default) | 360 x 640 at 30 pictures a second |
| | Sharper | 504 x 896 at 15 |
| | Saver | 360 x 640 at 15 |
| Microphone | Glasses, studio (default) | The glasses' microphone at up to 48 kHz inside the video, and full quality in your ears. Experimental at Meta. The others also hear what is around you. If it does not work, the app goes back to voice |
| | Glasses, voice | One voice at 16 kHz in both directions, as in a phone call. Keeps the sounds around you out |
| | iPhone, call in the glasses | 48 kHz from the iPhone, full quality in your ears. Turn the microphone on yourself |
| | iPhone only | Nothing but the video goes over Bluetooth |
| Advanced sound | Studio sound | 48, 44.1 or 16 kHz |
| | Remove echo | Takes the others' voices, which the glasses' microphone picks up from their loudspeakers, out of your sound with WebRTC's echo canceller |
| | Your sound to Telegram: high (default), medium or low | At most 192, 96 or 32 kbps. Uses the iPhone's internet connection, not Bluetooth |

## When something does not work

Open the settings with the gear, then **Help and log**. In a call it has two pages:

- **Log** says in plain words what happened, newest first, and saves or sends it as a text file. When the app got stuck and you had to close it, look under **Earlier logs**.
- **Diagnostics** shows live numbers: the sound from the microphone through ntgcalls to Telegram, and how many pictures a second come from the glasses. The log has the same every 10 seconds, with the bitrate of the picture and of the sound.

The logs are also in the Files app under **On My iPhone > Glasses Call > Logs**. They have no names, messages or keys.

## Limits

- Group video chats only. One-to-one calls and starting a video chat are not there yet.
- You cannot be in the same video chat with the Telegram app at the same time with the same account.
- Live streams, and chats so large that you may only listen, do not work.
- Video from the glasses comes over Bluetooth, at up to 504 x 896 and 15 frames per second or 360 x 640 and 30. The glasses lower both by themselves when Bluetooth gets slow, but not below 15. Their 720 x 1280 needs Wi-Fi, which needs a permission that free Apple accounts cannot get.

## How it works

| Path | What it is |
| --- | --- |
| `App/Screens` | What you see: login, list of video chats, call, settings, log |
| `App/Call` | One call: joining, sending, the sound |
| `App/Camera` | The glasses, the iPhone's cameras, both in one picture, and showing videos |
| `App/Telegram` | Login and signalling through TDLib |
| `App/Log` | The log and the numbers in it |
| `native` | ntgcalls for iPhone, which its authors do not offer. `build.sh` downloads ntgcalls, WebRTC and FFmpeg, applies `patches` and adds `src` |
| `native/src/NTGCallEngine.mm` | The bridge between Swift and ntgcalls |
| `native/src/NTGEchoRemover.mm` | WebRTC's echo canceller for the glasses' studio sound |
| `scripts` | What GitHub runs to build and pack the app |
| `project.yml` | The Xcode project, for XcodeGen |

An earlier attempt patched the Telegram app itself. It is in the history, up to commit `6a679a8`.

ntgcalls is by the [pytgcalls](https://github.com/pytgcalls/ntgcalls) project, under the LGPL 3.0. If you give the app to others, that license applies, and so do Telegram's rules for apps that use its API.
