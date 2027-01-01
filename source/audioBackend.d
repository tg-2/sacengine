// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

import dlib.math;
import std.algorithm: sort, swap, among, min, max;
import std.math: isNaN;
import derelict.openal.al: AL_PAUSED, AL_STOPPED;
import core.time: Duration;
import audio, samp, nttData, sacobject, levl, state;
import trig_state: shownSpeechSample, speechSampleDuration;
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
	// gains of music and sounds, and of speech: while a speech of a trigger or of the advisor plays, everything else is quieter
	float musicGain;
	float soundGain;
	float speechGain;
	float baseMusicGain;
	float baseSoundGain;
	float fadeGain=1.0f; // original (0x407df5): sounds and speech, not the music, become silent while a trigger fades the screen
	float startFade=0.0f; // (the same at the start of a game, see SacScene.updateStartFade)
	float duckGain=1.0f;
	float musicDuckGain=1.0f; // follows duckGain² (updateMusicDuckGain)
	float themeGain=1.0f;
	enum _3dSoundVolumeMultiplier=1.0f;
	this(float volume,float musicVolume,float soundVolume){
		baseMusicGain=musicGain=volume*musicVolume;
		baseSoundGain=speechGain=soundGain=volume*soundVolume;
		themes[Theme.normal]=MP3(godThemes[currentTileset]);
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

		eventSounds.reserve(64);
		newEventSounds.reserve(64);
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
		baseMusicGain=volume*musicVolume;
		baseSoundGain=volume*soundVolume;
		applyVolume();
	}
	private void applyVolume(){
		musicGain=musicDuckGain*baseMusicGain;
		speechGain=fadeGain*baseSoundGain;
		soundGain=duckGain*speechGain;
		if(currentTheme!=Theme.none) themes[currentTheme].source.gain=(nextTheme!=currentTheme?themeGain:1.0f)*musicGain;
		foreach(ref sound;sounds0.data) sound.source.gain=soundGain*sound.gain;
		foreach(ref sound;eventSounds.data) if(sound.source.valid) sound.source.gain=soundGain*sound.gain*sound.fade;
		foreach(ref sound;endedEventSounds.data) sound.source.gain=soundGain*sound.gain;
		foreach(ref sound;sounds3.data) sound.source.gain=soundGain*sound.gain;
		foreach(ref sound;triggerSounds.data) sound.source.gain=sound.kind==0?speechGain:soundGain;
		dialogSource.gain=dialogGain;
		if(hasLoadingSample) loadingSampleSource.gain=baseSoundGain;
		if(hasHistorySample) historySampleSource.gain=speechGain;
	}
	enum advisorDuckGain=0.5f;
	private bool advisorSpeaking(){ return currentDialogSound.priority>=DialogPriority.advisorAnnoy; }
	// (what lowers the other sounds is not lowered by itself, original: Sound.dll 0x12004bdf)
	private float dialogGain(){ return advisorSpeaking?speechGain*min(duckGain/advisorDuckGain,1.0f):soundGain; }
	// original: 0x45c6b0 (speech of creatures), 0x473910 (other speakers) and 0x461011 (advisor), Sound.dll 0x12004cb0, 0x12004b80
	// (the responses of creatures to commands do not lower the other sounds)
	private void updateDuckGain(ObjectState!B state){
		float gain=1.0f;
		auto speaking=state&&!gamePaused; // (speech pauses with the game: the music, which keeps playing, is not lowered for all of the pause)
		if(speaking&&advisorSpeaking&&!finished(dialogSource)) gain=advisorDuckGain;
		if(speaking) foreach(ref sound;triggerSounds.data)
			if(sound.kind==0&&!finished(sound.source)) gain=min(gain,sound.attached?0.3f:0.5f);
		auto newFadeGain=state?1.0f-max(0.0f,min(max(state.trig.fade.amount,startFade),1.0f)):1.0f;
		if(gain==duckGain&&newFadeGain==fadeGain) return;
		duckGain=gain;
		fadeGain=newFadeGain;
		applyVolume();
	}
	// original: the music goes to duckGain² with a speed of 1/0.25s, and back with 1/2s (Sound.dll 0x12005460, 0x120053a0)
	private void updateMusicDuckGain(Duration dt){
		auto target=duckGain*duckGain;
		if(musicDuckGain==target) return;
		auto time=dt.total!"hnsecs"*1e-7f;
		if(musicDuckGain>target) musicDuckGain=max(target,musicDuckGain-time/0.25f);
		else musicDuckGain=min(target,musicDuckGain+time/2.0f);
		applyVolume();
	}
	// gain of a sound relative to the sound volume: as in the original (volume·127, at most 127), a sound is never louder than full volume
	// (factors > 1 in the game code made sounds carry further with the former linear attenuation)
	static float soundGainFactor(float gain){ return min(gain,1.0f); }

	// the game state is paused (game menu without a network, a paused network game): the sounds of the game pause with it,
	// the music and the sounds of the menus keep playing
	bool gamePaused=false;
	private static void pauseOrResume(ref Source source,bool paused){
		if(!source.valid) return;
		if(paused){
			if(source.isPlaying) source.pause();
		}else if(source.state==AL_PAUSED||source.isInitial&&source.buffer.id!=0) source.play();
	}
	// (speech pauses, 0x473fcd, but the sample of the question that pauses the game still plays, 0x47e01e)
	bool triggerSamplesPaused=false;
	bool triggerSoundPaused(int kind){ return kind==1?triggerSamplesPaused:gamePaused; }
	void setGamePaused(bool paused,bool question=false){
		if(triggerSamplesPaused!=(paused&&!question)){
			triggerSamplesPaused=paused&&!question;
			foreach(ref sound;triggerSounds.data) if(sound.kind==1) pauseOrResume(sound.source,triggerSamplesPaused);
		}
		if(gamePaused==paused) return;
		gamePaused=paused;
		foreach(ref sound;triggerSounds.data) if(sound.kind!=1) pauseOrResume(sound.source,paused);
		foreach(ref sound;sounds0.data) if(sound.game) pauseOrResume(sound.source,paused);
		foreach(ref sound;eventSounds.data) if(sound.started) pauseOrResume(sound.source,paused); // (not started yet: reconcileEventSounds)
		foreach(ref sound;endedEventSounds.data) pauseOrResume(sound.source,paused);
		foreach(ref sound;sounds3.data) if(!sound.source.isInitial) pauseOrResume(sound.source,paused);
		foreach(ref loop;fadingSounds3.data) pauseOrResume(loop.sound.source,paused);
		if(paused||currentDialogSound!=DialogSound.init) pauseOrResume(dialogSource,paused);
	}
	// Replays: the sounds of the game follow the speed (a faster sound is higher), and go backwards when the replay does (from a
	// reversed copy of the sample). Each of them is at the point that belongs to the frame that is shown. The music keeps its speed.
	bool replaying=false;
	private float replayVelocity=1.0f; // (relative to the game, negative: backwards)
	private int replayJumps=0;
	@property bool reversed(){ return replayVelocity<0.0f; }
	private static float speedOf(float velocity){ return velocity<0.0f?-velocity:velocity; }
	private @property float pitch(){ return replaying?min(speedOf(replayVelocity),maxPitch):1.0f; }
	// jumps: changes when the frames that are shown are not consecutive
	void setReplay(float velocity,int jumps,ObjectState!B state,int renderSide){
		auto restart=!replaying&&velocity!=1.0f||jumps!=replayJumps||(velocity<0.0f)!=reversed;
		auto speedChanged=velocity!=replayVelocity;
		replaying=true;
		replayVelocity=velocity;
		replayJumps=jumps;
		if(restart){
			releaseEventSounds();
			foreach(ref sound;triggerSounds.data) sound.source.release();
			triggerSounds.length=0;
			stopDialog();
			updateAudioAfterRollback(state,renderSide);
		}else if(reversed) updateAudioAfterRollback(state,renderSide); // (nothing tells when a building gets its sound)
		if(currentTheme!=Theme.none) themes[currentTheme].setReversed(reversed);
		if(!speedChanged) return;
		static void setPitch(ref Source source,float pitch){ if(source.valid) source.pitch=pitch; }
		foreach(ref sound;eventSounds.data) setPitch(sound.source,pitch);
		foreach(ref sound;endedEventSounds.data) setPitch(sound.source,pitch);
		foreach(ref sound;triggerSounds.data) setPitch(sound.source,pitch);
		foreach(ref sound;sounds3.data) setPitch(sound.source,pitch);
		foreach(ref loop;fadingSounds3.data) setPitch(loop.sound.source,pitch);
		setPitch(dialogSource,pitch);
	}
	private void stopDialog(){
		while(!dialogQueue.empty) dialogQueue.popBack();
		if(dialogSource.valid) dialogSource.stop();
		currentDialogSound=DialogSound.init;
	}
	// where a sound that started this many seconds ago is in its (possibly reversed) buffer, returns false if it is not heard: it is over,
	// or backwards, it has not begun
	private bool replayOffset(float elapsed,float seconds,out float offset){
		if(elapsed>=seconds) return false;
		offset=max(0.0f,reversed?seconds-elapsed:elapsed);
		return true;
	}
	// The speed of the sounds is not exactly the one of the replay (e.g. if the computer or the sound system does not support more).
	private void correctOffset(ref Source source,float elapsed,float seconds,bool loop){
		if(!replaying||replayVelocity==1.0f) return;
		if(loop) return; // (not noticeable)
		float expected;
		if(!replayOffset(elapsed,seconds,expected)) return;
		auto difference=source.offset-expected;
		auto tolerance=0.2f*max(1.0f,speedOf(replayVelocity));
		if(difference<-tolerance||tolerance<difference) source.offset=expected;
	}
	// The answers of creatures to commands, backwards (forwards: queueDialogSound). Only one at a time: the first one that is found.
	// started: the frame where it began, heard when the replay comes to its end (see ReplayControl.Voice)
	void playReversedVoice(char[4] sound,int started,int frame){
		if(gamePaused||!device||!dialogSource.valid||dialogSource.isPlaying) return;
		float offset;
		auto buffer=getBufferWithDuration(sound,true);
		if(!replayOffset(float(frame-started)/updateFPS,buffer.seconds,offset)||buffer.seconds-offset<0.1f) return;
		currentDialogSound=DialogSound(sound,DialogPriority.response);
		dialogSource.gain=dialogGain;
		dialogSource.buffer=buffer;
		dialogSource.pitch=pitch;
		dialogSource.offset=offset;
		dialogSource.play();
	}
	enum longestVoice=5*updateFPS; // (frames)

	// a sound that has ended (not one that is paused or has not started yet)
	static bool finished(ref Source source){ return source.state==AL_STOPPED; }
	private void startTheme(){ // (from its beginning, or backwards from its end)
		themes[currentTheme].setReversed(reversed);
		themes[currentTheme].source.gain=musicGain;
		themes[currentTheme].play();
	}
	void playThemeOnce(Theme next){
		if(themeAfter==Theme.none){
			if(nextTheme!=Theme.none) themeAfter=nextTheme;
			else themeAfter=currentTheme;
		}
		if(currentTheme!=Theme.none) themes[currentTheme].stop();
		currentTheme=nextTheme=next;
		startTheme();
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
		updateMusicDuckGain(dt);
		if(nextTheme!=currentTheme){
			if(currentTheme==Theme.none){
				currentTheme=nextTheme;
				startTheme();
			}else{
				themeGain-=(1.0f/fadeOutTime)*(dt.total!"hnsecs"*1e-7);
				if(themeGain<=0.0f){
					themeGain=1.0f;
					themes[currentTheme].stop();
					themes[currentTheme].source.gain=musicGain;
					currentTheme=nextTheme;
					if(currentTheme!=Theme.none){
						startTheme();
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
						themeAfter=Theme.none;
						startTheme();
					}else themes[currentTheme].source.play();
				}
			}
		}
	}

	struct BufferWithDuration{
		Buffer buffer;
		int duration;
		float seconds=0.0f; // (exact)
		float distanceScale=1.0f; // (SampHeader.distanceScale)
		alias buffer this;
	}
	static float distanceScale(Samp samp){
		auto scale=samp.header.distanceScale;
		return scale>0.0f&&scale<float.infinity?scale:1.0f;
	}
	static BufferWithDuration[char[4]] buffers;
	static BufferWithDuration[string] fileBuffers;
	static BufferWithDuration[char[4]] reversedBuffers; // (see setReplay)
	static BufferWithDuration[string] reversedFileBuffers;

	// the voices were changed: these samples are loaded again when they are played next (the buffers can still be playing)
	static void voicesChanged(string[char[4]] previous){
		foreach(sound;buffers.keys) if(previous.get(sound,null)!=samps.get(sound,null)) buffers.remove(sound);
		foreach(sound;reversedBuffers.keys) if(previous.get(sound,null)!=samps.get(sound,null)) reversedBuffers.remove(sound);
	}
	private static BufferWithDuration makeBufferWithDuration(Samp samp,bool reversed){
		auto byteRate=short.sizeof*samp.header.channels*samp.header.sampleRate;
		auto seconds=byteRate?cast(float)samp.data.length/byteRate:0.0f;
		return BufferWithDuration(makeBuffer(reversed?reversedSamp(samp):samp),sampDuration(samp,updateFPS),seconds,distanceScale(samp));
	}
	static BufferWithDuration getBufferWithDuration(char[4] sound,bool reversed=false){
		auto loaded=reversed?&reversedBuffers:&buffers;
		if(auto buffer=sound in *loaded) return *buffer;
		import frameprof: timeLoad, LoadKind;
		auto timer=timeLoad(LoadKind.sound,sound[]);
		import sounddurations: referenceSoundDuration;
		auto file=sound in samps; // (null: a voice that is not installed, it is still part of the game state, see nttData.sampleExists)
		auto samp=file?loadSAMP(*file):silentSamp(referenceSoundDuration(sound),updateFPS);
		return (*loaded)[sound]=makeBufferWithDuration(samp,reversed);
	}
	static BufferWithDuration getBufferWithDuration(string filename,bool reversed=false){
		auto loaded=reversed?&reversedFileBuffers:&fileBuffers;
		if(auto buffer=filename in *loaded) return *buffer;
		import frameprof: timeLoad, LoadKind;
		auto timer=timeLoad(LoadKind.sound,filename);
		auto samp=loadSAMP(filename);
		return (*loaded)[filename]=makeBufferWithDuration(samp,reversed);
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
		int kind; // 0: speech, 1: standalone audio event, 2, 3: the picture of a speaking god appears, disappears
		int id;
		int side;
		char[4] sample;
		int startTick;
		string mapFolder;
		int duration=-1; // trigger ticks (-1: until the speech is removed)
		bool ended=false; // removed from the trigger state after its duration: plays out (a longer localized voice is not cut)
		bool attached=false; // speech of a creature
		bool longer=false; // speech: takes longer than the voice that the game waits for (see TriggerState.speechDurations)
	}
	Array!TriggerSound triggerSounds;
	static bool triggerSoundMatches(ref TriggerSound sound,int kind,int id,int side,char[4] sample,int startTick,string mapFolder){
		return sound.kind==kind&&sound.id==id&&sound.side==side&&sound.sample==sample&&sound.startTick==startTick&&sound.mapFolder==mapFolder;
	}
	// tick: now, soundTick: when the sample started
	void startTriggerSound(int kind,int id,int side,char[4] sample,int startTick,string mapFolder,int duration,int tick,int soundTick,bool attached=false,int expectedDuration=int.max){
		string filename=null;
		if(kind<2){
			filename=shownSpeechSample(sample,mapFolder);
			if(!filename.length) return;
		}else if(sample !in samps) return;
		auto buffer=kind<2?getBufferWithDuration(filename,reversed):getBufferWithDuration(sample,reversed);
		auto offset=0.0f;
		if(replaying&&!replayOffset(float(tick-soundTick)/updateFPS,buffer.seconds,offset)) return;
		auto source=makeSource();
		if(!source.valid) return;
		source.gain=kind==0?speechGain:soundGain;
		source.buffer=buffer;
		if(replaying){
			source.pitch=pitch;
			if(offset>0.0f) source.offset=offset;
		}
		auto longer=kind==0&&buffer.duration>expectedDuration;
		// (a voice in another language than the one of the map in a network game, or than the one of a recording: it plays out, but only
		// until the next speech, so that they are not heard at the same time)
		if(kind==0) for(size_t i=0;i<triggerSounds.length;){
			if(triggerSounds[i].ended&&triggerSounds[i].longer&&triggerSounds[i].side==side){
				triggerSounds[i].source.release();
				swap(triggerSounds[i],triggerSounds[$-1]);
				triggerSounds.length=triggerSounds.length-1;
			}else i++;
		}
		if(!triggerSoundPaused(kind)) source.play(); // (otherwise once the game continues)
		triggerSounds~=TriggerSound(source,kind,id,side,sample,startTick,mapFolder,duration,false,attached,longer);
	}
	enum char[4] godAppearsSound="adog",godDisappearsSound="ddog"; // (original: 0x473400)
	void reconcileTriggerSounds(ObjectState!B state,int renderSide){
		for(int i=0;i<triggerSounds.length;){
			if(triggerSounds[i].ended){
				if(!finished(triggerSounds[i].source)){
					i++;
					continue;
				}
				triggerSounds[i].source.release();
				swap(triggerSounds[i],triggerSounds[$-1]);
				triggerSounds.length=triggerSounds.length-1;
				continue;
			}
			bool keep=false;
			foreach(ref speech;state.trig.speeches){
				if(speech.startTick>=0&&triggerSoundMatches(triggerSounds[i],0,speech.id,speech.side,speech.sample,speech.startTick,state.map.mapFolder)){
					keep=!(speech.cutSample&&speech.closeTick>=0);
					break;
				}
				if(triggerSounds[i].kind>=2&&triggerSounds[i].id==speech.id&&triggerSounds[i].startTick==(triggerSounds[i].kind==2?speech.startTick:speech.closeTick)){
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
			// removed after its duration (not skipped or undone by a rollback): it plays out
			auto duration=triggerSounds[i].duration;
			if(duration>=0&&state.trig.tick-triggerSounds[i].startTick>=duration&&!finished(triggerSounds[i].source)){
				triggerSounds[i].ended=true;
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
				if(!sound.ended&&triggerSoundMatches(sound,0,speech.id,speech.side,speech.sample,speech.startTick,state.map.mapFolder)){
					found=true;
					break;
				}
			}
			// (gods: the sample starts once their picture has appeared, and is not started any more while it disappears)
			if(!found&&speech.closeTick<0&&state.trig.tick>=speech.startTick+speech.intro)
				startTriggerSound(0,speech.id,speech.side,speech.sample,speech.startTick,state.map.mapFolder,speech.cutSample||speech.duration<0?-1:speech.intro+speech.duration,state.trig.tick,speech.startTick+speech.intro,speech.kind.among(TriggerSpeechKind.creature,TriggerSpeechKind.sampleOnly)!=0,
				                  speechSampleDuration(speech.sample,state));
			void godSound(int kind,char[4] sample,int startTick){
				foreach(ref sound;triggerSounds.data)
					if(triggerSoundMatches(sound,kind,speech.id,speech.side,sample,startTick,state.map.mapFolder)) return;
				startTriggerSound(kind,speech.id,speech.side,sample,startTick,state.map.mapFolder,0,state.trig.tick,startTick);
			}
			if(speech.kind==TriggerSpeechKind.god){ // (not in the first tick of disappearing, because the next speech may follow at once, 0x47421a)
				if(speech.intro>0&&state.trig.tick<speech.startTick+speech.intro) godSound(2,godAppearsSound,speech.startTick);
				if(speech.closeTick>=0&&state.trig.tick>speech.closeTick) godSound(3,godDisappearsSound,speech.closeTick);
			}
		}
		foreach(ref event;state.trig.audioEvents){
			bool found=false;
			foreach(ref sound;triggerSounds.data){
				if(!sound.ended&&triggerSoundMatches(sound,1,event.id,event.side,event.sample,event.startTick,state.map.mapFolder)){
					found=true;
					break;
				}
			}
			if(!found) startTriggerSound(1,event.id,event.side,event.sample,event.startTick,state.map.mapFolder,event.duration,state.trig.tick,event.startTick);
		}
	}
	void playTriggerSample(char[4] sample,string mapFolder){
		auto filename=shownSpeechSample(sample,mapFolder);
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
		loadingSampleSource.gain=baseSoundGain;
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
		auto filename=shownSpeechSample(sample,mapFolder);
		if(!filename.length) return;
		historySampleSource=makeSource();
		if(!historySampleSource.valid) return;
		historySampleSource.gain=speechGain;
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
	void dropQueuedAdvisorSounds(){ // (what is already playing goes on)
		foreach(_;0..dialogQueue.last-dialogQueue.first){
			auto sound=dialogQueue.removeFront();
			if(sound.priority<DialogPriority.advisorAnnoy) dialogQueue.push(sound);
		}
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
		if(replaying) source.pitch=pitch;
		source.setDistances(buffer.distanceScale);
		return source;
	}
	// sounds of the game state (ObjectState.obj.soundEvents), see reconcileEventSounds
	struct EventSound{
		int id;
		char[4] sample;
		int startFrame;
		int duration;
		int object;
		bool flat;
		bool loop;
		bool started=false; // started (or skipped: too far, heard by another side, already over)
		Source source; // (invalid once the sound has ended or if it is not played)
		Vector3f position=Vector3f(0.0f,0.0f,0.0f); // (in the view space for 3D sounds)
		float gain=1.0f;
		float distanceScale=1.0f;
		float seconds=0.0f; // of the local sample
		float fade=1.0f; // SoundEvent.fade
		bool far=false; // loops: beyond the maximum distance (as in LoopSound)
	}
	Array!EventSound eventSounds; // (sorted by id, as the events)
	Array!EventSound newEventSounds;
	Array!EventSound endedEventSounds; // events that have ended in the state while the sound still plays
	struct LoopSound{
		Source source;
		int id;
		float gain=1.0f;
		float distanceScale=1.0f;
		bool far=false; // beyond the maximum distance: stopped (as in the original, Sound.dll 0x12002ee2)
		Vector3f position; // (world space, not a number before the first update)
	}
	Array!LoopSound sounds3;
	// looping sounds of buildings that are gone or inactive fade out over 1 s where they were (original: Sound.dll 0x12002460)
	struct FadingLoop{
		LoopSound sound;
		float fade=1.0f;
	}
	Array!FadingLoop fadingSounds3;
	private void fadeOutLoop(ref LoopSound sound){
		if(!sound.source.valid) return;
		if(sound.far||sound.source.isInitial||finished(sound.source)||isNaN(sound.position.x)) sound.source.release(); // (not heard)
		else fadingSounds3~=FadingLoop(sound);
	}
	private void releaseFadingLoops(){
		foreach(ref loop;fadingSounds3.data) loop.sound.source.release();
		fadingSounds3.length=0;
	}
	private void updateFadingLoops(Duration dt,Matrix4f viewMatrix){
		if(gamePaused) return;
		for(int i=0;i<fadingSounds3.length;){
			auto loop=&fadingSounds3.data[i];
			loop.fade-=dt.total!"hnsecs"*1e-7f;
			if(loop.fade<=0.0f){
				loop.sound.source.release();
				swap(fadingSounds3[i],fadingSounds3[$-1]);
				fadingSounds3.length=fadingSounds3.length-1;
				continue;
			}
			loop.sound.source.gain=soundGain*loop.sound.gain*loop.fade;
			loop.sound.source.position=loop.sound.position*viewMatrix;
			i++;
		}
	}
	void loopSoundAt(BufferWithDuration buffer,int id,float gain=1.0f){
		gain=soundGainFactor(gain);
		auto source=makeSource3D(buffer,gain);
		if(!source.valid) return;
		source.looping=true;
		sounds3~=LoopSound(source,id,gain,buffer.distanceScale);
	}
	void loopSoundAt(char[4] sound,int id,float gain=1.0f){
		loopSoundAt(getBufferWithDuration(sound,reversed),id,gain);
	}
	enum loopingSoundGain=0.75f; // (looping sounds of buildings)
	void loopingSoundSetup(StaticObject!B object){
		auto sound=object.sacObject.loopingSound;
		if(sound!="\0\0\0\0") loopSoundAt(sound,object.id,loopingSoundGain);
	}
	// leaving a game: its sounds stop (the music continues)
	void stopGameSounds(){ // (sounds0, e.g. the click of the button, play out)
		releaseEventSounds();
		foreach(i;0..sounds3.length) sounds3[i].source.release();
		sounds3.length=0;
		foreach(i;0..oldSounds3.length) oldSounds3[i].source.release();
		oldSounds3.length=0;
		foreach(i;0..triggerSounds.length) triggerSounds[i].source.release();
		triggerSounds.length=0;
		stopDialog();
		updateDuckGain(null);
		stopLoadingSample();
		stopHistorySample();
		gamePaused=triggerSamplesPaused=false;
		if(replaying){
			replaying=false;
			replayVelocity=1.0f;
			if(currentTheme!=Theme.none) themes[currentTheme].setReversed(false);
		}
	}
	void deleteLoopingSounds(){
		foreach(i;0..sounds3.length)
			sounds3[i].source.release();
		sounds3.length=0;
	}
	void releaseEventSounds(){
		releaseFadingLoops();
		foreach(ref sound;eventSounds.data) sound.source.release();
		eventSounds.length=0;
		foreach(ref sound;endedEventSounds.data) sound.source.release();
		endedEventSounds.length=0;
	}
	void stopSoundsAt(int id){ // looping sounds (the other sounds of the object are sound events)
		for(int i=0;i<sounds3.length;){
			if(sounds3[i].id==id){
				fadeOutLoop(sounds3[i]);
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
			auto buffer=self.getBufferWithDuration(sound,self.reversed);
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
				fadeOutLoop(oldSounds3[i]);
	}

	void updateSounds(Duration dt,Matrix4f viewMatrix,ObjectState!B state,int renderSide){
		reconcileTriggerSounds(state,renderSide);
		if(!gamePaused&&!dialogSource.isPlaying){
			currentDialogSound=DialogSound.init;
			if(!dialogQueue.empty){
				currentDialogSound=dialogQueue.removeFront();
				auto sound=currentDialogSound.sound;
				auto buffer=getBuffer(sound);
				dialogSource.gain=dialogGain;
				dialogSource.buffer=buffer;
				dialogSource.pitch=pitch;
				dialogSource.play();
			}
		}
		updateDuckGain(state);
		releaseFinishedSounds0();
		reconcileEventSounds(viewMatrix,state,renderSide);
		for(int i=0;i<sounds3.length;){
			if(!state.targetTypeFromId(sounds3[i].id).among(TargetType.creature,TargetType.building)){
				fadeOutLoop(sounds3[i]);
				swap(sounds3[i],sounds3[$-1]);
				sounds3.length=sounds3.length-1;
				continue;
			}
			sounds3[i].position=state.objectById!((obj)=>obj.center)(sounds3[i].id);
			auto position=sounds3[i].position*viewMatrix;
			if(!Source.validPosition(position)){ // (the source stays where it was, see Source.position)
				warnInvalidPosition(state.objectById!((obj)=>obj.sacObject.loopingSound)(sounds3[i].id),state.frame);
				i++;
				continue;
			}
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
		updateFadingLoops(dt,viewMatrix);
	}
	enum loopHysteresis=5.0f;
	// (once for each sample: this is an error in the game state or in the camera)
	bool[char[4]] warnedSamples;
	void warnInvalidPosition(char[4] sample,int frame){
		if(sample in warnedSamples) return;
		warnedSamples[sample]=true;
		import std.stdio: stderr;
		stderr.writeln("warning: invalid position of sound '",sample[],"' in frame ",frame);
	}

	// the sounds of the game state: the events (sorted by id) are matched with the sounds (sorted by id as well) by id,
	// sample and start frame. A new event starts at the point it has reached (frames caught up, rollbacks, replays);
	// a sound whose event is removed before its end (stopSound, a rollback) stops at once; a sound whose event has ended
	// (e.g. a longer localized voice) plays out
	void reconcileEventSounds(Matrix4f viewMatrix,ObjectState!B state,int renderSide){
		auto events=state.obj.soundEvents.data;
		auto frame=state.frame;
		newEventSounds.length=0;
		size_t j=0;
		void endSound(ref EventSound sound){
			if(!sound.source.valid) return;
			// (backwards: the sound is at its start, it may be a bit late)
			auto ended=reversed?frame<=sound.startFrame:frame>=sound.startFrame+sound.duration&&speedOf(replayVelocity)<=2.0f;
			if(sound.started&&!sound.loop&&ended&&!finished(sound.source)){
				endedEventSounds~=sound; // (plays out)
				return;
			}
			sound.source.release();
		}
		foreach(ref event;events){
			while(j<eventSounds.length&&eventSounds[j].id<event.id) endSound(eventSounds[j++]);
			if(j<eventSounds.length&&eventSounds[j].id==event.id){
				auto sound=&eventSounds[j++];
				if(sound.sample==event.sample&&sound.startFrame==event.startFrame){
					newEventSounds~=*sound;
					newEventSounds[$-1].duration=event.duration; // (a loop that fades out ends)
					continue;
				}
				sound.source.release(); // (a different event after a rollback)
			}
			newEventSounds~=makeEventSound(event,renderSide);
		}
		while(j<eventSounds.length) endSound(eventSounds[j++]);
		swap(eventSounds,newEventSounds);
		newEventSounds.length=0;
		assert(eventSounds.length==events.length);
		foreach(i,ref sound;eventSounds.data){
			if(!sound.source.valid) continue;
			if(!sound.flat){
				sound.object=events[i].object;
				if(sound.object){
					if(state.targetTypeFromId(sound.object).among(TargetType.creature,TargetType.building))
						sound.position=state.objectById!((obj)=>obj.center)(sound.object)*viewMatrix;
					else if(!sound.started) continue; // (the object is gone, no known position)
				}else{
					sound.position=events[i].position*viewMatrix;
					if(events[i].flags&SoundEventFlags.range) sound.position=closestToListener(sound.position,events[i].end*viewMatrix);
				}
				if(!Source.validPosition(sound.position)){ // (not heard until it is valid, see Source.position)
					warnInvalidPosition(sound.sample,frame);
					if(sound.started&&!sound.loop) sound.source.release();
					else{
						if(sound.started) sound.source.stop();
						sound.started=false; // (loops start again once the position is valid)
					}
					continue;
				}
				sound.source.position=sound.position;
			}
			auto fade=events[i].fade(frame), gain=soundGainFactor(events[i].gain);
			if(fade!=sound.fade||gain!=sound.gain||!sound.started){
				sound.fade=fade;
				sound.gain=gain;
				sound.source.gain=soundGain*sound.gain*fade;
			}
			if(sound.loop&&!sound.flat){
				// as the looping sounds of buildings: stops beyond the maximum distance + 5, starts again closer than the maximum distance - 5
				auto distance=sound.position.length, maxDistance=maxDistance(sound.distanceScale);
				if(!sound.far&&distance>maxDistance+loopHysteresis) sound.far=true;
				else if(sound.far&&distance<maxDistance-loopHysteresis) sound.far=false;
				if(sound.far){
					if(sound.started){
						sound.source.stop(); // (played before, so this is AL_STOPPED)
						sound.started=false;
					}
					continue;
				}
			}
			if(!sound.started){
				if(gamePaused) continue; // (starts once the game continues, at the point it has reached then)
				startEventSound(sound,frame);
			}else if(finished(sound.source)) sound.source.release();
			else if(replaying) correctOffset(sound.source,float(frame-sound.startFrame)/updateFPS,sound.seconds,sound.loop);
		}
		for(int i=0;i<endedEventSounds.length;){
			if(finished(endedEventSounds[i].source)){
				endedEventSounds[i].source.release();
				swap(endedEventSounds[i],endedEventSounds[$-1]);
				endedEventSounds.length=endedEventSounds.length-1;
				continue;
			}
			i++;
		}
	}
	// (listener at the origin of the view space)
	static Vector3f closestToListener(Vector3f a,Vector3f b){
		auto direction=b-a;
		auto lengthsqr=direction.lengthsqr;
		if(!(lengthsqr>0.0f)) return a;
		return a+min(1.0f,max(0.0f,-dot(a,direction)/lengthsqr))*direction;
	}
	EventSound makeEventSound(ref SoundEvent event,int renderSide){
		auto flat=!!(event.flags&SoundEventFlags.flat), loop=!!(event.flags&SoundEventFlags.loop);
		auto sound=EventSound(event.id,event.sample,event.startFrame,event.duration,event.object,flat,loop);
		if(flat&&event.side!=-1&&event.side!=renderSide){
			sound.started=true; // (not heard by this side)
			return sound;
		}
		auto buffer=getBufferWithDuration(event.sample,reversed);
		sound.gain=soundGainFactor(event.gain);
		sound.distanceScale=buffer.distanceScale;
		sound.seconds=buffer.seconds;
		if(flat){
			sound.source=makeSource();
			if(!sound.source.valid) return sound;
			sound.source.gain=soundGain*sound.gain;
			sound.source.buffer=buffer;
			if(replaying) sound.source.pitch=pitch;
		}else sound.source=makeSource3D(buffer,sound.gain);
		if(sound.source.valid&&loop) sound.source.looping=true;
		return sound;
	}
	void startEventSound(ref EventSound sound,int frame){
		auto elapsed=float(frame-sound.startFrame)/updateFPS; // (> 0 if the event started in frames that were caught up)
		if(sound.loop&&sound.seconds>0.0f) elapsed%=sound.seconds;
		float offset;
		auto heard=replayOffset(elapsed,sound.seconds,offset);
		if(!heard&&reversed) return; // (backwards: the sample is shorter than the event, it starts later)
		sound.started=true;
		if(!heard||!sound.flat&&!sound.loop&&tooFarToStart(sound.position,sound.distanceScale)){
			sound.source.release();
			return;
		}
		if(offset>0.0f) sound.source.offset=offset;
		sound.source.play();
	}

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
		releaseEventSounds();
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
		foreach(k,v;reversedBuffers) v.release();
		foreach(k,v;reversedFileBuffers) v.release();
		buffers=reversedBuffers=null;
		fileBuffers=reversedFileBuffers=null;
	}
	~this(){ release(); }
}
