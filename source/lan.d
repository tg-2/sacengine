// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// Games on the local network (or ZeroTier network): the host of a game broadcasts an advertisement a few times per second,
// the LAN form (jgam) lists the games whose advertisements arrive.
// An advertisement starts with "SacEngine COMMIT hosted game", which is enough to join with an empty address (Network.joinGame),
// followed by a zero byte and texts that are separated by zero bytes: id, name of the host, map, players, slots, state (lobby or playing).
// Additional texts and what follows a second zero byte in a row are ignored.

import network, util;
import std.algorithm, std.range, std.conv, std.exception, std.string: indexOf;
import std.utf: validate, strideBack;
import core.time;

enum maxAdvertisement=512; // (bytes)
enum maxHostLength=64, maxMapLength=96;

struct LanGame{
	string commit;
	string id; // (the same game can arrive from several addresses of its host)
	string host, map;
	int players, slots;
	bool playing;
	string address;
	MonoTime seen;
}

private string shortened(const(char)[] text,size_t maxLength){ // (whole characters)
	while(text.length>maxLength) text=text[0..$-strideBack(text)];
	return text.idup;
}

string newLanId(){
	import std.random: Random, unpredictableSeed, uniform;
	auto random=Random(unpredictableSeed);
	string result;
	foreach(i;0..16) result~="0123456789abcdef"[uniform(0,16,random)];
	return result;
}

Array!ubyte advertisement(string commit,ref LanGame game){
	Array!ubyte result;
	void put(scope const(char)[] text){ foreach(char c;text) if(c) result~=cast(ubyte)c; }
	put("SacEngine "); put(commit); put(" hosted game");
	foreach(text;[game.id,shortened(game.host,maxHostLength),shortened(game.map,maxMapLength),game.players.to!string,game.slots.to!string,game.playing?"playing":"lobby"]){
		result~=ubyte(0);
		put(text.length?text:" "); // (no two zero bytes in a row)
	}
	assert(result.length<=maxAdvertisement);
	return result;
}

// what arrives can be anything
bool parseAdvertisement(scope const(ubyte)[] data,out LanGame game){
	enum prefix="SacEngine ", suffix=" hosted game";
	auto zero=data.countUntil(ubyte(0));
	auto first=cast(const(char)[])(zero==-1?data:data[0..zero]);
	if(!first.startsWith(prefix)||!first.endsWith(suffix)||first.length<prefix.length+suffix.length) return false;
	static string cleaned(const(char)[] text,size_t maxLength){
		import std.uni: isControl;
		validate(text);
		return shortened(text.map!(c=>c.isControl?' ':c).to!string,maxLength);
	}
	try{
		game.commit=cleaned(first[prefix.length..$-suffix.length],64);
		string[] texts;
		if(zero!=-1) foreach(part;data[zero+1..$].splitter(ubyte(0))){
			if(!part.length||texts.length>=6) break;
			texts~=cleaned(cast(const(char)[])part,maxMapLength);
		}
		if(texts.length<6) return true; // (without details)
		game.id=texts[0];
		game.host=shortened(texts[1],maxHostLength);
		if(game.host==" ") game.host=null;
		game.map=texts[2]==" "?null:texts[2];
		game.players=clamp(texts[3].to!int,0,playerLimit);
		game.slots=clamp(texts[4].to!int,0,playerLimit);
		game.playing=texts[5]=="playing";
		return true;
	}catch(Exception) return false; // (bad encoding or number)
}

// the games that can be heard (LAN form)
struct LanGames{
	enum timeout=2.seconds; // (advertisements arrive every 0.2 s)
	enum maxGames=64;
	LanGame[] games; // (in the order in which they were found)
	string error;
	private Broadcaster broadcaster;
	private bool open=false;
	void start(ulong zerotierNetwork){
		close();
		open=true;
		broadcaster=Broadcaster.init;
		broadcaster.make(zerotierNetwork,!!zerotierNetwork);
	}
	void close(){
		if(open) broadcaster.closeListener();
		open=false;
		games=null;
		error=null;
	}
	void step(){
		if(!open) return;
		auto time=MonoTime.currTime;
		try{
			ubyte[maxAdvertisement] buffer;
			foreach(i;0..256){ // (at most this many at once)
				string from;
				auto length=broadcaster.listen(buffer[],from);
				if(length<=0) break;
				LanGame game;
				if(!parseAdvertisement(buffer[0..length],game)) continue;
				game.address=from;
				game.seen=time;
				add(game);
			}
		}catch(Exception e){ // (e.g. the port cannot be used)
			error=e.msg;
			broadcaster.closeListener();
			open=false;
		}
		games=games.filter!((ref game)=>time-game.seen<timeout).array;
	}
	private void add(ref LanGame game){
		foreach(ref known;games) if(game.id.length?known.id==game.id:known.address==game.address){
			if(known.address!=game.address&&game.seen-known.seen<1.seconds) return; // (another address of the same computer)
			known=game;
			return;
		}
		if(games.length<maxGames) games~=game;
	}
}
