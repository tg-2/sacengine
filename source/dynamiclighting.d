// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// Rendering-only dynamic lights. No simulation state is modified.
module dynamiclighting;

import dagon;
import core.time : MonoTime;
import dlib.math.portable;
import dlib.math.quaternion;
import std.algorithm : min, max;
import std.meta : AliasSeq;
import nttData : SpellTag;
import sacobject, state;
import beaconvisuals : beaconTarget, beaconLightRange;
import ntts : God, Flags;
import util;

struct DynamicLighting {
    private util.Array!LightSource pool;
    enum maxLights = 72;
    private enum float castPower = 0.18f;
    private enum float castRadius = 16.0f;
    private enum int lightsPerRift = 4;
    private enum int riftBudget = 8;
    private enum float mergeDistance = 18.0f;
    enum float lightningMultiplier = 10.0f;
    enum float fadeStart = 100.0f;
    enum float fadeEnd = 200.0f;
    private size_t used;
    enum float lightFadeSeconds = 1.0f;

    // Local render history, independent of simulation time and state.
    private enum LightKind : long {
        fountain, manalith, shrine, wrath, fireball, dragonfire, volcano,
        fireform, etherealForm, speedUp, healingAura,
        breathCaster, breathTarget, manahoar, ghost,
        revival, soul, firewall, rings, deathPortal
    }
    private struct FadeRecord {
        long[5] key;
        Vector3f pos, color;
        float energy, radius, inner, level;
        MonoTime lastSeen;
        bool fading;
        bool matched;
    }
    private FadeRecord[maxLights] history;
    private size_t historyCount;

    // Per-frame lookup tables. They are cleared every frame but keep their
    // storage, so update does not allocate on the GC heap (the GC is disabled
    // while the game runs, built-in associative arrays would leak).
    private HashSet!int revivalTargets, animateDeadTargets, healTargets;
    private HashMap!(int,God) castingGods;
    private HashMap!(int,float) manahoarRates, carryScales;
    private HashSet!(long[4]) occupied;

	// Use the distance to the light volume, not just its center.
	// Squared distances avoid a square root for every candidate.
	float distanceFade(SceneType)(Vector3f pos, float radius, SceneType scene) {
		auto cameraPos = scene.camera.position;
		auto d = pos - cameraPos;
		float d2 = d.x*d.x + d.y*d.y + d.z*d.z;
		float near = fadeStart + radius;
		float far = fadeEnd + radius;
		if (d2 >= far*far) return 0.0f;
		if (d2 <= near*near) return 1.0f;
		float t = (d2-near*near)/(far*far-near*near);
		return 1.0f-t*t*(3.0f-2.0f*t);
	}


	bool emit(SceneType,StateType)(Vector3f pos, Vector3f color, float energy, float radius, SceneType scene, StateType st, float inner = -1.0f) {
		if (used >= maxLights || energy <= 0.0f) return false;
		energy *= distanceFade(pos, radius, scene);
		if (energy <= 0.0f) return false;
		if (used == pool.length)
			pool ~= scene.createLight(Vector3f(0,0,0), Color4f(0,0,0,1), 0.0f, 0.01f);
		auto light = pool[used++];
		light.position = pos;
		light.color = color;
		// Only the existing lightning beams and their particles use the old shader.
        light.innerRange = inner;
        light.energy = inner < 0 ? energy * lightningMultiplier : energy;
		light.radius = radius;
		return true;
	}

    // Retain hue while matching the linear luminance used by the light pass.
    // Limit saturation so the weakest channel never becomes negative.
    private static Vector3f teamLight(Vector3f rgb, int side) {
        float y = 0.27f*rgb.x + 0.67f*rgb.y + 0.06f*rgb.z;
        enum target = 0.36f;
        float saturation = min(0.85f,target/max(y,0.0001f));
        float base = max(0.0f,target-saturation*y);
        auto tint = Vector3f(base,base,base) + rgb*saturation;
        return side == 31 ? tint*0.5f : tint;
    }

    // turns all lights off (dynamic lights disabled in Engine Options; update is no longer called)
    void clear() {
        foreach (light; pool.data) {
            light.energy = 0.0f;
            light.radius = 0.01f;
        }
        used = 0;
        historyCount = 0;
    }

    void update(B, SceneType)(SceneType scene) {
        used = 0;
        scope(exit) {
            foreach (light; pool.data[used .. pool.length]) {
                light.energy = 0.0f;
                light.radius = 0.01f;
            }
        }
        if (!scene.lightManager) { historyCount = 0; return; }
        if (!scene.state || !scene.state.current) { historyCount = 0; return; }
		auto st = scene.state.current;
        auto objects = &st.obj.opaqueObjects;
		auto effects = &objects.effects;
        auto now = MonoTime.currTime;
        FadeRecord[maxLights] nextHistory;
        size_t nextCount = 0;
        foreach (ref record; history[0 .. historyCount]) record.matched = false;

        float secondsSince(MonoTime stamp) {
            return max(0.0f, cast(float)(now - stamp).total!"usecs" / 1_000_000.0f);
        }
        float smooth(float t) {
            t = max(0.0f, min(1.0f, t));
            return t*t*(3.0f-2.0f*t);
        }
        void emitPersistent(long[5] key, Vector3f pos, Vector3f color,
                            float energy, float radius) {
            auto kind = cast(LightKind)key[0];
            float inner = (kind == LightKind.fountain || kind == LightKind.manalith) ? 5.0f : (kind == LightKind.volcano ? 20.0f : 1.0f);
            // Do not lose short-lived projectiles to a one-second fade-in.
            float level = (kind == LightKind.wrath || kind == LightKind.fireball ||
                           kind == LightKind.dragonfire || kind == LightKind.soul) ? 1.0f : 0.0f;
            float targetEnergy = energy;
            // A logical source can appear in more than one effect record.
            foreach (ref current; nextHistory[0 .. nextCount])
                if (current.key == key) return;
            foreach (ref old; history[0 .. historyCount]) {
                if (old.key != key) continue;
                old.matched = true;
                float dt = secondsSince(old.lastSeen);
                if (key[0] == cast(long)LightKind.manahoar && !old.fading) {
                    // Smooth changes in available mana at one full single-manalith intensity per second.
                    float step = 0.3f*dt;
                    energy = max(old.energy-step,min(old.energy+step,targetEnergy));
                }
                level = old.fading ? old.level*max(0.0f,1.0f-dt/lightFadeSeconds)
                                   : min(1.0f,old.level+dt/lightFadeSeconds);
                break;
            }
            if (used >= maxLights || nextCount >= maxLights || distanceFade(pos,radius,scene) <= 0.0f) return;
            float gain = smooth(level);
            if (gain > 0.0f && !emit(pos,color,energy*gain,radius,scene,st,inner)) return;
            FadeRecord record;
            record.key = key;
            record.pos = pos;
            record.color = color;
            record.energy = energy;
            record.radius = radius;
            record.inner = inner;
            record.level = level;
            record.lastSeen = now;
            nextHistory[nextCount++] = record;
        }
        enum orange = Vector3f(1,0.5f,0);
        enum yellow = Vector3f(1,1,0);
        enum purple = Vector3f(0.9f,0,1);
        enum white = Vector3f(1,1,1);
        enum green = Vector3f(0,1,0);
        enum blue = Vector3f(0,0.5f,1);
        enum lift = Vector3f(0,0,1.5f);
        void persistent(LightKind kind, long id, long instance, Vector3f pos,
                        Vector3f color, float energy, float radius) {
            emitPersistent([cast(long)kind,id,instance,0L,0L],pos,color,energy,radius);
        }
        void attached(LightKind kind, int id, Vector3f color, float energy, float radius) {
            if (!st.isValidTarget(id,TargetType.creature)) return;
            auto pos = st.movingObjectReadById!((ref o,j) => o.positions[j], () => Vector3f.init)(id);
            if (st.fogOfWar3d && scene.renderSide >= 0 && scene.renderSide < 32 &&
                !st.positionVisibleToSide(scene.renderSide,pos)) return;
            persistent(kind,id,0,pos+lift,color,energy,radius);
        }
        void beam(Vector3f a, Vector3f b, Vector3f color, float energy, float radius) {
	        foreach (i; 0..3) emit(a+(b-a)*(i/2.0f), color, energy, radius, scene, st);
        }

        // Explicit effect lights: independent of particle generation.
        foreach (ref e; effects.lightnings.data) {
            auto a = e.start.center(st), b = e.end.center(st);
            auto end = min(1.0f,e.frame/12.0f);
            auto start = max(0.0f,(e.frame-52)/12.0f);
            beam(a+(b-a)*start,a+(b-a)*end,white,6,45);
        }
        foreach (ref e; effects.chainLightnings.data)
            beam(e.last.center(st),e.current.center(st),white,4,35);
        foreach (ref e; effects.wraths.data)
	        persistent(LightKind.wrath,e.wizard,e.particleEmitter,e.position+lift,white,1,25);
        foreach (ref e; effects.fireballs.data)
	        persistent(LightKind.fireball,e.wizard,e.particleEmitter,e.position,orange,1,25);
        // The casting record passes its projectile and trail handle into flight.
        foreach(ref castEffect;effects.dragonfireCastings.data){
            auto e=&castEffect.dragonfire;
            if(e.particleEmitter2) persistent(LightKind.dragonfire,e.wizard,e.particleEmitter2,
                e.position,orange,min(1.0f,e.scale),75);
        }
        foreach(ref e;effects.dragonfires.data)
            persistent(LightKind.dragonfire,e.wizard,e.particleEmitter2,e.position,orange,min(1.0f,e.scale),75);
        foreach(ref e;effects.volcanos.data){
            if(e.frame<e.volcanoFrame) continue;
            auto pos=e.position;
            pos.z=st.getHeight(pos)+60.0f;
            // Presentation-only flicker in the reference default 0.8..1 band.
            uint noise=(cast(uint)e.frame*1664525u+cast(uint)e.wizard)*2654435761u;
            float intensity=(0.8f+0.2f*(noise>>16)/65535.0f);
            emitPersistent([cast(long)LightKind.volcano,e.wizard,e.volcanoFrame,cast(long)e.position.x,cast(long)e.position.y],pos,orange,intensity,200);
        }

        foreach (ref e; effects.fireforms.data) attached(LightKind.fireform,e.target,orange,1,25);
        foreach (ref e; effects.etherealForms.data) attached(LightKind.etherealForm,e.target,yellow,1,50);
        // Run Away uses the same SpeedUp effect in SacEngine.
        foreach (ref e; effects.speedUps.data) attached(LightKind.speedUp,e.creature,green,1,25);
        foreach (ref e; effects.healingAuras.data) attached(LightKind.healingAura,e.target,yellow,1,50);
        // Heal is neutral. Resolve it once per visible recipient below.
        healTargets.clear();
        foreach (ref e; effects.heals.data) healTargets.insert(e.creature);
        foreach (ref e; effects.healCastings.data)
            if (e.creature != e.manaDrain.wizard) healTargets.insert(e.creature);
        // Additional non-bolt sources. Use the existing effect lifetime and anchors.
        foreach (ref e; effects.firewalls.data) {
            uint noise=(cast(uint)st.frame*1664525u+cast(uint)e.wizard)*2654435761u;
            persistent(LightKind.firewall,e.wizard,0,e.center+lift,orange,0.3f+0.7f*(noise>>16)/65535.0f,100);
        }
        foreach (ref e; effects.ringsOfFires.data) attached(LightKind.rings,e.creature,orange,1,25);
        foreach (ref e; effects.deaths.data)
            if (e.frame < e.numEmergingFrames)
                persistent(LightKind.deathPortal,e.wizard,0,e.position,purple,0.5f,75);

        // These already have a simulation animation envelope. Do not retain a
        // second fading copy, or key multiple simultaneous impacts by caster.
        void transientLight(Vector3f pos, Vector3f color, float power, float outer, float inner=1.0f) {
            if (!(power > 0) || !(outer > inner) || pos.x != pos.x || pos.y != pos.y || pos.z != pos.z) return;
            if (st.fogOfWar3d && scene.renderSide >= 0 && scene.renderSide < 32 &&
                !st.positionVisibleToSide(scene.renderSide,pos)) return;
            emit(pos,color,power,outer,scene,st,inner);
        }
        foreach (ref e; effects.bombardFires.data)
            transientLight(e.position+lift,yellow,1,15);
        foreach (ref e; effects.hellmouthProjectiles.data)
            transientLight(e.position,purple,0.25f,30);
        foreach (ref e; effects.rangerProjectiles.data)
            transientLight(e.position,orange,1,25);
        foreach (ref e; effects.fireballCastings.data) if (e.frame > 0)
            transientLight(e.fireball.position,orange,1,25);
        foreach (side,ref list; objects.highlights.highlights.data)
            foreach (ref h; list.data)
                if (h.triggerBeacon || cast(int)side == scene.renderSide)
                    transientLight(beaconTarget(h.targetPosition),white,min(1.0f,h.scale),beaconLightRange); // (0x453dde)
        alias Bounds = Vector3f[2];
        foreach (ref e; effects.fires.data) if (st.isValidTarget(e.target,TargetType.creature)) {
            auto box = st.movingObjectReadById!((ref o,j) => o.hitbox(j), () => Bounds.init)(e.target);
            transientLight((box[0]+box[1])*0.5f,orange,1,5*(box[1]-box[0]).length,0);
        }
        foreach (ref e; effects.volcanoLavaBalls.data) if (e.scale > 0)
            transientLight(e.position,orange,1,25);
        foreach (ref e; effects.explosions.data) {
            // SacEngine draws two shells for each explosion, with maxima 30 and 5.
            if (e.maxScale < 30) continue;
            float t = min(1.0f,max(0.0f,e.scale/e.maxScale));
            transientLight(e.position,orange,1.0f-t,75,0);
        }
        foreach (ref e; effects.explosionCastings.data)
            foreach (ref orb; e.effects[0..e.count]) if (orb.scale > 0)
                transientLight(orb.position,yellow,sqrt(orb.scale),25);
        void vortexLight(ref RedVortex v) {
            transientLight(v.position,Vector3f(1,0,0),v.scale,5+45*v.scale,5);
        }
        foreach (ref e; effects.sacDocCastings.data) vortexLight(e.vortex);
        foreach (ref e; effects.rituals.data) {
            vortexLight(e.vortex);
            // The bolt above the victim (0x4480a0, light 0x435819): white, range 1 to 100, at the end of the bolt.
            if (!e.visualsStarted) continue;
            auto part = e.victimBolt.visiblePart(e.frame,6,10);
            if (part.x < part.y)
                transientLight(e.victimCenter+Vector3f(0,0,30.0f*part.y),white,1.0f-part.x,100);
        }
        // Breath of Life is the explicit ranged revival effect. No Animate Dead light.
        revivalTargets.clear();
        foreach (ref e; effects.breathOfLifes.data) {
            attached(LightKind.breathCaster,e.creature,yellow,1,25);
            if (e.target.id !in revivalTargets) {
                attached(LightKind.breathTarget,e.target.id,yellow,1,25);
                revivalTargets.insert(e.target.id);
            }
        }
        animateDeadTargets.clear();
        foreach (ref e; effects.animateDeads.data) animateDeadTargets.insert(e.creature.id);
        // Only a live casting record can light the wizard. An animation can
        // outlast its spell. Never derive a second light from that animation.
        // Lightning, chain lightning and Animate Dead keep their exclusions.
        castingGods.clear();
        void recordCast(int wizardId, God god) {
            if (wizardId != 0) castingGods[wizardId] = god;
        }
        foreach (ref e; effects.creatureCasts.data) recordCast(e.manaDrain.wizard, e.spell ? e.spell.god : God.none);
        foreach (ref e; effects.structureCasts.data) recordCast(e.manaDrain.wizard, e.god);
        foreach (ref e; effects.sacDocCastings.data) recordCast(e.manaDrain.wizard, e.god);
        foreach (ref e; effects.teleportCastings.data) recordCast(e.manaDrain.wizard, e.spell ? e.spell.god : God.none);
        foreach (ref e; effects.guardianCastings.data) recordCast(e.manaDrain.wizard, e.spell ? e.spell.god : God.none);
        foreach (ref e; effects.healCastings.data) recordCast(e.manaDrain.wizard, God.none);
        foreach (ref e; effects.wrathCastings.data) recordCast(e.manaDrain.wizard, e.spell ? e.spell.god : God.none);
        foreach (ref e; effects.fireballCastings.data) recordCast(e.manaDrain.wizard, e.fireball.spell ? e.fireball.spell.god : God.none);
        foreach (ref e; effects.rockCastings.data) recordCast(e.manaDrain.wizard, e.spell ? e.spell.god : God.none);
        foreach (ref e; effects.swarmCastings.data) recordCast(e.manaDrain.wizard, e.spell ? e.spell.god : God.none);
        foreach (ref e; effects.skinOfStoneCastings.data) recordCast(e.manaDrain.wizard, e.spell ? e.spell.god : God.none);
        foreach (ref e; effects.etherealFormCastings.data) recordCast(e.manaDrain.wizard, e.spell ? e.spell.god : God.none);
        foreach (ref e; effects.fireformCastings.data) recordCast(e.manaDrain.wizard, e.spell ? e.spell.god : God.none);
        foreach (ref e; effects.protectiveSwarmCastings.data) recordCast(e.manaDrain.wizard, e.spell ? e.spell.god : God.none);
        foreach (ref e; effects.airShieldCastings.data) recordCast(e.manaDrain.wizard, e.airShield.spell ? e.airShield.spell.god : God.none);
        foreach (ref e; effects.freezeCastings.data) recordCast(e.manaDrain.wizard, e.spell ? e.spell.god : God.none);
        foreach (ref e; effects.ringsOfFireCastings.data) recordCast(e.manaDrain.wizard, e.spell ? e.spell.god : God.none);
        foreach (ref e; effects.slimeCastings.data) if (e.fallTimer == -1) recordCast(e.manaDrain.wizard, e.spell ? e.spell.god : God.none);
        foreach (ref e; effects.graspingVinesCastings.data) recordCast(e.manaDrain.wizard, e.spell ? e.spell.god : God.none);
        foreach (ref e; effects.soulMoleCastings.data) recordCast(e.manaDrain.wizard, e.soulMole.spell ? e.soulMole.spell.god : God.none);
        foreach (ref e; effects.rainbowCastings.data) recordCast(e.manaDrain.wizard, e.spell ? e.spell.god : God.none);
        foreach (ref e; effects.eruptCastings.data) recordCast(e.manaDrain.wizard, e.erupt.spell ? e.erupt.spell.god : God.none);
        foreach (ref e; effects.boreCastings.data) recordCast(e.manaDrain.wizard, e.bore.spell ? e.bore.spell.god : God.none);
        foreach (ref e; effects.dragonfireCastings.data) recordCast(e.manaDrain.wizard, e.dragonfire.spell ? e.dragonfire.spell.god : God.none);
        foreach (ref e; effects.soulWindCastings.data) recordCast(e.manaDrain.wizard, e.soulWind.spell ? e.soulWind.spell.god : God.none);
        foreach (ref e; effects.explosionCastings.data) recordCast(e.manaDrain.wizard, e.spell ? e.spell.god : God.none);
        foreach (ref e; effects.haloOfEarthCastings.data) recordCast(e.manaDrain.wizard, e.haloOfEarth.spell ? e.haloOfEarth.spell.god : God.none);
        foreach (ref e; effects.rainOfFrogsCastings.data) recordCast(e.manaDrain.wizard, e.rainOfFrogs.spell ? e.rainOfFrogs.spell.god : God.none);
        foreach (ref e; effects.demonicRiftCastings.data) recordCast(e.manaDrain.wizard, e.demonicRift.spell ? e.demonicRift.spell.god : God.none);
        foreach (ref e; effects.healingAuraCastings.data) recordCast(e.manaDrain.wizard, e.spell ? e.spell.god : God.none);
        foreach (ref e; effects.frozenGroundCastings.data) recordCast(e.manaDrain.wizard, e.spell ? e.spell.god : God.none);
        foreach (ref e; effects.firewallCastings.data) recordCast(e.manaDrain.wizard, e.firewall.spell ? e.firewall.spell.god : God.none);
        foreach (ref e; effects.wailingWallCastings.data) recordCast(e.manaDrain.wizard, e.wailingWall.spell ? e.wailingWall.spell.god : God.none);
        foreach (ref e; effects.vinewallCastings.data) recordCast(e.manaDrain.wizard, e.vinewall.spell ? e.vinewall.spell.god : God.none);
        foreach (ref e; effects.wallOfSpikesCastings.data) recordCast(e.manaDrain.wizard, e.wallOfSpikes.spell ? e.wallOfSpikes.spell.god : God.none);
        foreach (ref e; effects.fenceCastings.data) recordCast(e.manaDrain.wizard, e.fence.spell ? e.fence.spell.god : God.none);
        foreach (ref e; effects.plagueCastings.data) recordCast(e.manaDrain.wizard, e.plague.spell ? e.plague.spell.god : God.none);
        foreach (ref e; effects.rainOfFireCastings.data) recordCast(e.manaDrain.wizard, e.rainOfFire.spell ? e.rainOfFire.spell.god : God.none);
        foreach (ref e; effects.bombardmentCastings.data) recordCast(e.manaDrain.wizard, e.bombardment.spell ? e.bombardment.spell.god : God.none);
        foreach (ref e; effects.intestinalVaporizationCastings.data) recordCast(e.manaDrain.wizard, e.intestinalVaporization.spell ? e.intestinalVaporization.spell.god : God.none);
        foreach (ref e; effects.blindRageCastings.data) recordCast(e.manaDrain.wizard, e.blindRage.spell ? e.blindRage.spell.god : God.none);
        foreach (ref e; effects.bovineInterventionCastings.data) recordCast(e.manaDrain.wizard, e.spell ? e.spell.god : God.none);
        foreach (ref e; effects.charmCastings.data) recordCast(e.manaDrain.wizard, e.charm.spell ? e.charm.spell.god : God.none);
        foreach (ref e; effects.cloudkillCastings.data) recordCast(e.manaDrain.wizard, e.cloudkill.spell ? e.cloudkill.spell.god : God.none);
        foreach (ref e; effects.deathCastings.data) recordCast(e.manaDrain.wizard, e.death.spell ? e.death.spell.god : God.none);
        foreach (ref e; effects.volcanoCastings.data) recordCast(e.manaDrain.wizard, e.volcano.spell ? e.volcano.spell.god : God.none);
        foreach (ref e; effects.meanstalksCastings.data) recordCast(e.manaDrain.wizard, e.meanstalks.spell ? e.meanstalks.spell.god : God.none);
        foreach (ref e; effects.tornadoCastings.data) recordCast(e.manaDrain.wizard, e.tornado.spell ? e.tornado.spell.god : God.none);
        Vector3f castingColor(God god) {
            switch (god) with (God) {
                case pyro: return orange;
                case james: return yellow;
                case stratos: return white;
                case charnel: return purple;
                default: return green;
            }
        }

        // Manahoar light: the rate the simulation computed this frame for the flame
        // (ManaProximity.addManahoar, passed to animateManahoar), read back from the
        // emission. animateManahoar starts a new emitter for every call, so the
        // emitters of this frame are the newest ones of the group.
        alias ManahoarArgs = ParticleFunctionArgs!(manahoarParticles,B);
        static assert(is(ManahoarArgs == AliasSeq!(Vector3f,int,float,int)),
                      "update the manahoar light for the new arguments of manahoarParticles");
        manahoarRates.clear();
        foreach (side; 0..32) {
            auto group = particleGroup(ParticleType.manahoar,side);
            if (group >= objects.particleEmitters.groups.length) continue;
            foreach_reverse (ref emitter; objects.particleEmitters.groups[group].data) {
                if (!emitter.emissions.length) continue;
                auto run = emitter.emissions.back();
                // birth+phase is the frame of the emission (see continueParticles).
                if (run.birth + run.count - 1 + emitter.phase < st.frame) break;
                if (emitter.function_ != particleFunctionIndex!manahoarParticles) continue;
                auto args = unpackParticleArgs!ManahoarArgs(run.args);
                auto id = args.fields[3];
                // 0: not a creature (cursor preview on souls).
                if (id == 0 || id in manahoarRates) continue;
                manahoarRates[id] = args.fields[2];
            }
        }

        carryScales.clear();
        foreach (ref e; effects.sacDocCarries.data)
            if (e.creature && e.vortexScale > 0) carryScales[e.creature] = e.vortexScale;

        // Ghost and resurrection states can exist in either render bucket.
        void creatures(T)(ref T groups) {
            foreach (ref g; groups.data) foreach (i; 0..g.length) {
                auto mode = g.creatureStates[i].mode;
                auto id = g.ids[i];
                if (scene.renderSide >= 0 && scene.renderSide < 32 && g.sides[i] != scene.renderSide &&
                    (mode.isGhost || g.creatureStatss[i].effects.stealth ||
                     (st.fogOfWar3d && !st.positionVisibleToSide(scene.renderSide,g.positions[i])))) {
                    // Do not leave a creature-state light behind when visibility is lost.
                    foreach (ref old; history[0 .. historyCount])
                        if (old.key[1] == id && old.key[0] >= cast(long)LightKind.manahoar &&
                            old.key[0] <= cast(long)LightKind.revival) old.matched = true;
                    continue;
                }
                // No emission this frame (ability disabled) or rate 0 (no allied manalith in range): no light.
                if (g.sacObject.isManahoar && mode.isAlive && g.creatureStatss[i].health > 0.0f) {
                    auto rate = id in manahoarRates;
                    if (rate && *rate > 0.0f) {
                        auto c = st.sides.sideColor(g.sides[i]);
                        // Full energy at the peak rate of one manalith (20 mana/s).
                        persistent(LightKind.manahoar,id,0,g.positions[i]+lift,teamLight(Vector3f(c.r,c.g,c.b),g.sides[i]),0.5f*min(1.0f,*rate/20.0f),15);
                    }
                }
                if (g.sacObject.isWizard && mode == CreatureMode.spawning)
                    transientLight(g.positions[i]+lift,yellow,1,50);
                if (mode.canShield && g.sacObject.passiveOnDamage &&
                    g.sacObject.passiveOnDamage.tag == SpellTag.phoenixShield &&
                    g.creatureStatss[i].mana >= g.sacObject.passiveOnDamage.manaCost)
                    persistent(LightKind.fireform,id,0,g.positions[i]+lift,orange,1,25);
                if (auto scale = id in carryScales)
                    transientLight(g.positions[i]+lift,blue,*scale,5+45*(*scale),5);
                // No history entry or fade tail. An active cast takes precedence
                // over a simultaneous heal on this wizard, including self-Heal.
                if (g.sacObject.isWizard) {
                    auto active = id in castingGods;
                    bool castingNow = mode.isCasting && active !is null;
                    if (castingNow || id in healTargets) {
                        auto god = castingNow ? *active : God.none;
                        if (god == God.none) god = st.getCurrentGod(id);
                        if (god != God.none)
                            transientLight(g.positions[i]+lift,castingColor(god),castPower,castRadius);
                    }
                } else if (id in healTargets) {
                    transientLight(g.positions[i]+lift,yellow,1,25);
                }
                switch (mode) with (CreatureMode) {
                    case deadToGhost, idleGhost, movingGhost, ghostToIdle:
	                    persistent(LightKind.ghost,id,0,g.positions[i]+lift,purple,1,20); break;
                    case reviving, fastReviving:
                        if (id !in animateDeadTargets && id !in revivalTargets)
	                        persistent(LightKind.revival,id,0,g.positions[i]+lift,yellow,1,25);
                        break;
                    default: break;
                }
            }
        }
        creatures(objects.movingObjects);
        creatures(st.obj.transparentObjects.movingObjects);

        // Soul actor update scales intensity by one half.
        foreach (ref soul; objects.souls.souls.data) {
	        auto color = soul.color(scene.renderSide,st);
            auto pos = soul.position + soul.scaling*Vector3f(0,0,1.25f*SacSoul!B.soulHeight);
            if (color == SoulColor.red) persistent(LightKind.soul,soul.id,0,pos,Vector3f(1,0,0),0.5f*soul.scaling,25);
            else if (color == SoulColor.green) persistent(LightKind.soul,soul.id,0,pos,green,0.5f*soul.scaling,25);
            else if (color == SoulColor.blue) persistent(LightKind.soul,soul.id,0,pos,blue,0.5f*soul.scaling,25);
        }

        // Live buildings, not emitters. Match the original emitter anchor heights.
        foreach (i; 0..objects.buildings.length) {
            auto building = &objects.buildings[i];
            if (!building.componentIds.length ||
                (building.flags & (AdditionalBuildingFlags.inactive | Flags.destroyed))) continue;
            auto pos = (*building).position(st);
            if (st.fogOfWar3d && scene.renderSide >= 0 && scene.renderSide < 32 &&
                building.side != scene.renderSide && !st.positionExploredBySide(scene.renderSide,pos)) {
                foreach (ref old; history[0 .. historyCount])
                    if (old.key[0] <= cast(long)LightKind.shrine && old.key[2] == building.id)
                        old.matched = true;
                continue;
            }
            auto id = cast(long)building.id;
            if (building.fire.light > 0) { // original: 0x43c0e0
                auto bounds = st.staticObjectReadById!((ref o,j) => o.hitbox(j), () => Bounds.init)(building.componentIds[0]);
                float size = (bounds[1].xy-bounds[0].xy).length;
                transientLight(pos,orange,building.fire.light,min(50.0f,5*size),min(size,49.0f));
            }
            foreach (ref portal; effects.buildingPortals.data)
                if (portal.building == building.id && portal.fade > 0)
                    // original (0x43f174): only for buildings with a flame position (the statues, not the gates)
                    if (building.sacBuilding.flamePosition != Vector3f(0,0,0))
                        transientLight(pos+rotate(facingQuaternion(building.facing),building.sacBuilding.flamePosition),white,portal.fade,20);
            if ((*building).isManafount) {
                pos = st.staticObjectReadById!((ref o,j) => o.center(j), () => Vector3f.init)(building.componentIds[0]);
                emitPersistent([cast(long)LightKind.fountain,1L,id,0L,0L],pos+Vector3f(0,0,0.75f),blue,1,50);
            } else if ((*building).isManalith || (*building).isShrine || (*building).isAltar) {
                auto c = st.sides.sideColor(building.side);
                auto color = teamLight(Vector3f(c.r,c.g,c.b),building.side);
                if ((*building).isManalith)
                    emitPersistent([cast(long)LightKind.manalith,1L,id,0L,0L],pos+Vector3f(0,0,15),color,1,50);
                else {
                    if ((*building).isEtherealAltar) pos.z += 95.0f;
                    uint noise = (cast(uint)id*1664525u + cast(uint)st.frame)*2654435761u;
                    float activity = (building.flags & AdditionalBuildingFlags.occupied) ? 1.0f : 0.25f;
                    float flicker = 0.75f + (noise >> 17)/131072.0f;
                    emitPersistent([cast(long)LightKind.shrine,1L,id,0L,0L],pos+Vector3f(0,0,3),color,activity*flicker,activity == 1.0f ? 50 : 30); // (0x43bdc8)
                }
            }
        }

        // Only lightning casting particles remain eligible for particle lighting.
        // Limit particle lights to one per spatial cell and particle type.
        // This avoids hundreds of overlapping lights from a single cast.
        occupied.clear();
        // The state no longer stores the particles, only their emitters (blood
        // drops, the remaining stored particles, produce no light). Replay the
        // emitters like the renderer does to get the world positions of the
        // live particles at the current frame.
        static void particle(StateType)(SacParticle!B p,Vector3f pos,float size,float alpha,B.Mesh mesh,int sideFilter, DynamicLighting* self, SceneType scene, StateType st) {
            Vector3f color;
            float energy, radius;
            switch (p.type) with (ParticleType) {
                case lightningCasting, chainLightningCasting: color=white; energy=3; radius=20; break;
                default: return;
            }
            if (self.used >= maxLights) return;
            if (sideFilter != int.min && sideFilter != scene.renderSide) return;
            if (self.distanceFade(pos+lift, radius, scene) <= 0.0f) return;
            long[4] key=[cast(long)p.type,cast(long)(pos.x/5),cast(long)(pos.y/5),cast(long)(pos.z/5)];
            if (key in self.occupied) return;
            if (alpha<=0) return;
            self.occupied.insert(key);
            float actualEnergy = energy*min(1.0f,alpha*4);
            self.emit(pos+lift,color,actualEnergy,radius,scene,st);
        }
        // The emitters are stored by particle group, so only the groups of the
        // particle types that give light are replayed.
        static foreach (type; [ParticleType.lightningCasting, ParticleType.chainLightningCasting]) {{
            auto group = particleGroup(type);
            if (group < objects.particleEmitters.groups.length)
                foreach (ref emitter; objects.particleEmitters.groups[group].data)
                    emitter.eachEmitterParticle!particle(st,&this,scene,st);
        }}

        // Group nearby visible spirits in world space. Keep the brightest
        // contribution per group to avoid both overdraw and additive blowout.
        // Allocate after ordinary live sources, before their fade tails.
        int remaining = riftBudget;
        foreach (ref rift; effects.demonicRifts.data) {
            if (remaining <= 0 || used >= maxLights) break;
            Vector3f[lightsPerRift] centers;
            float[lightsPerRift] weights = 0;
            float[lightsPerRift] peaks = 0;
            int count = 0;
            foreach (ref spirit; rift.spirits[rift.numDespawned..rift.numSpawned]) {
                auto pos = spirit.position;
                float power = spirit.scale;
                if (!(power > 0) || !(distanceFade(pos,30,scene) > 0)) continue;
                if (st.fogOfWar3d && scene.renderSide >= 0 && scene.renderSide < 32 &&
                    !st.positionVisibleToSide(scene.renderSide,pos)) continue;
                int nearest = -1;
                float best = mergeDistance*mergeDistance;
                foreach (j; 0..count) {
                    auto delta = pos-centers[j];
                    float d2 = delta.x*delta.x + delta.y*delta.y + delta.z*delta.z;
                    if (d2 < best) { best = d2; nearest = j; }
                }
                if (nearest < 0) {
                    if (count >= lightsPerRift || count >= remaining) continue;
                    nearest = count++;
                    centers[nearest] = pos;
                }
                weights[nearest] += power;
                centers[nearest] += (pos-centers[nearest])*(power/weights[nearest]);
                peaks[nearest] = max(peaks[nearest],power);
            }
            foreach (j; 0..count) transientLight(centers[j],purple,peaks[j],30);
            remaining -= count;
        }

        // Live sources always get first claim on the pool. A fading light
        // is discarded if it is too far away or the live lights fill the pool.
        foreach (ref record; history[0 .. historyCount]) {
            if (record.matched || used >= maxLights || nextCount >= maxLights) continue;
            if (!record.fading) {
                record.fading = true;
                record.lastSeen = now;
            }
            float level = record.level*max(0.0f,1.0f-secondsSince(record.lastSeen)/lightFadeSeconds);
            if (emit(record.pos,record.color,record.energy*smooth(level),record.radius,scene,st,record.inner))
                nextHistory[nextCount++] = record;
        }
        history[0 .. nextCount] = nextHistory[0 .. nextCount];
        historyCount = nextCount;
    }
}
