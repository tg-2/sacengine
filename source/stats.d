// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

struct CreatureStats{
	int flags;
	float health;
	float mana;
	int souls;
	float maxHealth;
	float regeneration;
	float drain;
	float maxMana;
	float runningSpeed;
	float flyingSpeed;
	float rangedAccuracy;
	float meleeAccuracy;
	float meleeEvasion;
	float meleeResistance;
	float directSpellResistance;
	float splashSpellResistance;
	float directRangedResistance;
	float splashRangedResistance;
	Effects effects;
}
enum OilStatus{
	none,
	oiled,
	ignited,
}
struct Effects{
	int numSpeedUps=0;
	float speedUp=1.0f; // target running speed factor of the active speed ups (product of fmul)
	float speedUpFlying=1.0f; // target flying speed factor (product of 1+0.5·(fmul-1))
	int speedUpUpdateFrame=-1;
	int speedUpFrame=-1;
	float healPerFrame=0.0f;
	int healTimer=-1;
	int stunCooldown=0;
	int freezeCooldown=0;
	int rangedCooldown=0;
	int abilityCooldown=0;
	int yellCooldown=0;
	int carrying=0;
	bool appearing=false;
	bool disappearing=false;
	bool stealth=false;
	bool lifeShield=false;
	int numDesecrations=0;
	float scriptedGhostMana=0.0f; // mana that triggers have given to the wizard while it was dying
	bool desecrateCarried=false;
	bool desecrationVictim=false;
	bool isGuardian=false;
	int guardianBuilding=0; // building guarded by the guardian spell (original: creature +0x5c8)
	int numCharms=0;
	int numPoisons=0; // 0 or 1, see poison
	int poisonResistance=0;
	int poisonAccuracy=0;
	bool petrified=false;
	bool skinOfStone=false;
	bool etherealForm=false;
	bool fireform=false;
	bool protectiveSwarm=false;
	bool airShield=false;
	int ignitionTime=-2;
	int buzzTime=-2;
	int antiGravityTime=-2;
	bool frozen=false;
	bool immobilizedOnGround=false; // frozen or petrified while standing on the ground, see immobilize
	bool ringsOfFire=false;
	int numSlimes=0;
	int numVines=0;
	int numBlightMites=0;
	int lightningChargeFrames=0;
	float devourRegenerationIncrement; // TODO: is this neeeded?
	int numBulks=0;
	float bulk=1.0f;
	int numStickyBombs=0;
	OilStatus oilStatus;
	int numRainFrogs=0;
	bool wailingWall=false;
	bool wallOfSpikes=false;
	int numBlindRages=0;
	int numHighlights=0;
	float ghostPhase=0.0f;
	float ghostValue=0.0f;
	bool ghost=false; // ghost effect cast by a trigger (creatures with the ghost passive always have it)
	// states set by triggers (original: +0x238 bits 0x20, 0x40)
	bool walking=false;
	bool collectsRedSouls=false;
	float[numInterpolatedStats] statOffsets=0.0f; // current stat - base stat, see InterpolatedStat
	float lightningChargeRamp=0.0f; // original keeps the ramp when the charge runs out, resets it only on discharge
	@property bool slimed(){ return numSlimes!=0; }
	@property bool vined(){ return numVines!=0; }
	@property bool regenerationBlocked(){ return ringsOfFire||slimed||vined; } // deviation: in the original, these do not block regeneration
	@property bool shielded(){
		return lifeShield||skinOfStone||etherealForm||fireform||protectiveSwarm||airShield;
	}
	@property bool ccProtected(){
		return shielded||petrified||frozen||ringsOfFire||slimed||vined;
	}
	@property bool stoneEffect(){ return petrified||skinOfStone; }
	@property bool immobilized(){ return petrified||frozen; }
	@property bool fixed(){ return vined; }
	@property bool healBlocked(){ return petrified||frozen||ringsOfFire||slimed||vined; } // TODO: add remaining effects
	@property bool shieldBlocked(){ return ringsOfFire||slimed||vined; }
	@property bool lightningCharged(){ return lightningChargeFrames!=0; }
	@property bool oiled(){ return oilStatus!=OilStatus.none; }
	@property void oiled(bool x){
		if(!x) oilStatus=OilStatus.none;
		else if(oilStatus==OilStatus.none) oilStatus=OilStatus.oiled;
	}
}
import dlib.math.portable: pi;

// original (0x45a670, end of the creature tick): every tick, effects change the target value of a stat, the current
// value approaches the target by 10 CRE8 units per tick, and the target is reset to the base value. The game uses
// the current values. Here, the targets are computed by targetStats (state.d) and Effects.statOffsets holds
// current - base (updateStatOffsets, state.d).
enum InterpolatedStat{
	meleeAccuracy,
	meleeEvasion,
	runningSpeed,
	flyingSpeed,
	regeneration,
	drain,
	rangedAccuracy,
	meleeResistance,
	directSpellResistance,
	splashSpellResistance,
	directRangedResistance,
	splashRangedResistance,
	sightRange,
	manaGainFactor,
}
enum numInterpolatedStats=InterpolatedStat.max+1;
// size of one CRE8 unit in the units of sacengine
static immutable float[numInterpolatedStats] interpolatedStatUnits=[
	1.0f,1.0f, // melee accuracy, melee evasion
	1e-2f,1e-2f, // running and flying speed: m/s
	1.0f/60.0f, // regeneration: CRE8 has hit points per minute, sacengine per second
	1e-3f, // drain
	1.0f, // ranged accuracy
	1e-3f,1e-3f,1e-3f,1e-3f,1e-3f, // resistances
	1e-1f, // sight range
	1e-3f, // mana gain factor
];
float currentStat(ref CreatureStats stats,InterpolatedStat stat,float base){
	import std.algorithm: max;
	return max(0.0f,base+stats.effects.statOffsets[stat]);
}
@property float currentMeleeAccuracy(ref CreatureStats stats){ return stats.currentStat(InterpolatedStat.meleeAccuracy,stats.meleeAccuracy); }
@property float currentMeleeEvasion(ref CreatureStats stats){ return stats.currentStat(InterpolatedStat.meleeEvasion,stats.meleeEvasion); }
@property float currentRunningSpeed(ref CreatureStats stats){ return stats.currentStat(InterpolatedStat.runningSpeed,stats.runningSpeed); }
@property float currentFlyingSpeed(ref CreatureStats stats){ return stats.currentStat(InterpolatedStat.flyingSpeed,stats.flyingSpeed); }
@property float currentRegeneration(ref CreatureStats stats){ return stats.currentStat(InterpolatedStat.regeneration,stats.regeneration); }
@property float currentDrain(ref CreatureStats stats){ return stats.currentStat(InterpolatedStat.drain,stats.drain); }
@property float currentRangedAccuracy(ref CreatureStats stats){ return stats.currentStat(InterpolatedStat.rangedAccuracy,stats.rangedAccuracy); }
@property float currentMeleeResistance(ref CreatureStats stats){ return stats.currentStat(InterpolatedStat.meleeResistance,stats.meleeResistance); }
@property float currentDirectSpellResistance(ref CreatureStats stats){ return stats.currentStat(InterpolatedStat.directSpellResistance,stats.directSpellResistance); }
@property float currentSplashSpellResistance(ref CreatureStats stats){ return stats.currentStat(InterpolatedStat.splashSpellResistance,stats.splashSpellResistance); }
@property float currentDirectRangedResistance(ref CreatureStats stats){ return stats.currentStat(InterpolatedStat.directRangedResistance,stats.directRangedResistance); }
@property float currentSplashRangedResistance(ref CreatureStats stats){ return stats.currentStat(InterpolatedStat.splashRangedResistance,stats.splashRangedResistance); }

@property float rotationSpeed(ref CreatureStats stats,bool isFlying){ // in radians per second
	if(isFlying) return 127.0f*pi!float/192.0f;
	return pi!float;
}
@property float rotationAcceleration(ref CreatureStats stats,bool isFlying){ // in radians per second squared
	if(isFlying) return 3.0f*pi!float;
	return 6.0f*pi!float; // (not used)
}
@property float pitchingSpeed(ref CreatureStats stats){ // in radians per second
	return 127.0f*pi!float/256.0f;
}
@property float pitchLowerLimit(ref CreatureStats stats){
	return -0.75f;
}
@property float pitchUpperLimit(ref CreatureStats stats){
	return 0.75f;
}
@property float movementSpeed(ref CreatureStats stats,bool isFlying){ // in meters per second
	// effects change the target speeds, the current speeds approach them (targetStats and updateStatOffsets in state.d)
	return isFlying?stats.currentFlyingSpeed:stats.currentRunningSpeed;
}
@property float movementAcceleration(ref CreatureStats stats,bool isFlying){
	if(isFlying) return 0.45f*60.0f; // TODO: ok?
	return 3.0f*stats.movementSpeed(false);
}
@property float movementDeceleration(ref CreatureStats stats,bool isFlying){
	if(isFlying) return 0.6f*60.0f; // TODO: ok?
	return 6.0f*stats.movementSpeed(false);
}
@property float maxDownwardSpeedFactor(ref CreatureStats stats){
	return 2.0f;
}
@property float upwardFlyingSpeedFactor(ref CreatureStats stats){
	return 0.5f;
}
@property float downwardFlyingSpeedFactor(ref CreatureStats stats){
	return 2.0f;
}
@property float fallingAcceleration(ref CreatureStats stats){
	return 9.81f;
}
@property float landingSpeed(ref CreatureStats stats){
	return 0.5f*stats.movementSpeed(true);
}
@property float downwardHoverSpeed(ref CreatureStats stats){
	return 3.0f;
}
@property float upwardHoverSpeed(ref CreatureStats stats){
	return 3.0f;
}
@property float flyingHeight(ref CreatureStats stats){
	return 4.5f;
}

@property float takeoffSpeed(ref CreatureStats stats){
	return stats.movementSpeed(true);
}
@property float collisionFixupSpeed(ref CreatureStats stats){
	return 5.0f;
}

@property float reviveTime(ref CreatureStats stats){
	return 5.0f;
}
@property float reviveHeight(ref CreatureStats stats){
	return 2.0f;
}
