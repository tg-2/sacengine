sacengine
=========
Engine reimplementation for the game [Sacrifice](https://en.wikipedia.org/wiki/Sacrifice_(video_game)) from Shiny Entertainment.

Discord server: https://discord.gg/CTkCPnZ (#sacengine-dev channel)  
Trello board: https://trello.com/b/ZcrTsa4O/sacengine

Any help is welcome!

Building
-----------

Building sacengine from scratch:
Set up some D compiler, ideally LDC, version 1.41.0 is known to work:
https://github.com/ldc-developers/ldc/releases/tag/v1.41.0

```bash
$ git clone --recursive https://github.com/tg-2/sacengine
$ cd sacengine
$ dub build -b release-debug
```

If you simply extract the binary release, there are some build scripts for linux already in the repository, on Windows the following command might work:

```
ldc2-1.41.0-windows-x64\bin\dub.exe build -b release-debug --compiler=./ldc2-1.41.0-windows-x64/bin/ldc2.exe
```

To run the engine, symlink your maps and data folder into the sacengine directory, check settings.txt for additional options. (Alternatively, put the executable in the Sacrifice directory.)

On Windows, you may need the following additional DLLs:
* https://openal.org/downloads/
* https://mpg123.org/download/win64/1.29.2/
* https://www.libsdl.org/download-2.0.php
* https://github.com/ubawurinna/freetype-windows-binaries

Replays
-----------

`--record-folder=FOLDER` saves a recording of every game, `--play=FILE.rcp` shows it (a recording can also be opened with the program). Keys in replays, in addition to the ones of observers (1-0: watch a player, K/L: show/hide the mouse):

| Key | |
|---|---|
| Space | pause, continue |
| R | play backwards, forwards again (also the sounds and the music) |
| [ and ] | slower, faster (1/4 to 8 times); Backspace: normal speed |
| , and . | previous and next frame |
| Page Up, Page Down | 10 seconds back or forward, with Shift one minute |
| Home, End | start and end |
| H | hide or show the bar with the position (always hidden with `--no-replay-bar`) |

The buttons and the position on the bar can also be used with the mouse. Going back is fast, going forward to a part that was not shown yet has to simulate the game up to there.

`--replay-lag` shows the game as the player who is watched saw it, with the network lag: the commands of the others take effect only when they arrived at this player. This is recorded for players with `--share-lag`, and not shown while playing backwards.

Web browsers
-----------

`build-web.sh` builds the engine for web browsers (WebAssembly and WebGL 2) into `build-web/`. This needs LDC 1.43.0 or newer, as earlier versions do not support WASI:
* https://github.com/ldc-developers/ldc/releases/tag/v1.43.0 with `ldc2-1.43.0-addon-wasi.tar.xz` unpacked into the same directory
* the [WASI SDK](https://github.com/WebAssembly/wasi-sdk) (35 is known to work) and the sources of [FreeType](https://github.com/freetype/freetype) (2.13.3 is known to work)
* DerelictUtil, DerelictFT, DerelictAL and audio-formats (in `~/.dub/packages`, or in a directory given with `DEPS`)

```bash
$ LDC=ldc2-1.43.0-linux-x86_64/bin/ldc2 WASI_SDK_PATH=wasi-sdk-35.0-x86_64-linux FREETYPE=freetype-VER-2-13-3 bash build-web.sh
$ python3 build-web/serve.py
```

Use absolute paths. The compiler needs about 25 GB of memory (including swap) for the optimized build. `build-web/` consists of static files, so it can be put on any web server. Players choose the folder of their own copy of Sacrifice, its files are read on their computer and not uploaded.

Browsers can only host games with ZeroTier (see below). They can join a game through a WebSocket proxy on the side of the host, for example `websockify 9117 localhost:9116` and `--join=host` with `?socket=ws://host:9117/` in the address of the page. A page from an `https` address can only use `wss`. `?debug` shows the frame rate and memory, `?debug=gl` checks for errors after every OpenGL call (slow).

ZeroTier (`--zerotier-network`) also works in browsers: they join and host games and see the list of games on the LAN screen, together with players of the other versions. This needs the sources of [libzt](https://github.com/zerotier/libzt) when the engine is built (`git submodule update --init ext/ZeroTierOne ext/lwip` is enough, `LIBZT=` its directory); without them, the build has no ZeroTier. As browsers cannot send UDP, a relay has to pass the packets on, which are encrypted between the players: a dedicated server that runs with `--zerotier-relay` (see `server/README.md`). Options of the player:

```
--zerotier-network=0123456789abcdef
--zerotier-relay=https://example.com
```

The address can also be `host` or `host:port` (port 9117 by default). A page from an `https` address needs a relay with `https`. Another way is `websockify 9118 HOST:443` with the TCP relay of ZeroTier ([pylon reflect](https://github.com/zerotier/pylon)) and `--zerotier-relay=HOST:9118`. The identity is saved in the browser, in the folder `zerotier-identity`. Each browser is a new member of the network, a private network has to authorize it. Do not use the same identity in two tabs or on two computers at once.
