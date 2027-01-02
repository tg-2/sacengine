// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

import ntts: God;
import hotkeys_: Hotkeys;
import util: CodePage;
import bots.shiny: SideType;

enum GameMode{
	scenario,
	skirmish,
	slaughter,
	domination,
	soulHarvest,
}

enum God randomGod=cast(God)-1; // god option value: pick a random god

// how forms drawn pixel-perfectly at their native size are scaled to the screen (--form-filter=sharp|nearest|linear)
enum FormFilterMode{
	sharpBilinear, // nearest inside the pixels, linear at their edges (crisp and even at any scale)
	nearest,
	linear,
}

// texture filtering of the world (Options, graphics: Texture Filtering Mode, --texture-filter=point|bilinear|trilinear)
enum TextureFilterMode{
	point,
	bilinear,
	trilinear,
}

struct Options{
	// graphics options
	int width=1280, height=720;
	bool detectResolution=false;
	immutable(int[2])[] resolutionOptions=[[640,480],[1280,720],[1920,1080]]; // the choices in Graphics Options, also the current resolution (--resolution-options=[640x480,1280x720,1920x1080])
	bool resizableWindow=false;
	bool enableFullscreen=false;
	bool captureMouse=false;
	bool focusOnStart=false;
	bool muteWhenInactive=false; // no sound while the window does not have the focus (always so in the original)
	float scale=1.0f;
	bool scaleToFit=true;
	bool centerViewport=true;
	float aspectDistortion=1.2f;
	float sunFactor=1.0f;
	float ambientFactor=1.0f;
	int shadowMapResolution=1024;
	bool enableWidgets=true;
	bool fadeWidgets=false; // widgets fade out with the distance as in the original (--fade-widgets)
	bool enableMapBottom=true;
	bool enableBloodStains=true; // blood on the ground (--no-blood-stains)
	bool enableScars=true; // scorch marks, cracks, ... of spells on the ground (--no-scars)
	bool enableFog=false;
	bool enableWeather=true; // rain, snow, ... and their effect on the sky and the fog (--no-weather)
	TextureFilterMode textureFilter=TextureFilterMode.trilinear;
	float gamma=1.3f; // gamma correction as the original's option (1.0 to 2.0; 1.3, its default, leaves the image as it is)
	bool reduceFlashing=false; // the image only gets brighter slowly (--reduce-flashing, for photosensitive players)
	bool enableSSAO=false;
	bool enableNttLighting=false;
	bool enableGlow=true;
	bool enableLights=true; // dynamic entity and effect lighting (--no-lights disables)
	bool enableHdr=false; // previous HDR environment and terrain lighting (--hdr)
	float glowBrightness=0.5;
	bool enableAntialiasing=true;
	int cursorSize=-1;
	bool freetypeFonts=true;
	bool pixelPerfectForms=true; // forms drawn at their native size into a texture, then scaled (--no-pixel-perfect-forms)
	FormFilterMode formFilter=FormFilterMode.linear;
	bool printFps=false;
	// Client-only cosmetic; never included in network or simulation settings.
	bool localChristmas=false;
	// audio options
	float volume=1.0f;
	float musicVolume=1.0f;
	bool enableMusic=true; // (--no-music: no music, as Disable Music in the original's options)
	string audioDevice=""; // OpenAL output device (--audio-device=name; empty: the default one)
	bool lobbyMusic=true; // music of the original's menus in the lobby (--no-lobby-music)
	bool lobbyTunnel=false; // the moving tunnel of the original's menus behind the lobby (--lobby-tunnel; the original's lobby has a black background)
	float soundVolume=1.0f;
	CodePage codePage=CodePage.automatic; // of the texts and fonts of the game (--code-page=auto|1250|1251|1252; auto: detected from the texts)
	string textFolder="local"; // language of the texts that are shown, e.g. "german" or the name of its folder (see nttData.languageWads), "local": the default one (--text-folder)
	string voiceFolder=""; // language of the voices, e.g. "Lokal" (Polish); empty: the one of textFolder if it has any (--voice-folder)
	bool advisorHelpSpeech=true;
	bool objectivesOverlay=false; // the shown mission objectives at the top left (--objectives-overlay; otherwise only in the game menu, as in the original)
	bool showFrame=false; // the number of the current frame of the game at the top left (--show-frame)
	bool lockCampaignRewards=true; // Mithras, Marduk and own spellbooks can only be chosen in the menu after the campaign was won, as in the original (--no-lock-campaign-rewards: always)
	bool customCampaignWarlords=false; // custom campaigns: the Warlord bot plays the enemy wizards (see campaignoptions.d and campaign.CampaignRules)
	bool customCampaignLobby=false; // custom campaigns: a lobby opens before every mission
	bool customCampaignMultiplayer=false; // custom campaigns: this lobby is opened from the multiplayer menu, other players can join it and play the other wizards of the map
	// input options
	string hotkeyFilename="";
	Hotkeys hotkeys;
	int doubleClickSpeed=20;
	bool xmenu=true;
	int xmenuTime=15;
	float xmenuHiddenScale=0.4f;
	// int keyRepeatStarDelay=50; // TODO?
	// int keyRepeatDelay=10;
	// float mouseSpeed=1.0f; // TODO?
	float cameraMouseSensitivity=1.0f;
	float mouseWheelSensitivity=1.0f;
	bool windowScrollX=true;
	bool windowScrollY=true;
	float windowScrollXFactor=1.0f;
	float windowScrollYFactor=1.0f;
	// bool mouseWheelZoom=true; // TODO
	bool debugHotkeys=false;
	bool persistCommandHistory=false; // the commands that are entered in chat boxes are appended to a file and available again after a restart (--persist-command-history, see commandhistory.d)
	// player-specific settings
	God god;
	Settings settings;
	bool randomGods=false;
	bool randomSpellbook=false;
	bool randomWizard=false; // (--random-wizard: also without --wizard, but this way the menu does not ask for the wizard, and each game gets another one)
	// global settings
	bool noMap=false;
	string[] mapList; // (--map-list: the maps that the host can choose in the lobby, otherwise those in the folder maps)
	int[] teamSizes; // (--2v2, --ffa, --5ffa etc., see parseTeamSizes in lobby.d)
	bool mirrorMatch=false;
	bool shuffleSides=false;
	bool shuffleTeams=false;
	bool shuffleAltars=false;
	bool shuffleSlots=false;
	bool randomWizards=false;
	bool randomSpellbooks=false;
	// host game setup
	int[] sides;
	God[] gods;
	int[] botSlots;
	int[] botTeams;
	God[] botGods;
	string[] botNames;
	SideType[] botTypes;
	float damageFactor=1.0f;
	float[] damageFactors;
	float botDamageFactor=1.0f;
	float[] botDamageFactors;
	// global game mode settings:
	GameMode gameMode=GameMode.skirmish;
	int gameModeParam;
	bool scenarioLobby=false; // (set by the main menu, "Open Lobby" on the scenario screen) the map gives the slots of the lobby, see campaign.scenarioSlots
	int replicateCreatures=1;
	int protectManafounts=0;
	bool terrainSineWave=false;
	bool fogOfWar=true;
	bool fogOfWar3d=false;
	bool alliedVision=true;
	bool alliedBeamVision=true;
	bool collectAlliedSouls=false;
	bool friendlyFire=true;
	bool alwaysGib=false;
	float friendlyDamageFactor=0.5f; // (damage dealt to allies)
	float gibChance=0.0f; // (killed creatures may be gibbed at random, as in the original: 0.02·gibChance² at most)
	bool mapWizards=false;
	bool mapCreatures=true;
	bool mapSouls=true;
	bool revealBlueSouls=true;
	bool dimUnexplored=false;
	bool randomCreatureScale=false;
	bool enableDropSoul=true;
	bool targetDroppedSouls=false;
	bool charmNeutralCreatures=false;
	bool enableParticles=true;
	bool greenAllySouls=false;
	bool fasterStandupTimes=true;
	bool fasterCastingTimes=true;
	bool blindOnShield=true; // Oil blinds shielded creatures (--no-blind-on-shield: shielded oiled creatures keep sight and orders; host setting)
	bool terrainScars=true; // scars on the terrain in the game state (--no-terrain-scars disables them for everyone)
	int maxScarTextures=256; // number of scarred terrain cells shown (client option; original: 'mscr', 32 to 256, default 256)
	bool alwaysOnMinimap=true;
	bool betaPatchBots=false;
	bool aiSides=true;
	int delayStart=0;
	bool yieldWhileLoading=true; // map and game loading return to the main loop in between (using a Fiber), so the loading screen is drawn (--no-yield-while-loading: load at once)
	float startCountdown=3.0f; // seconds added uniformly to the synchronized start delays at game start, shown with a loading bar (host setting, 0 disables)
	// zerotier
	string zerotierIdentity="zerotier-identity";
	ulong zerotierNetwork=0;
	string zerotierRelay=""; // browser only: WebSocket address of a relay for ZeroTier packets (sacserver --zerotier-relay)
	// multiplayer
	bool host=false;
	int numSlots=1;
	bool autoStart=false; // host: start once all slots are occupied (otherwise with the Start button in the lobby)
	bool lobby=false; // local game: set up the game in the lobby (otherwise it starts right away)
	string joinIP="";
	string server=""; // dedicated server for Internet in the multiplayer menu: address or address:port (in the ZeroTier network, if there is one)
	string playerKey="player-key"; // file with the key of the player, which is its account on dedicated servers (created if it does not exist)
	bool saveReplay=false; // host of a game on a dedicated server: the server saves a recording, if all players agree (serverReplays)
	string replayFolder="replays"; // for recordings from dedicated servers
	string serverKeys="server-keys"; // file with the known keys of dedicated servers (a server must have the same key as at the first connection)
	bool testLag=false;
	bool testRenderDelay=false;
	bool advertiseGame=true;
	bool shareView=false; // send the movements of the camera and the mouse of this player to the others, for observers and recordings (see playerview.d)
	bool shareLag=false; // send when the commands of the others arrived at this player to the others, for recordings (see lagreplay.d and replayLag)
	bool relay=false; // run as the relay of network games (--relay, see relay.d): the players connect to it, the first one hosts the game
	bool dumpTraffic=false;
	bool dumpNetworkStatus=false;
	bool dumpNetworkSettings=false;
	bool checkDesynch=true;
	bool stutterOnDesynch=false; // resynchronize all players (the game stops for everyone), instead of only the one who desynchronized
	bool kickOnDesynch=false;
	bool kickObserversOnDesynch=true;
	bool logDesynch=true;
	bool nudgeTimers=true;
	bool dropOnTimeout=true;
	bool resetOnRejoin=true;
	bool synchronizeObserverChat=true;
	bool synchronizeLevel=true;
	bool synchronizeSouls=true;
	bool synchronizeLevelBounds=true;
	bool synchronizeXpRate=true;
	bool useMapSettings=false;
	// recording and playback
	string recordingFilename="";
	string campaignWizard=""; // saved wizard (.wiz) whose campaign is continued at the start
	string[] testCampaign; // gods to choose in the ethereal realm: every campaign mission is won by itself
	bool recordGames=false; // every game is recorded in recordingFolder (also a checkbox of the list of the replays)
	string recordingFolder="replays"; // folder[:tag], --record-folder= also sets recordGames
	bool compressRecording=true;
	int logCore=0;
	string playbackFilename="";
	bool replayBar=true; // position, speed and buttons of a replay on the screen (H hides and shows them, see replaycontrol.d)
	bool replayLag=false; // replays show the game as the player who is watched saw it, with the commands of the others arriving late (see lagreplay.d)
	string continueFilename="";
	bool anySlot=false; // lobby of a continued game: everyone may take any slot, not only the one of this player in the recording (--any-slot)
	int continueFrame=int.min;
	bool slotGiven=false; // --slot: a continued local game does not look for the slot by the name of the player
	bool quickContinue=true;
	// settings file
	string settingsFile="settings.txt"; // (--settings-file: its settings come before those of the command line)
	string[] baseSettingsFiles; // (settings files that chain to settingsFile with --settings-file=, read before it)
	bool persistSettings=false; // the Options screens save the changed settings to the settings file (--persist-settings)
	// asset export
	int exportFrame=0;
	string exportFolder="sacengine-exports";
	alias settings this;
	// compatibility options / testing
	bool lowmem=false;
	bool enableReadFromWads=true;
}

struct SpellSpec{
	int level;
	char[4] tag;
}
struct Settings{
	string commit;
	string map="";
	int mapHash=0;
	string name="";
	bool observer=false;
	bool observerChat=true;
	string publicKey=""; // (network games) identifies the player, see secure.identityProof: the host only keeps it if the player has the secret key
	bool serverReplays=true; // whether a dedicated server may save the recordings of games in which this player plays
	bool observerMinimap=false;
	int slot=-1;
	int team=-1;
	char[4] wizard="";
	immutable(SpellSpec)[] spellbook;
	immutable(SpellSpec)[] customSpellbook; // (the player's own one, which can be chosen in the lobby instead of a god; empty: none)
	int level=9;
	int souls=12;

	int minLevel=1;
	int maxLevel=9;
	float xpRate=1.0f;

	bool pauseOnDrop=true;
	SideType botOnDrop=SideType.human; // without pauseOnDrop: this bot plays for a player who has dropped until it is back (human: nobody does)
	bool refuseGreenSouls=false;
	bool randomGod=false; // god chosen at random when the game starts (network games)
}

// command line name of an option: the member name with "-" before capital letters, without "enable" (e.g. enableMusic: --music)
string optionName(string memberName){
	import std.ascii: isUpper, toLower;
	import std.algorithm: startsWith;
	auto m=memberName;
	if(m.startsWith("_")) m=m["_".length..$];
	if(m.startsWith("enable")) m=m["enable".length..$];
	if(m=="SSAO") return "ssao"; // (--ssao)
	//else if(m.startsWith("disable")) m=m["disable".length..$]; // TODO: flip setting
	string r;
	foreach(char c;m){
		if(isUpper(c)) r~="-"~toLower(c);
		else r~=c;
	}
	if(r[0]=='-') r=r[1..$];
	return r;
}

// settings that the Options screens change (saved to the settings file with --persist-settings)
enum userSettings=["soundVolume","musicVolume","enableMusic","audioDevice","advisorHelpSpeech","windowScrollX","windowScrollY","doubleClickSpeed","xmenuTime",
                    "enableAntialiasing","enableWidgets","enableBloodStains","enableScars","enableFog","maxScarTextures","gamma","textureFilter",
                    // (Engine Options)
                    "captureMouse","focusOnStart","muteWhenInactive","scaleToFit","centerViewport","freetypeFonts","pixelPerfectForms","objectivesOverlay","showFrame","xmenu",
                    "enableHdr","reduceFlashing","enableLights","enableNttLighting","enableGlow","enableSSAO","enableMapBottom","fadeWidgets","lobbyMusic","lobbyTunnel",
                    "scale","aspectDistortion","glowBrightness","cursorSize","xmenuHiddenScale","cameraMouseSensitivity","mouseWheelSensitivity",
                    "windowScrollXFactor","windowScrollYFactor","formFilter","shadowMapResolution"];
// settings of the Campaign Options and of the list of the replays (saved in the same way, but Defaults in the Options does not change them)
enum campaignSettings=["customCampaignWarlords","customCampaignLobby","customCampaignMultiplayer"];
enum replaySettings=["recordGames"];

// language (saved in the same way, Defaults in the Options does not change it)
enum languageSettings=["textFolder","voiceFolder"];

// the resolution (Graphics Options: --resolution=WIDTHxHEIGHT, and --no-detect-resolution, as --detect-resolution would override it) and
// the ones to choose from are saved in the same way, Defaults in the Options does not change them
string[] changedResolutionLines(ref const Options options,ref const Options previous){
	import std.conv: text;
	string[] result;
	if(options.width!=previous.width||options.height!=previous.height||options.detectResolution!=previous.detectResolution)
		result~=text("--resolution=",options.width,"x",options.height);
	if(options.detectResolution!=previous.detectResolution) result~=settingLine!"detectResolution"(options);
	if(options.resolutionOptions!=previous.resolutionOptions) result~=text("--resolution-options=[",resolutionsText(options.resolutionOptions),"]");
	return result;
}
// --resolution=: "1280x720" or only the height, "720" (16:9)
int[2] parseResolution(const(char)[] s){
	import std.conv: to;
	import std.algorithm: findSplit;
	import std.string: strip;
	auto t=s.findSplit("x");
	if(t[1].length) return [to!int(t[0].strip),to!int(t[2].strip)];
	return [16*to!int(s.strip)/9,to!int(s.strip)];
}
bool canBeResolutionOption(int[2] resolution){ // (menus have to stay usable; largest texture)
	enum minWidth=320, minHeight=240, maxSize=16384;
	return minWidth<=resolution[0]&&resolution[0]<=maxSize&&minHeight<=resolution[1]&&resolution[1]<=maxSize;
}
// --resolution-options=: a list of resolutions, throws an exception with the text that is not a resolution
immutable(int[2])[] parseResolutions(const(char)[] s){
	import std.algorithm: splitter, canFind;
	import std.string: strip;
	s=s.strip;
	if(s.length>=2&&s[0]=='['&&s[$-1]==']') s=s[1..$-1];
	immutable(int[2])[] result;
	foreach(part;s.splitter(',')){
		part=part.strip;
		if(!part.length) continue;
		int[2] resolution;
		try resolution=parseResolution(part);
		catch(Exception) throw new Exception(part.idup);
		if(!canBeResolutionOption(resolution)) throw new Exception(part.idup);
		if(!result.canFind(resolution)) result~=resolution;
	}
	return result;
}
// with resolution, if it is not there yet: before the first larger one
immutable(int[2])[] withResolution(immutable(int[2])[] resolutions,immutable(int[2]) resolution){
	import std.algorithm: canFind;
	if(resolutions.canFind(resolution)) return resolutions;
	foreach(i,ref other;resolutions)
		if(other[0]>resolution[0]||other[0]==resolution[0]&&other[1]>resolution[1]) return resolutions[0..i]~resolution~resolutions[i..$];
	return resolutions~resolution;
}
string resolutionsText(const(int[2])[] resolutions){
	import std.format: format;
	string result;
	foreach(i,ref r;resolutions) result~=format("%s%dx%d",i?",":"",r[0],r[1]);
	return result;
}

// the setting as in the settings file (e.g. "--music-volume=0.5", "--no-music")
string settingLine(string member)(ref const Options options){
	import std.conv: text;
	import std.traits: Unqual;
	auto value=__traits(getMember,options,member);
	static if(is(Unqual!(typeof(value))==bool)) return (value?"--":"--no-")~optionName(member);
	else static if(is(Unqual!(typeof(value))==FormFilterMode)){ // (as --form-filter= reads it)
		static immutable string[] names=[FormFilterMode.sharpBilinear: "sharp",FormFilterMode.nearest: "nearest",FormFilterMode.linear: "linear"];
		return text("--",optionName(member),"=",names[value]);
	}
	else return text("--",optionName(member),"=",value);
}
// the user settings that differ from those in previous
string[] changedUserSettingLines(ref const Options options,ref const Options previous){
	string[] result;
	static foreach(member;userSettings~campaignSettings~replaySettings~languageSettings)
		if(__traits(getMember,options,member)!=__traits(getMember,previous,member))
			result~=settingLine!member(options);
	return result~changedResolutionLines(options,previous);
}
void copyUserSettings(ref Options target,ref const Options source){
	static foreach(member;userSettings) __traits(getMember,target,member)=__traits(getMember,source,member);
}

// option names of the user settings (as settingKey)
string[] userSettingKeys(){
	string[] result;
	static foreach(member;userSettings) result~=optionName(member);
	return result;
}

// name of the option that a setting sets, if any ("--music-volume=0.5": music-volume, "--no-music" and "--music": music)
string settingKey(string setting){
	import std.algorithm: startsWith;
	import std.string: indexOf;
	if(!setting.startsWith("--")) return null;
	auto s=setting["--".length..$];
	auto equals=s.indexOf('=');
	if(equals!=-1) return s[0..equals];
	if(s.startsWith("no-")) return s["no-".length..$];
	return s;
}

// writes settings to a settings file (one per line, # starts a comment), changing as little as possible: a setting replaces the last
// line that sets the same option (also in files read with --import, where comments, indentation and line endings stay as they are),
// the other settings are added at the end of the file
void persistSettings(string filename,const(string)[] settings){
	import std.algorithm: startsWith, endsWith;
	import std.array: array, join;
	import std.file: exists, readText, write, rename;
	import std.string: indexOf, strip, stripLeft, stripRight, splitLines, KeepTerminator;
	static struct Location{ string file; size_t line; }
	string[][string] files; // (lines of each file, with their terminators)
	Location[string] last;
	string[] order;
	void scan(string file,int depth){
		if(file in files||depth>16) return;
		files[file]=exists(file)?readText(file).splitLines(KeepTerminator.yes):[];
		order~=file;
		foreach(i,line;files[file]){
			auto comment=line.indexOf('#');
			auto setting=(comment==-1?line:line[0..comment]).strip;
			if(setting.startsWith("--import=")) scan(setting["--import=".length..$],depth+1);
			else if(auto key=settingKey(setting)) last[key]=Location(file,i);
		}
	}
	scan(filename,0);
	bool[string] changed;
	foreach(setting;settings){
		auto key=settingKey(setting);
		if(auto location=key in last){
			auto line=files[location.file][location.line];
			auto content=line;
			string end="";
			foreach(terminator;["\r\n","\n","\r"]) if(content.endsWith(terminator)){ end=terminator; content=content[0..$-terminator.length]; break; }
			auto comment=content.indexOf('#');
			auto before=comment==-1?content:content[0..comment];
			auto after=comment==-1?"":content[comment..$];
			auto indentation=before[0..before.length-before.stripLeft.length];
			auto spacing=before.stripLeft[before.stripLeft.stripRight.length..$];
			auto newLine=indentation~setting~spacing~after~end;
			if(newLine==line) continue;
			files[location.file][location.line]=newLine;
			changed[location.file]=true;
		}else{
			auto lines=&files[filename];
			string end="\n";
			if(lines.length&&(*lines)[0].endsWith("\r\n")) end="\r\n";
			if(lines.length&&!(*lines)[$-1].endsWith("\n")&&!(*lines)[$-1].endsWith("\r")) (*lines)[$-1]~=end;
			*lines~=setting~end;
			last[key]=Location(filename,lines.length-1);
			changed[filename]=true;
		}
	}
	foreach(file;order){
		if(file !in changed) continue;
		auto temporary=file~".tmp";
		write(temporary,files[file].join);
		rename(temporary,file);
	}
}

// the user settings with the given option names (as settingKey), as in the settings file
string[] userSettingLines(ref const Options options,const(string)[] keys){
	import std.algorithm: canFind;
	string[] result;
	static foreach(member;userSettings)
		if(keys.canFind(optionName(member)))
			result~=settingLine!member(options);
	return result;
}

// names of the options (as settingKey) that a settings file and the files it reads with --import set
string[] settingKeys(string filename){
	import std.algorithm: startsWith;
	import std.file: exists, readText;
	import std.string: indexOf, strip, splitLines;
	string[] result;
	bool[string] done;
	void process(string file,int depth){
		if(file in done||depth>16||!exists(file)) return;
		done[file]=true;
		foreach(line;readText(file).splitLines){
			auto comment=line.indexOf('#');
			auto setting=(comment==-1?line:line[0..comment]).strip;
			if(setting.startsWith("--import=")) process(setting["--import=".length..$],depth+1);
			else if(auto key=settingKey(setting)) result~=key;
		}
	}
	process(filename,0);
	return result;
}

// Options, Defaults: the user settings are removed from the settings file; those that the files before it in the chain
// (baseSettingsFiles) set are written to it with their default values instead, so that they are overridden
void resetUserSettings(ref const Options options){
	import std.algorithm: canFind;
	auto keys=userSettingKeys();
	removeSettings(options.settingsFile,keys);
	string[] overridden;
	foreach(file;options.baseSettingsFiles)
		foreach(key;settingKeys(file))
			if(keys.canFind(key)&&!overridden.canFind(key)) overridden~=key;
	if(overridden.length){
		Options defaults;
		persistSettings(options.settingsFile,userSettingLines(defaults,overridden));
	}
}

// removes the lines that set the options with the given names (keys as settingKey) from a settings file and the files it reads
// with --import (Options, Default: the defaults apply again unless the command line sets them); other lines stay as they are
void removeSettings(string filename,const(string)[] keys){
	import std.algorithm: canFind, startsWith;
	import std.array: join;
	import std.file: exists, readText, write, rename;
	import std.string: indexOf, strip, splitLines, KeepTerminator;
	bool[string] done;
	void process(string file,int depth){
		if(file in done||depth>16||!exists(file)) return;
		done[file]=true;
		auto lines=readText(file).splitLines(KeepTerminator.yes);
		string[] kept;
		foreach(line;lines){
			auto comment=line.indexOf('#');
			auto setting=(comment==-1?line:line[0..comment]).strip;
			if(setting.startsWith("--import=")) process(setting["--import=".length..$],depth+1);
			else if(auto key=settingKey(setting)) if(keys.canFind(key)) continue;
			kept~=line;
		}
		if(kept.length==lines.length) return;
		auto temporary=file~".tmp";
		write(temporary,kept.join);
		rename(temporary,file);
	}
	process(filename,0);
}
