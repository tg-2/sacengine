# Discord bot

Announces the games of a dedicated server (see `server/README.md`) in a Discord channel: one message for each game with its host, map and players. The message changes with the game and is deleted when the game is gone. Games with a password are marked, running games stay in the channel as they can still be joined.

Optional: a message with the players who are online, a channel that is connected with a chat room of the server in both directions, a private channel for the moderators with what players report, and commands that link accounts of the server with Discord, so that players who have lost their key get their account back.

Build (creates `sacbot` in the main folder): `dub build --root=bot`. It needs libcurl when it runs (Linux: package `libcurl4`, Windows: `libcurl.dll` next to the program).

Setup on Discord:
1. Create an application at https://discord.com/developers/applications and copy its token (page "Bot"). Whoever has the token can write as the bot: keep it secret, save it as the only line of the file `bot-data/token`.
2. Page "OAuth2", URL generator: scope `bot`, permissions "View Channels", "Send Messages" and "Embed Links". Open the URL to add the bot to the Discord server. If the channel is private or read-only, give the bot these permissions there.
3. Optional: create a role for players who want to be told about new games, and allow everyone to mention it (setting of the role), or give the bot the permission "Mention Everyone". Players can choose the role themselves e.g. with "Channels & Roles".
4. For the chat: enable "Message Content Intent" (developer portal, page "Bot"), and give the bot the permission "Read Message History" in the channel.
5. Enable the developer mode of Discord (settings, "Advanced"), then right-click the channel and the role to copy their ids.

Run: `./sacbot --server=address --channel=ID --role=ID --online-channel=ID --chat-channel=ID --report-channel=ID --link-accounts` (`--help` shows the options). Use a different channel for each of them, so that the chat does not push the other messages away. The last four need the role `bridge` on the server, type this in its console: `role add DiscordBot bridge` (the nickname of the bot).

- The bot is a normal player on the server with its own key (`bot-data/player-key`) and can run anywhere.
- A new game is announced after 15 seconds, so that the host has time to choose a map.
- The role is only mentioned for lobbies with free places and without a password, and at most once in 30 minutes (`--ping-interval`).
- When the bot is stopped, or has no connection to the server for a minute, it deletes its messages.
- The nicknames of the players in a game are shown to everyone who can read the channel.
- Players online: one message, which is edited. It shows nicknames and games, not the rooms.
- Chat: only the room of the bot is connected (the first one, or `--room=NAME`). Whispers, other rooms and the chat in games are never sent to Discord. Players are told that the room is connected when they enter it.
- People on Discord appear on the server as `NAME (Discord)`, no player can have such a nickname. Pictures and files are shown as `[file]`. Moderators of the server can use `/mute "NAME (Discord)" [MINUTES]`, everything else has to be done on Discord. What is deleted on Discord stays on the server.
- Reports (`/report` on the server): one message for each report, with the messages that were saved with it. It changes when the report is closed and is deleted when the server deletes the report. They stay when the bot is stopped. Only moderators should be able to read this channel, and the bot needs its permissions there. If you choose another channel, delete the old messages yourself. Reports about moderators are shown without the text, only operators can read them on the server.
- `--link-accounts`: the commands `/link CODE` and `/recover CODE` on the Discord server of `--channel`, only who uses them sees the answers. The codes come from the game server (see `server/README.md`). They need no additional permission, and no "Message Content Intent". If you stop using this option, the commands stay visible until the bot is removed from the Discord server.
- What is written on Discord while the bot has no connection to the server for more than 30 seconds is not sent.
