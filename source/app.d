// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

import options;
import dagonBackend;
import ntts:God;
import bots.shiny:SideType;
import state:randomSpells,defaultSpells;
import recording_:loadRecording,Recording;
import savegame:SaveInfo;
import lobby:Lobby,LobbyState,Continuation,parseTeamSizes,numTeamPlayers;
import wadmanager,util;
import dlib.math;
import std.string, std.array, std.range, std.algorithm, std.stdio;
import std.exception, std.conv, std.typecons;

import speechexport;

void wait(B)(int msecs=1){
	import core.thread;
	Thread.sleep(msecs.msecs);
	if(!B.processEvents()) return;
}

Lobby!B makeLobby(B)(ref Options options)out(lobby){
	assert(lobby.state==LobbyState.initialized);
}do{
	auto lobby=new Lobby!B();
	auto slot=options.observer?-1:options.slot;
	lobby.initialize(slot,options);
	return lobby;
}

// a recording or a saved game (also of the original)
Recording!B loadRecordingOrSave(B)(string filename){
	import savegame: isOriginalSave;
	if(!isOriginalSave(filename)) return loadRecording!B(filename);
	import sac: loadSac;
	SaveInfo info;
	return loadSac!B(filename,info);
}

// returns false if not connected yet, does not block
bool connectLobby(B)(Lobby!B lobby,ref Options options)in{
	assert(lobby.state==LobbyState.initialized);
}do{
	if(!lobby.tryConnect(options))
		return false;
	assert(lobby.state.among(LobbyState.offline,LobbyState.connected));
	if(lobby.canPlayRecording&&options.playbackFilename.length){
		typeof(loadRecording!B("")) recording;
		try recording=loadRecordingOrSave!B(options.playbackFilename);
		catch(Throwable e){ // (failed assertions are bad data here, e.g. from another version; the message can have parts of the data)
			import translation: translated;
			throw new Exception(translated("This replay cannot be read."),e);
		}
		lobby.initializePlayback(recording,options.continueFrame,options);
	}
	if(lobby.canContinue&&options.continueFilename.length){
		auto recording=loadRecordingOrSave!B(options.continueFilename);
		lobby.continueGame(recording,options.continueFrame,options);
	}
	return true;
}

// one step of the lobby, returns true once the lobby is done (game started or incompatible version)
bool updateLobby(B)(Lobby!B lobby,ref Options options){
	if(lobby.state==LobbyState.initialized){
		if(!connectLobby(lobby,options))
			return false;
	}
	if(lobby.state==LobbyState.incompatibleVersion)
		return true;
	if(lobby.state!=LobbyState.readyToStart){
		if(!lobby.update(options))
			return false;
	}
	assert(lobby.state==LobbyState.readyToStart);
	if(B.loadingScreenHoldsStart()){ // the loading screen stays while its sample plays, unless skipped
		if(lobby.network) lobby.network.update(lobby.controller);
		return false;
	}
	lobby.start(options);
	return true;
}

void loadGame(B)(ref Options options)in{
	assert(isScpFilename(options.map)||options.map.endsWith(".HMAP"));
}do{
	auto lobby=makeLobby!B(options);
	while(!updateLobby(lobby,options))
		wait!B();
}

string stripComment(string s){
	auto i=s.indexOf('#');
	if(i==-1) return s;
	return s[0..i].strip;
}
string[] parseList(string s){
	s=s.strip;
	if(s.length>=2&&s[0]=='['&&s[$-1]==']') s=s[1..$-1];
	if(!s.length) return null;
	return s.split(',').map!(x=>x.strip).array;
}
God parseGod(string s){
	s=toLower(s);
	return s=="random"?randomGod:to!God(s);
}
SideType parseBotType(string s){
	return to!SideType(toLower(s)~"Bot");
}
string[] importSettings(R)(R settings){
	return expandSettings(settings.map!stripComment.map!strip.filter!(l=>l.length!=0).array);
}
string[] importSettings(string filename){
	return importSettings(File(filename).byLineCopy);
}
string[] expandSettings(string[] settings){
	if(!settings.any!(setting=>setting.startsWith("--import="))) return settings;
	string[] result;
	foreach(setting;settings){
		if(setting.startsWith("--import=")){
			auto filename=setting["--import=".length..$];
			result~=importSettings(filename);
		}else result~=setting;
	}
	return result;
}

bool isEarlySetting(string opt){
	return opt.startsWith("--")||isScpFilename(opt)||opt.endsWith(".HMAP")||opt.startsWith("export-speech:")||opt.endsWith(".rcp")||opt.endsWith(".zip");
}

int applySettings(string[] args,ref Options options){
	foreach(opt;args){
		if(!opt.startsWith("--")){
			if(isEarlySetting(opt)){
				if(opt.endsWith(".zip")){
					if(opt.startsWith("load-texture-replacements-sloppy:")){
						auto filename=opt["load-texture-replacements-sloppy:".length..$];
						import assets;
						loadTextureReplacements(filename,true);
					}
					if(opt.startsWith("load-texture-replacements:")){
						auto filename=opt["load-texture-replacements:".length..$];
						import assets;
						loadTextureReplacements(filename);
					}
				}else if(opt.endsWith(".rcp")) options.playbackFilename=opt;
				else options.map=opt;
			}
			continue;
		}
		if(opt.startsWith("--spoof-commit-hash=")){ // for testing
			options.commit=opt["--spoof-commit-hash=".length..$];
		}else if(opt.startsWith("--resolution=")){
			auto resolution=parseResolution(opt["--resolution=".length..$]);
			options.width=resolution[0];
			options.height=resolution[1];
		}else if(opt.startsWith("--resolution-options=")){
			try options.resolutionOptions=parseResolutions(opt["--resolution-options=".length..$]);
			catch(Exception e) stderr.writeln("not a resolution (e.g. --resolution-options=[1280x720,1920x1080]): ",e.msg);
		}else if(opt.startsWith("--scale=")){
			options.scale=to!float(opt["--scale=".length..$]);
		}else if(opt.startsWith("--aspect-distortion=")){
			options.aspectDistortion=to!float(opt["--aspect-distortion=".length..$]);
		}else if(opt.startsWith("--sun-factor=")){
			options.sunFactor=to!float(opt["--sun-factor=".length..$]);
		}else if(opt.startsWith("--ambient-factor=")){
			options.ambientFactor=to!float(opt["--ambient-factor=".length..$]);
		}else if(opt.startsWith("--shadow-map-resolution=")){
			options.shadowMapResolution=to!int(opt["--shadow-map-resolution=".length..$]);
		}else if(opt.startsWith("--gamma=")){
			options.gamma=to!float(opt["--gamma=".length..$]);
		}else if(opt.startsWith("--glow-brightness=")){
			options.glowBrightness=to!float(opt["--glow-brightness=".length..$]);
		}else if(opt.startsWith("--replicate-creatures=")){
			options.replicateCreatures=to!int(opt["--replicate-creatures=".length..$]);
		}else if(opt.startsWith("--protect-manafounts=")){
			options.protectManafounts=to!int(opt["--protect-manafounts=".length..$]);
		}else if(opt.startsWith("--form-filter=")){
			switch(opt["--form-filter=".length..$]){
				case "sharp": options.formFilter=FormFilterMode.sharpBilinear; break;
				case "nearest": options.formFilter=FormFilterMode.nearest; break;
				case "linear": options.formFilter=FormFilterMode.linear; break;
				default: stderr.writeln("unknown form filter (sharp, nearest, linear): ",opt["--form-filter=".length..$]); break;
			}
		}else if(opt.startsWith("--texture-filter=")){
			switch(opt["--texture-filter=".length..$]){
				case "point": options.textureFilter=TextureFilterMode.point; break;
				case "bilinear": options.textureFilter=TextureFilterMode.bilinear; break;
				case "trilinear": options.textureFilter=TextureFilterMode.trilinear; break;
				default: stderr.writeln("unknown texture filter (point, bilinear, trilinear): ",opt["--texture-filter=".length..$]); break;
			}
		}else if(opt.startsWith("--cursor-size=")){
			options.cursorSize=to!int(opt["--cursor-size=".length..$]);
		}else if(opt.startsWith("--max-scar-textures=")){
			options.maxScarTextures=max(1,to!int(opt["--max-scar-textures=".length..$]));
		}else if(opt.startsWith("--volume=")){
			options.volume=to!float(opt["--volume=".length..$]);
		}else if(opt.startsWith("--music-volume=")){
			options.musicVolume=to!float(opt["--music-volume=".length..$]);
		}else if(opt.startsWith("--sound-volume=")){
			options.soundVolume=to!float(opt["--sound-volume=".length..$]);
		}else if(opt.startsWith("--code-page=")){
			switch(opt["--code-page=".length..$]){
				case "auto": options.codePage=CodePage.automatic; break;
				case "1250": options.codePage=CodePage.windows1250; break;
				case "1251": options.codePage=CodePage.windows1251; break;
				case "1252": options.codePage=CodePage.windows1252; break;
				default: stderr.writeln("unknown code page (auto, 1250, 1251, 1252): ",opt["--code-page=".length..$]); break;
			}
		}else if(opt.startsWith("--text-folder=")){
			options.textFolder=opt["--text-folder=".length..$];
		}else if(opt.startsWith("--voice-folder=")){
			options.voiceFolder=opt["--voice-folder=".length..$];
		}else if(opt.startsWith("--hotkeys=")){
			options.hotkeyFilename=opt["--hotkeys=".length..$];
		}else if(opt.startsWith("--double-click-speed=")){
			options.doubleClickSpeed=to!int(opt["--double-click-speed=".length..$]);
		}else if(opt.startsWith("--xmenu-time=")){
			options.xmenuTime=to!int(opt["--xmenu-time=".length..$]);
		}else if(opt.startsWith("--camera-mouse-sensitivity")){
			options.cameraMouseSensitivity=to!float(opt["--camera-mouse-sensitivity=".length..$]);
		}else if(opt.startsWith("--mouse-wheel-sensitivity")){
			options.mouseWheelSensitivity=to!float(opt["--mouse-wheel-sensitivity=".length..$]);
		}else if(opt.startsWith("--window-scroll-x-factor=")){
			options.windowScrollXFactor=to!float(opt["--window-scroll-x-factor=".length..$]);
		}else if(opt.startsWith("--window-scroll-y-factor=")){
			options.windowScrollYFactor=to!float(opt["--window-scroll-y-factor=".length..$]);
		}else if(opt.startsWith("--join=")){
			options.joinIP=opt["--join=".length..$];
		}else if(opt=="--join"){
			options.joinIP="255.255.255.255";
		}else if(opt.startsWith("--record=")){
			options.recordingFilename=opt["--record=".length..$];
		}else if(opt.startsWith("--record-folder=")){
			auto folder=opt["--record-folder=".length..$];
			options.recordGames=folder.length!=0;
			if(folder.length) options.recordingFolder=folder;
		}else if(opt.startsWith("--play=")){
			options.playbackFilename=opt["--play=".length..$];
			if(options.continueFrame==int.min) options.continueFrame=0;
		}else if(opt.startsWith("--continue=")){
			options.continueFilename=opt["--continue=".length..$];
			if(options.continueFrame==int.min) options.continueFrame=-1;
		}else if(opt.startsWith("--continue-at=")){
			options.continueFrame=to!int(opt["--continue-at=".length..$]);
		}else if(opt.startsWith("--logCore")){
			if(opt.startsWith("--logCore=")){
			   options.logCore=to!int(opt["--logCore=".length..$]);
			}else options.logCore=120;
		}else if(opt.startsWith("--log-frame-spikes")){
			import frameprof;
			if(opt.startsWith("--log-frame-spikes=")){
				try frameprof.enable(to!double(opt["--log-frame-spikes=".length..$]));
				catch(Exception e){
					stderr.writefln!"error: invalid frame spike threshold '%s'"(opt["--log-frame-spikes=".length..$]);
					return 1;
				}
			}else frameprof.enable();
		}else if(opt=="--check-path-cache"){
			import state: checkPathCache;
			checkPathCache=true;
		}else if(opt.startsWith("--export-frame=")){
			options.exportFrame=to!int(opt["--export-frame=".length..$]);
		}else if(opt.startsWith("--export-folder=")){
			options.exportFolder=opt["--export-folder=".length..$];
		}else if(opt=="--observer"){
			options.observer=true;
		}else if(opt=="--no-observer"){
			options.observer=false;
		}else if(opt=="--observer-chat"){
			options.observerChat=true;
		}else if(opt=="--no-observer-chat"){
			options.observerChat=false;
		}else if(opt=="--server-replays"){
			options.serverReplays=true;
		}else if(opt=="--no-server-replays"){
			options.serverReplays=false;
		}else if(opt.startsWith("--slot=")){
			options.slot=to!int(opt["--slot=".length..$]);
			options.slotGiven=true;
		}else if(opt.startsWith("--team=")){
			options.team=to!int(opt["--team=".length..$]);
		}else if(opt.startsWith("--name=")){
			options.name=opt["--name=".length..$];
		}else if(opt.startsWith("--wizard=")){
			auto wizard=opt["--wizard=".length..$];
			import nttData:tagFromCreatureName;
			auto tag=tagFromCreatureName(wizard);
			if(tag!=(char[4]).init) wizard=text(tag);
			import nttData:wizards;
			if(!wizards.canFind(tag)){
				auto reversed=tag;
				reverse(cast(ubyte[])tag[]);
				if(wizards.canFind(reversed)){
					tag=reversed;
				}else{
					stderr.writefln!"error: unknown wizard '%s'"(wizard);
					return 1;
				}
			}
			options.wizard=tag;
		}else if(opt.startsWith("--god=")){
			try{
				options.god=to!God(toLower(opt["--god=".length..$]));
			}catch(Exception e){
				stderr.writefln!"error: unknown god '%s'"(opt["--god=".length..$]);
				return 1;
			}
		}else if(opt.startsWith("--sides=")){
			try{
				options.sides=parseList(opt["--sides=".length..$]).map!(to!int).array;
			}catch(Exception e){
				stderr.writefln!"error: invalid side list '%s'"(opt["--sides=".length..$]);
				return 1;
			}
			foreach(side;options.sides) if(side<0||32<=side){
				stderr.writefln!"error: invalid side '%s'"(side);
				return 1;
			}
		}else if(opt.startsWith("--bot-slots=")){
			try{
				options.botSlots=parseList(opt["--bot-slots=".length..$]).map!(to!int).array;
			}catch(Exception e){
				stderr.writefln!"error: invalid slot list '%s'"(opt["--bot-slots=".length..$]);
				return 1;
			}
		}else if(opt.startsWith("--gods=")){
			try{
				options.gods=parseList(opt["--gods=".length..$]).map!parseGod.array;
			}catch(Exception e){
				stderr.writefln!"error: unknown god in '%s'"(opt["--gods=".length..$]);
				return 1;
			}
		}else if(opt.startsWith("--bot-gods=")){
			try{
				options.botGods=parseList(opt["--bot-gods=".length..$]).map!parseGod.array;
			}catch(Exception e){
				stderr.writefln!"error: unknown god in '%s'"(opt["--bot-gods=".length..$]);
				return 1;
			}
		}else if(opt.startsWith("--bot-types=")){ // shiny (the original ai), warlord
			try{
				options.botTypes=parseList(opt["--bot-types=".length..$]).map!parseBotType.array;
			}catch(Exception e){
				stderr.writefln!"error: unknown bot type in '%s'"(opt["--bot-types=".length..$]);
				return 1;
			}
		}else if(opt.startsWith("--bot-on-drop=")){ // like --no-pause-on-drop, but this bot (shiny, warlord) plays for dropped players until they rejoin
			try{
				options.botOnDrop=parseBotType(opt["--bot-on-drop=".length..$]);
			}catch(Exception e){
				stderr.writefln!"error: unknown bot type '%s'"(opt["--bot-on-drop=".length..$]);
				return 1;
			}
			options.pauseOnDrop=false;
		}else if(opt.startsWith("--bot-names=")){
			options.botNames=parseList(opt["--bot-names=".length..$]);
		}else if(opt.startsWith("--damage-factor=")){
			try{
				options.damageFactor=to!float(opt["--damage-factor=".length..$]);
				enforce(options.damageFactor>=0.0f);
			}catch(Exception e){
				stderr.writefln!"error: invalid damage factor '%s'"(opt["--damage-factor=".length..$]);
				return 1;
			}
		}else if(opt.startsWith("--damage-factors=")){
			try{
				options.damageFactors=parseList(opt["--damage-factors=".length..$]).map!(to!float).array;
				enforce(options.damageFactors.all!(f=>f>=0.0f));
			}catch(Exception e){
				stderr.writefln!"error: invalid damage factor list '%s'"(opt["--damage-factors=".length..$]);
				return 1;
			}
		}else if(opt.startsWith("--bot-damage-factor=")){
			try{
				options.botDamageFactor=to!float(opt["--bot-damage-factor=".length..$]);
				enforce(options.botDamageFactor>=0.0f);
			}catch(Exception e){
				stderr.writefln!"error: invalid damage factor '%s'"(opt["--bot-damage-factor=".length..$]);
				return 1;
			}
		}else if(opt.startsWith("--friendly-damage-factor=")){
			try{
				options.friendlyDamageFactor=to!float(opt["--friendly-damage-factor=".length..$]);
				enforce(options.friendlyDamageFactor>=0.0f);
			}catch(Exception e){
				stderr.writefln!"error: invalid damage factor '%s'"(opt["--friendly-damage-factor=".length..$]);
				return 1;
			}
		}else if(opt.startsWith("--gib-chance=")){
			try{
				options.gibChance=to!float(opt["--gib-chance=".length..$]);
				enforce(options.gibChance>=0.0f);
			}catch(Exception e){
				stderr.writefln!"error: invalid gib chance '%s'"(opt["--gib-chance=".length..$]);
				return 1;
			}
		}else if(opt.startsWith("--bot-damage-factors=")){
			try{
				options.botDamageFactors=parseList(opt["--bot-damage-factors=".length..$]).map!(to!float).array;
				enforce(options.botDamageFactors.all!(f=>f>=0.0f));
			}catch(Exception e){
				stderr.writefln!"error: invalid damage factor list '%s'"(opt["--bot-damage-factors=".length..$]);
				return 1;
			}
		}else if(opt.startsWith("--level=")){
			options.level=to!int(opt["--level=".length..$]);
		}else if(opt.startsWith("--souls=")){
			options.souls=to!int(opt["--souls=".length..$]);
		}else if(opt.startsWith("--min-level=")){
			options.minLevel=to!int(opt["--min-level=".length..$]);
		}else if(opt.startsWith("--max-level=")){
			options.maxLevel=to!int(opt["--max-level=".length..$]);
		}else if(opt.startsWith("--xp-rate=")){
			options.xpRate=to!float(opt["--xp-rate=".length..$]);
		}else if(opt.startsWith("--map-list=")){
			auto mapList=opt["--map-list=".length..$];
			auto candidates=File(mapList).byLineCopy.map!(l=>stripComment(l.strip)).filter!(l=>!l.empty).array;
			foreach(candidate;candidates){ // (the maps that the host can choose in the lobby)
				auto end=candidate.indexOf(".scp",CaseSensitive.no);
				if(end!=-1) options.mapList~=candidate[0..end+".scp".length].strip;
			}
			pickMap(candidates,options);
		}else if(opt.startsWith("--campaign-wizard=")){ // saved wizard (Saves/Characters/<campaign>/<name>.wiz), also from the original
			options.campaignWizard=opt["--campaign-wizard=".length..$];
		}else if(opt.startsWith("--test-campaign=")){ // e.g. --test-campaign=charnel,pyro
			options.testCampaign=opt["--test-campaign=".length..$].split(",");
		}else if(opt=="--scenario"){
			options.gameMode=GameMode.scenario;
		}else if(opt=="--skirmish"){
			options.gameMode=GameMode.skirmish;
		}else if(opt.startsWith("--slaughter=")){
			options.gameMode=GameMode.slaughter;
			options.gameModeParam=to!int(opt["--slaughter=".length..$]);
		}else if(opt.startsWith("--domination=")){
			options.gameMode=GameMode.domination;
			options.gameModeParam=to!int(opt["--domination=".length..$]);
		}else if(opt.startsWith("--soul-harvest=")){
			options.gameMode=GameMode.soulHarvest;
			options.gameModeParam=to!int(opt["--soul-harvest=".length..$]);
		}else if(opt.startsWith("--delay-start=")){
			options.delayStart=to!int(opt["--delay-start=".length..$]);
		}else if(opt.startsWith("--start-countdown=")){
			options.startCountdown=max(0.0f,to!float(opt["--start-countdown=".length..$]));
		}else if(opt.startsWith("--zerotier-network=")){
			options.zerotierNetwork=to!ulong(opt["--zerotier-network=".length..$],0x10);
		}else if(opt.startsWith("--zerotier-identity=")){
			options.zerotierIdentity=opt["--zerotier-identity=".length..$];
		}else if(opt.startsWith("--zerotier-relay=")){
			options.zerotierRelay=opt["--zerotier-relay=".length..$];
		}else if(opt.startsWith("--server=")){
			options.server=opt["--server=".length..$];
		}else if(opt.startsWith("--player-key=")){
			options.playerKey=opt["--player-key=".length..$];
		}else if(opt.startsWith("--replay-folder=")){
			options.replayFolder=opt["--replay-folder=".length..$];
		}else if(opt.startsWith("--server-keys=")){
			options.serverKeys=opt["--server-keys=".length..$];
		}else if(opt=="--host"){
			options.host=true;
			options.numSlots=2;
		}else if(opt.startsWith("--host=")){
			options.host=true;
			options.numSlots=to!int(opt["--host=".length..$]);
		}else if(opt.startsWith("--num-slots=")){
			options.numSlots=to!int(opt["--num-slots=".length..$]);
		}else if(opt.startsWith("--audio-device=")){
			options.audioDevice=opt["--audio-device=".length..$];
		}else if(opt.startsWith("--settings-file=")){
			options.settingsFile=opt["--settings-file=".length..$];
		}else LoptSwitch: switch(opt){
			alias getOptionName=optionName;
			static foreach(member;[__traits(allMembers,Options),__traits(allMembers,Settings)]){
				static if(is(typeof(__traits(getMember,options,member))==bool)){
					case "--no-"~getOptionName(member):
						__traits(getMember,options,member)=false;
						break LoptSwitch;
					case "--"~getOptionName(member):
						__traits(getMember,options,member)=true;
						break LoptSwitch;
				}
			}
			case "--fog-of-war-3d": options.fogOfWar3d=true; break LoptSwitch;
			case "--no-fog-of-war-3d": options.fogOfWar3d=false; break LoptSwitch;
			case "--ignore-settings": break;
			case "--redirect-output": break;
			case "--no-join": options.joinIP=""; break;
			case "--no-bot-on-drop": options.botOnDrop=SideType.human; break;
			default:
				if(parseTeamSizes(opt[2..$],options.teamSizes)) break; // --2v2, --1v3, --ffa, --5ffa etc.
				stderr.writeln("unknown option: ",opt);
				return 1;
		}
	}
	return 0;
}

int pickMap(string[] candidates,ref Options options){
	import std.random:uniform;
	auto candidate=stripComment(candidates.length?candidates[uniform!"[)"(0,$)]:"");
	if(candidate!="") stdout.writefln!"selected map '%s'"(candidate);
	string[] settings;
	if(auto index=candidate.indexOf(".scp",CaseSensitive.no)+1){
		index+=".scp".length-1;
		settings=candidate[0..index]~candidate[index..$].split(' ');
	}else settings=candidate.split(' ');
	return applySettings(settings,options); // TODO: support quotes
}

// whether the command line asks for a game (or for something else than the main menu), so that the main menu is skipped
// (this function only decides that: extend it for new game-specific options)
bool skipMainMenu(ref Options options){
	return options.map!=""||options.noMap // map given (also by --map-list), or no map at all
		||options.host&&options.numSlots>0 // --host=n, n>0 (with --host=0 the menu starts, and its games can accept observers)
		||options.joinIP!=""
		||options.lobby
		||options.gameMode==GameMode.scenario
		||options.playbackFilename!=""||options.continueFilename!="";
}

// map of a tutorial of the original (Maps/Tutorial/(TU01).SCP etc.), searched in maps/ ignoring case, null if missing
string tutorialMap(int number){
	import maplanguage: mapsWithoutLanguages;
	import std.path: baseName;
	import std.uni: toLower;
	auto name=text("(tu0",number,").scp");
	foreach(map;mapsWithoutLanguages()) if(map.baseName.toLower==name) return map;
	return null;
}

int finalizeSettings(ref Options options,bool mainMenu=false){
	if(options.teamSizes.length)
		options.numSlots=max(options.numSlots,numTeamPlayers(options.teamSizes));
	foreach(slot;options.botSlots) if(slot<0||options.numSlots<=slot){
		stderr.writefln!"error: bot slot %s out of range"(slot);
		return 1;
	}
	if(options.numSlots<options.sides.length){
		stderr.writefln!"error: %s sides specified for %s slots"(options.sides.length,options.numSlots);
		return 1;
	}
	if(options.wizard=="\0\0\0\0"||options.randomWizard||options.randomWizards){
		import std.random: uniform;
		import nttData:wizards;
		options.wizard=cast(char[4])wizards[uniform!"[)"(0,$)];
	}
	if(options.god==God.none&&(options.host||options.joinIP!=""||options.lobby)) options.randomGod=true; // (lobby: chosen when the game starts)
	if(options.god==God.none||options.randomGods){
		import std.random: uniform;
		options.god=cast(God)uniform!"[]"(1,5);
	}
	if(options.randomSpellbook||options.randomSpellbooks){
		options.spellbook=options.customSpellbook=randomSpells();
	}else options.spellbook=defaultSpells[options.god];

	if(options.map==""&&!options.noMap&&options.joinIP==""&&!mainMenu&&!options.lobby){
		import maplanguage: mapsWithoutLanguages;
		if(auto r=pickMap(mapsWithoutLanguages(),options))
			return r;
	}
	if(options.noMap&&options.host){
		stderr.writeln("error: host must specify a map"); // TODO: allow map to be selected in lobby
		return 1;
	}
	return 0;
}

int applyLateSettings(B)(string[] args,ref Options options){
	for(int i=1;i<args.length;i++){
		if(args[i].startsWith("--")) continue;
		if(args[i].endsWith(".SAMP")){
			import samp,audio;
			auto filename=args[i];
			bool loop=false;
			if(filename.startsWith("loop:")){
				loop=true;
				filename=filename["loop:".length..$];
			}
			auto sample=loadSAMP(filename);
			auto buffer=makeBuffer(sample);
			auto source=makeSource();
			source.looping=loop;
			source.buffer=buffer;
			source.play();
			import core.thread;
			while(source.isPlaying()){ Thread.sleep(1.dur!"msecs"); }
			continue;
		}
		string anim="";
		if(i+1<args.length&&args[i+1].endsWith(".SXSK"))
			anim=args[i+1];
		if(!isEarlySetting(args[i])){
			import sacobject:SacObject;
			auto sac=new SacObject!B(args[i],float.nan,anim);
			auto position=Vector3f(1270.0f, 1270.0f, 0.0f);
			if(B.state && B.state.current.isOnGround(position))
				position.z=B.state.current.getGroundHeight(position);
			if(anim.length) i+=1;
			if(i+1<args.length&&args[i+1].endsWith(".obj")){
				if(args[i+1].startsWith("export:")){
					import sxsk,saxs2obj;
					auto filename=args[i+1]["export:".length..$];
					int frame=options.exportFrame; // TODO: make configurable
					if(anim.length&&sac.animations.length&&(frame<0||frame>=sac.animations[0].frames.length)){
						stderr.writeln("warning: export animation frame is out of range 0..",sac.animations[0].frames.length);
						frame%=sac.animations[0].frames.length;
					}
					if(sac.isSaxs) saveObj!B(filename,sac.saxsi.saxs,anim?sac.animations[0].frames[frame]:Pose.init);
					else saveObj!B(filename,sac.meshes[frame]);
					i+=1;
				}else if(args[i+1].startsWith("import:")){
					import obj,sxsk;
					auto filename=args[i+1]["import:".length..$];
					auto meshes=loadObj!B(filename);
					sac.setMeshes(meshes,anim?sac.animations[0].frames[0]:Pose.init);
					i+=1;
					bool parseTexture(){
						import dlib.image.io.png;
						if(i+1>=args.length||!args[i+1].endsWith(".png")) return false;
						auto texture=B.makeTexture(loadPNG(args[i+1]));
						if(args[i+1].canFind("normal")){
							sac.setNormal([texture]);
						}else{
							sac.setDiffuse([texture]);
						}
						return true;
					}
					while(parseTexture()) i++;
					sac.setOverride();
				}else if(args[i+1].startsWith("export-skeleton:")){
					import sxsk,saxs2obj;
					auto filename=args[i+1]["export-skeleton:".length..$];
					if(sac.isSaxs) saveSkeletonObj!B(filename,sac.saxsi.saxs,anim?sac.animations[0].frames[0]:Pose.init);
					else stderr.writeln("no bones");
					i+=1;
				}
			}else if(i+1<args.length&&args[i+1].startsWith("export-all-frames:")){
				import sxsk,saxs2obj;
				auto path=args[i+1]["export-all-frames:".length..$];
				enforce(anim,"need animation to export all frames");
				import std.file:mkdirRecurse;
				mkdirRecurse(path);
				import std.path:buildPath;
				if(sac.isSaxs){
					foreach(frame;0..sac.animations[0].frames.length){
						auto filename=buildPath(path,text(frame,".obj"));
						saveObj!B(filename,sac.saxsi.saxs,sac.animations[0].frames[frame]);
					}
				}else{
					foreach(frame;0..sac.meshes.length){
						auto filename=buildPath(path,text(frame,".obj"));
						saveObj!B(filename,sac.meshes[frame]);
					}
				}
				i+=1;
			}
			B.addObject(sac,position,facingQuaternion(0));
		}
	}
	return 0;
}

int run(string[] args){
	version(WebAssembly){}else{ // (in the browser, the working directory is the root of the virtual file system)
		import std.file:thisExePath,chdir;
		import std.path:dirName;
		chdir(dirName(thisExePath()));
	}
	import core.memory;
	GC.disable();
	if(args.length==0) args~="";
	bool redirected=false;
	void redirect(){
		if(redirected) return;
		if(args.canFind("--redirect-output")){
			stdout.reopen("SacEngine.out.txt","w");
			stderr.reopen("SacEngine.err.txt","w");
		}
		redirected=true;
	}
	redirect();
	args=expandSettings(args);
	redirect();
	import std.file:exists;
	auto settingsFile=Options.init.settingsFile; // (--settings-file on the command line: instead of settings.txt)
	foreach(arg;args[1..$]) if(arg.startsWith("--settings-file=")) settingsFile=arg["--settings-file=".length..$];
	// a settings file can set --settings-file=filename: that file is read after it (its settings override those before), and with
	// --persist-settings the Options screens write only to the last file of the chain
	string[] baseSettingsFiles; // (read before settingsFile)
	if(!args.canFind("--ignore-settings")){
		string[] fileSettings;
		bool[string] read;
		for(auto file=settingsFile;file !in read&&exists(file);){
			read[file]=true;
			auto settings=importSettings(file);
			fileSettings~=settings;
			string next=null;
			foreach(setting;settings) if(setting.startsWith("--settings-file=")) next=setting["--settings-file=".length..$];
			if(!next.length||next in read) break;
			baseSettingsFiles~=file;
			settingsFile=file=next; // (also if it does not exist yet: then it is made when settings are saved)
		}
		// switched off in the menu: also if --record-folder= comes after it in the files (but not if it is on the command line)
		foreach_reverse(setting;fileSettings) if(setting=="--record-games"||setting=="--no-record-games"){
			if(setting=="--no-record-games") fileSettings~=setting;
			break;
		}
		args=chain(args[0..1],fileSettings,args[1..$]).array;
	}
	redirect();
	Options options={ settings: { commit: commit } };
	options.slot=int.min;
	if(auto r=applySettings(args[1..$],options)) return r;
	options.settingsFile=settingsFile; // (the one that was read last, Options screens write to it)
	options.baseSettingsFiles=baseSettingsFiles;
	if(options.relay){ // (no game, graphics or sound)
		import relay: runRelay;
		return runRelay(options);
	}
	if(options.localChristmas) options.enableHdr=true;
	import mods : configure;
	configure(options);
	options.baseSettingsFiles=baseSettingsFiles; // (the Options screens write only to settingsFile, the last one)
	if(options.slot==int.min) options.slot=options.observer?-1:0;
	auto mainMenu=!skipMainMenu(options);
	auto wizardGiven=options.name.length&&(options.wizard!="\0\0\0\0"||options.randomWizard); // (the main menu does not ask for the wizard, see MainMenuActions)
	auto lobbyRandomGod=options.god==God.none; // (a lobby opened from the main menu: god chosen when the game starts, as with --host)
	if(auto r=finalizeSettings(options,mainMenu)) return r;
	writeln("SacEngine build ",__DATE__," ",__TIME__,commit.length?text(", commit ",commit):"");
	alias B=DagonBackend;
	// non-blocking: the node can connect while audio, WADs and the other data are loaded
	Lobby!B.stepZerotier(options);
	import audio;
	if(!loadAudio(options.audioDevice)){
		stderr.writeln("failed to initialize audio");
		options.volume=0.0f;
	}
	scope(exit) unloadAudio();
	if(options.enableReadFromWads){
		wadManager=new WadManager;
		wadManager.indexWADs("data");
	}
	Lobby!B.stepZerotier(options);
	import nttData:initNTTData;
	initNTTData(options.enableReadFromWads,options.voiceFolder,options.codePage,options.textFolder);
	import hotkeys_:initHotkeys,defaultHotkeys,loadHotkeys;
	initHotkeys();
	if(options.hotkeyFilename.length){
		options.hotkeys=loadHotkeys(options.hotkeyFilename);
	}else options.hotkeys=defaultHotkeys();
	B.initialize(options);
	if(!Lobby!B.stepZerotier(options))
		B.addLogicCallback(()=>!Lobby!B.stepZerotier(options));
	if(options.map.startsWith("export-speech:")){
		options.map=options.map["export-speech:".length..$];
		exportSpeech!B(options);
		return 0;
	}
	Lobby!B lobby=null;
	// every game is recorded into its own file, also after "Restart" and for each game started from the main menu:
	// --record-games, --record-folder: a new [tag-]date-time.rcp, --record=name.rcp: name.rcp, name-2.rcp, name-3.rcp, ...
	if(options.recordGames&&options.recordingFilename.length)
		stderr.writeln("warning: --record-games and --record-folder=... are not used with --record=...");
	auto firstRecordingFilename=options.recordingFilename;
	int numGames=1;
	bool recordingSaved=false; // (main menu: the next game needs a new recording file)
	string nextRecordingFilename(){
		if(firstRecordingFilename.length) return numGames==1?firstRecordingFilename:numberedRecordingFilename(firstRecordingFilename,numGames);
		if(!B.scene.recordGames) return null; // (can be changed in the menu)
		import replaylist: createRecordingFolder;
		if(!createRecordingFolder(options.recordingFolder)) return null; // (the game can be played without a recording)
		return recordingFilenameInFolder(options.recordingFolder);
	}
	Options* activeOptions=&options;
	string savedGameMode=null; // (the current game is a saved game that was loaded: its SaveInfo.mode)
	Continuation!B continuation=null; // (main menu: the next multiplayer game continues the recording whose replay was left with "Play From Here")
	import campaign: CampaignSession;
	CampaignSession campaign=null; // the campaign that is being played
	string campaignMap=null; // the mission that starts next
	// The campaign was chosen with a multiplayer lobby: until its next mission has started, the next game that is created in the
	// multiplayer menu (local game, TCP/IP, LAN, Internet) is the lobby of this mission (as with continuation)
	bool campaignFromMenu=false;
	bool campaignPending(){ return campaignFromMenu&&campaign&&campaignMap; }
	void cancelCampaign(){
		campaign=null;
		campaignMap=null;
		campaignFromMenu=false;
	}
	// "Open Lobby" on the scenario screen: until it has started, the next game that is created in the multiplayer menu is the lobby of this
	// scenario (as above)
	string scenarioMap=null;
	void beginLobby(Lobby!B newLobby,ref Options options){
		activeOptions=&options;
		savedGameMode=null;
		lobby=newLobby;
		if(recordingSaved){
			recordingSaved=false;
			numGames++;
		}
		options.recordingFilename=nextRecordingFilename(); // (always: the menu has separate options for tutorials, campaign, multiplayer, ...)
		import loading: LoadingTask;
		auto loadingTask=new LoadingTask(options.yieldWhileLoading); // (loading the map can return to the main loop in between)
		B.addLogicCallback((){
			if(lobby!is newLobby) return false; // (left, back to the main menu)
			bool done,finished;
			try finished=loadingTask.step(()=>updateLobby(newLobby,options),done)&&done;
			catch(Exception e){ // (e.g. hosting: the port is already in use)
				if(!mainMenu) throw e; // (from the command line: quits, as before)
				stderr.writeln("failed to start the game: ",e);
				B.startFailed(e.msg); // (back to the main menu, which discards the lobby, see leaveGame)
				return false;
			}
			import loading: loadingStatus;
			if(newLobby.network) newLobby.network.updateLoadingProgress(loadingStatus.progress); // (for the other players' synchronization form)
			if(finished){ // (the game has started)
				newLobby.continuation=continuation=null;
				if(newLobby.campaign) campaignMap=null;
				if(options.scenarioLobby) scenarioMap=null;
			}
			return !finished;
		});
		B.setRestartGame(()=>lobby.canRestart()||lobby.campaignHasLobby,(){ // (campaign with a lobby: see campaignRepeat)
			numGames++;
			lobby.restart(options,nextRecordingFilename());
		});
	}
	void startLobby(ref Options options,Continuation!B continuation=null){ // (from the command line or from the main menu)
		// loadGame!B(options);
		auto newLobby=makeLobby!B(options);
		newLobby.continuation=continuation;
		beginLobby(newLobby,options); // connects (incl. zerotier and --delay-start) and loads from the main loop
	}
	// main menu, TCP/IP: Join first only connects (form Gjoi, can be aborted), the lobby is set up once connected
	Lobby!B joiningLobby=null;
	void abortJoining(ref Options options){
		if(!joiningLobby) return;
		if(joiningLobby.network){
			joiningLobby.network.abortJoin();
			joiningLobby.network.shutdown();
		}
		joiningLobby=null;
		options.joinIP="";
	}
	import internet: InternetSession,ServerLogin;
	import replay: ReplaySender;
	bool missionOver=false; // (its current mission has a result)
	struct JoinOptions{ Options* options; GameMode gameMode; int[] sides; Settings settings; } // (what the lobby of a campaign changes)
	JoinOptions beforeJoin; // (options for the next game, if the joined one is a mission of a campaign)
	ReplaySender!B replaySender;
	// server: with a ticket for one of its games, mission: this player hosts the next mission of this campaign there
	bool joinFromMainMenu(string address,ref Options options,ServerLogin server=ServerLogin.init,CampaignSession mission=null,Continuation!B continuation=null){
		import dagonBackend: MainMenuJoinStatus;
		if(joiningLobby||lobby) return false;
		activeOptions=&options;
		if(!mission) beforeJoin=JoinOptions(&options,options.gameMode,options.sides,options.settings);
		enum broadcast="255.255.255.255"; // (empty address: as --join, the game is found on the local network)
		options.joinIP=address.length?address:broadcast;
		auto joining=joiningLobby=makeLobby!B(options);
		joining.serverLogin=server;
		joining.campaign=mission;
		joining.onReturnToCampaign=(CampaignSession session){
			campaign=session;
			campaignFromMenu=true;
			if(!session.missionStarted) campaignMap=session.mission; // (back in its lobby: as if this player had just created it)
		};
		joining.continuation=continuation; // (used if this player creates the game on the server)
		B.setMainMenuJoinStatus(options.joinIP==broadcast?MainMenuJoinStatus.finding:MainMenuJoinStatus.joining);
		B.addLogicCallback((){
			if(joiningLobby!is joining) return false; // (aborted)
			bool connected;
			try connected=connectLobby(joining,options);
			catch(Exception e){ // (e.g. an address that cannot be used)
				stderr.writeln("failed to join: ",e.msg);
				abortJoining(options);
				B.setMainMenuJoinStatus(MainMenuJoinStatus.failed,e.msg);
				return false;
			}
			if(!connected) return true;
			joiningLobby=null;
			if(!mission) cancelCampaign(); // (this player has joined another game instead)
			if(!options.scenarioLobby) scenarioMap=null;
			B.setMainMenuJoinStatus(MainMenuJoinStatus.joined);
			beginLobby(joining,options);
			return false;
		});
		return true;
	}
	import campaign: CampaignRules, MissionResult, finishedWizard, campaignFileName;
	// the current game or lobby is left (back to the main menu, or another game is loaded)
	import core.memory: GC;
	ulong collectedAt=0; // (GC.allocatedInCurrentThread at the last collection here)
	enum maxLobbyGarbage=256UL<<20; // (bytes)
	void discardGame(){
		bool hadGame=B.state||lobby&&lobby.gameState;
		abortJoining(*activeOptions);
		if(B.controller&&B.controller.recording){
			B.controller.recording.finalize(B.state.commands);
			writeln("saving recording to '",activeOptions.recordingFilename,"'");
			B.controller.recording.save(activeOptions.recordingFilename,activeOptions.compressRecording);
			recordingSaved=true;
		}
		if(campaign&&missionOver&&lobby&&lobby.network&&!lobby.network.hostDropped){
			// (if it is not over, or the connection was lost, another player hosts the mission until this one is back)
			lobby.network.endGame();
			campaign.endGame();
		}
		if(campaignPending&&!missionOver) campaign.leaveMission(); // (e.g. Cancel in the lobby: back to the multiplayer menu)
		missionOver=false;
		if(lobby&&lobby.network) lobby.network.shutdown();
		bool joinedScenario=lobby&&beforeJoin.options is activeOptions&&(lobby.data.settings.gameMode==GameMode.scenario||lobby.gameInit.gameMode==GameMode.scenario);
		if(lobby&&(lobby.data.campaign||lobby.gameInit.campaign.active)||joinedScenario){ // (its map and settings are not for other games)
			if(beforeJoin.options is activeOptions){
				activeOptions.gameMode=beforeJoin.gameMode;
				activeOptions.sides=beforeJoin.sides;
				activeOptions.settings=beforeJoin.settings;
			}
		}else if(lobby&&(lobby.lobbyInitialized||lobby.data.slots.length)&&!lobby.data.continued){
			lobby.data.settings.persist(*activeOptions);
			if(lobby.isHost&&activeOptions.gameMode!=GameMode.scenario) activeOptions.teamSizes=lobby.data.teamSizes.data.dup;
		}
		lobby=null;
		if(!campaignMap) cancelCampaign(); // (otherwise the next mission follows)
		B.setRestartGame(null,null);
		// everything stands still during a collection (noticeable in the browser), and after a lobby there is little to free, as the map
		// is only loaded when the game starts. this garbage is collected when the next game starts, or here once there is enough of it
		auto allocated=GC.allocatedInCurrentThread;
		if(hadGame||allocated-collectedAt>=maxLobbyGarbage){
			GC.collect();
			collectedAt=allocated;
		}
	}
	// Save Game and Load Game: games without a network, see savegame.d
	import savegame: initStateFormat;
	import dagonBackend: SaveActions;
	initStateFormat!B();
	Options savedGameOptions=options;
	SaveActions saveActions={
		canSave: (){
			if(!lobby||lobby.state!=LobbyState.readyToStart||lobby.network||lobby.playback) return false;
			if(!B.state||!B.controller||!B.controller.hasStarted||B.controller.controlledSlot==-1) return false;
			return !B.state.current.isDefeated(B.controller.controlledSide);
		},
		save: (string filename,ubyte[] thumbnail){
			import savegame: SavedCampaign, saveGame;
			import state: getSideName;
			try{
				SaveInfo info;
				auto state=B.state.committed;
				info.wizard=getSideName(B.controller.controlledSide,state);
				info.map=state.map.path;
				if(campaign) info.mode=campaign.name;
				else if(savedGameMode.length) info.mode=savedGameMode;
				else if(state.settings.gameMode!=GameMode.scenario) info.mode="Skirmish";
				else{
					import std.path: dirName, baseName;
					info.mode=info.map.replace("\\","/").dirName.baseName.toLower=="tutorial"?"Tutorial":"Scenario";
				}
				info.slot=B.controller.controlledSlot;
				info.thumbnail=thumbnail;
				if(campaign) info.campaign=new SavedCampaign(campaign);
				saveGame!B(filename,B.state,lobby.startState,B.controller.views,info);
				writeln("game saved to '",filename,"'");
			}catch(Exception e){
				stderr.writeln("error writing ",filename,": ",e.msg);
				return false;
			}
			return true;
		},
		canLoad: (ref SaveInfo info)=>mainMenu||!info.campaign, // (a game from the command line has no campaign, nothing could follow the mission)
		discardGame: &discardGame,
		load: (string filename,ref SaveInfo info){
			try if(info.campaign) campaign=info.campaign.session();
			catch(Exception e){
				stderr.writeln("failed to load the game: ",e.msg);
				return false;
			}
			savedGameOptions.continueFilename=filename;
			savedGameOptions.continueFrame=-1;
			savedGameOptions.playbackFilename="";
			savedGameOptions.quickContinue=true;
			savedGameOptions.slot=info.slot;
			savedGameOptions.slotGiven=true; // (not by the name of the player)
			savedGameOptions.observer=false;
			savedGameOptions.host=false;
			savedGameOptions.joinIP="";
			savedGameOptions.lobby=false;
			savedGameOptions.gameMode=info.mode=="Skirmish"?GameMode.skirmish:GameMode.scenario;
			auto savedLobby=makeLobby!B(savedGameOptions);
			savedLobby.campaign=campaign;
			beginLobby(savedLobby,savedGameOptions);
			savedGameMode=info.mode;
			return true;
		},
	};
	B.setSaveActions(saveActions);
	if(mainMenu||options.playbackFilename.length){ // (a replay can lead to the main menu, see continueReplay)
		// TODO: sort options out better?
		Options menuOptions=options; // (a replay from the command line is over when the main menu opens)
		menuOptions.playbackFilename="";
		menuOptions.continueFrame=int.min;
		if(!mainMenu) menuOptions.map=""; // (see finalizeSettings)
		Options tutorialOptions=menuOptions;
		Options scenarioOptions=menuOptions;
		Options multiplayerOptions=menuOptions;
		multiplayerOptions.lobby=true;
		// a game that continues a recording gets its map etc. from there, the next game has the settings from before again (also after the
		// lobby of a scenario)
		Options continuedOptions, scenarioLobbyOptions;
		Options* nextMultiplayerOptions(bool onServer=false){
			if(scenarioMap){
				scenarioLobbyOptions=multiplayerOptions;
				auto scenario=&scenarioLobbyOptions;
				scenario.map=scenarioMap;
				scenario.gameMode=GameMode.scenario;
				scenario.scenarioLobby=scenario.lobby=true;
				scenario.slot=0;
				scenario.team=-1;
				scenario.sides=null;
				scenario.teamSizes=null;
				scenario.gods=null;
				scenario.botSlots=null;
				scenario.autoStart=false; // (the computer players are already there)
				if(!onServer) scenario.name=scenarioOptions.name; // (otherwise the nickname of the account)
				scenario.wizard=scenarioOptions.wizard;
				scenario.customSpellbook=scenarioOptions.customSpellbook;
				scenario.randomGod=(lobbyRandomGod||options.randomGod)&&!scenario.customSpellbook.length;
				scenario.spellbook=scenario.customSpellbook.length?scenario.customSpellbook:options.spellbook;
				return &scenarioLobbyOptions;
			}
			if(!continuation) return &multiplayerOptions;
			continuedOptions=multiplayerOptions;
			continuedOptions.quickContinue=true; // (the state of the replay is used)
			return &continuedOptions;
		}
		// multiplayerOptions is used for all games of the menu: without this, Join after Create hosted another game, and Local or
		// Create after Join could still use the address (as Lobby.tryConnect does what these two options say)
		string multiplayerName=options.name;
		void setMultiplayerConnection(bool host){
			multiplayerOptions.host=host;
			multiplayerOptions.joinIP=""; // (set by joinFromMainMenu)
			// (the settings of this player in the previous lobby are still there)
			multiplayerOptions.slot=options.slot;
			multiplayerOptions.team=options.team;
			multiplayerOptions.observer=options.observer;
			multiplayerOptions.name=multiplayerName; // (joinInternetGame uses the nickname of the account)
			if(wizardGiven&&options.randomWizard){ // (otherwise the wizard was chosen in the menu)
				import std.random: uniform;
				import nttData: wizards;
				multiplayerOptions.wizard=cast(char[4])wizards[uniform!"[)"(0,$)];
			}
			multiplayerOptions.randomGod=(lobbyRandomGod||options.randomGod)&&!multiplayerOptions.customSpellbook.length;
			multiplayerOptions.spellbook=multiplayerOptions.customSpellbook.length?multiplayerOptions.customSpellbook:options.spellbook;
		}
		Options campaignOptions=menuOptions;
		campaignOptions.host=false;
		campaignOptions.numSlots=1;
		campaignOptions.slot=0; // (the player of the scenario, see sids.singlePlayerSide)
		campaignOptions.sides=null;
		import wiz: SavedWiz, loadWiz, displayName;
		void setCampaignMission(){
			campaignOptions.map=campaignMap;
			if(!campaignFromMenu) campaignMap=null; // (otherwise once it has started, see beginLobby)
			campaignOptions.gameMode=GameMode.scenario;
			// (a lobby before every mission: the player of the campaign hosts it if others can join, it has a slot for each wizard of the map)
			campaignOptions.lobby=options.lobby||campaign.rules.lobby;
			campaignOptions.host=campaign.rules.lobby&&campaign.rules.multiplayer&&!campaign.rules.server;
			campaignOptions.joinIP=""; // (set by joinFromMainMenu)
			campaignOptions.numSlots=1;
			campaignOptions.slot=0;
			campaignOptions.name=displayName(campaign.saved.wiz.name);
			writeln("campaign: ",campaign.name,", wizard ",campaignOptions.name,", level ",campaign.saved.wiz.campaignLevel,", map ",campaignOptions.map,campaign.rules.warlords?", Warlord bot":"");
		}
		bool startCampaignMission(){
			setCampaignMission();
			auto campaignLobby=makeLobby!B(campaignOptions);
			campaignLobby.campaign=campaign;
			beginLobby(campaignLobby,campaignOptions);
			return true;
		}
		// the lobby of the pending campaign, those of its later missions are opened in the same way
		bool startPendingCampaign(bool multiplayer){
			campaign.rules.multiplayer=multiplayer;
			campaign.rules.server=false;
			return startCampaignMission();
		}
		Options replayOptions=menuOptions;
		import dagonBackend: MainMenuActions;
		MainMenuActions actions={
			startTutorial: (int number){
				auto map=tutorialMap(number);
				if(!map){
					stderr.writefln!"error: tutorial map (TU0%s).SCP not found in maps/"(number);
					return false;
				}
				// as from the command line: a scenario map, started right away (with --host=0 as host that accepts observers)
				// TODO: instead of overwriting options, create the correct gameInit directly.
				tutorialOptions.map=map;
				tutorialOptions.gameMode=GameMode.scenario;
				import nttData:WizardTag;
				tutorialOptions.wizard=WizardTag.shakti;
				tutorialOptions.name="";
				if(tutorialOptions.host) tutorialOptions.autoStart=true;
				startLobby(tutorialOptions);
				return true;
			},
			wizardGiven: wizardGiven,
			// multiplayer and scenarios (form rost): the wizard with which this player plays them
			chooseWizard: (SavedWiz saved,bool multiplayer){
				if(!multiplayer){
					scenarioOptions.name=displayName(saved.wiz.name);
					scenarioOptions.wizard=saved.wiz.tag;
					return;
				}
				multiplayerName=multiplayerOptions.name=displayName(saved.wiz.name);
				multiplayerOptions.wizard=saved.wiz.tag;
				if(options.customSpellbook.length) return; // (--random-spellbook)
				import state: customSpells;
				multiplayerOptions.customSpellbook=saved.wiz.hasCustomSpells?customSpells(saved.wiz.gods[]):null; // (see setMultiplayerConnection)
			},
			// scenario screen (form g_1p): a map of maps/Scenario, started right away as the tutorials
			startScenario: (string map){
				scenarioOptions.map=map;
				scenarioOptions.gameMode=GameMode.scenario;
				if(scenarioOptions.host) scenarioOptions.autoStart=true;
				startLobby(scenarioOptions);
				return true;
			},
			openScenarioLobby: (string map){ // (see nextMultiplayerOptions)
				continuation=null;
				cancelCampaign();
				scenarioMap=map;
				if(multiplayerName.length) return; // (as for a campaign with a multiplayer lobby)
				multiplayerName=multiplayerOptions.name=scenarioOptions.name;
				multiplayerOptions.wizard=scenarioOptions.wizard;
			},
			scenarioPending: ()=>!!scenarioMap,
			cancelScenario: (){ scenarioMap=null; },
			scenarioLobbyActive: ()=>lobby&&activeOptions.scenarioLobby,
			// campaign (form rost): the saved wizard continues it
			startCampaign: (SavedWiz saved,CampaignRules rules){
				try{
					campaign=new CampaignSession(campaignFileName(saved.wiz.campaign),saved,rules);
					campaignMap=campaign.startLevel();
				}catch(Exception e){
					stderr.writeln("failed to start the campaign: ",e.msg);
					cancelCampaign();
					return false;
				}
				if(!campaignMap){ // (already completed)
					cancelCampaign();
					return false;
				}
				continuation=null;
				scenarioMap=null;
				campaignFromMenu=rules.multiplayer;
				if(!campaignFromMenu) return startCampaignMission();
				if(!multiplayerName.length){ // (no wizard was chosen for multiplayer games: this one, if the player joins a game instead)
					multiplayerName=multiplayerOptions.name=displayName(saved.wiz.name);
					multiplayerOptions.wizard=saved.wiz.tag;
				}
				return true;
			},
			startCampaignMission: &startCampaignMission,
			campaignPending: &campaignPending,
			cancelCampaign: &cancelCampaign,
			campaignActive: ()=>!!campaign,
			campaignResult: (MissionResult result){
				if(!campaign||!lobby||!lobby.gameState) return;
				missionOver=true;
				campaign.endMission(result,campaign.finishedWizard(lobby.wizId,lobby.gameState.current));
			},
			campaignHasLobby: ()=>campaign&&lobby&&lobby.campaignHasLobby,
			campaignRepeat: (){ // (after a defeat, Restart if the mission has a lobby: back to it)
				if(campaign) campaignMap=campaign.repeatMission();
				return !!campaignMap;
			},
			campaignNext: (int choice,string filename){
				if(!campaign) return false;
				try campaignMap=campaign.nextMission(choice,filename);
				catch(Exception e){
					stderr.writeln("failed to continue the campaign: ",e.msg);
					campaignMap=null;
				}
				return !!campaignMap;
			},
			// Load Game, Replays: as from the command line with --play, from the start
			playReplay: (string filename){
				replayOptions.playbackFilename=filename;
				replayOptions.continueFrame=0;
				replayOptions.host=false; // (with --host=0)
				startLobby(replayOptions);
				return true;
			},
			// multiplayer (forms mply and tcpi): the lobby opens without a map
			startLocalGame: (){
				if(campaignPending) return startPendingCampaign(false);
				setMultiplayerConnection(options.host); // (with --host=0 as host that accepts observers)
				multiplayerOptions.lobby=true; // (a local game stops in the lobby, computer players can be added)
				multiplayerOptions.numSlots=max(multiplayerOptions.numSlots,2); // (TODO: from the map once it can be chosen in the lobby)
				startLobby(*nextMultiplayerOptions(),continuation);
				return true;
			},
			hostGame: (){
				if(campaignPending) return startPendingCampaign(true);
				if(!multiplayerOptions.host) multiplayerOptions.numSlots=2; // (as --host)
				setMultiplayerConnection(true);
				startLobby(*nextMultiplayerOptions(),continuation);
				return true;
			},
			joinGame: (string address){
				if(joiningLobby||lobby) return false;
				setMultiplayerConnection(false);
				return joinFromMainMenu(address,multiplayerOptions);
			},
			cancelJoin: (){
				abortJoining(*activeOptions);
				if(!lobby) return;
				// already joined, but the lobby is not shown yet (e.g. the map is on its way): leave it, otherwise this player stays in the
				// lobby of the others and cannot join another one
				if(lobby.network) lobby.network.shutdown();
				lobby=null;
				B.setLobbyNetwork(null,-1);
				B.setRestartGame(null,null);
			},
			// "Play From Here" in the game menu of a replay (also if it was started from the command line): the main menu opens, and the
			// multiplayer game that is created next continues the recording from the frame that the replay has reached
			canContinueReplay: ()=>lobby&&lobby.playback&&Continuation!B.possible(B.state),
			continueReplay: (){
				continuation=new Continuation!B(lobby.playback,B.state);
				scenarioMap=null;
				mainMenu=true;
			},
			cancelContinuation: (){ continuation=null; },
			// Internet: a dedicated server (see internet.d), its games are joined (and hosted) through it
			connectInternet: options.server.length?(){
				import secure: KeyPair;
				auto useZerotier=!!options.zerotierNetwork;
				auto login=ServerLogin.parse(options.server,useZerotier,KeyPair.fromFile(options.playerKey),options.serverKeys);
				return new InternetSession(login,options.commit,multiplayerName,options.replayFolder);
			}:null,
			joinInternetGame: (InternetSession session,bool created){
				if(joiningLobby||lobby) return false;
				auto login=session.login;
				login.ticket=session.takeTicket();
				if(created&&campaignPending){ // (the game was created for the next mission of the campaign)
					campaign.rules.multiplayer=campaign.rules.server=true;
					setCampaignMission();
					campaignOptions.name=session.nickname; // (the wizard keeps its name, see initCampaignGame)
					return joinFromMainMenu(login.host,campaignOptions,login,campaign);
				}
				setMultiplayerConnection(false);
				multiplayerOptions.name=session.nickname;
				if(!options.host) multiplayerOptions.numSlots=2; // (if this player hosts the game, as --host)
				if(!created&&scenarioMap) return joinFromMainMenu(login.host,multiplayerOptions,login); // (a game of another player)
				return joinFromMainMenu(login.host,*nextMultiplayerOptions(true),login,null,continuation);
			},
			// the game of this player for the list of the server
			reportInternetGame: (InternetSession session){
				if(!lobby||!lobby.network||!lobby.network.isHost||!lobby.serverLogin.ticket.length) return;
				import std.path: baseName, stripExtension;
				import network: isConnectedStatus;
				int players=0, slots=lobby.data.gameSlots;
				if(!slots&&B.state) slots=to!int(B.state.slots.length); // (this player joined the running game)
				foreach(ref player;lobby.network.players.data) if(player.wantsToControlState&&isConnectedStatus(player.status)) players++;
				session.reportGame(activeOptions.map.replace("\\","/").baseName.stripExtension,players,slots,lobby.gameStarting);
				if(B.controller&&B.controller.hasStarted){
					auto wanted=lobby.data.settings.saveReplay&&!lobby.data.replayDeclined.length;
					replaySender.step(session,B.state,B.controller.views,B.controller.arrivals,B.controller.players,B.controller.hostSince,wanted);
				}
			},
			leaveInternetGame: (InternetSession session){
				if(lobby&&lobby.network&&lobby.network.isHost) replaySender.finish(session,B.state,B.controller?B.controller.views:null,B.controller?B.controller.arrivals:null,B.controller?B.controller.players:null);
				replaySender=ReplaySender!B.init;
			},
			// back to the main menu (Cancel in the lobby, the host left, end of the game, Exit): the game is discarded
			leaveGame: &discardGame,
		};
		if(mainMenu) B.openMainMenu(actions);
		else B.setReplayMenuActions(actions);
		if(mainMenu&&options.campaignWizard.length){
			SavedWiz saved;
			try saved=loadWiz(options.campaignWizard);
			catch(Exception e){
				stderr.writefln!"error: cannot read the saved wizard '%s' (%s)"(options.campaignWizard,e.msg);
				return 1;
			}
			B.startCampaign(saved);
		}
	}
	if(!mainMenu){
		if(!options.noMap||options.host||options.joinIP!="") startLobby(options);
		else B.scene.fpview.active=true;
	}

	if(auto r=applyLateSettings!B(args,options)) return r;

	/+scope(exit){
		foreach(frame,ref inFrame;B.state.commands.data){
			writeln(frame,": ", inFrame.data.map!((ref c)=>text("(",c.side,",",c.id,",",c.type,")")).joiner(","));
			stdout.flush();
		}
	}+/
	void shutdown(){
		scope(exit) if(lobby&&lobby.network) lobby.network.shutdown(); // (also if the game has not started yet)
		scope(exit) abortJoining(*activeOptions); // (quit while joining from the main menu)
		scope(exit) B.releaseMouse();
		if(B.controller&&B.controller.recording){
			B.controller.recording.finalize(B.state.commands);
			writeln("saving recording to '",activeOptions.recordingFilename,"'");
			B.controller.recording.save(activeOptions.recordingFilename,activeOptions.compressRecording);
		}
	}
	version(WebAssembly){
		import web_platform: onQuit;
		onQuit=&shutdown; // (B.run does not return, the browser runs the main loop)
	}else scope(exit) shutdown();
	GC.collect();
	collectedAt=GC.allocatedInCurrentThread;
	if(options.lowmem) GC.enable();
	B.run();
	return 0;
}

// new recording file in --record-folder=folder[:tag]: [tag-]date-time.rcp
string recordingFilenameInFolder(string recordingFolder){
	import replaylist: recordingFolderPath,recordingTag;
	auto tag=recordingTag(recordingFolder);
	recordingFolder=recordingFolderPath(recordingFolder);
	auto recordingName="";
	if(tag.length){
		recordingName~=tag;
		recordingName~='-';
	}
	import std.datetime, std.utf;
	recordingName~=Clock.currTime.toISOExtString.byChar.until('.').text.replace('T','-').replace(':','-');
	import std.path:buildPath;
	import std.file:exists;
	auto result=buildPath(recordingFolder,recordingName~".rcp");
	for(int i=2;exists(result);i++) result=buildPath(recordingFolder,text(recordingName,"-",i,".rcp")); // (e.g. a restart in the same second)
	return result;
}

// name.rcp -> name-<number>.rcp
string numberedRecordingFilename(string filename,int number){
	import std.path:extension,stripExtension;
	auto ext=filename.extension;
	if(!ext.length) ext=".rcp";
	return text(filename.stripExtension,"-",number,ext);
}

int main(string[] args){
	int r;
	version(Windows){
		import core.sys.windows.windows;
		SetConsoleOutputCP(CP_UTF8);
		import core.stdc.stdlib:system;
		try r=run(args);
		catch(Throwable e){
			writeln(e.toString());
			system("pause");
			return 1;
		}
		if(r) system("pause");
	}else r=run(args);
	return r;
}
