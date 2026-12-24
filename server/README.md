# Dedicated server

Chat rooms, a list of games and a relay for each game, for Internet in the multiplayer menu. The server does not simulate the games, one of the players hosts each of them. It does not need the data of the original game.

Build (creates `sacserver` in the main folder): `dub build --root=server`

Run: `./sacserver --name="My server"` (port 9117, TCP; `--help` shows the options). Accounts, rooms, bans and the key of the server are saved in the folder `server-data` (one folder per player in `players`): keep a copy, and keep `server-key` secret. Only change the files while the server is not running.

Players: `--server=address` (or `address:port`) in their settings enables Internet in the multiplayer menu.

- Everything is encrypted. The key in the file `player-key` is the account of a player, there are no passwords and no personal data. Whoever loses the file needs an operator to get the nickname back (`/account recover`).
- Players remember the key of the server (`server-keys`) and refuse to connect if it has changed.
- The owner types commands in the console of the server, `help` lists them. `role add NICKNAME operator` allows a player to use them in the chat, the role `moderator` allows to kick, mute and ban. Other roles open private rooms (`room roles ROOM ROLE`).
- `/w PLAYER TEXT` reaches every player who is connected to the server, also in other rooms, lobbies and games (and can be used there).
- Recordings: if the host chooses "Save replay" (game settings, or `/savereplay` in the lobby) and no player declines (`--no-server-replays` in the settings, or `/allowreplay off` in the lobby), the server saves the recording of the game. The players of the game get it with `/replays` and `/replay NUMBER` in the chat (once the game is over), the host can allow it to everyone with `/publish NUMBER`. They are never removed automatically: each one is a folder `server-data/replays/YEAR-MONTH/NUMBER` (at most 64 MB, usually much less), which can be moved or removed while the server is not running. `--replays=false` disables them.
- In a game, the players have the nicknames of their accounts: the server tells them to the host. Only the player who has the disconnected account can take the place of a disconnected player.
- The Discord bot (see `bot/README.md`) needs the role `bridge`. If it connects a room with a Discord channel, the players in this room are told about it. Moderators can mute someone from Discord with `/mute "NAME (Discord)"`.
- `/report PLAYER REASON` tells the moderators about someone (also in a lobby or a game, and for people on Discord). `/reports` lists the open reports, `/reports NUMBER` shows one of them, `/closereport NUMBER [RESULT]` closes it, and the player who has reported it is told the result. Only operators see reports about moderators. The chat is not saved, but a report contains the last messages of the room (at most 20, from the last hour) if the reported player has written one of them, and what this player has whispered to the one who reports. Reports are saved in `server-data/reports` until 90 days after they were closed (`--report-days`).
- `/account erase PLAYER` deletes an account and removes the nickname from the recordings (what was written in the chat of a game stays, bans too). This cannot be undone. `/account remove PLAYER` only deletes the account.
- The log is saved in `server-data/log`, one file for each day, for 30 days (`--log-days`).
- For a public server: `server/PRIVACY.md` is a draft of a privacy note and rules. `--privacy=ADDRESS` and `--contact=TEXT` are shown to the players: once when they connect for the first time, and with `/privacy`.
- The addresses of the players are not saved and not shown to anyone.
