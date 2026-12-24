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
import dlib.math, dlib.math.portable;
import std.algorithm: among, min, max;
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
}

private enum{ // (tuned in matches against the original ai)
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
	richRange=250.0f,          // the same if there is plenty of mana
	// attack
	armyShare=0.75f,           // attack when this share of the souls is in the army
	minArmySouls=5,            // and it has at least this many souls (or the enemy is weak)
	attackMana=750.0f,         // and the wizard has this much mana
	loneRatio=0.9f,            // a wizard without an army fights against weaker enemies than this
	retreatRatio=0.45f,        // retreat when the own forces are weaker than this, relative to the enemies nearby
	marchStep=45.0f,
	gatherRange=50.0f,         // the army waits for the wizard if he is farther away
	forgetTime=25.0f,          // seconds after which an enemy that was seen somewhere is not expected there any more
	siteRange=80.0f,           // enemy manaliths and shrines in this range of the army are destroyed
	expansionValue=0.6f,       // of manaliths after the second one
	defendValue=40.0f,         // of an own building in danger, in souls
	siegeValue=100.0f,         // value of an enemy altar, in souls
	siegeRange=250.0f,         // near the enemy altar: save mana for the desecration
	huntDelay=25,              // seconds after which a wizard who survives the desecration is hunted
	teleportGain=250.0f,       // shortest distance that is worth a teleport
	teleportMana=1500.0f,
	// raids
	raidShare=0.45f,           // of the souls in the army
	raiderShare=0.35f,         // of the souls in the army that should be fast creatures
	raidArmy=10,               // no raids with a smaller army,
	raidSuperiority=1.2f,      // unless it is superior
	raiderSouls=2,             // largest size of a raider
	minMainSouls=5,            // least souls of the main army for raids and for summoning raiders
	soulValue=4.0f,            // of a blue soul
	campValue=2.5f,            // of a soul of map creatures
	convertValue=3.0f,         // of a converted soul
	enemyBase=1800.0f,         // expected strength of an enemy that was not seen
	siteRatio=0.4f,            // the army leaves for enemy buildings if it is this strong, relative to all enemies
	siegeRatio=0.4f,           // the same for the enemy altar
	engageRatio=1.1f,          // the army avoids places with more enemies
	guardedArmy=8,             // souls in the army for each guardian
	raidCourage=1.0f,          // raiders avoid stronger enemies than this
	raidThreat=100.0f,         // strength of enemies near a building that asks for a reaction
	threatRange=130.0f,        // for these enemies
	// plans
	objectiveBonus=1.35f,      // for the current objective
	walkingSpeed=9.0f,
	// battle
	wildRange=60.0f,           // map creatures farther away are ignored
	duelRange=70.0f,           // a lone enemy wizard is only fought in this range
	wizardPriority=0.05f,      // of the enemy wizard as a target for creatures
	wizardDamage=0.8f,         // value of damage to him
	runHealth=0.35f,           // the wizard runs when he has less health than this
	battleRatio=0.3f,          // weaker enemies do not change the plans
	focusRange=80.0f,          // creatures pick their targets in this range
	guardRange=120.0f,         // before the attack the army fights in this range of the wizard
	attackRange=110.0f,        // and during the attack in this one
	wizardDistance=22.0f,      // of the wizard behind the army
	manaPull=0.5f,             // how much the wizard prefers places with mana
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
	Vector3f pos;
	float health=0.0f, maxHealth=0.0f, mana=0.0f, maxMana=0.0f;
	float melee=0.0f;  // damage per second in melee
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
	bool own, enemy;
	bool freeFount, manalith, shrine, altar;
	int guardians=0;
	float health=0.0f;
	float threat=0.0f; // own: strength of the enemies nearby
}
struct WarlordSoul{
	int id=0, creature=0, number=0;
	Vector3f pos;
	bool blue, emerged, convertible, own;
}

float unitStrength(float melee,float ranged,float range,float health){
	return sqrt(max(0.5f*melee,ranged*(1.0f+min(range,150.0f)/300.0f))*health);
}
// damage per second of a creature type
float meleeRate(B)(SacObject!B so){ return 0.6f*so.meleeStrength; }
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
	int numHoars=0, numManaliths=0, armySouls=0, mainSouls=0, raiderSouls=0, numGuards=0;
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
	bool desecrating=false; // own desecration underway
	bool homeDesecrated=false; // the own altar is being desecrated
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
	u.pos=o.position;
	auto cs=&o.creatureStats;
	u.health=cs.health;
	u.maxHealth=cs.maxHealth;
	u.mana=cs.mana;
	u.maxMana=cs.maxMana;
	u.melee=meleeRate(so);
	u.ranged=rangedRate(so,u.range);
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

void collect(B)(ref WarlordView!B v,ref WarlordAI ai,ObjectState!B state,int side){
	v.side=side;
	v.wizard=state.getWizardForSide(side);
	if(!v.wizard) return;
	v.level=v.wizard.level;
	v.souls=v.wizard.souls;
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
				if(u.guardian) v.numGuards++;
				else{ v.armySouls+=u.souls; if(u.raider) v.raiderSouls+=u.souls; }
				v.ownStrength+=u.strength;
			}
			v.own~=u;
		}else if(state.getStance(v.side,o.side)==Stance.enemy){
			if(!mode.isAlive&&!(o.isWizard&&!o.isDead)) return;
			if(!isRemembered(state,v.side,o.id)) return;
			auto u=describeUnit(o,v.side,state);
			if(!u.visible) u.certainty=max(0.0f,1.0f-(state.frame-state.sid.lastSeenTick(v.side,o.id))/(forgetTime*updateFPS));
			if(u.strength<20.0f&&!u.wizard&&!u.hoar&&!u.doctor) return; // peasants
			u.wild=!u.wizard&&!state.getWizardForSide(u.side);
			if(!u.ghost&&!u.wild) v.enemyStrength+=u.strength;
			v.enemies~=u;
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
		if(!s.own) continue;
		foreach(ref e;v.enemies.data)
			if(!e.ghost&&!e.wild&&!e.hoar&&!e.doctor&&distance2D(e.pos,s.pos)<threatRange+min(40.0f,0.5f*e.range)) s.threat+=(e.wizard?0.5f:1.0f)*e.strength;
	}
	v.findArmy();
}

// the army is the largest group near the wizard (or anywhere, while the wizard is a ghost)
void findArmy(B)(ref WarlordView!B v){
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
	foreach(ref e;v.enemies.data){
		if(e.ghost) continue;
		auto distance=min(distance2D(e.pos,center),distance2D(e.pos,v.self.pos));
		if(e.wild&&distance>wildRange+0.5f*e.range) continue; // (map creatures stay where they are)
		if(distance<200.0f) v.localEnemy+=e.strength;
		if(distance<130.0f&&e.visible&&!e.hoar){
			// (a wizard alone does not keep the army from its work)
			if(!e.wizard||!e.shielded&&distance<duelRange||v.desecrating) v.combat=true;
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

void giveOrder(B)(ObjectState!B state,int side,ref WarlordUnit unit,CommandType command,OrderTarget target,Vector2f offset=Vector2f(0.0f,0.0f),float facing=0.0f){
	Order order;
	order.command=command;
	order.target=target;
	order.formationOffset=offset;
	order.targetFacing=facing;
	state.movingObjectById!((ref o,Order order,int side,ObjectState!B state){ .order(o,order,state,side); },(){})(unit.id,order,side,state);
	unit.order=command;
	unit.orderTarget=target.id;
	unit.orderPosition=target.position;
}
void sendTo(B)(ObjectState!B state,int side,ref WarlordUnit unit,CommandType command,Vector3f position,float tolerance){
	if(unit.order==command&&!unit.orderTarget&&distance2D(unit.orderPosition,position)<=tolerance) return;
	if(unit.order==CommandType.none&&distance2D(unit.pos,position)<=tolerance) return;
	position.z=state.getHeight(position);
	giveOrder(state,side,unit,command,positionTarget(position,state));
}
OrderTarget unitTarget(ref WarlordUnit unit){ return OrderTarget(TargetType.creature,unit.id,unit.pos); }

// ---- main loop ----

void updateWarlords(B)(ObjectState!B state){
	if(state.trig.cinematics) return;
	foreach(side;0..cast(int)state.sid.sides.length){
		auto data=&state.sid.sides[side];
		if(data.sideType!=SideType.warlordBot||data.state!=SideState.playing) continue;
		if((state.frame+side)%thinkPeriod==0) think(data.warlordAI,state,side);
	}
}

void think(B)(ref WarlordAI ai,ObjectState!B state,int side){
	WarlordView!B v;
	v.collect(ai,state,side);
	if(!v.present) return;
	ai.chooseMode(v,state);
	ai.planTeleport(v,state);
	if(v.self.ghost) ai.guideGhost(v,state);
	else{
		if(v.canAct) ai.castSpells(v,state);
		ai.moveWizard(v,state);
	}
	ai.commandManahoars(v,state);
	v.useAbilities(ai,state);
	ai.commandSquads(v,state);
	ai.commandArmy(v,state);
}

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
	auto expected=max(known,min(1.0f,state.frame/(60.0f*updateFPS))*enemyBase);
	if(known>ai.enemyEstimate) ai.enemyEstimate=known;
	else ai.enemyEstimate+=0.003f*(expected-ai.enemyEstimate);
	if(ai.mode==WarlordMode.retreat){
		if(!v.self.ghost&&(distance2D(v.self.pos,v.home)<120.0f||!v.combat&&state.frame-ai.modeFrame>12*updateFPS)) ai.setMode(WarlordMode.build,state.frame);
		else return;
	}
	if(v.self.ghost){ ai.setMode(WarlordMode.retreat,state.frame); return; }
	if(ai.mode==WarlordMode.attack){
		if(v.numFighters==0&&!v.desecrating&&v.outnumbered||v.localEnemy>200.0f&&v.localOwn<retreatRatio*v.localEnemy&&!v.homeDesecrated){
			ai.objective=WarlordObjective.none;
			ai.setMode(WarlordMode.retreat,state.frame);
			return;
		}
	}
	if(v.battle&&ai.mode==WarlordMode.attack&&ai.objective!=WarlordObjective.none) return; // finish the fight
	if(ai.objective==WarlordObjective.none||state.frame-ai.planFrame>=updateFPS/2){
		ai.planFrame=state.frame;
		ai.chooseObjective(v,state);
	}
	with(WarlordObjective) ai.setMode(ai.objective.among(site,camp,defend,siege)?WarlordMode.attack:WarlordMode.build,state.frame);
}

// ---- strategy ----

float travelTime(B)(ref WarlordView!B v,Vector3f position){
	auto time=distance2D(v.self.pos,position)/walkingSpeed;
	if(v.self.mana>=1500.0f){ // teleport
		foreach(ref s;v.sites.data)
			if(s.own&&!s.threat) time=min(time,15.0f+distance2D(s.pos,position)/walkingSpeed);
	}
	return time;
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

void chooseObjective(B)(ref WarlordAI ai,ref WarlordView!B v,ObjectState!B state){
	auto objective=WarlordObjective.none;
	int objectiveId=0;
	Vector3f objectivePosition;
	float best=0.0f;
	void offer(WarlordObjective kind,int id,Vector3f position,float value,float time){ // value: about one for each soul
		auto rate=value/(v.travelTime(position)+time);
		if(kind==ai.objective&&(id==ai.objectiveId||kind==WarlordObjective.souls&&distance2D(position,ai.objectivePosition)<40.0f)) rate*=objectiveBonus;
		if(rate>best){ best=rate; objective=kind; objectiveId=id; objectivePosition=position; }
	}
	auto mana=v.self.mana;
	auto income=max(30.0f,v.manaRate(v.self.pos));
	bool strong(float enemy,float factor){ return enemy<=0.0f||v.localOwn>factor*enemy; }
	bool first=v.numManaliths==0;
	bool blocked=state.frame<ai.errandBlockedFrame; // the last one took too long
	foreach(ref s;v.soulList.data){
		if(blocked) break;
		if(s.blue){
			float number=0.0f;
			foreach(ref t;v.soulList.data) if(t.blue&&distance2D(s.pos,t.pos)<50.0f) number+=t.number;
			if(first&&distance2D(s.pos,v.self.pos)>150.0f) continue;
			if(strong(ai.risk(v,s.pos),engageRatio)) offer(WarlordObjective.souls,s.id,s.pos,soulValue*number,3.0f+number);
		}else if(s.convertible&&!first&&v.wizard.closestShrine){
			auto distance=distance2D(s.pos,v.self.pos);
			if(distance>700.0f||!strong(ai.risk(v,s.pos),1.3f)) continue;
			auto wait=max(0.0f,800.0f-mana)/income;
			float carry=noDistance;
			foreach(ref t;v.sites.data) if(t.own&&(t.altar||t.shrine)) carry=min(carry,distance2D(t.pos,s.pos)/walkingSpeed);
			offer(WarlordObjective.convert,s.id,s.pos,convertValue*s.number,6.0f+max(0.0f,wait-distance/walkingSpeed)+0.25f*carry);
		}
	}
	static immutable float[5] manalithValues=[100.0f,8.0f,6.0f,4.5f,3.5f];
	auto manalithValue=manalithValues[min(v.numManaliths,$-1)]*(v.numManaliths<2?1.0f:expansionValue);
	foreach(ref s;v.sites.data){
		if(s.freeFount){
			if(blocked||!strong(ai.risk(v,s.pos),engageRatio)) continue;
			auto distance=distance2D(s.pos,v.self.pos);
			auto wait=max(0.0f,800.0f-mana)/income;
			float value=manalithValue;
			if(first) value/=1.0f+0.004f*distance2D(s.pos,v.home);
			offer(WarlordObjective.fount,s.id,s.pos,value,6.0f+max(0.0f,wait-distance/walkingSpeed));
		}else if(s.worthDestroying){
			auto distance=distance2D(s.pos,v.center);
			if(v.numFighters<2||ai.squadStrength(v,s.id)>0.0f&&distance>200.0f) continue;
			if(strong(ai.risk(v,s.pos),1.3f)&&v.localOwn>siteRatio*ai.enemyEstimate) offer(WarlordObjective.site,s.id,s.pos,s.manalith?0.7f*manalithValue+3.0f:4.0f,10.0f);
		}else if(s.own&&s.threat>raidThreat){
			if(ai.squadStrength(v,s.id)>0.8f*s.threat||!strong(s.threat,0.8f)) continue;
			offer(WarlordObjective.defend,s.id,s.pos,(s.altar||v.numManaliths>2?0.7f:1.0f)*defendValue,5.0f);
		}
	}
	if(v.homeDesecrated) foreach(ref s;v.sites.data) if(s.own&&s.altar) offer(WarlordObjective.defend,s.id,s.pos,60.0f,5.0f);
	foreach(ref e;v.enemies.data){
		if(!e.wild||e.ghost||first||v.numFighters<3) continue;
		float souls=0.0f;
		foreach(ref w;v.enemies.data) if(w.wild&&distance2D(w.pos,e.pos)<60.0f) souls+=w.souls;
		if(strong(ai.risk(v,e.pos),2.0f)) offer(WarlordObjective.camp,e.id,e.pos,campValue*souls,10.0f+4.0f*souls);
	}
	if(ai.targetAltar&&v.mainSouls>=armyShare*(1.0f-raidShare)*max(1,v.armySouls+v.souls)&&v.numFighters&&!first
	   &&(v.mainSouls>=minArmySouls||v.ownStrength>1.5f*ai.enemyEstimate)&&(mana>=attackMana||ai.objective==WarlordObjective.siege)){
		int enemyManaliths=0;
		Vector3f position;
		foreach(ref s;v.sites.data){
			if(s.enemy&&s.manalith) enemyManaliths++;
			if(s.id==ai.targetAltar) position=s.pos;
		}
		auto superiority=(v.localOwn+0.3f*(v.ownStrength-v.localOwn))/max(1.0f,ai.enemyEstimate);
		auto value=siegeValue*max(0.0f,min(2.0f,superiority-siegeRatio));
		if(v.numManaliths>enemyManaliths) value*=1.3f;
		if(v.desecrating) value=100.0f;
		offer(WarlordObjective.siege,ai.targetAltar,position,value,50.0f);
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

// a teleport shortens long ways
void planTeleport(B)(ref WarlordAI ai,ref WarlordView!B v,ObjectState!B state){
	if(state.frame<ai.teleportFrame) return; // (the last one failed)
	auto urgent=ai.objective==WarlordObjective.defend;
	bool possible=!v.self.ghost&&v.pressure<=0.3f*v.localOwn&&!v.desecrating&&ai.objective!=WarlordObjective.none&&ai.mode!=WarlordMode.retreat
		&&v.self.mana>=(urgent?850.0f:teleportMana);
	int site=0;
	if(possible){
		possible=false;
		foreach(entry;v.wizard.getSpells())
			if(entry.spell.tag==SpellTag.teleport&&entry.level<=v.level&&entry.cooldown<=0.0f) possible=true;
	}
	if(possible){
		auto goal=ai.objectivePosition;
		auto best=distance2D(v.self.pos,goal)-(urgent?0.6f:1.0f)*teleportGain;
		foreach(ref s;v.sites.data){
			if(!s.own||s.threat>raidThreat&&s.id!=ai.objectiveId) continue;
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
	float near=0.0f, all=0.0f;
	foreach(ref u;v.own.data){
		if(!u.inArmy&&!u.hoar||distance2D(u.pos,v.self.pos)>150.0f) continue;
		auto weight=u.hoar?200.0f:u.strength;
		all+=weight;
		if((u.pos-v.self.pos).length<27.0f) near+=weight;
	}
	return near>=0.8f*all||state.frame-ai.teleportFrame>6*updateFPS;
}

// ---- raids ----

// the army can spare a few creatures
bool canRaid(B)(ref WarlordAI ai,ref WarlordView!B v){ return v.armySouls>=raidArmy||v.ownStrength>=raidSuperiority*ai.enemyEstimate; }

float raidValue(ref WarlordUnit u){ return u.raider?u.speed*sqrt(u.siegeRate/max(1,u.souls)):0.0f; }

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
	if(v.self.ghost||v.homeDesecrated||ai.teleportSite||v.localEnemy>200.0f&&v.localEnemy>0.8f*v.localOwn) return;
	int raidSouls=v.armySouls-v.mainSouls;
	foreach(k;0..WarlordAI.maxSquads){
		if(used[k]) continue;
		auto target=ai.chooseRaid(v,v.center,0.0f);
		if(target==-1) return;
		auto site=&v.sites[target];
		if(!site.own&&(v.mainSouls<minMainSouls||v.numManaliths==0||!ai.canRaid(v))) return;
		auto needed=max(250.0f,1.2f*(site.own?site.threat:ai.risk(v,site.pos)));
		int allowed=max(site.own?3:0,cast(int)((site.own?0.5f:raidShare)*v.armySouls)-raidSouls);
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
				auto value=site.own?u.speed*(0.5f+min(1.0f,u.strength/500.0f)):raidValue(u);
				if(value>best){ best=value; index=cast(int)i; }
			}
			if(index==-1) break;
			members[number++]=index;
			souls+=v.own[index].souls;
			strength+=v.own[index].strength;
			rate+=v.own[index].siegeRate;
		}
		if(!number||strength<0.7f*needed||!site.own&&rate<300.0f) return;
		foreach(j;0..number){
			ai.squadMembers[k*WarlordAI.squadSize+j]=v.own[members[j]].id;
			v.own[members[j]].squad=k;
		}
		ai.squadTargets[k]=site.id;
		ai.squadFrames[k]=state.frame;
		return;
	}
}

// index of the building that a new group should attack or defend, or -1
int chooseRaid(B)(ref WarlordAI ai,ref WarlordView!B v,Vector3f from,float strength){
	float best=0.0f;
	int result=-1;
	foreach(i,ref s;v.sites.data){
		if(!s.worthDestroying&&!(s.own&&s.threat>raidThreat)) continue;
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
		auto value=(s.own?2.0f:s.manalith?1.0f:0.6f)*spread/((200.0f+distance2D(s.pos,from))*(1.0f+risk/400.0f));
		if(value>best){ best=value; result=cast(int)i; }
	}
	return result;
}

void disband(B)(ref WarlordAI ai,ref WarlordView!B v,int k){
	ai.squadMembers[k*WarlordAI.squadSize..(k+1)*WarlordAI.squadSize]=0;
	ai.squadTargets[k]=0;
	foreach(ref u;v.own.data) if(u.squad==k) u.squad=-1;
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
		if(!e.ghost&&e.visible&&!e.hoar&&!e.doctor&&distance2D(e.pos,center)<80.0f+0.5f*e.range) danger+=(e.wizard?0.6f:1.0f)*e.strength;
	int site=-1;
	foreach(i,ref s;v.sites.data) if(s.id==ai.squadTargets[k]) site=cast(int)i;
	bool useful=site!=-1&&(v.sites[site].worthDestroying||v.sites[site].own&&v.sites[site].threat>0.0f);
	if(useful) ai.squadFrames[k]=state.frame;
	else if(site!=-1&&v.sites[site].own&&state.frame-ai.squadFrames[k]<5*updateFPS) useful=true;
	bool close=site!=-1&&distance2D(v.sites[site].pos,center)<60.0f;
	if(!useful||danger>raidCourage*strength&&!close||v.homeDesecrated){
		ai.squadTargets[k]=0;
		site=v.homeDesecrated?-1:ai.chooseRaid(v,center,1.2f*strength);
		if(site==-1){ ai.disband(v,k); return; }
		ai.squadTargets[k]=v.sites[site].id;
		ai.squadFrames[k]=state.frame;
	}
	auto target=&v.sites[site];
	foreach(ref u;v.own.data){
		if(u.squad!=k||u.order==CommandType.useAbility) continue;
		auto distance=distance2D(u.pos,target.pos);
		if(target.own){
			if(v.attackBest(u,target.pos,threatRange+30.0f,state)) continue;
			sendTo(state,v.side,u,CommandType.guardArea,target.pos,30.0f);
			continue;
		}
		if(distance<max(70.0f,u.range)){
			if(danger>0.0f&&danger<0.8f*strength&&v.attackBest(u,target.pos,60.0f,state)) continue; // first the weak defenders
			if(u.order==CommandType.attack&&u.orderTarget==target.component) continue;
			giveOrder(state,v.side,u,CommandType.attack,centerTarget(target.component,state));
			continue;
		}
		if(distance>150.0f&&danger==0.0f&&u.ability.among(SpellTag.runAway,SpellTag.stealth)){
			v.useAbility(u,OrderTarget.init,state);
			continue;
		}
		sendTo(state,v.side,u,CommandType.move,target.pos,20.0f);
	}
}

// ---- abilities ----

bool useAbility(B)(ref WarlordView!B v,ref WarlordUnit u,OrderTarget target,ObjectState!B state){
	auto ability=SacSpell!B.get(u.ability);
	if(!ability) return false;
	if(ability.requiresTarget&&(!ability.isApplicable(summarize(target,v.side,state)))) return false;
	giveOrder(state,v.side,u,CommandType.useAbility,target);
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
				if(closest<50.0f&&u.health<0.8f*u.maxHealth&&!u.shielded) v.useAbility(u,OrderTarget.init,state);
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
				if((state.frame/thinkPeriod+u.id)%25) break; // (not all at once, and not again and again if it does not work)
				auto range=u.ability==webPull||u.ability==cagePull?46.0f:90.0f;
				float best=0.0f;
				int target=-1;
				foreach(i,ref e;v.enemies.data){
					if(e.ghost||!e.visible||e.hoar||e.doctor||e.shielded||(e.pos-u.pos).length>range) continue;
					if(range<50.0f&&distance2D(e.pos,u.pos)<20.0f) continue;
					if(!state.terrainLineOfSight(u.pos+Vector3f(0.0f,0.0f,2.0f),e.pos+Vector3f(0.0f,0.0f,2.0f))) continue;
					float value=0.0f;
					if(range<50.0f) value=e.range>0.0f||e.wizard?100.0f+e.strength:0.0f; // pull what stays behind
					else foreach(ref w;v.enemies.data) if(!w.ghost&&distance2D(w.pos,e.pos)<15.0f) value+=w.strength;
					if(range>=50.0f) foreach(ref w;v.own.data) if(distance2D(w.pos,e.pos)<18.0f) value-=w.strength;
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

float priority(ref WarlordUnit e,bool desecrating){
	if(e.doctor) return 0.35f;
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
	if(v.battle&&v.self.mana>=0.97f*v.self.maxMana&&!v.self.ghost) leash=300.0f; // both sides wait: attack
	foreach(ref u;v.own.data){
		if(!u.inArmy||u.order==CommandType.useAbility) continue;
		if(ai.teleportSite&&!v.combat){ sendTo(state,v.side,u,CommandType.guardArea,v.self.pos+0.6f*formationOffset(index++%9,u,ai.marchFacing),10.0f); continue; }
		if(ai.mode==WarlordMode.attack&&!v.desecrating&&v.opposition<0.25f*v.localOwn&&attackSite(v,u,state)) continue;
		if((fight||distance2D(u.pos,v.center)>150.0f)&&attackBest(v,u,anchor,leash,state)) continue;
		if(retreating){ sendTo(state,v.side,u,CommandType.move,v.home+formationOffset(index++,u,ai.marchFacing),25.0f); continue; }
		if(distance2D(u.pos,v.center)>150.0f){ // straggler
			sendTo(state,v.side,u,CommandType.guardArea,v.center,40.0f);
			continue;
		}
		if(fight){
			// nothing in reach: go where the enemy is
			float best=noDistance;
			Vector3f position=v.center;
			foreach(ref e;v.enemies.data){
				if(e.ghost||!e.visible||e.flying&&u.range==0.0f&&!u.flying||distance2D(e.pos,anchor)>leash) continue;
				auto distance=distance2D(e.pos,u.pos);
				if(distance<best){ best=distance; position=e.pos; }
			}
			if(best>200.0f||distance2D(u.pos,anchor)>90.0f) position=defending?v.self.pos+15.0f*ai.directionToEnemy(v):v.center;
			sendTo(state,v.side,u,CommandType.advance,position,25.0f);
			continue;
		}
		if(ai.mode==WarlordMode.attack&&attackSite(v,u,state)) continue;
		if(isNaN(ai.marchPoint.x)) continue;
		auto position=ai.marchPoint+formationOffset(index++,u,ai.marchFacing);
		if(!state.pathFinder.unblocked(position,state)) position=ai.marchPoint;
		sendTo(state,v.side,u,ai.mode==WarlordMode.attack?CommandType.advance:CommandType.guardArea,position,12.0f);
	}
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
		if(e.ghost||!e.visible) continue;
		if(e.flying&&u.range==0.0f&&!u.flying) continue;
		if(distance2D(e.pos,anchor)>leash) continue;
		auto distance=distance2D(u.pos,e.pos);
		if(distance>max(reach+20.0f,focusRange)) continue;
		auto effect=u.range>0.0f?e.rangedResistance:min(e.meleeResistance,2.0f);
		auto score=priority(e,v.desecrating)*(0.3f+effect)/(1.0f+max(0.0f,distance-reach)/20.0f);
		if(e.id==u.orderTarget&&u.order==CommandType.attack) score*=1.4f;
		if(e.assigned>1.3f*e.health) score*=0.35f;
		if(score>best){ best=score; target=cast(int)i; }
	}
	if(target==-1) return false;
	auto e=&v.enemies[target];
	e.assigned+=3.0f*(u.range>0.0f?u.ranged*e.rangedResistance:u.melee*e.meleeResistance);
	if(u.order==CommandType.attack&&u.orderTarget==e.id) return true;
	giveOrder(state,v.side,u,CommandType.attack,unitTarget(*e));
	return true;
}

bool worthDestroying(ref WarlordSite s){ return s.enemy&&(s.manalith||s.shrine)&&s.health>0.0f&&!s.guardians; }

Vector3f attackGoal(B)(ref WarlordAI ai,ref WarlordView!B v,ObjectState!B state){
	if(!v.self.ghost&&distance2D(v.self.pos,v.center)>90.0f) return v.self.pos; // stay together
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
		giveOrder(state,v.side,u,CommandType.attack,centerTarget(s.component,state));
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
	if(remaining<35.0f){ // stay between the altar and the wizard
		ai.marchPoint=goal;
		return;
	}
	auto age=state.frame-ai.marchFrame;
	bool arrived=isNaN(ai.marchPoint.x)||distance2D(v.center,ai.marchPoint)<22.0f;
	if(age<30||!arrived&&age<4*updateFPS) return;
	bool gathered=v.numGathered>=0.7f*v.numFighters&&distance2D(v.self.pos,v.center)<gatherRange;
	if(!gathered&&!isNaN(ai.marchPoint.x)){
		if(!ai.holdFrame) ai.holdFrame=state.frame;
		if(state.frame-ai.holdFrame<12*updateFPS) return;
	}
	if(gathered) ai.holdFrame=0;
	else ai.holdFrame=state.frame;
	ai.marchFrame=state.frame;
	Array!Vector3f path;
	bool unreachable=false;
	state.findPath(path,unreachable,v.center,goal,10.0f);
	auto next=path.length?pointOnPath(path,v.center,marchStep):goal;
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
	foreach(ref u;v.own.data){
		if(!u.hoar||u.guardian) continue;
		auto i=index++;
		if(v.self.ghost){
			if(!isNaN(v.home.x)) sendTo(state,v.side,u,CommandType.move,v.home,20.0f);
			continue;
		}
		if(u.order==CommandType.guard&&u.orderTarget==v.self.id) continue;
		if(distance2D(u.pos,v.self.pos)<22.0f) continue;
		auto offset=Vector2f(7.0f*(i%3-1),-8.0f-6.0f*(i/3));
		giveOrder(state,v.side,u,CommandType.guard,unitTarget(v.self),offset);
	}
}

// ---- wizard ----

void walkTo(B)(ref WarlordView!B v,ObjectState!B state,Vector3f position,float tolerance=4.0f){
	sendTo(state,v.side,v.self,CommandType.move,position,tolerance);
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

// too many enemies for the wizard alone
bool outnumbered(B)(ref WarlordView!B v){ return v.localEnemy>loneRatio*v.self.strength; }

bool threatened(B)(ref WarlordView!B v,float range){
	foreach(ref e;v.enemies.data)
		if(!e.ghost&&e.visible&&!e.hoar&&!e.doctor&&distance2D(e.pos,v.self.pos)<range) return true;
	return false;
}

void moveWizard(B)(ref WarlordAI ai,ref WarlordView!B v,ObjectState!B state){
	bool near=v.combat;
	// 1. run when hurt
	if(near&&(v.self.health<runHealth*v.self.maxHealth||ai.mode==WarlordMode.retreat||v.numFighters==0&&v.outnumbered)&&v.threatened(100.0f)){
		v.walkTo(state,v.home,10.0f);
		return;
	}
	if(v.goHome){ v.walkTo(state,v.home,20.0f); return; }
	if(ai.teleportSite&&!near){ v.walkTo(state,v.self.pos,10.0f); return; }
	// 2. collect souls
	{
		float best=0.0f;
		Vector3f position;
		auto range=near?45.0f:ai.mode==WarlordMode.build?60.0f:v.self.mana>=1000.0f?richRange:soulRange;
		foreach(ref s;v.soulList.data){
			if(!s.blue) continue;
			auto distance=distance2D(s.pos,v.self.pos);
			if(distance>range) continue;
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
				float danger=0.0f;
				foreach(ref e;v.enemies.data){
					if(e.ghost||!e.visible||e.hoar||e.doctor) continue;
					danger+=e.strength*max(0.0f,1.0f-distance2D(e.pos,candidate)/70.0f);
				}
				float reach=0.0f;
				foreach(ref e;v.enemies.data) if(!e.ghost&&e.visible) reach=max(reach,min(1.0f,(90.0f-distance2D(e.pos,candidate))/45.0f)*min(1.0f,e.strength/200.0f));
				auto full=min(1.0f,v.self.mana/v.self.maxMana);
				auto score=manaPull*(1.0f-full)*v.manaRate(candidate)+spellPull*full*reach-0.3f*danger-0.5f*distance2D(candidate,v.self.pos)-0.5f*distance2D(candidate,v.center);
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
	if(!v.wizard.closestShrine||v.self.mana<800.0f+ai.manaReserve(v)) return result;
	auto range=v.self.mana>=1400.0f?richRange:convertRange;
	foreach(i,ref s;v.soulList.data){
		if(!s.convertible) continue;
		auto distance=distance2D(s.pos,v.self.pos);
		if(distance>range) continue;
		if(distance>100.0f&&v.enemyStrengthNear(s.pos,120.0f)>0.7f*v.localOwn) continue;
		if(v.enemyStrengthNear(s.pos,60.0f)>0.5f*v.localOwn) continue;
		auto value=s.number/(60.0f+distance);
		if(value>best){ best=value; result=cast(int)i; }
	}
	return result;
}

bool findErrand(B)(ref WarlordAI ai,ref WarlordView!B v,ObjectState!B state,ref Vector3f position){
	if(ai.mode!=WarlordMode.attack||state.frame<ai.errandBlockedFrame) return false;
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
	if(v.numManaliths==0&&ai.objective==WarlordObjective.fount&&!v.battle) return 810.0f; // the first manalith
	if(ai.besieging(v)&&v.pressure<=0.3f*v.localOwn) return 1000.0f; // the desecration
	return 0.0f;
}

void castSpells(B)(ref WarlordAI ai,ref WarlordView!B v,ObjectState!B state){
	auto mana=v.self.mana;
	SpellChoice!B choice;
	auto manaWeight=mana>1600.0f?fullManaWeight:mana>1200.0f?highManaWeight:mana>700.0f?middleManaWeight:1.0f; // (more than the maximum is lost)
	float cost(SacSpell!B spell){ return manaWeight*spell.manaCost+castTimeCost*(spell.castingTime(v.level)+2.5f); }
	int hoarTarget=min(maxManahoars,max(2,cast(int)(manahoarShare*v.totalSouls)));
	hoarTarget=min(hoarTarget,wantedManahoars+max(0,v.numManaliths-2));
	auto pressed=v.pressure>0.3f*v.localOwn;
	auto reserve=ai.manaReserve(v);
	float firstFount=noDistance;
	if(v.numManaliths==0&&!v.battle&&ai.objective==WarlordObjective.fount) foreach(ref s;v.sites.data) if(s.freeFount) firstFount=min(firstFount,distance2D(s.pos,v.self.pos));
	auto creature=v.bestCreature((pressed?mana:v.self.maxMana)-reserve,!pressed&&v.mainSouls>=minMainSouls&&ai.canRaid(v)&&v.raiderSouls<raiderShare*(v.armySouls+v.souls));
	foreach(entry;v.wizard.getSpells()){
		auto spell=entry.spell;
		if(entry.level>v.level||entry.cooldown>0.0f) continue;
		if(spell.manaCost>mana) continue;
		bool urgent=spell.tag==SpellTag.heal&&v.self.health<0.4f*v.self.maxHealth||spell.tag==SpellTag.teleport&&v.goHome||!!spell.tag.among(SpellTag.manalith,SpellTag.desecrate,SpellTag.manahoar);
		if(mana-spell.manaCost<reserve&&!urgent) continue;
		final switch(spell.type){
			case SpellType.creature:
				if(spell.soulCost>v.souls||v.numFighters+v.numHoars>=60) break;
				if(spell.tag==SpellTag.manahoar){
					if(pressed||v.numHoars>=hoarTarget) break;
					if(firstFount<200.0f&&firstFount>20.0f) break; // the manalith first
					choice.offer(v.numHoars<2?50.0f:20.0f,spell,OrderTarget.init);
					break;
				}
				if(!pressed&&firstFount<200.0f&&firstFount>20.0f) break;
				if(spell.tag!=creature) break;
				choice.offer(v.summonValue(spell)*sqrt(float(max(1,spell.soulCost)))/cost(spell),spell,OrderTarget.init);
				break;
			case SpellType.spell:
				ai.rateSpell(v,state,spell,cost(spell),choice);
				break;
			case SpellType.structure:
				if(v.combat&&(spell.tag==SpellTag.convert||spell.tag==SpellTag.manalith&&(v.battle&&v.numManaliths||v.pressure>0.7f*v.localOwn))) break;
				switch(spell.tag) with(SpellTag){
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
						if(mana<1300.0f||v.pressure>0.0f||v.armySouls<guardedArmy||v.numGuards>=v.armySouls/guardedArmy+(v.armySouls>=2*guardedArmy)) break;
						foreach(ref s;v.sites.data){
							if(!s.own||!s.manalith||s.guardians||distance2D(s.pos,v.self.pos)>45.0f) continue;
							float best=0.0f;
							int index=-1;
							foreach(i,ref u;v.own.data){
								if(!u.inArmy||u.souls>2||u.flying||u.range>0.0f||(u.pos-v.self.pos).length>38.0f) continue;
								auto value=u.health/u.meleeResistance;
								if(value>best){ best=value; index=cast(int)i; }
							}
							if(index!=-1) choice.offer(30.0f,spell,unitTarget(v.own[index]));
						}
						break;
					case desecrate:
						if(v.desecrating||!v.wizard.closestEnemyAltar) break;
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
	if(choice.spell) startCasting(v.self.id,choice.spell,choice.target,state);
}

// the own altar is being desecrated while the wizard is far away
bool goHome(B)(ref WarlordView!B v){
	return v.homeDesecrated&&!v.self.ghost&&v.homeAltar&&distance2D(v.self.pos,v.home)>150.0f;
}

float healValue(ref WarlordUnit u,float amount,bool combat){
	if(u.healBlocked||u.healing||u.sacrificed) return 0.0f;
	auto missing=u.maxHealth-u.health;
	if(missing<0.6f*min(amount,u.maxHealth)) return 0.0f;
	auto value=min(missing,amount)*(u.health<0.5f*u.maxHealth?1.3f:1.0f);
	return combat?value:0.7f*value;
}

void rateSpell(B)(ref WarlordAI ai,ref WarlordView!B v,ObjectState!B state,SacSpell!B spell,float cost,ref SpellChoice!B choice){
	switch(spell.tag) with(SpellTag){
		case heal:
			auto self=healValue(v.self,1000.0f,v.combat)*(v.self.health<0.4f*v.self.maxHealth?4.0f:1.5f);
			if(self>0.0f) choice.offer(self/cost,spell,unitTarget(v.self));
			foreach(ref u;v.own.data){
				if(u.hoar||distance2D(u.pos,v.self.pos)>spell.range-5.0f) continue;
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
				choice.offer(value/cost,spell,unitTarget(u));
			}
			return;
		case etherealForm,fireform,skinOfStone,airShield,protectiveSwarm:
			if(v.combat&&!v.self.shielded&&v.threatened(60.0f)&&v.self.health<0.75f*v.self.maxHealth) choice.offer(900.0f/cost,spell,OrderTarget.init);
			return;
		case animateDead:
			foreach(ref s;v.soulList.data){
				if(!s.own||!s.creature||!s.emerged||distance2D(s.pos,v.self.pos)>spell.range-3.0f) continue;
				choice.offer((v.combat?900.0f:700.0f)*s.number/cost,spell,OrderTarget(TargetType.soul,s.id,s.pos));
			}
			return;
		default: break;
	}
	auto use=spellUse(spell.tag);
	if(use.damage==0.0f||!v.combat) return;
	foreach(ref e;v.enemies.data){
		if(e.ghost||!e.visible||use.creaturesOnly&&e.wizard) continue;
		if((e.pos-v.self.pos).length>spell.range-3.0f) continue;
		float hit(ref WarlordUnit u,float resistance){
			auto damage=use.damage*resistance;
			auto value=min(damage,u.health+100.0f);
			if(u.wizard) value*=v.desecrating?2.5f:wizardDamage*(1.0f+max(0.0f,1.0f-u.health/1400.0f));
			else if(u.hoar) value*=0.7f;
			else if(u.doctor) value*=2.0f;
			else if(damage>=u.health) value+=250.0f*u.souls;
			return value;
		}
		auto value=hit(e,use.targets>1&&use.hurtsOwn?e.splashResistance:e.spellResistance);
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
char[4] bestCreature(B)(ref WarlordView!B v,float mana,bool raider){
	float best=0.0f;
	char[4] result="\0\0\0\0";
	foreach(entry;v.wizard.getSpells()){
		auto spell=entry.spell;
		if(spell.type!=SpellType.creature||spell.tag==SpellTag.manahoar||entry.level>v.level||spell.soulCost>v.souls) continue;
		if(spell.manaCost>min(mana,v.self.maxMana)||raider&&spell.soulCost>raiderSouls) continue;
		auto value=raider?raiderValue(spell):v.summonValue(spell);
		if(value>best){ best=value; result=spell.tag; }
	}
	return result;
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

// how much a new creature of this type is worth against the known enemies, for each soul
float summonValue(B)(ref WarlordView!B v,SacSpell!B spell){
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
	// what may still come
	against(1.0f,120.0f,0.0f,false,1300.0f,1.0f,0.9f);
	against(1.0f,0.0f,60.0f,false,1500.0f,4.0f,1.0f);
	against(0.5f,60.0f,30.0f,true,900.0f,1.0f,1.6f);
	auto value=stats.maxHealth*(total/weights)*(flying?flyingBonus:1.0f);
	int same=0;
	foreach(ref u;v.own.data) if(u.tag==spell.tag) same++;
	auto souls=max(1,so.numSouls);
	return value/(souls*(1.0f+0.12f*same*souls)); // (some variety)
}
