// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// Weather as in the original: ATMOS, RAIN and SNOW of Game3d.dll (0x16043c00 to 0x160453e5), set with LAND::SetEffect
// (0x16042b60) by triggers and spells. All types can be active at the same time. The intensities are part of the game state;
// the drops themselves are only computed when they are drawn (weatherbackend.d).
module weather;

import std.algorithm: min, max;
import dlib.math.portable: sqrt;
import state, sacspell, sset, levl;

enum WeatherType{ // (original: 1 to 6)
	rain,
	snow,
	hail,
	cinders,
	ash,
	insects,
}

struct WeatherParameters{ // original: table at 0x160572c0
	int numDrops; // at full intensity
	int numDrawn; // at most this many of the drops in front of the camera (the original counts the triangles of the sprites
	              // instead and draws only half as many, 0x16044ad6, 0x16045060)
	float extent; // the drops are in a cube around the camera, 2*extent wide
	float speed; // m/s, downwards
	float drift=0.0f, driftZ=0.0f; // m/s, standard deviation of the random velocity
	float damping=0.0f; // of the random velocity, 1/s
}
// random velocity: v=(v+uniform(-a,a))*d in each tick (0x16044e40), so its variance is d²·a²/3/(1-d²)
static immutable WeatherParameters[WeatherType.max+1] weatherParameters=[
	WeatherType.rain:    {768,256,50.0f,30.0f},
	WeatherType.snow:    {768,256,50.0f, 3.0f,1.054f,0.527f,3.078f}, // a: 0.01, 0.005 (z), d: 0.95
	WeatherType.hail:    {768,256,50.0f,30.0f},
	WeatherType.cinders: {768,256,50.0f, 3.0f,1.054f,0.527f,3.078f},
	WeatherType.ash:     {768,256,50.0f, 3.0f,1.054f,0.527f,3.078f},
	WeatherType.insects: {256, 86,25.0f, 0.0f,4.560f,4.560f,1.519f}, // a: 0.03, d: 0.975
];

struct WeatherEffect{
	float intensity=0.0f; // 0 to 1
	float target=0.0f;
	float rate=0.0f; // change of the intensity per second
	int framesLeft=0; // until it fades out (0: until it is switched off)
	// drops that have appeared, and the same with a delay (up to a second): a drop fades in and out within a second
	float numDrops=0.0f,numFaded=0.0f;

	enum fadeOutTime=5.0f; // (0x16043fe8)
	// original: ATMOS::SetIntensity, 0x16043eb0. Without force, weather that is already there only gets stronger and longer.
	void set(float strength,float transition,float duration,bool force){
		auto newRate=transition>0.0f?1.0f/transition:float(updateFPS); // (0: at once)
		auto newFrames=cast(int)(duration*updateFPS);
		if(force||target==0.0f){
			target=strength;
			rate=newRate;
			framesLeft=newFrames;
			return;
		}
		target=max(target,strength);
		rate=max(rate,newRate);
		if(framesLeft&&(!newFrames||newFrames>framesLeft)) framesLeft=newFrames;
	}
	// original: ATMOS::Run, 0x16043fb0
	void update(int maxDrops){
		if(framesLeft>0&&!--framesLeft){
			target=0.0f;
			rate=1.0f/fadeOutTime;
		}
		auto step=rate/updateFPS;
		if(intensity<target) intensity=min(target,intensity+step);
		else if(intensity>target) intensity=max(target,intensity-step);
		// The original creates drops in each tick until a random number in [0,1) is larger than the intensity (0x16044610).
		// This is the average. Each drop vanishes once the intensity is lower than its random number.
		auto wanted=intensity*maxDrops;
		if(numDrops>=wanted||intensity>=1.0f) numDrops=wanted;
		else numDrops=min(wanted,numDrops+intensity/(1.0f-intensity)*60.0f/updateFPS);
		numFaded+=(numDrops-numFaded)*(numDrops>numFaded?2.0f:1.0f)/updateFPS;
		if(-0.5f<numDrops-numFaded&&numDrops-numFaded<0.5f) numFaded=numDrops;
	}
}

struct Weather{
	WeatherEffect[WeatherType.max+1] effects;
	// thunderstorm (rain with an intensity of more than 0.2)
	int flashFrames=0; // the sky is white
	int numThunders=0;
	int[4] thunderFrames; // each one counts from the previous thunder
	int rainSoundId=0; // looping sound (loopFlatSound)
	int randomTimer=60; // updateRandomWeather

	enum maxFlashFrames=15*updateFPS/60;
	void set(WeatherType type,float strength,float transition,float duration,bool force=false){
		effects[type].set(strength,transition,duration,force);
	}
}

// Weather of the tilesets, in all game modes (original: 0x452090, in network games the host chooses for all players)
void updateRandomWeather(B)(ObjectState!B state){
	enum interval=60*updateFPS/60;
	if(++state.weather.randomTimer<interval) return;
	state.weather.randomTimer=state.uniform(32*updateFPS/60);
	playAmbientSound(state);
	void random(WeatherType type,float minStrength,float minTransition,float maxTransition,float maxStrength=1.0f,float minDuration=30.0f,float maxDuration=180.0f){
		if(state.uniform(600)!=0) return;
		auto transition=state.uniform(minTransition,maxTransition);
		auto strength=state.uniform(minStrength,maxStrength);
		state.weather.set(type,strength,transition,state.uniform(minDuration,maxDuration));
	}
	switch(state.map.tileset) with(Tileset){
		case persephone: random(WeatherType.rain,0.5f,5.0f,20.0f); break;
		case stratos: random(WeatherType.snow,0.2f,5.0f,10.0f); break;
		case charnel: state.weather.set(WeatherType.insects,1.0f,0.0f,0.0f); break;
		// never happens in the original: it checks for "PYRO", but the tag of Pyro's tileset is "PY_A" (0x4520fb)
		case pyro: random(WeatherType.ash,0.2f,5.0f,10.0f,0.5f,10.0f,45.0f); break;
		default: break;
	}
}

// animals and wind (0x45227d), from the same function in the original
private void playAmbientSound(B)(ObjectState!B state){
	if(state.uniform(16)>=3) return;
	auto kind=state.uniform(32); // (table at 0x4ceb44)
	auto type=SoundType.none; // (the original has 12 sets of sounds here, but only these 7 exist)
	switch(state.map.tileset) with(Tileset) with(SoundType){
		case persephone: type=kind<18?persephoneBird:none; break;
		case james: type=kind<18||kind>=31?none:kind<27?jamesAnimals:jamesWind; break;
		case stratos: type=kind<27||kind>=31?none:stratosWind; break;
		case charnel: type=kind<18?insects2:kind<27?charnelAnimals:kind<31?charnelWind:none; break;
		default: break;
	}
	if(type==SoundType.none) return;
	if(auto sset=SacSpell!B.sset){
		auto sounds=sset.getSounds(type);
		if(sounds.length) playSound(-1,sounds[state.uniform(cast(int)$)],state,0.5f);
	}
}

// original: LAND::Run, 0x16042b10 (at the end of each step of the game, 0x4526eb)
void updateWeather(B)(ObjectState!B state){
	with(state.weather){
		foreach(type,ref effect;effects) effect.update(weatherParameters[type].numDrops);
		if(auto intensity=effects[WeatherType.rain].intensity) // (0x1604408a, the other types have no sound)
			loopFlatSound(rainSoundId,"niar",0.5f*sqrt(intensity),state);
		updateThunderstorm(state);
	}
}
// original: RAIN::Run, 0x16044870 (rand() has 15 bits)
private void updateThunderstorm(B)(ObjectState!B state){
	with(state.weather){
		auto intensity=effects[WeatherType.rain].intensity;
		if(flashFrames>0) flashFrames--;
		else if(intensity>0.2f&&numThunders<thunderFrames.length&&state.uniform(32768*updateFPS/60)<cast(int)((intensity-0.2f)*512.0f)){
			flashFrames=maxFlashFrames;
			thunderFrames[numThunders++]=cast(int)((2.5f-2.0f*intensity)*updateFPS);
		}
		if(numThunders&&--thunderFrames[0]<=0){
			foreach(i;1..numThunders) thunderFrames[i-1]=thunderFrames[i];
			thunderFrames[--numThunders]=0;
			if(auto sset=SacSpell!B.sset){ // (0x160449c6)
				auto sounds=sset.getSounds(SoundType.thunder);
				if(sounds.length) playSound(-1,sounds[state.uniform(cast(int)$)],state);
			}
		}
	}
}
