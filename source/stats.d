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
	float speedUpBonus=0.0f; // current running speed bonus (m/s), approaches runningSpeed·(speedUp-1)
	float speedUpBonusFlying=0.0f; // current flying speed bonus (m/s), approaches flyingSpeed·(speedUpFlying-1)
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
	bool desecrateCarried=false;
	bool desecrationVictim=false;
	bool isGuardian=false;
	int guardianBuilding=0; // building guarded by the guardian spell (original: creature +0x5c8)
	int numCharms=0;
	int poisonDamage=0;
	int poisonResistance=0;
	int poisonAccuracy=0;
	float poisonRegeneration=1.0f;
	int infectionCooldown=0;
	int numManaBlocks=0;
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
	float missingHealthBonus=0.0f; // taurock evasion / firefist and phoenix accuracy bonus, approaches missing hit points
	float lightningChargeRamp=0.0f; // original keeps the ramp when the charge runs out, resets it only on discharge
	@property bool slimed(){ return numSlimes!=0; }
	@property bool vined(){ return numVines!=0; }
	@property bool regenerationBlocked(){ return immobilized||ringsOfFire||slimed||vined; }
	@property bool manaBlocked(){ return numManaBlocks!=0; }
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
	auto speed=isFlying?stats.flyingSpeed+stats.effects.speedUpBonusFlying:stats.runningSpeed+stats.effects.speedUpBonus;
	auto effectFactor=(isFlying?1.0f:0.2f^^stats.effects.numSlimes)*0.8f^^stats.effects.numBlightMites*0.75f^^stats.effects.numStickyBombs*0.6f^^stats.effects.numRainFrogs*(stats.effects.lightningCharged?1.5f:1.0f)*(stats.effects.wailingWall?0.75f:1.0f)*(stats.effects.wallOfSpikes?0.5f:1.0f); // TODO: probably slowdowns should be interpolated too
	return speed*effectFactor;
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
