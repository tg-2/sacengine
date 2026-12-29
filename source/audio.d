// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

module audio;
import derelict.openal.al;
version(SacEngineMPG123) import derelict.mpg123;
version(SacEngineAudioFormats) import audioformats;
import core.stdc.stdio;
import dlib.math;
import std.exception;
import util,samp;
import std.conv: text;

__gshared ALCdevice* device;
__gshared ALCcontext* context;
bool loadAudio(string deviceName=null){ // (deviceName: OpenAL output device, null: the default one)
	import derelict.util.exception: DerelictException;
	try{
		DerelictAL.load();
		import std.string: toStringz;
		if(deviceName.length){
			device=alcOpenDevice(deviceName.toStringz);
			if(!device){
				import std.stdio;
				stderr.writeln("warning: could not open audio device '",deviceName,"', using the default one");
			}
		}
		if(!device) device=alcOpenDevice(null);
		if(!device) return false;
		context=alcCreateContext(device,null);
		auto ok=alcMakeContextCurrent(context);
		if(!ok) return false;
		listenerPosition=Vector3f(0.0f,0.0f,0.0f);
		listenerVelocity=Vector3f(0.0f,0.0f,0.0f);
		listenerOrientation=Quaternionf.identity();
		// as the original (Sound.dll over Miles, DirectSound3D provider): full volume up to the minimum distance, then
		// minimum distance/distance, no further attenuation beyond the maximum distance (see Source.setDistances)
		alDistanceModel(AL_INVERSE_DISTANCE_CLAMPED);
		version(SacEngineMPG123){
			DerelictMPG123.load();
			mpg123_init();
		}
		return true;
	}catch(DerelictException e){
		import std.stdio;
		stderr.writeln(e.msg);
		return false;
	}
}
void unloadAudio(){
	if(!device) return;
	alcMakeContextCurrent(null);
	alcDestroyContext(context);
	alcCloseDevice(device);
	device=null;
	context=null;
}
// OpenAL output devices (Options, sound: "provider"), empty if OpenAL is not loaded
string[] audioDevices(){
	if(!DerelictAL.isLoaded) return [];
	auto all=alcIsExtensionPresent(null,"ALC_ENUMERATE_ALL_EXT");
	auto list=alcGetString(null,all?ALC_ALL_DEVICES_SPECIFIER:ALC_DEVICE_SPECIFIER);
	string[] result;
	if(!list) return result;
	import core.stdc.string: strlen;
	while(*list){ // (names separated by 0, the list ends with two)
		auto length=strlen(list);
		result~=list[0..length].idup;
		list+=length+1;
	}
	return result;
}
// name of the device in use, null if there is none
string currentAudioDevice(){
	if(!device) return null;
	auto all=alcIsExtensionPresent(device,"ALC_ENUMERATE_ALL_EXT");
	auto name=alcGetString(device,all?ALC_ALL_DEVICES_SPECIFIER:ALC_DEVICE_SPECIFIER);
	if(!name) return null;
	import core.stdc.string: strlen;
	return name[0..strlen(name)].idup;
}
// changes the output device while sounds, buffers and the context are kept (OpenAL Soft: ALC_SOFT_reopen_device),
// returns false if that is not possible (the device stays as it was)
bool reopenAudioDevice(string deviceName){ // (null: the default device)
	if(!device||!alcIsExtensionPresent(device,"ALC_SOFT_reopen_device")) return false;
	alias ReopenDevice=extern(C) ALCboolean function(ALCdevice*,const(ALCchar)*,const(ALCint)*) nothrow @nogc;
	auto reopen=cast(ReopenDevice)alcGetProcAddress(device,"alcReopenDeviceSOFT");
	if(!reopen) return false;
	import std.string: toStringz;
	return !!reopen(device,deviceName.length?deviceName.toStringz:null,null);
}
// gain of everything that is heard (end of the game: the volume fades out together with the screen, Sacrifice.exe 0x407d00)
void setListenerGain(float gain){
	listenerGain=gain;
	updateListenerGain();
}
// nothing is heard, but sounds and music go on (--mute-when-inactive)
void setListenerMuted(bool muted){
	if(listenerMuted==muted) return;
	listenerMuted=muted;
	updateListenerGain();
}
private float listenerGain=1.0f;
private bool listenerMuted=false;
private void updateListenerGain(){
	if(!device) return;
	alListenerf(AL_GAIN,listenerMuted?0.0f:listenerGain);
}
private{
	@property void listenerPosition(Vector3f position){
		alListenerfv(AL_POSITION,position.arrayof.ptr);
	}
	@property void listenerVelocity(Vector3f velocity){
		alListenerfv(AL_VELOCITY,velocity.arrayof.ptr);
	}
	@property void listenerOrientation(Quaternionf orientation){
		Vector3f[2] atUp=[rotate(orientation,Vector3f(0.0f,0.0f,-1.0f)),rotate(orientation,Vector3f(0.0f,1.0f,0.0f))];
		alListenerfv(AL_ORIENTATION,atUp[0].arrayof.ptr);
	}
}

enum minSoundDistance=20.0f, maxSoundDistance=200.0f; // (multiplied by the distance scale of the sample)

struct Buffer{
	ALuint id=-1;
	void release(){ if(device&&alIsBuffer(id)){ alDeleteBuffers(1,&id); id=-1; } } // TODO: do this better?
}

Buffer makeBuffer(Samp samp){
	Buffer buffer;
	if(!device) return buffer;
	enforce(samp.header.channels==1||samp.header.channels==2,text("sound sample has invalid channel count ",samp.header.channels));
	auto format=samp.header.channels==1?AL_FORMAT_MONO16:AL_FORMAT_STEREO16;
	alGetError(); // (clears an earlier error)
	alGenBuffers(1,&buffer.id);
	if(alGetError()!=AL_NO_ERROR) return Buffer.init;
	alBufferData(buffer.id,format,samp.data.ptr,cast(int)samp.data.length,samp.header.sampleRate);
	if(alGetError()!=AL_NO_ERROR) buffer.release();
	return buffer;
}

struct Source{
	ALuint id=-1;
	@property bool valid()const{ return id!=0&&id!=ALuint.max; } // (makeSource failed, e.g. no free sources, or released)
	@property ALenum state(){
		ALenum result;
		alGetSourcei(id,AL_SOURCE_STATE,&result);
		return result;
	}
	@property bool isPlaying(){ return state==AL_PLAYING; }
	@property bool isInitial(){ return state==AL_INITIAL; }
	@property void pitch(float p){ alSourcef(id,AL_PITCH,p); }
	@property void gain(float g){ alSourcef(id,AL_GAIN,g); }
	// Some OpenAL implementations (the wrap_oal.dll of Creative that comes with the Windows builds) do not check for positions
	// that are not a number or infinite: everything is silent while such a source plays, and the source stays like this even
	// if its position is valid again. So such positions are never set (the source stays where it was).
	static bool validPosition(Vector3f pos){
		foreach(x;pos.arrayof) if(!(-float.max<=x&&x<=float.max)) return false;
		return true;
	}
	@property void position(Vector3f pos){
		if(!validPosition(pos)) return;
		alSourcefv(id,AL_POSITION,pos.arrayof.ptr);
	}
	@property void velocity(Vector3f vel){ alSourcefv(id,AL_VELOCITY,vel.arrayof.ptr); }
	@property void looping(bool lp){ alSourcei(id,AL_LOOPING,lp?AL_TRUE:AL_FALSE); }
	// distances of a 3D sound as in the original (Sound.dll 0x120042b0, 0x12002bd0): minimum 20·scale, maximum 200·scale,
	// scale from the SAMP header (SampHeader.distanceScale)
	void setDistances(float scale){
		alSourcef(id,AL_REFERENCE_DISTANCE,minSoundDistance*scale);
		alSourcef(id,AL_MAX_DISTANCE,maxSoundDistance*scale);
		alSourcef(id,AL_ROLLOFF_FACTOR,1.0f);
	}
	@property Buffer buffer(){ ALint bid; alGetSourcei(id,AL_BUFFER,&bid); return Buffer(bid); }
	@property void buffer(Buffer buffer){ alSourcei(id,AL_BUFFER,buffer.id); }
	void play(){ alSourcePlay(id); }
	void pause(){ alSourcePause(id); }
	void stop(){ alSourceStop(id); }
	void release(){ if(device&&alIsSource(id)){ alDeleteSources(1,&id); id=-1; } } // TODO: do this better?
}

Source makeSource(){
	Source source;
	if(!device) return source;
	alGetError(); // (clears an earlier error)
	alGenSources(1,&source.id);
	if(alGetError()!=AL_NO_ERROR) return Source.init;
	source.pitch=1.0f;
	source.gain=1.0f;
	source.position=Vector3f(0.0f,0.0f,0.0f);
	source.velocity=Vector3f(0.0f,0.0f,0.0f);
	source.looping=false;
	source.setDistances(1.0f);
	return source;
}

version(SacEngineMPG123){
struct MP3{
	ALuint[4] buffer;
	enum channels=2;
	enum byteRate=44100*channels*short.sizeof;
	enum chunkSize=byteRate; // one second of playback
	Source source;
	mpg123_handle* handle;
	this(string filename){
		alGenBuffers(buffer.length,buffer.ptr);
		source=makeSource();
		int err;
		handle=mpg123_new(null,&err);
		if(!handle) return;
		mpg123_format_none(handle);
		mpg123_format(handle,44100,2,mpg123_enc_enum.MPG123_ENC_SIGNED_16);
		import std.string:toStringz;
		if(mpg123_open(handle,filename.toStringz)!=MPG123_OK){ // e.g. missing file
			mpg123_delete(handle);
			handle=null;
			return;
		}
		initialize();
	}
	private bool read(ALuint buffer,bool finish){
		ubyte[chunkSize] mp3data;
		size_t done;
		int err=mpg123_read(handle,mp3data.ptr,chunkSize,&done);
		bool finished=err==MPG123_DONE;
		if(finished&&!finish) mpg123_seek(handle,0,SEEK_SET);
		alBufferData(buffer,AL_FORMAT_STEREO16,mp3data.ptr,cast(int)done,44100);
		return finished&&finish;
	}
	void initialize(){
		foreach(i;0..buffer.length) read(buffer[i],false);
		alSourceQueueBuffers(source.id,buffer.length,buffer.ptr);
	}
	bool feed(bool finish=false){
		if(!handle) return true; // no file loaded: behave as if finished
		ALint processed;
		alGetSourcei(source.id,AL_BUFFERS_PROCESSED,&processed);
		foreach(_;0..processed){
			ALuint current;
			alSourceUnqueueBuffers(source.id,1,&current);
			auto finished=read(current,finish);
			alSourceQueueBuffers(source.id,1,&current);
			if(finished) return true;
		}
		return false;
	}
	void play(){
		source.play();
	}
	void pause(){
		source.pause();
	}
	void stop(){
		source.stop();
		rewind();
	}
	void rewind(){
		if(!handle) return; // no file loaded
		mpg123_seek(handle,0,SEEK_SET);
		ALint queued;
		alGetSourcei(source.id,AL_BUFFERS_QUEUED,&queued);
		for(ALuint dummy;queued>0;queued--)
			alSourceUnqueueBuffers(source.id,1,&dummy);
		initialize();
	}
	void release(){
		if(!handle) return;
		alDeleteBuffers(buffer.length,buffer.ptr);
		source.release();
		mpg123_close(handle);
		mpg123_delete(handle);
		handle=null;
	}
	~this(){ release(); }
}
}else version(SacEngineAudioFormats){
struct MP3{
	ALuint[4] buffer;
	enum channels=2;
	enum byteRate=44100*channels*float.sizeof;
	enum chunkSize=byteRate; // one second of playback
	Source source;
	AudioStream stream;
	bool initialized=false;
	this(string filename){
		alGenBuffers(buffer.length,buffer.ptr);
		source=makeSource();
		stream.openFromFile(filename);
		if(stream.isError||stream.getNumChannels()!=channels){ // e.g. missing file
			import std.stdio: stderr;
			stderr.writeln("warning: cannot play the music file '",filename,"'");
			return;
		}
		initialize();
		initialized=true;
	}
	private bool read(ALuint buffer,bool finish){
		float[chunkSize/float.sizeof] mp3data;
		auto done=stream.readSamplesFloat(mp3data[]);
		bool finished=done==0;
		if(finished&&!finish) stream.seekPosition(0);
		alBufferData(buffer,AL_FORMAT_STEREO_FLOAT32,mp3data.ptr,cast(int)(done*channels*float.sizeof),44100);
		return finished&&finish;
	}
	void initialize(){
		foreach(i;0..buffer.length) read(buffer[i],false);
		alSourceQueueBuffers(source.id,buffer.length,buffer.ptr);
	}
	bool feed(bool finish=false){
		if(!initialized) return true; // no file loaded: behave as if finished
		ALint processed;
		alGetSourcei(source.id,AL_BUFFERS_PROCESSED,&processed);
		foreach(_;0..processed){
			ALuint current;
			alSourceUnqueueBuffers(source.id,1,&current);
			auto finished=read(current,finish);
			alSourceQueueBuffers(source.id,1,&current);
			if(finished) return true;
		}
		return false;
	}
	void play(){
		source.play();
	}
	void pause(){
		source.pause();
	}
	void stop(){
		source.stop();
		rewind();
	}
	void rewind(){
		if(!initialized) return; // no file loaded
		stream.seekPosition(0);
		ALint queued;
		alGetSourcei(source.id,AL_BUFFERS_QUEUED,&queued);
		for(ALuint dummy;queued>0;queued--)
			alSourceUnqueueBuffers(source.id,1,&dummy);
		initialize();
	}
	void release(){
		if(!initialized) return;
		alDeleteBuffers(buffer.length,buffer.ptr);
		source.release();
		destroy(stream);
		initialized=false;
	}
	~this(){ release(); }
}
}else static assert(0,"no mp3 library selected");


void testAudio(){
	auto sample=loadSAMP("extracted/sounds/SFX_.WAD!/ambi.FLDR/afir.SAMP");
	auto buffer=makeBuffer(sample);
	auto source=makeSource();
	source.looping=true;
	source.buffer=buffer;
	source.play();
	scope(exit){
		source.release();
		buffer.release();
	}
	auto mp3=MP3("extracted/music/stratos_normal.mp3");
	mp3.play();
	while(true){
		import core.thread;
		mp3.feed();
		Thread.sleep(dur!"msecs"(500));
	}
}
