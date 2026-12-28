# Glasses Call (ntgcalls app)

A small iPhone app that joins Telegram group video chats with your Ray-Ban Meta glasses as the camera. You log in with your own account, pick a video chat and join it as yourself. The Telegram app is not changed and not needed.

> **Status:** tried on an iPhone: the app runs and the video from the glasses arrives, also with the app in the background. Sound through the glasses works, too.

## What you need

- An iPhone with iOS 17.2 or later, and a PC or Mac with a cable
- Ray-Ban Meta glasses on software V130 or later, and the Meta AI app V302 or later
- An Apple account; the free kind is enough
- A verified Meta developer account with Developer Mode on, see step 2 of [the main guide](../README.md#2-meta)

## Get the app

1. Open **Actions > Build ntgcalls app** on GitHub and pick the latest green run. A push that changes this folder starts one by itself; **Run workflow** starts one by hand.
2. Download **GlassesCall-ntgcalls** at the bottom of the page and unzip it to get `GlassesCall.ipa`. Then delete it from GitHub: it contains your Telegram `api_id` and `api_hash`, and in a public repository others can download it.
3. Install it with Sideloadly, see step 4 of [the main guide](../README.md#4-install). With a free Apple account you have to do this again every 7 days.

## Use it

1. Log in with your phone number. Telegram sends the code to your other Telegram app. The login stays on the phone; type it only into the app.
2. Pick a video chat. The list shows the groups and channels where one is open. It follows the groups that had one before and your latest groups, 15 in all, closely; others can take longer to appear. Pull down to ask Telegram at once.
3. Press the glasses button. The first time, Meta AI opens twice, once to link the app and once to allow the camera. Come back each time.

The others see your video once the picture from the glasses arrives.

You join muted, with the iPhone's sound. Turning on the glasses switches the sound and the microphone to them and turns the microphone on; turning them off goes back to the iPhone, muted.

In the call:

- **People:** tap the row of names to see everyone in a list. Tap someone there to change their volume, from 0 to 200 %, or to mute them. Telegram remembers the volume. If you manage the call, both count for everyone; otherwise only for you. Whoever is speaking turns green.
- **Videos:** all of them fit on the screen. Tap one, or its pin, to give it the whole screen. Then you can also turn the iPhone sideways, if its rotation lock is off. A tap shows or hides the buttons and the other videos, a double tap switches between the whole picture and a full screen.
- **Other apps:** their sound plays along with the call. If something like a phone call takes the sound away, the app gets it back by itself, at the latest when you open it again.
- **Camera:** a tap on the camera button turns it on or off. Hold it, or tap the button on your own video, to choose the glasses, the iPhone's front or back camera, or the glasses together with one of them. iOS pauses the iPhone's camera while you are in another app; the glasses go on.
- **Battery:** the camera button shows the charge of the glasses at its bottom right, once they are connected.

The gear opens the settings, on the list of video chats and in a call. If you change the video or the microphone in a call, the video starts again, which takes a few seconds.

| Setting | Choice | What it does |
| --- | --- | --- |
| Low power mode | On or off | Uses all the choices marked with a leaf: the glasses' video at 360 x 640 and 15 pictures a second, studio sound at 16 kHz, 32 kbps to Telegram. The others' videos arrive smaller, and the screen may switch itself off |
| Camera | Glasses, front, back, or two | Two cameras become one video, with the second as a small picture in it |
| Glasses' video | Smoother (default) | 360 x 640 at 30 pictures a second |
| | Sharper | 504 x 896 at 15 |
| | Low power | 360 x 640 at 15 |
| Sound while the glasses film | Glasses, studio (default) | The glasses' microphone at up to 48 kHz inside the video, and full quality in your ears. Experimental at Meta. The others also hear what is around you. If it does not work, the app goes back to voice |
| | Glasses, voice | One voice at 16 kHz in both directions, as in a phone call. Keeps the sounds around you out |
| | iPhone, call in the glasses | 48 kHz from the iPhone, full quality in your ears. Turn the microphone on yourself |
| | iPhone only | Nothing but the video goes over Bluetooth |
| Studio sound | Quality | 48, 44.1 or 16 kHz |
| | Remove echo | Takes the others' voices, which the glasses' microphone picks up from their loudspeakers, out of your sound with WebRTC's echo canceller |
| Your sound to Telegram | High (default), medium or low | At most 192, 96 or 32 kbps. Uses the iPhone's internet connection, not Bluetooth |

## When something does not work

The button with the list, at the top, has two pages in a call:

- **Log** says in plain words what happened, newest first, and saves or sends it as a text file. It is also on the list of video chats. When the app got stuck and you had to close it, look under **Earlier logs**.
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
| `App` | The app: TDLib for login and signalling, the glasses, sound, screens |
| `native` | ntgcalls for iPhone, which its authors do not offer. `build.sh` downloads ntgcalls, WebRTC and FFmpeg, applies `patches` and adds `src` |
| `native/src/NTGCallEngine.mm` | The bridge between Swift and ntgcalls |
| `native/src/NTGEchoRemover.mm` | WebRTC's echo canceller for the glasses' studio sound |
| `ci` | What GitHub runs |

ntgcalls is by the [pytgcalls](https://github.com/pytgcalls/ntgcalls) project, under the LGPL 3.0. If you give the app to others, that license applies, and so do Telegram's rules for apps that use its API.
