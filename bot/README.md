# Discord bot

Announces the games of a dedicated server (see `server/README.md`) in a Discord channel: one message for each game with its host, map and players. The message changes with the game and is deleted when the game is gone. Games with a password are marked, running games stay in the channel as they can still be joined.

Build (creates `sacbot` in the main folder): `dub build --root=bot`. It needs libcurl when it runs (Linux: package `libcurl4`, Windows: `libcurl.dll` next to the program).

Setup on Discord:
1. Create an application at https://discord.com/developers/applications and copy its token (page "Bot"). Whoever has the token can write as the bot: keep it secret, save it as the only line of the file `bot-data/token`.
2. Page "OAuth2", URL generator: scope `bot`, permissions "View Channels", "Send Messages" and "Embed Links". Open the URL to add the bot to the Discord server. If the channel is private or read-only, give the bot these permissions there.
3. Optional: create a role for players who want to be told about new games, and allow everyone to mention it (setting of the role), or give the bot the permission "Mention Everyone". Players can choose the role themselves e.g. with "Channels & Roles".
4. Enable the developer mode of Discord (settings, "Advanced"), then right-click the channel and the role to copy their ids.

Run: `./sacbot --server=address --channel=ID --role=ID` (`--help` shows the options)

- The bot is a normal player on the server with its own key (`bot-data/player-key`), it needs no rights there and can run anywhere.
- A new game is announced after 15 seconds, so that the host has time to choose a map.
- The role is only mentioned for lobbies with free places and without a password, and at most once in 30 minutes (`--ping-interval`).
- When the bot is stopped, or has no connection to the server for a minute, it deletes its messages.
- The nicknames of the players in a game are shown to everyone who can read the channel.
- The bot appears as offline on Discord, because it does not read anything there.
