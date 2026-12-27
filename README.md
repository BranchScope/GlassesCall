# Glasses Call

An unofficial build of Telegram for iPhone in which Ray-Ban Meta glasses are a camera you can pick for video calls, next to the front and back cameras. It works in one-to-one calls and in group video chats, and a free Apple account is enough to install it.

iOS does not let one app add a camera to another, so this cannot be a companion to the Telegram app from the App Store. It is Telegram's own open-source app with the glasses added. You install it next to the normal one and log in to the same account.

> **Status:** nobody has compiled this or run it with glasses yet. The patches have been checked against Telegram's source, not against a phone. The first build on GitHub is the first real test, so expect to fix something.

## What you need

- An iPhone with iOS 17.2 or later, and a Windows PC or Mac with a cable
- Ray-Ban Meta glasses on software V130 or later, and the Meta AI app V302 or later
- An Apple account. The free kind works, but the app has to be installed again every 7 days
- A GitHub account. GitHub's Macs build the app, so you do not need a Mac

## 1. Telegram

Go to https://my.telegram.org/apps, create an app and keep the `api_id` and `api_hash`.

## 2. Meta

Apps that Meta has not approved work only in Developer Mode, and Meta gives that only to verified developers.

1. Register at https://wearables.developer.meta.com and create an organization.
2. Verify your identity with a photo ID and a selfie. You must be 18 or older, and the ID has to be of a type Meta accepts for your country.
3. In **Team > Members**, press **Connect** on your row and enter the Meta account you use in the Meta AI app.
4. In Meta AI on the iPhone, open **Settings > App Info**, tap the version number five times and turn on **Developer Mode**.

## 3. Build

1. Put this folder into a new GitHub repository, including the hidden `.github` folder. GitHub Desktop is the easiest way.
2. In **Settings > Secrets and variables > Actions**, add two secrets from step 1: `TELEGRAM_API_ID` and `TELEGRAM_API_HASH`.
3. Open **Actions > Build app > Run workflow**. Telegram is large, so this can take hours. If it fails partway, a new run continues from what was already built.
4. Download **GlassesCall** from the finished run and unzip it to get `GlassesCall.ipa`.

**Public or private repository?** In a public one the build is free, but anyone signed in to GitHub can download the app while it is there, and it contains your Telegram `api_id` and `api_hash`. Delete the download from the run once you have it. In a private one the build uses up your plan's minutes, and Mac minutes count several times over, so a free plan may not be enough.

## 4. Install

1. Install [Sideloadly](https://sideloadly.io) on the PC. On Windows it also needs iTunes and iCloud from Apple's website, not from the Microsoft Store.
2. Connect the iPhone, drop `GlassesCall.ipa` into Sideloadly, enter your Apple account and start. Sideloadly signs the app with that account, so consider using a second one instead of your main one.
3. On the iPhone, turn on **Settings > Privacy & Security > Developer Mode**.
4. If iOS says the developer is not trusted, trust your account in **Settings > General > VPN & Device Management**.

After 7 days the app stops opening. Install it again the same way, with the same Apple account and without deleting it first, and you stay logged in. Sideloadly can also do this by itself. A free account can have 3 such apps at a time.

## 5. Use

1. Log in to Telegram and start a call or join a video chat.
2. Press the video button. In the preview, swipe or tap to **Ray-Ban Meta**.
3. The first time, Meta AI opens twice: once to link the app, once to allow the camera. Come back to the call each time. Allow Bluetooth when iOS asks.
4. When you see the picture, press the button to share it.

During a call, the flip button goes front, back, glasses.

For the sound, start with the phone or other earphones. You can pick the glasses in the call's audio menu, but sound and video then share one Bluetooth connection, which may lower the picture quality.

## Limits

- **Picture quality:** video comes over Bluetooth, at up to 504 x 896 and 24 frames per second. Meta lowers it when the connection is slow. The sharper Wi-Fi mode needs a permission Apple gives only to paid developer accounts.
- **Keep the app on screen.** Meta's SDK stops the uncompressed video used here when the app goes to the background.
- **No notifications while it is closed.** Keep the normal Telegram app for incoming messages and calls.
- **Left out:** the share sheet, widgets, Siri and in-chat purchases.
- **For your own use.** Meta does not yet allow such apps in the App Store. If you give the app to others, Telegram's rules for forks apply: publish your code, and do not use Telegram's name or logo as your own.

## When something fails

| Where | What to do |
| --- | --- |
| Step *Get the source and apply the patches* | Telegram's code does not match the patches. This happens only if you change `TELEGRAM_COMMIT` |
| Step *Quick check*, *Build* or *Package* | A mistake in this project's code. The log names the file and line |
| "Meta AI did not confirm the link" | Developer Mode is off in Meta AI, or the account is not the one you connected in step 2 |
| "No glasses found" | Open Meta AI and check that the glasses are connected there |
| It connects, but no picture comes | Meta calls its Bluetooth video mode optional, and it is the least certain part here. One developer reports it working with Ray-Ban Meta, another that it blocked the connection with Oakley Meta HSTN |

## How it works

| Path | What it is |
| --- | --- |
| `overlay/submodules/RayBanMetaCamera` | Talks to the glasses through Meta's SDK: linking, permission, session, stream, reconnecting |
| `overlay/submodules/ExternalCameraInterface` | The protocol between that and Telegram. Keeps the SDK, which needs iOS 17.2, away from code built for iOS 15 |
| `overlay/submodules/TelegramVoip` | The camera's state, shared by all calls |
| `patches` | The changes to Telegram: feeding frames into a call, the camera sheet, the flip button, app settings, free signing |
| `scripts` | Download, patch, check and package |

pytgcalls and ntgcalls are not used. They have no iOS version, and Telegram's app already contains the call engine they would replace.
