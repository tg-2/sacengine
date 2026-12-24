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
	build,   // near the own altar: manaliths, manahoars, army
	attack,  // the army and the wizard go to the enemy altar
	retreat, // back to the own altar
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
	soulRange=120.0f,          // and for blue ones in this range
	richRange=250.0f,          // the same if there is plenty of mana
	// attack
	armyShare=0.75f,           // attack when this share of the souls is in the army
	minArmySouls=5,            // and it has at least this many souls (or the enemy is weak)
	attackMana=750.0f,         // and the wizard has this much mana
	retreatRatio=0.45f,        // retreat when the own forces are weaker than this, relative to the enemies nearby
	marchStep=45.0f,
	siteRange=80.0f,           // enemy manaliths and shrines in this range of the army are destroyed
	siegeRange=250.0f,         // near the enemy altar: save mana for the desecration
	huntDelay=25,              // seconds after which a wizard who survives the desecration is hunted
	// battle
	focusRange=80.0f,          // creatures pick their targets in this range
	guardRange=120.0f,         // before the attack the army fights in this range of the wizard
	wizardDistance=22.0f,      // of the wizard behind the army
	manaPull=0.5f,             // how much the wizard prefers places with mana
	castTimeCost=100.0f,       // mana that a second of casting is worth
	fullManaWeight=0.1f,       // weight of the mana cost of spells while the mana is nearly full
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
	int souls=0;
	bool wizard, hoar, doctor, guardian, flying, visible, ghost, healing, healBlocked, shielded, sacrificed;
	CommandType order;
	int orderTarget=0;
	Vector3f orderPosition;
	float assigned=0.0f; // expected damage from creatures already ordered to attack it
	@property bool fighter(){ return !hoar&&!doctor&&!wizard; }
}
struct WarlordSite{
	int id=0, component=0; // building id, static object id
	int side=-1;
	Vector3f pos;
	bool own, enemy;
	bool freeFount, manalith, shrine, altar;
	int guardians=0;
	float health=0.0f;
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
	int numHoars=0, numManaliths=0, armySouls=0;
	Vector3f home; // own altar
	int homeAltar=0;
	Vector3f center; // of the army
	int numFighters=0, numGathered=0;
	float ownStrength=0.0f, enemyStrength=0.0f; // of all known units
	float localOwn=0.0f, localEnemy=0.0f; // near the army
	float pressure=0.0f; // strength of the enemies that can reach the wizard soon
	bool combat=false;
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
	u.sacrificed=cs.effects.desecrateCarried||cs.effects.desecrationVictim;
	u.order=o.creatureAI.order.command;
	u.orderTarget=o.creatureAI.order.target.id;
	u.orderPosition=o.creatureAI.order.target.position;
	if(u.wizard) u.strength=sqrt(100.0f*max(u.health,0.0f))*(0.4f+0.6f*u.mana/max(1.0f,u.maxMana));
	else if(!u.hoar&&!u.doctor) u.strength=unitStrength(u.melee,u.ranged,u.range,max(u.health,0.0f));
	return u;
}

void collect(B)(ref WarlordView!B v,ObjectState!B state,int side){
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
				if(!u.guardian) v.armySouls+=u.souls;
				v.ownStrength+=u.strength;
			}
			v.own~=u;
		}else if(state.getStance(v.side,o.side)==Stance.enemy){
			if(!mode.isAlive&&!(o.isWizard&&!o.isDead)) return;
			if(!isRemembered(state,v.side,o.id)) return;
			auto u=describeUnit(o,v.side,state);
			if(u.strength<20.0f&&!u.wizard&&!u.hoar&&!u.doctor) return; // peasants
			if(!u.ghost) v.enemyStrength+=u.strength;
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
	v.findArmy();
}

// the army is the largest group near the wizard (or anywhere, while the wizard is a ghost)
void findArmy(B)(ref WarlordView!B v){
	bool near(ref WarlordUnit u,Vector3f center,float range){ return u.fighter&&!u.guardian&&!u.sacrificed&&distance2D(u.pos,center)<=range; }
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
		if(u.fighter&&!u.guardian&&!u.sacrificed) v.numFighters++;
		if(!near(u,center,150.0f)) continue;
		v.localOwn+=u.strength;
		if(near(u,center,50.0f)) v.numGathered++;
	}
	if(!v.self.ghost&&distance2D(v.self.pos,center)<150.0f) v.localOwn+=v.self.strength;
	foreach(ref e;v.enemies.data){
		if(e.ghost) continue;
		auto distance=min(distance2D(e.pos,center),distance2D(e.pos,v.self.pos));
		if(distance<200.0f) v.localEnemy+=e.strength;
		if(distance<130.0f&&e.visible&&!e.hoar) v.combat=true;
		if(e.visible&&!e.hoar&&!e.doctor&&distance2D(e.pos,v.self.pos)<(e.wizard?50.0f:55.0f+0.5f*e.range)) v.pressure+=(e.wizard?0.5f:1.0f)*e.strength;
	}
}

float enemyStrengthNear(B)(ref WarlordView!B v,Vector3f pos,float range){
	float result=0.0f;
	foreach(ref e;v.enemies.data)
		if(!e.ghost&&distance2D(e.pos,pos)<range+min(e.range,60.0f)) result+=e.strength;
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
	v.collect(state,side);
	if(!v.present) return;
	ai.chooseMode(v,state);
	if(v.self.ghost) ai.guideGhost(v,state);
	else{
		if(v.canAct) ai.castSpells(v,state);
		ai.moveWizard(v,state);
	}
	ai.commandManahoars(v,state);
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
	bool ready=v.armySouls>=armyShare*max(1,v.armySouls+v.souls)&&v.numFighters>0;
	if(v.armySouls<minArmySouls&&v.ownStrength+v.self.strength<1.5f*v.enemyStrength+300.0f) ready=false;
	final switch(ai.mode) with(WarlordMode){
		case build:
			if(v.self.ghost||!altar) break;
			if(v.homeDesecrated) break;
			if(v.combat&&distance2D(v.self.pos,v.home)<250.0f) break;
			if(ready&&v.numManaliths>=1&&(v.numManaliths>=wantedManaliths||state.frame-ai.modeFrame>90*updateFPS)&&v.self.mana>=attackMana
			   &&(numAltars==1||v.ownStrength+v.self.strength>0.7f*resistance)) // (several enemies: they also weaken each other)
				ai.setMode(attack,state.frame);
			break;
		case attack:
			if(v.homeDesecrated&&!v.desecrating){ ai.setMode(build,state.frame); break; } // (see goHome)
			if(v.self.ghost||!altar||v.numFighters==0&&!v.desecrating){ ai.setMode(retreat,state.frame); break; }
			if(v.localEnemy>200.0f&&v.localOwn<retreatRatio*v.localEnemy){ ai.setMode(retreat,state.frame); break; }
			break;
		case retreat:
			if(v.self.ghost) break;
			if(distance2D(v.self.pos,v.home)<120.0f||!v.combat&&state.frame-ai.modeFrame>20*updateFPS) ai.setMode(build,state.frame);
			break;
	}
}

// ---- army ----

float priority(ref WarlordUnit e,bool desecrating){
	if(e.doctor) return 0.35f;
	if(e.hoar) return 0.05f;
	if(e.wizard) return (desecrating?0.25f:0.05f)+(e.health<700.0f?0.1f:0.0f);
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
	auto anchor=defending?v.self.pos:v.center;
	auto leash=defending?guardRange:300.0f;
	foreach(ref u;v.own.data){
		if(!u.fighter||u.guardian||u.sacrificed) continue;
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
	bool gathered=v.numGathered>=0.7f*v.numFighters&&distance2D(v.self.pos,v.center)<70.0f;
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

// nothing left to fight with: collect and convert souls everywhere
bool scavenging(B)(ref WarlordAI ai,ref WarlordView!B v){
	return ai.mode==WarlordMode.build&&v.numManaliths>0&&v.souls<=1&&v.armySouls<minArmySouls&&!v.homeDesecrated;
}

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

bool threatened(B)(ref WarlordView!B v,float range){
	foreach(ref e;v.enemies.data)
		if(!e.ghost&&e.visible&&!e.hoar&&!e.doctor&&distance2D(e.pos,v.self.pos)<range) return true;
	return false;
}

void moveWizard(B)(ref WarlordAI ai,ref WarlordView!B v,ObjectState!B state){
	bool near=v.combat;
	// 1. run when hurt
	if(near&&(v.self.health<0.35f*v.self.maxHealth||ai.mode==WarlordMode.retreat||v.numFighters==0)&&v.threatened(100.0f)){
		v.walkTo(state,v.home,10.0f);
		return;
	}
	if(v.goHome){ v.walkTo(state,v.home,20.0f); return; }
	// 2. collect souls
	{
		float best=0.0f;
		Vector3f position;
		auto scavenging=ai.scavenging(v)&&v.self.mana>=700.0f;
		auto range=near?45.0f:scavenging?1500.0f:ai.mode==WarlordMode.build?700.0f:v.self.mana>=1000.0f?richRange:soulRange;
		foreach(ref s;v.soulList.data){
			if(!s.blue) continue;
			auto distance=distance2D(s.pos,v.self.pos);
			if(distance>range) continue;
			if(ai.mode==WarlordMode.build&&!scavenging&&distance>soulRange&&!v.closerToHome(ai,s.pos)) continue;
			if(scavenging&&distance>100.0f&&v.enemyStrengthNear(s.pos,120.0f)>0.7f*v.localOwn) continue;
			if(distance>25.0f||near){
				auto danger=v.enemyStrengthNear(s.pos,30.0f);
				if(danger>(near?0.35f:0.6f)*v.localOwn) continue;
			}
			auto value=s.number/(30.0f+distance);
			if(ai.mode==WarlordMode.build&&distance>150.0f&&v.numManaliths==0) continue;
			if(value>best){ best=value; position=s.pos; }
		}
		if(best>0.0f){ v.walkTo(state,position,1.0f); return; }
	}
	if(near&&ai.mode==WarlordMode.build){ // stay where the mana is
		Vector3f spot;
		if(ai.findErrand(v,state,spot)||v.manaSpot(state,v.home,400.0f,spot)){
			v.walkTo(state,spot,6.0f);
			return;
		}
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
				auto score=manaPull*v.manaRate(candidate)-0.3f*danger-0.5f*distance2D(candidate,v.self.pos)-0.5f*distance2D(candidate,v.center);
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
	return ai.mode==WarlordMode.attack&&!v.desecrating&&v.localOwn>1.5f*v.localEnemy&&ai.distanceToTarget(v,v.self.pos)<siegeRange;
}
// the wizard has to recover mana before the attack goes on
bool needsMana(B)(ref WarlordAI ai,ref WarlordView!B v){
	if(v.combat||v.localOwn<1.3f*v.localEnemy) return false;
	return ai.besieging(v)&&v.self.mana<1020.0f;
}

bool closerToHome(B)(ref WarlordView!B v,ref WarlordAI ai,Vector3f position){
	auto home=distance2D(position,v.home);
	foreach(ref s;v.sites.data) if(s.altar&&s.enemy&&distance2D(position,s.pos)<1.1f*home) return false;
	return true;
}

int bestFount(B)(ref WarlordAI ai,ref WarlordView!B v){ // index of the manafount to build on next, or -1
	float best=noDistance;
	int result=-1;
	foreach(i,ref s;v.sites.data){
		if(!s.freeFount) continue;
		auto distance=distance2D(s.pos,v.self.pos);
		if(ai.mode==WarlordMode.build){
			if(v.numManaliths>=wantedManaliths&&distance>60.0f) continue;
			if(!v.closerToHome(ai,s.pos)) continue;
			if(v.numManaliths&&distance2D(s.pos,v.home)>700.0f) continue;
		}else if(distance>120.0f) continue;
		if(v.enemyStrengthNear(s.pos,60.0f)>0.5f*v.localOwn) continue;
		if(v.numManaliths==0) distance+=distance2D(s.pos,v.home);
		if(distance<best){ best=distance; result=cast(int)i; }
	}
	return result;
}

int bestConversion(B)(ref WarlordAI ai,ref WarlordView!B v){
	float best=0.0f;
	int result=-1;
	if(!v.wizard.closestShrine||v.self.mana<800.0f+ai.manaReserve(v)) return result;
	auto range=ai.scavenging(v)?900.0f:v.self.mana>=1400.0f?richRange:convertRange;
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
	if(ai.mode==WarlordMode.retreat||state.frame<ai.errandBlockedFrame) return false;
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
		auto fount=ai.bestFount(v);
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
	if(v.numManaliths==0&&ai.mode==WarlordMode.build&&v.pressure<=1.2f*v.localOwn) return 810.0f; // the first manalith
	if(ai.besieging(v)&&v.pressure<=0.3f*v.localOwn) return 1000.0f; // the desecration
	return 0.0f;
}

void castSpells(B)(ref WarlordAI ai,ref WarlordView!B v,ObjectState!B state){
	auto mana=v.self.mana;
	SpellChoice!B choice;
	auto manaWeight=mana>1600.0f?fullManaWeight:mana>1200.0f?0.35f:mana>700.0f?0.7f:1.0f; // (more than the maximum is lost)
	float cost(SacSpell!B spell){ return manaWeight*spell.manaCost+castTimeCost*(spell.castingTime(v.level)+2.5f); }
	int hoarTarget=min(maxManahoars,max(2,cast(int)(manahoarShare*v.totalSouls)));
	hoarTarget=min(hoarTarget,wantedManahoars+max(0,v.numManaliths-2));
	auto pressed=v.pressure>0.3f*v.localOwn;
	auto reserve=ai.manaReserve(v);
	float firstFount=noDistance;
	if(v.numManaliths==0) foreach(ref s;v.sites.data) if(s.freeFount) firstFount=min(firstFount,distance2D(s.pos,v.self.pos));
	auto creature=v.bestCreature(pressed?mana-reserve:noDistance);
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
				if(v.combat&&(spell.tag==SpellTag.convert||spell.tag==SpellTag.manalith&&v.pressure>0.7f*v.localOwn)) break;
				switch(spell.tag) with(SpellTag){
					case manalith:
						foreach(ref s;v.sites.data){
							if(!s.freeFount||distance2D(s.pos,v.self.pos)>19.0f) continue;
							choice.offer(100.0f,spell,centerTarget(s.component,state));
						}
						break;
					case convert:
						auto index=ai.bestConversion(v);
						if(index==-1||!v.soulList[index].emerged) break;
						auto s=&v.soulList[index];
						if(distance2D(s.pos,v.self.pos)>19.0f) break;
						choice.offer(60.0f,spell,OrderTarget(TargetType.soul,s.id,s.pos));
						break;
					case teleport:
						if(v.goHome&&v.pressure<1.5f*v.localOwn) choice.offer(1000.0f,spell,centerTarget(v.homeAltar,state));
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
			if(u.wizard) value*=v.desecrating?2.5f:0.8f;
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
char[4] bestCreature(B)(ref WarlordView!B v,float mana){
	float best=0.0f;
	char[4] result="\0\0\0\0";
	foreach(entry;v.wizard.getSpells()){
		auto spell=entry.spell;
		if(spell.type!=SpellType.creature||spell.tag==SpellTag.manahoar||entry.level>v.level||spell.soulCost>v.souls) continue;
		if(spell.manaCost>min(mana,v.self.maxMana)) continue;
		auto value=v.summonValue(spell);
		if(value>best){ best=value; result=spell.tag; }
	}
	return result;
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
