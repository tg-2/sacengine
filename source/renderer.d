// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

import translation: translated;
import dlib.math.portable;
import dlib.math.vector, dlib.math.matrix, dlib.math.quaternion, dlib.math.transformation, dlib.math.utils: Axis, degtorad;
import dlib.image.color;
import std.stdio;
import std.algorithm: min, max, among, map, filter, all, any, splitter, swap, countUntil, canFind;
import std.range: iota, walkLength, enumerate;
import std.typecons: tuple, Tuple;
import std.conv: to;
import std.format: format;
import std.string: startsWith, replace;
import particlecache: ParticleCache;
import widgetrenderer: WidgetRenderer, StaticRenderer;
import creaturerenderer: CreatureRenderer;
import meshbatch;
import weather, weathervisuals;
import std.exception: enforce;
import state,sacobject,sacspell,nttData,sacmap,levl,form,sacform,sacfont;
import trig_state: genericTriggerText, triggerResourceFilename, triggerSpeechEmotion, godPictureTicks;
import trig: godToString, narratorToString, TrigGod, TrigNarrator, TrigColor, TrigEmotion, Trigger, TrigActorGod, TrigSpeechWithTextAction, TrigSpeechGodSaysTextWithSampleAction;
import util;
import menutunnel: MenuTunnel;
import replaylist: replaysFormTag;
import ritualvisuals, animatedeadvisuals;
import beaconvisuals;
import smk;
import core.time: MonoTime;

struct Camera{
	int target=0;
	float distance=6.0f;
	float floatingHeight=2.0f;
	float zoom=0.125f;
	float targetZoom=0.125f;
	float minimapZoom=2.7f;
	float focusHeight;
	bool centering=false;
	enum rotationSpeed=0.95f*pi!float;
	enum slowRotationSpeed=0.2f*pi!float;
	float lastTargetFacing;

	int width,height;
	Vector3f position=Vector3f(1270.0f,1270.0f,2.0f);
	float turn=0.0f,pitch=-90.0f,roll=0.0f; // TODO: use radians
	float pitchOffset=0.0f;
}

struct Mouse(B){
	float x,y;
	float leftButtonX,leftButtonY;
	bool visible,showFrame;
	enum Status{
		standard,
		rectangleSelect,
		xmenu,
		icon,
	}
	bool dragging;
	bool rotating;
	Status status;
	MouseIcon icon;
	SacSpell!B spell;
	bool additiveSelect=false;
	auto cursor=Cursor.normal;
	Target target;
	Target xmenuTarget;
	SacSpell!B targetSpell;
	char[4] xmenuTargetId=0;
	char[4] xmenuCenterTargetId=0;
	char[4] xmenuMiddleTargetId=0;
	float xmenuOffsetX=0,xmenuOffsetY=0;
	int xmenuFrame;
	bool xmenuVisible=false;
	bool targetValid;
	bool inHitbox=false;
	int frame=0;
	int targetUpdateFrame=0;
	enum mouseoverBoxDelay=0.5f*updateFPS;
	Target cachedTarget;
	float cachedTargetX,cachedTargetY;
	int cachedTargetFrame;
	enum targetCacheDelta=10.0f;
	enum minimapTargetCacheDelta=2.0f;
	enum targetCacheDuration=3*updateFPS/4;
	enum Location{
		scene,
		minimap,
		selectionRoster,
		spellbook,
	}
	Location loc;
	bool menuMode;
	@property bool onMinimap(){ return loc==Location.minimap; }
	@property bool onSelectionRoster(){ return loc==Location.selectionRoster; }
	@property bool onSpellbook(){ return loc==Location.spellbook; }
}

struct ActiveChatMessage{
	int index;
	int offset;
	int height;
	int frame;
	bool fromNetwork;
}
struct ActiveChatMessages{
	Array!ActiveChatMessage messages;
	int[2] chatMessageIndex=0;
	int chatMessageLowerBound=0;
	bool[480] occupied=false;
	int frame=0;
	int lastStateFrame=0; // (replays)
	void update(){ frame+=1; }
	void restart(){ // (all messages are considered again)
		messages.length=0;
		chatMessageIndex[]=0;
		occupied[]=false;
	}
	void add(int index,int height,int topOffset,int gapSize,bool fromNetwork,int frame){
		int offset=topOffset; // TODO: delay messages instead if nothing is found
		int curGap=gapSize;
		foreach(i,x;occupied){
			if(x) curGap=0;
			else ++curGap;
			if(i>=topOffset+height&&curGap>=gapSize+height&&(i+1>=occupied.length||!occupied[i+1])){
				occupied[i-height..i]=true;
				offset=to!int(i-height);
				break;
			}
		}
		messages~=ActiveChatMessage(index,offset,height,frame,fromNetwork);
	}
	void remove(int localIndex){
		occupied[messages[localIndex].offset..min(messages[localIndex].offset+messages[localIndex].height,$)]=false;
		swap(messages[localIndex],messages[$-1]);
		messages.length=messages.length-1;
	}
	void clearSidechannelMessages(){
		for(int i=0;i<messages.length;){
			if(messages[i].fromNetwork) remove(i);
			else i++;
		}
	}
}

float advanceTriggerCinematics(float amount,bool active,float dt){
	amount=max(0.0f,min(amount,1.0f));
	auto target=active?1.0f:0.0f;
	if(amount<target) return min(amount+dt,target);
	return max(amount-dt,target);
}

// a list of the keyboard options: lines separated by '\n', a name and keys separated by '\t'
struct KeyboardList{
	Array!char lines;
	int numLines=0;
	int selection=-1;
	int scroll=0, scrollMax=0;
}

// the mouse of the player whom an observer watches (see playerview.d)
struct PlayerCursor(B){
	bool visible=false;
	enum Location{
		scene, // position in the world
		minimap, // position in the world, shown on the minimap
		screen, // position on the screen
	}
	Location location;
	Vector3f position;
	Cursor cursor;
	bool showIcon=false;
	MouseIcon icon;
	SacSpell!B spell;
	bool targetValid=true;
	int side=-1;
}

// controls of a replay on the screen (see replaycontrol.d and SacScene.replayControl)
enum ReplayButton{ none, timeline, back, playBackwards, pause, play, forward, slower, faster }
struct ReplayBar{
	bool visible=false;
	int frame,lastFrame;
	int shownFrame; // (different from frame while seeking)
	bool paused,backwards;
	float speed=1.0f;
	ReplayButton hovered;
	int numBuffered=0;
	int[2][32] buffered; // (start and end of the parts that can be reached quickly, see ReplayControl.bufferedParts)
	float seekProgress=1.0f;

	// layout in units of the HUD scaling, relative to the top left corner
	enum width=300, height=30;
	enum timelineLeft=8, timelineWidth=width-2*timelineLeft, timelineTop=4, timelineHeight=5;
	enum buttonTop=12, buttonWidth=15, buttonHeight=14, buttonsLeft=(width-5*buttonWidth)/2;
	enum slowerLeft=196, speedWidth=26, fasterLeft=slowerLeft+buttonWidth+speedWidth;
	static immutable ReplayButton[] buttons=[ReplayButton.back,ReplayButton.playBackwards,ReplayButton.pause,ReplayButton.play,ReplayButton.forward,
	                                         ReplayButton.slower,ReplayButton.faster];
	static int left(ReplayButton button){
		if(button==ReplayButton.slower) return slowerLeft;
		if(button==ReplayButton.faster) return fasterLeft;
		return buttonsLeft+buttonWidth*(button-ReplayButton.back);
	}
	static Vector2f position(B)(ref RenderInfo!B info){ // (above the spellbook)
		return Vector2f(0.5f*(info.width-info.hudScaling*width),info.height-info.hudScaling*((info.hudVisible?84.0f:4.0f)+height));
	}
	static ReplayButton buttonAt(Vector2f position){ // (in units of the HUD scaling)
		if(!(0.0f<=position.x&&position.x<width&&0.0f<=position.y&&position.y<height)) return ReplayButton.none;
		if(position.y<buttonTop) return ReplayButton.timeline;
		foreach(button;buttons)
			if(left(button)<=position.x&&position.x<left(button)+buttonWidth) return button;
		return ReplayButton.none;
	}
	static bool contains(Vector2f position){ return 0.0f<=position.x&&position.x<width&&0.0f<=position.y&&position.y<height; }
	int frameAt(float x){ // (on the timeline)
		auto fraction=max(0.0f,min((x-timelineLeft)/timelineWidth,1.0f));
		return cast(int)(cast(double)fraction*lastFrame+0.5);
	}
	static string description(ReplayButton button){ // (with the keys, see SacScene.replayControl)
		final switch(button) with(ReplayButton){
			case none,timeline: return null;
			case back: return translated("10 seconds back (Page Up, with Shift one minute)");
			case playBackwards: return translated("Play backwards (R)");
			case pause: return translated("Pause (Space; , and . show single frames)");
			case play: return translated("Play (Space)");
			case forward: return translated("10 seconds forward (Page Down, with Shift one minute)");
			case slower: return translated("Slower ([, Backspace: normal speed)");
			case faster: return translated("Faster (], Backspace: normal speed)");
		}
	}
}

struct RenderInfo(B){
	int renderSlot=-1;
	int renderSide=-1;
	float hudScaling;
	int hudSoulFrame=0;
	bool hudVisible=true;
	bool minimapVisible=true;
	Mouse!B mouse;
	PlayerCursor!B playerCursor;
	struct MouseSparkle{
		float x,y;
		int frame=0;
	}
	Array!MouseSparkle mouseSparkles;
	Camera camera;
	int windowWidth;
	int windowHeight;
	bool centerViewport=true;
	@property int width(){ return camera.width; }
	@property int height(){ return camera.height; }
	@property int xOffset(){ return centerViewport ? (windowWidth-cast(int)(width*screenScaling))/2 : 0; }
	@property int yOffset(){ return centerViewport ? (windowHeight-cast(int)(height*screenScaling))/2 : 0; }
	float screenScaling;
	float triggerCinematicsAmount=0.0f;
	auto spellbookTab=SpellType.creature;
	ActiveChatMessages activeChatMessages;
	bool replay=false; // the frame of the game state can go back and stand still, chat messages are shown according to it
	ReplayBar replayBar;
	bool fpsVisible=false; // toggled with F8
	string statusLabel; // short text from a mod (mods.d), shown under the FPS box
	int fps=0;
	int frame=-1; // number of the current frame of the game, shown next to the FPS box (--show-frame; -1: hidden)
	bool textCursorVisible=true; // blinking text cursor in the focused entry box (blink phase)
	float resynchProgress=float.nan; // progress of a resynchronization over the network (NaN: hidden)
	float startCountdownProgress=float.nan; // loading bar before the synchronized game start (NaN: hidden)
	bool loadingScreenVisible=false;
	bool gameBlackedOut=false; // the game state is being built or the game has not started yet, only forms are drawn
	float startFade=0.0f; // black over the game screen at the start of a game, in [0,1], also below the forms (see SacScene.updateStartFade)
	bool menuTunnelVisible=false; // the moving tunnel of the original's menus is drawn behind the forms (menutunnel.d)
	bool topFormModal=false; // only the last form reacts to the mouse (dialogs of the main menu over titl)
	float screenFade=0.0f; // black over everything but the cursor, in [0,1] (end of the game, see SacScene.updateEndForm)
	string lobbyMapFilename=null; // map shown in the lobby (preview picture)
	Array!(Array!char) lobbyChat; // lines of the lobby chat ("name: message")
	Array!char lobbyConfiguration; // game configuration shown below the map picture in the lobby, one line per setting ('\n')
	int lobbyConfigurationSelection=-1; // selected line of the game configuration (-1: none)
	int lobbyChatScroll=0; // rows that the lobby chat is scrolled up (limited by the renderer, which knows the rows)
	int lobbyChatScrollMax=0; // (set by the renderer)
	int lobbyConfigurationScroll=0, lobbyConfigurationScrollMax=0; // rows that the game configuration in the lobby is scrolled down
	// lists to choose from, each form with its own entries, scroll position and selection
	static struct FormList{
		string[] entries; // (maps: filenames)
		Array!char lines; // the text shown, one line per entry
		int scroll=0, scrollMax=0; // rows that the list is scrolled down (limited by the renderer, which knows the rows)
		int selection=-1; // (highlighted, -1: none)
		string selected(){ return 0<=selection&&selection<entries.length?entries[selection]:null; }
	}
	FormList gameSettingsMaps; // game settings form (cgam): maps that the host can choose (element spam)
	FormList scenarios; // scenario screen of the main menu (form g_1p, element spam)
	FormList audioDevices; // Options: OpenAL devices (form prvf, element vrps)
	FormList savedWizards; // saved wizards of a campaign (form rost, element rost)
	FormList campaigns; // campaigns (form ccmp, element camp)
	FormList savedGames; // saved games (forms sgam and lgam, element list)
	Array!char savedGameInfo; // (textbox desc)
	B.Texture savedGamePicture=null; // (picture thmb, null: none)
	FormList replays; // recorded games (Load Game, Replays: element list)
	Array!char replayInfo; // (the chosen one: textbox desc)
	int replayInfoScroll=0, replayInfoScrollMax=0; // (limited and set by the renderer)
	string replayMapFilename=null; // (preview of its map)
	Array!char savedWizardInfo; // (form rost, textbox cinf)
	int savedWizardInfoScroll=0, savedWizardInfoScrollMax=0; // (limited and set by the renderer)
	char[4] wizardPreview=0; // wizard shown in the canvas swiz of the forms rost and newc (0: none)
	string wizardPreviewName, wizardPreviewTypeName; // (the name is not shown if it is null)
	float wizardPreviewTurn=0.0f, wizardPreviewTilt=0.0f; // (turned with the mouse)
	FormList* formList(char[4] tag)return{ // (list shown in this form, null: none)
		switch(tag){
			case "magc": return &gameSettingsMaps;
			case "p1_g": return &scenarios;
			case "fvrp": return &audioDevices;
			case "tsor": return &savedWizards;
			case "pmcc": return &campaigns;
			case "mags","magl": return &savedGames;
			case replaysFormTag: return &replays;
			default: return null;
		}
	}
	Array!char mainMenuJoinText; // (main menu, form Gjoi: the progress of joining, textbox prog)
	Array!char internetGamePlayers; // Internet, form Ginf
	Array!char scenarioMapInfo; // (scenario screen: lines about the chosen map, textbox ipam)
	string[6] missionObjectives; // (game menu, form mobj: text elements obj1 to obj6)
	bool[6] missionObjectivesCompleted; // (greyed)
	string speechHistorySpeaker, speechHistoryText; // (game menu, form hist: text elements spkr and spch)
	string optionsAudioDevice; // (Options, sound: textbox prov)
	bool optionsAudioDeviceShown;
	KeyboardList[8] keyboardLists; // (Options, Keyboard: keym, keyo; Add New Binding: clst, slst; Internet: glst, plst; LAN: egam; Options, Graphics: resn; see Renderer.keyboardListIds)
	bool keyboardListsShown; // (Options in the main menu: the keyboard subform is shown)
	bool resolutionListShown; // (Options in the main menu: the graphics subform is shown)
	int lobbyNumSlots=0;
	ulong lobbyLockedSlots=0; // (bit mask) slots of the game without an altar: a lock instead of the number
	float loadingProgress=0.0f;
	string loadingMapFolder=null;
	static struct SynchronizationRow{
		string name=null; // null: player not known yet
		float progress=0.0f;
	}
	Array!SynchronizationRow synchronizationRows; // one per slot, empty: synchronization form hidden
}

/// How a mod (mods.d) changes the drawing of one creature in a pass: the mod
/// drew it itself, or it is drawn with these meshes and materials instead of
/// its own, keeping its pose and effects.
struct CreatureOverride(B){
	int id;
	SacObject!B sacObject;
	bool skip;
	B.BoneMesh[] meshes;
	B.Material[] opaqueMaterials,transparentMaterials,shadowMaterials;
}

struct Renderer(B){
	ParticleCache!B particleCache; // emitter particles on the GPU
	WidgetRenderer!B widgetRenderer; // widgets of the map, instanced
	StaticRenderer!B staticRenderer; // static objects (buildings), instanced
	CreatureRenderer!B creatureRenderer; // creatures, instanced
	MeshBatch!B meshBatch; // effects, instanced
	BoneBatch!B boneBatch; // effects with bone meshes, instanced
	MorphBatch!B morphBatch; // morphing effects, instanced
	SacSky!B sacSky;
	void createSky(){
		sacSky=new SacSky!B();
	}
	SacSoul!B sacSoul;
	SacGreenSoul!B sacGreenSoul=null;
	static struct SoulOpt{
		bool refuseGreenSouls;
	}
	void createSouls(SoulOpt options){
		sacSoul=new SacSoul!B();
		if(!options.refuseGreenSouls)
			sacGreenSoul=new SacGreenSoul!B();
	}
	SacObject!B sacDebris;
	SacExplosion!B createExplosion(){
		enum nU=4,nV=4;
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Additive;
		mat.energy=2.0f;
		mat.diffuse=texture;
		auto frames=typeof(return).createMeshes();
		return SacExplosion!B(texture,mat,frames);
	}
	SacExplosion!B explosion;
	SacBlueRing!B createBlueRing(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Additive;
		mat.energy=20.0f;
		mat.diffuse=texture;
		auto frames=typeof(return).createMeshes();
		return SacBlueRing!B(texture,mat,frames);
	}
	SacBlueRing!B blueRing;
	SacLevelUpRing!B createLevelUpRing(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Additive;
		mat.energy=20.0f;
		mat.diffuse=texture;
		auto frames=typeof(return).createMeshes();
		return SacLevelUpRing!B(texture,mat,frames);
	}
	SacLevelUpRing!B levelUpRing;
	SacLevelDownRing!B createLevelDownRing(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Additive;
		mat.energy=20.0f;
		mat.diffuse=texture;
		auto frames=typeof(return).createMeshes();
		return SacLevelDownRing!B(texture,mat,frames);
	}
	SacLevelDownRing!B levelDownRing;
	SacVortex!B createVortex(){
		SacVortex!B result;
		result.loadTextures();
		result.rimMeshes=typeof(return).createRimMeshes();
		result.redRimMat=B.makeMaterial(B.shadelessBoneMaterialBackend);
		result.redRimMat.depthWrite=false;
		result.redRimMat.blending=B.Blending.Additive;
		result.redRimMat.energy=10.0f;
		result.redRimMat.diffuse=result.redRim;
		result.blueRimMat=B.makeMaterial(B.shadelessBoneMaterialBackend);
		result.blueRimMat.depthWrite=false;
		result.blueRimMat.blending=B.Blending.Additive;
		result.blueRimMat.energy=10.0f;
		result.blueRimMat.diffuse=result.blueRim;
		result.centerMeshes=typeof(return).createCenterMeshes();
		result.redCenterMat=B.makeMaterial(B.shadelessBoneMaterialBackend);
		result.redCenterMat.depthWrite=false;
		result.redCenterMat.blending=B.Blending.Additive;
		result.redCenterMat.energy=1.0f;
		result.redCenterMat.diffuse=result.redCenter;
		result.blueCenterMat=B.makeMaterial(B.shadelessBoneMaterialBackend);
		result.blueCenterMat.depthWrite=false;
		result.blueCenterMat.blending=B.Blending.Additive;
		result.blueCenterMat.energy=1.0f;
		result.blueCenterMat.diffuse=result.blueCenter;
		return result;
	}
	SacVortex!B vortex;
	SacBuildingPortal!B createBuildingPortal(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.buildingPortalMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Transparent; // (original: material 0xa011008)
		mat.energy=4.0f;
		mat.diffuse=texture;
		return SacBuildingPortal!B(texture,mat,typeof(return).createMesh());
	}
	SacBuildingPortal!B buildingPortal;
	static void renderBuildingPortal(ref Building!B building,BuildingPortalEffect* portal,Renderer!B* self,ObjectState!B state,RenderInfo!B* info,B.RenderContext rc){
		if(portal.fade<=0.0f||building.componentIds.length==0) return;
		auto basePosition=building.position(state);
		if(state.fogOfWar3d&&building.side!=info.renderSide&&!state.positionExploredBySide(info.renderSide,basePosition)) return;
		auto facing=facingQuaternion(building.facing);
		auto position=basePosition+rotate(facing,building.sacBuilding.victimPosition);
		auto rotation=facing*pitchQuaternion(0.5f*pi!float);
		self.buildingPortal.material.backend.setTransformation(position,rotation,rc);
		self.buildingPortal.setParameters(building.id,portal.radius*portal.fade,state.frame);
		self.buildingPortal.mesh.render(rc);
	}
	// convert and desecration rituals (see ritualvisuals.d)
	static void renderRituals(ref Effects!B effects,Renderer!B* self,ObjectState!B state,RenderInfo!B* info,B.RenderContext rc){
		auto materials=&self.ritual.materials;
		auto batch=&self.meshBatch;
		auto bones=&self.boneBatch;
		void addBolt(RitualBoltParameters parameters,uint seed,int frame,Vector3f start,Vector3f end,Vector2f part){
			if(!(part.x<part.y)||isNaN(start.x)||isNaN(end.x)) return;
			auto mesh=self.ritual.getBolt(frame);
			foreach(strand;0..parameters.numStrands){
				Matrix4f[numRitualBoltSegments+1] pose;
				ritualBoltPose(pose,parameters,seed,strand,frame,start,end,part.x,part.y);
				bones.add(mesh,Matrix4f.identity,pose[],rc.information);
			}
		}
		foreach(type;0..self.ritual.numTypes){
			bool any=false;
			foreach(ref ritual;effects.rituals.data) any|=ritual.type==type&&ritual.visualsStarted;
			if(!any) continue;
			{
				auto material=materials.cloud[type];
				material.bind(rc);
				B.disableCulling();
				scope(success) material.unbind(rc);
				foreach(ref ritual;effects.rituals.data) if(ritual.type==type&&ritual.visualsStarted){
					auto frame=ritual.visualFrame, alpha=ritualCloudAlpha(frame,ritual.visualStopFrame);
					if(alpha<=0.0f) continue;
					auto position=ritual.cloudPosition;
					// the noise is fixed to the world and moves by one unit (1/320 cell) per frame along each axis
					Vector3f phase;
					foreach(k,ref x;phase.arrayof) x=fmod((position.arrayof[k]+frame)/320.0f,32.0f);
					material.backend.setAlpha(alpha);
					material.backend.setTransformation(position,Quaternionf.identity(),rc);
					B.setRitualCloud(0.5f*(1.0f+alpha)*ritualCloudRadii,phase,info.camera.position-position,self.ritual.cloudTextureFrame(frame));
					self.ritual.cloud.render(rc);
				}
			}
			foreach(ref ritual;effects.rituals.data) if(ritual.type==type&&ritual.visualsStarted){
				auto radius=ritualColumnRadius(ritual.visualFrame,ritual.visualStopFrame);
				if(radius>0.0f) batch.add(self.ritual.getColumn(ritual.visualFrame),modelTransformationScaled(ritual.victimPosition,Quaternionf.identity(),Vector3f(radius,radius,ritualColumnHeight)));
			}
			batch.flush(materials.column[type],rc,false);
			foreach(ref ritual;effects.rituals.data) if(ritual.type==type&&ritual.visualsStarted){
				auto mesh=self.ritual.getStreamer(ritual.visualFrame);
				foreach(k;0..numRitualStreamers){
					Matrix4f[ritualStreamerLength] pose;
					if(ritualStreamerPose(pose,ritual.visualSeed,k,ritual.visualFrame,ritual.visualStopFrame,ritual.victimPosition))
						bones.add(mesh,Matrix4f.identity,pose[],rc.information);
				}
			}
			bones.flush(materials.streamer[type],rc,false);
			foreach(ref ritual;effects.rituals.data) if(ritual.type==type&&ritual.visualsStarted){
				foreach(start;ritual.cloudBolts) if(start>=0){
					auto part=RitualBolt(start,start+2*ritualCloudBoltFrames).visiblePart(ritual.frame,ritualCloudBoltFrames,ritualCloudBoltFrames);
					addBolt(cloudBoltParameters,ritual.visualSeed+start,ritual.frame-start,ritualCloudBoltStart(ritual.visualSeed,start,ritual.cloudPosition),ritual.victimCenter,part);
				}
			}
			bones.flush(materials.bolt[type],rc,false);
			foreach(ref ritual;effects.rituals.data) if(ritual.type==type&&ritual.visualsStarted){
				foreach(start;ritual.cloudBolts) if(start>=0){
					auto age=ritual.frame-start-ritualCloudBoltFrames;
					if(age<0||age>=ritualSparkLifetime) continue;
					foreach(k;0..numRitualSparks){
						RitualSprite spark;
						if(ritualSpark(ritual.visualSeed,start,k,age,ritual.victimCenter,ritual.victimExtent,spark))
							batch.add(self.ritual.sprites[spark.frame],modelSpriteTransformationScaled(spark.position,spark.size,rc));
					}
				}
			}
			batch.flush(materials.spark[type],rc);
		}
		foreach(ref ritual;effects.rituals.data) if(ritual.visualsStarted){
			auto frame=ritual.visualFrame, stopFrame=ritual.visualStopFrame;
			foreach(age;0..ritualSkullLifetime){
				if(age>frame) break;
				if(stopFrame>=0&&frame-age>stopFrame) continue;
				RitualSprite skull;
				if(ritualSkull(ritual.visualSeed,frame,age,ritual.victimPosition,skull))
					batch.add(self.ritual.sprites[skull.frame],modelSpriteTransformationScaled(skull.position,skull.size,rc));
			}
		}
		batch.flush(materials.skull,rc);
		foreach(ref ritual;effects.rituals.data){
			addBolt(victimBoltParameters,ritual.visualSeed+1,ritual.frame,ritual.victimCenter,ritual.victimCenter+Vector3f(0.0f,0.0f,30.0f),ritual.victimBolt.visiblePart(ritual.frame,6,6));
			auto part=ritual.globeBolt.visiblePart(ritual.frame,15,15);
			if(part.x<part.y&&ritual.targetWizard){
				auto end=state.movingObjectReadById!(.center,()=>Vector3f.init)(ritual.targetWizard);
				addBolt(globeBoltParameters,ritual.visualSeed+2,ritual.frame,ritual.vortex.position,end,part);
			}
		}
		bones.flush(materials.lightning,rc,false);
		foreach(ref ritual;effects.rituals.data){
			foreach(k,ref beam;ritual.beams){
				auto part=beam.visiblePart(ritual.frame,20,13);
				if(!(part.x<part.y)) continue;
				auto start=state.movingObjectReadById!(.needlePosition,()=>Vector3f.init)(ritual.sacDoctors[k]);
				addBolt(beamParameters,ritual.visualSeed+3+cast(int)k,ritual.frame,start,ritual.victimCenter,part);
			}
		}
		bones.flush(materials.beam,rc,false);
	}
	SacTether!B createTether(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessBoneMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Additive;
		mat.energy=15.0f;
		mat.diffuse=texture;
		auto frames=typeof(return).createMeshes();
		return SacTether!B(texture,mat,frames);
	}
	SacTether!B tether;
	SacGuardianTether!B createGuardianTether(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessBoneMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Additive;
		mat.energy=5.0f;
		mat.diffuse=texture;
		auto frames=typeof(return).createMeshes();
		return SacGuardianTether!B(texture,mat,frames);
	}
	SacGuardianTether!B guardianTether;
	SacRitual!B createRitual(){
		SacRitual!B result;
		B.Material make(B.MaterialBackend backend,int blending,float energy,string texture){
			auto mat=B.makeMaterial(backend);
			mat.depthWrite=false;
			mat.blending=blending;
			mat.energy=energy;
			mat.diffuse=typeof(result).loadTexture(texture);
			return mat;
		}
		with(result.materials){
			static immutable columnTextures=["scyl","dcyl"], cloudTextures=["scld","dcld"], streamerTextures=["sacs","dess"];
			static immutable boltTextures=["sltn","dltn"], sparkTextures=["sspk","dspk"];
			foreach(type;0..result.numTypes){
				column[type]=make(B.shadelessMaterialBackend,B.Blending.Additive,5.0f,columnTextures[type]);
				cloud[type]=make(B.ritualCloudMaterialBackend,B.Blending.Transparent,5.0f,cloudTextures[type]);
				streamer[type]=make(B.shadelessBoneMaterialBackend,B.Blending.Additive,10.0f,streamerTextures[type]);
				bolt[type]=make(B.shadelessBoneMaterialBackend,B.Blending.Additive,15.0f,boltTextures[type]);
				spark[type]=make(B.shadelessMaterialBackend,B.Blending.Additive,10.0f,sparkTextures[type]);
			}
			skull=make(B.shadelessMaterialBackend,B.Blending.Additive,5.0f,"skul");
			lightning=make(B.shadelessBoneMaterialBackend,B.Blending.Additive,15.0f,"ltng");
			beam=make(B.shadelessBoneMaterialBackend,B.Blending.Additive,15.0f,"ltn2");
		}
		result.columns=result.createColumns();
		result.cloud=result.createCloud();
		result.streamers=result.createStreamers();
		result.bolts=result.createBolts();
		result.sprites=result.createSprites();
		return result;
	}
	SacRitual!B ritual;
	SacLightning!B createLightning(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessBoneMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Additive;
		mat.energy=15.0f;
		mat.diffuse=texture;
		auto frames=typeof(return).createMeshes();
		return SacLightning!B(texture,mat,frames);
	}
	SacLightning!B lightning;
	SacWrath!B createWrath(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Additive;
		mat.energy=20.0f;
		mat.diffuse=texture;
		auto frames=typeof(return).createMeshes();
		return SacWrath!B(texture,mat,frames);
	}
	SacWrath!B wrath;
	SacCommandCone!B sacCommandCone;
	SacBeacon!B beacon;
	SacBeacon!B createBeacon(){
		auto beamMat=B.makeMaterial(B.beaconBeamMaterialBackend);
		beamMat.depthWrite=false;
		beamMat.blending=B.Blending.Additive;
		beamMat.energy=10.0f;
		beamMat.diffuse=typeof(return).loadBeamTexture();
		auto rayMat=B.makeMaterial(B.shadelessBoneMaterialBackend);
		rayMat.depthWrite=false;
		rayMat.blending=B.Blending.Additive;
		rayMat.energy=10.0f;
		rayMat.transparency=0.5f;
		rayMat.diffuse=typeof(return).loadRayTexture();
		return SacBeacon!B(beamMat,rayMat,typeof(return).createBeam());
	}
	SacObject!B rock;
	SacBug!B bug;
	SacBug!B createBug(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Transparent;
		mat.energy=1.0f;
		mat.diffuse=texture;
		auto mesh=typeof(return).createMesh();
		return SacBug!B(texture,mat,mesh);
	}
	SacProtectiveBug!B protectiveBug;
	SacProtectiveBug!B createProtectiveBug(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Transparent;
		mat.energy=1.0f;
		mat.diffuse=texture;
		auto meshes=typeof(return).createMeshes();
		return SacProtectiveBug!B(texture,mat,meshes);
	}
	SacAirShield!B airShield;
	SacAirShield!B createAirShield(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Transparent;
		mat.energy=5.0f;
		mat.transparency=SacAirShield!B.alpha;
		mat.diffuse=texture;
		auto meshes=typeof(return).createMeshes;
		return SacAirShield!B(texture,mat,meshes);
	}
	SacAirShieldEffect!B airShieldEffect;
	SacAirShieldEffect!B createAirShieldEffect(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Additive;
		mat.energy=10.0f;
		mat.diffuse=texture;
		auto frames=typeof(return).createMeshes();
		return SacAirShieldEffect!B(texture,mat,frames);
	}
	SacFreeze!B freeze;
	SacFreeze!B createFreeze(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Transparent;
		mat.energy=5.0f;
		mat.transparency=0.2f;
		mat.diffuse=texture;
		auto mesh=typeof(return).createMesh();
		return SacFreeze!B(texture,mat,mesh);
	}
	SacSlime!B slime;
	SacSlime!B createSlime(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.defaultMaterialBackend);
		mat.specular=Color4f(1,1,1,1);
		mat.roughness=1.0f;
		mat.metallic=0.5f;
		mat.diffuse=texture;
		auto mesh=typeof(return).createMesh();
		return SacSlime!B(texture,mat,mesh);
	}
	SacVine!B vine;
	SacVine!B createVine(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.boneMaterialBackend);
		mat.specular=Color4f(1,1,1,1);
		mat.roughness=1.0f;
		mat.metallic=0.5f;
		mat.diffuse=texture;
		auto mesh=typeof(return).createMesh();
		return SacVine!B(texture,mat,mesh);
	}
	SacMeanstalk!B meanstalk;
	SacMeanstalk!B createMeanstalk(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.boneMaterialBackend);
		mat.specular=Color4f(1,1,1,1);
		mat.roughness=1.0f;
		mat.metallic=0.5f;
		mat.diffuse=texture;
		auto mesh=typeof(return).createMeanstalkMesh();
		return SacMeanstalk!B(texture,mat,mesh);
	}
	SacRainbow!B rainbow;
	SacRainbow!B createRainbow(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessBoneMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Additive;
		mat.energy=10.0f;
		mat.diffuse=texture;
		auto mesh=typeof(return).createMesh();
		return SacRainbow!B(texture,mat,mesh);
	}
	SacAnimateDead!B animateDead;
	SacAnimateDead!B createAnimateDead(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessBoneMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Additive;
		mat.energy=10.0f;
		mat.diffuse=texture;
		auto meshes=typeof(return).createMeshes();
		auto sparkTexture=typeof(return).loadSparkTexture();
		auto sparkMat=B.makeMaterial(B.shadelessMaterialBackend);
		sparkMat.depthWrite=false;
		sparkMat.blending=B.Blending.Additive;
		sparkMat.energy=10.0f;
		sparkMat.diffuse=sparkTexture;
		auto sparks=typeof(return).createSparks();
		return SacAnimateDead!B(texture,mat,meshes,sparkTexture,sparkMat,sparks);
	}
	SacReviveRays!B reviveRays;
	SacReviveRays!B createReviveRays(){
		auto darkTexture=typeof(return).loadDarkTexture();
		auto darkMat=B.makeMaterial(B.shadelessBoneMaterialBackend);
		darkMat.depthWrite=false;
		darkMat.blending=B.Blending.Transparent; // (drawn with darkening=true)
		darkMat.energy=1.0f;
		darkMat.diffuse=darkTexture;
		auto goldenTexture=typeof(return).loadGoldenTexture();
		auto goldenMat=B.makeMaterial(B.shadelessBoneMaterialBackend);
		goldenMat.depthWrite=false;
		goldenMat.blending=B.Blending.Additive;
		goldenMat.energy=4.0f;
		goldenMat.diffuse=goldenTexture;
		return SacReviveRays!B(darkTexture,darkMat,goldenTexture,goldenMat,typeof(return).createRay());
	}
	SacHellmouthProjectile!B hellmouthProjectile;
	SacHellmouthProjectile!B createHellmouthProjectile(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessBoneMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Transparent;
		mat.energy=1.0f;
		mat.diffuse=texture;
		auto mesh=typeof(return).createMesh();
		return SacHellmouthProjectile!B(texture,mat,mesh);
	}
	SacDragonfire!B dragonfire;
	SacDragonfire!B createDragonfire(){
		auto obj=typeof(return).create();
		return SacDragonfire!B(obj);
	}
	SacSoulWind!B soulWind;
	SacSoulWind!B createSoulWind(){
		Vector2f uvScale;
		auto textures=typeof(return).loadTextures(uvScale);
		B.Material[2] materials;
		foreach(i;0..2){
			auto mat=B.makeMaterial(B.soulWindMaterialBackend);
			mat.depthWrite=false;
			mat.blending=B.Blending.Transparent;
			mat.energy=6.0f;
			mat.transparency=1.0f;
			mat.diffuse=textures[i];
			materials[i]=mat;
		}
		auto meshes=typeof(return).createMeshes(uvScale);
		return SacSoulWind!B(textures,uvScale,materials,meshes);
	}
	SacExplosionEffect!B explosionEffect;
	SacExplosionEffect!B createExplosionEffect(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Additive;
		mat.energy=16.0f;
		mat.transparency=SacExplosionEffect!B.alpha;
		mat.diffuse=texture;
		auto meshes=typeof(return).createMeshes;
		return SacExplosionEffect!B(texture,mat,meshes);
	}
	SacCloud!B cloud;
	SacCloud!B createCloud(){
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Transparent;
		import dlib.core.memory, dlib.image.unmanaged, dlib.image.render.shapes; // TODO: move to util?
		auto img=New!UnmanagedImageRGBA8(8, 8);
        img.fillColor(Color4f(0.0f,0.0f,0.0f,0.15f));
        auto tex=New!(B.Texture)(img, mat);
		mat.diffuse=tex;
		auto meshes=typeof(return).createMeshes;
		return SacCloud!B(mat,meshes);
	}
	SacCloud2!B cloud2;
	SacCloud2!B createCloud2(){
		auto blueMat=B.makeMaterial(B.shadelessMaterialBackend);
		blueMat.depthWrite=false;
		blueMat.blending=B.Blending.Transparent;
		auto blueTex=typeof(return).loadBlueTexture();
		blueMat.diffuse=blueTex;
		blueMat.energy=20.0f;
		blueMat.transparency=0.15f;
		auto meshes=typeof(return).createMeshes;
		return SacCloud2!B(blueMat,meshes);
	}
	SacVolcanoLava!B volcanoLava;
	SacVolcanoLava!B createVolcanoLava(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.volcanoMaterialBackend);
		mat.blending=B.Blending.Transparent;
		mat.energy=10.0f;
		mat.diffuse=texture;
		auto mesh=typeof(return).createMesh();
		return SacVolcanoLava!B(texture,mat,mesh);
	}
	SacVolcanoCloud!B volcanoCloud;
	SacVolcanoCloud!B createVolcanoCloud(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.volcanoMaterialBackend);
		mat.blending=B.Blending.Transparent;
		mat.energy=1.0f;
		mat.diffuse=texture;
		auto mesh=typeof(return).createMesh();
		return SacVolcanoCloud!B(texture,mat,mesh);
	}
	SacVolcanoSpatter!B volcanoSpatter;
	SacVolcanoSpatter!B createVolcanoSpatter(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.volcanoMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Transparent;
		mat.energy=10.0f;
		mat.diffuse=texture;
		auto mesh=typeof(return).createMesh();
		return SacVolcanoSpatter!B(texture,mat,mesh);
	}
	SacTornado!B tornado;
	SacTornado!B createTornado(){
		auto texture=typeof(return).loadTexture();
		auto texture2=typeof(return).loadTexture2();
		auto texture3=typeof(return).loadTexture3();
		auto mat=B.makeMaterial(B.tornadoMaterialBackend);
		mat.blending=B.Blending.Transparent;
		mat.energy=10.0f;
		mat.transparency=0.9f;
		mat.diffuse=texture;
		auto mat2=B.makeMaterial(B.tornadoMaterialBackend);
		mat2.blending=B.Blending.Transparent;
		mat2.energy=10.0f;
		mat2.transparency=0.9f;
		mat2.diffuse=texture2;
		auto mat3=B.makeMaterial(B.tornadoMaterialBackend);
		mat3.depthWrite=false;
		mat3.blending=B.Blending.Transparent;
		mat3.energy=8.0f;
		mat3.transparency=0.9f;
		mat3.diffuse=texture3;
		return SacTornado!B(texture,texture2,texture3,mat,mat2,mat3);
	}
	SacRainFrog!B rainFrog;
	SacRainFrog!B createRainFrog(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Transparent;
		mat.energy=3.0f;
		mat.diffuse=texture;
		auto frames=typeof(return).createMeshes();
		return SacRainFrog!B(texture,mat,frames);
	}
	SacDemonicRiftSpirit!B demonicRiftSpirit;
	SacDemonicRiftSpirit!B createDemonicRiftSpirit(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessBoneMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Additive;
		mat.energy=20.0f;
		mat.diffuse=texture;
		auto frames=typeof(return).createMeshes();
		return SacDemonicRiftSpirit!B(texture,mat,frames);
	}
	SacDemonicRiftBorder!B demonicRiftBorder;
	SacDemonicRiftBorder!B createDemonicRiftBorder(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Additive;
		mat.energy=-3.0f;
		//mat.transparency=0.75f;
		mat.diffuse=texture;
		auto meshes=typeof(return).createMeshes;
		return SacDemonicRiftBorder!B(texture,mat,meshes);
	}
	SacDemonicRiftEffect!B demonicRiftEffect;
	SacDemonicRiftEffect!B createDemonicRiftEffect(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Additive;
		mat.energy=20.0f;
		mat.diffuse=texture;
		auto frames=typeof(return).createMeshes();
		return SacDemonicRiftEffect!B(texture,mat,frames);
	}
	SacHealingAura!B healingAura;
	SacHealingAura!B createHealingAura(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Additive;
		mat.energy=5.0f;
		mat.transparency=0.075f;
		mat.diffuse=texture;
		auto meshes=typeof(return).createMeshes;
		return SacHealingAura!B(texture,mat,meshes);
	}
	SacSpike!B spike;
	SacSpike!B createSpike(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.defaultMaterialBackend);
		mat.specular=Color4f(1,1,1,1);
		mat.roughness=1.0f;
		mat.metallic=0.5f;
		mat.diffuse=texture;
		auto mesh=typeof(return).createMesh();
		return SacSpike!B(texture,mat,mesh);
	}
	SacFirewall!B firewall;
	SacFirewall!B createFirewall(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessBoneMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Additive;
		mat.energy=15.0f;
		mat.diffuse=texture;
		auto frames=typeof(return).createMeshes();
		return SacFirewall!B(texture,mat,frames);
	}
	SacWailingWallSpirit!B wailingWallSpirit;
	SacWailingWallSpirit!B createWailingWallSpirit(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessBoneMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Additive;
		mat.energy=20.0f;
		mat.diffuse=texture;
		auto frames=typeof(return).createMeshes();
		return SacWailingWallSpirit!B(texture,mat,frames);
	}
	SacWailingWall!B wailingWall;
	SacWailingWall!B createWailingWall(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessBoneMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Transparent;
		mat.energy=1.0f;
		mat.transparency=0.8f;
		mat.diffuse=texture;
		auto frames=typeof(return).createMeshes();
		return SacWailingWall!B(texture,mat,frames);
	}
	SacFence!B fence;
	SacFence!B createFence(){
		auto textures=typeof(return).loadTextures();
		auto mat0=B.makeMaterial(B.shadelessMaterialBackend);
		mat0.depthWrite=false;
		mat0.blending=B.Blending.Transparent;
		mat0.energy=1.0f;
		mat0.diffuse=textures[0];
		auto mat1=B.makeMaterial(B.shadelessMaterialBackend);
		mat1.depthWrite=false;
		mat1.blending=B.Blending.Additive;
		mat1.energy=5.0f;
		mat1.diffuse=textures[1];
		auto frames=typeof(return).createMeshes();
		return SacFence!B(textures,[mat0,mat1],frames);
	}
	SacIntestinalVaporization!B intestinalVaporization;
	SacIntestinalVaporization!B createIntestinalVaporization(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Transparent;
		mat.energy=3.0f;
		mat.diffuse=texture;
		auto frames=typeof(return).createMeshes();
		return SacIntestinalVaporization!B(texture,mat,frames);
	}
	SacIntestinalVaporizationEffect!B intestinalVaporizationEffect;
	SacIntestinalVaporizationEffect!B createIntestinalVaporizationEffect(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Transparent;
		mat.energy=3.0f;
		mat.diffuse=texture;
		auto frames=typeof(return).createMeshes();
		return SacIntestinalVaporizationEffect!B(texture,mat,frames);
	}
	SacBlindRage!B blindRage;
	SacBlindRage!B createBlindRage(){
		auto obj=typeof(return).create();
		return SacBlindRage!B(obj);
	}
	SacBlindRageExplosion!B blindRageExplosion;
	SacBlindRageExplosion!B createBlindRageExplosion(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Additive;
		mat.energy=10.0f;
		mat.diffuse=texture;
		auto frames=typeof(return).createMeshes();
		return SacBlindRageExplosion!B(texture,mat,frames);
	}
	SacCow!B cow;
	SacCow!B createCow(){
		auto obj=typeof(return).create();
		return SacCow!B(obj);
	}
	SacCharmHeart!B charmHeart;
	SacCharmHeart!B createCharmHeart(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Additive;
		mat.energy=24.0f;
		mat.diffuse=texture;
		auto frames=typeof(return).createMeshes();
		return SacCharmHeart!B(texture,mat,frames);
	}
	SacDeath!B death;
	SacDeath!B createDeath(){
		auto obj=typeof(return).create();
		return SacDeath!B(obj);
	}
	SacDeathAura!B deathAura;
	SacDeathAura!B createDeathAura(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Additive;
		mat.energy=-0.25f/3.0f;
		mat.diffuse=texture;
		auto meshes=typeof(return).createMeshes;
		return SacDeathAura!B(texture,mat,meshes);
	}

	SacBrainiacEffect!B brainiacEffect;
	SacBrainiacEffect!B createBrainiacEffect(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Transparent;
		mat.energy=20.0f;
		mat.diffuse=texture;
		auto frames=typeof(return).createMeshes();
		return SacBrainiacEffect!B(texture,mat,frames);
	}
	SacShrikeEffect!B shrikeEffect;
	SacShrikeEffect!B createShrikeEffect(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Additive;
		mat.energy=15.0f;
		mat.diffuse=texture;
		auto frames=typeof(return).createMeshes();
		return SacShrikeEffect!B(texture,mat,frames);
	}
	SacArrow!B arrow;
	SacArrow!B createArrow(){
		auto sylphTexture=typeof(return).loadSylphTexture();
		auto smat=B.makeMaterial(B.shadelessMaterialBackend);
		smat.depthWrite=false;
		smat.blending=B.Blending.Additive;
		smat.energy=30.0f;
		smat.diffuse=sylphTexture;
		auto rangerTexture=typeof(return).loadRangerTexture();
		auto rmat=B.makeMaterial(B.shadelessMaterialBackend);
		rmat.depthWrite=false;
		rmat.blending=B.Blending.Additive;
		rmat.energy=45.0f;
		rmat.diffuse=rangerTexture;
		auto frames=typeof(return).createMeshes();
		return SacArrow!B(sylphTexture,smat,rangerTexture,rmat,frames);
	}
	SacLaser!B laser;
	SacLaser!B createLaser(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessBoneMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Additive;
		mat.energy=15.0f;
		mat.diffuse=texture;
		auto frames=typeof(return).createMeshes();
		return SacLaser!B(texture,mat,frames);
	}
	SacBeam!B magnifryerBeam;
	SacBeam!B createMagnifryerBeam(){
		int nU,nV;
		auto texture=typeof(return).loadTexture(nU,nV);
		auto mat=B.makeMaterial(B.shadelessBoneMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Additive;
		mat.energy=15.0f;
		mat.diffuse=texture;
		auto frames=typeof(return).createMeshes(nU,nV);
		return SacBeam!B(texture,mat,frames,nU*nV*updateAnimFactor);
	}
	SacBasiliskEffect!B basiliskEffect;
	SacBasiliskEffect!B createBasiliskEffect(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Additive;
		mat.energy=20.0f;
		mat.diffuse=texture;
		auto frames=typeof(return).createMeshes();
		return SacBasiliskEffect!B(texture,mat,frames);
	}
	SacTube!B tube;
	SacTube!B createTube(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Additive;
		mat.energy=20.0f;
		mat.diffuse=texture;
		auto frames=typeof(return).createMeshes();
		return SacTube!B(texture,mat,frames);
	}
	SacVortexEffect!B vortexEffect;
	SacVortexEffect!B createVortexEffect(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Additive;
		mat.energy=20.0f;
		mat.diffuse=texture;
		auto frames=typeof(return).createMeshes();
		return SacVortexEffect!B(texture,mat,frames);
	}
	SacSquallEffect!B squallEffect;
	SacSquallEffect!B createSquallEffect(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Additive;
		mat.energy=20.0f;
		mat.diffuse=texture;
		auto frames=typeof(return).createMeshes();
		return SacSquallEffect!B(texture,mat,frames);
	}
	SacPyromaniacRocket!B pyromaniacRocket;
	SacPyromaniacRocket!B createPyromaniacRocket(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Transparent;
		mat.energy=3.0f;
		mat.diffuse=texture;
		auto frames=typeof(return).createMeshes();
		return SacPyromaniacRocket!B(texture,mat,frames);
	}
	SacGnomeEffect!B gnomeEffect;
	SacGnomeEffect!B createGnomeEffect(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Additive;
		mat.energy=10.0f;
		mat.diffuse=texture;
		auto frames=typeof(return).createMeshes();
		return SacGnomeEffect!B(texture,mat,frames);
	}
	SacWarmongerEffect!B warmongerEffect;
	SacWarmongerEffect!B createWarmongerEffect(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Additive;
		mat.energy=10.0f;
		mat.diffuse=texture;
		auto frames=typeof(return).createMeshes();
		return SacWarmongerEffect!B(texture,mat,frames);
	}
	SacPoisonDart!B poisonDart;
	SacPoisonDart!B createPoisonDart(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Transparent;
		mat.energy=3.0f;
		mat.diffuse=texture;
		auto mesh=typeof(return).createMesh();
		return SacPoisonDart!B(texture,mat,mesh);
	}
	SacLifeShield!B lifeShield;
	SacLifeShield!B createLifeShield(){
		import txtr;
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Additive;
		mat.energy=10.0f;
		mat.diffuse=texture;
		auto frames=typeof(return).createMeshes();
		return SacLifeShield!B(texture,mat,frames);
	}
	SacDivineSight!B divineSight;
	SacDivineSight!B createDivineSight(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Transparent;
		mat.energy=3.0f;
		mat.diffuse=texture;
		auto frames=typeof(return).createMeshes();
		return SacDivineSight!B(texture,mat,frames);
	}
	SacBlightMite!B blightMite;
	SacBlightMite!B createBlightMite(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Transparent;
		mat.energy=3.0f;
		mat.diffuse=texture;
		auto frames=typeof(return).createMeshes();
		return SacBlightMite!B(texture,mat,frames);
	}
	SacCord!B cord;
	SacCord!B createCord(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Transparent;
		mat.energy=3.0f;
		mat.diffuse=texture;
		auto mesh=typeof(return).createMesh();
		return SacCord!B(texture,mat,mesh);
	}
	SacWeb!B web;
	SacWeb!B createWeb(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Transparent;
		mat.energy=3.0f;
		mat.diffuse=texture;
		auto mesh=typeof(return).createMesh();
		return SacWeb!B(texture,mat,mesh);
	}
	SacCage!B cage;
	SacCage!B createCage(){
		import txtr;
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Additive;
		mat.energy=10.0f;
		mat.diffuse=texture;
		auto frames=typeof(return).createMeshes();
		return SacCage!B(texture,mat,frames);
	}
	SacStickyBomb!B stickyBomb;
	SacStickyBomb!B createStickyBomb(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Transparent;
		mat.energy=3.0f;
		mat.diffuse=texture;
		auto frames=typeof(return).createMeshes();
		return SacStickyBomb!B(texture,mat,frames);
	}
	SacOil!B oil;
	SacOil!B createOil(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Transparent;
		mat.energy=3.0f;
		mat.diffuse=texture;
		auto frames=typeof(return).createMeshes();
		return SacOil!B(texture,mat,frames);
	}
	SacMutantProjectile!B mutantProjectile;
	SacMutantProjectile!B createMutantProjectile(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Transparent;
		mat.energy=3.0f;
		mat.diffuse=texture;
		auto frames=typeof(return).createMeshes();
		return SacMutantProjectile!B(texture,mat,frames);
	}
	SacAbominationProjectile!B abominationProjectile;
	SacAbominationProjectile!B createAbominationProjectile(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Transparent;
		mat.energy=3.0f;
		mat.diffuse=texture;
		auto frames=typeof(return).createMeshes();
		return SacAbominationProjectile!B(texture,mat,frames);
	}
	SacBombardProjectile!B bombardProjectile;
	SacBombardProjectile!B createBombardProjectile(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Additive;
		mat.energy=20.0f;
		mat.diffuse=texture;
		auto frames=typeof(return).createMeshes();
		return SacBombardProjectile!B(texture,mat,frames);
	}
	SacFlurryProjectile!B flurryProjectile;
	SacFlurryProjectile!B createFlurryProjectile(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Additive;
		mat.energy=20.0f;
		mat.diffuse=texture;
		auto mesh=typeof(return).createMesh();
		return SacFlurryProjectile!B(texture,mat,mesh);
	}
	SacFlurryImplosion!B flurryImplosion;
	SacFlurryImplosion!B createFlurryImplosion(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.shadelessMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Additive;
		mat.energy=0.5f;
		mat.diffuse=texture;
		auto mesh=typeof(return).createMesh();
		return SacFlurryImplosion!B(texture,mat,mesh);
	}
	SacObject!B snowball;
	SacFrozenGround!B frozenGround;
	SacFrozenGround!B createFrozenGround(){
		auto texture=typeof(return).loadTexture();
		auto mat=B.makeMaterial(B.frozenGroundMaterialBackend);
		mat.depthWrite=false;
		mat.blending=B.Blending.Transparent;
		mat.energy=10.0f;
		mat.transparency=0.2f;
		mat.diffuse=texture;
		auto mesh=typeof(return).createMesh();
		return SacFrozenGround!B(texture,mat,mesh);
	}
	void createEffects(){
		import std.traits:EnumMembers;
		foreach(ptype;EnumMembers!ParticleType) SacParticle!B.get(ptype);
		sacCommandCone=new SacCommandCone!B();
		beacon=createBeacon();
		sacDebris=new SacObject!B("extracted/models/MODL.WAD!/bold.MRMC/bold.MRMM");
		enforce(sacDebris.meshes.length==1);
		explosion=createExplosion();
		blueRing=createBlueRing();
		levelUpRing=createLevelUpRing();
		levelDownRing=createLevelDownRing();
		vortex=createVortex();
		buildingPortal=createBuildingPortal();
		tether=createTether();
		guardianTether=createGuardianTether();
		ritual=createRitual();
		lightning=createLightning();
		wrath=createWrath();
		rock=new SacObject!B("extracted/models/MODL.WAD!/rock.MRMC/rock.MRMM");
		enforce(rock.meshes.length==1);
		bug=createBug();
		protectiveBug=createProtectiveBug();
		airShield=createAirShield();
		airShieldEffect=createAirShieldEffect();
		freeze=createFreeze();
		spike=createSpike();
		firewall=createFirewall();
		wailingWallSpirit=createWailingWallSpirit();
		wailingWall=createWailingWall();
		fence=createFence();
		intestinalVaporization=createIntestinalVaporization();
		intestinalVaporizationEffect=createIntestinalVaporizationEffect();
		blindRage=createBlindRage();
		blindRageExplosion=createBlindRageExplosion();
		cow=createCow();
		charmHeart=createCharmHeart();
		death=createDeath();
		deathAura=createDeathAura();
		brainiacEffect=createBrainiacEffect();
		shrikeEffect=createShrikeEffect();
		arrow=createArrow();
		laser=createLaser();
		magnifryerBeam=createMagnifryerBeam();
		basiliskEffect=createBasiliskEffect();
		tube=createTube();
		vortexEffect=createVortexEffect();
		squallEffect=createSquallEffect();
		pyromaniacRocket=createPyromaniacRocket();
		gnomeEffect=createGnomeEffect();
		warmongerEffect=createWarmongerEffect();
		poisonDart=createPoisonDart();
		lifeShield=createLifeShield();
		divineSight=createDivineSight();
		blightMite=createBlightMite();
		cord=createCord();
		web=createWeb();
		cage=createCage();
		stickyBomb=createStickyBomb();
		oil=createOil();
		slime=createSlime();
		vine=createVine();
		meanstalk=createMeanstalk();
		rainbow=createRainbow();
		animateDead=createAnimateDead();
		reviveRays=createReviveRays();
		hellmouthProjectile=createHellmouthProjectile();
		dragonfire=createDragonfire();
		soulWind=createSoulWind();
		explosionEffect=createExplosionEffect();
		cloud=createCloud();
		cloud2=createCloud2();
		volcanoLava=createVolcanoLava();
		volcanoCloud=createVolcanoCloud();
		volcanoSpatter=createVolcanoSpatter();
		tornado=createTornado();
		rainFrog=createRainFrog();
		demonicRiftSpirit=createDemonicRiftSpirit();
		demonicRiftBorder=createDemonicRiftBorder();
		demonicRiftEffect=createDemonicRiftEffect();
		healingAura=createHealingAura();
		mutantProjectile=createMutantProjectile();
		abominationProjectile=createAbominationProjectile();
		bombardProjectile=createBombardProjectile();
		flurryProjectile=createFlurryProjectile();
		flurryImplosion=createFlurryImplosion();
		snowball=new SacObject!B("extracted/models/MODL.WAD!/sbll.MRMC/sbll.MRMM");
		frozenGround=createFrozenGround();
	}

	static struct InitOpt{
		bool freetypeFonts;
		bool refuseGreenSouls;
		bool pixelPerfectForms;
	}
	bool pixelPerfectForms=false; // forms drawn at their native size into a texture, then scaled (see renderForm)
	void initialize(InitOpt options){
		pixelPerfectForms=options.pixelPerfectForms;
		formTexelInset=pixelPerfectForms?0.0f:0.5f; // (before the forms are created)
		createSky();
		SoulOpt soulOpt={refuseGreenSouls: options.refuseGreenSouls};
		createSouls(soulOpt);
		createEffects();
		HudOpt hudOpt={freetypeFonts: options.freetypeFonts};
		initializeHUD(hudOpt);
		weatherVisuals=typeof(weatherVisuals).create(whiteTexture);
	}
	// Engine Options: pixel-perfect forms and FreeType fonts can change at any time, from the next frame on
	void setPixelPerfectForms(bool enable){
		if(pixelPerfectForms==enable) return;
		pixelPerfectForms=enable;
		formTexelInset=pixelPerfectForms?0.0f:0.5f;
		SacForm!B.rebuildAll();
		createHudQuads();
	}
	// the language was changed: the texts of the forms (in place) and the names are made again
	void languageChanged(){
		SacObject!B.updateNames();
		SacBuilding!B.updateNames();
		SacSpell!B.updateNames();
		if(sacXmenu) sacXmenu.updateNames();
		triggerTextCache=null;
		SacFormPicture!B.pictures=null; // (some have texts)
		SacForm!B.rebuildAll();
	}
	void setFreetypeFonts(bool enable){
		if(enable&&!freetypeFontsLoaded){
			freetypeFonts[FontType.fn08]=B.loadFont(8*fontScaleFactor,"fonts/verdana.ttf"); // (as fnwt, with the color gradient of fn08, see drawText)
			freetypeFonts[FontType.fn10]=B.loadFont(10*fontScaleFactor,"fonts/bookA.ttf");
			freetypeFonts[FontType.fn12]=B.loadFont(12*fontScaleFactor,"fonts/elgar.ttf");
			freetypeFonts[FontType.fndb]=null; // TODO: find font
			freetypeFonts[FontType.fnwt]=B.loadFont(8*fontScaleFactor,"fonts/verdana.ttf"); // TODO: improve rendering
			freetypeFonts[FontType.ft12]=B.loadFont(12*fontScaleFactor,"fonts/bookA.ttf");
			freetypeFontsLoaded=true;
		}
		if(enable) fonts=freetypeFonts;
		else fonts[]=null;
	}

	struct EnvOpt{
		float sunFactor;
		float ambientFactor;
		bool enableFog;
		bool enableHdr;
	}

	void setupEnvironment(EnvOpt options,SacMap!B map){
		auto env=B.environment; // TODO: get rid of this?
		auto envi=&map.envi;
		static Color4f capColor(Color4f color){
			return Color4f(max(0.0f,min(color.r,1.0f)),max(0.0f,min(color.g,1.0f)),max(0.0f,min(color.b,1.0f)),max(0.0f,min(color.a,1.0f)));
		}
		auto sunDirection=Vector3f(envi.sunDirectionX,envi.sunDirectionY,envi.sunDirectionZ);
		if(options.enableHdr){
			// Previous Dagon HDR/PBR environment, retained for comparison and compatibility.
			float sunStrength;
			final switch(map.tileset) with(Tileset){
				case ethereal: sunStrength=6.0f; break;
				case persephone: sunStrength=6.0f; break;
				case pyro: sunStrength=2.0f; break;
				case james: sunStrength=14.0f; break;
				case stratos: sunStrength=12.0f; break;
				case charnel: sunStrength=4.0f; break;
			}
			env.sunEnergy=min(sunStrength*envi.sunDirectStrength,30.0f)*options.sunFactor;
			auto ambi=envi.sunAmbientStrength;
			env.ambientConstant=Color4f(options.ambientFactor*capColor(Color4f(ambi*envi.ambientRed/255.0f,ambi*envi.ambientGreen/255.0f,ambi*envi.ambientBlue/255.0f,1.0f)));
			env.sunRotation=rotationBetween(Vector3f(0,0,1),sunDirection);
			auto sunColor=envi.sunAmbientStrength/(envi.sunDirectStrength+envi.sunAmbientStrength)*capColor(Color4f(ambi*envi.ambientRed/255.0f,ambi*envi.ambientGreen/255.0f,ambi*envi.ambientBlue/255.0f,1.0f))+
				envi.sunDirectStrength/(envi.sunDirectStrength+envi.sunAmbientStrength)*capColor(Color4f(ambi*envi.sunColorRed/255.0f,ambi*envi.sunColorGreen/255.0f,ambi*envi.sunColorBlue/255.0f,1.0f));
			env.sunColor=capColor(Color4f(sunColor));
		}else{
			// Original ENVI has separate direct and ambient RGB and strengths.
			// Dagon divides Lambert diffuse by pi. Undo that normalization here.
			env.sunEnergy=3.14159265f*max(0.0f,envi.sunDirectStrength*options.sunFactor);
			env.sunColor=Color4f(envi.sunColorRed/255.0f,envi.sunColorGreen/255.0f,envi.sunColorBlue/255.0f,1);
			auto ambi=max(0.0f,envi.sunAmbientStrength*options.ambientFactor)/255.0f;
			env.ambientConstant=capColor(Color4f(ambi*envi.ambientRed,ambi*envi.ambientGreen,ambi*envi.ambientBlue,1));
			// Dagon expects the vector toward the source, not the incoming ray.
			if(!(sunDirection.length>0.00001f)) sunDirection=Vector3f(0,0,1);
			env.sunRotation=rotationBetween(Vector3f(0,0,1),sunDirection.normalized());
		}
		mapSkyColor=capColor(Color4f(envi.skyRed/255.0f,envi.skyGreen/255.0f,envi.skyBlue/255.0f,1.0f));
		env.backgroundColor=mapSkyColor;
		B.shadowMap.shadowColor=Color4f(envi.ambientRed/255.0f,envi.ambientGreen/255.0f,envi.ambientBlue/255.0f,1.0f);
		B.shadowMap.shadowBrightness=max(0.0f,min(1.0f,1.0f-envi.shadowStrength));
		mapFogColor=capColor(Color4f(envi.fogRed/255.0f,envi.fogGreen/255.0f,envi.fogBlue/255.0f,1.0f));
		env.fogColor=mapFogColor;
		// fogType ?
		mapFogStart=envi.fogNearZ;
		mapFogEnd=envi.fogFarZ;
		setFog(options.enableFog);
		// fogDensity?
	}
	// fog of the map, or the default distances of dagon's environment (the option can change during the game)
	enum defaultFogStart=0.0f,defaultFogEnd=10000.0f;
	float mapFogStart=defaultFogStart,mapFogEnd=defaultFogEnd;
	void setFog(bool enableFog){
		auto env=B.environment;
		env.fogStart=enableFog?mapFogStart:defaultFogStart;
		env.fogEnd=enableFog?mapFogEnd:defaultFogEnd;
	}

	WeatherVisuals!B weatherVisuals;
	Color4f mapSkyColor,mapFogColor;
	float skyBrightness=1.0f;
	bool skyVisible=true; // (lightning: the sky is white)
	// sky and fog for the current weather (once per frame, before anything is drawn)
	void updateWeather(ref Weather weather,bool enableWeather,bool enableFog){
		static float blend(float a,float b,float t){ return a+t*(b-a); }
		auto env=B.environment;
		auto darkness=enableWeather?weatherDarkness(weather):0.0f;
		skyVisible=!(enableWeather&&weather.flashFrames>0);
		skyBrightness=weatherSkyEnergy(blend(1.0f,weatherSkyBrightness,darkness));
		setFog(enableFog&&skyVisible); // (no fog during lightning, 0x1603b793)
		if(enableFog&&skyVisible){
			env.fogStart=blend(env.fogStart,weatherFogStart,darkness);
			env.fogEnd=blend(env.fogEnd,weatherFogEnd,darkness);
		}
		static Color4f darken(Color4f color,float darkness){
			enum target=weatherSkyColor;
			return Color4f(blend(color.r,target,darkness),blend(color.g,target,darkness),blend(color.b,target,darkness),color.a);
		}
		env.fogColor=darken(mapFogColor,darkness);
		env.backgroundColor=skyVisible?darken(mapSkyColor,darkness):Color4f(sacSky.energy,sacSky.energy,sacSky.energy,1.0f);
	}

	void renderSky(ObjectState!B state,ref RenderInfo!B info,B.RenderContext rc){
		if(!skyVisible) return;
		auto totalTime=state.frame*1.0f/updateFPS;
		B.sacSkyMaterialBackend.sunLoc = sacSky.sunSkyRelLoc(info.camera.position);
		B.sacSkyMaterialBackend.cloudOffset=state.frame%(64*updateFPS)*1.0f/(64*updateFPS)*Vector2f(1.0f,-1.0f);
		auto skyRotation=rotationQuaternion(Axis.z,2*pi!float/512.0f*totalTime);
		auto map=state.map;
		auto x=10.0f*map.n/2, y=10.0f*map.m/2;
		auto skyPosition=Vector3f(x,y,sacSky.dZ*sacSky.scaling+1);
		auto envi=&map.envi;
		auto backend0=B.shadelessMaterialBackend;
		backend0.bind(null,rc);
		B.enableDepthMask();
		backend0.setInformation(Vector4f(0.0f,0.0f,0.0f,0.0f));
		backend0.setEnergy(sacSky.energy*skyBrightness);
		backend0.setTransformation(skyPosition,skyRotation,rc);
		backend0.bindDiffuse(map.textures[skybIndex]);
		sacSky.skyb.render(rc);
		backend0.bindDiffuse(map.textures[skytIndex]);
		sacSky.skyt.render(rc);
		backend0.bindDiffuse(map.textures[undrIndex]);
		sacSky.undr.render(rc);
		auto backend1=B.sacSunMaterialBackend;
		backend1.bind(null,rc);
		backend1.setAlpha(1.0f);
		backend1.setEnergy(25.0f*sacSky.energy*skyBrightness);
		backend1.bindDiffuse(map.textures[sunIndex]);
		backend1.setTransformation(skyPosition,Quaternionf.identity(),rc); // TODO: don't create rotation matrix
		sacSky.sun.render(rc);
		auto backend2=B.sacSkyMaterialBackend;
		backend2.bind(null,rc);
		backend2.setAlpha(min(map.envi.maxAlphaFloat,1.0f));
		backend2.setEnergy(sacSky.energy*skyBrightness);
		backend2.bindDiffuse(map.skyTexture(state.frame));
		backend2.setTransformation(skyPosition,Quaternionf.identity(),rc); // TODO: don't create rotation matrix
		sacSky.sky.render(rc);
	}

	void renderMap(R3DOpt options,ObjectState!B state,ref RenderInfo!B info,B.RenderContext rc){
		auto map=state.map;
		state.applyEdgeChanges();
		map.updateEdgeMeshes(state.obj.opaqueObjects.edgeChanges);
		map.updateScars(state.scars,options.maxScarTextures,options.committedFrame,options.enableBloodStains,options.enableScars);
		rc.layer=1;
		rc.modelMatrix=Matrix4x4f.identity();
		rc.invModelMatrix=Matrix4x4f.identity();
		rc.prevModelViewProjMatrix=Matrix4x4f.identity(); // TODO: get rid of this?
		rc.modelViewMatrix=rc.viewMatrix*rc.modelMatrix;
		rc.blurModelViewProjMatrix=rc.projectionMatrix*rc.modelViewMatrix; // TODO: get rid of this
		B.Material mat;
		if(!rc.shadowMode){
			mat=map.material; // TODO: get rid of this completely?
			mat.bind(rc);
			B.terrainMaterialBackend.bindColor(options.enableHdr?map.hdrColor:map.color);
		}else{
			B.terrainShadowBackend.bind(null,rc);
		}
		if(rc.shadowMode&&map.shadowMesh){ // (the whole terrain in one mesh; scars change only the texture)
			map.shadowMesh.render(rc);
			if(auto mesh=map.meshes[bottomIndex]) mesh.render(rc);
			if(auto mesh=map.meshes[edgeIndex]) mesh.render(rc);
		}else{
			if(map.tileMesh){ // (all tiles in one mesh: the textures come from texture arrays and the layers of the vertices)
				if(!rc.shadowMode){
					B.bindTerrainTextureArrays(map.tileTextureArray,map.scarTextureArray,map.detailTextureArray);
					static if(__traits(hasMember,B,"modTerrainTextureArrays")) B.modTerrainTextureArrays(map);
				}
				map.tileMesh.render(rc);
				if(!rc.shadowMode) B.unbindTerrainTextureArrays();
			}
			foreach(i;bottomIndex..map.meshes.length){ // the bottom and the edge walls
				auto mesh=map.meshes[i];
				if(!mesh) continue;
				if(!rc.shadowMode){
					B.terrainMaterialBackend.bindDiffuse(map.textures[i]);
					if(i<map.dti.length && map.dti[i]<map.details.length) B.terrainMaterialBackend.bindDetail(map.details[map.dti[i]]);
					else B.terrainMaterialBackend.bindDetail(null);
					B.terrainMaterialBackend.bindEmission(map.textures[i]);
					static if(__traits(hasMember,B,"modTerrainTexture")) B.modTerrainTexture(map,cast(int)i);
				}
				mesh.render(rc);
			}
		}
		if(map.dynamicEdgeMesh){
			if(!rc.shadowMode){
				B.terrainMaterialBackend.bindDiffuse(map.textures[edgeIndex]);
				B.terrainMaterialBackend.bindDetail(null);
				B.terrainMaterialBackend.bindEmission(map.textures[edgeIndex]);
				static if(__traits(hasMember,B,"modTerrainTexture")) B.modTerrainTexture(map,-1);
			}
			map.dynamicEdgeMesh.render(rc);
		}
		auto fallingLandChunks=&state.obj.opaqueObjects.effects.fallingLandChunks;
		map.updateFallingLandChunkMeshes(*fallingLandChunks);
		if(map.fallingLandChunkMeshes.length){
			if(!rc.shadowMode) B.bindZeroTerrainDisplacement();
			else B.bindZeroTerrainShadowDisplacement();
			// the cached mesh of each chunk (by vertex and spawn frame, in O(1))
			chunkMeshIndex.clear();
			foreach(k,ref c;map.fallingLandChunkMeshes.data){
				auto key=FallingChunkKey(c.vertexI,c.vertexJ,c.spawnFrame);
				if(key !in chunkMeshIndex) chunkMeshIndex[key]=cast(uint)k;
			}
			foreach(ref chunk;fallingLandChunks.data){
				auto pindex=FallingChunkKey(chunk.vertexI,chunk.vertexJ,chunk.spawnFrame) in chunkMeshIndex;
				if(!pindex) continue;
				auto cached=&map.fallingLandChunkMeshes.data[*pindex];
				static immutable int[2][4] quadrantTileOffsets=[[-1,-1],[0,-1],[-1,0],[0,0]];
				if(!rc.shadowMode){
					B.setTerrainTransformation(chunk.position,Quaternionf.identity(),rc);
					foreach(q;0..4){
						auto topMesh=cached.topMeshes[q];
						if(!topMesh) continue;
						auto tileJ=chunk.vertexJ+quadrantTileOffsets[q][1],tileI=chunk.vertexI+quadrantTileOffsets[q][0];
						auto texture=map.tiles[tileJ][tileI];
						auto diffuse=map.cellTexture(tileJ,tileI); // scarred cells keep their scars
						B.terrainMaterialBackend.bindDiffuse(diffuse);
						if(texture<map.dti.length && map.dti[texture]<map.details.length) B.terrainMaterialBackend.bindDetail(map.details[map.dti[texture]]);
						else B.terrainMaterialBackend.bindDetail(null);
						B.terrainMaterialBackend.bindEmission(diffuse);
						static if(__traits(hasMember,B,"modTerrainTexture")) B.modTerrainTexture(map,texture,diffuse !is map.textures[texture]);
						topMesh.render(rc);
					}
					foreach(q;0..4){
						auto bottomMesh=cached.bottomMeshes[q];
						if(!bottomMesh) continue;
						B.terrainMaterialBackend.bindDiffuse(map.textures[bottomIndex]);
						B.terrainMaterialBackend.bindDetail(null);
						B.terrainMaterialBackend.bindEmission(map.textures[bottomIndex]);
						static if(__traits(hasMember,B,"modTerrainTexture")) B.modTerrainTexture(map,-1);
						bottomMesh.render(rc);
					}
					if(cached.edgeMesh){
						B.terrainMaterialBackend.bindDiffuse(map.textures[edgeIndex]);
						B.terrainMaterialBackend.bindDetail(null);
						B.terrainMaterialBackend.bindEmission(map.textures[edgeIndex]);
						static if(__traits(hasMember,B,"modTerrainTexture")) B.modTerrainTexture(map,-1);
						cached.edgeMesh.render(rc);
					}
				}else{
					B.setTerrainShadowTransformation(chunk.position,Quaternionf.identity(),rc);
					foreach(q;0..4) if(cached.topMeshes[q]) cached.topMeshes[q].render(rc);
					foreach(q;0..4) if(cached.bottomMeshes[q]) cached.bottomMeshes[q].render(rc);
					if(cached.edgeMesh) cached.edgeMesh.render(rc);
				}
			}
			if(!rc.shadowMode){
				B.resetTerrainTransformation(rc);
				B.unbindZeroTerrainDisplacement();
			}else{
				B.resetTerrainShadowTransformation(rc);
				B.unbindZeroTerrainShadowDisplacement();
			}
		}
		//mat.unbind(rc); // TODO: needed?
		/+auto pathFinder=state.pathFinder;
		foreach(y;0..511){
			foreach(x;0..511){
				if(!pathFinder.unblocked(x,y,state)) continue;
				auto p=pathFinder.position(x,y,state);
				renderBox([p-Vector3f(1.0f,1.0f,1.0f),p+Vector3f(1.0f,1.0f,1.0f)],false,rc);
			}
		}+/
	}

	static void renderLoadedArrow(B)(ref MovingObject!B object,B.Mesh mesh,ObjectState!B state,RenderInfo!B* info,B.RenderContext rc){
		auto loadedArrow=object.loadedArrow;
		if(loadedArrow!=loadedArrow) return;
		void renderArrow(Vector3f start,Vector3f end,float scale=1.0f){
			auto direction=end-start;
			auto len=direction.length;
			auto rotation=rotationBetween(Vector3f(0.0f,0.0f,1.0f),direction/len);
			B.shadelessMaterialBackend.setTransformationScaled(start,rotation,Vector3f(scale,scale,len),rc);
			mesh.render(rc);
		}
		with(loadedArrow){
			renderArrow(hand,top,0.5f);
			renderArrow(hand,bottom,0.5f);
			renderArrow(hand,front);
		}
	}

	struct R3DOpt{
		bool enableWidgets;
		bool enableBloodStains=true;
		bool enableScars=true;
		int maxScarTextures=256; // (client option)
		int committedFrame=-1; // scars of later frames may still be rolled back
		bool enableHdr=false;
		bool enableWeather=true;
	}

	private CreatureOverride!B[] creatureOverrides;
	HashMap!(int,uint) overriddenIds; // creatures changed by a mod: index of the (first) override
	HashSet!(SacObject!B) overriddenModels; // models with creatures changed by a mod
	HashMap!(int,uint) objectIndexById; // (scratch space: index of each creature of a model, by id)
	static struct FallingChunkKey{ int vertexI,vertexJ,spawnFrame; }
	HashMap!(FallingChunkKey,uint) chunkMeshIndex; // (scratch space, renderMap: index in map.fallingLandChunkMeshes)
	private int[] replacedCreatures;

	void renderNTTs(RenderMode mode)(R3DOpt options,ObjectState!B state,ref RenderInfo!B info,B.RenderContext rc){
		// Mods (mods.d) may draw some creatures themselves or change their meshes.
		auto overrides=creatureOverrides;
		overrides.length=0;overrides.assumeSafeAppend();
		static if(__traits(hasMember,B,"modCreatures")) B.modCreatures(mode==RenderMode.opaque,state,info,rc,overrides);
		creatureOverrides=overrides;
		// (lookups by creature and by model in O(1))
		overriddenIds.clear();
		overriddenModels.clear();
		foreach(k,ref change;overrides){
			if(change.id !in overriddenIds) overriddenIds[change.id]=cast(uint)k;
			overriddenModels.insert(change.sacObject);
		}

		static void render(T)(ref T objects,Renderer!B* self,bool enableWidgets,ObjectState!B state,RenderInfo!B* info,B.RenderContext rc,CreatureOverride!B[] overrides,bool onlyOpaqueEffects=false){ // TODO: why does this need to be static? DMD bug?
			static if(is(typeof(objects.sacObject))){
				auto sacObject=objects.sacObject;
				enum isMoving=is(T==MovingObjects!(B, renderMode), RenderMode renderMode);
				enum isStatic=is(T==StaticObjects!(B, renderMode), RenderMode renderMode);
				static if(isStatic&&objects.renderMode==RenderMode.opaque){ // (instanced, unless a mod changes the scenery backend)
					if(sacObject.meshes.length>1){
						self.staticRenderer.drawMorphing!mode(objects,state,info.renderSide,rc);
						return;
					}
					bool modScenery=false;
					static if(__traits(hasMember,B,"modSceneryBackend")) modScenery=!rc.shadowMode&&B.modSceneryBackend !is null;
					if(!modScenery&&self.staticRenderer.draw!mode(objects,state,info.renderSide,rc,self.widgetRenderer)) return;
				}

				static if(objects.renderMode==RenderMode.opaque){
					enum prepareMaterials=RenderMode.opaque;
				}else{
					static if(isStatic){
						enum prepareMaterials=mode;
					}else{
						enum prepareMaterials=RenderMode.transparent;
					}
				}
				static if(prepareMaterials==RenderMode.opaque){
					auto materials=rc.shadowMode?sacObject.shadowMaterials:sacObject.materials;
				}else static if(prepareMaterials==RenderMode.transparent){
					auto opaqueMaterials=rc.shadowMode?sacObject.shadowMaterials:sacObject.materials;
					auto materials=rc.shadowMode?sacObject.shadowMaterials:sacObject.transparentMaterials;
				}else static assert(0);
				B.Material[] replacementMaterials;
				static if(isMoving){
					// Creatures of this model changed by a mod: skipped when the mod drew
					// them, otherwise drawn with its meshes and materials (one set per model).
					bool changedModel=sacObject in self.overriddenModels;
					B.BoneMesh[] replacementMeshes;
					auto replaced=self.replacedCreatures;
					replaced.length=0;replaced.assumeSafeAppend();
					if(changedModel){
						auto objectIndex=&self.objectIndexById;
						objectIndex.clear();
						foreach(j;0..objects.length) (*objectIndex)[objects.ids[j]]=cast(uint)j;
						foreach(ref change;overrides){
							if(change.sacObject !is sacObject || change.skip) continue;
							auto pindex=change.id in *objectIndex;
							if(!pindex) continue;
							auto index=cast(int)*pindex;
							if(!replaced.length){
								replacementMeshes=change.meshes;
								replacementMaterials=rc.shadowMode?change.shadowMaterials:
									prepareMaterials==RenderMode.opaque?change.opaqueMaterials:change.transparentMaterials;
							}
							replaced~=index;
						}
					}
					self.replacedCreatures=replaced;
					// instanced; the renderer draws only the creatures that are left (changed by a mod)
					B.Texture slimeTexture=null;
					if(self.slime.material) if(auto sdiffuse="diffuse" in self.slime.material.inputs) slimeTexture=sdiffuse.texture;
					int numRemaining;
					auto instanced=self.creatureRenderer.draw!mode(objects,changedModel,&self.overriddenIds,slimeTexture,state,info.renderSide,rc,numRemaining);
					if(!numRemaining&&!replaced.length) return;
				}
				foreach(i;0..materials.length+replacementMaterials.length){
					bool replacementPart=i>=materials.length;
					auto material=replacementPart?replacementMaterials[i-materials.length]:materials[i];
					if(!material) continue;
					auto blending=B.blending(material);
					if((mode==RenderMode.transparent)!=(blending==B.Blending.Additive||blending==B.Blending.Transparent)) continue;
					if(rc.shadowMode&&blending==B.Blending.Additive) continue;
					static if(isStatic&&objects.renderMode==RenderMode.transparent){
						auto originalBackend=material.backend;
						static if(mode==RenderMode.opaque) material.backend=B.buildingSummonMaterialBackend1;
						else material.backend=B.buildingSummonMaterialBackend2;
						scope(success) material.backend=originalBackend;
					}
					static if(isStatic&&objects.renderMode==RenderMode.opaque){
						auto originalBackend=material.backend;
						static if(__traits(hasMember,B,"modSceneryBackend")){
							if(!rc.shadowMode && originalBackend is B.defaultMaterialBackend)
								if(auto backend=B.modSceneryBackend) material.backend=backend;
						}
						scope(success) material.backend=originalBackend;
					}
					material.bind(rc);
					scope(success) material.unbind(rc);
					static if(isMoving){
						bool fasterStandupTimes=state.fasterStandupTimes;
						auto mesh=replacementPart?replacementMeshes[i-materials.length]:sacObject.saxsi.meshes[i];
						auto count=replacementPart?replaced.length:objects.length;
						foreach(k;0..count){ // (only creatures changed by a mod, the others are drawn by creatureRenderer)
							auto j=replacementPart?replaced[k]:cast(int)k;
							auto id=objects.ids[j];
							if(!replacementPart && instanced.length && instanced[j]) continue;
							if(!replacementPart && changedModel && id in self.overriddenIds) continue;
							if(rc.shadowMode&&objects.creatureStatss[j].effects.stealth) continue;
							material.backend.setTransformationScaled(objects.positions[j], objects.rotations[j], objects.scales[j]*Vector3f(1.0f,1.0f,1.0f), rc);
							Vector4f information;
							if(info.renderSide!=objects.sides[j]&&objects.creatureStates[j].mode.isGhost) continue;
							if(state.fogOfWar3d&&info.renderSide!=objects.sides[j]&&!state.positionVisibleToSide(info.renderSide,objects.positions[j])) continue;
							if(info.renderSide!=objects.sides[j]
							   &&(!objects.creatureStates[j].mode.isVisibleToOtherSides||objects.creatureStatss[j].effects.stealth)
							   &&objects.creatureStates[j].mode!=CreatureMode.dead // TODO: dead creatures should not hide their own souls
							){
								information=Vector4f(0.0f,0.0f,0.0f,0.0f);
							}else information=Vector4f(2.0f,id>>16,id&((1<<16)-1),1.0f);
							material.backend.setInformation(information);
							float bulk=objects.creatureStatss[j].effects.bulk;
							if(bulk!=1.0f){
								if(material.backend is B.boneMaterialBackend) B.boneMaterialBackend.setBulk(bulk);
								if(material.backend is B.shadelessBoneMaterialBackend) B.shadelessBoneMaterialBackend.setBulk(bulk);
								if(material.backend is B.boneShadowBackend) B.boneShadowBackend.setBulk(bulk);
							}
							scope(success) if(bulk!=1.0f){
								if(material.backend is B.boneMaterialBackend) B.boneMaterialBackend.setBulk(1.0f);
								if(material.backend is B.shadelessBoneMaterialBackend) B.shadelessBoneMaterialBackend.setBulk(1.0f);
								if(material.backend is B.boneShadowBackend) B.boneShadowBackend.setBulk(1.0f);
							}
							static if(prepareMaterials==RenderMode.transparent){
								if(!rc.shadowMode){
									B.shadelessBoneMaterialBackend.setAlpha(objects.alphas[j]);
									B.shadelessBoneMaterialBackend.setEnergy(objects.energies[j]);
								}
							}else{
								bool petrified=!rc.shadowMode && material.backend is B.boneMaterialBackend && objects.creatureStatss[j].effects.stoneEffect;
								if(petrified) B.boneMaterialBackend.setPetrified(true);
								scope(success) if(petrified) B.boneMaterialBackend.setPetrified(false);
								bool slimed=!rc.shadowMode && material.backend is B.boneMaterialBackend && objects.creatureStatss[j].effects.slimed;
								auto idiffuse = typeof("diffuse" in material.inputs).init;
								if(slimed){
									idiffuse="diffuse" in material.inputs;
									auto sdiffuse="diffuse" in self.slime.material.inputs;
									if(auto stx=sdiffuse.texture) B.boneMaterialBackend.bindDiffuse(stx); // TODO: render slimed creatures in a separate pass/using shader setting instead?
									else idiffuse=null;
								}
								scope(success){
									if(slimed && idiffuse.texture) B.boneMaterialBackend.bindDiffuse(idiffuse.texture);
								}
							}
							// TODO: interpolate animations to get 60 FPS?
							auto pose=sacObject.getRenderFrame(objects.animationStates[j],objects.frames[j]/updateAnimFactor,fasterStandupTimes);
							if(material.backend is B.boneMaterialBackend) B.boneMaterialBackend.setPose(pose.matrices);
							if(material.backend is B.shadelessBoneMaterialBackend) B.shadelessBoneMaterialBackend.setPose(pose.matrices);
							if(material.backend is B.boneShadowBackend) B.boneShadowBackend.setPose(pose.matrices);
							mesh.render(rc);
							if(objects.creatureStatss[j].effects.vined){ // TODO: this is a bit hacky
								if(auto vines=self.creatureRenderer.vinesOf(state,objects.ids[j])) if(!isNaN(vines.preTeleportPosition.x)){
									auto preTeleportPosition=vines.preTeleportPosition;
									auto position=objects.positions[j];
									auto z=state.getHeight(preTeleportPosition)+position.z-state.getHeight(position);
									position=preTeleportPosition+Vector3f(0.0f,0.0f,z);
									material.backend.setTransformationScaled(position, objects.rotations[j], objects.scales[j]*Vector3f(1.0f,1.0f,1.0f), rc);
									mesh.render(rc);
								}
							}
						}
					}else{
						material.backend.setInformation(Vector4f(0.0f,0.0f,0.0f,0.0f));
						int frame=0; // TODO: select frame
						auto mesh=sacObject.meshes[frame][i];
						static if(isStatic&&objects.renderMode==RenderMode.transparent&&mode==RenderMode.transparent){
							auto opaqueMaterial=opaqueMaterials[i];
							auto opaqueBlending=B.blending(opaqueMaterial);
							bool enableDiscard=opaqueBlending!=B.Blending.Transparent;
							if(!enableDiscard) B.buildingSummonMaterialBackend2.setEnableDiscard(false);
							scope(success) if(!enableDiscard) B.buildingSummonMaterialBackend2.setEnableDiscard(true);
						}
						foreach(j;0..objects.length){
							static if(isStatic&&objects.renderMode==RenderMode.transparent){
								auto thresholdZ=objects.thresholdZs[j];
								static if(mode==RenderMode.opaque){
									B.buildingSummonMaterialBackend1.setThresholdZ(thresholdZ);
								}else static if(mode==RenderMode.transparent){
									B.buildingSummonMaterialBackend2.setThresholdZ(thresholdZ,thresholdZ+structureCastingGradientSize);
								}else static assert(0);
							}
							auto position=objects.positions[j];
							static if(isStatic){
								if(state.fogOfWar3d){
									auto fogSide=state.buildingById!((ref b)=>b.side,()=>-1)(objects.buildingIds[j]);
									if(fogSide!=info.renderSide&&!state.positionExploredBySide(info.renderSide,position)) continue;
								}
							}
							static if(isStatic||isMoving){
								material.backend.setTransformationScaled(position, objects.rotations[j], objects.scales[j]*Vector3f(1.0f,1.0f,1.0f), rc);
							}else material.backend.setTransformation(position, objects.rotations[j], rc);
							static if(isStatic){
								auto id=objects.ids[j];
								material.backend.setInformation(Vector4f(2.0f,id>>16,id&((1<<16)-1),1.0f));
							}
							mesh.render(rc);
						}
					}
				}
			}else static if(is(T==Souls!B)){
				// widgets, where they used to be in the iteration (after static objects, before souls)
				if(enableWidgets) self.widgetRenderer.draw!mode(state,rc);
				static if(mode==RenderMode.transparent){
					if(rc.shadowMode) return;
					void renderSouls(bool filterGreen,T)(T sacSoul){
						auto instances=&self.soulInstances;
						instances.length=0;
						foreach(j;0..objects.length){
							auto soul=objects[j];
							if(state.fogOfWar3d&&!state.positionExploredBySide(info.renderSide,soul.position)) continue;
							auto color=soul.color(info.renderSide,state);
							static if(filterGreen){
								bool isGreen=color==SoulColor.green;
								static if(is(T==SacSoul!B)){
									if(isGreen) continue;
								}else static if(is(T==SacGreenSoul!B)){
									if(!isGreen) continue;
								}
							}
							auto animFrame=soul.frame/updateAnimFactor;
							auto id=soul.id;
							auto information=Vector4f(3.0f,id>>16,id&((1<<16)-1),1.0f);
							auto number=objects[j].number;
							// original (SacrificeModern scene_match.cpp bind_soul_visual / create_souls): a bundle of 2..8 souls
							// is drawn as that many figures circling at radius 0.3, each scaled by 1-0.1*(n-1); more than 8
							// souls are drawn as a single figure
							if(number<=1||number>8){
								auto phases=soulWavePhases(id,state.frame);
								*instances~=sacSoul.flagInstance(color,animFrame,phases[0],phases[1],soul.position+soul.scaling*Vector3f(0.0f,0.0f,1.25f*sacSoul.soulHeight),soul.scaling,information);
							}else{
								auto soulScaling=1.0f-0.1f*(number-1);
								auto radius=sacSoul.soulRadius;
								foreach(k;0..number){
									auto angle=objects[j].facing+2*pi!float*k/number;
									auto phases=soulWavePhases(id,state.frame,angle);
									auto position=soul.position+radius*Vector3f(sin(angle),cos(angle),0.0f);
									*instances~=sacSoul.flagInstance(color,animFrame,phases[0],phases[1],position+soul.scaling*Vector3f(0.0f,0.0f,1.25f*sacSoul.soulHeight),soul.scaling*soulScaling,information);
								}
							}
						}
						B.drawSoulInstances(sacSoul.material,sacSoul.flagGrid,instances.data,rc);
					}
					if(state.greenAllySouls&&self.sacGreenSoul){
						renderSouls!true(self.sacSoul);
						renderSouls!true(self.sacGreenSoul);
					}else renderSouls!false(self.sacSoul);
				}
			}else static if(is(T==Buildings!B)){
				// do nothing
			}else static if(is(T==Effects!B)){
				if(!onlyOpaqueEffects){
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.buildingPortals.length){
					auto material=self.buildingPortal.material;
					material.bind(rc);
					scope(success) material.unbind(rc);
					B.disableCulling();
					scope(success) B.enableCulling();
					material.backend.setInformation(Vector4f(0.0f,0.0f,0.0f,0.0f));
					foreach(ref portal;objects.buildingPortals.data)
						state.buildingById!(renderBuildingPortal,(){})(portal.building,&portal,self,state,info,rc);
				}
				static if(mode==RenderMode.opaque) if(objects.debris.length||objects.fireballCastings.length||objects.fireballs.length||objects.volcanoLavaBalls.length){
					auto materials=self.sacDebris.materials;
					auto batch=&self.meshBatch;
					foreach(i;0..materials.length){
						auto material=materials[i];
						auto mesh=self.sacDebris.meshes[0][i];
						foreach(j;0..objects.debris.length){
							batch.add(mesh,modelTransformationScaled(objects.debris[j].position,objects.debris[j].rotation,0.2f*Vector3f(1.0f,1.0f,1.0f)));
						}
						foreach(j;0..objects.fireballCastings.length){
							auto scale=0.25f*min(1.0f,objects.fireballCastings[j].frame/(objects.fireballCastings[j].fireball.spell.castingTime(9)*updateFPS));
							batch.add(mesh,modelTransformationScaled(objects.fireballCastings[j].fireball.position,objects.fireballCastings[j].fireball.rotation,scale*Vector3f(1.0f,1.0f,1.0f)));
						}
						foreach(j;0..objects.fireballs.length){
							batch.add(mesh,modelTransformationScaled(objects.fireballs[j].position,objects.fireballs[j].rotation,0.25f*Vector3f(1.0f,1.0f,1.0f)));
						}
						foreach(j;0..objects.volcanoLavaBalls.length){
							batch.add(mesh,modelTransformationScaled(objects.volcanoLavaBalls[j].position,objects.volcanoLavaBalls[j].rotation,objects.volcanoLavaBalls[j].scale*Vector3f(1.0f,1.0f,1.0f)));
						}
						batch.flush(material,rc);
					}
				}
				static if(mode==RenderMode.transparent)
				if(!rc.shadowMode&&
				   (objects.explosions.length||
				    objects.styxExplosions.length)
				){
					auto material=self.explosion.material;
					auto batch=&self.meshBatch;
					foreach(j;0..objects.explosions.length){
						auto mesh=self.explosion.getFrame(objects.explosions[j].frame);
						batch.add(mesh,modelTransformationScaled(objects.explosions[j].position,Quaternionf.identity(),objects.explosions[j].scale*Vector3f(1.1f,1.1f,0.9f)));
					}
					batch.flush(material,rc);
					if(objects.styxExplosions.length) assert(material.backend is B.shadelessMaterialBackend);
					foreach(j;0..objects.styxExplosions.length){
						auto mesh=self.explosion.getFrame(objects.styxExplosions[j].frame);
						batch.add(mesh,modelTransformationScaled(objects.styxExplosions[j].position,Quaternionf.identity(),objects.styxExplosions[j].scale*Vector3f(1.1f,1.1f,0.9f)),float.nan,-1.0f);
					}
					batch.flush(material,rc);
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&(objects.sacDocCastings.length||objects.sacDocCarries.length||objects.rituals.length)){
					auto bones=&self.boneBatch;
					void addVortex(bool center)(Vector3f position,Vector2f size,float alpha,int frame){
						if(isNaN(position.x)||size.x<=0.0f||size.y<=0.0f) return;
						auto rings=RedVortex.ringSizes(frame);
						Matrix4f[3] pose;
						foreach(i,ref x;pose) x=scaleMatrix(Vector3f(size.x*rings[i].x,size.y*rings[i].y,1.0f));
						auto model=modelSpriteTransformation(position,rc);
						static if(center) bones.add(self.vortex.getCenterFrame(frame),model,pose[1..2],rc.information,alpha);
						else bones.add(self.vortex.getRimFrame(frame),model,pose[],rc.information,alpha);
					}
					void addRed(bool center)(){
						foreach(ref casting;objects.sacDocCastings.data) with(casting.vortex) addVortex!center(position,size,scale,frame);
						foreach(ref ritual;objects.rituals.data) with(ritual.vortex) addVortex!center(position,size,scale,frame);
					}
					addRed!true();
					bones.flush(self.vortex.redCenterMat,rc,false);
					addRed!false();
					bones.flush(self.vortex.redRimMat,rc,false);
					void addBlue(bool center)(){
						foreach(ref carry;objects.sacDocCarries.data){
							if(!carry.creature||!carry.status.among(SacDocCarryStatus.move,SacDocCarryStatus.shrinking)) continue;
							alias H=Vector3f[2];
							auto hitbox=state.movingObjectReadById!((ref objects,i)=>objects.hitbox(i),()=>H.init)(carry.creature);
							auto length=boxSize(hitbox).length, scale=carry.vortexScale;
							addVortex!center(boxCenter(hitbox),0.65f*length*Vector2f(1.1f*scale^^2,0.9f*scale),scale,carry.frame); // TODO: size
						}
					}
					addBlue!true();
					bones.flush(self.vortex.blueCenterMat,rc,false);
					addBlue!false();
					bones.flush(self.vortex.blueRimMat,rc,false);
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.rituals.length) renderRituals(objects,self,state,info,rc);
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.sacDocCarries.length){
					auto material=self.tether.material;
					auto bones=&self.boneBatch;
					scope(success) bones.flush(material,rc,false);
					void renderTether(ref SacDocTether tether,int frame){
						if(isNaN(tether.locations[0].x)) return;
						auto alpha=pi!float*frame/updateFPS;
						auto energy=0.375f+14.625f*(0.5f+0.25f*cos(7.0f*alpha)+0.25f*sin(11.0f*alpha));
						auto mesh=self.tether.getFrame(frame%self.tether.numFrames);
						Matrix4x4f[self.tether.numSegments+1] pose;
						foreach(i,ref x;pose){
							auto curve = tether.get(i/float(pose.length-1));
							auto rotation=rotationBetween(Vector3f(0.0f,0.0f,1.0f),curve[1].normalized);
							x=Transformation(rotation,curve[0]).getMatrix4f;
						}
						bones.add(mesh,modelTransformation(Vector3f(0.0f,0.0f,0.0f),Quaternionf.identity()),pose[],rc.information,float.nan,energy);
					}
					foreach(j;0..objects.sacDocCarries.length) renderTether(objects.sacDocCarries[j].tether,objects.sacDocCarries[j].frame);
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.guardians.length){
					auto material=self.guardianTether.material;
					auto bones=&self.boneBatch;
					scope(success) bones.flush(material,rc,false);
					void renderGuardianTether(ref Guardian guardian){
						with(guardian){
							auto diff=end-start;
							auto len=diff.length;
							auto rotation=rotationBetween(Vector3f(0.0f,0.0f,1.0f),diff/len);
							auto pulse=0.75f+0.25f*0.5f*(1.0f+sin(2.0f*pi!float*(frame%pulseFrames)/(pulseFrames-1)));
							auto model=modelTransformationScaled(start,rotation,Vector3f(pulse,pulse,(1.0f/1.5f)*len));
							auto mesh=self.guardianTether.getFrame(frame%self.guardianTether.numFrames);
							Matrix4x4f[self.guardianTether.numSegments+1] pose;
							pose[0]=pose[self.guardianTether.numSegments]=Matrix4f.identity();
							foreach(i,ref x;pose[1..$-1]){
								auto curve=get(i/float(pose.length-1));
								x=Transformation(Quaternionf.identity(),curve[0]).getMatrix4f;
							}
							bones.add(mesh,model,pose[],rc.information);
						}
					}
					foreach(ref guardian;objects.guardians.data) renderGuardianTether(guardian);
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&(objects.blueRings.length||objects.teleportRings.length)){
					auto material=self.blueRing.material;
					auto batch=&self.meshBatch;
					scope(success) batch.flush(material,rc,false);
					foreach(j;0..objects.blueRings.length){
						auto position=objects.blueRings[j].position;
						auto scale=objects.blueRings[j].scale;
						auto mesh=self.blueRing.getFrame(objects.blueRings[j].frame%self.blueRing.numFrames);
						batch.add(mesh,modelTransformationScaled(position,Quaternionf.identity(),scale*Vector3f(1.0f,1.0f,1.0f)),float.nan,20.0f*scale^^4);
					}
					foreach(j;0..objects.teleportRings.length){
						auto position=objects.teleportRings[j].position;
						auto scale=objects.teleportRings[j].scale*sqrt(1.0f-float(objects.teleportRings[j].frame)/teleportRingLifetime);
						auto mesh=self.blueRing.getFrame(objects.teleportRings[j].frame%self.blueRing.numFrames);
						batch.add(mesh,modelTransformationScaled(position,Quaternionf.identity(),0.08f*scale*Vector3f(1.0f,1.0f,1.0f)),float.nan,20.0f*scale^^2);
					}
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.levelUpRings.length){
					auto material=self.levelUpRing.material;
					auto batch=&self.meshBatch;
					scope(success) batch.flush(material,rc,false);
					foreach(j;0..objects.levelUpRings.length){
						auto position=objects.levelUpRings[j].position;
						auto scale=objects.levelUpRings[j].scale*sqrt(1.0f-float(max(0,objects.levelUpRings[j].frame))/levelUpRingLifetime);
						auto mesh=self.levelUpRing.getFrame(objects.levelUpRings[j].spriteFrame%self.levelUpRing.numFrames);
						batch.add(mesh,modelTransformationScaled(position,Quaternionf.identity(),0.08f*scale*Vector3f(1.0f,1.0f,1.0f)),float.nan,20.0f*scale);
					}
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.levelDownRings.length){
					auto material=self.levelDownRing.material;
					auto batch=&self.meshBatch;
					scope(success) batch.flush(material,rc,false);
					foreach(j;0..objects.levelDownRings.length){
						auto position=objects.levelDownRings[j].position;
						auto scale=objects.levelDownRings[j].scale*sqrt(1.0f-float(objects.levelDownRings[j].frame)/levelDownRingLifetime);
						auto mesh=self.levelDownRing.getFrame(objects.levelDownRings[j].spriteFrame%self.levelUpRing.numFrames);
						batch.add(mesh,modelTransformationScaled(position,Quaternionf.identity(),0.08f*scale*Vector3f(1.0f,1.0f,1.0f)),float.nan,20.0f*scale^^2);
					}
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode){
					auto fasterStandupTimes=state.fasterStandupTimes;
					B.Texture slimeTexture=null;
					if(self.slime.material) if(auto sdiffuse="diffuse" in self.slime.material.inputs) slimeTexture=sdiffuse.texture;
					scope(success) self.creatureRenderer.drawSpeedUpShadows(slimeTexture,rc); // (instanced)
					foreach(j;0..objects.speedUpShadows.length){
						if((objects.speedUpShadows[j].age+1)%speedUpShadowSpacing!=0) continue;
						auto id=objects.speedUpShadows[j].creature;
						if(!state.isValidTarget(id,TargetType.creature)) continue;
						auto sacObjectPetrifiedSlimedBulk=state.movingObjectReadById!((ref objects,i)=>tuple(objects.sacObject,objects.creatureStatss[i].effects.stoneEffect,objects.creatureStatss[i].effects.slimed,objects.creatureStatss[i].effects.bulk),()=>tuple(SacObject!B.init,false,false,1.0f))(id); // TODO: store within SpeedUpShadow?
						auto sacObject=sacObjectPetrifiedSlimedBulk[0], petrified=sacObjectPetrifiedSlimedBulk[1], slimed=sacObjectPetrifiedSlimedBulk[2], bulk=sacObjectPetrifiedSlimedBulk[3];
						if(!sacObject) continue;
						if(self.creatureRenderer.addSpeedUpShadow(sacObject,objects.speedUpShadows[j],petrified,slimed&&slimeTexture,bulk,rc.information,fasterStandupTimes)) continue;
						auto materials=sacObject.transparentMaterials;
						foreach(i;0..materials.length){
							auto mesh=sacObject.saxsi.meshes[i];
							auto material=materials[i];
							material.bind(rc);
							scope(success) material.unbind(rc);
							material.backend.setTransformationScaled(objects.speedUpShadows[j].position,objects.speedUpShadows[j].rotation,objects.speedUpShadows[j].scale*Vector3f(1.0f,1.0f,1.0f),rc);
							B.shadelessBoneMaterialBackend.setAlpha(0.3f);
							B.shadelessBoneMaterialBackend.setEnergy(10.0f);
							if(bulk!=1.0f) B.shadelessBoneMaterialBackend.setBulk(bulk);
							scope(success) if(bulk!=1.0f) B.shadelessBoneMaterialBackend.setBulk(1.0f);
							if(petrified) B.shadelessBoneMaterialBackend.setPetrified(true);
							scope(success) if(petrified) B.shadelessBoneMaterialBackend.setPetrified(false);
							auto idiffuse = typeof("diffuse" in material.inputs).init;
							if(slimed){
									idiffuse="diffuse" in material.inputs;
									auto sdiffuse="diffuse" in self.slime.material.inputs;
									if(auto stx=sdiffuse.texture) B.boneMaterialBackend.bindDiffuse(stx); // TODO: render slimed creatures in a separate pass/using shader setting instead?
									else idiffuse=null;
							}
							scope(success){
								if(slimed && idiffuse.texture) B.boneMaterialBackend.bindDiffuse(idiffuse.texture);
							}
							auto pose=sacObject.getRenderFrame(objects.speedUpShadows[j].animationState,objects.speedUpShadows[j].frame/updateAnimFactor,fasterStandupTimes);
							B.shadelessBoneMaterialBackend.setPose(pose.matrices);
							mesh.render(rc);
						}
					}
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&& // TODO: cloud shadows?
				                                           (objects.cloudkillCastings.length||
				                                            objects.cloudkills.length)
				){
					B.disableDepthMask();
					B.enableCulling();
					scope(success){
						B.enableCulling();
						B.enableDepthMask();
					}
					auto material=self.cloud2.blueMaterial;
					scope(success) self.morphBatch.flush(material,rc,true,(){ B.enableTransparency(); });
					void renderCloud2(Vector3f position,float radius,float scale,int frame){
						auto alpha=0.15f*scale;
						foreach(v;0..20){
							auto mesh1Mesh2Progress=self.cloud2.getFrame(frame+4*updateFPS*v,frame);
							auto mesh1=mesh1Mesh2Progress[0], mesh2=mesh1Mesh2Progress[1], progress=mesh1Mesh2Progress[2];
							self.morphBatch.add(mesh1,mesh2,progress,modelTransformationScaled(position,Quaternionf.identity(),radius*(0.5f+0.5f*scale)*(1.0f-0.3f/20*v)*Vector3f(1.3f,1.3f,0.5f)),alpha);
						}
					}
					foreach(ref cloudkillCasting;objects.cloudkillCastings.data)
						with(cloudkillCasting.cloudkill) renderCloud2(position,Cloudkill!B.cloudRadius,cloudScale,cloudFrame);
					foreach(ref cloudkill;objects.cloudkills.data)
						with(cloudkill) renderCloud2(position,Cloudkill!B.cloudRadius,cloudScale,cloudFrame);
				}
				static if(mode==RenderMode.transparent)
					if(!rc.shadowMode&&
					   (objects.lightnings.length||
					    objects.chainLightningCastingEffects.length||
					    objects.soulWindEffects.length||
					    objects.cagePulls.length||
					    objects.styxBolts.length||
					    objects.deathEffects.length)
				){
					auto material=self.lightning.material;
					auto bones=&self.boneBatch;
					scope(success) bones.flush(material,rc,false);
					void renderBolts(int totalFrames,float scale_=1.0f,bool negativeEnergy=false)(LightningBolt[] bolts,Vector3f start,Vector3f end,int frame,float α,float β,float width=1.0f){
						auto scale=scale_*width;
						auto diff=end-start;
						auto len=diff.length;
						auto rotation=rotationBetween(Vector3f(0.0f,0.0f,1.0f),diff/len);
						auto model=modelTransformationScaled(start,rotation,Vector3f(scale,scale,scale*0.1f*len));
						auto alpha=pi!float*frame/float(totalFrames);
						auto energy=0.375f+14.625f*(0.5f+0.25f*cos(7.0f*alpha)+0.25f*sin(11.0f*alpha));
						static if(negativeEnergy) energy*=-2.0f/15.0f;
						auto mesh=self.lightning.getFrame(frame%self.lightning.numFrames);
						foreach(ref bolt;bolts){
							Matrix4x4f[numLightningSegments+1] pose;
							foreach(k,ref x;pose) x=Transformation(Quaternionf.identity(),(1.0f/scale)*bolt.get(max(α,min(float(k)/numLightningSegments,β)))).getMatrix4f;
							bones.add(mesh,model,pose[],rc.information,float.nan,energy);
						}
					}
					foreach(j;0..objects.lightnings.length){
						auto start=objects.lightnings[j].start.center(state);
						auto end=objects.lightnings[j].end.center(state);
						auto frame=objects.lightnings[j].frame;
						enum totalFrames=Lightning!B.totalFrames;
						enum travelDelay=Lightning!B.travelDelay;
						auto α=0.0f,β=1.0f;
						if(frame<travelDelay){
							β=frame/float(travelDelay);
						}else if(frame>totalFrames-travelDelay){
							α=(frame-(totalFrames-travelDelay))/float(travelDelay);
						}
						auto bolts=objects.lightnings[j].bolts[];
						renderBolts!totalFrames(bolts,start,end,frame,α,β,objects.lightnings[j].width);
					}
					foreach(j;0..objects.chainLightningCastingEffects.length){
						auto start=objects.chainLightningCastingEffects[j].start;
						auto end=objects.chainLightningCastingEffects[j].end;
						auto frame=objects.chainLightningCastingEffects[j].frame;
						enum totalFrames=ChainLightningCastingEffect!B.totalFrames;
						enum travelDelay=ChainLightningCastingEffect!B.travelDelay;
						auto α=0.0f,β=1.0f;
						if(frame<travelDelay){
							β=frame/float(travelDelay);
						}else if(frame>totalFrames-travelDelay){
							α=(frame-(totalFrames-travelDelay))/float(travelDelay);
						}
						auto bolts=(&objects.chainLightningCastingEffects[j].bolt)[0..1];
						renderBolts!(totalFrames,0.5f)(bolts,start,end,frame,α,β);
					}
					foreach(j;0..objects.soulWindEffects.length){
						auto start=objects.soulWindEffects[j].start.center(state);
						auto end=objects.soulWindEffects[j].end.center(state);
						auto frame=objects.soulWindEffects[j].frame;
						enum totalFrames=SoulWindEffect.totalFrames;
						auto bolts=objects.soulWindEffects[j].bolts[];
						renderBolts!totalFrames(bolts,start,end,frame,0.0f,1.0f);
					}
					foreach(j;0..objects.cagePulls.length){
						auto creature=objects.cagePulls[j].creature;
						auto start=state.movingObjectReadById!(.shotPosition,()=>Vector3f.init)(creature);
						if(isNaN(start.x)) continue;
						auto target=objects.cagePulls[j].target;
						if(!target) continue;
						auto end=state.movingObjectReadById!(.center,()=>Vector3f.init)(target);
						if(isNaN(end.x)) continue;
						auto frame=objects.cagePulls[j].frame;
						enum totalFrames=typeof(objects.cagePulls[j]).totalFrames;
						enum travelDelay=typeof(objects.cagePulls[j]).numShootFrames;
						auto α=0.0f,β=1.0f;
						if(frame<travelDelay) β=frame/float(travelDelay);
						auto bolts=(&objects.cagePulls[j].bolt)[0..1];
						renderBolts!(totalFrames,0.75f)(bolts,start,end,frame,α,β);
					}
					foreach(j;0..objects.styxBolts.length){
						auto start=objects.styxBolts[j].position;
						auto end=objects.styxBolts[j].targetPosition;
						auto frame=objects.styxBolts[j].frame;
						enum totalFrames=StyxBolt!B.totalFrames;
						auto bolts=(&objects.styxBolts[j].bolt)[0..1];
						renderBolts!(totalFrames,1.5f,true)(bolts,start,end,frame,0.0f,1.0f);
					}
					foreach(ref deathEffect;objects.deathEffects.data){
						auto start=deathEffect.start;
						auto end=deathEffect.end;
						auto frame=deathEffect.frame;
						enum totalFrames=DeathEffect.totalFrames;
						enum travelDelay=DeathEffect.travelDelay;
						auto α=0.0f,β=1.0f;
						if(frame<travelDelay){
							β=frame/float(travelDelay);
						}else if(frame>totalFrames-travelDelay){
							α=(frame-(totalFrames-travelDelay))/float(travelDelay);
						}
						auto bolts=(&deathEffect.bolt)[0..1];
						renderBolts!(totalFrames,0.75f,true)(bolts,start,end,frame,α,β);
					}
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&(objects.wraths.length||objects.altarDestructions.length)){
					auto material=self.wrath.material;
					auto batch=&self.meshBatch;
					scope(success) batch.flush(material,rc,false);
					void renderWrath(int frame,Vector3f position,float scale_=1.0f){
						auto mesh=self.wrath.getFrame(frame);
						auto scale=scale_*self.wrath.maxScale/self.wrath.numFrames*frame;
						batch.add(mesh,modelTransformationScaled(position,Quaternionf.identity(),Vector3f(scale,scale,1.0f)));
					}
					foreach(j;0..objects.wraths.length){
						if(objects.wraths[j].status!=WrathStatus.exploding) continue;
						auto frame=objects.wraths[j].frame;
						auto position=objects.wraths[j].position+Vector3f(0.0f,0.0f,self.wrath.maxOffset/self.wrath.numFrames*objects.wraths[j].frame);
						renderWrath(frame,position);
					}
					foreach(j;0..objects.altarDestructions.length){
						enum delay=AltarDestruction.disappearDuration+AltarDestruction.floatDuration;
						if(objects.altarDestructions[j].frame<delay) continue;
						auto frame=(objects.altarDestructions[j].frame-delay)*(self.wrath.numFrames-1)/AltarDestruction.explodeDuration;
						auto position=objects.altarDestructions[j].position;
						renderWrath(frame,position,20.0f);
					}
				}
				static if(mode==RenderMode.opaque) if(objects.rockCastings.length||objects.rocks.length||
				                                      objects.soulMoleCastings.length||objects.soulMoles.length||
				                                      objects.boreCastings.length||objects.bores.length||
				                                      objects.haloOfEarthCastings.length||objects.haloOfEarths.length||
				                                      objects.eruptDebris.length||
				                                      objects.earthflingProjectiles.length||objects.flummoxProjectiles.length||objects.boulderdashProjectiles.length||
				                                      objects.bombardmentDrops.length||
				                                      objects.rockForms.length
				){
					auto materials=self.rock.materials;
					auto batch=&self.meshBatch;
					foreach(i;0..materials.length){
						auto material=materials[i];
						auto mesh=self.rock.meshes[0][i];
						foreach(j;0..objects.rockCastings.length){
							auto scale=1.0f*Vector3f(1.0f,1.0f,1.0f);
							batch.add(mesh,modelTransformationScaled(objects.rockCastings[j].rock.position,objects.rockCastings[j].rock.rotation,scale));
						}
						foreach(j;0..objects.rocks.length){
							batch.add(mesh,modelTransformationScaled(objects.rocks[j].position,objects.rocks[j].rotation,1.0f*Vector3f(1.0f,1.0f,1.0f)));
						}
						foreach(j;0..objects.soulMoleCastings.length){
							batch.add(mesh,modelTransformationScaled(objects.soulMoleCastings[j].soulMole.position,Quaternionf.identity(),Vector3f(1.0f,1.0f,1.0f)));
						}
						foreach(j;0..objects.soulMoles.length){
							batch.add(mesh,modelTransformationScaled(objects.soulMoles[j].position,Quaternionf.identity(),Vector3f(1.0f,1.0f,1.0f)));
						}
						foreach(j;0..objects.boreCastings.length){
							batch.add(mesh,modelTransformationScaled(objects.boreCastings[j].bore.position,Quaternionf.identity(),Vector3f(1.0f,1.0f,1.0f)));
						}
						foreach(j;0..objects.bores.length){
							batch.add(mesh,modelTransformationScaled(objects.bores[j].position,Quaternionf.identity(),Vector3f(1.0f,1.0f,1.0f)));
						}
						foreach(j;0..objects.haloOfEarthCastings.length){
							foreach(k;objects.haloOfEarthCastings[j].haloOfEarth.numDespawned..objects.haloOfEarthCastings[j].haloOfEarth.numSpawned){
								batch.add(mesh,modelTransformationScaled(objects.haloOfEarthCastings[j].haloOfEarth.rocks[k].position,objects.haloOfEarthCastings[j].haloOfEarth.rocks[k].rotation,haloRockSize/2.0f*Vector3f(1.0f,1.0f,1.0f)));
							}
						}
						foreach(j;0..objects.haloOfEarths.length){
							foreach(k;objects.haloOfEarths[j].numDespawned..objects.haloOfEarths[j].numSpawned){
								batch.add(mesh,modelTransformationScaled(objects.haloOfEarths[j].rocks[k].position,objects.haloOfEarths[j].rocks[k].rotation,haloRockSize/2.0f*Vector3f(1.0f,1.0f,1.0f)));
							}
						}
						foreach(j;0..objects.eruptDebris.length){
							batch.add(mesh,modelTransformationScaled(objects.eruptDebris[j].position,objects.eruptDebris[j].rotation,0.4f*Vector3f(1.0f,1.0f,1.0f)));
						}
						foreach(j;0..objects.earthflingProjectiles.length){
							batch.add(mesh,modelTransformationScaled(objects.earthflingProjectiles[j].position,objects.earthflingProjectiles[j].rotation,0.3f*Vector3f(1.0f,1.0f,1.0f)));
						}
						foreach(j;0..objects.flummoxProjectiles.length){
							batch.add(mesh,modelTransformationScaled(objects.flummoxProjectiles[j].position,objects.flummoxProjectiles[j].rotation,1.25f*Vector3f(1.0f,1.0f,1.0f)));
						}
						foreach(j;0..objects.boulderdashProjectiles.length){
							batch.add(mesh,modelTransformationScaled(objects.boulderdashProjectiles[j].position,objects.boulderdashProjectiles[j].rotation,0.3f*Vector3f(1.0f,1.0f,1.0f)));
						}
						foreach(j;0..objects.bombardmentDrops.length){
							batch.add(mesh,modelTransformationScaled(objects.bombardmentDrops[j].position,objects.bombardmentDrops[j].rotation,1.875f*Vector3f(1.0f,1.0f,1.0f)));
						}
						foreach(j;0..objects.rockForms.length){
							auto target=objects.rockForms[j].target;
							auto positionRotation=state.movingObjectReadById!((ref objects,i)=>tuple(objects.center(i),objects.rotations[i]), function Tuple!(Vector3f,Quaternionf)(){ return typeof(return).init; })(target);
							auto position=positionRotation[0], rotation=positionRotation[1];
							if(isNaN(position.x)) continue;
							auto scale=objects.rockForms[j].scale*objects.rockForms[j].relativeScale;
							batch.add(mesh,modelTransformationScaled(position,rotation,scale*Vector3f(1.0f,1.0f,1.0f)));
						}
						batch.flush(material,rc);
					}
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&(objects.swarmCastings.length||objects.swarms.length||objects.fallenProjectiles.length)){
					// TODO: render bug shadows?
					auto material=self.bug.material;
					auto batch=&self.meshBatch;
					auto mesh=self.bug.mesh;
					void renderBug(bool fallen=false)(ref Bug!B bug,float alpha){
						batch.add(mesh,modelSpriteTransformationScaled(bug.position,fallen?0.5f*bug.scale:bug.scale,rc),alpha);
					}
					foreach(j;0..objects.swarmCastings.length)
						foreach(k;0..objects.swarmCastings[j].swarm.bugs.length)
							renderBug(objects.swarmCastings[j].swarm.bugs[k],float.nan); // (alpha of the material, as before)
					foreach(j;0..objects.swarms.length){
						float alpha;
						if(objects.swarms[j].status==SwarmStatus.dispersing){
							alpha=Bug!B.alpha/64.0f*(swarmDispersingFrames-objects.swarms[j].frame);
						}else alpha=Bug!B.alpha;
						foreach(k;0..objects.swarms[j].bugs.length)
							renderBug(objects.swarms[j].bugs[k],alpha);
					}
					foreach(j;0..objects.fallenProjectiles.length){
						float alpha;
						if(objects.fallenProjectiles[j].status==SwarmStatus.dispersing){
							alpha=Bug!B.alpha/64.0f*(fallenProjectileDispersingFrames-objects.fallenProjectiles[j].frame);
						}else alpha=Bug!B.alpha;
						foreach(k;0..objects.fallenProjectiles[j].bugs.length)
							renderBug!true(objects.fallenProjectiles[j].bugs[k],alpha);
					}
					batch.flush(material,rc);
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&(objects.protectiveSwarmCastings.length||objects.protectiveSwarms.length)){
					// TODO: render bug shadows?
					auto material=self.protectiveBug.material;
					auto batch=&self.meshBatch;
					void renderProtectiveBug(ref ProtectiveBug!B protectiveBug,Vector3f position,Quaternionf rotation,float alpha){
						auto mesh=self.protectiveBug.getFrame(protectiveBug.frame%self.protectiveBug.numFrames);
						batch.add(mesh,modelSpriteTransformationScaled(position+rotate(rotation,protectiveBug.position),protectiveBug.scale,rc),alpha);
					}
					void renderProtectiveSwarm(ref ProtectiveSwarm!B protectiveSwarm){
						auto alpha=ProtectiveBug!B.alpha*protectiveSwarm.alpha;
						auto positionRotation=state.movingObjectReadById!((ref objects,i)=>tuple(objects.center(i),objects.rotations[i]),()=>Tuple!(Vector3f,Quaternionf).init)(protectiveSwarm.target);
						auto position=positionRotation[0],rotation=positionRotation[1];
						if(isNaN(position.x)) return;
						foreach(k;0..protectiveSwarm.bugs.length)
							renderProtectiveBug(protectiveSwarm.bugs[k],position,rotation,alpha);
					}
					foreach(j;0..objects.protectiveSwarmCastings.length) renderProtectiveSwarm(objects.protectiveSwarmCastings[j].protectiveSwarm);
					foreach(j;0..objects.protectiveSwarms.length) renderProtectiveSwarm(objects.protectiveSwarms[j]);
					batch.flush(material,rc);
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&(objects.airShieldCastings.length||objects.airShields.length)){
					B.disableDepthMask();
					B.enableCulling();
					scope(success) B.enableDepthMask();
					auto material=self.airShield.material;
					auto effectMaterial=self.airShieldEffect.material;
					void renderAirShield(ref AirShield!B airShield){
						auto target=airShield.target;
						auto positionRotationBoxSize=state.movingObjectReadById!((ref objects,i)=>tuple(objects.center(i),objects.positions[i],objects.rotations[i],boxSize(objects.sacObject.largeHitbox(Quaternionf.identity(),objects.scales[i],objects.animationStates[i],objects.frames[i]/updateAnimFactor))), function Tuple!(Vector3f,Vector3f,Quaternionf,Vector3f)(){ return typeof(return).init; })(target);
						auto position=positionRotationBoxSize[0], rawPosition=positionRotationBoxSize[1], rotation=positionRotationBoxSize[2], boxSize=positionRotationBoxSize[3];
						if(airShield.status==AirShieldStatus.shrinking) // not attached to the target anymore
							position=airShield.position+boxCenter(airShield.relativeHitbox), rawPosition=airShield.position, rotation=airShield.rotation, boxSize=airShield.boxSize;
						if(isNaN(position.x)) return;
						auto pulse=1.0f+0.05f*sin(2.0f*pi!float*2.0f*airShield.frame/updateFPS);
						auto scale=airShield.scale*pulse, alpha=SacAirShield!B.alpha*airShield.scale;
						boxSize.x=boxSize.y=sqrt(0.5f*(boxSize.x^^2+boxSize.y^^2));
						auto dimensions=Vector3f(2.0f,2.0f,1.5f)*boxSize;
						auto model=modelTransformationScaled(position,rotation,scale*dimensions);
						if(airShield.scale>0.0f) foreach(v;0..3){
							auto mesh1Mesh2Progress=self.airShield.getFrame(airShield.frame+20*v,airShield.frame);
							auto mesh1=mesh1Mesh2Progress[0], mesh2=mesh1Mesh2Progress[1], progress=mesh1Mesh2Progress[2];
							self.morphBatch.add(mesh1,mesh2,progress,model,alpha);
						}
						self.morphBatch.flush(material,rc,true,(){ B.enableTransparency(); B.disableDepthMask(); });
						foreach(ref particle;airShield.particles.data){
							auto location=Vector3f(particle.radius*cos(particle.θ),particle.radius*sin(particle.θ),particle.height)*airShield.particleScale;
							auto pposition=rawPosition+rotate(rotation,location);
							auto frame=particle.frame;
							auto pmesh=self.airShieldEffect.getFrame(frame%self.airShieldEffect.numFrames);
							self.meshBatch.add(pmesh,modelSpriteTransformationScaled(pposition,airShield.particleScale*pulse,rc));
						}
						self.meshBatch.flush(effectMaterial,rc);
					}
					foreach(ref airShieldCasting;objects.airShieldCastings.data) renderAirShield(airShieldCasting.airShield);
					foreach(ref airShield;objects.airShields.data) renderAirShield(airShield);
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.freezes.length){
					auto material=self.freeze.material;
					auto mesh=self.freeze.mesh;
					auto batch=&self.meshBatch;
					scope(success) batch.flush(material,rc,false);
					void renderFreeze(ref Freeze!B freeze){
						auto scale=freeze.scale;
						auto creature=freeze.creature;
						auto hitbox=state.movingObjectReadById!((ref objects,i){
							auto hitbox=objects.sacObject.largeHitbox(objects.rotations[i],objects.scales[i],objects.animationStates[i],objects.frames[i]/updateAnimFactor);
							hitbox[0]+=objects.positions[i];
							hitbox[1]+=objects.positions[i];
							return hitbox;
						}, ()=>(Vector3f[2]).init)(creature);
						auto center=boxCenter(hitbox), size=boxSize(hitbox);
						if(isNaN(center.x)) return;
						batch.add(mesh,modelTransformationScaled(center,Quaternionf.identity(),scale*size));
					}
					foreach(ref freeze;objects.freezes.data) renderFreeze(freeze);
				}
				static if(mode==RenderMode.opaque) if(objects.slimeCastings.length){
					auto material=self.slime.material;
					auto mesh=self.slime.mesh;
					auto batch=&self.meshBatch;
					scope(success) batch.flush(material,rc);
					void renderSlime(ref SlimeCasting!B slime){
						auto scale=slime.progress;
						auto offset=Vector3f(0.0f,0.0f,slime.height*slime.heightOffset);
						auto creature=slime.creature;
						import animations;
						auto sizeCenter=state.movingObjectReadById!((ref objects,i){
							auto hitbox=objects.sacObject.largeHitbox(Quaternionf.identity(),objects.scales[i],AnimationState.stance1,0);
							hitbox[0]+=objects.positions[i];
							hitbox[1]+=objects.positions[i];
							return tuple(boxSize(hitbox).length,boxCenter(hitbox));
						},()=>tuple(float.nan,Vector3f.init))(creature);
						auto size=sizeCenter[0],center=sizeCenter[1];
						if(isNaN(size)) return;
						batch.add(mesh,modelTransformationScaled(center+offset,Quaternionf.identity(),scale*size*Vector3f(1.0f,1.0f,1.0f)));
					}
					foreach(ref slime;objects.slimeCastings.data) renderSlime(slime);
				}
				static if(mode==RenderMode.opaque) if(objects.graspingViness.length||objects.vinewallCastings.length||objects.vinewalls.length){
					auto material=self.vine.material; // (the shadow pass uses the bone shadow backend, see B.drawCreatures)
					auto mesh=self.vine.mesh;
					auto bones=&self.boneBatch;
					scope(success) bones.flush(material,rc);
					void renderVine(ref Vine vine,float lengthFactor){
						if(isNaN(vine.locations[0].x)) return;
						Matrix4x4f[self.vine.numSegments+1] pose;
						foreach(i,ref x;pose){
							auto curve = vine.get(i/float(pose.length-1));
							auto rotation=rotationBetween(Vector3f(0.0f,0.0f,1.0f),curve[1].normalized);
							//auto rotation=Quaternionf.identity();
							x=Transformation(rotation,curve[0]/(vine.scale*lengthFactor)).getMatrix4f;
						}
						auto scale=vine.scale*lengthFactor*Vector3f(1.0f,1.0f,1.0f);
						bones.add(mesh,modelTransformationScaled(Vector3f(0.0f,0.0f,0.0f),Quaternionf.identity(),scale),pose[],rc.information);
					}
					foreach(ref graspingVines;objects.graspingViness.data)
						foreach(ref vine;graspingVines.vines)
							renderVine(vine,graspingVines.lengthFactor);
					foreach(ref vinewallCasting;objects.vinewallCastings.data)
						foreach(i,ref vine;vinewallCasting.vinewall.vines[vinewallCasting.vinewall.numDespawned..vinewallCasting.vinewall.numSpawned])
							renderVine(vine,vinewallCasting.vinewall.lengthFactors[vinewallCasting.vinewall.numDespawned+i]);
					foreach(ref vinewall;objects.vinewalls.data)
						foreach(i,ref vine;vinewall.vines[vinewall.numDespawned..vinewall.numSpawned])
							renderVine(vine,vinewall.lengthFactors[vinewall.numDespawned+i]);
				}
				static if(mode==RenderMode.opaque) if(objects.meanstalksCastings.length||objects.meanstalkss.length){
					auto material=self.meanstalk.material; // (the shadow pass uses the bone shadow backend, see B.drawCreatures)
					auto mesh=self.meanstalk.mesh;
					auto bones=&self.boneBatch;
					scope(success) bones.flush(material,rc);
					void renderMeanstalk(ref Meanstalk vine){
						Matrix4x4f[self.meanstalk.numSegments+1] pose;
						foreach(i,ref x;pose){
							auto t=i/float(pose.length-1);
							auto curve=t<=0.5f?vine.curve0:vine.curve1;
							auto u=t<=0.5f?2.0f*t:2.0f*t-1.0f;
							auto v=1.0f-u;
							auto position=v*v*v*curve[0]+3.0f*v*v*u*curve[1]+3.0f*v*u*u*curve[2]+u*u*u*curve[3];
							auto tangent=3.0f*v*v*(curve[1]-curve[0])+6.0f*v*u*(curve[2]-curve[1])+3.0f*u*u*(curve[3]-curve[2]);
							auto rotation=rotationBetween(Vector3f(0.0f,0.0f,1.0f),tangent.normalized);
							x=Transformation(rotation,position).getMatrix4f;
						}
						bones.add(mesh,modelTransformationScaled(Vector3f(0.0f,0.0f,0.0f),Quaternionf.identity(),Vector3f(1.0f,1.0f,1.0f)),pose[],rc.information);
					}
					foreach(ref meanstalksCasting;objects.meanstalksCastings.data)
						foreach(ref vine;meanstalksCasting.meanstalks.vines[0..meanstalksCasting.meanstalks.numVines])
							renderMeanstalk(vine);
					foreach(ref meanstalks;objects.meanstalkss.data)
						foreach(ref vine;meanstalks.vines[0..meanstalks.numVines])
							renderMeanstalk(vine);
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.rainbowEffects.length){
					auto material=self.rainbow.material;
					auto bones=&self.boneBatch;
					scope(success) bones.flush(material,rc,false);
					auto mesh=self.rainbow.mesh;
					void renderRainbow(ref RainbowEffect!B rainbow){
						Matrix4x4f[self.rainbow.numSegments+1] pose;
						auto start=rainbow.start.position, end=rainbow.end.position;
						auto direction=(end-start).normalized;
						float startProgress=0.0f,endProgress=1.0f;
						enum travelFrames=rainbow.travelFrames, delay=rainbow.delay;
						auto frame=rainbow.frame;
						if(frame<travelFrames) endProgress=float(frame)/travelFrames;
						if(travelFrames+delay<=frame) startProgress=float(frame-(travelFrames+delay))/travelFrames;
						auto defaultRotation=rotationBetween(Vector3f(0.0f,0.0f,1.0f),direction);
						auto center=0.5f*(start+end);
						auto rotationAxis=cross(Vector3f(0.0f,0.0f,1.0f),end-start).normalized;
						if(isNaN(rotationAxis.x)) rotationAxis=Vector3f(0.0f,1.0f,0.0f);
						auto positionAt(float x){
							//return (1.0f-x)*start+x*end;
							static Vector3f xy(Vector3f xyz){ return Vector3f(xyz.x,xyz.y,0.0f); }
							auto position=xy(center)+rotate(rotationQuaternion(rotationAxis,x*pi!float),xy(start-center));
							auto dstart=(xy(position)-xy(start)).length, dend=(xy(end)-xy(position)).length;
							if(dstart==0.0f&&dend==0.0f) return start;
							position.z+=dend/(dstart+dend)*start.z+dstart/(dstart+dend)*end.z;
							return position;
						}
						auto rotationAt(float x){
							return rotationQuaternion(rotationAxis,-(1.0f-x)*0.5f*pi!float+x*0.5f*pi!float)*defaultRotation;
						}
						foreach(i,ref x;pose){
							auto relativeProgress=float(i)/self.rainbow.numSegments;
							auto progress=(1.0f-relativeProgress)*startProgress+relativeProgress*endProgress;
							x=Transformation(rotationAt(progress),positionAt(progress)).getMatrix4f;
						}
						bones.add(mesh,modelTransformation(Vector3f(0.0f,0.0f,0.0f),Quaternionf.identity()),pose[],rc.information);
					}
					foreach(j;0..objects.rainbowEffects.length) renderRainbow(objects.rainbowEffects[j]);
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&(objects.animateDeads.length||objects.animateDeadEffects.length)){
					auto batch=&self.meshBatch;
					auto bones=&self.boneBatch;
					foreach(ref animateDead;objects.animateDeads.data) with(animateDead){
						if(frame>=ritualSparkLifetime) continue;
						foreach(k;0..numAnimateDeadSparks){
							RitualSprite spark;
							if(animateDeadSpark(visualSeed,k,frame,sparkPosition,0.5f*size,spark))
								batch.add(self.animateDead.sparks[spark.frame],modelSpriteTransformationScaled(spark.position,spark.size,rc));
						}
					}
					batch.flush(self.animateDead.sparkMaterial,rc);
					foreach(ref streamer;objects.animateDeadEffects.data){
						Matrix4f[animateDeadStreamerLength] pose;
						if(animateDeadStreamerPose(pose,streamer.points,streamer.end.position,streamer.frame))
							bones.add(self.animateDead.getFrame(streamer.frame),Matrix4f.identity,pose[],rc.information);
					}
					bones.flush(self.animateDead.material,rc,false);
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.reviveRays.length){
					auto bones=&self.boneBatch;
					static foreach(type;[ReviveRayType.dark,ReviveRayType.golden]){
						foreach(ref rays;objects.reviveRays.data) if(rays.type==type){
							foreach(k;0..numReviveRays){
								Matrix4f[3] pose;
								if(reviveRayPose(pose,rays.visualSeed,k,rays.frame,rays.position,rays.size))
									bones.add(self.reviveRays.ray,Matrix4f.identity,pose[],rc.information);
							}
						}
						static if(type==ReviveRayType.dark) bones.flush(self.reviveRays.darkMaterial,rc,false,true);
						else bones.flush(self.reviveRays.goldenMaterial,rc,false);
					}
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.hellmouthProjectiles.length){
					auto material=self.hellmouthProjectile.material;
					auto bones=&self.boneBatch;
					scope(success) bones.flush(material,rc,false);
					auto mesh=self.hellmouthProjectile.mesh;
					void renderHellmouthProjectile(ref HellmouthProjectile!B hellmouthProjectile){
						Matrix4x4f[self.hellmouthProjectile.numSegments+1] pose;
						foreach(i,ref x;pose){
							auto curve=hellmouthProjectile.get(i/float(pose.length-1));
							auto rotation=rotationBetween(Vector3f(0.0f,0.0f,1.0f),curve[1].normalized);
							x=Transformation(rotation,curve[0]).getMatrix4f;
						}
						auto mesh=self.hellmouthProjectile.mesh;
						bones.add(mesh,modelTransformation(Vector3f(0.0f,0.0f,0.0f),Quaternionf.identity()),pose[],rc.information);
					}
					foreach(j;0..objects.hellmouthProjectiles.length) renderHellmouthProjectile(objects.hellmouthProjectiles[j]);
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&(objects.dragonfireCastings.length||objects.dragonfires.length)){
					B.disableDepthMask();
					B.disableCulling();
					scope(success){
						B.enableCulling();
						B.enableDepthMask();
					}
					foreach(i,mat;self.dragonfire.obj.materials){
						scope(success) self.morphBatch.flush(mat,rc,true,(){ B.enableTransparency(); });
						void renderDragonfire(Vector3f position,Vector3f direction,int frame,float scale){
							auto mesh1Mesh2Progress=self.dragonfire.getFrame(frame%self.dragonfire.numFrames);
							auto mesh1=mesh1Mesh2Progress[0], mesh2=mesh1Mesh2Progress[1], progress=mesh1Mesh2Progress[2];
							assert(mesh1.length==mesh2.length&&mesh1.length==self.dragonfire.obj.materials.length);
							auto intermediate=Vector3f(direction.x,direction.y,0.0f).normalized;
							auto rotation=rotationBetween(intermediate,direction)*rotationBetween(Vector3f(0.0f,1.0f,0.0f),intermediate);
							self.morphBatch.add(mesh1[i],mesh2[i],progress,modelTransformationScaled(position,rotation,scale*Vector3f(1.0f,1.0f,1.0f)));
						}
						foreach(ref dragonfireCasting;objects.dragonfireCastings.data) with(dragonfireCasting) renderDragonfire(dragonfire.position,dragonfire.direction,dragonfire.frame,scale);
						foreach(ref dragonfire;objects.dragonfires.data) renderDragonfire(dragonfire.position,dragonfire.direction,dragonfire.frame,dragonfire.scale);
					}
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&(objects.soulWindCastings.length||objects.soulWinds.length)){
					B.disableCulling();
					scope(success) B.enableCulling();
					void renderSoulWind(ref SoulWind!B soulWind){
						auto position=soulWind.position;
						foreach(layer;0..2){
							auto material=self.soulWind.materials[layer];
							material.bind(rc);
							scope(exit) material.unbind(rc);
							self.soulWind.setParameters(layer,soulWind.frame); // (positions computed in the vertex shader)
							B.soulWindMaterialBackend.setTransformation(position,Quaternionf.identity(),rc);
							self.soulWind.meshes[layer].render(rc);
						}
					}
					foreach(ref soulWindCasting;objects.soulWindCastings.data)
						renderSoulWind(soulWindCasting.soulWind);
					foreach(ref soulWind;objects.soulWinds.data)
						renderSoulWind(soulWind);
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.explosionCastings.length){
					B.disableDepthMask();
					B.enableCulling();
					scope(success){
						B.enableCulling();
						B.enableDepthMask();
					}
					auto material=self.explosionEffect.material;
					scope(success) self.morphBatch.flush(material,rc,true,(){ B.enableAdditive(); }); // original: material flags 0x12012008 (src alpha, one), 0x426760
					void renderExplosionEffect(ref ExplosionEffect effect){
						auto frame=effect.frame;
						// original: alpha min(512·sqrt(size),255), so the ball fades in while it is small (PyroExplosionRun 0x426c99)
						auto alpha=SacExplosionEffect!B.alpha*min(1.0f,sqrt(effect.scale)*512.0f/255.0f);
						auto rotation=facingQuaternion(effect.rotationSpeed*frame/updateFPS);
						auto scale=effect.scale;
						auto radius=scale*effect.maxRadius;
						auto position=effect.position+Vector3f(0.0f,0.0f,radius);
						auto model=modelTransformationScaled(position,rotation,radius*Vector3f(1.1f,1.1f,0.9f));
						foreach(v;0..SacExplosionEffect!B.numLayers){ // TODO
							auto mesh1Mesh2Progress=self.explosionEffect.getFrame(frame+20*v,frame);
							auto mesh1=mesh1Mesh2Progress[0], mesh2=mesh1Mesh2Progress[1], progress=mesh1Mesh2Progress[2];
							self.morphBatch.add(mesh1,mesh2,progress,model,alpha);
						}
					}
					foreach(ref explosionCasting;objects.explosionCastings.data)
						foreach(ref effect;explosionCasting.effects[0..explosionCasting.count])
							renderExplosionEffect(effect);
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&& // TODO: cloud shadows?
														   (objects.rainOfFrogsCastings.length||
															objects.rainOfFrogss.length||
														    objects.plagueCastings.length||
														    objects.plagues.length||
														    objects.rainOfFireCastings.length||
														    objects.rainOfFires.length)
				){
					B.disableDepthMask();
					B.enableCulling();
					scope(success){
						B.enableCulling();
						B.enableDepthMask();
					}
					auto material=self.cloud.material;
					scope(success) self.morphBatch.flush(material,rc,true,(){ B.enableTransparency(); });
					void renderCloud(Vector3f position,float radius,float scale,int frame){
						auto model=modelTransformationScaled(position,Quaternionf.identity(),radius*(0.5f+0.5f*scale)*Vector3f(1.3f,1.3f,0.4f));
						foreach(v;0..20){
							auto mesh1Mesh2Progress=self.cloud.getFrame(frame+4*updateFPS*v);
							auto mesh1=mesh1Mesh2Progress[0], mesh2=mesh1Mesh2Progress[1], progress=mesh1Mesh2Progress[2];
							self.morphBatch.add(mesh1,mesh2,progress,model,scale);
						}
					}
					foreach(ref rainOfFrogsCasting;objects.rainOfFrogsCastings.data)
						with(rainOfFrogsCasting.rainOfFrogs) renderCloud(position,spell.effectRange,cloudScale,cloudFrame);
					foreach(ref rainOfFrogs;objects.rainOfFrogss.data)
						with(rainOfFrogs) renderCloud(position,spell.effectRange,cloudScale,cloudFrame);
					foreach(ref plagueCasting;objects.plagueCastings.data)
						with(plagueCasting.plague) renderCloud(position,spell.effectRange,cloudScale,cloudFrame);
					foreach(ref plague;objects.plagues.data)
						with(plague) renderCloud(position,spell.effectRange,cloudScale,cloudFrame);
					foreach(ref rainOfFireCasting;objects.rainOfFireCastings.data)
						with(rainOfFireCasting.rainOfFire) renderCloud(position,0.5f*spell.effectRange,cloudScale,cloudFrame);
					foreach(ref rainOfFire;objects.rainOfFires.data)
						with(rainOfFire) renderCloud(position,0.5f*spell.effectRange,cloudScale,cloudFrame);
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.rainFrogs.length){
					auto material=self.rainFrog.material;
					auto batch=&self.meshBatch;
					foreach(j;0..objects.rainFrogs.length){
						auto position=objects.rainFrogs[j].position+Vector3f(0.0f,0.0f,0.5f*self.rainFrog.size);
						if(auto target=objects.rainFrogs[j].target){
							auto targetPositionTargetRotation=state.movingObjectReadById!((ref objects,i)=>tuple(objects.positions[i],objects.rotations[i]),()=>Tuple!(Vector3f,Quaternionf).init)(target);
							auto targetPosition=targetPositionTargetRotation[0], targetRotation=targetPositionTargetRotation[1];
							position=targetPosition+rotate(targetRotation,position);
						}
						auto frame=objects.rainFrogs[j].animationFrame;
						auto mesh=self.rainFrog.getFrame(frame%self.rainFrog.numFrames);
						batch.add(mesh,modelSpriteTransformation(position,rc));
					}
					batch.flush(material,rc);
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&(objects.demonicRifts.length||objects.charmCastings.length||objects.charms.length)){
					auto material=self.demonicRiftSpirit.material;
					auto bones=&self.boneBatch;
					scope(success) bones.flush(material,rc,false);
					void renderDemonicRiftSpirit(ref DemonicRiftSpirit!B demonicRiftSpirit){
						auto scale=demonicRiftSpirit.scale;
						auto frame=demonicRiftSpirit.frame;
						Matrix4x4f[self.demonicRiftSpirit.numSegments+1] pose;
						foreach(i,ref x;pose){
							auto progress=float(i)/self.demonicRiftSpirit.numSegments;
							auto curve=demonicRiftSpirit.get(progress);
							x=Transformation(rotationBetween(Vector3f(0.0f,0.0f,1.0f),curve[1].normalized),curve[0]).getMatrix4f;
							foreach(k;0..3) foreach(l;0..3) x.arrayof[k*4+l]*=scale;
						}
						auto mesh=self.demonicRiftSpirit.getFrame(frame%self.demonicRiftSpirit.numFrames);
						bones.add(mesh,modelTransformation(Vector3f(0.0f,0.0f,0.0f),Quaternionf.identity()),pose[],rc.information);
					}
					foreach(ref demonicRift;objects.demonicRifts.data)
						foreach(ref spirit;demonicRift.spirits[demonicRift.numDespawned..demonicRift.numSpawned])
							renderDemonicRiftSpirit(spirit);
					void renderCharmSpirit(ref CharmSpirit!B charmSpirit){
						auto scale=0.5f;
						auto frame=charmSpirit.frame;
						Matrix4x4f[self.demonicRiftSpirit.numSegments+1] pose;
						foreach(i,ref x;pose){
							auto progress=float(i)/self.demonicRiftSpirit.numSegments;
							auto curve=charmSpirit.get(progress);
							x=Transformation(rotationBetween(Vector3f(0.0f,0.0f,1.0f),curve[1].normalized),curve[0]).getMatrix4f;
							foreach(k;0..3) foreach(l;0..3) x.arrayof[k*4+l]*=scale;
						}
						auto mesh=self.demonicRiftSpirit.getFrame(frame%self.demonicRiftSpirit.numFrames);
						bones.add(mesh,modelTransformation(Vector3f(0.0f,0.0f,0.0f),Quaternionf.identity()),pose[],rc.information);
					}
					foreach(ref charmCasting;objects.charmCastings.data)
						foreach(ref spirit;charmCasting.charm.spirits)
							renderCharmSpirit(spirit);
					foreach(ref charm;objects.charms.data)
						foreach(ref spirit;charm.spirits)
							renderCharmSpirit(spirit);
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&(objects.demonicRifts.length||objects.demonicRiftCastings.length)){
					auto material=self.demonicRiftBorder.material;
					auto batch=&self.meshBatch;
					scope(success) batch.flush(material,rc,false);
					void renderDemonicRiftBorder(ref DemonicRift!B rift){
						auto position=rift.position;
						auto heightScale=rift.heightScale;
						auto radius=rift.radius;
						auto mesh=self.demonicRiftBorder.getFrame(rift.frame%self.demonicRiftBorder.numFrames);
						batch.add(mesh,modelTransformationScaled(position,Quaternionf.identity(),radius*Vector3f(1.0f,1.0f,heightScale)),heightScale^^2);
					}
					foreach(j;0..objects.demonicRiftCastings.length) renderDemonicRiftBorder(objects.demonicRiftCastings[j].demonicRift);
					foreach(j;0..objects.demonicRifts.length) renderDemonicRiftBorder(objects.demonicRifts[j]);
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.demonicRiftEffects.length){
					auto material=self.demonicRiftEffect.material;
					auto batch=&self.meshBatch;
					scope(success) batch.flush(material,rc);
					foreach(j;0..objects.demonicRiftEffects.length){
						auto position=objects.demonicRiftEffects[j].position;
						//auto radius=objects.demonicRiftEffects[j].radius;
						auto radius=DemonicRift!B.radius;
						auto scale=objects.demonicRiftEffects[j].scale;
						auto mesh=self.demonicRiftEffect.getFrame(objects.demonicRiftEffects[j].frame%self.demonicRiftEffect.numFrames);
						batch.add(mesh,modelTransformationScaled(position,Quaternionf.identity(),scale*radius*Vector3f(1.0f,1.0f,1.0f)),float.nan,20.0f*scale^^4);
					}
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.healingAuras.length){
					B.disableDepthMask();
					B.enableCulling();
					auto material=self.healingAura.material;
					scope(success){
						self.morphBatch.flush(material,rc,true,(){ B.enableAdditive(); });
						B.enableDepthMask();
					}
					void renderHealingAura(ref HealingAura!B healingAura){
						auto target=healingAura.target;
						auto positionRotationBoxSize=state.movingObjectReadById!((ref objects,i)=>tuple(objects.center(i),objects.positions[i],objects.rotations[i],boxSize(objects.sacObject.largeHitbox(Quaternionf.identity(),objects.scales[i],objects.animationStates[i],objects.frames[i]/updateAnimFactor))), function Tuple!(Vector3f,Vector3f,Quaternionf,Vector3f)(){ return typeof(return).init; })(target);
						auto position=positionRotationBoxSize[0], rawPosition=positionRotationBoxSize[1], rotation=positionRotationBoxSize[2], boxSize=positionRotationBoxSize[3];
						if(isNaN(position.x)) return;
						auto scale=healingAura.scale;//+0.05f*(1.0f*sin(2.0f*pi!float*2.0f*healingAura.frame/updateFPS));
						boxSize.x=boxSize.y=sqrt(0.5f*(boxSize.x^^2+boxSize.y^^2));
						auto dimensions=Vector3f(1.9f,1.9f,1.45f)*boxSize;
						auto model=modelTransformationScaled(position,rotation,-scale*dimensions);
						foreach(v;0..3){
							auto mesh1Mesh2Progress=self.healingAura.getFrame(healingAura.frame+20*v,healingAura.frame);
							auto mesh1=mesh1Mesh2Progress[0], mesh2=mesh1Mesh2Progress[1], progress=mesh1Mesh2Progress[2];
							self.morphBatch.add(mesh1,mesh2,progress,model);
						}
					}
					foreach(ref healingAura;objects.healingAuras.data) renderHealingAura(healingAura);
				}
				static if(mode==RenderMode.opaque) if(objects.spikes.length||objects.wallOfSpikesCastings.length||objects.wallOfSpikess.length){
					auto material=self.spike.material;
					auto batch=&self.meshBatch;
					assert(material.backend is B.defaultMaterialBackend);
					void renderSpike(float scale,Vector3f position,Vector3f direction){
						auto ndirection=direction/direction.z;
						auto modelMatrix=translationMatrix(position)*scaleMatrix(Vector3f(scale,scale,scale*direction.z))*shearMatrix(Axis.z,ndirection.x,ndirection.y);
						batch.add(self.spike.mesh,modelMatrix);
					}
					foreach(ref spike;objects.spikes.data) renderSpike(spike.currentScale,spike.position,spike.direction);
					foreach(ref wallOfSpikesCasting;objects.wallOfSpikesCastings.data){
						foreach(i,ref spike;wallOfSpikesCasting.wallOfSpikes.spikes[wallOfSpikesCasting.wallOfSpikes.numDespawned..wallOfSpikesCasting.wallOfSpikes.numSpawned]){
							renderSpike(
								spike.scale*wallOfSpikesCasting.wallOfSpikes.spikeScale,
								spike.position,
								spike.direction/wallOfSpikesCasting.wallOfSpikes.spikeScale,
							);
						}
					}
					foreach(ref wallOfSpikes;objects.wallOfSpikess.data){
						foreach(i,ref spike;wallOfSpikes.spikes[wallOfSpikes.numDespawned..wallOfSpikes.numSpawned]){
							renderSpike(
								spike.scale*wallOfSpikes.spikeScale,
								spike.position,
								spike.direction/wallOfSpikes.spikeScale,
							);
						}
						}
					batch.flush(material,rc);
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&(objects.firewalls.length||objects.firewallCastings.length)){
					auto material=self.firewall.material;
					auto bones=&self.boneBatch;
					scope(success) bones.flush(material,rc);
					void renderFirewall(ref Firewall!B firewall){
						auto direction=firewall.direction;
						auto rotation=rotationBetween(Vector3f(0.0f,1.0f,0.0f),Vector3f(direction.x,direction.y,0.0f));
						//auto alpha=pi!float*frame/float(totalFrames);
						//auto energy=0.375f+14.625f*(0.5f+0.25f*cos(7.0f*alpha)+0.25f*sin(11.0f*alpha));
						//B.shadelessBoneMaterialBackend.setEnergy(energy);
						auto frame=firewall.frame;
						auto mesh=self.firewall.getFrame(frame%self.firewall.numFrames);
						enum numSegments=self.firewall.numSegments;
						enum thickness=firewall.wallThickness;
						auto range=firewall.spell.effectRange;
						auto left=firewall.left,right=firewall.right;
						Matrix4x4f[numSegments+1] pose;
						foreach(k,ref x;pose){
							auto t=(range-2.5f)*(float(numSegments)/(numSegments-2)*2.0f)*(float(k)/numSegments-0.5f);
							auto scale=firewall.scale(t);
							auto position=firewall.get(t,state);
							auto fixup=max(0.0f,position.z-firewall.low(t,state));
							x=Transformation(rotation,position-fixup).getMatrix4f*scaleMatrix(scale*Vector3f(thickness,0.0f,firewall.height(t)+fixup));
						}
						bones.add(mesh,modelTransformation(Vector3f(0.0f,0.0f,0.0f),Quaternionf.identity()),pose[],rc.information);
					}
					foreach(j;0..objects.firewallCastings.length)
						renderFirewall(objects.firewallCastings[j].firewall);
					foreach(j;0..objects.firewalls.length)
						renderFirewall(objects.firewalls[j]);
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&(objects.wailingWallSpirits.length||objects.wailingWalls.length||objects.wailingWallCastings.length)){
					auto material=self.wailingWallSpirit.material;
					auto bones=&self.boneBatch;
					scope(success) bones.flush(material,rc,false);
					void renderWailingWallSpirit(ref WailingWallSpirit!B wailingWallSpirit){
						auto scale=wailingWallSpirit.scale;
						auto frame=wailingWallSpirit.frame;
						Matrix4x4f[self.wailingWallSpirit.numSegments+1] pose;
						foreach(i,ref x;pose){
							auto progress=float(i)/self.wailingWallSpirit.numSegments;
							auto curve=wailingWallSpirit.get(progress);
							if(wailingWallSpirit.status==WailingWallSpiritStatus.patrolling)
								curve[0].z+=state.getHeight(curve[0]);
							x=Transformation(rotationBetween(Vector3f(0.0f,0.0f,1.0f),curve[1].normalized),curve[0]).getMatrix4f;
							foreach(k;0..3) foreach(l;0..3) x.arrayof[k*4+l]*=scale;
						}
						auto mesh=self.wailingWallSpirit.getFrame(frame%self.wailingWallSpirit.numFrames);
						bones.add(mesh,modelTransformation(Vector3f(0.0f,0.0f,0.0f),Quaternionf.identity()),pose[],rc.information);
					}
					foreach(ref spirit;objects.wailingWallSpirits.data)
						renderWailingWallSpirit(spirit);
					foreach(j;0..objects.wailingWallCastings.length){
						auto wailingWall=&objects.wailingWallCastings[j].wailingWall;
						foreach(ref spirit;wailingWall.spirits[wailingWall.numDespawned..wailingWall.numSpawned])
							renderWailingWallSpirit(spirit);
					}
					foreach(ref wailingWall;objects.wailingWalls.data)
						foreach(ref spirit;wailingWall.spirits[wailingWall.numDespawned..wailingWall.numSpawned])
							renderWailingWallSpirit(spirit);
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&(objects.wailingWalls.length||objects.wailingWallCastings.length)){
					auto material=self.wailingWall.material;
					auto bones=&self.boneBatch;
					scope(success) bones.flush(material,rc);
					void renderWailingWall(ref WailingWall!B wailingWall){
						if(wailingWall.top==0.0f) return;
						auto direction=wailingWall.direction;
						auto rotation=rotationBetween(Vector3f(0.0f,1.0f,0.0f),Vector3f(direction.x,direction.y,0.0f));
						//auto alpha=pi!float*frame/float(totalFrames);
						//auto energy=0.375f+14.625f*(0.5f+0.25f*cos(7.0f*alpha)+0.25f*sin(11.0f*alpha));
						//B.shadelessBoneMaterialBackend.setEnergy(energy);
						auto frame=wailingWall.frame;
						auto mesh=self.wailingWall.getFrame(frame%self.wailingWall.numFrames);
						enum numSegments=self.wailingWall.numSegments;
						enum thickness=wailingWall.wallThickness;
						auto range=wailingWall.spell.effectRange;
						auto left=wailingWall.left,right=wailingWall.right;
						Matrix4x4f[numSegments+1] pose;
						foreach(k,ref x;pose){
							auto t=(range-2.5f)*(float(numSegments)/(numSegments-2)*2.0f)*(float(k)/numSegments-0.5f);
							auto scale=wailingWall.scale(t);
							auto position=wailingWall.get(t,state);
							auto fixup=max(0.0f,position.z-wailingWall.low(t,state));
							x=Transformation(rotation,position-fixup).getMatrix4f*scaleMatrix(scale*Vector3f(thickness,0.0f,wailingWall.height(t)+fixup));
						}
						bones.add(mesh,modelTransformation(Vector3f(0.0f,0.0f,0.0f),Quaternionf.identity()),pose[],rc.information);
					}
					foreach(j;0..objects.wailingWallCastings.length)
						renderWailingWall(objects.wailingWallCastings[j].wailingWall);
					foreach(j;0..objects.wailingWalls.length)
						renderWailingWall(objects.wailingWalls[j]);
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.fences.length){
					static foreach(phase;0..2){{
						auto material=self.fence.materials[phase];
						static if(phase==0){ // (quad shape, not a mesh: as before)
							material.bind(rc);
							scope(success) material.unbind(rc);
							foreach(ref fence;objects.fences.data){
								foreach(ref post;fence.posts[fence.numDespawned..fence.numSpawned]){
									auto scale=post.scale*self.fence.size;
									material.backend.setSpriteTransformationScaled(post.position,scale,rc);
									self.quad.render(rc);
								}
							}
						}else{
							auto batch=&self.meshBatch;
							foreach(ref fence;objects.fences.data){
								foreach(ref post;fence.posts[fence.numDespawned..fence.numSpawned]){
									auto scale=post.scale*self.fence.size;
									auto mesh=self.fence.getFrame(post.frame%self.fence.numFrames);
									batch.add(mesh,modelSpriteTransformationScaled(post.position,scale,rc));
								}
							}
							batch.flush(material,rc);
						}
					}}
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&(objects.intestinalVaporizations.length||objects.intestinalVaporizationCastings.length)){
					auto material=self.intestinalVaporization.material;
					auto batch=&self.meshBatch;
					scope(success) batch.flush(material,rc);
					void renderIntestinalVaporization(ref IntestinalVaporization!B intestinalVaporization){
						if(intestinalVaporization.status!=IntestinalVaporizationStatus.flying) return;
						auto position=intestinalVaporization.position;
						auto frame=intestinalVaporization.frame;
						auto mesh=self.intestinalVaporization.getFrame(frame%self.intestinalVaporization.numFrames);
						batch.add(mesh,modelSpriteTransformation(position,rc));
					}
					foreach(j;0..objects.intestinalVaporizationCastings.length)
						renderIntestinalVaporization(objects.intestinalVaporizationCastings[j].intestinalVaporization);
					foreach(j;0..objects.intestinalVaporizations.length)
						renderIntestinalVaporization(objects.intestinalVaporizations[j]);
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.intestinalVaporizationEffects.length){
					auto material=self.intestinalVaporizationEffect.material;
					auto batch=&self.meshBatch;
					scope(success) batch.flush(material,rc);
					void renderIntestinalVaporizationEffect(ref IntestinalVaporizationEffect!B intestinalVaporizationEffect){
						auto scale=max(0.75f,min(intestinalVaporizationEffect.scale,3.0f));
						auto position=intestinalVaporizationEffect.position;
						auto frame=intestinalVaporizationEffect.frame;
						auto mesh=self.intestinalVaporizationEffect.getFrame(frame%self.intestinalVaporization.numFrames);
						batch.add(mesh,modelSpriteTransformationScaled(position,scale,rc));
					}
					foreach(j;0..objects.intestinalVaporizationEffects.length)
						renderIntestinalVaporizationEffect(objects.intestinalVaporizationEffects[j]);
				}
				static if(mode==RenderMode.opaque) if(objects.blindRageCastings.length||objects.blindRages.length){
					foreach(i,mat;self.blindRage.obj.materials){
						scope(success) self.morphBatch.flush(mat,rc,false);
						void renderBlindRage(Vector3f position,Vector3f direction,BlindRageStatus status,int frame,float scale){
							final switch(status) with(BlindRageStatus){
								case casting: frame=self.blindRage.castFrame(frame); break;
								case flying: frame=self.blindRage.flyFrame(frame); break;
								case formingFist: frame=self.blindRage.fistFrame(frame); break;
								case exploding: return;
							}
							auto mesh1Mesh2Progress=self.blindRage.getFrame(frame%self.blindRage.numFrames);
							auto mesh1=mesh1Mesh2Progress[0], mesh2=mesh1Mesh2Progress[1], progress=mesh1Mesh2Progress[2];
							assert(mesh1.length==mesh2.length&&mesh1.length==self.blindRage.obj.materials.length);
							auto intermediate=Vector3f(direction.x,direction.y,0.0f).normalized;
							auto rotation=rotationBetween(intermediate,direction)*rotationBetween(Vector3f(0.0f,1.0f,0.0f),intermediate);
							self.morphBatch.add(mesh1[i],mesh2[i],progress,modelTransformationScaled(position,rotation,scale*Vector3f(1.0f,1.0f,1.0f)));
						}
						foreach(ref blindRageCasting;objects.blindRageCastings.data) with(blindRageCasting) renderBlindRage(blindRage.position,blindRage.direction,blindRage.status,blindRage.frame,blindRage.scale);
						foreach(ref blindRage;objects.blindRages.data) renderBlindRage(blindRage.position,blindRage.direction,blindRage.status,blindRage.frame,blindRage.scale);
					}
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.blindRages.length){
					auto material=self.blindRageExplosion.material;
					auto batch=&self.meshBatch;
					scope(success) batch.flush(material,rc,false);
					void renderBlindRageExplosion(int frame,Vector3f position,float scale_=1.0f){
						auto mesh=self.blindRageExplosion.getFrame(frame);
						auto scale=scale_*self.blindRageExplosion.maxScale/self.blindRageExplosion.numFrames*frame;
						batch.add(mesh,modelTransformationScaled(position,Quaternionf.identity(),Vector3f(scale,scale,1.0f)));
					}
					foreach(j;0..objects.blindRages.length){
						if(objects.blindRages[j].status!=BlindRageStatus.exploding) continue;
						auto frame=objects.blindRages[j].frame;
						auto position=objects.blindRages[j].position+Vector3f(0.0f,0.0f,self.blindRageExplosion.maxOffset/self.blindRageExplosion.numFrames*objects.blindRages[j].frame);
						renderBlindRageExplosion(frame,position);
					}
					foreach(j;0..objects.altarDestructions.length){
						enum delay=AltarDestruction.disappearDuration+AltarDestruction.floatDuration;
						if(objects.altarDestructions[j].frame<delay) continue;
						auto frame=(objects.altarDestructions[j].frame-delay)*(self.blindRageExplosion.numFrames-1)/AltarDestruction.explodeDuration;
						auto position=objects.altarDestructions[j].position;
						renderBlindRageExplosion(frame,position,20.0f);
					}
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.blindRageEffects.length){
					auto sacParticle=SacParticle!B.get(ParticleType.castPyro2);
					auto mat=sacParticle.material;
					auto batch=&self.meshBatch;
					scope(success) batch.flush(mat,rc);
					void renderBlindRageEffect(ref BlindRageEffect!B blindRageEffect){
						auto target=blindRageEffect.target;
						auto positionRotation=state.movingObjectReadById!((ref objects,i)=>tuple(objects.positions[i],objects.rotations[i]), function Tuple!(Vector3f,Quaternionf)(){ return typeof(return).init; })(target);
						auto position=positionRotation[0], rotation=positionRotation[1];
						if(isNaN(position.x)) return;
						foreach(ref particle;blindRageEffect.particles.data){
							auto location=Vector3f(particle.radius*cos(particle.θ),particle.radius*sin(particle.θ),particle.height);
							auto pposition=position+rotate(rotation,location);
							auto frame=particle.frame;
							auto scale=0.5f;
							auto pmesh=sacParticle.getMesh(frame);
							batch.add(pmesh,modelSpriteTransformationScaled(pposition,scale,rc));
						}
					}
					foreach(j;0..objects.blindRageEffects.length)
						renderBlindRageEffect(objects.blindRageEffects[j]);
				}
				static if(mode==RenderMode.opaque) if(objects.bovineInterventions.length){
					foreach(i,mat;self.cow.obj.materials){
						scope(success) self.morphBatch.flush(mat,rc,false);
						void renderCow(Vector3f position,Quaternionf rotation,int frame){
							auto mesh1Mesh2Progress=self.cow.getFrame(frame);
							auto mesh1=mesh1Mesh2Progress[0], mesh2=mesh1Mesh2Progress[1], progress=mesh1Mesh2Progress[2];
							assert(mesh1.length==mesh2.length&&mesh1.length==self.cow.obj.materials.length);
							self.morphBatch.add(mesh1[i],mesh2[i],progress,modelTransformationScaled(position,rotation,4.0f*Vector3f(1.0f,1.0f,1.0f)));
						}
						foreach(ref cow;objects.bovineInterventions.data) renderCow(cow.position,cow.rotation,cow.frame);
					}
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.charmHearts.length){
					auto material=self.charmHeart.material;
					auto batch=&self.meshBatch;
					scope(success) batch.flush(material,rc);
					foreach(j;0..objects.charmHearts.length){
						auto position=state.movingObjectReadById!((ref objects,i,scale){
							auto hitbox=objects.hitbox(i);
							return 0.5f*(hitbox[1]+hitbox[0])+Vector3f(0.0f,0.0f,0.75f*scale*(hitbox[1].z-hitbox[0].z));
						},()=>Vector3f.init)(objects.charmHearts[j].target,objects.charmHearts[j].scale);
						if(isNaN(position.x)) continue;
						auto frame=objects.charmHearts[j].frame;
						auto mesh=self.charmHeart.getFrame(frame%self.charmHeart.numFrames);
						auto scale=1.5f*objects.charmHearts[j].scale*objects.charmHearts[j].creatureScale;
						position.z+=0.4f*scale;
						batch.add(mesh,modelSpriteTransformationScaled(position,scale,rc));
					}
				}
				if(objects.deathCastings.length&&(mode==RenderMode.opaque||!rc.shadowMode)){
					foreach(i,mat;self.death.obj.materials){
						auto originalBackend=mat.backend;
						scope(success) mat.backend=originalBackend;
						static if(mode==RenderMode.opaque){
							mat.backend=B.buildingSummonMaterialBackend1;
							B.buildingSummonMaterialBackend1.bind(mat,rc);
							scope(success) B.buildingSummonMaterialBackend1.unbind(mat,rc);
						}else{
							mat.backend=B.buildingSummonMaterialBackend2;
							B.buildingSummonMaterialBackend2.bind(mat,rc);
							scope(success) B.buildingSummonMaterialBackend2.unbind(mat,rc);
						}
						void renderDeath(Vector3f position,float facing,DeathStatus status,int frame){
							if(status!=DeathStatus.emerging) return;
							auto progress=float(frame)/Death!B.numEmergingFrames;
							auto thresholdZ=-Death!B.castingGradientSize+(Death!B.height+Death!B.castingGradientSize)*progress;
							auto mesh=self.death.obj.meshes[0];
							assert(mesh.length==self.death.obj.materials.length);
							auto rotation=facingQuaternion(facing);
							mat.backend.setTransformation(position+Vector3f(0.0f,0.0f,Death!B.hoverHeight),rotation,rc);
							static if(mode==RenderMode.opaque){
								B.buildingSummonMaterialBackend1.setThresholdZ(thresholdZ);
							}else static if(mode==RenderMode.transparent){
								B.buildingSummonMaterialBackend2.setThresholdZ(thresholdZ,thresholdZ+Death!B.castingGradientSize);
							}else static assert(0);
							mesh[i].render(rc);
						}
						foreach(ref deathCasting;objects.deathCastings.data) with(deathCasting) renderDeath(death.position,death.facing,death.status,death.frame);
						//foreach(ref death;objects.deaths) renderDeath(death.position,death.facing,death.status,death.frame);
					}
				}
				static if(mode==RenderMode.opaque) if(objects.deathCastings.length||objects.deaths.length){
					foreach(i,mat;self.death.obj.materials){
						scope(success) self.morphBatch.flush(mat,rc,false);
						int animationFrame(DeathStatus status,int frame){
							final switch(status) with(DeathStatus){
								case emerging: return self.death.emergingFrame(frame);
								case spawning: return self.death.spawningFrame(frame);
								case casting,walking: return self.death.walkingFrame(frame);
								case attacking: return self.death.attackingFrame(frame);
								case despawning: return self.death.despawningFrame(frame);
							}
						}
						void renderDeath(ref Death!B death){
							auto position=death.position,facing=death.facing,status=death.status,frame=death.frame;
							if(status==DeathStatus.emerging) return;
							auto mesh1Mesh2Progress=status==DeathStatus.despawning?
								self.death.getDespawningFrame(frame,animationFrame(death.lastStatus,death.lastFrame)):
								self.death.getFrame(animationFrame(status,frame)%self.death.numFrames);
							auto mesh1=mesh1Mesh2Progress[0], mesh2=mesh1Mesh2Progress[1], progress=mesh1Mesh2Progress[2];
							assert(mesh1.length==mesh2.length&&mesh1.length==self.death.obj.materials.length);
							auto rotation=facingQuaternion(facing);
							self.morphBatch.add(mesh1[i],mesh2[i],progress,modelTransformation(position+Vector3f(0.0f,0.0f,Death!B.hoverHeight),rotation));
						}
						foreach(ref deathCasting;objects.deathCastings.data) renderDeath(deathCasting.death);
						foreach(ref death;objects.deaths.data) renderDeath(death);
					}
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&(objects.deathCastings.length||objects.deaths.length)){
					B.disableDepthMask();
					B.enableCulling();
					auto material=self.deathAura.material;
					scope(success){
						self.morphBatch.flush(material,rc,true,(){ B.enableAdditive(); });
						B.enableDepthMask();
					}
					void renderDeathAura(ref Death!B death){
						auto position=death.position+Vector3f(0.0f,0.0f,0.5f*death.height);
						auto scale=float(death.auraFrame%death.numAuraFrames)/death.numAuraFrames;
						auto dimensions=Vector3f(2.4f,2.4f,1.9f)*death.height;
						auto model=modelTransformationScaled(position,Quaternionf.identity(),-scale*dimensions);
						auto energy=-0.25f/3.0f*(1.0f-scale)^^2;
						foreach(v;0..3){
							auto mesh1Mesh2Progress=self.deathAura.getFrame(death.auraFrame+20*v,death.auraFrame);
							auto mesh1=mesh1Mesh2Progress[0], mesh2=mesh1Mesh2Progress[1], progress=mesh1Mesh2Progress[2];
							self.morphBatch.add(mesh1,mesh2,progress,model,float.nan,energy);
						}
					}
					foreach(ref deathCasting;objects.deathCastings.data) renderDeathAura(deathCasting.death);
					foreach(ref death;objects.deaths.data) renderDeathAura(death);
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.brainiacEffects.length){
					auto material=self.brainiacEffect.material;
					auto batch=&self.meshBatch;
					scope(success) batch.flush(material,rc);
					foreach(j;0..objects.brainiacEffects.length){
						auto position=objects.brainiacEffects[j].position;
						auto rotation=rotationBetween(Vector3f(0.0f,0.0f,1.0f),objects.brainiacEffects[j].direction); // TODO: precompute this?
						auto frame=objects.brainiacEffects[j].frame;
						auto relativeProgress=float(frame)/self.brainiacEffect.numFrames;
						auto scale=1.0f+0.6f*relativeProgress^^2.5f;
						auto mesh=self.brainiacEffect.getFrame(objects.brainiacEffects[j].frame%self.brainiacEffect.numFrames);
						batch.add(mesh,modelTransformationScaled(position,rotation,scale*Vector3f(1.0f,1.0f,1.0f)),0.95f*(1.0f-relativeProgress)^^1.5f);
					}
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.shrikeEffects.length){
					auto material=self.shrikeEffect.material;
					auto batch=&self.meshBatch;
					scope(success) batch.flush(material,rc);
					foreach(j;0..objects.shrikeEffects.length){
						auto position=objects.shrikeEffects[j].position;
						auto rotation=rotationBetween(Vector3f(0.0f,0.0f,1.0f),objects.shrikeEffects[j].direction); // TODO: precompute this?
						auto frame=objects.shrikeEffects[j].frame;
						auto relativeProgress=float(frame)/self.shrikeEffect.numFrames;
						auto scale=(1.0f+0.6f*relativeProgress^^2.5f)*objects.shrikeEffects[j].scale;
						auto mesh=self.shrikeEffect.getFrame(objects.shrikeEffects[j].frame%self.shrikeEffect.numFrames);
						batch.add(mesh,modelTransformationScaled(position,rotation,scale*Vector3f(1.0f,1.0f,1.0f)),0.95f*(1.0f-relativeProgress)^^2.0f);
					}
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.spitfireEffects.length){
					auto fire=SacParticle!B.get(ParticleType.fire);
					auto material=fire.material;
					auto batch=&self.meshBatch;
					scope(success) batch.flush(material,rc);
					foreach(j;0..objects.spitfireEffects.length){
						auto position=objects.spitfireEffects[j].position;
						auto frame=objects.spitfireEffects[j].frame;
						auto scale=objects.spitfireEffects[j].scale;
						auto mesh=fire.getMesh(objects.spitfireEffects[j].frame%fire.numFrames);
						batch.add(mesh,modelSpriteTransformationScaled(position,scale,rc));
					}
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.gargoyleEffects.length){
					auto rock=SacParticle!B.get(ParticleType.rock);
					auto material=rock.material;
					auto batch=&self.meshBatch;
					scope(success) batch.flush(material,rc);
					foreach(j;0..objects.gargoyleEffects.length){
						auto position=objects.gargoyleEffects[j].position;
						auto frame=objects.gargoyleEffects[j].frame;
						auto scale=objects.gargoyleEffects[j].scale;
						auto mesh=rock.getMesh(objects.gargoyleEffects[j].frame%rock.numFrames);
						batch.add(mesh,modelSpriteTransformationScaled(position,scale,rc));
					}
				}
				static foreach(arrow;["sylph","ranger"])
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&(mixin(`objects.`~arrow~`Effects`).length||mixin(`objects.`~arrow~`Projectiles`).length)){
					auto material=mixin(`self.arrow.`~arrow~`Material`);
					material.bind(rc);
					B.disableCulling();
					scope(success){
						B.enableCulling();
						material.unbind(rc);
					}
					foreach(j;0..mixin(`objects.`~arrow~`Effects`).length){
						auto id=mixin(`objects.`~arrow~`Effects`)[j].attacker;
						if(!state.isValidTarget(id,TargetType.creature)) continue;
						auto mesh=self.arrow.getFrame(mixin(`objects.`~arrow~`Effects`)[j].frame%(16*updateAnimFactor));
						// static void renderLoadedArrow(B)(ref MovingObject!B object,SacScene scene,Mesh mesh,ObjectState!B state,RenderInfo!B* info,B.RenderContext rc){
						// 	// implementation moved to outer scope due to compiler bug
						// }
						state.movingObjectById!(renderLoadedArrow!B,(){})(id,mesh,state,info,rc);
					}
					foreach(j;0..mixin(`objects.`~arrow~`Projectiles`).length){
						auto position=mixin(`objects.`~arrow~`Projectiles`)[j].position;
						auto velocity=mixin(`objects.`~arrow~`Projectiles`)[j].velocity;
						auto direction=velocity.normalized;
						auto rotation=rotationBetween(Vector3f(0.0f,0.0f,1.0f),direction);
						auto mesh=self.arrow.getFrame(mixin(`objects.`~arrow~`Projectiles`)[j].frame%(16*updateAnimFactor));
						self.meshBatch.add(mesh,modelTransformationScaled(position,rotation,Vector3f(1.0f,1.0f,1.6f)));
					}
					self.meshBatch.flush(material,rc,false);
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.basiliskEffects.length){
					auto material=self.basiliskEffect.material;
					auto batch=&self.meshBatch;
					scope(success) batch.flush(material,rc);
					foreach(j;0..objects.basiliskEffects.length){
						auto position=objects.basiliskEffects[j].position;
						auto rotation=rotationBetween(Vector3f(0.0f,0.0f,1.0f),objects.basiliskEffects[j].direction); // TODO: precompute this?
						auto frame=objects.basiliskEffects[j].frame;
						auto relativeProgress=float(frame)/self.basiliskEffect.numFrames;
						auto scale=1.0f+0.6f*relativeProgress^^2.5f;
						auto mesh=self.basiliskEffect.getFrame(objects.basiliskEffects[j].frame%self.basiliskEffect.numFrames);
						batch.add(mesh,modelTransformationScaled(position,rotation,scale*Vector3f(1.0f,1.0f,1.0f)),0.95f*(1.0f-relativeProgress)^^1.5f);
					}
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&(objects.tickfernoProjectiles.length||objects.phoenixProjectiles.length)){
					auto material=self.laser.material;
					auto bones=&self.boneBatch;
					scope(success) bones.flush(material,rc,false);
					void renderLaser(float scale,int frame,Vector3f start,Vector3f end){
						auto diff=end-start;
						auto len=diff.length;
						auto rotation=rotationBetween(Vector3f(0.0f,0.0f,1.0f),diff/len);
						//auto pulse=0.75f+0.25f*0.5f*(1.0f+sin(2.0f*pi!float*(frame%pulseFrames)/(pulseFrames-1)));
						auto model=modelTransformationScaled(start,rotation,Vector3f(scale,scale,len));
						auto mesh=self.laser.getFrame(frame%self.laser.numFrames);
						Matrix4x4f[self.laser.numSegments+1] pose;
						pose[0]=pose[self.laser.numSegments]=Matrix4f.identity();
						foreach(i,ref x;pose[1..$-1]){
							auto curve=Vector3f(0.0f,0.0f,0.0f);
							if(i+1==pose[1..$-1].length) curve.z=(1.0f/3.0f)*max(0.0f,1.0f-2.0f/len);
							x=Transformation(Quaternionf.identity(),curve).getMatrix4f;
						}
						bones.add(mesh,model,pose[],rc.information);
					}
					foreach(ref projectile;objects.tickfernoProjectiles.data) renderLaser(2.0f/3.0f,projectile.frame,projectile.startPosition,projectile.position);
					foreach(ref projectile;objects.phoenixProjectiles.data) renderLaser(2.0f/3.0f,projectile.frame,projectile.startPosition,projectile.position);
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.magnifryers.length){
					auto material=self.magnifryerBeam.material;
					auto bones=&self.boneBatch;
					scope(success) bones.flush(material,rc,false);
					foreach(ref magnifryer;objects.magnifryers.data){
						if(magnifryer.beamFade==0.0f) continue;
						auto start=state.buildingById!((ref building,gun,state)=>magnifryerMuzzle(gun,building,state),()=>Vector3f.init)(magnifryer.building,magnifryer.gun,state);
						if(isNaN(start.x)) continue;
						auto end=magnifryer.beamEnd;
						auto diff=end-start;
						auto len=diff.length;
						if(len==0.0f) continue;
						auto dir=diff/len;
						auto up=dir.z<0.99f&&dir.z>-0.99f?Vector3f(0.0f,0.0f,1.0f):Vector3f(1.0f,0.0f,0.0f);
						auto p2=cross(dir,up).normalized;
						auto p1=cross(p2,dir);
						auto rotation=Quaternionf.fromMatrix(Matrix4x4f([
							p2.x,p2.y,p2.z,0.0f,
							-p1.x,-p1.y,-p1.z,0.0f,
							dir.x,dir.y,dir.z,0.0f,
							0.0f,0.0f,0.0f,1.0f]));
						auto width=3.0f*magnifryer.beamFade;
						auto model=modelTransformationScaled(start,rotation,Vector3f(width,width,len));
						auto mesh=self.magnifryerBeam.getFrame(cast(int)(magnifryer.beamPhase*self.magnifryerBeam.numFrames));
						Matrix4x4f[self.magnifryerBeam.numSegments+1] pose;
						pose[]=Matrix4f.identity();
						pose[0]=scaleMatrix(Vector3f(0.25f,0.25f,1.0f));
						pose[$-1]=pose[0];
						bones.add(mesh,model,pose[],rc.information);
					}
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&(objects.tickfernoEffects.length||objects.vortickEffects.length||objects.phoenixEffects.length)){
					auto material=self.tube.material;
					auto batch=&self.meshBatch;
					scope(success) batch.flush(material,rc);
					void renderTube(Vector3f position,Vector3f direction,int frame,float scale_,float ltfactor=1.0f){
						auto rotation=rotationBetween(Vector3f(0.0f,0.0f,1.0f),direction); // TODO: precompute this?
						auto relativeProgress=float(frame)/(ltfactor*self.tube.numFrames);
						auto scale=scale_*(1.0f+0.6f*relativeProgress^^2.5f);
						auto mesh=self.tube.getFrame(frame%self.tube.numFrames);
						batch.add(mesh,modelTransformationScaled(position,rotation,scale*Vector3f(1.0f,1.0f,1.0f)),0.95f*(1.0f-relativeProgress)^^1.5f);
					}
					foreach(ref effect;objects.tickfernoEffects.data) renderTube(effect.position,effect.direction,effect.frame,1.2f,2.0f);
					foreach(ref effect;objects.vortickEffects.data){
						auto lifetime=vortickRingLifetime(effect);
						float progress=cast(float)effect.frame/lifetime;
						float initialScale=vortickRingScale*(1.0f+vortickRingSizeVariation*vortickRingVariation(effect,2u));
						float expansion=max(1.0f,vortickRingExpansion*(1.0f+vortickRingExpansionVariation*vortickRingVariation(effect,3u)));
						float scale=initialScale*(1.0f+(expansion-1.0f)*progress);
						float drift=vortickRingDrift*(1.0f+vortickRingDriftVariation*vortickRingVariation(effect,4u))*effect.frame/cast(float)updateFPS;
						auto position=effect.position+drift*effect.direction;
						auto rotation=rotationBetween(Vector3f(0.0f,0.0f,1.0f),effect.direction);
						int atlasFrame=min(self.tube.numFrames-1,cast(int)(progress*self.tube.numFrames));
						auto mesh=self.tube.getFrame(atlasFrame);
						batch.add(mesh,modelTransformationScaled(position,rotation,scale*Vector3f(1.0f,1.0f,1.0f)),vortickRingOpacity*(1.0f-progress),vortickRingEnergy);
					}
					foreach(ref effect;objects.phoenixEffects.data) renderTube(effect.position,effect.direction,effect.frame,1.2f,2.0f);
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.vortexEffects.length){
					auto material=self.vortexEffect.material;
					auto batch=&self.meshBatch;
					scope(success) batch.flush(material,rc);
					foreach(ref effect;objects.vortexEffects.data){
						foreach(ref particle;effect.particles.data){
							auto position=particle.position;
							auto frame=particle.frame;
							auto scale=(0.6f+0.4f*frame/(effect.duration*updateFPS)*particle.scale);
							auto alpha=(1.0f-1.0f*effect.frame/(effect.duration*updateFPS))^^2;
							auto mesh=self.vortexEffect.getFrame(frame%self.vortexEffect.numFrames);
							batch.add(mesh,modelSpriteTransformationScaled(effect.position+position,scale,rc),alpha);
						}
					}
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.squallEffects.length){
					auto material=self.squallEffect.material;
					auto batch=&self.meshBatch;
					scope(success) batch.flush(material,rc);
					void renderSquallEffect(Vector3f position,Vector3f direction,int frame,float scale_,float ltfactor=1.0f){
						auto rotation=rotationBetween(Vector3f(0.0f,0.0f,1.0f),direction); // TODO: precompute this?
						auto relativeProgress=float(frame)/(ltfactor*self.squallEffect.numFrames);
						auto scale=scale_*(1.0f+1.0f*relativeProgress^^2.5f);
						auto mesh=self.squallEffect.getFrame(frame%self.squallEffect.numFrames);
						batch.add(mesh,modelTransformationScaled(position,rotation,scale*Vector3f(1.0f,1.0f,1.0f)),0.95f*(1.0f-relativeProgress)^^1.5f);
					}
					foreach(ref effect;objects.squallEffects.data) renderSquallEffect(effect.position,effect.direction,effect.frame,0.6f,2.0f);
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.pyromaniacRockets.length){
					auto material=self.pyromaniacRocket.material;
					auto batch=&self.meshBatch;
					scope(success) batch.flush(material,rc,false);
					void renderPyromaniacRocket(Vector3f position,Vector3f direction,int frame){
						auto rotation=rotationBetween(Vector3f(0.0f,0.0f,1.0f),direction); // TODO: precompute this?
						auto mesh=self.pyromaniacRocket.getFrame(frame%self.pyromaniacRocket.numFrames);
						batch.add(mesh,modelTransformation(position,rotation));
					}
					foreach(ref effect;objects.pyromaniacRockets.data) renderPyromaniacRocket(effect.position,effect.direction,effect.frame);
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.gnomeEffects.length){
					auto material=self.gnomeEffect.material;
					auto batch=&self.meshBatch;
					scope(success) batch.flush(material,rc,false);
					void renderGnomeEffect(Vector3f position,Vector3f direction,int frame){
						auto rotation=rotationBetween(Vector3f(0.0f,0.0f,1.0f),direction); // TODO: precompute this?
						auto mesh=self.gnomeEffect.getFrame(frame%self.gnomeEffect.numFrames);
						batch.add(mesh,modelTransformation(position,rotation));
					}
					foreach(ref effect;objects.gnomeEffects.data) renderGnomeEffect(effect.position,effect.direction,effect.frame);
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.warmongerGuns.length){
					auto material=self.warmongerEffect.material;
					auto batch=&self.meshBatch;
					scope(success) batch.flush(material,rc,false);
					void renderWarmongerEffect(Vector3f position,Vector3f direction,int frame){
						auto rotation=rotationBetween(Vector3f(0.0f,0.0f,1.0f),direction); // TODO: precompute this?
						auto mesh=self.warmongerEffect.getFrame(frame%self.warmongerEffect.numFrames);
						batch.add(mesh,modelTransformation(position,rotation));
					}
					foreach(ref effect;objects.warmongerGuns.data) renderWarmongerEffect(effect.position,effect.direction,effect.frame);
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.poisonDarts.length){
					auto material=self.poisonDart.material;
					auto batch=&self.meshBatch;
					scope(success) batch.flush(material,rc,false);
					void renderPoisonDart(Vector3f position,Vector3f direction){
						auto rotation=rotationBetween(Vector3f(0.0f,0.0f,1.0f),direction); // TODO: precompute this?
						batch.add(self.poisonDart.mesh,modelTransformation(position,rotation));
					}
					foreach(ref effect;objects.poisonDarts.data) renderPoisonDart(effect.position,effect.direction);
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.mutantProjectiles.length){
					auto material=self.mutantProjectile.material;
					auto batch=&self.meshBatch;
					scope(success) batch.flush(material,rc);
					foreach(j;0..objects.mutantProjectiles.length){
						auto position=objects.mutantProjectiles[j].position;
						auto frame=objects.mutantProjectiles[j].frame;
						auto mesh=self.mutantProjectile.getFrame(frame%self.mutantProjectile.numFrames);
						batch.add(mesh,modelSpriteTransformation(position,rc));
					}
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.abominationProjectiles.length){
					auto material=self.abominationProjectile.material;
					auto batch=&self.meshBatch;
					scope(success) batch.flush(material,rc);
					foreach(j;0..objects.abominationProjectiles.length){
						auto position=objects.abominationProjectiles[j].position;
						auto frame=objects.abominationProjectiles[j].frame;
						auto mesh=self.abominationProjectile.getFrame(frame%self.abominationProjectile.numFrames);
						batch.add(mesh,modelSpriteTransformation(position,rc));
					}
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.abominationDroplets.length){
					// drawn like the other blood drops (decaying particles)
					auto sacParticle=SacParticle!B.get(ParticleType.bloodDrop);
					auto material=sacParticle.material;
					auto batch=&self.meshBatch;
					scope(success) batch.flush(material,rc);
					foreach(j;0..objects.abominationDroplets.length){
						auto droplet=&objects.abominationDroplets[j];
						auto totalLifetime=max(1,droplet.totalLifetime);
						auto age=max(0,totalLifetime-droplet.drop.lifetime);
						auto mesh=sacParticle.meshes[min(age*cast(int)sacParticle.meshes.length/totalLifetime,cast(int)sacParticle.meshes.length-1)];
						batch.add(mesh,modelSpriteTransformationScaled(droplet.drop.position,droplet.drop.scale,rc),max(0.0f,float(droplet.drop.lifetime)/totalLifetime),float.nan,Vector4f(0.0f,0.0f,0.0f,0.0f));
					}
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&(objects.bombardProjectiles.length||objects.rainOfFireDrops.length)){
					auto material=self.bombardProjectile.material;
					auto batch=&self.meshBatch;
					foreach(j;0..objects.bombardProjectiles.length){
						auto position=objects.bombardProjectiles[j].position;
						auto frame=objects.bombardProjectiles[j].frame;
						auto mesh=self.bombardProjectile.getFrame(frame%self.bombardProjectile.numFrames);
						batch.add(mesh,modelSpriteTransformation(position,rc));
					}
					foreach(j;0..objects.rainOfFireDrops.length){
						auto position=objects.rainOfFireDrops[j].position;
						auto frame=objects.rainOfFireDrops[j].frame;
						auto mesh=self.bombardProjectile.getFrame(frame%self.bombardProjectile.numFrames);
						batch.add(mesh,modelSpriteTransformationScaled(position,2.5f,rc));
					}
					batch.flush(material,rc);
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.flurryProjectiles.length){
					auto material=self.flurryProjectile.material;
					auto batch=&self.meshBatch;
					foreach(j;0..objects.flurryProjectiles.length){
						auto position=objects.flurryProjectiles[j].position;
						auto rotation=objects.flurryProjectiles[j].rotation;
						batch.add(self.flurryProjectile.mesh,modelTransformation(position,rotation));
					}
					batch.flush(material,rc,false);
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.flurryImplosions.length){
					auto material=self.flurryImplosion.material;
					auto batch=&self.meshBatch;
					foreach(j;0..objects.flurryImplosions.length){
						auto position=objects.flurryImplosions[j].position;
						auto scale=objects.flurryImplosions[j].scale*Vector3f(1.1f,1.1f,0.9f);
						batch.add(self.flurryImplosion.mesh,modelTransformationScaled(position,Quaternionf.identity(),scale));
					}
					batch.flush(material,rc,false);
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&(
					                                           objects.frozenGroundCastings.length||
					                                           objects.frozenGroundSnowballs.length
				                                           )
				){
					B.disableDepthMask();
					B.enableCulling();
					scope(success){
						B.enableDepthMask();
					}
					auto materials=self.snowball.materials;
					foreach(i,mat;materials){
						B.shadelessMaterialBackend.bind(mat,rc);
						B.enableAdditive();
						B.shadelessMaterialBackend.setEnergy(10.0f);
						scope(success) B.shadelessMaterialBackend.unbind(mat,rc);
						auto mesh=self.snowball.meshes[0][i];
						void renderSnowball(ref FrozenGroundSnowball!B snowball,float scale){
							B.shadelessMaterialBackend.setTransformationScaled(snowball.position,snowball.rotation,scale*Vector3f(1.0f,1.0f,1.0f),rc);
							mesh.render(rc);
						}
						foreach(ref frozenGroundCasting;objects.frozenGroundCastings.data){
							auto scale=frozenGroundCasting.scale;
							renderSnowball(frozenGroundCasting.snowball,scale);
						}
						foreach(ref frozenGroundSnowball;objects.frozenGroundSnowballs.data){
							renderSnowball(frozenGroundSnowball,1.0f);
						}
					}
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.frozenGrounds.length){
					auto mat=self.frozenGround.material;
					self.widgetRenderer.prepare(state); // (the map table of the current frame)
					mat.bind(rc);
					mat.backend.setTransformation(Vector3f(0.0f,0.0f,0.0f),Quaternionf.identity(),rc); // TODO: don't create rotation matrix
					scope(success) mat.unbind(rc);
					auto mapTable=&self.widgetRenderer.mapTable;
					B.setEffectTerrain(mat,mapTable.table,mapTable.columns,mapTable.rows,state.map.n,state.map.m);
					auto mesh=self.frozenGround.mesh;
					foreach(ref frozenGround;objects.frozenGrounds.data){
						self.frozenGround.setParameters(frozenGround.center,frozenGround.minRadius,frozenGround.curRadius,frozenGround.maxRadius);
						mesh.render(rc);
					}
				}
				}else{
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.volcanos.length){
					self.widgetRenderer.prepare(state); // (the map table of the current frame)
					foreach(ref volcano;objects.volcanos.data){
						if(volcano.frame<volcano.volcanoFrame) continue;
						auto eruptFrame=volcano.frame-volcano.volcanoFrame;
						auto remaining=(volcano.progress-Volcano!B.residual)/(1.0f-Volcano!B.residual)*volcano.spell.duration*updateFPS;
						auto position=Vector3f(volcano.position.x,volcano.position.y,0.0f);
						position.z=state.getHeight(position);
						{
							auto mat=self.volcanoLava.material;
							mat.bind(rc);
							scope(success) mat.unbind(rc);
							mat.backend.setTransformation(position,Quaternionf.identity(),rc);
							self.volcanoLava.setParameters(position,eruptFrame,remaining);
							self.volcanoLava.mesh.render(rc);
						}
						{
							auto alpha=min(1.0f,1.1f*eruptFrame/self.volcanoCloud.fadeFrames)*min(1.0f,max(0.0f,remaining)/updateFPS);
							auto mat=self.volcanoCloud.material;
							mat.bind(rc);
							scope(success) mat.unbind(rc);
							mat.backend.setAlpha(alpha);
							mat.backend.setTransformation(position,Quaternionf.identity(),rc);
							self.volcanoCloud.setParameters(position,eruptFrame);
							self.volcanoCloud.mesh.render(rc);
						}
						{
							auto mat=self.volcanoSpatter.material;
							mat.bind(rc);
							B.disableCulling();
							scope(success){
								B.enableCulling();
								mat.unbind(rc);
							}
							mat.backend.setTransformation(position,Quaternionf.identity(),rc);
							auto mapTable=&self.widgetRenderer.mapTable;
							B.setEffectTerrain(mat,mapTable.table,mapTable.columns,mapTable.rows,state.map.n,state.map.m);
							self.volcanoSpatter.setParameters(position,eruptFrame);
							self.volcanoSpatter.mesh.render(rc);
						}
					}
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&(objects.tornadoCastings.length||objects.tornados.length)){
					void renderTornado(ref Tornado!B tornado){
						auto alpha=sqrt(sqrt(min(1.0f,1.5f*tornado.scale)));
						auto home=tornado.home;
						auto depth=-(Vector4f(home.x,home.y,home.z,1.0f)*rc.viewMatrix).z;
						auto lod=depth<=10.0f?1.0f:cast(float)min(1.0,0.5^^(cast(double)(depth-10.0f)/10.0));
						enum numSegments=128,numRings=128;
						auto camRight=rotate(facingQuaternion(-degtorad(info.camera.turn)),Vector3f(1.0f,0.0f,0.0f));
						self.tornado.ensureMeshes(numSegments,numRings);
						void renderPart(ref B.Material mat,B.Mesh mesh,int part){
							mat.bind(rc);
							B.disableCulling();
							scope(exit){
								B.enableCulling();
								mat.unbind(rc);
							}
							// (positions computed in the vertex shader)
							self.tornado.setParameters(part,tornado.axisPoints,tornado.radii,tornado.spinPhase,cast(int)tornado.animPhase,info.camera.position,Vector2f(camRight.x,camRight.y));
							mat.backend.setAlpha(alpha);
							mat.backend.setTransformation(tornado.top,Quaternionf.identity(),rc);
							mesh.render(rc);
						}
						renderPart(self.tornado.material,self.tornado.mesh,0);
						renderPart(self.tornado.material3,self.tornado.mesh3,2);
						renderPart(self.tornado.material2,self.tornado.mesh2,1);
					}
					foreach(ref tornadoCasting;objects.tornadoCastings.data)
						renderTornado(tornadoCasting.tornado);
					foreach(ref tornado;objects.tornados.data)
						renderTornado(tornado);
				}
				} // onlyOpaqueEffects
				if(!onlyOpaqueEffects){
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.silverbackEffects.length){
					auto cold=SacParticle!B.get(ParticleType.cold);
					auto material=cold.material;
					auto batch=&self.meshBatch;
					scope(success) batch.flush(material,rc);
					foreach(j;0..objects.silverbackEffects.length){
						auto position=objects.silverbackEffects[j].position;
						auto frame=objects.silverbackEffects[j].frame;
						auto scale=objects.silverbackEffects[j].scale;
						auto mesh=cold.getMesh(objects.silverbackEffects[j].frame%cold.numFrames);
						batch.add(mesh,modelSpriteTransformationScaled(position,scale,rc));
					}
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.lifeShields.length){
					auto material=self.lifeShield.material;
					auto batch=&self.meshBatch;
					scope(success) batch.flush(material,rc,false);
					foreach(j;0..objects.lifeShields.length){
						auto target=objects.lifeShields[j].target;
						auto positionRotationBoxSize=state.movingObjectReadById!((ref objects,i)=>tuple(objects.center(i),objects.rotations[i],boxSize(objects.sacObject.largeHitbox(Quaternionf.identity(),objects.scales[i],objects.animationStates[i],objects.frames[i]/updateAnimFactor))), function Tuple!(Vector3f,Quaternionf,Vector3f)(){ return typeof(return).init; })(target);
						auto position=positionRotationBoxSize[0], rotation=positionRotationBoxSize[1], boxSize=positionRotationBoxSize[2];
						if(isNaN(position.x)) continue;
						auto scale=objects.lifeShields[j].scale;
						auto mesh=self.lifeShield.getFrame(objects.lifeShields[j].frame%self.lifeShield.numFrames);
						batch.add(mesh,modelTransformationScaled(position,rotation,scale*1.4f*boxSize));
					}
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.divineSights.length){
					auto material=self.divineSight.material;
					auto batch=&self.meshBatch;
					scope(success) batch.flush(material,rc);
					foreach(j;0..objects.divineSights.length){
						auto position=objects.divineSights[j].position;
						auto frame=objects.divineSights[j].frame;
						auto mesh=self.divineSight.getFrame(frame%self.divineSight.numFrames);
						auto scale=objects.divineSights[j].scale;
						auto alpha=scale^^2;
						batch.add(mesh,modelSpriteTransformationScaled(position,scale,rc),alpha);
					}
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.blightMites.length){
					auto material=self.blightMite.material;
					auto batch=&self.meshBatch;
					scope(success) batch.flush(material,rc);
					foreach(j;0..objects.blightMites.length){
						auto position=objects.blightMites[j].position;
						if(auto target=objects.blightMites[j].target){
							auto targetPositionTargetRotation=state.movingObjectReadById!((ref objects,i)=>tuple(objects.positions[i],objects.rotations[i]),()=>Tuple!(Vector3f,Quaternionf).init)(target);
							auto targetPosition=targetPositionTargetRotation[0], targetRotation=targetPositionTargetRotation[1];
							position=targetPosition+rotate(targetRotation,position);
						}
						auto frame=objects.blightMites[j].frame;
						auto mesh=self.blightMite.getFrame(frame%self.blightMite.numFrames);
						auto alpha=objects.blightMites[j].alpha;
						batch.add(mesh,modelSpriteTransformation(position,rc),alpha);
					}
				}
				static if(mode==RenderMode.transparent) if(objects.webPulls.length){
					auto material=self.cord.material;
					auto batch=&self.meshBatch;
					auto mesh=self.cord.mesh;
					void renderCord(Vector3f start,Vector3f end,float scale=1.0f){
						auto direction=end-start;
						auto len=direction.length;
						auto rotation=rotationBetween(Vector3f(0.0f,0.0f,1.0f),direction/len);
						batch.add(mesh,modelTransformationScaled(start,rotation,Vector3f(scale,scale,len)));
					}
					foreach(ref webPull;objects.webPulls.data){
						if(!webPull.target) continue;
						auto start=state.movingObjectReadById!(.shotPosition,()=>Vector3f.init)(webPull.creature);
						auto end=state.movingObjectReadById!(.center,()=>Vector3f.init)(webPull.target);
						if(isNaN(end.x)) continue;
						auto α=min(1.0f,float(webPull.frame)/webPull.numShootFrames);
						renderCord(start,(1-α)*start+α*end);
					}
					batch.flush(material,rc);
					material=self.web.material;
					mesh=self.web.mesh;
					void renderWeb(int target,float scale){
						if(!target) return;
						auto positionRotationBoxSize=state.movingObjectReadById!((ref objects,i)=>tuple(objects.center(i),objects.rotations[i],boxSize(objects.sacObject.largeHitbox(Quaternionf.identity(),objects.scales[i],objects.animationStates[i],objects.frames[i]/updateAnimFactor))), function Tuple!(Vector3f,Quaternionf,Vector3f)(){ return typeof(return).init; })(target);
						auto position=positionRotationBoxSize[0], rotation=positionRotationBoxSize[1], boxSize=positionRotationBoxSize[2];
						if(isNaN(position.x)) return;
						batch.add(mesh,modelTransformationScaled(position,rotation,scale*1.4f*boxSize));
					}
					foreach(ref webPull;objects.webPulls.data){
						auto scale=max(0.0f,min(1.0f,float(webPull.frame-webPull.numShootFrames)/webPull.numGrowFrames));
						renderWeb(webPull.target,scale);
					}
					batch.flush(material,rc);
				}
				static if(mode==RenderMode.transparent) if(objects.cagePulls.length){
					auto material=self.cage.material;
					auto batch=&self.meshBatch;
					void renderCage(int target,int frame,float scale){
						if(!target) return;
						auto positionRotationBoxSize=state.movingObjectReadById!((ref objects,i)=>tuple(objects.center(i),objects.rotations[i],boxSize(objects.sacObject.largeHitbox(Quaternionf.identity(),objects.scales[i],objects.animationStates[i],objects.frames[i]/updateAnimFactor))), function Tuple!(Vector3f,Quaternionf,Vector3f)(){ return typeof(return).init; })(target);
						auto position=positionRotationBoxSize[0], rotation=positionRotationBoxSize[1], boxSize=positionRotationBoxSize[2];
						if(isNaN(position.x)) return;
						auto mesh=self.cage.getFrame(frame%self.cage.numFrames);
						batch.add(mesh,modelTransformationScaled(position,rotation,scale*1.4f*boxSize));
					}
					foreach(ref cagePull;objects.cagePulls.data){
						auto scale=max(0.0f,min(1.0f,float(cagePull.frame-cagePull.numShootFrames)/cagePull.numGrowFrames));
						renderCage(cagePull.target,cagePull.frame,scale);
					}
					batch.flush(material,rc);
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&objects.stickyBombs.length){
					auto material=self.stickyBomb.material;
					auto batch=&self.meshBatch;
					scope(success) batch.flush(material,rc);
					foreach(j;0..objects.stickyBombs.length){
						auto position=objects.stickyBombs[j].position;
						if(auto target=objects.stickyBombs[j].target){
							auto targetPositionTargetRotation=state.movingObjectReadById!((ref objects,i)=>tuple(objects.positions[i],objects.rotations[i]),()=>Tuple!(Vector3f,Quaternionf).init)(target);
							auto targetPosition=targetPositionTargetRotation[0], targetRotation=targetPositionTargetRotation[1];
							position=targetPosition+rotate(targetRotation,position);
						}
						auto frame=objects.stickyBombs[j].frame;
						auto mesh=self.stickyBomb.getFrame(frame%self.stickyBomb.numFrames);
						auto scale=objects.stickyBombs[j].scale;
						batch.add(mesh,modelSpriteTransformationScaled(position,scale*Vector3f(1.0f,1.0f,1.0f),rc));
					}
				}
				static if(mode==RenderMode.transparent) if(!rc.shadowMode&&(objects.oilProjectiles.length||objects.oils.length)){
					auto material=self.oil.material;
					auto batch=&self.meshBatch;
					scope(success) batch.flush(material,rc);
					foreach(j;0..objects.oilProjectiles.length){
						auto position=objects.oilProjectiles[j].position;
						auto frame=objects.oilProjectiles[j].frame;
						auto mesh=self.oil.getFrame(frame%self.oil.numFrames);
						//auto scale=objects.oilProjectiles[j].scale;
						//material.backend.setSpriteTransformationScaled(position,scale*Vector3f(1.0f,1.0f,1.0f),rc);
						batch.add(mesh,modelSpriteTransformation(position,rc));
					}
					foreach(j;0..objects.oils.length){
						import std.random:MinstdRand0,uniform;
						auto rng=MinstdRand0(1);
						auto creature=objects.oils[j].creature;
						auto alpha=objects.oils[j].alpha;
						auto frame=objects.oils[j].frame;
						auto hitboxScale=state.movingObjectReadById!((ref objects,i)=>tuple(objects.hitbox(i),objects.getScale(i).length),()=>Tuple!(Vector3f[2],float).init)(creature);
						auto hitbox=hitboxScale[0], scale=hitboxScale[1];
						if(isNaN(hitbox[0].x)) continue;
						enum numParticles=10;
						foreach(_;0..numParticles){
							Vector3f position;
							foreach(i,ref x;position) x=uniform(hitbox[0][i],hitbox[1][i],rng);
							auto mesh=self.oil.getFrame((frame+uniform(0,self.oil.numFrames-1,rng))%self.oil.numFrames);
							batch.add(mesh,modelSpriteTransformationScaled(position,0.5f*scale*Vector3f(1.0f,1.0f,1.0f),rc),alpha);
						}
					}
				}
				} // onlyVolcano
			}else static if(is(T==Particles!(B,kind,sideFiltered),ParticleKind kind,bool sideFiltered)){
				static if(mode==RenderMode.transparent){
					if(rc.shadowMode) return; // TODO: particle shadows?
					auto sacParticle=objects.sacParticle;
					if(!sacParticle) return; // TODO: get rid of this?
					auto material=sacParticle.material;
					// one instanced draw per mesh (animation frame), with the alpha of each particle
					scope(success) self.meshBatch.flush(material,rc);
					foreach(j;0..objects.length){
						static if(sideFiltered){
							if(objects.sideFilters[j]!=info.renderSide)
								continue;
						}
						static if(kind==ParticleKind.decaying){
							// one animation cycle and a linear fade out over the lifetime
							auto totalLifetime=max(1,objects.totalLifetimes[j]);
							auto age=max(0,totalLifetime-objects.lifetimes[j]);
							auto mesh=sacParticle.meshes[min(age*cast(int)sacParticle.meshes.length/totalLifetime,cast(int)sacParticle.meshes.length-1)];
						}else auto mesh=sacParticle.getMesh(objects.frames[j]); // TODO: do in shader?
						static if(kind==ParticleKind.relative){
							auto position=objects.rotates[j]?state.movingObjectReadById!((ref objects,i,particlePosition)=>rotate(objects.rotations[i],particlePosition)+objects.positions[i],()=>Vector3f(0.0f,0.0f,0.0f))(objects.baseIds[j],objects.positions[j])
								: objects.positions[j]+state.movingObjectReadById!((ref objects,i)=>objects.positions[i],()=>Vector3f(0.0f,0.0f,0.0f))(objects.baseIds[j]);
						}else static if(kind==ParticleKind.relativeTwirl){
							auto basePosition=state.movingObjectReadById!((ref objects,i)=>objects.positions[i],()=>Vector3f(0.0f,0.0f,0.0f))(objects.baseIds[j]);
							auto relativePosition=objects.positions[j];
							auto c=cos(objects.angles[j]), s=sin(objects.angles[j]);
							auto position=basePosition+Vector3f(c*relativePosition.x+s*relativePosition.y,c*relativePosition.y-s*relativePosition.x,relativePosition.z);
						}else{
							static assert(kind==ParticleKind.standard||kind==ParticleKind.decaying);
							auto position=objects.positions[j];
						}
						static if(kind==ParticleKind.decaying) auto alpha=max(0.0f,float(objects.lifetimes[j])/totalLifetime);
						else auto alpha=sacParticle.getAlpha(objects.lifetimes[j]);
						self.meshBatch.add(mesh,modelSpriteTransformationScaled(position,objects.scales[j]*sacParticle.getScale(objects.lifetimes[j]),rc),alpha,float.nan,Vector4f(0.0f,0.0f,0.0f,0.0f));
					}
				}
			}else static if(is(T==ParticleEmitters!B)){
				static if(mode==RenderMode.transparent){
					if(rc.shadowMode) return; // TODO: particle shadows?
					// particles are drawn on the GPU from a cache of generated emissions (particlecache.d), one draw call
					// per particle group (and one transform feedback pass for particles that bump off the ground)
					self.particleCache.update(state);
					foreach(group;0..cast(int)self.particleCache.groups.length)
						if(self.particleCache.hasInstances(group))
							self.particleCache.draw(group,particleOfGroup(state,group).material,state.frame,info.renderSide,rc);
				}
			}else static if(is(T==CommandCones!B)) with(self){
				static if(mode==RenderMode.transparent){
					if(rc.shadowMode) return;
					if(objects.cones.length<=info.renderSide) return;
					//if(iota(CommandConeColor.max+1).all!(i=>objects.cones[info.renderSide][i].empty)) return;
					if(iota(CommandConeColor.max+1).allf(closure!((i,info,objects)=>objects.cones[info.renderSide][i].empty)(info,&objects))) return;
					sacCommandCone.material.bind(rc);
					assert(sacCommandCone.material.backend is B.shadelessMaterialBackend);
					B.shadelessMaterialBackend.setInformation(Vector4f(0.0f,0.0f,0.0f,0.0f));
					scope(success) sacCommandCone.material.unbind(rc);
					enum maxLifetime=cast(int)(sacCommandCone.lifetime*updateFPS);
					foreach(i;0..CommandConeColor.max+1){
						if(objects.cones[info.renderSide][i].length==0) continue;
						auto color=sacCommandCone.colors[i];
						auto energy=0.4f*(3.0f/(color.r+color.g+color.b))^^4;
						B.shadelessMaterialBackend.setEnergy(energy);
						B.shadelessMaterialBackend.setColor(color);
						foreach(j;0..objects.cones[info.renderSide][i].length){
							auto dat=objects.cones[info.renderSide][i][j];
							auto position=dat.position;
							auto rotation=facingQuaternion(dat.lifetime);
							auto fraction=(1.0f-cast(float)dat.lifetime/maxLifetime);
							B.shadelessMaterialBackend.setAlpha(sacCommandCone.getAlpha(fraction));
							auto vertScaling=1.0f+0.25f*fraction;
							auto horzScaling=1.0f+2.0f*fraction;
							auto scaling=Vector3f(horzScaling,horzScaling,vertScaling);
							B.shadelessMaterialBackend.bindDiffuse(sacCommandCone.texture);
							B.shadelessMaterialBackend.setTransformationScaled(position, rotation, scaling, rc);
							sacCommandCone.mesh.render(rc);
							enum numShells=8;
							enum scalingFactor=0.95f;
							foreach(k;0..numShells){
								horzScaling*=scalingFactor;
								rotation=facingQuaternion((k&1?-1.0f:1.0f)*2.0f*pi!float*fraction*(k+1));
								scaling=Vector3f(horzScaling,horzScaling,vertScaling);
								if(k+1==numShells) B.shadelessMaterialBackend.bindDiffuse(self.whiteTexture);
								B.shadelessMaterialBackend.setTransformationScaled(position, rotation, scaling, rc);
								sacCommandCone.mesh.render(rc);
							}
						}
					}
				}
			}else static if(is(T==Highlights!B)){
				static if(mode==RenderMode.transparent){
					if(rc.shadowMode) return;
					// original: 0x453b70 (beam), 0x453e90 (star)
					void eachVisible(scope void delegate(ref Highlight!B) dg){
						foreach(side;0..to!int(objects.highlights.length)){
							foreach(ref highlight;objects.highlights[side].data){
								if(highlight.scale<=0.0f) continue;
								if(!highlight.triggerBeacon&&side!=info.renderSide&&(!state.alliedBeamVision||state.getStance(side,info.renderSide)!=Stance.ally)) continue;
								dg(highlight);
							}
						}
					}
					bool any=false;
					eachVisible((ref highlight){ any=true; });
					if(!any) return;
					self.beacon.beamMaterial.bind(rc);
					B.disableCulling();
					B.beaconBeamMaterialBackend.setInformation(Vector4f(0.0f,0.0f,0.0f,0.0f));
					eachVisible((ref highlight){
						auto source=beaconSource(highlight.targetPosition), rotation=beaconRotation(highlight.frame);
						auto radius=highlight.scale*beaconRadius(highlight.width/Highlight!B.relativeWidth);
						B.beaconBeamMaterialBackend.setAlpha(highlight.scale);
						B.beaconBeamMaterialBackend.setTransformation(source,rotation,rc);
						B.setBeaconBeam(beaconSourceRadius*radius,radius,beaconLength,beaconFacing(source,rotation,info.camera.position));
						self.beacon.beam.render(rc);
					});
					B.enableCulling();
					self.beacon.beamMaterial.unbind(rc);
					auto bones=&self.boneBatch;
					eachVisible((ref highlight){
						auto seed=highlight.visualSeed;
						auto model=modelTransformation(beaconSource(highlight.targetPosition),beaconStarRotation(seed,highlight.frame));
						foreach(k;0..numBeaconRays){
							Matrix4f[3] pose;
							beaconRayPose(pose,seed,k,highlight.frame,highlight.scale);
							bones.add(self.reviveRays.ray,model,pose[],Vector4f(0.0f,0.0f,0.0f,0.0f));
						}
					});
					bones.flush(self.beacon.rayMaterial,rc,false);
				}
			}else static assert(0);
		}
		with(EachByTypeFlags)
			state.eachByType!(render,movingFirst|particlesBeforeEffects|opaqueEffectsBeforeParticles)(&this,options.enableWidgets,state,&info,rc,creatureOverrides);
	}

	int selectionFrame=-1; // renderedSelection is kept until the step from this frame has applied it (see Controller.setSelection)
	CreatureGroup renderedSelection;
	CreatureGroup rectangleSelection;
	int statMeshIndex=0;
	void flushStatInstances(B.RenderContext rc){
		if(statInstances.length){
			B.drawShadelessInstances(sacHud.statusArrows,sacHud.statusArrowMeshes[statMeshIndex],statInstances.data,rc);
			statInstances.length=0;
		}
		statMeshIndex=0;
	}
	void setStatMesh(int meshIndex,B.RenderContext rc){
		if(statMeshIndex!=meshIndex) flushStatInstances(rc);
		statMeshIndex=meshIndex;
	}
	void renderCreatureStats(ObjectState!B state,ref RenderInfo!B info,B.RenderContext rc){
		// the timer can be ahead of the state while the simulation waits. More than a second ahead: give up (e.g. the command was dropped)
		bool selectionDone=state.frame>selectionFrame||selectionFrame-state.frame>updateFPS;
		if(selectionDone||info.mouse.status==Mouse!B.Status.rectangleSelect) selectionFrame=-1; // (or a new rectangle was started)
		bool selectionPending=selectionFrame!=-1;
		if(selectionPending){ // the state can have been rolled back to before a creature was created
			auto selection=renderedSelection;
			foreach(id;selection.creatureIds) if(id&&!state.isValidTarget(id,TargetType.creature)) renderedSelection.remove(id);
		}
		bool updateRectangleSelect=false;
		if(info.renderSide!=-1){
			updateRectangleSelect=!selectionPending&&info.mouse.status==Mouse!B.Status.rectangleSelect&&!info.mouse.dragging;
			if(updateRectangleSelect){
				rectangleSelection=CreatureGroup.init;
				if(info.mouse.additiveSelect) renderedSelection=state.getSelection(info.renderSide);
				else renderedSelection=CreatureGroup.init;
			}else if(!selectionPending) renderedSelection=state.getSelection(info.renderSide);
		}else renderedSelection=CreatureGroup.init;
		rc.information=Vector4f(0.0f,0.0f,0.0f,0.0f);
		// status arrows, speech bubbles, health and mana bars are instanced. Flush when the sarr frame changes:
		// they do not write depth, so batches must retain the order of the former single draws where they overlap.
		statInstances.length=0;
		statMeshIndex=0;
		scope(success) flushStatInstances(rc);
		static void renderCreatureStat(B)(ref MovingObject!B obj,Renderer!B* self,bool healthAndMana,TriggerSpeech* speech,ObjectState!B state,ref RenderInfo!B info,B.RenderContext rc){
			if(obj.creatureState.mode.among(CreatureMode.dying,CreatureMode.dead,CreatureMode.dissolving,CreatureMode.firewalk)) return;
			if(info.renderSide!=obj.side&&(!obj.creatureState.mode.isVisibleToAI||obj.creatureStats.effects.stealth)) return;
			if(state.fogOfWar3d&&info.renderSide!=obj.side&&!state.positionVisibleToSide(info.renderSide,obj.position)) return;
			auto speechStyle=speech is null?TriggerSpeechStyle.none:speech.style;
			if(state.trig.cinematics&&speechStyle==TriggerSpeechStyle.none) return; // original: cinematics hide status arrows and bars, but not speech bubbles (0x4534e5, 0x459cab, 0x459cba)
			if(speechStyle==TriggerSpeechStyle.none&&(obj.sacObject.behaviorFlags&0x80)) return; // original: familiar and Zyzyx, they only have speech bubbles (0x459c60)
			auto isBlinking=obj.notificationState.isBlinkingForSide(obj.side,info.renderSide,state);
			auto color=speechStyle!=TriggerSpeechStyle.none?Color4f(1.0f,1.0f,1.0f,1.0f):isBlinking?Color4f(1.0f,0.0f,0.0f,1.0f):state.sides.sideColor(obj.side);
			// TODO: how is this actually supposed to work?
			import animations;
			auto hitbox0=obj.sacObject.hitbox(obj.rotation,obj.scale,AnimationState.stance1,0);
			auto hitbox=obj.sacObject.hitbox(obj.rotation,obj.scale,obj.animationState,obj.frame/updateAnimFactor);
			auto scaling=1.0f;
			auto position=obj.position+Vector3f(0.5f*(hitbox[0].x+hitbox[1].x),0.5f*(hitbox[0].y+hitbox[1].y),0.5f*(hitbox[0].z+hitbox[1].z)+0.75f*(hitbox0[1].z-hitbox0[0].z)+0.5f*scaling);
			// a sprite: rectangle of the given size around the offset (statusArrowMeshes are 1x1)
			void add(Vector3f offset,Vector3f size,Color4f color,float energy,bool untextured){
				auto model=translationMatrix(position)*rc.invViewRotationMatrix*scaleMatrix(Vector3f(scaling,scaling,scaling))*translationMatrix(offset)*scaleMatrix(size);
				auto instance=B.MeshInstance(model);
				instance.setColor(Vector4f(color.r,color.g,color.b,1.0f));
				instance.energy=energy;
				instance.flags=cast(float)(cast(int)instance.flags|B.MeshInstanceFlags.energy|(untextured?B.MeshInstanceFlags.untextured:0));
				self.statInstances~=instance;
			}
			self.setStatMesh(cast(int)speechStyle,rc);
			add(Vector3f(0.0f,0.0f,0.0f),Vector3f(1.25f,1.0f,1.0f),color,5.0f,false);
			if(healthAndMana&&!speech){
				enum width=92.0f/64.0f, height=10.0f/64.0f, gap=3.0f/64.0f;
				if(obj.creatureStats.maxHealth!=0.0f){
					Vector3f offset=Vector3f(0.0f,0.5f*height+0.5f,0.0f);
					add(offset,Vector3f(width,height,1.0f),Color4f(0.5f,0.0f,0.0f),4.0f,true);
					auto barWidth=width*obj.creatureStats.health/obj.creatureStats.maxHealth;
					add(offset+Vector3f(-0.5f*(width-barWidth),0.0f,0.0f),Vector3f(barWidth,height,1.0f),Color4f(1.0f,0.0f,0.0f),8.0f,true);
				}
				if(obj.creatureStats.maxMana!=0.0f){
					Vector3f offset=Vector3f(0.0f,1.5f*height+gap+0.5f,0.0f);
					add(offset,Vector3f(width,height,1.0f),Color4f(0.0f,0.25f,0.5f),2.5f,true);
					auto barWidth=width*obj.creatureStats.mana/obj.creatureStats.maxMana;
					add(offset+Vector3f(-0.5f*(width-barWidth),0.0f,0.0f),Vector3f(barWidth,height,1.0f),Color4f(0.0f,0.5f,1.0f),5.0f,true);
				}
			}
		}
		static void renderOtherSidesAndSpeech(B)(MovingObject!B obj,Renderer!B* self,bool updateRectangleSelect,ObjectState!B state,RenderInfo!B* info,B.RenderContext rc){
			if(updateRectangleSelect){
				if(info.mouse.loc==Mouse!B.Location.minimap){
					// TODO: get rid of code duplication somehow
					auto radius=self.minimapRadius(*info);
					auto minimapFactor=info.hudScaling/info.camera.minimapZoom;
					auto camPos=info.camera.position;
					auto mapRotation=facingQuaternion(-degtorad(info.camera.turn));
					auto minimapCenter=Vector3f(camPos.x,camPos.y,0.0f)+rotate(mapRotation,Vector3f(0.0f,info.camera.distance*3.73f,0.0f));
					auto mapCenter=Vector3f(info.width-radius,info.height-radius,0);
					auto relativePosition=obj.position-minimapCenter;
					auto iconOffset=rotate(mapRotation,minimapFactor*Vector3f(relativePosition.x,-relativePosition.y,0));
					auto iconCenter=mapCenter+iconOffset;
					if(self.isOnMinimap(iconCenter.xy,*info)&&self.isInRectangleSelect(iconCenter.xy,*info)&&canSelect(info.renderSide,obj.id,state))
						self.rectangleSelection.addSorted(obj.id);
				}else{
					auto hitbox=obj.sacObject.hitbox(obj.rotation,obj.scale,obj.animationState,obj.frame/updateAnimFactor); // TODO: share computation with some other place?
					auto center=0.5f*(hitbox[0]+hitbox[1]);
					auto center2d=transform(B.getModelViewProjectionMatrix(obj.position,obj.rotation,obj.scale),center);
					if(center2d.z>1.0f) return;
					auto screenPosition=Vector2f(0.5f*(center2d.x+1.0f)*info.width,0.5f*(1.0f-center2d.y)*info.height);
					if(!state.terrainLineOfSight(info.camera.position,obj.position+rotate(obj.rotation,obj.scale*center))) return;
					if(self.isInRectangleSelect(screenPosition,*info)&&canSelect(info.renderSide,obj.id,state)) self.rectangleSelection.addSorted(obj.id);
				}
			}
			auto speech=activeTriggerSpeech(state.trig,obj.id);
			if(obj.side!=info.renderSide||speech) renderCreatureStat!B(obj,self,false,speech,state,*info,rc);
		}
		state.eachMoving!(renderOtherSidesAndSpeech!B)(&this,updateRectangleSelect,state,&info,rc);
		if(updateRectangleSelect) renderedSelection.addFront(rectangleSelection.creatureIds[]);
		foreach(id;renderedSelection.creatureIds){
			if(id) state.movingObjectById!((ref obj,self,state,info,rc){
				auto speech=activeTriggerSpeech(state.trig,obj.id);
				auto healthAndMana=!speech;
				return renderCreatureStat!B(obj,self,healthAndMana,speech,state,info,rc);
			},(){})(id,&this,state,info,rc);
		}
	}

	B.Mesh boxMesh=null;
	void renderBox(Vector3f[2] sl,bool wireframe,B.RenderContext rc){
		if(wireframe) B.enableWireframe();
		if(!boxMesh) boxMesh=makeBoxMesh!B(1.0f,1.0f,1.0f);
		hitboxMaterial.backend.setTransformationScaled(boxCenter(sl), Quaternionf.identity(), boxSize(sl), rc);
		boxMesh.render(rc);
		if(wireframe) B.disableWireframe();
	}
	bool showHitboxes=false;
	B.Material hitboxMaterial=null;
	void renderHitboxes(ObjectState!B state,ref RenderInfo!B info,B.RenderContext rc){
		static void render(T)(ref T objects,Renderer!B* self,ObjectState!B state,RenderInfo!B* info,B.RenderContext rc){
			enum isMoving=is(T==MovingObjects!(B, renderMode), RenderMode renderMode);
			enum isStatic=is(T==StaticObjects!(B, renderMode), RenderMode renderMode);
			static if(isMoving){
				auto sacObject=objects.sacObject;
				foreach(j;0..objects.length){
					auto hitbox=sacObject.hitbox(objects.rotations[j],objects.scales[j],objects.animationStates[j],objects.frames[j]/updateAnimFactor);
					hitbox[0]+=objects.positions[j];
					hitbox[1]+=objects.positions[j];
					self.renderBox(hitbox,true,rc);
					bool isFlying=objects.creatureStates[j].movement!=CreatureMovement.onGround;
					auto meleeHitbox=sacObject.meleeHitbox(isFlying,objects.rotations[j],objects.scales[j],objects.animationStates[j],objects.frames[j]/updateAnimFactor);
					meleeHitbox[0]+=objects.positions[j];
					meleeHitbox[1]+=objects.positions[j];
					self.renderBox(meleeHitbox,true,rc);
					/+auto hands=sacObject.hands(objects.animationStates[j],objects.frames[j]/updateAnimFactor);
					foreach(i;0..2){
						if(hands[i] is Vector3f.init) continue;
						hands[i]=objects.positions[j]+rotate(objects.rotations[j],hands[i]);
						Vector3f[2] nbox;
						nbox=[hands[i]-(0.2*Vector3f(1,1,1)),hands[i]+(0.2*Vector3f(1,1,1))];
						renderBox(nbox,false,rc);
					}+/
					/+foreach(i;1..sacObject.saxsi.saxs.bones.length){
						auto bhitbox=sacObject.saxsi.saxs.bones[i].hitbox;
						foreach(ref x;bhitbox){
							x=objectrs.positions[j]+rotate(objects.rotations[j],x*sacObject.animations[objects.animationStates[j]].frames[objects.frames[j]/updateAnimFactor].matrices[i]);
						}
						if(i!=23&&i!=26) continue;
						//Vector3f[8] box=[Vector3f(-1,-1,-1),Vector3f(1,-1,-1),Vector3f(1,1,-1),Vector3f(-1,1,-1),Vector3f(-1,-1,1),Vector3f(1,-1,1),Vector3f(1,1,1),Vector3f(-1,1,1)];
						foreach(curVert;0..8){
							foreach(k;0..8){
								Vector3f[2] nbox;
								nbox=[bhitbox[curVert]-(0.05*Vector3f(1,1,1)),bhitbox[curVert]+(0.05*Vector3f(1,1,1))];
								renderBox(nbox,false,rc);
							}
						}
						/+Vector3f[8] hitbox=[Vector3f(-0.0730702, -0.0556806, 0),
						 Vector3f(0.22243, -0.0556806, 0),
						 Vector3f(-0.0730702, 0.0667194, 0),
						 Vector3f(0.22243, 0.0667194, 0),
						 Vector3f(0, -0.0556806, -0.247969),
						 Vector3f(0, -0.0556806, -0.0355686),
						 Vector3f(0, 0.0667194, -0.247969),
						 Vector3f(0, 0.0667194, -0.0355686)];+/
						//renderBox(hitbox,rc);
					}+/
				}
			}else static if(isStatic){
				auto sacObject=objects.sacObject;
				foreach(j;0..objects.length){
					foreach(hitbox;sacObject.hitboxes(objects.rotations[j],objects.scales[j])){
						hitbox[0]+=objects.positions[j];
						hitbox[1]+=objects.positions[j];
						self.renderBox(hitbox,true,rc);
					}
				}
			}
		}
		if(!hitboxMaterial){
			hitboxMaterial=B.makeMaterial(B.shadelessMaterialBackend);
			hitboxMaterial.diffuse=Color4f(1.0f,1.0f,1.0f,1.0f);
		}
		hitboxMaterial.bind(rc); scope(exit) hitboxMaterial.unbind(rc);
		state.eachByType!(render,EachByTypeFlags.none)(&this,state,&info,rc);
	}

	void renderFrame(Vector2f position,Vector2f size,Color4f color,ObjectState!B state,ref RenderInfo!B info,B.RenderContext rc){
		B.colorHUDMaterialBackend2.bind(null,rc);
		scope(success) B.colorHUDMaterialBackend2.unbind(null, rc);
		auto scaling=Vector3f(size.x,size.y,1.0f);
		B.colorHUDMaterialBackend2.setTransformationScaled(Vector3f(position.x,position.y,0.0f), Quaternionf.identity(), scaling, rc);
		B.colorHUDMaterialBackend2.setColor(color);
		border.render(rc);
	}

	static Vector2f[2] fixHitbox2dSize(Vector2f[2] position){
		auto center=0.5f*(position[0]+position[1]);
		auto size=position[1]-position[0];
		foreach(k;0..2) size[k]=max(size[k],48.0f);
		return [center-0.5f*size,center+0.5f*size];
	}

	void renderFrame(Vector3f[2] hitbox2d,Color4f color,ObjectState!B state,ref RenderInfo!B info,B.RenderContext rc){
		if(hitbox2d[0].z>1.0f){ info.mouse.inHitbox=false; return; }
		Vector2f[2] position=[Vector2f(0.5f*(hitbox2d[0].x+1.0f)*info.width,0.5f*(1.0f-hitbox2d[1].y)*info.height),
		                      Vector2f(0.5f*(hitbox2d[1].x+1.0f)*info.width,0.5f*(1.0f-hitbox2d[0].y)*info.height)];
		position=fixHitbox2dSize(position);
		auto size=position[1]-position[0];
		renderFrame(position[0],size,color,state,info,rc);
		info.mouse.inHitbox=info.mouse.loc==Mouse!B.Location.scene&&position[0].x<=info.mouse.x&&info.mouse.x<=position[1].x&&
			position[0].y<=info.mouse.y&&info.mouse.y<=position[1].y;
	}

	void renderTargetFrame(ObjectState!B state,ref RenderInfo!B info,B.RenderContext rc){
		if(!info.mouse.showFrame) return;
		if(info.mouse.target.id&&!state.isValidTarget(info.mouse.target.id,info.mouse.target.type)) info.mouse.target=Target.init;
		if(info.mouse.target.type.among(TargetType.creature,TargetType.building)){
			state.objectReadById!((ref objects,i,self,state,info,rc){
				auto hitbox2d=objects.hitbox2d(i,B.getModelViewProjectionMatrix(objects.positions[i],objects.rotations[i],objects.scales[i]));
				auto objSide=objects.side(i,state);
				auto color=state.sides.sideColor(objSide);
				self.renderFrame(hitbox2d,color,state,*info,rc);
			})(info.mouse.target.id,&this,state,&info,rc);
		}else if(info.mouse.target.type==TargetType.soul){
			static void renderHitbox(B)(Soul!B soul,Renderer!B* self,ObjectState!B state,RenderInfo!B* info,B.RenderContext rc){
				auto hitbox2d=soul.hitbox2d(B.getSpriteModelViewProjectionMatrix(soul.position+soul.scaling*Vector3f(0.0f,0.0f,1.25f*sacSoul.soulHeight)));
				auto color=soulFrameColor[soul.color(info.renderSide,state)];
				self.renderFrame(hitbox2d,color,state,*info,rc);
			}
			state.soulById!(renderHitbox!B,(){})(info.mouse.target.id,&this,state,&info,rc);
		}
	}
	bool isInRectangleSelect(Vector2f position,ref RenderInfo!B info){
		if(info.mouse.status!=Mouse!B.Status.rectangleSelect||info.mouse.dragging) return false;
		auto x1=min(info.mouse.leftButtonX,info.mouse.x), x2=max(info.mouse.leftButtonX,info.mouse.x);
		auto y1=min(info.mouse.leftButtonY,info.mouse.y), y2=max(info.mouse.leftButtonY,info.mouse.y);
		return x1<=position.x&&position.x<=x2 && y1<=position.y&&position.y<=y2;
	}
	void renderRectangleSelectFrame(ref RenderInfo!B info,B.RenderContext rc){
		if(info.mouse.status!=Mouse!B.Status.rectangleSelect||info.mouse.dragging) return;
		auto x1=min(info.mouse.leftButtonX,info.mouse.x), x2=max(info.mouse.leftButtonX,info.mouse.x);
		auto y1=min(info.mouse.leftButtonY,info.mouse.y), y2=max(info.mouse.leftButtonY,info.mouse.y);
		auto color=Color4f(1.0f,1.0f,1.0f);
		if(info.mouse.loc==Mouse!B.Location.minimap){
			auto radius=minimapRadius(info);
			x1=max(x1,info.width-2.0f*radius);
			y1=max(y1,info.height-2.0f*radius);
			color=Color4f(1.0f,0.0f,0.0f);
		}
		auto rectWidth=x2-x1,rectHeight=y2-y1;
		B.colorHUDMaterialBackend.bind(null,rc);
		scope(success) B.colorHUDMaterialBackend.unbind(null,rc);
		B.colorHUDMaterialBackend.bindDiffuse(whiteTexture);
		B.colorHUDMaterialBackend.setColor(color);
		auto thickness=0.5f*info.hudScaling;
		auto scaling1=Vector3f(rectWidth+thickness,thickness,0.0f);
		auto position1=Vector3f(x1,y1,0.0f);
		auto position2=Vector3f(x1,y2,0.0f);
		B.colorHUDMaterialBackend.setTransformationScaled(position1, Quaternionf.identity(), scaling1, rc);
		quad.render(rc);
		B.colorHUDMaterialBackend.setTransformationScaled(position2, Quaternionf.identity(), scaling1, rc);
		quad.render(rc);
		auto scaling2=Vector3f(thickness,rectHeight+thickness,0.0f);
		auto position3=Vector3f(x1,y1,0.0f);
		auto position4=Vector3f(x2,y1,0.0f);
		B.colorHUDMaterialBackend.setTransformationScaled(position3, Quaternionf.identity(), scaling2, rc);
		quad.render(rc);
		B.colorHUDMaterialBackend.setTransformationScaled(position4, Quaternionf.identity(), scaling2, rc);
		quad.render(rc);
	}
	char[4] xmenuTargetId="\0\0\0\0";
	void updateXmenuTarget(char[4] targetId,Vector2f position,Vector2f scaling,ref RenderInfo!B info){
		if(!info.mouse.xmenuVisible) return;
		auto topLeft=position;
		auto bottomRight=position+scaling;
		if(floor(topLeft.x)<=info.mouse.x&&info.mouse.x<=ceil(bottomRight.x)
		   && floor(topLeft.y)<=info.mouse.y&&info.mouse.y<=ceil(bottomRight.y)){
			xmenuTargetId=targetId;
		}
	}
	void renderXmenu(ref RenderInfo!B info,B.RenderContext rc){
		auto hudScaling=info.hudScaling;
		float scale=32*hudScaling;
		float sparkleScale=40*hudScaling;
		xmenuTargetId="\0\0\0\0";
		if(info.mouse.xmenuMiddleTargetId=="\0\0\0\0")
			return;
		B.hudMaterialBackend.bind(null,rc);
		scope(exit) B.hudMaterialBackend.unbind(null, rc);
		void renderIcon(char[4] tag,Vector2f offset){
			if(tag=="\0\0\0\0") return;
			auto target=Target(TargetType.spell,0,Vector3f.init,TargetLocation.spellbook);
			auto position=Vector3f(info.mouse.xmenuOffsetX-0.5f*scale+offset.x,info.mouse.xmenuOffsetY-0.5f*scale+offset.y,0.0f);
			updateXmenuTarget(tag,position.xy,Vector2f(scale,scale),info);
			B.hudMaterialBackend.setTransformationScaled(position,Quaternionf.identity(),Vector3f(scale,scale,0.0f),rc);
			B.hudMaterialBackend.bindDiffuse(sacXmenu.get(tag).icon);
			B.hudMaterialBackend.setAlpha(1.0f);
			B.enableTransparency();
			quad.render(rc);
			B.hudMaterialBackend.bindDiffuse(sacXmenu.sparkleTexture);
			auto sparklePosition=Vector3f(info.mouse.xmenuOffsetX-0.5f*sparkleScale+offset.x,info.mouse.xmenuOffsetY-0.5f*sparkleScale+offset.y,0.0f);
			B.enableAdditive();
			B.hudMaterialBackend.setTransformationScaled(sparklePosition,Quaternionf.identity(),Vector3f(sparkleScale,sparkleScale,0.0f),rc);
			sacXmenu.sparkleMeshes[info.mouse.frame%$].render(rc);
		}
		import xmnu;
		char[4] transformTag(char[4] tag){
			if(tag==XmnuTag.center) return info.mouse.xmenuCenterTargetId;
			return tag;
		}
		renderIcon(info.mouse.xmenuMiddleTargetId,Vector2f(0.0f,0.0f));
		auto xmnux=sacXmenu.get(info.mouse.xmenuMiddleTargetId);
		auto up=xmnux.next[Xmnl.Dir.up];
		if(up!=-1) renderIcon(transformTag(sacXmenu.entries[up].xmnu.tag),Vector2f(0.0f,-scale));
		auto down=xmnux.next[Xmnl.Dir.down];
		if(down!=-1) renderIcon(transformTag(sacXmenu.entries[down].xmnu.tag),Vector2f(0.0f,scale));
		auto left=xmnux.next[Xmnl.Dir.left];
		if(left!=-1) renderIcon(transformTag(sacXmenu.entries[left].xmnu.tag),Vector2f(-scale,0.0f));
		auto right=xmnux.next[Xmnl.Dir.right];
		if(right!=-1) renderIcon(transformTag(sacXmenu.entries[right].xmnu.tag),Vector2f(scale,0.0f));
	}
	// the X-menu and the cursor are drawn pixel-perfectly (renderHudPart) at the mouse position, so they still move smoothly
	enum xmenuPartSize=104, cursorPartWidth=32, cursorPartHeight=36; // (icons of 32 and sparkles of 40 around the center; cursor icon 4 lower)
	void renderCursor(int size,ObjectState!B state,ref RenderInfo!B info,B.RenderContext rc){
		if(info.mouse.xmenuVisible){
			auto position=Vector2f(info.mouse.xmenuOffsetX,info.mouse.xmenuOffsetY)-0.5f*info.hudScaling*Vector2f(xmenuPartSize,xmenuPartSize);
			renderHudPart(position,xmenuPartSize,xmenuPartSize,info,rc,(ref RenderInfo!B info,B.RenderContext rc){ renderXmenu(info,rc); });
		}
		if(state&&info.mouse.target.location.among(TargetLocation.minimap,TargetLocation.scene)&&
		   info.mouse.target.id&&!state.isValidTarget(info.mouse.target.id,info.mouse.target.type))
			info.mouse.target=Target.init;
		auto cursorScale=size==-1?info.hudScaling:size/32.0f;
		auto cursorPosition=Vector2f(info.mouse.x-0.5f*cursorScale*cursorPartWidth,info.mouse.y);
		if(info.mouse.status==Mouse!B.Status.rectangleSelect&&!info.mouse.dragging) cursorPosition.y-=1.0f;
		renderHudPart(cursorPosition,cursorPartWidth,cursorPartHeight,info,rc,(ref RenderInfo!B info,B.RenderContext rc){
			renderCursorIcons(hudPart.active?-1:size,info,rc);
		},cursorScale);
		if(info.mouseSparkles.length){
			float scale=size==-1?32*info.hudScaling:size;
			auto mat=sacCursor.sparkleMaterial;
			mat.bind(rc);
			scope(exit) mat.unbind(rc);
			foreach(ref sparkle;info.mouseSparkles.data){
				auto spposition=Vector3f(sparkle.x,sparkle.y,0);
				auto spscaling=Vector3f(scale,-scale,1.0f);
				mat.backend.setTransformationScaled(spposition, Quaternionf.identity(), spscaling, rc);
				auto mesh=sacCursor.getSparkleMesh(sparkle.frame);
				mesh.render(rc);
			}
		}
	}
	// the position on the minimap (in the coordinates of the screen) and the position in the world
	private void minimapTransformation(ref RenderInfo!B info,out Vector3f mapCenter,out Vector3f minimapCenter,out Quaternionf mapRotation,out float minimapFactor){
		auto radius=minimapRadius(info);
		mapCenter=Vector3f(info.width-radius,info.height-radius,0.0f);
		mapRotation=facingQuaternion(-degtorad(info.camera.turn));
		minimapCenter=Vector3f(info.camera.position.x,info.camera.position.y,0.0f)+rotate(mapRotation,Vector3f(0.0f,info.camera.distance*3.73f,0.0f));
		minimapFactor=info.hudScaling/info.camera.minimapZoom;
	}
	Vector3f minimapToWorld(Vector2f position,ref RenderInfo!B info){
		Vector3f mapCenter,minimapCenter;
		Quaternionf mapRotation;
		float minimapFactor;
		minimapTransformation(info,mapCenter,minimapCenter,mapRotation,minimapFactor);
		auto offset=Vector3f(position.x,position.y,0.0f)-mapCenter;
		return minimapCenter+rotate(mapRotation,Vector3f(offset.x,-offset.y,0.0f)/minimapFactor);
	}
	Vector2f worldToMinimap(Vector3f position,ref RenderInfo!B info){
		Vector3f mapCenter,minimapCenter;
		Quaternionf mapRotation;
		float minimapFactor;
		minimapTransformation(info,mapCenter,minimapCenter,mapRotation,minimapFactor);
		auto relative=position-minimapCenter;
		return (mapCenter+rotate(mapRotation,minimapFactor*Vector3f(relative.x,-relative.y,0.0f))).xy;
	}
	// the cursor of the player whom an observer watches, in the color of the player
	void renderPlayerCursor(int size,ObjectState!B state,ref RenderInfo!B info,B.RenderContext rc){
		if(!info.playerCursor.visible) return;
		Vector2f position;
		final switch(info.playerCursor.location) with(PlayerCursor!B.Location){
			case scene:
				auto projected=transform(B.getModelViewProjectionMatrix(info.playerCursor.position,Quaternionf.identity()),Vector3f(0.0f,0.0f,0.0f));
				if(!(projected.z<=1.0f)) return; // (behind the camera)
				position=Vector2f(0.5f*(projected.x+1.0f)*info.width,0.5f*(1.0f-projected.y)*info.height);
				break;
			case minimap:
				if(!info.minimapVisible||(state.trig.hiddenInterfaceElements&TriggerInterfaceBit.minimap)) return;
				position=worldToMinimap(info.playerCursor.position,info);
				auto radius=minimapRadius(info);
				if((position-Vector2f(info.width-radius,info.height-radius)).lengthsqr>radius*radius) return;
				break;
			case screen:
				if(!info.hudVisible) return;
				position=info.playerCursor.position.xy;
				break;
		}
		if(!(0.0f<=position.x&&position.x<=info.width&&0.0f<=position.y&&position.y<=info.height)) return;
		auto tint=Color4f(1.0f,1.0f,1.0f,1.0f);
		if(0<=info.playerCursor.side&&info.playerCursor.side<32){
			auto color=state.sides.sideColor(info.playerCursor.side);
			foreach(i;0..3) tint[i]=0.35f+0.65f*color[i];
		}
		auto mouse=info.mouse; // (the cursor is drawn as if it were the mouse of the observer)
		scope(exit) info.mouse=mouse;
		info.mouse.x=position.x;
		info.mouse.y=position.y;
		info.mouse.dragging=false;
		info.mouse.status=info.playerCursor.showIcon?Mouse!B.Status.icon:Mouse!B.Status.standard;
		info.mouse.icon=info.playerCursor.icon;
		info.mouse.spell=info.playerCursor.spell;
		info.mouse.targetValid=info.playerCursor.targetValid;
		info.mouse.cursor=info.playerCursor.cursor;
		auto cursorScale=size==-1?info.hudScaling:size/32.0f;
		renderHudPart(position-Vector2f(0.5f*cursorScale*cursorPartWidth,0.0f),cursorPartWidth,cursorPartHeight,info,rc,(ref RenderInfo!B info,B.RenderContext rc){
			renderCursorIcons(hudPart.active?-1:size,info,rc,&tint);
		},cursorScale);
	}
	// the cursor and the icon below it (in the coordinates of its HUD part: the mouse at the top center)
	// tint: color of the cursor (null: as it is)
	void renderCursorIcons(int size,ref RenderInfo!B info,B.RenderContext rc,const(Color4f)* tint=null){
		float scale=size==-1?32*info.hudScaling:size;
		auto position=Vector3f(info.mouse.x-0.5f*scale,info.mouse.y,0);
		if(!hudPart.active&&info.mouse.status==Mouse!B.Status.rectangleSelect&&!info.mouse.dragging) position.y-=1.0f;
		auto scaling=Vector3f(scale,scale,1.0f);
		if(info.mouse.status==Mouse!B.Status.icon&&!info.mouse.dragging){
			auto iconPosition=position+Vector3f(0.0f,4.0f/32.0f*scale,0.0f);
			if(!info.mouse.icon.among(MouseIcon.spell,MouseIcon.ability)){
				auto material=sacCursor.iconMaterials[info.mouse.icon];
				material.bind(rc);
				material.backend.setTransformationScaled(iconPosition, Quaternionf.identity(), scaling, rc);
				quad.render(rc);
				material.unbind(rc);
			}else{
				B.hudMaterialBackend.bind(null,rc);
				B.hudMaterialBackend.bindDiffuse(sacHud.pages);
				B.hudMaterialBackend.setTransformationScaled(iconPosition, Quaternionf.identity(), scaling, rc);
				/+B.SubQuad[3] pages=[creaturePage,spellPage,structurePage];
				auto page=pages[info.mouse.spell.type];
				page.render(rc);+/
				B.hudMaterialBackend.bindDiffuse(info.mouse.spell.icon);
				quad.render(rc);
				B.hudMaterialBackend.unbind(null,rc);
			}
			if(!info.mouse.targetValid){
				auto material=sacCursor.invalidTargetIconMaterial;
				material.bind(rc);
				material.backend.setTransformationScaled(iconPosition, Quaternionf.identity(), scaling, rc);
				quad.render(rc);
				material.unbind(rc);
			}
		}
		if(tint){
			B.colorHUDMaterialBackend.bind(null,rc);
			B.colorHUDMaterialBackend.bindDiffuse(sacCursor.textures[info.mouse.cursor]);
			B.colorHUDMaterialBackend.setColor(*tint);
			B.colorHUDMaterialBackend.setTransformationScaled(position, Quaternionf.identity(), scaling, rc);
			quad.render(rc);
			B.colorHUDMaterialBackend.unbind(null,rc);
			return;
		}
		auto material=sacCursor.materials[info.mouse.cursor];
		material.bind(rc);
		material.backend.setTransformationScaled(position, Quaternionf.identity(), scaling, rc);
		quad.render(rc);
		material.unbind(rc);
	}

	SacCursor!B sacCursor;
	SacXmenu!B sacXmenu;
	B.Quad quad;
	B.Texture whiteTexture;
	Array!(B.MeshInstance) soulInstances; // (scratch space, renderSouls)
	Array!(B.MeshInstance) statInstances; // (scratch space, renderCreatureStats)
	Array!(B.QuadInstance) minimapInstances; // (scratch space, renderMinimap)
	B.Texture triggerContinueIcon;
	B.CreatureFrame border;
	SacHud!B sacHud;
	B.SubQuad selectionRoster, minimapFrame, minimapCompass;
	B.Texture healthColorTexture,manaColorTexture;
	B.StatsFrame statsFrame;
	B.SubQuad creatureTab,spellTab,structureTab,tabSelector;
	B.SubQuad creaturePage,spellPage,structurePage;
	B.Cooldown cooldown;
	B.SubQuad spellbookFrame1,spellbookFrame2;
	B.Material hudSoulMaterial;
	B.Material minimapMaterial;
	B.Texture minimapFogTexture;
	B.MinimapMesh minimapFogQuad;
	B.SubQuad minimapQuad;
	B.SubQuad minimapAltarRing,minimapManalith,minimapWizard,minimapManafount,minimapShrine;
	B.SubQuad minimapCreatureArrow,minimapStructureArrow;
	B.SubQuad[7] minimapHighlight;
	B.Font[FontType.max+1] fonts; // (high-resolution versions of the fonts that are used, see setFreetypeFonts)
	B.Font[FontType.max+1] freetypeFonts; // (loaded when they are first used)
	bool freetypeFontsLoaded=false;
	static struct HudOpt{ bool freetypeFonts; }
	void initializeHUD(HudOpt options){
		import txtr;
		sacCursor=new SacCursor!B();
		sacXmenu=new SacXmenu!B();
		quad=B.makeQuad();
		whiteTexture=B.makeInterfaceTexture(makeOnePixelImage(Color4f(1.0f,1.0f,1.0f)));
		triggerContinueIcon=B.makeInterfaceTexture(loadTXTR("extracted/main/MAIN.WAD!/icon.FLDR/Mnxt.ICON"));
		border=B.makeCreatureFrame();
		sacHud=new SacHud!B();
		createHudQuads();
		healthColorTexture=B.makeInterfaceTexture(makeOnePixelImage(healthColor));
		manaColorTexture=B.makeInterfaceTexture(makeOnePixelImage(manaColor));
		minimapFrame=B.makeSubQuad(0.5f,0.5f,1.5f,1.5f);
		minimapCompass=B.makeSubQuad(101.0f/128.0f,24.0f/128.0f,122.0f/128.0f,3.0f/128.0f);
		statsFrame=B.makeStatsFrame();
		creaturePage=B.makeSubQuad(0.0f,0.0f,0.5f,0.5f);
		spellPage=B.makeSubQuad(0.5f,0.0f,1.0f,0.5f);
		structurePage=B.makeSubQuad(0.0f,0.5f,0.5f,1.0f);
		cooldown=B.makeCooldown();
		spellbookFrame1=B.makeSubQuad(0.5f,40.0f/128.0f,0.625f,48.0f/128.0f);
		assert(!!sacSoul.texture);
		hudSoulMaterial=B.makeMaterial(B.hudMaterialBackend2);
		hudSoulMaterial.blending=B.Blending.Transparent;
		hudSoulMaterial.diffuse=sacSoul.texture;
		// minimap
		minimapMaterial=B.makeMaterial(B.minimapMaterialBackend);
		minimapMaterial.diffuse=Color4f(1.0f,1.0f,1.0f,1.0f);
		minimapMaterial.blending=B.Blending.Transparent;
		import dlib.image.unmanaged: UnmanagedImageRGBA8;
		import dlib.core.memory: New;
		auto img=New!UnmanagedImageRGBA8(visionGridSize,visionGridSize);
		img.data[]=0;
		minimapFogTexture=B.makeInterfaceTexture(img);
		minimapFogTexture.useMipmapFiltering=false;
		minimapFogQuad=B.makeMinimapMesh(4,2);
		minimapFogQuad.vertices[0]=Vector2f(0.0f,0.0f);
		minimapFogQuad.vertices[1]=Vector2f(2560.0f,0.0f);
		minimapFogQuad.vertices[2]=Vector2f(0.0f,2560.0f);
		minimapFogQuad.vertices[3]=Vector2f(2560.0f,2560.0f);
		minimapFogQuad.texcoords[0]=Vector2f(0.0f,0.0f);
		minimapFogQuad.texcoords[1]=Vector2f(1.0f,0.0f);
		minimapFogQuad.texcoords[2]=Vector2f(0.0f,1.0f);
		minimapFogQuad.texcoords[3]=Vector2f(1.0f,1.0f);
		minimapFogQuad.indices[0]=[0,1,2];
		minimapFogQuad.indices[1]=[1,3,2];
		B.finalizeMinimapMesh(minimapFogQuad);
		minimapQuad=B.makeSubQuad(16.5f/64.0f,4.5f/65.0f,16.5f/64.0f,4.5f/64.0f);
		minimapAltarRing=B.makeSubQuad(1.0f/64.0f,1.0/65.0f,11.0f/64.0f,11.0f/64.0f);
		minimapManalith=B.makeSubQuad(12.0f/64.0f,0.0/65.0f,24.0f/64.0f,12.0f/64.0f);
		minimapWizard=B.makeSubQuad(25.5f/64.0f,1.0/65.0f,35.5f/64.0f,12.0f/64.0f);
		minimapManafount=B.makeSubQuad(36.5f/64.0f,1.0/65.0f,47.0f/64.0f,11.0f/64.0f);
		minimapShrine=B.makeSubQuad(48.0f/64.0f,0.0/65.0f,60.0f/64.0f,12.0f/64.0f);
		minimapCreatureArrow=B.makeSubQuad(0.0f/64.0f,13.0/65.0f,11.0f/64.0f,24.0f/64.0f);
		minimapStructureArrow=B.makeSubQuad(12.0f/64.0f,13.0/65.0f,23.0f/64.0f,24.0f/64.0f);
		minimapHighlight=[
			B.makeSubQuad(24.0f/64.0f,13.0/65.0f,35.0f/64.0f,23.5f/64.0f),
			B.makeSubQuad(36.0f/64.0f,13.0/65.0f,47.0f/64.0f,23.5f/64.0f),
			B.makeSubQuad(48.0f/64.0f,13.0/65.0f,59.0f/64.0f,23.5f/64.0f),

			B.makeSubQuad(0.0f/64.0f,24.0/64.0f,11.0f/64.0f,36.0f/64.0f),
			B.makeSubQuad(12.0f/64.0f,24.0/64.0f,23.0f/64.0f,36.0f/64.0f),
			B.makeSubQuad(24.0f/64.0f,24.0/64.0f,35.0f/64.0f,36.0f/64.0f),
			B.makeSubQuad(36.0f/64.0f,24.0/64.0f,47.0f/64.0f,36.0f/64.0f),
		];
		setFreetypeFonts(options.freetypeFonts);
	}
	// parts of the HUD textures that depend on pixelPerfectForms: drawn pixel-perfectly (see renderHudPart) whole texels,
	// otherwise without the insets against the neighboring texels that linear filtering at the screen's scale shows
	void createHudQuads(){
		auto pixelPerfect=pixelPerfectForms;
		selectionRoster=pixelPerfect?B.makeSubQuad(-64.0f/128.0f,0.0f,64.0f/128.0f,2.0f):B.makeSubQuad(-63.5f/128.0f,0.0f,63.5f/128.0f,2.0f);
		auto tabInset=pixelPerfect?0.0f:1.0f/128.0f; // (48×48 texels each)
		creatureTab=B.makeSubQuad(tabInset,0.0f,48.0f/128-tabInset,48.0f/128.0f);
		spellTab=B.makeSubQuad(48.0f/128.0f+tabInset,0.0f,96.0f/128.0f-tabInset,48.0f/128.0f);
		structureTab=B.makeSubQuad(tabInset,48.0f/128.0f,48.0f/128-tabInset,96.0f/128.0f);
		tabSelector=B.makeSubQuad(48.0f/128.0f+tabInset,48.0f/128.0f,96.0f/128-tabInset,96.0f/128.0f);
		spellbookFrame2=pixelPerfect?B.makeSubQuad(80.0f/128.0f,32.0f/128.0f,1.0f,48.0f/128.0f):B.makeSubQuad(80.5f/128.0f,32.5f/128.0f,1.0f,48.0f/128.0f);
	}
	enum fontScaleFactor=64;

	void bindFont(SacFont!B font,B.RenderContext rc){
		auto type=font.type;
		if(!fonts[type]){
			B.colorHUDMaterialBackend.bind(null,rc);
			B.colorHUDMaterialBackend.bindDiffuse(font.texture);
		}else fonts[type].bind(rc);
	}
	void unbindFont(SacFont!B font,B.RenderContext rc){
		auto type=font.type;
		if(fonts[type]) fonts[type].unbind(rc);
		else B.colorHUDMaterialBackend.unbind(null,rc);
	}
	void setFontColor(SacFont!B font,Color4f color){
		auto type=font.type;
		fontColors[type]=color; // (for text drawn later, see deferHudText)
		if(fonts[type]) fonts[type].setColor(color);
		else B.colorHUDMaterialBackend.setColor(color);
	}
	Color4f[FontType.max+1] fontColors;
	static Vector2f getFreetypeOffset(SacFont!B font){
		auto type=font.type;
		final switch(type)with(FontType){
			case FontType.fndb: return Vector2f(0.0f,0.0f); // TODO

			case FontType.fn08: return Vector2f(0.0f,2.0f);
			case FontType.fnwt: return Vector2f(0.0f,2.0f);

			case FontType.fn10: return Vector2f(0.5f,1.75f);
			case FontType.fn12: return Vector2f(0.5f,1.0f);
			case FontType.ft12: return Vector2f(0.5f,0.5f); // TODO: ok?
		}
	}
	void drawText(SacFont!B font,const(char)[] text,float left,float top,FormatSettings settings,ref RenderInfo!B info,B.RenderContext rc){
		auto type=font.type;
		if(hudPart.active&&fonts[type]){ deferHudText(font,text,left,top,settings); return; } // (at screen resolution)
		void drawLetter1(dchar c,B.SubQuad mesh,float x,float y,float width,float height){
			B.colorHUDMaterialBackend.setTransformationScaled(Vector3f(x,y,0.0f),Quaternionf.identity(),Vector3f(width,height,0.0f),rc);
			mesh.render(rc);
		}
		if(!fonts[type]){
			if(hudPart.active) left=floor(left), top=floor(top); // (whole pixels of the HUD texture)
			font.write!drawLetter1(text,left,top,settings);
		}else{
			/+unbindFont(font,rc);
			B.colorHUDMaterialBackend.bind(null,rc);
			B.colorHUDMaterialBackend.bindDiffuse(font.texture);
			B.colorHUDMaterialBackend.setColor(Color4f(0.0f,1.0f,0.0f,1.0f));
			font.write!drawLetter1(text,left,top,settings);
			B.colorHUDMaterialBackend.setColor(Color4f(1.0f,1.0f,0.0f,1.0f));
			B.colorHUDMaterialBackend.unbind(null,rc);
			bindFont(font,rc);
			setFontColor(font,Color4f(1.0f,1.0f,1.0f,1.0f));+/
			auto scale=1.5f*settings.scale;
			auto ftOffset=scale*getFreetypeOffset(font);
			if(type.among(FontType.fn08,FontType.fnwt)){
				void drawLetter2(dchar c,B.SubQuad mesh,float x,float y,float width,float height){
					float xscale=0.55f;
					switch(c){
						case 'f': x+=1.0f*scale; break;
						case 'j': x+=1.0f*scale; break;
						case 't': x+=0.5f*scale; break;
						case 'v': x+=1.0f*scale; break;
						case 'x': x+=1.0f*scale; break;
						case 'y','ÿ','ý','ỳ': x+=1.0f*scale; break;
						case 'A','Ä','Á','À','Ą': xscale=0.75f; break;
						case 'H': x+=0.25f*scale; break;
						case 'J': x+=1.0f*scale; break;
						case 'M': x+=0.5f*scale; break;
						case 'O','Ö','Ó','Ò': x+=0.5f*scale; break;
						case 'T': x+=1.5f*scale; break;
						case 'V': x+=1.0f*scale; break;
						case 'X': x+=1.0f*scale; break;
						case '/': x+=1.0f*scale; break;
						case '@': x+=1.5f*scale; break;
						default: break;
					}
					fonts[type].setTransformationScaled(Vector3f(x,y,0.0f),scale/fontScaleFactor*Vector3f(xscale,0.55f,1.0f),rc);
					import std.ascii:isASCII,isPrintable;
					if(!c.isASCII||c.isPrintable)
						fonts[type].renderGlyph(c,0);
				}
				// fn08 is fnwt with a vertical color gradient in each line (from the rows of the bitmap font)
				bool gradient=type==FontType.fn08&&font.rowColors.length;
				if(gradient) fonts[type].setGradient(font.rowColors,top,settings.scale,font.lineHeight);
				font.write!drawLetter2(text,left+ftOffset.x,top+ftOffset.y,settings);
				if(gradient) fonts[type].disableGradient();
			}else{
				void drawLetter3(dchar c,B.SubQuad mesh,float x,float y,float width,float height){
					switch(c){
						case '\'': x-=0.75f*scale; break;
						default: break;
					}
					//fonts[type].setTransformationScaled(Vector3f(x,y,0.0f),0.63f*scale/fontScaleFactor*Vector3f(1.0f,1.0f,1.0f),rc);
					fonts[type].setTransformationScaled(Vector3f(x,y,0.0f),Vector3f(width-scale,0.6f*scale/fontScaleFactor,0.0f),rc);
					import std.ascii:isASCII,isPrintable;
					if(!c.isASCII||c.isPrintable)
						//fonts[type].renderGlyph(c,0);
						fonts[type].renderGlyphUnit(c);
				}
				font.write!drawLetter3(text,left+ftOffset.x,top+ftOffset.y,settings);
			}
		}
	}

	// HUD drawn pixel-perfectly (with the forms, pixelPerfectForms): a part of the HUD is drawn at its native size (480 lines,
	// hudScaling 1) into the form texture, which is then drawn scaled to the screen with the form filter (--form-filter), as the
	// forms (renderForm). Text of fonts with a high-resolution version is drawn afterwards at screen resolution (deferHudText).
	// draw gets the coordinates of the part: info.width and info.height are its native size, the mouse is relative to it
	static struct HudPart{
		bool active=false;
		Vector2f position; // of the part on the screen
		float scale; // screen pixels per native pixel
	}
	HudPart hudPart;
	static struct DeferredHudText{
		SacFont!B font;
		size_t start,end; // in deferredHudTextData
		Vector2f position;
		FormatSettings settings;
		Color4f color;
	}
	Array!DeferredHudText deferredHudTexts;
	Array!char deferredHudTextData;
	void deferHudText(SacFont!B font,const(char)[] text,float left,float top,FormatSettings settings){
		auto start=deferredHudTextData.length;
		foreach(c;text) deferredHudTextData~=c;
		settings.scale*=hudPart.scale;
		settings.maxWidth*=hudPart.scale;
		auto position=hudPart.position+hudPart.scale*Vector2f(left,top);
		deferredHudTexts~=DeferredHudText(font,start,deferredHudTextData.length,position,settings,fontColors[font.type]);
	}
	static struct SavedHudCoordinates{
		int cameraWidth,cameraHeight;
		float hudScaling,mouseX,mouseY,xmenuOffsetX,xmenuOffsetY;
		int windowWidth,windowHeight;
		float screenScaling;
	}
	void renderHudPart(Vector2f position,int width,int height,ref RenderInfo!B info,B.RenderContext rc,scope void delegate(ref RenderInfo!B,B.RenderContext) draw,float scale=float.nan){
		import std.math: isNaN;
		if(!pixelPerfectForms||hudPart.active||width<=0||height<=0){ draw(info,rc); return; }
		if(isNaN(scale)) scale=info.hudScaling;
		auto saved=SavedHudCoordinates(info.camera.width,info.camera.height,info.hudScaling,info.mouse.x,info.mouse.y,info.mouse.xmenuOffsetX,
		                               info.mouse.xmenuOffsetY,info.windowWidth,info.windowHeight,info.screenScaling);
		info.camera.width=width;
		info.camera.height=height;
		info.hudScaling=1.0f;
		info.mouse.x=(info.mouse.x-position.x)/scale;
		info.mouse.y=(info.mouse.y-position.y)/scale;
		info.mouse.xmenuOffsetX=(info.mouse.xmenuOffsetX-position.x)/scale;
		info.mouse.xmenuOffsetY=(info.mouse.xmenuOffsetY-position.y)/scale;
		info.windowWidth=width; // (scissor rectangles in the texture)
		info.windowHeight=height;
		info.screenScaling=1.0f;
		hudPart=HudPart(true,position,scale);
		deferredHudTexts.length=0;
		deferredHudTextData.length=0;
		auto partRc=B.beginHudTexture(width,height,rc);
		draw(info,partRc);
		B.endHudTexture();
		hudPart=HudPart.init;
		with(saved){
			info.camera.width=cameraWidth;
			info.camera.height=cameraHeight;
			info.hudScaling=hudScaling;
			info.mouse.x=mouseX;
			info.mouse.y=mouseY;
			info.mouse.xmenuOffsetX=xmenuOffsetX;
			info.mouse.xmenuOffsetY=xmenuOffsetY;
			info.windowWidth=windowWidth;
			info.windowHeight=windowHeight;
			info.screenScaling=screenScaling;
		}
		B.drawFormTexture(position,scale*Vector2f(width,height),rc);
		foreach(ref text;deferredHudTexts.data){
			bindFont(text.font,rc);
			setFontColor(text.font,text.color);
			drawText(text.font,deferredHudTextData.data[text.start..text.end],text.position.x,text.position.y,text.settings,info,rc);
			unbindFont(text.font,rc);
		}
	}

	auto spellbookTarget=Target.init;
	SacSpell!B spellbookTargetSpell=null;
	auto selectionRosterTarget=Target.init;
	SacSpell!B selectionRosterTargetAbility=null;
	auto minimapTarget=Target.init;
	auto formTarget=Target.init;

	bool isOnSelectionRoster(Vector2f center,ref RenderInfo!B info,uint hiddenInterfaceElements=0){
		if(!info.hudVisible||(hiddenInterfaceElements&TriggerInterfaceBit.selectionList)) return false;
		auto scaling=info.hudScaling*Vector3f(138.0f,256.0f-64.0f,1.0f);
		auto position=Vector3f(-34.0f*info.hudScaling,0.5*(info.height-scaling.y),0);
		auto topLeft=position;
		auto bottomRight=position+scaling;
		return floor(topLeft.x)<=center.x&&center.x<=cast(int)ceil(bottomRight.x)
			&& floor(topLeft.y)<=center.y&&center.y<=cast(int)ceil(bottomRight.y);
	}
	void updateSelectionRosterTarget(Target target,Vector2f position,Vector2f scaling,ref RenderInfo!B info){
		if(!info.mouse.onSelectionRoster) return;
		auto topLeft=position;
		auto bottomRight=position+scaling;
		if(floor(topLeft.x)<=info.mouse.x&&info.mouse.x<=ceil(bottomRight.x)
		   && floor(topLeft.y)<=info.mouse.y&&info.mouse.y<=ceil(bottomRight.y))
			selectionRosterTarget=target;
	}
	void updateSelectionRosterTargetAbility(Target target,SacSpell!B targetAbility,Vector2f position,Vector2f scaling,ref RenderInfo!B info){
		if(!info.mouse.onSelectionRoster) return;
		auto topLeft=position;
		auto bottomRight=position+scaling;
		if(floor(topLeft.x)<=info.mouse.x&&info.mouse.x<=ceil(bottomRight.x)
		   && floor(topLeft.y)<=info.mouse.y&&info.mouse.y<=ceil(bottomRight.y)){
			selectionRosterTarget=target;
			selectionRosterTargetAbility=targetAbility;
		}
	}
	void renderSelectionRoster(ObjectState!B state,ref RenderInfo!B info,B.RenderContext rc){
		if(info.mouse.onSelectionRoster){
			selectionRosterTarget=Target.init;
			selectionRosterTargetAbility=null;
		}
		auto material=sacHud.frameMaterial;
		material.bind(rc);
		scope(success) material.unbind(rc);
		auto hudScaling=info.hudScaling;
		auto scaling=info.hudScaling*Vector3f(138.0f,256.0f,1.0f);
		auto position=Vector3f(-34.0f*info.hudScaling,0.5f*(info.height-scaling.y),0);
		material.backend.setTransformationScaled(position, Quaternionf.identity(), scaling, rc);
		selectionRoster.render(rc);
		B.hudMaterialBackend.bind(null,rc);
		scope(exit) B.hudMaterialBackend.unbind(null,rc);
		int i=0; // idiotic deprecation of foreach(int i,x;selection)
		foreach(x;renderedSelection.creatureIds){
			scope(success) i++;
			if(!renderedSelection.creatureIds[i]) continue;
			static void renderIcon(B)(MovingObject!B obj,int i,Vector3f position,Renderer!B* self,ObjectState!B state,RenderInfo!B* info,B.RenderContext rc){
				if(obj.sacObject.icon){
					auto cpos=position+info.hudScaling*Vector3f(i>=6?35.0f:-1.0f,(i%6)*32.0f,0.0f);
					auto scaling=info.hudScaling*Vector3f(34.0f,32.0f,0.0f);
					B.hudMaterialBackend.setTransformationScaled(cpos, Quaternionf.identity(), scaling, rc);
					B.hudMaterialBackend.bindDiffuse(obj.sacObject.icon);
					self.quad.render(rc);
					if(info.mouse.onSelectionRoster){
						auto target=Target(TargetType.creature,obj.id,obj.position,TargetLocation.selectionRoster);
						self.updateSelectionRosterTarget(target,cpos.xy,scaling.xy,*info);
					}
					if(obj.creatureStats.maxHealth!=0.0f){
						auto healthScaling=info .hudScaling*Vector3f(2.0f,30.0f*obj.creatureStats.health/obj.creatureStats.maxHealth,0.0f);
						auto healthPos=cpos+Vector3f(info.hudScaling*32.0f,info.hudScaling*30.0f-healthScaling.y,0.0f);
						B.hudMaterialBackend.setTransformationScaled(healthPos, Quaternionf.identity(), healthScaling, rc);
						B.hudMaterialBackend.bindDiffuse(self.healthColorTexture);
						self.quad.render(rc);
					}
					if(obj.creatureStats.maxMana!=0.0f){
						auto manaScaling=info.hudScaling*Vector3f(2.0f,30.0f*obj.creatureStats.mana/obj.creatureStats.maxMana,0.0f);
						auto manaPos=cpos+Vector3f(info.hudScaling*34.0f,info.hudScaling*30.0f-manaScaling.y,0.0f);
						B.hudMaterialBackend.setTransformationScaled(manaPos, Quaternionf.identity(), manaScaling, rc);
						B.hudMaterialBackend.bindDiffuse(self.manaColorTexture);
						self.quad.render(rc);
					}
				}
			}
			state.movingObjectById!(renderIcon!B,(){})(renderedSelection.creatureIds[i],i,Vector3f(position.x+34.0f*info.hudScaling,0.5*(info.height-scaling.y)+32.0f*info.hudScaling,0.0f),&this,state,&info,rc);
		}
		auto ability=renderedSelection.ability(state);
		if(ability&&ability.icon){
			auto ascaling=info.hudScaling*Vector3f(34.0f,34.0f,0.0f);
			auto apos=position+Vector3f(info.hudScaling*105.0f,0.5f*scaling.y-info.hudScaling*17.0f,0.0f);
			B.hudMaterialBackend.setTransformationScaled(apos, Quaternionf.identity(), ascaling, rc);
			B.hudMaterialBackend.bindDiffuse(ability.icon);
			quad.render(rc);
			if(info.mouse.onSelectionRoster){
				auto target=Target(TargetType.ability,0,Vector3f.init,TargetLocation.selectionRoster);
				updateSelectionRosterTargetAbility(target,ability,apos.xy,ascaling.xy,info);
			}
		}
	}
	float minimapRadius(ref RenderInfo!B info){ return info.hudScaling*80.0f; }
	bool isOnMinimap(Vector2f position,ref RenderInfo!B info,uint hiddenInterfaceElements=0){
		if(!info.hudVisible||(hiddenInterfaceElements&TriggerInterfaceBit.minimap)) return false;
		auto radius=minimapRadius(info);
		auto center=Vector2f(info.width-radius,info.height-radius);
		return (position-center).lengthsqr<=radius*radius;
	}
	void updateMinimapTarget(Target target,Vector2f center,Vector2f scaling,ref RenderInfo!B info){
		if(!info.mouse.onMinimap) return;
		auto topLeft=center-0.5f*scaling;
		auto bottomRight=center+0.5f*scaling;
		if(cast(int)topLeft.x<=info.mouse.x&&info.mouse.x<=cast(int)(bottomRight.x+0.5f)
		   && cast(int)topLeft.y<=info.mouse.y&&info.mouse.y<=cast(int)(bottomRight.y+0.5f))
			minimapTarget=target;
	}
	void updateMinimapTargetTriangle(Target target,Vector3f[3] triangle,ref RenderInfo!B info){
		if(!info.mouse.onMinimap) return;
		auto mousePos=Vector3f(info.mouse.x,info.mouse.y,0.0f);
		foreach(k;0..3) triangle[k]-=mousePos;
		foreach(k;0..3)
			if(cross(triangle[k],triangle[(k+1)%$]).z<0)
				return;
		minimapTarget=target;
	}
	void renderMinimap(ObjectState!B state,ref RenderInfo!B info,B.RenderContext rc){
		if(info.mouse.onMinimap) minimapTarget=Target.init;
		if(!info.minimapVisible) return;
		auto map=state.map;
		auto radius=minimapRadius(info);
		auto left=cast(int)(info.width-2.0f*radius), top=cast(int)(info.height-2.0f*radius);
		int xOffset=0+info.xOffset;
		int yOffset=info.windowHeight-cast(int)(info.height*info.screenScaling)-info.yOffset;
		B.scissor(xOffset+cast(int)(left*info.screenScaling),0+yOffset,cast(int)((info.width-left)*info.screenScaling),cast(int)((info.height-top)*info.screenScaling));
		auto hudScaling=info.hudScaling;
		auto scaling=Vector3f(2.0f*radius,2.0f*radius,0f);
		auto position=Vector3f(info.width-scaling.x,info.height-scaling.y,0);
		auto material=minimapMaterial;
		B.minimapMaterialBackend.center=Vector2f(info.width-radius,info.height-radius);
		B.minimapMaterialBackend.radius=0.95f*radius;
		material.bind(rc);
		B.minimapMaterialBackend.setTransformationScaled(position, Quaternionf.identity(), scaling, rc);
		B.minimapMaterialBackend.setColor(Color4f(0.0f,65.0f/255.0f,66.0f/255.0f,1.0f));
		quad.render(rc);
		auto minimapFactor=info.hudScaling/info.camera.minimapZoom;
		auto camPos=info.camera.position;
		auto mapRotation=facingQuaternion(-degtorad(info.camera.turn));
		auto minimapCenter=Vector3f(camPos.x,camPos.y,0.0f)+rotate(mapRotation,Vector3f(0.0f,info.camera.distance*3.73f,0.0f));
		auto minimapSize=Vector2f(2560.0f,2560.0f);
		auto mapCenter=Vector3f(info.width-radius,info.height-radius,0);
		auto mapPosition=mapCenter+rotate(mapRotation,minimapFactor*Vector3f(-minimapCenter.x,minimapCenter.y,0));
		auto mapScaling=Vector3f(1,-1,1)*minimapFactor;
		B.minimapMaterialBackend.setTransformationScaled(mapPosition,mapRotation,mapScaling,rc);
		B.minimapMaterialBackend.setColor(Color4f(0.5f,0.5f,0.5f,1.0f));
		foreach(i,mesh;map.minimapMeshes){
			if(!mesh) continue;
			B.minimapMaterialBackend.bindDiffuse(map.textures[i]);
			B.minimapMaterialBackend.setLava(map.isLavaTile(i));
			mesh.render(rc);
		}
		B.minimapMaterialBackend.setLava(false);
		if(state.fogOfWar&&0<=info.renderSide&&info.renderSide<state.sid.sides.length){
			state.updateFogTexture(info.renderSide,minimapFogTexture.image.data);
			B.updateTexture(minimapFogTexture);
			B.minimapMaterialBackend.bindDiffuse(minimapFogTexture);
			B.minimapMaterialBackend.setColor(Color4f(1.0f,1.0f,1.0f,1.0f));
			minimapFogQuad.render(rc);
		}
		if(!state.isValidTarget(info.camera.target,TargetType.creature)) info.camera.target=0;
		if(info.camera.target){
			import std.typecons: Tuple,tuple;
			auto facingPosition=state.movingObjectReadById!((ref objects,i)=>tuple(objects.creatureStates[i].facing,objects.positions[i]), function Tuple!(float,Vector3f)(){ assert(0); })(info.camera.target);
			auto facing=facingPosition[0],targetPosition=facingPosition[1];
			auto relativePosition=targetPosition-minimapCenter;
			auto iconOffset=rotate(mapRotation,minimapFactor*Vector3f(relativePosition.x,-relativePosition.y,0));
			auto iconCenter=mapCenter+iconOffset;
			B.minimapMaterialBackend.bindDiffuse(whiteTexture);
			B.minimapMaterialBackend.setColor(Color4f(1.0f,1.0f,0.0f,1.0f));
			auto fovScaling=Vector3f(0.5f*info.hudScaling,2.0f*radius,0.0f);
			auto angle=2.0f*pi!float*82.0f/360.0f;
			auto fovRotation1=mapRotation*facingQuaternion(-facing-0.5f*angle+pi!float);
			B.minimapMaterialBackend.setTransformationScaled(iconCenter+rotate(fovRotation1,Vector3f(-0.5f*fovScaling.x,0.0f,0.0f)),fovRotation1,fovScaling,rc);
			quad.render(rc);
			auto fovRotation2=mapRotation*facingQuaternion(-facing+0.5f*angle+pi!float);
			B.minimapMaterialBackend.setTransformationScaled(iconCenter+rotate(fovRotation2,Vector3f(-0.5f*fovScaling.x,0.0f,0.0f)),fovRotation2,fovScaling,rc);
			quad.render(rc);
		}
		if(info.mouse.onMinimap){
			auto mouseOffset=Vector3f(info.mouse.x,info.mouse.y,0.0f)-mapCenter;
			auto minimapPosition=minimapCenter+rotate(mapRotation,Vector3f(mouseOffset.x,-mouseOffset.y,0.0f)/minimapFactor);
			minimapPosition.z=state.getHeight(minimapPosition);
			auto target=Target(TargetType.terrain,0,minimapPosition,TargetLocation.minimap);
			minimapTarget=target;
		}
		// icons and arrows are drawn at the end with one instanced draw, in the order of the former single draws
		minimapInstances.length=0;
		 // temporary scratch space. TODO: maybe share memory with other temporary scratch spaces
		static Array!int creatureArrowIndices;
		static Array!int structureArrowIndices;
		static Array!int highlightedIndices;
		static Array!int triggerBeaconIndices;
		foreach(highlightSide;0..to!int(state.obj.opaqueObjects.highlights.highlights.length)){
			foreach(ref highlight;state.obj.opaqueObjects.highlights.highlights[highlightSide].data){
				if(highlight.status==HighlightStatus.shrinking||!highlight.target) continue;
				if(!highlight.triggerBeacon&&highlightSide!=info.renderSide&&(!state.alliedBeamVision||state.getStance(highlightSide,info.renderSide)!=Stance.ally)) continue;
				highlightedIndices~=highlight.target;
				if(highlight.triggerBeacon) triggerBeaconIndices~=highlight.target;
			}
		}
		static bool isHighlighted(int id){ // TODO: can be slow if many highlights
			foreach(hid;highlightedIndices.data)
				if(id==hid)
					return true;
			return false;
		}
		static bool isTriggerBeacon(int id){
			foreach(hid;triggerBeaconIndices.data)
				if(id==hid)
					return true;
			return false;
		}
		static void render(T)(ref T objects,float minimapFactor,Vector3f minimapCenter,Vector3f mapCenter,float radius,Quaternionf mapRotation,Renderer!B* self,ObjectState!B state,RenderInfo!B* info,B.RenderContext rc){ // TODO: why does this need to be static? DMD bug?
			enum isMoving=is(T==MovingObjects!(B, renderMode), RenderMode renderMode);
			enum isStatic=is(T==StaticObjects!(B, renderMode), RenderMode renderMode);
			static if(is(typeof(objects.sacObject))||is(T==Souls!(B))){
				auto defaultQuad=self.minimapQuad;
				auto defaultIconScaling=info.hudScaling*Vector3f(2.0f,2.0f,0.0f);
				auto iconColor=Color4f(1.0f,1.0f,1.0f,1.0f);
				static if(is(typeof(objects.sacObject))){
					auto sacObject=objects.sacObject;
					bool isManafount=false;
					static if(isMoving){
						enum mayShowArrow=true;
						bool isWizard=false;
						if(sacObject.isWizard){
							isWizard=true;
							defaultQuad=self.minimapWizard;
							defaultIconScaling=info.hudScaling*Vector3f(11.0f,11.0f,0.0f);
						}
					}else{
						bool mayShowArrow=false;
						enum isWizard=false;
						if(sacObject.isAltarRing){
							mayShowArrow=true;
							defaultQuad=self.minimapAltarRing;
							defaultIconScaling=info.hudScaling*Vector3f(10.0f,10.0f,0.0f);
						}else if(sacObject.isManalith){
							mayShowArrow=true;
							defaultQuad=self.minimapManalith;
							defaultIconScaling=info.hudScaling*Vector3f(12.0f,12.0f,0.0f);
						}else if(sacObject.isManafount){
							isManafount=true;
							defaultQuad=self.minimapManafount;
							defaultIconScaling=info.hudScaling*Vector3f(11.0f,11.0f,0.0f);
							iconColor=Color4f(0.0f,160.0f/255.0f,219.0f/255.0f,1.0f);
						}else if(sacObject.isShrine){
							mayShowArrow=true;
							defaultQuad=self.minimapShrine;
							defaultIconScaling=info.hudScaling*Vector3f(12.0f,12.0f,0.0f);
						}
					}
				}else enum mayShowArrow=false;
				enforce(objects.length<=uint.max);
				foreach(j;0..cast(uint)objects.length){
					auto quad=defaultQuad,iconScaling=defaultIconScaling;
					static if(is(typeof(objects.sacObject))){
						static if(isMoving){
							bool beacon=isTriggerBeacon(objects.ids[j]);
							bool highlighted=objects.creatureStatss[j].effects.numHighlights>0&&isHighlighted(objects.ids[j]);
							// original: a beam over an object marks it as seen on every tick (0x453c9a, 0x472820), so the fog of war does
							// not hide it, e.g. a wizard whose altar is being desecrated is always shown to the desecrating side
							bool marked=beacon||highlighted;
							if(!marked&&objects.creatureStates[j].mode.among(CreatureMode.dead,CreatureMode.dissolving)) continue;
							if(!marked&&info.renderSide!=objects.sides[j]&&(!objects.creatureStates[j].mode.isVisibleToOtherSides||objects.creatureStatss[j].effects.stealth))
								continue;
						}else{
							bool beacon=isTriggerBeacon(objects.buildingIds[j]);
							bool highlighted=isHighlighted(objects.buildingIds[j]);
						}
						if(highlighted){
							static assert(updateFPS%3==0);
							quad=self.minimapHighlight[state.frame/(updateFPS/3)%$];
							iconScaling=info.hudScaling*Vector3f(12.0f,12.0f,12.0f);
						}
						static if(isMoving){
							auto side=objects.sides[j];
							auto flags=objects.creatureStatss[j].flags;
							auto isBlinking=objects.notificationStates[j].isBlinkingForSide(side,info.renderSide,state)||
								state.minimapAlertBlinking(info.renderSide,objects.ids[j]);
						}else{
							auto sideFlagsIsBlinking=state.buildingById!((ref b,state)=>tuple(b.side,b.flags,b.notificationState.isBlinking(state)),function Tuple!(int,int,bool)(){ assert(0); })(objects.buildingIds[j],state);
							auto side=sideFlagsIsBlinking[0],flags=sideFlagsIsBlinking[1],isBlinking=side==info.renderSide&&sideFlagsIsBlinking[2];
						}
						import ntts: Flags;
						if(flags&Flags.notOnMinimap&&!beacon) continue;
						auto showArrow=(mayShowArrow||beacon)&&
							(side==info.renderSide||highlighted||isWizard||
							 !isMoving && state.getStance(side,info.renderSide)==Stance.ally);
					}else enum showArrow=false;
					auto clipRadiusFactor=showArrow?0.92f:1.08f;
					auto clipradiusSq=((clipRadiusFactor*radius+(showArrow?-1.0f:1.0f)*0.5f*iconScaling.x)*
					                   (clipRadiusFactor*radius+(showArrow?-1.0f:1.0f)*0.5f*iconScaling.y));
					static if(isStatic){
						if(!beacon&&state.buildingById!((ref bldg,isManafount)=>!isManafount&&!bldg.isAltar&&bldg.health==0.0f||bldg.top,()=>true)(objects.buildingIds[j],isManafount)) // TODO: merge with side lookup!
							continue;
					}
					static if(is(typeof(objects.sacObject))){
						static if(isMoving){
							if(!marked&&objects.sides[j]!=info.renderSide&&!state.minimapVisibleToSide(info.renderSide,objects.ids[j],objects.sides[j])) continue;
						}else{
							if(!beacon&&side!=info.renderSide&&!(0<=side?state.minimapVisibleToSide(info.renderSide,objects.ids[j],side):state.positionExploredBySide(info.renderSide,objects.positions[j]))) continue;
						}
					}else static if(is(T==Souls!B)){
						if(!state.soulVisibleOnMinimap(info.renderSide,objects[j])) continue;
					}
					static if(is(T==Souls!B)) auto position=objects[j].position-minimapCenter;
					else auto position=objects.positions[j]-minimapCenter;
					auto iconOffset=rotate(mapRotation,minimapFactor*Vector3f(position.x,-position.y,0));
					if(iconOffset.lengthsqr<=clipradiusSq){
						auto iconCenter=mapCenter+iconOffset;
						static if(is(typeof(isBlinking))){
							auto blinkScale=isBlinking||highlighted&&state.frame%(updateFPS/2)<updateFPS/4?(isMoving&&!highlighted&&!isWizard?3.0f:1.35f):1.0f;
							auto iconPosition=iconCenter-0.5f*iconScaling*blinkScale,iconSize=iconScaling*blinkScale;
						}else auto iconPosition=iconCenter-0.5f*iconScaling,iconSize=iconScaling;
						static if(is(typeof(objects.sacObject))){
							if(!isManafount){
								iconColor=isBlinking?Color4f(1.0f,0.0f,0.0f,1.0f):
									highlighted&&state.frame%(updateFPS/2)<updateFPS/4?
									(state.sides.sideColor(side)==Color4f(1.0f,1.0f,1.0f,1.0f)?Color4f(0.5f,0.5f,0.5f,1.0f):Color4f(1.0f,1.0f,1.0f,1.0f))
									:state.sides.sideColor(side);
							}
						}else static if(is(T==Souls!B)){
							auto soul=objects[j];
							if(!soul.state.among(SoulState.normal,SoulState.emerging)) continue;
							iconColor=soulMinimapColor[soul.color(info.renderSide,state)];
						}
						self.minimapInstances~=B.QuadInstance(iconPosition,Quaternionf.identity(),iconSize,B.subQuadTexcoords(quad),iconColor);
						static if(is(typeof(objects.sacObject))){
							if(info.mouse.onMinimap){
								auto target=Target(isMoving?TargetType.creature:TargetType.building,objects.ids[j],objects.positions[j],TargetLocation.minimap);
								self.updateMinimapTarget(target,iconCenter.xy,iconScaling.xy,*info);
								if(self.isInRectangleSelect(iconCenter.xy,*info)&&canSelect(info.renderSide,objects.ids[j],state))
									self.rectangleSelection.addSorted(objects.ids[j]);
							}
						}
					}else static if(is(typeof(objects.sacObject))){
						if(showArrow){
							static if(isMoving) creatureArrowIndices~=objects.ids[j];
							else structureArrowIndices~=objects.ids[j];
						}
					}
				}
			}else static if(is(T==Buildings!B)){
				// do nothing
			}else static if(is(T==Effects!B)){
				// do nothing
			}else static if(is(T==Particles!(B,kind),ParticleKind kind)){
				// do nothing
			}else static if(is(T==ParticleEmitters!B)){
				// do nothing
			}else static if(is(T==CommandCones!B)){
				// do nothing
			}else static if(is(T==Highlights!B)){
				// do nothing
			}else static assert(0);
		}
		state.eachByType!(render,EachByTypeFlags.movingFirst|EachByTypeFlags.wizardsLast)(minimapFactor,minimapCenter,mapCenter,radius,mapRotation,&this,state,&info,rc);
		static void renderArrow(T)(ref T object,float minimapFactor,Vector3f minimapCenter,Vector3f mapCenter,float radius,Quaternionf mapRotation,Renderer!B* self,ObjectState!B state,RenderInfo!B* info,B.RenderContext rc){ // TODO: why does this need to be static? DMD bug?
			static if(is(typeof(object.sacObject))){
				auto sacObject=object.sacObject;
				enum isMoving=is(T==MovingObject!B);
				static if(isMoving){
					bool highlighted=object.creatureStats.effects.numHighlights>0&&isHighlighted(object.id);
				}else bool highlighted=isHighlighted(object.buildingId);
				auto arrowQuad=isMoving?self.minimapCreatureArrow:self.minimapStructureArrow;
				auto arrowScaling=info.hudScaling*Vector3f(11.0f,11.0f,0.0f);
				auto position=object.position-minimapCenter;
				auto iconOffset=rotate(mapRotation,minimapFactor*Vector3f(position.x,-position.y,0));
				auto offset=iconOffset.normalized*(0.92f*radius-info.hudScaling*6.0f);
				auto iconCenter=mapCenter+offset;
				auto rotation=rotationQuaternion(Axis.z,pi!float/2+atan2(iconOffset.y,iconOffset.x));
				static if(isMoving){
					auto side=object.side;
					auto isBlinking=side==info.renderSide&&object.notificationState.isBlinking(state);
				}else{
					auto sideIsBlinking=state.buildingById!((ref b,state)=>tuple(b.side,b.notificationState.isBlinking(state)),function Tuple!(int,bool)(){ assert(0); })(object.buildingId,state);
					auto side=sideIsBlinking[0],isBlinking=side==info.renderSide&&sideIsBlinking[1];
				}
				auto blinkScale=isBlinking||highlighted&&state.frame%(updateFPS/2)<updateFPS/4?1.35f:1.0f;
				auto color=isBlinking?Color4f(1.0f,0.0f,0.0f,1.0f):
					highlighted&&state.frame%(updateFPS/2)<updateFPS/4?
					(state.sides.sideColor(side)==Color4f(1.0f,1.0f,1.0f,1.0f)?Color4f(0.5f,0.5f,0.5f,1.0f):Color4f(1.0f,1.0f,1.0f,1.0f))
					:state.sides.sideColor(side);
				self.minimapInstances~=B.QuadInstance(iconCenter-rotate(rotation,0.5f*arrowScaling*blinkScale),rotation,arrowScaling*blinkScale,B.subQuadTexcoords(arrowQuad),color);
				if(info.mouse.onMinimap){
					auto target=Target(isMoving?TargetType.creature:TargetType.building,object.id,object.position,TargetLocation.minimap);
					Vector3f[3] triangle=[Vector3f(0.0f,-9.0f,0.0f),Vector3f(6.0f,6.0f,0.0f),Vector3f(-6.0f,6.0f,0.0f)];
					foreach(k;0..3) triangle[k]=iconCenter+rotate(rotation,info.hudScaling*triangle[k]);
					self.updateMinimapTargetTriangle(target,triangle,*info);
				}
			}
		}
		static foreach(isMoving;[true,false])
			foreach(id;isMoving?creatureArrowIndices.data:structureArrowIndices.data)
				state.objectById!renderArrow(id,minimapFactor,minimapCenter,mapCenter,radius,mapRotation,&this,state,&info,rc);
		creatureArrowIndices.length=0;
		structureArrowIndices.length=0;
		highlightedIndices.length=0;
		triggerBeaconIndices.length=0;
		B.drawMinimapInstances(sacHud.minimapIcons,minimapInstances.data,rc);
		material.unbind(rc);
		B.scissor(0+xOffset,0+yOffset,cast(int)(info.width*info.screenScaling),cast(int)(info.height*info.screenScaling));
	}
	// the frame and the compass of the minimap (drawn pixel-perfectly as a HUD part, the map itself is drawn at screen resolution,
	// see renderHUD); mapCenter and radius are in the coordinates of info
	void renderMinimapFrame(Vector3f mapCenter,float radius,ref RenderInfo!B info,B.RenderContext rc){
		auto mapRotation=facingQuaternion(-degtorad(info.camera.turn));
		auto scaling=Vector3f(2.0f*radius,2.0f*radius,0f);
		auto position=mapCenter-0.5f*scaling;
		auto material=sacHud.frameMaterial;
		material.bind(rc);
		material.backend.setTransformationScaled(position, Quaternionf.identity(), scaling, rc);
		minimapFrame.render(rc);
		auto compassScaling=0.8f*info.hudScaling*Vector3f(21.0f,21.0f,0.0f);
		auto compassPosition=mapCenter+rotate(mapRotation,Vector3f(0.0f,radius-3.0f*info.hudScaling,0.0f)-0.5f*compassScaling);
		material.backend.setTransformationScaled(compassPosition, mapRotation, compassScaling, rc);
		minimapCompass.render(rc);
		material.unbind(rc);
	}
	void renderStats(ObjectState!B state,ref RenderInfo!B info,B.RenderContext rc){
		bool soulVisible=!(state.trig.hiddenInterfaceElements&TriggerInterfaceBit.soulCounter);
		bool statusVisible=!(state.trig.hiddenInterfaceElements&TriggerInterfaceBit.statusBar);
		auto material=sacHud.frameMaterial;
		material.bind(rc);
		auto hudScaling=info.hudScaling;
		auto scaling0=Vector3f(64.0f,96.0f,0.0f);
		scaling0*=info.hudScaling;
		auto scaling1=Vector3f(32.0f,96.0f,0.0f);
		scaling1*=info.hudScaling;
		auto position0=Vector3f(info.width-2*scaling1.x-scaling0.x,0,0);
		auto position1=Vector3f(info.width-2*scaling1.x,0,0);
		auto position2=Vector3f(info.width-scaling1.x,0,0);
		if(soulVisible){
			material.backend.setTransformationScaled(position0, Quaternionf.identity(), scaling0, rc);
			statsFrame.render(rc);
		}
		if(statusVisible){
			material.backend.setTransformationScaled(position1, Quaternionf.identity(), scaling1, rc);
			statsFrame.render(rc);
			material.backend.setTransformationScaled(position2, Quaternionf.identity(), scaling1, rc);
			statsFrame.render(rc);
		}
		material.unbind(rc);
		if(soulVisible){
			material=hudSoulMaterial;
			material.bind(rc);
			auto soulPosition=position0+0.5f*scaling0;
			auto soulScaling=scaling0;
			soulScaling.x/=sacSoul.soulWidth;
			soulScaling.y/=sacSoul.soulHeight;
			soulScaling.y*=-1;
			soulScaling*=0.85f;
			material.backend.setTransformationScaled(soulPosition, Quaternionf.identity(), soulScaling, rc);
			sacSoul.getMesh(SoulColor.blue,info.hudSoulFrame/updateAnimFactor).render(rc);
			material.unbind(rc);
		}
		if(!state.isValidTarget(info.camera.target,TargetType.creature)) info.camera.target=0;
		if(statusVisible&&info.camera.target){
			static float getRelativeMana(B,RenderMode mode)(ref MovingObjects!(B,mode) objects,int i){
				if(objects.creatureStatss[i].maxMana==0.0f) return 0.0f;
				return objects.creatureStatss[i].mana/objects.creatureStatss[i].maxMana;
			}
			static float getRelativeHealth(B,RenderMode mode)(ref MovingObjects!(B,mode) objects,int i){
				if(objects.creatureStatss[i].maxHealth==0.0f) return 0.0f;
				return objects.creatureStatss[i].health/objects.creatureStatss[i].maxHealth;
			}
			void renderStatBar(Vector3f origin,float relativeSize,B.Material top,B.Material mid,B.Material bot){
				auto maxScaling=info.hudScaling*Vector3f(32.0f,68.0f,0.0f);
				auto position=origin+Vector3f(0.0f,info.hudScaling*14.0f+(1.0f-relativeSize)*maxScaling.y,0.0f);
				auto scaling=Vector3f(maxScaling.x,maxScaling.y*relativeSize,0.0f);
				auto topPosition=position+Vector3f(0.0f,-info.hudScaling*4.0f,0.0f);
				auto topScaling=Vector3f(maxScaling.x,info.hudScaling*4.0f,0.0f);
				auto bottomPosition=position+Vector3f(0.0f,scaling.y,0.0f);
				auto bottomScaling=Vector3f(maxScaling.x,info.hudScaling*6.0f,0.0f);

				B.Material[3] materials=[top,mid,bot];
				Vector3f[3] positions=[topPosition,position,bottomPosition];
				Vector3f[3] scalings=[topScaling,scaling,bottomScaling];
				static foreach(i;0..3){
					materials[i].bind(rc);
					materials[i].backend.setTransformationScaled(positions[i], Quaternionf.identity(), scalings[i], rc);
					quad.render(rc);
					materials[i].unbind(rc);
				}
			}
			auto relativeStats=state.movingObjectReadById!((ref objects,i)=>tuple(getRelativeMana(objects,i),getRelativeHealth(objects,i)),()=>tuple(0.0f,0.0f))(info.camera.target);
			auto relativeMana=relativeStats[0];
			renderStatBar(position1,relativeMana,sacHud.manaTopMaterial,sacHud.manaMaterial,sacHud.manaBottomMaterial);
			auto relativeHealth=relativeStats[1];
			renderStatBar(position2,relativeHealth,sacHud.healthTopMaterial,sacHud.healthMaterial,sacHud.healthBottomMaterial);
		}
	}

	int numSpells=0;
	bool isOnSpellbook(Vector2f center,ref RenderInfo!B info,uint hiddenInterfaceElements=0){
		if(!info.hudVisible||(hiddenInterfaceElements&TriggerInterfaceBit.spellList)) return false;
		auto hudScaling=info.hudScaling;
		auto tabScaling=hudScaling*Vector2f(3*48.0f,48.0f);
		auto tabPosition=Vector2f(0.0f,info.height-hudScaling*80.0f);
		auto tabTopLeft=tabPosition;
		auto tabBottomRight=tabPosition+tabScaling;
		if(floor(tabTopLeft.x)<=center.x&&center.x<=ceil(tabBottomRight.x)&&
		   floor(tabTopLeft.y)<=center.y&&center.y<=ceil(tabBottomRight.y))
			return true;
		auto spellScaling=hudScaling*Vector2f(numSpells*32.0f+12.0f,36.0f);
		auto spellPosition=Vector2f(0.0f,info.height-spellScaling.y);
		auto spellTopLeft=spellPosition;
		auto spellBottomRight=spellPosition+spellScaling;
		if(floor(spellTopLeft.x)<=center.x&&center.x<=ceil(spellBottomRight.x)&&
		   floor(spellTopLeft.y)<=center.y&&center.y<=ceil(spellBottomRight.y))
			return true;

		return false;
	}
	void updateSpellbookTarget(Target target,SacSpell!B targetSpell,Vector2f position,Vector2f scaling,ref RenderInfo!B info){
		if(!info.mouse.onSpellbook) return;
		auto topLeft=position;
		auto bottomRight=position+scaling;
		if(floor(topLeft.x)<=info.mouse.x&&info.mouse.x<=ceil(bottomRight.x)
		   && floor(topLeft.y)<=info.mouse.y&&info.mouse.y<=ceil(bottomRight.y)){
			spellbookTarget=target;
			spellbookTargetSpell=targetSpell;
		}
	}
	void renderSpellbook(ObjectState!B state,ref RenderInfo!B info,B.RenderContext rc){
		if(info.mouse.onSpellbook){
			spellbookTarget=Target.init;
			spellbookTargetSpell=null;
		}
		auto hudScaling=info.hudScaling;
		auto wizard=state.getWizard(info.camera.target);
		//auto spells=state.getSpells(wizard).filter!(x=>x.spell.type==info.spellbookTab);
		auto spells=state.getSpells(wizard).filterf(closure!((x,info)=>x.spell.type==info.spellbookTab)(&info));
		numSpells=cast(int)spells.walkLength;
		// Draw each icon at its native size, then scale that icon to the screen. In particular, the mana-dependent scaling of
		// spell icons happens in the final draw, not in the native texture. Cooldowns are drawn at screen resolution below.
		void renderIcon(Vector3f position,Vector3f scaling,int width,int height,scope void delegate(Vector3f,Vector3f,B.RenderContext) draw){
			renderHudPart(position.xy,width,height,info,rc,(ref RenderInfo!B info,B.RenderContext rc){
				auto native=hudPart.active;
				draw(native?Vector3f(0.0f,0.0f,0.0f):position,native?Vector3f(width,height,0.0f):scaling,rc);
			},scaling.x/width);
		}
		auto material=sacHud.frameMaterial; // TODO: share material binding with other drawing commands (or at least the backend binding)
		auto position=Vector3f(0.0f,info.height-hudScaling*32.0f,0.0f);
		auto numFrameSegments=max(10,2*numSpells);
		auto scaling=hudScaling*Vector3f(16.0f,8.0f,0.0f);
		auto scaling2=hudScaling*Vector3f(48.0f,16.0f,0.0f);
		auto position2=Vector3f(hudScaling*16.0f*numFrameSegments-4.0f+scaling2.y,info.height-hudScaling*48.0f,0.0f);
		auto frame2Position=position2+hudScaling*Vector3f(-16.0f,0.0f,0.0f);
		renderHudPart(frame2Position.xy,16,48,info,rc,(ref RenderInfo!B info,B.RenderContext rc){
			material.bind(rc);
			auto native=hudPart.active;
			material.backend.setTransformationScaled(native?Vector3f(16.0f,0.0f,0.0f):position2,facingQuaternion(pi!float/2),native?Vector3f(48.0f,16.0f,0.0f):scaling2,rc);
			spellbookFrame2.render(rc);
			material.unbind(rc);
		},hudScaling);
		foreach(i;0..numFrameSegments){
			auto positioni=position+hudScaling*Vector3f(16.0f*i,-8.0f,0.0f);
			renderIcon(positioni,scaling,16,8,(position,scaling,rc){
				material.bind(rc);
				material.backend.setTransformationScaled(position,Quaternionf.identity(),scaling,rc);
				spellbookFrame1.render(rc);
				material.unbind(rc);
			});
		}
		auto tabsPosition=Vector3f(0.0f,info.height-hudScaling*80.0f,0.0f);
		auto tabScaling=hudScaling*Vector3f(48.0f,48.0f,0.0f);
		auto tabs=tuple(creatureTab,spellTab,structureTab);
		material=sacHud.tabsMaterial;
		foreach(i,tab;tabs){
			auto tabPosition=tabsPosition+hudScaling*Vector3f(48.0f,0.0f,0.0f)*i;
			auto target=Target(cast(TargetType)(TargetType.creatureTab+i),0,Vector3f.init,TargetLocation.spellbook);
			updateSpellbookTarget(target,null,tabPosition.xy,tabScaling.xy,info);
			renderIcon(tabPosition,tabScaling,48,48,(position,scaling,rc){
				material.bind(rc);
				material.backend.setTransformationScaled(position,Quaternionf.identity(),scaling,rc);
				tab.render(rc);
				material.unbind(rc);
			});
		}
		auto selectorPosition=tabsPosition+hudScaling*Vector3f(48.0f,0.0f,0.0f)*info.spellbookTab;
		renderIcon(selectorPosition,tabScaling,48,48,(position,scaling,rc){
			material.bind(rc);
			material.backend.setTransformationScaled(position,Quaternionf.identity(),scaling,rc);
			tabSelector.render(rc);
			material.unbind(rc);
		});
		B.SubQuad[3] pages=[creaturePage,spellPage,structurePage];
		auto page=pages[info.spellbookTab];
		auto pageScaling=hudScaling*Vector3f(32.0f,32.0f,0.0f);
		foreach(i,entry;enumerate(spells)){
			auto pagePosition=Vector3f(i*pageScaling.x,info.height-pageScaling.y,0.0f);
			auto target=Target(TargetType.spell,0,Vector3f.init,TargetLocation.spellbook);
			updateSpellbookTarget(target,entry.spell,pagePosition.xy,pageScaling.xy,info);
			renderIcon(pagePosition,pageScaling,32,32,(position,scaling,rc){
				B.hudMaterialBackend.bind(null,rc);
				B.hudMaterialBackend.bindDiffuse(sacHud.pages);
				B.hudMaterialBackend.setTransformationScaled(position,Quaternionf.identity(),scaling,rc);
				page.render(rc);
				B.hudMaterialBackend.unbind(null,rc);
			});
		}
		auto mana=info.camera.target?state.movingObjectReadById!((ref objects,i)=>objects.creatureStatss[i].mana,function float()=>0.0f)(info.camera.target):0.0f;
		auto souls=wizard?wizard.souls:0;
		foreach(i,entry;enumerate(spells)){
			auto factor=min(1.0f,mana/entry.spell.manaCost);
			// (the icon shrinks with the mana inside its cell, which is drawn at its native size and scaled to the screen as the
			// other parts, so that the scale of the cell on the screen stays the same while the mana changes)
			auto pagePosition=Vector3f(i*pageScaling.x,info.height-pageScaling.y,0.0f);
			if(factor>0.0f) renderIcon(pagePosition,pageScaling,32,32,(position,scaling,rc){
				auto iconScaling=factor*scaling;
				auto iconPosition=position+0.5f*(scaling-iconScaling);
				B.hudMaterialBackend.bind(null,rc);
				B.hudMaterialBackend.setTransformationScaled(iconPosition,Quaternionf.identity(),iconScaling,rc);
				B.hudMaterialBackend.bindDiffuse(entry.spell.icon);
				B.hudMaterialBackend.setAlpha(factor);
				quad.render(rc);
				B.hudMaterialBackend.unbind(null,rc);
			});
			bool active=true;
			if(entry.spell.tag==SpellTag.guardian&&!wizard.closestBuilding) active=false;
			if(entry.spell.tag==SpellTag.desecrate&&!wizard.closestEnemyAltar) active=false;
			if(entry.spell.tag==SpellTag.convert&&!wizard.closestShrine) active=false;
			if(!active){
				auto inactivePosition=Vector3f(i*pageScaling.x,info.height-pageScaling.y,0.0f);
				renderIcon(inactivePosition,pageScaling,32,32,(position,scaling,rc){
					B.hudMaterialBackend.bind(null,rc);
					B.hudMaterialBackend.setTransformationScaled(position,Quaternionf.identity(),scaling,rc);
					B.hudMaterialBackend.bindDiffuse(sacCursor.invalidTargetIconTexture);
					B.hudMaterialBackend.setAlpha(1.0f);
					quad.render(rc);
					B.hudMaterialBackend.unbind(null,rc);
				});
			}
			if(entry.spell.soulCost>souls){
				auto spiritPosition=Vector3f(i*pageScaling.x,info.height-pageScaling.y,0.0f);
				auto spiritScaling=hudScaling*Vector3f(16.0f,16.0f,0.0f);
				renderIcon(spiritPosition,spiritScaling,16,16,(position,scaling,rc){
					B.hudMaterialBackend.bind(null,rc);
					B.hudMaterialBackend.setTransformationScaled(position,Quaternionf.identity(),scaling,rc);
					B.hudMaterialBackend.bindDiffuse(sacHud.spirit);
					B.hudMaterialBackend.setAlpha(1.0f);
					quad.render(rc);
					B.hudMaterialBackend.unbind(null,rc);
				});
			}
		}
		bool bound=false;
		foreach(i,entry;enumerate(spells)){
			if(entry.cooldown==0.0f) continue;
			if(!bound){ B.cooldownMaterialBackend.bind(null,rc); bound=true; }
			auto pagePosition=Vector3f((i+0.5f)*pageScaling.x,info.height-0.5f*pageScaling.y,0.0f);
			B.cooldownMaterialBackend.setTransformationScaled(pagePosition,Quaternionf.identity(),pageScaling,rc);
			float progress=1.0f-entry.cooldown/entry.maxCooldown;
			B.cooldownMaterialBackend.setProgress(progress);
			cooldown.render(rc);
		}
		if(bound){
			B.cooldownMaterialBackend.unbind(null,rc);
			bound=false;
		}
		material=sacHud.spellReadyMaterial;
		foreach(i,entry;enumerate(spells)){
			if(entry.readyFrame>=16*updateAnimFactor) continue;
			auto flarePosition=Vector3f((i+0.5f)*pageScaling.x,info.height-0.5f*pageScaling.y,0.0f);
			auto flareScaling=hudScaling*Vector3f(48.0f,48.0f,0.0f);
			flareScaling.y*=-1.0f;
			auto flarePartPosition=flarePosition-hudScaling*Vector3f(24.0f,24.0f,0.0f);
			renderHudPart(flarePartPosition.xy,48,48,info,rc,(ref RenderInfo!B info,B.RenderContext rc){
				material.bind(rc);
				if(hudPart.active) B.enableAdditive(); // (keeps the coverage of the HUD texture)
				auto native=hudPart.active;
				material.backend.setTransformationScaled(native?Vector3f(24.0f,24.0f,0.0f):flarePosition,Quaternionf.identity(),native?Vector3f(48.0f,-48.0f,0.0f):flareScaling,rc);
				sacHud.getSpellReadyMesh(entry.readyFrame).render(rc);
				material.unbind(rc);
			},hudScaling);
		}
	}
	bool statsVisible(ObjectState!B state,ref RenderInfo!B info){
		if(!info.camera.target) return false;
		if(!info.hudVisible) return false;
		return .statsVisible(info.camera.target,state);
	}
	bool spellbookVisible(ObjectState!B state,ref RenderInfo!B info){
		if(!info.camera.target) return false;
		if(state.trig.hiddenInterfaceElements&TriggerInterfaceBit.spellList) return false; // (then no spell can be cast, 0x46207c, 0x46210e, 0x462192, 0x46221a, 0x462329, 0x462728)
		return .spellbookVisible(info.camera.target,state);
	}
	// the parts of the HUD, drawn pixel-perfectly with renderHudPart: their native size and where they are on the screen
	// (the minimap and the stats are at the edges of the screen, the selection roster is centered vertically)
	enum minimapPartSize=160, minimapPartMargin=8, statsPartWidth=128, statsPartHeight=96, rosterPartWidth=140, rosterPartHeight=256;
	// number of souls, in the soul counter of the stats (renderHUD)
	void renderSoulCount(ObjectState!B state,ref RenderInfo!B info,B.RenderContext rc){
		if(info.renderSide!=-1&&statsVisible(state,info)&&!(state.trig.hiddenInterfaceElements&TriggerInterfaceBit.soulCounter)){
			if(auto wizard=state.getWizard(info.camera.target)){
				auto font=SacFont!B.get(FontType.fn10);
				char[32] buffer='\0';
				import std.format: formattedWrite;
				buffer[].formattedWrite!"%d"(wizard.souls);
				import std.algorithm;
				auto text=buffer[0..buffer[].countUntil('\0')];
				FormatSettings settings = {flowType:FlowType.left, scale:info.hudScaling};
				auto size=font.getSize(text,settings);
				// TODO: get rid of code duplication
				auto scaling0=Vector2f(64.0f,96.0f);
				scaling0*=info.hudScaling;
				auto scaling1=Vector3f(32.0f,96.0f);
				scaling1*=info.hudScaling;
				auto position0=Vector2f(info.width-2*scaling1.x-0.5f*scaling0.x,0.5f*scaling0.y);
				auto soulPositionDark=position0-0.5f*size;
				if(hudPart.active) soulPositionDark=Vector2f(floor(soulPositionDark.x),floor(soulPositionDark.y)); // (whole pixels, the light text one up and left)
				bindFont(font,rc);
				//B.colorHUDMaterialBackend.setColor(Color4f(0.0f,0.0f,0.0f,1.0f));
				//font.write!drawLetter(text,soulPositionDark.x,soulPositionDark.y,settings);
				setFontColor(font,Color4f(0.0f,0.0f,0.0f,1.0f));
				drawText(font,text,soulPositionDark.x,soulPositionDark.y,settings,info,rc);
				auto soulPosition=position0-0.5f*(size+info.hudScaling);
				//B.colorHUDMaterialBackend.setColor(Color4f(1.0f,1.0f,1.0f,1.0f));
				//font.write!drawLetter(text,soulPosition.x,soulPosition.y,settings);
				setFontColor(font,Color4f(1.0f,1.0f,1.0f,1.0f));
				drawText(font,text,soulPosition.x,soulPosition.y,settings,info,rc);
				unbindFont(font,rc);
			}
		}
	}
	void renderHUD(ObjectState!B state,ref RenderInfo!B info,B.RenderContext rc){
		auto hidden=state.trig.hiddenInterfaceElements;
		auto hudScaling=info.hudScaling;
		if(!(hidden&TriggerInterfaceBit.minimap)){
			renderMinimap(state,info,rc);
			if(info.minimapVisible){
				// (the compass reaches out of the square of the minimap)
				enum size=minimapPartSize+2*minimapPartMargin, nativeRadius=0.5f*minimapPartSize, center=minimapPartMargin+nativeRadius;
				auto position=Vector2f(info.width,info.height)-hudScaling*Vector2f(minimapPartSize+minimapPartMargin,minimapPartSize+minimapPartMargin);
				auto mapCenter=Vector3f(info.width,info.height,0.0f)-minimapRadius(info)*Vector3f(1.0f,1.0f,0.0f);
				renderHudPart(position,size,size,info,rc,(ref RenderInfo!B info,B.RenderContext rc){
					if(hudPart.active) renderMinimapFrame(Vector3f(center,center,0.0f),nativeRadius,info,rc);
					else renderMinimapFrame(mapCenter,minimapRadius(info),info,rc);
				});
			}
		}else minimapTarget=Target.init;
		if(!info.hudVisible) return;
		if(info.renderSide!=-1){
			if(statsVisible(state,info)&&(hidden&(TriggerInterfaceBit.statusBar|TriggerInterfaceBit.soulCounter))!=(TriggerInterfaceBit.statusBar|TriggerInterfaceBit.soulCounter)){
				auto position=Vector2f(info.width-hudScaling*statsPartWidth,0.0f);
				renderHudPart(position,statsPartWidth,statsPartHeight,info,rc,(ref RenderInfo!B info,B.RenderContext rc){
					renderStats(state,info,rc);
					renderSoulCount(state,info,rc);
				});
			}
			if(!(hidden&TriggerInterfaceBit.selectionList)){
				auto position=Vector2f(0.0f,0.5f*(info.height-hudScaling*rosterPartHeight));
				renderHudPart(position,rosterPartWidth,rosterPartHeight,info,rc,(ref RenderInfo!B info,B.RenderContext rc){ renderSelectionRoster(state,info,rc); });
			}else{
				selectionRosterTarget=Target.init;
				selectionRosterTargetAbility=null;
			}
			if(spellbookVisible(state,info)){
				renderSpellbook(state,info,rc);
			}else{
				spellbookTarget=Target.init;
				spellbookTargetSpell=null;
			}
		}
	}

	void renderMouseoverText(scope const(char)[] text,int cursorSize,ref RenderInfo!B info,B.RenderContext rc,int yoffset=-1,scope Color4f[] lineColors=null){
		auto font=SacFont!B.get(FontType.fnwt);
		auto hudScaling=info.hudScaling;
		auto cursor=Vector3f(info.mouse.x, info.mouse.y, 0.0f);
		// (long texts, e.g. of the Engine Options, are broken into lines: up to this width the box fits on one side of the cursor)
		auto maxWidth=lineColors?float.infinity:0.45f*info.width/hudScaling;
		FormatSettings nativeSettings = {flowType:FlowType.left, scale:1.0f, maxWidth:maxWidth};
		auto nativeSize=font.getSize(text,nativeSettings)+Vector2f(3.0f+3.0f,2.0f+4.0f);
		auto boxScale=hudScaling*Vector3f(nativeSize.x,nativeSize.y,0.0f);
		auto offset=Vector3f(cursorSize==-1?16*hudScaling:0.5f*cursorSize,yoffset*hudScaling, 0.0f);
		if(info.mouse.x+offset.x+boxScale.x>info.width) offset.x=-boxScale.x;
		auto upperLeft=cursor+offset;
		upperLeft.y=min(upperLeft.y,info.height-boxScale.y);
		upperLeft.y=max(upperLeft.y,0.0f);
		// (a HUD part, renderHudPart: the box at the top left)
		renderHudPart(upperLeft.xy,cast(int)ceil(nativeSize.x),cast(int)ceil(nativeSize.y),info,rc,(ref RenderInfo!B info,B.RenderContext rc){
			auto hudScaling=info.hudScaling;
			auto boxPosition=hudPart.active?Vector3f(0.0f,0.0f,0.0f):upperLeft;
			B.colorHUDMaterialBackend.bind(null,rc);
			B.colorHUDMaterialBackend.bindDiffuse(whiteTexture);
			B.colorHUDMaterialBackend.setColor(Color4f(0.0f,0.0f,0.0f,0.68f));
			B.colorHUDMaterialBackend.setTransformationScaled(boxPosition,Quaternionf.identity(),hudScaling*Vector3f(nativeSize.x,nativeSize.y,0.0f),rc);
			quad.render(rc);
			B.colorHUDMaterialBackend.unbind(null,rc);
			FormatSettings settings = {flowType:FlowType.left, scale:hudScaling, maxWidth:hudScaling*(maxWidth+0.01f)}; // (the same lines)
			auto textPos=boxPosition+Vector3f(3.0f*hudScaling,2.0f*hudScaling);
			bindFont(font,rc);
			if(lineColors){
				foreach(i,line;enumerate(text.splitter('\n'))){
					setFontColor(font,lineColors[min(i,$-1)]); // (a localized text can have more lines)
					drawText(font,line,textPos.x,textPos.y+i*hudScaling*font.lineHeight,settings,info,rc);
				}
			}else{
				setFontColor(font,Color4f(1.0f,1.0f,1.0f,1.0f));
				drawText(font,text,textPos.x,textPos.y,settings,info,rc);
			}
			unbindFont(font,rc);
		});
	}

	enum topLeftPartHeight=36; // (the status label at the top left, renderHudPart)
	void renderFPS(ref RenderInfo!B info,B.RenderContext rc){
		if(!info.fpsVisible) return;
		import std.format: sformat;
		char[32] buffer;
		auto text=sformat(buffer[],"%s fps",info.fps);
		auto font=SacFont!B.get(FontType.fndb);
		auto hudScaling=info.hudScaling;
		FormatSettings settings={flowType:FlowType.left, scale:hudScaling};
		auto textSize=font.getSize(text,settings);
		enum borderSize=16.0f;
		auto size=Vector2f((48.0f+2.0f*borderSize)*hudScaling,12.0f*hudScaling);
		auto upperLeft=Vector3f(4.0f*hudScaling,4.0f*hudScaling,0.0f);
		B.colorHUDMaterialBackend.bind(null,rc);
		B.colorHUDMaterialBackend.bindDiffuse(whiteTexture);
		B.colorHUDMaterialBackend.setColor(Color4f(0.0f,0.0f,0.0f,0.68f));
		B.colorHUDMaterialBackend.setTransformationScaled(upperLeft,Quaternionf.identity(),Vector3f(size.x,size.y,0.0f),rc);
		quad.render(rc);
		B.colorHUDMaterialBackend.unbind(null,rc);
		auto textPos=upperLeft+Vector3f((-4.0f-borderSize)*hudScaling+size.x-textSize.x,2.0f*hudScaling,0.0f);
		bindFont(font,rc);
		setFontColor(font,Color4f(1.0f,1.0f,1.0f,1.0f));
		drawText(font,text,textPos.x,textPos.y,settings,info,rc);
		unbindFont(font,rc);
	}

	void renderFrameNumber(ref RenderInfo!B info,B.RenderContext rc){
		if(info.frame<0) return;
		import std.format: sformat;
		char[32] buffer;
		auto text=sformat(buffer[],"frame %s",info.frame);
		auto font=SacFont!B.get(FontType.fndb);
		auto hudScaling=info.hudScaling;
		FormatSettings settings={flowType:FlowType.left, scale:hudScaling};
		auto textSize=font.getSize(text,settings);
		enum borderSize=8.0f;
		auto size=Vector2f(max(80.0f*hudScaling,textSize.x+2.0f*borderSize*hudScaling),12.0f*hudScaling);
		auto upperLeft=Vector3f((info.fpsVisible?88.0f:4.0f)*hudScaling,4.0f*hudScaling,0.0f); // to the right of the FPS box
		B.colorHUDMaterialBackend.bind(null,rc);
		B.colorHUDMaterialBackend.bindDiffuse(whiteTexture);
		B.colorHUDMaterialBackend.setColor(Color4f(0.0f,0.0f,0.0f,0.68f));
		B.colorHUDMaterialBackend.setTransformationScaled(upperLeft,Quaternionf.identity(),Vector3f(size.x,size.y,0.0f),rc);
		quad.render(rc);
		B.colorHUDMaterialBackend.unbind(null,rc);
		auto textPos=upperLeft+Vector3f(borderSize*hudScaling,2.0f*hudScaling,0.0f);
		bindFont(font,rc);
		setFontColor(font,Color4f(1.0f,1.0f,1.0f,1.0f));
		drawText(font,text,textPos.x,textPos.y,settings,info,rc);
		unbindFont(font,rc);
	}

	// position, speed and buttons of a replay (see ReplayBar)
	void renderReplayBar(ref RenderInfo!B info,B.RenderContext rc){
		if(!info.replayBar.visible) return;
		auto upperLeft=ReplayBar.position(info);
		renderHudPart(upperLeft,ReplayBar.width,ReplayBar.height,info,rc,(ref RenderInfo!B info,B.RenderContext rc){
			auto scaling=info.hudScaling;
			auto origin=hudPart.active?Vector2f(0.0f,0.0f):upperLeft;
			auto bar=&info.replayBar;
			alias Bar=ReplayBar;
			B.colorHUDMaterialBackend.bind(null,rc);
			B.colorHUDMaterialBackend.bindDiffuse(whiteTexture);
			void rectangle(float x,float y,float width,float height){
				B.colorHUDMaterialBackend.setTransformationScaled(Vector3f(origin.x+scaling*x,origin.y+scaling*y,0.0f),Quaternionf.identity(),Vector3f(scaling*width,scaling*height,0.0f),rc);
				quad.render(rc);
			}
			auto black=Color4f(0.0f,0.0f,0.0f,0.68f), grey=Color4f(1.0f,1.0f,1.0f,0.25f), white=Color4f(1.0f,1.0f,1.0f,1.0f), gold=Color4f(1.0f,0.8f,0.3f,1.0f), blue=Color4f(0.35f,0.6f,0.9f,0.75f);
			B.colorHUDMaterialBackend.setColor(black);
			rectangle(0,0,Bar.width,Bar.height);
			B.colorHUDMaterialBackend.setColor(grey);
			rectangle(Bar.timelineLeft,Bar.timelineTop,Bar.timelineWidth,Bar.timelineHeight);
			float progress(int frame){ return bar.lastFrame?float(frame)/bar.lastFrame:0.0f; }
			B.colorHUDMaterialBackend.setColor(blue);
			foreach(ref part;bar.buffered[0..bar.numBuffered])
				rectangle(Bar.timelineLeft+progress(part[0])*Bar.timelineWidth,Bar.timelineTop,(progress(part[1])-progress(part[0]))*Bar.timelineWidth,Bar.timelineHeight);
			B.colorHUDMaterialBackend.setColor(gold);
			rectangle(Bar.timelineLeft,Bar.timelineTop,progress(bar.shownFrame)*Bar.timelineWidth,Bar.timelineHeight);
			B.colorHUDMaterialBackend.setColor(white);
			rectangle(Bar.timelineLeft+progress(bar.frame)*Bar.timelineWidth-1.0f,Bar.timelineTop-1,2,Bar.timelineHeight+2);
			void triangle(float x,float y,bool left){ // (5x8, of rectangles)
				foreach(i;0..8){
					auto width=5.0f*(1.0f-abs(i-3.5f)/4.0f)+0.5f;
					rectangle(left?x+5.0f-width:x,y+i,width,1);
				}
			}
			foreach(button;Bar.buttons){
				auto active=button==ReplayButton.pause?bar.paused:!bar.paused&&button==(bar.backwards?ReplayButton.playBackwards:ReplayButton.play);
				auto left=Bar.left(button);
				if(bar.hovered==button){
					B.colorHUDMaterialBackend.setColor(grey);
					rectangle(left,Bar.buttonTop,Bar.buttonWidth,Bar.buttonHeight);
				}
				B.colorHUDMaterialBackend.setColor(active?gold:white);
				auto x=left+5.0f, y=Bar.buttonTop+3.0f;
				switch(button) with(ReplayButton){
					case back: triangle(x-3,y,true); triangle(x+3,y,true); break;
					case playBackwards: triangle(x,y,true); break;
					case pause: rectangle(x,y,2,8); rectangle(x+3,y,2,8); break;
					case play: triangle(x,y,false); break;
					case forward: triangle(x-3,y,false); triangle(x+3,y,false); break;
					case slower: rectangle(x,y+3.5f,5,1); break;
					case faster: rectangle(x,y+3.5f,5,1); rectangle(x+2,y+1.5f,1,5); break;
					default: break;
				}
			}
			B.colorHUDMaterialBackend.unbind(null,rc);
			import std.format: sformat;
			auto font=SacFont!B.get(FontType.fnwt);
			FormatSettings settings={flowType:FlowType.left, scale:scaling};
			bindFont(font,rc);
			setFontColor(font,white);
			void text(scope const(char)[] text,float x,float alignment){ // (alignment: 0 left, 1 right)
				auto width=font.getSize(text,settings).x;
				drawText(font,text,origin.x+scaling*x-alignment*width,origin.y+scaling*(Bar.buttonTop+2.0f),settings,info,rc);
			}
			char[32] buffer;
			static int minutes(int frame){ return frame/(60*updateFPS); }
			static int seconds(int frame){ return frame/updateFPS%60; }
			if(bar.seekProgress<1.0f) text(translated("Buffering... %s%",cast(int)(100.0f*bar.seekProgress)),Bar.timelineLeft,0.0f);
			else text(sformat(buffer[],"%d:%02d / %d:%02d",minutes(bar.frame),seconds(bar.frame),minutes(bar.lastFrame),seconds(bar.lastFrame)),Bar.timelineLeft,0.0f);
			auto speed=bar.backwards?-bar.speed:bar.speed;
			text(sformat(buffer[],"%gx",speed),Bar.slowerLeft+Bar.buttonWidth+0.5f*Bar.speedWidth,0.5f);
			text(sformat(buffer[],"%d",bar.frame),Bar.width-Bar.timelineLeft,1.0f);
			unbindFont(font,rc);
		});
	}

	void renderStatusLabel(ref RenderInfo!B info,B.RenderContext rc){
		if(!info.statusLabel.length) return;
		if(pixelPerfectForms&&!hudPart.active){
			renderHudPart(Vector2f(0.0f,0.0f),cast(int)ceil(info.width/info.hudScaling),topLeftPartHeight,info,rc,(ref RenderInfo!B info,B.RenderContext rc){ renderStatusLabel(info,rc); });
			return;
		}
		auto font=SacFont!B.get(FontType.fndb);
		auto hudScaling=info.hudScaling;
		FormatSettings settings={flowType:FlowType.left, scale:hudScaling};
		auto textSize=font.getSize(info.statusLabel,settings);
		enum borderSize=8.0f;
		auto size=Vector2f(textSize.x+2.0f*borderSize*hudScaling,12.0f*hudScaling);
		auto upperLeft=Vector3f(4.0f*hudScaling,(info.fpsVisible||info.frame>=0?20.0f:4.0f)*hudScaling,0.0f); // below the FPS box and the frame number
		B.colorHUDMaterialBackend.bind(null,rc);
		B.colorHUDMaterialBackend.bindDiffuse(whiteTexture);
		B.colorHUDMaterialBackend.setColor(Color4f(0.0f,0.0f,0.0f,0.68f));
		B.colorHUDMaterialBackend.setTransformationScaled(upperLeft,Quaternionf.identity(),Vector3f(size.x,size.y,0.0f),rc);
		quad.render(rc);
		B.colorHUDMaterialBackend.unbind(null,rc);
		auto textPos=upperLeft+Vector3f(borderSize*hudScaling,2.0f*hudScaling,0.0f);
		bindFont(font,rc);
		setFontColor(font,Color4f(1.0f,1.0f,1.0f,1.0f));
		drawText(font,info.statusLabel,textPos.x,textPos.y,settings,info,rc);
		unbindFont(font,rc);
	}

	// text split into lines at \n and between words to fit into width (form units), each line centered
	// text broken into lines at '\n' and between words to fit into width, each line centered horizontally, and the lines centered vertically within height (as the original does for the loading screen description)
	void drawCenteredText(SacFont!B font,const(char)[] text,float left,float top,float width,float height,float scale,ref RenderInfo!B info,B.RenderContext rc){
		auto numLines=countLines(font,text,width);
		FormatSettings settings={flowType:FlowType.left,scale:scale};
		auto y=top+0.5f*scale*max(0.0f,height-numLines*font.lineHeight);
		wrapLines(font,text,width,(const(char)[] line){
			auto lineWidth=font.getTextWidth(line);
			drawText(font,line,left+0.5f*scale*(width-lineWidth),y,settings,info,rc);
			y+=scale*font.lineHeight;
		});
	}
	// text broken into lines at '\n' and between words to fit into width (a single word that is too long is broken between letters)
	static void wrapLines(SacFont!B font,const(char)[] text,float width,scope void delegate(const(char)[] line) sink){
		void line(const(char)[] l){
			while(l.length&&l[$-1]==' ') l=l[0..$-1];
			sink(l);
		}
		foreach(paragraph;text.splitter('\n')){
			size_t lineStart=0,lineEnd=size_t.max;
			for(size_t wordStart=0;;){
				while(wordStart<paragraph.length&&paragraph[wordStart]==' ') wordStart++;
				auto wordEnd=wordStart;
				while(wordEnd<paragraph.length&&paragraph[wordEnd]!=' ') wordEnd++;
				bool firstWord=lineEnd==size_t.max;
				if(!firstWord&&font.getTextWidth(paragraph[lineStart..wordEnd])>width){
					line(paragraph[lineStart..lineEnd]);
					lineStart=wordStart;
					firstWord=true;
				}
				if(firstWord){
					import std.utf: decode;
					float wordWidth=0.0f;
					for(size_t i=lineStart;i<wordEnd;){
						auto next=i;
						auto letterWidth=font.getCharWidth(decode(paragraph,next));
						if(i>lineStart&&wordWidth+letterWidth>width){
							line(paragraph[lineStart..i]);
							lineStart=i;
							wordWidth=0.0f;
						}
						wordWidth+=letterWidth;
						i=next;
					}
				}
				lineEnd=wordEnd;
				if(wordEnd>=paragraph.length){
					line(paragraph[lineStart..$]);
					break;
				}
				wordStart=wordEnd;
			}
		}
	}
	static int countLines(SacFont!B font,const(char)[] text,float width){
		int n=0;
		wrapLines(font,text,width,(const(char)[] line){ n++; });
		return n;
	}

	// loading screen as in the original (form igam): map picture, map description and loading progress
	// scaled to the screen height (as the original at 640x480); the form is widened so that the main bar spans the screen
	enum loadingScreenFormHeight=480, loadingScreenFormWidth=640;
	SacFormState!B loadingScreenForm;
	int loadingScreenFormWidth_=0; // (width the form instance was made for)
	string loadingScreenContentsFolder=null; // (map folder the picture and text below were loaded for)
	bool loadingScreenContentsLoaded=false;
	B.Texture loadingScreenPicture;
	string loadingScreenDescription;
	void updateLoadingScreenContents(string mapFolder){
		if(loadingScreenContentsLoaded&&loadingScreenContentsFolder==mapFolder) return;
		import loading;
		loadingScreenContentsLoaded=true;
		loadingScreenContentsFolder=mapFolder;
		loadingScreenPicture=null;
		loadingScreenDescription=null;
		try{
			import dlib.image: image;
			int width=loadingScreenPictureSize,height=loadingScreenPictureSize;
			auto rgb=loadingScreenPictureRGB(mapFolder);
			if(!rgb){
				if(auto filename=defaultLoadingScreenPicture()) rgb=loadTGARGB(filename,width,height);
				else stderr.writeln("warning: no loading screen picture (map has no LIMG and data/defaultmap.tga was not found)");
			}
			if(rgb){
				auto picture=image(width,height,3);
				picture.data[]=rgb[];
				loadingScreenPicture=B.makeInterfaceTexture(picture,false);
			}
		}catch(Exception e){
			stderr.writeln("warning: failed to load loading screen picture (",e.msg,")");
		}
		try loadingScreenDescription=loadingScreenText(mapFolder);
		catch(Exception e){}
	}
	// covers the game screen while the game state is built (forms are still drawn on top)
	void renderGameBlackout(ref RenderInfo!B info,B.RenderContext rc){
		auto amount=info.gameBlackedOut?1.0f:info.startFade;
		if(!(amount>0.0f)||info.loadingScreenVisible) return;
		B.colorHUDMaterialBackend.bind(null,rc);
		B.colorHUDMaterialBackend.bindDiffuse(whiteTexture);
		B.colorHUDMaterialBackend.setColor(Color4f(0.0f,0.0f,0.0f,amount));
		B.colorHUDMaterialBackend.setTransformationScaled(Vector3f(0.0f,0.0f,0.0f),Quaternionf.identity(),Vector3f(info.width,info.height,0.0f),rc);
		quad.render(rc);
		B.colorHUDMaterialBackend.setColor(Color4f(1.0f,1.0f,1.0f,1.0f));
		B.colorHUDMaterialBackend.unbind(null,rc);
	}
	// the moving tunnel of the original's menus (menutunnel.d), behind the forms
	MenuTunnel menuTunnel;
	B.MenuTunnelRenderer menuTunnelRenderer;
	B.Texture menuTunnelTexture;
	MonoTime menuTunnelTime;
	void renderMenuTunnel(ref RenderInfo!B info,B.RenderContext rc){
		if(!info.menuTunnelVisible){
			menuTunnelTime=MonoTime.init;
			return;
		}
		if(!menuTunnelRenderer){
			import txtr: loadTXTR;
			menuTunnelRenderer=B.makeMenuTunnelRenderer();
			menuTunnelTexture=B.makeInterfaceTexture(loadTXTR("extracted/main/MAIN.WAD!/titl.FLDR/tunl.TXTR"),false);
		}
		auto now=MonoTime.currTime;
		if(menuTunnelTime!=MonoTime.init) menuTunnel.advance((now-menuTunnelTime).total!"hnsecs"*1e-7f);
		menuTunnelTime=now;
		menuTunnelRenderer.draw(menuTunnel,menuTunnelTexture);
	}
	void renderLoadingScreen(ref RenderInfo!B info,B.RenderContext rc){
		if(!info.loadingScreenVisible) return;
		updateLoadingScreenContents(info.loadingMapFolder);
		auto scaling=min(cast(float)info.height/loadingScreenFormHeight,cast(float)info.width/loadingScreenFormWidth);
		auto formWidth=max(loadingScreenFormWidth,cast(int)(info.width/scaling));
		if(loadingScreenFormWidth_!=formWidth){
			loadingScreenForm=sacFormInstance!B(SacForm!B.loadingScreen(formWidth));
			loadingScreenFormWidth_=formWidth;
			foreach(ref element;loadingScreenForm.elements.data){
				// picture and description are drawn below, players' progress is shown in the synchronization form
				if(element.type.among(ElementType.picture,ElementType.text)||element.type==ElementType.progressbar&&element.id!="gorp")
					element.visible=false;
			}
		}
		foreach(ref element;loadingScreenForm.elements.data)
			if(element.type==ElementType.progressbar) element.progress=info.loadingProgress;
		auto offset=Vector3f(0.5f*(info.width-scaling*formWidth),0.5f*(info.height-scaling*loadingScreenFormHeight),0.0f);
		auto dx=(formWidth-loadingScreenFormWidth)/2; // (picture and description stay centered)
		B.colorHUDMaterialBackend.bind(null,rc);
		B.colorHUDMaterialBackend.bindDiffuse(whiteTexture);
		B.colorHUDMaterialBackend.setColor(Color4f(0.0f,0.0f,0.0f,1.0f));
		B.colorHUDMaterialBackend.setTransformationScaled(Vector3f(0.0f,0.0f,0.0f),Quaternionf.identity(),Vector3f(info.width,info.height,0.0f),rc);
		quad.render(rc);
		B.colorHUDMaterialBackend.setColor(Color4f(1.0f,1.0f,1.0f,1.0f));
		if(loadingScreenPicture){ // (elements 1gmi-4gmi: 384x384 at (16,16))
			B.colorHUDMaterialBackend.bindDiffuse(loadingScreenPicture);
			B.colorHUDMaterialBackend.setTransformationScaled(offset+scaling*Vector3f(16.0f+dx,16.0f,0.0f),Quaternionf.identity(),Vector3f(384.0f*scaling,384.0f*scaling,0.0f),rc);
			quad.render(rc);
		}
		renderForm(loadingScreenForm,0,info,rc,false,Vector3f(0.0f,0.0f,0.0f),scaling);
		B.colorHUDMaterialBackend.unbind(null,rc);
		if(loadingScreenDescription.length){ // (element rtni: 224x180 at (408,16), ElementFlags.largeText: fn12, text centered in the box)
			auto font=formSacFont!B(FormFont.largeTitle);
			bindFont(font,rc);
			setFontColor(font,Color4f(1.0f,1.0f,1.0f,1.0f));
			drawCenteredText(font,loadingScreenDescription,offset.x+scaling*(408.0f+dx),offset.y+scaling*16.0f,224.0f,180.0f,scaling,info,rc);
			unbindFont(font,rc);
		}
	}

	// players' loading progress before the game starts (form cnys, enlarged to one row of name and bar per slot)
	SacFormState!B synchronizationForm;
	int synchronizationFormRows=-1;
	void renderSynchronizationForm(ref RenderInfo!B info,B.RenderContext rc){
		auto rows=info.synchronizationRows.data;
		if(!rows.length) return;
		auto sacForm=SacForm!B.synchronization(to!int(rows.length));
		if(synchronizationFormRows!=rows.length){
			synchronizationForm=sacFormInstance!B(sacForm);
			synchronizationFormRows=to!int(rows.length);
		}
		foreach(ref element;synchronizationForm.elements.data){
			auto index=SacForm!B.synchronizationRowIndex(element.id[0]);
			if(index<0||element.id=="cnys") continue;
			bool hasRow=index<rows.length;
			if(element.type==ElementType.text&&element.id[1..4]=="man"){
				element.visible=hasRow;
				auto name=hasRow?rows[index].name:null;
				if(element.textInput.data!=name){
					element.textInput.length=0;
					foreach(char c;name) element.textInput~=c;
					element.textStart=0;
					element.textEnd=to!int(element.textInput.length);
				}
			}else if(element.type==ElementType.progressbar){
				element.visible=hasRow;
				element.progress=hasRow?rows[index].progress:0.0f;
			}
		}
		B.colorHUDMaterialBackend.bind(null,rc);
		B.colorHUDMaterialBackend.setColor(Color4f(1.0f,1.0f,1.0f,1.0f));
		renderForm(synchronizationForm,0,info,rc,false);
		B.colorHUDMaterialBackend.unbind(null,rc);
	}

	// progress bar before the synchronized game start: standard loading form (title "Loading"),
	// while the players resynchronize: npws ("Network resynch", without its button, the game menu remains available)
	SacFormState!B startCountdownForm, resynchForm;
	bool progressFormsLoaded=false;
	void renderNetworkProgress(ref RenderInfo!B info,B.RenderContext rc){
		import std.math: isNaN;
		bool resynching=!isNaN(info.resynchProgress);
		auto progress=resynching?info.resynchProgress:info.startCountdownProgress;
		if(isNaN(progress)) return;
		if(!progressFormsLoaded){
			startCountdownForm=sacFormInstance!B("grpl");
			resynchForm=sacFormInstance!B("swpn");
			foreach(ref element;resynchForm.elements.data)
				if(element.type==ElementType.button) element.visible=false;
			progressFormsLoaded=true;
		}
		void render(ref SacFormState!B form){
			foreach(ref element;form.elements.data)
				if(element.type==ElementType.progressbar) element.progress=progress;
			B.colorHUDMaterialBackend.bind(null,rc);
			B.colorHUDMaterialBackend.setColor(Color4f(1.0f,1.0f,1.0f,1.0f));
			renderForm(form,0,info,rc,false);
			B.colorHUDMaterialBackend.unbind(null,rc);
		}
		if(resynching) render(resynchForm);
		else render(startCountdownForm);
	}

	void renderMouseoverBox(int cursorSize,ObjectState!B state,scope SacFormState!B[] forms,ref RenderInfo!B info,B.RenderContext rc){
		auto target=info.mouse.target;
		static bool requiresDelay(TargetType type){
			final switch(type) with(TargetType){
				case none,terrain,creatureTab,spellTab,structureTab,spell: return false;
				case creature,building,soul,ability,xmenu,soulStat,manaStat,healthStat,formElement: return true;
			}
		}
		if(requiresDelay(target.type)&&info.mouse.targetUpdateFrame+info.mouse.mouseoverBoxDelay>info.mouse.frame)
			return;
		char[4096] buffer='\0';
		auto buf=buffer[];
		import nttData: texts;
		import text_: formatText;
		final switch(target.type){
			case TargetType.none, TargetType.terrain: break;
			case TargetType.creature, TargetType.building:
				if(!target.id||!state) break;
				static struct NTTInfo{
					bool valid=false;
					B.Texture icon=null;
					string name=null;
					string sideName=null;
					float relativeHealth;
					bool dead=false;
					int foesKilled=-1;
					int foesGibbed=-1;
					int foesDipped=-1;
					int soulsDipped=-1;
					float damageDealt=0.0f;
					float amountHealed=0.0f;
					int level=-1;
					float relativeXP;
				}
				auto getNTTInfo(int id){
					if(target.type==TargetType.creature){
						return state.movingObjectReadById!((ref objects,i,renderSide){
							auto icon=objects.sacObject.icon;
							auto name=objects.sacObject.name;
							string sideName=null;
							int level=-1;
							float relativeHealth=objects.health(i)/objects.creatureStatss[i].maxHealth;
							auto relativeXP=float.init;
							bool dead=objects.isDead(i);
							auto foesKilled=-1;
							auto foesGibbed=-1;
							auto foesDipped=-1;
							auto soulsDipped=-1;
							float damageDealt=float.nan;
							float amountHealed=float.nan;
							if(auto wiz=objects.isWizard(i)?state.getWizard(objects.ids[i]):null){
								name=shownName(*wiz,objects.sacObject);
								sideName=null;
								if(objects.sides[i]==renderSide){
									foesKilled=wiz.wizardStatistics.foesKilled;
									foesGibbed=wiz.wizardStatistics.foesGibbed;
									foesDipped=wiz.wizardStatistics.foesDipped;
									soulsDipped=wiz.wizardStatistics.soulsDipped;
									damageDealt=wiz.wizardStatistics.damageDealt;
									amountHealed=wiz.wizardStatistics.amountHealed;
									enforce(globalMinLevel<=wiz.level&&wiz.level<=globalMaxLevel);
									relativeXP=max(0.0f,min(wiz.experience/xpForLevel[wiz.level+1],1.0f));
								}
								level=wiz.level;
							}else{
								sideName=getShownSideName(objects.sides[i],state);
								if(objects.sides[i]==renderSide){
									foesKilled=objects.creatureStatisticss[i].foesKilled;
									foesGibbed=objects.creatureStatisticss[i].foesGibbed;
								}
							}
							return NTTInfo(true,icon,name,sideName,relativeHealth,dead,foesKilled,foesGibbed,foesDipped,soulsDipped,damageDealt,amountHealed,level,relativeXP);
						},()=>NTTInfo.init)(id,info.renderSide);
					}else if(target.type==TargetType.building){
						return state.staticObjectReadById!((ref objects,i,state){
							return state.buildingById!((ref bldg,sacObject,state){
								auto icon=sacObject.icon;
								auto name=sacObject.name;
								if(!icon) icon=bldg.sacBuilding.icon;
								if(!name.length) name=bldg.sacBuilding.name;
								string sideName=getShownSideName(bldg.side,state);
								float relativeHealth=bldg.health/bldg.maxHealth(state);
								if(isNaN(relativeHealth) && !name.length)
									return NTTInfo.init;
								return NTTInfo(true,icon,name,sideName,relativeHealth);
							},()=>NTTInfo.init)(objects.buildingIds[i],objects.sacObject,state);
						},()=>NTTInfo.init)(id,state);
					}else assert(0);
				}
				auto nttInfo=getNTTInfo(target.id);
				if(!nttInfo.valid) break;
				if(nttInfo.dead){
					buf.formatText(texts.get("proc","%s's corpse."),nttInfo.name);
					renderMouseoverText(buffer[0..buf.ptr-buffer.ptr],cursorSize,info,rc);
					break;
				}
				bool renderHealth=!isNaN(nttInfo.relativeHealth);
				bool renderXP=!isNaN(nttInfo.relativeXP);
				auto hudScaling=info.hudScaling;
				auto cursor=Vector3f(info.mouse.x, info.mouse.y, 0.0f);
				auto boxScale=Vector3f(220*hudScaling,(renderXP?103:renderHealth?(nttInfo.icon?70:56):40)*hudScaling, 0.0f);
				auto offset=Vector3f(cursorSize==-1?16*hudScaling:0.5f*cursorSize,(renderXP?-44:renderHealth?(nttInfo.icon?-27:-20):-12)*hudScaling, 0.0f);
				if(info.mouse.x+offset.x+boxScale.x>info.width) offset.x=-boxScale.x;
				auto upperLeft=cursor+offset;
				upperLeft.y=min(upperLeft.y,info.height-boxScale.y);
				upperLeft.y=max(upperLeft.y,0.0f);
				B.colorHUDMaterialBackend.bind(null,rc);
				B.colorHUDMaterialBackend.bindDiffuse(whiteTexture);
				B.colorHUDMaterialBackend.setColor(Color4f(0.0f,0.0f,0.0f,0.68f));
				B.colorHUDMaterialBackend.setTransformationScaled(upperLeft,Quaternionf.identity(),boxScale,rc);
				quad.render(rc);
				B.colorHUDMaterialBackend.setColor(Color4f(1.0f,1.0f,1.0f,1.0f));
				if(nttInfo.icon){
					B.colorHUDMaterialBackend.bindDiffuse(nttInfo.icon);
					auto iconPos=upperLeft+Vector3f(3.0f*hudScaling,3.0f*hudScaling,0.0f);
					auto iconScale=Vector3f(32*hudScaling,32.0f*hudScaling,0.0f);
					B.colorHUDMaterialBackend.setTransformationScaled(iconPos,Quaternionf.identity(),iconScale,rc);
					quad.render(rc);
				}
				B.colorHUDMaterialBackend.unbind(null,rc);

				auto font=SacFont!B.get(FontType.fnwt);
				/+B.colorHUDMaterialBackend.bind(null,rc);
				B.colorHUDMaterialBackend.bindDiffuse(font.texture);+/
				if(nttInfo.sideName.length){ // (0x45f904: some languages have the other order, e.g. German "%s von %s")
					if(auto text="WfoN" in texts) buf.formatText(*text,nttInfo.name,nttInfo.sideName);
					else buf.formatText(texts.get("NfoW","%s's %s"),nttInfo.sideName,nttInfo.name);
				}else buf.formatText("%s",nttInfo.name);
				if(nttInfo.level!=-1) buf.formatText("\n"), buf.formatText(texts.get("#lvl","Level %d"),nttInfo.level);
				if(nttInfo.foesKilled!=-1) buf.formatText("\n"), buf.formatText(texts.get("likn","Foes killed: %d"),nttInfo.foesKilled);
				if(nttInfo.foesGibbed!=-1) buf.formatText("\n"), buf.formatText(texts.get("bign","Foes gibbed: %d"),nttInfo.foesGibbed);
				//if(nttInfo.foesDipped!=-1) buf.formattedWrite!"\nFoes dipped: %d"(nttInfo.foesDipped);
				//if(nttInfo.foesDipped!=-1) buf.formattedWrite!"\nSouls dipped: %d"(nttInfo.soulsDipped);
				//if(!isNaN(nttInfo.damageDealt)) buf.formattedWrite!"\nDamage dealt: %d"(cast(int)nttInfo.damageDealt);
				//if(!isNaN(nttInfo.amountHealed)) buf.formattedWrite!"\nAmount healed: %d"(cast(int)nttInfo.amountHealed);
				auto text=buffer[0..buf.ptr-buffer.ptr];
				FormatSettings settings = {flowType:FlowType.left, scale:hudScaling};
				auto infoPos=upperLeft+Vector3f((3.0f+32.0f+4.0f)*hudScaling,2.0f*hudScaling,0.0f);
				/+void drawLetter(dchar c,B.SubQuad mesh,float x,float y,float width,float height){
					B.colorHUDMaterialBackend.setTransformationScaled(Vector3f(x,y,0.0f),Quaternionf.identity(),Vector3f(width,height,0.0f),rc);
					mesh.render(rc);
				}
				font.write!drawLetter(text,infoPos.x,infoPos.y,settings);+/
				bindFont(font,rc);
				setFontColor(font,Color4f(1.0f,1.0f,1.0f,1.0f));
				drawText(font,text,infoPos.x,infoPos.y,settings,info,rc);
				if(renderXP){
					auto xpPos=upperLeft+Vector3f(9*hudScaling,75*hudScaling);
					//font.write!drawLetter("Experience:",xpPos.x,xpPos.y,settings);
					drawText(font,texts.get("pxeu","Experience:"),xpPos.x,xpPos.y,settings,info,rc);
				}
				unbindFont(font,rc);
				void renderStatBar(Vector3f position,Vector3f maxScaling,float endScaling,float emptyScaling,float relativeSize){
					auto rotation=rotationQuaternion(Axis.z,-pi!float/2);
					auto emptyOffset=0.5f*(maxScaling.x-emptyScaling);
					auto emptyPosition=position+rotate(rotation,Vector3f(emptyOffset,maxScaling.y*relativeSize+endScaling,0.0f));
					auto fullEmptyScaling=Vector3f(emptyScaling,maxScaling.y*(1.0f-relativeSize),0.0f);
					auto scaling=Vector3f(maxScaling.x,maxScaling.y*relativeSize,0.0f);
					auto topPosition=position+rotate(rotation,Vector3f(0.0f,-endScaling,0.0f));
					auto topScaling=Vector3f(maxScaling.x,endScaling,0.0f);
					auto bottomPosition=position+rotate(rotation,Vector3f(0.0f,scaling.y,0.0f));
					auto bottomScaling=Vector3f(maxScaling.x,endScaling,0.0f);

					B.Material empty=sacHud.manaTopMaterial;
					B.Material[3] materials=[sacHud.healthTopMaterial,sacHud.healthMaterial,sacHud.healthBottomMaterial];
					Vector3f[3] positions=[topPosition,position,bottomPosition];
					Vector3f[3] scalings=[topScaling,scaling,bottomScaling];
					assert(empty.backend is B.colorHUDMaterialBackend);
					B.colorHUDMaterialBackend.bind(null,rc);
					B.disableCulling();
					B.colorHUDMaterialBackend.bindDiffuse(sacHud.mana[0]);
					B.colorHUDMaterialBackend.setColor(Color4f(0.25f,0.75f,1.5f,1.0f)); // TODO: alpha gradient
					B.colorHUDMaterialBackend.setTransformationScaled(emptyPosition, rotation, fullEmptyScaling, rc);
					quad.render(rc);
					B.enableCulling();
					B.colorHUDMaterialBackend.unbind(null,rc);
					static foreach(i;0..3){
						materials[i].bind(rc);
						B.disableCulling();
						materials[i].backend.setTransformationScaled(positions[i], rotation, scalings[i], rc);
						quad.render(rc);
						B.enableCulling();
						materials[i].unbind(rc);
					}
				}
				if(renderHealth){
					auto healthBarOffset=Vector3f(11*hudScaling,(nttInfo.icon?49:41)*hudScaling,0.0f);
					auto healthBarScaling=Vector3f(-11*hudScaling,boxScale.x-2*11*hudScaling,0.0f);
					renderStatBar(upperLeft+healthBarOffset,healthBarScaling,2*hudScaling,-(5+2)*hudScaling,nttInfo.relativeHealth);
				}
				if(renderXP){
					auto xpBarOffset=Vector3f(11*hudScaling,89*hudScaling,0.0f);
					auto xpBarScaling=Vector3f(-7*hudScaling,boxScale.x-2*11*hudScaling,0.0f);
					renderStatBar(upperLeft+xpBarOffset,xpBarScaling,2*hudScaling,-(3+2)*hudScaling,nttInfo.relativeXP);
				}
				break;
			case TargetType.soul:
				if(!state) break;
				final switch(color(info.mouse.target.id,info.renderSide,state)){
					case SoulColor.blue:
						renderMouseoverText(texts.get("RIPS","Soul"),cursorSize,info,rc);
						break;
					case SoulColor.red:
						renderMouseoverText(texts.get("rips","Heathen soul\nConvert this."),cursorSize,info,rc,-6);
						break;
					case SoulColor.green:
						if(!sacGreenSoul) goto case SoulColor.red;
						renderMouseoverText(translated("Allied soul"),cursorSize,info,rc,-6);
						break;
				}
				break;
			case TargetType.creatureTab:
				renderMouseoverText(texts.get("8rcS","Creation spells"),cursorSize,info,rc);
				break;
			case TargetType.spellTab:
				renderMouseoverText(texts.get("gamS","Spells"),cursorSize,info,rc);
				break;
			case TargetType.structureTab:
				renderMouseoverText(texts.get("rtsS","Structure spells"),cursorSize,info,rc);
				break;
			case TargetType.spell:
				if(!state) break;
				auto wizard=state.getWizard(info.camera.target);
				if(!wizard) break;
				auto availableMana=state.movingObjectReadById!((ref objects,i)=>objects.creatureStatss[i].mana,()=>float.init)(info.camera.target);
				if(isNaN(availableMana)) break;
				auto availableSouls=wizard.souls;
				auto targetSpell=info.mouse.targetSpell;
				if(!targetSpell||!targetSpell.name.length) break;
				auto mana=targetSpell.manaCost;
				auto souls=targetSpell.soulCost;
				int yoffset=-6;
				auto red=Color4f(1.0f,0.0f,0.0f,1.0f);
				Color4f[3] lineColors=Color4f(1.0f,1.0f,1.0f,1.0);
				buf.formatText("%s\n",targetSpell.name);
				buf.formatText(texts.get("tsoc","Mana: %d/%d"),cast(int)floor(mana),cast(int)floor(availableMana));
				int numLines=2;
				bool manaRed=availableMana<mana;
				if(manaRed) lineColors[1]=red;
				if(targetSpell.type==SpellType.creature){
					buf.formatText("\n");
					buf.formatText(texts.get("qrps","Souls: %d"),souls);
					numLines++;
					bool soulsRed=availableSouls<souls;
					if(soulsRed) lineColors[2]=red;
					yoffset=-12;
				}
				renderMouseoverText(buffer[0..buf.ptr-buffer.ptr],cursorSize,info,rc,yoffset,lineColors[0..numLines]);
				break;
			case TargetType.ability:
				auto targetSpell=info.mouse.targetSpell;
				if(!targetSpell||!targetSpell.name.length) break;
				renderMouseoverText(targetSpell.name,cursorSize,info,rc);
				break;
			case TargetType.xmenu:
				if(info.mouse.xmenuTargetId!="\0\0\0\0")
					renderMouseoverText(sacXmenu.get(info.mouse.xmenuTargetId).name,cursorSize,info,rc);
				break;
			case TargetType.soulStat:
				renderMouseoverText(texts.get("rabs","Soul counter"),cursorSize,info,rc);
				break;
			case TargetType.manaStat:
				renderMouseoverText(texts.get("rabm","Mana bar"),cursorSize,info,rc);
				break;
			case TargetType.healthStat:
				renderMouseoverText(texts.get("rabh","Health bar"),cursorSize,info,rc);
				break;
			case TargetType.formElement:
				auto mouseoverText=forms[target.formIndex].elements[target.elementIndex].mouseoverText;
				if(mouseoverText) renderMouseoverText(mouseoverText,cursorSize,info,rc);
				break;
		}
	}

	void renderText(ObjectState!B state,ref RenderInfo!B info,B.RenderContext rc){
		/+B.colorHUDMaterialBackend.bind(null,rc);
		B.colorHUDMaterialBackend.bindDiffuse(font.texture);
		void drawLetter(dchar c,B.SubQuad mesh,float x,float y,float width,float height){
			B.colorHUDMaterialBackend.setTransformationScaled(Vector3f(x,y,0.0f),Quaternionf.identity(),Vector3f(width,height,0.0f),rc);
			mesh.render(rc);
		}+/
		/*FormatSettings testSettings = {flowType: FlowType.left, scale: 2.0f*info.hudScaling, maxWidth: 0.5f*info.width};
		font.write!drawLetter("Test.",0.0f,0.0f,testSettings);*/
		// (the number of souls: renderSoulCount, drawn with the stats)
		static Array!char triggerBuffer;
		if(state&&B.scene){
			auto controller=B.scene.controller; // TODO: pass this in some other way?
			if(controller&&controller.network){
				triggerBuffer.length=0;
				controller.network.timeoutText((scope const(char)[] text){ foreach(c;text) triggerBuffer~=c; });
				if(triggerBuffer.length){
					auto font=SacFont!B.get(FontType.fnwt);
					bindFont(font,rc);
					setFontColor(font,Color4f(1.0f,1.0f,1.0f,1.0f));
					FormatSettings settings = {flowType:FlowType.left, scale:info.hudScaling};
					auto size=font.getSize(triggerBuffer.data,settings);
					auto offset=Vector2f(0.5f*(info.width-size.x),10*info.hudScaling);
					drawText(font,triggerBuffer.data,offset.x,offset.y,settings,info,rc);
					unbindFont(font,rc);
				}
			}
		}
		/+auto gameState=B.scene.state;
		auto controller=B.scene.controller;
		if(gameState&&controller&&controller.network){
			char[1024] buf=0;
			import std.format: formattedWrite;
			buf[].formattedWrite!"%s %s (%s)\n%s\n%s (%s)\n%s\n%s\n%s %s"(
				gameState.committedFrame,gameState.currentFrame,gameState.currentFrame-gameState.committedFrame,
				controller.network.committedFrame-gameState.committedFrame,
				controller.network.players.map!(x=>x.committedFrame),controller.network.players.map!(x=>x.committedFrame-gameState.committedFrame),
				controller.network.players.map!(x=>x.status),
				controller.network.players.map!(x=>x.ping.total!"msecs"),
				controller.network.pauseOnDrop, controller.network.settings.pauseOnDrop
			);
			auto font=SacFont!B.get(FontType.fn10);
			bindFont(font,rc);
			setFontColor(font,Color4f(1.0f,1.0f,1.0f,1.0f));
			import std.range,std.algorithm;
			auto text=buf[0..buf[].countUntil(0)];
			FormatSettings settings = {flowType:FlowType.left, scale:info.hudScaling};
			drawText(font,text,2,2,settings,info,rc);
			unbindFont(font,rc);
			//B.colorHUDMaterialBackend.unbind(null,rc);
		}+/
		triggerBuffer.length=0;
		triggerText((scope const(char)[] text){ foreach(c;text) triggerBuffer~=c; },state.trig,state);
		if(triggerBuffer.length){
			auto font=SacFont!B.get(FontType.fn10);
			bindFont(font,rc);
			setFontColor(font,Color4f(1.0f,1.0f,1.0f,1.0f));
			FormatSettings settings = {flowType:FlowType.left, scale:info.hudScaling};
			drawText(font,triggerBuffer.data,5*info.hudScaling,5*info.hudScaling,settings,info,rc);
			unbindFont(font,rc);
		}
	}

	void renderChatMessage(ref ChatMessage!B message,int yOffset,ref RenderInfo!B info,B.RenderContext rc){
		B.colorHUDMaterialBackend.bind(null,rc);
		B.colorHUDMaterialBackend.bindDiffuse(whiteTexture);
		B.colorHUDMaterialBackend.setColor(Color4f(0.0f,0.0f,0.0f,174.0f/255.0f));
		auto width=ChatMessage!B.boxWidth*info.hudScaling;
		auto pixelHeight=ChatMessage!B.additionalBoxHeight+message.textHeight;
		auto height=pixelHeight*info.hudScaling;
		auto offset=Vector3f(0.5f*(info.width-width),yOffset*info.hudScaling,0.0f);
		B.colorHUDMaterialBackend.setTransformationScaled(offset,Quaternionf.identity(),Vector3f(width,height,0.0f),rc);
		quad.render(rc);
		B.colorHUDMaterialBackend.unbind(null,rc);
		/+void drawLetter(dchar c,B.SubQuad mesh,float x,float y,float width,float height){
			B.colorHUDMaterialBackend.setTransformationScaled(Vector3f(x,y,0.0f),Quaternionf.identity(),Vector3f(width,height,0.0f),rc);
			mesh.render(rc);
		}+/
		auto titleFont=SacFont!B.get(FontType.fn12);
		auto titleSettings=FormatSettings(FlowType.left,info.hudScaling);
		auto titleSize=titleFont.getSize(message.content.title.data,titleSettings);
		auto titleOffset=Vector3f(0.5f*(info.width-titleSize.x),(yOffset+ChatMessage!B.titleOffset)*info.hudScaling,0.0f);
		//B.colorHUDMaterialBackend.bindDiffuse(titleFont.texture);
		//B.colorHUDMaterialBackend.setColor(Color4f(0.0f,1.0f,1.0f,1.0f));
		//titleFont.write!drawLetter(message.content.title.data,titleOffset.x,titleOffset.y,titleSettings);
		bindFont(titleFont,rc);
		setFontColor(titleFont,Color4f(0.0f,1.0f,1.0f,1.0f));
		drawText(titleFont,message.content.title.data,titleOffset.x,titleOffset.y,titleSettings,info,rc);
		unbindFont(titleFont,rc);
		auto font=SacFont!B.get(FontType.fn10);
		auto settings=FormatSettings(FlowType.left,info.hudScaling,ChatMessage!B.maxWidth*info.hudScaling);
		auto textSize=Vector2f(message.textWidth*info.hudScaling,message.textHeight*info.hudScaling);
		auto textOffset=Vector3f(floor(0.5f*(info.width-textSize.x)),floor((yOffset+ChatMessage!B.messageOffset)*info.hudScaling),0.0f); // TODO: should be a bit further to the left?
		//B.colorHUDMaterialBackend.bindDiffuse(font.texture);
		//B.colorHUDMaterialBackend.setColor(Color4f(1.0f,1.0f,1.0f,1.0f));
		//font.write!drawLetter(message.content.message.data,textOffset.x,textOffset.y,settings);
		bindFont(font,rc);
		setFontColor(font,Color4f(1.0f,1.0f,1.0f,1.0f));
		drawText(font,message.content.message.data,textOffset.x,textOffset.y,settings,info,rc);
		unbindFont(font,rc);
	}

	void renderChatMessages(ObjectState!B state,NetworkState!B networkState,ref RenderInfo!B info,B.RenderContext rc){
		int slot=info.renderSlot;
		auto replay=info.replay&&state;
		if(replay){
			if(state.frame<info.activeChatMessages.lastStateFrame) info.activeChatMessages.restart();
			info.activeChatMessages.lastStateFrame=state.frame;
		}
		auto frame=replay?state.frame:info.activeChatMessages.frame;
		foreach(fromNetwork;0..2){{
			if(!fromNetwork&&!state) continue;
			if(fromNetwork&&!networkState) continue;
			scope messages=(fromNetwork?networkState.chatMessages:state.obj.opaqueObjects.chatMessages).messages.data;
			info.activeChatMessages.chatMessageIndex[fromNetwork]=min(info.activeChatMessages.chatMessageIndex[fromNetwork],messages.length);
			// TODO: this may race a bit with game state updating in response to network
			for(;;++info.activeChatMessages.chatMessageIndex[fromNetwork]){
				auto i=info.activeChatMessages.chatMessageIndex[fromNetwork];
				if(i>=messages.length) break;
				if((!fromNetwork||replay)&&messages[i].startFrame>state.frame) break;
				if(replay&&messages[i].startFrame+messages[i].lifetime<=state.frame) continue;
				auto height=ChatMessage!B.additionalBoxHeight+messages[i].textHeight;
				if(messages[i].visibleToSlot(slot,state))
					info.activeChatMessages.add(i,height,ChatMessage!B.topOffset,ChatMessage!B.gapSize,!!fromNetwork,frame);
			}
		}}
		for(int i=0;i<info.activeChatMessages.messages.length;){
			auto fromNetwork=info.activeChatMessages.messages[i].fromNetwork;
			if(!fromNetwork&&!state){ i++; continue; }
			if(fromNetwork&&!networkState){ i++; continue; }
			auto index=info.activeChatMessages.messages[i].index;
			int messageFrame=info.activeChatMessages.messages[i].frame;
			scope messages=(fromNetwork?networkState.chatMessages:state.obj.opaqueObjects.chatMessages).messages.data;
			if(index<messages.length&&messages[index].visibleToSlot(slot,state)){
				auto currentOffset=info.activeChatMessages.messages[i].offset;
				renderChatMessage(messages[index],currentOffset,info,rc);
			}
			bool removed=false;
			if(index<messages.length){
				if(messageFrame+messages[index].lifetime<=frame||messages[index].startFrame+messages[index].lifetime<=state.frame){
					info.activeChatMessages.remove(i);
					removed=true;
				}
			}
			if(!removed) i++;
		}
	}

	/+void renderSacForm(SacForm!B sacForm,ObjectState!B state,ref RenderInfo!B info,B.RenderContext rc){
		B.colorHUDMaterialBackend.bind(null,rc);
		void doIt(SacForm!B sacForm,Vector3f offset,Quaternionf rotation,Vector3f scale){
			B.colorHUDMaterialBackend.setTransformationScaled(offset,rotation,scale,rc);
			//import sacfont,form;
			SacFont!B[FormFont.max+1] fonts;
			import std.traits: EnumMembers;
			foreach(formFont;EnumMembers!FormFont)
				fonts[formFont]=formSacFont!B(formFont);
			foreach(element,ref sacElement;sacForm.sacElements){
				auto active=sacElement.type==ElementType.form||sacElement.id==sacForm.default_; // TODO: fix
				// auto active=state.frame/60%2==1;
				foreach(i,ref part;sacElement.parts){
					B.colorHUDMaterialBackend.bindDiffuse(part.texture);
					if(i==0&&sacElement.type==ElementType.canvas){
						B.colorHUDMaterialBackend.setColor(Color4f(0.0f,0.0f,0.0f,1.0f));
						part.mesh[active].render(rc); // TODO: actually get correct canvas contents
						B.colorHUDMaterialBackend.setColor(Color4f(1.0f,1.0f,1.0f,1.0f));
					}else part.mesh[active].render(rc);
				}
				foreach(i,ref subForm;sacElement.subForms){
					doIt(subForm.form,offset+Vector3f(subForm.offset.x*scale.x,subForm.offset.y*scale.y,0.0f),rotation,scale);
				}
				foreach(ref text;sacElement.texts){
					B.colorHUDMaterialBackend.unbind(null,rc);
					auto font=fonts[text.font];
					auto settings=FormatSettings(FlowType.left,scale.x);
					/+B.colorHUDMaterialBackend.bindDiffuse(font.texture);
					void drawLetter(dchar c,B.SubQuad mesh,float x,float y,float width,float height){
						B.colorHUDMaterialBackend.setTransformationScaled(Vector3f(x,y,0.0f),Quaternionf.identity(),Vector3f(width,height,0.0f),rc);
						mesh.render(rc);
					}
					font.write!drawLetter(text.text,offset.x+text.position.x*scale.x,offset.y+text.position.y*scale.y,settings);+/
					bindFont(font,rc);
					setFontColor(font,Color4f(1.0f,1.0f,1.0f,1.0f));
					drawText(font,text.text,offset.x+text.position.x*scale.x,offset.y+text.position.y*scale.y,settings,info,rc);
					unbindFont(font,rc);
					B.colorHUDMaterialBackend.bind(null,rc);
				}
				if(sacElement.subForms.length||sacElement.texts.length){
					B.colorHUDMaterialBackend.setTransformationScaled(offset,rotation,scale,rc);
				}
			}
		}
		auto offset=Vector3f(0.5f*(info.width-info.hudScaling*sacForm.width),0.5f*(info.height-info.hudScaling*sacForm.height),0.0f);
		auto rotation=Quaternionf.identity();
		auto scale=Vector3f(info.hudScaling,info.hudScaling,0.0f);
		doIt(sacForm,offset,rotation,scale);
		B.colorHUDMaterialBackend.unbind(null,rc);
	}+/

	// knob of the form element under the mouse (slider, textbox with a scrollbar), in pixels: at position 0, track, size
	Vector2f formTargetKnobStart, formTargetKnobTrack, formTargetKnobSize;
	void updateFormTarget(Target target,Vector2f position,Vector2f size,ref RenderInfo!B info){
		if(!info.mouse.menuMode) return;
		auto topLeft=position;
		auto bottomRight=position+size;
		if(floor(topLeft.x)<=info.mouse.x&&info.mouse.x<=ceil(bottomRight.x)
		   && floor(topLeft.y)<=info.mouse.y&&info.mouse.y<=ceil(bottomRight.y)){
			formTarget=target;
			formTargetKnobSize=Vector2f(0.0f,0.0f); // (set by sliders and scrollbars)
		}
	}

	enum disabledElementBrightness=0.7f; // (elements that cannot be used are drawn darker, also their text)
	// the waving logo of the main menu (menulogo.d), state of the original's handler "logo" (canvas in the form titl)
	import menulogo: MenuLogo;
	import core.time: MonoTime, dur;
	MenuLogo menuLogo;
	MonoTime menuLogoTime;
	void updateMenuLogo(ref SacFormElement!B sacElement){
		auto now=MonoTime.currTime;
		// the original picks new phases whenever the form is opened: here when the logo was not drawn for a while
		if(menuLogoTime==MonoTime.init||now-menuLogoTime>dur!"msecs"(250)) menuLogo.initialize();
		else menuLogo.advance((now-menuLogoTime).total!"hnsecs"*1e-7f);
		menuLogoTime=now;
		setMenuLogoMesh!B(sacElement,&menuLogo);
	}
	void renderForm(ref SacFormState!B form,ushort formIndex,ref RenderInfo!B info,B.RenderContext rc,bool interactive=true,Vector3f shift=Vector3f(0.0f,0.0f,0.0f),float scaling=float.nan){
		SacFont!B[FormFont.max+1] fonts;
		import std.traits: EnumMembers;
		foreach(formFont;EnumMembers!FormFont)
			fonts[formFont]=formSacFont!B(formFont);
		/+void drawLetter(dchar c,B.SubQuad mesh,float x,float y,float width,float height){
			B.colorHUDMaterialBackend.setTransformationScaled(Vector3f(x,y,0.0f),Quaternionf.identity(),Vector3f(width,height,0.0f),rc);
			mesh.render(rc);
		}+/
		// offset, scale: where the elements are drawn (the form texture when the forms are drawn pixel-perfectly);
		// screenOffset, screenScale: where they are on the screen (mouse targets, text drawn at screen resolution)
		void renderFormElements(SacForm!B sacForm,scope ElementState[] elements,int s,int e,int activeElement,int targetElement,Vector3f offset,Quaternionf rotation,Vector3f scale,Vector3f screenOffset,Vector3f screenScale){
			enforce(elements[s].type==ElementType.form&&elements[s].numChildren+1==e-s);
			B.colorHUDMaterialBackend.setTransformationScaled(offset,rotation,scale,rc);
			void renderTextCursor(ref SacFormElement!B sacElement,ref ElementState element,Vector3f offset,Vector3f scale){
				// as in the original: a vertical line of the height of the font, where the next character would be drawn
				// (left of the text + width of the text before the cursor, including the gap after each character),
				// starting 1 above the text (vertically centered in the 16 units high entry box)
				auto font=fonts[FormFont.standard];
				auto start=element.textStart, cursor=element.textCursor;
				const(char)[] text=element.textInput.data;
				if(element.searchText.length){
					start=0, cursor=element.searchCursor;
					text=element.searchText;
				}
				if(cursor<start||cursor>text.length) return;
				auto textWidth=font.getTextWidth(text[start..cursor]);
				auto cursorTop=(16-font.lineHeight)/2, cursorHeight=font.lineHeight; // (fnwt: 2 and 11, the text starts at 3)
				auto x=offset.x+(sacElement.offset.x+20+textWidth)*scale.x;
				auto y=offset.y+(sacElement.offset.y+cursorTop)*scale.y;
				auto width=max(1.0f,floor(scale.x+0.5f)), height=cursorHeight*scale.y;
				B.colorHUDMaterialBackend.bindDiffuse(whiteTexture);
				B.colorHUDMaterialBackend.setTransformationScaled(Vector3f(floor(x+0.5f),y,0.0f),Quaternionf.identity(),Vector3f(width,height,0.0f),rc);
				quad.render(rc);
			}
			void renderElement(ref SacFormElement!B sacElement,ushort elementIndex,bool active,bool target){
				if(!elements[elementIndex].visible) return;
				auto brightness=elements[elementIndex].enabled?1.0f:disabledElementBrightness;
				auto color=Color4f(brightness,brightness,brightness,1.0f);
				B.colorHUDMaterialBackend.setColor(color);
				auto elementTarget=Target.onForm(formIndex,elementIndex);
				assert(elementTarget.formIndex==formIndex&&elementTarget.elementIndex==elementIndex);
				auto scaledOffset=Vector2f(sacElement.offset.x*screenScale.x,sacElement.offset.y*screenScale.y);
				auto scaledSize=Vector2f(sacElement.size.x*screenScale.x,sacElement.size.y*screenScale.y);
				if(interactive){
					updateFormTarget(elementTarget,Vector2f(screenOffset.x,screenOffset.y)+scaledOffset,scaledSize,info);
					if(formTarget==elementTarget&&sacElement.knobPart!=-1){ // (for dragging the knob)
						formTargetKnobStart=Vector2f(screenOffset.x+sacElement.knobOffset.x*screenScale.x,screenOffset.y+sacElement.knobOffset.y*screenScale.y);
						formTargetKnobTrack=Vector2f(sacElement.knobTrack.x*screenScale.x,sacElement.knobTrack.y*screenScale.y);
						formTargetKnobSize=Vector2f(sacElement.knobSize*screenScale.x,sacElement.knobSize*screenScale.y);
					}
				}
				// active=state.frame/60%2==1;
				if(sacElement.type==ElementType.progressbar){
					auto progress=min(max(elements[elementIndex].progress,0.0f),1.0f);
					auto hasFill=sacElement.hasProgressbarFill;
					foreach(i,ref part;sacElement.parts){
						if(hasFill&&i+1==sacElement.parts.length){ // fill
							if(progress<=0.0f) continue;
							setProgressbarMesh!B(sacElement,progress);
						}
						B.colorHUDMaterialBackend.bindDiffuse(part.texture);
						part.mesh[0].render(rc);
					}
				}else foreach(i,ref part;sacElement.parts){
					auto texture=part.texture;
					if(sacElement.type==ElementType.picture&&elements[elementIndex].picture!="\0\0\0\0"){
						auto tag=elements[elementIndex].picture;
						auto picture=tag=="SAVE"?info.savedGamePicture:tag=="PREV"?SacFormPicture!B.mapPreview(info.lobbyMapFilename): // (map of the lobby, map chosen in the game settings)
							tag=="PRVR"?SacFormPicture!B.mapPreview(info.replayMapFilename): // (map of the chosen replay)
							tag=="PRVS"?SacFormPicture!B.mapPreview(info.formList(sacForm.tag)?info.formList(sacForm.tag).selected:null):SacFormPicture!B.get(tag);
						if(picture)
							texture=picture;
					}
					B.colorHUDMaterialBackend.bindDiffuse(texture);
					if(sacElement.menuLogo){
						updateMenuLogo(sacElement);
						part.mesh[0].render(rc);
					}else if(i==0&&sacElement.type==ElementType.canvas){
						B.colorHUDMaterialBackend.setColor(Color4f(0.0f,0.0f,0.0f,1.0f));
						part.mesh[active].render(rc); // TODO: actually get correct canvas contents
						B.colorHUDMaterialBackend.setColor(color);
					}else if(i+1==sacElement.parts.length&&sacElement.type==ElementType.checkbox){
						part.mesh[elements[elementIndex].checked].render(rc);
					}else if(i==sacElement.knobPart&&elements[elementIndex].knobPosition>0.0f){ // (moved along the track)
						auto shift=min(max(elements[elementIndex].knobPosition,0.0f),1.0f)*sacElement.knobTrack;
						B.colorHUDMaterialBackend.setTransformationScaled(offset+Vector3f(shift.x*scale.x,shift.y*scale.y,0.0f),rotation,scale,rc);
						part.mesh[active].render(rc);
						B.colorHUDMaterialBackend.setTransformationScaled(offset,rotation,scale,rc);
					}else{
						part.mesh[active].render(rc);
					}
				}
				B.colorHUDMaterialBackend.unbind(null,rc);
				foreach(ref text;sacElement.texts){
					auto font=fonts[text.font];
					auto alpha=font.type==FontType.fn08?(target?1.0f:0.75f):1.0f;
					auto textColor=Color4f(brightness,brightness,brightness,alpha);
					const(char)[] textInput=elements[elementIndex].textInput.data[elements[elementIndex].textStart..elements[elementIndex].textEnd];
					auto displayedText=textInput.length?textInput:text.text;
					auto textPosition=text.position;
					if(textInput.length&&sacElement.type==ElementType.text&&text.centerX&&font.getSize(displayedText,FormatSettings()).x>sacElement.size.x){
						// (text set by the game that is wider than the element, e.g. with a player name: broken into centered lines)
						auto numLines=countLines(font,displayedText,sacElement.size.x);
						auto free=sacElement.size.y-numLines*font.lineHeight;
						auto y=sacElement.offset.y+(text.centerY?0.5f*free:max(0.0f,free)); // (otherwise at the bottom, or from the top if it does not fit)
						wrapLines(font,displayedText,sacElement.size.x,(const(char)[] line){
							auto x=sacElement.offset.x+0.5f*(sacElement.size.x-font.getSize(line,FormatSettings()).x);
							formText(font,line,Vector2f(x,y),textColor,offset,scale,screenOffset,screenScale,info,rc);
							y+=font.lineHeight;
						});
						continue;
					}
					if(textInput.length&&(text.centerX||text.centerY)){
						auto originalSize=font.getSize(text.text,FormatSettings());
						auto displayedSize=font.getSize(displayedText,FormatSettings());
						if(text.centerX) textPosition.x+=0.5f*(originalSize.x-displayedSize.x);
						if(text.centerY) textPosition.y+=0.5f*(originalSize.y-displayedSize.y);
						else if(sacElement.type==ElementType.text) textPosition.y=sacElement.offset.y+max(0.0f,sacElement.size.y-displayedSize.y);
					}
					formText(font,displayedText,textPosition,textColor,offset,scale,screenOffset,screenScale,info,rc);
				}
				if(sacElement.type==ElementType.entrybox){
					auto font=fonts[FormFont.standard];
					const(char)[] text=elements[elementIndex].textInput.data[elements[elementIndex].textStart..elements[elementIndex].textEnd];
					if(elements[elementIndex].searchText.length) text=elements[elementIndex].searchText;
					formText(font,text,Vector2f(sacElement.offset.x+20,sacElement.offset.y+3.0f),color,offset,scale,screenOffset,screenScale,info,rc);
				}
				B.colorHUDMaterialBackend.bind(null,rc);
				B.colorHUDMaterialBackend.setColor(Color4f(1.0f,1.0f,1.0f,1.0f));
				if(sacElement.type==ElementType.entrybox&&active&&interactive&&info.textCursorVisible&&elements[elementIndex].enabled)
					renderTextCursor(sacElement,elements[elementIndex],offset,scale);
				B.colorHUDMaterialBackend.setTransformationScaled(offset,rotation,scale,rc); // (bind resets the transformation, e.g. for forms without a title)
			}
			renderElement(sacForm.sacElements[0],to!ushort(s),true,targetElement!=-1); // render form itself
			for(int i=s+1;i<e;i++){
				if(elements[i].type!=ElementType.form){
					enforce(sacForm.sacElements[elements[i].sacFormIndex].subForms.length==0);
					renderElement(sacForm.sacElements[elements[i].sacFormIndex],to!ushort(i),i==activeElement,i==targetElement);
				}else if(!elements[i].visible){ // (hidden subform, e.g. Options: those of the other buttons)
					i+=elements[i].numChildren;
				}else{
					enforce(sacForm.sacElements[elements[i].sacFormIndex].subForms.length==1);
					enforce(sacForm.sacElements[elements[i].sacFormIndex].parts.length==0);
					enforce(sacForm.sacElements[elements[i].sacFormIndex].texts.length==0);
					auto subOffsetRaw=sacForm.sacElements[elements[i].sacFormIndex].subForms[0].offset;
					auto subOffset=Vector3f(subOffsetRaw.x*scale.x,subOffsetRaw.y*scale.y,0.0f);
					auto screenSubOffset=Vector3f(subOffsetRaw.x*screenScale.x,subOffsetRaw.y*screenScale.y,0.0f);
					auto subSacForm=sacForm.sacElements[elements[i].sacFormIndex].subForms[0].form;
					auto numChildren=elements[i].numChildren;
					renderFormElements(subSacForm,elements,i,i+1+numChildren,activeElement,targetElement,offset+subOffset,rotation,scale,screenOffset+screenSubOffset,screenScale);
					B.colorHUDMaterialBackend.setTransformationScaled(offset,rotation,scale,rc);
					i+=numChildren;
				}
			}
		}
		auto sacForm=form.sacForm;
		import std.math: isNaN;
		auto formScaling=isNaN(scaling)?defaultFormScaling(sacForm,info):scaling;
		auto offset=Vector3f(0.5f*(info.width-formScaling*sacForm.width),0.5f*(info.height-formScaling*sacForm.height),0.0f)+shift;
		auto rotation=Quaternionf.identity();
		auto scale=Vector3f(formScaling,formScaling,0.0f);
		auto elementIndex=-1;
		if(info.mouse.target.type==TargetType.formElement&&info.mouse.target.formIndex==formIndex)
			elementIndex=info.mouse.target.elementIndex;
		if(!pixelPerfectForms){
			renderFormElements(sacForm,form.elements.data,0,to!int(form.elements.data.length),form.activeIndex,elementIndex,offset,rotation,scale,offset,scale);
			return;
		}
		// pixel-perfect: the form is drawn at its native size into a texture (without the text of fonts with a high-resolution
		// version), the texture is drawn scaled to the screen, then that text at screen resolution
		auto width=cast(int)sacForm.width, height=cast(int)sacForm.height;
		auto screenRc=rc;
		rc=B.beginFormTexture(width,height,screenRc); // (renderFormElements draws with rc)
		B.colorHUDMaterialBackend.bind(null,rc);
		deferredFormTexts.length=0;
		renderFormElements(sacForm,form.elements.data,0,to!int(form.elements.data.length),form.activeIndex,elementIndex,Vector3f(0.0f,0.0f,0.0f),rotation,Vector3f(1.0f,1.0f,0.0f),offset,scale);
		B.colorHUDMaterialBackend.unbind(null,rc);
		B.endFormTexture();
		rc=screenRc;
		B.drawFormTexture(Vector2f(offset.x,offset.y),Vector2f(width*scale.x,height*scale.y),screenRc);
		foreach(ref text;deferredFormTexts.data){
			bindFont(text.font,screenRc);
			setFontColor(text.font,text.color);
			drawText(text.font,text.text,text.position.x,text.position.y,FormatSettings(FlowType.left,text.scale),info,screenRc);
			unbindFont(text.font,screenRc);
		}
		B.colorHUDMaterialBackend.bind(null,screenRc);
	}
	// text of a form element at position (relative to the (sub)form): fonts with a high-resolution version are drawn at screen
	// resolution after the form texture (deferredFormTexts), the others with the form, at whole pixels of the form texture
	static struct DeferredFormText{
		SacFont!B font;
		const(char)[] text;
		Vector2f position;
		float scale;
		Color4f color;
	}
	Array!DeferredFormText deferredFormTexts;
	void formText(SacFont!B font,const(char)[] text,Vector2f position,Color4f color,Vector3f offset,Vector3f scale,Vector3f screenOffset,Vector3f screenScale,ref RenderInfo!B info,B.RenderContext rc){
		if(pixelPerfectForms&&fonts[font.type]){
			auto screenPosition=Vector2f(screenOffset.x+position.x*screenScale.x,screenOffset.y+position.y*screenScale.y);
			deferredFormTexts~=DeferredFormText(font,text,screenPosition,screenScale.x,color);
			return;
		}
		auto x=offset.x+position.x*scale.x, y=offset.y+position.y*scale.y;
		if(pixelPerfectForms) x=floor(x), y=floor(y); // (whole pixels of the form texture)
		bindFont(font,rc);
		setFontColor(font,color);
		drawText(font,text,x,y,FormatSettings(FlowType.left,scale.x),info,rc);
		unbindFont(font,rc);
	}

	float defaultFormScaling(SacForm!B sacForm,ref RenderInfo!B info){
		auto scaling=info.hudScaling;
		if(sacForm.height>loadingScreenFormHeight) // (e.g., lobby with many slots: fits the screen)
			scaling=min(scaling,cast(float)info.height/sacForm.height,cast(float)info.width/sacForm.width);
		return scaling;
	}
	// lobby (form ybol): the chat (element tahc) and the game configuration (element PYTG of the map subform)
	// both can be scrolled (by the lobby screen, which gets the range from here): the chat is scrolled up from its most recent lines
	// (rows of text in view stay the same when lines are added), the configuration down from its first line
	void renderLobbyChat(ref SacFormState!B form,ref RenderInfo!B info,B.RenderContext rc){
		auto sacForm=form.sacForm;
		if(!sacForm.tag.among("ybol","YPSG")) return; // (lobby, Internet)
		foreach(ref sacElement;sacForm.sacElements)
			if(sacElement.id=="tahc"){
				auto titleHeight=lobbyChatTitleHeight(sacForm.tag);
				renderLobbyChatLines(sacForm,sacElement.offset+Vector2f(0.0f,titleHeight),sacElement.size-Vector2f(0.0f,titleHeight),info.lobbyChat.data,info,rc);
			}
		if(sacForm.tag=="ybol") renderLobbyConfiguration(sacForm,info,rc);
	}
	// texts of menu textboxes that are set by the program: lines centered below the title of the textbox
	void renderMenuTexts(ref SacFormState!B form,ref RenderInfo!B info,B.RenderContext rc){
		auto sacForm=form.sacForm;
		if(sacForm.tag.among("iojG","ncSG")) renderTextBoxLines(sacForm,"gorp",info.mainMenuJoinText.data,info,rc); // joining, connecting to a server
		if(sacForm.tag=="fniG") renderTextBoxLines(sacForm,"tslp",info.internetGamePlayers.data,info,rc); // Internet: players of a game
		if(sacForm.tag=="p1_g") renderTextBoxLines(sacForm,"ipam",info.scenarioMapInfo.data,info,rc); // scenario screen: the chosen map
		if(sacForm.tag=="tsor") renderTextBoxLines(sacForm,"fnic",info.savedWizardInfo.data,info,rc,&info.savedWizardInfoScroll,&info.savedWizardInfoScrollMax); // saved wizard
		if(sacForm.tag.among("mags","magl")) renderTextBoxLines(sacForm,"csed",info.savedGameInfo.data,info,rc); // saved game
		if(sacForm.tag==replaysFormTag) renderTextBoxLines(sacForm,"csed",info.replayInfo.data,info,rc,&info.replayInfoScroll,&info.replayInfoScrollMax); // the chosen replay
		if(sacForm.tag=="tsor"||sacForm.tag=="cwen") renderWizardPreview(sacForm,info,rc);
		if(sacForm.tag=="stpo"&&info.optionsAudioDeviceShown) renderTextBoxLines(sacForm,"vorp",info.optionsAudioDevice,info,rc); // Options, sound: device
		if(sacForm.tag=="jbom"){ // mission objectives
			static immutable char[4][6] objectiveIds=["1jbo","2jbo","3jbo","4jbo","5jbo","6jbo"];
			foreach(i,id;objectiveIds){
				auto color=info.missionObjectivesCompleted[i]?Color4f(0.5f,0.5f,0.5f,1.0f):Color4f(1.0f,1.0f,1.0f,1.0f);
				renderFormElementText(sacForm,id,info.missionObjectives[i],FormFont.standard,false,color,info,rc);
			}
		}
		if(sacForm.tag=="tsih"){ // speech history
			renderFormElementText(sacForm,"rkps",info.speechHistorySpeaker,FormFont.largeTitle,true,Color4f(1.0f,1.0f,1.0f,1.0f),info,rc);
			renderFormElementText(sacForm,"hcps",info.speechHistoryText,FormFont.largerText,false,Color4f(1.0f,1.0f,1.0f,1.0f),info,rc);
		}
	}
	// a text element whose text is set by the game (empty in the FORM): broken into rows that fit its width, from its top
	// (centered: each row centered), rows below the element are left out
	void renderFormElementText(SacForm!B sacForm,char[4] elementId,const(char)[] text,FormFont formFont,bool center,Color4f color,ref RenderInfo!B info,B.RenderContext rc){
		if(!text.length) return;
		foreach(ref sacElement;sacForm.sacElements){
			if(sacElement.id!=elementId) continue;
			auto font=formSacFont!B(formFont);
			auto scaling=defaultFormScaling(sacForm,info);
			auto offset=Vector2f(0.5f*(info.width-scaling*sacForm.width),0.5f*(info.height-scaling*sacForm.height))+scaling*sacElement.offset;
			auto maxRows=max(1,cast(int)(sacElement.size.y/font.lineHeight));
			FormatSettings settings={flowType:FlowType.left,scale:scaling};
			bindFont(font,rc);
			setFontColor(font,color);
			int row=0;
			foreach(line;text.splitter('\n')){
				wrapLines(font,line,sacElement.size.x,(const(char)[] part){
					scope(exit) row++;
					if(row>=maxRows) return;
					auto x=center?0.5f*(sacElement.size.x-font.getSize(part,FormatSettings()).x):0.0f;
					import std.math: round;
					drawText(font,part,round(offset.x+scaling*x),round(offset.y+scaling*row*font.lineHeight),settings,info,rc); // (whole pixels)
				});
			}
			unbindFont(font,rc);
		}
	}
	// element of the form or of its subforms (the first one found), with its offset in the form
	static SacFormElement!B* findFormElement(SacForm!B sacForm,char[4] elementId,out Vector2f offset){
		foreach(ref sacElement;sacForm.sacElements[1..$]){ // (the first one is the form)
			if(sacElement.type!=ElementType.form){
				if(sacElement.id!=elementId) continue;
				offset=sacElement.offset;
				return &sacElement;
			}
			foreach(ref subForm;sacElement.subForms){
				Vector2f subOffset;
				if(auto found=findFormElement(subForm.form,elementId,subOffset)){
					offset=subForm.offset+subOffset;
					return found;
				}
			}
		}
		return null;
	}
	import plasma: Plasma;
	Plasma wizardPlasma;
	long wizardPlasmaTick=0;
	import dlib.image: SuperImage;
	SuperImage wizardPlasmaImage=null;
	B.Texture wizardPlasmaTexture=null;
	// the wizard of the forms rost and newc in the canvas swiz (Sacrifice.exe 0x4a4340): the view has an angle of 30 degrees, the
	// distance is such that the model takes up a fixed part of the picture; its names are written over it
	void renderWizardPreview(SacForm!B sacForm,ref RenderInfo!B info,B.RenderContext rc){
		if(info.wizardPreview=="\0\0\0\0") return;
		import ntts: Wizard;
		import animations: AnimationState;
		Vector2f elementOffset;
		auto element=findFormElement(sacForm,"ziws",elementOffset);
		if(!element) return;
		enum border=8.0f; // (frame of the canvas)
		auto scaling=defaultFormScaling(sacForm,info);
		auto position=Vector2f(0.5f*(info.width-scaling*sacForm.width),0.5f*(info.height-scaling*sacForm.height))+scaling*(elementOffset+Vector2f(border,border));
		auto size=scaling*(element.size-2.0f*Vector2f(border,border));
		auto sacObject=SacObject!B.getSAXS!Wizard(info.wizardPreview);
		auto animationState=AnimationState.stance1;
		auto time=MonoTime.currTime.ticks*1.0/MonoTime.ticksPerSecond;
		auto frame=cast(int)(cast(long)(time*animFPS)%max(1,sacObject.numFrames(animationState)));
		auto hitbox=sacObject.hitbox(Quaternionf.identity(),1.0f,animationState,0);
		auto extent=hitbox[1]-hitbox[0];
		auto distance=max(extent.x,extent.z)/(0.8f*tan(pi!float/6.0f))+hitbox[1].y;
		auto center=Vector3f(0.5f*(hitbox[0].x+hitbox[1].x),0.0f,0.5f*(hitbox[0].z+hitbox[1].z));
		auto direction=rotate(rotationQuaternion(Axis.x,info.wizardPreviewTilt),Vector3f(0.0f,1.0f,0.0f)); // (the model looks along y)
		// background
		if(!wizardPlasma.initialized) wizardPlasma.initialize();
		auto tick=cast(long)(time*60.0);
		wizardPlasma.advance(cast(int)min(max(tick-wizardPlasmaTick,0),60));
		wizardPlasmaTick=tick;
		if(!wizardPlasmaImage){
			import dlib.image;
			wizardPlasmaImage=new Image!(PixelFormat.RGBA8)(Plasma.imageSize,Plasma.imageSize);
			wizardPlasmaTexture=B.makeInterfaceTexture(wizardPlasmaImage);
			wizardPlasmaTexture.useMipmapFiltering=false;
		}
		wizardPlasma.draw(wizardPlasmaImage.data);
		B.updateTexture(wizardPlasmaTexture);
		B.colorHUDMaterialBackend.bind(null,rc);
		B.colorHUDMaterialBackend.bindDiffuse(wizardPlasmaTexture);
		B.colorHUDMaterialBackend.setColor(Color4f(1.0f,1.0f,1.0f,1.0f));
		B.colorHUDMaterialBackend.setTransformationScaled(Vector3f(position.x,position.y,0.0f),Quaternionf.identity(),Vector3f(size.x,size.y,0.0f),rc);
		quad.render(rc);
		B.colorHUDMaterialBackend.unbind(null,rc);
		B.renderModelPreview(sacObject,sacObject.getRenderFrame(animationState,frame,true),facingQuaternion(info.wizardPreviewTurn),center,center+distance*direction,
		                     30.0f,position,size,Vector2f(info.width,info.height),rc);
		void text(string name,float bottom){ // (centered, above the bottom of the canvas)
			auto font=formSacFont!B(FormFont.largeTitle);
			auto width=font.getSize(name,FormatSettings()).x;
			import std.math: round;
			FormatSettings settings={flowType:FlowType.left,scale:scaling};
			bindFont(font,rc);
			setFontColor(font,Color4f(1.0f,1.0f,1.0f,1.0f));
			drawText(font,name,round(position.x+0.5f*(size.x-scaling*width)),round(position.y+size.y-scaling*bottom),settings,info,rc);
			unbindFont(font,rc);
		}
		if(info.wizardPreviewName !is null&&info.wizardPreviewName!=info.wizardPreviewTypeName){
			text(info.wizardPreviewName,48.0f);
			text("("~info.wizardPreviewTypeName~")",32.0f);
		}else text(`"`~info.wizardPreviewTypeName~`"`,32.0f);
	}
	void renderTextBoxLines(SacForm!B sacForm,char[4] elementId,const(char)[] text,ref RenderInfo!B info,B.RenderContext rc,int* scroll=null,int* scrollMax=null){
		if(!text.length) return;
		Vector2f elementOffset;
		if(auto found=findFormElement(sacForm,elementId,elementOffset)){
			auto sacElement=found;
			auto position=elementOffset+Vector2f(lobbyTextBorder,lobbyConfigurationTitleHeight+lobbyTextBorder);
			auto size=sacElement.size-Vector2f(2.0f*lobbyTextBorder,lobbyConfigurationTitleHeight+2.0f*lobbyTextBorder);
			auto font=formSacFont!B(FormFont.standard);
			auto maxRows=lobbyConfigurationRows(size);
			auto scaling=defaultFormScaling(sacForm,info);
			auto offset=Vector2f(0.5f*(info.width-scaling*sacForm.width),0.5f*(info.height-scaling*sacForm.height))+scaling*position;
			FormatSettings settings={flowType:FlowType.left,scale:scaling};
			bindFont(font,rc);
			setFontColor(font,Color4f(1.0f,1.0f,1.0f,1.0f));
			if(scroll){ // (with a scrollbar)
				size.x-=lobbyTextScrollbarWidth;
				*scrollMax=max(0,lobbyConfigurationLines(text,size,0,null)-maxRows);
				*scroll=min(max(*scroll,0),*scrollMax);
			}
			lobbyConfigurationLines(text,size,scroll?*scroll:0,(int index,int first,int rows,const(char)[] line){
				int row=first;
				wrapLines(font,line,size.x,(const(char)[] part){
					scope(exit) row++;
					if(row<0||row>=maxRows) return;
					auto width=font.getSize(part,FormatSettings()).x;
					import std.math: round;
					drawText(font,part,round(offset.x+scaling*0.5f*(size.x-width)),round(offset.y+scaling*row*font.lineHeight),settings,info,rc); // (whole pixels)
				});
			});
			unbindFont(font,rc);
		}
	}
	enum lobbyTextBorder=8.0f, lobbyTextScrollbarWidth=16.0f, lobbyConfigurationTitleHeight=8.0f;
	static float lobbyChatTitleHeight(char[4] formTag){ return formTag=="YPSG"?lobbyConfigurationTitleHeight:0.0f; } // (in the lobby, the chat has no title)
	// the highlight of a line is centered on its letters
	static float lobbyHighlightShift(SacFont!B font){ return 0.5f*(font.textTop+font.textBottom-font.lineHeight); }
	// game configuration: lines centered, the selected one highlighted in blue
	static bool lobbyConfigurationBox(SacForm!B sacForm,out Vector2f position,out Vector2f size){ // (area of the text, relative to the form)
		foreach(ref sacElement;sacForm.sacElements){
			if(sacElement.id!="iPAM"||sacElement.subForms.length!=1) continue;
			foreach(ref mapElement;sacElement.subForms[0].form.sacElements){
				if(mapElement.id!="PYTG") continue;
				position=sacElement.subForms[0].offset+mapElement.offset+Vector2f(lobbyTextBorder,lobbyConfigurationTitleHeight+lobbyTextBorder);
				size=mapElement.size-Vector2f(2.0f*lobbyTextBorder+lobbyTextScrollbarWidth,lobbyConfigurationTitleHeight+2.0f*lobbyTextBorder);
				return true;
			}
		}
		return false;
	}
	// calls dg(line index,first row,number of rows,line) for the lines of the configuration that are (partly) in view, rows relative to
	// the top of the box (broken to fit its width, scrolled down by scroll rows), returns the number of rows of all lines
	static int lobbyConfigurationLines(const(char)[] configuration,Vector2f boxSize,int scroll,scope void delegate(int,int,int,const(char)[]) dg){
		auto font=formSacFont!B(FormFont.standard);
		int maxRows=lobbyConfigurationRows(boxSize);
		int row=-scroll, index=0;
		foreach(line;configuration.splitter('\n')){
			auto rows=countLines(font,line,boxSize.x);
			if(row+rows>0&&row<maxRows&&dg) dg(index,row,rows,line);
			row+=rows;
			index++;
		}
		return row+scroll;
	}
	static int lobbyConfigurationRows(Vector2f boxSize){ return cast(int)(boxSize.y/formSacFont!B(FormFont.standard).lineHeight); }
	static int lobbyConfigurationLineAt(const(char)[] configuration,Vector2f boxSize,int scroll,float y){ // (y relative to the box, -1: no line)
		auto font=formSacFont!B(FormFont.standard);
		int result=-1;
		y-=lobbyHighlightShift(font);
		if(y>=0.0f){
			int row=cast(int)(y/font.lineHeight);
			lobbyConfigurationLines(configuration,boxSize,scroll,(int index,int first,int rows,const(char)[] line){
				if(first<=row&&row<first+rows) result=index;
			});
		}
		return result;
	}
	enum lobbySelectionColor=Color4f(0.0f,0.2f,0.6f,1.0f);
	void renderLobbyConfiguration(SacForm!B sacForm,ref RenderInfo!B info,B.RenderContext rc){
		Vector2f position,size;
		if(!lobbyConfigurationBox(sacForm,position,size)) return;
		auto font=formSacFont!B(FormFont.standard);
		auto numRows=lobbyConfigurationLines(info.lobbyConfiguration.data,size,0,null);
		auto maxRows=lobbyConfigurationRows(size);
		info.lobbyConfigurationScrollMax=max(0,numRows-maxRows);
		info.lobbyConfigurationScroll=min(max(info.lobbyConfigurationScroll,0),info.lobbyConfigurationScrollMax);
		if(!info.lobbyConfiguration.length) return;
		auto scroll=info.lobbyConfigurationScroll;
		auto scaling=defaultFormScaling(sacForm,info);
		auto offset=Vector2f(0.5f*(info.width-scaling*sacForm.width),0.5f*(info.height-scaling*sacForm.height))+scaling*position;
		if(info.lobbyConfigurationSelection!=-1){
			B.colorHUDMaterialBackend.bind(null,rc);
			B.colorHUDMaterialBackend.bindDiffuse(whiteTexture);
			B.colorHUDMaterialBackend.setColor(lobbySelectionColor);
			lobbyConfigurationLines(info.lobbyConfiguration.data,size,scroll,(int index,int first,int rows,const(char)[] line){
				if(index!=info.lobbyConfigurationSelection) return;
				auto top=max(first*font.lineHeight+lobbyHighlightShift(font),0.0f), bottom=min((first+rows)*font.lineHeight+lobbyHighlightShift(font),size.y);
				if(top>=bottom) return;
				auto rectPosition=Vector3f(offset.x,offset.y+scaling*top,0.0f);
				auto rectSize=Vector3f(scaling*size.x,scaling*(bottom-top),0.0f);
				B.colorHUDMaterialBackend.setTransformationScaled(rectPosition,Quaternionf.identity(),rectSize,rc);
				quad.render(rc);
			});
			B.colorHUDMaterialBackend.setColor(Color4f(1.0f,1.0f,1.0f,1.0f));
			B.colorHUDMaterialBackend.unbind(null,rc);
		}
		FormatSettings settings={flowType:FlowType.left,scale:scaling};
		bindFont(font,rc);
		setFontColor(font,Color4f(1.0f,1.0f,1.0f,1.0f));
		lobbyConfigurationLines(info.lobbyConfiguration.data,size,scroll,(int index,int first,int rows,const(char)[] line){
			int row=first;
			wrapLines(font,line,size.x,(const(char)[] part){
				scope(exit) row++;
				if(row<0||row>=maxRows) return;
				auto width=font.getSize(part,FormatSettings()).x;
				import std.math: round;
				drawText(font,part,round(offset.x+scaling*0.5f*(size.x-width)),round(offset.y+scaling*row*font.lineHeight),settings,info,rc); // (whole pixels)
			});
		});
		unbindFont(font,rc);
	}
	// Options, Keyboard (kopt in the main menu, ikop in the game) and Add New Binding (nbnd): the lists of the textboxes keym (Control
	// Keys), keyo (Command Bindings), clst (categories) and slst (commands), a line per row, names and keys in two columns
	// (Sacrifice.exe 0x40ded0, 0x40dfc0, 0x40e0b0, 0x40e110)
	static immutable char[4][8] keyboardListIds=["myek","oyek","tslc","tsls","tslg","tslp","mage","nser"];
	enum keyboardKeysColumn=152.0f; // (x of the keys in the text area, as the original's tab stops)
	enum lanPlayersColumn=196.0f; // (LAN)
	static int keyboardListIndex(char[4] id){
		foreach(i,x;keyboardListIds) if(x==id) return cast(int)i;
		return -1;
	}
	static bool keyboardListBox(SacForm!B sacForm,char[4] id,out Vector2f position,out Vector2f size){ // (area of the text, relative to the form)
		Vector2f offset;
		auto element=findFormElement(sacForm,id,offset);
		if(!element) return false;
		position=offset+Vector2f(lobbyTextBorder,lobbyConfigurationTitleHeight+lobbyTextBorder);
		size=element.size-Vector2f(2.0f*lobbyTextBorder+lobbyTextScrollbarWidth,lobbyConfigurationTitleHeight+2.0f*lobbyTextBorder);
		return true;
	}
	static int keyboardListRows(Vector2f size){ return max(1,cast(int)(size.y/formSacFont!B(FormFont.standard).lineHeight)); }
	static bool keyboardListsForm(SacForm!B sacForm,ref RenderInfo!B info,out int first,out int last){
		if(sacForm.tag=="stpo"&&info.keyboardListsShown||sacForm.tag=="poki"){ first=0; last=2; return true; }
		if(sacForm.tag=="stpo"&&info.resolutionListShown){ first=7; last=8; return true; } // (Graphics: screen resolutions)
		if(sacForm.tag=="dnbn"){ first=2; last=4; return true; }
		if(sacForm.tag=="YPSG"){ first=4; last=6; return true; } // (Internet: games, players)
		if(sacForm.tag=="magj"){ first=6; last=7; return true; } // (LAN: games)
		return false;
	}
	void renderKeyboardLists(ref SacFormState!B form,ref RenderInfo!B info,B.RenderContext rc){
		int first,last;
		if(!keyboardListsForm(form.sacForm,info,first,last)) return;
		foreach(i;first..last) renderKeyboardList(form.sacForm,i,info,rc);
	}
	void renderKeyboardList(SacForm!B sacForm,int index,ref RenderInfo!B info,B.RenderContext rc){
		Vector2f position,size;
		if(!keyboardListBox(sacForm,keyboardListIds[index],position,size)) return;
		auto list=&info.keyboardLists[index];
		auto font=formSacFont!B(FormFont.standard);
		auto maxRows=keyboardListRows(size);
		list.scrollMax=max(0,list.numLines-maxRows);
		list.scroll=min(max(list.scroll,0),list.scrollMax);
		auto scaling=defaultFormScaling(sacForm,info);
		auto offset=Vector2f(0.5f*(info.width-scaling*sacForm.width),0.5f*(info.height-scaling*sacForm.height))+scaling*position;
		auto row=list.selection-list.scroll;
		if(list.selection!=-1&&0<=row&&row<maxRows){
			B.colorHUDMaterialBackend.bind(null,rc);
			B.colorHUDMaterialBackend.bindDiffuse(whiteTexture);
			B.colorHUDMaterialBackend.setColor(lobbySelectionColor);
			auto top=max(row*font.lineHeight+lobbyHighlightShift(font),0.0f), bottom=min((row+1)*font.lineHeight+lobbyHighlightShift(font),size.y);
			B.colorHUDMaterialBackend.setTransformationScaled(Vector3f(offset.x,offset.y+scaling*top,0.0f),Quaternionf.identity(),Vector3f(scaling*size.x,scaling*(bottom-top),0.0f),rc);
			quad.render(rc);
			B.colorHUDMaterialBackend.setColor(Color4f(1.0f,1.0f,1.0f,1.0f));
			B.colorHUDMaterialBackend.unbind(null,rc);
		}
		FormatSettings settings={flowType:FlowType.left,scale:scaling};
		bindFont(font,rc);
		setFontColor(font,Color4f(1.0f,1.0f,1.0f,1.0f));
		import std.math: round;
		import std.string: indexOf;
		foreach(i,line;enumerate(list.lines.data.splitter('\n'))){
			auto r=cast(int)i-list.scroll;
			if(r<0) continue;
			if(r>=maxRows) break;
			auto y=round(offset.y+scaling*r*font.lineHeight);
			auto tab=line.indexOf('\t');
			drawText(font,tab==-1?line:line[0..tab],round(offset.x),y,settings,info,rc);
			if(tab!=-1) drawText(font,line[tab+1..$],round(offset.x+scaling*(index==6?lanPlayersColumn:keyboardKeysColumn)),y,settings,info,rc);
		}
		unbindFont(font,rc);
	}
	// line of a keyboard list at a position relative to the top of its text area (-1: none)
	static int keyboardListLineAt(ref KeyboardList list,Vector2f size,float y){
		if(y<0.0f||y>=size.y) return -1;
		auto row=cast(int)(y/formSacFont!B(FormFont.standard).lineHeight);
		if(row>=keyboardListRows(size)) return -1;
		auto line=row+list.scroll;
		return line<list.numLines?line:-1;
	}
	// game settings form: the maps that the host can choose, in the textbox spam (below its title, as the game configuration)
	// textboxes that show the list of maps (game settings, scenario screen), or another list in the same way (Options: OpenAL devices)
	static bool isListElement(char[4] id){ return id=="spam"||id=="vrps"||id=="tsor"||id=="pmac"||id=="tsil"; }
	static bool gameSettingsMapBox(SacForm!B sacForm,out Vector2f position,out Vector2f size){ // (area of the text, relative to the form)
		foreach(ref sacElement;sacForm.sacElements){
			if(sacElement.type==ElementType.form||!isListElement(sacElement.id)) continue; // (the form rost has the same id as its list)
			position=sacElement.offset+Vector2f(lobbyTextBorder,lobbyConfigurationTitleHeight+lobbyTextBorder);
			size=sacElement.size-Vector2f(2.0f*lobbyTextBorder+lobbyTextScrollbarWidth,lobbyConfigurationTitleHeight+2.0f*lobbyTextBorder);
			return true;
		}
		return false;
	}
	void renderGameSettingsMaps(ref SacFormState!B form,ref RenderInfo!B info,B.RenderContext rc){
		auto sacForm=form.sacForm;
		Vector2f position,size;
		auto list=info.formList(sacForm.tag);
		if(!list||!gameSettingsMapBox(sacForm,position,size)) return;
		auto font=formSacFont!B(FormFont.standard);
		auto numRows=lobbyConfigurationLines(list.lines.data,size,0,null);
		auto maxRows=lobbyConfigurationRows(size);
		list.scrollMax=max(0,numRows-maxRows);
		list.scroll=min(max(list.scroll,0),list.scrollMax);
		if(!list.lines.length) return;
		auto scroll=list.scroll;
		auto scaling=defaultFormScaling(sacForm,info);
		auto offset=Vector2f(0.5f*(info.width-scaling*sacForm.width),0.5f*(info.height-scaling*sacForm.height))+scaling*position;
		if(list.selection!=-1){
			B.colorHUDMaterialBackend.bind(null,rc);
			B.colorHUDMaterialBackend.bindDiffuse(whiteTexture);
			B.colorHUDMaterialBackend.setColor(lobbySelectionColor);
			lobbyConfigurationLines(list.lines.data,size,scroll,(int index,int first,int rows,const(char)[] line){
				if(index!=list.selection) return;
				auto top=max(first*font.lineHeight+lobbyHighlightShift(font),0.0f), bottom=min((first+rows)*font.lineHeight+lobbyHighlightShift(font),size.y);
				if(top>=bottom) return;
				B.colorHUDMaterialBackend.setTransformationScaled(Vector3f(offset.x,offset.y+scaling*top,0.0f),Quaternionf.identity(),Vector3f(scaling*size.x,scaling*(bottom-top),0.0f),rc);
				quad.render(rc);
			});
			B.colorHUDMaterialBackend.setColor(Color4f(1.0f,1.0f,1.0f,1.0f));
			B.colorHUDMaterialBackend.unbind(null,rc);
		}
		FormatSettings settings={flowType:FlowType.left,scale:scaling};
		bindFont(font,rc);
		setFontColor(font,Color4f(1.0f,1.0f,1.0f,1.0f));
		lobbyConfigurationLines(list.lines.data,size,scroll,(int index,int first,int rows,const(char)[] line){
			int row=first;
			wrapLines(font,line,size.x,(const(char)[] part){
				scope(exit) row++;
				if(row<0||row>=maxRows) return;
				auto width=font.getSize(part,FormatSettings()).x;
				import std.math: round;
				drawText(font,part,round(offset.x+scaling*0.5f*(size.x-width)),round(offset.y+scaling*row*font.lineHeight),settings,info,rc); // (whole pixels, centered)
			});
		});
		unbindFont(font,rc);
	}
	// chat: the most recent lines (broken to fit), scrolled up by info.lobbyChatScroll rows
	size_t lobbyChatLinesCounted=0;
	int lobbyChatRows=0; // (rows of the lines counted so far)
	void renderLobbyChatLines(SacForm!B sacForm,Vector2f position,Vector2f size,const(Array!char)[] lines,ref RenderInfo!B info,B.RenderContext rc){
		auto font=formSacFont!B(FormFont.standard);
		auto left=position.x+lobbyTextBorder, top=position.y+lobbyTextBorder;
		auto width=size.x-2.0f*lobbyTextBorder-lobbyTextScrollbarWidth, height=size.y-2.0f*lobbyTextBorder;
		int maxRows=cast(int)(height/font.lineHeight);
		if(lines.length<lobbyChatLinesCounted) lobbyChatLinesCounted=0, lobbyChatRows=0; // (the chat was cleared)
		int newRows=0;
		foreach(ref line;lines[lobbyChatLinesCounted..$]) newRows+=countLines(font,line.data,width);
		lobbyChatLinesCounted=lines.length;
		lobbyChatRows+=newRows;
		if(info.lobbyChatScroll>0) info.lobbyChatScroll+=newRows; // (the rows in view stay the same)
		info.lobbyChatScrollMax=max(0,lobbyChatRows-maxRows);
		info.lobbyChatScroll=min(max(info.lobbyChatScroll,0),info.lobbyChatScrollMax);
		if(!lines.length) return;
		auto scrolled=info.lobbyChatScroll;
		size_t first=lines.length;
		int numRows=0;
		while(first>0&&numRows<maxRows+scrolled) numRows+=countLines(font,lines[--first].data,width);
		int skip=max(0,numRows-maxRows-scrolled); // (rows of the first shown line that are above the box)
		int shown=0;
		auto scaling=defaultFormScaling(sacForm,info);
		auto offset=Vector2f(0.5f*(info.width-scaling*sacForm.width),0.5f*(info.height-scaling*sacForm.height));
		FormatSettings settings={flowType:FlowType.left,scale:scaling};
		bindFont(font,rc);
		setFontColor(font,Color4f(1.0f,1.0f,1.0f,1.0f));
		auto y=offset.y+scaling*top;
		foreach(ref message;lines[first..$]){
			if(shown>=maxRows) break;
			wrapLines(font,message.data,width,(const(char)[] line){
				if(skip>0){ skip--; return; }
				if(shown++>=maxRows) return;
				import std.math: round;
				drawText(font,line,round(offset.x+scaling*left),round(y),settings,info,rc); // (whole pixels)
				y+=scaling*font.lineHeight;
			});
		}
		unbindFont(font,rc);
	}
	// lobby: numbers of slots after the fourth (the original only has icons for 1-4), centered on the slot number element
	void renderLobbySlotNumbers(ref SacFormState!B form,ref RenderInfo!B info,B.RenderContext rc){
		auto sacForm=form.sacForm;
		if(sacForm.tag!="ybol") return;
		auto scaling=defaultFormScaling(sacForm,info);
		auto offset=Vector2f(0.5f*(info.width-scaling*sacForm.width),0.5f*(info.height-scaling*sacForm.height));
		auto font=formSacFont!B(FormFont.largeTitle);
		bool bound=false;
		scope(exit) if(bound) unbindFont(font,rc);
		foreach(ref slots;sacForm.sacElements){
			if(slots.id!="stls"||slots.subForms.length!=1) continue;
			int slot=0;
			foreach(ref slotElement;slots.subForms[0].form.sacElements){
				if(slotElement.type!=ElementType.form||slotElement.subForms.length!=1) continue;
				scope(exit) slot++;
				if(slot>=info.lobbyNumSlots||SacForm!B.lobbySlotNumber(slot)!="\x01non"||slot<64&&info.lobbyLockedSlots&1UL<<slot) continue;
				foreach(ref number;slotElement.subForms[0].form.sacElements){
					if(number.id!="munp") continue;
					import std.format: sformat;
					char[8] buffer;
					auto text=sformat(buffer[],"%d",slot+1);
					auto position=slots.subForms[0].offset+slotElement.subForms[0].offset+number.offset;
					auto size=font.getSize(text,FormatSettings());
					if(!bound){
						bindFont(font,rc);
						setFontColor(font,Color4f(1.0f,1.0f,1.0f,1.0f));
						bound=true;
					}
					FormatSettings settings={flowType:FlowType.left,scale:scaling};
					drawText(font,text,offset.x+scaling*(position.x+0.5f*(number.size.x-size.x)),offset.y+scaling*(position.y+0.5f*(number.size.y-size.y)),settings,info,rc);
				}
			}
		}
	}

	Vector2f formTargetMouse; // (the position of the mouse for which formTarget was found)
	void renderForms(scope SacFormState!B[] forms,ref RenderInfo!B info,B.RenderContext rc){
		if(info.mouse.menuMode) formTarget=Target.init;
		formTargetMouse=Vector2f(info.mouse.x,info.mouse.y);
		B.colorHUDMaterialBackend.bind(null,rc);
		B.colorHUDMaterialBackend.setColor(Color4f(1.0f,1.0f,1.0f,1.0f));
		/+//auto sacForm=SacForm!B.get("tsor");
		auto sacForm=SacForm!B.get("thci");
		//auto sacForm=SacForm!B.get("nsol");
		//auto sacForm=SacForm!B.get("rniw");
		//auto sacForm=SacForm!B.get("stls");
		//auto sacForm=SacForm!B.get("ybol");
		//auto sacForm=SacForm!B.get("unmg");
		//auto sacForm=SacForm!B.get("stpo");
		//auto sacForm=SacForm!B.get("tpog");
		//auto sacForm=SacForm!B.get("tpos");
		//auto sacForm=SacForm!B.get("tpok");
		//auto sacForm=SacForm!B.get("tpoc");
		//auto sacForm=SacForm!B.get("tpmc");
		renderSacForm(sacForm,info,rc);+/
		/+auto formInstance=sacFormInstance!B("thci");
		renderForm(formInstance,info,rc);+/
		B.colorHUDMaterialBackend.unbind(null,rc);
		foreach(i,ref form;forms){
			if(i+1<forms.length&&forms[$-1].sacForm.tag=="mmus") continue; // (the summary covers the victory or defeat form under it, which has more buttons here than in the original)
			B.colorHUDMaterialBackend.bind(null,rc);
			renderForm(form,to!ushort(i),info,rc,!info.topFormModal||i+1==forms.length);
			B.colorHUDMaterialBackend.unbind(null,rc);
			renderLobbyChat(form,info,rc); // (below the forms that follow, e.g. a dialog)
			renderGameSettingsMaps(form,info,rc);
			renderMenuTexts(form,info,rc);
			renderKeyboardLists(form,info,rc);
			renderLobbySlotNumbers(form,info,rc);
		}
	}

	void renderShadowCastingEntities3D(R3DOpt options,ObjectState!B state,ref RenderInfo!B info,B.RenderContext rc){
		renderMap(options,state,info,rc);
		renderNTTs!(RenderMode.opaque)(options,state,info,rc);
	}

	void renderOpaqueEntities3D(R3DOpt options,ObjectState!B state,ref RenderInfo!B info,B.RenderContext rc){
		renderMap(options,state,info,rc);
		renderNTTs!(RenderMode.opaque)(options,state,info,rc);
		if(showHitboxes) renderHitboxes(state,info,rc);
	}
	void renderTransparentEntities3D(R3DOpt options,ObjectState!B state,ref RenderInfo!B info,B.RenderContext rc){
		renderSky(state,info,rc);
		renderNTTs!(RenderMode.transparent)(options,state,info,rc);
		if(options.enableWeather){
			rc.information=Vector4f(0.0f,0.0f,0.0f,0.0f);
			weatherVisuals.render(state,rc.cameraPosition,rc);
		}
		renderCreatureStats(state,info,rc);
	}
	static struct R2DOpt{
		int cursorSize;
		bool objectivesOverlay=false;
		int dismissedTipSide=-1;
		int dismissedTipStartTick=-1;
		char[4] dismissedTipText=0;
	}

	static string[string] triggerTextCache;
	string resolveTriggerText(char[4] tag,string mapFolder,string resourceFolder="TRIG.FLDR"){
		if(tag=="\0\0\0\0") return null;
		auto key=mapFolder~"\n"~resourceFolder~"\n"~triggerResourceFilename(tag);
		if(auto cached=key in triggerTextCache) return *cached;
		auto result=genericTriggerText(tag,mapFolder,resourceFolder);
		triggerTextCache[key]=result;
		return result;
	}
	bool triggerSideVisible(int side,int renderSide){
		// TODO?
		return true;
	}
	void triggerPanel(Vector2f position,Vector2f size,Color4f color,B.RenderContext rc){
		B.colorHUDMaterialBackend.bind(null,rc);
		B.colorHUDMaterialBackend.bindDiffuse(whiteTexture);
		B.colorHUDMaterialBackend.setColor(color);
		B.colorHUDMaterialBackend.setTransformationScaled(Vector3f(position.x,position.y,0.0f),Quaternionf.identity(),Vector3f(size.x,size.y,0.0f),rc);
		quad.render(rc);
		B.colorHUDMaterialBackend.unbind(null,rc);
	}
	float triggerTextSize(SacFont!B font,string text,FormatSettings settings){
		return font.getSize(text,settings).y;
	}
	void drawTriggerText(SacFont!B font,string text,Vector2f position,FormatSettings settings,Color4f color,ref RenderInfo!B info,B.RenderContext rc){
		bindFont(font,rc);
		setFontColor(font,color);
		drawText(font,text,position.x,position.y,settings,info,rc);
		unbindFont(font,rc);
	}
	float triggerTextPanel(string text,Vector2f position,float width,float scale,Color4f background,Color4f foreground,ref RenderInfo!B info,B.RenderContext rc){
		auto font=SacFont!B.get(FontType.fnwt);
		FormatSettings settings={flowType:FlowType.left,scale:scale,maxWidth:width-12.0f*scale};
		auto height=triggerTextSize(font,text,settings)+10.0f*scale;
		triggerPanel(position,Vector2f(width,height),background,rc);
		drawTriggerText(font,text,position+Vector2f(6.0f*scale,4.0f*scale),settings,foreground,info,rc);
		return height;
	}
	string triggerSpeakerName(ref TriggerSpeech speech,ObjectState!B state,ref RenderInfo!B info){
		final switch(speech.kind) with(TriggerSpeechKind){
			case creature,sampleOnly:
				if(speech.target&&state.isValidTarget(speech.target)) return getCreatureName(speech.target,state);
				if(speech.creature!="\0\0\0\0") if(auto obj=speech.creature in SacObject!B.objects) return obj.name; // (it has died)
				return null;
			case named:
				if(speech.actor==1) return getShownSideName(info.renderSide,state);
				return resolveTriggerText(speech.speakerName,state.map.mapFolder);
			case god:
				return godToString(cast(TrigGod)speech.actor);
			case narrator:
				if(speech.actor==TrigNarrator.playerWizard) return getShownSideName(speech.side,state);
				return translated(narratorToString(cast(TrigNarrator)speech.actor));
		}
	}
	// original: 0x466430 (<n>, <time>), 0x466090 (hours, minutes and seconds of a number of frames)
	string triggerValueText(int value,ObjectState!B state){
		if(value==TriggerState!B.displayedTimer){
			import nttData: texts;
			auto seconds=max(0,state.trig.gameTimer)/updateFPS;
			auto time=seconds>=3600?format("%02d:%02d:%02d",seconds/3600,seconds/60%60,seconds%60):format("%02d:%02d",seconds/60,seconds%60);
			auto text="uTMG" in texts;
			return text&&(*text).canFind("<time>")?(*text).replace("<time>",time):time;
		}
		auto triggers=state.triggers;
		foreach_reverse(i,offset;triggers.variableOffsets){
			if(offset>value) continue;
			import maplanguage: shownVariableName;
			import std.uni: asUpperCase;
			auto text=shownVariableName(state.map.mapFolder,i,triggers.variableNames);
			if(text.asUpperCase.startsWith("[SIDE]")) text=text[6..$];
			else if(text.startsWith("[CAMPAIGN]")) text=text[10..$];
			if(text.length==4){
				auto localized=resolveTriggerText(cast(char[4])text[0..4],state.map.mapFolder,"TVAR.FLDR");
				if(localized.length) text=localized;
			}
			return text.replace("<n>",format("%d",value<state.trig.variableValues.length?state.trig.variableValues[value]:0));
		}
		return null;
	}
	void renderTriggerStatus(R2DOpt options,ObjectState!B state,ref RenderInfo!B info,B.RenderContext rc){
		auto scale=info.hudScaling;
		auto background=Color4f(0.0f,0.0f,0.0f,0.68f);
		auto foreground=Color4f(1.0f,1.0f,1.0f,1.0f);
		auto boxes=info.fpsVisible||info.frame>=0; // (the FPS box and the frame number are above)
		auto y=(boxes?20.0f:12.0f)*scale;
		int numObjectives=0;
		if(options.objectivesOverlay&&!state.trig.cinematics) foreach(i,flags;state.trig.objectiveFlags){ // (otherwise in the game menu, Mission Objectives)
			if(!(flags&1)||i>=state.triggers.objectives.length) continue;
			if(numObjectives>=6) break;
			numObjectives++;
			auto objective=state.triggers.objectives[i];
			auto text=objective.text.length?objective.text:resolveTriggerText(objective.textTag,state.map.mapFolder,"MOBJ.FLDR");
			text="- "~text;
			auto color=flags&2?Color4f(0.5f,0.5f,0.5f,1.0f):foreground;
			y+=triggerTextPanel(text,Vector2f(12.0f*scale,y),min(360.0f*scale,0.45f*info.width),scale,background,color,info,rc)+4.0f*scale;
		}
		// original: 0x4665b0, 0x466430, white 10 point text with a black shadow, 12 pixels per line
		auto valueY=numObjectives||boxes?y:5.0f*scale; // (below the objectives, if they are shown)
		foreach(value;state.trig.displayedValues){
			auto text=triggerValueText(value,state);
			auto font=SacFont!B.get(FontType.fn10);
			FormatSettings settings={flowType:FlowType.left,scale:scale};
			drawTriggerText(font,text,Vector2f(6.0f*scale,valueY+scale),settings,Color4f(0.0f,0.0f,0.0f,1.0f),info,rc);
			drawTriggerText(font,text,Vector2f(5.0f*scale,valueY),settings,foreground,info,rc);
			valueY+=12.0f*scale;
		}
		if(!state.trig.cinematics&&0<=info.renderSide&&info.renderSide<32){
			auto tip=state.trig.tips[info.renderSide];
			bool dismissed=options.dismissedTipSide==info.renderSide&&options.dismissedTipStartTick==tip.startTick&&options.dismissedTipText==tip.text;
			if(tip.active&&!dismissed){
				auto text=resolveTriggerText(tip.text,state.map.mapFolder)~"\n"~translated("[Esc: dismiss]");
				auto width=min(520.0f*scale,0.75f*info.width);
				triggerTextPanel(text,Vector2f(0.5f*(info.width-width),64.0f*scale),width,scale,Color4f(0.08f,0.10f,0.16f,0.85f),foreground,info,rc);
			}
		}
	}
	enum triggerContinueIconSize=32.0f;
	enum triggerContinueExtraHeight=34.0f;
	// pictures of the gods that speak: films in data/anims (original: 0x473980), 128x128 at 640x480, with a burning ring
	// on top of them; the panel is below (0x474340)
	enum godPictureSize=128;
	enum godPictureOffset=96-ChatMessage!B.topOffset; // the center is at 96/480 of the height (0x473d80)
	struct GodFilm{
		int god,emotion;
		SmkFilm film;
	}
	Array!(GodFilm*) godFilms; // those that the triggers of the map use
	SmkFilm godFrameFilm;
	SmkPlayer godPlayer,godFramePlayer;
	B.Texture godPictureTexture,godFrameTexture;
	Trigger[] godFilmTriggers; // (for which the films are loaded)
	void unloadGodFilms(){
		foreach(film;godFilms.data){
			import core.stdc.stdlib: free;
			destroy(*film);
			free(film);
		}
		godFilms=Array!(GodFilm*).init;
		destroy(godFrameFilm);
		godPlayer.reset();
		godFramePlayer.reset();
		godFilmTriggers=null;
	}
	// loads the compressed films of the gods that may speak in the game, null: none
	void loadGodFilms(Triggers!B triggers){
		if(triggers&&triggers.trig.triggers is godFilmTriggers) return;
		unloadGodFilms();
		if(!triggers) return;
		godFilmTriggers=triggers.trig.triggers;
		foreach(trigger;godFilmTriggers) foreach(action;trigger.actions){
			int god=0,emotion=0;
			if(auto speech=cast(TrigSpeechGodSaysTextWithSampleAction)action) god=cast(int)speech.god;
			else if(auto speech=cast(TrigSpeechWithTextAction)action){
				if(auto actor=cast(TrigActorGod)speech.actor) god=cast(int)actor.god;
				emotion=triggerSpeechEmotion(speech.speaks);
			}
			if(!god||godFilms.data.any!(film=>film.god==god&&film.emotion==emotion)) continue;
			auto name=godFilmName(cast(TrigGod)god,emotion);
			if(!name.length) continue;
			import core.stdc.stdlib: malloc;
			import core.lifetime: emplace;
			auto film=cast(GodFilm*)enforce(malloc(GodFilm.sizeof),"out of memory");
			emplace(film);
			film.god=god, film.emotion=emotion;
			godFilms~=film; // (also if there is no picture, so that there is only one warning)
			loadGodFilm(film.film,name);
		}
		if(!godFilms.data.any!(film=>film.film.loaded)) return;
		loadGodFilm(godFrameFilm,"frame128");
		foreach(film;godFilms.data) if(film.film.loaded) godPlayer.prepare(film.film);
		if(godFrameFilm.loaded) godFramePlayer.prepare(godFrameFilm);
		if(!godPictureTexture){
			static B.Texture makeTexture(){
				import dlib.image.unmanaged: UnmanagedImageRGBA8;
				import dlib.core.memory: New;
				auto image=New!UnmanagedImageRGBA8(godPictureSize,godPictureSize);
				image.data[]=0;
				return B.makeInterfaceTexture(image);
			}
			godPictureTexture=makeTexture();
			godFrameTexture=makeTexture();
		}
	}
	static string godFilmName(TrigGod god,int emotion){ // original: 0x47b370 (gods), 0x47b710 (emotions), 0x4d0178 (table of files)
		string name;
		switch(god) with(TrigGod){
			case persephone: name="pers"; break;
			case james: name="james"; break;
			case charnel: name="charnel"; break;
			case stratos: name="stratos"; break;
			case pyro: name="pyro"; break;
			default: return null;
		}
		switch(emotion) with(TrigEmotion){
			case anger: return name~"_angry";
			case happiness: return name~"_happy";
			default: return name~"_normal"; // (also sadness)
		}
	}
	private static void loadGodFilm(ref SmkFilm film,string name){
		auto filename=findFileIgnoringCase(["data","anims",name~".smk"]);
		string error;
		if(filename) try{
			import std.stdio: File;
			auto file=File(filename,"rb");
			Array!ubyte data;
			data.length=to!size_t(file.size);
			if(data.length) enforce(file.rawRead(data.data).length==data.length,"cannot read the file");
			error=film.load(data);
			if(!error&&(film.width!=godPictureSize||film.height!=godPictureSize)) error="bad picture size";
		}catch(Exception e) error=e.msg;
		else error="file not found";
		if(!error) return;
		destroy(film);
		stderr.writeln("warning: no picture of speaking gods from data/anims/",name,".smk (",error,")");
	}
	SmkFilm* godFilm(ref TriggerSpeech speech){ // null: there is no picture
		if(speech.kind!=TriggerSpeechKind.god) return null;
		foreach(film;godFilms.data)
			if(film.god==speech.actor&&film.emotion==speech.emotion) return film.film.loaded?&film.film:null;
		return null;
	}
	int godPictureHeight(ref TriggerSpeech speech){ return godFilm(speech)?godPictureOffset+godPictureSize/2:0; } // (above the panel)
	void renderGodPicture(ref TriggerSpeech speech,ObjectState!B state,ref RenderInfo!B info,int yOffset,B.RenderContext rc){
		auto film=godFilm(speech);
		if(!film) return;
		int playing,visible;
		godPictureTicks(speech,state.trig,playing,visible);
		static bool update(ref SmkPlayer player,ref SmkFilm film,int ticks,B.Texture texture,bool transparentBackground){
			auto position=cast(int)(min(100000L*ticks/(updateFPS*film.frameTime),int.max));
			final switch(player.show(film,position)) with(SmkPlayer.Result){
				case unchanged: return true;
				case changed:
					player.copyTo(texture.image.data,transparentBackground);
					B.updateTexture(texture,true);
					return true;
				case damaged:
					stderr.writeln("warning: a film in data/anims is damaged");
					destroy(film);
					return false;
			}
		}
		auto showPicture=update(godPlayer,*film,playing,godPictureTexture,true);
		auto showFrame=godFrameFilm.loaded&&update(godFramePlayer,godFrameFilm,visible,godFrameTexture,false);
		if(!showPicture) return;
		auto alpha=1.0f;
		auto sinceStart=state.trig.tick-speech.startTick, sinceClose=state.trig.tick-speech.closeTick;
		if(speech.closeTick>=0) alpha=1.0f-float(sinceClose)/godFadeTicks;
		else if(sinceStart<speech.intro) alpha=float(sinceStart)/speech.intro;
		alpha=max(0.0f,min(alpha,1.0f));
		auto scale=info.hudScaling, size=godPictureSize*scale;
		auto position=Vector3f(floor(0.5f*(info.width-size)),floor((yOffset+godPictureOffset)*scale-0.5f*size),0.0f);
		B.hudMaterialBackend.bind(null,rc);
		B.hudMaterialBackend.setTransformationScaled(position,Quaternionf.identity(),Vector3f(size,size,0.0f),rc);
		B.hudMaterialBackend.setAlpha(alpha);
		B.enableTransparency(); // original: 0x10000 (opaque except for the background), 0x11008 while it appears or disappears
		B.hudMaterialBackend.bindDiffuse(godPictureTexture);
		quad.render(rc);
		if(showFrame){
			B.enableAdditive(); // original: 0x12008
			B.hudMaterialBackend.bindDiffuse(godFrameTexture);
			quad.render(rc);
			B.enableTransparency();
		}
		B.hudMaterialBackend.setAlpha(1.0f);
		B.hudMaterialBackend.unbind(null,rc);
	}
	void triggerSpeechLayout(ref TriggerSpeech speech,ObjectState!B state,ref RenderInfo!B info,int yOffset,out Vector2f position,out Vector2f size,out string body,out int textWidth,out int textHeight){
		auto scale=info.hudScaling;
		auto font=SacFont!B.get(FontType.fn10);
		body=resolveTriggerText(speech.text,state.map.mapFolder);
		if(speech.quoted&&body.length){ // (original: 0x4735a0)
			static string unquoted,quoted;
			if(body !is unquoted){
				quoted='"'~body~'"';
				unquoted=body;
			}
			body=quoted;
		}
		auto measureSettings=FormatSettings(FlowType.left,1.0f,ChatMessage!B.maxWidth);
		auto measuredSize=font.getSize(body,measureSettings);
		textWidth=to!int(measuredSize.x),textHeight=to!int(measuredSize.y);
		auto pixelHeight=ChatMessage!B.additionalBoxHeight+textHeight+(speech.pauseForInput?to!int(triggerContinueExtraHeight):0);
		size=Vector2f(ChatMessage!B.boxWidth*scale,pixelHeight*scale);
		position=Vector2f(0.5f*(info.width-size.x),yOffset*scale);
	}
	void triggerContinueGeometry(Vector2f panelPosition,Vector2f panelSize,float scale,out Vector2f position,out Vector2f size){
		size=Vector2f(triggerContinueIconSize*scale,triggerContinueIconSize*scale);
		position=Vector2f(panelPosition.x+panelSize.x-34.0f*scale,panelPosition.y+panelSize.y-34.0f*scale);
	}
	bool isOnTriggerSpeechContinue(int speechId,ObjectState!B state,Vector2f center,ref RenderInfo!B info){
		int yOffset=ChatMessage!B.topOffset;
		foreach(ref speech;state.trig.speeches){
			if(speech.startTick<0||!triggerSideVisible(speech.side,info.renderSide)) continue;
			Vector2f panelPosition,panelSize;
			string body;
			int textWidth,textHeight;
			yOffset+=godPictureHeight(speech);
			triggerSpeechLayout(speech,state,info,yOffset,panelPosition,panelSize,body,textWidth,textHeight);
			if(!body.length) continue;
			if(speech.id==speechId){
				if(!speech.pauseForInput) return false;
				Vector2f position,size;
				triggerContinueGeometry(panelPosition,panelSize,info.hudScaling,position,size);
				return position.x<=center.x&&center.x<=position.x+size.x&&position.y<=center.y&&center.y<=position.y+size.y;
			}
			yOffset+=to!int(panelSize.y/info.hudScaling)+ChatMessage!B.gapSize;
		}
		return false;
	}
	void renderTriggerSpeeches(ObjectState!B state,ref RenderInfo!B info,B.RenderContext rc){
		auto scale=info.hudScaling;
		auto font=SacFont!B.get(FontType.fn10);
		int yOffset=ChatMessage!B.topOffset;
		foreach(ref speech;state.trig.speeches){
			if(speech.startTick<0||!triggerSideVisible(speech.side,info.renderSide)) continue;
			Vector2f position,size;
			string body;
			int textWidth,textHeight;
			renderGodPicture(speech,state,info,yOffset,rc);
			yOffset+=godPictureHeight(speech);
			triggerSpeechLayout(speech,state,info,yOffset,position,size,body,textWidth,textHeight);
			if(!body.length) continue;
			triggerPanel(position,size,Color4f(0.0f,0.0f,0.0f,174.0f/255.0f),rc);

			auto speaker=triggerSpeakerName(speech,state,info);
			auto titleFont=SacFont!B.get(FontType.fn12);
			auto titleSettings=FormatSettings(FlowType.left,scale);
			auto titleSize=titleFont.getSize(speaker,titleSettings);
			auto titlePosition=Vector2f(0.5f*(info.width-titleSize.x),(yOffset+ChatMessage!B.titleOffset)*scale);
			drawTriggerText(titleFont,speaker,titlePosition,titleSettings,Color4f(0.0f,1.0f,1.0f,1.0f),info,rc);

			auto settings=FormatSettings(FlowType.left,scale,ChatMessage!B.maxWidth*scale);
			auto textPosition=Vector2f(floor(0.5f*(info.width-textWidth*scale)),floor((yOffset+ChatMessage!B.messageOffset)*scale));
			drawTriggerText(font,body,textPosition,settings,Color4f(1.0f,1.0f,1.0f,1.0f),info,rc);
			if(speech.pauseForInput){
				Vector2f continuePosition,continueSize;
				triggerContinueGeometry(position,size,scale,continuePosition,continueSize);
				B.hudMaterialBackend.bind(null,rc);
				B.hudMaterialBackend.bindDiffuse(triggerContinueIcon);
				B.hudMaterialBackend.setTransformationScaled(Vector3f(continuePosition.x,continuePosition.y,0.0f),Quaternionf.identity(),Vector3f(continueSize.x,continueSize.y,0.0f),rc);
				B.hudMaterialBackend.setAlpha(1.0f);
				B.enableTransparency();
				quad.render(rc);
				B.hudMaterialBackend.unbind(null,rc);
				if(auto label="tpMS" in texts){ // SMpt.TEXT
					auto labelSettings=FormatSettings(FlowType.left,scale);
					auto labelSize=font.getSize(*label,labelSettings);
					auto labelPosition=Vector2f(continuePosition.x-4.0f*scale-labelSize.x,continuePosition.y+16.0f*scale-0.5f*labelSize.y);
					if(fonts[font.type]) labelPosition-=1.5f*scale*getFreetypeOffset(font);
					drawTriggerText(font,*label,labelPosition,labelSettings,Color4f(1.0f,1.0f,1.0f,1.0f),info,rc);
				}
			}
			yOffset+=to!int(size.y/scale)+ChatMessage!B.gapSize;
		}
	}
	void renderTriggerCinematics(ObjectState!B state,ref RenderInfo!B info,B.RenderContext rc){
		auto amount=max(0.0f,min(info.triggerCinematicsAmount,1.0f));
		if(amount<=0.0f) return;
		auto barHeight=amount*info.height/8.0f;
		auto black=Color4f(0.0f,0.0f,0.0f,1.0f);
		triggerPanel(Vector2f(0.0f,0.0f),Vector2f(info.width,barHeight),black,rc);
		triggerPanel(Vector2f(0.0f,info.height-barHeight),Vector2f(info.width,barHeight),black,rc);
	}
	void renderTriggerFade(ObjectState!B state,ref RenderInfo!B info,B.RenderContext rc){
		auto amount=state.trig.fade.amount;
		if(amount<=0.0f||info.gameBlackedOut||info.loadingScreenVisible) return; // (before the start: the forms are shown, e.g. while waiting for players)
		amount=min(amount,1.0f);
		Color4f color;
		final switch(cast(TrigColor)state.trig.fade.color) with(TrigColor){
			case black,clear: color=Color4f(0.0f,0.0f,0.0f,amount); break;
			case white: color=Color4f(1.0f,1.0f,1.0f,amount); break;
			case red: color=Color4f(1.0f,0.0f,0.0f,amount); break;
		}
		triggerPanel(Vector2f(0.0f,0.0f),Vector2f(info.width,info.height),color,rc);
	}
	// as the original (Sacrifice.exe 0x407e20): drawn after the forms, so they fade out as well
	void renderScreenFade(ref RenderInfo!B info,B.RenderContext rc){
		auto amount=min(info.screenFade,1.0f);
		if(!(amount>0.0f)) return;
		triggerPanel(Vector2f(0.0f,0.0f),Vector2f(info.width,info.height),Color4f(0.0f,0.0f,0.0f,amount),rc);
	}
	// (original: values on the screen and speech are drawn with the scene, 0x452f4c, below the forms, 0x40ae3b)
	void renderTriggerPresentation(R2DOpt options,ObjectState!B state,ref RenderInfo!B info,B.RenderContext rc){
		renderTriggerCinematics(state,info,rc);
		renderTriggerStatus(options,state,info,rc);
		renderTriggerSpeeches(state,info,rc);
	}

	void renderEntities2D(R2DOpt options,ObjectState!B state,NetworkState!B networkState,scope SacFormState!B[] forms,ref RenderInfo!B info,B.RenderContext rc){
		if(info.mouse.visible){
			if(state&&!state.trig.cinematics){
				renderTargetFrame(state,info,rc);
				renderHUD(state,info,rc);
				renderText(state,info,rc);
			}
			renderGameBlackout(info,rc);
			renderMenuTunnel(info,rc);
			renderLoadingScreen(info,rc);
			renderSynchronizationForm(info,rc);
			renderChatMessages(state,networkState,info,rc);
			renderFPS(info,rc);
			renderFrameNumber(info,rc);
			renderStatusLabel(info,rc);
			renderReplayBar(info,rc);
			renderNetworkProgress(info,rc);
			if(state&&!info.loadingScreenVisible) renderTriggerPresentation(options,state,info,rc);
			renderForms(forms,info,rc);
			renderRectangleSelectFrame(info,rc);
			if(state) renderTriggerFade(state,info,rc);
			renderScreenFade(info,rc);
			// original: cinematics hide all of the interface (0x4534e5) including the cursor (0x40ae57), a form shows it again (0x451da5)
			// there is no cursor on the loading screen either
			if(!info.loadingScreenVisible&&(!state||!state.trig.cinematics)||forms.length){
				if(state&&!state.trig.cinematics) renderPlayerCursor(options.cursorSize,state,info,rc);
				renderCursor(options.cursorSize,state,info,rc);
				if(!info.replayBar.visible||info.replayBar.hovered==ReplayButton.none) renderMouseoverBox(options.cursorSize,state,forms,info,rc);
				else if(auto description=ReplayBar.description(info.replayBar.hovered)) renderMouseoverText(description,options.cursorSize,info,rc);
			}
		}else{
			if(state&&!state.trig.cinematics){
				renderHUD(state,info,rc);
				renderText(state,info,rc);
				renderPlayerCursor(options.cursorSize,state,info,rc);
			}
			renderGameBlackout(info,rc);
			renderMenuTunnel(info,rc);
			renderLoadingScreen(info,rc);
			renderSynchronizationForm(info,rc);
			renderChatMessages(state,networkState,info,rc);
			renderFPS(info,rc);
			renderFrameNumber(info,rc);
			renderStatusLabel(info,rc);
			renderReplayBar(info,rc);
			renderNetworkProgress(info,rc);
			if(state){
				if(!info.loadingScreenVisible) renderTriggerPresentation(options,state,info,rc);
				renderTriggerFade(state,info,rc);
			}
			renderScreenFade(info,rc);
		}
	}
}

