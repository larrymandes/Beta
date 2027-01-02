# PawlyGram privacy policy

1 January 2027 · [Русский](PRIVACY.md)

This page covers the iOS public beta, [pawlygram.lol](https://pawlygram.lol/) and [@pawlygrambot](https://t.me/pawlygrambot). The project owner, [@fucklarin](https://t.me/fucklarin), runs PawlyGram and handles privacy requests. The Android and Windows apps are in development.

**Other people can read comments you post under a clip.** Recommendations are calculated on your device. Comments and reactions go through Telegram. The project also stores feedback in the bot’s working database.

## How does Clips access work?

Clips is optional. Telegram chats and calls work without accepting the Clips rules. The app does not preload the feed or request chat covers directly from TikTok before access is confirmed.

Open [@pawlygrambot](https://t.me/pawlygrambot?start=rules) in a private chat to review the rules and privacy notice. Only pressing the acceptance button records your Telegram ID, acceptance time and rules version. The project uses this record to check access and count participants. The bot shows the owner aggregate totals and the number of current participants who accepted in the past seven days. The catalog does not list participants.

The app looks for the receipt in the latest 12 messages of your private chat with this bot and checks the status through its button. It stores the receipt message ID and time of the last successful check locally per account and rules version. Checks are valid for up to 24 hours. If you delete the receipt, open /rules again.

The bot keeps the record until you withdraw or the service closes. Send /withdraw and confirm to remove your record. A cached confirmation lasts until the next check. This leaves Telegram messages, published comments and separate backups intact.

## Who can see my comments and likes?

Links, spam, harassment, threats and sharing other people’s private data are prohibited. Moderators may remove messages and restrict posting. Clips shows Group Help notices only to the account addressed in the notice. Telegram group members may still see the original messages. The PawlyGram name and badge on these notices are local. Group Help is credited below the notice. Tapping the name opens the project bot.


A comment on a channel clip is a message in a Telegram discussion group. In a public discussion, anyone with access to the post can see the text, voice message or sticker, time, replies and the sender’s visible profile information. This includes replies within a thread. Other people may save a copy. Hiding a comment or its author in your settings only changes your own view.

A heart saves a clip to Liked. When reactions to shared messages are enabled, a like may also add a reaction to the original message and the matching channel post. Who can see the reaction and your identity depends on the chat type and Telegram’s rules. You can turn off reactions to shared messages in Clips Settings. Existing reactions remain.

Friend and Contact labels are specific to your account. Other viewers may see different labels. **Supporter badges work differently.** The badge uses a numeric Telegram ID listed in a public catalog. Devices may keep copies. Contact the owner to have your ID removed from future releases of the catalog. In comments, a supporter’s name may be followed by their Telegram Premium icon, emoji status or displayed gift. Their avatar opens only stories Telegram makes available to you. Viewing a story follows Telegram’s normal rules.

## What stays on my device?

- The client keeps watch history, interests, local likes, preferences, hidden creators and chat exclusions separately for each account to personalize the feed and resume viewing. It can store a link, chat ID and message ID to take you back to a post.
- Friends searches your accessible chats for links through Telegram and uses message text for captions. This feature does not forward the conversation to the feedback bot. Viewing clips in Friends does not train your For You feed.
- Importing interests from public reposts is optional. Exported files can reveal your interests. Review diagnostic logs and files before sharing them.
- Local data stays until you clear it, the app replaces the relevant records or you remove app data. Resetting watched clips keeps your preferences. Resetting settings keeps history, interests and likes. Items saved to Photos or Files must be removed separately.

## Which services receive requests?

The client uses Telegram to sign in, access chats, find clips, read the catalog and handle reactions and comments. See [Telegram’s privacy policy](https://telegram.org/privacy) for cloud data.

PawlyGram first checks memory and asks Telegram for a thumbnail. It keeps compressed copies in memory while the chat is open. Telegram also has its own media cache.

By default, if the thumbnail is missing or slow to load, PawlyGram may contact TikTok directly for a visible link in a regular chat or up to two clip links in the six messages just above the screen. This includes incoming messages. TikTok can see your IP address and the clip link before you tap. The request excludes the message text and chat ID. This feature skips secret chats and messages with spoilers.

To use only the cache and Telegram for chat previews, go to Clips Settings → Feed and reactions and turn off TikTok previews in chats. Each account has its own setting.

Your device contacts TikTok and its media servers to load links, previews, videos, sounds, photos and public reposts. Preloading can start before you tap a clip. Servers receive requests including your network address and the requested resource. See TikTok’s privacy policy for your region.

## What does the bot receive?

When you write to the bot, Telegram provides the message and sender details. The bot submits your suggestion, report or bug description to the owner after you confirm. Please leave out passwords, sign-in codes and other people’s messages.

- **Drafts.** The bot temporarily stores your Telegram ID, topic, message and a draft token so that you can preview the text. A draft expires 30 minutes after its last save. Use `/cancel` to discard the current draft.
- **Feedback.** The owner receives your message to review and answer it. The bot keeps the ticket number, Telegram ID, topic, message, date, status and reply for 30 days from creation. Check My requests for updates.
- **Clip submissions.** When submissions are open, the bot stores the sender ID, link, timestamp and status to review links and limit repeat submissions. The link is checked with TikTok. Completed queue entries are cleared once they are over 7 days old. Pending entries can remain longer. The sender ID in the publication record is reset to zero 30 days after the record is created. The link, public clip metadata and publication status may remain in the catalog and channel.

The working database is cleaned at startup and hourly while the bot runs. These time periods apply to that database. Cleanup does not erase Telegram messages or separate database backups. Only the owner can manage feedback. The bot checks access to individual tickets in the private chat.

When you suggest reposts, the bot checks up to 50 public posts from the profile you specify. It keeps the handle, your Telegram ID, requested count and job result until the next cleanup after 7 days. The owner can browse the submitted links, edit topics and approve or reject clips. The feed does not identify who submitted them. Individual clips follow the retention periods above. When you start the bot from the report menu, Telegram sends it the clip ID. You can review the message with the link and cancel before sending it to the owner.

For You includes public TikTok clips from reposts and user submissions. Some clips are selected automatically without prior review. You may encounter controversial opinions, political topics or upsetting footage. Inclusion in the feed does not imply endorsement by PawlyGram.

Use **••• → Report clip** or send a link and a short explanation via /report in [@pawlygrambot](https://t.me/pawlygrambot). Please avoid forwarding the footage. The project owner will review the report and may remove the clip from PawlyGram recommendations. To report the original, contact TikTok.

## How does the website work?

The demo uses fictional profiles. What you type stays in tab memory until you reload. The site does not send demo messages to Telegram or the bot. Your browser saves your language choice in local storage. Clear site data to reset it.

To serve the site, the host receives request data including your IP address, requested page and browser information. The website code has no third-party advertising or analytics trackers. Links to GitHub, Telegram or TikTok take you to services governed by their own policies. GitHub issues in public repositories are visible to everyone.

## How can I correct or delete my data?

### My comments

In PawlyGram for iOS, go to Settings → Clips Settings → Comments → Delete my comments. If Clips is locked, choose My comments on the access screen. You can also send /mycomments to @pawlygrambot for instructions. This works at any time, including after withdrawing consent. Using /withdraw leaves comments in place. Deleting comments leaves your consent unchanged.

On request, the app searches Telegram for messages from the current account in the discussion group and checks which belong to PawlyGram clips. The list stays in app memory and is never sent to the bot. You see the number of matching comments and replies, including voice messages and stickers. Only after you confirm will the app request permanent deletion for everyone. Stopping prevents further requests. A pending request may still complete.

Only accessible Telegram history is searched. Messages may remain if a thread is unavailable, the author or original post cannot be verified, or Telegram rejects a request. Run the search again after an interruption. Messages sent as a channel, other people's replies, forwarded copies and screenshots may remain.

Use the message menu to delete your own comment if Telegram permits it. Otherwise, send the message link to a moderator. Uninstalling the app leaves public messages in place.

To ask what data the project holds about you, request correction or deletion, withdraw consent or raise a privacy concern, contact [@fucklarin](https://t.me/fucklarin) from the relevant account. Describe your request and include a ticket number or message link if available. Keep personal details out of public comments and GitHub issues.
