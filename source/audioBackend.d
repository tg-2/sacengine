// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

import dlib.math;
import std.algorithm: sort, swap, among, min;
import derelict.openal.al: AL_PAUSED, AL_STOPPED;
import core.time: Duration;
import audio, samp, nttData, sacobject, levl, state;
import trig_state: genericSpeechSample;
import util;

enum Theme{
	normal,
	sacrifice,
	battle1,
	battle2,
	battle3,
	battle4,
	battle5,
	losing,
	defeat,
	winning,
	victory,
	menu,
	none,
}

enum AdvisorHelpSound:char[4]{
	altarBeingDesecrated="00DA",
	armyHasBeenSlaughtered="10DA",
	buildingUnderAttack="20DA",
	buildingInRuin="30DA",
	lowOnHealth="40DA",
	creaturesUnderAttack="50DA",
	creaturesAreDying="60DA",
	enemyWizardApproachingAltar="70DA",
	enemySighted="80DA",
	enemiesFallBeforeUs="90DA",
	invalidTarget="01DA",
	lowOnMana="11DA",
	allManahoarsSlaughtered="21DA",
	allManalithsDestroyed="31DA",
	mustBeNearEnemyAltar="51DA",
	needMoreSouls="81DA",
	outOfRange="91DA",
	sacrificeComplete="02DA",
	someoneSeeksAnAudience="12DA",
	notReady="22DA",
	wizardUnderAttack="32DA",
	desecrationInterrupted="42DA",
}

final class AudioBackend(B){
	MP3[Theme.max] themes;
	MP3 sacrifice1;
	MP3 defeat;
	MP3 victory;
	auto currentTheme=Theme.none;
	auto nextTheme=Theme.none;
	auto themeAfter=Theme.none;
	float musicGain;
	float soundGain;
	float themeGain=1.0f;
	enum _3dSoundVolumeMultiplier=1.0f;
	this(float volume,float musicVolume,float soundVolume){
		musicGain=volume*musicVolume;
		soundGain=volume*soundVolume;
		themes[Theme.sacrifice]=MP3("data/music/Sacrifice 1.mp3");
		themes[Theme.battle1]=MP3("data/music/Battle 1.mp3");
		themes[Theme.battle2]=MP3("data/music/Battle 2.mp3");
		themes[Theme.battle3]=MP3("data/music/Battle 3.mp3");
		themes[Theme.battle4]=MP3("data/music/Battle 4.mp3");
		themes[Theme.battle5]=MP3("data/music/Battle 5.mp3");
		themes[Theme.losing]=MP3("data/music/Sacrifice Losing.mp3");
		themes[Theme.defeat]=MP3("data/music/Defeat Theme.mp3");
		themes[Theme.winning]=MP3("data/music/Sacrifice Victory.mp3");
		themes[Theme.victory]=MP3("data/music/Victory Theme.mp3");
		themes[Theme.menu]=MP3("data/music/menu.mp3");
		sacrifice1=MP3("data/music/Sacrifice 1.mp3");

		sounds1.reserve(20);
		sounds2.reserve(20);
		sounds3.reserve(20);
		oldSounds3.reserve(20);

		dialogSource=makeSource();
		dialogQueue.payload.reserve(5);
	}
	Tileset currentTileset;
	void setTileset(Tileset tileset){
		if(currentTileset==tileset) return;
		// TODO: just load all themes at startup?
		themes[Theme.normal]=MP3(godThemes[tileset]);
		currentTileset=tileset;
	}
	void switchTheme(Theme next){
		if(currentTheme.among(Theme.defeat,Theme.victory)){
			themeAfter=next;
		}else nextTheme=next;
	}
	void setNextTheme(Theme next){
		if(currentTheme.among(Theme.losing,Theme.winning)){
			switchTheme(next);
		}else themeAfter=next;
	}
	// the volumes changed (Options screens): as in the original, playing sounds and the current theme change at once
	void setVolume(float volume,float musicVolume,float soundVolume){
		musicGain=volume*musicVolume;
		soundGain=volume*soundVolume;
		if(currentTheme!=Theme.none) themes[currentTheme].source.gain=(nextTheme!=currentTheme?themeGain:1.0f)*musicGain;
		foreach(ref sound;sounds0.data) sound.source.gain=soundGain*sound.gain;
		foreach(ref sound;sounds1.data) sound.source.gain=soundGain*sound.gain;
		foreach(ref sound;sounds2.data) sound.source.gain=soundGain*sound.gain;
		foreach(ref sound;sounds3.data) sound.source.gain=soundGain*sound.gain;
		foreach(ref sound;triggerSounds.data) sound.source.gain=soundGain;
		dialogSource.gain=soundGain;
		if(hasLoadingSample) loadingSampleSource.gain=soundGain;
		if(hasHistorySample) historySampleSource.gain=soundGain;
	}
	// gain of a sound relative to the sound volume: as in the original (volume·127, at most 127), a sound is never louder than full volume
	// (factors > 1 in the game code made sounds carry further with the former linear attenuation)
	static float soundGainFactor(float gain){ return min(gain,1.0f); }

	// the game state is paused (game menu without a network, a paused network game): the sounds of the game pause with it,
	// the music and the sounds of the menus keep playing
	bool gamePaused=false;
	void setGamePaused(bool paused){
		if(gamePaused==paused) return;
		gamePaused=paused;
		static void pauseOrResume(ref Source source,bool paused){
			if(!source.valid) return;
			if(paused){
				if(source.isPlaying) source.pause();
			}else if(source.state==AL_PAUSED||source.isInitial&&source.buffer.id!=0) source.play();
		}
		foreach(ref sound;sounds0.data) if(sound.game) pauseOrResume(sound.source,paused);
		foreach(ref sound;sounds1.data) if(!sound.source.isInitial) pauseOrResume(sound.source,paused); // (not started yet: updateSounds)
		foreach(ref sound;sounds2.data) if(!sound.source.isInitial) pauseOrResume(sound.source,paused);
		foreach(ref sound;sounds3.data) if(!sound.source.isInitial) pauseOrResume(sound.source,paused);
		foreach(ref sound;triggerSounds.data) pauseOrResume(sound.source,paused);
		if(paused||currentDialogSound!=DialogSound.init) pauseOrResume(dialogSource,paused);
	}
	// a sound that has ended (not one that is paused or has not started yet)
	static bool finished(ref Source source){ return source.state==AL_STOPPED; }
	void playThemeOnce(Theme next){
		if(themeAfter==Theme.none){
			if(nextTheme!=Theme.none) themeAfter=nextTheme;
			else themeAfter=currentTheme;
		}
		if(currentTheme!=Theme.none) themes[currentTheme].stop();
		currentTheme=nextTheme=next;
		themes[currentTheme].source.gain=musicGain;
		themes[currentTheme].play();
	}
	// stops the current theme at once (also a theme that is played once) and plays next instead
	void restartTheme(Theme next){
		if(currentTheme!=Theme.none) themes[currentTheme].stop();
		currentTheme=Theme.none;
		nextTheme=next;
		themeAfter=Theme.none;
		themeGain=1.0f;
	}
	// the current theme plays to its end, then next (at once if no theme is playing; nothing changes if next is playing)
	void finishTheme(Theme next){
		if(currentTheme==Theme.none){
			themeAfter=Theme.none;
			switchTheme(next);
		}else if(currentTheme==next){
			nextTheme=next;
			themeAfter=Theme.none;
		}else themeAfter=next;
	}
	enum fadeOutTime=0.5f;
	void stopTheme(){
		themeAfter=Theme.none; // (also no theme that was to follow)
		if(currentTheme==Theme.none) return;
		themeGain=0.0f;
		themes[currentTheme].stop();
		currentTheme=Theme.none;
	}
	void releaseFinishedSounds0(){
		for(int i=0;i<sounds0.length;){
			if(finished(sounds0[i].source)){
				swap(sounds0[i],sounds0[$-1]);
				sounds0[$-1].source.release();
				sounds0.length=sounds0.length-1;
				continue;
			}
			i++;
		}
	}
	void updateTheme(Duration dt){
		releaseFinishedSounds0(); // (sounds of the menus, also outside of a game)
		if(nextTheme!=currentTheme){
			if(currentTheme==Theme.none){
				currentTheme=nextTheme;
				themes[currentTheme].source.gain=musicGain;
				themes[currentTheme].play();
			}else{
				themeGain-=(1.0f/fadeOutTime)*(dt.total!"hnsecs"*1e-7);
				if(themeGain<=0.0f){
					themeGain=1.0f;
					themes[currentTheme].stop();
					themes[currentTheme].source.gain=musicGain;
					currentTheme=nextTheme;
					if(currentTheme!=Theme.none){
						themes[currentTheme].source.gain=musicGain;
						themes[currentTheme].play();
					}
				}else themes[currentTheme].source.gain=themeGain*musicGain;
			}
		}
		if(currentTheme!=Theme.none){
			bool finished=themes[currentTheme].feed(themeAfter!=Theme.none);
			if(!themes[currentTheme].source.isPlaying()){
				if(!themes[currentTheme].source.isPlaying()){
					if(finished&&themeAfter!=Theme.none){
						themes[currentTheme].stop();
						currentTheme=nextTheme=themeAfter;
						themes[currentTheme].source.gain=musicGain;
						themeAfter=Theme.none;
						themes[currentTheme].play();
					}else themes[currentTheme].source.play();
				}
			}
		}
	}

	struct BufferWithDuration{
		Buffer buffer;
		int duration;
		float distanceScale=1.0f; // (SampHeader.distanceScale)
		alias buffer this;
	}
	static float distanceScale(Samp samp){
		auto scale=samp.header.distanceScale;
		return scale>0.0f&&scale<float.infinity?scale:1.0f;
	}
	static BufferWithDuration[char[4]] buffers;
	static BufferWithDuration[string] fileBuffers;

	static BufferWithDuration getBufferWithDuration(char[4] sound){
		if(sound in buffers) return buffers[sound];
		import frameprof: timeLoad, LoadKind;
		auto timer=timeLoad(LoadKind.sound,sound[]);
		auto samp=loadSAMP(samps[sound]);
		auto duration=sampDuration(samp,updateFPS);
		return buffers[sound]=BufferWithDuration(makeBuffer(samp),duration,distanceScale(samp));
	}
	static BufferWithDuration getBufferWithDuration(string filename){
		if(auto buffer=filename in fileBuffers) return *buffer;
		import frameprof: timeLoad, LoadKind;
		auto timer=timeLoad(LoadKind.sound,filename);
		auto samp=loadSAMP(filename);
		auto duration=sampDuration(samp,updateFPS);
		return fileBuffers[filename]=BufferWithDuration(makeBuffer(samp),duration,distanceScale(samp));
	}
	static Buffer getBuffer(char[4] sound){
		return getBufferWithDuration(sound).buffer;
	}
	static Buffer getBuffer(string filename){
		return getBufferWithDuration(filename).buffer;
	}
	static int getDuration(char[4] sound){
		return getBufferWithDuration(sound).duration;
	}


	struct TriggerSound{
		Source source;
		int kind; // 0: speech, 1: standalone audio event
		int id;
		int side;
		char[4] sample;
		int startTick;
		string mapFolder;
	}
	Array!TriggerSound triggerSounds;
	static bool triggerSoundMatches(ref TriggerSound sound,int kind,int id,int side,char[4] sample,int startTick,string mapFolder){
		return sound.kind==kind&&sound.id==id&&sound.side==side&&sound.sample==sample&&sound.startTick==startTick&&sound.mapFolder==mapFolder;
	}
	void startTriggerSound(int kind,int id,int side,char[4] sample,int startTick,string mapFolder){
		auto filename=genericSpeechSample(sample,mapFolder);
		if(!filename.length) return;
		auto source=makeSource();
		if(!source.valid) return;
		source.gain=soundGain;
		source.buffer=getBuffer(filename);
		if(!gamePaused) source.play(); // (otherwise once the game continues)
		triggerSounds~=TriggerSound(source,kind,id,side,sample,startTick,mapFolder);
	}
	void reconcileTriggerSounds(ObjectState!B state,int renderSide){
		for(int i=0;i<triggerSounds.length;){
			bool keep=false;
			foreach(ref speech;state.trig.speeches){
				if(speech.startTick>=0&&triggerSoundMatches(triggerSounds[i],0,speech.id,speech.side,speech.sample,speech.startTick,state.map.mapFolder)){
					keep=true;
					break;
				}
			}
			if(!keep) foreach(ref event;state.trig.audioEvents){
				if(triggerSoundMatches(triggerSounds[i],1,event.id,event.side,event.sample,event.startTick,state.map.mapFolder)){
					keep=true;
					break;
				}
			}
			if(keep){
				i++;
				continue;
			}
			triggerSounds[i].source.release();
			swap(triggerSounds[i],triggerSounds[$-1]);
			triggerSounds.length=triggerSounds.length-1;
		}
		foreach(ref speech;state.trig.speeches){
			if(speech.startTick<0) continue;
			bool found=false;
			foreach(ref sound;triggerSounds.data){
				if(triggerSoundMatches(sound,0,speech.id,speech.side,speech.sample,speech.startTick,state.map.mapFolder)){
					found=true;
					break;
				}
			}
			if(!found) startTriggerSound(0,speech.id,speech.side,speech.sample,speech.startTick,state.map.mapFolder);
		}
		foreach(ref event;state.trig.audioEvents){
			bool found=false;
			foreach(ref sound;triggerSounds.data){
				if(triggerSoundMatches(sound,1,event.id,event.side,event.sample,event.startTick,state.map.mapFolder)){
					found=true;
					break;
				}
			}
			if(!found) startTriggerSound(1,event.id,event.side,event.sample,event.startTick,state.map.mapFolder);
		}
	}
	void playTriggerSample(char[4] sample,string mapFolder){
		auto filename=genericSpeechSample(sample,mapFolder);
		if(!filename.length) return;
		auto source=makeSource();
		if(!source.valid) return;
		source.gain=soundGain;
		source.buffer=getBuffer(filename);
		source.play();
		sounds0~=Sound0(source,1.0f,true);
	}

	// sample of the loading screen (the loading screen stays while it plays, unless skipped)
	Source loadingSampleSource;
	bool hasLoadingSample=false;
	void playLoadingSample(string filename){
		stopLoadingSample();
		if(!device) return;
		loadingSampleSource=makeSource();
		if(!loadingSampleSource.valid) return;
		loadingSampleSource.gain=soundGain;
		loadingSampleSource.buffer=getBuffer(filename);
		loadingSampleSource.play();
		hasLoadingSample=true;
	}
	bool loadingSamplePlaying(){
		return hasLoadingSample&&loadingSampleSource.isPlaying;
	}
	void stopLoadingSample(){
		if(!hasLoadingSample) return;
		loadingSampleSource.stop();
		loadingSampleSource.release();
		hasLoadingSample=false;
	}

	// speech history (game menu, form hist): sample of the entry that is shown (stopped when another one is shown or the form is closed)
	Source historySampleSource;
	bool hasHistorySample=false;
	void playHistorySample(char[4] sample,string mapFolder){
		stopHistorySample();
		if(!device) return;
		auto filename=genericSpeechSample(sample,mapFolder);
		if(!filename.length) return;
		historySampleSource=makeSource();
		if(!historySampleSource.valid) return;
		historySampleSource.gain=soundGain;
		historySampleSource.buffer=getBuffer(filename);
		historySampleSource.play();
		hasHistorySample=true;
	}
	void stopHistorySample(){
		if(!hasHistorySample) return;
		historySampleSource.stop();
		historySampleSource.release();
		hasHistorySample=false;
	}
	// speech in the game (trigger speech and audio events, dialog sounds such as those of the advisor)
	bool speechPlaying(){
		foreach(ref sound;triggerSounds.data) if(sound.source.isPlaying) return true;
		return dialogSource.isPlaying;
	}

	Source dialogSource;
	struct DialogSound{
		char[4] sound;
		DialogPriority priority;
	}
	Queue!DialogSound dialogQueue;
	DialogSound currentDialogSound;
	void queueDialogSound(char[4] sound,DialogPriority priority){
		Lwhile: while(!dialogQueue.empty){
			final switch(dialogPolicy(dialogQueue.back.priority,priority)){
				case DialogPolicy.queue: break Lwhile;
				case DialogPolicy.interruptPrevious: goto case DialogPolicy.ignorePrevious;
				case DialogPolicy.ignorePrevious: dialogQueue.popBack(); break;
				case DialogPolicy.ignoreCurrent: return;
			}
		}
		if(currentDialogSound!=DialogSound.init){
			final switch(dialogPolicy(currentDialogSound.priority,priority)){
				case DialogPolicy.queue: break;
				case DialogPolicy.interruptPrevious:
					dialogSource.stop();
					currentDialogSound=DialogSound.init;
					break;
				case DialogPolicy.ignorePrevious: break;
				case DialogPolicy.ignoreCurrent: return;
			}
		}
		dialogQueue.push(DialogSound(sound,priority));
	}

	struct Sound0{
		Source source;
		float gain=1.0f; // (relative to soundGain)
		bool game=false; // a sound of the game (paused with it), not of the menus
	}
	Array!Sound0 sounds0;
	void playSound(char[4] sound,float gain=1.0f,bool game=false){
		auto source=makeSource();
		if(!source.valid) return;
		gain=soundGainFactor(gain);
		source.gain=soundGain*gain;
		source.buffer=getBuffer(sound);
		source.play();
		sounds0~=Sound0(source,gain,game);
	}
	// 3D sounds: distances from the sample (Source.setDistances)
	static float maxDistance(float distanceScale){ return maxSoundDistance*distanceScale; }
	Source makeSource3D(BufferWithDuration buffer,float gain){
		auto source=makeSource();
		if(!source.valid) return source;
		source.gain=soundGain*gain*_3dSoundVolumeMultiplier;
		source.buffer=buffer;
		source.setDistances(buffer.distanceScale);
		return source;
	}
	struct Sound1{
		Source source;
		Vector3f position;
		float gain=1.0f;
		float distanceScale=1.0f;
	}
	Array!Sound1 sounds1;
	void playSoundAt(char[4] sound,Vector3f position,float gain=1.0f){
		gain=soundGainFactor(gain);
		auto buffer=getBufferWithDuration(sound);
		auto source=makeSource3D(buffer,gain);
		if(!source.valid) return;
		sounds1~=Sound1(source,position,gain,buffer.distanceScale);
	}
	struct Sound2{
		Source source;
		int id;
		float gain=1.0f;
		float distanceScale=1.0f;
	}
	Array!Sound2 sounds2;
	void playSoundAt(char[4] sound,int id,float gain=1.0f)in{
		assert(id>0);
	}do{
		gain=soundGainFactor(gain);
		auto buffer=getBufferWithDuration(sound);
		auto source=makeSource3D(buffer,gain);
		if(!source.valid) return;
		sounds2~=Sound2(source,id,gain,buffer.distanceScale);
	}
	struct LoopSound{
		Source source;
		int id;
		float gain=1.0f;
		float distanceScale=1.0f;
		bool far=false; // beyond the maximum distance: stopped (as in the original, Sound.dll 0x12002ee2)
	}
	Array!LoopSound sounds3;
	void loopSoundAt(BufferWithDuration buffer,int id,float gain=1.0f){
		gain=soundGainFactor(gain);
		auto source=makeSource3D(buffer,gain);
		if(!source.valid) return;
		source.looping=true;
		sounds3~=LoopSound(source,id,gain,buffer.distanceScale);
	}
	void loopSoundAt(char[4] sound,int id,float gain=1.0f){
		loopSoundAt(getBufferWithDuration(sound),id,gain);
	}
	enum loopingSoundGain=0.75f; // (looping sounds of buildings)
	void loopingSoundSetup(StaticObject!B object){
		auto sound=object.sacObject.loopingSound;
		if(sound!="\0\0\0\0") loopSoundAt(sound,object.id,loopingSoundGain);
	}
	// leaving a game: its sounds stop (the music continues)
	void stopGameSounds(){ // (sounds0, e.g. the click of the button, play out)
		foreach(i;0..sounds1.length) sounds1[i].source.release();
		sounds1.length=0;
		foreach(i;0..sounds2.length) sounds2[i].source.release();
		sounds2.length=0;
		foreach(i;0..sounds3.length) sounds3[i].source.release();
		sounds3.length=0;
		foreach(i;0..oldSounds3.length) oldSounds3[i].source.release();
		oldSounds3.length=0;
		foreach(i;0..triggerSounds.length) triggerSounds[i].source.release();
		triggerSounds.length=0;
		while(!dialogQueue.empty) dialogQueue.popBack();
		dialogSource.stop();
		currentDialogSound=DialogSound.init;
		stopLoadingSample();
		stopHistorySample();
		gamePaused=false;
	}
	void deleteLoopingSounds(){
		foreach(i;0..sounds3.length)
			sounds3[i].source.release();
		sounds3.length=0;
	}
	void stopSoundsAt(int id){ // TODO: linear search good?
		for(int i=0;i<sounds2.length;){
			if(sounds2[i].id==id){
				sounds2[i].source.release();
				swap(sounds2[i],sounds2[$-1]);
				sounds2.length=sounds2.length-1;
				continue;
			}
			i++;
		}
		for(int i=0;i<sounds3.length;){
			if(sounds3[i].id==id){
				sounds3[i].source.release();
				swap(sounds3[i],sounds3[$-1]);
				sounds3.length=sounds3.length-1;
				continue;
			}
			i++;
		}
	}

	Array!LoopSound oldSounds3;
	void updateAudioAfterRollback(ObjectState!B state,int renderSide){
		oldSounds3.length=0;
		swap(sounds3,oldSounds3);
		sort!"a.id<b.id"(oldSounds3.data);
		static void updateLoopingSound(StaticObject!B object,AudioBackend self,ObjectState!B state){
			auto sound=object.sacObject.loopingSound;
			if(sound=="\0\0\0\0"||!object.isActive(state)) return;
			size_t l=-1,r=self.oldSounds3.length;
			auto buffer=self.getBufferWithDuration(sound);
			while(l+1<r){
				auto m=l+(r-l)/2;
				if(self.oldSounds3[m].id<object.id) l=m;
				else if(self.oldSounds3[m].id!=object.id) r=m;
				else if(self.oldSounds3[m].source.id!=0){
					auto oldBuffer=self.oldSounds3[m].source.buffer;
					if(oldBuffer==buffer.buffer){
						self.sounds3~=self.oldSounds3[m];
						self.oldSounds3[m].source.id=0;
						return;
					}else break;
				}else break;
			}
			self.loopSoundAt(buffer,object.id,loopingSoundGain); // (as in loopingSoundSetup)
		}
		state.eachStatic!updateLoopingSound(this,state);
		foreach(i;0..oldSounds3.length)
			if(oldSounds3[i].source.id!=0)
				oldSounds3[i].source.release();
	}

	void updateSounds(Duration dt,Matrix4f viewMatrix,ObjectState!B state,int renderSide){
		reconcileTriggerSounds(state,renderSide);
		if(!gamePaused&&!dialogSource.isPlaying){
			currentDialogSound=DialogSound.init;
			if(!dialogQueue.empty){
				currentDialogSound=dialogQueue.removeFront();
				auto sound=currentDialogSound.sound;
				auto buffer=getBuffer(sound);
				dialogSource.gain=soundGain;
				dialogSource.buffer=buffer;
				dialogSource.play();
			}
		}
		releaseFinishedSounds0();
		for(int i=0;i<sounds1.length;){
			auto position=sounds1[i].position*viewMatrix;
			sounds1[i].source.position=position;
			if(sounds1[i].source.isInitial){
				if(!gamePaused){
					if(tooFarToStart(position,sounds1[i].distanceScale)) sounds1[i].source.stop(); // (removed below)
					else sounds1[i].source.play();
				}
			}
			if(finished(sounds1[i].source)){
				swap(sounds1[i],sounds1[$-1]);
				sounds1[$-1].source.release();
				sounds1.length=sounds1.length-1;
				continue;
			}
			i++;
		}
		for(int i=0;i<sounds2.length;){
			auto position=Vector3f(0.0f,0.0f,0.0f);
			if(state.targetTypeFromId(sounds2[i].id).among(TargetType.creature,TargetType.building)){
				position=state.objectById!((obj)=>obj.center)(sounds2[i].id)*viewMatrix;
				sounds2[i].source.position=position;
			}
			if(sounds2[i].source.isInitial){
				if(!gamePaused){
					if(tooFarToStart(position,sounds2[i].distanceScale)) sounds2[i].source.stop(); // (removed below)
					else sounds2[i].source.play();
				}
			}
			if(finished(sounds2[i].source)){
				swap(sounds2[i],sounds2[$-1]);
				sounds2[$-1].source.release();
				sounds2.length=sounds2.length-1;
				continue;
			}
			i++;
		}
		for(int i=0;i<sounds3.length;){
			if(!state.targetTypeFromId(sounds3[i].id).among(TargetType.creature,TargetType.building)){
				swap(sounds3[i],sounds3[$-1]);
				sounds3[$-1].source.stop();
				sounds3[$-1].source.release();
				sounds3.length=sounds3.length-1;
				continue;
			}
			auto position=state.objectById!((obj)=>obj.center)(sounds3[i].id)*viewMatrix;
			sounds3[i].source.position=position;
			// as in the original (Sound.dll 0x12002ee2, 0x12002680): a looping sound stops beyond the maximum distance + 5
			// and starts again from the beginning closer than the maximum distance - 5
			auto distance=position.length, maxDistance=maxDistance(sounds3[i].distanceScale);
			if(!sounds3[i].far&&distance>maxDistance+loopHysteresis) sounds3[i].far=true;
			else if(sounds3[i].far&&distance<maxDistance-loopHysteresis) sounds3[i].far=false;
			if(sounds3[i].far){
				if(!sounds3[i].source.isInitial&&!finished(sounds3[i].source)) sounds3[i].source.stop();
			}else if(!gamePaused&&(sounds3[i].source.isInitial||finished(sounds3[i].source)))
				sounds3[i].source.play();
			i++;
		}
	}
	enum loopHysteresis=5.0f;
	// as in the original (Sound.dll 0x12004150): a 3D sound that is not looping does not start farther than 1.25·maximum distance
	// (listener at the origin of the view space)
	static bool tooFarToStart(Vector3f viewPosition,float distanceScale){
		return viewPosition.length>1.25f*maxDistance(distanceScale);
	}

	void update(Duration dt,Matrix4f viewMatrix,ObjectState!B state,int renderSide){
		updateTheme(dt);
		updateSounds(dt,viewMatrix,state,renderSide);
	}
	void release(){
		foreach(ref theme;themes) theme.release();
		sacrifice1.release();
		defeat.release();
		victory.release();
		foreach(i;0..sounds0.length) sounds0[i].source.release();
		sounds0.length=0;
		foreach(i;0..sounds1.length) sounds1[i].source.release();
		sounds1.length=0;
		foreach(i;0..sounds2.length) sounds2[i].source.release();
		sounds2.length=0;
		foreach(i;0..sounds3.length) sounds3[i].source.release();
		sounds3.length=0;
		foreach(i;0..triggerSounds.length) triggerSounds[i].source.release();
		triggerSounds.length=0;
		dialogSource.release();
		stopLoadingSample();
		stopHistorySample();
		// (after the sources: a buffer that a source still uses cannot be deleted)
		foreach(k,v;buffers) v.release();
		foreach(k,v;fileBuffers) v.release();
		buffers=null;
		fileBuffers=null;
	}
	~this(){ release(); }
}
