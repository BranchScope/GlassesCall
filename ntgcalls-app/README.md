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

You join muted, with the iPhone's sound. Turning on the glasses switches the sound and the microphone to them and turns the microphone on; turning them off goes back to the iPhone, muted. The settings button changes this, also while the glasses film. The video then starts again, which takes a few seconds.

| Setting | Choice | What it does |
| --- | --- | --- |
| Sound | Glasses, voice | One voice at 16 kHz in both directions, as in a phone call. Keeps the sounds around you out |
| | Glasses, studio | The glasses' microphone at up to 48 kHz inside the video, and full quality in your ears. Experimental at Meta: the others also hear what is around you, and perhaps themselves. If it does not work, the app goes back to voice |
| | iPhone microphone, glasses' loudspeaker | 48 kHz from the iPhone, full quality in your ears. Turn the microphone on yourself |
| | iPhone | Nothing but the video goes over Bluetooth |
| Picture | Sharper or smoother | 504 x 896 or 360 x 640 |
| Pictures a second | 15, 24 or 30 | Only what Bluetooth can carry with the other choices |

## When something does not work

In a call, there are two buttons at the top right:

- **Log** says in plain words what happened, newest first, and saves or sends it as a text file. It is also on the list of video chats. When the app got stuck and you had to close it, look under **Earlier logs**.
- The **stethoscope** shows live numbers: the sound from the microphone through ntgcalls to Telegram, and how many pictures a second come from the glasses.

The logs are also in the Files app under **On My iPhone > Glasses Call > Logs**. They have no names, messages or keys.

## Limits

- Group video chats only. One-to-one calls and starting a video chat are not there yet.
- You cannot be in the same video chat with the Telegram app at the same time with the same account.
- Live streams, and chats so large that you may only listen, do not work.
- Video from the glasses comes over Bluetooth, at up to 504 x 896 and 15 frames per second or 360 x 640 and 30. With the iPhone's sound, 504 x 896 goes up to 24. The glasses lower both by themselves when Bluetooth gets slow, but not below 15. Their 720 x 1280 needs Wi-Fi, which needs a permission that free Apple accounts cannot get.

## How it works

| Path | What it is |
| --- | --- |
| `App` | The app: TDLib for login and signalling, the glasses, sound, screens |
| `native` | ntgcalls for iPhone, which its authors do not offer. `build.sh` downloads ntgcalls, WebRTC and FFmpeg, applies `patches` and adds `src` |
| `native/src/NTGCallEngine.mm` | The bridge between Swift and ntgcalls |
| `ci` | What GitHub runs |

ntgcalls is by the [pytgcalls](https://github.com/pytgcalls/ntgcalls) project, under the LGPL 3.0. If you give the app to others, that license applies, and so do Telegram's rules for apps that use its API.
