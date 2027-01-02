// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

import dagon;
import translation: translated;
import dynamiclighting : DynamicLighting;
import dlib.math.portable;
import options,util;
import std.stdio;
import std.algorithm, std.range, std.exception, std.typecons, std.conv;
import core.time: Duration, seconds, msecs, MonoTime;

import lobby;
import sacobject, sacspell, mrmm, nttData, sacmap, levl, state, form, sacform, controller, network;
import sxsk : gpuSkinning;
import renderer,audioBackend;
import audio: setListenerGain, setListenerMuted, audioDevices, currentAudioDevice, reopenAudioDevice;
import frameprof;
import loading: loadingStatus, loadingScreenSample;
import bots.shiny: SideType;
import mods : activeMods;
import saxs : Saxs;
import menutunnel : MenuTunnelRenderer;
import ritualcloud : RitualCloudBackend;
import beaconbeam : BeaconBeamBackend;
import cutout : uploadCutoutLevels;
import buildingportal : BuildingPortalBackend;
import weatherbackend : WeatherBackend;
import engineoptions;
import campaignoptions;
import replaylist;
import flashlimiter : FlashLimiter;
import internet: InternetSession,ServerGame;
import hotkeys_;
import wiz: SavedWiz;
import campaign: CampaignRules, MissionResult;
import commandhistory: CommandHistory, commandHistoryFile;
import playerview: InterpolatedView,PlayerView,ViewAnchor,ViewMouse;
import savegame: SaveInfo;

// actions of the main menu, provided by the application (app.d)
struct MainMenuActions{
	bool delegate(int number) startTutorial; // tutorial 1 to 3 of the original (Maps/Tutorial/(TU0n).SCP), returns whether it starts
	bool delegate(string map) startScenario; // a map of the scenario screen (maps/Scenario), returns whether it starts
	bool wizardGiven; // the settings have the name and the wizard of the player (--name with --wizard or --random-wizard): multiplayer does not ask for them
	void delegate(SavedWiz saved,bool multiplayer) chooseWizard; // the wizard for the games that are started next (multiplayer or scenarios)
	// campaign, see campaign.d
	// starts the level at which the wizard is, returns whether it starts. CampaignRules.multiplayer: the next multiplayer game that is
	// created (startLocalGame, hostGame, joinInternetGame) is the lobby of its mission, and the missions after it follow in the same way
	bool delegate(SavedWiz saved,CampaignRules rules) startCampaign;
	bool delegate() campaignPending; // whether the next multiplayer game that is created is the lobby of a campaign mission
	void delegate() cancelCampaign; // (then it is a normal game)
	bool delegate() startCampaignMission; // the mission found by campaignNext
	bool delegate() campaignActive;
	void delegate(MissionResult result) campaignResult; // the mission is over (the state of the game is still available)
	bool delegate(int choice,string filename) campaignNext; // looks for the next mission, false: end of the campaign
	bool delegate() campaignHasLobby; // the mission was started from a lobby
	bool delegate() campaignRepeat; // after a defeat: the same mission is next
	bool delegate(string filename) playReplay; // Load Game, Replays: a recorded game, returns whether it starts
	// multiplayer: the lobby (without a map), returns whether it starts
	bool delegate() startLocalGame; // local game (computer players)
	bool delegate() hostGame; // TCP/IP: create a game
	bool delegate(string address) joinGame; // TCP/IP: join the game at this address (empty: as --join), see setMainMenuJoinStatus
	void delegate() cancelJoin; // (while joining)
	// a replay: the multiplayer game that is started next continues the recording from the frame that the replay has reached
	bool delegate() canContinueReplay;
	void delegate() continueReplay; // (then the replay is left)
	void delegate() cancelContinuation; // the next game is a new one
	// Internet: a dedicated server (see internet.d), null if none is configured
	InternetSession delegate() connectInternet;
	bool delegate(InternetSession session,bool created) joinInternetGame; // the game that the server has given a ticket for, as joinGame (created: by this player)
	void delegate(InternetSession session) reportInternetGame; // (each frame during a game)
	void delegate(InternetSession session) leaveInternetGame; // (before leaveGame)
	void delegate() leaveGame; // back to the main menu: the application discards the game or lobby (saving its recording)
}
// Save Game and Load Game (see savegame.d), provided by the application, also for games from the command line
struct SaveActions{
	bool delegate() canSave; // (whether the current game can be saved now)
	bool delegate(string filename,ubyte[] thumbnail) save; // returns whether the game was saved
	bool delegate(ref SaveInfo info) canLoad; // (a saved game that can be read)
	void delegate() discardGame; // (the current one, as MainMenuActions.leaveGame)
	bool delegate(string filename,ref SaveInfo info) load; // returns whether the game starts
}
// main menu, form Gjoi: progress of joining a game (the lobby is shown once joined)
enum MainMenuJoinStatus{
	finding, // (the address was left empty: looking for a game on the local network)
	joining,
	nextMission, // (the host of a campaign has left the game: waiting for its next lobby, see SacScene.followCampaign)
	joined,
	failed,
	startFailed, // (not joining: a game started from the main menu could not be started, see DagonBackend.startFailed)
	aborted, // (not joining: a running game was aborted, see SacScene.abortGame)
}

// gamma correction (Options, graphics: Gamma Correction): the original sets the display's gamma to the slider value (Sacrifice.exe
// 0x40ca25: 0.001*value), with 1.3 as the default; the image of sacengine corresponds to that default, so the colors (after the
// other filters) are raised to the power 1.3/gamma
final class GammaFilter: PostFilter{
	float exponent=1.0f;
	GLint exponentLoc;
	this(Owner o){
		super(null,null,o);
		exponentLoc=glGetUniformLocation(shaderProgram,"exponent");
	}
	override string fragmentShader(){
		return q{
			#version 330 core
			precision highp float;
			uniform sampler2D fbColor;
			uniform float exponent;
			in vec2 texCoord;
			out vec4 frag_color;
			void main(){
				vec3 color=texture(fbColor,texCoord).rgb;
				frag_color=vec4(pow(max(color,vec3(0.0)),vec3(exponent)),1.0);
			}
		};
	}
	override void bind(RenderingContext* rc){
		super.bind(rc);
		glUniform1f(exponentLoc,exponent);
	}
}

// texture filtering (Options, graphics: Texture Filtering Mode; point, bilinear or trilinear as in the original) of the textures of
// the world (terrain, sky, models, widgets, effects), not of the interface (forms, fonts, HUD, icons, see makeInterfaceTexture).
// It is set when the texture is bound (as dagon's Texture.bind sets its minification filter), so a change applies at once
final class WorldTexture: Texture{
	static TextureFilterMode filter=TextureFilterMode.trilinear;
	this(Owner o){ super(o); }
	override void bind(){
		if(glIsTexture(tex)) glBindTexture(GL_TEXTURE_2D,tex);
		// (useMipmapFiltering=false: only the first level, as with dagon's Texture)
		final switch(filter){
			case TextureFilterMode.point:
				glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MIN_FILTER,useMipmapFiltering?GL_NEAREST_MIPMAP_NEAREST:GL_NEAREST);
				glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MAG_FILTER,GL_NEAREST);
				break;
			case TextureFilterMode.bilinear:
				glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MIN_FILTER,useMipmapFiltering?GL_LINEAR_MIPMAP_NEAREST:GL_LINEAR);
				glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MAG_FILTER,GL_LINEAR);
				break;
			case TextureFilterMode.trilinear:
				glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MIN_FILTER,useMipmapFiltering?GL_LINEAR_MIPMAP_LINEAR:GL_LINEAR);
				glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MAG_FILTER,GL_LINEAR);
				break;
		}
	}
	override void unbind(){ glBindTexture(GL_TEXTURE_2D,0); }
}

// Textures of the same size in one GL_TEXTURE_2D_ARRAY (the terrain, see TerrainBackend2), sampled as the WorldTextures
// they replace: RGBA8, mirrored repeat, mipmaps and the texture filtering option. The mipmaps of changed layers are
// generated before the next bind.
final class WorldTextureArray: Owner{
	GLuint tex;
	int width,height,numLayers;
	private bool mipmapsDirty=true;
	this(Owner o,int width,int height,int numLayers){
		super(o);
		this.width=width;
		this.height=height;
		this.numLayers=numLayers;
		glGenTextures(1,&tex);
		glBindTexture(GL_TEXTURE_2D_ARRAY,tex);
		glTexParameteri(GL_TEXTURE_2D_ARRAY,GL_TEXTURE_WRAP_S,GL_MIRRORED_REPEAT);
		glTexParameteri(GL_TEXTURE_2D_ARRAY,GL_TEXTURE_WRAP_T,GL_MIRRORED_REPEAT);
		glTexParameteri(GL_TEXTURE_2D_ARRAY,GL_TEXTURE_MAG_FILTER,GL_LINEAR);
		glTexParameteri(GL_TEXTURE_2D_ARRAY,GL_TEXTURE_MIN_FILTER,GL_LINEAR_MIPMAP_LINEAR);
		glTexImage3D(GL_TEXTURE_2D_ARRAY,0,GL_RGBA8,width,height,numLayers,0,GL_RGBA,GL_UNSIGNED_BYTE,null);
		glBindTexture(GL_TEXTURE_2D_ARRAY,0);
	}
	~this(){ glDeleteTextures(1,&tex); }
	private ubyte[] scratch; // (RGBA8 data of a layer)
	// an RGB8 or RGBA8 image of the size of the array
	void setLayer(int layer,SuperImage image){
		enforce(0<=layer&&layer<numLayers&&image.width==width&&image.height==height);
		auto data=image.data;
		if(image.pixelFormat==PixelFormat.RGBA8){
			enforce(data.length>=4*width*height);
		}else{
			enforce(image.pixelFormat==PixelFormat.RGB8&&data.length>=3*width*height,"unsupported texture format");
			scratch.length=4*width*height; // (uses GC once per size)
			foreach(k;0..width*height){
				scratch[4*k..4*k+3]=data[3*k..3*k+3];
				scratch[4*k+3]=255;
			}
			data=scratch;
		}
		glBindTexture(GL_TEXTURE_2D_ARRAY,tex);
		glTexSubImage3D(GL_TEXTURE_2D_ARRAY,0,0,0,layer,width,height,1,GL_RGBA,GL_UNSIGNED_BYTE,data.ptr);
		glBindTexture(GL_TEXTURE_2D_ARRAY,0);
		mipmapsDirty=true;
	}
	void bind(){
		glBindTexture(GL_TEXTURE_2D_ARRAY,tex);
		if(mipmapsDirty){
			glGenerateMipmap(GL_TEXTURE_2D_ARRAY);
			mipmapsDirty=false;
		}
		final switch(WorldTexture.filter){ // (as WorldTexture.bind)
			case TextureFilterMode.point:
				glTexParameteri(GL_TEXTURE_2D_ARRAY,GL_TEXTURE_MIN_FILTER,GL_NEAREST_MIPMAP_NEAREST);
				glTexParameteri(GL_TEXTURE_2D_ARRAY,GL_TEXTURE_MAG_FILTER,GL_NEAREST);
				break;
			case TextureFilterMode.bilinear:
				glTexParameteri(GL_TEXTURE_2D_ARRAY,GL_TEXTURE_MIN_FILTER,GL_LINEAR_MIPMAP_NEAREST);
				glTexParameteri(GL_TEXTURE_2D_ARRAY,GL_TEXTURE_MAG_FILTER,GL_LINEAR);
				break;
			case TextureFilterMode.trilinear:
				glTexParameteri(GL_TEXTURE_2D_ARRAY,GL_TEXTURE_MIN_FILTER,GL_LINEAR_MIPMAP_LINEAR);
				glTexParameteri(GL_TEXTURE_2D_ARRAY,GL_TEXTURE_MAG_FILTER,GL_LINEAR);
				break;
		}
	}
	void unbind(){ glBindTexture(GL_TEXTURE_2D_ARRAY,0); }
}

final class SacScene: Scene{
	//OBJAsset aOBJ;
	//Texture txta;
	Options options;
	this(SceneManager smngr, Options options){
		super(max(1,options.width), max(1,options.height), options.scale, options.aspectDistortion, smngr);
		this.shadowMapResolution=options.shadowMapResolution;
		this.options=options;
		savedOptions=options;
		appliedTextFolder=options.textFolder;
		appliedVoiceFolder=options.voiceFolder;
		if(options.persistCommandHistory) commandHistory.persist(commandHistoryFile);
		if(options.volume!=0.0f) initializeAudio();
	}
	FirstPersonView2 fpview;
	override void onAssetsRequest(){
		//aOBJ = addOBJAsset("../jman.obj");
		//txta = New!Texture(null);// TODO: why?
		//txta.image = loadTXTR("extracted/jamesmod/JMOD.WAD!/modl.FLDR/jman.MRMC/M001.TXTR");
		//txta.createFromImage(txta.image);
	}
	GameState!DagonBackend state;
	util.Array!(SacFormState!DagonBackend) forms;

	Controller!DagonBackend controller;
	DynamicArray!(SacObject!DagonBackend) sacs;
	RenderInfo!DagonBackend info;
	alias MouseStatus=Mouse!DagonBackend.Status;
	alias MouseLocation=Mouse!DagonBackend.Location;
	@property ref int renderSlot(){ return info.renderSlot; }
	@property ref int renderSide(){ return info.renderSide; }
	@property ref float hudScaling(){ return info.hudScaling; }
	@property ref int hudSoulFrame(){ return info.hudSoulFrame; }
	@property ref Mouse!DagonBackend mouse(){ return info.mouse; }
	@property ref Camera camera(){ return info.camera; }
	@property ref float screenScaling(){ return info.screenScaling; }
	@property ref SpellType spellbookTab(){ return info.spellbookTab; }
	Renderer!DagonBackend renderer;
	DynamicLighting dynamicLighting;
	bool hdrActive=false; // (options.enableHdr for the lighting of the map, see setupMapEnvironment)
	void switchSpellbookTab(SpellType newTab){
		if(spellbookTab==newTab||spellListHidden) return;
		if(audio) audio.playSound("okub");
		spellbookTab=newTab;
	}
	void spellAdvisorHelpSpeech(SpellStatus status){
		if(!options.advisorHelpSpeech) return;
		auto priority=DialogPriority.advisorAnnoy;
		char[4] tag;
		final switch(status) with(AdvisorHelpSound){
			case SpellStatus.inexistent: return;
			case SpellStatus.disabled: return;
			case SpellStatus.invalidTarget: tag=invalidTarget; break;
			case SpellStatus.lowOnMana:
				advisorCooldowns.lowOnManaCooldown=state.current.frame+advisorCooldowns.lowOnManaCooldownFrames;
				tag=lowOnMana;
				break;
			case SpellStatus.mustBeNearBuilding: return; // (missing)
			case SpellStatus.mustBeNearEnemyAltar: tag=mustBeNearEnemyAltar; break;
			case SpellStatus.mustBeConnectedToConversion: return; // (missing)
			case SpellStatus.needMoreSouls: tag=needMoreSouls; break;
			case SpellStatus.outOfRange: tag=outOfRange; break;
			case SpellStatus.notReady: tag=notReady; break;
			case SpellStatus.ready: return;
		}
		if(audio) audio.queueDialogSound(tag,priority);
	}
	bool castSpell(SacSpell!DagonBackend spell,Target target,bool playAudio=true){
		switchSpellbookTab(spell.type);
		if(!renderer.spellbookVisible(state.current,info)) return false;
		auto status=state.current.spellStatus!false(camera.target,spell,OrderTarget(target));
		if(status!=SpellStatus.ready){
			if(playAudio) spellAdvisorHelpSpeech(status);
			return false;
		}
		controller.addCommand(Command!DagonBackend(renderSide,camera.target,spell,target));
		return true;
	}
	bool castSpell(char[4] tag,Target target,bool playAudio=true){
		return castSpell(SacSpell!DagonBackend.get(tag),target,playAudio);
	}
	void playCommandAppliedSound(){
		import std.random:uniform; // TODO: put selected spells in game state?
		auto whichClick=uniform(0,2);
		if(audio) audio.playSound(commandAppliedSoundTags[whichClick]);
	}
	void playMenuActionSound(){
		import std.random:uniform;
		auto whichSound=uniform(0,4);
		if(audio) audio.playSound(menuActionSoundTags[whichSound]);
	}
	// sound of a form element that is used, as chosen by the form handlers of the original ("clik": menu1-4.wav, "back":
	// menuback1.wav, see SFX_.WAD ifac.SSET; the in-game variants there are not used by Sacrifice.exe)
	enum FormSound{ none, click, back }
	static FormSound formElementSound(char[4] form,char[4] id){
		switch(form){
			case "magq": return id=="__ko"?FormSound.none:FormSound.back; // quit? (0x40fac0: OK ends the program, Cancel goes back)
			case "cniw","rniw","esol","nsol": return FormSound.click; // end of the game (0x450f70)
			case "mmus": return FormSound.click; // summary (0x470f80)
			case "p1_g": if(id=="__ko") return FormSound.back; break; // scenario screen (0x4a5427): Start too
			case "jbom","tsih": return FormSound.click;
			case "stpo","tlfd","fvrp","evrp": return FormSound.click; // Options in the main menu (0x40d080, 0x40e820): Main Menu too
			case "oggi": return FormSound.click; // graphics in the game (0x4508f5) // mission objectives (0x47e2e0), speech history (0x474a00): Resume too
			case gameEngineOptionsFormTag: return FormSound.click; // (Engine Options in the game, as graphics)
			case "poki": return FormSound.click; // keyboard in the game (0x4508f5)
			case "tcbk","dnbn": return id=="yeki"?FormSound.back:FormSound.click; // press a key, choose a command: Cancel (0x40e458)
			case "?rbk": return FormSound.none; // reset to default? (0x40e7b0)
			default: break;
		}
		switch(id){
			case "unem","tiuq","lcnc","trba","onus","TNOD": return FormSound.back; // menu, quit, cancel, abort, do not surrender, do not boot
			default: return FormSound.click;
		}
	}
	void playFormSound(FormSound sound){
		final switch(sound){
			case FormSound.none: break;
			case FormSound.click: playMenuActionSound(); break;
			case FormSound.back: if(audio) audio.playSound("kabM"); break; // Mbak
		}
	}
	void playFormElementSound(int formIndex,int elementIndex){
		if(formIndex<0||formIndex>=forms.length||elementIndex<0||elementIndex>=forms[formIndex].elements.length) return;
		if(isEndForm(forms[formIndex].sacForm.tag)&&endFormAction!="\0\0\0\0") return; // (the screen fades out, further clicks do nothing)
		playFormSound(formElementSound(forms[formIndex].sacForm.tag,forms[formIndex].elements[elementIndex].id));
	}
	// a trigger has hidden the list of spells, e.g. in the ethereal realm: the hotkeys of spells and tabs do nothing (0x46207c and others)
	bool spellListHidden(){ return state&&state.current.trig.hiddenInterfaceElements&TriggerInterfaceBit.spellList; }
	bool selectSpell(SacSpell!DagonBackend newSpell,bool playAudio=true){
		if(spellListHidden) return false;
		switchSpellbookTab(newSpell.type);
		if(!renderer.spellbookVisible(state.current,info)) return false;
		if(mouse.status==MouseStatus.icon){
			if(mouse.icon==MouseIcon.spell&&mouse.spell is newSpell) return false;
			if(playAudio&&audio) audio.playSound("kabI");
		}
		auto status=state.current.spellStatus!true(camera.target,newSpell);
		if(status==SpellStatus.disabled && playAudio) playCommandAppliedSound();
		if(status!=SpellStatus.ready){
			if(playAudio) spellAdvisorHelpSpeech(status);
			return false;
		}
		if(newSpell.requiresTarget){
			playCommandAppliedSound();
			if(playAudio) playCommandAppliedSound();
			mouse.status=MouseStatus.icon;
			mouse.icon=MouseIcon.spell;
			mouse.spell=newSpell;
			return true;
		}else{
			mouse.status=MouseStatus.standard;
			return castSpell(newSpell,Target.init);
		}
	}
	bool selectSpell(char[4] tag,bool playAudio=true){
		return selectSpell(SacSpell!DagonBackend.get(tag),playAudio);
	}
	bool selectSpell(SpellType tab,int index,bool playAudio=true){
		if(!renderer.spellbookVisible(state.current,info)) return false;
		// auto spells=state.current.getSpells(camera.target).filter!(x=>x.spell.type==tab);
		auto fltr=closure!((x,tab)=>x.spell.type==tab)(tab);
		auto spells=state.current.getSpells(camera.target).filterf(fltr);
		foreach(i,entry;enumerate(spells)) if(i==index) return selectSpell(entry.spell,playAudio);
		return false;
	}
	bool useAbility(SacSpell!DagonBackend ability,Target target,CommandQueueing queueing,bool playAudio=true){
		auto status=state.current.abilityStatus!false(renderSide,ability,OrderTarget(target));
		if(status!=SpellStatus.ready){
			if(playAudio) spellAdvisorHelpSpeech(status);
			return false;
		}
		if(queueing==CommandQueueing.none) queueing=CommandQueueing.pre;
		controller.addCommand(Command!DagonBackend(renderSide,ability,target),queueing);
		return true;
	}
	bool useAbility(char[4] tag,Target target,CommandQueueing queueing,bool playAudio=true){
		return useAbility(SacSpell!DagonBackend.get(tag),target,queueing,playAudio);
	}
	bool selectAbility(SacSpell!DagonBackend newAbility,CommandQueueing queueing,bool playAudio=true){
		if(renderSide==-1) return false;
		auto status=state.current.abilityStatus!true(renderSide,newAbility);
		if(status!=SpellStatus.ready){
			if(playAudio) spellAdvisorHelpSpeech(status);
			return false;
		}
		if(newAbility.requiresTarget){
			if(mouse.status==MouseStatus.icon){
				if(mouse.icon==MouseIcon.ability&&mouse.spell is newAbility) return false;
				if(playAudio&&audio) audio.playSound("kabI");
			}
			import std.random:uniform; // TODO: put selected spells in game state?
			auto whichClick=uniform(0,2);
			if(playAudio&&audio) audio.playSound(commandAppliedSoundTags[whichClick]);
			mouse.status=MouseStatus.icon;
			mouse.icon=MouseIcon.ability;
			mouse.spell=newAbility;
			return true;
		}else{
			return useAbility(newAbility,Target.init,queueing);
		}
	}
	void selectAbility(CommandQueueing queueing,bool playAudio=true){
		auto ability=renderer.renderedSelection.ability(state.current);
		if(!ability) return;
		selectAbility(ability,queueing,playAudio);
	}


	// the game does not go back before this frame (replays: -1)
	@property int finalFrame(){ return replay?-1:state.committedFrame; }

	override void renderShadowCastingEntities3D(RenderingContext* rc){
		scope(exit) frameprof.markRender("shadow");
		super.renderShadowCastingEntities3D(rc);
		if(!state) return;
		typeof(renderer).R3DOpt r3dopt={enableWidgets: options.enableWidgets, enableBloodStains: options.enableBloodStains, enableScars: options.enableScars, maxScarTextures: options.maxScarTextures, committedFrame: finalFrame, enableHdr: hdrActive, enableWeather: options.enableWeather};
		renderer.renderShadowCastingEntities3D(r3dopt,state.current,info,rc);
		foreach(mod;activeMods) mod.drawShadowCasters(this,rc);
	}

	override void renderOpaqueEntities3D(RenderingContext* rc){
		scope(exit) frameprof.markRender("opaque");
		if(options.testRenderDelay){
			static bool delayed=false;
			if(!delayed){
				delayed=true;
				import core.thread;
				Thread.sleep(2.seconds);
			}
		}
		super.renderOpaqueEntities3D(rc);
		if(!state) return;
		typeof(renderer).R3DOpt r3dopt={enableWidgets: options.enableWidgets, enableBloodStains: options.enableBloodStains, enableScars: options.enableScars, maxScarTextures: options.maxScarTextures, committedFrame: finalFrame, enableHdr: hdrActive, enableWeather: options.enableWeather};
		renderer.renderOpaqueEntities3D(r3dopt,state.current,info,rc);
		foreach(mod;activeMods) mod.drawOpaque(this,rc);
	}
	void updateWeatherEnvironment(){
		if(state) renderer.updateWeather(state.current.weather,options.enableWeather,options.enableFog);
	}
	override void renderTransparentEntities3D(RenderingContext* rc){
		scope(exit) frameprof.markRender("transparent");
		super.renderTransparentEntities3D(rc);
		if(!state) return;
		typeof(renderer).R3DOpt r3dopt={enableWidgets: options.enableWidgets, enableBloodStains: options.enableBloodStains, enableScars: options.enableScars, maxScarTextures: options.maxScarTextures, committedFrame: finalFrame, enableHdr: hdrActive, enableWeather: options.enableWeather};
		renderer.renderTransparentEntities3D(r3dopt,state.current,info,rc);
		foreach(mod;activeMods) mod.drawTransparent(this,rc);
	}
	override void renderEntities2D(RenderingContext* rc){
		scope(exit) frameprof.markRender("hud");
		super.renderEntities2D(rc);
		if(thumbnailRequested) takeThumbnail();
		updateMouse();
		info.fps=eventManager.fps;
		info.textCursorVisible=textCursorVisible;
		info.statusLabel=null;
		foreach(mod;activeMods) if(auto label=mod.statusLabel(this)){ info.statusLabel=label; break; }
		info.loadingScreenVisible=loadingScreenVisible();
		info.frame=options.showFrame&&state&&!info.loadingScreenVisible?state.currentFrame:-1;
		info.gameBlackedOut=loadingStatus.initializingGame||!state&&(lobbyNetwork||lobbyVisible||mainMenuOpen)||startBlackout(); // (also while waiting for the game start)
		info.startFade=startFade;
		info.menuTunnelVisible=(mainMenuOpen&&!optionsFormOpen||options.lobbyTunnel&&lobbyVisible)&&!state&&!info.loadingScreenVisible; // (Sacrifice.exe 0x40fb60: not in the lobby and in Options)
		info.topFormModal=dialogOpen; // (also the keyboard's dialogs in the game)
		info.screenFade=screenFade;
		updateReplayBar();
		info.loadingProgress=loadingStatus.progress;
		info.loadingMapFolder=loadingStatus.mapFolder;
		updateLobbyForm();
		updateSynchronizationRows();
		info.resynchProgress=controller&&controller.network?controller.network.resynchProgress():float.nan;
		{ // at most one of the forms that show a progress, e.g. for a player who comes back to a running game
			import std.math: isNaN;
			if(info.loadingScreenVisible) info.resynchProgress=float.nan;
			else if(!isNaN(info.resynchProgress)){
				if(info.synchronizationRows.data.any!((ref row)=>row.name.length&&row.progress<1.0f)) info.resynchProgress=float.nan; // (someone is still loading)
				else info.synchronizationRows.length=0;
			}
		}
		info.startCountdownProgress=controller&&controller.network?controller.network.startCountdownProgress():float.nan;
		typeof(renderer).R2DOpt r2dopt={cursorSize: options.cursorSize,
			objectivesOverlay: options.objectivesOverlay,
			dismissedTipSide: triggerDismissedTipSide,
			dismissedTipStartTick: triggerDismissedTipStartTick,
			dismissedTipText: triggerDismissedTipText};
		auto networkState=controller?controller.sidechannel:null;
		renderer.renderEntities2D(r2dopt,state?state.current:null,networkState,forms.data,info,rc);
	}

	void setState(GameState!DagonBackend state)in{
		//assert(this.state is null);
	}do{
		this.state=state;
		renderer.selectionFrame=-1;
		renderer.renderedSelection=CreatureGroup.init;
		numSlowFrames=-1;
		renderer.loadGodFilms(state?state.current.triggers:null);
		deferredEnvPass.landFloorTexture=0;
		deferredEnvPass.landTintTexture=0;
		if(state){
			setupMapEnvironment();
			deferredEnvPass.landFloorTexture=state.current.map.lightFloor.tex;
			deferredEnvPass.landTintTexture=state.current.map.color.tex;
			auto landEnv=&state.current.map.envi;
			deferredEnvPass.landSpecular=Vector3f(landEnv.specularityRed/255.0f,
				landEnv.specularityGreen/255.0f,landEnv.specularityBlue/255.0f)*max(0.0f,landEnv.landscapeSpecularity);
			deferredEnvPass.landGloss=landEnv.landscapeGlossiness;
			deferredEnvPass.landShadow=landEnv.shadowStrength;
			if(audio) audio.setTileset(state.current.map.tileset);
			mapThemePending=true; // (the map music starts once the map is visible, see startMapTheme)
			startFade=1.0f;
			startFadeTime=-1.0f;
		}
		foreach(mod;activeMods) mod.stateChanged(this);
	}

	// lighting of the map (also when HDR lighting is switched in Engine Options during the game)
	void setupMapEnvironment(){
		hdrActive=deferredEnvPass.enableHdr=terrainMaterialBackend.enableHdr=options.enableHdr;
		// lava glows; --hdr: with the energy of the lava plume of Volcano (see createVolcanoLava), otherwise less, in the
		// color of the light of its tiles (255, 160, 225, see prepareLandLighting), so that it stays orange
		auto orangeLava=3.0f*Vector3f(1.0f,0.63f,0.88f);
		terrainMaterialBackend.lavaEnergy=options.enableHdr?Vector3f(10.0f,10.0f,10.0f):orangeLava;
		minimapMaterialBackend.lavaEnergy=orangeLava; // (also with --hdr: the yellow lines of the field of view would not be visible on yellow lava)
		if(!state) return;
		auto map=state.current.map;
		Renderer!DagonBackend.EnvOpt envOpt={sunFactor: options.sunFactor,
		                                     ambientFactor: options.ambientFactor,
		                                     enableFog: options.enableFog,
		                                     enableHdr: options.enableHdr};
		renderer.setupEnvironment(envOpt,map);
		if(map.material) DagonBackend.setTerrainMaterial(map.material,map,options.enableHdr);
	}

	// the music of the map starts when the map is shown: once the game has started (not while the loading screen
	// still holds the start because its sample is playing, or while waiting for the other players)
	bool mapThemePending=false;
	// the map is shown (the game has started; without a controller: the loading screen is gone)
	bool mapShown(){ return state&&(controller?controller.hasStarted:!loadingScreenVisible()); }
	// original (0x452e89): a game starts with 10 black frames, then the screen becomes clear in a second. This begins when the map
	// is shown, so that it is visible while waiting for the other players and during the countdown. With triggers, it begins with
	// the first tick, as it hides what they set up (see trig_state.startFade). Not for games that are continued or that this player rejoins
	float startFade=0.0f;
	float startFadeTime=-1.0f; // (in seconds, negative: has not begun)
	bool startBlackout(){
		if(!state||state.current.frame) return false;
		return controller&&controller.lateJoining; // (the state of the running game has not arrived yet)
	}
	void updateStartFade(Duration dt){
		if(startFade<=0.0f||!mapShown()||startBlackout()) return;
		enum blackTime=10.0f/updateFPS;
		if(startFadeTime<0.0f) startFadeTime=state.current.frame>10?blackTime+1.0f:0.0f;
		else startFadeTime+=min(dt.total!"hnsecs"*1e-7f,0.25f);
		startFade=clamp(1.0f-(startFadeTime-blackTime),0.0f,1.0f);
	}
	void startMapTheme(){
		if(!mapThemePending||!mapShown()) return;
		mapThemePending=false;
		if(audio&&audio.nextTheme==Theme.none) audio.switchTheme(Theme.normal); // (after the lobby music)
	}

	void setController(Controller!DagonBackend controller)in{
		assert(this.state!is null&&this.state is controller.state);
	}do{
		if(controller.controlledSlot!=-1){
			renderSlot=controller.controlledSlot;
			renderSide=controller.controlledSide;
		}
		wasPlaying=controller.controlledSlot!=-1;
		this.controller=controller;
	}

	void addObject(SacObject!DagonBackend sobj,Vector3f position,Quaternionf rotation){
		auto numFrames=sobj.isSaxs?1:sobj.meshes.length;
		auto offset=0.0f;
		foreach(hitbox;sobj.hitboxes_) offset=max(offset,hitbox[1].x-hitbox[0].x);
		foreach(frame;0..numFrames){
			foreach(i;0..sobj.numParts){
				auto obj=createEntity3D();
				obj.drawable = sobj.isSaxs?cast(Drawable)sobj.saxsi.meshes[i]:cast(Drawable)sobj.meshes[frame][i];
				obj.position = position-frame*Vector3f(offset+5.0f,0.0f,0.0f);
				obj.rotation = rotation;
				obj.updateTransformation();
				obj.material=sobj.materials[i];
				obj.shadowMaterial=sobj.shadowMaterials[i];
			}
		}
		sacs.insertBack(sobj);
	}

	override void onAllocate(){
		super.onAllocate();
		foreach(mod;activeMods) mod.allocate(this);

		ssao.enabled=options.enableSSAO;
		deferredEnvPass.enableNttLighting=options.enableNttLighting;
		hdrActive=deferredEnvPass.enableHdr=terrainMaterialBackend.enableHdr=options.enableHdr;
		glow.enabled=options.enableGlow;
		glow.brightness=options.glowBrightness;
		antiAliasing.enabled=options.enableAntialiasing;
		gammaFilter=New!GammaFilter(assetManager);
		addFilter(gammaFilter);
		flashLimiter=New!FlashLimiter(assetManager);
		flashLimiter.rc3d=&rc3d;
		addFilter(flashLimiter); // (last, for the colors on the screen)
		updateGamma();
		updateFlashLimiter();

		//view = New!Freeview(eventManager, assetManager);
		auto eCamera=createEntity3D();
		eCamera.position=camera.position;
		fpview=New!FirstPersonView2(eventManager, eCamera, assetManager);
		view=fpview;
		mouse.visible=false;
		info.hudVisible=false;
		info.minimapVisible=options.observerMinimap;
		fpview.mouseFactor=0.25f;
		//auto mat = createMaterial();
		//mat.diffuse = Color4f(0.2, 0.2, 0.2, 0.2);
		//mat.diffuse=txta;

		/+auto obj = createEntity3D();
		 obj.drawable = aOBJ.mesh;
		 obj.material = mat;
		 obj.position = Vector3f(0, 1, 0);
		 obj.rotation = rotationQuaternion(Axis.x,-pi!float/2);+/

		/+if(!state){
			auto sky=createSky();
			sky.rotation=rotationQuaternion(Axis.z,pi!float)*
				rotationQuaternion(Axis.x,pi!float/2);
		}+/
		/+auto ePlane = createEntity3D();
		 ePlane.drawable = New!ShapePlane(10, 10, 1, assetManager);
		 auto matGround = createMaterial();
		 //matGround.diffuse = ;
		 ePlane.material=matGround;+/
		//sortEntities(entities3D);
		//sortEntities(entities2D);
	}

	void initialize(Options options){
		camera.width=width;
		camera.height=height;
		eventManager.update();
		info.windowWidth=eventManager.windowWidth;
		info.windowHeight=eventManager.windowHeight;
		centerViewport=options.centerViewport;
		info.centerViewport=centerViewport;
		info.hudScaling=info.height/480.0f;
		updateWindowScale();
		updateScreenScaling();
		initializeMouse();
		Renderer!DagonBackend.InitOpt initOpt={
			freetypeFonts: options.freetypeFonts,
			refuseGreenSouls: options.refuseGreenSouls,
			pixelPerfectForms: options.pixelPerfectForms,
		};
		DagonBackend.formFilter=cast(.FormFilter)options.formFilter;
		WorldTexture.filter=options.textureFilter;
		renderer.initialize(initOpt);
	}

	//@property float hudScaling(){ return height/480.0f; }
	struct MovementState{ // to avoid sending too many commands. TODO: react to input events instead.
		MovementDirection movement;
		RotationDirection rotation;
	}
	MovementState targetMovementState;
	void focusCamera(int target,bool reset=true){
		if(!reset&&camera.target==target) return;
		camera.target=target;
		followView=true;
		targetMovementState=MovementState.init;
		if(!target){
			if(!mouse.menuMode){
				fpview.active=true;
				fpview.mouseFactor=0.25f;
				mouse.visible=false;
			}else oldMouseVisible=false;
			info.hudVisible=false;
			info.minimapVisible=options.observerMinimap;
			return;
		}
		alias Tuple=std.typecons.Tuple;
		auto size=state.current.movingObjectById!((obj){
			import animations:AnimationState;
			auto hitbox=obj.sacObject.hitbox(Quaternionf.identity(),obj.scale,AnimationState.stance1,0);
			return hitbox[1]-hitbox[0];
		},()=>Vector3f.init)(target);
		if(isNaN(size.x)){ camera.target=0; return; }
		if(!mouse.visible) camera.pitch=-90.0f;
		if(!mouse.menuMode){
			fpview.active=false;
			mouse.visible=true;
		}else oldMouseVisible=true;
		info.hudVisible=true;
		info.minimapVisible=true;
		import std.typecons;
		auto width=size.x,depth=size.y,height=size.z;
		height=max(height,1.5f);
		camera.distance=0.6f+2.32f*height;
		camera.distance=max(camera.distance,4.5f);
		camera.floatingHeight=1.75f*height-1.15f;
		camera.focusHeight=camera.floatingHeight-0.3f*(height-1.0f);
		foreach(mod;activeMods) mod.followCamera(this,target);
		updateCameraPosition(Duration.zero,true,false);
	}

	Vector3f getCameraDisplacement(Vector3f position){
		Vector3f result=Vector3f(0.0f,0.0f,0.0f);
		if(state){
			foreach(ref screenShake;state.current.obj.opaqueObjects.effects.screenShakes.data)
				result+=screenShake.getDisplacement(position);
		}
		return result;
	}

	void positionFPCamera(){
		fpview.camera.position=camera.position;
		fpview.camera.eyePosition=Vector3f(0.0f,0.0f,1.0f)+getCameraDisplacement(camera.position);
		fpview.camera.turn=camera.turn;
		fpview.camera.pitch=camera.pitch;
		fpview.camera.roll=camera.roll;
		fpview.camera.pitchOffset=camera.pitchOffset;
	}

	// position and pitch offset of the camera behind its target
	auto ordinaryCameraPose(float turn)in{ assert(camera.target&&state.current.isValidTarget(camera.target,TargetType.creature)); }do{
		import std.typecons: Tuple, tuple;
		static Tuple!(Vector3f,float) computePosition(B)(MovingObject!B obj,float turn,Camera camera,ObjectState!B state){
			auto zoom=camera.zoom;
			// TODO: distanceFactor to depend on height as well: this is too far for Sorcha and too close for Marduk
			auto distanceFactor=0.6+3.13f*zoom;
			auto heightFactor=0.6+2.8f*zoom;
			auto focusHeightFactor=zoom>=0.125?1.0f:(0.75+0.25f*zoom/0.125f);
			camera.focusHeight*=focusHeightFactor;
			auto distance=camera.distance*distanceFactor;
			auto height=camera.floatingHeight*heightFactor;
			auto focusHeight=camera.focusHeight;
			auto position=obj.position+rotate(rotationQuaternion(Axis.z,-degtorad(turn)),Vector3f(0.0f,-1.0f,0.0f))*distance;
			position.z=(obj.position.z-state.getHeight(obj.position)+state.getHeight(position))+height;
			auto pitchOffset=atan2(position.z-(obj.position.z+focusHeight),(obj.position.xy-position.xy).length);
			return tuple(position,pitchOffset);
		}
		return state.current.movingObjectById!(
			computePosition,function Tuple!(Vector3f,float)(){ assert(0); }
		)(camera.target,turn,camera,state.current);
	}

	void positionCamera(){
		if(camera.target&&state.current.isValidTarget(camera.target,TargetType.creature)){ // (it can disappear during cinematics)
			auto posPitch=ordinaryCameraPose(camera.turn);
			camera.position=posPitch[0];
			camera.pitchOffset=radtodeg(posPitch[1]);
		}
		positionFPCamera();
	}

	void updateCameraTarget(){
		if(camera.target!=0&&(!state||!state.current.isValidTarget(camera.target,TargetType.creature)))
			focusCamera(0);
	}

	static float advanceCameraZoom(float zoom,float targetZoom){
		enum step=0.03f;
		auto delta=targetZoom-zoom;
		if(delta>step) zoom+=step;
		else if(delta< -step) zoom-=step;
		else zoom=targetZoom;
		return max(0.0f,min(zoom,1.0f));
	}
	void updateCameraZoom(){
		camera.zoom=advanceCameraZoom(camera.zoom,camera.targetZoom);
	}

	void updateCameraPosition(Duration dt,bool center,bool uncenter){
		if(center) camera.centering=true;
		if(uncenter) camera.centering=false;
		updateCameraTarget();
		while(camera.pitch>180.0f) camera.pitch-=360.0f;
		while(camera.pitch<-180.0f) camera.pitch+=360.0f;
		while(camera.turn>180.0f) camera.turn-=360.0f;
		while(camera.turn<-180.0f) camera.turn+=360.0f;
		if(camera.target!=0){
			if(camera.centering){
				auto newTurn=state.current.movingObjectById!(
					(obj)=>-radtodeg(obj.creatureState.facing),
					function float(){ assert(0); }
				)(camera.target);
				auto diff=newTurn-camera.turn;
				while(diff>180.0f) diff-=360.0f;
				while(diff<-180.0f) diff+=360.0f;
				auto speed=radtodeg(camera.rotationSpeed)*(dt.total!"hnsecs"*1e-7);
				if(dt==Duration.zero||abs(diff)<speed){
					camera.turn=newTurn;
					camera.centering=false;
				}else camera.turn+=sign(diff)*speed;
			}
		}
		updateCameraZoom();
		positionCamera();
	}
	float speed = 100.0f;

	int[512] keyDown,keyUp;
	int[255] mouseButtonDown,mouseButtonUp;

	// blinking text cursor in the focused entry box, as in the original (Sacrifice.exe 0x4b3880, 0x4b3a30, 0x4b3ff3):
	// a counter in game ticks (1/60 s) wraps above 40 (modulo 40), the cursor is visible while it is below 20
	// (19 ticks visible, 21 hidden), every edit or cursor movement resets it to 0 (visible)
	int textCursorCounter=0;
	long textCursorRemainder=0; // (hnsecs times 60)
	void updateTextCursor(Duration dt){
		textCursorRemainder+=dt.total!"hnsecs"*60;
		enum tick=10_000_000L;
		auto ticks=textCursorRemainder/tick;
		textCursorRemainder-=ticks*tick;
		textCursorCounter+=cast(int)min(ticks,1000);
		if(textCursorCounter>40) textCursorCounter%=40;
	}
	void resetTextCursor(){ textCursorCounter=0; }
	@property bool textCursorVisible(){ return textCursorCounter<20; }

	override void onTextInput(dchar d){
		if(triggerInputCaptured()) return;
		if(!mouse.menuMode) return;
		if(keyboardCaptureOpen) return; // (the key itself is taken, see menuControl)
		auto formIndex=dialogOpen?to!int(forms.length)-1:0; // (main menu: the dialog over titl, if any)
		ref form(){ return forms[formIndex]; }
		ref activeElement(){ return form.activeElement; }
		if(!formTargetValid()) mouse.target=Target.init;
		if(mouse.target.type==TargetType.formElement&&(!dialogOpen||mouse.target.formIndex==forms.length-1)){
			formIndex=mouse.target.formIndex;
		}else if(forms.length!=1&&!dialogOpen) return; // TODO?
		if(d!=' ') form.focusType(.form.ElementType.entrybox);
		if(d.among('r','R')&&commandEntry(form)!=-1&&options.hotkeys.capsIsCtrl&&eventManager.keyPressed[KEY_CAPSLOCK]) return; // (Ctrl+R)
		if(activeElement.type==.form.ElementType.entrybox) enterFormText(form,d);
	}
	void enterFormText(ref SacFormState!DagonBackend form,dchar d){ // (into the active entry box)
		if(commandSearchActive(form)){
			commandHistory.enterDchar(d);
			updateCommandSearchText(form);
		}else form.activeElement.enterDchar!DagonBackend(d);
		resetTextCursor();
	}

	// chat boxes in which commands can be entered (lobby, Internet, game): Up and Down go through the commands that were entered
	// before, Ctrl+R searches them as a shell does: typing changes what is searched, Ctrl+R finds the next older command, Return
	// sends the command that was found, Escape goes back to the text before the search, other keys edit the command that was found
	CommandHistory commandHistory;
	char[4] commandHistoryForm=0; // form with the chat box that is open, 0: none
	static int commandEntry(ref SacFormState!DagonBackend form){ // index of the chat box, -1: none
		if(!form.sacForm.tag.among("ybol","YPSG")&&!form.sacForm.isChatForm) return -1;
		foreach(i,ref element;form.elements.data)
			if(element.type==.form.ElementType.entrybox&&element.id.among("txtc","thci")) return to!int(i);
		return -1;
	}
	bool commandSearchActive(ref SacFormState!DagonBackend form){
		return commandHistory.searching&&form.activeIndex==commandEntry(form);
	}
	void updateCommandHistory(){ // (each frame)
		char[4] tag=0;
		if(mouse.menuMode&&forms.length&&commandEntry(forms[0])!=-1) tag=forms[0].sacForm.tag;
		if(tag==commandHistoryForm) return;
		commandHistoryForm=tag;
		commandHistory.reset();
	}
	void updateCommandSearchText(ref SacFormState!DagonBackend form){
		auto index=commandEntry(form);
		if(index==-1) return;
		auto element=&form.elements[index];
		element.searchText=null;
		element.searchCursor=0;
		if(!commandHistory.searching) return;
		import sacfont: getTextWidth;
		import std.utf: stride;
		auto font=formSacFont!DagonBackend(FormFont.standard);
		auto failed=commandHistory.query.length&&!commandHistory.found;
		auto before=text(translated(failed?"not found":"search")," \"",commandHistory.query);
		while(font.getTextWidth(before)>element.textInputWidth) before=before[stride(before)..$]; // (the cursor stays visible)
		element.searchCursor=to!int(before.length);
		element.searchText=shortenedFormText(text(before,"\": ",commandHistory.foundCommand),element.textInputWidth);
		element.searchCursor=min(element.searchCursor,to!int(element.searchText.length));
	}
	void finishCommandSearch(ref SacFormState!DagonBackend form){ // puts the command that was found into the chat box
		auto index=commandEntry(form);
		if(!commandHistory.searching||index==-1) return;
		string command;
		if(commandHistory.finishSearch(form.elements[index].textInput.data,command)) setEntryText(form.elements[index],command);
		updateCommandSearchText(form);
	}
	void setEntryText(ref ElementState element,scope const(char)[] text){ // (as if it was typed)
		setElementText(element,"");
		foreach(dchar d;text) element.enterDchar!DagonBackend(d);
		resetTextCursor();
	}
	void commandHistoryControl(ref SacFormState!DagonBackend form){
		auto index=commandEntry(form);
		if(index==-1) return;
		if(ctrlPressed()&&!eventManager.keyPressed[KEY_RALT]){ // (AltGr can be Ctrl and right Alt)
			foreach(_;0..keyDown[KEY_R]){
				form.activeIndex=index;
				commandHistory.searchOlder();
				updateCommandSearchText(form);
				resetTextCursor();
			}
		}
		if(commandSearchActive(form)){
			foreach(_;0..keyDown[KEY_BACKSPACE]) commandHistory.deleteDchar();
			if(keyDown[KEY_ESCAPE]) commandHistory.searching=false;
			if(keyDown[KEY_BACKSPACE]||keyDown[KEY_ESCAPE]){
				updateCommandSearchText(form);
				resetTextCursor();
			}
			keyDown[KEY_BACKSPACE]=keyDown[KEY_ESCAPE]=0;
			if(!commandHistory.found) keyDown[KEY_RETURN]=0; // (nothing to send)
			if(only(KEY_RETURN,KEY_TAB,KEY_LEFT,KEY_RIGHT,KEY_UP,KEY_DOWN,KEY_DELETE).any!(key=>keyDown[key]!=0)) finishCommandSearch(form);
		}
		ref element(){ return form.elements[index]; }
		string command;
		foreach(_;0..keyDown[KEY_UP]) if(commandHistory.previous(element.textInput.data,command)){
			form.activeIndex=index;
			setEntryText(element,command);
		}
		foreach(_;0..keyDown[KEY_DOWN]) if(commandHistory.next(command)){
			form.activeIndex=index;
			setEntryText(element,command);
		}
	}
	override void onKeyDown(int key){ keyDown[key]+=1; }
	override void onKeyUp(int key){ keyUp[key]+=1; }
	override void onMouseButtonDown(int button){ mouseButtonDown[button]+=1; }
	override void onMouseButtonUp(int button){ mouseButtonUp[button]+=1; }

	void stopMoving(){
		auto cameraFacing=-degtorad(camera.turn);
		if(state&&camera.target){
			if(targetMovementState.movement!=MovementDirection.none){
				targetMovementState.movement=MovementDirection.none;
				controller.addCommand(Command!DagonBackend(CommandType.stopMoving,renderSide,camera.target,camera.target,Target.init,cameraFacing));
			}
			if(targetMovementState.rotation!=RotationDirection.none){
				targetMovementState.rotation=RotationDirection.none;
				controller.addCommand(Command!DagonBackend(CommandType.stopTurning,renderSide,camera.target,camera.target,Target.init,cameraFacing));
			}
		}
	}

	bool oldMouseVisible;
	void enableMenu(){
		if(mouse.menuMode) return;
		stopMoving();
		hideXmenu();
		if(mouse.status.among(MouseStatus.icon,MouseStatus.rectangleSelect)) mouse.status=MouseStatus.standard; // original: 0x451d10
		oldMouseVisible=mouse.visible;
		mouse.visible=true;
		fpview.active=false;
		mouse.menuMode=true;
		eventManager.enableTextInput();
	}
	void disableMenu(){
		if(!mouse.menuMode) return;
		eventManager.disableTextInput();
		mouse.menuMode=false;
		if(!oldMouseVisible){
			mouse.visible=false;
			fpview.active=true;
			fpview.mouseFactor=0.25f;
		}
	}

	int triggerDismissedTipSide=-1;
	int triggerDismissedTipStartTick=-1;
	char[4] triggerDismissedTipText=0;
	bool triggerModalMouseSaved=false;
	bool triggerModalOldMouseVisible=false;
	bool triggerModalOldFPActive=false;
	bool triggerMouseReleaseCaptured=false;
	int triggerAskFormRunId=-1; // run id of the ask handled by the "sohc" form (or already submitted), -1: none
	bool triggerAskFormOpen=false;

	// another player in a mission of a campaign: the questions are for the player of the campaign (see trig_state.campaignPlayerMask)
	bool campaignGuest(){
		if(!state||!controller||!controller.network||!state.current.trig.campaign) return false;
		return controller.network.me!=controller.network.creator; // (who can also host the game while the player of the campaign is gone)
	}
	TriggerAsk* currentTriggerAsk(){
		if(!state||campaignGuest) return null;
		foreach(ref ask;state.current.trig.asks)
			return &ask;
		return null;
	}
	TriggerSpeech* currentTriggerInputSpeech(){
		if(!state||campaignGuest) return null;
		foreach(ref speech;state.current.trig.speeches)
			if(speech.startTick>=0&&speech.closeTick<0&&speech.pauseForInput) return &speech;
		return null;
	}
	TriggerSpeech* currentTriggerSpeech(){ // (that can be skipped)
		if(!state) return null;
		foreach(ref speech;state.current.trig.speeches)
			if(speech.queued&&speech.startTick>=0) return &speech;
		return null;
	}
	bool triggerCameraInputCaptured(){
		return state&&(state.current.trig.cinematics||state.current.trig.camera.active);
	}
	bool triggerInputCaptured(){
		return currentTriggerAsk()!is null||triggerCameraInputCaptured();
	}
	void updateTriggerModalMouse(bool modal){
		if(modal){
			if(triggerModalMouseSaved) return;
			triggerModalMouseSaved=true;
			triggerModalOldMouseVisible=mouse.visible;
			triggerModalOldFPActive=fpview.active;
			fpview.active=false;
			mouse.visible=true;
		}else if(triggerModalMouseSaved){
			triggerModalMouseSaved=false;
			mouse.visible=triggerModalOldMouseVisible;
			fpview.active=triggerModalOldFPActive;
		}
	}
	void submitTriggerResponse(int side,int triggerId,int choice){
		if(!controller) return;
		if(side==-1) side=controller.controlledSide; // (the wizard of the player is gone)
		if(side==-1) return;
		controller.addCommand(Command!DagonBackend(side,triggerId,choice));
	}
	void openTriggerAskForm(TriggerAsk* ask){
		auto form=sacFormInstance!DagonBackend("sohc");
		foreach(ref e;form.elements.data){
			char[4] textTag="\0\0\0\0";
			if(e.id=="!ksa") textTag=ask.question; // question text
			else if(e.id=="1ohc") textTag=ask.optionA; // option 1 button
			else if(e.id=="2ohc") textTag=ask.optionB; // option 2 button
			else continue;
			auto text=renderer.resolveTriggerText(textTag,state.current.map.mapFolder);
			foreach(c;text) e.textInput~=c;
			e.textStart=0;
			e.textEnd=to!int(e.textInput.length);
		}
		forms~=.move(form);
		triggerAskFormOpen=true;
		enableMenu();
	}
	void closeTriggerAskForm(){
		if(triggerAskFormOpen){
			if(forms.length&&forms[$-1].sacForm.tag=="sohc"){
				forms.length=forms.length-1;
				if(!forms.length) disableMenu();
			}
			triggerAskFormOpen=false;
		}
	}
	TriggerTip* currentTriggerTip(){
		if(!state||renderSide<0||renderSide>=32) return null;
		auto tip=&state.current.trig.tips[renderSide];
		if(!tip.active) return null;
		if(triggerDismissedTipSide==renderSide&&triggerDismissedTipStartTick==tip.startTick&&triggerDismissedTipText==tip.text) return null;
		return tip;
	}
	bool triggerControl(Duration dt){
		if(triggerMouseReleaseCaptured){
			mouseButtonDown[MB_LEFT]=0;
			mouseButtonUp[MB_LEFT]=0;
			if(!eventManager.mouseButtonPressed[MB_LEFT]) triggerMouseReleaseCaptured=false;
			return true;
		}
		auto ask=currentTriggerAsk();
		if(ask is null){
			closeTriggerAskForm();
			triggerAskFormRunId=-1;
		}
		auto speech=currentTriggerInputSpeech();
		auto activeSpeech=currentTriggerSpeech();
		updateTriggerModalMouse(ask!is null);
		if(ask!is null){
			// standard choice form (retail: sohc.FORM); clicks are handled by menuControl
			if(triggerAskFormRunId!=ask.runId){
				openTriggerAskForm(ask);
				triggerAskFormRunId=ask.runId;
			}
			bool submitted=false;
			// (answered by this player's side: in a network game, commands for other sides are not sent, see Controller.addCommand)
			foreach(_;0..keyDown[KEY_1]){ submitTriggerResponse(renderSide,ask.runId,1); submitted=true; }
			foreach(_;0..keyDown[KEY_2]){ submitTriggerResponse(renderSide,ask.runId,2); submitted=true; }
			if(submitted) closeTriggerAskForm();
			return submitted;
		}
		if(speech!is null&&mouseButtonDown[MB_LEFT]!=0&&renderer.isOnTriggerSpeechContinue(speech.id,state.current,Vector2f(mouse.x,mouse.y),info)){
			triggerMouseReleaseCaptured=true;
			submitTriggerResponse(renderSide,speech.runId!=0?speech.runId:-speech.id,0); // (as skipping with Esc)
			return true;
		}
		if(activeSpeech!is null&&!mouse.menuMode){
			import hotkeys_;
			Modifiers modifiers;
			if(ctrlPressed()) modifiers|=Modifiers.ctrl;
			if(shiftPressed()) modifiers|=Modifiers.shift;
			bool submitted=false;
			foreach(ref hotkey;options.hotkeys[modifiers]){
				if(hotkey.action!=Bindable.skipSpeech) continue;
				foreach(_;0..keyDown[hotkey.keycode]){
					submitTriggerResponse(renderSide,int.min,0);
					submitted=true;
				}
			}
			if(submitted) return true;
		}
		if(auto tip=currentTriggerTip()){
			if(keyDown[KEY_ESCAPE]){
				keyDown[KEY_ESCAPE]=max(0,keyDown[KEY_ESCAPE]-1); // eat the key press
				triggerDismissedTipSide=renderSide;
				triggerDismissedTipStartTick=tip.startTick;
				triggerDismissedTipText=tip.text;
				return true;
			}
		}
		return false;
	}

	// loading screen (form igam): shown while this player is loading, and afterwards while its sample plays (unless skipped)
	// without a network, it stays with the full bar until the game has started and the map begins to fade in (the first frames can be slow)
	// in a network game, the synchronization form (cnys) over the game screen shows the players' loading progress
	// until the start (also while the host waits for players to join); neither is shown again once the game is playing
	bool loadingScreenDone=false;
	bool loadingScreenCoversStart=false; // (the game has started, but the screen would still be black, see startFade)
	bool loadingSampleStarted=false;
	bool loadingDone(){
		if(loadingScreenDone) return true;
		if(controller&&controller.hasStarted&&(!controller.network||controller.network.playing)){
			loadingScreenDone=true;
			loadingScreenCoversStart=info.loadingScreenVisible&&!controller.network; // (not if it was never drawn, e.g. without yielding)
			if(audio) audio.stopLoadingSample();
		}
		return loadingScreenDone;
	}
	bool startIsBlack(){
		import trig_state: startFadeTicks;
		if(!state) return false;
		return startFade>=1.0f||state.current.trig.fade.amount>=1.0f&&state.current.trig.tick<startFadeTicks;
	}
	bool loadingScreenVisible(){
		if(loadingDone()){
			if(loadingScreenCoversStart&&!startIsBlack()) loadingScreenCoversStart=false;
			return loadingScreenCoversStart;
		}
		if(loadingStatus.mapFolder is null) return false;
		if(controller&&controller.hasStarted) return false;
		if(!synchronizationNetwork()) return true;
		return loadingStatus.progress<1.0f||audio&&audio.loadingSamplePlaying();
	}
	// network of a game that has not been initialized yet (players wait for the start), with the number of slots (-1: unknown)
	Network!DagonBackend lobbyNetwork=null;
	int lobbyNumSlots=-1;
	Network!DagonBackend synchronizationNetwork(){
		if(controller&&controller.network) return controller.network;
		return lobbyNetwork;
	}
	bool synchronizationFormVisible(){
		if(loadingDone()||lobbyFormOpen||hostQuitFormOpen) return false;
		auto network=synchronizationNetwork();
		if(!network) return false;
		if(loadingScreenVisible()) return false;
		return !network.startScheduled; // (start countdown is shown instead)
	}
	// lobby screen (form ybol, enlarged for more than five slots): shows the lobby while the players set up the game,
	// and turns clicks and chat input into actions for the lobby (see lobby.d)
	LobbyView lobbyView;
	LobbySlot emptyLobbySlot; // (shown for slots that the lobby does not have)
	bool lobbyVisible=false; // (set by the lobby)
	util.Array!LobbyAction lobbyActions; // (taken by the lobby)
	bool lobbyFormOpen=false;
	int lobbyFormSlots=-1;
	void showLobby(LobbyView view){
		if(mainMenuOpen) closeMainMenu(false); // (opened from the main menu, its music continues)
		lobbyView=view;
		if(!lobbyVisible&&audio&&options.lobbyMusic) audio.finishTheme(Theme.menu); // (music of the original's menus; menu and lobby: no change)
		lobbyVisible=true;
	}
	// lines of the lobby chat (from their parts), kept in info.lobbyChat until the lobby is hidden
	void lobbyChat(scope const(char)[][] parts...){
		info.lobbyChat.length=info.lobbyChat.length+1;
		foreach(part;parts) foreach(char c;part) info.lobbyChat.back~=c;
	}
	void hideLobby(){
		lobbyView=LobbyView.init;
		info.lobbyChat.length=0;
		if(lobbyVisible&&audio){
			audio.stopTheme();
			audio.switchTheme(Theme.none);
		}
		lobbyVisible=false;
		lobbyActions.length=0;
	}
	bool lobbyAction(LobbyAction action){
		if(!lobbyFormOpen||!lobbyView.allowed(action)) return false;
		lobbyActions~=action;
		return true;
	}
	void closeLobbyForm(){
		if(!lobbyFormOpen) return;
		lobbyFormOpen=false;
		lobbyBootSlot=-1;
		info.lobbyChatScroll=0;
		info.lobbyConfigurationScroll=0;
		lobbyScrollDrag="\0\0\0\0";
		info.lobbyConfiguration.length=0;
		info.lobbyConfigurationSelection=-1;
		forms.length=0;
		formsReplaced();
		disableMenu();
	}
	// forms were replaced (e.g. the lobby form is recreated for another number of slots): the mouse target refers to the old ones
	void formsReplaced(){
		if(mouse.target.type==TargetType.formElement) mouse.target=Target.init;
		renderer.formTarget=Target.init;
		sliderDragForm=-1;
	}
	// sliders: pressing the mouse button on the knob drags it, elsewhere on the bar moves the knob there and drags it,
	// the arrows at the ends move it by a step (the form is updated whenever the position changes)
	int sliderDragForm=-1, sliderDragElement=-1;
	Vector2f sliderDragStart, sliderDragTrack, sliderDragOffset; // (in pixels: knob at position 0, track, mouse relative to the knob)
	void pressSlider(int formIndex,int elementIndex){
		auto start=renderer.formTargetKnobStart, track=renderer.formTargetKnobTrack, size=renderer.formTargetKnobSize;
		if(size.x<=0.0f||track.lengthsqr<=0.0f) return;
		auto mousePosition=Vector2f(info.mouse.x,info.mouse.y);
		auto knob=start+forms[formIndex].elements[elementIndex].knobPosition*track;
		auto onKnob=knob.x<=mousePosition.x&&mousePosition.x<knob.x+size.x&&knob.y<=mousePosition.y&&mousePosition.y<knob.y+size.y;
		auto along=dot(mousePosition-start,track)/track.length; // (distance along the track from the start of the knob at position 0)
		if(along<0.0f||along>=track.length+dot(size,track)/track.length){ // (arrow)
			if(forms[formIndex].elements[elementIndex].moveKnob(along<0.0f?-1:1)){
				playMenuActionSound();
				updateForm(formIndex,elementIndex);
			}
			return;
		}
		sliderDragForm=formIndex;
		sliderDragElement=elementIndex;
		sliderDragStart=start;
		sliderDragTrack=track;
		sliderDragOffset=onKnob?mousePosition-knob:0.5f*size;
		updateSliderDrag();
	}
	void updateSliderDrag(){
		if(sliderDragForm==-1) return;
		if(!eventManager.mouseButtonPressed[MB_LEFT]||sliderDragForm>=forms.length||sliderDragElement>=forms[sliderDragForm].elements.length){
			sliderDragForm=-1;
			return;
		}
		auto mousePosition=Vector2f(info.mouse.x,info.mouse.y);
		auto position=dot(mousePosition-sliderDragOffset-sliderDragStart,sliderDragTrack)/sliderDragTrack.lengthsqr;
		if(forms[sliderDragForm].elements[sliderDragElement].setKnobPosition(position))
			updateForm(sliderDragForm,sliderDragElement);
	}
	// The slider of --scale moves under the mouse as the scale changes, which moved the slider again (it flickered between two
	// positions). So the mouse is captured while it is used, until the window has its new size: the cursor of the game follows
	// only the relative motion, then the mouse is put back to where the cursor is at the new scale. (Also for a new resolution.)
	bool mouseCapturedForScale=false;
	void captureMouseForScale(){
		if(mouseCapturedForScale) return;
		mouseCapturedForScale=true;
		SDL_SetRelativeMouseMode(SDL_TRUE);
	}
	void updateMouseCapturedForScale(){
		if(!mouseCapturedForScale) return;
		mouse.x=max(0,min(mouse.x+eventManager.mouseRelX/screenScaling,width));
		mouse.y=max(0,min(mouse.y+eventManager.mouseRelY/screenScaling,height));
		if(eventManager.mouseButtonPressed[MB_LEFT]) return;
		if(options.scale!=windowScale||windowSizeOutdated||MonoTime.currTime<windowSizeCheckEnd) return; // (see updateWindowScale)
		mouseCapturedForScale=false;
		SDL_SetRelativeMouseMode(SDL_FALSE);
		import std.math: round;
		eventManager.setMouse(info.xOffset+cast(int)round(mouse.x*screenScaling),info.yOffset+cast(int)round(mouse.y*screenScaling));
	}
	// (the mouse target is computed when the forms are rendered, so it can be one frame older than the forms)
	bool formTargetValid(){
		return mouse.target.type!=TargetType.formElement||mouse.target.formIndex<forms.length&&mouse.target.elementIndex<forms[mouse.target.formIndex].elements.length;
	}
	// the host left before the game started, booted this player, or its connection was lost: window of the original (form hqut, boot or
	// drop), its button quits
	bool hostQuitFormOpen=false;
	void showLobbyClosed(LobbyClosed reason){
		if(hostQuitFormOpen) return;
		closeLobbyForm();
		forms.length=0;
		forms~=sacFormInstance!DagonBackend(reason==LobbyClosed.booted?"toob":reason==LobbyClosed.dropped?"pord":"tuqh");
		hostQuitFormOpen=true;
		enableMenu();
	}
	// the host boots a player by clicking the type icon of the slot, after confirming it (form BOOT of the original)
	int lobbyBootSlot=-1, lobbyBootPlayer=-1;
	void closeLobbyBootForm(){
		if(lobbyBootSlot==-1) return;
		lobbyBootSlot=-1;
		if(forms.length>1) forms.length=1;
		formsReplaced();
	}
	bool askLobbyBoot(int slot){
		auto data=lobbyView.data;
		auto action=LobbyAction(LobbyActionType.boot,slot);
		if(lobbyBootSlot!=-1||!lobbyView.allowed(action)) return false;
		forms~=sacFormInstance!DagonBackend("TOOB");
		foreach(ref element;forms[$-1].elements.data){
			if(element.id!="?OOB") continue;
			const(char)[] name=data.slots[slot].name.length?data.slots[slot].name.data:translated("Anonymous");
			auto question=formTexts.get("?OOB","Are you sure you want to boot %s?").findSplit("%s"); // (the name replaces %s)
			foreach(part;only(question[0],question[1].length?name:"",question[2]))
				foreach(char c;part) element.textInput~=c;
			element.textEnd=to!int(element.textInput.length);
		}
		lobbyBootSlot=slot;
		lobbyBootPlayer=data.slots[slot].player;
		return true;
	}
	static string lobbyGodName(ref const LobbySlot slot){
		static immutable godNames=["Custom","Persephone","Pyro","James","Stratos","Charnel"];
		if(slot.type==LobbySlotType.human&&slot.observer) return translated("Observer");
		return slot.god==randomGod?translated("Random"):slot.god<godNames.length?translated(godNames[slot.god]):null;
	}
	// slot of a slot form element in the lobby form (-1: none)
	int lobbySlotOfElement(int elementIndex){
		if(!lobbyFormOpen) return -1;
		auto elements=forms[0].elements.data;
		int slot=-1;
		foreach(i,ref element;elements){
			if(element.type==.form.ElementType.form&&element.id=="tols"){
				slot++;
				if(i<elementIndex&&elementIndex<=i+element.numChildren) return slot;
			}
		}
		return -1;
	}
	// slot elements: god (button), team (icon), ready or not (icon), taking the slot (its number icon), computer players (type icon)
	// as the original, the pictures of a slot (number, type, team, ready) react when the mouse button is pressed,
	// the buttons (name, god) when it is released
	static bool isLobbyPressPicture(char[4] id){ return !!id.among("munp","epyt","maet","yder"); }
	bool lobbyPressHandled=false; // (its release is ignored)
	static bool lobbySlotAction(char[4] id,int slot,out LobbyAction action){
		switch(id){
			case "_dog": action=LobbyAction(LobbyActionType.nextGod,slot); return true;
			case "maet": action=LobbyAction(LobbyActionType.nextTeam,slot); return true;
			case "yder": action=LobbyAction(LobbyActionType.toggleReady,slot); return true;
			case "munp": action=LobbyAction(LobbyActionType.takeSlot,slot); return true;
			case "epyt": action=LobbyAction(LobbyActionType.nextSlotType,slot); return true;
			default: return false;
		}
	}
	// scrolling the chat (tahc) and the game configuration (PYTG): the mouse wheel scrolls three rows, the arrows one row,
	// clicking the track of the scrollbar a page, and the knob can be dragged
	enum lobbyWheelRows=3;
	Vector2f lobbyMousePosition(int formIndex=0){ // (relative to the form, by default the lobby's)
		auto sacForm=forms[formIndex].sacForm;
		auto scaling=renderer.defaultFormScaling(sacForm,info);
		return Vector2f((info.mouse.x-0.5f*(info.width-scaling*sacForm.width))/scaling,(info.mouse.y-0.5f*(info.height-scaling*sacForm.height))/scaling);
	}
	bool lobbyScrollbar(char[4] id,out Vector2f knob,out float trackLength,out Vector2f boxSize){ // (knob at the top, relative to the form)
		foreach(ref sacElement;forms[0].sacForm.sacElements){
			if(sacElement.id==id&&sacElement.knobPart!=-1){
				knob=sacElement.knobOffset;
				trackLength=sacElement.knobTrack.y;
				boxSize=sacElement.size;
				return true;
			}
			if(sacElement.subForms.length!=1) continue;
			foreach(ref subElement;sacElement.subForms[0].form.sacElements){
				if(subElement.id!=id||subElement.knobPart==-1) continue;
				knob=sacElement.subForms[0].offset+subElement.knobOffset;
				trackLength=subElement.knobTrack.y;
				boxSize=subElement.size;
				return true;
			}
		}
		return false;
	}
	bool chatScreenOpen(int formIndex){ return formIndex==0&&forms.length&&(lobbyFormOpen&&forms[0].sacForm.tag=="ybol"||internetFormOpen); }
	static bool isLobbyScrolled(char[4] id){ return id=="tahc"||id=="PYTG"; }
	// position of the knob in [0,1], the chat is scrolled up from its bottom
	float lobbyScrollPosition(char[4] id){
		auto scrollMax=id=="tahc"?info.lobbyChatScrollMax:info.lobbyConfigurationScrollMax;
		if(scrollMax<=0) return 0.0f;
		return id=="tahc"?1.0f-float(info.lobbyChatScroll)/scrollMax:float(info.lobbyConfigurationScroll)/scrollMax;
	}
	void setLobbyScrollPosition(char[4] id,float position){
		import std.math: round;
		position=clamp(position,0.0f,1.0f);
		if(id=="tahc") info.lobbyChatScroll=cast(int)round((1.0f-position)*info.lobbyChatScrollMax);
		else info.lobbyConfigurationScroll=cast(int)round(position*info.lobbyConfigurationScrollMax);
	}
	void scrollLobbyText(char[4] id,int rows){ // (positive: up)
		if(id=="tahc") info.lobbyChatScroll+=rows;
		else info.lobbyConfigurationScroll-=rows;
	}
	int lobbyRowsInView(char[4] id,Vector2f boxSize){
		auto font=formSacFont!DagonBackend(FormFont.standard);
		with(Renderer!DagonBackend) return max(1,cast(int)((boxSize.y-2.0f*lobbyTextBorder-(id=="PYTG"?lobbyConfigurationTitleHeight:lobbyChatTitleHeight(forms[0].sacForm.tag)))/font.lineHeight));
	}
	char[4] lobbyScrollDrag="\0\0\0\0"; // (textbox whose knob is dragged)
	float lobbyScrollDragOffset=0.0f; // (from the top of the knob to the mouse)
	bool lobbyScrollbarPressed(char[4] id){ // (returns whether the mouse is on the scrollbar)
		Vector2f knob,boxSize;
		float trackLength;
		if(!lobbyScrollbar(id,knob,trackLength,boxSize)) return false;
		enum knobSize=SacFormElement!DagonBackend.knobSize;
		auto mouse=lobbyMousePosition();
		if(mouse.x<knob.x||mouse.x>=knob.x+knobSize) return false;
		auto knobY=knob.y+lobbyScrollPosition(id)*trackLength;
		auto page=max(1,lobbyRowsInView(id,boxSize)-1);
		if(mouse.y<knob.y) scrollLobbyText(id,1); // (arrow)
		else if(mouse.y>=knob.y+trackLength+knobSize) scrollLobbyText(id,-1);
		else if(mouse.y<knobY) scrollLobbyText(id,page); // (track)
		else if(mouse.y>=knobY+knobSize) scrollLobbyText(id,-page);
		else{ // (knob)
			lobbyScrollDrag=id;
			lobbyScrollDragOffset=mouse.y-knobY;
			return true;
		}
		playMenuActionSound();
		return true;
	}
	void updateLobbyScrollDrag(){
		if(lobbyScrollDrag=="\0\0\0\0") return;
		Vector2f knob,boxSize;
		float trackLength;
		if(!chatScreenOpen(0)||!eventManager.mouseButtonPressed[MB_LEFT]||!lobbyScrollbar(lobbyScrollDrag,knob,trackLength,boxSize)||trackLength<=0.0f){
			lobbyScrollDrag="\0\0\0\0";
			return;
		}
		setLobbyScrollPosition(lobbyScrollDrag,(lobbyMousePosition().y-lobbyScrollDragOffset-knob.y)/trackLength);
	}
	bool lobbyElementClicked(int elementIndex){
		if(forms[0].elements[elementIndex].id=="PYTG") return lobbyConfigurationClicked();
		auto slot=lobbySlotOfElement(elementIndex);
		if(slot!=-1&&forms[0].elements[elementIndex].id=="eman") return lobbyPasteName(slot);
		if(slot!=-1&&forms[0].elements[elementIndex].id=="epyt"&&askLobbyBoot(slot)) return true;
		LobbyAction action;
		auto id=forms[0].elements[elementIndex].id;
		if(slot==-1||!lobbySlotAction(id,slot,action)) return false;
		if(id.among("maet","_dog")){ // (team and god of other players: the click is accepted, but changes nothing)
			lobbyAction(action);
			return true;
		}
		return lobbyAction(action);
	}
	// clicking the name of a player puts it into the chat entry (at the cursor)
	bool lobbyPasteName(int slot){
		auto data=lobbyView.data;
		if(!data||slot>=data.slots.length||!data.slots[slot].name.length) return false;
		foreach(i,ref entry;forms[0].elements.data){
			if(entry.type!=.form.ElementType.entrybox||entry.id!="txtc") continue;
			foreach(dchar d;data.slots[slot].name.data) entry.enterDchar!DagonBackend(d);
			forms[0].activeIndex=to!int(i);
			return true;
		}
		return false;
	}
	// game configuration shown below the map picture (info.lobbyConfiguration, one line per setting):
	// settings that the original has use its texts, the others are named after their full command-line option
	LobbySettings lobbyConfigurationSettings;
	util.Array!int lobbyConfigurationTeams;
	util.Array!char lobbyConfigurationReplayDeclined;
	int lobbyConfigurationContinuedFrame=-1;
	void updateLobbyConfiguration(){
		auto data=lobbyView.data;
		auto configuration=&info.lobbyConfiguration;
		if(configuration.length&&lobbyConfigurationSettings==data.settings&&lobbyConfigurationTeams.data==data.teamSizes.data&&lobbyConfigurationReplayDeclined.data==data.replayDeclined.data&&lobbyConfigurationContinuedFrame==data.continuedFrame) return;
		lobbyConfigurationSettings=data.settings;
		lobbyConfigurationTeams.assign(data.teamSizes.data);
		lobbyConfigurationReplayDeclined.assign(data.replayDeclined.data);
		lobbyConfigurationContinuedFrame=data.continuedFrame;
		configuration.length=0;
		void put(const(char)[] text){ foreach(char c;text) *configuration~=c; }
		void putNumber(long number){
			import std.format: sformat;
			char[24] buffer;
			put(sformat(buffer[],"%d",number));
		}
		static string label(char[4] tag,string fallback){ return formTexts.get(tag,fallback); }
		static string levelLabel(){ // (from "Level %d")
			static import std.string;
			import nttData: texts;
			return std.string.strip(texts.get("#lvl","Level %d").findSplit("%d")[0]);
		}
		void line(string text){
			if(configuration.length) *configuration~='\n';
			put(text);
		}
		void setting(string text,long value,string unit=""){
			line(text);
			put(": ");
			putNumber(value);
			put(unit);
		}
		if(data.continued){
			auto seconds=data.continuedFrame/updateFPS;
			import std.format: format;
			line(translated("Continues at %s (frame %s)",format("%d:%02d",seconds/60,seconds%60),data.continuedFrame));
		}
		with(data.settings){
			final switch(gameMode){
				case GameMode.scenario: line(gameModeLabel(gameMode)); break;
				case GameMode.skirmish: line(label("pmTG","Skirmish")); break;
				case GameMode.slaughter: setting(label("lsTG","Slaughter"),gameModeParam); put(" "); put(label("knTG","kills")); break;
				case GameMode.domination: setting(label("mdTG","Domination"),gameModeParam); put(" "); put(label("amTG","manaliths")); break;
				case GameMode.soulHarvest: setting(label("hsTG","Soul Harvest"),gameModeParam); put(" "); put(label("snTG","souls")); break;
			}
			if(data.teamSizes.length){ // (e.g. 2v2)
				put(" ");
				putTeamSizes!put(data.teamSizes.data);
			}
			if(saveReplay&&internet){ // (only a dedicated server saves it, near the top so that everyone sees it)
				if(!data.replayDeclined.length) line(translated("The server saves a replay"));
				else{
					line(translated("Replay not saved, declined by %s",data.replayDeclined.data));
				}
			}
			if(level!=-1&&level!=minLevel) setting(levelLabel(),level);
			if(minLevel!=-1) setting(label("niml","Min. level"),minLevel);
			if(maxLevel!=-1) setting(label("xaml","Max. level"),maxLevel);
			if(souls!=-1) setting(label("rpsn","Starting souls"),souls);
			if(xpRate>=0.0f){ // (as the original: rate with two decimals)
				import std.format: sformat;
				char[24] buffer;
				line(label("trpx","Experience"));
				put(": ");
				put(sformat(buffer[],"%1.2f",xpRate));
			}
			if(friendlyFire) line(label("riff","Friendly fire"));
			if(collectAlliedSouls) line(label("rpsa","Collect allied souls"));
			if(alwaysGib) line(label("biga","Always gib"));
			if(alliedVision) line(label("siva","Allied vision"));
			if(revealBlueSouls) line(label("sbvr","Reveal blue souls"));
			if(randomGods) line(translated("Random gods"));
			if(observers) line(label("+sbo","Observers")); // (as the original)
			if(observerChat) line(label("csbo","Observer chat"));
			if(customSpellbooks) line(label("+tsc","Custom spellbooks"));
			if(botDamageFactor!=1.0f){ // (as the original)
				import std.format: sformat;
				char[24] buffer;
				line(label("mdia","Computer damage"));
				put(": ");
				put(sformat(buffer[],"%1.2f",botDamageFactor));
			}
			if(friendlyDamageFactor!=0.5f){
				import std.format: sformat;
				char[24] buffer;
				line(label("madf","Friendly damage"));
				put(": ");
				put(sformat(buffer[],"%1.2f",friendlyDamageFactor));
			}
			if(gibChance!=0.0f){
				import std.format: sformat;
				char[24] buffer;
				line(label("cbig","Gib chance"));
				put(": ");
				put(sformat(buffer[],"%1.2f",gibChance));
			}
			if(shuffleAltars) line(translated("Shuffle altars"));
			if(shuffleSides) line(label("clpr","Random altar"));
			if(shuffleSlots) line(translated("Shuffle slots"));
			if(!mapCreatures) line(label("rcon","No map creatures"));
			if(!mapSouls) line(label("sbon","No map souls"));
		}
		if(info.lobbyConfigurationSelection>=configuration.data.count('\n')+1) info.lobbyConfigurationSelection=-1;
	}
	// clicking a line of the game configuration selects it
	bool lobbyConfigurationClicked(){
		auto sacForm=forms[0].sacForm;
		auto scaling=renderer.defaultFormScaling(sacForm,info);
		auto position=lobbyMousePosition();
		Vector2f boxPosition,boxSize;
		if(!Renderer!DagonBackend.lobbyConfigurationBox(sacForm,boxPosition,boxSize)) return false;
		if(position.x<boxPosition.x||position.x>=boxPosition.x+boxSize.x||position.y>=boxPosition.y+boxSize.y) return false;
		auto line=Renderer!DagonBackend.lobbyConfigurationLineAt(info.lobbyConfiguration.data,boxSize,info.lobbyConfigurationScroll,position.y-boxPosition.y);
		if(line==-1) return false;
		info.lobbyConfigurationSelection=line;
		return true;
	}
	// game settings form of the original (cgam), opened by the host with the lobby's "Game settings" button: shows the settings of the lobby,
	// OK sets them (setSettings)
	LobbySettings gameSettings; // (as changed in the form)
	static struct GameSettingsSlider{ int low,high,divisor; } // (value shown: integer if divisor is 0, otherwise divided by it)
	// sliders in the order of the form: starting souls, min. level, max. level, gib chance, experience rate, friendly damage, damage of computer players
	static immutable GameSettingsSlider[7] gameSettingsSliders=[{0,LobbySettings.maxSoulsSetting,0},{1,LobbySettings.maxLevelSetting,0},{1,LobbySettings.maxLevelSetting,0},{0,128,32},{0,128,32},{0,128,128},{32,128,64}]; // (friendly damage: the factor, the original shows twice it)
	bool gameSettingsFormOpen(){ return forms.length>1&&forms[$-1].sacForm.tag=="magc"; }
	int gameSettingsSliderValue(int slider){
		with(gameSettings) switch(slider){
			case 0: return souls!=-1?souls:options.souls;
			case 1: return minLevel!=-1?minLevel:options.minLevel;
			case 2: return maxLevel!=-1?maxLevel:options.maxLevel;
			case 3: import std.math: round; return cast(int)round(32.0f*gibChance);
			case 4: import std.math: round; return cast(int)round(32.0f*(xpRate>=0.0f?xpRate:options.xpRate));
			case 5: import std.math: round; return cast(int)round(128.0f*friendlyDamageFactor);
			case 6: import std.math: round; return cast(int)round(64.0f*botDamageFactor);
			default: return gameSettingsSliders[slider].divisor; // (1.00)
		}
	}
	void setGameSettingsSliderValue(int slider,int value){
		with(gameSettings) switch(slider){
			case 0: souls=value; break;
			// (the other level bound is snapped to this one if it would be on the wrong side)
			case 1: level=minLevel=value; if(maxLevel==-1) maxLevel=options.maxLevel; if(maxLevel<value) maxLevel=value; break;
			case 2: maxLevel=value; if(minLevel==-1) minLevel=options.minLevel; if(minLevel>value) minLevel=value; break;
			case 3: gibChance=value/32.0f; break;
			case 4: xpRate=value/32.0f; break;
			case 5: friendlyDamageFactor=value/128.0f; break;
			case 6: botDamageFactor=value/64.0f; break;
			default: break;
		}
	}
	static string gameModeLabel(GameMode mode){
		with(GameMode) final switch(mode){
			case scenario: return translated("Scenario");
			case skirmish: return formTexts.get("pmTG","Skirmish");
			case slaughter: return formTexts.get("lsTG","Slaughter");
			case domination: return formTexts.get("mdTG","Domination");
			case soulHarvest: return formTexts.get("hsTG","Soul Harvest");
		}
	}
	static string gameModeUnit(GameMode mode){ // (of the parameter, null: no parameter)
		with(GameMode) switch(mode){
			case slaughter: return formTexts.get("knTG","kills");
			case domination: return formTexts.get("amTG","manaliths");
			case soulHarvest: return formTexts.get("snTG","souls");
			default: return null;
		}
	}
	// calls dg(element index, slider ordinal or -1) for the elements of the form (the children of slider subforms with their ordinal)
	void forEachGameSettingsElement(scope void delegate(int,int) dg){
		auto elements=forms[$-1].elements.data;
		int slider=-1, sliderEnd=-1, numSliders=0;
		foreach(i,ref element;elements){
			if(i>=sliderEnd) slider=-1;
			if(i>0&&element.type==.form.ElementType.form){
				sliderEnd=to!int(i)+1+element.numChildren;
				slider=-1;
				if(isGameSettingsSliderSubform(elements,i)&&numSliders<gameSettingsSliders.length) slider=cast(int)numSliders++;
				continue;
			}
			dg(to!int(i),slider);
		}
	}
	// maps that the host can choose in the game settings form (lobbyMaps): the current one is chosen, the list starts with the maps
	// for the number of players of the game (wantedMapPlayers)
	void listGameSettingsMaps(){ setFormListMaps(info.gameSettingsMaps,lobbyMaps(options)); }
	// lists of the forms (RenderInfo.FormList)
	alias FormList=RenderInfo!DagonBackend.FormList;
	void setFormListMaps(ref FormList list,string[] maps){
		import std.path: baseName, stripExtension;
		list.entries=maps;
		list.lines.length=0;
		foreach(i,path;maps){
			if(i) list.lines~='\n';
			foreach(char c;path.baseName.stripExtension) list.lines~=c;
		}
	}
	FormList* openFormList(){ return mapListFormOpen?info.formList(forms[$-1].sacForm.tag):null; } // (null: none)
	void scrollFormList(float knobPosition){ // (with the scrollbar)
		import std.math: round;
		if(auto list=openFormList) list.scroll=cast(int)round(knobPosition*list.scrollMax);
	}
	// (each time the form is opened, or the map was changed by a chat command) the maps are listed again, as there may be new ones, the
	// current map is chosen and scrolled to; without one, the first map for the number of players of the game is scrolled to and chosen
	void selectCurrentGameSettingsMap(){
		import std.path: baseName, stripExtension;
		listGameSettingsMaps();
		auto wanted=wantedMapPlayers(*lobbyView.data);
		int current=-1, first=-1;
		auto list=&info.gameSettingsMaps;
		foreach(i,path;list.entries){
			if(current==-1&&lobbyView.data.map.length&&path.baseName==lobbyView.data.map.data.baseName) current=to!int(i);
			if(first==-1&&mapPlayers(path.baseName.stripExtension)==wanted) first=to!int(i);
		}
		auto map=current!=-1?current:first;
		list.selection=map;
		list.scroll=max(0,map); // (limited by the renderer)
	}
	void moveFormListSelection(ref FormList list,int delta,int numRows){
		auto newSelection=list.selection;
		if(newSelection==-1&&delta<0)
			newSelection=to!int(list.entries.length);
		newSelection+=delta;
		newSelection=max(0,newSelection);
		newSelection=min(to!int(list.entries.length)-1,newSelection);
		if(newSelection<0||newSelection==list.selection) return;
		playMenuActionSound();
		list.selection=newSelection;
		if(newSelection<list.scroll){
			list.scroll=newSelection;
		}else if(newSelection>=list.scroll+numRows){
			list.scroll=newSelection-numRows+1;
		}
	}
	void gameSettingsMapsControl(Duration dt){
		auto list=openFormList;
		if(!list) return;
		auto id=forms[$-1].activeElement.id;
		if(!Renderer!DagonBackend.isListElement(id)&&!(rosterFormOpen&&id=="rhcs")) return;
		Vector2f position,size;
		if(!Renderer!DagonBackend.gameSettingsMapBox(forms[$-1].sacForm,position,size)) return;
		auto numRows=Renderer!DagonBackend.lobbyConfigurationRows(size);
		foreach(_;0..keyDown[KEY_UP]) moveFormListSelection(*list,-1,numRows);
		foreach(_;0..keyDown[KEY_DOWN]) moveFormListSelection(*list,1,numRows);
		foreach(_;0..keyDown[KEY_PAGEUP])
			list.scroll=max(0,list.scroll-numRows);
		foreach(_;0..keyDown[KEY_PAGEDOWN])
			list.scroll=min(list.scrollMax,list.scroll+numRows);
	}
	// mouse button pressed on the map list: chooses a map, or scrolls with the scrollbar (as a slider)
	void gameSettingsMapsPressed(int formIndex,int elementIndex){
		auto list=openFormList;
		Vector2f position,size;
		if(!list||!Renderer!DagonBackend.gameSettingsMapBox(forms[formIndex].sacForm,position,size)) return;
		auto mouse=lobbyMousePosition(formIndex);
		if(mouse.x>=position.x+size.x){
			pressSlider(formIndex,elementIndex);
			return;
		}
		if(mouse.x<position.x||mouse.y<position.y||mouse.y>=position.y+size.y) return;
		auto map=Renderer!DagonBackend.lobbyConfigurationLineAt(list.lines.data,size,list.scroll,mouse.y-position.y);
		if(map==-1||map>=list.entries.length) return;
		playMenuActionSound(); // (as the original)
		list.selection=map;
		if(scenarioFormOpen) scenarioMapClicked(map);
		else if(rosterFormOpen) rosterWizardClicked(map);
		else if(saveFormOpen||loadFormOpen) savedGameClicked(map);
		else if(replaysFormOpen) replayClicked(map);
	}
	void updateGameSettingsMapScrollbar(){ // (knob from the scroll)
		auto list=openFormList;
		if(!list) return;
		foreach(ref element;forms[$-1].elements.data){
			if(!Renderer!DagonBackend.isListElement(element.id)) continue;
			element.knobSteps=max(1,list.scrollMax);
			element.knobPosition=list.scrollMax?float(list.scroll)/list.scrollMax:0.0f;
		}
	}
	void openGameSettingsForm(){
		if(gameSettingsFormOpen||!lobbyView.data||!lobbyView.isHost) return;
		if(lobbyView.data.continued){ // (all other settings are part of the game already)
			auto action=LobbyAction(LobbyActionType.setSettings);
			action.settings=lobbyView.data.settings;
			action.settings.anySlot=!action.settings.anySlot;
			lobbyAction(action);
			return;
		}
		gameSettings=lobbyView.data.settings;
		selectCurrentGameSettingsMap();
		forms~=internet?sacFormInstance(SacForm!DagonBackend.internetGameSettings()):sacFormInstance!DagonBackend("magc");
		formsReplaced();
		forEachGameSettingsElement((int i,int slider){
			auto element=&forms[$-1].elements[i];
			if(slider!=-1){
				static immutable char[4][7] labels=["rpsn","niml","xaml","cbig","trpx","madf","mdia"];
				switch(element.id){
					case "eman": setElementText(*element,formTexts.get(labels[slider],"")); break;
					case "dils":
						auto range=gameSettingsSliders[slider];
						element.knobSteps=range.high-range.low;
						(*element).setKnobPosition(float(gameSettingsSliderValue(slider)-range.low)/(range.high-range.low));
						break;
					default: break;
				}
				return;
			}
			if(element.id=="pam_") element.picture="PRVS"; // (the chosen map)
		});
		showGameSettings(true);
		gameSettingsLobby=lobbyView.data.settings;
		gameSettingsLobbyMap.assign(lobbyView.data.map.data);
	}
	// checkboxes and the parameter of the game type from gameSettings (the parameter only with setParameter, as it is entered as text)
	void showGameSettings(bool setParameter){
		forEachGameSettingsElement((int i,int slider){
			if(slider!=-1) return;
			auto element=&forms[$-1].elements[i];
			with(gameSettings) switch(element.id){
				case "##TG":
					if(!setParameter) break;
					import std.format: sformat;
					char[16] buffer;
					setElementText(*element,sformat(buffer[],"%d",gameModeParam));
					break;
				case "siva": element.checked=alliedVision; break;
				case "rpsa": element.checked=collectAlliedSouls; break;
				case "riff": element.checked=friendlyFire; break;
				case "biga": element.checked=alwaysGib; break;
				case "rcon": element.checked=!mapCreatures; break;
				case "sbon": element.checked=!mapSouls; break;
				case "sbvr": element.checked=revealBlueSouls; break;
				case "clpr": element.checked=shuffleSides; break;
				case "+sbo": element.checked=observers; break;
				case "csbo": element.checked=observerChat; break;
				case "tsuc": element.checked=customSpellbooks; break;
				case "lpeR": element.checked=saveReplay; break;
				default: break;
			}
		});
		syncGameSettingsSliders();
		updateGameSettingsForm();
	}
	// settings changed in the lobby while the form is open (by chat commands) are shown in it, other changes made in the form are kept
	LobbySettings gameSettingsLobby; // (the lobby's settings when the form was opened or last followed)
	util.Array!char gameSettingsLobbyMap;
	void followLobbySettings(){
		if(!gameSettingsFormOpen||!lobbyView.data) return;
		auto data=lobbyView.data;
		bool mapChanged=gameSettingsLobbyMap.data!=data.map.data;
		if(data.settings is gameSettingsLobby&&!mapChanged) return;
		bool parameterChanged=data.settings.gameModeParam!=gameSettingsLobby.gameModeParam;
		foreach(i,ref field;gameSettings.tupleof)
			if(!(data.settings.tupleof[i] is gameSettingsLobby.tupleof[i])) field=data.settings.tupleof[i];
		gameSettingsLobby=data.settings;
		if(mapChanged){
			gameSettingsLobbyMap.assign(data.map.data);
			selectCurrentGameSettingsMap();
		}
		showGameSettings(parameterChanged);
	}
	// shows the game type, its parameter and the values of the sliders
	void updateGameSettingsForm(){
		gameSettings.level=gameSettings.minLevel;
		forEachGameSettingsElement((int i,int slider){
			auto element=&forms[$-1].elements[i];
			if(slider!=-1){
				if(element.id!="bmun") return;
				auto range=gameSettingsSliders[slider];
				auto value=gameSettingsSliderValue(slider);
				import std.format: sformat;
				char[16] buffer;
				setElementText(*element,range.divisor?sformat(buffer[],"%1.2f",float(value)/range.divisor):sformat(buffer[],"%d",value));
				return;
			}
			auto unit=gameModeUnit(gameSettings.gameMode);
			switch(element.id){
				case "pytg": setElementText(*element,gameModeLabel(gameSettings.gameMode)); break;
				case "##TG": element.visible=!!unit; break;
				case "##tg": element.visible=!!unit; setElementText(*element,unit?unit:""); break;
				default: break;
			}
		});
	}
	void updateMapFormSettings(){
		auto map=info.gameSettingsMaps.selected;
		if(map.length&&map!=lobbyView.data.map.data){ // (another map: as /map)
			import std.path: baseName, stripExtension;
			lobbyAction(LobbyAction(LobbyActionType.setMap,-1,util.Array!char(map.baseName.stripExtension.dup)));
		}
	}
	void gameSettingsFormChanged(int formIndex,int elementIndex){
		auto id=forms[formIndex].elements[elementIndex].id;
		if(id=="lcnc"||id=="__ko"){
			if(id=="__ko"){
				foreach(ref element;forms[formIndex].elements.data){
					if(element.id!="##TG") continue;
					try gameSettings.gameModeParam=to!int(element.textInput.data);
					catch(Exception e){}
				}
				auto action=LobbyAction(LobbyActionType.setSettings);
				action.settings=gameSettings;
				lobbyAction(action);
				updateMapFormSettings();
			}
			forms.length=formIndex;
			formsReplaced();
			return;
		}
		forEachGameSettingsElement((int i,int slider){
			auto element=&forms[$-1].elements[i];
			if(slider!=-1){
				if(i!=elementIndex||element.type!=.form.ElementType.slider) return;
				import std.math: round;
				auto range=gameSettingsSliders[slider];
				setGameSettingsSliderValue(slider,range.low+cast(int)round(element.knobPosition*(range.high-range.low)));
				return;
			}
			if(i!=elementIndex) return;
			with(gameSettings) switch(element.id){
				case "pytg": // (game types in order, the parameter of the previous one is kept)
					with(GameMode) gameMode=gameMode==soulHarvest||gameMode==scenario?skirmish:cast(GameMode)(gameMode+1);
					if(gameMode!=GameMode.skirmish&&gameModeParam<=0) gameModeParam=10;
					foreach(ref other;forms[formIndex].elements.data){
						if(other.id!="##TG") continue;
						import std.format: sformat;
						char[16] buffer;
						setElementText(other,sformat(buffer[],"%d",gameModeParam));
					}
					break;
				case "clpr": shuffleSides=element.checked; break;
				case "+sbo": observers=element.checked; break;
				case "csbo": observerChat=element.checked; break;
				case "tsuc": customSpellbooks=element.checked; break;
				case "lpeR": saveReplay=element.checked; break;
				case "spam": // (scrollbar)
					scrollFormList(element.knobPosition);
					break;
				case "siva": alliedVision=element.checked; break;
				case "rpsa": collectAlliedSouls=element.checked; break;
				case "riff": friendlyFire=element.checked; break;
				case "biga": alwaysGib=element.checked; break;
				case "rcon": mapCreatures=!element.checked; break;
				case "sbon": mapSouls=!element.checked; break;
				case "sbvr": revealBlueSouls=element.checked; break;
				default: break;
			}
		});
		syncGameSettingsSliders(); // (the levels are kept in their bounds, also on the other level slider)
		updateGameSettingsForm();
	}
	void syncGameSettingsSliders(){ // (positions of the sliders from the settings)
		forEachGameSettingsElement((int i,int slider){
			auto element=&forms[$-1].elements[i];
			if(slider==-1||element.type!=.form.ElementType.slider) return;
			auto range=gameSettingsSliders[slider];
			(*element).setKnobPosition(float(gameSettingsSliderValue(slider)-range.low)/(range.high-range.low));
		});
	}
	void updateLobbyForm(){
		auto data=lobbyView.data;
		info.lobbyMapFilename=lobbyView.mapFilename;
		if(!lobbyVisible||state||!data||!data.slots.length){
			closeLobbyForm();
			return;
		}
		updateLobbyConfiguration();
		followLobbySettings();
		updateGameSettingsMapScrollbar();
		if(lobbyBootSlot!=-1&&data.slotOf(lobbyBootPlayer)!=lobbyBootSlot) closeLobbyBootForm(); // (the player left or moved)
		auto numSlots=to!int(data.slots.length);
		info.lobbyNumSlots=min(numSlots,data.gameSlots); // (numbered slots)
		info.lobbyLockedSlots=0;
		foreach(i;0..min(info.lobbyNumSlots,64)) if(data.locked(i)) info.lobbyLockedSlots|=1UL<<i;
		auto newLobbyForm=SacForm!DagonBackend.lobby(numSlots);
		auto formSlots=newLobbyForm.height; // (the form only changes for more than five slots)
		if(!lobbyFormOpen){
			closeLobbyForm();
			forms.length=0;
			formsReplaced();
			forms~=sacFormInstance!DagonBackend(newLobbyForm);
			lobbyFormOpen=true;
			lobbyFormSlots=formSlots;
			enableMenu();
		}else if(lobbyFormSlots!=formSlots){
			// Only replace the lobby form itself, keeping chat entry text/cursor/focus, scroll positions and overlay forms.
			auto rebuilt=sacFormInstance!DagonBackend(newLobbyForm);
			preserveLobbyFormState(rebuilt,forms[0]);
			forms[0]=.move(rebuilt);
			lobbyFormSlots=formSlots;
			formsReplaced();
		}
		auto elements=forms[0].elements.data;
		void setText(ref ElementState element,const(char)[] text){
			if(element.textInput.data==text) return;
			element.textInput.length=0;
			foreach(char c;text) element.textInput~=c;
			element.textStart=0;
			element.textEnd=to!int(element.textInput.length);
		}
		int slot=-1;
		char[4] parentId=0; // (form containing the current element: "tols" for a slot, "iPAM" for the map)
		size_t parentEnd=0;
		foreach(i,ref element;elements){
			if(i>=parentEnd) parentId=0;
			if(element.type==.form.ElementType.form){
				if(element.id.among("tols","iPAM")){
					if(element.id=="tols") slot++; // (slot forms in order)
					parentId=element.id;
					parentEnd=i+1+element.numChildren;
				}
				continue;
			}
			if(isLobbyScrolled(element.id)) element.knobPosition=lobbyScrollPosition(element.id);
			if(parentId=="iPAM"){ // map
				if(element.id=="pam_") element.picture=lobbyView.mapFilename.length?"PREV":"\0\0\0\0";
				else if(element.id=="eman"){
					const(char)[] name=data.map.data;
					foreach_reverse(k,char c;name) if(c=='/'||c=='\\'){ name=name[k+1..$]; break; }
					foreach_reverse(k,char c;name) if(c=='.'){ name=name[0..k]; break; }
					setText(element,name);
				}
				continue;
			}
			if(parentId=="tols"){ // slot
				bool used=slot<numSlots;
				const(LobbySlot)* lobbySlot=used?&data.slots[slot]:&emptyLobbySlot;
				bool human=lobbySlot.type==LobbySlotType.human, computer=lobbySlot.type==LobbySlotType.computer;
				static char[4] numbered(string tag,int i){ char[4] r=tag[0..4]; r[0]=cast(char)('1'+i); return r; }
				// (continued game: whose wizard nobody has taken yet, darker than the players)
				const(char)[] original=data.continued&&slot<data.originalNames.length&&!data.locked(slot)?data.originalNames[slot].data:"";
				bool absent=!human&&!computer&&original.length;
				element.visible=used;
				switch(element.id){
					case "munp": // (observer slots are not numbered, slots without an altar have a lock)
						element.picture=data.locked(slot)?"llsl":slot<data.gameSlots?SacForm!DagonBackend.lobbySlotNumber(slot):"\x01non";
						break;
					case "epyt": element.picture=human?"vlpl":computer?"alpl":lobbySlot.type==LobbySlotType.closed?"clsl":"olsl"; break; // (type: human, computer, closed, open)
					case "maet":
						element.visible=human||computer||absent;
						auto team=lobbySlot.team;
						element.picture=0<=team&&team<3?numbered("1mtl",team):"xmtl";
						break;
					case "yder":
						element.visible=human||computer;
						element.picture=computer||lobbySlot.ready?"uhtl":"dhtl";
						break;
					case "eman":
						element.visible=human||computer||absent;
						element.enabled=!absent;
						const(char)[] name=lobbySlot.name.length?lobbySlot.name.data:human?translated("Anonymous"):computer?translated("Computer"):original;
						if(human&&lobbySlot.download!=-1){ // (getting the map: how much has arrived)
							import std.format: sformat;
							char[128] buffer;
							try name=sformat(buffer[],"%s (%d%%)",name[0..min($,100)],lobbySlot.download);
							catch(Exception e){}
							setText(element,name);
						}else if(computer&&lobbySlot.botType==SideType.warlordBot){
							import std.format: sformat;
							char[128] buffer;
							try name=sformat(buffer[],"%s (Warlord)",name[0..min($,100)]);
							catch(Exception e){}
							setText(element,name);
						}else if(human&&original.length&&data.originalPlayers[slot]!=lobbySlot.player) setText(element,translated("%s (was %s)",name,original)); // (see LobbySettings.anySlot)
						else setText(element,name);
						break;
					case "_dog":
						element.visible=human||computer||absent&&!data.locked(slot);
						element.enabled=!absent;
						setText(element,element.visible?lobbyGodName(*lobbySlot):"");
						break;
					default: break;
				}
				continue;
			}
			switch(element.id){
				case "trts": element.enabled=lobbyView.isHost&&lobbyView.canStart; break; // start (host)
				case "tesg": // game settings (host; those of a campaign or a continued game are fixed, there it switches LobbySettings.anySlot)
					element.enabled=lobbyView.isHost&&!data.campaign;
					if(data.continued){
						setText(element,translated(data.settings.anySlot?"Any slot: on":"Any slot: off"));
						element.mouseoverText=translated("If this is on, everyone may take any slot. Otherwise only the players of the recording get their own slots.");
					}
					break;
				default: break;
			}
		}
	}
	void updateSynchronizationRows(){
		info.synchronizationRows.length=0;
		if(!synchronizationFormVisible()) return;
		auto network=synchronizationNetwork();
		int numSlots=state?to!int(state.slots.length):lobbyNumSlots;
		if(numSlots==-1){ // (not known yet)
			numSlots=0;
			foreach(ref player;network.players.data)
				if(isConnectedStatus(player.status))
					numSlots=max(numSlots,player.slot+1);
		}
		foreach(slot;0..numSlots){
			typeof(info.synchronizationRows[0]) row;
			bool found=false;
			foreach(ref player;network.players.data){
				if(player.slot!=slot||player.settings.observer||!isConnectedStatus(player.status)) continue;
				row.name=player.settings.name;
				row.progress=player.loadingProgress;
				found=true;
				break;
			}
			if(!found&&state&&slot<state.slots.length){ // bots are ready (a bot can also play for a player of the recording that is continued)
				auto side=state.slots[slot].controlledSide;
				if(0<=side&&side<32&&state.current.sideType(side)!=SideType.human){
					row.name=getShownSideName(side,state.current);
					row.progress=1.0f;
				}
			}
			info.synchronizationRows~=row; // (missing players: no name, empty bar)
		}
	}
	void updateLoadingScreen(){
		// (started as soon as the map is known, also if loading completes within one frame without yielding)
		if(loadingSampleStarted||loadingDone()||loadingStatus.mapFolder is null||controller&&controller.hasStarted) return;
		loadingSampleStarted=true;
		if(!audio) return;
		auto filename=loadingScreenSample(loadingStatus.mapFolder);
		if(filename.length) audio.playLoadingSample(filename);
	}
	bool loadingScreenHoldsStart(){
		updateLoadingScreen();
		return audio&&audio.loadingSamplePlaying();
	}
	bool loadingScreenControl(){
		if(!audio||!audio.loadingSamplePlaying()||!loadingScreenVisible()) return false;
		if(loadingStatus.progress<1.0f) return false; // (the sample can only be skipped once loading has completed)
		if(keyDown[KEY_ESCAPE]||keyDown[KEY_SPACE]||keyDown[KEY_RETURN]||mouseButtonDown[MB_LEFT]){
			audio.stopLoadingSample(); // skip
			return true;
		}
		return false;
	}

	// main menu of the original (Sacrifice.exe, handler 0x40f6b0): form titl with the dialogs 1ply and qgam over it
	// (the start screen unless the command line asks for a game, see skipMainMenu in app.d)
	MainMenuActions mainMenuActions;
	bool mainMenuOpen=false;
	static void setElementText(ref ElementState element,scope const(char)[] text){
		element.textInput.length=0;
		foreach(char c;text) element.textInput~=c;
		element.textStart=0;
		element.textEnd=element.textCursor=to!int(element.textInput.length);
	}
	// focus of the menu forms: kept when going back to a form (Cancel, after a game), a newly opened form has its default
	int[char[4]] menuFocus;
	void rememberMenuFocus(){
		foreach(ref form;forms.data) menuFocus[form.sacForm.tag]=form.activeIndex;
	}
	void restoreMenuFocus(ref SacFormState!DagonBackend form){
		if(auto index=form.sacForm.tag in menuFocus)
			if(0<=*index&&*index<form.elements.length&&form.elements[*index].enabled&&form.elements[*index].visible)
				form.activeIndex=*index;
	}
	void openMainMenu(MainMenuActions actions,bool back=false){
		rememberMenuFocus();
		mainMenuActions=actions;
		forms.length=0;
		formsReplaced();
		auto form=sacFormInstance!DagonBackend("ltit");
		foreach(ref element;form.elements.data){
			switch(element.id){
				case "magl": element.enabled=!!saveActions.load; break; // load game
				case "srev": // version: the original shows "v0678.05.21", here the commit (about as wide)
					setElementText(element,options.commit[0..min($,11)]);
					break;
				default: break;
			}
		}
		if(back) restoreMenuFocus(form);
		forms~=.move(form);
		mainMenuOpen=true;
		mainMenuLobbyPending=false; // (a lobby that could not be started: the buttons work again)
		enableMenu();
		if(audio&&options.lobbyMusic) audio.finishTheme(Theme.menu); // (music of the original's menus, as in the lobby; after a game: once its theme has ended)
	}
	void closeMainMenu(bool stopMusic=true){
		if(!mainMenuOpen) return;
		rememberMenuFocus();
		mainMenuOpen=false;
		mainMenuLobbyPending=false;
		forms.length=0;
		formsReplaced();
		disableMenu();
		if(stopMusic&&audio){
			audio.stopTheme();
			audio.switchTheme(Theme.none);
		}
	}
	// multiplayer: the menu stays until the lobby is shown (joining: until connected), meanwhile no other game can be started
	bool mainMenuLobbyPending=false;
	void startLobbyFromMainMenu(scope bool delegate() start){
		if(mainMenuLobbyPending||!start) return;
		mainMenuLobbyPending=true;
		foreach(ref form;forms.data) foreach(ref element;form.elements.data)
			if(element.id.among("lcol","8erc","nioj","p1_g")) element.enabled=false;
		if(!start()) openMainMenu(mainMenuActions,true);
	}
	// dialogs over titl (1ply, qgam): only the dialog reacts to the mouse and keyboard until it is closed
	void openMainMenuDialog(char[4] tag,bool back=false){
		rememberMenuFocus();
		if(forms.length>1) forms.length=1;
		auto form=sacFormInstance!DagonBackend(tag);
		foreach(ref element;form.elements.data){
			switch(element.id){
				case "pmcs","ctsc": element.enabled=anyCampaign(element.id=="pmcs"?"Sacrifice":null); break; // campaign, custom campaign
				case "!NAL": element.enabled=mainMenuActions.joinGame!is null; break; // LAN game (the original used IPX)
				case "teni": element.enabled=mainMenuActions.connectInternet!is null; break; // Internet: a dedicated server
				default: break;
			}
		}
		if(tag=="ylp1"&&!anyCampaign("Sacrifice")) form.activeIndex=1; // (the default, campaign, is disabled: first tutorial instead)
		if(tag=="ipct"){
			foreach(ref element;form.elements.data) // (the address that was tried last)
				if(element.id=="__pi") setElementText(element,mainMenuJoinAddress);
		}
		if(tag=="magj") openLan();
		if(back) restoreMenuFocus(form);
		forms~=.move(form);
		formsReplaced();
		if(tag=="magj") updateLan();
	}
	static bool anyCampaign(string name){ // (null: any)
		import campaign: campaignNames;
		import cmp: compareNoCase;
		foreach(existing;campaignNames()) if(name is null||!compareNoCase(existing,name)) return true;
		return false;
	}
	string mainMenuJoinAddress=null;
	void setMainMenuJoinStatus(MainMenuJoinStatus status,string detail=null){
		info.mainMenuJoinText.length=0;
		void line(scope const(char)[] text){
			if(info.mainMenuJoinText.length) info.mainMenuJoinText~='\n';
			foreach(char c;text) info.mainMenuJoinText~=c;
		}
		with(MainMenuJoinStatus)
		if(status.among(failed,startFailed,aborted)){
			line(status==failed?formTexts.get("onGJ","Failed to join game."):translated(status==startFailed?"Failed to start game.":"Game aborted."));
			if(detail.length) line(detail);
		}else{
			if(status==nextMission){
				line(translated("Waiting for the next mission..."));
				return;
			}
			if(status>=finding) line(translated("Finding game..."));
			if(status>=joining) line(translated("Joining game..."));
			if(status>=joined) line(translated("Joined"));
		}
	}
	void closeMainMenuDialog(){
		if(forms.length<=1) return;
		rememberMenuFocus();
		forms.length=1;
		formsReplaced();
	}
	void mainMenuElementClicked(char[4] form,char[4] id){
		if(form.among("ncSG","YPSG","magG","fniG","vdab","tcjr")){
			internetElementClicked(form,id);
			return;
		}
		if(campaignElementClicked(form,id)) return;
		if(replayElementClicked(form,id)) return;
		switch(id){
			case "teni": connectInternet(); break; // Internet
			case "pmcs": // campaign
				import campaign: campaignFileName;
				rosterCustomCampaign=false;
				openRosterForm(campaignFileName("Sacrifice"),RosterMode.campaign);
				break;
			case "ctsc": openCampaignList(); break; // custom campaign
			case "p1_g": openMainMenuDialog("ylp1"); break; // single player
			case "pm_g": // multiplayer: the wizard is chosen first (0x49e870, then mply 0x49f730)
				cancelPendingGame();
				if(mainMenuActions.wizardGiven) openMainMenuDialog("ylpm");
				else openRosterForm("Skirmish",RosterMode.multiplayer);
				break;
			case "ipct": openMainMenuDialog("ipct"); break; // TCP/IP
			case "!NAL": openMainMenuDialog("magj"); break; // LAN
			case "lcol": mainMenuReturnTo="ylpm"; startLobbyFromMainMenu(mainMenuActions.startLocalGame); break; // local game
			case "8erc": mainMenuReturnTo=form; startLobbyFromMainMenu(mainMenuActions.hostGame); break; // TCP/IP, LAN: create game
			case "nioj": // TCP/IP: join (address in the entry box ip__), progress in the form Gjoi
				if(!mainMenuActions.joinGame) break;
				if(form=="magj"){
					joinLanGame();
					break;
				}
				string address=null;
				foreach(ref element;forms[$-1].elements.data)
					if(element.id=="__pi") address=element.textInput.data.idup;
				import std.string: strip;
				mainMenuJoinAddress=address;
				joinedAddress=address.strip;
				mainMenuReturnTo="ipct";
				openMainMenuDialog("iojG");
				if(!mainMenuActions.joinGame(joinedAddress)) openMainMenuDialog("ipct",true);
				break;
			case "trba": // abort joining (also after it failed): back to the TCP/IP dialog (after startFailed: to the screen that started the game)
				stopInternetCampaign();
				if(mainMenuActions.cancelJoin) mainMenuActions.cancelJoin();
				closeMainMenuDialog();
				if(internetFormOpen) showInternetChat();
				else openMainMenuReturnScreen();
				break;
			case "magl": openLoadForm(); break; // load game
			case "tiuq": openMainMenuDialog("magq"); break; // exit (asks first)
			case "stpo": openOptionsScreen(); break; // options
			case "necs": openRosterForm("Scenario",RosterMode.scenario); break; // the wizard, then the scenario screen (0x49f550)
			case "10ut","20ut","30ut": // tutorials: started right away, not through the lobby
				if(!mainMenuActions.startTutorial) break;
				mainMenuReturnTo="ylp1";
				auto actions=mainMenuActions;
				closeMainMenu();
				if(!actions.startTutorial(id[0]-'0')) openMainMenu(actions,true); // (ids are reversed: "10ut" is tu01)
				break;
			case "unem","lcnc": // cancel (TCP/IP: back to the multiplayer dialog, scenario screen: back to the single player dialog)
				if(form=="ylpm") cancelPendingGame();
				if(form.among("ipct","magj")) openMainMenuDialog("ylpm",true);
				else if(form=="p1_g") closeScenarioForm();
				else closeMainMenuDialog();
				break;
			case "__ko":
				if(form=="magq") DagonBackend.app.exit();
				else if(form=="p1_g") startChosenScenario(); // start
				break;
			default: break;
		}
	}

	// what the next multiplayer game was going to be ("Play From Here" in a replay, or a campaign with a multiplayer lobby)
	void cancelPendingGame(){
		if(mainMenuActions.cancelContinuation) mainMenuActions.cancelContinuation();
		if(mainMenuActions.cancelCampaign) mainMenuActions.cancelCampaign();
	}
	bool campaignPending(){ return mainMenuActions.campaignPending&&mainMenuActions.campaignPending(); }

	// back to the screen of the main menu that started the game: Cancel in the lobby, the host left or booted this player,
	// end of the game (victory/defeat form), Exit in the game menu; a game from the command line quits instead, as before
	char[4] mainMenuReturnTo="ltit";
	bool leaveGamePending=false;
	void leaveGame(){ leaveGamePending=true; } // (at the start of the next update, when the game is no longer in use)
	// "Play From Here" in the game menu of a replay: back to the main menu, where the player chooses how to play (local game, TCP/IP,
	// LAN, Internet). The lobby that is opened next continues the recording. (A replay from the command line has not opened the main menu yet)
	MainMenuActions replayMenuActions;
	ref MainMenuActions continuationActions(){ return mainMenuActions.leaveGame?mainMenuActions:replayMenuActions; }
	bool canContinueReplay(){ return controller&&controller.playback&&continuationActions.canContinueReplay&&continuationActions.canContinueReplay(); }
	bool continueReplayPending=false;
	void continueReplayNow(){
		mainMenuActions=continuationActions;
		mainMenuActions.continueReplay();
		mainMenuActions.leaveGame();
		resetGame();
		mainMenuReturnTo="ylpm";
		openMainMenu(mainMenuActions,true);
		if(options.name.length||mainMenuActions.wizardGiven) openMainMenuDialog("ylpm");
		else openRosterForm("Skirmish",RosterMode.multiplayer); // (the name of the player)
	}
	void leaveGameNow(){
		if(pendingLoad.length){
			loadGameNow();
			return;
		}
		bool loadFailed=loadingSavedGame&&startFailedPending&&startFailedStatus==MainMenuJoinStatus.startFailed;
		loadingSavedGame=false;
		if(continueReplayPending){
			continueReplayPending=false;
			if(canContinueReplay) continueReplayNow();
			return;
		}
		if(!mainMenuActions.leaveGame){
			DagonBackend.app.exit();
			return;
		}
		bool nextMission=false, follow=campaignFollows;
		bool onServer=mainMenuReturnTo=="YPSG"; // (Internet mode)
		bool inMission=campaignActive;
		campaignFollows=false;
		if(campaignRepeats){ // (after a defeat)
			campaignRepeats=campaignContinues=false;
			nextMission=mainMenuActions.campaignRepeat();
		}else if(campaignContinues){ // (after a victory or "End mission")
			campaignContinues=false;
			if(state&&campaignActive){
				auto triggers=state.current.triggers, trig=&state.current.trig;
				nextMission=mainMenuActions.campaignNext(trig.nextMission,triggers.trig.filenames.get(trig.nextMissionFilename,null));
			}
		}
		if(internet&&mainMenuActions.leaveInternetGame) mainMenuActions.leaveInternetGame(internet);
		mainMenuActions.leaveGame(); // (saves the recording, discards the game, lobby and network)
		// (Cancel in a lobby of the campaign goes back to the screen that has created it, where the player can choose again)
		if(inMission&&!onServer&&!campaignPending) mainMenuReturnTo="ltit";
		resetGame();
		if(onServer&&(nextMission||follow&&!startFailedPending)){
			openMainMenu(mainMenuActions,true);
			openInternetCampaign(nextMission?InternetCampaign.opens:InternetCampaign.follows);
			return;
		}
		if(nextMission){
			if(audio){
				audio.stopTheme();
				audio.switchTheme(Theme.none);
			}
			if(mainMenuActions.startCampaignMission()) return;
		}
		openMainMenu(mainMenuActions,true);
		if(follow&&!startFailedPending&&mainMenuActions.joinGame){ // (see followCampaign)
			openMainMenuDialog("iojG");
			if(mainMenuActions.joinGame(joinedAddress)){
				setMainMenuJoinStatus(MainMenuJoinStatus.nextMission);
				return;
			}
		}
		openMainMenuReturnScreen();
		if(startFailedPending){ // (see startFailed: the error is shown over the screen that started the game)
			startFailedPending=false;
			setMainMenuJoinStatus(startFailedStatus,startFailedDetail);
			startFailedDetail=null;
			openMainMenuDialog(loadFailed?"rrel":"iojG");
		}
	}
	// the screen of the main menu that started the game (mainMenuReturnTo), over the start screen
	void openMainMenuReturnScreen(){
		auto target=mainMenuReturnTo;
		if(target=="p1_g") openScenarioForm(true);
		else if(target=="YPSG") returnToInternet();
		else if(target==replaysFormTag){
			openLoadForm();
			openReplaysForm(true);
		}
		else if(target!="ltit") openMainMenuDialog(target,true);
	}
	// a game started from the main menu could not be started (e.g. hosting: the port is already in use): as leaveGame,
	// back to the screen that started it, with the error in the form Gjoi (as a failed join, its button closes it)
	bool startFailedPending=false;
	string startFailedDetail=null;
	MainMenuJoinStatus startFailedStatus;
	void startFailed(string detail,MainMenuJoinStatus status=MainMenuJoinStatus.startFailed){
		startFailedPending=true;
		startFailedDetail=detail;
		startFailedStatus=status;
		leaveGame();
	}
	// a running game that cannot go on: as startFailed (from the command line: quits)
	void abortGame(string reason){
		stderr.writeln("game aborted: ",reason);
		startFailed(reason,MainMenuJoinStatus.aborted);
	}
	// games that run at less than 0.5 FPS are aborted, so that the player does not get stuck in them (e.g. far too many creatures on
	// the map). a single slow frame is not enough, it can have other reasons (compiling shaders, the window was dragged on Windows,
	// the computer was asleep), and without the focus the system may hold up the rendering.
	// Controller.run gives up on its own if the simulation is too slow, as the frame would never end
	int numSlowFrames=-1; // (in a row; -1: the last frame does not count, it was at least partly not in the game or without the focus)
	void checkFrameTime(Duration dt)in{ // (dt: of the last frame)
		assert(controller&&controller.hasStarted);
	}do{
		if(!DagonBackend.hasFocus) numSlowFrames=-1;
		else numSlowFrames=dt>maxFrameTime||numSlowFrames==-1?numSlowFrames+1:0;
		if(leaveGamePending||startFailedPending) return; // (already leaving)
		if(controller.tooSlow||numSlowFrames>=2)
			abortGame(translated("The game is too slow (more than %s seconds per frame).",maxFrameTime.total!"seconds"));
	}
	// Mission of a campaign with a multiplayer lobby: after the mission, its host opens the lobby of the next one (or of the same one again).
	// The other players then join it by themselves (the form Gjoi is shown until then, its button aborts this). On a dedicated server, see
	// openInternetCampaign
	string joinedAddress=null; // (of the last game that was joined from the main menu, empty: found on the local network)
	bool campaignFollows=false;
	bool followCampaign(){
		if(!campaignGuest||!mainMenuActions.leaveGame||!controller.network.hostDropped) return false;
		auto network=controller.network;
		if(network.connectionLost||network.relayLost||network.me!=-1&&network.players[network.me].kicked) return false;
		campaignFollows=true;
		internetCampaignPlayer=network.players[network.creator].settings.name;
		leaveGame();
		return true;
	}
	bool campaignRepeats=false; // (Restart after a defeat, the mission has a lobby)
	// campaign (single player): the results of the mission are stored when the victory/defeat form opens (Sacrifice.exe 0x450f70),
	// after a victory OK continues with the next mission; "End mission" continues right away, without a form
	bool campaignContinues=false;
	bool missionWon(){ return campaignActive&&controller&&state.current.isVictorious(controller.controlledSide); }
	@property bool campaignActive(){
		return mainMenuActions.campaignActive&&mainMenuActions.campaignActive()&&state&&state.current.trig.campaign;
	}
	void startCampaign(SavedWiz saved){
		import cmp: compareNoCase;
		auto actions=mainMenuActions;
		auto rules=campaignRules(compareNoCase(saved.wiz.campaign,"Sacrifice")!=0);
		if(rules.multiplayer){
			if(actions.startCampaign(saved,rules)) openMainMenuDialog("ylpm");
			return;
		}
		mainMenuReturnTo="ltit";
		closeMainMenu();
		if(!actions.startCampaign(saved,rules)) openMainMenu(actions,true);
	}
	void updateCampaign(){
		if(gameEnded||!campaignActive) return;
		updateCampaignTest();
		if(!(controller.network?state.committed:state.current).trig.missionEnded) return; // (network: not if it can still be undone)
		gameEnded=true;
		mainMenuActions.campaignResult(MissionResult.ended);
		campaignContinues=true;
		screenFade=1.0f; // (until the loading screen)
		leaveGame();
	}
	// --test-campaign=god,...: wins every mission after a few seconds, in the ethereal realm one god after the other is chosen
	int testCampaignChoice=0;
	void updateCampaignTest(){
		if(!options.testCampaign.length||state.current.frame<5*updateFPS) return;
		auto choices=["none","persephone","pyro","james","stratos","charnel"];
		import std.path: baseName;
		import std.uni: toLower;
		auto map=state.current.map.path.baseName;
		bool ethereal=map.length>2&&map[1..3].toLower=="et";
		if(ethereal){
			state.current.trig.nextMission=cast(int)choices.countUntil(options.testCampaign[testCampaignChoice++%$].toLower);
			state.current.trig.missionEnded=true;
		}else if(map.length>2&&map[1..3].toLower.among("pr","in","cr")) state.current.trig.missionEnded=true;
		else state.current.victory(controller.controlledSide);
	}
	// the scene without a game, as at the start (the music continues, see openMainMenu)
	void resetGame(){
		forms.length=0;
		formsReplaced();
		disableMenu();
		endFormOpen=false;
		endFormAction=0;
		gameEnded=false;
		campaignContinues=campaignRepeats=false;
		screenFade=info.screenFade=0.0f;
		setListenerGain(1.0f);
		hostQuitFormOpen=droppedFormOpen=false;
		pendingSave=null;
		thumbnailRequested=false;
		lobbyFormOpen=false;
		lobbyFormSlots=-1;
		lobbyBootSlot=lobbyBootPlayer=-1;
		lobbyView=LobbyView.init;
		info.lobbyChat.length=0;
		lobbyVisible=false;
		lobbyActions.length=0;
		lobbyNetwork=null;
		lobbyNumSlots=-1;
		if(audio) audio.stopGameSounds();
		loadingScreenDone=loadingScreenCoversStart=loadingSampleStarted=false;
		loadingStatus=typeof(loadingStatus).init;
		info.loadingScreenVisible=false;
		info.resynchProgress=float.nan;
		info.startCountdownProgress=float.nan;
		info.synchronizationRows.length=0;
		info.triggerCinematicsAmount=0.0f;
		speechHistory.length=0;
		speechHistoryIndex=-1;
		speechHistorySampleDelay=-1.0f;
		if(audio) audio.stopHistorySample();
		triggerDismissedTipSide=triggerDismissedTipStartTick=-1;
		triggerDismissedTipText=0;
		triggerModalMouseSaved=triggerMouseReleaseCaptured=false;
		triggerAskFormRunId=-1;
		triggerAskFormOpen=false;
		triggerCameraStartCursor=0;
		triggerCameraLocalActive=triggerCameraRevisionValid=triggerCameraPoseValid=triggerCameraSavedValid=triggerCameraReturning=false;
		triggerCameraZoomRevisionValid=triggerCameraSavedTargetZoomValid=false;
		triggerShakeLocalCursor=0;
		triggerProjectionValid=false;
		advisorCooldowns=AdvisorCooldowns.init;
		lastSelectedId=lastSelectedFrame=0;
		controller=null;
		setState(null);
		mapThemePending=false;
		renderSlot=renderSide=-1;
		DagonBackend.releaseMouse();
		if(audio&&audio.currentTheme.among(Theme.victory,Theme.defeat)){
			audio.stopTheme();
			audio.switchTheme(Theme.normal);
			audio.updateTheme(1.seconds/updateFPS); // TODO: why needed?
		}
	}
	// game menu of the original (form gmnu, Sacrifice.exe 0x4508f5), opened with escape. Surrender and Exit share a place:
	// players of a network game surrender (asked first, form surr; then the defeat form leaves the game), otherwise Exit
	// leaves the game (see leaveGame); Mission Objectives (form mobj), Speech History (form hist) and Options (form igop) replace it,
	// Resume in the first two goes back to the game, OK in Options back to this menu; Save Game and Load Game: see openSaveForm
	bool openGameMenu(bool back=false){
		if(!state||!controller||endFormOpen||forms.length||mouse.menuMode) return false;
		bool surrender=canSurrender(); // (active players; observers and defeated players exit)
		auto form=controller.playback?sacFormInstance(SacForm!DagonBackend.replayMenu()):
			gameEnded&&restartByVote()?sacFormInstance(SacForm!DagonBackend.restartMenu()):sacFormInstance!DagonBackend("unmg");
		foreach(ref element;form.elements.data){
			switch(element.id){
				case "mags": element.enabled=canSaveGame(); break;
				case "magl": element.enabled=canLoadGame(); break;
				case "yalp": element.enabled=canContinueReplay; break;
				case "rrus": element.visible=element.enabled=surrender; break;
				case "tixe": element.visible=element.enabled=!surrender; break;
				default: break;
			}
		}
		if(back) restoreMenuFocus(form);
		forms~=.move(form);
		formsReplaced();
		updateRestartButton();
		enableMenu();
		return true;
	}
	// the surrender hotkey works in the game whatever forms are open, and takes precedence over opening the game menu with escape
	bool surrenderHotkeyPressed=false;
	bool surrenderHotkeyControl(){
		if(!state||!controller||!controller.hasStarted) return false;
		import hotkeys_;
		Modifiers modifiers;
		if(ctrlPressed()) modifiers|=Modifiers.ctrl;
		if(shiftPressed()) modifiers|=Modifiers.shift;
		bool pressed=false;
		foreach(ref hotkey;options.hotkeys[modifiers]){
			if(hotkey.action!=Bindable.surrender||!keyDown[hotkey.keycode]) continue;
			keyDown[hotkey.keycode]=0;
			pressed=true;
			controller.addCommand(Command!DagonBackend(renderSide));
		}
		return pressed;
	}
	bool canSurrender(){
		if(!state||!controller) return false;
		if(renderSide==-1||observing) return false;
		if(state.current.isDefeated(renderSide)) return false;
		if(state.current.isVictorious(renderSide)) return false;
		if(!controller.network) return true;
		if(controller.network.hostDropped) return false;
		return true;
	}
	void closeGameMenu(){
		forms.length=0;
		formsReplaced();
		disableMenu();
		if(controller) controller.updateMenuPause(false);
	}
	void gameMenuElementClicked(char[4] form,char[4] id){
		switch(id){
			case "lcnc": closeGameMenu(); break; // back to the game
			case "tixe": // exit
				closeGameMenu();
				campaignContinues=missionWon(); // (after Resume Game in the victory form)
				leaveGame();
				break;
			case "yalp": // Play From Here (replay)
				if(!canContinueReplay) break;
				closeGameMenu();
				continueReplayPending=true;
				leaveGame();
				break;
			case "rrus": // surrender (asks first)
				if(!canSurrender()) break;
				rememberMenuFocus();
				forms.length=0;
				forms~=sacFormInstance!DagonBackend("rrus");
				formsReplaced();
				break;
			case "kous": // surrender
				closeGameMenu();
				if(canSurrender()) controller.addCommand(Command!DagonBackend(renderSide));
				break;
			case "onus": // do not surrender: back to the game menu
				forms.length=0;
				formsReplaced();
				disableMenu();
				openGameMenu(true);
				break;
			case "mags": openSaveForm(); break;
			case "magl": openLoadForm(); break;
			case "ttsr": // restart (network game that is over for this player)
				closeGameMenu();
				if(restartByVote()) controller.network.requestRestart(controller);
				break;
			case "jbov": openMissionObjectives(); break;
			case "stpo": openGameOptions(); break;
			case "tsih": openSpeechHistory(); break;
			case "verp","txen": if(form=="tsih") showSpeechHistoryEntry(speechHistoryIndex+(id=="txen"?1:-1)); break;
			default: break;
		}
	}
	// the game menu, mission objectives, speech history, options and surrender? pause games with a single active player
	// (see Controller.updateMenuPause)
	// original: 0x47add1, 0x47dea0, a question of a trigger pauses the game, but not during cinematics
	bool triggerQuestionPauses(){ return triggerAskFormOpen&&currentTriggerAsk()!is null&&!state.current.trig.cinematics; }
	// this player is out of a network game (dropped or kicked by the host, or the connection was lost): window of the original (form
	// drop), its button leaves the game. a victory or defeat form stays
	bool droppedFormOpen=false;
	void updateDropped(){
		if(droppedFormOpen||leaveGamePending||!controller||!controller.network||!controller.network.hostDropped) return;
		if(followCampaign()||endFormOpen) return;
		closeTriggerAskForm();
		triggerAskFormOpen=false;
		forms.length=0;
		formsReplaced();
		forms~=sacFormInstance!DagonBackend("pord");
		droppedFormOpen=true;
		enableMenu();
	}
	bool gameMenuPauses(){
		if(!state||!controller||endFormOpen||!forms.length) return false;
		if(triggerQuestionPauses()) return true;
		return !!forms[0].sacForm.tag.among("unmg","jbom","tsih","pogi","oggi","poki","rrus",gameEngineOptionsFormTag,"mags","magl","grps","rrel","dhon");
	}

	// Options (Sacrifice.exe options table 0x4c8db8, handlers 0x40cd40, 0x40e820, 0x40eb10), in the game (forms igop and iggo) and in
	// the main menu (form opts, handler 0x40d080): changes apply at once; settings that sacengine does not have are disabled (mouse
	// wheel zoom, inverted mouse, swapped mouse buttons, mouse speed, key repeat, friendly fire, tips, demo mode, speakers; graphics:
	// detail textures, bump maps, light maps, multitexturing, triple buffering, strips, character textures, number of scars, frame
	// rate, gamma, texture filtering and resolution, detail (TODO); the keyboard and compatibility options); with
	// --persist-settings the changed settings are saved to the settings file (see persistSettings) by OK in the game and when leaving
	// Options in the main menu
	static struct OptionSlider{
		char[4] id; // (of the slider subform)
		int low,high; // (as in the original)
		int defaultValue; // (shown if the setting is not supported)
		int divisor; // (shown as value/divisor with two decimals, 0: as an integer)
		int step=1; // (values are low plus multiples of it)
	}
	static immutable OptionSlider[] optionSliders=[
		{"vpms",0,100,100,0}, // sound effects volume (percent)
		{"vrts",0,100,100,0}, // music volume (percent)
		{"clbd",10,60,20,0}, // double click time (ticks)
		{"unmx",0,60,15,0}, // cross menu time (ticks)
		{"dpsm",16,128,32,32}, // mouse speed (TODO)
		{"tsrk",0,100,50,0}, // key repeat start (TODO)
		{"ldrk",5,20,10,0}, // key repeat delay (TODO)
		{"!rtc",5,9,7,0}, // character texture resolution (TODO)
		{"rcsm",32,4096,256,0,32}, // number of scarred terrain cells (original: up to 256)
		{"etar",10,30,20,0}, // desired frame rate (TODO)
		{"amag",1000,2000,1300,0,10}, // gamma (thousandths)
		// Engine Options (see engineoptions.d; hundredths)
		{"~scl",50,400,100,100,5}, // scale
		{"~asp",100,150,120,100}, // aspect distortion
		{"~glb",0,200,50,100,5}, // glow brightness
		{"~csz",0,128,0,0,8}, // cursor size (0: automatic, -1)
		{"~xhs",0,100,40,100,5}, // X-menu hidden scale
		{"~cms",10,400,100,100,5}, // camera mouse sensitivity
		{"~mws",10,400,100,100,5}, // mouse wheel sensitivity
		{"~sxf",10,400,100,100,5}, // window scroll x factor
		{"~syf",10,400,100,100,5}, // window scroll y factor
	];
	int optionSliderValue(ref const(OptionSlider) slider){
		import std.math: round;
		switch(slider.id){
			case "vpms": return cast(int)round(100.0f*options.soundVolume);
			case "vrts": return cast(int)round(100.0f*options.musicVolume);
			case "clbd": return options.doubleClickSpeed;
			case "unmx": return options.xmenuTime;
			case "rcsm": return options.maxScarTextures;
			case "amag": return cast(int)round(1000.0f*options.gamma);
			case "~scl": return cast(int)round(100.0f*options.scale);
			case "~asp": return cast(int)round(100.0f*options.aspectDistortion);
			case "~glb": return cast(int)round(100.0f*options.glowBrightness);
			case "~csz": return max(0,options.cursorSize);
			case "~xhs": return cast(int)round(100.0f*options.xmenuHiddenScale);
			case "~cms": return cast(int)round(100.0f*options.cameraMouseSensitivity);
			case "~mws": return cast(int)round(100.0f*options.mouseWheelSensitivity);
			case "~sxf": return cast(int)round(100.0f*options.windowScrollXFactor);
			case "~syf": return cast(int)round(100.0f*options.windowScrollYFactor);
			default: return slider.defaultValue;
		}
	}
	void setOptionSliderValue(char[4] id,int value){
		switch(id){
			case "vpms": options.soundVolume=0.01f*value; break;
			case "vrts": options.musicVolume=0.01f*value; break;
			case "clbd": options.doubleClickSpeed=value; break;
			case "unmx": options.xmenuTime=value; break;
			case "rcsm": options.maxScarTextures=value; break;
			case "amag": options.gamma=0.001f*value; updateGamma(); break;
			case "~scl": options.scale=0.01f*value; captureMouseForScale(); break; // (applied by onViewUpdate)
			case "~asp": options.aspectDistortion=0.01f*value; updateProjection(); break;
			case "~glb": options.glowBrightness=0.01f*value; glow.brightness=options.glowBrightness; break;
			case "~csz": options.cursorSize=value?value:-1; break;
			case "~xhs": options.xmenuHiddenScale=0.01f*value; break;
			case "~cms": options.cameraMouseSensitivity=0.01f*value; break;
			case "~mws": options.mouseWheelSensitivity=0.01f*value; break;
			case "~sxf": options.windowScrollXFactor=0.01f*value; break;
			case "~syf": options.windowScrollYFactor=0.01f*value; break;
			default: return;
		}
		updateAudioVolume();
	}
	void updateAudioVolume(){
		if(audio) audio.setVolume(options.volume,options.enableMusic?options.musicVolume:0.0f,options.soundVolume);
	}
	static bool optionSupported(char[4] id){
		return !id.among("mzwm","xrdw","yrdw","paws","dpsm","tsrk","ldrk","riff","opit","medr","keps","KEPS", // (not in sacengine)
		                 "pamd","pamb","paml","xetm","fubt","prts","!rtc","etar", // (graphics, not in sacengine)
		                 "sert","SERT","tedg","TEDG", // (graphics, not in sacengine)
		                 "tpmc"); // (compatibility: TODO)
	}
	// the SacForm of a subform element of an options form
	SacForm!DagonBackend subformSacForm(int formIndex,int elementIndex){
		auto element=&forms[formIndex].elements[elementIndex];
		if(element.parent==-1) return forms[formIndex].sacForm;
		return subformSacForm(formIndex,element.parent).sacElements[element.sacFormIndex].subForms[0].form;
	}
	// id of a subform element in the form that contains it (e.g. "TPOS" or "vpms", the element itself has the tag of the subform;
	// the parent of a subform element is the form that contains it)
	char[4] subformElementId(int formIndex,int elementIndex){
		auto element=&forms[formIndex].elements[elementIndex];
		if(element.parent==-1) return element.id;
		return subformSacForm(formIndex,element.parent).sacElements[element.sacFormIndex].id;
	}
	// calls dg(element index, slider) for the elements of an options form except subforms (children of slider subforms with their slider,
	// otherwise null)
	void forEachOptionsElement(int formIndex,scope void delegate(int,const(OptionSlider)*) dg){
		foreach(i,ref element;forms[formIndex].elements.data){
			if(element.type==.form.ElementType.form) continue;
			const(OptionSlider)* slider=null;
			auto container=forms[formIndex].containingForm(cast(int)i);
			if(container>0){
				auto parentId=subformElementId(formIndex,container);
				foreach(ref candidate;optionSliders) if(candidate.id==parentId) slider=&candidate;
			}
			dg(cast(int)i,slider);
		}
	}
	// state of the elements from the settings (opening the form, Defaults)
	void setOptionsElements(int formIndex){
		forEachOptionsElement(formIndex,(int i,const(OptionSlider)* slider){
			auto element=&forms[formIndex].elements[i];
			if(slider){
				element.enabled=optionSupported(slider.id);
				if(element.id=="eman") setElementText(*element,formTextFromTag(slider.id));
				if(element.type==.form.ElementType.slider){
					element.knobSteps=(slider.high-slider.low)/slider.step;
					(*element).setKnobPosition(float(min(max(optionSliderValue(*slider),slider.low),slider.high)-slider.low)/(slider.high-slider.low));
				}
				return;
			}
			element.enabled=optionSupported(element.id);
			switch(element.id){
				case "sumd": element.checked=!options.enableMusic; break;
				case "vdan": element.checked=!options.advisorHelpSpeech; break;
				case "xcsw": element.checked=options.windowScrollX; break;
				case "ycsw": element.checked=options.windowScrollY; break;
				case "mzwm": element.checked=true; break; // (always)
				case "aasf": element.checked=options.enableAntialiasing; break;
				case "jdiw": element.checked=options.enableWidgets; break;
				case "rcsb": element.checked=options.enableBloodStains; break;
				case "rcsx": element.checked=options.enableScars; break;
				case "gof-": element.checked=!options.enableFog; break;
				case "lift": setElementText(*element,textureFilterText(options.textureFilter)); break;
				case "~cpm": element.checked=options.captureMouse; break;
				case "~fos": element.checked=options.focusOnStart; break;
				case "~mwi": element.checked=options.muteWhenInactive; break;
				case "~stf": element.checked=options.scaleToFit; break;
				case "~ctv": element.checked=options.centerViewport; break;
				case "~ftf": element.checked=options.freetypeFonts; break;
				case "~ppf": element.checked=options.pixelPerfectForms; break;
				case "~obo": element.checked=options.objectivesOverlay; break;
				case "~sfr": element.checked=options.showFrame; break;
				case "~xmn": element.checked=options.xmenu; break;
				case "~hdr": element.checked=options.enableHdr; break;
				case "~lit": element.checked=options.enableLights; break;
				case "~ntl": element.checked=options.enableNttLighting; break;
				case "~glw": element.checked=options.enableGlow; break;
				case "~sao": element.checked=options.enableSSAO; break;
				case "~mpb": element.checked=options.enableMapBottom; break;
				case "~fdw": element.checked=options.fadeWidgets; break;
				case "~rfl": element.checked=options.reduceFlashing; break;
				case "~lbm": element.checked=options.lobbyMusic; break;
				case "~lbt": element.checked=options.lobbyTunnel; break;
				case "~ffl": setElementText(*element,formFilterText(options.formFilter)); break;
				case "~smr": setElementText(*element,shadowMapResolutionText(options.shadowMapResolution)); break;
				case "~lng":
					setElementText(*element,languageText(options.textFolder.length?options.textFolder:"local"));
					element.enabled=textFolderChoices().length>1||!options.textFolder.among("","local"); // (one that is not installed any more can be reset)
					break;
				case "~voi":
					setElementText(*element,languageText(options.voiceFolder));
					element.enabled=availableLanguages.voiceFolders.length!=0||!options.voiceFolder.among("","local");
					break;
				case "opit": element.checked=true; break; // (default)
				case "vrpc": element.enabled=audioDevices().length!=0; break; // (OpenAL devices)
				case "ykdc": element.visible=false; break; // (CD key)
				default: break;
			}
		});
		updateOptionsNumbers(formIndex);
	}
	// text of the texture filtering button (as the original: tf_0, tf_1, tf_2)
	static string textureFilterText(TextureFilterMode filter){
		static immutable char[4][3] tags=["0_ft","1_ft","2_ft"];
		static immutable string[3] fallbacks=["Point","Bilinear","Trilinear"];
		auto text=formTextFromTag(tags[filter]);
		return text.length?text:fallbacks[filter];
	}
	static string formFilterText(FormFilterMode filter){
		static immutable string[] texts=[FormFilterMode.sharpBilinear: "Sharp",FormFilterMode.nearest: "Nearest",FormFilterMode.linear: "Linear"];
		return translated(texts[filter]);
	}
	// languages: the ones that have texts or voices (see findLanguages)
	static string[] textFolderChoices(){ return "local"~availableLanguages.textFolders; }
	static string[] voiceFolderChoices(){ return ["","local"]~availableLanguages.voiceFolders; }
	static string languageText(string folder){
		import std.uni: asCapitalized, toLower;
		import std.conv: to;
		if(folder=="") return translated("Automatic");
		if(folder=="local") return translated("Default");
		return folder==folder.toLower?folder.asCapitalized.to!string:folder; // (e.g. "german")
	}
	static string nextLanguage(string[] choices,string folder){ // (the first one if folder is not installed)
		import std.uni: icmp;
		foreach(i,choice;choices) if(icmp(choice,folder)==0) return choices[(i+1)%$];
		return choices[0];
	}
	static immutable int[] shadowMapResolutions=[512,1024,2048,4096,8192];
	static string shadowMapResolutionText(int resolution){
		import std.conv: text;
		return text(resolution);
	}
	void updateOptionsNumbers(int formIndex){ // (numbers of the sliders)
		forEachOptionsElement(formIndex,(int i,const(OptionSlider)* slider){
			auto element=&forms[formIndex].elements[i];
			if(!slider||element.id!="bmun") return;
			auto value=optionSliderValue(*slider);
			import std.format: sformat;
			char[16] buffer;
			if(slider.id=="~csz"&&value==0){ setElementText(*element,translated("Auto")); return; } // (cursor size: scaled with the HUD)
			setElementText(*element,slider.divisor?sformat(buffer[],"%1.2f",float(value)/slider.divisor):sformat(buffer[],"%d",value));
		});
	}
	// a setting changed (slider moved, checkbox clicked), returns whether the element is one of them
	bool optionsElementChanged(int formIndex,int elementIndex){
		bool result=false;
		char[4] languageOption=0;
		forEachOptionsElement(formIndex,(int i,const(OptionSlider)* slider){
			if(i!=elementIndex) return;
			auto element=&forms[formIndex].elements[i];
			if(slider){
				if(element.type!=.form.ElementType.slider) return;
				import std.math: round;
				setOptionSliderValue(slider.id,slider.low+slider.step*cast(int)round(element.knobPosition*(slider.high-slider.low)/slider.step));
				result=true;
				return;
			}
			result=true;
			switch(element.id){
				case "sumd": options.enableMusic=!element.checked; updateAudioVolume(); break;
				case "vdan": options.advisorHelpSpeech=!element.checked; break;
				case "xcsw": options.windowScrollX=element.checked; break;
				case "ycsw": options.windowScrollY=element.checked; break;
				case "aasf": options.enableAntialiasing=element.checked; antiAliasing.enabled=options.enableAntialiasing; break;
				case "jdiw": options.enableWidgets=element.checked; break;
				case "rcsb": options.enableBloodStains=element.checked; break;
				case "rcsx": options.enableScars=element.checked; break;
				case "gof-": options.enableFog=!element.checked; if(state) renderer.setFog(options.enableFog); break;
				case "lift": // texture filtering: cycles point, bilinear, trilinear (Sacrifice.exe 0x40d913)
					options.textureFilter=cast(TextureFilterMode)((options.textureFilter+1)%(TextureFilterMode.max+1));
					WorldTexture.filter=options.textureFilter;
					setElementText(*element,textureFilterText(options.textureFilter));
					break;
				// Engine Options (all applied at once)
				case "~cpm":
					options.captureMouse=element.checked;
					if(state){
						if(options.captureMouse) DagonBackend.captureMouse();
						else if(!DagonBackend.isFullscreen) DagonBackend.releaseMouse();
					}
					break;
				case "~fos": options.focusOnStart=element.checked; break;
				case "~mwi": options.muteWhenInactive=element.checked; break; // (applied by onViewUpdate)
				case "~stf": options.scaleToFit=element.checked; break; // (applied by onViewUpdate)
				case "~ctv": options.centerViewport=element.checked; break; // (applied by onViewUpdate)
				case "~ftf": options.freetypeFonts=element.checked; renderer.setFreetypeFonts(options.freetypeFonts); break;
				case "~ppf": options.pixelPerfectForms=element.checked; renderer.setPixelPerfectForms(options.pixelPerfectForms); break;
				case "~obo": options.objectivesOverlay=element.checked; break;
				case "~sfr": options.showFrame=element.checked; break;
				case "~xmn": options.xmenu=element.checked; break;
				case "~hdr": options.enableHdr=element.checked; setupMapEnvironment(); break;
				case "~lit":
					options.enableLights=element.checked;
					if(!options.enableLights) dynamicLighting.clear();
					break;
				case "~ntl": options.enableNttLighting=deferredEnvPass.enableNttLighting=element.checked; break;
				case "~glw": options.enableGlow=element.checked; glow.enabled=options.enableGlow; break;
				case "~sao": options.enableSSAO=element.checked; ssao.enabled=options.enableSSAO; break;
				case "~mpb": options.enableMapBottom=element.checked; if(state) state.current.map.setMapBottom(options.enableMapBottom); break;
				case "~fdw": options.fadeWidgets=element.checked; break; // (applied by placeWidgets)
				case "~rfl": options.reduceFlashing=element.checked; updateFlashLimiter(); break;
				case "~lbm": options.lobbyMusic=element.checked; break;
				case "~lbt": options.lobbyTunnel=element.checked; break;
				case "~ffl":
					options.formFilter=cast(FormFilterMode)((options.formFilter+1)%(FormFilterMode.max+1));
					DagonBackend.formFilter=cast(.FormFilter)options.formFilter;
					setElementText(*element,formFilterText(options.formFilter));
					break;
				case "~smr":
					int next=shadowMapResolutions[0];
					foreach(resolution;shadowMapResolutions) if(resolution>options.shadowMapResolution){ next=resolution; break; }
					options.shadowMapResolution=next;
					setShadowMapResolution(options.shadowMapResolution);
					setElementText(*element,shadowMapResolutionText(options.shadowMapResolution));
					break;
				case "~lng": case "~voi": languageOption=element.id; break; // (below, all elements change)
				default: result=false; break;
			}
		});
		if(languageOption=="~lng") chooseNextLanguage(options.textFolder,textFolderChoices());
		else if(languageOption=="~voi") chooseNextLanguage(options.voiceFolder,voiceFolderChoices());
		updateOptionsNumbers(formIndex);
		return result;
	}
	// the texts and voices of --text-folder and --voice-folder, while an options form is open
	bool applyLanguage(){
		import nttData: loadLanguage, samps;
		import maplanguage: updateMapLanguages;
		import hotkeys_: initHotkeys;
		auto previousSamps=samps;
		try loadLanguage(options.enableReadFromWads,options.voiceFolder,options.codePage,options.textFolder);
		catch(Exception e){ // (e.g. a damaged file: the previous language is still used)
			import std.stdio: stderr;
			stderr.writeln("error: could not load the language: ",e.msg);
			options.textFolder=appliedTextFolder;
			options.voiceFolder=appliedVoiceFolder;
			return false;
		}
		appliedTextFolder=options.textFolder;
		appliedVoiceFolder=options.voiceFolder;
		AudioBackend!DagonBackend.voicesChanged(previousSamps);
		updateMapLanguages();
		if(controller) controller.updateSpeechDurations();
		initHotkeys(); // (names of the keys)
		renderer.languageChanged();
		// the texts in the states of the open forms
		foreach(formIndex,ref form;forms.data){
			auto current=sacFormInstance(form.sacForm);
			foreach(i,ref element;form.elements.data) element.mouseoverText=current.elements[i].mouseoverText;
			setOptionsElements(cast(int)formIndex);
		}
		if(optionsFormOpen) showOptionsSubform(optionsSubform);
		return true;
	}
	void chooseNextLanguage(ref string folder,string[] choices){ // (folder: options.textFolder or options.voiceFolder)
		string next=folder;
		foreach(_;choices){
			folder=next=nextLanguage(choices,next);
			if(applyLanguage()) return; // (otherwise it cannot be used, and folder is the previous one again)
		}
	}
	string appliedTextFolder,appliedVoiceFolder; // (the ones that are used)

	void openGameOptions(){
		rememberMenuFocus();
		forms.length=0;
		forms~=sacFormInstance!DagonBackend("pogi");
		formsReplaced();
		setOptionsElements(cast(int)forms.length-1);
	}
	void gameOptionsChanged(int formIndex,int elementIndex){
		if(forms[formIndex].sacForm.tag=="poki"){ // keyboard (ikop): OK goes back to the options (Sacrifice.exe 0x4508f5)
			if(forms[formIndex].elements[elementIndex].id=="koki"){
				forms.length=0;
				formsReplaced();
				openGameOptions();
				return;
			}
			keyboardElementClicked(formIndex,elementIndex);
			return;
		}
		if(forms[formIndex].sacForm.tag=="pogi"&&forms[formIndex].elements[elementIndex].id=="poki"){
			rememberMenuFocus();
			forms.length=0;
			forms~=sacFormInstance!DagonBackend("poki");
			formsReplaced();
			updateKeyboardLists();
			return;
		}
		if(forms[formIndex].sacForm.tag==gameEngineOptionsFormTag){ // Engine Options: OK goes back to the options
			if(forms[formIndex].elements[elementIndex].id==gameEngineOptionsOkId){
				forms.length=0;
				formsReplaced();
				openGameOptions();
				return;
			}
			optionsElementChanged(formIndex,elementIndex);
			return;
		}
		if(forms[formIndex].elements[elementIndex].id==gameEngineOptionsFormTag&&forms[formIndex].elements[elementIndex].type==.form.ElementType.button){
			rememberMenuFocus();
			forms.length=0;
			forms~=sacFormInstance!DagonBackend(gameEngineOptionsFormTag);
			formsReplaced();
			setOptionsElements(cast(int)forms.length-1);
			return;
		}
		if(forms[formIndex].sacForm.tag=="oggi"){ // graphics: OK goes back to the options (Sacrifice.exe 0x450915)
			if(forms[formIndex].elements[elementIndex].id=="koog"){
				forms.length=0;
				formsReplaced();
				openGameOptions();
				return;
			}
			optionsElementChanged(formIndex,elementIndex);
			return;
		}
		if(forms[formIndex].elements[elementIndex].id=="pogi"&&forms[formIndex].elements[elementIndex].type==.form.ElementType.button){ // graphics
			rememberMenuFocus();
			forms.length=0;
			forms~=sacFormInstance!DagonBackend("oggi");
			formsReplaced();
			setOptionsElements(cast(int)forms.length-1);
			return;
		}
		if(forms[formIndex].elements[elementIndex].id=="kopo"){ // OK: back to the game menu
			saveUserSettings();
			forms.length=0;
			formsReplaced();
			disableMenu();
			openGameMenu(true);
			return;
		}
		optionsElementChanged(formIndex,elementIndex);
	}

	// Options in the main menu (form opts): the buttons on the left show their subform (GOPT, SOPT, KOPT, COPT, CMPT) on the right,
	// Defaults asks (form dflt) and sets the defaults, Main Menu goes back to the title screen; sound: Change Provider chooses the
	// OpenAL device (form prvf, error: form prve)
	char[4] optionsSubform="TPOG"; // (as the original: graphics first)
	bool optionsFormOpen(){ return mainMenuOpen&&forms.length&&forms[0].sacForm.tag=="stpo"; }
	void openOptionsScreen(){
		rememberMenuFocus();
		forms.length=0;
		forms~=sacFormInstance!DagonBackend("stpo");
		formsReplaced();
		setOptionsElements(0);
		showOptionsSubform(optionsSubform);
		foreach(i,ref element;forms[0].elements.data) // (focus: the button of the subform that is shown)
			if(element.type==.form.ElementType.button&&element.parent==-1&&element.id==subformButton(optionsSubform)) forms[0].activeIndex=cast(int)i;
	}
	static char[4] subformButton(char[4] subform){ // ("TPOS": "tpos")
		import std.ascii: toLower;
		char[4] result;
		foreach(i,c;subform) result[i]=toLower(c);
		return result;
	}
	void showOptionsSubform(char[4] subform){
		optionsSubform=subform;
		info.keyboardListsShown=subform=="TPOK";
		if(info.keyboardListsShown) updateKeyboardLists();
		info.resolutionListShown=subform=="TPOG";
		if(info.resolutionListShown) updateResolutionList(true);
		foreach(i,ref element;forms[0].elements.data)
			if(element.type==.form.ElementType.form&&element.parent==0)
				element.visible=subformElementId(0,cast(int)i)==subform;
		updateOptionsAudioDevice();
	}
	void updateOptionsAudioDevice(){
		info.optionsAudioDeviceShown=optionsSubform=="TPOS";
		info.optionsAudioDevice=currentAudioDevice();
	}
	void closeOptionsScreen(){
		saveUserSettings();
		openMainMenu(mainMenuActions,true);
	}
	void optionsScreenChanged(char[4] form,int formIndex,int elementIndex){
		auto id=forms[formIndex].elements[elementIndex].id;
		switch(form){
			case "stpo":
				if(forms[formIndex].elements[elementIndex].type==.form.ElementType.button&&forms[formIndex].elements[elementIndex].parent==-1){ // (on the left)
					switch(id){
						case "tpog","tpos","tpok","tpoc","tpmc",engineOptionsFormTag: // (gopt, sopt, kopt, copt, cmpt, Engine Options)
							import std.ascii: toUpper;
							char[4] subform;
							foreach(i,c;id) subform[i]=toUpper(c);
							showOptionsSubform(subform);
							break;
						case "tlfd": // defaults? (form dflt)
							rememberMenuFocus();
							forms~=sacFormInstance!DagonBackend("tlfd");
							formsReplaced();
							break;
						case "unem": closeOptionsScreen(); break; // main menu
						default: break;
					}
					break;
				}
				if(id=="vrpc"){ openAudioDeviceForm(); break; } // change provider
				if(id==resolutionFormTag){ openResolutionForm(); break; } // edit resolutions
				if(keyboardElementClicked(formIndex,elementIndex)) break;
				optionsElementChanged(formIndex,elementIndex);
				break;
			case "tlfd": // defaults?
				forms.length=1;
				formsReplaced();
				if(id=="kofd") setDefaultOptions();
				break;
			case "fvrp": // choose the OpenAL device
				if(Renderer!DagonBackend.isListElement(id)){ // (scrollbar)
					scrollFormList(forms[formIndex].elements[elementIndex].knobPosition);
					break;
				}
				if(id=="__ko") chooseAudioDevice();
				else if(id=="lcnc") closeAudioDeviceForm();
				break;
			case resolutionFormTag: resolutionFormChanged(id); break;
			case "evrp": // the device could not be used
				forms.length=1;
				formsReplaced();
				break;
			default: break;
		}
	}
	// Defaults: the settings of the Options screens get their default values, and their lines are removed from the settings file
	void setDefaultOptions(){
		Options defaults;
		auto deviceChanged=options.audioDevice!=defaults.audioDevice;
		copyUserSettings(options,defaults);
		updateAudioVolume();
		applyGraphicsOptions();
		if(deviceChanged) reopenAudioDevice(null);
		if(options.persistSettings){
			try{
				resetUserSettings(options);
				copyUserSettings(savedOptions,defaults);
			}catch(Exception e){
				import std.stdio: stderr;
				stderr.writeln("error: could not remove the settings from '",options.settingsFile,"': ",e.msg);
			}
		}
		setOptionsElements(0);
		updateOptionsAudioDevice();
	}
	bool audioDeviceFormOpen(){ return optionsFormOpen&&forms[$-1].sacForm.tag=="fvrp"; }
	void openAudioDeviceForm(){
		auto names=audioDevices();
		if(!names.length) return;
		rememberMenuFocus();
		auto list=&info.audioDevices;
		list.entries=names;
		list.lines.length=0;
		foreach(i,name;names){
			if(i) list.lines~='\n';
			foreach(char c;name) list.lines~=c;
		}
		auto current=currentAudioDevice();
		list.selection=0;
		foreach(i,name;names) if(name==current) list.selection=cast(int)i;
		list.scroll=list.selection; // (limited by the renderer)
		auto form=sacFormInstance!DagonBackend("fvrp");
		foreach(i,ref element;form.elements.data) if(Renderer!DagonBackend.isListElement(element.id)) form.activeIndex=cast(int)i;
		forms~=.move(form);
		formsReplaced();
	}
	void closeAudioDeviceForm(){
		forms.length=1;
		formsReplaced();
	}
	void chooseAudioDevice(){
		auto name=info.audioDevices.selected;
		closeAudioDeviceForm();
		if(!name.length||name==currentAudioDevice()) return;
		if(!reopenAudioDevice(name)){ // (as the original: an error message, the device stays as it was)
			forms~=sacFormInstance!DagonBackend("evrp");
			formsReplaced();
			return;
		}
		options.audioDevice=name;
		updateOptionsAudioDevice();
	}

	// Graphics Options, Screen Resolution (textbox resn): the resolutions of --resolution-options and the current one, which is selected
	immutable(int[2])[] shownResolutions;
	void updateResolutionList(bool scroll=false){
		immutable(int[2]) current=[options.width,options.height];
		shownResolutions=options.resolutionOptions.withResolution(current);
		auto list=&info.keyboardLists[7];
		list.lines.length=0;
		foreach(i,ref resolution;shownResolutions){
			if(i) list.lines~='\n';
			foreach(char c;resolutionsText((&resolution)[0..1])) list.lines~=c;
		}
		list.numLines=cast(int)shownResolutions.length;
		list.selection=cast(int)shownResolutions.countUntil(current);
		if(!scroll) return;
		Vector2f position,size; // (the current one in the middle, limited by the renderer)
		if(!Renderer!DagonBackend.keyboardListBox(forms[0].sacForm,Renderer!DagonBackend.keyboardListIds[7],position,size)) return;
		list.scroll=max(0,list.selection-Renderer!DagonBackend.keyboardListRows(size)/2);
	}
	// Edit Resolutions (form "~res", see engineoptions.d): the list as in --resolution-options, with the current resolution
	bool resolutionsEdited=false; // (then resolutions that are not in the list were removed on purpose)
	void openResolutionForm(){
		rememberMenuFocus();
		auto form=sacFormInstance!DagonBackend(resolutionFormTag);
		foreach(i,ref element;form.elements.data){
			if(element.id!=resolutionEntryId) continue;
			setElementText(element,resolutionsText(shownResolutions));
			form.activeIndex=cast(int)i;
		}
		forms~=.move(form);
		formsReplaced();
	}
	void resolutionFormChanged(char[4] id){
		if(id==resolutionOkId){
			try{
				foreach(ref element;forms[$-1].elements.data)
					if(element.id==resolutionEntryId) options.resolutionOptions=parseResolutions(element.textInput.data);
			}catch(Exception e){ // (the form stays open)
				foreach(ref element;forms[$-1].elements.data)
					if(element.id==resolutionHelpId) setElementText(element,translated("Not a resolution: %s",e.msg));
				return;
			}
			resolutionsEdited=true;
			updateResolutionList(true);
		}else if(id!="lcnc") return;
		forms.length=1;
		formsReplaced();
	}
	// resolution of the image (--resolution) from the next frame on, the window then gets its size (see updateWindowScale)
	void setResolution(int newWidth,int newHeight){
		if(newWidth<=0||newHeight<=0||newWidth==width&&newHeight==height) return;
		captureMouseForScale(); // (the cursor stays at the same place of the forms, which are centered and scaled with the height)
		auto factor=float(newHeight)/height;
		mouse.x=max(0.0f,min(0.5f*newWidth+factor*(mouse.x-0.5f*width),newWidth));
		mouse.y=max(0.0f,min(factor*mouse.y,newHeight));
		immutable(int[2]) previous=[options.width,options.height]; // (can still be chosen, also after a restart)
		if(!resolutionsEdited&&canBeResolutionOption(previous)) options.resolutionOptions=options.resolutionOptions.withResolution(previous);
		resize(newWidth,newHeight);
		options.width=newWidth;
		options.height=newHeight;
		options.detectResolution=false;
		windowSizeOutdated=true;
		camera.width=width;
		camera.height=height;
		info.hudScaling=info.height/480.0f;
		updateProjection();
		updateScreenScaling();
		updateResolutionList();
	}

	// --persist-settings: the settings of the Options screens that changed are written to the settings file (see persistSettings)
	Options savedOptions; // (the settings when they were read or saved last)
	// Options, Keyboard (kopt in the main menu, ikop in the game; Sacrifice.exe 0x40e340): Control Keys (keym) and Command Bindings
	// (keyo) list the keys; clicking a line asks for a key (kbct: Press Key To Bind, Cancel, Remove Binding); Add New Binding (key+)
	// first asks for the command (nbnd: categories clst, commands slst); Reset To Default (keyr) asks (kbr?). As the original, a key is
	// bound to one command only, and a command keeps the new key and at most one of its previous keys (Hotkeys.bind). With
	// --persist-settings, changed bindings are written to the --hotkeys file (a new hotkeys.txt if there is none) when the settings are
	// saved; after Reset To Default, the previous file is kept as a backup if it had other bindings
	bool hotkeysChanged=false, hotkeysReset=false;
	Bindable keyboardAction; // (the command whose key is asked for)
	string keyboardParameter;
	BindableCategory keyboardCategory;
	Bindable[] keyboardControlRows; // (lines of Control Keys: the original's, and sacengine's when they have keys)
	CommandKeys[] keyboardCommandRows; // (lines of Command Bindings)
	CommandKeys[] keyboardCategoryRows; // (lines of the commands of a category)
	@property bool keyboardCaptureOpen(){ return forms.length&&forms[$-1].sacForm.tag=="tcbk"; }
	@property bool dialogOpen(){ return mainMenuOpen||keyboardDialogOpen||saveDialogOpen||summaryOpen; } // (only the last form reacts to the mouse and the keyboard)
	@property bool keyboardDialogOpen(){ return forms.length>1&&!!forms[$-1].sacForm.tag.among("tcbk","dnbn","?rbk")&&!mainMenuOpen; }
	static immutable BindableCategory[] keyboardCategories=[BindableCategory.orders,BindableCategory.miscellaneous,
		BindableCategory.formations,BindableCategory.taunts,BindableCategory.creationSpells,BindableCategory.spells,
		BindableCategory.neutralSpells,BindableCategory.persephoneSpells,BindableCategory.persephoneCreatures,BindableCategory.pyroSpells,
		BindableCategory.pyroCreatures,BindableCategory.jamesSpells,BindableCategory.jamesCreatures,BindableCategory.stratosSpells,
		BindableCategory.stratosCreatures,BindableCategory.charnelSpells,BindableCategory.charnelCreatures,
		BindableCategory.controlKeys]; // (Control Keys: also sacengine's, e.g. Move Up)
	void updateKeyboardLists(){
		static void setLines(ref KeyboardList list,scope void delegate(scope void delegate(const(char)[])) lines){
			list.lines.length=0;
			list.numLines=0;
			lines((const(char)[] line){
				if(list.numLines) list.lines~='\n';
				foreach(c;line) list.lines~=c;
				list.numLines++;
			});
			if(list.selection>=list.numLines) list.selection=-1;
		}
		keyboardControlRows=[];
		foreach(i,bindable;controlKeys) if(i<6||options.hotkeys.keysOf(bindable).length) keyboardControlRows~=bindable;
		setLines(info.keyboardLists[0],(scope dg){
			foreach(bindable;keyboardControlRows) dg(bindableText(bindable)~"\t"~keysText(options.hotkeys.keysOf(bindable)));
		});
		keyboardCommandRows=[];
		foreach(category;keyboardCategories) if(category!=BindableCategory.controlKeys) foreach(ref row;categoryCommands(category))
			foreach(ref command;options.hotkeys.commands)
				if(command.action==row.action&&command.keys.length&&(command.parameter==row.parameter||row.action!=Bindable.castSpell)) keyboardCommandRows~=command;
		foreach(ref command;options.hotkeys.commands) // (others, e.g. Send Chat Message with a text)
			if(command.keys.length&&!isControlKey(command.action)&&!keyboardCommandRows.canFind!(c=>c.action==command.action&&c.parameter==command.parameter))
				keyboardCommandRows~=command;
		setLines(info.keyboardLists[1],(scope dg){
			foreach(ref command;keyboardCommandRows){
				dg(commandText(command.action,command.parameter)~"\t"~keysText(command.keys));
			}
		});
		setLines(info.keyboardLists[2],(scope dg){ foreach(category;keyboardCategories) dg(categoryText(category)); });
		setLines(info.keyboardLists[3],(scope dg){ foreach(ref command;keyboardCategoryRows) dg(commandText(command.action,command.parameter)); });
	}
	KeyboardList* keyboardList(int formIndex,char[4] id){
		auto index=Renderer!DagonBackend.keyboardListIndex(id);
		int first,last;
		if(index==-1||!Renderer!DagonBackend.keyboardListsForm(forms[formIndex].sacForm,info,first,last)||index<first||index>=last) return null;
		return &info.keyboardLists[index];
	}
	void updateKeyboardScrollbars(){ // (knobs from the scroll)
		foreach(formIndex,ref form;forms.data){
			foreach(ref element;form.elements.data){
				auto list=keyboardList(cast(int)formIndex,element.id);
				if(!list) continue;
				element.knobSteps=max(1,list.scrollMax);
				element.knobPosition=list.scrollMax?float(list.scroll)/list.scrollMax:0.0f;
			}
		}
	}
	// mouse button pressed on a list: a line, or the scrollbar (as a slider)
	bool keyboardListPressed(int formIndex,int elementIndex){
		auto id=forms[formIndex].elements[elementIndex].id;
		auto list=keyboardList(formIndex,id);
		if(!list) return false;
		Vector2f position,size;
		if(!Renderer!DagonBackend.keyboardListBox(forms[formIndex].sacForm,id,position,size)) return false;
		auto mouse=lobbyMousePosition(formIndex);
		if(mouse.x>=position.x+size.x){
			pressSlider(formIndex,elementIndex);
			return false;
		}
		if(mouse.x<position.x) return false;
		auto line=Renderer!DagonBackend.keyboardListLineAt(*list,size,mouse.y-position.y);
		if(line==-1) return true;
		list.selection=line;
		playFormSound(FormSound.click);
		switch(Renderer!DagonBackend.keyboardListIndex(id)){
			case 0: askKey(keyboardControlRows[line],null); break; // Control Keys
			case 1: askKey(keyboardCommandRows[line].action,keyboardCommandRows[line].parameter); break; // Command Bindings
			case 2: // categories: their commands
				keyboardCategory=keyboardCategories[line];
				keyboardCategoryRows=categoryCommands(keyboardCategory);
				info.keyboardLists[3].selection=-1;
				info.keyboardLists[3].scroll=0;
				updateKeyboardLists();
				break;
			case 6: lanListClicked(line); break;
			case 7: setResolution(shownResolutions[line][0],shownResolutions[line][1]); break; // Graphics: resolutions
			case 4,5: internetListClicked(Renderer!DagonBackend.keyboardListIndex(id),line); break; // Internet: games, players
			case 3: // a command: its key
				auto command=keyboardCategoryRows[line];
				forms.length=forms.length-1; // (closes nbnd)
				formsReplaced();
				askKey(command.action,command.parameter);
				break;
			default: break;
		}
		return true;
	}
	void askKey(Bindable action,string parameter){
		keyboardAction=action;
		keyboardParameter=parameter;
		rememberMenuFocus();
		forms~=sacFormInstance!DagonBackend("tcbk");
		formsReplaced();
	}
	void closeKeyboardDialog(){
		if(forms.length<=1) return;
		forms.length=forms.length-1;
		formsReplaced();
		updateKeyboardLists();
	}
	// kbct: the first key pressed (not Ctrl or Shift, which are taken as modifiers; Sacrifice.exe 0x40e392) is bound
	bool keyboardCaptureControl(){
		if(!keyboardCaptureOpen) return false;
		foreach(keycode,count;keyDown){
			if(!count||keycode.among(KEY_LCTRL,KEY_RCTRL,KEY_LSHIFT,KEY_RSHIFT)) continue;
			if(keycode==KEY_CAPSLOCK&&options.hotkeys.capsIsCtrl&&ctrlPressed()) continue;
			Modifiers modifiers;
			if(ctrlPressed()&&keycode!=KEY_CAPSLOCK) modifiers|=Modifiers.ctrl;
			if(shiftPressed()) modifiers|=Modifiers.shift;
			options.hotkeys.bind(keyboardAction,keyboardParameter,ModKeycode(modifiers,cast(int)keycode));
			hotkeysChanged=true;
			keyDown[]=0;
			playFormSound(FormSound.click);
			closeKeyboardDialog();
			selectKeyboardCommand(keyboardAction,keyboardParameter);
			return true;
		}
		return false;
	}
	void selectKeyboardCommand(Bindable action,string parameter){ // (the changed line, in view; as 0x40e5cd)
		auto index=isControlKey(action)?0:1;
		auto list=&info.keyboardLists[index];
		list.selection=-1;
		if(index==0){
			foreach(i,bindable;keyboardControlRows) if(bindable==action) list.selection=cast(int)i;
		}else{
			foreach(i,ref command;keyboardCommandRows) if(command.action==action&&command.parameter==parameter) list.selection=cast(int)i;
		}
		if(list.selection==-1) return;
		if(list.selection<list.scroll) list.scroll=list.selection;
		Vector2f position,size;
		foreach(ref form;forms.data){
			if(!Renderer!DagonBackend.keyboardListBox(form.sacForm,Renderer!DagonBackend.keyboardListIds[index],position,size)) continue;
			auto rows=Renderer!DagonBackend.keyboardListRows(size);
			if(list.selection>=list.scroll+rows) list.scroll=list.selection-rows+1;
		}
	}
	// buttons and list scrollbars of the keyboard options (main menu subform TPOK, in the game ikop)
	bool keyboardElementScrolled(int formIndex,int elementIndex){ // (scrollbar)
		auto element=&forms[formIndex].elements[elementIndex];
		auto list=keyboardList(formIndex,element.id);
		if(!list) return false;
		import std.math: round;
		list.scroll=cast(int)round(element.knobPosition*list.scrollMax);
		return true;
	}
	bool keyboardElementClicked(int formIndex,int elementIndex){
		auto element=&forms[formIndex].elements[elementIndex];
		if(keyboardElementScrolled(formIndex,elementIndex)) return true;
		switch(element.id){
			case "+yek": // Add New Binding
				rememberMenuFocus();
				keyboardCategoryRows=[];
				foreach(i;2..4) info.keyboardLists[i]=KeyboardList.init;
				forms~=sacFormInstance!DagonBackend("dnbn");
				formsReplaced();
				updateKeyboardLists();
				return true;
			case "ryek": // Reset To Default
				rememberMenuFocus();
				forms~=sacFormInstance!DagonBackend("?rbk");
				formsReplaced();
				return true;
			default: return false;
		}
	}
	void keyboardDialogChanged(int formIndex,int elementIndex){
		auto element=&forms[formIndex].elements[elementIndex];
		switch(forms[formIndex].sacForm.tag){
			case "tcbk": // press a key
				if(element.id=="-yek"){ // Remove Binding
					options.hotkeys.unbind(keyboardAction,keyboardParameter);
					hotkeysChanged=true;
					foreach(i;0..2) info.keyboardLists[i].selection=-1;
				}
				if(element.id.among("-yek","yeki")) closeKeyboardDialog(); // (yeki: Cancel)
				break;
			case "dnbn": // choose a command
				if(auto list=keyboardList(formIndex,element.id)){ // (scrollbar)
					import std.math: round;
					list.scroll=cast(int)round(element.knobPosition*list.scrollMax);
					break;
				}
				if(element.id=="yeki") closeKeyboardDialog(); // Cancel
				break;
			case "?rbk": // reset to default?
				if(element.id=="__ko"){
					options.hotkeys=defaultHotkeys();
					hotkeysChanged=hotkeysReset=true;
					foreach(ref list;info.keyboardLists) list.selection=-1;
				}
				if(element.id.among("__ko","lcnc")) closeKeyboardDialog();
				break;
			default: break;
		}
	}
	// Ctrl+Shift and a key in the game (Sacrifice.exe 0x464000, 0x4611a0): binds the key (without modifiers) to what is under the
	// cursor: a spell of the spellbook, the ability of a selected creature, or an item of the X-menu; not the keys that are fixed
	// in the original (creature groups, movement)
	bool hoveredCommand(out CommandKeys command){
		if(mouse.status==MouseStatus.xmenu){
			if(mouse.xmenuTargetId=="\0\0\0\0") return false;
			import xmnu;
			auto item=renderer.sacXmenu.get(mouse.xmenuTargetId).xmnu;
			final switch(cast(XmnuAction)item.action) with(XmnuAction){
				case abort: return false;
				case attack,attackDefault: command=CommandKeys(Bindable.attack); return true;
				case guard,guardDefault: command=CommandKeys(Bindable.guard); return true;
				case move,moveDefault: command=CommandKeys(Bindable.move); return true;
				case retreat: command=CommandKeys(Bindable.retreat); return true;
				case ability: command=CommandKeys(Bindable.useAbility); return true;
				case changeCamera: command=CommandKeys(Bindable.changeCamera); return true;
				case spell: command=castCommand(item.arg); return true;
				case formation:
					with(Bindable) foreach(bindable;[semicircleFormation,circleFormation,phalanxFormation,wedgeFormation,skirmishFormation,
					                                 lineFormation,flankLeftFormation,flankRightFormation])
						if(cast(char[4])bindable==item.arg){ command=CommandKeys(bindable); return true; } // (same tags)
					return false;
			}
		}
		if(!mouse.status.among(MouseStatus.standard,MouseStatus.icon)||mouse.dragging) return false;
		if(mouse.target.type==TargetType.spell&&mouse.targetSpell){ command=castCommand(mouse.targetSpell.tag); return true; }
		if(mouse.target.type==TargetType.ability){ command=CommandKeys(Bindable.useAbility); return true; }
		return false;
	}
	bool bindHoveredCommand(){
		if(!ctrlPressed()||!shiftPressed()) return false;
		CommandKeys command;
		bool bound=false;
		foreach(keycode,ref count;keyDown){
			if(!count||keycode.among(KEY_LCTRL,KEY_RCTRL,KEY_LSHIFT,KEY_RSHIFT)) continue;
			if(keycode==KEY_CAPSLOCK&&options.hotkeys.capsIsCtrl) continue;
			if(!bound&&!hoveredCommand(command)) return false;
			auto key=ModKeycode(Modifiers.none,cast(int)keycode);
			count=0;
			if(KEY_1<=keycode&&keycode<=KEY_0||controlKeys.any!(action=>options.hotkeys.keysOf(action).canFind(key))){
				if(audio) audio.playSound("kabI"); // (XMNU.WAD snds.IFAC: keys, abrt: Ibak)
				continue;
			}
			options.hotkeys.bind(command.action,command.parameter,key);
			hotkeysChanged=bound=true;
			import std.random:uniform;
			if(audio) audio.playSound(uniform(0,2)?"2lcI":"1lcI"); // (keys, keys: Iclk)
		}
		if(bound) saveUserSettings();
		return bound;
	}
	void saveHotkeys(){
		if(!hotkeysChanged) return;
		import std.file: exists, readText, write, rename, copy;
		import std.conv: text;
		auto filename=options.hotkeyFilename;
		bool newFile=!filename.length;
		if(newFile){ // (a file that is not used yet: hotkeys.txt, or hotkeys2.txt, ...)
			filename="hotkeys.txt";
			for(int i=2;exists(filename);i++) filename=text("hotkeys",i,".txt");
		}
		try{
			if(hotkeysReset&&exists(filename)){ // (a backup of other bindings)
				auto previous=readText(filename);
				auto defaults=defaultHotkeys();
				auto parsed=parseHotkeys(previous);
				if(formatHotkeys(parsed)!=formatHotkeys(defaults)){
					string backup=filename~".backup";
					for(int i=2;exists(backup);i++) backup=text(filename,".backup",i);
					copy(filename,backup);
				}
			}
			auto temporary=filename~".tmp";
			write(temporary,formatHotkeys(options.hotkeys));
			rename(temporary,filename);
			hotkeysChanged=hotkeysReset=false;
			if(newFile){
				options.hotkeyFilename=filename;
				persistSettings(options.settingsFile,["--hotkeys="~filename]);
			}
		}catch(Exception e){
			import std.stdio: stderr;
			stderr.writeln("error: could not save the hotkeys to '",filename,"': ",e.msg);
		}
	}

	void saveUserSettings(){
		if(!options.persistSettings) return;
		saveHotkeys();
		auto lines=changedUserSettingLines(options,savedOptions);
		if(!lines.length) return;
		try{
			persistSettings(options.settingsFile,lines);
			savedOptions=options;
		}catch(Exception e){
			import std.stdio: stderr;
			stderr.writeln("error: could not save the settings to '",options.settingsFile,"': ",e.msg);
		}
	}

	// mission objectives (form mobj, Sacrifice.exe 0x47e344): the shown objectives as "- text" in obj1 to obj6, completed ones disabled
	// (greyed), the elements that are left are hidden
	void openMissionObjectives(){
		rememberMenuFocus();
		forms.length=0;
		auto form=sacFormInstance!DagonBackend("jbom");
		info.missionObjectives[]=null;
		info.missionObjectivesCompleted[]=false;
		int count=0;
		if(state){
			auto current=state.current;
			foreach(i,flags;current.trig.objectiveFlags){
				if(!(flags&1)||i>=current.triggers.objectives.length) continue;
				if(count>=info.missionObjectives.length) break;
				auto objective=current.triggers.objectives[i];
				auto text=objective.text.length?objective.text:renderer.resolveTriggerText(objective.textTag,current.map.mapFolder,"MOBJ.FLDR");
				info.missionObjectives[count]="- "~text;
				info.missionObjectivesCompleted[count]=!!(flags&2);
				count++;
			}
		}
		foreach(ref element;form.elements.data){
			if(element.id[1..4]!="jbo"||element.id[0]<'1'||element.id[0]>'6') continue;
			auto i=element.id[0]-'1';
			element.visible=i<count;
			element.enabled=i<count&&!info.missionObjectivesCompleted[i];
		}
		forms~=.move(form);
		formsReplaced();
	}

	// speech history (form hist, Sacrifice.exe 0x474a00): one entry at a time, opened at the newest one; Prev and Next show the one before
	// and after (disabled at the ends); the entries are those of the triggers (speech, see TriggerHistoryEntry) and the chat messages
	// of players and observers that this player has seen, ordered by their frame; the sample of the shown entry plays after 15 ticks,
	// unless there is speech in the game (as the original: stopped when another entry is shown or the form is closed)
	static struct SpeechHistoryEntry{
		int frame;
		string speaker,text;
		char[4] sample=0;
	}
	SpeechHistoryEntry[] speechHistory;
	int speechHistoryIndex=-1;
	float speechHistorySampleDelay=-1.0f; // (seconds until the sample plays, negative: it does not)
	void makeSpeechHistory(){
		speechHistory.length=0;
		if(!state) return;
		auto current=state.current;
		auto mapFolder=current.map.mapFolder;
		auto frameOffset=current.frame-current.trig.tick; // (the trigger tick advances with the frame)
		static string historySpeaker(){ // (speaker of the entries added by trigger actions: "Introduction")
			import std.string: strip;
			if(auto text="tHPS" in texts) return (*text).strip;
			return "";
		}
		foreach(ref entry;current.trig.speechHistory){
			if(!renderer.triggerSideVisible(entry.side,renderSide)) continue;
			SpeechHistoryEntry historyEntry;
			historyEntry.frame=entry.tick+frameOffset;
			if(entry.spoken) historyEntry.speaker=renderer.triggerSpeakerName(entry.speech,current,info);
			else historyEntry.speaker=historySpeaker();
			if(!entry.intro&&entry.text!="\0\0\0\0") historyEntry.text=renderer.resolveTriggerText(entry.text,mapFolder);
			if(entry.spoken&&entry.speech.quoted&&historyEntry.text.length) historyEntry.text='"'~historyEntry.text~'"';
			historyEntry.sample=entry.sample;
			speechHistory~=historyEntry;
		}
		void addChatMessages(scope ChatMessage!DagonBackend[] messages){
			foreach(ref message;messages){
				if(!message.content.type.among(ChatMessageType.standard,ChatMessageType.observer)) continue;
				if(message.startFrame>current.frame||!message.visibleToSlot(renderSlot,current)) continue;
				speechHistory~=SpeechHistoryEntry(message.startFrame,message.content.title.data.idup,message.content.message.data.idup);
			}
		}
		addChatMessages(current.obj.opaqueObjects.chatMessages.messages.data);
		if(controller) if(auto sidechannel=controller.sidechannel) addChatMessages(sidechannel.chatMessages.messages.data);
		import std.algorithm: sort, SwapStrategy;
		sort!((ref a,ref b)=>a.frame<b.frame,SwapStrategy.stable)(speechHistory);
	}
	void openSpeechHistory(){
		rememberMenuFocus();
		forms.length=0;
		forms~=sacFormInstance!DagonBackend("tsih");
		formsReplaced();
		makeSpeechHistory();
		showSpeechHistoryEntry(cast(int)speechHistory.length-1);
	}
	bool speechHistoryOpen(){ return state&&forms.length==1&&forms[0].sacForm.tag=="tsih"; }
	void showSpeechHistoryEntry(int index){
		if(!speechHistoryOpen()) return;
		if(audio) audio.stopHistorySample();
		speechHistorySampleDelay=-1.0f;
		info.speechHistorySpeaker=info.speechHistoryText=null;
		speechHistoryIndex=-1;
		if(0<=index&&index<speechHistory.length){
			speechHistoryIndex=index;
			info.speechHistorySpeaker=speechHistory[index].speaker;
			info.speechHistoryText=speechHistory[index].text;
			if(speechHistory[index].sample!="\0\0\0\0") speechHistorySampleDelay=15.0f/60.0f;
		}
		auto form=&forms[0];
		foreach(i,ref element;form.elements.data){
			if(element.id=="verp") element.enabled=speechHistoryIndex>0;
			if(element.id=="txen") element.enabled=0<=speechHistoryIndex&&speechHistoryIndex+1<speechHistory.length;
		}
		if(!form.activeElement.enabled){ // (focus on Prev or Next at the end: the other one, otherwise Resume)
			int fallback=-1;
			foreach(i,ref element;form.elements.data){
				if(!element.enabled) continue;
				if(element.id.among("verp","txen")){ fallback=cast(int)i; break; }
				if(element.id=="lcnc"&&fallback==-1) fallback=cast(int)i;
			}
			if(fallback!=-1) form.activeIndex=fallback;
		}
	}
	void updateSpeechHistory(Duration dt){
		if(!speechHistoryOpen()){
			if(speechHistoryIndex!=-1||speechHistorySampleDelay>=0.0f){
				speechHistoryIndex=-1;
				speechHistorySampleDelay=-1.0f;
				if(audio) audio.stopHistorySample();
			}
			return;
		}
		if(speechHistorySampleDelay<0.0f) return;
		speechHistorySampleDelay-=dt.total!"hnsecs"*1e-7f;
		if(speechHistorySampleDelay>=0.0f) return;
		speechHistorySampleDelay=-1.0f;
		if(!audio||audio.speechPlaying()) return; // (no speech over speech, e.g. in a game with several players, where the game goes on)
		if(0<=speechHistoryIndex&&speechHistoryIndex<speechHistory.length)
			audio.playHistorySample(speechHistory[speechHistoryIndex].sample,state.current.map.mapFolder);
	}

	// Internet mode of the original (GameSpy) with a dedicated server: progress of the connection (form GScn), the lobby of the server
	// with chat, games and players (form GSPY instead of titl), over it Create A Game (Ggam) and Game information (Ginf).
	// The session stays open during games
	InternetSession internet=null;
	bool internetFormOpen(){ return mainMenuOpen&&forms.length&&forms[0].sacForm.tag=="YPSG"; }
	string[] internetChat; // (kept during games)
	string[] internetPending; // (whispers and notices that arrive in a lobby or a game)
	void showInternetPending(){
		if(!internetPending.length) return;
		if(internetFormOpen){} // (already shown)
		else if(lobbyFormOpen) foreach(line;internetPending) lobbyChat(line);
		else if(!mainMenuOpen&&controller&&controller.hasStarted){
			foreach(line;internetPending){
				auto message=makeChatMessage!DagonBackend(-1,-1,ChatMessageType.network,internet?internet.server:"",line,controller.currentFrame);
				controller.sidechannel.chatMessages.addChatMessage(move(message)); // (only shown to this player)
			}
		}else return; // (until the game is loaded)
		internetPending=null;
	}
	// "/w PLAYER TEXT" in a lobby or a game, returns false if the player is not connected to a server
	bool internetWhisper(scope const(char)[] line){
		if(!internet||!internet.online) return false;
		internet.say("/w "~line.idup);
		return true;
	}
	// "/report PLAYER REASON" (to the moderators of the server)
	void internetReport(scope const(char)[] line){
		if(internet&&internet.online) internet.say("/report "~line.idup);
		else{ // (it is not shown to the other players)
			internetPending~=translated("This is only possible on a dedicated server.");
			showInternetPending();
		}
	}
	string[] internetPlayerLines; // (what the list of players contains: rooms as "#name", then nicknames)
	string[] internetGameLines; // (numbers of the games)
	string internetGame=null, internetPlayer=null; // (chosen in the lists)
	void connectInternet(){
		if(internet||!mainMenuActions.connectInternet) return;
		try internet=mainMenuActions.connectInternet();
		catch(Exception e){
			showInternetError(e.msg);
			return;
		}
		internetChat=null;
		setInternetProgress(translated("Connecting..."));
		openMainMenuDialog("ncSG");
	}
	void setInternetProgress(string text){
		info.mainMenuJoinText.length=0;
		foreach(char c;text) info.mainMenuJoinText~=c;
	}
	void showInternetError(string text){ // (over the multiplayer dialog, which its button opens again)
		setInternetProgress(text);
		openMainMenuDialog("ncSG");
	}
	void closeInternet(){
		internetCampaign=InternetCampaign.none;
		internetCampaignRequested=false;
		internetCampaignIgnored=0;
		internetGameOver=null;
		if(internet) internet.close();
		internet=null;
		info.lobbyChat.length=0;
	}
	void openInternetForm(){
		rememberMenuFocus();
		forms.length=0;
		auto form=sacFormInstance!DagonBackend("YPSG");
		foreach(ref element;form.elements.data){
			switch(element.id){
				case "oglG": element.visible=false; break; // (logo of GameSpy)
				case "fniP": element.enabled=false; break; // Player info: TODO
				default: break;
			}
		}
		forms~=.move(form);
		formsReplaced();
		foreach(i;4..6) info.keyboardLists[i]=KeyboardList.init;
		showInternetChat();
		updateInternetForm();
	}
	void showInternetChat(){
		info.lobbyChat.length=0;
		info.lobbyChatScroll=0;
		foreach(line;internetChat) lobbyChat(line);
	}
	void returnToInternet(){ // (after a game or lobby)
		if(internet&&internet.online){
			internet.leftGame();
			openInternetForm();
			return;
		}
		auto error=internet&&internet.error.length?internet.error:translated("The connection to the server was lost.");
		closeInternet();
		openMainMenuDialog("ylpm",true);
		showInternetError(error);
	}
	// text that fits the width (a longer one ends with ...)
	static string shortenedFormText(string text,float width,FormFont which=FormFont.standard){
		import sacfont: FormatSettings, getSize;
		auto font=formSacFont!DagonBackend(which);
		import std.utf: strideBack;
		if(font.getSize(text,FormatSettings()).x<=width) return text;
		while(text.length&&font.getSize(text~"...",FormatSettings()).x>width) text=text[0..$-strideBack(text)];
		return text~"...";
	}
	void updateInternetForm(){ // (each frame while it is open)
		static void setLines(ref KeyboardList list,string[] lines,int selection){
			list.lines.length=0;
			foreach(i,line;lines){
				if(i) list.lines~='\n';
				foreach(char c;line) list.lines~=c;
			}
			list.numLines=to!int(lines.length);
			list.selection=selection;
		}
		string[] lines;
		int selection=-1;
		internetGameLines=null;
		foreach(ref game;internet.games){
			if(game.id==internetGame) selection=to!int(lines.length);
			internetGameLines~=game.id;
			lines~=text(shortenedFormText(game.name,Renderer!DagonBackend.keyboardKeysColumn-8.0f),"\t",game.players,"/",game.slots,game.playing?" *":"");
		}
		setLines(info.keyboardLists[4],lines,selection);
		lines=null;
		selection=-1;
		internetPlayerLines=null;
		if(internet.rooms.length>1) foreach(ref room;internet.rooms){ // (rooms can be entered here, or with /join)
			internetPlayerLines~="#"~room.name;
			lines~=text(room.name==internet.room?"> ":"   ",shortenedFormText(room.name,Renderer!DagonBackend.keyboardKeysColumn-24.0f),"\t(",room.players,")");
		}
		foreach(ref player;internet.players){
			if(player.nickname==internetPlayer) selection=to!int(lines.length);
			internetPlayerLines~=player.nickname;
			lines~=player.game.length?text(shortenedFormText(player.nickname,Renderer!DagonBackend.keyboardKeysColumn-8.0f),"\t",shortenedFormText(player.game,56.0f)):player.nickname;
		}
		setLines(info.keyboardLists[5],lines,selection);
		foreach(ref element;forms[0].elements.data){
			void set(string text){ setElementText(element,shortenedFormText(text,188.0f)); }
			switch(element.id){
				case "tats": set(internet.server); break;
				case "dnep": set(internet.room); break;
				case "orre": set(internet.nickname); break;
				case "pshw": element.enabled=internetPlayer.length!=0; break;
				default: break;
			}
		}
	}
	void updateInternet(){ // (each frame, also during a game)
		if(!internet) return;
		bool wasOnline=internet.online;
		internet.step();
		foreach(ref line;internet.chat){
			internetChat~=line.text;
			if(internetFormOpen) lobbyChat(line.text);
			else if(line.personal) internetPending~=line.text;
		}
		showInternetPending();
		if(internetChat.length>200) internetChat=internetChat[$-100..$].dup;
		internet.chat=null;
		if(!mainMenuOpen){
			if(mainMenuActions.reportInternetGame) mainMenuActions.reportInternetGame(internet);
			return;
		}
		if(internet.status==InternetSession.Status.closed){
			if(!internetFormOpen&&!(forms.length&&forms[$-1].sacForm.tag=="ncSG")) return; // (a game is joined, see returnToInternet)
			auto error=internet.error.length?internet.error:translated("The connection to the server was lost.");
			bool wasOpen=internetFormOpen;
			closeInternet();
			if(wasOpen) openMainMenu(mainMenuActions,true);
			showInternetError(error);
			return;
		}
		if(!wasOnline&&internet.online&&!internetFormOpen) openInternetForm();
		if(!internetFormOpen) return;
		updateInternetForm();
		updateInternetGameForm();
		updateInternetCampaign();
		if(internet.ticket.length){
			internetCampaign=InternetCampaign.none;
			internetCampaignRequested=false;
			mainMenuReturnTo="YPSG";
			info.lobbyChat.length=0; // (from now on the chat of the lobby of the game)
			openMainMenuDialog("iojG");
			if(!mainMenuActions.joinInternetGame(internet,internetCreated)) closeMainMenuDialog();
		}
		if(internet.refusedReason.length){
			auto reason=internet.refusedReason;
			internet.refusedReason=null;
			if(reason=="version") openMainMenuDialog("vdab");
			else if(reason=="full") openMainMenuDialog("tcjr");
			else{
				setInternetProgress(internet.refusedText);
				openMainMenuDialog("ncSG");
			}
		}
	}
	// Custom campaigns on a dedicated server (with "Multiplayer lobby" in the Campaign Options, the player creates the game for the first
	// mission): every mission has a lobby, which is a new game on the server with the same name and password. If the player of the
	// campaign loses the connection, another player hosts the game until this player joins it again (see Lobby.returnToCampaign). When
	// the player of the campaign leaves the mission after its end, the game is over (see Network.endGame), and the others wait for the next one in the list of games (or return to the same one, if the host has only
	// dropped them). Meanwhile the form Gjoi is shown, its button aborts this
	enum InternetCampaign{
		none,
		opens, // (this player is the player of the campaign: the next mission needs a game on the server)
		follows, // (the others)
	}
	InternetCampaign internetCampaign;
	bool internetCampaignRequested=false; // (create or join was sent, the answer is a ticket or a refusal)
	int internetCampaignIgnored=0; // (answers that are still on their way after this was aborted)
	MonoTime internetCampaignTime;
	string internetCampaignName=null, internetCampaignPassword=null; // (of the game that this player has created for a campaign or joined)
	string internetCampaignPlayer=null; // (follows: nickname of the player of the campaign)
	ServerGame internetJoined; // (the game that this player has joined last)
	bool internetCreated=false; // (the ticket is for a game that this player creates, not for one in the list)
	// the player of the campaign is back, but another player still hosts the mission, which is over: the game has to end for all players
	// (see Network.endGame), so this one first waits until it is the host again (at most this long)
	enum hostReturnTimeout=10.seconds;
	MonoTime hostReturnTime;
	bool waitsForHostRole(){
		if(!(campaignContinues||campaignRepeats)||!campaignActive||!controller||!controller.network) return false;
		auto network=controller.network;
		if(!network.relayLink||network.isHost||network.hostDropped) return false;
		if(hostReturnTime==MonoTime.init) hostReturnTime=MonoTime.currTime;
		return MonoTime.currTime-hostReturnTime<hostReturnTimeout;
	}
	string internetGameOver=null; // (number of a game that is still in the list, but does not exist anymore)
	void openInternetCampaign(InternetCampaign action)in{
		assert(action!=InternetCampaign.none);
	}do{
		mainMenuReturnTo="YPSG";
		internetCampaign=action;
		internetCampaignRequested=false;
		internetCampaignTime=MonoTime.currTime;
		returnToInternet();
		if(!internetFormOpen) return; // (the connection to the server was lost, see closeInternet)
		openMainMenuDialog("iojG");
		setMainMenuJoinStatus(action==InternetCampaign.opens?MainMenuJoinStatus.joining:MainMenuJoinStatus.nextMission);
	}
	void stopInternetCampaign(){
		if(internetCampaign==InternetCampaign.none) return;
		if(internetCampaignRequested) internetCampaignIgnored++;
		internetCampaign=InternetCampaign.none;
		internetCampaignRequested=false;
	}
	void updateInternetCampaign(){ // (each frame while the Internet form is open)
		if(internetCampaignIgnored){
			if(!internet.ticket.length&&!internet.refusedReason.length) return;
			internet.takeTicket();
			internet.refusedReason=null;
			internetCampaignIgnored--;
			return;
		}
		if(internetCampaignRequested&&internet.refusedReason.length){
			internetCampaignRequested=false;
			if(internetCampaign==InternetCampaign.follows&&internet.refusedReason=="gone"){ // (waits for another one)
				internet.refusedReason=null;
				internetGameOver=internetJoined.id;
			}else internetCampaign=InternetCampaign.none; // (the reason is shown)
			return;
		}
		if(internetCampaignRequested) return;
		final switch(internetCampaign) with(InternetCampaign){
			case none: break;
			case opens: // (not before the previous mission has left the list, as the server does not allow two games with the same name)
				if(internet.games.any!(game=>game.host==internet.nickname)&&MonoTime.currTime-internetCampaignTime<5.seconds) break;
				internet.createGame(internetCampaignName,internetCampaignPassword);
				internetCreated=true;
				internetCampaignRequested=true;
				break;
			case follows:
				foreach(ref game;internet.games){
					if(game.id==internetGameOver||game.commit!=options.commit) continue;
					if(game.id!=internetJoined.id&&(game.name!=internetJoined.name||game.host!=internetCampaignPlayer)) continue;
					internetJoined=game;
					internet.joinGame(game.id,internetCampaignPassword);
					internetCreated=false;
					internetCampaignRequested=true;
					break;
				}
				break;
		}
	}
	string internetEntry(char[4] id,bool clear=false){
		foreach(ref element;forms[$-1].elements.data) if(element.type==.form.ElementType.entrybox&&element.id==id){
			auto result=element.textInput.data.idup;
			if(clear) setElementText(element,"");
			return result;
		}
		return "";
	}
	ServerGame* chosenInternetGame(){
		if(internet) foreach(ref game;internet.games) if(game.id==internetGame) return &game;
		return null;
	}
	void openInternetGameForm(){ // Game information
		auto game=chosenInternetGame();
		if(!game) return;
		openMainMenuDialog("fniG");
		updateInternetGameForm();
		if(game.hasPassword) foreach(i,ref element;forms[$-1].elements.data)
			if(element.type==.form.ElementType.entrybox) forms[$-1].activeIndex=to!int(i);
	}
	void updateInternetGameForm(){ // (each frame while it is open)
		if(forms[$-1].sacForm.tag!="fniG") return;
		auto game=chosenInternetGame();
		if(!game){ // (the game is over)
			closeMainMenuDialog();
			return;
		}
		foreach(ref element;forms[$-1].elements.data){
			switch(element.id){
				case "eman": setElementText(element,shortenedFormText(game.name,184.0f)); break;
				case "_pam": setElementText(element,shortenedFormText(game.map,184.0f)); break;
				case "pytg": setElementText(element,translated(game.playing?"Running":"Lobby")); break;
				case "DAPI": setElementText(element,translated("Host")); break; // (instead of the IP address)
				case "dapi": setElementText(element,game.host); break;
				case "GNIP": setElementText(element,translated("Players")); break; // (instead of the ping)
				case "gnip": setElementText(element,text(game.players,"/",game.slots)); break;
				case "ssap","SSAP": element.enabled=game.hasPassword; break;
				default: break;
			}
		}
		info.internetGamePlayers.length=0;
		foreach(i,nickname;game.nicknames){
			if(i) info.internetGamePlayers~='\n';
			foreach(char c;nickname) info.internetGamePlayers~=c;
		}
	}
	void internetListClicked(int list,int line){
		if(!internet) return;
		if(list==4){
			if(line>=internetGameLines.length) return;
			internetGame=internetGameLines[line];
			openInternetGameForm();
			return;
		}
		if(line>=internetPlayerLines.length) return;
		auto entry=internetPlayerLines[line];
		if(entry.startsWith("#")&&line<internet.rooms.length) internet.enterRoom(entry[1..$]);
		else internetPlayer=entry;
	}
	void internetElementClicked(char[4] form,char[4] id){
		if(form=="ncSG"){ // connecting, or an error: its button closes it
			if(id!="lcnc") return;
			if(internetFormOpen) closeMainMenuDialog();
			else{
				closeInternet();
				openMainMenuDialog("ylpm",true);
			}
			return;
		}
		if(form=="vdab"&&!internetFormOpen){ // (LAN: different version)
			if(id=="tuqh") openMainMenuDialog("magj",true);
			return;
		}
		if(!internet) return;
		switch(form){
			case "YPSG":
				switch(id){
					case "dnes": // Send
						auto line=internetEntry("txtc",true);
						commandHistory.add(line);
						if(line.length) internet.say(line);
						break;
					case "pshw": // Whisper (to the player who is chosen in the list)
						auto line=internetPlayer.length?internetEntry("txtc",true):"";
						if(line.length) internet.whisper(internetPlayer,line);
						break;
					case "magc": // Create A Game
						openMainMenuDialog("magG");
						foreach(ref element;forms[$-1].elements.data)
							if(element.id=="mang"&&element.type==.form.ElementType.entrybox) setElementText(element,internet.nickname~"'s game");
						break;
					case "lcnc": // Logout
						closeInternet();
						openMainMenu(mainMenuActions,true);
						openMainMenuDialog("ylpm",true);
						break;
					default: break;
				}
				break;
			case "magG":
				if(id=="8rcg"){
					internetCampaignName=internetEntry("mang"); // (for the next missions, if this is the lobby of a campaign)
					internetCampaignPassword=internetEntry("ssap");
					closeMainMenuDialog();
					internet.createGame(internetCampaignName,internetCampaignPassword);
					internetCreated=true;
				}else if(id=="cncg") closeMainMenuDialog();
				break;
			case "fniG":
				if(id=="nioj"){
					auto game=chosenInternetGame();
					auto password=internetEntry("ssap");
					closeMainMenuDialog();
					if(!game) break;
					if(game.commit!=options.commit) openMainMenuDialog("vdab");
					else{
						internetJoined=*game;
						internetCampaignName=game.name; // (also if this is the player of the campaign, who is back)
						internetCampaignPassword=password;
						internet.joinGame(game.id,password);
						internetCreated=false;
					}
				}else if(id=="cncg") closeMainMenuDialog();
				break;
			case "vdab","tcjr": if(id=="tuqh") closeMainMenuDialog(); break; // different version, full
			default: break;
		}
	}

	// LAN screen of the original (form jgam): the games that are advertised on the local network (or ZeroTier network), see lan.d
	import lan: LanGames, LanGame;
	LanGames lanGames;
	string lanGame=null, lanGameLine=null; // (chosen: id or address, and the one that was clicked last)
	string[] lanGameLines; // (what the list contains)
	MonoTime lanClickTime;
	bool lanFormOpen(){ return mainMenuOpen&&forms.length==2&&forms[1].sacForm.tag=="magj"; }
	void openLan(){
		lanGame=lanGameLine=null;
		lanGameLines=null;
		info.keyboardLists[6]=KeyboardList.init;
		lanGames.start(options.zerotierNetwork);
	}
	static string lanGameKey(ref LanGame game){ return game.id.length?game.id:game.address; }
	LanGame* chosenLanGame(){
		foreach(ref game;lanGames.games) if(lanGameKey(game)==lanGame) return &game;
		return null;
	}
	void updateLan(){ // (each frame)
		if(!lanFormOpen){
			lanGames.close();
			return;
		}
		lanGames.step();
		auto list=&info.keyboardLists[6];
		list.lines.length=0;
		list.numLines=0;
		list.selection=-1;
		lanGameLines=null;
		void add(string line){
			if(list.numLines++) list.lines~='\n';
			foreach(char c;line) list.lines~=c;
		}
		foreach(sameVersion;only(true,false)) foreach(ref game;lanGames.games){
			if((game.commit==options.commit)!=sameVersion) continue; // (games that can be joined first)
			if(lanGameKey(game)==lanGame) list.selection=list.numLines;
			lanGameLines~=lanGameKey(game);
			auto name=game.host.length?game.host:game.address;
			if(game.map.length) name~=": "~game.map;
			auto players=game.slots?text(game.players,"/",game.slots):game.players?text(game.players):"";
			add(text(shortenedFormText(name,Renderer!DagonBackend.lanPlayersColumn-8.0f),"\t",players,game.playing?" *":""));
		}
		if(!list.numLines) add(lanGames.error.length?translated("Cannot search for games: %s",lanGames.error):translated("Searching for games..."));
		foreach(ref element;forms[1].elements.data) if(element.id=="nioj") element.enabled=chosenLanGame()!is null;
	}
	void lanListClicked(int line){
		if(line>=lanGameLines.length) return;
		auto time=MonoTime.currTime;
		bool doubleClick=lanGameLine==lanGameLines[line]&&time-lanClickTime<500.msecs;
		lanGame=lanGameLine=lanGameLines[line];
		lanClickTime=time;
		if(doubleClick) joinLanGame();
	}
	void joinLanGame(){
		auto game=chosenLanGame();
		if(!game) return;
		if(game.commit!=options.commit){
			openMainMenuDialog("vdab"); // (different version)
			return;
		}
		auto address=joinedAddress=game.address;
		mainMenuReturnTo="magj";
		openMainMenuDialog("iojG");
		lanGames.close(); // (the connection to the game does not need it)
		if(!mainMenuActions.joinGame(address)) openMainMenuDialog("magj",true);
	}

	// scenario screen of the original (form g_1p, Sacrifice.exe 0x4a5427, instead of titl): the scenarios (maps/Scenario) and information
	// about the chosen one; Start (or a double click on the list) starts it right away, Cancel returns to the single player dialog
	bool scenarioFormOpen(){ return mainMenuOpen&&forms.length==1&&forms[0].sacForm.tag=="p1_g"; }
	bool mapListFormOpen(){ return gameSettingsFormOpen||scenarioFormOpen||audioDeviceFormOpen||rosterFormOpen||campaignListFormOpen||saveFormOpen||loadFormOpen||replaysFormOpen; }

	// saved wizards of a campaign (Sacrifice.exe: form rost 0x4a5020, new and edit: form newc 0x4a4a90, delete: form delc 0x4a4fc0,
	// custom campaigns: form ccmp 0x4a5550), or for multiplayer games ("Skirmish") and scenarios ("Scenario"): every game mode of the
	// original starts with this screen (0x49e870)
	enum RosterMode{ campaign, multiplayer, scenario }
	import ntts: God;
	RosterMode rosterMode;
	string rosterCampaign; // file name of the campaign (folder of the saved wizards)
	bool rosterCustomCampaign=false; // (chosen in the list of the custom campaigns, which also has the original one)
	SavedWiz[] rosterWizards; // (same order as info.savedWizards)
	string[string] rosterLastWizards; // (by campaign) file of the wizard that was chosen last
	int rosterShown=-2; // (selection for which the information and the picture were made)
	char[4][] newWizardTypes; // the wizards that can be chosen (form newc)
	int newWizardType=0;
	int editedWizard=-1; // (form newc: a wizard of rosterWizards is edited, -1: new one)
	int lastClickedWizard=-1;
	MonoTime lastClickedWizardTime;
	bool rosterFormOpen(){ return mainMenuOpen&&forms.length==1&&forms[0].sacForm.tag=="tsor"; }
	bool newWizardFormOpen(){ return mainMenuOpen&&forms.length==1&&forms[0].sacForm.tag=="cwen"; }
	bool campaignListFormOpen(){ return mainMenuOpen&&forms.length==2&&forms[1].sacForm.tag=="pmcc"; }
	static void setFormListLines(ref FormList list,scope string[] lines){
		list.lines.length=0;
		foreach(i,line;lines){
			if(i) list.lines~='\n';
			foreach(char c;line) list.lines~=c;
		}
	}
	void openCampaignList(){ // custom campaign
		import campaign: campaignNames, loadCampaignNamed;
		openMainMenuDialog("pmcc");
		auto list=&info.campaigns;
		list.entries=null;
		string[] titles;
		foreach(name;campaignNames()){
			try{
				auto title=loadCampaignNamed(name).title;
				titles~=title.length?title:name;
				list.entries~=name;
			}catch(Exception e) stderr.writeln("error reading the campaign ",name,": ",e.msg);
		}
		setFormListLines(*list,titles);
		list.scroll=0;
		list.selection=list.entries.length?0:-1;
		foreach(i,ref element;forms[$-1].elements.data){
			if(element.id=="pmac") forms[$-1].activeIndex=to!int(i);
			if(element.id=="__ko") element.enabled=list.entries.length!=0;
		}
	}
	// Campaign Options (see campaignoptions.d), over the list of the custom campaigns; every change counts from the next campaign that is started
	void openCampaignOptions(){
		forms~=sacFormInstance!DagonBackend(campaignOptionsFormTag);
		formsReplaced();
		foreach(ref element;forms[$-1].elements.data){
			switch(element.id){
				case "~cwl": element.checked=options.customCampaignWarlords; break;
				case "~clb": element.checked=options.customCampaignLobby||options.customCampaignMultiplayer; break;
				case "~cmp": element.checked=options.customCampaignMultiplayer; break;
				default: break;
			}
		}
	}
	void campaignOptionChanged(char[4] id){
		foreach(ref element;forms[$-1].elements.data){
			if(element.id!=id) continue;
			switch(id){
				case "~cwl": options.customCampaignWarlords=element.checked; break;
				case "~clb": // (no multiplayer lobby without a lobby)
					options.customCampaignLobby=element.checked;
					if(!element.checked) options.customCampaignMultiplayer=false;
					break;
				case "~cmp":
					options.customCampaignMultiplayer=element.checked;
					if(element.checked) options.customCampaignLobby=true;
					break;
				default: break;
			}
		}
		foreach(ref element;forms[$-1].elements.data){
			if(element.id=="~clb") element.checked=options.customCampaignLobby;
			if(element.id=="~cmp") element.checked=options.customCampaignMultiplayer;
		}
	}
	CampaignRules campaignRules(bool custom){
		CampaignRules rules;
		if(!custom) return rules; // (the original campaign as in the original)
		rules.warlords=options.customCampaignWarlords;
		rules.multiplayer=options.customCampaignMultiplayer;
		rules.lobby=options.customCampaignLobby||rules.multiplayer;
		return rules;
	}
	void openRosterForm(string campaign,RosterMode mode,string selected=null){
		import wiz: savedWizards, displayName;
		rosterMode=mode;
		rosterCampaign=campaign;
		rosterWizards=savedWizards(campaign);
		if(!selected.length) selected=rosterLastWizards.get(campaign,null);
		auto list=&info.savedWizards;
		list.entries=null;
		list.scroll=0;
		list.selection=rosterWizards.length?0:-1;
		string[] names;
		foreach(i,ref saved;rosterWizards){
			list.entries~=saved.filename;
			names~=displayName(saved.wiz.name);
			if(saved.filename==selected) list.selection=list.scroll=to!int(i);
		}
		setFormListLines(*list,names);
		rememberMenuFocus();
		forms.length=0;
		auto form=sacFormInstance!DagonBackend("tsor");
		bool any=rosterWizards.length!=0;
		foreach(i,ref element;form.elements.data){
			if(element.id==(any?"rhcs":"rhcn")) form.activeIndex=to!int(i); // (Select Character: the default of the form, the arrow keys still choose in the list)
			if(element.id.among("rhcs","rhce","rhcd")) element.enabled=any;
		}
		forms~=.move(form);
		formsReplaced();
		rosterShown=-2;
		info.wizardPreviewTurn=info.wizardPreviewTilt=0.0f;
	}
	void closeRosterForm(){
		info.wizardPreview=0;
		openMainMenu(mainMenuActions,true);
		if(rosterMode!=RosterMode.multiplayer) openMainMenuDialog("ylp1",true);
	}
	static string wizardTypeName(char[4] tag){
		import nttData: texts;
		import cmp: campaignWizards;
		if(auto name=tag in texts) return *name;
		foreach(ref wizard;campaignWizards) if(wizard.tag==tag) return wizard.name;
		return null;
	}
	static string godName(int god){
		import nttData: texts;
		static immutable char[4][6] godTags=["dnar","srep","oryp","smaj","arts","rahc"];
		static immutable godNames=["Random","Persephone","Pyro","James","Stratos","Charnel"];
		return texts.get(godTags[god],formTexts.get(godTags[god],godNames[god]));
	}
	void updateRosterInfo(){ // (0x4a3f10)
		import nttData: texts;
		import wiz: displayName;
		auto selection=info.savedWizards.selection;
		if(rosterShown==selection) return;
		rosterShown=selection;
		info.savedWizardInfo.length=0;
		info.savedWizardInfoScroll=0;
		info.wizardPreview=0;
		if(!(0<=selection&&selection<rosterWizards.length)) return;
		auto wiz=&rosterWizards[selection].wiz;
		import std.array: replace;
		string lines=null;
		if(rosterMode==RosterMode.campaign) lines=formTexts.get("vlCR",texts.get("vlCR","Level: %d")).replace("%d",to!string(wiz.level));
		foreach(level;1..10){
			auto god=wiz.gods[level];
			if(!god||god>God.max) break;
			lines~=text(lines.length?"\n":"",level,") ",godName(god));
		}
		foreach(char c;lines) info.savedWizardInfo~=c;
		info.wizardPreview=wiz.tag;
		info.wizardPreviewName=displayName(wiz.name);
		info.wizardPreviewTypeName=wizardTypeName(wiz.tag);
	}
	void openNewWizardForm(int edited){
		import campaign: loadCampaignNamed, wizardAvailable, customSpellbooksAvailable;
		bool available(char[4] tag){ return !options.lockCampaignRewards||wizardAvailable(tag); } // (as the registry value of the original, see 0x49fff0)
		import wiz: displayName;
		editedWizard=edited;
		newWizardTypes=null;
		if(rosterMode!=RosterMode.campaign){
			import cmp: campaignWizards;
			foreach(ref wizard;campaignWizards) if(available(wizard.tag)) newWizardTypes~=wizard.tag;
		}else try foreach(tag;loadCampaignNamed(rosterCampaign).wizards) if(available(tag)) newWizardTypes~=tag;
		catch(Exception e) stderr.writeln("error reading the campaign ",rosterCampaign,": ",e.msg);
		string name=edited!=-1?displayName(rosterWizards[edited].wiz.name):newWizardName.length?newWizardName:options.name;
		newWizardType=edited!=-1?to!int(newWizardTypes.countUntil(rosterWizards[edited].wiz.tag)):0;
		if(newWizardType==-1){
			newWizardTypes=rosterWizards[edited].wiz.tag~newWizardTypes;
			newWizardType=0;
		}
		if(!newWizardTypes.length) return;
		import std.random: uniform;
		newWizardGods[]=cast(ubyte)uniform!"[]"(1,cast(int)God.max); // (a random god for all levels)
		if(edited!=-1) foreach(level;1..10){
			auto god=rosterWizards[edited].wiz.gods[level];
			if(1<=god&&god<=God.max) newWizardGods[level]=god;
		}
		forms.length=0;
		auto form=sacFormInstance!DagonBackend("cwen");
		foreach(i,ref element;form.elements.data){
			switch(element.id){
				case "manp":
					form.activeIndex=to!int(i);
					setElementText(element,name);
					break;
				case "+ziw","-ziw": element.visible=element.enabled=newWizardTypes.length>1; break;
				case "bpse": element.visible=element.enabled=rosterMode==RosterMode.multiplayer&&(!options.lockCampaignRewards||customSpellbooksAvailable()); break; // (spells of other gods: only in skirmish games, 0x4a4b0e)
				default: break;
			}
		}
		forms~=.move(form);
		formsReplaced();
		info.wizardPreviewTurn=info.wizardPreviewTilt=0.0f;
		showNewWizardType();
	}
	// spells of a new or edited wizard for multiplayer games: the god for each level (form espb 0x4a4e40, 9 subforms for the levels)
	ubyte[20] newWizardGods; // (as in Wiz.gods)
	void openSpellsForm(){
		forms~=sacFormInstance!DagonBackend("bpse");
		formsReplaced();
		updateSpellsForm();
	}
	private int spellsFormLevel(int elementIndex){ // level of the subform that an element belongs to (0: none)
		int level=0;
		foreach(i,ref element;forms[$-1].elements.data){
			if(element.type!=.form.ElementType.form||!element.id.among("LVEL","lvel")) continue; // (the first level has more spells)
			level++;
			if(i<elementIndex&&elementIndex<=i+element.numChildren) return level;
		}
		return 0;
	}
	private void updateSpellsForm(){
		import nttData: texts;
		import state: levelSpells;
		foreach(i,ref element;forms[$-1].elements.data){
			auto level=spellsFormLevel(to!int(i));
			if(!level) continue;
			switch(element.id){
				case "#lvl": setElementText(element,to!string(level)); break;
				case "_dog": setElementText(element,godName(newWizardGods[level])); break;
				case "0lps","1lps","2lps","3lps":
					auto spells=levelSpells(level,cast(God)newWizardGods[level]);
					auto index=element.id[0]-'0';
					setElementText(element,index<spells.length?texts.get(cast(char[4])spells[index],""):"");
					break;
				default: break;
			}
		}
	}
	void spellsElementClicked(int elementIndex){
		auto id=forms[$-1].elements[elementIndex].id;
		if(id=="_dog"){
			auto level=spellsFormLevel(elementIndex);
			if(!level) return;
			newWizardGods[level]=cast(ubyte)(newWizardGods[level]<God.max?newWizardGods[level]+1:1);
			updateSpellsForm();
		}else if(id=="rhce"){
			forms.length=1;
			formsReplaced();
		}
	}
	string newWizardName=null; // (remembered if the form is canceled)
	void showNewWizardType(){
		info.wizardPreview=newWizardTypes[newWizardType];
		info.wizardPreviewName=null;
		info.wizardPreviewTypeName=wizardTypeName(info.wizardPreview);
	}
	string enteredWizardName(){
		foreach(ref element;forms[0].elements.data) if(element.id=="manp") return element.textInput.data.idup;
		return null;
	}
	bool newWizardNameValid(){
		import wiz: validWizName;
		import cmp: compareNoCase;
		auto name=enteredWizardName();
		if(editedWizard!=-1&&name==displayedName(editedWizard)) return true;
		if(!validWizName(name)) return false;
		foreach(i,ref saved;rosterWizards) if(i!=editedWizard&&!compareNoCase(saved.wiz.name,name)) return false;
		return true;
	}
	private string displayedName(int index){
		import wiz: displayName;
		return displayName(rosterWizards[index].wiz.name);
	}
	void createWizard(){ // (OK in the form newc)
		import std.path: buildPath, dirName;
		import wiz: newWiz, wizFolder, saveWiz, deleteWiz;
		static import ntts;
		if(!newWizardNameValid()) return;
		auto name=enteredWizardName(), tag=newWizardTypes[newWizardType];
		SavedWiz saved;
		try{
			if(editedWizard==-1){
				saved.wiz=newWiz(name,rosterCampaign,tag,*SacObject!DagonBackend.getSAXS!(ntts.Wizard)(tag).wizd);
				if(rosterMode==RosterMode.multiplayer) saved.wiz.gods=newWizardGods; // (0x4a07b0)
				saved.filename=buildPath(wizFolder(rosterCampaign),name~".wiz");
				saveWiz(saved);
			}else{ // (0x4a4d60: the original also resets the stats, spells and gods to those of a new wizard, but not the campaign; here they stay)
				auto old=rosterWizards[editedWizard];
				saved=old;
				saved.wiz.tag=tag;
				if(rosterMode==RosterMode.multiplayer) saved.wiz.gods=newWizardGods;
				if(name!=displayedName(editedWizard)){
					saved.wiz.name=name;
					saved.filename=buildPath(old.filename.dirName,name~".wiz");
				}
				saveWiz(saved);
				import wiz: sameFile;
				if(!sameFile(saved.filename,old.filename)) deleteWiz(old); // (renamed: the new file is complete before the old one is deleted)
			}
		}catch(Exception e) stderr.writeln("error writing ",saved.filename,": ",e.msg);
		newWizardName=null;
		openRosterForm(rosterCampaign,rosterMode,saved.filename);
	}
	void startRosterWizard(){
		auto selection=info.savedWizards.selection;
		if(!(0<=selection&&selection<rosterWizards.length)) return;
		auto saved=rosterWizards[selection];
		rosterLastWizards[rosterCampaign]=saved.filename;
		info.wizardPreview=0;
		if(rosterMode!=RosterMode.campaign){
			bool multiplayer=rosterMode==RosterMode.multiplayer;
			if(mainMenuActions.chooseWizard) mainMenuActions.chooseWizard(saved,multiplayer);
			if(multiplayer){
				openMainMenu(mainMenuActions,true);
				openMainMenuDialog("ylpm");
			}else openScenarioForm();
			return;
		}
		auto actions=mainMenuActions, campaign=rosterCampaign;
		auto rules=campaignRules(rosterCustomCampaign);
		if(rules.multiplayer){ // (the player chooses how to play, as after "Play From Here" in a replay)
			if(!actions.startCampaign(saved,rules)) return; // (e.g. already completed)
			openMainMenu(actions,true);
			openMainMenuDialog("ylpm");
			return;
		}
		mainMenuReturnTo="ltit";
		closeMainMenu();
		if(!actions.startCampaign(saved,rules)){
			openMainMenu(actions,true);
			openRosterForm(campaign,RosterMode.campaign,saved.filename);
		}
	}
	void rosterWizardClicked(int index){ // (as scenarioMapClicked)
		import core.time: msecs;
		auto now=MonoTime.currTime;
		bool doubleClick=index==lastClickedWizard&&now-lastClickedWizardTime<500.msecs;
		lastClickedWizard=doubleClick?-1:index;
		lastClickedWizardTime=now;
		if(!doubleClick) return;
		playFormSound(FormSound.click);
		startRosterWizard();
	}
	bool campaignElementClicked(char[4] form,char[4] id){ // returns whether the form belongs to the campaign screens
		switch(form){
			case "tsor":
				switch(id){
					case "rhcn": openNewWizardForm(-1); break;
					case "rhce": openNewWizardForm(info.savedWizards.selection); break;
					case "rhcs": startRosterWizard(); break;
					case "rhcd":
						if(info.savedWizards.selection!=-1){
							forms~=sacFormInstance!DagonBackend("cled");
							formsReplaced();
						}
						break;
					case "unem","lcnc": closeRosterForm(); break;
					default: break;
				}
				return true;
			case "cwen":
				switch(id){
					case "+ziw": newWizardType=min(newWizardType+1,to!int(newWizardTypes.length)-1); showNewWizardType(); break;
					case "-ziw": newWizardType=max(newWizardType-1,0); showNewWizardType(); break;
					case "_KO_": createWizard(); break;
					case "bpse": openSpellsForm(); break;
					case "lcnc":
						if(editedWizard==-1) newWizardName=enteredWizardName();
						openRosterForm(rosterCampaign,rosterMode);
						break;
					default: break;
				}
				return true;
			case "cled":
				auto selection=info.savedWizards.selection;
				if(id=="__ko"&&0<=selection&&selection<rosterWizards.length){
					import wiz: deleteWiz;
					try deleteWiz(rosterWizards[selection]);
					catch(Exception e) stderr.writeln("error deleting ",rosterWizards[selection].filename,": ",e.msg);
					openRosterForm(rosterCampaign,rosterMode);
				}else if(id.among("__ko","lcnc")){
					forms.length=1;
					formsReplaced();
				}
				return true;
			case "pmcc":
				if(id=="__ko"){
					if(auto name=info.campaigns.selected){
						rosterCustomCampaign=true;
						openRosterForm(name,RosterMode.campaign);
					}
				}else if(id==campaignOptionsFormTag) openCampaignOptions();
				else if(id=="lcnc") openMainMenuDialog("ylp1",true);
				return true;
			case campaignOptionsFormTag:
				if(id==campaignOptionsOkId){
					saveUserSettings();
					forms.length=forms.length-1; // (back to the list)
					formsReplaced();
				}else campaignOptionChanged(id);
				return true;
			default: return false;
		}
	}
	// (each frame while one of the campaign screens is open) returns whether the menu was closed
	bool updateCampaignForms(){
		if(mainMenuOpen&&forms.length&&forms[0].sacForm.tag=="tsor"){
			updateRosterInfo();
			if(rosterFormOpen){
				if(keyDown[KEY_RETURN]&&forms[0].activeElement.id=="tsor"&&rosterWizards.length){
					keyDown[KEY_RETURN]=0;
					playFormSound(FormSound.click);
					startRosterWizard();
					return !mainMenuOpen;
				}
				updateGameSettingsMapScrollbar();
				foreach(ref element;forms[0].elements.data) if(element.id=="fnic"){
					element.knobSteps=max(1,info.savedWizardInfoScrollMax);
					element.knobPosition=info.savedWizardInfoScrollMax?float(info.savedWizardInfoScroll)/info.savedWizardInfoScrollMax:0.0f;
				}
				updateWizardPreviewDrag();
			}
		}else if(newWizardFormOpen){
			foreach(ref element;forms[0].elements.data) if(element.id=="_KO_") element.enabled=newWizardNameValid();
			if(keyDown[KEY_RETURN]&&forms[0].activeElement.id=="manp"){
				keyDown[KEY_RETURN]=0;
				if(newWizardNameValid()){
					playFormSound(FormSound.click);
					createWizard();
				}
			}
			if(newWizardFormOpen) updateWizardPreviewDrag();
		}else if(campaignListFormOpen) updateGameSettingsMapScrollbar();
		return false;
	}
	// the mouse turns the wizard while the button is held: a degree per pixel of the form (0x4a4945)
	bool wizardPreviewDragging=false;
	Vector2f wizardPreviewDragStart;
	void updateWizardPreviewDrag(){
		auto position=lobbyMousePosition(0);
		if(mouseButtonDown[MB_LEFT]&&mouse.target.type==TargetType.formElement&&mouse.target.formIndex==0
		   &&mouse.target.elementIndex<forms[0].elements.length&&forms[0].elements[mouse.target.elementIndex].id=="ziws"){
			wizardPreviewDragging=true;
			wizardPreviewDragStart=position;
		}else if(wizardPreviewDragging){
			import dlib.math.portable: pi;
			auto movement=position-wizardPreviewDragStart;
			wizardPreviewDragStart=position;
			info.wizardPreviewTurn+=movement.x*pi!float/180.0f;
			info.wizardPreviewTilt=min(max(info.wizardPreviewTilt+movement.y*pi!float/180.0f,-0.45f*pi!float),0.45f*pi!float);
			if(mouseButtonUp[MB_LEFT]) wizardPreviewDragging=false;
		}
	}
	// Save Game and Load Game (forms sgam and lgam, Sacrifice.exe 0x4a5ba0 and 0x4a5e70): the list of the saved games, the picture and
	// the description of the chosen one, and its name (Save: an entry box, for a new saved game the picture is the current screen).
	// Questions: overwrite? (sav?), delete? (del?); errors: lerr, nohd; while the game is saved: sprg. Loading has the loading screen.
	// Quick Save and Quick Load (hotkeys): without the lists, always the same name. Network games cannot be saved or loaded, as in the original
	SaveActions saveActions;
	static import savegame;
	string lastSaveName=null; // (suggested when this form is opened again)
	SaveInfo savedGameInfo; // (of the chosen saved game)
	savegame.SaveStatus savedGameStatus;
	int savedGameShown=int.min; // (selection to which the above belong)
	string pendingSave=null; // (file, saved once the form sprg was shown)
	int pendingSaveFrames=0;
	string pendingLoad=null; // (file, loaded as soon as the current game was discarded, see leaveGameNow)
	SaveInfo pendingLoadInfo;
	bool loadingSavedGame=false; // (the current game, until it has started)
	bool saveFormOpen(){ return forms.length&&forms[$-1].sacForm.tag=="mags"; }
	bool loadFormOpen(){ return forms.length&&forms[$-1].sacForm.tag=="magl"; }
	@property bool saveDialogOpen(){ return !mainMenuOpen&&forms.length>1&&!!forms[$-1].sacForm.tag.among("magl","?vas","?led","rrel","dhon","grps"); } // (over another form in the game)
	bool canSaveGame(){ return saveActions.canSave&&saveActions.canSave(); }
	bool canLoadGame(){ return saveActions.load&&(!controller||!controller.network); }

	import dlib.image: SuperImage;
	SuperImage savedGameImage=null;
	bool thumbnailRequested=false;
	ubyte[] screenThumbnail; // (of the game that is saved, without its interface)
	private void showSavedGamePicture(const(ubyte)[] rgb){ // (empty: black)
		enum size=savegame.thumbnailSize;
		if(!savedGameImage){
			import dlib.image;
			savedGameImage=new Image!(PixelFormat.RGBA8)(size,size);
		}
		auto data=savedGameImage.data;
		foreach(i;0..size*size){
			foreach(c;0..3) data[4*i+c]=rgb.length?rgb[3*i+c]:0;
			data[4*i+3]=255;
		}
		if(!info.savedGamePicture) info.savedGamePicture=DagonBackend.makeInterfaceTexture(savedGameImage,false);
		else DagonBackend.updateTexture(info.savedGamePicture,true);
	}
	// (called after the world has been drawn and before the interface is)
	void takeThumbnail(){
		thumbnailRequested=false;
		enum size=savegame.thumbnailSize;
		GLint[4] viewport;
		glGetIntegerv(GL_VIEWPORT,viewport.ptr);
		int left=max(viewport[0],0), bottom=max(viewport[1],0); // (with --scale, the image can be larger than the window)
		int width=min(viewport[0]+viewport[2],cast(int)eventManager.windowWidth)-left, height=min(viewport[1]+viewport[3],cast(int)eventManager.windowHeight)-bottom;
		if(width<size||height<size) return;
		util.Array!ubyte buffer;
		buffer.length=4*size_t(width)*height;
		auto pixels=buffer.data;
		glBindBuffer(GL_PIXEL_PACK_BUFFER,0); // (see startGBufferInformationDownload)
		glPixelStorei(GL_PACK_ALIGNMENT,1);
		glReadPixels(left,bottom,width,height,GL_RGBA,GL_UNSIGNED_BYTE,pixels.ptr);
		screenThumbnail=new ubyte[](3*size*size);
		foreach(y;0..size) foreach(x;0..size){ // (average of the pixels that belong to this one; the first row read is the one at the bottom)
			uint[3] sum;
			uint count=0;
			foreach(sy;y*height/size..(y+1)*height/size) foreach(sx;x*width/size..(x+1)*width/size){
				auto pixel=pixels[4*((height-1-sy)*size_t(width)+sx)..$];
				foreach(c;0..3) sum[c]+=pixel[c];
				count++;
			}
			foreach(c;0..3) screenThumbnail[3*(y*size+x)+c]=cast(ubyte)(sum[c]/count);
		}
		savedGameShown=int.min;
	}

	private void listSavedGames(int selection){
		import std.algorithm: map;
		import std.array: array;
		auto list=&info.savedGames;
		list.entries=savegame.savedGames(!saveFormOpen); // (the ones of the original can only be loaded)
		setFormListLines(*list,list.entries.map!(entry=>savegame.saveTitle(entry)).array);
		list.selection=min(selection,to!int(list.entries.length)-1);
		list.scroll=max(0,list.selection); // (limited by the renderer)
		savedGameShown=int.min;
	}
	void openSaveForm(){
		if(!canSaveGame()) return;
		rememberMenuFocus();
		forms.length=0;
		auto form=sacFormInstance!DagonBackend("mags");
		foreach(i,ref element;form.elements.data){
			if(element.id=="eman"){
				form.activeIndex=to!int(i);
				setElementText(element,lastSaveName);
			}
			if(element.id=="bmht") element.picture="SAVE";
		}
		forms~=.move(form);
		formsReplaced();
		screenThumbnail=null;
		thumbnailRequested=true;
		listSavedGames(-1);
	}
	void openLoadForm(){
		if(!canLoadGame()) return;
		if(mainMenuOpen) openMainMenuDialog("magl");
		else{
			rememberMenuFocus();
			if(!endFormOpen) forms.length=0;
			forms~=sacFormInstance!DagonBackend("magl");
			formsReplaced();
		}
		foreach(i,ref element;forms[$-1].elements.data){
			if(element.id=="tsil") forms[$-1].activeIndex=to!int(i);
			if(element.id=="bmht") element.picture="SAVE";
			if(element.id==replaysFormTag) element.enabled=mainMenuOpen&&mainMenuActions.playReplay;
		}
		listSavedGames(0);
	}
	private void closeSaveDialog(){ // (the last form)
		forms.length=forms.length-1;
		formsReplaced();
		if(!forms.length) disableMenu();
	}
	private void openSaveDialog(char[4] tag){
		forms~=sacFormInstance!DagonBackend(tag);
		formsReplaced();
		enableMenu();
	}
	private void closeSaveForm(){ // (Cancel)
		if(mainMenuOpen) closeMainMenuDialog();
		else if(endFormOpen) closeSaveDialog();
		else{
			closeGameMenu();
			openGameMenu(true);
		}
	}
	private string enteredSaveName(){ // (null: none, or it cannot be used)
		if(saveFormOpen) foreach(ref element;forms[$-1].elements.data) if(element.id=="eman") return savegame.validSaveName(element.textInput.data);
		return null;
	}
	private void showSavedGameInfo(){
		info.savedGameInfo.length=0;
		auto filename=info.savedGames.selected;
		if(!filename.length){
			showSavedGamePicture(saveFormOpen?screenThumbnail:null);
			return;
		}
		savedGameStatus=savegame.readSaveInfo(filename,savedGameInfo);
		showSavedGamePicture(savedGameInfo.thumbnail);
		void line(scope const(char)[] text){
			if(!text.length) return;
			if(info.savedGameInfo.length) info.savedGameInfo~='\n';
			foreach(char c;text) info.savedGameInfo~=c;
		}
		if(savedGameStatus==savegame.SaveStatus.invalid){
			line(formTexts.get("fvni","Invalid File Format."));
			return;
		}
		import std.path: baseName, stripExtension;
		import std.datetime: SysTime;
		import std.format: format;
		import std.array: replace;
		line(savedGameInfo.wizard);
		line(savedGameInfo.mode);
		line(savedGameInfo.map.replace("\\","/").baseName.stripExtension);
		if(savedGameInfo.time){
			auto time=SysTime.fromUnixTime(savedGameInfo.time);
			line(format("%04d-%02d-%02d %02d:%02d",time.year,cast(int)time.month,time.day,time.hour,time.minute));
		}
		if(savedGameStatus==savegame.SaveStatus.otherVersion) line(translated("Saved with another version."));
		else if(!saveFormOpen&&!saveActions.canLoad(savedGameInfo)) line(translated("Can only be loaded from the main menu."));
	}
	private bool selectedGameLoadable(){
		return info.savedGames.selected.length&&savedGameStatus==savegame.SaveStatus.ok&&saveActions.canLoad(savedGameInfo);
	}
	int lastClickedSavedGame=-1;
	MonoTime lastClickedSavedGameTime;
	void savedGameClicked(int index){ // (as scenarioMapClicked; Save: the double click asks whether to overwrite it)
		import core.time: msecs;
		auto now=MonoTime.currTime;
		bool doubleClick=index==lastClickedSavedGame&&now-lastClickedSavedGameTime<500.msecs;
		lastClickedSavedGame=doubleClick?-1:index;
		lastClickedSavedGameTime=now;
		if(!doubleClick) return;
		updateSaveForm();
		playFormSound(FormSound.click);
		if(saveFormOpen) saveEnteredGame();
		else loadSelectedGame();
	}
	private void updateSaveForm(){ // (the form that is open, after changes of the selection or the name)
		auto list=&info.savedGames;
		if(savedGameShown!=list.selection){
			savedGameShown=list.selection;
			showSavedGameInfo();
			if(list.selection!=-1)
				foreach(ref element;forms[$-1].elements.data) if(element.id=="eman") setElementText(element,savegame.saveTitle(list.selected));
		}else if(saveFormOpen&&list.selection!=-1&&enteredSaveName()!=savegame.saveTitle(list.selected)){ // (another name was entered)
			savedGameShown=list.selection=-1;
			showSavedGameInfo();
		}
		auto name=enteredSaveName();
		foreach(ref element;forms[$-1].elements.data){
			switch(element.id){
				case "magd": element.enabled=list.selection!=-1; break;
				case "mags": element.enabled=name.length!=0; break;
				case "magl": element.enabled=selectedGameLoadable(); break;
				case "eman":
					if(!loadFormOpen) break;
					element.enabled=selectedGameLoadable();
					if(list.selection==-1) setElementText(element," ");
					break;
				default: break;
			}
		}
		updateGameSettingsMapScrollbar();
	}
	// (each frame while a form is open) returns whether the forms were closed or changed
	bool updateSaveForms(){
		if(pendingSave.length||pendingLoad.length) return true;
		if(!saveFormOpen&&!loadFormOpen) return false;
		updateSaveForm();
		if(keyDown[KEY_RETURN]&&forms[$-1].activeElement.id.among("tsil","eman")){
			keyDown[KEY_RETURN]=0;
			playFormSound(FormSound.click);
			if(saveFormOpen) saveEnteredGame();
			else loadSelectedGame();
			return true;
		}
		return false;
	}
	void saveElementClicked(char[4] form,char[4] id){
		switch(form){
			case "mags","magl":
				switch(id){
					case "lcnc": closeSaveForm(); break;
					case "magd": if(info.savedGames.selected.length) openSaveDialog("?led"); break;
					case "mags": saveEnteredGame(); break;
					case "magl","eman": if(form=="magl") loadSelectedGame(); break;
					case replaysFormTag: if(mainMenuOpen) openReplaysForm(); break;
					default: break;
				}
				break;
			case "?vas":
				closeSaveDialog();
				if(id=="__ko") if(auto name=enteredSaveName()) startSaving(savegame.saveFilename(name));
				break;
			case "?led":
				closeSaveDialog();
				if(id!="__ko"||!info.savedGames.selected.length) break;
				try savegame.deleteSave(info.savedGames.selected);
				catch(Exception e) stderr.writeln("error deleting ",info.savedGames.selected,": ",e.msg);
				listSavedGames(info.savedGames.selection);
				break;
			default: closeSaveDialog(); break; // (error)
		}
	}
	void saveEnteredGame(){
		import std.file: exists;
		auto name=enteredSaveName();
		if(!name.length) return;
		auto filename=savegame.saveFilename(name);
		if(exists(filename)) openSaveDialog("?vas");
		else startSaving(filename);
	}
	private void startSaving(string filename){ // (while the form is shown)
		pendingSave=filename;
		pendingSaveFrames=0;
		forms~=sacFormInstance!DagonBackend("grps");
		formsReplaced();
	}
	void updateSaveGame(){
		if(!pendingSave.length||pendingSaveFrames++<2||thumbnailRequested) return;
		auto filename=pendingSave;
		pendingSave=null;
		if(!canSaveGame()){ // (the game has ended meanwhile)
			if(!endFormOpen) closeGameMenu();
			return;
		}
		if(saveActions.save(filename,screenThumbnail)){
			if(forms[0].sacForm.tag=="mags") lastSaveName=savegame.saveTitle(filename);
			closeGameMenu(); // (back to the game, as in the original)
		}else{
			closeSaveDialog();
			openSaveDialog("dhon");
		}
	}
	void loadSelectedGame(){
		updateSaveForm();
		if(selectedGameLoadable()) startLoading(info.savedGames.selected,savedGameInfo);
		else if(info.savedGames.selected.length) openSaveDialog("rrel");
	}
	private void startLoading(string filename,ref SaveInfo loadInfo){
		pendingLoad=filename;
		pendingLoadInfo=loadInfo;
		if(mainMenuOpen) closeMainMenu();
		leaveGame(); // (see leaveGameNow)
	}
	private void loadGameNow(){
		auto filename=pendingLoad, loadInfo=pendingLoadInfo;
		pendingLoad=null;
		pendingLoadInfo=SaveInfo.init;
		saveActions.discardGame();
		resetGame();
		if(audio){
			audio.stopTheme();
			audio.switchTheme(Theme.none);
		}
		mainMenuReturnTo="ltit";
		loadingSavedGame=true;
		if(saveActions.load(filename,loadInfo)) return;
		if(!mainMenuActions.leaveGame){
			DagonBackend.app.exit();
			return;
		}
		openMainMenu(mainMenuActions,true);
		openMainMenuDialog("rrel");
	}
	void quickSave(){
		if(forms.length||mouse.menuMode||pendingSave.length||!canSaveGame()) return;
		screenThumbnail=null;
		thumbnailRequested=true;
		startSaving(savegame.saveFilename(savegame.quickSaveName));
	}
	void quickLoad(){
		if(forms.length||mouse.menuMode||pendingSave.length||pendingLoad.length||!canLoadGame()) return;
		auto filename=savegame.quickSaveFilename();
		if(!filename.length) return;
		SaveInfo loadInfo;
		auto status=savegame.readSaveInfo(filename,loadInfo);
		if(status==savegame.SaveStatus.ok&&saveActions.canLoad(loadInfo)) startLoading(filename,loadInfo);
		else openSaveDialog("rrel");
	}
	string scenarioMapInfoFilename="\0"; // (the information shown is about this map)
	int scenarioLastClickedMap=-1;
	MonoTime scenarioLastClickTime;
	string scenarioChosenMap=null; // (chosen again when going back to the scenario screen)
	void openScenarioForm(bool back=false){
		rememberMenuFocus();
		forms.length=0;
		auto form=sacFormInstance!DagonBackend("p1_g");
		auto list=&info.scenarios;
		setFormListMaps(*list,scenarioMaps());
		list.scroll=0;
		list.selection=list.entries.length?0:-1;
		if(back){
			foreach(i,path;list.entries){
				if(path!=scenarioChosenMap) continue;
				list.selection=to!int(i);
				list.scroll=to!int(i); // (limited by the renderer)
			}
		}
		foreach(i,ref element;form.elements.data){
			if(element.id=="spam") form.activeIndex=to!int(i); // (the arrow keys choose a scenario right away, return starts it)
			if(element.id=="__ko") element.enabled=list.entries.length!=0;
		}
		if(back) restoreMenuFocus(form);
		forms~=.move(form);
		formsReplaced();
		scenarioMapInfoFilename="\0";
		scenarioLastClickedMap=-1;
		if(!list.entries.length) stderr.writeln("warning: no scenarios found (maps/Scenario/*.scp)");
	}
	void closeScenarioForm(){
		info.scenarioMapInfo.length=0;
		openMainMenu(mainMenuActions,true);
		openMainMenuDialog("ylp1",true);
	}
	void startChosenScenario(){
		auto path=info.scenarios.selected;
		if(!mainMenuActions.startScenario||!path.length) return;
		mainMenuReturnTo="p1_g";
		scenarioChosenMap=path;
		auto actions=mainMenuActions;
		info.scenarioMapInfo.length=0;
		closeMainMenu();
		if(!actions.startScenario(path)){
			openMainMenu(actions,true);
			openScenarioForm(true);
		}
	}
	// (each frame while the scenario screen is open) returns whether the chosen scenario was started (return key on the list)
	bool updateScenarioForm(){
		if(!scenarioFormOpen) return false;
		if(keyDown[KEY_RETURN]&&forms[0].activeElement.id=="spam"){
			keyDown[KEY_RETURN]=0;
			playFormSound(FormSound.back); // (as Start, 0x4a5427)
			startChosenScenario();
			if(!scenarioFormOpen) return true;
		}
		updateGameSettingsMapScrollbar();
		auto map=info.scenarios.selected;
		if(map==scenarioMapInfoFilename) return false;
		scenarioMapInfoFilename=map;
		info.scenarioMapInfo.length=0;
		if(!map.length) return false;
		import std.path: baseName, stripExtension;
		void line(scope const(char)[] text){
			if(info.scenarioMapInfo.length) info.scenarioMapInfo~='\n';
			foreach(char c;text) info.scenarioMapInfo~=c;
		}
		line(map.baseName.stripExtension);
		auto mapInfo=readMapInfo(map);
		if(!mapInfo.valid){
			line(formTexts.get("xpam","Invalid map"));
			return false;
		}
		// (single player scenarios: the author and the description of the map, not the number of players and the tileset)
		if(mapInfo.author.length) line(mapInfo.author);
		if(mapInfo.description.length){
			line("");
			line(mapInfo.description);
		}
		return false;
	}
	// mouse button pressed on a scenario of the list (after it was chosen): a double click starts it
	void scenarioMapClicked(int map){
		import core.time: msecs;
		auto now=MonoTime.currTime;
		bool doubleClick=map==scenarioLastClickedMap&&now-scenarioLastClickTime<500.msecs;
		scenarioLastClickedMap=map;
		scenarioLastClickTime=now;
		if(doubleClick){
			scenarioLastClickedMap=-1;
			playFormSound(FormSound.back); // (as Start, 0x4a5427)
			startChosenScenario();
		}
	}

	// recorded games (see replaylist.d): opened with a button of Load Game, in the main menu
	bool recordGames(){ return options.recordGames; }
	bool replaysFormOpen(){ return mainMenuOpen&&forms.length==3&&forms[2].sacForm.tag==replaysFormTag; }
	ReplayFile[] replayFiles; // (same order as info.replays)
	int replayShown=-2; // (selection for which the information was read)
	bool replayPlayable=false; // (the chosen one)
	string lastReplay=null;
	int lastClickedReplay=-1;
	MonoTime lastClickedReplayTime;
	void openReplaysForm(bool back=false){ // (over Load Game; back: after a replay, it is chosen again)
		replayStarting=false;
		forms~=sacFormInstance!DagonBackend(replaysFormTag);
		formsReplaced();
		foreach(i,ref element;forms[$-1].elements.data){
			if(element.id=="tsil") forms[$-1].activeIndex=to!int(i); // (the arrow keys choose a replay right away, return plays it)
			if(element.id=="pam_") element.picture="PRVR";
			if(element.id==recordGamesId) element.checked=options.recordGames;
		}
		info.replays=typeof(info.replays).init;
		listReplays(0);
		Vector2f position,size;
		if(back&&Renderer!DagonBackend.gameSettingsMapBox(forms[$-1].sacForm,position,size)) foreach(i,path;info.replays.entries){
			if(path!=lastReplay) continue;
			info.replays.selection=to!int(i);
			info.replays.scroll=to!int(i)-Renderer!DagonBackend.lobbyConfigurationRows(size)/2; // (limited by the renderer)
		}
		lastClickedReplay=-1;
		updateReplaysForm();
	}
	void listReplays(int selection){
		replayFiles=findReplays(options);
		auto list=&info.replays;
		list.entries=null;
		string[] names;
		foreach(ref file;replayFiles){
			list.entries~=file.path;
			names~=file.name;
		}
		setFormListLines(*list,names);
		list.selection=min(selection,to!int(replayFiles.length)-1);
		replayShown=-2;
	}
	string recordingError; // (shown next to the list)
	void recordGamesChanged(){ // (counts from the next game)
		recordingError=null;
		foreach(ref element;forms[2].elements.data) if(element.id==recordGamesId){
			if(element.checked&&!createRecordingFolder(options.recordingFolder)){
				element.checked=false;
				recordingError=translated("The folder %s cannot be created.",recordingFolderPath(options.recordingFolder));
			}
			options.recordGames=element.checked;
		}
		replayShown=-2; // (the text can change)
		saveUserSettings();
	}
	void closeReplaysForm(){
		recordingError=null;
		replayFiles=null;
		info.replayMapFilename=null;
		forms.length=2; // (back to Load Game)
		formsReplaced();
	}
	void showReplayInfo(){
		auto selection=info.replays.selection;
		if(replayShown==selection) return;
		replayShown=selection;
		info.replayInfo.length=0;
		info.replayInfoScroll=0;
		info.replayMapFilename=null;
		replayPlayable=false;
		void line(scope const(char)[] text){
			if(info.replayInfo.length) info.replayInfo~='\n';
			foreach(char c;text) info.replayInfo~=c;
		}
		if(recordingError.length) line(recordingError);
		bool chosen=0<=selection&&selection<replayFiles.length;
		if(chosen){
			import std.path: baseName, stripExtension;
			import std.array: replace;
			import std.format: format;
			auto file=&replayFiles[selection];
			auto replay=readReplayInfo!DagonBackend(file.path);
			replayPlayable=!replay.error.length;
			info.replayMapFilename=replay.mapFile;
			if(replay.mapName.length) line(replay.mapName.replace("\\","/").baseName.stripExtension);
			if(replay.error.length) line(replay.error);
			auto time=file.modified.toLocalTime;
			line(format!"%04d-%02d-%02d %02d:%02d"(time.year,cast(int)time.month,time.day,time.hour,time.minute));
			if(replay.hasDetails){
				auto seconds=replay.numFrames/updateFPS;
				line(translated("Duration: %s",format!"%d:%02d"(seconds/60,seconds%60)));
				foreach(player;replay.players) line(player);
			}
			if(replay.hasDetails&&replay.commit!=options.commit)
				line(translated("Recorded with another version of the game (%s), it may not play correctly.",shortCommit(replay.commit)));
		}else if(!recordingError.length) line(translated(options.recordGames?"No replays found.":"No replays found. Turn on Record games to save a replay of every game you play."));
		foreach(ref element;forms[2].elements.data){
			if(element.id==replayPlayId) element.enabled=replayPlayable;
			if(element.id==replayDeleteId) element.enabled=chosen;
		}
	}
	// (each frame while the list of the replays is open) returns whether the chosen replay was started (return key on the list)
	bool updateReplaysForm(){
		if(!replaysFormOpen) return false;
		showReplayInfo();
		if(keyDown[KEY_RETURN]&&forms[2].activeElement.id=="tsil"){
			keyDown[KEY_RETURN]=0;
			if(replayPlayable){
				playFormSound(FormSound.click);
				playChosenReplay();
				return true;
			}
		}
		updateGameSettingsMapScrollbar();
		foreach(ref element;forms[2].elements.data) if(element.id=="csed"){
			element.knobSteps=max(1,info.replayInfoScrollMax);
			element.knobPosition=info.replayInfoScrollMax?float(info.replayInfoScroll)/info.replayInfoScrollMax:0.0f;
		}
		return false;
	}
	void replayClicked(int index){ // (as scenarioMapClicked)
		import core.time: msecs;
		auto now=MonoTime.currTime;
		bool doubleClick=index==lastClickedReplay&&now-lastClickedReplayTime<500.msecs;
		lastClickedReplay=doubleClick?-1:index;
		lastClickedReplayTime=now;
		if(!doubleClick) return;
		showReplayInfo();
		if(!replayPlayable) return;
		playFormSound(FormSound.click);
		playChosenReplay();
	}
	void playChosenReplay(){
		auto path=info.replays.selected;
		if(!mainMenuActions.playReplay||!path.length||!replayPlayable) return;
		lastReplay=path;
		replayStarting=true;
		mainMenuReturnTo=replaysFormTag;
		auto actions=mainMenuActions;
		closeMainMenu();
		if(!actions.playReplay(path)){
			openMainMenu(actions,true);
			openMainMenuReturnScreen();
		}
	}
	bool replayStarting=false; // (from the menu: starts with the view of the first player, as with the key 1, and not somewhere on the map)
	void watchFirstPlayer(){
		replayStarting=false;
		int slot=state.canonicalSlotOrder(0);
		int wizard=0<=slot&&slot<state.slots.length?state.slots[slot].wizard:0;
		if(!wizard||!state.current.isValidTarget(wizard,TargetType.creature)) return;
		renderSide=state.slots[slot].controlledSide;
		focusCamera(wizard);
	}
	bool replayElementClicked(char[4] form,char[4] id){ // returns whether the form belongs to the replays
		switch(form){
			case replaysFormTag:
				if(id==replayPlayId) playChosenReplay();
				else if(id==replayDeleteId){
					if(!info.replays.selected.length) return true;
					forms~=sacFormInstance!DagonBackend(replayDeleteFormTag);
					formsReplaced();
				}else if(id==recordGamesId) recordGamesChanged();
				else if(id=="lcnc") closeReplaysForm();
				return true;
			case replayDeleteFormTag:
				if(!id.among("__ko","lcnc")) return true;
				forms.length=forms.length-1; // (back to the list)
				formsReplaced();
				if(id!="__ko") return true;
				auto path=info.replays.selected;
				import std.file: remove;
				try if(path.length) remove(path);
				catch(Exception e) stderr.writeln("error deleting ",path,": ",e.msg);
				listReplays(info.replays.selection);
				return true;
			default: return false;
		}
	}

	// mouse buttons over the menus in a frame in which the mouse moved: the form element under the mouse is found when the forms
	// are drawn, which has not happened at the new position yet, so the buttons are handled one frame later (otherwise a quick
	// move and click, e.g. at a low frame rate, hits the element under the previous position and the click is lost)
	int[255] deferredMouseButtonDown, deferredMouseButtonUp;
	bool mouseButtonsDeferred=false;
	void deferClicksOnMovedMouse(){
		if(mouseButtonsDeferred){
			mouseButtonDown[]+=deferredMouseButtonDown[];
			mouseButtonUp[]+=deferredMouseButtonUp[];
			deferredMouseButtonDown[]=0;
			deferredMouseButtonUp[]=0;
			mouseButtonsDeferred=false; // (at most one frame)
			return;
		}
		if(!mouse.menuMode||!forms.length||renderer.formTargetMouse==Vector2f(mouse.x,mouse.y)) return;
		if(!mouseButtonDown[].any!(x=>x!=0)&&!mouseButtonUp[].any!(x=>x!=0)) return;
		deferredMouseButtonDown[]=mouseButtonDown[];
		deferredMouseButtonUp[]=mouseButtonUp[];
		mouseButtonDown[]=0;
		mouseButtonUp[]=0;
		mouseButtonsDeferred=true;
	}
	void control(Duration dt){
		updateMouseCapturedForScale();
		foreach(_;0..keyDown[KEY_F8]) info.fpsVisible=!info.fpsVisible;
		foreach(mod;activeMods) mod.control(this,dt);
		if(loadingScreenControl()){
			keyDown[]=0;
			keyUp[]=0;
			mouseButtonDown[]=0;
			mouseButtonUp[]=0;
			return;
		}
		updateCommandHistory();
		deferClicksOnMovedMouse();
		surrenderHotkeyPressed=!keyboardCaptureOpen&&surrenderHotkeyControl(); // (before the game menu, also while it is open)
		bool captured=triggerControl(dt);
		if(captured){
			// Modal trigger input and local history must not click through into game controls.
		}else if(mouse.menuMode){
			menuControl(dt);
		}else if(!triggerCameraInputCaptured()){
			if(keyDown[KEY_ESCAPE]&&!surrenderHotkeyPressed&&openGameMenu()) keyDown[KEY_ESCAPE]=0;
			else gameControl(dt);
		}
		keyDown[]=0;
		keyUp[]=0;
		mouseButtonDown[]=0;
		mouseButtonUp[]=0;
	}

	static struct ChatOptions{
		bool[4] checked=true;
	}
	ChatOptions chatOptions;
	void updateForm(int formIndex,int elementIndex){
		if(formIndex>=forms.length) return;
		switch(forms[formIndex].sacForm.tag){
			case "thci": // non-observer ingame chat
				if(2<=elementIndex&&elementIndex<=5){
					chatOptions.checked[elementIndex-2]=forms[formIndex].elements[elementIndex].checked;
					if(elementIndex==5) foreach(i;0..3) chatOptions.checked[i]=forms[formIndex].elements[2+i].checked=chatOptions.checked[$-1];
					else forms[formIndex].elements[5].checked=chatOptions.checked[$-1]=all(chatOptions.checked[0..$-1]);
				}
				break;
			case "ybol": // lobby
				if(elementIndex<forms[formIndex].elements.length){
					auto id=forms[formIndex].elements[elementIndex].id;
					if(formIndex+1<forms.length) break; // (another form is open, e.g. the game settings)
					if(id=="trts") lobbyAction(LobbyAction(LobbyActionType.start));
					else if(id=="tesg") openGameSettingsForm();
					else if(id=="lcnc") leaveGame(); // (cancel: back to the main menu, or quit)
					else lobbyElementClicked(elementIndex);
				}
				break;
			case "magc": // game settings
				if(elementIndex<forms[formIndex].elements.length) gameSettingsFormChanged(formIndex,elementIndex);
				break;
			case "TOOB": // boot a player?
				if(elementIndex<forms[formIndex].elements.length){
					auto id=forms[formIndex].elements[elementIndex].id;
					if(id=="TOOB") lobbyAction(LobbyAction(LobbyActionType.boot,lobbyBootSlot));
					if(id=="TOOB"||id=="TNOD") closeLobbyBootForm();
				}
				break;
			case "ltit","ylp1","magq","ylpm","ipct","magj","iojG","p1_g","ncSG","YPSG","magG","fniG","vdab","tcjr","tsor","cwen","bpse","cled","pmcc",campaignOptionsFormTag,replaysFormTag,replayDeleteFormTag: // main menu
				if(elementIndex<forms[formIndex].elements.length&&forms[formIndex].elements[elementIndex].id=="fnic"){ // (saved wizard: scrollbar)
					import std.math: round;
					info.savedWizardInfoScroll=cast(int)round(forms[formIndex].elements[elementIndex].knobPosition*info.savedWizardInfoScrollMax);
				}else if(elementIndex<forms[formIndex].elements.length&&forms[formIndex].elements[elementIndex].id=="csed"){ // (replay: scrollbar)
					import std.math: round;
					if(replaysFormOpen) info.replayInfoScroll=cast(int)round(forms[formIndex].elements[elementIndex].knobPosition*info.replayInfoScrollMax);
				}else if(elementIndex<forms[formIndex].elements.length&&Renderer!DagonBackend.isListElement(forms[formIndex].elements[elementIndex].id)){ // (lists: scrollbar)
					scrollFormList(forms[formIndex].elements[elementIndex].knobPosition);
				}else if(elementIndex<forms[formIndex].elements.length&&keyboardElementScrolled(formIndex,elementIndex)){ // (Internet: lists)
				}else if(forms[formIndex].sacForm.tag=="bpse"){ // (nine elements with the same id)
					if(elementIndex<forms[formIndex].elements.length) spellsElementClicked(elementIndex);
				}else if(elementIndex<forms[formIndex].elements.length)
					mainMenuElementClicked(forms[formIndex].sacForm.tag,forms[formIndex].elements[elementIndex].id);
				break;
			case "mags","magl","?vas","?led","rrel","dhon": // save game, load game and their dialogs
				if(elementIndex>=forms[formIndex].elements.length) break;
				if(Renderer!DagonBackend.isListElement(forms[formIndex].elements[elementIndex].id)) scrollFormList(forms[formIndex].elements[elementIndex].knobPosition);
				else saveElementClicked(forms[formIndex].sacForm.tag,forms[formIndex].elements[elementIndex].id);
				break;
			case "stpo","tlfd","fvrp","evrp",resolutionFormTag: // Options in the main menu, defaults?, choose the OpenAL device, it could not be used, resolutions
				if(elementIndex<forms[formIndex].elements.length) optionsScreenChanged(forms[formIndex].sacForm.tag,formIndex,elementIndex);
				break;
			case "tuqh","toob","pord": // host has quit, booted by the host, dropped from the game
				if(elementIndex<forms[formIndex].elements.length&&forms[formIndex].elements[elementIndex].id=="tuqh")
					leaveGame(); // (back to the main menu, or quit)
				break;
			case "tcbk","dnbn","?rbk": // keyboard: press a key, choose a command, reset to default?
				if(elementIndex<forms[formIndex].elements.length) keyboardDialogChanged(formIndex,elementIndex);
				break;
			case "pogi","oggi","poki",gameEngineOptionsFormTag: // options in the game, graphics, keyboard, Engine Options
				if(elementIndex<forms[formIndex].elements.length) gameOptionsChanged(formIndex,elementIndex);
				break;
			case "unmg","rrus","jbom","tsih": // game menu, surrender?, mission objectives, speech history
				if(elementIndex<forms[formIndex].elements.length)
					gameMenuElementClicked(forms[formIndex].sacForm.tag,forms[formIndex].elements[elementIndex].id);
				break;
			case "cniw","rniw","esol","nsol": // victory/defeat
				if(elementIndex<forms[formIndex].elements.length)
					endFormElementClicked(forms[formIndex].elements[elementIndex].id);
				break;
			case "mmus": // summary of the game
				if(elementIndex<forms[formIndex].elements.length)
					summaryElementClicked(forms[formIndex].elements[elementIndex].id);
				break;
			case "sohc": // trigger choice dialog
				if(elementIndex<forms[formIndex].elements.length){
					auto id=forms[formIndex].elements[elementIndex].id;
					if(id=="1ohc"||id=="2ohc"){
						if(auto ask=currentTriggerAsk())
							submitTriggerResponse(renderSide,ask.runId,id=="1ohc"?1:2);
						closeTriggerAskForm();
					}
				}
				break;
			default: break;
		}
	}

	void menuControl(Duration dt){
		enforce(forms.length);
		updateLobbyScrollDrag();
		updateSliderDrag();
		gameSettingsMapsControl(dt);
		if(updateScenarioForm()) return; // (scenario started, the menu is closed)
		if(updateCampaignForms()) return; // (as well)
		if(updateSaveForms()) return; // (a game is loaded or saved)
		if(updateReplaysForm()) return; // (as well)
		if(audioDeviceFormOpen){
			updateGameSettingsMapScrollbar();
			if(keyDown[KEY_RETURN]&&Renderer!DagonBackend.isListElement(forms[$-1].activeElement.id)){ // (as OK)
				keyDown[KEY_RETURN]=0;
				playFormSound(FormSound.click);
				chooseAudioDevice();
				return;
			}
		}
		if(keyboardCaptureControl()) return;
		updateKeyboardScrollbars();
		auto formIndex=dialogOpen?to!int(forms.length)-1:0; // (main menu: the dialog over titl, if any)
		ref form(){ return forms[formIndex]; }
		ref activeElement(){ return form.activeElement; }
		mouse.target=renderer.formTarget; // (found by the last drawing of the forms; the cursor update may be a frame older, see deferClicksOnMovedMouse)
		if(!formTargetValid()) mouse.target=Target.init;
		auto anyUp=mouseButtonUp[MB_LEFT]+mouseButtonUp[MB_MIDDLE]+mouseButtonUp[MB_RIGHT];
		bool skipRelease=lobbyPressHandled&&anyUp!=0; // (the release of a press that was already handled)
		if(anyUp!=0) lobbyPressHandled=false;
		if(mouse.target.type==TargetType.formElement&&(!dialogOpen||mouse.target.formIndex==forms.length-1)){
			formIndex=mouse.target.formIndex;
			auto elementIndex=mouse.target.elementIndex;
			ref element(){ return form.elements[elementIndex]; }
			auto mbDown=mouseButtonDown[MB_LEFT]+mouseButtonDown[MB_MIDDLE]+mouseButtonDown[MB_RIGHT];
			auto mbUp=mouseButtonUp[MB_LEFT]+mouseButtonUp[MB_MIDDLE]+mouseButtonUp[MB_RIGHT];
			bool scrollbarPressed=false;
			if(mbDown!=0){
				finishCommandSearch(form);
				form.activeIndex=mouse.target.elementIndex;
				resetTextCursor();
				if(chatScreenOpen(formIndex)&&isLobbyScrolled(element.id)&&mouseButtonDown[MB_LEFT])
					scrollbarPressed=lobbyScrollbarPressed(element.id);
				if(element.type==.form.ElementType.slider&&element.enabled&&mouseButtonDown[MB_LEFT])
					pressSlider(formIndex,elementIndex);
				if(mapListFormOpen&&formIndex+1==forms.length&&element.type==.form.ElementType.textbox&&Renderer!DagonBackend.isListElement(element.id)&&mouseButtonDown[MB_LEFT])
					gameSettingsMapsPressed(formIndex,elementIndex);
				if(formIndex>=forms.length) return; // (double click on a scenario: started, the menu is closed)
				if(mouseButtonDown[MB_LEFT]&&keyboardListPressed(formIndex,elementIndex)) skipRelease=true;
				if(form.sacForm.tag=="ybol"&&element.type==.form.ElementType.picture&&isLobbyPressPicture(element.id)){
					if(lobbyElementClicked(elementIndex)) playMenuActionSound();
					lobbyPressHandled=anyUp==0;
					skipRelease=true;
				}
				if(formIndex>=forms.length) return;
			}
			if(chatScreenOpen(formIndex)&&isLobbyScrolled(element.id))
				scrollLobbyText(element.id,lobbyWheelRows*eventManager.mouseWheelY);
			if(mapListFormOpen&&formIndex+1==forms.length&&element.type==.form.ElementType.textbox&&Renderer!DagonBackend.isListElement(element.id))
				openFormList.scroll-=lobbyWheelRows*eventManager.mouseWheelY;
			if(replaysFormOpen&&formIndex==2&&element.id=="csed") info.replayInfoScroll-=lobbyWheelRows*eventManager.mouseWheelY;
			if(auto list=keyboardList(formIndex,element.id))
				list.scroll=min(max(list.scroll-lobbyWheelRows*eventManager.mouseWheelY,0),list.scrollMax);
			if(mbUp!=0&&!scrollbarPressed&&!skipRelease){
				if(elementIndex==form.activeIndex){
					if(element.activate()){
						playFormElementSound(formIndex,form.activeIndex);
						updateForm(formIndex,form.activeIndex);
						if(formIndex>=forms.length) return;
					}else if(element.type.among(.form.ElementType.picture,.form.ElementType.textbox)&&form.sacForm.tag=="ybol"){
						if(lobbyElementClicked(elementIndex)) playMenuActionSound(); // (slot icons, game configuration)
					}
				}
			}
		}else if(forms.length!=1&&!dialogOpen) return; // TODO?
		import hotkeys_;
		Modifiers modifiers;
		if(ctrlPressed()) modifiers|=Modifiers.ctrl;
		if(shiftPressed()) modifiers|=Modifiers.shift;
		if(modifiers&Modifiers.ctrl){
			foreach(_;0..keyDown[KEY_V]){
				if(SDL_HasClipboardText()){
					auto str=SDL_GetClipboardText();
					scope(exit) SDL_free(str);
					import std.uni: normalize, NFKC;
					import core.stdc.string: strlen;
					auto view=normalize!NFKC(str[0..strlen(str)]); // TODO: would be better without GC leak
					form.focusType(.form.ElementType.entrybox);
					if(activeElement.type==.form.ElementType.entrybox)
						foreach(dchar d;view) enterFormText(form,d);
				}
			}
		}
		if(formIndex+1==forms.length) commandHistoryControl(form); // (otherwise the keys are for the form over it, e.g. the map list)
		foreach(_;0..keyDown[KEY_TAB]){ form.tabActive(); resetTextCursor(); }
		foreach(_;0..keyDown[KEY_SPACE]){
			if(activeElement.activate()){
				playFormElementSound(formIndex,form.activeIndex);
				updateForm(formIndex,form.activeIndex);
				if(formIndex>=forms.length) return;
			}
		}
		if(keyDown[KEY_RETURN]&&lobbyFormOpen&&form.sacForm.tag=="ybol"){ // lobby chat
			foreach(ref element;form.elements.data){
				if(element.type!=.form.ElementType.entrybox||element.id!="txtc") continue;
				if(element.textInput.length){
					commandHistory.add(element.textInput.data);
					if(lobbyAction(LobbyAction(LobbyActionType.chat,-1,util.Array!char(element.textInput.data))))
						playMenuActionSound(); // (as the original: click sound when a message is sent)
					element.textInput.length=0;
					element.textStart=element.textEnd=element.textCursor=0;
					resetTextCursor();
				}
			}
			keyDown[KEY_RETURN]=0;
		}
		foreach(_;0..keyDown[KEY_RETURN]){
			if(form.returnIsOk&&form.activeIndex!=form.escapeIndex) form.activeOk();
			if(activeElement.activate()){
				playFormElementSound(formIndex,form.activeIndex);
				updateForm(formIndex,form.activeIndex);
				if(formIndex>=forms.length) return;
			}else{
				if(form.sacForm.tag=="ipct"&&activeElement.id=="__pi"){
					mainMenuElementClicked("ipct","nioj");
				}else if(form.sacForm.tag==resolutionFormTag&&activeElement.id==resolutionEntryId){
					playMenuActionSound();
					resolutionFormChanged(resolutionOkId);
				}else if(mainMenuOpen&&form.sacForm.tag.among("YPSG","magG","fniG")){ // (Internet: chat, create, join)
					playMenuActionSound();
					internetElementClicked(form.sacForm.tag,form.sacForm.tag=="YPSG"?"dnes":form.sacForm.tag=="magG"?"8rcg":"nioj");
				}
				if(formIndex>=forms.length) return;
			}
		}
		foreach(_;0..keyDown[KEY_ESCAPE]){
			if(form.activeEscape()&&activeElement.activate()){
				playFormElementSound(formIndex,form.activeIndex);
				updateForm(formIndex,form.activeIndex);
				if(formIndex>=forms.length) return;
			}
		}
		if(activeElement.type==.form.ElementType.slider&&activeElement.enabled&&(keyDown[KEY_LEFT]!=0||keyDown[KEY_RIGHT]!=0)){ // (arrow keys move the knob)
			if(activeElement.moveKnob(keyDown[KEY_RIGHT]-keyDown[KEY_LEFT])) updateForm(formIndex,form.activeIndex);
			if(formIndex>=forms.length) return;
			keyDown[KEY_LEFT]=keyDown[KEY_RIGHT]=0;
		}
		if(keyDown[KEY_BACKSPACE]!=0||keyDown[KEY_DELETE]!=0||keyDown[KEY_LEFT]!=0||keyDown[KEY_RIGHT]!=0){
			form.focusType(.form.ElementType.entrybox);
			if(activeElement.type==.form.ElementType.entrybox){
				foreach(_;0..keyDown[KEY_BACKSPACE])
					activeElement.deleteDchar!DagonBackend();
				foreach(_;0..keyDown[KEY_DELETE])
					activeElement.deleteDcharForward!DagonBackend();
				foreach(_;0..keyDown[KEY_LEFT])
					activeElement.moveLeft!DagonBackend();
				foreach(_;0..keyDown[KEY_RIGHT])
					activeElement.moveRight!DagonBackend();
				resetTextCursor();
			}
		}
		if(form.sacForm.isChatForm){
			if(state&&activeElement.checked){
				if(activeElement.id=="dnes"){
					auto defaultIndex=form.defaultIndex;
					enforce(0<=defaultIndex&&defaultIndex<form.elements.length);
					enforce(form.elements[defaultIndex].id=="thci");
					if(form.elements[defaultIndex].textInput.length!=0){
						commandHistory.add(form.elements[defaultIndex].textInput.data);
						sendChatMessage(form.elements[defaultIndex].textInput.data[]);
					}
					forms.length=0;
					disableMenu();
				}else if(activeElement.id=="lcnc"){
					forms.length=0;
					disableMenu();
				}
			}
		}
	}

	void sendChatMessage(scope const(char)[] message){
		import std.uni: icmp;
		auto command=message.findSplit(" ");
		if(only("/w","/whisper","/msg").any!(name=>icmp(command[0],name)==0)&&internetWhisper(command[2])) return;
		if(icmp(command[0],"/report")==0){
			internetReport(command[2]);
			return;
		}
		string name=null;
		if(!observing){
			if(!observing){
				if(camera.target&&state.current.isValidTarget(camera.target))
					name=getReferenceCreatureName(camera.target,state.current); // (sent to the others)
				if(!name.length) name=getSideName(renderSide,state.current);
			}
		}else name=options.name;
		if(!name.length) name="Anonymous";
		int slotFilter=controller.slotFilter(chatOptions.checked[0],chatOptions.checked[1],chatOptions.checked[2]);
		auto controlledSlot=controller?controller.controlledSlot:0;
		auto chatMessage=makeChatMessage!DagonBackend(controlledSlot,slotFilter,ChatMessageType.standard,name,message,state.current.frame);
		controller.addCommand(Command!DagonBackend(observing?-1:controller.controlledSide,move(chatMessage)));
	}

	Target xmenuTarget(){
		return Target(TargetType.xmenu,0,Vector3f.init,TargetLocation.xmenu);
	}
	char[4] xmenuCenter(){
		auto xtarget=mouse.xmenuTarget;
		import xmnu;
		switch(xtarget.type) with(TargetType) with(XmnuCenterTag){
			case terrain: return move;
			case creature,building:
				auto otarget=OrderTarget(xtarget);
				auto summary=otarget.summarize(renderSide,state.current);
				if(!(summary&TargetFlags.untargetable)){
					if(summary&TargetFlags.corpse){
						return guard;
					}else if(summary&TargetFlags.enemy){
						return attack;
					}else if(summary&TargetFlags.manafount){
						return manalith;
					}else{
						return guard;
					}
				}
				goto default;
				case soul:
					final switch(color(xtarget.id,renderSide,state.current)){
						case SoulColor.blue:
							return move;
						case SoulColor.red,SoulColor.green:
							return convert;
					}
				default: return none;

		}
	}
	int xmnuSoundFrame=-updateFPS;
	enum xmnuSoundGap=updateFPS/2;
	void showXmenu(){
		if(mouse.xmenuVisible) return;
		mouse.xmenuVisible=true;
		mouse.xmenuOffsetX=mouse.x;
		mouse.xmenuOffsetY=mouse.y;
		mouse.xmenuMiddleTargetId=mouse.xmenuTargetId;
		renderer.xmenuTargetId=mouse.xmenuTargetId;
	}
	void hideXmenu(){
		if(!mouse.xmenuVisible) return;
		mouse.xmenuVisible=false;
		mouse.status=MouseStatus.standard;
		mouse.xmenuTarget=Target.init;
		mouse.xmenuTargetId="\0\0\0\0";
		mouse.xmenuCenterTargetId="\0\0\0\0";
		mouse.xmenuMiddleTargetId="\0\0\0\0";
		mouse.xmenuOffsetX=mouse.xmenuOffsetY=0.0f;
		mouse.xmenuFrame=mouse.frame;
	}
	void updateXmenu(){
		if(mouse.status!=MouseStatus.xmenu){
			hideXmenu();
			return;
		}
		float size=32.0f*hudScaling;
		bool xmenuShouldBeVisible=mouse.frame-mouse.xmenuFrame>=options.xmenuTime;
		if(xmenuShouldBeVisible) showXmenu();
		else hideXmenu();
		void playXmenuSound(){
			if(mouse.frame-xmnuSoundFrame>=xmnuSoundGap){
				if(audio) audio.playSound("unmx");
				xmnuSoundFrame=mouse.frame;
			}
		}
		char[4] transformTag(char[4] tag){
			import xmnu:XmnuTag;
			if(tag==XmnuTag.center) return mouse.xmenuCenterTargetId;
			return tag;
		}
		if(!mouse.xmenuVisible){
			if(mouse.xmenuTargetId!="\0\0\0\0"){
				float scale=options.xmenuHiddenScale;
				auto sacXmenu=renderer.sacXmenu;
				import xmnu;
				auto xmnux=sacXmenu.get(mouse.xmenuTargetId);
				mouse.xmenuOffsetX+=eventManager.mouseRelX/scale;
				mouse.xmenuOffsetY+=eventManager.mouseRelY/scale;
				int next=-1;
				if(abs(mouse.xmenuOffsetX)>=abs(mouse.xmenuOffsetY)){
					if(abs(mouse.xmenuOffsetX)>=0.5f*size){
						if(mouse.xmenuOffsetX<0.0f){
							next=xmnux.next[Xmnl.Dir.left];
						}else{
							next=xmnux.next[Xmnl.Dir.right];
						}
						mouse.xmenuOffsetX=mouse.xmenuOffsetY=0.0f;
					}
				}else{
					if(abs(mouse.xmenuOffsetY)>=0.5f*size){
						if(mouse.xmenuOffsetY<0.0f){
							next=xmnux.next[Xmnl.Dir.up];
						}else{
							next=xmnux.next[Xmnl.Dir.down];
						}
						mouse.xmenuOffsetX=mouse.xmenuOffsetY=0.0f;
					}
				}
				if(next!=-1){
					mouse.xmenuTargetId=transformTag(sacXmenu.entries[next].xmnu.tag);
					playXmenuSound();
				}
			}
		}else{
			if(renderer.xmenuTargetId!=mouse.xmenuTargetId){
				if(mouse.xmenuTargetId!="\0\0\0\0")
					mouse.xmenuMiddleTargetId=mouse.xmenuTargetId;
				auto newTargetId=renderer.xmenuTargetId;
				if(newTargetId!=mouse.xmenuTargetId){
					if(mouse.xmenuMiddleTargetId!="\0\0\0\0"){
						import xmnu;
						auto sacXmenu=renderer.sacXmenu;
						auto xmnux=sacXmenu.get(mouse.xmenuMiddleTargetId);
						auto up=xmnux.next[Xmnl.Dir.up];
						if(up!=-1&&transformTag(sacXmenu.entries[up].xmnu.tag)==newTargetId){
							mouse.xmenuOffsetY-=size;
						}
						auto down=xmnux.next[Xmnl.Dir.down];
						if(down!=-1&&transformTag(sacXmenu.entries[down].xmnu.tag)==newTargetId){
							mouse.xmenuOffsetY+=size;
						}
						auto left=xmnux.next[Xmnl.Dir.left];
						if(left!=-1&&transformTag(sacXmenu.entries[left].xmnu.tag)==newTargetId){
							mouse.xmenuOffsetX-=size;
						}
						auto right=xmnux.next[Xmnl.Dir.right];
						if(right!=-1&&transformTag(sacXmenu.entries[right].xmnu.tag)==newTargetId){
							mouse.xmenuOffsetX+=size;
						}
					}
					mouse.xmenuTargetId=transformTag(newTargetId);
				}
				if(mouse.xmenuTargetId!="\0\0\0\0"&&mouse.xmenuTargetId!=mouse.xmenuMiddleTargetId){
					mouse.xmenuMiddleTargetId=mouse.xmenuTargetId;
					playXmenuSound();
				}
			}
		}
	}

	void performXmenuAction(float cameraFacing,CommandQueueing queueing){
		scope(exit) updateCursor(Duration.zero);
		if(mouse.target.type!=TargetType.xmenu){ hideXmenu(); return; }
		import xmnu;
		auto xtarget=mouse.xmenuTarget;
		auto xtargetId=mouse.xmenuTargetId;
		mouse.target=mouse.xmenuTarget;
		hideXmenu();
		if(xtargetId=="\0\0\0\0"){
			if(audio) audio.playSound("kabI");
			return;
		}
		auto xmnux=renderer.sacXmenu.get(xtargetId).xmnu;
		final switch(cast(XmnuAction)xmnux.action) with(XmnuAction){
			case abort: return;
			case moveDefault:
				if(xtarget.type==TargetType.terrain){
					controller.addCommand(Command!DagonBackend(CommandType.move,renderSide,camera.target,0,xtarget,cameraFacing),queueing);
				}else{
					auto target=Target(TargetType.terrain,0,xtarget.position,xtarget.location);
					controller.addCommand(Command!DagonBackend(CommandType.move,renderSide,camera.target,0,target,cameraFacing),queueing);
				}
				return;
			case guardDefault:
				if(xtarget.type.among(TargetType.creature,TargetType.building)){
					auto otarget=OrderTarget(xtarget);
					auto summary=otarget.summarize(renderSide,state.current);
					if(summary&TargetFlags.corpse){
						auto target=Target(TargetType.terrain,0,xtarget.position,xtarget.location);
						controller.addCommand(Command!DagonBackend(CommandType.guardArea,renderSide,camera.target,0,target,cameraFacing),queueing);
						return;
					}else{
						controller.addCommand(Command!DagonBackend(CommandType.guard,renderSide,camera.target,0,xtarget,cameraFacing),queueing);
						return;
					}
				}
				return;
			case attackDefault:
				if(xtarget.type.among(TargetType.creature,TargetType.building)){
					auto otarget=OrderTarget(xtarget);
					auto summary=otarget.summarize(renderSide,state.current);
					if(summary&TargetFlags.corpse){
					}else if(summary&TargetFlags.enemy){
						controller.addCommand(Command!DagonBackend(CommandType.attack,renderSide,camera.target,0,xtarget,cameraFacing),queueing);
						return;
					}
				}
				return;
			case spell:
				castSpell(SacSpell!DagonBackend.get(xmnux.arg),xtarget);
				return;
			case attack:
				mouse.status=MouseStatus.icon;
				mouse.icon=MouseIcon.attack;
				return;
			case guard:
				mouse.status=MouseStatus.icon;
				mouse.icon=MouseIcon.guard;
				return;
			case move:
				mouse.status=MouseStatus.icon;
				mouse.icon=MouseIcon.move;
				return;
			case retreat:
				auto target=Target(TargetType.creature,camera.target);
				controller.addCommand(Command!DagonBackend(CommandType.retreat,renderSide,camera.target,0,target,float.init));
				return;
			case ability:
				selectAbility(CommandQueueing.none);
				return;
			case formation:
				Formation formation;
				Lswitch:switch(xmnux.arg) with(FormationTag){
						import std.traits:EnumMembers;
						static foreach(alias tag;EnumMembers!FormationTag){
							case tag:
								formation=__traits(getMember,Formation,__traits(identifier,tag));
								break Lswitch;
						}
					default:
						stderr.writeln("formation not yet supported: ",xmnux.arg);
						return;
				}
				controller.addCommand(Command!DagonBackend(renderSide,camera.target,formation));
				return;
			case changeCamera:
				stderr.writeln("xmenu command not yet supported: change camera");
				return;
		}
	}

	int lastSelectedId=0,lastSelectedFrame=0;
	float lastSelectedX,lastSelectedY;
	Vector2f leftButtonPosition; // where the left button was pressed (mouse.leftButtonX and leftButtonY are from the frame before)
	void gameControl(Duration dt){
		auto oldMouseStatus=mouse.status;
		auto hiddenInterfaceElements=state?state.current.trig.hiddenInterfaceElements:0;
		if(mouse.status.among(MouseStatus.standard,MouseStatus.icon)&&!mouse.dragging){
			if(renderer.isOnSpellbook(Vector2f(mouse.x,mouse.y),info,hiddenInterfaceElements)) mouse.loc=MouseLocation.spellbook;
			else if(renderer.isOnSelectionRoster(Vector2f(mouse.x,mouse.y),info,hiddenInterfaceElements)) mouse.loc=MouseLocation.selectionRoster;
			else if(renderer.isOnMinimap(Vector2f(mouse.x,mouse.y),info,hiddenInterfaceElements)) mouse.loc=MouseLocation.minimap;
			else mouse.loc=MouseLocation.scene;
		}
		updateCameraTarget();
		if(!controller) return;
		bool observing=this.observing;
		auto cameraFacing=-degtorad(camera.turn);
		import hotkeys_;
		Modifiers modifiers;
		if(ctrlPressed()) modifiers|=Modifiers.ctrl;
		if(shiftPressed()) modifiers|=Modifiers.shift;
		bool ctrl=!!(modifiers&Modifiers.ctrl);
		bool shift=!!(modifiers&Modifiers.shift);
		bool pressed(int[] keyCodes){ return keyCodes.any!(key=>eventManager.keyPressed[key]);}
		if(options.testLag&&camera.target){
			static immutable commands=[CommandType.moveForward,CommandType.moveBackward,CommandType.turnLeft,CommandType.turnRight];
			import std.random;
			controller.addCommand(Command!DagonBackend(commands[uniform(0,$)],renderSide,camera.target,camera.target,Target.init,cameraFacing));
		}
		if(camera.target && !observing){
			if(pressed(options.hotkeys.moveForward) && !pressed(options.hotkeys.moveBackward)){
				if(targetMovementState.movement!=MovementDirection.forward){
					targetMovementState.movement=MovementDirection.forward;
					controller.addCommand(Command!DagonBackend(CommandType.moveForward,renderSide,camera.target,camera.target,Target.init,cameraFacing));
				}
			}else if(pressed(options.hotkeys.moveBackward) && !pressed(options.hotkeys.moveForward)){
				if(targetMovementState.movement!=MovementDirection.backward){
					targetMovementState.movement=MovementDirection.backward;
					controller.addCommand(Command!DagonBackend(CommandType.moveBackward,renderSide,camera.target,camera.target,Target.init,cameraFacing));
				}
			}else{
				if(targetMovementState.movement!=MovementDirection.none){
					targetMovementState.movement=MovementDirection.none;
					controller.addCommand(Command!DagonBackend(CommandType.stopMoving,renderSide,camera.target,camera.target,Target.init,cameraFacing));
				}
			}
			if(pressed(options.hotkeys.turnLeft) && !pressed(options.hotkeys.turnRight)){
				if(targetMovementState.rotation!=RotationDirection.left){
					targetMovementState.rotation=RotationDirection.left;
					controller.addCommand(Command!DagonBackend(CommandType.turnLeft,renderSide,camera.target,camera.target,Target.init,cameraFacing));
				}
			}else if(pressed(options.hotkeys.turnRight) && !pressed(options.hotkeys.turnLeft)){
				if(targetMovementState.rotation!=RotationDirection.right){
					targetMovementState.rotation=RotationDirection.right;
					controller.addCommand(Command!DagonBackend(CommandType.turnRight,renderSide,camera.target,camera.target,Target.init,cameraFacing));
				}
			}else{
				if(targetMovementState.rotation!=RotationDirection.none){
					targetMovementState.rotation=RotationDirection.none;
					controller.addCommand(Command!DagonBackend(CommandType.stopTurning,renderSide,camera.target,camera.target,Target.init,cameraFacing));
				}
			}
		}
		positionCamera();
		if(!state) return;
		if(mouseButtonDown[MB_LEFT]!=0){
			if(mouse.loc.among(MouseLocation.scene,MouseLocation.minimap)){
				mouse.leftButtonX=mouse.x;
				mouse.leftButtonY=mouse.y;
			}else mouse.leftButtonX=mouse.leftButtonY=float.nan;
			leftButtonPosition=currentMousePosition();
		}
		void finishRectangleSelect(){
			mouse.status=MouseStatus.standard;
			if(renderSide==-1) return;
			TargetLocation loc;
			final switch(mouse.loc){
				case MouseLocation.scene: loc=TargetLocation.scene; break;
				case MouseLocation.minimap: loc=TargetLocation.minimap; break;
				case MouseLocation.selectionRoster,MouseLocation.spellbook: assert(0);
			}
			renderer.selectionFrame=controller.setSelection(renderSide,camera.target,renderer.renderedSelection,loc);
		}
		if(mouse.status.among(MouseStatus.standard,MouseStatus.rectangleSelect)){
			// a quick drag can be over before a frame in which the button is still pressed (e.g. at a low frame rate): the rectangle
			// then starts when the button is released, and is finished in the next frame (otherwise the drag was lost)
			bool released=!eventManager.mouseButtonPressed[MB_LEFT]&&mouseButtonUp[MB_LEFT]!=0;
			if(eventManager.mouseButtonPressed[MB_LEFT]||released&&mouse.status==MouseStatus.standard){
				enum rectangleThreshold=4.0f; // (as in the original, 0x406a8d)
				if(mouse.status==MouseStatus.standard&&!fpview.active&&!mouse.dragging&&!ctrlLeftCameraDrag&&
				   mouse.loc.among(MouseLocation.scene,MouseLocation.minimap)){
					auto position=currentMousePosition();
					if(!isNaN(mouse.leftButtonX)&&
					   (abs(position.x-leftButtonPosition.x)>=rectangleThreshold||abs(position.y-leftButtonPosition.y)>=rectangleThreshold)){
						mouse.status=MouseStatus.rectangleSelect;
						mouse.additiveSelect=shift; // (as in the original, Shift counts when the drag starts, 0x4531e1)
					}
				}
			}else if(mouse.status==MouseStatus.rectangleSelect){
				finishRectangleSelect();
			}
		}
		if(mouse.status.among(MouseStatus.standard,MouseStatus.xmenu)){
			if(eventManager.mouseButtonPressed[MB_RIGHT]){
				if(mouse.status!=MouseStatus.xmenu){
					mouse.status=MouseStatus.xmenu;
					mouse.xmenuTarget=mouse.target;
					mouse.target=xmenuTarget();
					mouse.xmenuCenterTargetId=xmenuCenter();
					mouse.xmenuMiddleTargetId=mouse.xmenuCenterTargetId;
					mouse.xmenuTargetId=mouse.xmenuCenterTargetId;
					mouse.xmenuOffsetX=mouse.xmenuOffsetY=0.0f;
					mouse.targetUpdateFrame=mouse.frame;
					mouse.xmenuFrame=mouse.frame;
					updateXmenu();
				}
			}else if(mouse.status==MouseStatus.xmenu&&!mouseButtonUp[MB_RIGHT]){
				hideXmenu();
				mouse.status=MouseStatus.standard;
			}
		}
		bindHoveredCommand();
		foreach(key;KEY_1..KEY_0+1){
			foreach(_;0..keyDown[key]){
				auto type=!shift && ctrl ? CommandType.defineGroup:
					shift && !ctrl ? CommandType.addToGroup :
					CommandType.selectGroup;
				int group = key==KEY_0?9:key-KEY_1;
				if(group>=numCreatureGroups) break;
				controller.addCommand(Command!DagonBackend(type,renderSide,camera.target,group));
				if(type==CommandType.addToGroup)
					controller.addCommand(Command!DagonBackend(CommandType.automaticSelectGroup,renderSide,camera.target,group));
			}
		}
		auto queueing=shift?CommandQueueing.post:CommandQueueing.none;
		void triggerBindable(Bindable command,string parameter){
			void unsupported(){
				stderr.writeln("bindable command not yet supported: ",defaultName(command));
			}
			Lswitch: final switch(command) with(Bindable){
				case unknown: break;
				// control keys
				case moveForward,moveBackward,turnLeft,turnRight,cameraZoomIn,cameraZoomOut:
				case moveUp, moveDown: // SacEngine extensions
				case cameraUp, cameraDown, cameraForward, cameraBackward: // SacEngine extensions
					enforce(0,"bad hotkeys");
					break;
				// orders
				case attack:
					if(mouse.status==MouseStatus.standard&&!mouse.dragging){
						mouse.status=MouseStatus.icon;
						mouse.icon=MouseIcon.attack;
					}
					break;
				case guard:
					if(mouse.status==MouseStatus.standard&&!mouse.dragging){
						mouse.status=MouseStatus.icon;
						mouse.icon=MouseIcon.guard;
					}
					break;
				case retreat:
					auto target=Target(TargetType.creature,camera.target);
					controller.addCommand(Command!DagonBackend(CommandType.retreat,renderSide,camera.target,0,target,float.init));
					break;
				case move:
					with(TargetType) if(mouse.target.type.among(terrain,creature,building,soul)){ // TODO: sky
						auto target=Target(terrain,0,mouse.target.position,mouse.target.location);
						target.position.z=state.current.getHeight(target.position);
						controller.addCommand(Command!DagonBackend(CommandType.move,renderSide,camera.target,0,target,cameraFacing),queueing);
					}
					break;
				case useAbility:
					selectAbility(CommandQueueing.none);
					break;
				case dropSoul:
					controller.addCommand(Command!DagonBackend(renderSide,camera.target));
					break;
				// miscellanneous
				case optionsMenu: unsupported(); break;
				case skipSpeech: break; // handled by triggerControl, including cinematic capture
				case openNextSpellTab:
					switchSpellbookTab(cast(SpellType)((spellbookTab+1)%(spellbookTab.max+1)));
					break;
				case openCreationSpells:
					switchSpellbookTab(SpellType.creature);
					break;
				case openSpells:
					switchSpellbookTab(SpellType.spell);
					break;
				case openStructureSpells:
					switchSpellbookTab(SpellType.structure);
					break;
				case quickSave: this.quickSave(); break;
				case quickLoad: this.quickLoad(); break;
				case pause,changeCamera: unsupported(); break;
				case sendChatMessage:
					if(parameter){
						playMenuActionSound();
						this.sendChatMessage(parameter);
					}else if(mouse.status==MouseStatus.standard&&!mouse.dragging&&!mouse.menuMode){
						if(observing){
							auto network=controller?controller.network:null; // (the host may have changed it in the lobby)
							if(network?!network.players[network.me].settings.observerChat:!options.observerChat) break;
							forms~=sacFormInstance!DagonBackend("thco");
						}else{
							auto form=sacFormInstance!DagonBackend("thci");
							void set(int i,ref ElementState e,string s){
								foreach(c;s) e.textInput~=c;
								e.textStart=0;
								e.textEnd=to!int(s.length);
								e.checked=chatOptions.checked[i];
							}
							set(0,form.elements[2],translated("Allies"));
							set(1,form.elements[3],translated("Enemies"));
							set(2,form.elements[4],translated("Observers"));
							set(3,form.elements[5],translated("Everyone"));
							forms~=.move(form);
						}
						enableMenu();
					}
					break;
				case gammaCorrectionPlus,gammaCorrectionMinus: // (Sacrifice.exe 0x462bb2: steps of 0.1)
					import std.math: round;
					auto value=cast(int)round(1000.0f*options.gamma)+(command==gammaCorrectionPlus?100:-100);
					options.gamma=0.001f*min(max(value,1000),2000);
					updateGamma();
					break;
				case screenShot: unsupported(); break;
				// formations
				case semicircleFormation:
					controller.addCommand(Command!DagonBackend(renderSide,camera.target,Formation.semicircle));
					break;
				case circleFormation:
					controller.addCommand(Command!DagonBackend(renderSide,camera.target,Formation.circle));
					break;
				case phalanxFormation:
					controller.addCommand(Command!DagonBackend(renderSide,camera.target,Formation.phalanx));
					break;
				case wedgeFormation:
					controller.addCommand(Command!DagonBackend(renderSide,camera.target,Formation.wedge));
					break;
				case skirmishFormation:
					controller.addCommand(Command!DagonBackend(renderSide,camera.target,Formation.skirmish));
					break;
				case lineFormation:
					controller.addCommand(Command!DagonBackend(renderSide,camera.target,Formation.line));
					break;
				case flankLeftFormation:
					controller.addCommand(Command!DagonBackend(renderSide,camera.target,Formation.flankLeft));
					break;
				case flankRightFormation:
					controller.addCommand(Command!DagonBackend(renderSide,camera.target,Formation.flankRight));
					break;
				// taunts
				case randomTaunt: unsupported(); break;
				static foreach(i;1..4+1){
					case mixin(text(`taunt`,i)):
						unsupported();
						break Lswitch;
				}
				// spells
				static foreach(i;1..11+1){
					case mixin(text(`castCreationSpell`,i)):
						selectSpell(SpellType.creature,i-1);
						break Lswitch;
				}
				static foreach(i;1..11+1){
					case mixin(text(`castSpell`,i)):
						selectSpell(SpellType.spell,i-1);
						break Lswitch;
				}
				/+static foreach(i;1..11+1){
					case mixin(text(`castStructureSpell`,i)):
						selectSpell(SpellType.structure,i-1);
						break Lswitch;
				}+/
				case castManalith,castManahoar,castSpeedUp,castGuardian,castConvert,castDesecrate,castTeleport,castHeal,castShrine:
					selectSpell(command);
					break;
				case castSpell: // (only if the wizard has it)
					foreach(entry;state.current.getSpells(camera.target)){
						if(entry.spell.tag[]!=parameter) continue;
						selectSpell(entry.spell);
						break;
					}
					break;
				// SacEngine extensions
				case surrender:
					controller.addCommand(Command!DagonBackend(renderSide));
					break;
			}
		}
		foreach(ref hotkey;options.hotkeys[modifiers]){
			foreach(_;0..keyDown[hotkey.keycode])
				triggerBindable(hotkey.action,hotkey.parameter);
		}
		if(mouse.status!=MouseStatus.rectangleSelect) mouse.additiveSelect=shift;
		if(mouse.status.among(oldMouseStatus,MouseStatus.icon)){
			foreach(_;0..mouseButtonUp[MB_LEFT]){
				bool done=true;
				if(mouse.status.among(MouseStatus.standard,MouseStatus.icon)&&!mouse.dragging){
					if(mouse.target.type==TargetType.creatureTab){
						switchSpellbookTab(SpellType.creature);
					}else if(mouse.target.type==TargetType.spellTab){
						switchSpellbookTab(SpellType.spell);
					}else if(mouse.target.type==TargetType.structureTab){
						switchSpellbookTab(SpellType.structure);
					}else if(mouse.target.type==TargetType.spell){
						selectSpell(mouse.targetSpell);
					}else if(mouse.target.type==TargetType.ability){
						selectAbility(mouse.targetSpell,queueing);
					}else done=false;
				}else done=false;
				if(!done&&!mouse.dragging) final switch(mouse.status){
					case MouseStatus.xmenu: break; // TOOD: ok?
					case MouseStatus.standard:
						if(mouse.target.type==TargetType.creature&&canSelect(renderSide,mouse.target.id,state.current)){
							auto type=mouse.additiveSelect?CommandType.toggleSelection:CommandType.select;
							auto delta=mouse.targetCacheDelta;
							if(ctrl){
								type=mouse.additiveSelect?CommandType.addAllToSelection:CommandType.selectAll;
							}else if(type.among(CommandType.select,CommandType.toggleSelection)&&
							         (lastSelectedId==mouse.target.id||
							          abs(lastSelectedX-mouse.x)<delta &&
							          abs(lastSelectedY-mouse.y)<delta) &&
							         state.current.frame-lastSelectedFrame<=options.doubleClickSpeed){
								type=mouse.additiveSelect?
									(state.current.getSelection(controller?controller.controlledSide:-1).has(mouse.target.id)?
									 CommandType.automaticAddAllToSelection:CommandType.addAllToSelection):
									CommandType.automaticSelectAll;
							}
							controller.addCommand(Command!DagonBackend(type,renderSide,camera.target,mouse.target.id,Target.init,cameraFacing));
							if(type.among(CommandType.select,CommandType.toggleSelection)){
								lastSelectedId=mouse.target.id;
								lastSelectedFrame=state.current.frame;
							}else{
								lastSelectedId=0;
								lastSelectedFrame=state.current.frame;
								lastSelectedX=mouse.x;
								lastSelectedY=mouse.y;
							}
						}
						break;
					case MouseStatus.rectangleSelect:
						finishRectangleSelect();
						break;
					case MouseStatus.icon:
						if(mouse.icon==MouseIcon.move){
							with(TargetType) if(mouse.target.type.among(terrain,creature,building,soul)){ // TODO: sky
								auto target=Target(terrain,0,mouse.target.position,mouse.target.location);
								target.position.z=state.current.getHeight(target.position);
								controller.addCommand(Command!DagonBackend(CommandType.move,renderSide,camera.target,0,target,cameraFacing),queueing);
								mouse.status=MouseStatus.standard;
							}
						}else if(mouse.targetValid){
							auto otarget=OrderTarget(mouse.target);
							auto summary=otarget.summarize(renderSide,state.current);
							final switch(mouse.icon){
								case MouseIcon.attack:
									if(summary&(TargetFlags.creature|TargetFlags.wizard|TargetFlags.building)&&!(summary&TargetFlags.corpse)){
										controller.addCommand(Command!DagonBackend(CommandType.attack,renderSide,camera.target,0,mouse.target,cameraFacing),queueing);
									}else{
										auto target=Target(TargetType.terrain,0,mouse.target.position,mouse.target.location);
										controller.addCommand(Command!DagonBackend(CommandType.advance,renderSide,camera.target,0,target,cameraFacing),queueing);
									}
									mouse.status=MouseStatus.standard;
									break;
								case MouseIcon.guard:
									if(summary&(TargetFlags.creature|TargetFlags.wizard|TargetFlags.building)&&!(summary&TargetFlags.corpse)){
										controller.addCommand(Command!DagonBackend(CommandType.guard,renderSide,camera.target,0,mouse.target,cameraFacing),queueing);
									}else{
										auto target=Target(TargetType.terrain,0,mouse.target.position,mouse.target.location);
										controller.addCommand(Command!DagonBackend(CommandType.guardArea,renderSide,camera.target,0,target,cameraFacing),queueing);
									}
									mouse.status=MouseStatus.standard;
									break;
								case MouseIcon.move:
									assert(0);
								case MouseIcon.spell:
									if(castSpell(mouse.spell,mouse.target))
										mouse.status=MouseStatus.standard;
									break;
								case MouseIcon.ability:
									if(useAbility(mouse.spell,mouse.target,queueing))
										mouse.status=MouseStatus.standard;
									break;
							}
						}else{
							auto otarget=OrderTarget(mouse.target);
							auto status=mouse.icon==MouseIcon.spell?state.current.spellStatus!false(camera.target,mouse.spell,otarget):
								mouse.icon==MouseIcon.ability?state.current.abilityStatus!false(renderSide,mouse.spell,otarget):SpellStatus.invalidTarget;
							spellAdvisorHelpSpeech(status);
						}
						break;
				}
			}
			foreach(_;0..mouseButtonUp[MB_RIGHT]){
				if(!mouse.dragging) final switch(mouse.status){
					case MouseStatus.xmenu:
						performXmenuAction(cameraFacing,queueing);
						break;
					case MouseStatus.standard:
						switch(mouse.target.type) with(TargetType){
							case terrain: controller.addCommand(Command!DagonBackend(CommandType.move,renderSide,camera.target,0,mouse.target,cameraFacing),queueing); break;
							case creature,building:
								auto otarget=OrderTarget(mouse.target);
								auto summary=otarget.summarize(renderSide,state.current);
								if(!(summary&TargetFlags.untargetable)){
									if(summary&TargetFlags.corpse){
										auto target=Target(TargetType.terrain,0,mouse.target.position,mouse.target.location);
										controller.addCommand(Command!DagonBackend(CommandType.guardArea,renderSide,camera.target,0,target,cameraFacing),queueing); break;
									}else if(summary&TargetFlags.enemy){
										controller.addCommand(Command!DagonBackend(CommandType.attack,renderSide,camera.target,0,mouse.target,cameraFacing),queueing); break;
									}else if(summary&TargetFlags.manafount){
										castSpell("htlm",mouse.target);
									}else{
										controller.addCommand(Command!DagonBackend(CommandType.guard,renderSide,camera.target,0,mouse.target,cameraFacing),queueing); break;
									}
								}
								break;
							case soul:
								final switch(color(mouse.target.id,renderSide,state.current)){
									case SoulColor.blue:
										auto target=Target(TargetType.terrain,0,mouse.target.position,mouse.target.location);
										controller.addCommand(Command!DagonBackend(CommandType.move,renderSide,camera.target,0,target,cameraFacing),queueing);
										break;
									case SoulColor.red,SoulColor.green:
										castSpell("ccas",mouse.target);
										break;
								}
								break;
							default: break;
						}
						break;
					case MouseStatus.rectangleSelect:
						// do nothing
						break;
					case MouseStatus.icon:
						mouse.status=MouseStatus.standard;
						if(audio) audio.playSound("kabI");
						updateCursor(Duration.zero);
						break;
				}
			}
		}
	}

	// Shift as modifier: left or right Shift (as in the original)
	bool shiftPressed(){
		return eventManager.keyPressed[KEY_LSHIFT]||eventManager.keyPressed[KEY_RSHIFT];
	}
	// Ctrl as modifier: left or right Ctrl (as in the original), or Caps Lock unless it is bound as a hotkey (capsIsCtrl)
	bool ctrlPressed(){
		return eventManager.keyPressed[KEY_LCTRL]||eventManager.keyPressed[KEY_RCTRL]||
			options.hotkeys.capsIsCtrl&&eventManager.keyPressed[KEY_CAPSLOCK];
	}
	bool ctrlLeftCameraDrag=false; // (see cameraControl)
	void cameraControl(Duration dt){
		if(mouseCapturedForScale) return;
		if(fpview.active){
			float turn_m =  (eventManager.mouseRelX) * fpview.mouseFactor * options.cameraMouseSensitivity;
			float pitch_m = (eventManager.mouseRelY) * fpview.mouseFactor * options.cameraMouseSensitivity;

			camera.pitch += pitch_m;
			camera.turn += turn_m;
		}
		if(mouse.visible){
			if(!mouse.onMinimap){
				camera.targetZoom-=0.04f*eventManager.mouseWheelY*options.mouseWheelSensitivity;
				camera.targetZoom=max(0.0f,min(camera.targetZoom,1.0f));
			}else{
				import std.math:exp,log;
				camera.minimapZoom*=exp(log(1.3)*(-0.4f*eventManager.mouseWheelY*options.mouseWheelSensitivity+0.04f*(mouse.dragging?eventManager.mouseRelY:0)/hudScaling));
				camera.minimapZoom=max(0.5f,min(camera.minimapZoom,15.0f));
			}
		}
		bool ctrl=ctrlPressed();
		// as in the original: a camera drag started with Ctrl+left button lasts until the button is released, also if Ctrl is
		// released first (otherwise the drag ended there and the held button started a rectangle selection from the first click)
		if(!eventManager.mouseButtonPressed[MB_LEFT]) ctrlLeftCameraDrag=false;
		if(mouse.visible && !mouse.menuMode && mouse.status.among(MouseStatus.standard,MouseStatus.icon)){
			if(ctrl && eventManager.mouseButtonPressed[MB_LEFT]) ctrlLeftCameraDrag=true;
			if(ctrlLeftCameraDrag||
			   eventManager.mouseButtonPressed[MB_MIDDLE]
			){
				if(eventManager.mouseRelX||eventManager.mouseRelY)
					mouse.dragging=true;
				if(!mouse.onMinimap){
					fpview.active=true;
					fpview.mouseFactor=-0.25f;
				}else{
					SDL_SetRelativeMouseMode(SDL_TRUE);
				}
				mouse.x+=eventManager.mouseRelX/screenScaling;
				mouse.y+=eventManager.mouseRelY/screenScaling;
				mouse.x=max(0,min(mouse.x,width));
				mouse.y=max(0,min(mouse.y,height));
			}else{
				mouse.dragging=false;
				if(!mouse.onMinimap){
					if(fpview.active){
						fpview.active=false;
						fpview.mouseFactor=1.0f;
						eventManager.setMouse(info.xOffset+cast(int)(mouse.x*screenScaling),info.yOffset+cast(int)(mouse.y*screenScaling));
					}
				}else{
					SDL_SetRelativeMouseMode(SDL_FALSE);
				}
			}
		}
		if((options.windowScrollX||options.windowScrollY)&&mouse.visible&&!mouse.dragging&&!fpview.active){
			alias B=DagonBackend;
			enum border=100;
			bool relative=false,cancelRelative=false;
			mouse.x+=eventManager.mouseRelX/screenScaling;
			mouse.y+=eventManager.mouseRelY/screenScaling;
			mouse.x=max(0,min(mouse.x,width));
			mouse.y=max(0,min(mouse.y,height));
			if(options.windowScrollX){
				if(mouse.x==0){
					if(B.isMouseCaptured||B.isFullscreen||B.globalMousePosition[0]<=border){
						auto speed=radtodeg(camera.slowRotationSpeed)*(dt.total!"hnsecs"*1e-7);
						auto xspeed=62.0f/float(height)*options.aspectDistortion*options.windowScrollXFactor;
						camera.turn-=speed-min(0.0f,eventManager.mouseRelX/screenScaling)*xspeed;
						relative=true;
					}else cancelRelative=true;
				}
				if(mouse.x+max(1.0f,1.05f/screenScaling)>=width){
					if(B.isMouseCaptured||B.isFullscreen||B.globalMousePosition[0]+border>=B.screenResolution[0]){
						auto speed=radtodeg(camera.slowRotationSpeed)*(dt.total!"hnsecs"*1e-7);
						auto xspeed=62.0f/float(height)*options.aspectDistortion*options.windowScrollXFactor;
						camera.turn+=speed+max(0.0f,eventManager.mouseRelX/screenScaling)*xspeed;
						relative=true;
					}else cancelRelative=true;
				}
				mouse.rotating=relative&&!cancelRelative;
			}
			if(options.windowScrollY){
				if(mouse.y==0){
					if(B.isMouseCaptured||B.globalMousePosition[1]<=border){
						auto speed=0.5f*(dt.total!"hnsecs"*1e-7);
						auto yspeed=2.0f/float(height)*options.windowScrollYFactor;
						camera.targetZoom-=speed-min(0.0f,eventManager.mouseRelY/screenScaling)*yspeed;
						relative=true;
					}else cancelRelative=true;
				}
				if(mouse.y+max(1.0f,1.05f/screenScaling)>=height){
					if(B.isMouseCaptured||B.globalMousePosition[1]+border>=B.screenResolution[1]){
						auto speed=0.5f*(dt.total!"hnsecs"*1e-7);
						auto yspeed=2.0f/float(height)*options.windowScrollYFactor;
						camera.targetZoom+=speed+max(0.0f,eventManager.mouseRelY/screenScaling)*yspeed;
						relative=true;
					}else cancelRelative=true;
				}
				camera.targetZoom=max(0.0f,min(camera.targetZoom,1.0f));
			}
			SDL_SetRelativeMouseMode(relative&&!cancelRelative?SDL_TRUE:SDL_FALSE);
		}
	}


	// ---- replays: pause, speed, seeking, backwards (see replaycontrol.d) ----
	@property auto replay(){ return controller?controller.replay:null; }
	private bool replayBarHidden=false; // (H)
	private bool replayBarActive(){ return replay&&options.replayBar&&!replayBarHidden&&controller.hasStarted&&!info.loadingScreenVisible; }
	private Vector2f replayBarMousePosition(){ return (currentMousePosition()-ReplayBar.position(info))/info.hudScaling; }
	private void updateReplayBar(){
		info.replay=!!replay;
		auto bar=&info.replayBar;
		bar.visible=replayBarActive();
		if(!bar.visible) return;
		bar.frame=replay.targetFrame;
		bar.shownFrame=replay.currentFrame;
		bar.lastFrame=replay.lastFrame;
		bar.paused=replay.paused;
		bar.backwards=replay.backwards;
		bar.speed=replay.speed;
		bar.numBuffered=replay.bufferedParts(bar.buffered[]);
		bar.seekProgress=replay.seekProgress;
		bar.hovered=mouse.visible&&!mouse.menuMode&&!replay.held?bar.buttonAt(replayBarMousePosition()):ReplayButton.none;
	}
	// The keys are only used in replays, the ones of observers (1-0, B, K, L, M, N, movement) stay. The buttons can be used when the
	// mouse is visible (K, or while a player is watched).
	void replayControl(){
		auto replay=this.replay;
		if(!replay||!controller.hasStarted) return;
		if(replay.held){ // (the position is dragged with the mouse)
			if(mouse.visible&&!mouse.menuMode&&eventManager.mouseButtonPressed[MB_LEFT])
				replay.seek(info.replayBar.frameAt(replayBarMousePosition().x));
			else replay.held=false;
			mouseButtonDown[MB_LEFT]=mouseButtonUp[MB_LEFT]=0;
		}
		if(mouse.menuMode) return;
		auto shift=shiftPressed();
		auto skip=(shift?60:10)*updateFPS;
		int pressed(int key){
			auto result=keyDown[key];
			keyDown[key]=0;
			return result;
		}
		if(!ctrlPressed()){
			if(auto n=pressed(KEY_PAGEUP)) replay.seekBy(-n*skip);
			if(auto n=pressed(KEY_PAGEDOWN)) replay.seekBy(n*skip);
			if(!shift){
				foreach(_;0..pressed(KEY_SPACE)) replay.togglePaused();
				foreach(_;0..pressed(KEY_R)) replay.play(!replay.backwards);
				if(auto n=pressed(KEY_COMMA)) replay.step(-n);
				if(auto n=pressed(KEY_PERIOD)) replay.step(n);
				if(auto n=pressed(KEY_LEFTBRACKET)) replay.changeSpeed(-n);
				if(auto n=pressed(KEY_RIGHTBRACKET)) replay.changeSpeed(n);
				if(pressed(KEY_BACKSPACE)) replay.resetSpeed();
				if(pressed(KEY_HOME)) replay.seek(0);
				if(pressed(KEY_END)) replay.seek(replay.lastFrame);
				if(pressed(KEY_H)%2) replayBarHidden=!replayBarHidden;
			}
		}
		if(!replayBarActive()||!mouse.visible||mouse.dragging||mouse.status==MouseStatus.rectangleSelect) return;
		auto position=replayBarMousePosition();
		if(!ReplayBar.contains(position)) return;
		if(mouseButtonDown[MB_LEFT]){
			final switch(ReplayBar.buttonAt(position)) with(ReplayButton){
				case none: break;
				case timeline:
					replay.held=true;
					replay.seek(info.replayBar.frameAt(position.x));
					break;
				case back: replay.seekBy(-skip); break;
				case playBackwards: replay.play(true); break;
				case pause: replay.togglePaused(); break;
				case play: replay.play(false); break;
				case forward: replay.seekBy(skip); break;
				case slower: replay.changeSpeed(-1); break;
				case faster: replay.changeSpeed(1); break;
			}
			mouse.leftButtonX=mouse.leftButtonY=float.nan; // (no rectangle selection)
		}
		mouseButtonDown[MB_LEFT]=mouseButtonUp[MB_LEFT]=0; // (nothing behind the bar is clicked)
	}
	// after frames were skipped or while the replay goes backwards: what was remembered with a frame number is not valid anymore
	private int replayJumps=0;
	private bool replayIsRegular(){ return !replay||!replay.paused&&!replay.seeking&&!replay.held&&!replay.backwards&&replay.speed<=2.0f; }
	private void updateAfterReplayJump(){
		auto replay=this.replay;
		if(!replay||replayIsRegular&&replayJumps==replay.numJumps) return;
		replayJumps=replay.numJumps;
		auto frame=state.current.frame;
		mouse.cachedTargetFrame=min(mouse.cachedTargetFrame,frame);
		mouse.targetUpdateFrame=min(mouse.targetUpdateFrame,frame);
		mouse.xmenuFrame=min(mouse.xmenuFrame,frame);
		lastSelectedId=0;
		lastSelectedFrame=min(lastSelectedFrame,frame);
		advisorCooldowns=AdvisorCooldowns.init;
		advisorCooldowns.lastCinematicsFrame=frame; // (the advisor does not report what happened before)
	}
	private void updateReplayAudio(){
		auto replay=this.replay;
		if(!replay) return;
		audio.setReplay(replay.velocity,replay.numJumps,state.current,renderSide);
		if(!replay.backwards||controller.gamePaused) return;
		auto frame=state.current.frame;
		foreach_reverse(ref voice;replay.voices(frame-audio.longestVoice,frame-1))
			if(voice.side==-1||voice.side==renderSide) audio.playReversedVoice(voice.sound,voice.frame,frame);
	}

	void observerControl(Duration dt){
		Vector3f forward = fpview.camera.worldTrans.forward;
		Vector3f right = fpview.camera.worldTrans.right;
		Vector3f up = fpview.camera.worldTrans.up;
		Vector3f cameraForward = fpview.camera.observerTrans.forward;
		Vector3f cameraUp = fpview.camera.observerTrans.up;
		Vector3f dir = Vector3f(0, 0, 0);

		//if(eventManager.keyPressed[KEY_X]) dir += Vector3f(1,0,0);
		//if(eventManager.keyPressed[KEY_Y]) dir += Vector3f(0,1,0);
		//if(eventManager.keyPressed[KEY_Z]) dir += Vector3f(0,0,1);
		bool pressed(int[] keyCodes){ return keyCodes.any!(key=>eventManager.keyPressed[key]);}
		updateCameraTarget();
		if(camera.target==0){
			// Normal (camera's "look at" dependent) movement
			if(pressed(options.hotkeys.moveForward)) dir += -forward;
			if(pressed(options.hotkeys.moveBackward)) dir += forward;
			if(pressed(options.hotkeys.turnLeft)) dir += -right;
			if(pressed(options.hotkeys.turnRight)) dir += right;
			if(pressed(options.hotkeys.moveUp)) dir += up;
			if(pressed(options.hotkeys.moveDown)) dir += -up;
			// Absolute ("look at" agnostic) helicopter-like movement
			if(pressed(options.hotkeys.cameraForward)) dir += -cameraForward;
			if(pressed(options.hotkeys.cameraBackward)) dir += cameraForward;
			if(pressed(options.hotkeys.cameraUp)) dir += cameraUp;
			if(pressed(options.hotkeys.cameraDown)) dir -= cameraUp;

			if(eventManager.keyPressed[KEY_I]) speed = 10.0f;
			if(eventManager.keyPressed[KEY_O]) speed = 100.0f;
			if(eventManager.keyPressed[KEY_P]) speed = 1000.0f;

			float factor = 1.0f;
			if(shiftPressed()) factor *= 2.0f;
			if(dir.lengthsqr>0.001f^^2) camera.position += dir.normalized * factor * speed * (dt.total!"hnsecs"*1e-7);
			if(state) camera.position.z=max(camera.position.z, state.current.getHeight(camera.position));
		}
		positionCamera();
		if(observing||options.debugHotkeys&&controller&&!controller.network){
			if(!shiftPressed() && !ctrlPressed()){
				if(state) foreach(_;0..keyDown[KEY_M]){
					if(mouse.target.type==TargetType.creature&&mouse.target.id){
						renderSide=state.current.movingObjectById!(side,()=>-1)(mouse.target.id,state.current);
						focusCamera(mouse.target.id);
					}
				}
				foreach(_;0..keyDown[KEY_N]){
					renderSide=ownRenderSide;
					camera.target=0;
				}
				void showMouse(){
					fpview.active=false;
					mouse.visible=true;
					info.hudVisible=true;
					info.minimapVisible=true;
					//if(!state) SDL_ShowCursor(SDL_ENABLE);
				}
				void hideMouse(){
					fpview.active=true;
					fpview.mouseFactor=0.25f;
					mouse.visible=false;
					info.hudVisible=false;
					info.minimapVisible=options.observerMinimap;
					//if(!state) SDL_ShowCursor(SDL_DISABLE);
				}
				void toggleMouse(){
					if(mouse.visible) hideMouse();
					else showMouse();
				}
				if(keyDown[KEY_B]) followView=true; // back to what the player sees (see applyPlayerView)
				if(keyDown[KEY_K]) showMouse();
				if(keyDown[KEY_L]) hideMouse();
				if(state) foreach(key;KEY_1..KEY_0+1){
					foreach(_;0..keyDown[key]){
						int index=key==KEY_0?9:key-KEY_1;
						int slot=state.canonicalSlotOrder(index);
						int wizard=0<=slot&&slot<state.slots.length?state.slots[slot].wizard:0;
						if(camera.target==wizard){
							if(wizard==0) toggleMouse();
							wizard=0;
						}
						renderSide=state.current.isValidTarget(wizard,TargetType.creature)?state.slots[slot].controlledSide:ownRenderSide;
						if(camera.target!=wizard) focusCamera(wizard);
					}
				}
			}
		}
	}

	void stateTestControl()in{
		assert(!!state);
	}do{
		//auto ostate=state.current;
		auto ostate=state.committed;
		void resimulate(){
			if(state.committedFrame!=-1){
				auto currentFrame=state.currentFrame;
				state.rollback();
				state.simulateTo(currentFrame);
			}
		}
		updateCameraTarget();
		static void applyToMoving(alias f,B)(ObjectState!B state,Camera camera,Target target){
			static void perform(T)(ref T obj,ObjectState!B state){ f(obj,state); }
			if(camera.target==0){
				if(!state.isValidTarget(target.id,target.type)) target=Target.init;
				if(target.type.among(TargetType.none,TargetType.terrain))
					state.eachMoving!perform(state);
				else if(target.type==TargetType.creature)
					state.movingObjectById!(perform,(){})(target.id,state);
			}else state.movingObjectById!(perform,(){})(camera.target,state);
		}
		static void depleteMana(B)(ref MovingObject!B obj,ObjectState!B state){
			obj.creatureStats.mana=0.0f;
		}
		if(!shiftPressed() && !ctrlPressed()){
			//foreach(_;0..keyDown[KEY_A]) applyToMoving!depleteMana(ostate,camera,mouse.target);
			foreach(_;0..keyDown[KEY_PERIOD]){ applyToMoving!kill(ostate,camera,mouse.target); resimulate(); }
			foreach(_;0..keyDown[KEY_J]){ applyToMoving!stun(ostate,camera,mouse.target); resimulate(); }
			static void catapultRandomly(B)(ref MovingObject!B object,ObjectState!B state){
				import std.random;
				auto velocity=Vector3f(uniform!"[]"(-10.0f,10.0f), uniform!"[]"(-10.0f,10.0f), uniform!"[]"(10.0f,25.0f));
				//auto velocity=Vector3f(0.0f,0.0f,25.0f);
				object.catapult(-1,velocity,state);
			}
			foreach(_;0..keyDown[KEY_RSHIFT]){ applyToMoving!catapultRandomly(ostate,camera,mouse.target); resimulate(); }
			foreach(_;0..keyDown[KEY_RETURN]){ applyToMoving!immediateRevive(ostate,camera,mouse.target); resimulate(); }
			//foreach(_;0..keyDown[KEY_G]) applyToMoving!startFlying(ostate,camera,mouse.target);
			//foreach(_;0..keyDown[KEY_V]) applyToMoving!land(ostate,camera,mouse.target);
			/+if(!shiftPressed()) foreach(_;0..keyDown[KEY_SPACE]){
				//applyToMoving!startMeleeAttacking(ostate,camera,mouse.target);
				static void castingTest(B)(ref MovingObject!B object,ObjectState!B state){
					object.startCasting(3*updateFPS,true,state);
				}
				applyToMoving!castingTest(ostate,camera,mouse.target);
				/+if(camera.target){
					auto position=ostate.movingObjectById!((obj)=>obj.position,function Vector3f(){ return Vector3f.init; })(camera.target);
					destructionAnimation(position+Vector3f(0,0,5),ostate);
					//explosionAnimation(position+Vector3f(0,0,5),ostate);
				}+/
			}+/
		}
		foreach(_;0..keyDown[KEY_BACKSPACE]){
			if(ctrlPressed()){
				applyToMoving!fastRevive(ostate,camera,mouse.target);
				resimulate();
			}else if(!shiftPressed()){
				applyToMoving!revive(ostate,camera,mouse.target);
				resimulate();
			}
		}
		if(!isNaN(mouse.target.position.x)){
			foreach(_;0..keyDown[KEY_T]){
				auto tile=ostate.map.getTile(mouse.target.position+5.0f);
				ostate.removeLandVertex(tile.i,tile.j);
			}
			foreach(_;0..keyDown[KEY_Y]){
				auto tile=ostate.map.getTile(mouse.target.position+5.0f);
				ostate.restoreLandVertex(tile.i,tile.j);
			}
		}
		// TODO: enabling the following destroys ESDF controls. Template-related compiler bug?
		/+if(eventManager.keyPressed[KEY_UP] && !eventManager.keyPressed[KEY_DOWN]){
			applyToMoving!startMovingForward(ostate,camera,mouse.target);
		}else if(eventManager.keyPressed[KEY_DOWN] && !eventManager.keyPressed[KEY_UP]){
			applyToMoving!startMovingBackward(ostate,camera,mouse.target);
		}else applyToMoving!stopMovement(ostate,camera,mouse.target);
		if(eventManager.keyPressed[KEY_LEFT] && !eventManager.keyPressed[KEY_RIGHT]){
			applyToMoving!startTurningLeft(ostate,camera,mouse.target);
		}else if(eventManager.keyPressed[KEY_RIGHT] && !eventManager.keyPressed[KEY_LEFT]){
			applyToMoving!startTurningRight(ostate,camera,mouse.target);
		}else applyToMoving!stopTurning(ostate,camera,mouse.target);+/


		if(!shiftPressed() && !ctrlPressed()){
			foreach(_;0..keyDown[KEY_U]) renderer.showHitboxes=true;
			foreach(_;0..keyDown[KEY_I]) renderer.showHitboxes=false;

			//foreach(_;0..keyDown[KEY_H]) state.commit();
			//foreach(_;0..keyDown[KEY_B]) state.rollback();

			foreach(_;0..keyDown[KEY_COMMA]) if(audio) audio.switchTheme(cast(Theme)((audio.currentTheme+1)%Theme.max));
		}

		/+if(camera.target){
			auto creatures=creatureSpells[options.god];
			static immutable hotkeys=[KEY_Q,KEY_Q,KEY_W,KEY_R,KEY_T,KEY_A,KEY_Z,KEY_X,KEY_C,KEY_V,KEY_SPACE];
			if(!shiftPressed() && !ctrlPressed()){
				if(creatures.length)
				foreach(_;0..keyDown[hotkeys[0]]){
					auto id=spawn(camera.target,creatures[0],0,ostate,false);
					ostate.addToSelection(renderSide,id);
				}
			}
			if(shiftPressed() && !ctrlPressed()){
				foreach(i;1..min(hotkeys.length,creatures.length)){
					foreach(_;0..keyDown[hotkeys[i]]){
						auto id=spawn(camera.target,creatures[i],0,ostate,false);
						ostate.addToSelection(renderSide,id);
					}
				}
			}
		}+/
		if(keyDown[KEY_F10] && ctrlPressed() && shiftPressed()){
			SacrificeBoneMesh.hideSxmdSeams=!SacrificeBoneMesh.hideSxmdSeams;
			writeln("SXMD seam triangles: ",SacrificeBoneMesh.hideSxmdSeams ? "HIDDEN" : "VISIBLE");
			keyDown[KEY_F10]=0;
		}
	}

	// scale of the image in the window: fits the window (--scale-to-fit) or --scale; the viewport (Scene.screenScaling) and the
	// transformation of the mouse (info.screenScaling, info.xOffset, info.yOffset) use the same value
	void updateScreenScaling(){
		auto scaling=options.scaleToFit?min(float(eventManager.windowWidth)/width,float(eventManager.windowHeight)/height):options.scale;
		screenScaling=super.screenScaling=scaling;
	}
	// as Scene.prepareViewport, but with the offsets of the image in the window computed with signed numbers: without
	// --scale-to-fit, the image can be larger than the window (eventManager.windowWidth is unsigned, so the image was moved out
	// of the window, the screen was black)
	override void prepareViewport(Framebuffer b=null,bool move=false){
		if(b||!move) return super.prepareViewport(b,move);
		glEnable(GL_SCISSOR_TEST);
		int width=cast(int)(this.width*screenScaling), height=cast(int)(this.height*screenScaling);
		int windowWidth=cast(int)eventManager.windowWidth, windowHeight=cast(int)eventManager.windowHeight;
		int xOffset=centerViewport?(windowWidth-width)/2:0;
		int yOffset=centerViewport?(windowHeight-height)/2:windowHeight-height;
		glScissor(xOffset,yOffset,width,height);
		glViewport(xOffset,yOffset,width,height);
		if(environment) glClearColor(environment.backgroundColor.r,environment.backgroundColor.g,environment.backgroundColor.b,0.0f);
	}
	// --scale changed in Engine Options, or the resolution in Graphics Options: the window gets the size of the image at that scale (as
	// when sacengine starts), once the slider is no longer dragged (the window changing under the mouse would move the slider)
	float windowScale=float.nan; // (--scale of the window's size)
	bool windowSizeOutdated=false; // (the resolution has changed)
	void updateWindowScale(){
		import std.math: isNaN;
		if(isNaN(windowScale)) windowScale=options.scale; // (the window was made with this size)
		if(options.scale==windowScale&&!windowSizeOutdated||eventManager.mouseButtonPressed[MB_LEFT]) return;
		auto resolutionChanged=windowSizeOutdated;
		windowScale=options.scale;
		windowSizeOutdated=false;
		auto window=DagonBackend.app.window;
		auto newWidth=max(1,cast(int)(width*options.scale)), newHeight=max(1,cast(int)(height*options.scale));
		if(DagonBackend.isFullscreen){
			if(resolutionChanged){
				DagonBackend.setFullscreenResolution(newWidth,newHeight);
				checkingWindowSize=true;
				windowSizeCheckEnd=MonoTime.currTime+500.msecs;
			}
			return;
		}
		if(SDL_GetWindowFlags(window)&SDL_WINDOW_MAXIMIZED) return;
		if(resolutionChanged) DagonBackend.resizeWindowAroundCenter(newWidth,newHeight);
		else SDL_SetWindowSize(window,newWidth,newHeight);
		checkingWindowSize=true;
		windowSizeCheckEnd=MonoTime.currTime+500.msecs;
	}
	// The window manager can give the window another size than the one asked for (e.g. a tiled window keeps its size). SDL does
	// not always notice (X11, seen with SDL 2.0.10 to 2.26.5: it reports the size asked for until the window is resized again),
	// so for a moment the size is taken from the window itself, then SDL gets that size if it still has another one.
	bool checkingWindowSize=false;
	MonoTime windowSizeCheckEnd;
	void checkWindowSize(){
		if(!checkingWindowSize) return;
		int actualWidth,actualHeight;
		if(!DagonBackend.actualWindowSize(actualWidth,actualHeight)){
			checkingWindowSize=false;
			return;
		}
		eventManager.windowWidth=actualWidth;
		eventManager.windowHeight=actualHeight;
		if(MonoTime.currTime<windowSizeCheckEnd) return;
		checkingWindowSize=false;
		if(DagonBackend.isFullscreen) return;
		auto window=DagonBackend.app.window;
		int sdlWidth,sdlHeight;
		SDL_GetWindowSize(window,&sdlWidth,&sdlHeight);
		if(sdlWidth!=actualWidth||sdlHeight!=actualHeight) SDL_SetWindowSize(window,actualWidth,actualHeight);
	}

	// the light of the lava on what is near it belongs to the dynamic lights (in the original, it only lights its own shore)
	void updateLavaGlow(){
		enum strength=2.0f; // (at the lava, about as much as the other dynamic lights)
		auto map=options.enableLights&&state?state.current.map:null;
		auto glow=map?map.lavaGlow:null;
		deferredEnvPass.landGlowTexture=glow?glow.tex:0;
		if(!glow) return;
		deferredEnvPass.landGlowColor=map.lavaGlowColor*strength;
		deferredEnvPass.landGlowHeight=map.lavaGlowHeight;
	}

	override void onViewUpdate(Duration dt){
		camera.width=width;
		camera.height=height;
		updateWindowScale();
		checkWindowSize();
		setListenerMuted(options.muteWhenInactive&&!DagonBackend.hasFocus); // (as Sacrifice.exe 0x40b080)
		info.windowWidth=eventManager.windowWidth;
		info.windowHeight=eventManager.windowHeight;
		centerViewport=options.centerViewport;
		info.centerViewport=centerViewport;
		info.hudScaling=info.height/480.0f;
		updateScreenScaling();
		// NTT mode takes priority if both modes are requested.
		if(options.enableLights) dynamicLighting.update!DagonBackend(this);
		updateLavaGlow();
		super.onViewUpdate(dt);
	}

	void updateHUD(Duration dt){
		hudSoulFrame+=1;
		if(hudSoulFrame>=renderer.sacSoul.numFrames*updateAnimFactor)
			hudSoulFrame=0;
		info.activeChatMessages.update();
	}

	final void pause(){ if(controller) controller.pause(); }
	final void unpause(){ if(controller) controller.unpause(); }

	util.Array!(bool delegate()) logicCallbacks; // TODO: use interface instead?
	void addLogicCallback(bool delegate() dg){
		logicCallbacks~=dg;
	}
	void updateLogicCallbacks(){
		foreach(ref dg;logicCallbacks.data){
			if(dg && !dg())
				dg=null;
		}
		auto nonNull=logicCallbacks.data.filter!(dg=>!!dg);
		auto num=walkLength(nonNull);
		copy(nonNull,logicCallbacks.data[0..num]);
		logicCallbacks.length=num;
	}

	final bool observing(){
		if(options.observer||camera.target==0||controller&&controller.controlledSlot==-1||!state) return true;
		return !playing;
	}
	// whether the wizard of the player is still in the game (false: the player can only observe)
	final bool playing(){
		if(!controller||!state) return true;
		int slot=controller.controlledSlot;
		if(slot==-1) return false;
		int wizard=0<=slot&&slot<state.slots.length?state.slots[slot].wizard:0;
		if(!wizard||!state.current.isValidTarget(wizard)) return false;
		auto network=controller.network;
		// hack to allow chat between surrender and disappearance of wizard
		// TODO: track surrendering in controller?
		if(network&&!network.players[network.me].allowedToControlState) return false;
		return true;
	}
	// the side the scene is rendered for if no other wizard is watched
	final int ownRenderSide(){ return controller&&playing?controller.controlledSide:-1; }
	bool wasPlaying=true;
	// a player who becomes an observer sees everything, as other observers
	void updateRenderSide(){
		if(!controller||!state||controller.controlledSlot==-1) return;
		bool isPlaying=playing;
		if(isPlaying==wasPlaying) return;
		wasPlaying=isPlaying;
		if(renderSide==(isPlaying?-1:controller.controlledSide)) renderSide=ownRenderSide;
	}

	override void onLogicsUpdate(Duration dt){
		assert(dt==1.seconds/60);
		updateHUD(dt);
		if(!state) mouse.frame+=1;

		if(state) updateAdvisorCinematics();
		if(state&&camera.target&&replayIsRegular){
			if(auto wizard=state.current.getWizard(camera.target))
				stateAdvisorHelpSpeech(wizard);
		}
	}

	struct AdvisorCooldowns{
		enum buildingUnderAttackCooldownFrames=5*updateFPS;
		int buildingUnderAttackCooldown=-1;
		enum buildingInRuinCooldownFrames=1*updateFPS;
		int buildingInRuinCooldown=-1;
		enum allManalithsDestroyedCooldownFrames=1*updateFPS;
		int allManalithsDestroyedCooldown=-1;
		enum creaturesUnderAttackCooldownFrames=15*updateFPS;
		int creaturesUnderAttackCooldown=-1;
		enum wizardUnderAttackCooldownFrames=15*updateFPS;
		int wizardUnderAttackCooldown=-1;
		enum lowOnHealthCooldownFrames=5*updateFPS;
		int lowOnHealthCooldown=-1;
		enum lowOnManaCooldownFrames=5*updateFPS;
		int lowOnManaCooldown=-1;
		enum creaturesAreDyingCooldownFrames=5*updateFPS;
		int creaturesAreDyingCooldown=-1;
		enum allManahoarsSlaughteredCooldownFrames=5*updateFPS;
		int allManahoarsSlaughteredCooldown=-1;
		enum enemyWizardApproachingAltarCooldownFrames=15*updateFPS;
		int enemyWizardApproachingAltarCooldown=-1;
		enum enemySightedCooldownFrames=10*updateFPS;
		int enemySightedCooldown=-1;
		static assert(updateFPS%2==0);
		enum altarBeingDesecratedCooldownFrames=updateFPS/2;
		int altarBeingDesecratedCooldown=-1;
		int lastCinematicsFrame=-1;
	}
	AdvisorCooldowns advisorCooldowns;

	// original (0x472b80): the advisor is silent during cinematics, and does not report afterwards what happened in them
	private void updateAdvisorCinematics(){
		if(!state.current.trig.cinematics) return;
		advisorCooldowns.lastCinematicsFrame=state.current.frame;
		if(audio) audio.dropQueuedAdvisorSounds();
	}
	private bool advisorReports(int trigger,int cooldownFrames){
		return trigger>advisorCooldowns.lastCinematicsFrame&&trigger<=int.max-cooldownFrames&&trigger+cooldownFrames>=state.current.frame;
	}

	private void manalithDestroyedImpl(B)(WizardInfo!B* wizard){
		auto trigger=wizard.lastManalithDestroyedFrame;
		int cooldown=advisorCooldowns.allManalithsDestroyedCooldown;
		scope(exit) advisorCooldowns.allManalithsDestroyedCooldown=cooldown;
		auto cooldownFrames=advisorCooldowns.allManalithsDestroyedCooldownFrames;
		if(advisorReports(trigger,cooldownFrames)){
			if(cooldown<state.current.frame){
				bool hasManalith=false;
				state.current.eachBuilding!((ref bldg,state,renderSide,hasManalith){
					if(bldg.side!=renderSide) return;
					if(bldg.isManalith) *hasManalith=true;
				})(state,renderSide,&hasManalith);
				if(hasManalith){
					with(AdvisorHelpSound) with(DialogPriority) with(advisorCooldowns)
						stateAdvisorHelpSpeechImpl(buildingInRuin,advisorImportant,buildingInRuinCooldown,buildingInRuinCooldownFrames,wizard.lastManalithDestroyedFrame);
					return;
				}
				if(audio) audio.queueDialogSound(AdvisorHelpSound.allManalithsDestroyed,DialogPriority.advisorCrucial);
			}
			cooldown=state.current.frame+cooldownFrames;
		}
	}

	private void manahoarSlaughteredImpl(B)(WizardInfo!B* wizard){
		auto trigger=wizard.lastManahoarKilledFrame;
		int cooldown=advisorCooldowns.allManahoarsSlaughteredCooldown;
		scope(exit) advisorCooldowns.allManahoarsSlaughteredCooldown=cooldown;
		auto cooldownFrames=advisorCooldowns.allManahoarsSlaughteredCooldownFrames;
		if(advisorReports(trigger,cooldownFrames)){
			if(cooldown<state.current.frame){
				bool hasManahoar=false;
				state.current.eachMovingOf!((ref obj,state,renderSide,hasManahoar){
					if(obj.side!=renderSide) return;
					if(obj.isAlive) *hasManahoar=true;
				})(SacObject!B.get(SpellTag.manahoar),state,renderSide,&hasManahoar);
				if(hasManahoar){
					with(AdvisorHelpSound) with(DialogPriority) with(advisorCooldowns)
						stateAdvisorHelpSpeechImpl(creaturesAreDying,advisorImportant,creaturesAreDyingCooldown,creaturesAreDyingCooldownFrames,wizard.lastManahoarKilledFrame);
					return;
				}
				if(audio) audio.queueDialogSound(AdvisorHelpSound.allManahoarsSlaughtered,DialogPriority.advisorCrucial);
			}
			cooldown=state.current.frame+cooldownFrames;
		}
	}

	private void stateAdvisorHelpSpeechImpl(AdvisorHelpSound sound,DialogPriority priority,ref int cooldown,int cooldownFrames,int trigger){
		if(advisorReports(trigger,cooldownFrames)){
			if(cooldown<state.current.frame){
				if(audio) audio.queueDialogSound(sound,priority);
			}
			cooldown=state.current.frame+cooldownFrames;
		}
	}

	void stateAdvisorHelpSpeech(B)(WizardInfo!B* wizard){
		if(!options.advisorHelpSpeech||state.current.trig.cinematics) return;
		with(AdvisorHelpSound) with(DialogPriority) with(advisorCooldowns){
			stateAdvisorHelpSpeechImpl(buildingUnderAttack,advisorCrucial,buildingUnderAttackCooldown,buildingUnderAttackCooldownFrames,wizard.lastBuildingDamageFrame);
			manalithDestroyedImpl(wizard);
			stateAdvisorHelpSpeechImpl(buildingInRuin,advisorImportant,buildingInRuinCooldown,buildingInRuinCooldownFrames,wizard.lastBuildingDestroyedFrame);
			stateAdvisorHelpSpeechImpl(creaturesUnderAttack,advisorImportant,creaturesUnderAttackCooldown,creaturesUnderAttackCooldownFrames,wizard.lastCreatureDamageFrame);
			stateAdvisorHelpSpeechImpl(wizardUnderAttack,advisorImportant,wizardUnderAttackCooldown,wizardUnderAttackCooldownFrames,wizard.lastWizardDamageFrame);
			stateAdvisorHelpSpeechImpl(lowOnHealth,advisorCrucial,lowOnHealthCooldown,lowOnHealthCooldownFrames,wizard.lastLowOnHealthFrame);
			stateAdvisorHelpSpeechImpl(lowOnMana,advisorImportant,lowOnManaCooldown,lowOnManaCooldownFrames,wizard.lastLowOnManaFrame);
			manahoarSlaughteredImpl(wizard);
			stateAdvisorHelpSpeechImpl(creaturesAreDying,advisorImportant,creaturesAreDyingCooldown,creaturesAreDyingCooldownFrames,wizard.lastCreatureKilledFrame);
			// TODO?: armyHasBeenSlaughtered
			stateAdvisorHelpSpeechImpl(enemySighted,advisorImportant,enemySightedCooldown,enemySightedCooldownFrames,state.current.lastEnemyAlertFrame(renderSide));
			// TODO? enemiesFallBeforeUs
			// TODO?: sacrificeComplete
			// TODO?: someoneSeeksAnAudience
			stateAdvisorHelpSpeechImpl(enemyWizardApproachingAltar,advisorCrucial,enemyWizardApproachingAltarCooldown,enemyWizardApproachingAltarCooldownFrames,wizard.lastAltarApproachFrame);
			stateAdvisorHelpSpeechImpl(altarBeingDesecrated,advisorCrucial,altarBeingDesecratedCooldown,altarBeingDesecratedCooldownFrames,wizard.lastAltarDesecratedFrame);
			// TODO?: desecrationInterrupted
		}
	}

	struct TriggerCameraStart{
		bool valid=false;
		TriggerCamera record;
		Vector3f origin=Vector3f(0.0f,0.0f,0.0f);
		Vector3f focus=Vector3f(0.0f,0.0f,0.0f);
	}
	TriggerCameraStart[32] triggerCameraStarts;
	int triggerCameraStartCursor=0;
	bool triggerCameraLocalActive=false;
	bool triggerCameraRevisionValid=false;
	TriggerCamera triggerCameraLocalRecord;
	Vector3f triggerCameraOriginStart=Vector3f(0.0f,0.0f,0.0f);
	Vector3f triggerCameraFocusStart=Vector3f(0.0f,0.0f,0.0f);
	Vector3f triggerCameraCurrentOrigin=Vector3f(0.0f,0.0f,0.0f);
	Vector3f triggerCameraCurrentFocus=Vector3f(0.0f,0.0f,0.0f);
	bool triggerCameraPoseValid=false;
	Camera triggerCameraSaved;
	bool triggerCameraSavedValid=false;
	bool triggerCameraZoomRevisionValid=false;
	uint triggerCameraSeenZoomRevision=0;
	float triggerCameraSeenZoom=0.125f;
	float triggerCameraSavedTargetZoom=0.125f;
	bool triggerCameraSavedTargetZoomValid=false;

	TriggerCameraStart* findTriggerCameraStart(TriggerCamera record){
		foreach(ref entry;triggerCameraStarts)
			if(entry.valid&&entry.record==record) return &entry;
		return null;
	}
	TriggerCameraStart* storeTriggerCameraStart(TriggerCamera record,Vector3f origin,Vector3f focus){
		if(auto old=findTriggerCameraStart(record)) return old;
		auto entry=&triggerCameraStarts[triggerCameraStartCursor%triggerCameraStarts.length];
		triggerCameraStartCursor=(triggerCameraStartCursor+1)%triggerCameraStarts.length;
		*entry=TriggerCameraStart(true,record,origin,focus);
		return entry;
	}
	static bool sameTriggerCameraOrigin(TriggerCamera lhs,TriggerCamera rhs){
		return lhs.originValid==rhs.originValid&&lhs.originEnd==rhs.originEnd&&lhs.originTarget==rhs.originTarget&&
			lhs.originStartTick==rhs.originStartTick&&lhs.originDuration==rhs.originDuration;
	}
	static bool sameTriggerCameraFocus(TriggerCamera lhs,TriggerCamera rhs){
		return lhs.focusValid==rhs.focusValid&&lhs.focusEnd==rhs.focusEnd&&lhs.focusTarget==rhs.focusTarget&&
			lhs.focusStartTick==rhs.focusStartTick&&lhs.focusDuration==rhs.focusDuration;
	}
	struct TriggerCameraTargetInfo{
		Vector3f position=Vector3f(0.0f,0.0f,0.0f);
		Vector3f focus=Vector3f(0.0f,0.0f,0.0f);
		float radius=0.0f;
		float height=0.0f;
	}
	static Vector3f triggerCameraMovingFocus(ref MovingObject!DagonBackend object){
		import animations:AnimationState;
		auto sacObject=object.sacObject;
		if(sacObject.isSaxs&&sacObject.saxsi.saxs.hitboxBones.length){
			Vector3f sum=Vector3f(0.0f,0.0f,0.0f);
			int count=0;
			foreach(boneIndex;sacObject.saxsi.saxs.hitboxBones){
				auto lower=Vector3f(float.max,float.max,float.max);
				auto upper=Vector3f(-float.max,-float.max,-float.max);
				foreach(vertex;sacObject.saxsi.saxs.bones[boneIndex].hitbox){
					foreach(i;0..3){
						lower[i]=min(lower[i],vertex[i]);
						upper[i]=max(upper[i],vertex[i]);
					}
				}
				sum+=0.5f*(lower+upper);
				++count;
			}
			return object.position+sum*(object.scale/count);
		}
		auto hitbox=sacObject.largeHitbox(Quaternionf.identity(),object.scale,AnimationState.stance1,0);
		return object.position+0.5f*(hitbox[0]+hitbox[1]);
	}
	static TriggerCameraTargetInfo movingTriggerCameraTargetInfo(ref MovingObject!DagonBackend object){
		import animations:AnimationState;
		TriggerCameraTargetInfo result;
		result.position=object.position;
		result.focus=triggerCameraMovingFocus(object);
		auto hitbox=object.sacObject.largeHitbox(Quaternionf.identity(),object.scale,AnimationState.stance1,0);
		auto size=hitbox[1]-hitbox[0];
		auto halfSize=0.5f*size;
		result.radius=1.0f+sqrt(halfSize.x*halfSize.x+halfSize.y*halfSize.y);
		result.height=0.9f*size.z;
		return result;
	}
	static void accumulateTriggerCameraBuildingBounds(T)(ref T objects,int index,Vector3f center,float* radius,float* height){
		auto hitbox=objects.relativeHitbox(index);
		auto size=hitbox[1]-hitbox[0];
		auto halfSize=0.5f*size;
		auto offset=objects.positions[index]-center;
		auto candidate=sqrt(offset.x*offset.x+offset.y*offset.y)+sqrt(halfSize.x*halfSize.x+halfSize.y*halfSize.y);
		*radius=max(*radius,candidate);
		*height=max(*height,hitbox[1].z);
	}
	static TriggerCameraTargetInfo buildingTriggerCameraTargetInfo(ref Building!DagonBackend building,ObjectState!DagonBackend state){
		TriggerCameraTargetInfo result;
		result.position=building.position(state);
		foreach(cid;building.componentIds.data)
			state.staticObjectReadById!(accumulateTriggerCameraBuildingBounds,function void(){ assert(0); })(cid,result.position,&result.radius,&result.height);
		result.focus=result.position+Vector3f(0.0f,0.0f,0.5f*result.height);
		return result;
	}
	// (the trigger camera looks at the base component of a building, not the building; original: 0x44e020)
	static TriggerCameraTargetInfo staticTriggerCameraTargetInfo(T)(ref T objects,int index){
		TriggerCameraTargetInfo result;
		result.position=objects.positions[index];
		Vector3f sum=Vector3f(0.0f,0.0f,0.0f);
		int count=0;
		foreach(hitbox;objects.sacObject.hitboxes(objects.rotations[index],objects.scales[index])){
			sum+=0.5f*(hitbox[0]+hitbox[1]);
			++count;
		}
		result.focus=result.position+(count?(1.0f/count)*sum:sum);
		auto hitbox=objects.relativeHitbox(index);
		auto size=hitbox[1]-hitbox[0];
		auto halfSize=0.5f*size;
		result.radius=1.0f+sqrt(halfSize.x*halfSize.x+halfSize.y*halfSize.y);
		result.height=0.9f*size.z;
		return result;
	}
	TriggerCameraTargetInfo getTriggerCameraTargetInfo(int target){
		if(state.current.isValidBuilding(target))
			return state.current.buildingById!(buildingTriggerCameraTargetInfo,function TriggerCameraTargetInfo(){ assert(0); })(target,state.current);
		if(state.current.isValidTarget(target,TargetType.building))
			return state.current.staticObjectReadById!(staticTriggerCameraTargetInfo,function TriggerCameraTargetInfo(){ assert(0); })(target);
		return state.current.movingObjectById!(movingTriggerCameraTargetInfo,function TriggerCameraTargetInfo(){ assert(0); })(target);
	}
	Vector3f resolveTriggerCameraFocusTarget(int target,Vector3f fallback){
		if(target&&state.current.isValidTarget(target)) return getTriggerCameraTargetInfo(target).focus;
		return fallback;
	}
	float triggerCameraTerrainClearance(Vector3f position){
		return max(position.z,state.current.getHeight(position)+0.5f);
	}
	static float triggerCameraHorizontalCurve(float zoom){
		return 1.0f+zoom*(3.0f+zoom*(3.0f+zoom));
	}
	static float triggerCameraVerticalCurve(float zoom){
		return 0.9f+zoom*(0.75f+zoom*(1.8f-0.45f*zoom));
	}
	// Retail cinematic UpdateWindowPos supplies focus-derived angles, not target orientation.
	static float triggerCameraOriginFacing(Vector3f referenceFocus,Vector3f targetPosition){
		auto direction=referenceFocus-targetPosition;
		if(direction.x==0.0f&&direction.y==0.0f) return 0.0f;
		return atan2(-direction.x,direction.y);
	}
	Vector3f resolveTriggerCameraOriginTarget(int target,Vector3f fallback,Vector3f referenceFocus){
		if(!target||!state.current.isValidTarget(target)){
			fallback.z=triggerCameraTerrainClearance(fallback);
			return fallback;
		}
		auto info=getTriggerCameraTargetInfo(target);
		// original: views from a creature and the ordinary camera are computed in the same way (0x47fca0), so there is no jump between them
		if(target==camera.target&&state.current.isValidTarget(target,TargetType.creature))
			return ordinaryCameraPose(-radtodeg(triggerCameraOriginFacing(referenceFocus,info.position)))[0];
		auto zoom=camera.zoom;
		auto horizontalCurve=triggerCameraHorizontalCurve(zoom);
		auto verticalCurve=triggerCameraVerticalCurve(zoom);
		auto distance=info.radius*horizontalCurve;
		auto vertical=info.height*verticalCurve;
		auto facing=triggerCameraOriginFacing(referenceFocus,info.position);
		Vector3f origin=info.position+Vector3f(distance*sin(facing),-distance*cos(facing),vertical);
		auto targetAbove=info.position.z-state.current.getHeight(info.position);
		auto originAbove=origin.z-state.current.getHeight(origin);
		auto relative=originAbove-targetAbove;
		auto clamped=max(0.75f*vertical,min(relative,1.25f*vertical));
		origin.z+=clamped-relative;
		return origin;
	}
	Vector3f inferTriggerCameraFocus(){
		// Retail SetFocus(0,0,0) uses the ordinary camera position plus 50 forward units.
		return camera.position-50.0f*fpview.camera.worldTrans.forward;
	}
	static bool triggerCameraUseOrdinaryView(bool poseValid,TriggerCamera record,int target){
		// Before an authored pose, a target-relative origin-only command restates the entry view.
		return !poseValid&&!record.focusValid&&(!record.originValid||(target!=0&&record.originTarget==target));
	}
	static Vector3f triggerCameraOriginTransitionStart(bool poseValid,Vector3f currentPosition,Vector3f evaluatedPosition){
		// SetOrigin starts from the camera matrix's current translation, which look-at updates.
		return poseValid?currentPosition:evaluatedPosition;
	}
	static float triggerCameraTransitionFraction(int startTick,int duration,int tick){
		if(duration<=0) return tick<startTick?0.0f:1.0f;
		if(tick<=startTick) return 0.0f;
		if(tick>=startTick+duration) return 1.0f;
		auto fraction=cast(float)(tick-startTick)/duration;
		return fraction*(0.3f+fraction*(2.1f-1.4f*fraction));
	}
	static Vector3f interpolateTriggerCamera(Vector3f start,Vector3f end,int startTick,int duration,int tick){
		auto fraction=triggerCameraTransitionFraction(startTick,duration,tick);
		return start+fraction*(end-start);
	}
	void evaluateTriggerCamera(TriggerCamera record,Vector3f originStart,Vector3f focusStart,int tick,out Vector3f origin,out Vector3f focus){
		origin=originStart;
		focus=focusStart;
		auto referenceFocus=triggerCameraPoseValid?triggerCameraCurrentFocus:focusStart;
		auto focusEnd=record.focusEnd;
		if(record.focusValid){
			focusEnd=resolveTriggerCameraFocusTarget(record.focusTarget,record.focusEnd);
			if(record.focusDuration<=0&&tick>=record.focusStartTick)
				referenceFocus=focusEnd;
		}
		if(record.originValid){
			auto end=resolveTriggerCameraOriginTarget(record.originTarget,record.originEnd,referenceFocus);
			origin=interpolateTriggerCamera(originStart,end,record.originStartTick,record.originDuration,tick);
		}else{
			origin=resolveTriggerCameraOriginTarget(camera.target,originStart,referenceFocus);
		}
		origin.z=triggerCameraTerrainClearance(origin);
		if(record.focusValid)
			focus=interpolateTriggerCamera(focusStart,focusEnd,record.focusStartTick,record.focusDuration,tick);
	}
	void updateTriggerCameraZoomTarget(TriggerCamera record){
		if(triggerCameraZoomRevisionValid&&triggerCameraSeenZoomRevision==record.zoomRevision&&triggerCameraSeenZoom==record.zoom) return;
		if(record.zoomRevision==0){
			if(triggerCameraSavedTargetZoomValid){
				camera.targetZoom=triggerCameraSavedTargetZoom;
				triggerCameraSavedTargetZoomValid=false;
			}
		}else{
			if(!triggerCameraSavedTargetZoomValid){
				triggerCameraSavedTargetZoom=camera.targetZoom;
				triggerCameraSavedTargetZoomValid=true;
			}
			camera.targetZoom=record.zoom;
		}
		triggerCameraSeenZoomRevision=record.zoomRevision;
		triggerCameraSeenZoom=record.zoom;
		triggerCameraZoomRevisionValid=true;
	}
	// At the end of cinematics the camera flies back to the wizard, looking at the wizard (original: 0x47f2c0). If the scene was seen from
	// the wizard, the view keeps its direction instead (0x480190).
	bool triggerCameraReturning=false;
	Vector3f triggerCameraReturnStart=Vector3f(0.0f,0.0f,0.0f);
	int triggerCameraReturnTick=0,triggerCameraReturnDuration=0;
	void startTriggerCameraReturn(){
		triggerCameraReturning=false;
		if(!triggerCameraPoseValid||!camera.target||!state.current.isValidTarget(camera.target,TargetType.creature)) return;
		if(!triggerCameraLocalRecord.originValid||triggerCameraLocalRecord.originTarget==camera.target){
			auto delta=triggerCameraCurrentFocus-triggerCameraCurrentOrigin;
			camera.turn=radtodeg(atan2(delta.x,delta.y));
			camera.pitch=-90.0f+radtodeg(atan2(-delta.z,delta.xy.length)-ordinaryCameraPose(camera.turn)[1]);
			// (do not turn behind the wizard because the wizard has turned during the cinematics)
			camera.centering=false;
			camera.lastTargetFacing=state.current.movingObjectById!((ref obj)=>obj.creatureState.facing,function float(){ assert(0); })(camera.target);
			return;
		}
		auto position=state.current.movingObjectById!((ref obj)=>obj.position,function Vector3f(){ assert(0); })(camera.target);
		auto distance=(triggerCameraCurrentOrigin-position).length;
		triggerCameraReturnStart=triggerCameraCurrentOrigin;
		triggerCameraReturnTick=state.current.trig.tick;
		triggerCameraReturnDuration=cast(int)(max(0.2f,min(0.002f*distance,1.0f))*updateFPS);
		triggerCameraReturning=true;
	}
	void updateTriggerCameraReturn(){ // after the normal camera has been updated
		if(!triggerCameraReturning) return;
		auto tick=state.current.trig.tick;
		if(!camera.target||!state.current.isValidTarget(camera.target,TargetType.creature)||tick<triggerCameraReturnTick||tick>=triggerCameraReturnTick+triggerCameraReturnDuration){
			triggerCameraReturning=false;
			return;
		}
		auto normal=camera;
		camera.position=interpolateTriggerCamera(triggerCameraReturnStart,camera.position,triggerCameraReturnTick,triggerCameraReturnDuration,tick);
		camera.position.z=triggerCameraTerrainClearance(camera.position);
		auto delta=getTriggerCameraTargetInfo(camera.target).focus-camera.position;
		camera.turn=radtodeg(atan2(delta.x,delta.y));
		camera.pitch=-90.0f;
		camera.pitchOffset=radtodeg(atan2(-delta.z,delta.xy.length));
		camera.roll=0.0f;
		positionFPCamera();
		camera=normal;
	}
	bool updateTriggerCamera(){
		if(!state) return false;
		auto record=state.current.trig.camera;
		updateTriggerCameraZoomTarget(record);
		if(!record.active){
			if(triggerCameraLocalActive){
				auto zoom=camera.zoom;
				auto targetZoom=camera.targetZoom;
				if(triggerCameraSavedValid){
					camera=triggerCameraSaved;
					camera.zoom=zoom;
					camera.targetZoom=targetZoom;
					camera.width=width;
					camera.height=height;
				}
				startTriggerCameraReturn();
				triggerCameraLocalActive=false;
				triggerCameraSavedValid=false;
				triggerCameraRevisionValid=false;
				triggerCameraPoseValid=false;
				positionCamera();
			}
			return false;
		}
		if(!triggerCameraLocalActive){
			triggerCameraSaved=camera;
			triggerCameraSavedValid=true;
			triggerCameraLocalActive=true;
			triggerCameraRevisionValid=false;
			triggerCameraPoseValid=false;
			triggerCameraReturning=false;
		}
		updateCameraZoom();
		if(triggerCameraUseOrdinaryView(triggerCameraPoseValid,record,camera.target)){
			positionCamera();
			return true;
		}
		if(!triggerCameraRevisionValid||triggerCameraLocalRecord!=record){
			if(auto cached=findTriggerCameraStart(record)){
				triggerCameraOriginStart=cached.origin;
				triggerCameraFocusStart=cached.focus;
			}else{
				auto hadRecord=triggerCameraRevisionValid;
				auto originChanged=!hadRecord||!sameTriggerCameraOrigin(triggerCameraLocalRecord,record);
				auto focusChanged=!hadRecord||!sameTriggerCameraFocus(triggerCameraLocalRecord,record);
				Vector3f oldOrigin,oldFocus;
				if(hadRecord&&triggerCameraPoseValid){
					evaluateTriggerCamera(triggerCameraLocalRecord,triggerCameraOriginStart,triggerCameraFocusStart,state.current.trig.tick,oldOrigin,oldFocus);
				}else{
					oldOrigin=camera.position;
					oldFocus=inferTriggerCameraFocus();
				}
				if(originChanged)
					triggerCameraOriginStart=triggerCameraOriginTransitionStart(triggerCameraPoseValid,triggerCameraCurrentOrigin,oldOrigin);
				if(focusChanged) triggerCameraFocusStart=oldFocus;
				storeTriggerCameraStart(record,triggerCameraOriginStart,triggerCameraFocusStart);
			}
			triggerCameraLocalRecord=record;
			triggerCameraRevisionValid=true;
		}
		Vector3f origin,focus; // (the current focus is still needed to compute the new one)
		evaluateTriggerCamera(record,triggerCameraOriginStart,triggerCameraFocusStart,state.current.trig.tick,origin,focus);
		triggerCameraCurrentOrigin=origin;
		triggerCameraCurrentFocus=focus;
		triggerCameraPoseValid=true;
		camera.position=triggerCameraCurrentOrigin;
		auto delta=triggerCameraCurrentFocus-triggerCameraCurrentOrigin;
		camera.turn=radtodeg(atan2(delta.x,delta.y));
		camera.pitch=-90.0f;
		camera.pitchOffset=radtodeg(atan2(-delta.z,delta.xy.length));
		camera.roll=0.0f;
		positionFPCamera();
		return true;
	}

	struct TriggerShakeLocal{
		bool valid=false;
		int id=0;
		int side=-1;
		int startTick=0;
		Vector3f position=Vector3f(0.0f,0.0f,0.0f);
		int intensity=0;
	}
	TriggerShakeLocal[64] triggerShakeLocals;
	int triggerShakeLocalCursor=0;
	int triggerShakeCandidate(ref TriggerShake event){
		foreach(ref local;triggerShakeLocals)
			if(local.valid&&local.id==event.id&&local.side==event.side&&local.startTick==event.startTick&&local.position==event.position)
				return local.intensity;
		auto distance=(event.position-camera.position).length;
		int intensity=distance<140.0f?cast(int)(65536.0f*16.0f*(140.0f-distance)/140.0f):0;
		auto local=&triggerShakeLocals[triggerShakeLocalCursor%triggerShakeLocals.length];
		triggerShakeLocalCursor=(triggerShakeLocalCursor+1)%triggerShakeLocals.length;
		*local=TriggerShakeLocal(true,event.id,event.side,event.startTick,event.position,intensity);
		return intensity;
	}
	Vector2f getTriggerViewportDisplacement(){
		if(!state) return Vector2f(0.0f,0.0f);
		auto tick=state.current.trig.tick;
		int intensity=0,previousTick=0;
		bool haveEvent=false;
		foreach(ref event;state.current.trig.shakes){
			if(event.side!=-1&&event.side!=renderSide) continue;
			if(event.startTick>tick) continue;
			auto candidate=triggerShakeCandidate(event);
			if(haveEvent) intensity=max(0,intensity-8738*max(0,event.startTick-previousTick));
			intensity=max(intensity,candidate);
			previousTick=event.startTick;
			haveEvent=true;
		}
		if(haveEvent) intensity=max(0,intensity-8738*max(0,tick-previousTick));
		auto amplitude=(intensity+0x8000)>>16;
		if(amplitude==0) return Vector2f(0.0f,0.0f);
		import std.random: uniform;
		Vector2f result;
		result.x=cast(float)((uniform(0,32768)-0x4000)*amplitude>>14);
		result.y=cast(float)((uniform(0,32768)-0x4000)*amplitude>>14);
		return result;
	}
	Matrix4f triggerUnshakenProjection;
	bool triggerProjectionValid=false;
	void updateTriggerProjection(){
		if(!triggerProjectionValid){
			triggerUnshakenProjection=rc3d.projectionMatrix;
			triggerProjectionValid=true;
		}
		rc3d.projectionMatrix=triggerUnshakenProjection;
		auto displacement=getTriggerViewportDisplacement();
		if(displacement.x==0.0f&&displacement.y==0.0f) return;
		auto offset=Vector3f(2.0f*displacement.x/width,-2.0f*displacement.y/height,0.0f);
		rc3d.projectionMatrix=translationMatrix(offset)*triggerUnshakenProjection;
	}

	bool gameEnded=false;

	// Victory/defeat form of the original (Sacrifice.exe). When the result of a player is set (0x4717d0: victory, or defeat,
	// surrender, drop), the form of the game mode is opened in the same frame for the local player (0x451d10): network games
	// losn/winr, other games lose/winc (vtable +0xc/+0x10 of the game mode). Without network the game is paused while it is
	// open (0x451c70). Its handler is 0x450f70: the picture plays the defeat/victory theme when the form is opened; OK and
	// Restart fade the screen and the volume out (1/60 per 1/60 s), then leave the game (the original returns to its menu,
	// sacengine has none) or start it again (the original loads the mission again); Observe closes the form and tells everybody that the player is now an observer.
	// sacengine adds Resume Game to the victory forms (SacForm.victory): closes the form, the player goes on playing (and chatting);
	// Exit in the game menu then leaves the game as OK does. Network games also have Restart, in all of these forms and in the game menu
	// once the game is over for the player: it starts again when all players have chosen this (see Network.requestRestart)
	bool endFormOpen=false;
	char[4] endFormAction=0; // "__ko" or "ttsr" once it was clicked (only the first click counts, 0x4dcda0)
	float screenFade=0.0f; // black over the screen (0x4d5db8)
	static bool isEndForm(char[4] tag){ return !!tag.among("cniw","rniw","esol","nsol"); }
	bool showEndForm(){
		return controller&&controller.controlledSide!=-1&&!controller.playback&&!options.observer;
	}
	void openEndForm(bool victory){
		bool network=controller&&controller.network&&!campaignActive; // (campaign: with Restart, also if others play, see campaignRepeats)
		closeTriggerAskForm();
		triggerAskFormOpen=false;
		forms.length=0;
		formsReplaced();
		bool vote=restartByVote();
		auto form=victory?sacFormInstance(SacForm!DagonBackend.victory(network,vote)):
			vote?sacFormInstance(SacForm!DagonBackend.networkDefeat()):sacFormInstance!DagonBackend(network?"nsol":"esol");
		foreach(ref element;form.elements.data){
			switch(element.id){
				case "magl": element.enabled=canLoadGame(); break; // load game
				case "ttsr": if(!vote) element.enabled=canRestartGame&&canRestartGame(); break; // (see updateRestartButton)
				default: break;
			}
		}
		forms~=.move(form);
		updateRestartButton();
		endFormOpen=true;
		endFormAction=0;
		enableMenu();
		// if(!network) pause();
	}
	void closeEndForm(){
		if(!endFormOpen) return;
		endFormOpen=false;
		if(forms.length&&isEndForm(forms[$-1].sacForm.tag)){
			forms.length=forms.length-1;
			formsReplaced();
		}
		if(!forms.length) disableMenu();
	}
	void endFormElementClicked(char[4] id){
		if(endFormAction!="\0\0\0\0") return;
		switch(id){
			case "__ko": // (another player in a mission of a campaign waits for the next one, Exit in the game menu leaves)
				if(campaignGuest&&mainMenuActions.leaveGame) waitForNextMission();
				else endFormAction=id;
				break;
			case "ttsr":
				if(restartByVote()) controller.network.requestRestart(controller); // (the form stays open)
				else endFormAction=id;
				break;
			case "magl": openLoadForm(); break;
			case "mmus": openSummary(); break;
			case "vsbo": observeAfterDefeat(); break;
			case "lcnc": closeEndForm(); break; // resume (after a victory)
			default: break;
		}
	}
	// Summary of the original (form summ, Sacrifice.exe 0x470f80), opened by the victory and defeat forms of network games: numbers of
	// all players on three pages (combat, souls, structures), changed with << and >>. The game goes on, so they keep changing (the
	// original updates them every 32 ticks). Close goes back to the victory or defeat form
	static struct SummaryPage{
		char[4] title;
		char[4][] columns; // (texts summ.FLDR)
		string[] members; // (of SummaryRow)
	}
	private static immutable SummaryPage[3] summaryPages=[
		SummaryPage("1ntb",["1mcm","2mcm","3mcm"],["kills","banishments","maxLevel"]),
		SummaryPage("2ntb",["1osm","2osm","3osm"],["creaturesSummoned","soulsHarvested","soulsControlled"]),
		SummaryPage("3ntb",["1tsm","2tsm","3tsm","4tsm"],["manalithsCreated","shrinesCreated","manalithsDestroyed","shrinesDestroyed"]),
	];
	int summaryPage=0;
	@property bool summaryOpen(){ return !mainMenuOpen&&forms.length>1&&forms[$-1].sacForm.tag=="mmus"; }
	void openSummary(){
		if(!state) return;
		auto rows=summaryRows(state.current);
		forms~=sacFormInstance(SacForm!DagonBackend.summary(to!int(rows.length)));
		formsReplaced();
		summaryPage=0;
		updateSummary();
	}
	void summaryElementClicked(char[4] id){
		switch(id){
			case "verp": summaryPage=max(summaryPage-1,0); break;
			case "txen": summaryPage=min(summaryPage+1,to!int(summaryPages.length)-1); break;
			case "__ko":
				forms.length=forms.length-1;
				formsReplaced();
				return;
			default: return;
		}
		updateSummary();
	}
	private static int summaryValue(ref SummaryRow row,string member){
		switch(member){
			static foreach(name;__traits(allMembers,SummaryRow)){
				static if(is(typeof(__traits(getMember,row,name)):int)) case name: return __traits(getMember,row,name);
			}
			default: assert(0);
		}
	}
	void updateSummary(){
		if(!summaryOpen||!state) return;
		auto rows=summaryRows(state.current);
		auto page=&summaryPages[summaryPage];
		static void setText(ref ElementState element,scope const(char)[] text){
			element.visible=!!text.length; // (an empty text would be the one of the form)
			if(element.textInput.data!=text) setElementText(element,text);
		}
		foreach(ref element;forms[$-1].elements.data){
			switch(element.id){
				case "verp": setText(element,"<<"); element.enabled=summaryPage>0; continue;
				case "txen": setText(element,">>"); element.enabled=summaryPage+1<summaryPages.length; continue;
				case "doms": setText(element,formTexts.get(page.title,"")); continue;
				default: break;
			}
			if(element.type!=.form.ElementType.text||element.id[2..4]!="ms") continue;
			auto row=SacForm!DagonBackend.synchronizationRowIndex(element.id[0]), column=element.id[1]-'1';
			if(element.id[0]=='0'){
				setText(element,column<page.columns.length?formTexts.get(page.columns[column],""):null);
			}else if(row>=rows.length){
				setText(element,null);
			}else if(column==-1){
				setText(element,shortenedFormText(getShownSideName(rows[row].side,state.current),SacForm!DagonBackend.summaryNameWidth,FormFont.largeTitle));
			}else if(column<page.members.length){
				import std.format: sformat;
				char[16] buffer;
				setText(element,sformat(buffer[],"%d",summaryValue(rows[row],page.members[column])));
			}else setText(element,null);
		}
		if(!forms[$-1].activeElement.enabled){ // (the button of the first or last page: the keyboard goes on with Close)
			auto index=forms[$-1].defaultIndex;
			if(index!=-1) forms[$-1].activeIndex=index;
		}
	}
	// network games (not missions of a campaign, they have their own Restart): the players vote on a restart
	bool restartByVote(){
		return controller&&controller.network&&!controller.network.hostDropped&&showEndForm()&&!state.current.trig.campaign;
	}
	// Restart in the topmost form: shows how many players want it, e.g. "Restart (1/2)", disabled once this player has chosen it
	void updateRestartButton(){
		if(!forms.length||!forms[$-1].sacForm.tag.among("rniw","nsol","unmg")||!controller||!controller.network) return;
		foreach(ref element;forms[$-1].elements.data){
			if(element.id!="ttsr") continue;
			auto network=controller.network;
			element.enabled=restartByVote()&&!network.players[network.me].wantsRestart;
			int votes,total;
			network.countRestartVotes(votes,total);
			import std.format: sformat;
			char[ElementState.maxTextInputLength] buffer;
			const(char)[] text;
			if(votes&&total>1) text=sformat(buffer[],"%s (%d/%d)",formTexts.get("ttsr","Restart"),votes,total);
			if(element.textInput.data!=text) setElementText(element,text); // (empty: the text of the form)
		}
	}
	void waitForNextMission(){
		closeEndForm();
		if(followCampaign()) return;
		controller.network.sidechannelChatMessage(ChatMessageType.network,translated("Campaign"),translated("Waiting for the next mission..."),controller); // (only shown here)
	}
	// Observe (losn): the player keeps watching the game, everybody is told (plob, "<name> is now observing.")
	// (sent as observer chat, outside of the game state: the host checks it and puts in the name of the player)
	void observeAfterDefeat(){
		closeEndForm();
		if(!controller||!controller.network) return;
		auto network=controller.network;
		if(!network.players[network.me].settings.observerChat) return; // (the host would refuse it)
		auto name=network.players[network.me].settings.name;
		if(!name.length) name="Anonymous";
		auto text="is now observing."; // (sent to the others)
		auto chatMessage=makeChatMessage!DagonBackend(controller.controlledSlot,-1,ChatMessageType.observer,name,text,state.current.frame);
		controller.addCommand(Command!DagonBackend(-1,move(chatMessage)));
	}
	float testCampaignFormTime=0.0f;
	void updateEndForm(Duration dt){
		if(options.testCampaign.length&&endFormOpen&&endFormAction=="\0\0\0\0"&&campaignActive&&state.current.isVictorious(controller.controlledSide)){
			testCampaignFormTime+=dt.total!"hnsecs"*1e-7f;
			if(testCampaignFormTime>=5.0f) endFormAction="__ko"; // (--test-campaign: OK by itself)
		}
		if(endFormAction=="\0\0\0\0") return;
		screenFade=min(1.0f,screenFade+dt.total!"hnsecs"*1e-7f); // (Sacrifice.exe 0x407d00: step 1/60 per 1/60 s)
		setListenerGain(1.0f-screenFade); // (the volume is (1-fade)·volume)
		if(screenFade<1.0f) return;
		auto action=endFormAction;
		endFormAction=0;
		if(action=="ttsr"){
			if(mainMenuActions.campaignHasLobby&&mainMenuActions.campaignHasLobby()){
				campaignRepeats=true;
				leaveGame();
			}else restartGame();
			return;
		}
		campaignContinues=missionWon();
		leaveGame(); // (as the original: back to the main menu; a game from the command line quits)
	}
	bool delegate() canRestartGame=null;
	void delegate() restartGameCallback=null; // new game (state and controller) from the same game initialization, see Lobby.restart
	void restartGame(){
		if(internet&&mainMenuActions.leaveInternetGame) mainMenuActions.leaveInternetGame(internet); // (the recording of the server ends)
		if(controller&&controller.network){ // (the other players have decided when, so anything can be open)
			closeTriggerAskForm();
			triggerAskFormOpen=false;
			forms.length=0;
			formsReplaced();
			disableMenu();
			info.activeChatMessages=typeof(info.activeChatMessages).init;
		}
		closeEndForm();
		endFormAction=0;
		gameEnded=false;
		advisorCooldowns=AdvisorCooldowns.init;
		screenFade=0.0f;
		setListenerGain(1.0f);
		if(audio) audio.restartTheme(Theme.normal);
		restartGameCallback();
	}

	FlashLimiter flashLimiter;
	void updateFlashLimiter(){
		if(!flashLimiter||flashLimiter.enabled==options.reduceFlashing) return;
		flashLimiter.enabled=options.reduceFlashing;
		flashLimiter.reset();
	}
	GammaFilter gammaFilter;
	enum defaultGamma=1.3f; // (the original's default, as the image without correction)
	// apply the graphics settings that the Options screens change (Defaults)
	void applyGraphicsOptions(){
		antiAliasing.enabled=options.enableAntialiasing;
		if(state) renderer.setFog(options.enableFog);
		WorldTexture.filter=options.textureFilter;
		updateGamma();
		updateFlashLimiter();
		// (Engine Options)
		updateProjection(); // (--scale: by onViewUpdate)
		renderer.setFreetypeFonts(options.freetypeFonts);
		renderer.setPixelPerfectForms(options.pixelPerfectForms);
		setupMapEnvironment();
		if(state) state.current.map.setMapBottom(options.enableMapBottom);
		setShadowMapResolution(options.shadowMapResolution);
		glow.enabled=options.enableGlow;
		glow.brightness=options.glowBrightness;
		ssao.enabled=options.enableSSAO;
		deferredEnvPass.enableNttLighting=options.enableNttLighting;
		if(!options.enableLights) dynamicLighting.clear();
		DagonBackend.formFilter=cast(.FormFilter)options.formFilter;
		if(state){
			if(options.captureMouse) DagonBackend.captureMouse();
			else if(!DagonBackend.isFullscreen) DagonBackend.releaseMouse();
		}
	}
	// projection of the 3D view with the aspect distortion (--aspect-distortion; as Scene's constructor)
	void updateProjection(){
		aspectDistortion=options.aspectDistortion;
		rc3d.projectionMatrix=perspectiveMatrix(62.0f,cast(float)width/cast(float)height*aspectDistortion,0.1f,10000.0f);
		if(triggerProjectionValid) triggerUnshakenProjection=rc3d.projectionMatrix;
	}
	// resolution of the shadow maps (--shadow-map-resolution): the depth texture of the cascades gets the new size
	void setShadowMapResolution(int resolution){
		shadowMapResolution=resolution;
		if(!shadowMap||shadowMap.size==resolution) return;
		shadowMap.size=resolution;
		GLint savedFramebuffer;
		glGetIntegerv(GL_FRAMEBUFFER_BINDING,&savedFramebuffer);
		glBindTexture(GL_TEXTURE_2D_ARRAY,shadowMap.depthTexture);
		glTexImage3D(GL_TEXTURE_2D_ARRAY,0,GL_DEPTH_COMPONENT24,resolution,resolution,3,0,GL_DEPTH_COMPONENT,GL_FLOAT,null);
		glBindTexture(GL_TEXTURE_2D_ARRAY,0);
		foreach(GLint i;0..cast(GLint)shadowMap.framebuffer.length){
			glBindFramebuffer(GL_FRAMEBUFFER,shadowMap.framebuffer[i]);
			glFramebufferTextureLayer(GL_FRAMEBUFFER,GL_DEPTH_ATTACHMENT,shadowMap.depthTexture,0,i);
		}
		glBindFramebuffer(GL_FRAMEBUFFER,savedFramebuffer);
	}
	void updateGamma(){
		if(!gammaFilter) return;
		gammaFilter.exponent=defaultGamma/max(0.1f,options.gamma);
		import std.math: abs;
		gammaFilter.enabled=abs(gammaFilter.exponent-1.0f)>1e-4f;
	}
	override void onUpdate(Duration dt){
		if(gammaFilter) gammaFilter.inputBuffer=null; // (the filter before it can change, e.g. antialiasing; it is set again when it renders)
		if(flashLimiter) flashLimiter.inputBuffer=null;
		auto fpSw=frameprof.timer();
		scope(exit) frameprof.reportRenderedFrame(dt,fpSw.peek);
		frameprof.beginLogicFrame();
		updateInternet();
		updateLan();
		updateSaveGame();
		if(leaveGamePending){
			if(!waitsForHostRole){
				leaveGamePending=false;
				hostReturnTime=MonoTime.init;
				leaveGameNow();
			}
		}
		//writeln(DagonBackend.getTotalGPUMemory()," ",DagonBackend.getAvailableGPUMemory());
		//writeln(eventManager.fps);
		bool captured=triggerInputCaptured();
		if(!captured) replayControl();
		if(!mouse.menuMode&&!captured){
			if(observing) observerControl(dt);
			if(options.debugHotkeys&&state&&controller&&!controller.network&&!controller.playback) stateTestControl();
		}
		control(dt);
		frameprof.markLogic("control");
		if(!captured){
			auto oldCamera=camera;
			cameraControl(dt);
			if(camera.turn!=oldCamera.turn||camera.pitch!=oldCamera.pitch||camera.targetZoom!=oldCamera.targetZoom||camera.minimapZoom!=oldCamera.minimapZoom)
				followView=false;
		}
		updateLoadingScreen();
		updateLogicCallbacks();
		startMapTheme();
		if(state){
			if(controller&&controller.hasStarted){
				if(replayStarting) watchFirstPlayer();
				controller.updateMenuPause(gameMenuPauses());
				updateSpeechHistory(dt);
				frameprof.markLogic("misc");
				if(controller.replay&&controller.replay.lag) controller.replay.lag.watch(watchedSlot());
				controller.run(); // (the simulation steps and the network)
				updateAfterReplayJump();
				frameprof.markLogic("run");
				updateRenderSide();
				updateCampaign();
				if(controller.network&&controller.network.restartPending&&restartGameCallback&&!leaveGamePending&&endFormAction!="__ko")
					restartGame(); // (all players want it, this one has not chosen OK meanwhile)
				checkFrameTime(dt);
				if(!gameEnded){
					if(state.current.isVictorious(controller.controlledSide)){
						if(audio){
							audio.playThemeOnce(Theme.victory);
							audio.setNextTheme(Theme.normal);
						}
						gameEnded=true;
						if(showEndForm()&&campaignActive) mainMenuActions.campaignResult(MissionResult.victory);
						if(showEndForm()) openEndForm(true);
						testCampaignFormTime=0.0f;
					}else if(state.current.isDefeated(controller.controlledSide)){
						if(audio){
							audio.playThemeOnce(Theme.defeat);
							audio.setNextTheme(Theme.normal);
						}
						gameEnded=true;
						if(showEndForm()&&campaignActive) mainMenuActions.campaignResult(MissionResult.defeat);
						if(showEndForm()) openEndForm(false);
					}
				}
				updateEndForm(dt);
				updateRestartButton();
				updateSummary();
				updateDropped();
				if(audio){
					if(renderSide==-1){
						audio.switchTheme(Theme.normal);
					}else{
						auto wizard=state.current.getWizardForSide(renderSide);
						int smallestRitualFrame=int.max;
						bool victory=false;
						bool sacrificeTheme=false;
						foreach(ref ritual;state.current.obj.opaqueObjects.effects.rituals.data){
							if(ritual.stopped||!ritual.visualsStarted) continue;
							auto ritualPosition=state.current.staticObjectById!((ref obj)=>obj.position,()=>Vector3f.init)(ritual.shrine);
							sacrificeTheme|=(ritualPosition-camera.position).lengthsqr<70.0f^^2;
							if(ritual.type!=RitualType.desecrate) continue;
							if(!ritual.targetWizard) continue;
							if(smallestRitualFrame<=ritual.frame) continue;
							auto desecratedSide=ritual.shrine?state.current.staticObjectById!(side,()=>-1)(ritual.shrine,state.current):-1;
							if(ritual.side==renderSide) victory=true;
							else if(ritual.shrine&&desecratedSide==renderSide) victory=false;
							else continue;
							smallestRitualFrame=ritual.frame;
						}
						if(smallestRitualFrame<int.max){
							auto theme=victory?Theme.winning:Theme.losing;
							audio.switchTheme(theme);
							audio.setNextTheme(theme);
						}else{
							if(!sacrificeTheme&&wizard&&wizard.lastDamageFrame<=state.currentFrame&&state.current.frame<wizard.lastDamageFrame+120*updateFPS){
								import std.random;
								if(!audio.nextTheme.among(Theme.battle1,Theme.battle2,Theme.battle3,Theme.battle4,Theme.battle5))
									audio.switchTheme(uniform!"[]"(Theme.battle1,Theme.battle5));
								if(!audio.themeAfter.among(Theme.battle1,Theme.battle2,Theme.battle3,Theme.battle4,Theme.battle5))
									audio.setNextTheme(uniform!"[]"(Theme.battle1,Theme.battle5));
							}else if(sacrificeTheme||audio.currentTheme==Theme.sacrifice){
								auto theme=sacrificeTheme?Theme.sacrifice:Theme.normal;
								audio.switchTheme(theme);
								audio.setNextTheme(theme);
							}else audio.setNextTheme(Theme.normal);
						}
					}
				}
				/+if(options.testLag){
					if(controller.network){
						if(controller.network.isHost&&controller.network.playing){
							static bool delayed=false;
							if(!delayed){
								delayed=true;
								import core.thread;
								Thread.sleep(1.seconds);
								eventManager.update();
								eventManager.update();
							}
						}
					}
				}+/
			}//else state.step();
			// state.commit();
			frameprof.markLogic("themes");
			auto dtSeconds=cast(float)(dt.total!"hnsecs"*1e-7);
			info.triggerCinematicsAmount=advanceTriggerCinematics(info.triggerCinematicsAmount,state.current.trig.cinematics,dtSeconds);
			if(!updateTriggerCamera()){
				updateCameraTarget();
				if(camera.target){
					auto targetFacing=state.current.movingObjectById!((obj)=>obj.creatureState.facing, function float(){ assert(0); })(camera.target);
					bool viewApplied=applyPlayerView();
					updateCameraPosition(dt,!viewApplied&&targetFacing!=camera.lastTargetFacing,viewApplied||mouse.dragging||mouse.rotating);
					camera.lastTargetFacing=targetFacing;
				}
				updateTriggerCameraReturn();
			}
		}
		foreach(sac;sacs.data){
			static totalTime=Duration.zero;
			totalTime+=dt;
			auto frame=(totalTime.total!"hnsecs"*1e-7)*animFPS;
			import animations;
			// if(sac.numFrames(cast(AnimationState)0)) sac.setFrame(cast(AnimationState)0,cast(size_t)(frame%sac.numFrames(cast(AnimationState)0))); // TODO: fix
		}
		frameprof.markLogic("camera");
		updateStartFade(dt);
		if(audio) audio.startFade=startFade;
		// the sounds of the map (e.g. the looping sounds of buildings) start once the map is shown, not while the loading screen is
		if(audio&&mapShown()){
			updateReplayAudio();
			audio.setGamePaused(controller&&controller.gamePaused,triggerQuestionPauses()); // (the sounds of the game pause with the game state)
			audio.update(dt,fpview.viewMatrix,state.current,renderSide);
		}
		else if(audio&&(state||lobbyVisible||mainMenuOpen)) audio.updateTheme(dt); // (lobby music, until it has faded out)
		frameprof.markLogic("audio");
		updateCursor(dt);
		updatePlayerCursor();
		shareView();
		updateTextCursor(dt);
		updateTriggerProjection();
		frameprof.markLogic("cursor");
		foreach(mod;activeMods) mod.update(this,dt);
		frameprof.markLogic("mods");
		super.onUpdate(dt);
		frameprof.markLogic("scene");
	}
	bool mouseTargetValid(Target target){
		if(mouse.status!=MouseStatus.icon||mouse.dragging) return true;
		if(!state) return false;
		import spells:SpelFlags;
		enum orderSpelFlags=SpelFlags.targetWizards|SpelFlags.targetCreatures|SpelFlags.targetCorpses|SpelFlags.targetStructures|SpelFlags.targetGround|AdditionalSpelFlags.targetSacrificed;
		auto otarget=OrderTarget(target);
		final switch(mouse.icon){
			case MouseIcon.guard: return isApplicable(orderSpelFlags,otarget.summarize(renderSide,state.current));
			case MouseIcon.attack: return isApplicable(orderSpelFlags,otarget.summarize(renderSide,state.current));
			case MouseIcon.move: return isApplicable(orderSpelFlags,otarget.summarize(renderSide,state.current));
			case MouseIcon.spell: return !!state.current.spellStatus!false(camera.target,mouse.spell,otarget).among(SpellStatus.ready,SpellStatus.mustBeNearBuilding,SpellStatus.mustBeNearEnemyAltar,SpellStatus.mustBeConnectedToConversion);
			case MouseIcon.ability: return state.current.abilityStatus!false(renderSide,mouse.spell,otarget)==SpellStatus.ready;
		}
	}
	void initializeMouse(){
		DagonBackend.hideMouse();
		mouse.x=info.width/2;
		mouse.y=info.height/2;
		fpview.oldMouseX=cast(int)mouse.x;
		fpview.oldMouseY=cast(int)mouse.y;
		eventManager.setMouse(info.xOffset+cast(int)(mouse.x*screenScaling), info.yOffset+cast(int)(mouse.y*screenScaling));
	}
	// mouse.x and mouse.y are only updated when a frame is rendered, so in gameControl they are those of the last frame
	Vector2f currentMousePosition(){
		return Vector2f(max(0,min((eventManager.mouseX-info.xOffset)/screenScaling,width)),
		                max(0,min((eventManager.mouseY-info.yOffset)/screenScaling,height)));
	}
	void updateMouse(){
		if(mouseCapturedForScale) return; // (see updateMouseCapturedForScale)
		bool resetMouse=false;
		if(options.captureMouse||DagonBackend.isFullscreen){
			if(eventManager.mouseX<info.xOffset) resetMouse=true;
			if(eventManager.mouseX>info.xOffset+cast(int)(width*screenScaling)) resetMouse=true;
			if(eventManager.mouseY<0) resetMouse=true;
			if(eventManager.mouseY>info.yOffset+cast(int)(height*screenScaling)) resetMouse=true;
		}
		auto position=currentMousePosition();
		mouse.x=position.x;
		mouse.y=position.y;
		if(resetMouse) eventManager.setMouse(info.xOffset+cast(int)(mouse.x*screenScaling), info.yOffset+cast(int)(mouse.y*screenScaling));
	}
	Target computeMouseTarget(){
		if(mouse.menuMode) return renderer.formTarget;
		if(mouse.onSpellbook) return renderer.spellbookTarget;
		if(mouse.onSelectionRoster) return renderer.selectionRosterTarget;
		if(mouse.onMinimap) return renderer.minimapTarget;
		frameprof.markLogic("cursor");
		auto information=gbuffer.getInformation(); // (waits for the GPU to have read the pixel in the last frame)
		frameprof.markLogic("pixelRead");
		if(!state) return Target.init;
		auto cur=state.current;
		if(information.x==1){
			Vector3f position=2560.0f*information.yz;
			if(!cur.isOnGround(position)) return Target.init;
			position.z=cur.getGroundHeight(position);
			return Target(TargetType.terrain,0,position,TargetLocation.scene);
		}else if(information.x==2){
			auto id=(cast(int)information.y)<<16|cast(int)information.z;
			if(!state.current.isValidTarget(id,TargetType.creature)&&!state.current.isValidTarget(id,TargetType.building)) return Target.init;
			static Target handle(B,T)(T obj,int renderSide,ObjectState!B state){
				enum isMoving=is(T==MovingObject!B);
				static if(isMoving) enum type=TargetType.creature;
				else enum type=TargetType.building;
				return Target(type,obj.id,obj.position,TargetLocation.scene);
			}
			return cur.objectById!handle(id,renderSide,cur);
		}else if(information.x==3){
			auto id=(cast(int)information.y)<<16|cast(int)information.z;
			if(!cur.isValidTarget(id,TargetType.soul)) return Target.init;
			return Target(TargetType.soul,id,cur.soulById!((soul)=>soul.position,function Vector3f(){ assert(0); })(id),TargetLocation.scene);
		}else return Target.init;
	}
	Target sceneTarget; // (what is exactly below the mouse, unlike mouse.target, which can still be the target from before)
	void updateMouseTarget(){
		if(mouse.menuMode){
			if(mouse.status==MouseStatus.xmenu) mouse.status=MouseStatus.standard;
			if(mouse.target.type==TargetType.formElement){
				auto formIndex=mouse.target.formIndex;
				auto elementIndex=mouse.target.elementIndex;
				if(formIndex>=forms.length||elementIndex>=forms[formIndex].elements.length) mouse.target=Target.init;
			}else mouse.target=Target.init;
		}
		if(!state) mouse.cachedTarget=Target.init; // (the game was left, its objects are gone)
		auto target=!state&&!mouse.menuMode?Target.init:mouse.status==MouseStatus.xmenu?mouse.target:computeMouseTarget();
		sceneTarget=target.location==TargetLocation.scene?target:Target.init;
		if(!mouse.menuMode){
			if(target.location==TargetLocation.scene)
				if(target.id!=0&&(!state||!state.current.isValidTarget(target.id,target.type)))
					target=Target.init;
		}
		auto targetValid=mouseTargetValid(target);
		static immutable importantTargets=[TargetType.creature,TargetType.soul];
		if(mouse.cachedTarget.id!=0&&!state.current.isValidTarget(mouse.cachedTarget.id,mouse.cachedTarget.type)) mouse.cachedTarget=Target.init;
		if((mouse.cachedTarget.location==TargetLocation.minimap)!=(target.location==TargetLocation.minimap)) mouse.cachedTarget=Target.init;
		if((mouse.cachedTarget.location==TargetLocation.scene)!=(target.location==TargetLocation.scene)) mouse.cachedTarget=Target.init;
		if(target.location.among(TargetLocation.scene,TargetLocation.minimap)){
			if((!targetValid||!importantTargets.canFind(target.type))&&!(target.location==TargetLocation.minimap&&target.type==TargetType.building)){
				auto delta=mouse.cachedTarget.location!=TargetLocation.minimap?mouse.targetCacheDelta:mouse.minimapTargetCacheDelta;
				// (inHitbox is about the frame drawn last around a target in the scene, it can still be set when the mouse is on the minimap)
				auto inHitbox=mouse.inHitbox&&mouse.cachedTarget.location==TargetLocation.scene;
				if(mouse.cachedTarget.type!=TargetType.none){
					if((inHitbox || abs(mouse.cachedTargetX-mouse.x)<delta &&
					    abs(mouse.cachedTargetY-mouse.y)<delta)&&
					   mouse.cachedTargetFrame+(inHitbox?2:1)*mouse.targetCacheDuration>state.current.frame){
						target=mouse.cachedTarget;
						targetValid=mouseTargetValid(target);
					}else mouse.cachedTarget=Target.init;
				}
			}else if(targetValid&&mouse.status!=MouseStatus.xmenu){
				mouse.cachedTarget=target;
				mouse.cachedTargetX=mouse.x;
				mouse.cachedTargetY=mouse.y;
				mouse.cachedTargetFrame=state.current.frame;
			}
		}
		static bool targetsEquiv(ref Target a,ref Target b){
			return (a.type==b.type||
			        a.type.among(TargetType.soulStat, TargetType.manaStat, TargetType.healthStat)
			        && b.type.among(TargetType.soulStat, TargetType.manaStat, TargetType.healthStat))
				&& a.id==b.id;
		}
		if(state) mouse.frame=state.current.frame;
		if(!targetsEquiv(mouse.target, target))
			mouse.targetUpdateFrame=mouse.frame;
		mouse.target=target;
		if(mouse.target.type==TargetType.spell)
			mouse.targetSpell=renderer.spellbookTargetSpell;
		if(mouse.target.type==TargetType.ability)
			mouse.targetSpell=renderer.selectionRosterTargetAbility;
		mouse.targetValid=targetValid;
		auto otarget=OrderTarget(target);
		if(target.type!=TargetType.none && targetValid && target.location==TargetLocation.scene){
			assert(!!state);
			auto summary=summarize!true(otarget,renderSide,state.current);
			with(Cursor)
				mouse.showFrame=targetValid && target.location==TargetLocation.scene &&
					!(summary&TargetFlags.corpse) &&
					((mouse.status.among(MouseStatus.standard,MouseStatus.rectangleSelect)&&!mouse.dragging &&
					  summary&(TargetFlags.soul|TargetFlags.creature|TargetFlags.wizard)) ||
					 (mouse.status==MouseStatus.icon&&!mouse.dragging&&!!target.type.among(TargetType.creature,TargetType.building,TargetType.soul)));
		}else mouse.showFrame=false;

	}
	// what the players see (see playerview.d)
	bool followView=true; // (observer) the camera moves as that of the player who is watched, until the observer turns it (B: again)
	private int watchedSlot(){ // (observer: slot of the player whose wizard the camera follows, -1: none)
		if(!state||!controller||!camera.target||!observing) return -1;
		foreach(i,ref slot;state.slots.data) if(slot.wizard==camera.target) return to!int(i);
		return -1;
	}
	// returns whether the camera follows the view of the player
	private bool applyPlayerView(){
		if(!followView) return false;
		auto slot=watchedSlot();
		InterpolatedView view;
		if(slot==-1||!controller.getView(slot,view)) return false;
		camera.turn=view.view.turn;
		camera.pitch=view.view.pitch;
		camera.zoom=camera.targetZoom=max(0.0f,min(view.view.zoom,1.0f));
		camera.minimapZoom=max(0.5f,min(view.view.minimapZoom,15.0f));
		if(view.view.spellbookTab<=SpellType.max) spellbookTab=cast(SpellType)view.view.spellbookTab;
		return true;
	}
	private enum viewSkyDistance=1000.0f;
	private Vector3f viewOrigin(){ return fpview.camera.position+fpview.camera.eyePosition; }
	// where the mouse of a player points, in the world (minimap: only x and y matter)
	private bool viewMousePosition(ref ViewMouse mouse,out Vector3f position){
		final switch(mouse.anchor){
			case ViewAnchor.none: return false;
			case ViewAnchor.world,ViewAnchor.minimap: position=mouse.position; return true;
			case ViewAnchor.object:
				if(!state.current.isValidTarget(mouse.id)) return false;
				position=viewObjectPosition(mouse.id)+mouse.position;
				return true;
			case ViewAnchor.direction: position=viewOrigin+mouse.position; return true;
			case ViewAnchor.selectionRoster: position=Vector3f(0.0f,0.5f*info.height,0.0f)+hudScaling*mouse.position; return true;
			case ViewAnchor.spellbook: position=Vector3f(0.0f,info.height,0.0f)+hudScaling*mouse.position; return true;
		}
	}
	private Vector3f viewObjectPosition(int id){
		if(state.current.isValidTarget(id,TargetType.soul)) return state.current.soulById!((ref soul)=>soul.position,()=>Vector3f(0.0f,0.0f,0.0f))(id);
		return state.current.objectReadById!((ref objects,i)=>objects.positions[i])(id);
	}
	private void updatePlayerCursor(){
		info.playerCursor.visible=false;
		auto slot=watchedSlot();
		InterpolatedView view;
		if(slot==-1||!controller.getView(slot,view)) return;
		alias Location=PlayerCursor!DagonBackend.Location;
		static Location location(ViewAnchor anchor){
			final switch(anchor) with(ViewAnchor){
				case none,world,object,direction: return Location.scene;
				case minimap: return Location.minimap;
				case selectionRoster,spellbook: return Location.screen;
			}
		}
		auto shown=&view.view.mouse;
		Vector3f position,nextPosition;
		auto valid=viewMousePosition(view.view.mouse,position), nextValid=viewMousePosition(view.nextMouse,nextPosition);
		if(valid&&nextValid&&location(view.view.mouse.anchor)==location(view.nextMouse.anchor))
			position+=view.fraction*(nextPosition-position);
		else if(view.fraction>=0.5f){
			valid=nextValid;
			position=nextPosition;
		}
		if(view.fraction>=0.5f) shown=&view.nextMouse;
		if(!valid) return;
		PlayerCursor!DagonBackend cursor;
		cursor.visible=true;
		cursor.location=location(shown.anchor);
		cursor.position=position;
		cursor.cursor=shown.cursor<=Cursor.max?cast(Cursor)shown.cursor:Cursor.normal;
		cursor.showIcon=1<=shown.icon&&shown.icon<=MouseIcon.max+1;
		if(cursor.showIcon) cursor.icon=cast(MouseIcon)(shown.icon-1);
		if(cursor.showIcon&&cursor.icon.among(MouseIcon.spell,MouseIcon.ability)){
			if(auto known=shown.spell in SacSpell!DagonBackend.spells) cursor.spell=*known; // (the tag can come from the network)
			if(!cursor.spell||!cursor.spell.icon) cursor.showIcon=false;
		}
		cursor.targetValid=shown.targetValid;
		cursor.side=state.slots[slot].controlledSide;
		info.playerCursor=cursor;
	}
	// where the mouse of this player points: always on the line from the camera through the mouse, at the distance of the target,
	// so that observers see it at the same place on the screen as this player if they have the same camera
	private ViewMouse ownViewMouse(){
		ViewMouse result;
		if(mouse.menuMode||!mouse.visible) return result;
		result.cursor=cast(ubyte)mouse.cursor;
		if(mouse.status==MouseStatus.icon&&!mouse.dragging){
			result.icon=cast(ubyte)(mouse.icon+1);
			result.targetValid=mouse.targetValid;
			if(mouse.icon.among(MouseIcon.spell,MouseIcon.ability)&&mouse.spell) result.spell=mouse.spell.tag;
		}
		final switch(mouse.loc){
			case MouseLocation.scene: break;
			case MouseLocation.minimap:
				result.anchor=ViewAnchor.minimap;
				result.position=renderer.minimapToWorld(Vector2f(mouse.x,mouse.y),info);
				return result;
			case MouseLocation.selectionRoster:
				result.anchor=ViewAnchor.selectionRoster;
				result.position=Vector3f(mouse.x,mouse.y-0.5f*info.height,0.0f)/hudScaling;
				return result;
			case MouseLocation.spellbook:
				result.anchor=ViewAnchor.spellbook;
				result.position=Vector3f(mouse.x,mouse.y-info.height,0.0f)/hudScaling;
				return result;
		}
		auto origin=viewOrigin;
		auto onScreen=Vector3f(2.0f*mouse.x/info.width-1.0f,1.0f-2.0f*mouse.y/info.height,0.5f);
		auto direction=(transform(fpview.camera.worldTrans,transform(rc3d.projectionMatrix.inverse,onScreen))-origin).normalized;
		auto target=mouse.status==MouseStatus.xmenu?Target.init:sceneTarget;
		float distance=float.nan;
		switch(target.type) with(TargetType){
			case terrain: distance=dot(target.position-origin,direction); break;
			case creature,building:
				if(!state.current.isValidTarget(target.id,target.type)) break;
				auto otarget=OrderTarget(target);
				auto hitbox=otarget.hitbox(state.current);
				distance=rayBoxIntersect(origin,direction,hitbox);
				if(distance==float.infinity) distance=dot(0.5f*(hitbox[0]+hitbox[1])-origin,direction);
				break;
			case soul:
				if(state.current.isValidTarget(target.id,soul)) distance=dot(viewObjectPosition(target.id)+Vector3f(0.0f,0.0f,1.0f)-origin,direction);
				break;
			default: break;
		}
		if(!(0.1f<distance&&distance<viewSkyDistance)){
			result.anchor=ViewAnchor.direction;
			result.position=viewSkyDistance*direction;
		}else if(target.type==TargetType.terrain){
			result.anchor=ViewAnchor.world;
			result.position=origin+distance*direction;
		}else{
			result.anchor=ViewAnchor.object;
			result.id=target.id;
			result.position=origin+distance*direction-viewObjectPosition(target.id);
		}
		return result;
	}
	// sends what this player sees to the others and adds it to the recording (--share-view)
	private void shareView(){
		if(!options.shareView||!state||!controller||!controller.viewDue()||observing||triggerCameraInputCaptured) return;
		if(state.slots[controller.controlledSlot].wizard!=camera.target) return;
		PlayerView view;
		view.turn=camera.turn;
		view.pitch=camera.pitch;
		view.zoom=camera.zoom;
		view.minimapZoom=camera.minimapZoom;
		view.spellbookTab=cast(ubyte)spellbookTab;
		view.mouse=ownViewMouse();
		controller.addView(view);
	}
	void animateTarget(Target target){
		switch(target.type){
			case TargetType.none: return;
			case TargetType.terrain: animateManalith(target.position, renderSide, state.current); break;
			case TargetType.creature, TargetType.building: animateManafount(target.position, state.current); break;
			case TargetType.soul: animateManahoar(target.position, renderSide, 30.0f, state.current); break;
			default: assert(target.location!=TargetLocation.scene); break;
		}
	}
	void addMouseSparkle(Vector2f position,int frame){
		if(frame>=SacCursor!DagonBackend.numSparkleFrames) return;
		auto size=options.cursorSize;
		float scale=size==-1?32*info.hudScaling:size;
		import std.random:uniform;
		auto offset=scale*Vector2f(uniform(-0.25f,0.25f),uniform(-0.25f,0.25f));
		info.mouseSparkles~=RenderInfo!DagonBackend.MouseSparkle(position.x+offset.x,position.y+offset.y,frame);
	}
	// sparkles behind the moving mouse, as in the original (Sacrifice.exe 0x406430, 0x406d80): in each game tick (1/60 s) in which
	// the mouse moves, a sparkle appears with a chance of 1/4 outside of the game (0x40abdc) and 1/2 in the X-menu (0x461858)
	long mouseSparkleRemainder=0; // (hnsecs times 60)
	Vector2f lastSparklePosition;
	bool hasLastSparklePosition=false;
	void updateMouseSparkles(Duration dt){
		mouseSparkleRemainder+=dt.total!"hnsecs"*60;
		enum tick=10_000_000L;
		auto allTicks=mouseSparkleRemainder/tick;
		if(allTicks<=0) return;
		mouseSparkleRemainder-=allTicks*tick;
		auto ticks=cast(int)min(allTicks,60);
		for(int i=0;i<info.mouseSparkles.length;){
			if((info.mouseSparkles[i].frame+=ticks)>=SacCursor!DagonBackend.numSparkleFrames){
				swap(info.mouseSparkles[i],info.mouseSparkles[$-1]);
				info.mouseSparkles.length=info.mouseSparkles.length-1;
			}else i++;
		}
		auto position=Vector2f(mouse.x,mouse.y), last=lastSparklePosition;
		auto moved=hasLastSparklePosition&&(position.x!=last.x||position.y!=last.y);
		lastSparklePosition=position;
		hasLastSparklePosition=true;
		int rarity=!state?4:mouse.status==MouseStatus.xmenu&&!mouse.dragging?2:0;
		if(!moved||!rarity) return;
		import std.random:uniform;
		foreach(i;0..ticks) // (distributed over the way of the mouse since the last update)
			if(uniform(0,rarity)==0)
				addMouseSparkle(last+(position-last)*(float(i)/ticks),ticks-i);
	}
	void updateCursor(Duration dt){
		updateMouseSparkles(dt);
		updateMouseTarget();
		auto otarget=OrderTarget(mouse.target);
		if(mouse.dragging) mouse.cursor=Cursor.drag;
		else if(!state) mouse.cursor=Cursor.normal;
		else final switch(mouse.status){
			case MouseStatus.standard:
				mouse.cursor=otarget.cursor(renderSide,false,state.current);
				break;
			case MouseStatus.xmenu:
				mouse.cursor=Cursor.normal;
				if(options.xmenu) updateXmenu();
				break;
			case MouseStatus.rectangleSelect:
				mouse.cursor=Cursor.rectangleSelect;
				break;
			case MouseStatus.icon:
				if(mouse.icon==MouseIcon.spell&&!renderer.spellbookVisible(state.current,info)){
					mouse.status=MouseStatus.standard;
					if(audio) audio.playSound("kabI");
					goto case MouseStatus.standard;
				}
				mouse.cursor=otarget.cursor(renderSide,true,state.current);
				break;
		}
	}
	override void startGBufferInformationDownload(){
		if(mouse.onMinimap) return;
		static int i=0;
		if(options.printFps && ((++i)%=2)==0) writeln(eventManager.fps);
		updateMouse();
		auto x=cast(int)(mouse.x+0.5f), y=cast(int)(height-1-mouse.y+0.5f);
		x=max(0,min(x,width-1));
		y=max(0,min(y,height-1));
		gbuffer.startInformationDownload(x,y);
	}

	bool displacementDirty=false;
	private bool hasDisplacement(){
		return (state.current.obj.opaqueObjects.permanentDisplacement.hash!=
		        state.current.obj.opaqueObjects.permanentDisplacement.emptyHash)||
			state.current.obj.opaqueObjects.effects.testDisplacements.length!=0||
			state.current.obj.opaqueObjects.effects.eruptCastings.length!=0||
			state.current.obj.opaqueObjects.effects.erupts.length!=0||
			state.current.obj.opaqueObjects.effects.quakes.length!=0;
	}
	override bool needTerrainDisplacement(){
		return state&&(displacementDirty||hasDisplacement());
	}
	override void displaceTerrain(){
		if(!state) return;
		bindPermanentDisplacement();
		permanentDisplacement(state.current.obj.opaqueObjects.permanentDisplacement.hash,
		                      state.current.obj.opaqueObjects.permanentDisplacement.displacement);
		unbindPermanentDisplacement();
		if(state.current.obj.opaqueObjects.effects.testDisplacements.length){
			bindTestDisplacement();
			foreach(ref td;state.current.obj.opaqueObjects.effects.testDisplacements.data){
				float time=float(td.frame)/updateFPS;
				testDisplacement(time);
			}
			unbindTestDisplacement();
		}
		if(state.current.obj.opaqueObjects.effects.eruptCastings.length||
		   state.current.obj.opaqueObjects.effects.erupts.length){
			bindEruptDisplacement();
			foreach(ref ec;state.current.obj.opaqueObjects.effects.eruptCastings.data){
				float time=float(ec.erupt.frame)/updateFPS;
				eruptDisplacement(ec.erupt.position.x,ec.erupt.position.y,time);
			}
			foreach(ref e;state.current.obj.opaqueObjects.effects.erupts.data){
				float time=float(e.frame)/updateFPS;
				eruptDisplacement(e.position.x,e.position.y,time);
			}
			unbindEruptDisplacement();
		}
		if(state.current.obj.opaqueObjects.effects.quakes.length){
			bindQuakeDisplacement();
			foreach(ref e;state.current.obj.opaqueObjects.effects.quakes.data){
				float time=float(e.frame)/updateFPS;
				quakeDisplacement(e.position.x,e.position.y,time);
			}
			unbindQuakeDisplacement();
		}
		displacementDirty=hasDisplacement();
	}

	AudioBackend!DagonBackend audio;
	void initializeAudio(){
		audio=New!(AudioBackend!DagonBackend)(options.volume,options.enableMusic?options.musicVolume:0.0f,options.soundVolume);
		// (no theme yet: the map music is started by startMapTheme once the map is visible; queued here, it would
		// start as soon as setTileset loads it, i.e. while the loading screen is still shown)
	}
	~this(){
		if(audio){
			Delete(audio);
			audio=null;
		}
	}
}

class SacApplication: SceneApplication{
	SacScene scene;
	this(Options options){
		auto width=cast(int)(options.width*options.scale);
		auto height=cast(int)(options.height*options.scale);
		super(width, height, options.detectResolution, options.resizableWindow, options.enableFullscreen, "SacEngine", []);
		if(options.detectResolution||options.width==0||options.height==0){
			options.width=this.width;
			options.height=this.height;
		}
		scene = New!SacScene(sceneManager, options);
		scene.load();
	}
	override void onUpdate(Duration dt){
		scene.update(dt);
	}
	override void onRender(){
		DagonBackend.renderFrame++;
		frameprof.beginRenderFrame();
		scope(exit) frameprof.markRender("scene");
		scene.updateWeatherEnvironment();
		scene.render();
	}
	override void endRender(){
		scope(exit) frameprof.markRender("swap");
		super.endRender();
	}
}

struct DagonBackend{
static:
	SacApplication app;
	@property SacScene scene(){
		if(!app) return null;
		return app.scene;
	}
	@property GameState!DagonBackend state(){
		if(!app) return null;
		if(!app.scene) return null;
		return app.scene.state;
	}
	@property Controller!DagonBackend controller(){
		if(!app) return null;
		if(!app.scene) return null;
		return app.scene.controller;
	}
	@property Network!DagonBackend network(){
		if(!app) return null;
		if(!app.scene) return null;
		if(!app.scene.controller) return null;
		return app.scene.controller.network;
	}
	void initialize(Options options){
		enforce(!app,"DagonBackend already initialized"); // TODO: fix?
		app = New!SacApplication(options);
		enforce(!!scene,"Scene missing");
		app.scene.initialize(options);
	}
	void addLogicCallback(bool delegate() dg){
		scene.addLogicCallback(dg);
	}
	void setState(GameState!DagonBackend state){
		scene.setState(state);
	}
	void setSlot(int slot){
		scene.renderSlot=slot;
	}
	void setLobbyNetwork(Network!DagonBackend network,int numSlots){
		scene.lobbyNetwork=network;
		scene.lobbyNumSlots=numSlots;
	}
	// lobby screen: shows the lobby and collects the actions of this player for it
	void showLobby(LobbyView view){ scene.showLobby(view); }
	void lobbyChat(scope const(char)[][] parts...){ scene.lobbyChat(parts); }
	bool internetWhisper(scope const(char)[] line){ return scene.internetWhisper(line); }
	void internetReport(scope const(char)[] line){ scene.internetReport(line); }
	void hideLobby(){ scene.hideLobby(); }
	void closeMainMenu(bool stopMusic=true){ scene.closeMainMenu(stopMusic); }
	// "Restart" in the defeat form: the application starts a new game from the same game initialization
	void setRestartGame(bool delegate() canRestart,void delegate() restart){
		scene.canRestartGame=canRestart;
		scene.restartGameCallback=restart;
	}
	void showLobbyClosed(LobbyClosed reason){ scene.showLobbyClosed(reason); }
	void setSaveActions(SaveActions actions){ scene.saveActions=actions; }
	// main menu (start screen), its actions are carried out by the application
	void openMainMenu(MainMenuActions actions){ scene.openMainMenu(actions); }
	void setReplayMenuActions(MainMenuActions actions){ scene.replayMenuActions=actions; } // (a replay from the command line)
	void startCampaign(SavedWiz saved){ scene.startCampaign(saved); } // (from the main menu, closes it)
	void setMainMenuJoinStatus(MainMenuJoinStatus status,string detail=null){ scene.setMainMenuJoinStatus(status,detail); }
	void startFailed(string detail){ scene.startFailed(detail); } // (main menu: back to it, the error is shown)
	ref lobbyActions(){ return scene.lobbyActions; }
	void focusCamera(int id,bool reset=true){
		scene.focusCamera(id,reset);
	}
	void setController(Controller!DagonBackend controller){
		scene.setController(controller);
	}
	void addObject(SacObject!DagonBackend obj,Vector3f position,Quaternionf rotation){
		scene.addObject(obj,position,rotation);
	}
	bool processEvents(){
		app.eventManager.update();
		app.processEvents();
		return app.eventManager.running;
	}
	void run(){
		if(!app) return;
		if(!app.scene) return;
		app.scene.start();
		app.run();
	}
	void pause(){ if(app&&app.scene) app.scene.pause(); }
	void unpause(){ if(app&&app.scene) app.scene.unpause(); }
	bool loadingScreenHoldsStart(){ return app&&app.scene&&app.scene.loadingScreenHoldsStart(); }
	void clearSidechannelMessages(){ if(app.scene) app.scene.info.activeChatMessages.clearSidechannelMessages(); }
	~this(){ Delete(app); }

	bool isFullscreen(){
		if(!app||!app.window) return false;
		return !!(SDL_GetWindowFlags(app.window) & (SDL_WINDOW_FULLSCREEN | SDL_WINDOW_FULLSCREEN_DESKTOP));
	}
	void grabFocus(){ SDL_RaiseWindow(app.window); }
	bool hasFocus(){ return !!(SDL_GetWindowFlags(app.window)&SDL_WINDOW_INPUT_FOCUS); }
	// the size of the window according to the X server (false: not X11, or not available)
	bool actualWindowSize(out int width,out int height){
		version(linux){
			import core.sys.posix.dlfcn;
			import core.stdc.config: c_ulong;
			alias XGetGeometry=extern(C) int function(void* display,c_ulong drawable,c_ulong* root,int* x,int* y,uint* width,uint* height,uint* borderWidth,uint* depth);
			static XGetGeometry getGeometry=null;
			static bool loaded=false;
			if(!loaded){
				loaded=true;
				if(auto libX11=dlopen("libX11.so.6",RTLD_LAZY)) getGeometry=cast(XGetGeometry)dlsym(libX11,"XGetGeometry");
			}
			if(!getGeometry) return false;
			union Info{
				SDL_SysWMinfo info;
				ubyte[256] padding; // (the struct is larger in newer versions of SDL)
			}
			Info wm;
			wm.padding[]=0;
			SDL_GetVersion(&wm.info.version_);
			if(SDL_GetWindowWMInfo(app.window,&wm.info)!=SDL_TRUE||wm.info.subsystem!=SDL_SYSWM_X11) return false;
			c_ulong root;
			int x,y;
			uint w,h,borderWidth,depth;
			if(!getGeometry(wm.info.info.x11.display,wm.info.info.x11.window,&root,&x,&y,&w,&h,&borderWidth,&depth)) return false;
			width=cast(int)w;
			height=cast(int)h;
			return true;
		}else return false;
	}
	void captureMouse(){ SDL_SetWindowGrab(app.window, SDL_TRUE); }
	bool isMouseCaptured(){ return !!SDL_GetWindowGrab(app.window); }
	void releaseMouse(){ SDL_SetWindowGrab(app.window, SDL_FALSE); }
	void showMouse(){ SDL_ShowCursor(SDL_DISABLE); }
	void hideMouse(){ SDL_ShowCursor(SDL_DISABLE); }
	int[2] screenResolution(){
		SDL_DisplayMode dm;
		SDL_GetCurrentDisplayMode(0,&dm);
		return [dm.w,dm.h];
	}
	int windowDisplay(){
		if(SDL_GetWindowDisplayIndex is null) return 0;
		return max(0,SDL_GetWindowDisplayIndex(app.window));
	}
	// the display gets this resolution, or the closest larger one that it has; if there is none, it stays as it is
	void setFullscreenResolution(int width,int height){
		if((SDL_GetWindowFlags(app.window)&SDL_WINDOW_FULLSCREEN_DESKTOP)==SDL_WINDOW_FULLSCREEN_DESKTOP) return;
		if(SDL_GetClosestDisplayMode is null||SDL_SetWindowDisplayMode is null) return;
		SDL_DisplayMode wanted,closest;
		wanted.w=width;
		wanted.h=height;
		if(!SDL_GetClosestDisplayMode(windowDisplay(),&wanted,&closest)) return;
		if(SDL_SetWindowDisplayMode(app.window,&closest)!=0){
			import std.stdio: stderr;
			import std.string: fromStringz;
			stderr.writeln("error: could not change the resolution of the display: ",SDL_GetError().fromStringz);
		}
	}
	// the window keeps its center, but moves so that it is on the screen (its top left corner, if it does not fit)
	void resizeWindowAroundCenter(int width,int height){
		auto window=app.window;
		if(SDL_GetWindowPosition is null||SDL_SetWindowPosition is null){ // (in the browser)
			SDL_SetWindowSize(window,width,height);
			return;
		}
		int x,y,oldWidth,oldHeight;
		SDL_GetWindowPosition(window,&x,&y);
		SDL_GetWindowSize(window,&oldWidth,&oldHeight);
		SDL_Rect area;
		auto display=windowDisplay(); // (before the size changes)
		auto areaKnown=SDL_GetDisplayUsableBounds!is null&&SDL_GetDisplayUsableBounds(display,&area)==0;
		int top,left,bottom,right;
		if(SDL_GetWindowBordersSize is null||SDL_GetWindowBordersSize(window,&top,&left,&bottom,&right)!=0) top=left=bottom=right=0;
		SDL_SetWindowSize(window,width,height);
		x+=(oldWidth-width)/2;
		y+=(oldHeight-height)/2;
		if(areaKnown){
			x=max(area.x+left,min(x,area.x+area.w-right-width));
			y=max(area.y+top,min(y,area.y+area.h-bottom-height));
		}
		SDL_SetWindowPosition(window,x,y);
	}
	int[2] globalMousePosition(){
		int[2] r;
		SDL_GetGlobalMouseState(&r[0],&r[1]);
		return r;
	}

	alias RenderContext=RenderingContext*;

	Matrix4f getModelViewProjectionMatrix(Vector3f position,Quaternionf rotation,float scale){ // TODO: compute this in the renderer?
		auto modelMatrix=translationMatrix(position)*rotation.toMatrix4x4*scaleMatrix(Vector3f(scale,scale,scale));
		auto modelViewMatrix=scene.rc3d.viewMatrix*modelMatrix;
		auto modelViewProjectionMatrix=scene.rc3d.projectionMatrix*modelViewMatrix;
		return modelViewProjectionMatrix;
	}

	Matrix4f getModelViewProjectionMatrix(Vector3f position,Quaternionf rotation){ // TODO: compute this in the renderer?
		auto modelMatrix=translationMatrix(position)*rotation.toMatrix4x4;
		auto modelViewMatrix=scene.rc3d.viewMatrix*modelMatrix;
		auto modelViewProjectionMatrix=scene.rc3d.projectionMatrix*modelViewMatrix;
		return modelViewProjectionMatrix;
	}
	Matrix4f getSpriteModelViewProjectionMatrix(Vector3f position){
		auto modelViewMatrix=scene.rc3d.viewMatrix*translationMatrix(position)*scene.rc3d.invViewRotationMatrix;
		auto modelViewProjectionMatrix=scene.rc3d.projectionMatrix*modelViewMatrix;
		return modelViewProjectionMatrix;
	}

	alias Texture=.Texture;
	alias Material=.GenericMaterial;
	alias MenuTunnelRenderer=.MenuTunnelRenderer;
	MenuTunnelRenderer makeMenuTunnelRenderer(){ return New!MenuTunnelRenderer(scene.assetManager); }
	alias MaterialBackend=.GenericMaterialBackend;
	alias Mesh=.Mesh;
	alias Mesh2D=.Mesh2D;
	alias ParticleInstance=.ParticleInstance;
	alias ParticleInstanceBuffer=.ParticleInstanceBuffer;
	alias ParticleTable=.ParticleTable;
	alias ParticleInstanceFlags=.ParticleInstanceFlags;
	alias WidgetInstanceBuffer=.WidgetInstanceBuffer;
	alias StaticInstanceBuffer=.StaticInstanceBuffer;
	alias StaticInstance=.StaticInstance;
	alias PoseTable=.PoseTable;
	alias BoneInstance=.BoneInstance;
	alias BoneInstanceBuffer=.BoneInstanceBuffer;
	alias MeshInstance=.MeshInstance;
	alias MeshInstanceFlags=.MeshInstanceFlags;
	alias QuadInstance=.QuadInstance;
	alias BoneMesh=SacrificeBoneMesh;
	alias TerrainMesh=.TerrainMesh;
	alias MinimapMesh=.Mesh2D;

	// a texture of the world, filtered with the texture filtering option (see WorldTexture)
	Texture makeTexture(SuperImage i,bool mirroredRepeat=true){
		auto repeat=mirroredRepeat?GL_MIRRORED_REPEAT:GL_REPEAT;
		auto texture=New!WorldTexture(scene.assetManager);
		texture.image=i;
		texture.createFromImage(texture.image,true,repeat);
		return texture;
	}
	// a texture of the world with transparent parts that are cut out (see cutout)
	Texture makeCutoutTexture(SuperImage i,bool mirroredRepeat=true){
		auto texture=makeTexture(i,mirroredRepeat);
		uploadCutoutLevels(texture.tex,texture.image);
		return texture;
	}
	// a texture of the interface (forms, fonts, HUD, icons), not affected by the texture filtering option
	Texture makeInterfaceTexture(SuperImage i,bool mirroredRepeat=true){
		auto repeat=mirroredRepeat?GL_MIRRORED_REPEAT:GL_REPEAT;
		auto texture=New!Texture(scene.assetManager);
		texture.image=i;
		texture.createFromImage(texture.image,true,repeat);
		return texture;
	}

	void updateTexture(Texture texture,bool updateMipmaps=false){
		glBindTexture(GL_TEXTURE_2D,texture.tex);
		glTexSubImage2D(GL_TEXTURE_2D,0,0,0,texture.width,texture.height,texture.format,texture.type,cast(void*)texture.image.data.ptr);
		if(updateMipmaps) glGenerateMipmap(GL_TEXTURE_2D);
		glBindTexture(GL_TEXTURE_2D,0);
	}

	Mesh makeMesh(size_t numVertices,size_t numFaces){
		auto m=New!Mesh(scene.assetManager);
		m.vertices=New!(Vector3f[])(numVertices);
		m.normals=New!(Vector3f[])(numVertices);
		m.texcoords=New!(Vector2f[])(numVertices);
		m.indices=New!(uint[3][])(numFaces);
		return m;
	}
	Mesh makeColorMesh(size_t numVertices,size_t numFaces){
		auto m=makeMesh(numVertices,numFaces);
		m.colors=New!(Color4f[])(numVertices);
		m.colors[]=Color4f(1.0f,1.0f,1.0f,1.0f);
		return m;
	}
	void finalizeMesh(Mesh mesh){
		mesh.dataReady=true;
		mesh.prepareVAO();
	}
	void updateMesh(Mesh mesh){ // re-upload vertices and texcoords of a finalized mesh (same sizes)
		if(!mesh||!mesh.canRender) return;
		glBindBuffer(GL_ARRAY_BUFFER,mesh.vbo);
		glBufferSubData(GL_ARRAY_BUFFER,0,mesh.vertices.length*float.sizeof*3,mesh.vertices.ptr);
		glBindBuffer(GL_ARRAY_BUFFER,mesh.tbo);
		glBufferSubData(GL_ARRAY_BUFFER,0,mesh.texcoords.length*float.sizeof*2,mesh.texcoords.ptr);
		glBindBuffer(GL_ARRAY_BUFFER,0);
	}
	BoneMesh makeBoneMesh(size_t numVertices, size_t numFaces){
		auto m=New!BoneMesh(scene.assetManager);
		foreach(j;0..3){
			m.vertices[j]=New!(Vector3f[])(numVertices);
			m.vertices[j][]=Vector3f(0,0,0);
		}
		m.normals=New!(Vector3f[])(numVertices);
		m.texcoords=New!(Vector2f[])(numVertices);
		m.boneIndices=New!(uint[3][])(numVertices);
		m.weights=New!(Vector3f[])(numVertices);
		m.weights[]=Vector3f(0,0,0);
		m.indices=New!(uint[3][])(numFaces);
		return m;
	}
	void finalizeBoneMesh(BoneMesh mesh){
		mesh.dataReady=true;
		mesh.prepareVAO();
	}
	TerrainMesh makeTerrainMesh(size_t numVertices, size_t numFaces, bool withLayers=false){
		auto m=New!TerrainMesh(scene.assetManager);
		m.vertices=New!(Vector3f[])(numVertices);
		m.normals=New!(Vector3f[])(numVertices);
		m.texcoords=New!(Vector2f[])(numVertices);
		m.coords=New!(Vector2f[])(numVertices);
		if(withLayers) m.layers=New!(Vector3f[])(numVertices);
		m.indices=New!(uint[3][])(numFaces);
		return m;
	}
	void updateTerrainMeshLayers(TerrainMesh mesh,size_t vertexOffset,Vector3f[] layers){
		if(!mesh||!mesh.canRender||!mesh.lbo) return;
		glBindBuffer(GL_ARRAY_BUFFER,mesh.lbo);
		glBufferSubData(GL_ARRAY_BUFFER,vertexOffset*float.sizeof*3,layers.length*float.sizeof*3,layers.ptr);
	}
	// texture arrays of the terrain (TerrainBackend2)
	alias TextureArray=WorldTextureArray;
	TextureArray makeTextureArray(int width,int height,int numLayers){
		return New!WorldTextureArray(scene.assetManager,width,height,numLayers);
	}
	TextureArray makeTextureArray(SuperImage[] images){
		if(!images.length) return null;
		auto array=makeTextureArray(images[0].width,images[0].height,cast(int)images.length);
		foreach(layer,image;images) array.setLayer(cast(int)layer,image);
		return array;
	}
	void setTextureArrayLayer(TextureArray array,int layer,SuperImage image){ array.setLayer(layer,image); }
	void destroyTextureArray(ref TextureArray array){
		if(array) Delete(array);
		array=null;
	}
	int maxTextureArrayLayers(){
		GLint result;
		glGetIntegerv(GL_MAX_ARRAY_TEXTURE_LAYERS,&result);
		return result;
	}
	// (the terrain material is bound) the following terrain draws take their textures from the arrays and the layers
	// of the vertices; a null array is not bound (its layers are not used)
	void bindTerrainTextureArrays(TextureArray tiles,TextureArray scars,TextureArray details){
		static void bindAt(int unit,TextureArray array){
			glActiveTexture(GL_TEXTURE0+unit);
			if(array) array.bind();
			else glBindTexture(GL_TEXTURE_2D_ARRAY,0);
		}
		bindAt(TerrainBackend2.tileArrayUnit,tiles);
		bindAt(TerrainBackend2.scarArrayUnit,scars);
		bindAt(TerrainBackend2.detailArrayUnit,details);
		glActiveTexture(GL_TEXTURE0);
		terrainMaterialBackend.setTextureArrays(true);
	}
	void unbindTerrainTextureArrays(){
		terrainMaterialBackend.setTextureArrays(false);
		static void unbindAt(int unit){
			glActiveTexture(GL_TEXTURE0+unit);
			glBindTexture(GL_TEXTURE_2D_ARRAY,0);
		}
		unbindAt(TerrainBackend2.tileArrayUnit);
		unbindAt(TerrainBackend2.scarArrayUnit);
		unbindAt(TerrainBackend2.detailArrayUnit);
		glActiveTexture(GL_TEXTURE0);
	}
	void finalizeTerrainMesh(TerrainMesh mesh){
		mesh.dataReady=true;
		mesh.prepareVAO();
	}
	void updateTerrainMeshIndices(TerrainMesh mesh,size_t faceOffset,uint[3][] faces){
		if(!mesh||!mesh.canRender) return;
		glBindBuffer(GL_ELEMENT_ARRAY_BUFFER,mesh.eao);
		glBufferSubData(GL_ELEMENT_ARRAY_BUFFER,faceOffset*uint.sizeof*3,faces.length*uint.sizeof*3,faces.ptr);
	}
	void updateTerrainMeshNormals(TerrainMesh mesh,size_t vertexOffset,Vector3f[] normals){
		if(!mesh||!mesh.canRender) return;
		glBindBuffer(GL_ARRAY_BUFFER,mesh.nbo);
		glBufferSubData(GL_ARRAY_BUFFER,vertexOffset*float.sizeof*3,normals.length*float.sizeof*3,normals.ptr);
	}
	void destroyTerrainMesh(ref TerrainMesh mesh){
		if(mesh) Delete(mesh);
		mesh=null;
	}
	Mesh2D makeMesh2D(size_t numVertices,size_t numFaces){
		auto m=New!MinimapMesh(scene.assetManager);
		m.vertices=New!(Vector2f[])(numVertices);
		m.texcoords=New!(Vector2f[])(numVertices);
		m.indices=New!(uint[3][])(numFaces);
		return m;
	}
	void finalizeMesh2D(Mesh2D mesh){
		mesh.dataReady=true;
		mesh.prepareVAO();
	}
	MinimapMesh makeMinimapMesh(size_t numVertices, size_t numFaces){
		return makeMesh2D(numVertices,numFaces);
	}
	void finalizeMinimapMesh(MinimapMesh mesh){
		return finalizeMesh2D(mesh);
	}
	void updateMinimapMeshIndices(MinimapMesh mesh,size_t faceOffset,uint[3][] faces){
		if(!mesh||!mesh.canRender) return;
		glBindBuffer(GL_ELEMENT_ARRAY_BUFFER,mesh.eao);
		glBufferSubData(GL_ELEMENT_ARRAY_BUFFER,faceOffset*uint.sizeof*3,faces.length*uint.sizeof*3,faces.ptr);
	}

	alias Quad=ShapeQuad;
	Quad makeQuad(){ return New!ShapeQuad(scene.assetManager); }
	alias CreatureFrame=ShapeSacCreatureFrame;
	CreatureFrame makeCreatureFrame(){ return New!ShapeSacCreatureFrame(scene.assetManager); }
	alias SubQuad=ShapeSubQuad;
	SubQuad makeSubQuad(float left,float top,float right,float bottom){
		return New!ShapeSubQuad(scene.assetManager,left,top,right,bottom);
	}
	alias StatsFrame=ShapeSacStatsFrame;
	StatsFrame makeStatsFrame(){ return New!ShapeSacStatsFrame(scene.assetManager); }
	alias Cooldown=ShapeCooldown;
	Cooldown makeCooldown(){ return New!ShapeCooldown(scene.assetManager); }

	alias Font=FreeTypeFont;
	Font loadFont(int pointSize,string filename){
		import file=std.file;
		if(!file.exists(filename)) return null;
		auto result=New!FreeTypeFont(pointSize,scene.assetManager);
		result.createFromFile(filename);
		result.prepareVAO();
		result.preloadASCII();
		return result;
	}

	@property environment(){ return scene.environment; } // TODO: get rid of this?
	@property shadowMap(){ return scene.shadowMap; }     // TODO: get rid of this?

	@property GeometryPassBackend defaultMaterialBackend(){ return scene.defaultMaterialBackend; }
	@property MorphBackend morphMaterialBackend(){ return scene.morphMaterialBackend; } // TODO
	@property ShadelessBackend shadelessMaterialBackend(){ return scene.shadelessMaterialBackend; }
	@property ParticleInstancedBackend particleInstancedMaterialBackend(){ return scene.particleInstancedMaterialBackend; }
	// instanced particles (renderer.d, ParticleCache)
	ParticleInstanceBuffer makeParticleInstanceBuffer(){ return New!ParticleInstanceBuffer(scene.assetManager); }
	ParticleTable makeParticleTable(){ return New!ParticleTable(scene.assetManager); }
	int particleInstanceFlags(int kind,bool rotate,int sideFilter,int baseIndex){ return .particleInstanceFlags(kind,rotate,sideFilter,baseIndex); }
	enum particleTableWidth=.particleTableWidth;
	// positions of particles that bump off the ground (transform feedback into buffer.bouncedVbo)
	void computeParticleBounces(ParticleInstanceBuffer buffer,int count,int now,float gravity,ParticleTable map,
	                            int mapColumns,int mapRows,int mapN,int mapM,ParticleTable slots,ParticleTable runs,ParticleTable terrain){
		scene.particleBounceProgram.run(buffer,count,now,updateFPS,gravity,map,mapColumns,mapRows,mapN,mapM,slots,runs,terrain);
	}
	// instanced widgets (renderer.d, WidgetRenderer)
	ulong renderFrame=0; // counts rendered frames (SacScene.onRender)
	WidgetInstanceBuffer makeWidgetInstanceBuffer(float[] instances){ return New!WidgetInstanceBuffer(scene.assetManager,instances); }
	// positions of the widgets on the current terrain (after the terrain displacement of the frame is rendered); with the option
	// fadeWidgets, they fade out towards the distance range from the camera
	void placeWidgets(WidgetInstanceBuffer buffer,ParticleTable map,int mapColumns,int mapRows,int mapN,int mapM,ParticleTable chunks,int numChunks,float range){
		scene.widgetPlacementProgram.run(buffer,map,mapColumns,mapRows,mapN,mapM,scene.terrainMaterialBackend.displacementTexture,chunks,numChunks,
		                                 scene.rc3d.cameraPosition.xy,scene.options.fadeWidgets?range:0.0f);
	}
	// static objects (buildings) drawn with instancing, placed on the terrain like widgets (widgetrenderer.d)
	StaticInstanceBuffer makeStaticInstanceBuffer(){ return New!StaticInstanceBuffer(scene.assetManager); }
	void setStaticInstances(StaticInstanceBuffer buffer,StaticInstance[] instances){ buffer.set(instances); }
	void placeStatics(StaticInstanceBuffer buffer,ParticleTable map,int mapColumns,int mapRows,int mapN,int mapM,ParticleTable chunks,int numChunks){
		scene.widgetPlacementProgram.run(buffer,map,mapColumns,mapRows,mapN,mapM,scene.terrainMaterialBackend.displacementTexture,chunks,numChunks);
	}
	// effects that lie on the terrain, computed in the vertex shader (the material is bound)
	void setEffectTerrain(Material material,ParticleTable map,int mapColumns,int mapRows,int mapN,int mapM){
		auto backend=cast(TerrainShadelessBackend)material.backend;
		assert(!!backend);
		backend.setTerrain(map,mapColumns,mapRows,mapN,mapM,scene.terrainMaterialBackend.displacementTexture);
	}
	// Frozen Ground: rings on the terrain (the material is bound)
	@property FrozenGroundBackend frozenGroundMaterialBackend(){ return scene.frozenGroundMaterialBackend; }
	void setFrozenGround(Vector3f center,float innerRadius,float outerRadius,float maxRadius,float floatHeight,int numSegments,int numRings,int repetitionsV){
		scene.frozenGroundMaterialBackend.setFrozenGround(center,innerRadius,outerRadius,maxRadius,floatHeight,numSegments,numRings,repetitionsV);
	}
	// Volcano: lava, smoke and spatter (the material is bound; knots: height, radius)
	@property VolcanoBackend volcanoMaterialBackend(){ return scene.volcanoMaterialBackend; }
	void setVolcano(Vector3f center,ref const(Vector2f)[4] knots,float start,bool onTerrain,int numSegments,int numRings,Vector4f textureFrame){
		scene.volcanoMaterialBackend.setVolcano(center,knots,start,onTerrain,numSegments,numRings,textureFrame);
	}
	// cloud above convert and desecration rituals (the material is bound)
	private RitualCloudBackend ritualCloudBackend;
	@property RitualCloudBackend ritualCloudMaterialBackend(){
		if(!ritualCloudBackend) ritualCloudBackend=New!RitualCloudBackend(scene.assetManager);
		return ritualCloudBackend;
	}
	void setRitualCloud(Vector3f radii,Vector3f phase,Vector3f eye,Vector4f textureFrame){
		ritualCloudMaterialBackend.setCloud(radii,phase,eye,textureFrame);
	}
	// beam above highlighted objects (the material is bound)
	private BeaconBeamBackend beaconBeamBackend;
	@property BeaconBeamBackend beaconBeamMaterialBackend(){
		if(!beaconBeamBackend) beaconBeamBackend=New!BeaconBeamBackend(scene.assetManager);
		return beaconBeamBackend;
	}
	void setBeaconBeam(float sourceRadius,float targetRadius,float length,Vector2f facing){
		beaconBeamMaterialBackend.setBeam(sourceRadius,targetRadius,length,facing);
	}
	// tunnel in an arch or in the statue of a god (the material is bound)
	private BuildingPortalBackend buildingPortalBackend;
	@property BuildingPortalBackend buildingPortalMaterialBackend(){
		if(!buildingPortalBackend) buildingPortalBackend=New!BuildingPortalBackend(scene.assetManager);
		return buildingPortalBackend;
	}
	void setBuildingPortal(ref const(Vector2f)[4] centers,Vector4f radii,Vector4f opacities,float depth,float angle){
		buildingPortalMaterialBackend.setPortal(centers,radii,opacities,depth,angle);
	}
	// rain, snow, ... (the material is bound)
	private WeatherBackend weatherBackend;
	@property WeatherBackend weatherMaterialBackend(){
		if(!weatherBackend) weatherBackend=New!WeatherBackend(scene.assetManager);
		return weatherBackend;
	}
	void setWeather(Vector3f offset,float extent,Vector4f drift,Vector3f drops,Vector2f size,float time,bool silhouette){
		weatherMaterialBackend.setWeather(offset,extent,drift,drops,size,time,silhouette);
	}
	private GenericMaterialBackend staticBackend(Material material,RenderContext rc){
		if(rc.shadowMode) return scene.staticShadowBackend;
		if(material.backend is scene.defaultMaterialBackend) return scene.staticMaterialBackend;
		if(material.backend is scene.shadelessMaterialBackend) return scene.staticShadelessBackend; // transparent, additive
		return null;
	}
	// whether drawStatics can draw the material (otherwise the objects are drawn one by one)
	bool canDrawStatics(Material material,RenderContext rc){ return !!staticBackend(material,rc); }
	void drawStatics(Material material,StaticInstanceBuffer buffer,Mesh mesh,RenderContext rc){
		auto backend=staticBackend(material,rc);
		if(!backend) return;
		auto previous=rc.overrideMaterialBackend;
		rc.overrideMaterialBackend=backend;
		material.bind(rc);
		buffer.draw(mesh);
		material.unbind(rc);
		rc.overrideMaterialBackend=previous;
	}
	// draw the widgets of buffer with a mesh and its material (in the shadow pass: its shadow material)
	void drawWidgets(Material material,WidgetInstanceBuffer buffer,Mesh mesh,RenderContext rc){
		GenericMaterialBackend backend;
		if(rc.shadowMode) backend=scene.widgetShadowBackend;
		else if(material.backend is scene.defaultMaterialBackend){
			backend=scene.widgetMaterialBackend;
			foreach(mod;activeMods) if(auto modBackend=mod.widgetBackend()){ backend=modBackend; break; }
		}else if(material.backend is scene.shadelessMaterialBackend) backend=scene.widgetShadelessBackend; // transparent, additive
		else return;
		auto previous=rc.overrideMaterialBackend;
		rc.overrideMaterialBackend=backend;
		material.bind(rc);
		if(auto widget=cast(WidgetBackend)backend)
			widget.setWidgetLighting(rc,scene.lightManager,renderFrame);
		if(auto geometry=cast(GeometryPassBackend)backend) geometry.setInformation(Vector4f(0.0f,0.0f,0.0f,0.0f));
		else if(auto shadeless=cast(ShadelessBackend)backend) shadeless.setInformation(Vector4f(0.0f,0.0f,0.0f,0.0f));
		buffer.draw(mesh);
		material.unbind(rc);
		rc.overrideMaterialBackend=previous;
	}
	// forms drawn pixel-perfectly at their native size into a texture, then scaled to the screen (renderer.d, renderForm)
	FormFilter formFilter=FormFilter.sharpBilinear;
	FormTarget formTarget;
	FormCompositeBackend formComposite;
	RenderingContext formContext;
	// start drawing a form of w×h pixels; returns the context to draw it with
	RenderContext beginFormTexture(int w,int h,RenderContext rc){
		if(!formTarget) formTarget=New!FormTarget(scene.assetManager);
		formTarget.begin(w,h,rc,&formContext);
		return &formContext;
	}
	void endFormTexture(){ formTarget.end(); }
	// a model in a menu (renderer.d, renderWizardPreview), drawn at the screen rectangle (position, size) in the coordinates of rc,
	// which cover screen; textures only, without lighting
	static class ModelPreviewBackend: ShadelessBoneBackend{ // (menus are drawn after tone mapping: the colors of the texture as they are)
		this(Owner owner){ super(owner); }
		override string fragmentShaderSrc(){
			return q{
				#version 330 core
				precision highp float;
				uniform sampler2D diffuseTexture;
				in vec2 texCoord;
				layout(location = 0) out vec4 frag_color;
				void main(){
					vec4 color = texture(diffuseTexture, texCoord);
					if(color.a < 0.5) discard;
					frag_color = vec4(color.rgb, 1.0);
				}
			};
		}
	}
	ModelPreviewBackend modelPreviewBackend=null;
	RenderingContext previewContext;
	import sxsk: Pose;
	void renderModelPreview(SacObject!DagonBackend sacObject,Pose pose,Quaternionf rotation,Vector3f center,Vector3f eye,float fovY,Vector2f position,Vector2f size,Vector2f screen,RenderContext rc){
		if(!sacObject||!sacObject.isSaxs||size.x<1.0f||size.y<1.0f) return;
		GLint[4] viewport, scissor;
		glGetIntegerv(GL_VIEWPORT,viewport.ptr);
		glGetIntegerv(GL_SCISSOR_BOX,scissor.ptr);
		auto depthTest=glIsEnabled(GL_DEPTH_TEST), scissorTest=glIsEnabled(GL_SCISSOR_TEST), cull=glIsEnabled(GL_CULL_FACE);
		GLboolean depthWrite;
		glGetBooleanv(GL_DEPTH_WRITEMASK,&depthWrite);
		scope(exit){
			glViewport(viewport[0],viewport[1],viewport[2],viewport[3]);
			glScissor(scissor[0],scissor[1],scissor[2],scissor[3]);
			if(!depthTest) glDisable(GL_DEPTH_TEST);
			if(!scissorTest) glDisable(GL_SCISSOR_TEST);
			if(cull) glEnable(GL_CULL_FACE); else glDisable(GL_CULL_FACE);
			glDepthMask(depthWrite);
		}
		auto scale=Vector2f(viewport[2]/screen.x,viewport[3]/screen.y);
		int x=viewport[0]+cast(int)(scale.x*position.x), y=viewport[1]+cast(int)(viewport[3]-scale.y*(position.y+size.y));
		int width=cast(int)(scale.x*size.x), height=cast(int)(scale.y*size.y);
		glViewport(x,y,width,height);
		glScissor(x,y,width,height);
		glEnable(GL_SCISSOR_TEST);
		glEnable(GL_DEPTH_TEST);
		glDisable(GL_CULL_FACE);
		glDepthMask(GL_TRUE);
		glClear(GL_DEPTH_BUFFER_BIT);
		previewContext=scene.rc3d;
		previewContext.projectionMatrix=perspectiveMatrix(fovY,cast(float)width/height,0.1f,100.0f);
		previewContext.viewMatrix=lookAtMatrix(eye,center,Vector3f(0.0f,0.0f,1.0f));
		previewContext.invViewMatrix=previewContext.viewMatrix.inverse;
		previewContext.prevViewMatrix=previewContext.viewMatrix;
		previewContext.cameraPosition=eye;
		previewContext.prevCameraPosition=eye;
		if(!modelPreviewBackend) modelPreviewBackend=New!ModelPreviewBackend(scene.assetManager);
		previewContext.overrideMaterialBackend=modelPreviewBackend;
		auto materials=sacObject.transparentMaterials;
		foreach(i;0..materials.length){
			auto material=materials[i];
			material.bind(&previewContext);
			scope(exit) material.unbind(&previewContext);
			modelPreviewBackend.setTransformationScaled(Vector3f(0.0f,0.0f,0.0f),rotation,Vector3f(1.0f,1.0f,1.0f),&previewContext);
			modelPreviewBackend.setPose(pose.matrices);
			glDepthMask(GL_TRUE);
			glDisable(GL_CULL_FACE);
			sacObject.saxsi.meshes[i].render(&previewContext);
		}
	}
	// a part of the HUD drawn pixel-perfectly (renderer.d, renderHudPart): as a form, but drawn by the HUD's material backends,
	// which blend the colors as usual (into the cleared texture, this accumulates premultiplied colors); the coverage (alpha) is the
	// maximum of the alphas drawn (exact for opaque parts, without blending factors that each backend would have to change),
	// additive drawing keeps it (enableAdditive)
	bool drawingHudTexture=false;
	GLint[4] savedScissorBox; // (the HUD sets scissor rectangles, e.g. the minimap, in the coordinates of the texture)
	RenderContext beginHudTexture(int w,int h,RenderContext rc){
		glGetIntegerv(GL_SCISSOR_BOX,savedScissorBox.ptr);
		auto result=beginFormTexture(w,h,rc);
		drawingHudTexture=true;
		glBlendEquationSeparate(GL_FUNC_ADD,GL_MAX);
		return result;
	}
	void endHudTexture(){
		glBlendEquation(GL_FUNC_ADD);
		drawingHudTexture=false;
		endFormTexture();
		glScissor(savedScissorBox[0],savedScissorBox[1],savedScissorBox[2],savedScissorBox[3]);
	}
	// draw the form at the screen rectangle (position, size)
	void drawFormTexture(Vector2f position,Vector2f size,RenderContext rc){
		if(!formComposite) formComposite=New!FormCompositeBackend(scene.assetManager);
		formComposite.draw(formTarget,position,size,formFilter,1.0f,rc);
	}
	// effects drawn with instancing (renderer.d, MeshBatch): instances of a mesh with a material; materials whose
	// backend has no instanced version are drawn once per instance, as before
	// morphing meshes (MorphBatch): binds the instanced morph backend with the material as the loops bound the morph
	// backends (backend.bind(material), without the state of GenericMaterial.bind); in the shadow pass the morph
	// shadow backend
	void drawMorphInstances(Material material,Mesh mesh1,Mesh mesh2,MeshInstance[] instances,RenderContext rc,bool shadeless,scope void delegate() afterBind){
		if(!instances.length) return;
		GenericMaterialBackend backend;
		if(rc.shadowMode){
			if(!castsShadow(material)) return;
			backend=scene.instancedMorphShadowBackend;
		}else backend=shadeless?scene.instancedShadelessMorphBackend:scene.instancedMorphBackend;
		backend.bind(material,rc);
		if(afterBind) afterBind();
		scene.meshInstanceBuffer.drawMorph(mesh1,mesh2,instances);
		backend.unbind(material,rc);
	}
	// does the material cast a shadow (the shadow pass draws any material with a dedicated shadow backend, as
	// createShadowMaterials: no shadow for additive materials)
	bool castsShadow(Material material){ return blending(material)!=Blending.Additive; }
	void drawMeshInstances(Material material,Mesh mesh,MeshInstance[] instances,RenderContext rc,bool culling=true){
		if(!instances.length) return;
		GenericMaterialBackend backend=null;
		if(rc.shadowMode){
			if(!castsShadow(material)) return;
			backend=scene.instancedShadowBackend;
		}else if(material.backend is scene.defaultMaterialBackend) backend=scene.instancedGeometryBackend;
		else if(material.backend is scene.shadelessMaterialBackend) backend=scene.instancedShadelessBackend;
		if(!backend){
			material.bind(rc);
			if(!culling) disableCulling();
			foreach(ref instance;instances){
				Matrix4f model=Matrix4f.identity;
				foreach(r;0..3) foreach(c;0..4) model.arrayof[4*c+r]=instance.rows[r].arrayof[c];
				material.backend.setModelViewMatrix(rc.viewMatrix*model);
				mesh.render(rc);
			}
			material.unbind(rc);
			return;
		}
		auto previous=rc.overrideMaterialBackend;
		rc.overrideMaterialBackend=backend;
		material.bind(rc);
		if(!culling) disableCulling();
		scene.meshInstanceBuffer.draw(mesh,instances);
		material.unbind(rc);
		rc.overrideMaterialBackend=previous;
	}
	// souls (renderer.d): a grid mesh waved in the vertex shader, see dagon InstancedSoulBackend
	void drawSoulInstances(Material material,Mesh grid,MeshInstance[] instances,RenderContext rc){
		if(!instances.length) return;
		auto previous=rc.overrideMaterialBackend;
		rc.overrideMaterialBackend=scene.instancedSoulBackend;
		material.bind(rc);
		scene.meshInstanceBuffer.draw(grid,instances);
		material.unbind(rc);
		rc.overrideMaterialBackend=previous;
	}
	// sprites without a material, as with shadelessMaterialBackend.bind(null,rc) (status arrows, health and mana bars)
	void drawShadelessInstances(Texture texture,Mesh mesh,MeshInstance[] instances,RenderContext rc){
		if(!instances.length) return;
		auto backend=scene.instancedShadelessBackend;
		backend.bind(null,rc);
		backend.bindDiffuse(texture);
		scene.meshInstanceBuffer.draw(mesh,instances);
		backend.unbind(null,rc);
	}
	// minimap icons, drawn with the center and radius of minimapMaterialBackend
	Vector4f subQuadTexcoords(SubQuad quad){
		return Vector4f(quad.texcoords[1].x,quad.texcoords[1].y,quad.texcoords[3].x,quad.texcoords[3].y);
	}
	void drawMinimapInstances(Texture texture,QuadInstance[] instances,RenderContext rc){
		if(!instances.length) return;
		auto backend=scene.instancedMinimapBackend;
		backend.center=scene.minimapMaterialBackend.center;
		backend.radius=scene.minimapMaterialBackend.radius;
		backend.bind(null,rc);
		backend.bindDiffuse(texture);
		scene.quadInstanceBuffer.draw(instances);
		backend.unbind(null,rc);
	}
	// instanced creatures (renderer.d, CreatureRenderer)
	bool supportsInstancedCreatures(SacObject!DagonBackend sobj){
		if(!sobj.isSaxs||sobj.materials.length!=sobj.saxsi.meshes.length) return false;
		foreach(mat;sobj.materials){
			if(!mat) continue;
			if(mat.backend !is scene.boneMaterialBackend && mat.backend !is scene.shadelessBoneMaterialBackend) return false;
		}
		foreach(mat;sobj.transparentMaterials){
			if(!mat) continue;
			if(mat.backend !is scene.boneMaterialBackend && mat.backend !is scene.shadelessBoneMaterialBackend) return false;
		}
		foreach(mat;sobj.shadowMaterials){
			if(!mat) continue;
			if(mat.backend !is scene.shadowMap.bsb) return false;
		}
		return true;
	}
	PoseTable makePoseTable(float[] matrices,int numBones){ return New!PoseTable(scene.assetManager,matrices,numBones); }
	BoneInstanceBuffer makeBoneInstanceBuffer(){ return New!BoneInstanceBuffer(scene.assetManager); }
	void setBoneInstances(BoneInstanceBuffer buffer,BoneInstance[] instances){ buffer.set(instances); }
	// draw the instances of buffer with a mesh and a material of the model (or its shadow material)
	void setPoseTableValues(PoseTable poses,float[] matrices){ poses.table.set(matrices); }
	// alpha and energy of a material as the shadeless backends bind them
	float materialAlpha(Material material){
		if(auto itransparency="transparency" in material.inputs) return itransparency.asFloat;
		return 1.0f;
	}
	float materialEnergy(Material material){ return ("energy" in material.inputs).asFloat; }
	void drawCreatures(Material material,PoseTable poses,BoneInstanceBuffer buffer,BoneMesh mesh,Texture slimeTexture,RenderContext rc,bool culling=true,bool darkening=false){
		GenericMaterialBackend backend;
		if(rc.shadowMode){
			if(!castsShadow(material)) return;
			backend=scene.instancedBoneShadowBackend;
		}else if(material.backend is scene.boneMaterialBackend) backend=scene.instancedBoneMaterialBackend;
		else if(material.backend is scene.shadelessBoneMaterialBackend) backend=scene.instancedShadelessBoneMaterialBackend;
		else if(material.backend is scene.shadowMap.bsb) backend=scene.instancedBoneShadowBackend;
		else return;
		auto previous=rc.overrideMaterialBackend;
		rc.overrideMaterialBackend=backend;
		material.bind(rc);
		if(!culling) disableCulling();
		if(darkening) enableDarkening();
		if(auto b=cast(InstancedBoneBackend)backend){ b.setPoseTable(poses); b.setSlimeTexture(slimeTexture); }
		else if(auto b=cast(InstancedShadelessBoneBackend)backend){ b.setPoseTable(poses); b.setSlimeTexture(slimeTexture); }
		else if(auto b=cast(InstancedBoneShadowBackend)backend) b.setPoseTable(poses);
		auto sacMesh=cast(SacrificeBoneMesh)mesh;
		if(sacMesh&&SacrificeBoneMesh.hideSxmdSeams&&sacMesh.seamFaceCount) buffer.draw(mesh,sacMesh.seamFaceStart,sacMesh.seamFaceCount);
		else buffer.draw(mesh);
		poses.table.unbind(poseTableUnit);
		glActiveTexture(GL_TEXTURE0);
		material.unbind(rc);
		rc.overrideMaterialBackend=previous;
	}
	// draw count instances with the material of their particle type (blending, texture, color, energy)
	void drawParticleInstances(Material material,ParticleInstanceBuffer buffer,int count,int now,int renderSide,float gravity,
	                           int framesPerMesh,int numMeshes,Vector4f quad,ParticleTable curves,ParticleTable atlas,
	                           ParticleTable bases,bool useBounced,RenderContext rc){
		auto backend=particleInstancedMaterialBackend;
		auto previous=rc.overrideMaterialBackend;
		rc.overrideMaterialBackend=backend;
		material.bind(rc);
		backend.setInformation(Vector4f(0.0f,0.0f,0.0f,0.0f));
		backend.setFrame(now,renderSide,updateFPS,bases);
		backend.setType(gravity,framesPerMesh,numMeshes,quad,curves,atlas,useBounced);
		buffer.draw(count);
		material.unbind(rc);
		rc.overrideMaterialBackend=previous;
	}
	@property ShadelessColorBackend shadelessColorMaterialBackend(){ return scene.shadelessColorMaterialBackend; }
	@property TornadoBackend tornadoMaterialBackend(){ return scene.tornadoMaterialBackend; }
	void setTornado(int part,ref Vector3f[7] axisPoints,ref float[7] radii,float spinPhase,int numSegments,int numRings,Vector3f cameraPosition,Vector2f cameraRight,Vector2f edgeU){
		scene.tornadoMaterialBackend.setTornado(part,axisPoints,radii,spinPhase,numSegments,numRings,cameraPosition,cameraRight,edgeU);
	}
	@property SoulWindBackend soulWindMaterialBackend(){ return scene.soulWindMaterialBackend; }
	void setSoulWind(int layer,float time,int columns,int rows){ scene.soulWindMaterialBackend.setSoulWind(layer,time,columns,rows); }
	@property ShadelessMorphBackend shadelessMorphMaterialBackend(){ return scene.shadelessMorphMaterialBackend; }

	@property BoneBackend boneMaterialBackend(){ return scene.boneMaterialBackend; }
	@property ShadelessBoneBackend shadelessBoneMaterialBackend(){ return scene.shadelessBoneMaterialBackend; }
	@property BoneShadowBackend boneShadowBackend(){ return scene.shadowMap.bsb; }

	@property TerrainBackend2 terrainMaterialBackend(){ return scene.terrainMaterialBackend; }
	@property TerrainShadowBackend terrainShadowBackend(){ return scene.shadowMap.tsb; }
	// Optional mods (mods.d), reached by the backend-generic renderer and model loader.
	GeometryPassBackend modSceneryBackend(){
		foreach(mod;activeMods) if(auto backend=mod.sceneryBackend()) return backend;
		return null;
	}
	void modTerrainTexture(SacMap!DagonBackend map,int tile,bool scarred=false){
		foreach(mod;activeMods) mod.terrainTexture(map,tile,scarred);
	}
	void modTerrainTextureArrays(SacMap!DagonBackend map){
		foreach(mod;activeMods) mod.terrainTextureArrays(map);
	}
	void modCreatures(bool opaquePass,ObjectState!DagonBackend state,ref RenderInfo!DagonBackend info,RenderContext rc,
		ref CreatureOverride!DagonBackend[] overrides){
		foreach(mod;activeMods) mod.creatures(opaquePass,state,info,rc,overrides);
	}
	bool modsActive(){ return activeMods.length!=0; }
	void modModelLoaded(char[4] tag,char[4] model,ref Saxs!DagonBackend saxs){
		foreach(mod;activeMods) mod.modelLoaded(tag,model,saxs);
	}

	void setTerrainTransformation(Vector3f position,Quaternionf rotation,RenderContext rc){
		terrainMaterialBackend.setModelTransformation(position,rotation,rc);
	}
	void resetTerrainTransformation(RenderContext rc){
		terrainMaterialBackend.resetModelTransformation(rc);
	}
	void bindZeroTerrainDisplacement(){
		terrainMaterialBackend.bindZeroDisplacement();
	}
	void unbindZeroTerrainDisplacement(){
		terrainMaterialBackend.unbindZeroDisplacement();
	}
	void setTerrainShadowTransformation(Vector3f position,Quaternionf rotation,RenderContext rc){
		terrainShadowBackend.setModelViewMatrix(rc.viewMatrix*(translationMatrix(position)*rotation.toMatrix4x4));
	}
	void resetTerrainShadowTransformation(RenderContext rc){
		setTerrainShadowTransformation(Vector3f(0.0f,0.0f,0.0f),Quaternionf.identity(),rc);
	}
	void bindZeroTerrainShadowDisplacement(){
		terrainShadowBackend.bindZeroDisplacement();
	}
	void unbindZeroTerrainShadowDisplacement(){
		terrainShadowBackend.unbindZeroDisplacement();
	}

	@property BuildingSummonBackend1 buildingSummonMaterialBackend1(){ return scene.buildingSummonMaterialBackend1; }
	@property BuildingSummonBackend2 buildingSummonMaterialBackend2(){ return scene.buildingSummonMaterialBackend2; }
	@property SacSkyBackend sacSkyMaterialBackend(){ return scene.sacSkyMaterialBackend; }
	@property SacSunBackend sacSunMaterialBackend(){ return scene.sacSunMaterialBackend; }
	@property SkyBackend skyMaterialBackend(){ return scene.skyMaterialBackend; }


	@property HUDMaterialBackend hudMaterialBackend(){ return scene.hudMaterialBackend; }
	@property HUDMaterialBackend2 hudMaterialBackend2(){ return scene.hudMaterialBackend2; }
	@property ColorHUDMaterialBackend colorHUDMaterialBackend(){ return scene.colorHUDMaterialBackend; }
	@property ColorHUDMaterialBackend2 colorHUDMaterialBackend2(){ return scene.colorHUDMaterialBackend2; }
	@property MinimapMaterialBackend minimapMaterialBackend(){ return scene.minimapMaterialBackend; }
	@property CooldownMaterialBackend cooldownMaterialBackend(){ return scene.cooldownMaterialBackend; }

	Material makeMaterial(MaterialBackend backend){ return scene.createMaterial(backend); }

	@property Material shadowMaterial(){ return scene.shadowMap.sm; }

	void scissor(int x,int y,int width,int height){
		glScissor(x,y,width,height);
	}

	void enableWireframe(){
		glPolygonMode(GL_FRONT_AND_BACK,GL_LINE);
		glDisable(GL_CULL_FACE);
	}
	void disableWireframe(){
		glPolygonMode(GL_FRONT_AND_BACK,GL_FILL);
		glEnable(GL_CULL_FACE);
	}

	void enableDepthMask(){
		glDepthMask(GL_TRUE); // TODO: avoid setting this twice?
	}
	void disableDepthMask(){
		glDepthMask(GL_FALSE);
	}

	void enableCulling(){
		glEnable(GL_CULL_FACE);
	}
	void disableCulling(){
		glDisable(GL_CULL_FACE);
	}

	void enableTransparency(){
		glEnablei(GL_BLEND, 0);
		glEnablei(GL_BLEND, 1);
		if(glBlendFunci){
			glBlendFunci(0, GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);
			glBlendFunci(1, GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);
		}else glBlendFunc(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);
		if(drawingHudTexture) glBlendEquationSeparate(GL_FUNC_ADD,GL_MAX);
	}

	void enableDarkening(){ // multiply the background by one minus the source color
		glEnablei(GL_BLEND, 0);
		glEnablei(GL_BLEND, 1);
		if(glBlendFunci){
			glBlendFunci(0, GL_ZERO, GL_ONE_MINUS_SRC_COLOR);
			glBlendFunci(1, GL_ZERO, GL_ONE_MINUS_SRC_COLOR);
		}else glBlendFunc(GL_ZERO, GL_ONE_MINUS_SRC_COLOR);
	}

	void enableAdditive(){
		glEnablei(GL_BLEND, 0);
		glEnablei(GL_BLEND, 1);
		if(drawingHudTexture){ // (adds light, the coverage stays as it is)
			glBlendEquationSeparate(GL_FUNC_ADD,GL_FUNC_ADD);
			glBlendFuncSeparate(GL_SRC_ALPHA,GL_ONE,GL_ZERO,GL_ONE);
			return;
		}
		if(glBlendFunci){
			glBlendFunci(0, GL_SRC_ALPHA, GL_ONE);
			glBlendFunci(1, GL_SRC_ALPHA, GL_ONE);
		}else glBlendFunc(GL_SRC_ALPHA, GL_ONE);
	}

	@property blending(GenericMaterial material){ return ("blending" in material.inputs).asInteger; }
	static struct Blending{
		enum Opaque=.Opaque;
		enum Transparent=.Transparent;
		enum Additive=.Additive;
	}
	Material[] createMaterials(SacObject!DagonBackend sobj,SacObject!DagonBackend.MaterialConfig config){
		auto materials=new GenericMaterial[](sobj.numParts);
		foreach(i;0..sobj.numParts){
			GenericMaterial mat;
			if(i==config.sunBeamPart){
				mat=makeMaterial(gpuSkinning&&sobj.isSaxs?scene.shadelessBoneMaterialBackend:scene.shadelessMaterialBackend);
				mat.depthWrite=false;
				mat.blending=Additive;
				mat.energy=4.0f;
			}else if(i==config.locustWingPart){
				mat=makeMaterial(gpuSkinning&&sobj.isSaxs?scene.shadelessBoneMaterialBackend:scene.shadelessMaterialBackend);
				mat.depthWrite=false;
				mat.blending=Additive;
				mat.energy=20.0f;
			}else if((config.transparentShinyParts>>i)&1){
				mat=makeMaterial(gpuSkinning&&sobj.isSaxs?scene.shadelessBoneMaterialBackend:scene.shadelessMaterialBackend);
				mat.depthWrite=false;
				mat.blending=Transparent;
				mat.transparency=0.5f;
				mat.energy=20.0f;
			}else{
				mat=makeMaterial(gpuSkinning&&sobj.isSaxs?scene.boneMaterialBackend:scene.defaultMaterialBackend);
			}
			auto diffuse=sobj.isSaxs?sobj.saxsi.saxs.bodyParts[i].texture:sobj.textures[i];
			if(diffuse !is null) mat.diffuse=diffuse;
			mat.specular=sobj.isSaxs?Color4f(1,1,1,1):Color4f(0,0,0,1);
			mat.roughness=1.0f;
			mat.metallic=0.5f;
			if(i==config.shinyPart){
				mat.emission=diffuse;
				mat.energy=0.5f;
			}
			foreach(mod;activeMods) mod.materialCreated(sobj,mat);
			materials[i]=mat;
		}
		return materials;
	}

	Material[] createTransparentMaterials(SacObject!DagonBackend sobj){
		auto materials=new GenericMaterial[](sobj.numParts);
		foreach(i;0..sobj.numParts){
			if(("blending" in sobj.materials[i].inputs).asInteger==Transparent){
				materials[i]=sobj.materials[i];
				continue;
			}
			auto mat=makeMaterial(gpuSkinning&&sobj.isSaxs?scene.shadelessBoneMaterialBackend:scene.shadelessMaterialBackend);
			mat.depthWrite=false;
			mat.blending=Transparent;
			auto diffuse=sobj.isSaxs?sobj.saxsi.saxs.bodyParts[i].texture:sobj.textures[i];
			if(diffuse !is null) mat.diffuse=diffuse;
			mat.specular=sobj.isSaxs?Color4f(1,1,1,1):Color4f(0,0,0,1);
			mat.roughness=1.0f;
			mat.metallic=0.5f;
			materials[i]=mat;
		}
		return materials;
	}

	Material[] createShadowMaterials(SacObject!DagonBackend sobj){
		GenericMaterial[] materials;
		materials=new GenericMaterial[](sobj.materials.length);
		foreach(i,mat;sobj.materials){
			auto blending=("blending" in mat.inputs).asInteger;
			if(blending!=Additive){
				auto shadowMat=makeMaterial(gpuSkinning&&sobj.isSaxs?scene.shadowMap.bsb:scene.shadowMap.sb); // TODO: use shadowMap.sm if no alpha channel
				if(auto diffuse="diffuse" in mat.inputs)
					if(diffuse.texture)
						shadowMat.diffuse=diffuse.texture;
				materials[i]=shadowMat;
			}
		}
		return materials;
	}

	Material createMaterial(SacMap!DagonBackend map){
		auto mat=makeMaterial(scene.terrainMaterialBackend);
		mat.roughness=1.0f;
		setTerrainMaterial(mat,map,scene.options.enableHdr);
		return mat;
	}
	// the terrain material for HDR lighting or not (the material's defaults otherwise, see GenericMaterial and TerrainBackend2)
	void setTerrainMaterial(Material mat,SacMap!DagonBackend map,bool enableHdr){
		if(enableHdr){
			auto specu=0.1f*map.envi.landscapeSpecularity;
			mat.specular=Color4f(specu*map.envi.specularityRed/255.0f,specu*map.envi.specularityGreen/255.0f,specu*map.envi.specularityBlue/255.0f);
			mat.metallic=0.1f;
			mat.energy=0.05;
			mat.detailFactor=map.tileset==Tileset.james?0.0f:1.5e-4f;
		}else{
			mat.specular=Color4f(1.0f,1.0f,1.0f,1.0f);
			mat.metallic=0.0f;
			mat.energy=0.0f;
			mat.detailFactor=1.5e-4f;
		}
	}

	Material createMaterial(SacSoul!DagonBackend soul){
		auto mat=makeMaterial(scene.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=Transparent;
		mat.energy=20.0f;
		mat.diffuse=soul.texture;
		return mat;
	}
	Material createMaterial(SacGreenSoul!DagonBackend soul){
		auto mat=makeMaterial(scene.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=Transparent;
		mat.energy=20.0f;
		mat.diffuse=soul.texture;
		return mat;
	}

	Material createMaterial(SacParticle!DagonBackend particle){
		final switch(particle.type) with(ParticleType){
			case manafount, manalith, manahoar, shrine, firy, fire, fireball, firewall, cold, explosion, explosion2, speedUp, heal, scarabHit, relativeHeal, ghostTransition, ghost, lightningCasting, chainLightningCasting, needle, freeze, etherealFormSpark, shard, snowballShard, flurryShard, redVortexDroplet, blueVortexDroplet, spark, styxSpark, rend, castPersephone, castPersephone2, castPyro, castPyro2, castJames, castJames2, castStratos, castCharnel, castCharnel2, breathOfLife, wrathCasting, wrathExplosion1, wrathExplosion2, wrathParticle, rainbowParticle, rainOfFrogsCasting, frogExplosion, gnomeHit, warmongerHit, steam, ashParticle, volcanoAsh, smoke, dirt, dust, slowDust, splat, rock, bombardmentCasting, webDebris, oil, poison, relativePoison, swarmHit, slime, hoverBlood, blood, locustBlood, locustDebris, heart, bouncingHeart, tornadoDirt, tornadoCasting, bloodDrop, gibCloud, corpseFire, dustCloud, poisonCloud, steamCloud, boonPersephone, boonPyro, boonJames, boonStratos, boonCharnel, boonTransform, boonHealing, darkSmoke, buildingFire, darkFire:
				auto mat=makeMaterial(scene.shadelessMaterialBackend);
				mat.depthWrite=false;
				mat.blending=particle.type.among(styxSpark,rend,castJames2,ashParticle,smoke,dirt,dust,splat,rock,bombardmentCasting,oil,poison,relativePoison,swarmHit,slime,hoverBlood,blood,locustBlood,tornadoDirt,bloodDrop,gibCloud,dustCloud,poisonCloud,darkSmoke)?Transparent:Additive;
				if(particle.type==dust) mat.alpha=0.25f;
				mat.energy=particle.energy;
				mat.diffuse=particle.texture;
				mat.color=particle.color;
				return mat;
		}
	}

	std.typecons.Tuple!(Material[],Material[],Material,Material) createMaterials(SacCursor!DagonBackend sacCursor){
		auto materials=new Material[](sacCursor.textures.length);
		foreach(i;0..materials.length){
			auto mat=makeMaterial(scene.hudMaterialBackend);
			mat.blending=Transparent;
			mat.diffuse=sacCursor.textures[i];
			materials[i]=mat;
		}
		auto iconMaterials=new Material[](sacCursor.iconTextures.length);
		foreach(i;0..iconMaterials.length){
			auto mat=makeMaterial(scene.hudMaterialBackend);
			mat.blending=Transparent;
			mat.diffuse=sacCursor.iconTextures[i];
			iconMaterials[i]=mat;
		}
		auto mat=makeMaterial(scene.hudMaterialBackend);
		mat.blending=Transparent;
		mat.diffuse=sacCursor.invalidTargetIconTexture;
		auto invalidTargetIconMaterial=mat;
		mat=makeMaterial(scene.hudMaterialBackend2);
		mat.blending=Additive;
		mat.diffuse=sacCursor.sparkleTexture;
		mat.energy=20.0f;
		auto sparkleMaterial=mat;
		return tuple(materials,iconMaterials,invalidTargetIconMaterial,sparkleMaterial);
	}

	Material[] createMaterials(SacHud!DagonBackend sacHud){
		auto materials=new Material[](sacHud.textures.length);
		foreach(i;0..materials.length){
			bool spellReady=i==SacHud!DagonBackend.spellReadyIndex;
			auto mat=makeMaterial(spellReady?scene.hudMaterialBackend2:scene.colorHUDMaterialBackend);
			mat.blending=spellReady?Additive:Transparent;
			mat.diffuse=sacHud.textures[i];
			materials[i]=mat;
		}
		return materials;
	}

	Material createMaterial(SacCommandCone!DagonBackend sacCommandCone){
		auto material=makeMaterial(scene.shadelessMaterialBackend);
		material.depthWrite=false;
		material.blending=Additive;
		material.energy=1.0f;
		//material.diffuse=sacCommandCone.texture;
		//material.diffuse=makeTexture(makeOnePixelImage(Color4f(1.0f,1.0f,1.0f)));
		return material;
	}

	//uint ticks(){ return SDL_GetTicks(); }
	MonoTime time(){ return MonoTime.currTime(); }

	enum GL_GPU_MEM_INFO_TOTAL_AVAILABLE_MEM_NVX=0x9048;
	enum GL_GPU_MEM_INFO_CURRENT_AVAILABLE_MEM_NVX=0x9049;

	GLint getTotalGPUMemory(){
		GLint total_mem_kb = 0;
		glGetIntegerv(GL_GPU_MEM_INFO_TOTAL_AVAILABLE_MEM_NVX,
		              &total_mem_kb);
		return total_mem_kb;
	}

	GLint getAvailableGPUMemory(){
		GLint cur_avail_mem_kb = 0;
		glGetIntegerv(GL_GPU_MEM_INFO_CURRENT_AVAILABLE_MEM_NVX,
		              &cur_avail_mem_kb);
		return cur_avail_mem_kb;
	}


	enum hasAudio=true;
	@property AudioBackend!DagonBackend audio(){
		return scene.audio;
	}
	// (replays: the sounds of frames that are not shown, see ReplayControl)
	private bool silent(){ return controller&&controller.replay&&controller.replay.silent; }
	void loopingSoundSetup(StaticObject!DagonBackend object){
		if(audio&&!silent) audio.loopingSoundSetup(object);
	}
	void deleteLoopingSounds(){
		if(audio) audio.deleteLoopingSounds();
	}
	void updateAudioAfterRollback(){
		if(audio&&scene.state) audio.updateAudioAfterRollback(scene.state.current,scene.renderSide);
	}
	void queueDialogSound(int side,char[4] sound,DialogPriority priority){
		if(auto replay=controller?controller.replay:null){
			replay.addVoice(side,sound);
			if(replay.silent||replay.speed>2.0f) return; // (there is no time for them)
		}
		if(!audio||side!=-1&&side!=scene.renderSide) return;
		audio.queueDialogSound(sound,priority);
	}
	int getSoundDuration(char[4] sound){
		return AudioBackend!DagonBackend.getDuration(sound);
	}
	void preloadSound(char[4] sound){
		if(!audio) return;
		import nttData: samps;
		if(sound !in samps) return;
		AudioBackend!DagonBackend.getBuffer(sound);
	}
	void playSpellbookSound(int side,SpellbookSoundFlags flags,char[4] sound,float gain=1.0f){
		if(!audio||silent||side!=-1&&side!=scene.renderSide) return;
		final switch(scene.spellbookTab){
			case SpellType.creature: if(flags&SpellbookSoundFlags.creatureTab) break; return;
			case SpellType.spell: if(flags&SpellbookSoundFlags.spellTab) break; return;
			case SpellType.structure: if(flags&SpellbookSoundFlags.structureTab) break; return;
		}
		audio.playSound(sound,gain,true);
	}
	void stopSoundsAt(int id){
		if(!audio||silent) return;
		audio.stopSoundsAt(id);
	}
}

// TODO: get rid of code duplication here?
class ShapeSacCreatureFrame: Owner, Drawable{
	Vector2f[20] vertices;
	float[20] alpha;
	uint[3][16] indices;

	GLuint vao = 0;
	GLuint vbo = 0;
	GLuint abo = 0;
	GLuint eao = 0;

	this(Owner o){
		super(o);

		enum size=0.1f;
		enum border=0.5f*size;
		enum gap=0.0f;
		enum left=-border,right=1.0f+border;
		enum bottom=1.0f+border,top=-border;
		vertices[0]=Vector2f(left+gap,top);
		vertices[1]=Vector2f(left+gap+size,top);
		vertices[2]=Vector2f(left+gap+size,top-size);
		vertices[3]=Vector2f(right,top);
		vertices[4]=Vector2f(left+gap+size,top+size);

		vertices[5]=Vector2f(left,top+gap);
		vertices[6]=Vector2f(left+size,top+gap+size);
		vertices[7]=Vector2f(left,top+gap+size);
		vertices[8]=Vector2f(left-size,top+gap+size);
		vertices[9]=Vector2f(left,bottom-gap);

		enum largeAlpha=1.0f;
		enum smallAlpha=0.0f;

		alpha[0]=smallAlpha;
		alpha[1]=largeAlpha;
		alpha[2]=smallAlpha;
		alpha[3]=smallAlpha;
		alpha[4]=smallAlpha;

		alpha[5]=smallAlpha;
		alpha[6]=smallAlpha;
		alpha[7]=largeAlpha;
		alpha[8]=smallAlpha;
		alpha[9]=smallAlpha;

		indices[0]=[0,1,2];
		indices[1]=[1,3,2];
		indices[2]=[0,4,1];
		indices[3]=[4,3,1];

		indices[4]=[5,6,7];
		indices[5]=[8,5,7];
		indices[6]=[7,9,6];
		indices[7]=[8,9,7];

		foreach(i;10..20){
			vertices[i]=Vector2f(1.0f,1.0f)-vertices[i-10];
			alpha[i]=alpha[i-10];
		}
		foreach(i;8..16){
			indices[i]=indices[i-8][]+10;
			import std.algorithm: swap;
			swap(indices[i][1],indices[i][2]);
		}

		glGenBuffers(1, &vbo);
		glBindBuffer(GL_ARRAY_BUFFER, vbo);
		glBufferData(GL_ARRAY_BUFFER, vertices.length * float.sizeof * 2, vertices.ptr, GL_STATIC_DRAW);

		glGenBuffers(1, &abo);
		glBindBuffer(GL_ARRAY_BUFFER, abo);
		glBufferData(GL_ARRAY_BUFFER, alpha.length * float.sizeof, alpha.ptr, GL_STATIC_DRAW);

		glGenBuffers(1, &eao);
		glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, eao);
		glBufferData(GL_ELEMENT_ARRAY_BUFFER, indices.length * uint.sizeof * 3, indices.ptr, GL_STATIC_DRAW);

		glGenVertexArrays(1, &vao);
		glBindVertexArray(vao);
		glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, eao);

		glEnableVertexAttribArray(0);
		glBindBuffer(GL_ARRAY_BUFFER, vbo);
		glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 0, null);

		glEnableVertexAttribArray(1);
		glBindBuffer(GL_ARRAY_BUFFER, abo);
		glVertexAttribPointer(1, 1, GL_FLOAT, GL_FALSE, 0, null);

		glBindVertexArray(0);
	}

	~this(){
		glDeleteVertexArrays(1, &vao);
		glDeleteBuffers(1, &vbo);
		glDeleteBuffers(1, &abo);
		glDeleteBuffers(1, &eao);
	}

	void update(Duration dt){}

	void render(RenderingContext* rc){
		glDepthMask(0);
		glBindVertexArray(vao);
		glDrawElements(GL_TRIANGLES, cast(uint)indices.length * 3, GL_UNSIGNED_INT, cast(void*)0);
		glBindVertexArray(0);
		glDepthMask(1);
	}
}

class ShapeSubQuad: Owner, Drawable{
	Vector2f[4] vertices;
	Vector2f[4] texcoords;
	uint[3][2] indices;

	GLuint vao = 0;
	GLuint vbo = 0;
	GLuint tbo = 0;
	GLuint eao = 0;

	this(Owner o,float left,float top,float right,float bottom){
		super(o);

		vertices[0] = Vector2f(0, 1);
		vertices[1] = Vector2f(0, 0);
		vertices[2] = Vector2f(1, 0);
		vertices[3] = Vector2f(1, 1);

		texcoords[0] = Vector2f(left, bottom);
		texcoords[1] = Vector2f(left, top);
		texcoords[2] = Vector2f(right, top);
		texcoords[3] = Vector2f(right, bottom);

		indices[0][0] = 0;
		indices[0][1] = 2;
		indices[0][2] = 1;

		indices[1][0] = 0;
		indices[1][1] = 3;
		indices[1][2] = 2;

		glGenBuffers(1, &vbo);
		glBindBuffer(GL_ARRAY_BUFFER, vbo);
		glBufferData(GL_ARRAY_BUFFER, vertices.length * float.sizeof * 2, vertices.ptr, GL_STATIC_DRAW);

		glGenBuffers(1, &tbo);
		glBindBuffer(GL_ARRAY_BUFFER, tbo);
		glBufferData(GL_ARRAY_BUFFER, texcoords.length * float.sizeof * 2, texcoords.ptr, GL_STATIC_DRAW);

		glGenBuffers(1, &eao);
		glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, eao);
		glBufferData(GL_ELEMENT_ARRAY_BUFFER, indices.length * uint.sizeof * 3, indices.ptr, GL_STATIC_DRAW);

		glGenVertexArrays(1, &vao);
		glBindVertexArray(vao);
		glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, eao);

		glEnableVertexAttribArray(0);
		glBindBuffer(GL_ARRAY_BUFFER, vbo);
		glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 0, null);

		glEnableVertexAttribArray(1);
		glBindBuffer(GL_ARRAY_BUFFER, tbo);
		glVertexAttribPointer(1, 2, GL_FLOAT, GL_FALSE, 0, null);

		glBindVertexArray(0);
	}

	~this(){
		glDeleteVertexArrays(1, &vao);
		glDeleteBuffers(1, &vbo);
		glDeleteBuffers(1, &tbo);
		glDeleteBuffers(1, &eao);
	}

	void update(Duration dt){ }

	void render(RenderingContext* rc){
		glDepthMask(0);
		glBindVertexArray(vao);
		glDrawElements(GL_TRIANGLES, cast(uint)indices.length * 3, GL_UNSIGNED_INT, cast(void*)0);
		glBindVertexArray(0);
		glDepthMask(1);
	}
}

class ShapeSacStatsFrame: Owner, Drawable{
	Vector2f[8] vertices;
	Vector2f[8] texcoords;
	uint[3][4] indices;

	GLuint vao = 0;
	GLuint vbo = 0;
	GLuint tbo = 0;
	GLuint eao = 0;

	this(Owner o){
		super(o);

		vertices[0] = Vector2f(0, 0.5);
		vertices[1] = Vector2f(0, 0);
		vertices[2] = Vector2f(1, 0);
		vertices[3] = Vector2f(1, 0.5);

		vertices[4] = Vector2f(0, 1);
		vertices[5] = Vector2f(0, 0.5);
		vertices[6] = Vector2f(1, 0.5);
		vertices[7] = Vector2f(1, 1);

		texcoords[0] = Vector2f(0.5, 0.25-1.0/128);
		texcoords[1] = Vector2f(0.5, 0);
		texcoords[2] = Vector2f(0.75-1.0/128, 0);
		texcoords[3] = Vector2f(0.75-1.0/128, 0.25-1.0/128);

		texcoords[4] = Vector2f(0.5, 1.0/128);
		texcoords[5] = Vector2f(0.5, 0.25-0.5/128);
		texcoords[6] = Vector2f(0.75-1.0/128, 0.25-0.5/128);
		texcoords[7] = Vector2f(0.75-1.0/128, 1.0/128);

		indices[0][0] = 0;
		indices[0][1] = 2;
		indices[0][2] = 1;

		indices[1][0] = 0;
		indices[1][1] = 3;
		indices[1][2] = 2;

		indices[2][0] = 4;
		indices[2][1] = 6;
		indices[2][2] = 5;

		indices[3][0] = 4;
		indices[3][1] = 7;
		indices[3][2] = 6;

		glGenBuffers(1, &vbo);
		glBindBuffer(GL_ARRAY_BUFFER, vbo);
		glBufferData(GL_ARRAY_BUFFER, vertices.length * float.sizeof * 2, vertices.ptr, GL_STATIC_DRAW);

		glGenBuffers(1, &tbo);
		glBindBuffer(GL_ARRAY_BUFFER, tbo);
		glBufferData(GL_ARRAY_BUFFER, texcoords.length * float.sizeof * 2, texcoords.ptr, GL_STATIC_DRAW);

		glGenBuffers(1, &eao);
		glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, eao);
		glBufferData(GL_ELEMENT_ARRAY_BUFFER, indices.length * uint.sizeof * 3, indices.ptr, GL_STATIC_DRAW);

		glGenVertexArrays(1, &vao);
		glBindVertexArray(vao);
		glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, eao);

		glEnableVertexAttribArray(0);
		glBindBuffer(GL_ARRAY_BUFFER, vbo);
		glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 0, null);

		glEnableVertexAttribArray(1);
		glBindBuffer(GL_ARRAY_BUFFER, tbo);
		glVertexAttribPointer(1, 2, GL_FLOAT, GL_FALSE, 0, null);

		glBindVertexArray(0);
	}

	~this(){
		glDeleteVertexArrays(1, &vao);
		glDeleteBuffers(1, &vbo);
		glDeleteBuffers(1, &tbo);
		glDeleteBuffers(1, &eao);
	}

	void update(Duration dt){ }

	void render(RenderingContext* rc){
		glDepthMask(0);
		glBindVertexArray(vao);
		glDrawElements(GL_TRIANGLES, cast(uint)indices.length * 3, GL_UNSIGNED_INT, cast(void*)0);
		glBindVertexArray(0);
		glDepthMask(1);
	}
}

class ShapeCooldown: Owner, Drawable{
	Vector2f[6] vertices;
	float[6] index;
	uint[3][4] indices;

	GLuint vao = 0;
	GLuint vbo = 0;
	GLuint vio = 0;
	GLuint eao = 0;

	this(Owner o){
		super(o);
		auto unit = sqrt(0.5f);
		vertices[0] = Vector2f(0, 0);
		vertices[1] = Vector2f(0, -unit);
		vertices[2] = Vector2f(unit, 0);
		vertices[3] = Vector2f(0, unit);
		vertices[4] = Vector2f(-unit, 0);
		vertices[5] = vertices[1];

		index=[0,1,2,3,4,5];

		indices[0] = [0,2,1];
		indices[1] = [0,3,2];
		indices[2] = [0,4,3];
		indices[3] = [0,5,4];

		glGenBuffers(1, &vbo);
		glBindBuffer(GL_ARRAY_BUFFER, vbo);
		glBufferData(GL_ARRAY_BUFFER, vertices.length * float.sizeof * 2, vertices.ptr, GL_STATIC_DRAW);

		glGenBuffers(1, &vio);
		glBindBuffer(GL_ARRAY_BUFFER, vio);
		glBufferData(GL_ARRAY_BUFFER, index.length * int.sizeof, index.ptr, GL_STATIC_DRAW);

		glGenBuffers(1, &eao);
		glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, eao);
		glBufferData(GL_ELEMENT_ARRAY_BUFFER, indices.length * uint.sizeof * 3, indices.ptr, GL_STATIC_DRAW);

		glGenVertexArrays(1, &vao);
		glBindVertexArray(vao);
		glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, eao);

		glEnableVertexAttribArray(0);
		glBindBuffer(GL_ARRAY_BUFFER, vbo);
		glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 0, null);

		glEnableVertexAttribArray(1);
		glBindBuffer(GL_ARRAY_BUFFER, vio);
		glVertexAttribPointer(1, 1, GL_FLOAT, GL_FALSE, 0, null);

		glBindVertexArray(0);
	}

	~this(){
		glDeleteVertexArrays(1, &vao);
		glDeleteBuffers(1, &vbo);
		glDeleteBuffers(1, &vio);
		glDeleteBuffers(1, &eao);
	}

	void update(Duration dt){ }

	void render(RenderingContext* rc){
		glDepthMask(0);
		glBindVertexArray(vao);
		glDrawElements(GL_TRIANGLES, cast(uint)indices.length * 3, GL_UNSIGNED_INT, cast(void*)0);
		glBindVertexArray(0);
		glDepthMask(1);
	}
}

class SacrificeBoneMesh: BoneMesh{
	static bool hideSxmdSeams = false;
	size_t seamFaceStart = 0;
	size_t seamFaceCount = 0;

	this(Owner owner){
		super(owner);
	}

	override void render(RenderingContext* rc){
		if(!canRender)
			return;
		glBindVertexArray(vao);
		if(hideSxmdSeams && seamFaceCount != 0){
			assert(seamFaceStart <= indices.length);
			assert(seamFaceCount <= indices.length - seamFaceStart);

			if (seamFaceStart != 0)
				glDrawElements(GL_TRIANGLES, cast(uint)seamFaceStart * 3,
					GL_UNSIGNED_INT, cast(void*)0);

			const size_t after = seamFaceStart + seamFaceCount;
			if (after < indices.length)
				glDrawElements(GL_TRIANGLES, cast(uint)(indices.length - after) * 3,
					GL_UNSIGNED_INT, cast(void*)(after * 3 * uint.sizeof));
		}else{
			glDrawElements(GL_TRIANGLES, cast(uint)indices.length * 3,
				GL_UNSIGNED_INT, cast(void*)0);
		}
		glBindVertexArray(0);
	}
}

// Copies the state of matching elements (chat text input, cursor and view range) and the keyboard focus from an old
// lobby form into a freshly built one for another number of slots. Slot subtrees ("tols") are matched by their slot
// ordinal, non-slot elements by their id and occurrence outside slot subtrees.
void preserveLobbyFormState(ref SacFormState!DagonBackend target,ref const(SacFormState!DagonBackend) source){
	static int[] slotOrdinals(const(ElementState)[] elements){
		auto result=new int[](elements.length);
		size_t[] ends;
		int[] slots;
		int numSlotForms=0;
		foreach(i,ref e;elements){
			while(ends.length&&i>=ends[$-1]){
				ends.length=ends.length-1;
				slots.length=slots.length-1;
			}
			int slot=slots.length?slots[$-1]:-1;
			if(e.type==.form.ElementType.form){
				if(e.id=="tols") slot=numSlotForms++;
				result[i]=slot;
				if(e.numChildren>0){
					ends~=i+1+e.numChildren;
					slots~=slot;
				}
			}else result[i]=slot;
		}
		return result;
	}
	auto targetElements=target.elements.data;
	auto sourceElements=source.elements.data;
	if(!sourceElements.length||!targetElements.length) return;
	auto targetSlots=slotOrdinals(targetElements);
	auto sourceSlots=slotOrdinals(sourceElements);
	struct Key{
		int slot;
		char[4] id;
	}
	size_t[][Key] targetByKey;
	foreach(j,ref e;targetElements) targetByKey[Key(targetSlots[j],e.id)]~=j;
	size_t[Key] used;
	size_t[] sourceToTarget;
	sourceToTarget.length=sourceElements.length;
	foreach(i,ref e;sourceElements){
		auto key=Key(sourceSlots[i],e.id);
		size_t k=used.get(key,0);
		size_t j=size_t.max;
		if(auto list=key in targetByKey){
			if(k<(*list).length){
				j=(*list)[k];
				used[key]=k+1;
			}
		}
		sourceToTarget[i]=j;
		if(j>=targetElements.length) continue;
		if(e.type==.form.ElementType.entrybox&&targetElements[j].type==.form.ElementType.entrybox){
			target.elements[j].textInput.length=0;
			target.elements[j].textInput.reserve(e.textInput.length);
			foreach(char c;e.textInput.data) target.elements[j].textInput~=c;
			target.elements[j].textCursor=e.textCursor;
			target.elements[j].textStart=e.textStart;
			target.elements[j].textEnd=e.textEnd;
			target.elements[j].searchText=e.searchText;
			target.elements[j].searchCursor=e.searchCursor;
		}
	}
	if(source.activeIndex>=0&&cast(size_t)source.activeIndex<sourceToTarget.length){
		size_t j=sourceToTarget[source.activeIndex];
		if(j<targetElements.length) target.activeIndex=cast(int)j;
	}
}
