<p align="center">
  <a href="https://pawlygram.lol/"><img src=".github/pawlygram-en.jpg" width="100%" alt="PawlyGram — Telegram with Clips · iOS, Android, Windows"></a>
</p>

<p align="center">
  <a href="https://github.com/larrymandes/PawlyGram-iOS/releases/latest/download/PawlyGram.ipa"><strong>Download IPA</strong></a> ·
  <a href="https://github.com/larrymandes/PawlyGram-iOS/releases">Releases</a> ·
  <a href="https://pawlygram.lol/">Website</a> ·
  <a href="https://t.me/pawlygram">Telegram channel</a> ·
  <a href="https://github.com/larrymandes/PawlyGram-iOS/issues">Report an issue</a> ·
  <a href="README.md">Русский</a>
</p>

**PawlyGram** is an independent [Telegram for iOS](https://github.com/TelegramMessenger/Telegram-iOS) client with a **Clips** tab. It uses the [Telegram API](https://core.telegram.org/api) and is part of the Telegram ecosystem.

Open a TikTok link, swipe through other clips from the same chat and tap the sender’s name to reply to the original message.

https://github.com/user-attachments/assets/ac42f597-3f08-474a-ac10-b0ae58797220

<p align="center">
  <strong>Clips on iOS</strong> · 0:24 · 🔊 Turn on sound for the dog’s reply
</p>

**Public beta.** This repository contains the client for **iOS 15 and later**. We’ve started the [Android](https://github.com/larrymandes/PawlyGram-Android) and [Windows desktop](https://github.com/larrymandes/PawlyGram-Desktop) repositories. Both still contain upstream Telegram code. PawlyGram builds for these platforms are in development. Follow [pawlygram.lol](https://pawlygram.lol/) and the [project channel](https://t.me/pawlygram) for updates.

You may encounter bugs as we improve the app. [Report a problem or suggest a feature](https://t.me/pawlygrambot?start=feedback). Sign in to Telegram to watch public clips. No TikTok account is required. The Clips interface is available in English and Russian.

[Install](#install) · [Features](#clips) · [Settings](#settings) · [Data](#privacy) · [Help](#help) · [Build](#development) · [License](#license)

<a id="install"></a>
## Install on iPhone

1. Download `PawlyGram.ipa` and `PawlyGram.ipa.sha256` from **Assets** in the [latest release](https://github.com/larrymandes/PawlyGram-iOS/releases/latest).
2. Verify the checksum **before signing**. See the instructions below.
3. Use your preferred sideloading tool to sign and install the IPA. Releases are unsigned.
4. Sign in to Telegram and tap **Clips** in the bottom bar.

Keep the same bundle identifier when updating. Changing it may require signing in again. The release configuration disables app extensions. Push notifications depend on signing and provisioning.

<a id="verify"></a>
<details>
<summary><strong>Verify the download</strong></summary>

Run the command for your platform in the folder containing both files.

| Platform | Command |
| --- | --- |
| macOS | `shasum -a 256 -c PawlyGram.ipa.sha256` |
| Linux | `sha256sum -c PawlyGram.ipa.sha256` |
| Windows PowerShell | `Get-FileHash .\PawlyGram.ipa -Algorithm SHA256` |

On Windows, compare `Hash` with the SHA-256 in the release notes. Do not install the file if the values differ. Signing the IPA changes its checksum.

The release notes also include a [GitHub CLI](https://cli.github.com/manual/gh_attestation_verify) command to verify the build provenance against the exact workflow and commit for that release.

</details>

<a id="clips"></a>
## Features

For You includes public TikTok clips from reposts and user submissions. Some clips are selected automatically without prior review. You may encounter controversial opinions, political topics or upsetting footage. Inclusion in the feed does not imply endorsement by PawlyGram.

Use **••• → Report clip** or send a link and a short explanation via /report in [@pawlygrambot](https://t.me/pawlygrambot). Please avoid forwarding the footage. The project owner will review the report and may remove the clip from PawlyGram recommendations. To report the original, contact TikTok.

This guide covers `main`. Some features may arrive in the next release. Each release links to the source commit used to build its IPA.

| Feed | What you’ll find |
| --- | --- |
| **For You** | Public clips from [@pawlygramvideos](https://t.me/pawlygramvideos), ranked using views, skips and reactions in this feed. See why a clip was recommended or hide an author or topic. |
| **Friends** | By default, unwatched clips you sent and received in private chats over the last seven days. Include groups, channels and bots, select specific chats or add exceptions. |
| **Liked** | Clips you liked in chats or Friends, alongside channel posts you reacted to with ❤️. |

- **From chat to feed.** Open a link and swipe in either direction within that chat. Each share is a separate entry. Tap a long note to expand it or tap the name to reply in the original chat. Tap **Friends** to return to all selected chats.
- **Video and photos.** Tap to pause, hold either edge for 2× playback or swipe across photos. Drag along the dots to jump to a photo. Pinch to zoom and temporarily hide the controls.
- **Mini player.** Select **… → Watch in Chats** to keep watching while you message. Drag the top edge to move the player or tap it to return to the feed.
- **Save to Photos.** When available, save a video, the current photo or a complete carousel from the clip menu.
- **Discussions.** Reply with text, voice messages or stickers. Tap a Friend or Known label to see why it appears. Hold a comment to hide its author or report it through Telegram. Group administrators with permission to delete messages can remove comments by other people.

> **Comments are public.** Posting a comment sends a message from your Telegram account to the linked discussion group. Tap the sender’s name to reply in the original chat instead.

Go to **Clips Settings → Comments → Delete my comments** at any time, including after withdrawing consent. Review the number of matches before confirming. [How deletion works](PRIVACY.en.md#my-comments)

<a id="settings"></a>
## Clips Settings

Open **Settings → Clips Settings** or use the **…** menu in the player.

| Section | Options |
| --- | --- |
| **Recommendations** | Choose personalized ranking or shuffle. View statistics, adjust topic weights from −12 to +12, import interests from public TikTok reposts or transfer weights as JSON. |
| **Exceptions** | In Recommendations, hide multiple creators or topics at once. Swipe left on an entry to bring it back. |
| **Feed and reactions** | Hide likes or counts. Keep likes from chats and Friends on this device by turning off reaction sharing. |
| **Comments** | Change the order, hide labels, voice messages or stickers, and manage hidden commenters. |
| **Playback** | New installations enable **Best quality (HD)** and **Fill screen**. Fill screen zooms only portrait videos close to 9:16. **Fit to screen** keeps more detail at the edges. With HD off, the player prefers standard quality and keeps other streams available as backups. |
| **Friends** | Choose chats and a time range, include watched clips, hide the message above a clip, and control chat browsing and reply preparation. |
| **Data and cache** | Manage preloading, clear cached media and set the video fragment limit. The default is 24 MB. |

**Reset Clips settings** restores defaults for this account and clears Friends chat exceptions and hidden commenters. Likes, watch history, interests, hidden creators and topics are kept.

Tap the active **For You** or **Friends** tab again to refresh. Reset watched clips to see recommendations again. Liked and hidden clips stay excluded. Watch history and watched markers in Friends have separate reset controls.

<a id="privacy"></a>
## Data and privacy

Read the [privacy policy](PRIVACY.en.md) to see who can view your comments and reactions, what the bot stores and how to request deletion. Check the recipient before sending a private reply. Comments on channel clips go to the Telegram discussion group.

- **On your iPhone**, settings, watch history and interests are stored separately for each Telegram account. Ranking happens on the device. Watching clips from your private chats does not train For You.
- **Telegram** hosts channel links, reactions and discussions. The app reads the [catalog](https://t.me/pawlygramindexes) in parts and checks selected clips against their channel posts.
- **Supporter badges** appear in chats, profiles and Clips. PawlyGram matches user IDs against the public supporter list in the catalog and caches the list on the device. In comments, a supporter’s current Telegram status, displayed gift or Premium star appears before the dog. Tap a ringed avatar for stories you can see, or the name for the profile.
- **TikTok and its media servers** receive requests for public pages, covers and media. Preloading can start requests before you tap a video. If Telegram has no preview or takes too long, TikTok may see your IP address and a clip link from a regular chat before you tap. To disable this, go to Clips Settings → Feed and reactions → TikTok previews in chats.
- **Repost import** runs on request and analyzes up to 500 available reposts from a public profile. You can review the results before applying them. The JSON export contains topic weights and excludes conversations and watch history. It can still reveal your interests.

<a id="help"></a>
## FAQ

<details>
<summary><strong>Why are comments missing on a clip from a chat?</strong></summary>

When you open a clip from a chat or Friends, PawlyGram looks for the same clip in the public channel. Tap the comments icon to open its discussion. This lookup may take a few seconds. To reply in the original chat, tap the name.

When PawlyGram confirms there is no channel post, it hides the comments button. Liking a clip from chat saves it to **Liked** on this device and sends a ❤️ reaction to the chat message. If PawlyGram verifies a matching [channel post](https://t.me/pawlygramvideos), it reacts there too. People in the chat may see your reaction. The count shown below the heart comes from TikTok.

</details>

<details>
<summary><strong>What if a clip or feed won’t load?</strong></summary>

Tap the current tab again. Individual posts can be private, deleted or restricted in your region. If an update is required, check the [latest release](https://github.com/larrymandes/PawlyGram-iOS/releases/latest).

If the issue persists, check **Clips Settings → Clips log**. Choose **Clips Settings → Reports and feedback** to [message the project bot](https://t.me/pawlygrambot?start=feedback). Include the build number, iOS version, device model and steps to reproduce. The app does not send logs automatically.

The project owner receives the report. The bot stores your message and Telegram ID for 30 days so you can get a reply. Never include personal chats, passwords or login codes. For public discussions, use [GitHub Issues](https://github.com/larrymandes/PawlyGram-iOS/issues/new).

</details>

<a id="development"></a>
## Build and contribute

```sh
git clone --recurse-submodules https://github.com/larrymandes/PawlyGram-iOS.git
cd PawlyGram-iOS
```

Local builds require macOS, Xcode and [your own Telegram API ID](https://core.telegram.org/api/obtaining_api_id). Check [versions.json](versions.json) for toolchain versions. Follow the [upstream iOS guide](README.upstream.md) starting at **Setup Xcode** to configure your project. Keep credentials and signing profiles out of Git.

The [GitHub Actions workflow](.github/workflows/build.yml) checks the Clips sources, builds an arm64 IPA with Bazel and publishes the file with a checksum and build attestation. On a Mac with Xcode selected, run the catalog, ranking and media checks separately with the following command.

```sh
bash build-system/Make/CheckPawlyGramClips.sh
```

<details>
<summary><strong>Source map</strong></summary>

| Area | Source |
| --- | --- |
| Chat links and navigation | [OpenUrl](submodules/TelegramUI/Sources/OpenUrl.swift) · [ClipsSession](submodules/TelegramUI/Sources/PawlyGramClipsSession.swift) |
| Catalog and recommendations | [Documents](submodules/TelegramUI/Sources/PawlyGramClipsDocuments.swift) · [Index](submodules/TelegramUI/Sources/PawlyGramClipsIndex.swift) · [Ranking](submodules/TelegramUI/Sources/PawlyGramClipsRank.swift) · [Topics](submodules/TelegramUI/Sources/PawlyGramClipsRules.swift) |
| Playback and saving | [Feed](submodules/TelegramUI/Sources/PawlyGramClipsFeed.swift) · [Player](submodules/TelegramUI/Sources/PawlyGramClipsPlayer.swift) · [Photos](submodules/TelegramUI/Sources/PawlyGramClipsGallery.swift) |
| Interface | [Clips](submodules/TelegramUI/Sources/PawlyGramClipsController.swift) · [Comments](submodules/TelegramUI/Sources/PawlyGramClipsComments.swift) · [Settings](submodules/SettingsUI/Sources/PawlyGramClipsSettings.swift) |
| Preferences | [Statistics](submodules/TelegramUI/Sources/PawlyGramClipsStatistics.swift) · [Import and export](submodules/TelegramUI/Sources/PawlyGramClipsImport.swift) |

</details>

Open a pull request against `main` and explain what changed and how you tested it. For interface changes, include a screenshot or short recording using sample data.

<a id="license"></a>
## License

PawlyGram is based on [TelegramMessenger/Telegram-iOS](https://github.com/TelegramMessenger/Telegram-iOS). The source is licensed under the [GNU GPL version 2 or later](https://telegram.org/apps) ([license text](LICENSE)). Third-party libraries retain their own licenses.

PawlyGram is an independent project. Telegram and TikTok do not publish or support this client. Developers should review the [Telegram API terms](https://core.telegram.org/api/terms).

### TikTok and content rights

The TikTok name and logo belong to their respective owners. Creators and other rights holders retain the rights to videos, music, photos and other content. The PawlyGram source code license does not cover that content. See [TikTok’s intellectual property policy](https://t.tiktok.com/legal/page/global/copyright-policy/en).

The client requests public TikTok pages and media. Terms of access vary by region. For example, [TikTok’s US terms](https://t.tiktok.com/legal/page/us/terms-of-service/en) require written approval for automated data extraction. A public link alone does not grant that approval.

To flag a link in the feed that infringes your rights, [send the link to the project owner](https://t.me/pawlygrambot?start=feedback). To request removal of the original post, follow TikTok’s reporting process.
