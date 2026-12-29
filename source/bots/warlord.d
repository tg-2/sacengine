// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// "Warlord": a computer opponent that plays to win. It has no counterpart in the original game (for the port of the
// original ai, see shiny.d). It acts through the same orders and spells as other sides and pays the same costs. Its
// knowledge is similar to the one of the original ai, but it does not get the larger sight range: it knows enemy creatures
// and wizards that its side has seen in the last 43 seconds, all buildings, and the souls without an owner.
//
// All decisions are recomputed from the state several times per second. What little it remembers is in WarlordAI,
// which is copied and serialized together with its side.
module bots.warlord;

import state, sacobject, sacspell, spells, sids, nttData, stats, util;
import bots.shiny: SideType;
import ntts: Creature;
import options: GameMode;
import animations: AnimationState;
import dlib.math, dlib.math.portable;
import std.algorithm: among, canFind, max, min, move, startsWith;
private alias SpellType=sacspell.SpellType; // (conflicts with spells.SpellType)

enum WarlordMode{
	build,   // the wizard collects souls, builds manaliths and converts, the army escorts him
	attack,  // the army leads: to an enemy altar or manalith, to map creatures or to an own manalith in danger
	retreat, // back to the own altar
}
enum WarlordObjective{ // what the main army and the wizard do
	none,
	souls,   // collect blue souls
	fount,   // build a manalith
	convert, // convert a soul
	site,    // destroy a manalith or shrine
	camp,    // kill map creatures for their souls
	defend,  // an own building
	siege,   // desecrate an enemy altar
	hunt,    // an enemy wizard without an army
	release, // a guardian: an own creature that is killed for its soul
	hold,    // stay at a place (only as a goal, see WarlordGoals)
}

// what somebody outside of the game state wants the bot to do, see planWarlord
struct WarlordGoals{
	WarlordObjective objective; // followed until it is reached or impossible, then the bot decides again
	int id=0;          // building
	Vector3f position;
	int raid=0;        // building id: the next raid goes there
	int guard=0;       // building id: gets one more guardian as soon as the wizard is there
	enum maxCreatures=4;
	char[4][maxCreatures] creatures="\0\0\0\0"; // summon these if possible
	int numCreatures=0;
	float boldness=1.0f; // how strong the own creatures are taken to be when the bot decides where to fight
	bool raids=true;
	// a spell that does not start although it is ordered again and again: something else in the meantime
	char[4] triedSpell="\0\0\0\0", blockedSpell="\0\0\0\0";
	int tries=0, triedFrame=0, blockedFrame=0;
}

struct WarlordAI{
	WarlordMode mode;
	int modeFrame=0;      // frame of the last change of mode
	int targetAltar=0;    // building id of the enemy altar that is attacked
	Vector3f marchPoint;  // where the army is sent
	Vector3f marchFacing; // direction of the march
	int marchFrame=0;     // frame of the last change of marchPoint
	int holdFrame=0;      // the army waits for stragglers since this frame
	int desecrateFrame=0; // the current desecration was started in this frame (0: none)
	WarlordObjective objective;
	int objectiveId=0;          // site or soul
	Vector3f objectivePosition;
	int objectiveFrame=0;       // since when
	int planFrame=0;            // last choice of the objective
	float enemyEstimate=0.0f;   // strength of the enemies, including what was not seen
	int teleportSite=0, teleportFrame=0; // the army gathers for a teleport to this building since this frame
	// raiders: small groups that attack or defend manaliths elsewhere on the map
	enum maxSquads=3, squadSize=6;
	int[maxSquads*squadSize] squadMembers=0;
	int[maxSquads] squadTargets=0; // building id
	int[maxSquads] squadFrames=0;  // last frame with something to do
	Vector3f errand;      // where the wizard goes to build or convert
	int errandFrame=0;    // since when
	int errandBlockedFrame=0; // no errands until this frame (the last one took too long)
	// the last spell: no more damage than necessary
	int spellTarget=0, spellFrame=0;
	float spellHealth=0.0f; // expected health of the target afterwards
	// length of the way to the last goals, relative to the straight line
	enum maxWays=6;
	Vector3f[maxWays] wayTo;
	float[maxWays] detours=1.0f;
	int[maxWays] wayFrames=0;
	int huntBlockedFrame=0; // no hunt until this frame (the last one took too long)
	// set by the triggers of the map ("Set AI"), as for the original ai
	bool paused=false;
	float aggression=1.0f; // 0: only defends itself, between: attacks need more superiority
}

private enum{ // (tuned in matches against the original ai)
	loneRange=60.0f,           // an enemy wizard this close kills creatures that are far from the own one
	loneStrength=1.4f,         // if they have less than this many times his strength
	stayRange=100.0f,          // the wizard does not go farther away from an army in battle
	secondRange=170.0f,        // the mana for the second manalith is saved if it is this close
	saveSouls=2,               // with this many souls, the mana is saved for a creature
	summonBoost=2.5f,          // and it comes before other spells
	fightConvert=1,            // sac doctors are also called in a fight, if the wizard is safe
	convertMana=500.0f,        // least mana for the way to souls to convert
	lastValue=2.5f,            // more for the defense of the last manalith
	secondPressure=0.9f,       // up to this pressure, the mana for the second manalith is saved
	closeAltars=450.0f,        // with enemies this close to the own altar, manaliths are guarded at once
	hoarBack=8.0f,             // distance of the manahoars behind the wizard, they must not stand in his way
	counterPower=2.0f,         // how much the choice of creatures depends on those of the enemy
	expectedSouls=8.0f,        // weight of the usual creatures of an enemy god before any creature is seen, in souls
	lockWizard=2,              // small creatures whose shots stun stay on the closest enemy wizard, shielded or not: two of them take a third of his time
	againstRaising=2,          // creatures that interrupt the enemy wizard who can raise his dead creatures
	guardSpells=1.5f,          // a guardian should survive this many times the two strongest spells of an enemy wizard
	guardHits=3.0f,            // and this many hits of the strongest creature
	guardWeak=0.35f,           // health of a guardian: the next one takes his place now, not once the building is alone
	lastGuards=2,              // guardians of the only manalith, once the opening is over: without it, the game is lost
	lastGuardTime=90,          // seconds, before that the second manalith is more important
	spellReach=100.0f,         // raiders stay this far away from enemy wizards on their way
	exposedWay=5.0f,           // a part of the way within reach counts as this many times its length
	nearHome=1.6f,             // of an enemy manalith next to the own altar: he can teleport there and desecrate at any time
	poorGuard=0.2f,            // a creature that would last less than this is not given away, except for the last manalith
	reserveSouls=9,            // from this many souls on, a sturdy creature is kept ready for the place of a guardian
	reserveMana=700.0f,        // least mana for that
	pokeMana=100.0f,           // that has to be left after a cheap spell in a good moment
	pokePause=5.0f,            // seconds between such spells at a wizard without shield
	shootingGuard=0.35f,             // value of a shooter on the ground as a guardian against flying melee creatures
	leastGuard=0.6f,           // otherwise, it is only worth it for a building that is under attack
	dodging=1,                   // leave the place of an eruption or explosion before it happens
	armyDodges=1,               // the creatures as well
	doublePressure=1,          // raid while the enemy wizard is busy in a fight: he cannot save his souls and a manalith at once
	busyRange=130.0f,          // of the own army: he is busy there,
	busySafe=170.0f,           // and it takes time to come back to the building
	waitMana=350.0f,           // even in danger, the wizard waits for this much mana if he gets a better creature then
	waitManaAlone=80.0f,       // and for this much if the enemies near him are stronger than his army there
	pressTaste=2.5f,           // more for creatures that put pressure on enemy wizards, while there are few of them
	pressWizard=0.25f,         // importance of an enemy wizard for creatures that hurt him from a distance
	rootedWizard=1.2f,         // while he has to stand still for a spell, and they can hit him in time
	massShooters=1.0f,         // less for each creature of the same kind (others: 2), if the enemy needs Soul Wind against shooters
	preyRange=170.0f,          // the wizard goes for single enemy creatures this far away,
	preyDistance=42.0f,        // up to this distance
	preyStrength=1.5f,         // if they have less than this many times his strength
	dodgeDamage=0.3f,          // of the health: worth a teleport
	fightMana=300.0f,          // that has to be left after a shield in a fight
	fightShield=1200.0f,       // value of a shield in a fight
	lifeShieldRange=65.0f,     // it halves all damage and costs nothing, so not only once a creature is hurt
	shieldFirst=1,             // against creatures that stun or pull the wizard
	catchRange=35.0f,          // so much earlier than they can do it
	catcherValue=2.5f,         // of damage to such a creature while the wizard has no shield
	evade=1,                   // the wizard does not stand next to creatures that hit hard, guardians are such creatures as well
	evadeRange=18.0f,
	evadeHits=0.2f,            // their next hits together, as a part of his health
	denyValue=40.0f,           // of a manafount that an enemy with at most one manalith could use, in souls
	rainbowValue=1.6f,         // it heals several creatures at once, good players use it a lot
	keyMana=400.0f,            // that has to be left after the speed up of a creature in a fight
	guardSlime=700.0f,         // of a flying guardian, while the army attacks its building
	finishValue=150.0f,        // of the altar of an enemy with one manalith, no mana and no creatures, in souls
	guardBite=1.5f,            // guardians do more damage than others, and heal themselves with it
	hurryDetour=12.0f,         // for souls on the way to a building under attack
	keepAway=1,                // creatures do not chase enemies to buildings with strong guardians
	guardReach=36.0f,          // guardians come this far from their building
	moleDistance=20.0f,        // closer souls are collected on foot
	moleValue=600.0f,
	moleSafe=45.0f,            // distance of an enemy wizard from the way of the soul
	rangedTaste=2.0f,          // for creatures that shoot, if the guardians of the enemy heal themselves
	recoverRange=200.0f,       // the wizard fetches souls this far away, even next to enemies
	recoverHealth=0.3f,        // if he keeps this much of his health
	shieldRange=110.0f,        // from an enemy: the wizard shields himself before a fight
	pressShare=0.4f,           // of the souls in the army for creatures that put pressure on enemy wizards,
	pressArmy=2,               // after the first ones
	pressSouls=3,              // (large creatures do not count)
	allyShare=0.8f,            // of the strength of allied creatures nearby
	helpShare=0.5f,            // value of the buildings of allies
	runnerShare=1.4f,          // value of manafounts for the one who runs
	tasteLevel=7,              // up to this level, creatures are chosen like good players do
	siegeTime=25.0f,           // guardians that take longer are left alone
	bombRange=25.0f,           // sticky bombs and blight mites are only thrown from close by
	forwardValue=0.5f,         // more for manaliths near the enemy that can be guarded well
	aidValue=40.0f,            // of helping an ally who fights against more enemies, in souls
	rareCreatures=2,           // of a kind that good players seldom use
	raidSafe=250.0f,           // no raid if an enemy wizard is closer to the building
	raidWary=150.0f,           // raiders notice a wizard this far away
	windValue=600.0f,          // least value of the enemies that a Soul Wind has to hit
	gangHelp=0.6f,             // part of the strength of its allies that helps an attacked enemy
	unseenFoe=1200.0f,         // expected strength of such an ally
	runMana=600.0f,            // mana that has to be left after speeding up
	thinkPeriod=6,             // frames
	// economy
	wantedManahoars=4,         // (one more for each manalith after the second one)
	maxManahoars=6,
	manahoarShare=0.34f,       // of the own souls
	wantedManaliths=2,         // before the attack
	flyingBonus=1.6f,          // for the choice of creatures: many creatures cannot reach flying ones
	convertRange=140.0f,       // the wizard goes for enemy souls in this range
	errandRange=120.0f,        // and for manafounts in this range
	soulRange=120.0f,          // and for blue ones in this range
	shrineDistance=250.0f,     // no shrine closer than this to the own altar or another shrine
	minShrineSouls=4,          // souls to convert that are worth a shrine
	richRange=250.0f,          // the same if there is plenty of mana
	// attack
	armyShare=0.75f,           // attack when this share of the souls is in the army
	minArmySouls=5,            // and it has at least this many souls (or the enemy is weak)
	attackMana=750.0f,         // and the wizard has this much mana
	loneRatio=0.9f,            // a wizard without an army fights against weaker enemies than this
	retreatRatio=0.45f,        // retreat when the own forces are weaker than this, relative to the enemies nearby
	marchStep=45.0f,
	holdTime=6,                // seconds, longest time to wait for stragglers
	gatherRange=50.0f,         // the army waits for the wizard if he is farther away
	forgetTime=25.0f,          // seconds after which an enemy that was seen somewhere is not expected there any more
	siteRange=200.0f,          // enemy manaliths and shrines in this range of the army are destroyed
	expansionValue=1.0f,       // of manaliths after the second one
	defendValue=40.0f,         // of an own building in danger, in souls
	huntValue=12.0f,           // of an enemy wizard without an army
	huntTime=30,               // seconds
	huntRatio=2.0f,            // superiority for that
	siegeValue=100.0f,         // value of an enemy altar, in souls
	siegeRange=250.0f,         // near the enemy altar: save mana for the desecration
	huntDelay=25,              // seconds after which a wizard who survives the desecration is hunted
	teleportGain=250.0f,       // shortest distance that is worth a teleport
	teleportMana=1500.0f,
	// raids
	raidShare=0.2f,            // of the souls in the army
	raiderShare=0.25f,         // of the souls in the army that should be fast creatures
	guardRatio=1.4f,           // guarded buildings are attacked with this superiority
	raidArmy=10,               // no raids with a smaller army,
	raidSuperiority=1.2f,      // unless it is superior
	raiderSouls=2,             // largest size of a raider
	minMainSouls=9,            // least souls of the main army for raids and for summoning raiders
	soulValue=4.0f,            // of a blue soul
	campValue=2.5f,            // of a soul of map creatures
	convertValue=3.0f,         // of a converted soul
	enemyBase=1800.0f,         // expected strength of an enemy that was not seen
	siteRatio=0.4f,            // the army leaves for enemy buildings if it is this strong, relative to all enemies
	siegeRatio=0.4f,           // the same for the enemy altar
	engageRatio=1.1f,          // the army avoids places with more enemies
	guardedArmy=8,             // souls in the army for each guardian
	guardShare=0.4f,           // of all souls, for guardians
	releaseShare=0.4f,         // with more, it may be worth to kill one of them
	guardMana=800.0f,          // least mana for them (the first one and those in an emergency need less)
	raidCourage=1.0f,          // raiders avoid stronger enemies than this
	raidThreat=100.0f,         // strength of enemies near a building that asks for a reaction
	threatRange=130.0f,        // for these enemies
	// plans
	objectiveBonus=1.35f,      // for the current objective
	walkingSpeed=9.0f,
	// battle
	wildRange=60.0f,           // map creatures farther away are ignored
	duelRange=70.0f,           // a lone enemy wizard is only fought in this range
	wizardPriority=0.08f,      // of the enemy wizard as a target for creatures
	wizardDamage=0.8f,         // value of damage to him
	lowMana=300.0f,            // the wizard goes where he gets mana
	runHealth=0.35f,           // the wizard runs when he has less health than this
	battleRatio=0.3f,          // weaker enemies do not change the plans
	focusRange=80.0f,          // creatures pick their targets in this range
	guardRange=120.0f,         // before the attack the army fights in this range of the wizard
	attackRange=110.0f,        // and during the attack in this one
	wizardDistance=22.0f,      // of the wizard behind the army
	manaPull=0.5f,             // how much the wizard prefers places with mana
	freezeValue=900.0f,        // of an enemy wizard who cannot move
	spellPull=40.0f,           // and to be in range for spells
	castTimeCost=100.0f,       // mana that a second of casting is worth
	middleManaWeight=0.7f,     // weight of the mana cost of spells with more than 700 mana,
	highManaWeight=0.35f,      // more than 1200
	fullManaWeight=0.1f,       // and more than 1600
}
private enum noDistance=1e9f;

// ---- what the side knows ----

struct WarlordUnit{
	int id=0;
	int side=-1;
	char[4] tag;
	char[4] kind; // SpellTag
	Vector3f pos;
	float health=0.0f, maxHealth=0.0f, mana=0.0f, maxMana=0.0f;
	float melee=0.0f;  // damage per second in melee
	float hit=0.0f;    // damage of one hit in melee
	bool stuns=false;  // with ranged attacks
	float shotSpeed=0.0f;
	float castLeft=0.0f; // seconds until the current spell is finished
	float risk=0.0f;   // enemy wizard: value in souls of what his current spell can take
	bool dangerous=false; // enemy wizard: he has the mana for a spell that takes a whole creature
	float doom=0.0f;   // own creature: seconds until an enemy spell kills or takes it (0: no such spell)
	bool stolen=false; // that spell takes it
	float ranged=0.0f; // damage per second of the ranged attack
	float range=0.0f;  // of the ranged attack
	float meleeResistance=1.0f, rangedResistance=1.0f, spellResistance=1.0f, splashResistance=1.0f; // factors for incoming damage
	float strength=0.0f;
	float certainty=1.0f; // that an enemy is still where he was seen
	int souls=0;
	int squad=-1;
	float speed=0.0f;
	char[4] ability="\0\0\0\0"; // if it can be used now
	bool wild=false; // map creature
	bool casting=false;
	bool rooted=false; // he has to stand still for his spell
	bool sped, oiled, charged;
	bool harasses=false; // goes for the enemy wizard
	bool pulls=false; // it can catch a wizard without a shield and keep him from doing anything
	bool burning=false; // enemies that touch it burn
	float drain=0.0f; // part of its damage in melee that heals it
	bool dodging=false;
	bool raises=false; // enemy wizard: he can raise his dead creatures
	bool halo=false; // enemy wizard: he can kill a guardian with Halo of Earth
	bool wizard, hoar, doctor, guardian, flying, visible, ghost, healing, healBlocked, shielded, sacrificed;
	CommandType order;
	int orderTarget=0;
	Vector3f orderPosition;
	float assigned=0.0f; // expected damage from creatures already ordered to attack it
	@property bool fighter(){ return !hoar&&!doctor&&!wizard; }
	@property bool available(){ return fighter&&!guardian&&!sacrificed; }
	@property bool inArmy(){ return available&&squad==-1; }
	@property float siegeRate(){ return range>0.0f?ranged:melee/0.6f; } // damage per second against buildings
	@property bool raider(){ return souls<=.raiderSouls&&speed>=8.0f&&siegeRate>=40.0f*max(1,souls); }
}
struct WarlordSite{
	int id=0, component=0; // building id, static object id
	int side=-1;
	Vector3f pos;
	bool own, enemy, ally;
	bool freeFount, manalith, shrine, altar;
	int guardians=0;
	float guardStrength=0.0f;
	bool takeable=true; // the army can deal with the guardians
	float health=0.0f;
	float threat=0.0f; // own or of an ally: strength of the enemies nearby
}
struct WarlordSoul{
	int id=0, creature=0, number=0;
	Vector3f pos;
	bool blue, emerged, convertible, own;
}

// a place where a spell is about to do damage to everybody
struct WarlordDanger{
	Vector3f pos;
	float radius=0.0f;
	float left=0.0f;   // seconds until it happens
	float damage=0.0f;
}

// a creature that good players of the enemy god often choose
struct WarlordExpected{
	float weight=0.0f;
	float melee=0.0f, ranged=0.0f, health=0.0f, meleeResistance=1.0f, rangedResistance=1.0f;
	bool flying=false;
}

float unitStrength(float melee,float ranged,float range,float health){
	return sqrt(max(0.5f*melee,ranged*(1.0f+min(range,150.0f)/300.0f))*health);
}
// damage per second of a creature type
float meleeRate(B)(SacObject!B so){ return 0.6f*so.meleeStrength; }
// average damage of one hit (it depends on the direction)
float meleeHit(B)(SacObject!B so){
	float result=0.0f;
	with(AnimationState) foreach(state;[attack0,attack1,attack2,flyAttack]) if(so.hasAnimationState(state))
		result=max(result,1.5f*so.meleeStrength*so.numFrames(state)/(so.animationFramerate(state)*so.numAttackTicks(state)));
	return result;
}
// shots that stun or throw their target (nothing in the data of the creatures tells)
bool stunsAtRange(B)(SacObject!B so){
	auto attack=so.rangedAttack;
	with(SpellTag) return attack&&attack.tag.among(brainiacShoot,shrikeShoot,vortickShoot,flummoxShoot,flurryShoot,basiliskShoot,silverbackShoot);
}
// a stunned wizard loses his spell. In melee, this takes a quarter of his health in one hit
bool canStop(ref WarlordUnit u,ref WarlordUnit wizard){
	if(wizard.shielded) return false;
	return u.stuns||u.range==0.0f&&u.hit*wizard.meleeResistance>=0.25f*wizard.maxHealth; // (creatures that can shoot do not come close)
}
float rangedRate(B)(SacObject!B so,ref float range){
	auto attack=so.rangedAttack;
	if(!attack||!attack.spel) return 0.0f;
	range=attack.range;
	return attack.spel.amount2/(attack.cooldown+0.75f);
}

struct WarlordView(B){
	int side=-1;
	WizardInfo!B* wizard;
	WarlordUnit self; // the wizard
	bool present=false; // the wizard exists
	bool canAct=false;  // and can cast spells
	int level=0, souls=0;
	Array!WarlordUnit own;     // own creatures (without the wizard)
	Array!WarlordUnit enemies; // known enemy creatures and wizards
	Array!WarlordSite sites;
	Array!WarlordSoul soulList;
	int numHoars=0, numManaliths=0, armySouls=0, mainSouls=0, raiderSouls=0, numGuards=0, guardSouls=0;
	Vector3f home; // own altar
	int homeAltar=0;
	Vector3f center; // of the army
	int numFighters=0, numGathered=0;
	float ownStrength=0.0f, enemyStrength=0.0f; // of all known units
	float localOwn=0.0f, localEnemy=0.0f; // near the army
	float pressure=0.0f; // strength of the enemies that can reach the wizard soon
	float opposition=0.0f; // strength of the visible enemy creatures near the army
	bool combat=false;
	bool battle=false; // against relevant enemies
	bool hunting=false;
	bool siteAttack=false; // the army is at a guarded building
	bool desecrating=false; // own desecration underway
	bool homeDesecrated=false; // the own altar is being desecrated
	Array!WarlordDanger dangers;
	Array!WarlordExpected expected;
	bool harassersChosen=false;
	bool needsRanged=false; // guardians heal themselves with what they bite: only shots help
	Array!Vector3f allies; // positions of allied wizards
	Array!WarlordUnit friends; // creatures and wizards of allies
	Vector3f prey;       // a single enemy creature, to be killed by the wizard
	Vector3f recover;    // souls to fetch now
	bool wantsShield=false;
	bool wantsShieldNow=false; // something will hit him that he cannot avoid
	bool inDanger=false;       // no spells that keep him from walking
	bool teleports=false;      // he has just started a teleport to safety
	float meleeShare=0.6f; // of the strength of the enemy creatures
	bool raided=false; // the enemy has fast creatures against manaliths
	bool runs=false; // with allies: this wizard takes the manafounts, the others leave more of them to him
	float allyStrength=0.0f; // creatures of allies
	float stopCost=0.0f; // its mana
	bool canStop=false; // the own wizard has a spell that interrupts other wizards now
	int escaping=0; // id of an own creature that is saved with a teleport
	int mercy=-1; // index of an own creature that is better dead than taken by the enemy
	float strongestFlyingHit=0.0f; // the same, only from flying creatures
	bool enemySoulWind=false; // an enemy wizard can push shooters away with it, but has to stand still
	float strongestHit=0.0f; // of an enemy creature in melee
	float burst=0.0f; // damage of the two strongest spells of an enemy wizard against a single creature
	bool charm=false; // an enemy wizard can take over large creatures
	Array!(Command!B)* commands=null; // the orders are only collected here (planWarlord)
	WarlordGoals* goals=null;         // only then
	@property float boldness(){ return goals?goals.boldness:1.0f; }
	@property bool directed(){ return goals&&!goals.objective.among(WarlordObjective.none,WarlordObjective.souls); } // (no detours then)
	@disable this(this);
}

// (time after which the original ai forgets a creature that is out of sight: 0x4939e0)
bool isRemembered(B)(ObjectState!B state,int side,int id){
	auto tick=state.sid.lastSeenTick(side,id);
	return tick>=0&&state.frame-tick<80*32;
}

float distance2D(Vector3f a,Vector3f b){ return (a.xy-b.xy).length; }

WarlordUnit describeUnit(B)(ref MovingObject!B o,int side,ObjectState!B state){
	WarlordUnit u;
	u.id=o.id;
	u.side=o.side;
	auto so=o.sacObject;
	u.tag=so.tag;
	u.kind=so.nttTag;
	u.casting=o.creatureState.mode.isCasting;
	u.rooted=o.creatureState.mode==CreatureMode.stationaryCasting;
	u.pos=o.position;
	auto cs=&o.creatureStats;
	u.health=cs.health;
	u.maxHealth=cs.maxHealth;
	u.mana=cs.mana;
	u.maxMana=cs.maxMana;
	u.melee=meleeRate(so);
	u.ranged=rangedRate(so,u.range);
	u.hit=meleeHit(so);
	u.drain=cs.drain;
	u.burning=cs.effects.fireform;
	if(auto ability=o.ability) u.pulls=!!ability.tag.among(SpellTag.webPull,SpellTag.cagePull);
	u.stuns=stunsAtRange(so);
	if(so.rangedAttack) u.shotSpeed=so.rangedAttack.speed;
	if(u.casting) u.castLeft=float(max(0,o.creatureState.timer))/updateFPS;
	u.meleeResistance=cs.meleeResistance;
	u.rangedResistance=cs.directRangedResistance;
	u.spellResistance=cs.directSpellResistance;
	u.splashResistance=cs.splashSpellResistance;
	u.souls=so.numSouls;
	u.wizard=so.isWizard;
	u.hoar=so.isManahoar;
	u.doctor=so.isSacDoctor;
	u.guardian=cs.effects.isGuardian;
	u.flying=o.creatureState.movement==CreatureMovement.flying;
	u.ghost=!o.creatureState.mode.isAlive;
	u.visible=o.side==side||state.isVisibleToSide(side,o.id,o.side)&&o.creatureState.mode.isVisibleToAI&&!cs.effects.stealth;
	u.healing=cs.effects.healTimer>0;
	u.healBlocked=cs.effects.healBlocked;
	u.shielded=cs.effects.shielded;
	u.sped=cs.effects.speedUpFrame!=-1;
	u.charged=cs.effects.lightningCharged;
	u.oiled=cs.effects.oilStatus==OilStatus.oiled;
	u.speed=u.flying||so.canFly?cs.flyingSpeed:cs.runningSpeed;
	if(o.side==side&&!u.guardian){
		auto ability=o.ability;
		if(ability&&cs.effects.abilityCooldown==0&&ability.manaCost<=cs.mana) u.ability=ability.tag;
	}
	u.sacrificed=cs.effects.desecrateCarried||cs.effects.desecrationVictim;
	u.order=o.creatureAI.order.command;
	u.orderTarget=o.creatureAI.order.target.id;
	u.orderPosition=o.creatureAI.order.target.position;
	if(u.wizard) u.strength=sqrt(100.0f*max(u.health,0.0f))*(0.4f+0.6f*u.mana/max(1.0f,u.maxMana));
	else if(!u.hoar&&!u.doctor) u.strength=unitStrength(u.melee,u.ranged,u.range,max(u.health,0.0f));
	return u;
}

// the gods of the enemies are known from the start: what they can do and what they usually do
void expectEnemies(B)(ref WarlordView!B v,ObjectState!B state){
	foreach(side;0..cast(int)state.sid.sides.length){
		if(side==v.side||state.getStance(v.side,side)!=Stance.enemy||state.sid.sides[side].state!=SideState.playing) continue;
		auto wizard=state.getWizardForSide(side);
		if(!wizard) continue;
		float first=0.0f, second=0.0f, all=0.0f;
		foreach(entry;wizard.getSpells()){
			if(entry.level>wizard.level) continue;
			if(entry.spell.type==SpellType.creature&&entry.spell.tag!=SpellTag.manahoar&&taste(entry.spell.tag)>=30.0f) all+=taste(entry.spell.tag);
			if(entry.spell.tag==SpellTag.soulWind) v.enemySoulWind=true;
			auto damage=entry.spell.tag==SpellTag.haloOfEarth?entry.spell.amount:spellUse(entry.spell.tag).damage;
			if(damage>1000.0f) continue; // (not for a cheap creature)
			if(damage>first){ second=first; first=damage; }else second=max(second,damage);
		}
		v.burst=max(v.burst,first+second);
		if(all==0.0f) continue;
		foreach(entry;wizard.getSpells()){
			if(entry.level>wizard.level||entry.spell.type!=SpellType.creature||entry.spell.tag==SpellTag.manahoar||taste(entry.spell.tag)<30.0f) continue;
			auto so=SacObject!B.getSAXS!Creature(entry.spell.tag);
			auto stats=so.creatureStats(0);
			WarlordExpected x;
			x.weight=taste(entry.spell.tag)/all;
			x.melee=meleeRate(so);
			float range=0.0f;
			x.ranged=rangedRate(so,range);
			x.health=stats.maxHealth;
			x.meleeResistance=stats.meleeResistance;
			x.rangedResistance=stats.directRangedResistance;
			x.flying=so.canFly;
			v.expected~=x;
			if(x.ranged==0.0f) v.strongestHit=max(v.strongestHit,meleeHit(so));
			if(x.ranged==0.0f&&x.flying) v.strongestFlyingHit=max(v.strongestFlyingHit,meleeHit(so));
		}
	}
}

void collect(B)(ref WarlordView!B v,ref WarlordAI ai,ObjectState!B state,int side){
	v.side=side;
	v.wizard=state.getWizardForSide(side);
	if(!v.wizard) return;
	v.level=v.wizard.level;
	v.souls=v.wizard.souls;
	v.expectEnemies(state);
	auto view=&v;
	state.eachMoving!((ref MovingObject!B o,WarlordView!B* v,ObjectState!B state){
		if(o.id==v.wizard.id){
			v.self=describeUnit(o,v.side,state);
			v.present=true;
			v.canAct=o.creatureState.mode.isAlive&&o.canCast(state);
			return;
		}
		auto mode=o.creatureState.mode;
		if(o.side==v.side){
			if(!mode.isAlive) return;
			auto u=describeUnit(o,v.side,state);
			if(u.wizard||u.doctor) return;
			if(u.hoar) v.numHoars++;
			else{
				if(u.guardian){ v.numGuards++; v.guardSouls+=u.souls; }
				else{ v.armySouls+=u.souls; if(u.raider) v.raiderSouls+=u.souls; }
				v.ownStrength+=u.strength;
			}
			v.own~=u;
		}else if(state.getStance(v.side,o.side)==Stance.ally){
			if(!mode.isAlive) return;
			auto u=describeUnit(o,v.side,state);
			if(u.wizard) v.allies~=o.position;
			else if(!u.guardian) v.allyStrength+=u.strength;
			if(!u.guardian&&!u.ghost&&!u.hoar&&!u.doctor) v.friends~=u;
		}else if(state.getStance(v.side,o.side)==Stance.enemy){
			if(!mode.isAlive&&!(o.isWizard&&!o.isDead)) return;
			if(!isRemembered(state,v.side,o.id)) return;
			auto u=describeUnit(o,v.side,state);
			if(!u.visible) u.certainty=max(0.0f,1.0f-(state.frame-state.sid.lastSeenTick(v.side,o.id))/(forgetTime*updateFPS));
			if(u.strength<20.0f&&!u.wizard&&!u.hoar&&!u.doctor) return; // peasants
			u.wild=!u.wizard&&!state.getWizardForSide(u.side);
			if(!u.ghost&&!u.wild&&!u.guardian) v.enemyStrength+=u.strength;
			v.enemies~=u;
			if(!u.wizard&&!u.wild&&u.range==0.0f) v.strongestHit=max(v.strongestHit,u.hit);
			if(!u.wizard&&!u.wild&&u.range==0.0f&&u.flying) v.strongestFlyingHit=max(v.strongestFlyingHit,u.hit);
			if(u.wizard) if(auto wizard=state.getWizard(u.id)) foreach(entry;wizard.getSpells()){
				if(entry.level>wizard.level) continue;
				if(entry.spell.tag==SpellTag.charm) v.charm=true;
				if(entry.spell.tag==SpellTag.animateDead) v.enemies[$-1].raises=true;
				if(entry.spell.tag==SpellTag.haloOfEarth) v.enemies[$-1].halo=true;
				if(u.mana>=entry.spell.manaCost-100.0f&&entry.spell.tag.among(SpellTag.charm,SpellTag.intestinalVaporization,SpellTag.bovineIntervention,SpellTag.blindRage)) v.enemies[$-1].dangerous=true;
			}
		}
	})(view,state);
	state.eachBuilding!((ref Building!B b,WarlordView!B* v,ObjectState!B state){
		if(!b.componentIds.length) return;
		WarlordSite s;
		s.id=b.id;
		s.component=b.componentIds[0];
		s.side=b.side;
		s.manalith=b.isManalith;
		s.shrine=b.isShrine;
		s.altar=b.isAltar;
		s.freeFount=b.isManafount&&!b.top;
		if(!(s.manalith||s.shrine||s.altar||s.freeFount)) return;
		if(b.flags&AdditionalBuildingFlags.inactive) return;
		if(b.health==0.0f&&!s.freeFount&&!s.altar) return; // (altars have no health)
		s.pos=b.position(state);
		s.own=b.side==v.side;
		s.enemy=!s.own&&!s.freeFount&&state.getStance(v.side,b.side)==Stance.enemy;
		s.ally=!s.own&&!s.freeFount&&!s.enemy&&state.getStance(v.side,b.side)==Stance.ally&&!!state.getWizardForSide(b.side);
		s.guardians=cast(int)b.guardianIds.length;
		s.health=b.health;
		if(s.own&&s.manalith) v.numManaliths++;
		if(s.own&&s.altar){ v.home=s.pos; v.homeAltar=s.component; }
		v.sites~=s;
	})(view,state);
	if(isNaN(v.home.x)) v.home=v.self.pos;
	state.eachSoul!((ref Soul!B soul,WarlordView!B* v,ObjectState!B state){
		if(!soul.state.among(SoulState.normal,SoulState.emerging)) return;
		WarlordSoul s;
		s.id=soul.id;
		s.creature=soul.creatureId;
		s.number=soul.number;
		s.pos=soul.position;
		if(isNaN(s.pos.x)) return;
		auto soulSide=soul.side(state);
		s.own=soulSide==v.side;
		s.blue=soul.color(v.side,state)==SoulColor.blue;
		s.emerged=soul.state==SoulState.normal;
		s.convertible=!s.blue&&s.creature&&soul.numConverts==0&&(soul.convertSideMask&(1u<<v.side));
		if(s.blue) foreach(ref mole;state.obj.opaqueObjects.effects.soulMoles.data) if(mole.soul==s.id){ s.blue=s.own=false; break; } // (it is on its way)
		if(soulSide!=-1&&!s.own&&state.sid.lastSeenTick(v.side,s.id)<0&&(s.pos-v.self.pos).lengthsqr>100.0f^^2) return;
		v.soulList~=s;
	})(view,state);
	foreach(ref ritual;state.obj.opaqueObjects.effects.rituals.data){
		if(ritual.type!=RitualType.desecrate||ritual.stopped) continue;
		if(ritual.side==side) v.desecrating=true;
		if(ritual.targetWizard==v.wizard.id) v.homeDesecrated=true;
	}
	foreach(ref carry;state.obj.opaqueObjects.effects.sacDocCarries.data){
		if(carry.side==side&&carry.type==RitualType.desecrate) v.desecrating=true;
	}
	foreach(ref casting;state.obj.opaqueObjects.effects.sacDocCastings.data)
		if(casting.side==side&&casting.type==RitualType.desecrate) v.desecrating=true;
	foreach(ref u;v.own.data){
		foreach(i,id;ai.squadMembers) if(id==u.id) u.squad=cast(int)i/WarlordAI.squadSize;
		if(u.inArmy) v.mainSouls+=u.souls;
	}
	foreach(ref s;v.sites.data){
		if(!s.own&&!s.ally) continue;
		foreach(ref e;v.enemies.data)
			if(!e.ghost&&!e.wild&&!e.hoar&&!e.doctor&&!e.guardian&&distance2D(e.pos,s.pos)<threatRange+min(40.0f,0.5f*e.range)) s.threat+=(e.wizard?0.5f:1.0f)*e.strength;
	}
	v.chooseRole(state);
	v.findArmy(ai);
	v.collectThreats(state);
	if(!v.self.ghost) foreach(entry;v.wizard.getSpells()) if(entry.level<=v.level&&entry.cooldown<=0.0f&&entry.spell.manaCost<=v.self.mana&&entry.spell.tag.among(SpellTag.freeze,SpellTag.erupt,SpellTag.explosion)){ v.stopCost=v.canStop?min(v.stopCost,entry.spell.manaCost):entry.spell.manaCost; v.canStop=true; }
	foreach(ref e;v.enemies.data) if(!e.wizard&&!e.ghost&&!e.wild&&!e.guardian&&!e.hoar&&!e.doctor&&e.speed>=8.0f&&(e.flying||e.souls<=2)) v.raided=true;
	foreach(ref s;v.sites.data){ // guarded buildings
		if(!s.enemy||!s.guardians) continue;
		foreach(ref e;v.enemies.data){
			if(!e.guardian||distance2D(e.pos,s.pos)>55.0f) continue;
			s.guardStrength+=e.strength;
		}
		s.guardStrength=max(s.guardStrength,400.0f*s.guardians);
		// the guardians take the damage to the building, with their resistances: a quarter from shots, half from spells, all of it in melee
		float health=0.0f, melee=0.0f, ranged=0.0f, spells=0.0f, healing=0.0f;
		int number=0;
		foreach(ref e;v.enemies.data){
			if(!e.guardian||distance2D(e.pos,s.pos)>55.0f) continue;
			health+=e.health;
			melee+=e.meleeResistance;
			ranged+=0.25f*e.rangedResistance;
			spells+=0.5f*e.spellResistance;
			healing+=guardBite*e.melee*e.drain; // (only while there is something to bite next to it)
			number++;
		}
		if(!number){ // (not seen yet)
			float useful=v.self.ghost?0.0f:0.6f*v.self.strength;
			foreach(ref u;v.own.data) if(u.inArmy) useful+=u.strength;
			s.takeable=useful>guardRatio*s.guardStrength;
			continue;
		}
		float meleeRate=0.0f, rangedRate=0.0f, strength=v.self.ghost?0.0f:0.6f*v.self.strength;
		foreach(ref u;v.own.data) if(u.inArmy&&distance2D(u.pos,v.center)<150.0f){
			if(u.range>0.0f) rangedRate+=u.ranged;
			else meleeRate+=u.siegeRate;
			strength+=u.strength;
		}
		auto rate=(meleeRate*melee+rangedRate*ranged)/number-(meleeRate>0.0f?healing:16.0f*number)+(!v.self.ghost&&v.self.mana>=600.0f?60.0f*spells/number:0.0f);
		s.takeable=rate>0.0f&&health<siegeTime*rate&&strength>guardRatio*s.guardStrength;
		if(!s.takeable&&healing>0.0f) v.needsRanged=true;
	}
	float meleeStrength=0.0f, allStrength=0.0f; // what the enemy uses against buildings
	foreach(ref e;v.enemies.data){
		if(e.wizard||e.ghost||e.wild||e.guardian||e.hoar||e.doctor) continue;
		allStrength+=e.strength;
		if(e.range==0.0f) meleeStrength+=e.strength;
	}
	v.meleeShare=(meleeStrength+600.0f)/(allStrength+1000.0f);
}
// spells that kill or take a creature, whatever it is: what matters is the number of its souls
void collectThreats(B)(ref WarlordView!B v,ObjectState!B state){
	float valuable(ref WarlordUnit e,float range,float factor){ // (it is not visible yet who the target is)
		float result=0.0f;
		foreach(ref u;v.own.data) if(distance2D(u.pos,e.pos)<range+15.0f) result=max(result,factor*u.souls);
		return result;
	}
	void casts(int wizard,float range,float factor){
		foreach(ref e;v.enemies.data) if(e.id==wizard&&e.visible) e.risk=max(e.risk,valuable(e,range,factor));
	}
	void doom(int target,float seconds,bool stolen){
		foreach(ref u;v.own.data) if(u.id==target&&(u.doom==0.0f||seconds<u.doom)){ u.doom=max(0.1f,seconds); u.stolen=stolen; }
	}
	auto effects=&state.obj.opaqueObjects.effects;
	foreach(ref c;effects.charmCastings.data) casts(c.manaDrain.wizard,65.0f,2.0f); // (the enemy gets it)
	foreach(ref c;effects.intestinalVaporizationCastings.data) casts(c.manaDrain.wizard,100.0f,1.0f);
	foreach(ref c;effects.bovineInterventionCastings.data) casts(c.manaDrain.wizard,100.0f,1.0f);
	foreach(ref c;effects.blindRageCastings.data) casts(c.manaDrain.wizard,100.0f,1.0f);
	foreach(ref c;effects.meanstalksCastings.data) casts(c.manaDrain.wizard,100.0f,1.0f);
	foreach(ref c;effects.deathCastings.data) casts(c.manaDrain.wizard,180.0f,1.0f);
	foreach(ref c;effects.tornadoCastings.data) casts(c.manaDrain.wizard,100.0f,1.0f);
	foreach(ref c;effects.cloudkillCastings.data) casts(c.manaDrain.wizard,100.0f,1.0f);
	foreach(ref c;effects.volcanoCastings.data) casts(c.manaDrain.wizard,100.0f,1.0f);
	foreach(ref c;effects.boreCastings.data) casts(c.manaDrain.wizard,100.0f,1.0f);
	foreach(ref c;effects.charms.data){
		if(c.status==c.status.charmed) continue;
		auto way=c.status==c.status.flying?distance2D(c.position,c.target.position)/c.spell.speed:0.0f;
		doom(c.target.id,way+c.spell.duration-(c.status==c.status.flying?0.0f:float(c.frame)/updateFPS),true);
	}
	foreach(ref c;effects.intestinalVaporizations.data){
		auto way=c.status==c.status.flying?distance2D(c.position,c.target.position)/c.spell.speed:0.0f;
		doom(c.target.id,way+c.spell.duration-(c.status==c.status.flying?0.0f:float(c.frame)/updateFPS),false);
	}
	foreach(ref c;effects.bovineInterventions.data) if(c.frame<c.travelTime) doom(c.target.id,float(c.travelTime-c.frame)/updateFPS,false);
	foreach(ref e;v.enemies.data) if(e.risk>0.0f&&distance2D(e.pos,v.center)<150.0f) v.combat=true;
	// a dead creature cannot be taken, and its soul stays: is there enough time?
	float best=0.0f;
	foreach(i,ref u;v.own.data){
		if(u.doom<=0.0f||u.souls<2||v.self.ghost) continue;
		if(!u.stolen){ // (the soul falls to the ground, whoever is close gets it)
			auto own=distance2D(u.pos,v.self.pos);
			bool lost=false;
			foreach(ref e;v.enemies.data) if(e.wizard&&!e.ghost&&distance2D(e.pos,u.pos)<own) lost=true;
			if(!lost||v.killTime(u,40.0f,state)>3.0f) continue;
		}
		if(v.killTime(u,40.0f,state)+1.0f<u.doom&&u.souls>best){ best=u.souls; v.mercy=cast(int)i; }
	}
}
// seconds in which own creatures in a range can kill an own one
float match(ref WarlordUnit u,ref WarlordUnit e){
	if(u.range>0.0f) return min(1.0f,e.rangedResistance);
	return e.flying&&!u.flying?0.0f:min(1.0f,e.meleeResistance);
}
float killTime(B)(ref WarlordView!B v,ref WarlordUnit target,float range,ObjectState!B state){
	float rate=0.0f;
	foreach(ref u;v.own.data){
		if(u.id==target.id||!u.inArmy||distance2D(u.pos,target.pos)>range+u.range||target.flying&&!u.flying&&u.range==0.0f) continue;
		rate+=u.range>0.0f?u.ranged*target.rangedResistance:u.melee*target.meleeResistance;
	}
	return target.health/max(0.001f,rate*state.friendlyDamageFactor);
}
// does a guardian survive the spells of an enemy wizard and the strongest creature until help arrives? (half of the damage)
float guardLasts(B)(ref WarlordView!B v,ref WarlordUnit u){ return v.guardLasts(u.maxHealth,u.spellResistance,u.meleeResistance,u.flying); }
float guardLasts(B)(ref WarlordView!B v,float health,float spellResistance,float meleeResistance,bool flying){
	// (several creatures come together, but those on the ground cannot reach a flying guardian in melee)
	auto hit=flying?v.strongestFlyingHit:v.strongestHit;
	return min(1.0f,health/max(1.0f,max(0.5f*spellResistance*guardSpells*v.burst,meleeResistance*guardHits*hit)));
}
float guardValue(B)(ref WarlordView!B v,ref WarlordUnit u){ return guardValue(u,v.meleeShare)*v.guardLasts(u)^^2*v.guardFits(u.range>0.0f,u.flying); }
// flying melee creatures come at once to a shooter on the ground, he hardly shoots then
float guardFits(B)(ref WarlordView!B v,bool shoots,bool flying){ return shoots&&!flying&&v.strongestFlyingHit>0.0f?shootingGuard:1.0f; }
float guardValue(ref WarlordUnit u,float meleeShare){
	// what lasts long and hurts
	// (a guardian takes a quarter of the damage from shots and half of the damage from spells)
	auto taken=(meleeShare*u.meleeResistance+(1.0f-meleeShare)*0.25f*u.rangedResistance)*(u.kind==SpellTag.taurock?0.6f:1.0f)+0.15f*u.spellResistance; // (a taurock gets more sturdy when it is hurt)
	return sqrt(u.health/taken/max(1,u.souls))*(1.0f+0.0005f*max(u.melee,u.ranged));
}
// creatures of the first level die at once. Only one that hardly feels magic is worth it where a spell burns everything else
bool canGuard(B)(ref WarlordView!B v,ref WarlordUnit u,Vector3f position,ObjectState!B state){
	bool first=u.hoar;
	foreach(entry;v.wizard.getSpells()) if(entry.spell.tag==u.kind&&entry.level<=1) first=true;
	if(!first) return true;
	if(u.spellResistance>0.25f) return false;
	auto effects=&state.obj.opaqueObjects.effects;
	bool burns(Vector3f place,int side){ return side!=v.side&&distance2D(place,position)<60.0f; }
	foreach(ref e;effects.firewalls.data) if(burns(e.center,e.side)) return true;
	foreach(ref e;effects.fences.data) if(burns(e.center,e.side)) return true;
	foreach(ref e;effects.cloudkills.data) if(burns(e.position,e.side)) return true;
	foreach(ref e;effects.volcanos.data) if(burns(e.position,e.side)) return true;
	return false;
}
int wantedGuards(B)(ref WarlordView!B v,ref WarlordSite s,ObjectState!B state){
	auto last=v.numManaliths==1&&state.frame>lastGuardTime*updateFPS;
	return max(last?lastGuards:1,v.isForward(s.pos)?2:1);
}
// the guardians of an own building are nearly dead
bool guardFalls(B)(ref WarlordView!B v,ref WarlordSite s){
	int number=0;
	foreach(ref u;v.own.data){
		if(!u.guardian||distance2D(u.pos,s.pos)>guardReach+10.0f) continue;
		if(u.health>=guardWeak*u.maxHealth) return false;
		number++;
	}
	return number>0&&number<=2;
}
// most of the army stays free
bool canSpare(B)(ref WarlordView!B v,ref WarlordUnit u){ return u.souls<=3&&v.guardSouls+u.souls<=(v.numManaliths==1?1.4f:1.0f)*guardShare*(v.armySouls+v.guardSouls+(v.closeEnemy?v.souls:0)); }

// Who is worst at shooting early takes the manafounts. (All allies come to the same result.)
void chooseRole(B)(ref WarlordView!B v,ObjectState!B state){
	if(!v.allies.length) return;
	int runner=-1, number=0;
	float least=float.infinity;
	foreach(side;0..32){
		if(side!=v.side&&state.getStance(v.side,side)!=Stance.ally) continue;
		auto wizard=state.getWizardForSide(side);
		if(!wizard) continue;
		number++;
		float shooting=0.0f;
		foreach(entry;wizard.getSpells()){
			if(entry.level>3||entry.spell.type!=SpellType.creature) continue;
			auto so=SacObject!B.get(entry.spell.tag);
			float range=0.0f;
			shooting=max(shooting,so.rangedRate(range)/max(1,entry.spell.soulCost));
		}
		if(shooting<least){ least=shooting; runner=side; }
	}
	v.runs=number<2||runner==v.side;
}

// the army is the largest group near the wizard (or anywhere, while the wizard is a ghost)
void findArmy(B)(ref WarlordView!B v,ref WarlordAI ai){
	bool near(ref WarlordUnit u,Vector3f center,float range){ return u.inArmy&&distance2D(u.pos,center)<=range; }
	auto center=v.self.pos;
	foreach(range;[150.0f,110.0f,90.0f]){
		auto sum=Vector3f(0.0f,0.0f,0.0f);
		int num=0;
		foreach(ref u;v.own.data){
			if(!near(u,center,range)) continue;
			sum+=u.pos;
			num++;
		}
		if(num) center=sum/num;
	}
	v.center=center;
	foreach(ref u;v.own.data){
		if(u.inArmy) v.numFighters++;
		if(!near(u,center,150.0f)) continue;
		v.localOwn+=u.strength;
		if(near(u,center,50.0f)) v.numGathered++;
	}
	if(!v.self.ghost&&distance2D(v.self.pos,center)<150.0f) v.localOwn+=v.self.strength;
	foreach(ref u;v.friends.data) if(distance2D(u.pos,center)<120.0f) v.localOwn+=allyShare*u.strength; // (they fight together)
	foreach(ref e;v.enemies.data){
		if(e.ghost||e.guardian) continue; // (guardians stay where they are)
		auto distance=min(distance2D(e.pos,center),distance2D(e.pos,v.self.pos));
		if(e.wild&&distance>wildRange+0.5f*e.range) continue; // (map creatures stay where they are)
		if(distance<200.0f) v.localEnemy+=e.certainty*e.strength;
		if(distance<130.0f&&e.visible&&!e.hoar){
			// (a wizard alone does not keep the army from its work)
			if(!e.wizard||!e.shielded&&distance<duelRange||v.desecrating||ai.objective==WarlordObjective.hunt) v.combat=true;
			if(!e.wizard) v.opposition+=e.strength;
		}
		if(e.visible&&!e.hoar&&!e.doctor&&distance2D(e.pos,v.self.pos)<(e.wizard?50.0f:55.0f+0.5f*e.range)) v.pressure+=(e.wizard?0.5f:1.0f)*e.strength;
	}
	v.battle=v.combat&&v.localEnemy>battleRatio*v.localOwn;
}

float enemyStrengthNear(B)(ref WarlordView!B v,Vector3f pos,float range){
	float result=0.0f;
	foreach(ref e;v.enemies.data)
		if(!e.ghost&&distance2D(e.pos,pos)<range+min(e.range,60.0f)) result+=e.certainty*e.strength;
	return result;
}

// ---- orders ----

void giveOrder(B)(ref WarlordView!B v,ObjectState!B state,ref WarlordUnit unit,CommandType command,OrderTarget target,Vector2f offset=Vector2f(0.0f,0.0f),float facing=0.0f){
	if(unit.dodging) return; // (it leaves a dangerous place first)
	if(v.commands){ // (see planWarlord)
		if(target.type==TargetType.creature&&!state.isValidTarget(target.id,TargetType.creature)) return;
		if(command==CommandType.useAbility){
			auto cmd=Command!B(v.side,SacSpell!B.get(unit.ability),asTarget(target));
			cmd.creature=unit.id;
			*v.commands~=cmd;
		}else *v.commands~=Command!B(command,v.side,v.wizard.id,unit.id,asTarget(target),facing);
	}else{
		Order order;
		order.command=command;
		order.target=target;
		order.formationOffset=offset;
		order.targetFacing=facing;
		state.movingObjectById!((ref o,Order order,int side,ObjectState!B state){ .order(o,order,state,side); },(){})(unit.id,order,v.side,state);
	}
	unit.order=command;
	unit.orderTarget=target.id;
	unit.orderPosition=target.position;
}
Target asTarget(OrderTarget target){ return Target(target.type,target.id,target.position); }
void sendTo(B)(ref WarlordView!B v,ObjectState!B state,ref WarlordUnit unit,CommandType command,Vector3f position,float tolerance){
	if(unit.order==command&&!unit.orderTarget&&distance2D(unit.orderPosition,position)<=tolerance) return;
	if(unit.order==CommandType.none&&distance2D(unit.pos,position)<=tolerance) return;
	position.z=state.getHeight(position);
	v.giveOrder(state,unit,command,positionTarget(position,state));
}
OrderTarget unitTarget(ref WarlordUnit unit){ return OrderTarget(TargetType.creature,unit.id,unit.pos); }

// ---- main loop ----

void updateWarlords(B)(ObjectState!B state){
	if(state.trig.cinematics) return;
	foreach(side;0..cast(int)state.sid.sides.length){
		auto data=&state.sid.sides[side];
		if(data.sideType!=SideType.warlordBot||data.state!=SideState.playing) continue;
		if(data.warlordAI.paused) continue;
		if((state.frame+side)%thinkPeriod==0) think(data.warlordAI,state,side);
	}
}

// for a player outside of the game state who lets the bot play: the state is not changed, the orders are the commands of a player
void planWarlord(B)(ref WarlordAI ai,ref WarlordGoals goals,ObjectState!B state,int side,ref Array!(Command!B) commands){
	if(state.trig.cinematics) return;
	ai.think(state,side,&commands,&goals);
}

void think(B)(ref WarlordAI ai,ObjectState!B state,int side,Array!(Command!B)* commands=null,WarlordGoals* goals=null){
	WarlordView!B v;
	v.commands=commands;
	WarlordGoals called;
	if(goals) called=*goals;
	v.goals=goals;
	v.collect(ai,state,side);
	if(!v.present) return;
	if((!goals||goals.objective==WarlordObjective.none)&&v.listen(ai,state,called)) v.goals=&called;
	ai.chooseMode(v,state);
	ai.planTeleport(v,state);
	v.hunting=ai.objective==WarlordObjective.hunt;
	if(ai.mode==WarlordMode.attack) foreach(ref s;v.sites.data) if(s.guardians&&s.worthDestroying&&distance2D(s.pos,v.center)<70.0f) v.siteAttack=true;
	if(v.self.ghost) ai.guideGhost(v,state);
	else{
		v.planRecovery(state);
		v.choosePrey();
		v.collectDangers(state);
		if(shieldFirst&&!v.self.shielded) foreach(ref e;v.enemies.data){ // the shield before they are here: afterwards he cannot cast anything
			if(e.wizard||e.ghost||e.guardian||!e.visible||!(e.pulls||e.stuns)) continue;
			if(distance2D(e.pos,v.self.pos)<(e.pulls?50.0f:e.range)+catchRange) v.wantsShieldNow=true;
		}
		v.dodgeArmy(state);
		bool leaves=ai.dodge(v,state);
		if(v.combat&&ai.mode!=WarlordMode.retreat) v.chooseHarassers();
		if(v.canAct&&!v.teleports) ai.castSpells(v,state);
		if(!leaves) ai.moveWizard(v,state);
	}
	ai.commandManahoars(v,state);
	v.useAbilities(ai,state);
	ai.commandSquads(v,state);
	ai.commandArmy(v,state);
	v.talk(ai,state);
}

// ---- short messages to and from allies ----
// (there is no memory for them: what was said is in the messages of the game)

private enum{
	talkGap=7,       // seconds between messages
	callTime=45,     // for this many seconds, the bot does what an ally asks for
	holdTimeCalled=15, // (or stays somewhere)
	answerFrames=45, // before the answer
}

// everybody on the side of the bot who is in the game, never the enemies or observers
int allySlots(B)(ref WarlordView!B v,ObjectState!B state){
	int slots=0;
	foreach(side;0..32){
		auto slot=state.sides.slotOfSide(side);
		if(0<=slot&&slot<31&&(side==v.side||state.getStance(v.side,side)==Stance.ally)) slots|=1<<slot;
	}
	return slots;
}
bool hasHumanAlly(B)(ref WarlordView!B v,ObjectState!B state){ // (bots do not talk to each other)
	foreach(side;0..32)
		if(side!=v.side&&state.sides.slotOfSide(side)!=-1&&state.sideType(side)==SideType.human&&state.getStance(v.side,side)==Stance.ally&&state.sid.sides[side].state==SideState.playing) return true;
	return false;
}

void tell(B)(ref WarlordView!B v,ObjectState!B state,string text,int pause,int gap=talkGap){
	auto slot=state.sides.slotOfSide(v.side);
	if(slot==-1) return;
	foreach_reverse(ref m;state.obj.opaqueObjects.chatMessages.messages.data){
		if(state.frame-m.startFrame>=max(pause,gap)*updateFPS) break;
		if(m.senderSlot!=slot||m.content.type!=ChatMessageType.standard) continue;
		if(state.frame-m.startFrame<gap*updateFPS||m.content.message.data==text) return;
	}
	auto message=makeChatMessage!B(slot,v.allySlots(state),ChatMessageType.standard,getSideName(v.side,state),text,state.frame);
	if(v.commands) *v.commands~=Command!B(v.side,move(message));
	else sendChatMessage(move(message),state);
}

bool isWordCharacter(char c){ return c>='a'&&c<='z'||c>='0'&&c<='9'||c>127; }
string shortName(B)(int side,ObjectState!B state){ // "Tree-Hugger" is "tree"
	import std.string: toLower;
	auto name=getSideName(side,state).toLower;
	size_t end=0;
	while(end<name.length&&isWordCharacter(name[end])) end++;
	return end>=2?name[0..end]:name;
}
string colorName(B)(int side,ObjectState!B state){ // ("you can dess green")
	import std.conv: text;
	return text(state.sides.color(side));
}
// as players call the places: "my altar", "tg's altar lith", "mid lith"
string spoken(B)(ref WarlordView!B v,Vector3f pos,ObjectState!B state,int listener=-1){
	string best="?";
	float distance=noDistance;
	auto middle=Vector3f(0.0f,0.0f,0.0f);
	int altars=0;
	foreach(ref s;v.sites.data) if(s.altar){
		middle+=s.pos;
		altars++;
		auto d=distance2D(s.pos,pos);
		if(d<distance){ distance=d; best=s.own?"my altar":s.side==listener?"your altar":shortName(s.side,state)~"'s altar"; }
	}
	if(distance<20.0f) return best;
	if(altars>2&&distance>200.0f&&distance2D(middle*(1.0f/altars),pos)<150.0f) return "mid lith";
	return best~" lith";
}

void talk(B)(ref WarlordView!B v,ref WarlordAI ai,ObjectState!B state){
	if(state.frame%updateFPS>=thinkPeriod||!v.hasHumanAlly(state)) return;
	if(v.self.ghost){ v.tell(state,"im dead",40,0); return; }
	if(v.homeDesecrated) v.tell(state,"they dess me, help",30,2);
	if(ai.teleportSite) foreach(ref s;v.sites.data) if(s.component==ai.teleportSite) v.tell(state,"i tp to "~v.spoken(s.pos,state),20,2);
	if(state.frame-ai.objectiveFrame>=updateFPS) with(WarlordObjective) foreach(ref s;v.sites.data){
		if(s.id!=ai.objectiveId) continue;
		if(ai.objective==defend&&s.threat>raidThreat&&distance2D(s.pos,v.self.pos)>60.0f) v.tell(state,"they are at "~v.spoken(s.pos,state)~", i go",45);
		if(ai.objective==siege) v.tell(state,v.desecrating?"i dess "~shortName(s.side,state):"going for "~v.spoken(s.pos,state)~", come",60);
	}
	foreach(ref s;v.sites.data){ // somebody else has to do it
		if(!s.own&&!s.ally||s.threat<4.0f*raidThreat||s.id==ai.objectiveId||distance2D(s.pos,v.self.pos)<120.0f) continue;
		v.tell(state,"they are at "~v.spoken(s.pos,state)~(s.own?", can you def?":""),60,10);
	}
	if(v.battle&&v.localEnemy>400.0f&&v.pressure>1.6f*v.localOwn) v.tell(state,"need help at "~v.spoken(v.self.pos,state),40);
}

// the last call of a human ally: "help", "def mid", "they are at altar lith", "go back", "stay", "attack tg"
bool listen(B)(ref WarlordView!B v,ref WarlordAI ai,ObjectState!B state,ref WarlordGoals called){
	auto own=state.sides.slotOfSide(v.side);
	if(own==-1||v.self.ghost) return false;
	bool answered=false, refused=false;
	foreach_reverse(ref m;state.obj.opaqueObjects.chatMessages.messages.data){
		auto age=state.frame-m.startFrame;
		if(age>callTime*updateFPS) break;
		if(m.content.type!=ChatMessageType.standard) continue;
		if(m.senderSlot==own){
			if(m.content.message.data.startsWith("ok")) answered=true;
			if(m.content.message.data.startsWith("cant")) refused=true;
			continue;
		}
		if(m.senderSlot<0||!m.visibleToSlot(own,state)) continue;
		int from=-1;
		foreach(side;0..32) if(side!=v.side&&state.sides.slotOfSide(side)==m.senderSlot) from=side;
		if(from==-1||state.sideType(from)!=SideType.human||state.getStance(v.side,from)!=Stance.ally) continue;
		string answer;
		if(!v.understand(m.content.message.data,from,state,called,answer)) continue; // (not a call)
		if(called.objective==WarlordObjective.hold&&age>holdTimeCalled*updateFPS||refused) return false;
		if(age<answerFrames) return false; // (he has to read it first)
		if(!answered&&age<answerFrames+3*updateFPS) v.tell(state,answer,0,0);
		return called.objective!=WarlordObjective.none;
	}
	return false;
}

// what an ally asks for, false if he does not ask this bot for anything
bool understand(B)(ref WarlordView!B v,scope const(char)[] message,int from,ObjectState!B state,ref WarlordGoals called,out string answer){
	enum maxWords=10;
	char[64] buffer;
	if(message.length>buffer.length) return false; // (a conversation)
	foreach(i,char c;message) buffer[i]=c>='A'&&c<='Z'?cast(char)(c-'A'+'a'):c;
	auto text=buffer[0..message.length];
	const(char)[][maxWords] words;
	int num=0;
	for(size_t i=0;i<text.length;){
		if(!isWordCharacter(text[i])){ i++; continue; }
		auto start=i;
		while(i<text.length&&isWordCharacter(text[i])) i++;
		if(num==maxWords) return false;
		words[num++]=text[start..i];
	}
	bool has(scope const(string)[] list...){
		foreach(w;words[0..num]) foreach(x;list) if(w==x) return true;
		return false;
	}
	if(!num||words[0]=="ok"||words[0]=="k"||words[0]=="cant") return false; // (an answer)
	if(has("i","ill","ide","lece","im")&&!has("help","halp","need","you","u","pomoz","pomocy","pomoc")) return false; // (he tells what he does himself)
	// for another ally?
	auto distance=distance2D(v.self.pos,v.home), callerPosition=v.home;
	foreach(ref f;v.friends.data) if(f.wizard&&f.side==from){ callerPosition=f.pos; distance=distance2D(f.pos,v.self.pos); }
	bool other=false, me=false;
	foreach(side;0..32){
		if(side==from||state.sides.slotOfSide(side)==-1||state.getStance(v.side,side)!=Stance.ally) continue;
		auto name=shortName(side,state);
		if(name.length>=2) foreach(w;words[0..num]) if(w==name) (side==v.side?me:other)=true;
	}
	// places
	Vector3f place;
	bool named=false;
	if(has("mid","midzie","srodek","middle")){
		auto middle=Vector3f(0.0f,0.0f,0.0f);
		int altars=0;
		foreach(ref s;v.sites.data) if(s.altar){ middle+=s.pos; altars++; }
		if(altars){ place=middle*(1.0f/altars); named=true; }
	}
	if(!named) foreach(ref s;v.sites.data){
		if(!s.altar||s.own&&me) continue;
		auto name=shortName(s.side,state);
		bool his=s.side==from&&has("my","moj","mojego","mnie"), mine=s.own&&has("your","ur","twoj","twojego");
		auto color=colorName(s.side,state);
		foreach(w;words[0..num]) if(w==name||color.length&&w==color) his=true;
		if(his||mine){ place=s.pos; named=true; }
	}
	if(!named&&has("altar","oltarz","oltarzu","home","base")) foreach(ref s;v.sites.data) if(s.altar&&s.side==from){ place=s.pos; named=true; }
	void set(WarlordObjective objective,int id,Vector3f position){ called.objective=objective; called.id=id; called.position=position; }
	bool closest(Vector3f goal){ // (one of the bots is enough)
		if(me) return true;
		foreach(ref f;v.friends.data) if(f.wizard&&f.side!=from&&state.sideType(f.side).isTalkingBot&&distance2D(f.pos,goal)<distance2D(v.self.pos,goal)) return false;
		return true;
	}
	called.objective=WarlordObjective.none;
	called.guard=0;
	if(has("back","cofaj","cofnij","wracaj","retreat")){
		if(other&&!me) return false;
		set(WarlordObjective.hold,0,v.home);
		answer="ok back";
	}else if(has("stay","wait","czekaj","zostan","stoj")){
		if(other&&!me) return false;
		set(WarlordObjective.hold,0,v.self.pos);
		answer="ok i stay";
	}else if(has("help","halp","pomoz","pomocy","pomoc","tp")){
		if(other&&!me||!closest(callerPosition)) return false;
		if(v.homeDesecrated){ answer="cant, they dess me"; return true; }
		float threat=0.0f, best=300.0f;
		Vector3f danger;
		foreach(ref s;v.sites.data) if(s.own&&s.threat>threat&&distance2D(s.pos,callerPosition)>200.0f){ threat=s.threat; danger=s.pos; }
		if(threat>4.0f*raidThreat&&threat>0.7f*v.localOwn){ answer="cant, they are at "~v.spoken(danger,state,from); return true; }
		set(WarlordObjective.hold,0,callerPosition);
		foreach(ref s;v.sites.data) if((s.own||s.ally)&&distance2D(s.pos,callerPosition)<best){ best=distance2D(s.pos,callerPosition); set(WarlordObjective.defend,s.id,s.pos); }
		answer=v.self.mana>=850.0f&&distance>teleportGain?"ok i tp":"ok coming";
	}else if(has("def","defend","bron","broni","obron")||named&&has("they","enemies","enemy","oni","sa","attacked","bija")){ // ("they are at altar lith")
		if(other&&!me&&!named) return false;
		bool manalith=has("lith","liths","manalith","manalit");
		float best=0.0f;
		foreach(ref s;v.sites.data){
			if(!s.own&&!s.ally||manalith&&s.altar) continue;
			auto value=1.0f+s.threat+(named?1000.0f/(1.0f+distance2D(s.pos,place)/50.0f):200.0f/(1.0f+distance2D(s.pos,v.self.pos)/50.0f));
			if(value>best){ best=value; set(WarlordObjective.defend,s.id,s.pos); }
		}
		if(best==0.0f||!closest(called.position)){ called.objective=WarlordObjective.none; return false; }
		answer="ok i def "~v.spoken(called.position,state,from);
	}else if(has("attack","push","atak","atakuj","dawaj","dess","go")){
		if(other&&!me) return false;
		float best=noDistance;
		foreach(ref s;v.sites.data){
			if(!s.altar||!s.enemy) continue;
			auto way=distance2D(s.pos,named?place:v.self.pos);
			if(way<best){ best=way; set(WarlordObjective.siege,s.id,s.pos); }
		}
		if(best==noDistance) return false;
		if(named&&best>150.0f){ // ("go mid")
			set(WarlordObjective.hold,0,place);
			answer="ok i go there";
			return true;
		}
		if(v.mainSouls<4){ called.objective=WarlordObjective.none; answer="cant, no army"; return true; }
		answer="ok going to "~v.spoken(called.position,state,from);
	}else return false;
	return true;
}
private bool isTalkingBot(SideType type){ return type==SideType.warlordBot; }

void setMode(ref WarlordAI ai,WarlordMode mode,int frame){
	if(ai.mode==mode) return;
	ai.mode=mode;
	ai.modeFrame=frame;
	ai.marchPoint=Vector3f.init;
}

int totalSouls(B)(ref WarlordView!B v){
	return v.souls+v.armySouls+v.numHoars;
}

void chooseMode(B)(ref WarlordAI ai,ref WarlordView!B v,ObjectState!B state){
	if(!v.desecrating) ai.desecrateFrame=0;
	else if(!ai.desecrateFrame) ai.desecrateFrame=state.frame;
	// enemy altar: a near one, preferably of a weak enemy
	float best=noDistance, resistance=0.0f;
	int altar=0, numAltars=0;
	foreach(ref s;v.sites.data){
		if(!s.altar||!s.enemy) continue;
		numAltars++;
		float strength=0.0f;
		foreach(ref e;v.enemies.data) if(e.side==s.side&&!e.ghost) strength+=e.strength;
		auto distance=distance2D(s.pos,v.center)+300.0f*min(3.0f,strength/(v.ownStrength+400.0f));
		if(s.id==ai.targetAltar) distance*=0.7f;
		if(distance<best){ best=distance; altar=s.id; resistance=strength; }
	}
	ai.targetAltar=altar;
	auto known=numAltars>1?resistance:v.enemyStrength;
	if(numAltars>1){ // the allies of the enemy come to help him, unless the own ones keep them busy
		int target=-1, foes=0;
		foreach(ref s;v.sites.data) if(s.id==altar) target=s.side;
		bool[32] counted;
		float others=0.0f;
		foreach(ref s;v.sites.data){
			if(!s.altar||!s.enemy||s.side==target||s.side<0||s.side>=32||counted[s.side]||state.getStance(target,s.side)!=Stance.ally) continue;
			counted[s.side]=true;
			foes++;
			foreach(ref e;v.enemies.data) if(e.side==s.side&&!e.ghost) others+=e.strength;
		}
		foes-=cast(int)v.allies.length;
		if(foes>0) known+=gangHelp*max(others-v.allyStrength,foes*unseenFoe*min(1.0f,state.frame/(120.0f*updateFPS)));
	}
	auto unseen=min(1.0f,state.frame/(60.0f*updateFPS))*enemyBase;
	if(numAltars==1) foreach(ref e;v.enemies.data) // a wizard who is seen alone probably does not have much elsewhere
		if(e.wizard&&e.certainty>0.6f) unseen=min(unseen,400.0f+1.5f*v.escort(e));
	auto expected=max(known,unseen);
	if(known>ai.enemyEstimate) ai.enemyEstimate=known;
	else ai.enemyEstimate+=0.003f*(expected-ai.enemyEstimate);
	if(ai.mode==WarlordMode.retreat){
		auto recovered=v.homeThreatened&&state.frame-ai.modeFrame>3*updateFPS&&v.numFighters&&v.localOwn>1.1f*v.localEnemy&&v.self.health>=runHealth*v.self.maxHealth;
		if(!v.self.ghost&&(recovered||distance2D(v.self.pos,v.home)<120.0f||!v.combat&&state.frame-ai.modeFrame>12*updateFPS)) ai.setMode(WarlordMode.build,state.frame);
		else return;
	}
	if(v.self.ghost){ ai.setMode(WarlordMode.retreat,state.frame); return; }
	if(ai.mode==WarlordMode.attack){
		if(v.numFighters==0&&!v.desecrating&&v.outnumbered||v.localEnemy>200.0f&&v.boldness*v.localOwn<retreatRatio*v.localEnemy&&!v.homeDesecrated){
			ai.objective=WarlordObjective.none;
			ai.setMode(WarlordMode.retreat,state.frame);
			return;
		}
	}
	auto ordered=v.goals&&ai.followGoal(v,state);
	bool valid=true;
	if(!ordered&&v.numManaliths==0&&v.self.mana<800.0f&&ai.objective.among(WarlordObjective.site,WarlordObjective.defend)){
		valid=false;
		foreach(ref s;v.sites.data) if(s.id==ai.objectiveId&&(ai.objective==WarlordObjective.site?s.worthDestroying:s.own||s.ally)) valid=true;
	}
	if(!ordered&&v.battle&&valid&&ai.mode==WarlordMode.attack&&!ai.objective.among(WarlordObjective.none,WarlordObjective.hunt)&&!(v.allies.length&&ai.objective==WarlordObjective.camp)) return; // finish the fight
	if(!ordered&&(ai.objective==WarlordObjective.none||state.frame-ai.planFrame>=updateFPS/2)){
		ai.planFrame=state.frame;
		ai.chooseObjective(v,state);
	}
	with(WarlordObjective) ai.setMode(ai.objective.among(site,camp,defend,siege,hunt,release)?WarlordMode.attack:WarlordMode.build,state.frame);
}

// ---- strategy ----

bool followGoal(B)(ref WarlordAI ai,ref WarlordView!B v,ObjectState!B state){
	auto goal=v.goals;
	if(goal.objective==WarlordObjective.none) return false;
	bool possible=false;
	final switch(goal.objective) with(WarlordObjective){
		case none,hunt,release: break;
		case hold: possible=true; break;
		case souls,convert:
			float best=80.0f;
			foreach(ref s;v.soulList.data){
				if(goal.objective==souls?!s.blue:!s.convertible) continue;
				auto distance=distance2D(s.pos,goal.position);
				if(distance<best){ best=distance; ai.objectivePosition=s.pos; ai.objectiveId=s.id; possible=true; }
			}
			break;
		case camp:
			foreach(ref e;v.enemies.data) if(e.wild&&!e.ghost&&distance2D(e.pos,goal.position)<80.0f) possible=true;
			break;
		case fount,site,defend,siege:
			foreach(ref s;v.sites.data){
				if(s.id!=goal.id) continue;
				goal.position=s.pos;
				possible=goal.objective==fount?s.freeFount:goal.objective==site?s.enemy&&s.health>0.0f:goal.objective==defend?s.own||s.ally:s.enemy&&s.altar;
				if(goal.objective==siege&&possible) ai.targetAltar=s.id;
			}
			break;
	}
	if(!possible){
		goal.objective=WarlordObjective.none;
		ai.objective=WarlordObjective.none;
		return false;
	}
	if(ai.objective!=goal.objective||distance2D(ai.objectivePosition,goal.position)>80.0f){
		ai.objectiveFrame=state.frame;
		ai.marchPoint=Vector3f.init;
	}
	ai.objective=goal.objective;
	if(!ai.objective.among(WarlordObjective.souls,WarlordObjective.convert)){
		ai.objectiveId=goal.id;
		ai.objectivePosition=goal.position;
	}
	ai.planFrame=state.frame;
	return true;
}

float travelTime(B)(ref WarlordView!B v,Vector3f position){
	auto time=distance2D(v.self.pos,position)/walkingSpeed;
	if(v.self.mana>=1500.0f){ // teleport
		foreach(ref s;v.sites.data)
			if((s.own||s.ally)&&!s.threat) time=min(time,15.0f+distance2D(s.pos,position)/walkingSpeed);
	}
	return time;
}
bool homeThreatened(B)(ref WarlordView!B v){
	foreach(ref s;v.sites.data) if(s.own&&s.threat>raidThreat&&distance2D(s.pos,v.home)<150.0f) return true;
	return false;
}
// strength of the enemies that are expected near a position
float risk(B)(ref WarlordAI ai,ref WarlordView!B v,Vector3f position){
	auto result=v.enemyStrengthNear(position,110.0f);
	foreach(ref s;v.sites.data){
		if(!s.altar||!s.enemy) continue;
		auto distance=distance2D(s.pos,position);
		if(distance<300.0f) result=max(result,0.6f*ai.enemyEstimate*(1.0f-distance/300.0f));
	}
	return result;
}
float squadStrength(B)(ref WarlordAI ai,ref WarlordView!B v,int target){
	float result=0.0f;
	foreach(ref u;v.own.data) if(u.squad!=-1&&ai.squadTargets[u.squad]==target) result+=u.strength;
	return result;
}

int knownWay(B)(ref WarlordAI ai,ObjectState!B state,Vector3f position){
	foreach(k;0..WarlordAI.maxWays)
		if(!isNaN(ai.wayTo[k].x)&&distance2D(ai.wayTo[k],position)<20.0f&&state.frame-ai.wayFrames[k]<15*updateFPS) return k;
	return -1;
}
// length of the way to a position, relative to the straight line
float detour(B)(ref WarlordView!B v,ObjectState!B state,Vector3f position){
	auto distance=distance2D(v.self.pos,position);
	if(distance<30.0f) return 1.0f;
	Array!Vector3f path;
	bool unreachable=false;
	state.findPath(path,unreachable,v.self.pos,position,10.0f);
	float length=0.0f;
	auto last=v.self.pos;
	foreach_reverse(p;path.data){ length+=distance2D(last,p); last=p; }
	return max(1.0f,min(5.0f,length/distance));
}

void chooseObjective(B)(ref WarlordAI ai,ref WarlordView!B v,ObjectState!B state,int checks=0){
	auto objective=WarlordObjective.none;
	int objectiveId=0;
	Vector3f objectivePosition;
	float best=0.0f;
	void offer(WarlordObjective kind,int id,Vector3f position,float value,float time,float travel=noDistance){ // value: about one for each soul
		auto way=v.travelTime(position);
		if(travel==noDistance){ auto known=ai.knownWay(state,position); if(known!=-1) way*=ai.detours[known]; }
		auto rate=value/(min(travel,way)+time);
		if(kind==ai.objective&&(id==ai.objectiveId||kind==WarlordObjective.souls&&distance2D(position,ai.objectivePosition)<40.0f)) rate*=objectiveBonus;
		if(rate>best){ best=rate; objective=kind; objectiveId=id; objectivePosition=position; }
	}
	auto mana=v.self.mana;
	auto income=max(30.0f,v.manaRate(v.self.pos));
	bool strong(float enemy,float factor){ return enemy<=0.0f||v.boldness*v.localOwn>factor*enemy; }
	bool first=v.numManaliths==0;
	bool blocked=state.frame<ai.errandBlockedFrame; // the last one took too long
	auto guardQuality=first?0.0f:v.guardQuality;
	foreach(ref s;v.soulList.data){
		if(blocked) break;
		if(s.blue){
			float number=0.0f;
			foreach(ref t;v.soulList.data) if(t.blue&&distance2D(s.pos,t.pos)<50.0f) number+=t.number;
			if(first&&distance2D(s.pos,v.self.pos)>150.0f) continue;
			if(strong(ai.risk(v,s.pos),engageRatio)||s.own&&v.self.health/v.self.maxHealth-v.exposure(s.pos)>recoverHealth) offer(WarlordObjective.souls,s.id,s.pos,soulValue*number,3.0f+number);
		}else if(s.convertible&&!first&&v.wizard.closestShrine){
			auto distance=distance2D(s.pos,v.self.pos);
			if(distance>700.0f||!strong(ai.risk(v,s.pos),0.9f)) continue;
			auto wait=max(0.0f,convertMana-mana)/income;
			float carry=noDistance;
			foreach(ref t;v.sites.data) if(t.own&&(t.altar||t.shrine)) carry=min(carry,distance2D(t.pos,s.pos)/walkingSpeed);
			offer(WarlordObjective.convert,s.id,s.pos,convertValue*s.number,6.0f+max(0.0f,wait-distance/walkingSpeed)+0.25f*carry);
		}
	}
	static immutable float[5] manalithValues=[100.0f,14.0f,6.0f,4.5f,3.5f];
	auto manalithValue=manalithValues[min(v.numManaliths,$-1)]*(v.numManaliths<2?1.0f:expansionValue);
	int enemyMana=0; // manaliths of the enemies
	foreach(ref s;v.sites.data) if(s.enemy&&s.manalith) enemyMana++;
	foreach(ref s;v.sites.data){
		if(s.freeFount){
			auto rich=v.numManaliths&&mana>=0.9f*v.self.maxMana; // (he can defend himself, and the mana would be lost)
			auto forward=guardQuality>0.8f&&v.isForward(s.pos);
			if(blocked||!strong(ai.risk(v,s.pos),(rich?0.7f:1.0f)*(forward&&guardQuality>1.2f?0.8f:1.0f)*engageRatio)) continue;
			auto distance=distance2D(s.pos,v.self.pos);
			auto wait=max(0.0f,800.0f-mana)/income;
			float value=manalithValue;
			if(v.numManaliths>=2&&v.souls>=4) value*=0.4f; // (first the creatures)
			if(rich) value*=1.6f;
			if(!first&&distance<150.0f&&enemyMana<=1) value=max(value,denyValue); // (even a free manafount gives mana to an enemy who has hardly any)
			if(forward) value*=1.0f+forwardValue*guardQuality; // (a danger for the enemy that is hard to remove)
			if(!first) value=max(value,1.5f*v.shrineSouls(s));
			if(first) value/=1.0f+0.004f*distance2D(s.pos,v.home);
			if(v.allies.length){
				if(v.runs) value*=runnerShare;
				else if(!first&&distance>120.0f) value/=runnerShare;
			}
			foreach(ally;v.allies.data) if(!v.runs&&distance2D(ally,s.pos)<0.8f*distance){ value*=0.4f; break; } // (leave it to him)
			offer(WarlordObjective.fount,s.id,s.pos,value,6.0f+max(0.0f,wait-distance/walkingSpeed));
		}else if(s.worthDestroying){
			auto distance=distance2D(s.pos,v.center);
			if(v.numFighters<2||ai.squadStrength(v,s.id)>0.0f&&distance>200.0f) continue;
			if(ai.aggression<=0.0f) continue;
			if(strong(ai.risk(v,s.pos),1.3f/ai.aggression)&&ai.aggression*v.localOwn>siteRatio*ai.enemyEstimate) offer(WarlordObjective.site,s.id,s.pos,(s.manalith?0.7f*manalithValue+3.0f:4.0f)*(v.atHome(s)?nearHome:1.0f),10.0f);
		}else if(s.own&&s.threat>raidThreat){
			auto last=s.manalith&&v.numManaliths==1&&lastValue>1.0f;
			if(ai.squadStrength(v,s.id)>1.3f*s.threat||!strong(s.threat,last?0.5f:0.8f)) continue;
			offer(WarlordObjective.defend,s.id,s.pos,(last?lastValue:1.0f)*(s.altar||v.numManaliths>2?0.7f:1.0f)*max(0.4f,min(1.3f,s.threat/400.0f))*defendValue,5.0f,mana>=850.0f?12.0f:noDistance);
		}
	}
	if(!first&&v.numFighters>=2) foreach(ref s;v.sites.data)
		if(s.ally&&s.threat>raidThreat&&strong(s.threat,0.8f)) offer(WarlordObjective.defend,s.id,s.pos,helpShare*defendValue,5.0f);
	if(!first&&v.numFighters) foreach(ally;v.allies.data){ // he fights against more enemies: go there, best with a teleport
		auto enemies=v.enemyStrengthNear(ally,130.0f);
		if(enemies<2.0f*raidThreat) continue;
		float friends=0.0f;
		foreach(ref u;v.friends.data) if(distance2D(u.pos,ally)<130.0f) friends+=u.strength;
		if(enemies<0.7f*friends||v.localOwn+friends<0.8f*enemies) continue; // (he does not need it, or it is too late)
		if(distance2D(ally,v.self.pos)<100.0f) continue;
		int site=-1;
		foreach(i,ref s;v.sites.data) if((s.ally||s.own)&&distance2D(s.pos,ally)<200.0f&&(site==-1||distance2D(s.pos,ally)<distance2D(v.sites[site].pos,ally))) site=cast(int)i;
		if(site==-1) continue;
		offer(WarlordObjective.defend,v.sites[site].id,ally,aidValue,5.0f,mana>=850.0f?12.0f:noDistance);
	}
	if(v.homeDesecrated) foreach(ref s;v.sites.data) if(s.own&&s.altar) offer(WarlordObjective.defend,s.id,s.pos,60.0f,5.0f);
	foreach(ref e;v.enemies.data){
		if(!e.wild||e.ghost||first||v.numFighters<3) continue;
		float souls=0.0f;
		foreach(ref w;v.enemies.data) if(w.wild&&distance2D(w.pos,e.pos)<60.0f) souls+=w.souls;
		if(strong(ai.risk(v,e.pos),2.0f)) offer(WarlordObjective.camp,e.id,e.pos,campValue*souls,10.0f+4.0f*souls);
	}
	if(v.numFighters&&!v.combat&&v.guardSouls>releaseShare*(v.armySouls+v.guardSouls)) foreach(ref u;v.own.data){
		// too many souls are bound: is it worth the time to kill a guardian? (a sturdy one stays)
		if(!u.guardian||u.hoar||v.enemyStrengthNear(u.pos,200.0f)>0.0f) continue;
		float rate=0.0f;
		foreach(ref w;v.own.data) if(w.inArmy&&!(u.flying&&!w.flying&&w.range==0.0f)) rate+=w.range>0.0f?w.ranged*u.rangedResistance:w.melee*u.meleeResistance;
		auto time=8.0f+3.0f*u.health/max(0.001f,rate*state.friendlyDamageFactor); // (it moves, defends itself and recovers)
		if(time<45.0f) offer(WarlordObjective.release,u.id,u.pos,soulValue*u.souls-2.0f,time);
	}
	foreach(ref e;v.enemies.data){ // a wizard who has lost his army must not recover
		if(!e.wizard||e.ghost||first||v.numFighters<2||e.certainty<0.3f||state.frame<ai.huntBlockedFrame) continue;
		if(ai.aggression<=0.0f||ai.aggression*v.localOwn<huntRatio*(v.escort(e)+0.5f*e.strength)) continue;
		int manaliths=0;
		bool building=false;
		foreach(ref s;v.sites.data){
			if(s.manalith&&s.side==e.side) manaliths++;
			if(s.freeFount&&distance2D(s.pos,e.pos)<40.0f) building=true;
		}
		offer(WarlordObjective.hunt,e.id,e.pos,huntValue*(manaliths==0?5.0f:manaliths==1?2.0f:1.0f)*(building?1.5f:1.0f),15.0f);
	}
	if(ai.targetAltar&&(ai.aggression>0.0f||v.desecrating)&&v.mainSouls>=armyShare*(1.0f-raidShare)*max(1,v.armySouls+v.souls)&&v.numFighters&&!first
	   &&(v.mainSouls>=minArmySouls||v.ownStrength+0.5f*v.allyStrength>1.5f*ai.enemyEstimate)&&(mana>=attackMana||ai.objective==WarlordObjective.siege)){
		int enemyManaliths=0;
		Vector3f position;
		foreach(ref s;v.sites.data){
			if(s.enemy&&s.manalith) enemyManaliths++;
			if(s.id==ai.targetAltar) position=s.pos;
		}
		auto superiority=(v.localOwn+0.3f*(v.ownStrength-v.localOwn)+0.5f*v.allyStrength)/max(1.0f,ai.enemyEstimate);
		auto value=siegeValue*max(0.0f,min(2.0f,ai.aggression*v.boldness*superiority-siegeRatio));
		if(v.numManaliths>enemyManaliths) value*=1.3f;
		if(enemyManaliths<=1) foreach(ref e;v.enemies.data){ // nothing stops the desecration while he has neither mana nor creatures, and his last manalith is usually guarded well
			if(e.wizard&&(e.ghost||e.mana<800.0f)&&v.opposition<0.3f*v.localOwn) value=max(value,finishValue);
		}
		if(v.desecrating) value=100.0f;
		offer(WarlordObjective.siege,ai.targetAltar,position,value,50.0f);
	}
	if(checks<3&&objective.among(WarlordObjective.fount,WarlordObjective.convert,WarlordObjective.souls)&&ai.knownWay(state,objectivePosition)==-1){
		// the straight line may lead over water: choose again with the real distance
		int oldest=0;
		foreach(k;1..WarlordAI.maxWays) if(ai.wayFrames[k]<ai.wayFrames[oldest]) oldest=k;
		ai.wayTo[oldest]=objectivePosition;
		ai.wayFrames[oldest]=state.frame;
		ai.detours[oldest]=v.detour(state,objectivePosition);
		if(ai.detours[oldest]>1.3f){ ai.chooseObjective(v,state,checks+1); return; }
	}
	if(objective==WarlordObjective.hunt&&objective==ai.objective&&state.frame-ai.objectiveFrame>huntTime*updateFPS){
		ai.huntBlockedFrame=state.frame+45*updateFPS;
		objective=WarlordObjective.none;
	}
	if(objective!=ai.objective||objectiveId!=ai.objectiveId&&!(objective==WarlordObjective.souls)){
		ai.objectiveFrame=state.frame;
		ai.marchPoint=Vector3f.init;
	}else if(objective.among(WarlordObjective.fount,WarlordObjective.convert,WarlordObjective.souls)&&state.frame-ai.objectiveFrame>90*updateFPS){
		ai.errandBlockedFrame=state.frame+30*updateFPS;
		objective=WarlordObjective.none;
	}
	ai.objective=objective;
	ai.objectiveId=objectiveId;
	ai.objectivePosition=objectivePosition;
}

// strength of the creatures around an enemy
float escort(B)(ref WarlordView!B v,ref WarlordUnit w){
	float result=0.0f;
	foreach(ref e;v.enemies.data) if(e.side==w.side&&!e.wizard&&!e.ghost&&(!e.guardian||distance2D(e.pos,w.pos)<40.0f)&&distance2D(e.pos,w.pos)<120.0f) result+=e.certainty*e.strength;
	return result;
}

// an enemy spell is about to take a valuable creature: far away, its soul or the creature itself falls to the own army
bool planEscape(B)(ref WarlordAI ai,ref WarlordView!B v,ObjectState!B state){
	if(v.self.ghost||v.desecrating||v.homeDesecrated||!v.canAct&&!ai.teleportSite||v.self.mana<810.0f) return false;
	if(v.localOwn>1.5f*v.localEnemy) return false; // (the enemy cannot use it here)
	int index=-1;
	float best=2.5f;
	foreach(i,ref u;v.own.data){
		if(u.doom<1.2f||u.guardian) continue;
		auto distance=distance2D(u.pos,v.self.pos);
		if(distance>27.0f+0.7f*u.speed*(u.doom-1.2f)) continue;
		auto value=u.souls*(u.stolen?1.5f:1.0f);
		if(value>best){ best=value; index=cast(int)i; }
	}
	if(index==-1) return false;
	bool possible=false;
	foreach(entry;v.wizard.getSpells())
		if(entry.spell.tag==SpellTag.teleport&&entry.level<=v.level&&entry.cooldown<=0.0f) possible=true;
	if(!possible) return false;
	int site=0;
	float farthest=200.0f;
	foreach(ref s;v.sites.data){
		if(!s.own||s.threat>raidThreat) continue;
		float distance=distance2D(s.pos,v.self.pos);
		foreach(ref e;v.enemies.data) if(e.wizard&&!e.ghost) distance=min(distance,distance2D(s.pos,e.pos));
		if(distance>farthest){ farthest=distance; site=s.component; }
	}
	if(!site) return false;
	ai.teleportSite=site;
	ai.teleportFrame=state.frame;
	v.escaping=v.own[index].id;
	return true;
}

// a teleport shortens long ways
void planTeleport(B)(ref WarlordAI ai,ref WarlordView!B v,ObjectState!B state){
	if(ai.planEscape(v,state)) return;
	if(state.frame<ai.teleportFrame) return; // (the last one failed)
	// some wizards of campaign maps start on another island than their altar: they can only leave it with a teleport, whatever it costs
	int island(Vector3f position){ return state.pathFinder.getComponentId(position,state); }
	bool stranded=false;
	if(state.settings.gameMode==GameMode.scenario&&!v.self.ghost&&!isNaN(ai.objectivePosition.x)){
		auto from=island(v.self.pos), to=island(ai.objectivePosition);
		stranded=from>=0&&to>=0&&from!=to; // (-1: no ground)
	}
	auto urgent=ai.objective==WarlordObjective.defend||stranded;
	bool possible=!v.self.ghost&&v.pressure<=0.3f*v.localOwn&&!v.desecrating&&ai.objective!=WarlordObjective.none&&ai.mode!=WarlordMode.retreat
		&&v.self.mana>=(urgent?850.0f:teleportMana);
	int site=0;
	if(possible&&!v.homeDesecrated){
		if(v.battle&&ai.objective!=WarlordObjective.defend) possible=false;
		foreach(ref s;v.soulList.data) if(s.own&&s.creature&&distance2D(s.pos,v.self.pos)<100.0f) possible=false; // (collect them first)
	}
	if(possible){
		possible=false;
		foreach(entry;v.wizard.getSpells())
			if(entry.spell.tag==SpellTag.teleport&&entry.level<=v.level&&entry.cooldown<=0.0f) possible=true;
	}
	if(possible){
		auto goal=ai.objectivePosition;
		auto best=stranded?float.infinity:distance2D(v.self.pos,goal)-(urgent?0.6f:1.0f)*teleportGain;
		foreach(ref s;v.sites.data){
			if(!s.own&&!s.ally||s.threat>raidThreat&&s.id!=ai.objectiveId) continue;
			if(stranded&&island(s.pos)!=island(goal)) continue;
			auto distance=distance2D(s.pos,goal);
			if(distance<best){ best=distance; site=s.component; }
		}
	}
	if(!site){ ai.teleportSite=0; return; }
	if(!ai.teleportSite) ai.teleportFrame=state.frame;
	ai.teleportSite=site;
	if(state.frame-ai.teleportFrame>12*updateFPS){
		ai.teleportSite=0;
		ai.teleportFrame=state.frame+20*updateFPS;
	}
}
bool readyForTeleport(B)(ref WarlordAI ai,ref WarlordView!B v,ObjectState!B state){
	if(!ai.teleportSite) return false;
	if(v.escaping) foreach(ref u;v.own.data) if(u.id==v.escaping) return (u.pos-v.self.pos).length<27.0f;
	float near=0.0f, all=0.0f;
	foreach(ref u;v.own.data){
		if(!u.inArmy&&!u.hoar||distance2D(u.pos,v.self.pos)>150.0f) continue;
		auto weight=u.hoar?200.0f:u.strength;
		all+=weight;
		if((u.pos-v.self.pos).length<27.0f) near+=weight;
	}
	return near>=0.8f*all||state.frame-ai.teleportFrame>(ai.objective==WarlordObjective.defend?3:6)*updateFPS;
}

// ---- raids ----

// the army can spare a few creatures
bool canRaid(B)(ref WarlordAI ai,ref WarlordView!B v){ return (!v.goals||v.goals.raids)&&(v.armySouls>=raidArmy||v.ownStrength>=raidSuperiority*ai.enemyEstimate); }

float raidValue(ref WarlordUnit u){ return u.raider?u.speed*sqrt(u.siegeRate/max(1,u.souls)):0.0f; }

// all enemy wizards who can act fight against the own army, which does not need everybody
bool enemiesBusy(B)(ref WarlordView!B v){
	if(!doublePressure||v.mainSouls<5||v.numManaliths==0||v.localOwn<0.7f*v.localEnemy||v.goals&&!v.goals.raids) return false;
	bool any=false;
	foreach(ref e;v.enemies.data){
		if(!e.wizard||e.ghost||e.wild) continue;
		if(!e.visible||distance2D(e.pos,v.center)>busyRange) return false;
		any=true;
	}
	return any;
}

void commandSquads(B)(ref WarlordAI ai,ref WarlordView!B v,ObjectState!B state){
	foreach(i,ref id;ai.squadMembers){ // forget the dead
		if(!id) continue;
		bool found=false;
		foreach(ref u;v.own.data) if(u.id==id&&u.available) found=true;
		if(!found) id=0;
	}
	bool[WarlordAI.maxSquads] used;
	foreach(k;0..WarlordAI.maxSquads){
		foreach(ref u;v.own.data) if(u.squad==k) used[k]=true;
		if(used[k]) ai.commandSquad(v,k,state);
		else ai.squadTargets[k]=0;
	}
	if(state.frame%(updateFPS/2)>=thinkPeriod) return;
	auto busy=v.enemiesBusy;
	if(v.self.ghost||v.homeDesecrated||ai.teleportSite||!busy&&!(v.goals&&v.goals.raid)&&v.localEnemy>200.0f&&v.localEnemy>0.8f*v.localOwn) return;
	int raidSouls=v.armySouls-v.mainSouls;
	foreach(k;0..WarlordAI.maxSquads){
		if(used[k]) continue;
		auto target=ai.chooseRaid(v,v.center,0.0f);
		if(target==-1) return;
		auto site=&v.sites[target];
		auto ordered=v.goals&&v.goals.raid==site.id;
		auto pressure=busy&&!site.own&&!ordered&&!site.guardians&&!raidSouls; // (one creature)
		if(!site.own&&!ordered&&!pressure&&(ai.aggression*v.mainSouls<minMainSouls||v.numManaliths==0||!ai.canRaid(v))) return;
		auto needed=max(250.0f,1.2f*(site.own?site.threat:ai.risk(v,site.pos)));
		int allowed=max(site.own?3:ordered?cast(int)(0.6f*v.armySouls):0,cast(int)((site.own?0.5f:raidShare)*v.armySouls)-raidSouls);
		if(pressure) allowed=max(allowed,raiderSouls);
		// the fastest creatures that are free
		int[WarlordAI.squadSize] members=0;
		int number=0, souls=0;
		float strength=0.0f, rate=0.0f;
		while(number<WarlordAI.squadSize&&(strength<needed||rate<450.0f&&!site.own)){
			float best=0.0f;
			int index=-1;
			foreach(i,ref u;v.own.data){
				if(!u.inArmy||souls+u.souls>allowed||u.health<0.5f*u.maxHealth) continue;
				bool taken=false;
				foreach(j;0..number) if(members[j]==i) taken=true;
				if(taken) continue;
				auto value=site.own?u.speed*(0.5f+min(1.0f,u.strength/500.0f)):ordered?u.speed*sqrt(u.siegeRate/max(1,u.souls))*(u.range>0.0f?0.3f:1.0f):raidValue(u);
				auto useful=u.strength;
				if(site.own){ // cheap creatures that can hurt the raiders
					useful*=v.matchAt(u,site.pos);
					value=u.speed*(0.2f+min(1.0f,useful/500.0f))/(1.0f+u.souls);
					if(useful<0.25f*u.strength) continue;
				}
				if(value>best){ best=value; index=cast(int)i; }
			}
			if(index==-1) break;
			members[number++]=index;
			souls+=v.own[index].souls;
			strength+=v.own[index].strength*(site.own?v.matchAt(v.own[index],site.pos):1.0f);
			rate+=v.own[index].siegeRate;
		}
		if(!number||!ordered&&!pressure&&(strength<0.7f*needed||!site.own&&rate<300.0f)) return;
		if(ordered) v.goals.raid=0;
		foreach(j;0..number){
			ai.squadMembers[k*WarlordAI.squadSize+j]=v.own[members[j]].id;
			v.own[members[j]].squad=k;
		}
		ai.squadTargets[k]=site.id;
		ai.squadFrames[k]=state.frame;
		return;
	}
}

// how much of its strength a creature can use against the enemies near a building
float matchAt(B)(ref WarlordView!B v,ref WarlordUnit u,Vector3f position){
	float total=0.0f, useful=0.0f;
	foreach(ref e;v.enemies.data){
		if(e.ghost||e.wild||e.hoar||e.doctor||e.wizard||e.guardian||distance2D(e.pos,position)>=threatRange+min(40.0f,0.5f*e.range)) continue;
		total+=e.strength;
		useful+=e.strength*match(u,e);
	}
	return total>0.0f?useful/total:1.0f;
}

// how long the best available guardian lasts, about 1 for a storm giant and 1.4 for a taurock
float guardQuality(B)(ref WarlordView!B v){
	float result=0.0f;
	foreach(ref u;v.own.data) if(u.inArmy&&v.canSpare(u)&&v.guardLasts(u)>=leastGuard) result=max(result,v.guardValue(u)/34.0f);
	return result;
}
// an enemy manalith next to the own altar
bool atHome(B)(ref WarlordView!B v,ref WarlordSite s){ return s.enemy&&s.manalith&&distance2D(s.pos,v.home)<200.0f&&!v.isForward(s.pos); }
// closer to an enemy altar than to the own one
bool isForward(B)(ref WarlordView!B v,Vector3f position){
	foreach(ref t;v.sites.data) if(t.altar&&t.enemy&&distance2D(t.pos,position)<distance2D(v.home,position)) return true;
	return false;
}
// index of the building that a new group should attack or defend, or -1
int chooseRaid(B)(ref WarlordAI ai,ref WarlordView!B v,Vector3f from,float strength){
	float best=0.0f;
	int result=-1;
	auto busy=v.enemiesBusy;
	if(v.goals&&v.goals.raid){
		foreach(i,ref s;v.sites.data) if(s.id==v.goals.raid&&s.enemy&&s.health>0.0f) return cast(int)i;
		v.goals.raid=0;
	}
	foreach(i,ref s;v.sites.data){
		if(!s.worthDestroying&&!(s.own&&s.threat>raidThreat)) continue;
		if(!s.own&&ai.aggression<=0.0f) continue;
		bool taken=s.id==ai.objectiveId;
		float spread=1.0f;
		foreach(k;0..WarlordAI.maxSquads){
			if(!ai.squadTargets[k]) continue;
			if(ai.squadTargets[k]==s.id) taken=true;
			else foreach(ref t;v.sites.data) if(t.id==ai.squadTargets[k]) spread=min(spread,0.4f+distance2D(t.pos,s.pos)/700.0f);
		}
		if(taken) continue;
		if(s.own&&distance2D(s.pos,v.center)<150.0f) continue; // the army is there
		auto risk=s.own?s.threat:ai.risk(v,s.pos);
		if(strength>0.0f&&risk>strength) continue;
		if(!s.own){ // (a wizard kills raiders quickly)
			bool guarded=false;
			foreach(ref e;v.enemies.data) if(e.wizard&&!e.ghost&&e.certainty>0.5f&&distance2D(e.pos,s.pos)<100.0f) guarded=true;
			if(guarded) spread*=0.3f;
			if(strength==0.0f){ // a raid that a wizard can reach in time costs souls
				bool caught=false;
				foreach(ref e;v.enemies.data) if(e.wizard&&!e.ghost&&e.certainty>0.3f&&distance2D(e.pos,s.pos)<130.0f&&distance2D(v.self.pos,e.pos)>120.0f) caught=true;
				// only while it is known that he is far away
				float wizard=noDistance;
				foreach(ref e;v.enemies.data) if(e.wizard&&!e.ghost&&e.certainty>0.2f) wizard=min(wizard,distance2D(e.pos,s.pos));
				bool gone=true; // (or cannot act)
				foreach(ref e;v.enemies.data) if(e.wizard&&!e.ghost) gone=false;
				if(wizard<(busy?busySafe:raidSafe)||wizard==noDistance&&!gone) caught=true;
				if(caught) continue;
			}
		}
		auto value=(s.own?2.0f:s.manalith?1.0f:0.6f)*(v.atHome(s)?nearHome:1.0f)*spread/((200.0f+distance2D(s.pos,from))*(1.0f+risk/400.0f));
		if(value>best){ best=value; result=cast(int)i; }
	}
	return result;
}

void disband(B)(ref WarlordAI ai,ref WarlordView!B v,int k){
	ai.squadMembers[k*WarlordAI.squadSize..(k+1)*WarlordAI.squadSize]=0;
	ai.squadTargets[k]=0;
	foreach(ref u;v.own.data) if(u.squad==k) u.squad=-1;
}

// a wizard kills single creatures easily and takes their souls
bool hunted(B)(ref WarlordView!B v,ref WarlordUnit u){
	if(u.harasses||u.guardian||!v.self.ghost&&distance2D(u.pos,v.self.pos)<150.0f) return false;
	foreach(ref e;v.enemies.data){
		if(!e.wizard||e.ghost||e.casting||!e.visible||distance2D(e.pos,u.pos)>loneRange) continue;
		float strength=0.0f;
		foreach(ref w;v.own.data) if(w.available&&distance2D(w.pos,u.pos)<50.0f) strength+=w.strength;
		if(strength<loneStrength*e.strength) return true;
	}
	return false;
}

// Where a raider goes next: around the enemy wizards, best behind the enemy altar while they are away from it. They should
// neither see him early nor reach him with spells.
Vector3f raidWay(B)(ref WarlordView!B v,ref WarlordUnit u,Vector3f goal,ObjectState!B state){
	float exposed(Vector3f a,Vector3f b){ // length of the way within reach of an enemy wizard
		auto way=b-a;
		way.z=0.0f;
		auto length=way.length;
		if(length<1.0f) return 0.0f;
		auto direction=way/length;
		float result=0.0f;
		foreach(ref e;v.enemies.data){
			if(!e.wizard||e.ghost||e.wild||e.certainty<0.3f) continue;
			auto away=e.pos-a;
			away.z=0.0f;
			auto along=dot(away.xy,direction.xy);
			auto aside=away.lengthsqr-along*along;
			if(aside>=spellReach*spellReach) continue;
			auto half=sqrt(spellReach*spellReach-aside);
			result+=max(0.0f,min(length,along+half)-max(0.0f,along-half));
		}
		return result;
	}
	auto direct=exposed(u.pos,goal);
	if(direct<=10.0f) return goal;
	auto best=distance2D(u.pos,goal)+exposedWay*direct;
	auto result=goal;
	void consider(Vector3f point){
		if(distance2D(u.pos,point)<25.0f||!state.isOnGround(point)||!state.pathFinder.unblocked(point,state)) return;
		auto length=distance2D(u.pos,point)+distance2D(point,goal)+exposedWay*(exposed(u.pos,point)+exposed(point,goal))+20.0f;
		if(length<best){ best=length; result=point; }
	}
	if(u.order==CommandType.move&&!u.orderTarget&&distance2D(u.orderPosition,goal)>35.0f&&distance2D(u.orderPosition,v.self.pos)>50.0f){ // (no turning back and forth)
		consider(u.orderPosition);
		if(result!=goal) best-=40.0f;
	}
	foreach(ref s;v.sites.data) if(s.altar&&s.enemy) consider(s.pos+Vector3f(15.0f,15.0f,0.0f));
	foreach(ref e;v.enemies.data){
		if(!e.wizard||e.ghost||e.wild||e.certainty<0.3f) continue;
		static immutable float[2][8] directions=[[1.0f,0.0f],[0.7071f,0.7071f],[0.0f,1.0f],[-0.7071f,0.7071f],[-1.0f,0.0f],[-0.7071f,-0.7071f],[0.0f,-1.0f],[0.7071f,-0.7071f]];
		foreach(ref d;directions) foreach(far;0..2) consider(e.pos+(far?1.8f:1.25f)*spellReach*Vector3f(d[0],d[1],0.0f));
	}
	return result;
}

void commandSquad(B)(ref WarlordAI ai,ref WarlordView!B v,int k,ObjectState!B state){
	auto center=Vector3f(0.0f,0.0f,0.0f);
	float strength=0.0f, danger=0.0f;
	int number=0;
	foreach(ref u;v.own.data){
		if(u.squad!=k) continue;
		center+=u.pos;
		strength+=u.strength;
		number++;
	}
	center=center/number;
	foreach(ref e;v.enemies.data)
		if(!e.ghost&&e.visible&&!e.hoar&&!e.doctor&&distance2D(e.pos,center)<(e.wizard?raidWary:80.0f+0.5f*e.range)) danger+=(e.wizard?(!e.shielded&&number<=3?2.0f:number<=2?1.2f:0.6f):1.0f)*e.strength;
	int site=-1;
	foreach(i,ref s;v.sites.data) if(s.id==ai.squadTargets[k]) site=cast(int)i;
	bool useful=site!=-1&&(v.sites[site].worthDestroying||v.sites[site].own&&v.sites[site].threat>0.0f);
	if(useful) ai.squadFrames[k]=state.frame;
	else if(site!=-1&&v.sites[site].own&&state.frame-ai.squadFrames[k]<5*updateFPS) useful=true;
	bool close=site!=-1&&distance2D(v.sites[site].pos,center)<60.0f&&(v.sites[site].own||danger<=2.0f*strength||v.sites[site].health<600.0f); // (it is nearly done)
	if(!useful||danger>raidCourage*strength&&!close||v.homeDesecrated){
		ai.squadTargets[k]=0;
		site=v.homeDesecrated?-1:ai.chooseRaid(v,center,1.2f*strength);
		if(site==-1){ ai.disband(v,k); return; }
		ai.squadTargets[k]=v.sites[site].id;
		ai.squadFrames[k]=state.frame;
	}
	auto target=&v.sites[site];
	int doctor=-1;
	if(danger<raidCourage*strength) foreach(i,ref e;v.enemies.data) if(e.doctor&&e.visible&&distance2D(e.pos,center)<120.0f) doctor=cast(int)i;
	foreach(ref u;v.own.data){
		if(u.squad!=k||u.order==CommandType.useAbility) continue;
		if(v.hunted(u)){ v.sendTo(state,u,CommandType.move,v.self.ghost?v.home:v.self.pos,20.0f); continue; }
		if(doctor!=-1&&(!v.enemies[doctor].flying||u.flying||u.range>0.0f)){ // save a creature that is being converted
			if(u.order!=CommandType.attack||u.orderTarget!=v.enemies[doctor].id) v.giveOrder(state,u,CommandType.attack,unitTarget(v.enemies[doctor]));
			continue;
		}
		auto distance=distance2D(u.pos,target.pos);
		if(target.own){
			if(v.attackBest(u,target.pos,threatRange+30.0f,state)) continue;
			v.sendTo(state,u,CommandType.guardArea,target.pos,30.0f);
			continue;
		}
		if(distance<max(70.0f,u.range)){
			if(danger>0.0f&&danger<0.8f*strength&&v.attackBest(u,target.pos,60.0f,state)) continue; // first the weak defenders
			if(u.order==CommandType.attack&&u.orderTarget==target.component) continue;
			v.giveOrder(state,u,CommandType.attack,centerTarget(target.component,state));
			continue;
		}
		if(distance>150.0f&&danger==0.0f&&u.ability.among(SpellTag.runAway,SpellTag.stealth)){
			v.useAbility(u,OrderTarget.init,state);
			continue;
		}
		auto next=v.raidWay(u,target.pos,state);
		v.sendTo(state,u,CommandType.move,next,next==target.pos?20.0f:35.0f);
	}
}

// ---- abilities ----

bool useAbility(B)(ref WarlordView!B v,ref WarlordUnit u,OrderTarget target,ObjectState!B state){
	auto ability=SacSpell!B.get(u.ability);
	if(!ability) return false;
	if(ability.requiresTarget&&(!ability.isApplicable(summarize(target,v.side,state)))) return false;
	v.giveOrder(state,u,CommandType.useAbility,target);
	u.ability="\0\0\0\0";
	return true;
}

void useAbilities(B)(ref WarlordView!B v,ref WarlordAI ai,ObjectState!B state){
	foreach(ref u;v.own.data){
		if(!u.available||u.ability[0]=='\0'||u.order==CommandType.useAbility) continue;
		int enemies=0, friends=0;
		float closest=noDistance;
		foreach(ref e;v.enemies.data){
			if(e.ghost||!e.visible||e.hoar||e.doctor) continue;
			auto distance=distance2D(e.pos,u.pos);
			closest=min(closest,distance);
			if(distance<40.0f) enemies++;
		}
		foreach(ref w;v.own.data) if(w.id!=u.id&&distance2D(w.pos,u.pos)<30.0f&&w.health<w.maxHealth) friends++;
		switch(u.ability) with(SpellTag){
			case lifeShield:
				if(!u.shielded&&closest<(u.harasses?80.0f:lifeShieldRange)) v.useAbility(u,OrderTarget.init,state);
				break;
			case protector:
				if(closest<50.0f&&friends>=2&&!u.shielded) v.useAbility(u,OrderTarget.init,state);
				break;
			case haloOfEarthAbility:
				if(enemies>=2) v.useAbility(u,OrderTarget.init,state);
				break;
			case quake:
				int own=0;
				foreach(ref w;v.own.data) if(w.id!=u.id&&distance2D(w.pos,u.pos)<40.0f) own++;
				if(enemies>=2&&enemies>own) v.useAbility(u,OrderTarget.init,state);
				break;
			case runAway:
				if(ai.mode==WarlordMode.retreat&&u.squad==-1&&closest<80.0f) v.useAbility(u,OrderTarget.init,state);
				break;
			case oil,stickyBomb,blightMites,webPull,cagePull:
				if((state.frame/thinkPeriod+u.id)%(u.ability==webPull||u.ability==cagePull?8:25)) break; // (not all at once, and not again and again if it does not work)
				auto pulls=u.ability==webPull||u.ability==cagePull;
				auto range=pulls?46.0f:u.ability==oil?66.0f:bombRange;
				float best=0.0f;
				int target=-1;
				foreach(i,ref e;v.enemies.data){
					if(e.ghost||!e.visible||e.hoar||e.doctor||e.guardian||e.shielded||(e.pos-u.pos).length>range) continue;
					if(pulls&&distance2D(e.pos,u.pos)<(e.wizard?12.0f:20.0f)) continue;
					if(!state.terrainLineOfSight(u.pos+Vector3f(0.0f,0.0f,2.0f),e.pos+Vector3f(0.0f,0.0f,2.0f))) continue;
					float value=0.0f;
					if(pulls) value=e.wizard?2000.0f+(e.casting?1000.0f:0.0f):0.0f; // (for anything else, it is a waste of time)
					else foreach(ref w;v.enemies.data) if(!w.ghost&&distance2D(w.pos,e.pos)<15.0f) value+=w.strength;
					if(!pulls) foreach(ref w;v.own.data) if(distance2D(w.pos,e.pos)<18.0f) value-=w.strength;
					if(u.ability==SpellTag.oil&&!e.oiled&&distance2D(e.pos,v.self.pos)<100.0f&&v.self.mana>400.0f) value*=1.5f; // (the wizard can set it on fire)
					if(u.ability==SpellTag.oil&&e.wizard) foreach(ref w;v.enemies.data) if(w.hoar&&distance2D(w.pos,e.pos)<15.0f) value+=60.0f;
					if(u.ability==stickyBomb&&(u.squad!=-1||value<250.0f)) continue; // (better attack buildings)
					if(value>best){ best=value; target=cast(int)i; }
				}
				if(target!=-1) v.useAbility(u,unitTarget(v.enemies[target]),state);
				break;
			case breathOfLife: // raises own dead creatures
				foreach(ref s;v.soulList.data){
					if(!s.own||!s.creature||!s.emerged||(s.pos-u.pos).length>60.0f) continue;
					if(v.useAbility(u,OrderTarget(TargetType.soul,s.id,s.pos),state)) break;
				}
				break;
			default: break;
		}
	}
}

// ---- army ----

float priority(ref WarlordUnit e,bool desecrating,bool homeDesecrated){
	if(e.doctor) return homeDesecrated?3.0f:1.0f;
	if(e.hoar) return 0.05f;
	if(e.wizard&&e.shielded&&!desecrating) return 0.004f;
	if(e.wizard) return (desecrating?0.25f:wizardPriority)*(1.0f+2.0f*max(0.0f,1.0f-e.health/1400.0f));
	auto rate=max(e.melee,e.ranged);
	return (rate+20.0f)/(e.health+200.0f);
}

void commandArmy(B)(ref WarlordAI ai,ref WarlordView!B v,ObjectState!B state){
	if(!v.numFighters) return;
	auto fight=v.combat&&!(ai.mode==WarlordMode.retreat);
	if(!fight) ai.march(v,state);
	int index=0;
	bool retreating=ai.mode==WarlordMode.retreat;
	// before the attack, the army stays with the wizard
	auto defending=ai.mode==WarlordMode.build&&!v.self.ghost;
	auto together=defending||v.battle&&!v.self.ghost&&!retreating&&!v.desecrating;
	auto anchor=together?v.self.pos:v.center;
	auto leash=defending?guardRange:together?attackRange:300.0f;
	if(fight) v.chooseHarassers();
	if(v.battle&&v.self.mana>=0.97f*v.self.maxMana&&!v.self.ghost) leash=300.0f; // both sides wait: attack
	foreach(ref u;v.own.data){
		if(!u.inArmy||u.order==CommandType.useAbility) continue;
		if(!v.desecrating&&v.hunted(u)){ v.sendTo(state,u,CommandType.move,v.self.ghost?v.home:v.self.pos,20.0f); continue; }
		if(u.doom>0.0f&&v.escaping==u.id){ v.sendTo(state,u,CommandType.move,v.self.pos,8.0f); continue; }
		if(v.mercy!=-1&&v.own[v.mercy].id!=u.id&&v.own[v.mercy].id!=v.escaping&&v.attackOwn(u,v.own[v.mercy],state)) continue;
		if(ai.objective==WarlordObjective.release&&!fight){
			bool busy=false;
			foreach(ref w;v.own.data) if(w.id==ai.objectiveId&&w.guardian&&distance2D(w.pos,u.pos)<70.0f&&v.attackOwn(u,w,state)) busy=true;
			if(busy) continue;
		}
		if(ai.teleportSite&&!v.combat){ v.sendTo(state,u,CommandType.guardArea,v.self.pos+0.6f*formationOffset(index++%9,u,ai.marchFacing),10.0f); continue; }
		if(ai.mode==WarlordMode.attack&&!v.desecrating&&v.opposition<0.25f*v.localOwn&&attackSite(v,u,state)) continue;
		if((fight||distance2D(u.pos,v.center)>150.0f)&&attackBest(v,u,anchor,leash,state)) continue;
		if(retreating){ v.sendTo(state,u,CommandType.move,v.home+formationOffset(index++,u,ai.marchFacing),25.0f); continue; }
		if(distance2D(u.pos,v.center)>150.0f){ // straggler
			v.sendTo(state,u,CommandType.guardArea,v.center,40.0f);
			continue;
		}
		if(fight){
			// nothing in reach: go where the enemy is
			float best=noDistance;
			Vector3f position=v.center;
			foreach(ref e;v.enemies.data){
				if(e.ghost||!e.visible||e.guardian||e.flying&&u.range==0.0f&&!u.flying||distance2D(e.pos,anchor)>leash) continue;
				auto distance=distance2D(e.pos,u.pos);
				if(distance<best){ best=distance; position=e.pos; }
			}
			if(best>200.0f||distance2D(u.pos,anchor)>90.0f) position=defending?v.self.pos+15.0f*ai.directionToEnemy(v):v.center;
			v.sendTo(state,u,CommandType.advance,position,25.0f);
			continue;
		}
		if(ai.mode==WarlordMode.attack&&attackSite(v,u,state)) continue;
		if(isNaN(ai.marchPoint.x)) continue;
		auto position=ai.marchPoint+formationOffset(index++,u,ai.marchFacing);
		if(!state.pathFinder.unblocked(position,state)) position=ai.marchPoint;
		v.sendTo(state,u,ai.mode==WarlordMode.attack?CommandType.advance:CommandType.guardArea,position,12.0f);
	}
}

bool attackOwn(B)(ref WarlordView!B v,ref WarlordUnit u,ref WarlordUnit target,ObjectState!B state){
	if(target.flying&&!u.flying&&u.range==0.0f||distance2D(u.pos,target.pos)>max(70.0f,u.range)) return false;
	if(u.order!=CommandType.attack||u.orderTarget!=target.id) v.giveOrder(state,u,CommandType.attack,unitTarget(target));
	return true;
}

Vector3f formationOffset(int index,ref WarlordUnit u,Vector3f facing){
	if(isNaN(facing.x)) facing=Vector3f(0.0f,1.0f,0.0f);
	auto right=Vector3f(facing.y,-facing.x,0.0f);
	auto column=(index+1)/2*(index&1?1:-1);
	auto row=u.range>0.0f?-6.0f:8.0f;
	while(column>4){ column-=9; row-=8.0f; }
	while(column<-4){ column+=9; row-=8.0f; }
	return row*facing+(7.0f*column)*right;
}

bool attackBest(B)(ref WarlordView!B v,ref WarlordUnit u,Vector3f anchor,float leash,ObjectState!B state){
	auto reach=max(u.range,5.0f);
	float best=0.0f;
	int target=-1;
	foreach(i,ref e;v.enemies.data){
		if(e.ghost||!e.visible||e.guardian) continue; // (guardians: see attackSite)
		if(e.flying&&u.range==0.0f&&!u.flying) continue;
		auto distance=distance2D(u.pos,e.pos);
		if(keepAway&&u.range==0.0f&&!e.doctor){ // nobody fights in the reach of guardians that he cannot beat, and nobody feeds them
			bool guarded=false;
			foreach(ref s;v.sites.data) if(s.enemy&&s.guardians&&!s.takeable&&distance2D(s.pos,e.pos)<guardReach) guarded=true;
			if(guarded) continue;
		}
		// who can stop a dangerous spell in time does it, wherever the wizard is
		auto inTime=e.risk>=2.0f&&u.canStop(e)&&max(0.0f,distance-(u.stuns?0.9f*u.range:4.0f))/max(1.0f,u.speed)+(u.stuns?0.7f+0.9f*u.range/max(1.0f,u.shotSpeed):0.5f)<e.castLeft;
		if(!inTime){
			if(distance2D(e.pos,anchor)>leash) continue;
			if(distance>max(reach+20.0f,focusRange)) continue;
		}
		auto effect=u.range>0.0f?e.rangedResistance:min(e.meleeResistance,2.0f);
		float importance=priority(e,v.desecrating||v.hunting,v.homeDesecrated);
		if(e.pulls&&!v.self.ghost&&distance2D(e.pos,v.self.pos)<70.0f) importance*=catcherValue;
		if(e.doctor&&v.homeDesecrated&&distance2D(e.pos,v.home)>60.0f) importance=0.6f; // (first the ones at the altar)
		if(e.wizard&&e.casting&&u.canStop(e)) importance=max(importance,0.25f+v.interruptValue(e)/1500.0f);
		if(inTime) importance=max(importance,4.0f*(1.0f+max(0.0f,distance-reach)/20.0f));
		if(e.wizard&&v.hunting&&u.stuns&&!e.shielded) importance=max(importance,1.0f);
		if(e.wizard&&u.harasses&&(!e.shielded||u.stuns&&u.range>0.0f)) importance=max(importance,1.0f);
		if(e.wizard&&e.rooted&&!e.shielded&&u.range>0.0f&&distance<=reach+5.0f&&distance/max(1.0f,u.shotSpeed)+0.5f<e.castLeft) importance=max(importance,rootedWizard);
		if(e.wizard&&!e.shielded&&pressure(u.range,u.stuns)>=0.6f&&u.souls<=pressSouls&&distance<=reach+10.0f) importance=max(importance,pressWizard*(1.5f-min(1.0f,e.health/max(1.0f,e.maxHealth))));
		auto score=importance*(0.3f+effect)/(1.0f+max(0.0f,distance-reach)/20.0f);
		if(e.id==u.orderTarget&&u.order==CommandType.attack) score*=1.4f;
		if(e.assigned>1.3f*e.health&&!(e.wizard&&importance>=0.65f)) score*=0.35f;
		if(score>best){ best=score; target=cast(int)i; }
	}
	if(target==-1) return false;
	auto e=&v.enemies[target];
	e.assigned+=3.0f*(u.range>0.0f?u.ranged*e.rangedResistance:u.melee*e.meleeResistance);
	if(e.wizard&&u.stuns&&u.canStop(*e)){ // the shot arrives in time from a short distance only
		auto away=u.pos-e.pos;
		away.z=0.0f;
		bool inTime=e.casting&&away.length<u.range&&away.length/max(1.0f,u.shotSpeed)+0.7f<e.castLeft;
		if(away.length>0.6f*u.range&&!inTime){
			v.sendTo(state,u,CommandType.move,e.pos+0.45f*u.range*away.normalized,8.0f);
			return true;
		}
	}
	if(u.order==CommandType.attack&&u.orderTarget==e.id) return true;
	v.giveOrder(state,u,CommandType.attack,unitTarget(*e));
	return true;
}

// One or two creatures that hardly feel the spells of an enemy wizard go for him. If he can take a large creature with one
// spell, a small one that can interrupt him stays close to him.
void chooseHarassers(B)(ref WarlordView!B v){
	if(v.harassersChosen||v.numFighters<3) return;
	v.harassersChosen=true;
	int target=-1;
	float closest=110.0f;
	foreach(i,ref e;v.enemies.data){
		if(!e.wizard||e.ghost||e.wild||!e.visible) continue;
		auto distance=distance2D(e.pos,v.center);
		if(distance<closest){ closest=distance; target=cast(int)i; }
	}
	if(target!=-1&&v.battle) foreach(_;0..lockWizard){
		auto wizard=&v.enemies[target];
		float best=0.0f;
		int index=-1;
		foreach(i,ref u;v.own.data){
			if(!u.inArmy||u.harasses||!u.stuns||u.range==0.0f||u.souls>2||u.health<0.3f*u.maxHealth||distance2D(u.pos,wizard.pos)>u.range+40.0f) continue;
			auto value=(0.3f+u.health/max(1.0f,u.maxHealth))/(60.0f+max(0.0f,distance2D(u.pos,wizard.pos)-u.range));
			if(u.order==CommandType.attack&&u.orderTarget==wizard.id) value*=1.5f;
			if(value>best){ best=value; index=cast(int)i; }
		}
		if(index==-1) break;
		v.own[index].harasses=true;
	}
	target=-1;
	closest=110.0f;
	foreach(i,ref e;v.enemies.data){
		if(!e.wizard||e.ghost||!e.visible||e.shielded) continue;
		auto distance=distance2D(e.pos,v.center);
		if(distance<closest){ closest=distance; target=cast(int)i; }
	}
	if(target==-1) return;
	auto wizard=&v.enemies[target];
	bool large=false;
	foreach(ref u;v.own.data) if(u.souls>=4&&!u.guardian&&distance2D(u.pos,wizard.pos)<120.0f) large=true;
	if(wizard.raises||wizard.halo&&v.numGuards) foreach(_;0..againstRaising){ // every raised creature is worth its souls: he should not get to it
		float best=0.0f;
		int index=-1;
		foreach(i,ref u;v.own.data){
			if(!u.inArmy||u.harasses||!u.stuns||u.range==0.0f||u.souls>3||distance2D(u.pos,wizard.pos)>140.0f) continue;
			auto value=(u.shielded?2.0f:1.0f)*(u.sped?1.5f:1.0f)*(0.3f+u.health/max(1.0f,u.maxHealth))/(u.souls*(60.0f+max(0.0f,distance2D(u.pos,wizard.pos)-u.range)));
			if(u.order==CommandType.attack&&u.orderTarget==wizard.id) value*=1.5f;
			if(value>best){ best=value; index=cast(int)i; }
		}
		if(index==-1) break;
		v.own[index].harasses=true;
	}
	int souls=0;
	foreach(_;0..2){
		float best=900.0f; // health against spells, for each soul
		int index=-1;
		foreach(i,ref u;v.own.data){
			if(!u.inArmy||u.harasses||u.melee<=0.0f&&!u.stuns||4*(souls+u.souls)>max(4,v.mainSouls)||distance2D(u.pos,wizard.pos)>110.0f) continue;
			auto stops=u.canStop(*wizard);
			auto resists=u.range==0.0f&&u.spellResistance<=0.25f;
			if(!resists&&!(stops&&wizard.dangerous&&large&&u.souls<=2&&!souls)) continue;
			auto value=min(6000.0f,u.health/max(0.1f,u.spellResistance))/max(1,u.souls)*u.speed/10.0f*(stops?2.0f:1.0f);
			if(u.order==CommandType.attack&&u.orderTarget==wizard.id) value*=1.5f;
			if(value>best){ best=value; index=cast(int)i; }
		}
		if(index==-1) return;
		v.own[index].harasses=true;
		souls+=v.own[index].souls;
	}
}

// souls that a shrine at a free manafount would be the closest place for (0 if there is one nearby)
int shrineSouls(B)(ref WarlordView!B v,ref WarlordSite fount){
	foreach(ref s;v.sites.data) if(s.own&&(s.altar||s.shrine)&&distance2D(s.pos,fount.pos)<shrineDistance) return 0;
	int result=0;
	foreach(ref s;v.soulList.data) if(s.convertible&&distance2D(s.pos,fount.pos)<120.0f) result+=s.number;
	return result;
}

bool worthDestroying(ref WarlordSite s){ return s.enemy&&(s.manalith||s.shrine)&&s.health>0.0f&&(!s.guardians||s.takeable); }

Vector3f attackGoal(B)(ref WarlordAI ai,ref WarlordView!B v,ObjectState!B state){
	if(!v.self.ghost&&distance2D(v.self.pos,v.center)>90.0f&&ai.objective!=WarlordObjective.hunt) return v.self.pos; // stay together
	if(ai.objective==WarlordObjective.hunt) foreach(ref e;v.enemies.data) if(e.id==ai.objectiveId) return e.pos;
	if(ai.objective!=WarlordObjective.siege) return ai.objectivePosition;
	// manaliths and shrines on the way
	float best=siteRange;
	Vector3f goal;
	foreach(ref s;v.sites.data){
		if(!s.worthDestroying) continue;
		auto distance=distance2D(s.pos,v.center);
		if(distance<best){ best=distance; goal=s.pos; }
	}
	if(!isNaN(goal.x)) return goal;
	int target=-1;
	foreach(ref s;v.sites.data) if(s.id==ai.targetAltar){ goal=s.pos; target=s.side; }
	if(ai.desecrateFrame&&state.frame-ai.desecrateFrame>huntDelay*updateFPS){
		// the enemy wizard survives the desecration: hunt him, and destroy the sources of his mana
		foreach(ref e;v.enemies.data) if(e.wizard&&!e.ghost&&e.side==target) return e.pos;
		best=noDistance;
		foreach(ref s;v.sites.data){
			if(s.side!=target||!s.worthDestroying) continue;
			auto distance=distance2D(s.pos,v.center);
			if(distance<best){ best=distance; goal=s.pos; }
		}
	}
	return goal;
}
bool attackSite(B)(ref WarlordView!B v,ref WarlordUnit u,ObjectState!B state){
	foreach(ref s;v.sites.data){
		if(!s.worthDestroying||distance2D(s.pos,u.pos)>max(50.0f,u.range)||distance2D(s.pos,v.center)>siteRange+20.0f) continue;
		if(u.order==CommandType.attack&&u.orderTarget==s.component) return true;
		v.giveOrder(state,u,CommandType.attack,centerTarget(s.component,state));
		return true;
	}
	return false;
}

// choose the next point on the way of the army
void march(B)(ref WarlordAI ai,ref WarlordView!B v,ObjectState!B state){
	Vector3f goal;
	final switch(ai.mode) with(WarlordMode){
		case build:{
			// between the wizard and the enemy
			auto direction=ai.directionToEnemy(v);
			ai.marchFacing=direction;
			auto position=v.self.pos+20.0f*direction;
			if(isNaN(ai.marchPoint.x)||distance2D(ai.marchPoint,position)>25.0f) ai.marchPoint=position;
			return;
		}
		case retreat:
			ai.marchFacing=ai.directionToEnemy(v);
			return;
		case attack:
			goal=ai.attackGoal(v,state);
			break;
	}
	if(isNaN(goal.x)) return;
	if(ai.needsMana(v)){
		Vector3f spot;
		if(v.manaSpot(state,v.self.pos,siegeRange,spot)){
			ai.marchFacing=ai.directionToEnemy(v);
			ai.marchPoint=spot+20.0f*ai.marchFacing;
			return;
		}
	}
	auto remaining=distance2D(v.center,goal);
	if(ai.objective==WarlordObjective.defend){ // the army does not wait for the wizard if it does not need him
		float threat=0.0f, own=0.0f;
		foreach(ref s;v.sites.data) if(s.id==ai.objectiveId) threat=s.threat;
		foreach(ref u;v.own.data) if(u.inArmy) own+=u.strength;
		if(own>1.1f*threat){
			auto direction=goal-v.center;
			direction.z=0.0f;
			if(direction.length>1.0f) ai.marchFacing=direction.normalized;
			ai.marchPoint=goal;
			return;
		}
	}
	if(remaining<35.0f){ // stay between the altar and the wizard
		ai.marchPoint=goal;
		return;
	}
	auto age=state.frame-ai.marchFrame;
	bool arrived=isNaN(ai.marchPoint.x)||distance2D(v.center,ai.marchPoint)<22.0f;
	if(age<30||!arrived&&age<4*updateFPS) return;
	auto wizardAhead=distance2D(v.self.pos,goal)<distance2D(v.center,goal);
	bool gathered=(v.numGathered>=0.7f*v.numFighters||wizardAhead)&&(wizardAhead||distance2D(v.self.pos,v.center)<gatherRange); // (nobody waits for a wizard who is in front)
	if(!gathered&&!isNaN(ai.marchPoint.x)){
		if(!ai.holdFrame) ai.holdFrame=state.frame;
		if(state.frame-ai.holdFrame<holdTime*updateFPS) return;
	}
	if(gathered) ai.holdFrame=0;
	else ai.holdFrame=state.frame;
	ai.marchFrame=state.frame;
	Array!Vector3f path;
	bool unreachable=false;
	auto start=v.center;
	if(!state.pathFinder.unblocked(start,state)){ // there is no way from a point that no creature could stand on
		float closest=noDistance;
		foreach(ref u;v.own.data){
			if(!u.inArmy||!state.pathFinder.unblocked(u.pos,state)) continue;
			auto distance=distance2D(u.pos,v.center);
			if(distance<closest){ closest=distance; start=u.pos; }
		}
	}
	state.findPath(path,unreachable,start,goal,10.0f);
	auto next=path.length?pointOnPath(path,start,marchStep):goal;
	if(distance2D(next,v.center)<15.0f&&!v.self.ghost&&distance2D(v.self.pos,goal)<remaining) next=v.self.pos;
	auto direction=next-v.center;
	direction.z=0.0f;
	if(direction.length>1.0f) ai.marchFacing=direction.normalized;
	ai.marchPoint=next;
}

Vector3f pointOnPath(ref Array!Vector3f path,Vector3f start,float length){ // (the path is stored in reverse order)
	auto position=start;
	foreach_reverse(p;path.data){
		auto distance=distance2D(position,p);
		if(distance>=length) return position+(length/distance)*(p-position);
		length-=distance;
		position=p;
	}
	return position;
}

Vector3f directionToEnemy(B)(ref WarlordAI ai,ref WarlordView!B v){
	auto direction=Vector3f(0.0f,1.0f,0.0f);
	foreach(ref s;v.sites.data) if(s.id==ai.targetAltar) direction=s.pos-v.self.pos;
	float best=250.0f;
	foreach(ref e;v.enemies.data){
		if(e.ghost||e.hoar) continue;
		auto distance=distance2D(e.pos,v.self.pos);
		if(distance<best){ best=distance; direction=e.pos-v.self.pos; }
	}
	direction.z=0.0f;
	return direction.length>1.0f?direction.normalized:Vector3f(0.0f,1.0f,0.0f);
}

void commandManahoars(B)(ref WarlordAI ai,ref WarlordView!B v,ObjectState!B state){
	int index=0;
	if(v.commands&&!v.self.ghost){ // orders of a player have no place in a formation, unless they are for a selection: otherwise all of them stand in his way
		bool needed=false;
		int number=0;
		foreach(ref u;v.own.data) if(u.hoar&&!u.guardian&&!u.dodging&&number<numCreaturesInGroup){
			number++;
			if(u.order!=CommandType.guard||u.orderTarget!=v.self.id) needed=true;
		}
		if(!needed) return;
		*v.commands~=Command!B(CommandType.clearSelection,v.side,v.wizard.id,0,Target.init,0.0f);
		number=0;
		foreach(ref u;v.own.data) if(u.hoar&&!u.guardian&&!u.dodging&&number<numCreaturesInGroup){
			number++;
			*v.commands~=Command!B(CommandType.toggleSelection,v.side,v.wizard.id,u.id,Target.init,0.0f);
		}
		*v.commands~=Command!B(v.side,v.wizard.id,Formation.phalanx);
		*v.commands~=Command!B(CommandType.guard,v.side,v.wizard.id,0,asTarget(unitTarget(v.self)),0.0f);
		return;
	}
	foreach(ref u;v.own.data){
		if(!u.hoar||u.guardian) continue;
		auto i=index++;
		if(v.self.ghost){
			if(!isNaN(v.home.x)) v.sendTo(state,u,CommandType.move,v.home,20.0f);
			continue;
		}
		if(u.order==CommandType.guard&&u.orderTarget==v.self.id) continue;
		if(distance2D(u.pos,v.self.pos)<22.0f+hoarBack) continue;
		auto offset=Vector2f(7.0f*(i%3-1),-8.0f-hoarBack-6.0f*(i/3));
		v.giveOrder(state,u,CommandType.guard,unitTarget(v.self),offset);
	}
}

// ---- wizard ----

void walkTo(B)(ref WarlordView!B v,ObjectState!B state,Vector3f position,float tolerance=4.0f){
	position=v.waitOutside(v.self.pos,v.self.speed,position);
	v.sendTo(state,v.self,CommandType.move,position,tolerance);
}

// eruptions and explosions can be seen seconds before they happen
void collectDangers(B)(ref WarlordView!B v,ObjectState!B state){
	if(!dodging) return;
	auto effects=&state.obj.opaqueObjects.effects;
	void add(Vector3f position,float radius,float left,float damage){
		if(left<=0.0f||distance2D(position,v.self.pos)>250.0f&&distance2D(position,v.center)>250.0f) return;
		v.dangers~=WarlordDanger(position,radius,left,damage);
	}
	void erupts(ref Erupt!B e,float least){
		add(e.position,max(cast(float)e.launchOuterRange,e.spell.damageRange),max(least,e.growDur-float(e.frame)/updateFPS),e.spell.amount);
	}
	foreach(ref c;effects.eruptCastings.data) erupts(c.erupt,float(c.manaDrain.timer)/updateFPS);
	foreach(ref e;effects.erupts.data) if(e.frame<e.growDur*updateFPS) erupts(e,0.0f);
	foreach(ref c;effects.explosionCastings.data){
		if(c.failed) continue;
		add(c.effects[0].position,min(50.0f,c.spell.effectRange+c.spell.damageRange),float(c.totalDelay-c.frame)/updateFPS,c.spell.amount);
	}
}
// a way does not lead into a dangerous place before it is over
Vector3f waitOutside(B)(ref WarlordView!B v,Vector3f from,float speed,Vector3f to){
	foreach(ref d;v.dangers.data){
		auto radius=d.radius+4.0f;
		auto start=from.xy-d.pos.xy, way=to.xy-from.xy;
		auto length=way.length;
		if(start.length<=radius||length<1.0f) continue;
		way=way/length;
		auto along=-dot(start,way);
		if(along<=0.0f) continue;
		auto side=start.lengthsqr-along*along;
		if(side>=radius^^2) continue;
		auto enter=along-sqrt(radius^^2-side);
		if(enter>=length||enter>speed*(d.left+0.3f)) continue; // (not there, or it is over then)
		auto stop=from.xy+max(0.0f,enter-1.0f)*way;
		to=Vector3f(stop.x,stop.y,from.z);
	}
	return to;
}
void dodgeArmy(B)(ref WarlordView!B v,ObjectState!B state){
	if(!armyDodges) return;
	foreach(ref d;v.dangers.data) foreach(ref u;v.own.data){
		if(u.guardian||u.dodging||u.sacrificed||u.doctor) continue;
		auto away=u.pos-d.pos;
		away.z=0.0f;
		auto distance=away.length;
		if(distance>=d.radius+12.0f) continue;
		if(distance>=d.radius){ // it waits outside
			if(u.order!=CommandType.none&&distance2D(u.orderPosition,d.pos)<d.radius) v.sendTo(state,u,CommandType.guardArea,u.pos,6.0f);
			u.dodging=true;
			continue;
		}
		if(d.radius-distance>u.speed*(d.left-0.3f)) continue; // (too late, it fights on)
		away=distance>1.0f?away/distance:Vector3f(1.0f,0.0f,0.0f);
		foreach(turn;[0.0f,0.5f,-0.5f,1.0f,-1.0f]){
			auto direction=Vector3f(cos(turn)*away.x-sin(turn)*away.y,sin(turn)*away.x+cos(turn)*away.y,0.0f);
			auto position=d.pos+(d.radius+6.0f)*direction;
			if(!u.flying&&(!state.isOnGround(position)||!state.pathFinder.unblocked(position,state))) continue;
			v.sendTo(state,u,CommandType.move,position,8.0f);
			u.dodging=true;
			break;
		}
	}
}
// the wizard leaves a dangerous place: on foot, with a teleport if there is not enough time, or at least with a shield
bool dodge(B)(ref WarlordAI ai,ref WarlordView!B v,ObjectState!B state){
	int index=-1;
	foreach(i,ref d;v.dangers.data) if(distance2D(d.pos,v.self.pos)<d.radius&&(index==-1||d.left<v.dangers[index].left)) index=cast(int)i;
	if(index==-1) return false;
	v.inDanger=true;
	auto danger=&v.dangers[index];
	float best=-noDistance, way=noDistance;
	Vector3f result;
	foreach(i;0..16){
		auto angle=2.0f*pi!float*i/16.0f;
		auto position=danger.pos+(danger.radius+5.0f)*Vector3f(cos(angle),sin(angle),0.0f);
		if(!state.isOnGround(position)||!state.pathFinder.unblocked(position,state)) continue;
		bool other=false;
		foreach(ref d;v.dangers.data) if(&d !is danger&&distance2D(d.pos,position)<d.radius) other=true;
		if(other) continue;
		auto distance=distance2D(position,v.self.pos);
		auto score=-distance-0.02f*v.enemyStrengthNear(position,30.0f)-0.05f*distance2D(position,v.center);
		if(score>best){ best=score; way=distance; result=position; }
	}
	auto time=(way-5.0f)/max(1.0f,v.self.speed)+0.3f;
	if(time>danger.left&&v.canAct&&!v.desecrating){ // too late on foot
		foreach(entry;v.wizard.getSpells()){
			auto spell=entry.spell;
			if(spell.tag!=SpellTag.teleport||entry.level>v.level||entry.cooldown>0.0f||spell.manaCost>v.self.mana||spell.castingTime(v.level)+0.6f>danger.left) continue;
			if(danger.damage<dodgeDamage*v.self.health&&v.localEnemy<0.5f*v.localOwn) continue; // (not worth it)
			float closest=noDistance;
			int site=0;
			foreach(ref s;v.sites.data){
				if(!s.own||s.threat>raidThreat||distance2D(s.pos,danger.pos)<danger.radius+30.0f) continue;
				auto distance=distance2D(s.pos,v.self.pos);
				if(distance<closest){ closest=distance; site=s.component; }
			}
			if(!site) continue;
			if(v.commands) *v.commands~=Command!B(v.side,v.self.id,spell,asTarget(centerTarget(site,state)));
			else startCasting(v.self.id,spell,centerTarget(site,state),state);
			v.teleports=true;
			return true;
		}
		v.wantsShieldNow=true;
	}
	if(best==-noDistance) return false;
	v.sendTo(state,v.self,CommandType.move,result,8.0f);
	return true;
}

// part of the own health that is lost with the next hits of all creatures close to a position
float meleeDanger(B)(ref WarlordView!B v,Vector3f position,float range){
	float result=0.0f;
	foreach(ref e;v.enemies.data){
		if(e.wizard||e.ghost||e.hoar||e.doctor||!e.visible||e.range>0.0f||distance2D(e.pos,position)>=(e.guardian?max(range,guardReach):range)) continue;
		result+=e.hit;
	}
	return result*v.self.meleeResistance*(v.self.shielded?0.5f:1.0f)/max(1.0f,v.self.health);
}
bool evadeMelee(B)(ref WarlordView!B v,ObjectState!B state){
	if(!evade||v.meleeDanger(v.self.pos,evadeRange)<evadeHits) return false;
	float best=-float.infinity;
	Vector3f result;
	foreach(i;0..16){
		auto angle=2.0f*pi!float*i/16.0f;
		auto direction=Vector3f(cos(angle),sin(angle),0.0f);
		auto position=v.self.pos+(evadeRange+8.0f)*direction;
		if(!state.isOnGround(position)||!state.pathFinder.unblocked(position,state)) continue;
		float danger=0.0f;
		foreach(ref e;v.enemies.data){
			if(e.ghost||e.hoar||e.doctor||!e.visible) continue;
			auto close=max(0.0f,1.0f-distance2D(e.pos,position)/60.0f);
			danger+=(e.range==0.0f&&!e.wizard?2.0f*e.hit*v.self.meleeResistance:0.0f)*close+0.5f*e.strength*close;
			auto way=dot((e.pos-v.self.pos).xy,direction.xy); // (not through them)
			if(way>0.0f&&!e.wizard&&e.range==0.0f&&distance2D(e.pos,v.self.pos+min(way,evadeRange+8.0f)*direction)<6.0f) danger+=1000.0f;
		}
		auto score=-danger-3.0f*distance2D(position,v.center);
		if(score>best){ best=score; result=position; }
	}
	if(best==-float.infinity) return false;
	v.walkTo(state,result,6.0f);
	return true;
}

void guideGhost(B)(ref WarlordAI ai,ref WarlordView!B v,ObjectState!B state){ // a ghost is revived at an own altar, shrine or manalith
	float best=noDistance;
	Vector3f position=v.home;
	foreach(ref s;v.sites.data){
		if(!s.own||!(s.altar||s.shrine||s.manalith)) continue;
		auto distance=distance2D(s.pos,v.self.pos)+0.3f*v.enemyStrengthNear(s.pos,60.0f);
		if(distance<best){ best=distance; position=s.pos; }
	}
	v.walkTo(state,position,8.0f);
}

// mana per second at a position, if the manahoars come along
float manaRate(B)(ref WarlordView!B v,Vector3f position){
	float rate=0.0f;
	foreach(ref s;v.sites.data){
		auto distance=distance2D(s.pos,position);
		if((s.own||s.freeFount)&&distance<48.0f) rate+=s.altar?16.7f:s.shrine?8.3f:33.3f;
		if(s.own&&s.manalith) rate+=v.numHoars*max(0.0f,min(0.4f*distance,20.0f/950.0f*(1000.0f-distance)));
	}
	return rate;
}
// the best place to regenerate mana near a position
bool manaSpot(B)(ref WarlordView!B v,ObjectState!B state,Vector3f center,float range,ref Vector3f result){
	float best=-noDistance;
	foreach(ref s;v.sites.data){
		if(!(s.own&&(s.manalith||s.altar)||s.freeFount)||distance2D(s.pos,center)>range) continue;
		if(v.enemyStrengthNear(s.pos,60.0f)>0.5f*v.localOwn) continue;
		foreach(i;0..12){
			auto angle=2.0f*pi!float*i/12.0f;
			auto position=s.pos+46.0f*Vector3f(cos(angle),sin(angle),0.0f);
			if(!state.isOnGround(position)||!state.pathFinder.unblocked(position,state)) continue;
			auto score=v.manaRate(position)-0.05f*distance2D(position,v.self.pos);
			if(score>best){ best=score; result=position; }
		}
	}
	return best>-noDistance;
}

// enemies who can hurt him are close
// enemies are so close that the next hits, shots and spells are for him: good players have a shield then, nearly half of the time
bool closeFight(B)(ref WarlordView!B v){
	float strength=0.0f;
	bool wizard=false;
	foreach(ref e;v.enemies.data){
		if(e.ghost||!e.visible||e.hoar||e.doctor||e.wild) continue;
		if(e.wizard){ if(distance2D(e.pos,v.self.pos)<shieldRange) wizard=true; continue; }
		if(distance2D(e.pos,v.self.pos)<45.0f+0.5f*e.range) strength+=e.strength;
	}
	return strength>250.0f||wizard&&strength>0.0f;
}
bool expectsFight(B)(ref WarlordView!B v){
	foreach(ref e;v.enemies.data){
		if(e.ghost||!e.visible||e.hoar||e.doctor||e.wild||e.guardian) continue;
		if(distance2D(e.pos,v.self.pos)<(e.wizard?shieldRange:max(60.0f,e.range+20.0f))) return true;
	}
	return false;
}

// share of the health of the wizard that a walk to a position is expected to cost
float exposure(B)(ref WarlordView!B v,Vector3f position){
	auto speed=max(8.0f,v.self.speed);
	auto distance=distance2D(v.self.pos,position);
	auto direction=position-v.self.pos;
	float damage=0.0f;
	foreach(ref e;v.enemies.data){
		if(e.ghost||!e.visible||e.hoar||e.doctor||e.wild) continue;
		// how close he comes to the enemy
		auto t=distance>1.0f?max(0.0f,min(1.0f,((e.pos.x-v.self.pos.x)*direction.x+(e.pos.y-v.self.pos.y)*direction.y)/(distance*distance))):0.0f;
		auto closest=distance2D(v.self.pos+t*direction,e.pos);
		auto reach=e.wizard?80.0f:e.guardian?20.0f:max(e.range,25.0f+(e.flying?15.0f:0.0f));
		if(closest>reach) continue;
		auto time=min(distance/speed,2.0f*(reach-closest+5.0f)/speed)+1.5f;
		damage+=time*(e.wizard?70.0f:e.range>0.0f?e.ranged*v.self.rangedResistance:0.7f*e.melee*v.self.meleeResistance);
	}
	// (not all of them attack him if there are others)
	damage*=v.localEnemy/(v.localEnemy+v.localOwn+1.0f);
	return damage*(v.self.shielded?0.5f:1.0f)/max(1.0f,v.self.maxHealth);
}

// creatures without their wizard are easy to kill, and then their souls can be taken
void choosePrey(B)(ref WarlordView!B v){
	if(v.directed) return;
	if(v.desecrating||v.homeDesecrated||v.goHome||v.self.health<0.6f*v.self.maxHealth||v.self.mana<0.35f*v.self.maxMana) return;
	float best=0.0f;
	foreach(ref e;v.enemies.data){
		if(e.wizard||e.ghost||e.hoar||e.doctor||e.wild||!e.visible||!e.souls) continue;
		auto distance=distance2D(e.pos,v.self.pos);
		if(distance>preyRange||distance>70.0f&&e.speed>1.15f*v.self.speed&&!e.guardian) continue;
		bool alone=true;
		float strength=0.0f, help=0.0f;
		foreach(ref w;v.enemies.data){
			if(w.ghost||w.hoar||w.doctor||w.wild) continue;
			auto d=distance2D(w.pos,e.pos);
			if(w.wizard&&d<130.0f) alone=false;
			if(d<70.0f) strength+=w.strength;
		}
		foreach(ref u;v.own.data) if(u.available&&distance2D(u.pos,e.pos)<60.0f) help+=u.strength;
		if(!alone||strength>preyStrength*v.self.strength+help) continue;
		auto value=e.souls/(50.0f+distance);
		if(value>best){ best=value; v.prey=e.pos; }
	}
}

// own souls are worth some health: whoever leaves them loses the game
void planRecovery(B)(ref WarlordView!B v,ObjectState!B state){
	if(v.desecrating) return;
	auto health=v.self.health/max(1.0f,v.self.maxHealth);
	float best=0.0f;
	foreach(ref s;v.soulList.data){
		if(!s.blue) continue;
		auto distance=distance2D(s.pos,v.self.pos);
		if(distance>recoverRange||v.directed&&distance>40.0f) continue;
		if(v.battle&&v.numFighters>=3&&distance>40.0f&&distance2D(s.pos,v.center)>stayRange) continue; // (the army needs him)
		float number=0.0f;
		foreach(ref t;v.soulList.data) if(t.blue&&distance2D(s.pos,t.pos)<40.0f) number+=t.number;
		if(!s.own&&distance>60.0f&&v.localEnemy>v.localOwn) continue;
		if(evade&&v.meleeDanger(s.pos,evadeRange)>=2.0f*evadeHits) continue;
		auto cost=v.exposure(s.pos);
		if(health-cost<(number>=3.0f?0.8f:1.0f)*recoverHealth) continue;
		auto value=number*(1.0f-min(0.8f,cost))/(25.0f+distance);
		if(!isNaN(v.recover.x)&&value<=best) continue;
		best=value;
		v.recover=s.pos;
		v.wantsShield=cost>0.15f;
	}
}

// a building of his is under attack and he is not there yet: no detours for souls
bool hurries(B)(ref WarlordAI ai,ref WarlordView!B v){
	if(isNaN(ai.objectivePosition.x)||distance2D(ai.objectivePosition,v.self.pos)<45.0f) return false;
	if(ai.objective!=WarlordObjective.defend&&!(v.directed&&ai.objective==WarlordObjective.hold)) return false;
	foreach(ref s;v.sites.data) if((s.own||s.ally)&&s.threat>raidThreat&&distance2D(s.pos,ai.objectivePosition)<40.0f) return true;
	return false;
}
// too many enemies for the wizard alone
bool outnumbered(B)(ref WarlordView!B v){ return v.localEnemy>loneRatio*v.self.strength; }

// the own building where the wizard is safest and gets his mana back
Vector3f refuge(B)(ref WarlordView!B v){
	auto result=v.home;
	float best=distance2D(v.home,v.self.pos)+0.1f*v.enemyStrengthNear(v.home,40.0f);
	foreach(ref s;v.sites.data){
		if(!s.own||!s.manalith||s.health<=0.0f) continue;
		auto value=distance2D(s.pos,v.self.pos)+0.1f*v.enemyStrengthNear(s.pos,40.0f)-60.0f*min(2,s.guardians)-40.0f;
		if(value<best){ best=value; result=s.pos; }
	}
	return result;
}
bool threatened(B)(ref WarlordView!B v,float range){
	foreach(ref e;v.enemies.data)
		if(!e.ghost&&e.visible&&!e.hoar&&!e.doctor&&distance2D(e.pos,v.self.pos)<range) return true;
	return false;
}

void moveWizard(B)(ref WarlordAI ai,ref WarlordView!B v,ObjectState!B state){
	bool near=v.combat;
	if(v.self.burning&&v.self.health>0.4f*v.self.maxHealth){ // his shield is a weapon: into the creatures that fight in melee
		float most=0.0f;
		Vector3f goal;
		foreach(ref e;v.enemies.data){
			if(e.wizard||e.ghost||e.hoar||e.doctor||!e.visible||e.range>0.0f||distance2D(e.pos,v.self.pos)>45.0f) continue;
			float value=0.0f;
			foreach(ref w;v.enemies.data) if(!w.wizard&&!w.ghost&&!w.hoar&&w.visible&&distance2D(w.pos,e.pos)<12.0f) value+=w.souls;
			value/=20.0f+distance2D(e.pos,v.self.pos);
			if(value>most){ most=value; goal=e.pos; }
		}
		if(most>0.0f){ v.walkTo(state,goal,2.0f); return; }
	}
	if(v.evadeMelee(state)) return;
	auto hurry=ai.hurries(v);
	if(!isNaN(v.recover.x)&&!(v.goHome&&!near)&&!(hurry&&distance2D(v.recover,v.self.pos)>hurryDetour)){ v.walkTo(state,v.recover,1.0f); return; }
	// 1. run when hurt (to a guarded manalith if possible: there is mana to come back with)
	if(near&&(v.self.health<runHealth*v.self.maxHealth||ai.mode==WarlordMode.retreat||v.numFighters==0&&v.outnumbered)&&v.threatened(100.0f)){
		v.walkTo(state,v.refuge,16.0f);
		return;
	}
	if(v.goHome){ v.walkTo(state,v.home,20.0f); return; }
	if(!isNaN(v.prey.x)&&(v.numManaliths>=2||ai.objective!=WarlordObjective.fount||distance2D(v.prey,v.self.pos)<70.0f)&&!v.escaping&&!ai.teleportSite&&!v.battle){
		v.walkTo(state,distance2D(v.prey,v.self.pos)>preyDistance+8.0f?v.prey:v.self.pos,preyDistance);
		return;
	}
	if(v.escaping){ foreach(ref u;v.own.data) if(u.id==v.escaping) v.walkTo(state,u.pos,10.0f); return; }
	if(ai.teleportSite&&!near){ v.walkTo(state,v.self.pos,10.0f); return; }
	if(v.self.mana<(v.numManaliths?lowMana:800.0f)&&!v.desecrating&&v.manaRate(v.self.pos)<10.0f){ // recover the mana for a manalith and spells
		Vector3f spot;
		if(v.manaSpot(state,v.self.pos,500.0f,spot)){ v.walkTo(state,spot,6.0f); return; }
	}
	if(v.canStop) foreach(ref e;v.enemies.data){ // close enough to interrupt a dangerous spell
		if(e.risk<2.0f||e.shielded||!e.visible) continue;
		auto distance=distance2D(e.pos,v.self.pos);
		if(distance<94.0f||distance>94.0f+v.self.speed*(e.castLeft-0.7f)) continue;
		v.walkTo(state,e.pos,85.0f);
		return;
	}
	// 2. collect souls
	foreach(ref u;v.own.data){ // (one will fall to the ground soon)
		if(u.doom<=0.0f||u.stolen||u.souls<2||v.escaping==u.id||distance2D(u.pos,v.self.pos)>90.0f) continue;
		if(v.enemyStrengthNear(u.pos,30.0f)>0.5f*v.localOwn) continue;
		v.walkTo(state,u.pos,8.0f);
		return;
	}
	{
		float best=0.0f;
		Vector3f position;
		bool alone=true; // nobody can take the souls from him
		foreach(ref e;v.enemies.data) if(!e.ghost&&!e.hoar&&!e.doctor&&!e.guardian&&distance2D(e.pos,v.self.pos)<130.0f) alone=false;
		auto range=hurry?hurryDetour:v.directed?(alone&&ai.objective!=WarlordObjective.fount?80.0f:25.0f):near?45.0f:ai.mode==WarlordMode.build?60.0f:v.self.mana>=1000.0f?richRange:soulRange;
		foreach(ref s;v.soulList.data){
			if(!s.blue) continue;
			auto distance=distance2D(s.pos,v.self.pos);
			if(distance>range) continue;
			if(evade&&v.meleeDanger(s.pos,evadeRange)>=evadeHits) continue;
			if(distance>25.0f||near){
				auto danger=v.enemyStrengthNear(s.pos,30.0f);
				if(danger>(near?0.35f:0.6f)*v.localOwn) continue;
			}
			auto value=s.number/(30.0f+distance);
			if(value>best){ best=value; position=s.pos; }
		}
		if(best>0.0f){ v.walkTo(state,position,1.0f); return; }
	}
	if(ai.mode==WarlordMode.build&&!v.battle&&v.pressure<=0.5f*v.localOwn){
		Vector3f position;
		if(!isNaN(ai.objectivePosition.x)){
			position=ai.objectivePosition;
			if(ai.objective==WarlordObjective.fount){
				auto direction=v.self.pos-position;
				direction.z=0.0f;
				auto beside=position+(direction.length>1.0f?12.0f*direction.normalized:Vector3f(12.0f,0.0f,0.0f));
				if(state.pathFinder.unblocked(beside,state)) position=beside;
			}
		}else{
			position=v.home;
			if(!v.manaSpot(state,v.self.pos,250.0f,position)) v.manaSpot(state,v.home,400.0f,position);
		}
		v.walkTo(state,position,ai.objective==WarlordObjective.souls?1.0f:3.0f);
		return;
	}
	if(near&&!v.desecrating&&(v.goals&&ai.objective==WarlordObjective.convert||v.localOwn>1.2f*v.localEnemy)){ // souls of the enemy next to the fight
		auto index=ai.bestConversion(v);
		if(index!=-1&&distance2D(v.soulList[index].pos,v.self.pos)<80.0f&&v.meleeDanger(v.soulList[index].pos,evadeRange)<evadeHits){
			v.walkTo(state,v.soulList[index].pos,distance2D(v.soulList[index].pos,v.self.pos)>14.0f?4.0f:16.0f);
			return;
		}
	}
	if(hurry){ v.walkTo(state,ai.objectivePosition,16.0f); return; }
	if(near){
		// 3. behind the own army
		Vector3f enemy=Vector3f(0.0f,0.0f,0.0f);
		float weight=0.0f;
		foreach(ref e;v.enemies.data){
			if(e.ghost||!e.visible||e.hoar||e.doctor) continue;
			auto distance=distance2D(e.pos,v.center);
			if(distance>200.0f) continue;
			enemy+=e.strength*e.pos;
			weight+=e.strength;
		}
		if(weight>0.0f){
			enemy=enemy/weight;
			auto away=v.center-enemy;
			away.z=0.0f;
			if(away.length<1.0f) away=v.home-enemy;
			away.z=0.0f;
			away=away.normalized;
			auto side=Vector3f(-away.y,away.x,0.0f);
			float best=-noDistance;
			auto position=v.center;
			foreach(back;0..3) foreach(j;-2..3){
				auto candidate=v.center+(wizardDistance*(0.4f+back))*away+(18.0f*j)*side;
				if(!state.isOnGround(candidate)||!state.pathFinder.unblocked(candidate,state)) continue;
				if(evade&&v.meleeDanger(candidate,evadeRange+4.0f)>=evadeHits) continue;
				float danger=0.0f;
				foreach(ref e;v.enemies.data){
					if(e.ghost||!e.visible||e.hoar||e.doctor) continue;
					danger+=e.strength*max(0.0f,1.0f-distance2D(e.pos,candidate)/70.0f);
				}
				float reach=0.0f;
				foreach(ref e;v.enemies.data) if(!e.ghost&&e.visible) reach=max(reach,min(1.0f,(90.0f-distance2D(e.pos,candidate))/45.0f)*min(1.0f,e.strength/200.0f));
				auto full=min(1.0f,v.self.mana/v.self.maxMana);
				auto score=manaPull*(1.0f-full)*v.manaRate(candidate)+(v.hunting?2.0f:1.0f)*spellPull*full*reach-(v.hunting?0.1f:0.3f)*danger-0.5f*distance2D(candidate,v.self.pos)-0.5f*distance2D(candidate,v.center);
				if(score>best){ best=score; position=candidate; }
			}
			v.walkTo(state,position,12.0f);
			return;
		}
	}
	// 4. errands: manaliths, conversions
	Vector3f errand;
	if(ai.findErrand(v,state,errand)){ v.walkTo(state,errand,2.0f); return; }
	final switch(ai.mode) with(WarlordMode){
		case build:
			auto position=v.home;
			v.manaSpot(state,v.home,400.0f,position);
			v.walkTo(state,position,6.0f);
			break;
		case retreat: v.walkTo(state,v.home,15.0f); break;
		case attack:
			if(v.numFighters==0&&!isNaN(ai.objectivePosition.x)){ v.walkTo(state,ai.objectivePosition,20.0f); break; }
			if(v.numFighters==0||isNaN(ai.marchPoint.x)) break;
			Vector3f spot;
			if(ai.needsMana(v)&&v.manaSpot(state,v.self.pos,siegeRange,spot)){ v.walkTo(state,spot,6.0f); break; }
			auto position=v.center-0.6f*wizardDistance*(isNaN(ai.marchFacing.x)?Vector3f(0.0f,0.0f,0.0f):ai.marchFacing);
			if(distance2D(v.center,ai.marchPoint)<20.0f) position=ai.marchPoint;
			if(!state.pathFinder.unblocked(position,state)) position=v.center;
			v.walkTo(state,position,8.0f);
			break;
	}
}

float distanceToTarget(B)(ref WarlordAI ai,ref WarlordView!B v,Vector3f position){
	foreach(ref s;v.sites.data) if(s.id==ai.targetAltar) return distance2D(s.pos,position);
	return noDistance;
}
// close to the enemy altar without much resistance: save mana for the desecration
bool besieging(B)(ref WarlordAI ai,ref WarlordView!B v){
	return ai.objective==WarlordObjective.siege&&!v.desecrating&&v.localOwn>1.5f*v.localEnemy&&ai.distanceToTarget(v,v.self.pos)<siegeRange;
}
// the wizard has to recover mana before the attack goes on
bool needsMana(B)(ref WarlordAI ai,ref WarlordView!B v){
	if(v.combat||v.localOwn<1.3f*v.localEnemy) return false;
	return ai.besieging(v)&&v.self.mana<1020.0f;
}

int bestFount(B)(ref WarlordView!B v){ // index of a manafount near the way of the army, or -1
	float best=errandRange;
	int result=-1;
	foreach(i,ref s;v.sites.data){
		if(!s.freeFount||v.enemyStrengthNear(s.pos,60.0f)>0.5f*v.localOwn) continue;
		auto distance=distance2D(s.pos,v.self.pos);
		if(distance<best){ best=distance; result=cast(int)i; }
	}
	return result;
}

int bestConversion(B)(ref WarlordAI ai,ref WarlordView!B v){
	float best=0.0f;
	int result=-1;
	if(!v.wizard.closestShrine||v.self.mana<convertMana+ai.manaReserve(v)) return result;
	auto range=v.self.mana>=1400.0f?richRange:convertRange;
	foreach(i,ref s;v.soulList.data){
		if(!s.convertible) continue;
		auto distance=distance2D(s.pos,v.self.pos);
		if(distance>range) continue;
		if(distance>100.0f&&v.enemyStrengthNear(s.pos,120.0f)>v.localOwn) continue;
		if(v.enemyStrengthNear(s.pos,60.0f)>0.8f*v.localOwn) continue;
		auto value=s.number/(60.0f+distance);
		if(value>best){ best=value; result=cast(int)i; }
	}
	return result;
}

bool findErrand(B)(ref WarlordAI ai,ref WarlordView!B v,ObjectState!B state,ref Vector3f position){
	if(ai.mode!=WarlordMode.attack||state.frame<ai.errandBlockedFrame||v.directed) return false;
	if(!ai.chooseErrand(v,state,position)){
		ai.errand=Vector3f.init;
		return false;
	}
	if(isNaN(ai.errand.x)||distance2D(ai.errand,position)>30.0f){
		ai.errand=position;
		ai.errandFrame=state.frame;
	}
	if(state.frame-ai.errandFrame>60*updateFPS){
		ai.errand=Vector3f.init;
		ai.errandBlockedFrame=state.frame+30*updateFPS;
		return false;
	}
	return true;
}
bool chooseErrand(B)(ref WarlordAI ai,ref WarlordView!B v,ObjectState!B state,ref Vector3f position){
	auto mana=v.self.mana;
	{
		auto conversion=ai.bestConversion(v);
		if(conversion!=-1){ position=v.soulList[conversion].pos; return true; }
	}
	if(v.numManaliths==0||mana>=(ai.besieging(v)?1800.0f:600.0f)){
		auto fount=v.bestFount;
		if(fount!=-1){
			auto s=&v.sites[fount];
			auto direction=v.self.pos-s.pos;
			direction.z=0.0f;
			position=s.pos+(direction.length>1.0f?12.0f*direction.normalized:Vector3f(12.0f,0.0f,0.0f));
			if(!state.pathFinder.unblocked(position,state)) position=s.pos;
			return true;
		}
	}
	return false;
}

// ---- spells ----

struct SpellUse{
	float damage=0.0f;
	float radius=0.0f; // area
	int targets=1;     // chains
	bool hurtsOwn=false;
	bool creaturesOnly=false;
}
SpellUse spellUse(char[4] tag){
	switch(tag) with(SpellTag){
		// single target
		case wrath: return SpellUse(550.0f,5.0f);
		case fireball: return SpellUse(625.0f,8.0f);
		case rock: return SpellUse(650.0f);
		case lightning: return SpellUse(750.0f);
		case insectSwarm: return SpellUse(600.0f,5.0f);
		case ringsOfFire: return SpellUse(800.0f);
		case bovineIntervention,intestinalVaporization: return SpellUse(3000.0f,0.0f,1,false,true);
		// several targets
		case dragonfire: return SpellUse(700.0f,45.0f,4);
		case chainLightning: return SpellUse(600.0f,45.0f,5);
		// area
		case explosion: return SpellUse(600.0f,20.0f,100,true);
		case erupt: return SpellUse(450.0f,50.0f,100,true);
		case frozenGround: return SpellUse(650.0f,15.0f,100,true);
		case demonicRift: return SpellUse(400.0f,50.0f,8);
		case rainOfFire,plague: return SpellUse(450.0f,45.0f,100,true);
		case bombardment: return SpellUse(350.0f,45.0f,100,true);
		case cloudkill: return SpellUse(600.0f,45.0f,100,true);
		case rainOfFrogs: return SpellUse(250.0f,45.0f,100,true);
		default: return SpellUse.init;
	}
}

struct SpellChoice(B){
	float score=0.0f;
	SacSpell!B spell;
	OrderTarget target;
	void offer(float score,SacSpell!B spell,OrderTarget target){
		if(score>this.score){
			this.score=score;
			this.spell=spell;
			this.target=target;
		}
	}
}

// mana that has to be left after casting a spell
float manaReserve(B)(ref WarlordAI ai,ref WarlordView!B v){
	if(v.goHome) return 800.0f;
	if(v.directed&&v.goals.objective==WarlordObjective.fount&&!v.battle&&v.pressure<=0.5f*v.localOwn) return 810.0f; // (nobody builds in a battle)
	if(v.canStop){ // keep the mana to interrupt a spell that takes a large creature
		bool dangerous=false, large=false;
		foreach(ref e;v.enemies.data) if(e.dangerous&&!e.ghost&&!e.shielded&&distance2D(e.pos,v.self.pos)<130.0f) dangerous=true;
		foreach(ref u;v.own.data) if(u.souls>=4) large=true;
		if(dangerous&&large) return v.stopCost;
	}
	if(v.numManaliths==0&&ai.objective==WarlordObjective.fount&&(!v.battle||v.pressure<=0.5f*v.localOwn)) return 810.0f; // the first manalith
	if(v.numManaliths==1&&ai.objective==WarlordObjective.fount&&!v.battle&&v.pressure<=secondPressure*v.localOwn&&distance2D(ai.objectivePosition,v.self.pos)<secondRange) return 810.0f; // and the second one
	if(ai.besieging(v)&&v.pressure<=0.3f*v.localOwn) return 1000.0f; // the desecration
	return 0.0f;
}

void castSpells(B)(ref WarlordAI ai,ref WarlordView!B v,ObjectState!B state){
	auto mana=v.self.mana;
	SpellChoice!B choice;
	if(ai.spellTarget&&state.frame-ai.spellFrame>4*updateFPS) ai.spellTarget=0;
	auto manaWeight=mana>1600.0f?fullManaWeight:mana>1200.0f?highManaWeight:mana>700.0f?middleManaWeight:1.0f; // (more than the maximum is lost)
	float cost(SacSpell!B spell){ return manaWeight*spell.manaCost+castTimeCost*(spell.castingTime(v.level)+2.5f); }
	int hoarTarget=min(maxManahoars,max(2,cast(int)(manahoarShare*v.totalSouls)));
	hoarTarget=min(hoarTarget,wantedManahoars+max(0,v.numManaliths-2));
	auto pressed=v.pressure>0.3f*v.localOwn;
	auto reserve=ai.manaReserve(v);
	float firstFount=noDistance;
	if(v.numManaliths==0&&!v.battle&&ai.objective==WarlordObjective.fount) foreach(ref s;v.sites.data) if(s.freeFount) firstFount=min(firstFount,distance2D(s.pos,v.self.pos));
	auto creature=v.bestCreature((pressed?min(mana+(v.pressure>v.localOwn?waitManaAlone:waitMana),v.self.maxMana):v.self.maxMana)-reserve,!pressed&&v.mainSouls>=minMainSouls&&ai.canRaid(v)&&v.raiderSouls<raiderShare*(v.armySouls+v.souls),state);
	float saved=0.0f;
	if(v.souls>=saveSouls&&v.numManaliths){
		if(creature!="\0\0\0\0"){
			auto next=SacSpell!B.get(creature);
			if(next.soulCost<=v.souls) saved=next.manaCost;
		}else foreach(entry;v.wizard.getSpells()){ // the cheapest one
			if(entry.level>v.level||entry.spell.type!=SpellType.creature||entry.spell.tag==SpellTag.manahoar||entry.spell.soulCost>v.souls) continue;
			if(saved==0.0f||entry.spell.manaCost<saved) saved=entry.spell.manaCost;
		}
	}
	foreach(entry;v.wizard.getSpells()){
		auto spell=entry.spell;
		if(entry.level>v.level||entry.cooldown>0.0f) continue;
		if(spell.manaCost>mana) continue;
		if(v.goals&&v.goals.blockedSpell==spell.tag&&state.frame<v.goals.blockedFrame) continue;
		if(spell.stationary&&(v.inDanger&&spell.castingTime(v.level)>0.4f||evade&&spell.type!=SpellType.creature&&spell.castingTime(v.level)>0.4f&&!v.desecrating&&v.meleeDanger(v.self.pos,evadeRange)>=evadeHits)) continue;
		bool urgent=(v.wantsShieldNow||v.closeFight&&!v.self.shielded)&&!!spell.tag.among(SpellTag.etherealForm,SpellTag.fireform,SpellTag.skinOfStone,SpellTag.airShield,SpellTag.protectiveSwarm)||spell.tag==SpellTag.heal&&v.self.health<0.4f*v.self.maxHealth||spell.tag==SpellTag.teleport&&v.goHome||spell.tag==SpellTag.speedup&&!v.self.sped&&ai.hurries(v)||!!spell.tag.among(SpellTag.manalith,SpellTag.desecrate,SpellTag.manahoar,SpellTag.soulMole)||v.canStop&&!!spell.tag.among(SpellTag.freeze,SpellTag.erupt,SpellTag.explosion)||v.combat&&spell.tag==SpellTag.soulWind;
		if(mana-spell.manaCost<reserve&&!urgent) continue;
		// souls are only worth something as creatures: first the mana for the next one
		bool poke=false; // (but a cheap spell that finishes a creature, or hits a wizard without shield, is worth it)
		if(saved>0.0f&&spell.type==SpellType.spell&&!urgent&&mana-spell.manaCost<saved){
			poke=entry.level<=1&&mana-spell.manaCost>=pokeMana&&spellUse(spell.tag).damage>0.0f;
			if(!poke) continue;
		}
		final switch(spell.type){
			case SpellType.creature:
				if(spell.soulCost>v.souls||v.numFighters+v.numHoars>=60) break;
				if(spell.tag==SpellTag.manahoar){
					if(pressed&&!(v.numHoars<2&&mana<700.0f&&v.souls>=3)||v.numHoars>=hoarTarget) break; // (without mana, the souls are worth nothing)
					if(firstFount<200.0f&&firstFount>20.0f) break; // the manalith first
					choice.offer(v.numHoars<2?50.0f:20.0f,spell,OrderTarget.init);
					break;
				}
				if(!pressed&&firstFount<200.0f&&firstFount>20.0f) break;
				if(spell.tag!=creature) break;
				choice.offer((v.souls>=saveSouls?summonBoost:1.0f)*v.summonValue(spell)*sqrt(float(max(1,spell.soulCost)))/cost(spell),spell,OrderTarget.init);
				break;
			case SpellType.spell:
				if(poke) ai.ratePoke(v,state,spell,cost(spell),choice);
				else ai.rateSpell(v,state,spell,cost(spell),choice);
				break;
			case SpellType.structure:
				if(v.combat&&(spell.tag==SpellTag.convert&&!fightConvert||spell.tag==SpellTag.manalith&&(v.battle&&v.numManaliths||v.pressure>0.7f*v.localOwn))) break;
				switch(spell.tag) with(SpellTag){
					case shrine:
						if(v.numManaliths<2||v.battle) break;
						foreach(ref s;v.sites.data){
							if(!s.freeFount||distance2D(s.pos,v.self.pos)>19.0f||v.shrineSouls(s)<minShrineSouls) continue;
							choice.offer(110.0f,spell,centerTarget(s.component,state));
						}
						break;
					case manalith:
						foreach(ref s;v.sites.data){
							if(!s.freeFount||distance2D(s.pos,v.self.pos)>19.0f) continue;
							choice.offer(100.0f,spell,centerTarget(s.component,state));
						}
						break;
					case convert:
						if(!v.wizard.closestShrine||v.pressure>0.3f*v.localOwn) break;
						foreach(ref s;v.soulList.data){
							if(!s.convertible||!s.emerged||distance2D(s.pos,v.self.pos)>19.0f) continue;
							choice.offer(60.0f+s.number,spell,OrderTarget(TargetType.soul,s.id,s.pos));
						}
						break;
					case teleport:
						if(v.goHome&&v.pressure<1.5f*v.localOwn) choice.offer(1000.0f,spell,centerTarget(v.homeAltar,state));
						else if(ai.readyForTeleport(v,state)&&state.isValidTarget(ai.teleportSite)) choice.offer(500.0f,spell,centerTarget(ai.teleportSite,state));
						break;
					case guardian:
						if(v.goals&&v.goals.guard) foreach(ref s;v.sites.data){
							if(s.id!=v.goals.guard||!s.own||distance2D(s.pos,v.self.pos)>45.0f) continue;
							float best=0.0f;
							int index=-1;
							foreach(i,ref u;v.own.data){
								if(!u.inArmy||(u.pos-v.self.pos).length>38.0f||!v.canGuard(u,s.pos,state)) continue;
								auto value=v.guardValue(u);
								if(value>best){ best=value; index=cast(int)i; }
							}
							if(index!=-1) choice.offer(200.0f,spell,unitTarget(v.own[index]));
						}
						foreach(ref s;v.sites.data){ // a building in danger: any guardian gives time, even a manahoar
							if(!s.own||!s.manalith||s.guardians>=(v.isForward(s.pos)?3:v.wantedGuards(s,state))&&!v.guardFalls(s)||s.threat<raidThreat||s.health<=0.0f||distance2D(s.pos,v.self.pos)>45.0f) continue;
							float best=0.0f;
							int index=-1;
							foreach(i,ref u;v.own.data){
								if(u.guardian||u.sacrificed||u.squad!=-1||(u.pos-v.self.pos).length>38.0f) continue;
								if(u.hoar&&(s.guardians||v.numManaliths>1||state.frame<120*updateFPS)) continue; // (only to keep the last one)
								if(!v.canGuard(u,s.pos,state)) continue;
								if(!u.hoar&&v.numManaliths>1&&v.guardLasts(u)*v.guardFits(u.range>0.0f,u.flying)<poorGuard) continue;
								auto value=u.hoar?1.0f:!v.canSpare(u)?0.0f:v.guardValue(u);
								if(value>best){ best=value; index=cast(int)i; }
							}
							if(index!=-1) choice.offer(40.0f,spell,unitTarget(v.own[index]));
						}
						if(mana<guardMana&&!(mana>=350.0f&&v.armySouls>=(v.closeEnemy?2:v.raided&&v.numManaliths<=2?3:5)&&v.numGuards==0)||v.battle||v.pressure>0.0f||v.numGuards>=(v.armySouls+v.guardSouls)/(guardedArmy/max(1.0f,v.guardQuality^^2))&&!((v.raided&&v.armySouls>=3||v.closeEnemy)&&v.numManaliths<=2&&v.numGuards==0)&&!(v.numManaliths==1&&v.numGuards<lastGuards&&v.armySouls>=4&&state.frame>lastGuardTime*updateFPS)) break;
						foreach(ref s;v.sites.data){
							if(!s.own||!s.manalith||s.guardians>=v.wantedGuards(s,state)||distance2D(s.pos,v.self.pos)>45.0f) continue;
							float best=0.0f;
							int index=-1;
							foreach(i,ref u;v.own.data){
								if(!u.inArmy||!v.canSpare(u)||v.guardLasts(u)<leastGuard||!v.canGuard(u,s.pos,state)||(u.pos-v.self.pos).length>38.0f) continue;
								auto value=v.guardValue(u);
								if(value>best){ best=value; index=cast(int)i; }
							}
							if(index!=-1) choice.offer(30.0f,spell,unitTarget(v.own[index]));
						}
						break;
					case desecrate:
						if(v.desecrating||!v.wizard.closestEnemyAltar||ai.aggression<=0.0f) break;
						if(ai.mode!=WarlordMode.attack||v.combat&&v.localOwn<1.3f*v.localEnemy) break;
						int best=-1;
						float value=-noDistance;
						foreach(i,ref u;v.own.data){
							if(u.hoar||u.guardian||u.sacrificed||distance2D(u.pos,v.self.pos)>19.0f) continue;
							auto candidate=(1+u.souls)*200.0f-0.5f*u.strength;
							if(candidate>value){ value=candidate; best=cast(int)i; }
						}
						if(best!=-1) choice.offer(80.0f,spell,unitTarget(v.own[best]));
						break;
					default: break;
				}
				break;
		}
	}
	if(choice.spell){
		if(v.commands) *v.commands~=Command!B(v.side,v.self.id,choice.spell,asTarget(choice.target));
		else startCasting(v.self.id,choice.spell,choice.target,state);
		if(v.goals){
			if(v.goals.triedSpell!=choice.spell.tag||state.frame-v.goals.triedFrame>updateFPS){ v.goals.triedSpell=choice.spell.tag; v.goals.tries=0; }
			v.goals.triedFrame=state.frame;
			if(++v.goals.tries>8){ v.goals.blockedSpell=choice.spell.tag; v.goals.blockedFrame=state.frame+4*updateFPS; v.goals.tries=0; }
		}
		auto use=spellUse(choice.spell.tag);
		if(use.damage>0.0f) foreach(ref e;v.enemies.data) if(e.id==choice.target.id){
			ai.spellHealth=ai.expectedHealth(e)-0.7f*use.damage*(use.hurtsOwn?e.splashResistance:e.spellResistance);
			ai.spellTarget=e.id;
			ai.spellFrame=state.frame;
		}
	}
}

// the own altar is being desecrated while the wizard is far away
bool goHome(B)(ref WarlordView!B v){
	return v.homeDesecrated&&!v.self.ghost&&v.homeAltar&&distance2D(v.self.pos,v.home)>150.0f;
}

// a wizard who casts loses the spell when he is stunned, this is the most annoying for him while he builds
float interruptValue(B)(ref WarlordView!B v,ref WarlordUnit e){
	if(!e.casting) return 0.0f;
	if(e.risk>0.0f) return 600.0f+600.0f*e.risk;
	if(v.homeDesecrated) return 1500.0f;
	foreach(ref s;v.sites.data) if(s.freeFount&&distance2D(s.pos,e.pos)<25.0f) return 1500.0f;
	return 600.0f;
}
// what is left after the last spell
float expectedHealth(ref WarlordAI ai,ref WarlordUnit u){ return u.id==ai.spellTarget?min(u.health,ai.spellHealth):u.health; }

float healValue(ref WarlordUnit u,float amount,bool combat){
	if(u.healBlocked||u.healing||u.sacrificed) return 0.0f;
	auto missing=u.maxHealth-u.health;
	if(missing<0.6f*min(amount,u.maxHealth)) return 0.0f;
	auto value=min(missing,amount)*(u.health<0.5f*u.maxHealth?1.3f:1.0f);
	return combat?value:0.7f*value;
}

// a cheap damage spell although the mana is saved for a creature: only to finish somebody, or at a wizard without shield
void ratePoke(B)(ref WarlordAI ai,ref WarlordView!B v,ObjectState!B state,SacSpell!B spell,float cost,ref SpellChoice!B choice){
	if(!v.combat&&!v.siteAttack) return;
	auto damage=spellUse(spell.tag).damage;
	foreach(ref e;v.enemies.data){
		if(e.ghost||!e.visible||e.guardian||e.hoar||e.shielded||(e.pos-v.self.pos).length>spell.range-3.0f) continue;
		auto health=ai.expectedHealth(e), certain=0.85f*damage*e.spellResistance;
		if(health<=0.0f) continue; // (the last spell is enough)
		float value=0.0f;
		if(certain>=health) value=e.wizard?3000.0f:health+400.0f*e.souls;
		else if(e.wizard&&state.frame-ai.spellFrame>pokePause*updateFPS) value=certain*(e.rooted||e.health<0.5f*e.maxHealth?2.0f:1.0f);
		if(value==0.0f||value/cost<=choice.score) continue;
		auto target=unitTarget(e);
		if(state.terrainLineOfSight(v.self.pos+Vector3f(0.0f,0.0f,2.0f),e.pos+Vector3f(0.0f,0.0f,2.0f))&&spell.isApplicable(summarize(target,v.side,state)))
			choice.offer(value/cost,spell,target);
	}
}

void rateSpell(B)(ref WarlordAI ai,ref WarlordView!B v,ObjectState!B state,SacSpell!B spell,float cost,ref SpellChoice!B choice){
	switch(spell.tag) with(SpellTag){
		case heal:
			auto self=healValue(v.self,1000.0f,v.combat)*(v.self.health<0.4f*v.self.maxHealth?4.0f:1.5f);
			if(self>0.0f) choice.offer(self/cost,spell,unitTarget(v.self));
			foreach(ref u;v.own.data){
				if(u.hoar||distance2D(u.pos,v.self.pos)>spell.range-5.0f) continue;
				if(ai.objective==WarlordObjective.release&&u.id==ai.objectiveId||v.mercy!=-1&&v.own[v.mercy].id==u.id) continue;
				auto value=healValue(u,1000.0f,v.combat);
				if(value>0.0f) choice.offer(value/cost,spell,unitTarget(u));
			}
			return;
		case rainbow,healingAura:
			foreach(ref u;v.own.data){
				if(distance2D(u.pos,v.self.pos)>spell.range-5.0f) continue;
				float value=healValue(u,600.0f,v.combat);
				if(value==0.0f) continue;
				int targets=1;
				foreach(ref w;v.own.data){
					if(w.id==u.id||targets>=(spell.tag==rainbow?5:12)) continue;
					if(distance2D(w.pos,u.pos)>(spell.tag==rainbow?45.0f:28.0f)) continue;
					auto other=healValue(w,600.0f,v.combat);
					if(other>0.0f){ value+=other; targets++; }
				}
				choice.offer((spell.tag==rainbow&&targets>=2?rainbowValue:1.0f)*value/cost,spell,unitTarget(u));
			}
			return;
		case etherealForm,fireform,skinOfStone,airShield,protectiveSwarm:
			if(spell.tag==fireform&&!v.self.shielded){
				int close=0;
				foreach(ref e;v.enemies.data) if(!e.wizard&&!e.ghost&&!e.hoar&&!e.doctor&&e.visible&&e.range==0.0f&&distance2D(e.pos,v.self.pos)<35.0f) close+=e.souls;
				if(close>=3) choice.offer(400.0f*close/cost,spell,OrderTarget.init);
			}
			if(v.wantsShieldNow&&!v.self.shielded){ choice.offer(1000.0f,spell,OrderTarget.init); return; }
			if(v.combat&&!v.self.shielded&&v.threatened(60.0f)&&v.self.health<0.75f*v.self.maxHealth) choice.offer(900.0f/cost,spell,OrderTarget.init);
			else if(!v.self.shielded&&(v.wantsShield&&v.self.mana>=spell.manaCost+(v.souls?300.0f:0.0f)||v.expectsFight&&!v.souls&&v.self.mana>=spell.manaCost+600.0f||v.closeFight&&v.self.mana>=spell.manaCost+fightMana)) choice.offer((v.wantsShield?1500.0f:v.closeFight?fightShield:300.0f)/cost,spell,OrderTarget.init);
			return;
		case animateDead:
			foreach(ref s;v.soulList.data){
				if(!s.own||!s.creature||!s.emerged||distance2D(s.pos,v.self.pos)>spell.range-3.0f) continue;
				choice.offer((v.combat?900.0f:700.0f)*s.number/cost,spell,OrderTarget(TargetType.soul,s.id,s.pos));
			}
			return;
		case speedup: // on long ways, if the mana for the next manalith is not needed
			if(!v.self.sped&&!v.desecrating&&!ai.teleportSite&&v.self.mana-spell.manaCost>=runMana&&(v.expectsFight||!isNaN(ai.objectivePosition.x)&&distance2D(v.self.pos,ai.objectivePosition)>40.0f)){ choice.offer(500.0f/cost,spell,unitTarget(v.self)); return; }
			foreach(ref u;v.own.data){ // sac doctors are hard to stop then
				if(!u.doctor||u.sped||distance2D(u.pos,v.self.pos)>spell.range-3.0f||v.enemyStrengthNear(u.pos,120.0f)==0.0f) continue;
				auto target=unitTarget(u);
				if(spell.isApplicable(summarize(target,v.side,state))) choice.offer(900.0f/cost,spell,target);
			}
			if(!v.self.sped&&!v.desecrating&&ai.hurries(v)){ choice.offer(900.0f/cost,spell,unitTarget(v.self)); return; }
			if(v.battle&&v.self.mana-spell.manaCost>=keyMana){ // the most important creature in a fight
				float most=250.0f;
				int index=-1;
				foreach(i,ref u;v.own.data){
					if(!u.inArmy||u.sped||u.health<0.5f*u.maxHealth||distance2D(u.pos,v.self.pos)>spell.range-3.0f||v.enemyStrengthNear(u.pos,60.0f)==0.0f) continue;
					if(u.strength>most){ most=u.strength; index=cast(int)i; }
				}
				if(index!=-1){
					auto target=unitTarget(v.own[index]);
					if(spell.isApplicable(summarize(target,v.side,state))) choice.offer(450.0f/cost,spell,target);
				}
			}
			foreach(ref u;v.own.data){ // who interrupts the enemy wizard
				if(!u.harasses||!u.stuns||u.sped||distance2D(u.pos,v.self.pos)>spell.range-3.0f) continue;
				auto target=unitTarget(u);
				if(spell.isApplicable(summarize(target,v.side,state))) choice.offer(600.0f/cost,spell,target);
			}
			if(v.self.mana-spell.manaCost>=runMana){ // raiders, and the strongest creature of an attack
				float best=0.0f;
				int index=-1;
				foreach(i,ref u;v.own.data){
					if(!u.available||u.hoar||u.sped||u.range>0.0f||u.souls<1||distance2D(u.pos,v.self.pos)>spell.range-3.0f) continue;
					Vector3f goal;
					if(u.squad!=-1){ foreach(ref s;v.sites.data) if(s.id==ai.squadTargets[u.squad]) goal=s.pos; }
					else if(ai.mode==WarlordMode.attack&&ai.objective.among(WarlordObjective.site,WarlordObjective.hunt,WarlordObjective.siege,WarlordObjective.defend)) goal=ai.objectivePosition;
					if(isNaN(goal.x)||distance2D(goal,u.pos)<30.0f||u.squad==-1&&distance2D(goal,u.pos)>150.0f) continue;
					auto value=u.strength*(u.squad!=-1?2.0f:1.0f);
					if(value>best){ best=value; index=cast(int)i; }
				}
				if(index!=-1){
					auto target=unitTarget(v.own[index]);
					if(spell.isApplicable(summarize(target,v.side,state))) choice.offer(400.0f/cost,spell,target);
				}
			}
			if(v.battle||v.self.sped||ai.teleportSite||v.desecrating||isNaN(ai.objectivePosition.x)) return;
			auto distance=distance2D(v.self.pos,ai.objectivePosition);
			if(ai.mode==WarlordMode.build&&distance<40.0f||ai.mode==WarlordMode.attack&&!(ai.objective==WarlordObjective.hunt&&distance>40.0f)||ai.mode==WarlordMode.retreat) return;
			if((ai.objective!=WarlordObjective.fount||v.numManaliths>=2)&&ai.mode==WarlordMode.build&&v.souls>=3) return; // (creatures are more important)
			auto needed=ai.objective==WarlordObjective.fount?800.0f-0.04f*distance*v.manaRate(v.self.pos):0.0f;
			if(v.self.mana-spell.manaCost<needed) return;
			choice.offer(v.numHoars<2&&v.numManaliths?10.0f:30.0f,spell,unitTarget(v.self));
			return;
		case lightning: // makes own storm giants stronger and faster
			if(v.combat) foreach(ref u;v.own.data){
				if(u.kind!=stormGiant||u.charged||u.guardian||u.health<0.5f*u.maxHealth||(u.pos-v.self.pos).length>spell.range-3.0f) continue;
				if(v.enemyStrengthNear(u.pos,60.0f)>0.0f&&state.terrainLineOfSight(v.self.pos+Vector3f(0.0f,0.0f,2.0f),u.pos+Vector3f(0.0f,0.0f,2.0f))) choice.offer(1000.0f/cost,spell,unitTarget(u));
			}
			break;
		case volcano: // burns creatures and buildings, also own ones
			if(!v.combat&&!v.siteAttack&&ai.mode!=WarlordMode.attack) return;
			foreach(ref s;v.sites.data){
				if(!s.worthDestroying&&!(s.enemy&&s.manalith&&s.guardians)) continue;
				auto distance=distance2D(s.pos,v.self.pos);
				if(distance>spell.range-3.0f||distance<60.0f) continue;
				float value=3000.0f+1000.0f*s.guardians;
				foreach(ref u;v.own.data) if(distance2D(u.pos,s.pos)<50.0f) value-=2.0f*u.strength;
				foreach(ref e;v.enemies.data) if(!e.guardian&&!e.ghost&&distance2D(e.pos,s.pos)<50.0f) value+=0.5f*e.strength;
				auto target=centerTarget(s.component,state);
				if(value>0.0f&&spell.isApplicable(summarize(target,v.side,state))) choice.offer(value/cost,spell,target);
			}
			return;
		case freeze,slime: // stop a wizard or a strong creature
			if(!v.combat) return;
			foreach(ref e;v.enemies.data){
				if(e.ghost||!e.visible||e.hoar||e.doctor||e.shielded||e.guardian&&!(spell.tag==slime&&e.flying&&v.siteAttack)||(e.pos-v.self.pos).length>spell.range-3.0f) continue;
				auto value=e.guardian?guardSlime:e.wizard?freezeValue+(spell.tag==freeze?1.0f:0.6f)*v.interruptValue(e):180.0f*max(0,e.souls-2); // (slime slows his spell down)
				auto target=unitTarget(e);
				if(value>0.0f&&spell.isApplicable(summarize(target,v.side,state))) choice.offer(value/cost,spell,target);
			}
			return;
		case charm: // takes a creature, preferably a large one
			if(!v.combat||v.pressure>0.5f*v.localOwn) return;
			foreach(ref e;v.enemies.data){
				if(e.wizard||e.ghost||!e.visible||e.hoar||e.doctor||e.wild||e.shielded||e.souls<3||(e.pos-v.self.pos).length>spell.range-3.0f) continue;
				auto target=unitTarget(e);
				if(spell.isApplicable(summarize(target,v.side,state))) choice.offer(700.0f*e.souls/cost,spell,target);
			}
			return;
		case soulMole: // fetches a blue soul from far away
			foreach(ref s;v.soulList.data){
				auto distance=distance2D(s.pos,v.self.pos);
				if(!s.blue||!s.emerged||distance>spell.range-5.0f||distance<moleDistance) continue;
				auto contested=v.isForward(s.pos); // first the souls that the enemy would get: he has to decide whether he saves them or goes on attacking
				bool stolen=false; // (whoever comes across the mole takes the soul)
				foreach(ref e;v.enemies.data) if(e.wizard&&!e.ghost){
					if(distance2D(e.pos,s.pos)<1.3f*distance) contested=true;
					auto way=s.pos-v.self.pos;
					way.z=0.0f;
					auto along=max(0.0f,min(1.0f,dot((e.pos-v.self.pos).xy,way.xy)/max(1.0f,way.lengthsqr)));
					if(distance2D(e.pos,v.self.pos+along*way)<moleSafe) stolen=true;
				}
				if(stolen||v.battle&&v.self.mana<350.0f) continue;
				choice.offer(moleValue*s.number*(s.own?1.5f:1.0f)*(contested?1.6f:1.0f)*(0.5f+0.5f*distance/spell.range)/cost,spell,OrderTarget(TargetType.soul,s.id,s.pos));
			}
			return;
		case soulWind: // flies in a curve to a blue soul and back, and stuns and hurts all enemies within 30 on its way
			foreach(ref s;v.soulList.data){
				if(!s.blue||!s.emerged||distance2D(s.pos,v.self.pos)>spell.range-5.0f) continue;
				auto start=v.self.pos, way=s.pos-start;
				auto side=0.75f*Vector3f(-way.y,way.x,0.0f), still=Vector3f(0.0f,0.0f,0.0f);
				enum steps=6;
				Vector3f[2*steps] points; // one for every 0.75 seconds
				foreach(k;0..steps){
					points[k]=cintp2([[start,still],[s.pos,side]],float(k+1)/steps)[0];
					points[steps+k]=cintp2([[s.pos,side],[start,-0.75f*way]],float(k+1)/steps)[0];
				}
				float value=0.0f, taken=noDistance, stopped=noDistance;
				foreach(ref e;v.enemies.data){
					if(e.ghost||!e.visible||e.wild) continue;
					int hit=-1;
					foreach(k,ref point;points) if(distance2D(e.pos,point)<spell.effectRange-2.0f){ hit=cast(int)k; break; }
					if(e.wizard&&!e.casting) taken=min(taken,distance2D(e.pos,s.pos)/10.0f);
					if(hit==-1) continue;
					auto certain=hit<steps?1.0f:0.6f; // (the soul may be taken before)
					auto damage=min(e.health,spell.amount*e.spellResistance*(e.shielded?0.15f:1.0f));
					if(e.wizard){
						stopped=min(stopped,0.75f*hit);
						value+=certain*(damage+300.0f)+(!e.casting||0.75f*hit<e.castLeft?v.interruptValue(e):0.0f);
					}else value+=certain*(e.hoar?0.5f*damage:damage+0.1f*e.strength+(damage>=e.health?250.0f*e.souls:0.0f));
				}
				if(taken<4.0f&&stopped>taken) continue; // (an enemy would get it)
				if(distance2D(s.pos,start)>35.0f&&v.enemyStrengthNear(s.pos,60.0f)>0.3f*v.localOwn) value+=200.0f*s.number; // (dangerous to fetch)
				if(value>=windValue) choice.offer(value/cost,spell,OrderTarget(TargetType.soul,s.id,s.pos));
			}
			return;
		case haloOfEarth: // the rocks hit enemies around the wizard
			int close=0;
			foreach(ref e;v.enemies.data) if(!e.ghost&&e.visible&&!e.hoar&&distance2D(e.pos,v.self.pos)<45.0f) close++;
			if(close) choice.offer(550.0f*min(close,4)/cost,spell,OrderTarget.init);
			return;
		default: break;
	}
	auto use=spellUse(spell.tag);
	if(use.damage==0.0f||!v.combat&&!v.siteAttack) return;
	foreach(ref e;v.enemies.data){
		if(e.ghost||!e.visible||use.creaturesOnly&&e.wizard) continue;
		if(e.guardian&&!v.siteAttack) continue;
		if((e.pos-v.self.pos).length>spell.range-3.0f) continue;
		float hit(ref WarlordUnit u,float resistance){
			auto damage=use.damage*resistance;
			auto health=ai.expectedHealth(u);
			if(health<=0.0f) return 0.0f; // (the last spell is enough)
			auto value=min(damage,health+100.0f);
			if(!u.wizard&&u.pulls&&!u.guardian&&distance2D(u.pos,v.self.pos)<70.0f) value*=catcherValue;
			if(u.wizard) value*=u.shielded?0.15f:v.desecrating||v.hunting?2.5f:wizardDamage*(1.0f+max(0.0f,1.0f-u.health/1400.0f));
			else if(u.hoar) value*=0.7f;
			else if(u.doctor) value*=v.homeDesecrated?12.0f:2.0f;
			else if(damage>=health) value+=250.0f*u.souls;
			if(u.oiled&&spell.tag.among(SpellTag.fireball,SpellTag.ringsOfFire,SpellTag.dragonfire,SpellTag.explosion,SpellTag.rainOfFire)) value+=400.0f; // (it explodes)
			return value;
		}
		auto value=hit(e,use.targets>1&&use.hurtsOwn?e.splashResistance:e.spellResistance);
		if(!e.wizard) foreach(ref s;v.sites.data) if(s.own&&s.manalith&&distance2D(s.pos,e.pos)<35.0f){ value*=1.5f; break; } // (save the building)
		if(e.wizard&&!e.shielded&&spell.tag.among(SpellTag.explosion,SpellTag.erupt)) value+=v.interruptValue(e); // (throws him)
		if(use.radius>0.0f){
			int targets=1;
			foreach(ref w;v.enemies.data){
				if(w.id==e.id||w.ghost||distance2D(w.pos,e.pos)>use.radius) continue;
				if(use.targets>1&&targets++>=use.targets) break;
				value+=0.8f*hit(w,w.splashResistance);
			}
			if(use.hurtsOwn){
				foreach(ref w;v.own.data)
					if(distance2D(w.pos,e.pos)<=use.radius+5.0f) value-=1.1f*min(use.damage*w.splashResistance,w.health)+(use.damage*w.splashResistance>=w.health?200.0f*w.souls:0.0f);
				if(distance2D(v.self.pos,e.pos)<=use.radius+10.0f) value-=600.0f;
			}
		}
		auto target=unitTarget(e);
		if(value/cost>choice.score&&state.terrainLineOfSight(v.self.pos+Vector3f(0.0f,0.0f,2.0f),e.pos+Vector3f(0.0f,0.0f,2.0f)))
			choice.offer(value/cost,spell,target);
	}
}

// the best creature for the remaining souls, even if there is not enough mana for it yet
// the enemy altar is so close that the first attack comes at once
bool closeEnemy(B)(ref WarlordView!B v){
	foreach(ref s;v.sites.data) if(s.altar&&s.enemy&&distance2D(s.pos,v.home)<closeAltars) return true;
	return false;
}

char[4] bestCreature(B)(ref WarlordView!B v,float mana,bool raider,ObjectState!B state){
	float best=0.0f;
	char[4] result="\0\0\0\0";
	if(v.goals&&v.goals.numCreatures){
		int fewest=int.max;
		foreach(entry;v.wizard.getSpells()){
			auto spell=entry.spell;
			if(spell.type!=SpellType.creature||entry.level>v.level||spell.soulCost>v.souls||spell.manaCost>min(mana,v.self.maxMana)||!v.goals.creatures[0..v.goals.numCreatures].canFind(spell.tag)) continue;
			int same=0;
			foreach(ref u;v.own.data) if(u.kind==spell.tag&&!u.guardian) same++;
			if(same<fewest){ fewest=same; result=spell.tag; }
		}
		if(fewest!=int.max) return result;
	}
	// the first raid comes soon: a guardian that lasts until help arrives. Later, the next one is ready when he falls
	bool reserve=v.numGuards&&v.numManaliths<=2&&(v.closeEnemy||v.raided)&&v.self.mana>=reserveMana&&v.souls+v.armySouls>=reserveSouls;
	if((v.closeEnemy&&v.numManaliths&&!v.numGuards||reserve)&&!raider){
		bool ready=false;
		foreach(ref u;v.own.data) if(u.inArmy&&u.souls<=3&&v.guardLasts(u)>=leastGuard&&(!reserve||v.guardFits(u.range>0.0f,u.flying)==1.0f)&&v.canGuard(u,v.self.pos,state)) ready=true;
		if(!ready){
			float most=0.0f;
			char[4] guard="\0\0\0\0";
			foreach(entry;v.wizard.getSpells()){
				auto spell=entry.spell;
				if(spell.type!=SpellType.creature||spell.tag==SpellTag.manahoar||entry.level<=1||entry.level>v.level||spell.soulCost>min(3,v.souls)||spell.manaCost>min(mana,v.self.maxMana)) continue;
				auto so=SacObject!B.getSAXS!Creature(spell.tag);
				auto stats=so.creatureStats(0);
				auto lasts=v.guardLasts(stats.maxHealth,stats.directSpellResistance,stats.meleeResistance,so.canFly);
				if(lasts<leastGuard||reserve&&v.guardFits(!!so.rangedAttack,so.canFly)<1.0f) continue;
				auto taken=stats.meleeResistance*(so.canFly?0.7f:1.0f)+0.3f*stats.directSpellResistance; // (it has to last until help comes, whatever it costs)
				auto value=lasts*stats.maxHealth/max(0.1f,taken)*(1.0f+0.0005f*max(meleeRate(so),1.0f))/sqrt(float(max(1,spell.soulCost)))*v.guardFits(!!so.rangedAttack,so.canFly);
				if(value>most){ most=value; guard=spell.tag; }
			}
			if(guard!="\0\0\0\0") return guard;
		}
	}
	bool press=false; // some creatures should put pressure on enemy wizards
	{
		int all=0;
		float useful=0.0f;
		foreach(ref u;v.own.data){
			if(!u.available) continue;
			all+=u.souls;
			useful+=u.souls*min(1.0f,pressure(u.range,u.stuns));
		}
		press=all>=pressArmy&&useful<pressShare*all;
		if(press) raider=false;
	}
	bool liking=false; // (the others do better with their strongest creatures)
	foreach(entry;v.wizard.getSpells()) if(entry.spell.tag.among(SpellTag.trogg,SpellTag.pyromaniac,SpellTag.deadeye,SpellTag.shrike)) liking=true;
	foreach(entry;v.wizard.getSpells()){
		auto spell=entry.spell;
		if(spell.type!=SpellType.creature||spell.tag==SpellTag.manahoar||entry.level>v.level||spell.soulCost>v.souls) continue;
		if(spell.manaCost>min(mana,v.self.maxMana)||raider&&spell.soulCost>raiderSouls) continue;
		if(v.level<=tasteLevel&&liking){
			int same=0;
			foreach(ref u;v.own.data) if(u.kind==spell.tag&&!u.guardian) same++;
			auto taste=taste(spell.tag); // (some variety, and what is good against the creatures of the enemy)
			if(taste<30.0f&&same>=rareCreatures) continue; // (the souls are kept for something better)
			auto counter=v.counterValue(spell);
			auto liked=raider&&raiderValue(spell)<=0.0f?0.0f:taste*(counterPower>=2.0f?counter*counter:counter)/(1.0f+(v.enemySoulWind&&!raider&&v.pressureValue(spell)>0.0f?massShooters:2.0f)*same);
			if(press&&v.pressureValue(spell)>0.0f) liked*=pressTaste;
			if(v.needsRanged){
				float range=0.0f;
				if(rangedRate(SacObject!B.getSAXS!Creature(spell.tag),range)>0.0f&&range>=40.0f) liked*=rangedTaste;
			}
			if(liked>best){ best=liked; result=spell.tag; }
			continue;
		}
		auto value=raider?raiderValue(spell):v.summonValue(spell)*(press&&v.pressureValue(spell)>0.0f?1e3f*v.pressureValue(spell):1.0f);
		if(value>best){ best=value; result=spell.tag; }
	}
	return result;
}

// how often good players choose a creature, in comparison with the others of the same god
float taste(char[4] tag){
	switch(tag) with(SpellTag){
		case shrike: return 117.0f; case gnome: return 67.0f; case troll: return 38.0f; case druid: return 36.0f; case ent: return 24.0f; case gremlin: return 14.0f;
		case pyromaniac: return 118.0f; case firefist: return 62.0f; case pyrodactyl: return 36.0f; case cog: return 17.0f; case spitfire: return 9.0f; case tickferno: return 24.0f; case warmonger: return 5.0f;
		case trogg: return 77.0f; case ikarus: return 55.0f; case gargoyle: return 38.0f; case taurock: return 36.0f; case earthfling: return 25.0f; case boulderdash: return 25.0f;
		case stormGiant: return 121.0f; case vortick: return 44.0f; case frostwolf: return 40.0f; case brainiac: return 25.0f; case squall: return 10.0f;
		case deadeye: return 84.0f; case blight: return 42.0f; case scythe: return 37.0f; case locust: return 32.0f; case netherfiend: return 15.0f; case necryl,fallen: return 5.0f;
		default: return 4.0f;
	}
}

float raiderValue(B)(SacSpell!B spell){
	auto so=SacObject!B.getSAXS!Creature(spell.tag);
	auto stats=so.creatureStats(0);
	float range=0.0f;
	auto ranged=rangedRate(so,range);
	auto speed=so.canFly?1.4f*stats.flyingSpeed:stats.runningSpeed; // (nothing is in the way of flying creatures)
	auto souls=max(1,so.numSouls);
	return speed*sqrt((range>0.0f?ranged:so.meleeStrength)*stats.maxHealth)/souls;
}

// how well a creature can keep an enemy wizard busy: from a distance, or by interrupting his spells
float pressure(float range,bool stuns){ return range>0.0f?min(1.0f,range/90.0f)+(stuns?1.0f:0.0f):0.0f; }

float pressureValue(B)(ref WarlordView!B v,SacSpell!B spell){
	auto so=SacObject!B.getSAXS!Creature(spell.tag);
	auto stats=so.creatureStats(0);
	float range=0.0f;
	auto ranged=rangedRate(so,range);
	auto souls=max(1,so.numSouls);
	auto pressure=pressure(range,stunsAtRange(so));
	if(pressure<0.6f||souls>pressSouls) return 0.0f;
	int same=0;
	foreach(ref u;v.own.data) if(u.tag==spell.tag) same++;
	return pressure*sqrt((ranged+20.0f)*stats.maxHealth)/(sqrt(float(souls))*(1.0f+0.12f*same*souls));
}

// how much a new creature of this type is worth against the known enemies, for each soul
float counterValue(B)(ref WarlordView!B v,SacSpell!B spell){
	auto so=SacObject!B.getSAXS!Creature(spell.tag);
	auto stats=so.creatureStats(0);
	float range=0.0f;
	auto melee=meleeRate(so), ranged=rangedRate(so,range);
	bool flying=so.canFly;
	float total=0.0f, weights=0.0f;
	void against(float weight,float eMelee,float eRanged,bool eFlying,float eHealth,float eMeleeRes,float eRangedRes){
		float dealt=range>0.0f?ranged*eRangedRes*(1.0f+range/400.0f):eFlying&&!flying?0.0f:melee*eMeleeRes;
		float taken=eRanged>0.0f?eRanged*stats.directRangedResistance:flying&&!eFlying?0.0f:eMelee*stats.meleeResistance*(range>0.0f?0.5f:1.0f);
		total+=weight*sqrt((min(dealt,eHealth)+10.0f)/(taken+40.0f));
		weights+=weight;
	}
	foreach(ref e;v.enemies.data){
		if(e.ghost||e.hoar||e.doctor) continue;
		if(e.wizard) against(1.0f,0.0f,60.0f,false,e.health,1.0f,1.0f);
		else against(e.souls,e.melee,e.ranged,e.flying,e.maxHealth,e.meleeResistance,e.rangedResistance);
	}
	float known=0.0f;
	foreach(ref e;v.enemies.data) if(!e.ghost&&!e.hoar&&!e.doctor&&!e.wizard&&!e.wild) known+=e.souls;
	foreach(ref x;v.expected.data) against(expectedSouls*x.weight/(1.0f+known/expectedSouls),x.melee,x.ranged,x.flying,x.health,x.meleeResistance,x.rangedResistance);
	// what may still come
	against(1.0f,120.0f,0.0f,false,1300.0f,1.0f,0.9f);
	against(1.0f,0.0f,60.0f,false,1500.0f,4.0f,1.0f);
	against(0.5f,60.0f,30.0f,true,900.0f,1.0f,1.6f);
	return total/weights;
}
float summonValue(B)(ref WarlordView!B v,SacSpell!B spell){
	auto so=SacObject!B.getSAXS!Creature(spell.tag);
	auto stats=so.creatureStats(0);
	auto value=stats.maxHealth*v.counterValue(spell)*(so.canFly?flyingBonus:1.0f);
	int same=0;
	foreach(ref u;v.own.data) if(u.tag==spell.tag) same++;
	auto souls=max(1,so.numSouls);
	if(v.charm) value*=1.0f-0.1f*min(4,souls-1); // (the enemy can take one creature, the largest one)
	return value/(souls*(1.0f+0.12f*same*souls)); // (some variety)
}
