# Privacy note and rules (draft)

This is a draft for whoever runs a public server. It describes what `sacserver` and `sacbot` do with their default settings. It is not legal advice: someone who knows the law of your country should check it. Replace everything in `[brackets]`, remove what you do not use (Discord, recordings), delete this part, publish the text, and start the server with `--privacy=ADDRESS --contact="NAME, EMAIL"`.

Before the server is public:
- Decide who is responsible. The note needs a name and a way to reach this person, players must also be able to report something without an account.
- Check the contract with the company that hosts the server (in the EU: data processing agreement) and what it saves itself, e.g. addresses.
- If you change `--report-days` or `--log-days`, or delete old recordings after some time, change the text too. A system service or `sacserver > file` can save the log a second time: set the same time there.
- Make the Discord channel for the reports private.
- Backups of `server-data` contain the same data. Do not keep them longer than the text says.

---

# Privacy note of [name of the server]

Responsible: [name, address], contact: [email]. The server is in [country], hosted by [company]. Last change: [date].

## What is saved

| What | Why | How long |
|---|---|---|
| Account: public key, nickname, roles, time of the first and the last visit | so that you keep your nickname | until you ask us to delete it |
| The id of your Discord account, only if you link it (`/link`). Only the operators can see it | so that you get your account back if you lose your key | until you use `/unlink` or your account is deleted |
| Mutes, and bans with their reason | so that they work | a ban until it is lifted (also if the account is deleted), a mute until the account is deleted |
| Recordings of games: what the players did, the movements of their camera and mouse in the game (only of players who turn it on with `--share-view` in the settings), when the commands of the others arrived at them (only of players who turn it on with `--share-lag`), their nicknames and public keys (so that they get their own places if the game is continued), and the chat in the game. Only if the host wants one and no player declines. The players of the game can get it, everyone if the host allows it | to watch the game again | until deleted by us. If you delete your account, your nickname and your key are removed from them |
| Reports: who reports whom, the reason, the last messages of the room (at most 20, from the last hour) if the reported player has written one of them, and what this player has whispered to the one who reports | so that moderators can decide | 90 days after the report was closed |
| Log: nicknames, keys of new accounts, when players come and go, games, commands of moderators | to find errors and abuse | 30 days |

There are no passwords and no email addresses. Your internet address is needed for the connection. The server does not save it and does not show it to other players, it only remembers it while you are connected, and the address of a banned player for up to 24 hours. [The company that hosts the server may save addresses: link to its privacy note.]

The chat and whispers are not saved unless somebody reports a player. They are encrypted between you and the server, but not from one player to another.

Players who host a game or have been in it can save a recording on their own computer. We cannot delete these.

## Discord

- The server is connected with our Discord server: [link]. It shows the games and who is online, with nicknames.
- What you write in the room [name] is also posted there. Players are told so when they enter this room. Other rooms, whispers and the chat in games are not posted.
- What you write in the channel [name] on Discord is shown to the players in this room, with your name. If you are muted or reported there, your Discord name and id are saved with it.
- Reports are posted in a channel that only the moderators can read, and deleted there when they are deleted on the server.
- If you use the commands `/link` and `/recover` on Discord, our bot gets your Discord name and id. Only you see its answers.
- Discord is a company in the USA with its own privacy note: https://discord.com/privacy

## Legal basis and your rights

For players in the EU: we use the data to provide the server that you want to use (Art. 6(1)(b) GDPR), and for security, moderation and recordings because we have a legitimate interest in a server that works and is fair (Art. 6(1)(f) GDPR). Nobody decides about you automatically.

You can ask us what we have saved about you and get a copy, have it corrected or deleted, have its use restricted, and object to it. Write to [contact]. Tell us your nickname and your key (`/key` in the chat), so that we know that it is your account. You can also complain to a data protection authority, for example [authority of the country].

You do not have to give us any data, but the server cannot be used without a key and a nickname. You can decline recordings: `/allowreplay off` in the lobby, or `--no-server-replays` in the settings.

# Rules

- No insults, threats, harassment, or anything that is illegal, also not in nicknames and names of games.
- No cheating, no spam, do not pretend to be someone else.
- [more rules]

If someone breaks them, tell the moderators: `/report PLAYER REASON` in the chat, also in a lobby or a game. Only the moderators can read it, and you are told when it was closed. A report about a moderator is only shown to the operators. You can also write to [contact], also without an account. Please say who wrote what, when, and why it breaks the rules or the law.

Moderators can mute, kick or ban a player and give the reason. If you think that a decision is wrong, write to [contact]: someone else will look at it if possible.
