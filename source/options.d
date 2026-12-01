// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

import ntts: God;
import hotkeys_: Hotkeys;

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

struct Options{
	// graphics options
	int width=1280, height=720;
	bool detectResolution=false;
	bool resizableWindow=false;
	bool enableFullscreen=false;
	bool captureMouse=false;
	bool focusOnStart=false;
	float scale=1.0f;
	bool scaleToFit=true;
	bool centerViewport=true;
	float aspectDistortion=1.2f;
	float sunFactor=1.0f;
	float ambientFactor=1.0f;
	int shadowMapResolution=1024;
	bool enableWidgets=true;
	bool enableMapBottom=true;
	bool enableBloodStains=true; // blood on the ground (--no-blood-stains)
	bool enableScars=true; // scorch marks, cracks, ... of spells on the ground (--no-scars)
	bool enableFog=false;
	bool enableSSAO=false;
	bool enableNttLighting=false;
	bool enableGlow=true;
	bool enableLights=false; // dynamic entity and effect lighting
	float glowBrightness=0.5;
	bool enableAntialiasing=true;
	int cursorSize=-1;
	bool freetypeFonts=true;
	bool pixelPerfectForms=true; // forms drawn at their native size into a texture, then scaled (--no-pixel-perfect-forms)
	FormFilterMode formFilter=FormFilterMode.sharpBilinear;
	bool printFps=false;
	// Client-only cosmetic; never included in network or simulation settings.
	bool localChristmas=false;
	// audio options
	float volume=1.0f;
	float musicVolume=1.0f;
	bool lobbyMusic=true; // music of the original's menus in the lobby (--no-lobby-music)
	bool lobbyTunnel=false; // the moving tunnel of the original's menus behind the lobby (--lobby-tunnel; the original's lobby has a black background)
	float soundVolume=1.0f;
	string voiceFolder="local"; // folder in data/ with the localized voices, e.g. "Lokal" (Polish)
	bool advisorHelpSpeech=true;
	bool objectivesOverlay=false; // the shown mission objectives at the top left (--objectives-overlay; otherwise only in the game menu, as in the original)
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
	// player-specific settings
	God god;
	Settings settings;
	bool randomGods=false;
	bool randomSpellbook=false;
	// global settings
	bool noMap=false;
	string[] mapList; // (--map-list: the maps that the host can choose in the lobby, otherwise those in the folder maps)
	int[] teamSizes;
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
	float damageFactor=1.0f;
	float[] damageFactors;
	float botDamageFactor=1.0f;
	float[] botDamageFactors;
	// global game mode settings:
	GameMode gameMode=GameMode.skirmish;
	int gameModeParam;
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
	bool terrainScars=true; // scars on the terrain in the game state (--no-terrain-scars disables them for everyone)
	int maxScarTextures=256; // number of scarred terrain cells (original: 'mscr', 32 to 256, default 256)
	bool alwaysOnMinimap=false;
	bool betaPatchBots=false;
	bool aiSides=true;
	int delayStart=0;
	bool yieldWhileLoading=true; // map and game loading return to the main loop in between (using a Fiber), so the loading screen is drawn (--no-yield-while-loading: load at once)
	float startCountdown=3.0f; // seconds added uniformly to the synchronized start delays at game start, shown with a loading bar (host setting, 0 disables)
	// zerotier
	string zerotierIdentity="zerotier-identity";
	ulong zerotierNetwork=0;
	// multiplayer
	bool host=false;
	int numSlots=1;
	bool autoStart=false; // host: start once all slots are occupied (otherwise with the Start button in the lobby)
	bool lobby=false; // local game: set up the game in the lobby (otherwise it starts right away)
	string joinIP="";
	bool testLag=false;
	bool testRenderDelay=false;
	bool advertiseGame=true;
	bool dumpTraffic=false;
	bool dumpNetworkStatus=false;
	bool dumpNetworkSettings=false;
	bool checkDesynch=true;
	bool stutterOnDesynch=true; // TODO: disable this by default once that works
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
	string recordingFolder="";
	bool compressRecording=true;
	int logCore=0;
	string playbackFilename="";
	string continueFilename="";
	int continueFrame=int.min;
	bool quickContinue=true;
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
	bool observerMinimap=false;
	int slot=-1;
	int team=-1;
	char[4] wizard="";
	immutable(SpellSpec)[] spellbook;
	int level=9;
	int souls=12;

	int minLevel=1;
	int maxLevel=9;
	float xpRate=1.0f;

	bool pauseOnDrop=true;
	bool refuseGreenSouls=false;
	bool randomGod=false; // god chosen at random when the game starts (network games)
	// (remember to update Network!B.initSlots)
	// TODO: automate
}
