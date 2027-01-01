// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

import relay: RelayLink,RelayedConnection,RelayGame;
import internet: ServerLogin,sendMessage;
import lan: LanGame,newLanId,advertisement,maxAdvertisement;
import std.algorithm, std.range, std.stdio, std.conv, std.exception, core.thread;
import std.traits: Unqual;
import util;
import options,sacspell,state,controller;
import ntts: God;
import bots.shiny: SideType;

struct NetworkCommand{
	CommandType type;
	int side;
	int wizard;
	int creature;
	char[4] spell;
	Target target;
	float targetFacing;
	Formation formation;
	int group;
	int triggerId;
	int triggerChoice;
	SideType sideType;
	int id;
	CommandQueueing queueing;
}

bool isValidCommand(B)(ref Command!B command){
	// TODO: defend comprehensively
	return CommandType.min<=command.type&&command.type<=CommandType.max;
}
// the players of a network game can have different languages, therefore it always uses the durations of its GameInit
// (the name of a wizard only changes before the game is sent to the players, see Lobby.takeContinuedSeats)
bool isNetworkCommand(CommandType type)nothrow{ return !type.among(CommandType.setSpeechDurations,CommandType.setWizardName); }
bool isCommandWithRaw(CommandType type)nothrow{
	final switch(type) with(CommandType){
		case none: return false;
		case moveForward,moveBackward,stopMoving,turnLeft,turnRight,stopTurning: return false;
		case clearSelection,select,selectAll,automaticSelectAll,toggleSelection,automaticToggleSelection,addAllToSelection,automaticAddAllToSelection: return false;
		case defineGroup,addToGroup,selectGroup,automaticSelectGroup: return false;
		case setFormation: return false;
		case retreat,capture,move,guard,guardArea,attack,advance,turnToFace,triggerResponse,cinematicIdle: return false;
		case castSpell,useAbility: return false;
		case dropSoul: return false;
		case surrender,setSideType: return false;
		case chatMessage: return true;
		case setSpeechDurations,setWizardName: return false; // (never sent, see isNetworkCommand)
	}
}

Command!B fromNetworkImpl(B)(NetworkCommand networkCommand){
	Command!B command;
	static assert(networkCommand.tupleof.length==command.tupleof.length-2);
	static assert(__traits(identifier,command.tupleof[$-2])=="speechDurations"&&__traits(identifier,command.tupleof[$-1])=="chatMessage");
	static foreach(i;0..command.tupleof.length-2){
		static assert(__traits(identifier,command.tupleof[i])==__traits(identifier,networkCommand.tupleof[i]));
		static if(is(typeof(command.tupleof[i])==SacSpell!B)){
			command.tupleof[i]=networkCommand.tupleof[i]!="\0\0\0\0"?SacSpell!B.get(networkCommand.tupleof[i]):null;
		}else command.tupleof[i]=networkCommand.tupleof[i];
	}
	return command;
}

Command!B fromNetwork(B)(NetworkCommand networkCommand){
	enforce(!isCommandWithRaw(networkCommand.type)&&isNetworkCommand(networkCommand.type));
	auto command=fromNetworkImpl!B(networkCommand);
	if(isValidCommand(command)) return command;
	return Command!B.init;
}

Command!B fromNetworkRaw(B)(NetworkCommand networkCommand,scope ubyte[] rawData){
	enforce(isCommandWithRaw(networkCommand.type));
	auto command=fromNetworkImpl!B(networkCommand);
	switch(command.type){
		case CommandType.chatMessage:
			import serialize_;
			deserialize(command.chatMessage,ObjectState!B.init,rawData);
			break;
		default: enforce(0,"TODO");
	}
	if(isValidCommand(command)) return command;
	return Command!B.init;
}

NetworkCommand toNetwork(B)(ref Command!B command)in{
	assert(isValidCommand(command)&&isNetworkCommand(command.type));
}do{
	NetworkCommand networkCommand;
	static assert(networkCommand.tupleof.length==command.tupleof.length-2);
	static assert(__traits(identifier,command.tupleof[$-2])=="speechDurations"&&__traits(identifier,command.tupleof[$-1])=="chatMessage");
	static foreach(i;0..command.tupleof.length-2){
		static assert(__traits(identifier,command.tupleof[i])==__traits(identifier,networkCommand.tupleof[i]));
		static if(is(typeof(command.tupleof[i])==SacSpell!B)){
			networkCommand.tupleof[i]=command.tupleof[i]?command.tupleof[i].tag:"\0\0\0\0";
		}else networkCommand.tupleof[i]=command.tupleof[i];
	}
	return networkCommand;
}

void withRawCommandData(B)(ref Command!B command,scope void delegate(scope ubyte[]) dg)in{
	assert(isValidCommand(command));
	assert(isCommandWithRaw(command.type));
}do{
	enforce(isCommandWithRaw(command.type));
	switch(command.type){
		case CommandType.chatMessage:
			import serialize_;
			command.chatMessage.serialized(dg);
			break;
		default: enforce(0,"TODO");
	}
}

enum PacketPurpose{
	peerToPeer,  // message from one peer to another
	hostMessage, // message from host
	hostQuery,   // message to host
	broadcast,   // messages that need to be received in consistent order by all other peers
}

enum PacketType{
	// peer to peer
	nop,
	disconnect,
	ping,
	ack,
	// host message
	updatePlayerId,
	updateSlot,
	sendMap,
	sendState,
	initGame,
	loadGame,
	startGame,
	setFrame,
	nudgeTimer,
	resetCommitted,
	requestStatusUpdate,
	confirmSynch,
	// host query
	join,
	checkSynch,
	logDesynch,
	// broadcast
	updateSetting,
	clearArraySetting,
	appendArraySetting,
	confirmArraySetting,
	setMap,
	appendMap,
	confirmMap,
	updateStatus,
	command,
	commandRaw,
	commit,
	jsonCommand,
	jsonResponse,
	// broadcast
	updateLoadingProgress,
	// host message
	lobbyState,
	lobbyMessage,
	// host query
	lobbyAction,
	// between the relay and a player (see relay.d), who is the host of the game or one of its guests
	relayHost, // to a player: it hosts the game from now on
	relayGuest, // to a player: another player hosts the game from now on
	relayPeerJoined, // to the host: a guest connected
	relayPeerLeft, // to the host: a guest disconnected
	relayData, // to the host and back: data of a guest, to a guest: data of the host
	relayToHost, // from a guest: data for the host
	relayHostReady, // from the host: it hosts the game now
	relayClose, // from the host: disconnect a guest
	relayRank, // from the host: which player a guest is, and how well it could replace the host
	relayHandOver, // from the host: a guest should host the game instead
	relayHostLost, // from a guest: nothing arrives from the host anymore
	// between a dedicated server and a player
	serverMessage, // (see internet.d)
	// broadcast (at the end: the numbers of the packets above are also used by dedicated servers)
	playerView, // camera and mouse of a player (see playerview.d)
	restartVote, // a player wants to play the game again (see Network.requestRestart)
	// host message
	restartGame, // all players want to play the game again: it starts anew from this game initialization
	// host query
	gameRestarted, // the player has received restartGame: what follows belongs to the new game
	commandArrivals, // when the commands of the others arrived at a player (see lagreplay.d)
	// between the host and a player who joins, before the player gets its id (see secure.identityProof)
	identityChallenge,
	identityProof,
}

enum arrayLengthLimit=4096;

PacketPurpose purposeFromType(PacketType type){
	final switch(type) with(PacketType) with(PacketPurpose){
		case nop,disconnect,ping,ack,identityChallenge,identityProof: return peerToPeer;
		case updatePlayerId,updateSlot,sendMap,sendState,initGame,loadGame,startGame,setFrame,nudgeTimer,resetCommitted,requestStatusUpdate,confirmSynch,jsonResponse,lobbyState,lobbyMessage,restartGame: return hostMessage;
		case join,checkSynch,logDesynch,jsonCommand,lobbyAction,gameRestarted: return hostQuery;
		case relayHost,relayGuest,relayPeerJoined,relayPeerLeft,relayData,relayToHost,relayHostReady,relayClose,relayRank,relayHandOver,relayHostLost,serverMessage: return peerToPeer; // (not forwarded)
		case updateSetting,clearArraySetting,appendArraySetting,confirmArraySetting,setMap,appendMap,confirmMap,updateStatus,command,commandRaw,commit,updateLoadingProgress,playerView,restartVote,commandArrivals: return broadcast;
	}
}

bool isPacketType(int type){
	return PacketType.min<=type && type<=PacketType.max;
}

bool isHeaderType(PacketType type){
	final switch(type) with(PacketType){
		case nop,disconnect,ping,ack,updatePlayerId,updateSlot: return false;
		case sendMap,sendState,initGame: return true;
		case loadGame,startGame,setFrame,nudgeTimer,resetCommitted,requestStatusUpdate,confirmSynch: return false;
		case join: return true;
		case checkSynch: return false;
		case logDesynch: return true;
		case updateSetting,clearArraySetting,appendArraySetting,confirmArraySetting,setMap,appendMap,confirmMap,updateStatus,command: return false;
		case commandRaw: return true;
		case commit: return false;
		case jsonCommand,jsonResponse: return true;
		case updateLoadingProgress: return false;
		case lobbyState,lobbyMessage,lobbyAction: return true;
		case relayHost,relayGuest,relayPeerJoined,relayPeerLeft,relayHostReady,relayClose,relayRank,relayHandOver,relayHostLost: return false;
		case relayData,relayToHost,serverMessage: return true;
		case playerView,commandArrivals,identityChallenge,identityProof: return true;
		case restartVote: return false;
		case restartGame: return true;
		case gameRestarted: return false;
	}
}

struct Packet{
	string toString(){
		final switch(type) with(PacketType){
			case nop: return "Packet.nop()";
			case disconnect: return "Packet.disconnect()";
			case ping: return text("Packet.ping(",id,")");
			case ack: return text("Packet.ack(",pingId,")");
			case updatePlayerId: return text("Packet.updatePlayerId(",id,")");
			case updateSlot: return text("Packet.updateSlot(",player,",",intValue,")");
			case sendMap: return text("Packet.sendMap(",rawDataSize,",...)");
			case sendState: return text("Packet.sendState(",rawDataSize,",...)");
			case initGame: return text("Packet.initGame(",rawDataSize,",...)");
			case loadGame: return text("Packet.loadGame()");
			case startGame: return text("Packet.startGame(",startDelay,",",startCountdown,")");
			case setFrame: return text("Packet.setFrame(",newFrame,")");
			case nudgeTimer: return text("Packet.nudgeTimer(",timerAdjustHnsecs,")");
			case resetCommitted: return text("Packet.commit(",commitPlayer,",",commitFrame,")");
			case confirmSynch: return text("Packet.confirmSynch(",synchFrame,",",synchHash,")");
			case requestStatusUpdate: return text("Packet.requestStatusUpdate(",requestedStatus,")");
			case join: return text("Packet.join(",rawDataSize,",...)");
			case checkSynch: return text("Packet.checkSynch(",synchFrame,",",synchHash,")");
			case logDesynch: return text("Packet.logDesynch(",rawDataSize,"...)");
			case updateSetting:
				auto len=0;
				while(len<optionName.length&&optionName[len]!='\0') ++len;
				switch(optionName[0..len]){
					static foreach(setting;__traits(allMembers,Settings)){{
						alias T=typeof(mixin(`Settings.`~setting));
						static if(!is(T==S[],S)){
							case setting:
								static if(is(T==int)) return text(`Packet.updateSetting!"`,setting,`"(`,player,",",intValue,")");
								else static if(is(T==bool))  return text(`Packet.updateSetting!"`,setting,`"(`,player,",",boolValue,")");
								else static if(is(T==float))  return text(`Packet.updateSetting!"`,setting,`"(`,player,",",floatValue,")");
								else static if(is(T==God)) return text(`Packet.updateSetting!"`,setting,`"(`,player,",",godValue,")");
								else static if(is(T==SideType)) return text(`Packet.updateSetting!"`,setting,`"(`,player,",",sideTypeValue,")");
								else static if(is(T==char[4]))  return text(`Packet.updateSetting!"`,setting,`"(`,player,`,"`,char4Value,`")`);
								else static assert(0);
						}
					}}
					default: return text(`Packet.updateSetting!"`,optionName[0..len],`"(?)`);
				}
			// TODO: generalize packet types on arrays and strings
			case clearArraySetting:
				auto len=0;
				while(len<optionName.length&&optionName[len]!='\0') ++len;
				return text(`Packet.clearArraySetting!"`,optionName[0..len],`"(`,player,`)`);
			case appendArraySetting:
				auto len=0;
				while(len<optionName.length&&optionName[len]!='\0') ++len;
				switch(optionName[0..len]){
					static foreach(setting;__traits(allMembers,Settings)){{
						alias T=typeof(mixin(`Settings.`~setting));
						static if(is(T==S[],S)){
							case setting:
								return text(`Packet.appendArraySetting!"`,setting,`"(`,player,`,`,getValue!S(),`)`);
						}
					}}
					default: return text(`Packet.appendArraySetting!"`,optionName[0..len],`"(?)`);
				}
			case confirmArraySetting:
				auto len=0;
				while(len<optionName.length&&optionName[len]!='\0') ++len;
				return text(`Packet.confirmArraySetting!"`,optionName[0..len],`"(`,player,`)`);
			case setMap: return text("Packet.setMap(",mapPlayer,",",mapName,")");
			case appendMap: return text("Packet.appendMap(",mapPlayer,",",mapName,")");
			case confirmMap: return text("Packet.confirmMap(",player,")");
			case updateStatus: return text("Packet.updateStatus(",player,`,PlayerStatus.`,newStatus,")");
			case command: return text("Packet.command(fromNetwork(",networkCommand,"))");
			case commandRaw: return text("Packet.commandRaw(fromNetwork(",networkCommand,"))");
			case commit: return text("Packet.commit(",commitPlayer,",",commitFrame,")");
			case jsonCommand: return text("Packet.jsonCommand(",rawDataSize,"...)");
			case jsonResponse: return text("Packet.jsonResponse(",rawDataSize,"...)");
			case updateLoadingProgress: return text("Packet.updateLoadingProgress(",player,",",loadingProgress,")");
			case lobbyState: return text("Packet.lobbyState(",rawDataSize,"...)");
			case lobbyMessage: return text("Packet.lobbyMessage(",rawDataSize,"...)");
			case lobbyAction: return text("Packet.lobbyAction(",rawDataSize,"...)");
			case relayHost: return text("Packet.relayHost(",relayPeer,",",relayPlayer,")");
			case relayGuest: return text("Packet.relayGuest(",relayPeer,",",relayPlayer,",",relayValue,")");
			case relayPeerJoined: return text("Packet.relayPeerJoined(",relayPeer,",",relayPlayer,")");
			case relayPeerLeft: return text("Packet.relayPeerLeft(",relayPeer,")");
			case relayData: return text("Packet.relayData(",relayPeer,",",rawDataSize,"...)");
			case relayToHost: return text("Packet.relayToHost(",relayPeer,",",rawDataSize,"...)");
			case relayHostReady: return text("Packet.relayHostReady(",relayPeer,")");
			case relayClose: return text("Packet.relayClose(",relayPeer,")");
			case relayRank: return text("Packet.relayRank(",relayPeer,",",relayPlayer,",",relayValue,")");
			case relayHandOver: return text("Packet.relayHandOver(",relayPeer,")");
			case relayHostLost: return text("Packet.relayHostLost(",relayPeer,")");
			case serverMessage: return text("Packet.serverMessage(",rawDataSize,"...)");
			case playerView: return text("Packet.playerView(",rawDataSize,"...)");
			case restartVote: return text("Packet.restartVote(",player,")");
			case restartGame: return text("Packet.restartGame(",rawDataSize,"...)");
			case gameRestarted: return "Packet.gameRestarted()";
			case commandArrivals: return text("Packet.commandArrivals(",rawDataSize,"...)");
			case identityChallenge: return text("Packet.identityChallenge(",rawDataSize,"...)");
			case identityProof: return text("Packet.identityProof(",rawDataSize,"...)");
		}
	}
	int size=0;
	PacketType type;
	union{
		struct{}// nop
		struct{}// disconnect
		struct{ int id; }// updatePlayerId
		struct{}// loadGame
		struct{ long startDelay; long startCountdown; } // startGame
		struct{ int newFrame; } // setFrame
		struct{ long timerAdjustHnsecs; } // nudgeTimer
		struct{ // checkSynch, confirmSynch
			int synchFrame;
			uint synchHash;
		}
		struct{ PlayerStatus requestedStatus; } // requestStatusUpdate
		struct{ long pingId; } // ping, ack
		struct{ // updateSlot, updateStatus, updateSetting, clearArraySetting, appendArraySetting, confirmArraySetting
			int player;
			union{
				struct{// updateSetting, clearArraySetting, appendArraySetting, confirmArraySetting
					char[32] optionName;
					union{
						int intValue;
						int boolValue;
						float floatValue;
						God godValue;
						SideType sideTypeValue;
						char[4] char4Value;
						char charValue;
						SpellSpec spellSpecValue;
					}
				}
				struct{
					PlayerStatus newStatus;
				}
				struct{ // updateLoadingProgress
					float loadingProgress;
				}
			}
		}
		struct{ int mapPlayer; char[32] mapName; } // setMap, appendMap, confirmMap
		struct{ // command, commandRaw. sendMap, sendState, initGame, join, logDesynch, jsonCommand, jsonResponse
			ulong rawDataSize; // commandRaw, sendMap, sendState, initGame, join, logDesynch, jsonCommand, jsonResponse, lobbyState, lobbyMessage, lobbyAction
			int frame; // command, commandRaw
			NetworkCommand networkCommand; // command, commandRaw
		}
		struct{ // commit, resetCommitted
			int commitPlayer;
			int commitFrame;
		}
		struct{ // relay...
			ulong relayDataSize; // (relayData, relayToHost: rawDataSize)
			int relayPeer; // number of the guest, or of the host (relayHost, relayGuest, relayToHost, relayHostReady, relayHostLost)
			int relayPlayer; // the guest in the game (relayHost: the previous host), -1: none
			int relayValue; // relayGuest: the player who hosts the game, relayRank: rank
		}
	}
	private template memberSize(Members...){
		template getSize(alias member){
			enum workaround=__traits(getMember, Packet, __traits(identifier, member)).offsetof; // member.offsetof does not work
			enum getSize=workaround+member.sizeof;
		}
		import std.traits: staticMap;
		enum memberSize=[staticMap!(getSize,Members)].reduce!max;
	}
	static Packet nop(){
		Packet p;
		p.type=PacketType.nop;
		p.size=memberSize!type;
		return p;
	}
	static Packet disconnect(){
		Packet p;
		p.type=PacketType.disconnect;
		p.size=memberSize!type;
		return p;
	}
	static Packet ping(long id){
		Packet p;
		p.type=PacketType.ping;
		p.pingId=id;
		p.size=memberSize!(type,pingId);
		return p;
	}
	static Packet ack(long pingId){
		Packet p;
		p.type=PacketType.ack;
		p.pingId=pingId;
		p.size=memberSize!(type,pingId);
		return p;
	}
	static Packet updatePlayerId(int id){
		Packet p;
		p.type=PacketType.updatePlayerId;
		p.id=id;
		p.size=memberSize!(type,id);
		return p;
	}
	static Packet updateSlot(int player,int slot){
		Packet p;
		p.type=PacketType.updateSlot;
		p.player=player;
		p.intValue=slot;
		p.size=memberSize!(type,player,intValue);
		return p;
	}
	static Packet sendMap(ulong rawDataSize){
		Packet p;
		p.type=PacketType.sendMap;
		p.rawDataSize=rawDataSize;
		p.size=memberSize!(type,rawDataSize);
		return p;
	}
	static Packet sendState(ulong rawDataSize){
		Packet p;
		p.type=PacketType.sendState;
		p.rawDataSize=rawDataSize;
		p.size=memberSize!(type,rawDataSize);
		return p;
	}
	static Packet initGame(ulong rawDataSize){
		Packet p;
		p.type=PacketType.initGame;
		p.rawDataSize=rawDataSize;
		p.size=memberSize!(type,rawDataSize);
		return p;
	}
	static Packet loadGame(){
		Packet p;
		p.type=PacketType.loadGame;
		p.size=memberSize!type;
		return p;
	}
	static Packet startGame(long startDelay,long startCountdown){
		Packet p;
		p.type=PacketType.startGame;
		p.startDelay=startDelay;
		p.startCountdown=startCountdown;
		p.size=memberSize!(type,startDelay,startCountdown);
		return p;
	}
	static Packet setFrame(int frame){
		Packet p;
		p.type=PacketType.setFrame;
		p.newFrame=frame;
		p.size=memberSize!(type,newFrame);
		return p;
	}
	static Packet nudgeTimer(long hnsecs){
		Packet p;
		p.type=PacketType.nudgeTimer;
		p.timerAdjustHnsecs=hnsecs;
		p.size=memberSize!(type,timerAdjustHnsecs);
		return p;
	}
	static Packet resetCommitted(int player,int frame){
		Packet p;
		p.type=PacketType.resetCommitted;
		p.commitPlayer=player;
		p.commitFrame=frame;
		p.size=memberSize!(type,commitPlayer,commitFrame);
		return p;
	}
	static Packet requestStatusUpdate(PlayerStatus status){
		Packet p;
		p.type=PacketType.requestStatusUpdate;
		p.requestedStatus=status;
		p.size=memberSize!(type,requestedStatus);
		return p;
	}
	static Packet confirmSynch(int frame,uint hash){
		Packet p;
		p.type=PacketType.confirmSynch;
		p.synchFrame=frame;
		p.synchHash=hash;
		p.size=memberSize!(type,synchFrame,synchHash);
		return p;
	}
	static Packet join(ulong rawDataSize){
		Packet p;
		p.type=PacketType.join;
		p.rawDataSize=rawDataSize;
		p.size=memberSize!(type,rawDataSize);
		return p;
	}
	static Packet checkSynch(int frame,uint hash){
		Packet p;
		p.type=PacketType.checkSynch;
		p.synchFrame=frame;
		p.synchHash=hash;
		p.size=memberSize!(type,synchFrame,synchHash);
		return p;
	}
	static Packet logDesynch(ulong rawDataSize){
		Packet p;
		p.type=PacketType.logDesynch;
		p.rawDataSize=rawDataSize;
		p.size=memberSize!(type,rawDataSize);
		return p;
	}
	template valueMember(T){
		static if(is(Unqual!T==int)) alias valueMember=intValue;
		else static if(is(T==bool)) alias valueMember=boolValue;
		else static if(is(T==float)) alias valueMember=floatValue;
		else static if(is(Unqual!T==char)) alias valueMember=charValue;
		else static if(is(T==char[4])) alias valueMember=char4Value;
		else static if(is(Unqual!T==SpellSpec)) alias valueMember=spellSpecValue;
		else static if(is(Unqual!T==God)) alias valueMember=godValue;
		else static if(is(Unqual!T==SideType)) alias valueMember=sideTypeValue;
		else static assert(0,T.stringof);
	}
	void setValue(T)(T value){ valueMember!T=value; }
	T getValue(T)(){
		static if(is(T==bool)) return !!boolValue;
		else return valueMember!T;
	}
	alias settingType(string name:"initialized")=bool;
	alias settingType(string name:"lost")=bool;
	alias settingType(string name:"won")=bool;
	alias settingType(string name:"kicked")=bool;
	alias settingType(string name:"wantsRestart")=bool;
	alias settingType(string name)=typeof(mixin(`Options.`~name));
	static Packet updateSetting(string name)(int player, settingType!name value){
		Packet p;
		p.type=PacketType.updateSetting;
		p.player=player;
		p.optionName[]='\0';
		p.optionName[0..name.length]=name[];
		static assert(name.length<optionName.length);
		p.setValue(value);
		p.size=memberSize!(type,player,optionName,valueMember!(typeof(value)));
		return p;
	}
	static Packet clearArraySetting(string name)(int player){
		Packet p;
		p.type=PacketType.clearArraySetting;
		p.player=player;
		p.optionName[]='\0';
		p.optionName[0..name.length]=name[];
		static assert(name.length<optionName.length);
		p.size=memberSize!(type,player,optionName);
		return p;
	}
	static Packet appendArraySetting(string name)(int player,typeof(mixin(`Options.`~name~`[0]`)) value){
		Packet p;
		p.type=PacketType.appendArraySetting;
		p.player=player;
		p.optionName[]='\0';
		p.optionName[0..name.length]=name[];
		static assert(name.length<optionName.length);
		p.setValue(value);
		p.size=memberSize!(type,player,optionName,valueMember!(typeof(value)));
		return p;
	}
	static Packet confirmArraySetting(string name)(int player){
		Packet p;
		p.type=PacketType.confirmArraySetting;
		p.player=player;
		p.optionName[]='\0';
		p.optionName[0..name.length]=name[];
		static assert(name.length<optionName.length);
		p.size=memberSize!(type,player,optionName);
		return p;
	}
	static Packet setMap(int player,string part)in{
		assert(part.length<=mapName.length);
	}do{
		Packet p;
		p.type=PacketType.setMap;
		p.mapPlayer=player;
		p.mapName[0..part.length]=part;
		p.mapName[part.length..$]=0;
		p.size=memberSize!(type,mapPlayer,mapName);
		return p;
	}
	static Packet appendMap(int player,string part)in{
		assert(part.length<=mapName.length);
	}do{
		Packet p;
		p.type=PacketType.appendMap;
		p.mapPlayer=player;
		p.mapName[0..part.length]=part;
		p.mapName[part.length..$]=0;
		p.size=memberSize!(type,mapPlayer,mapName);
		return p;
	}
	static Packet confirmMap(int player){
		Packet p;
		p.type=PacketType.confirmMap;
		p.player=player;
		p.size=memberSize!(type,player);
		return p;
	}
	static Packet updateStatus(int player,PlayerStatus newStatus){
		Packet p;
		p.type=PacketType.updateStatus;
		p.player=player;
		p.newStatus=newStatus;
		p.size=memberSize!(type,player,newStatus);
		return p;
	}
	static Packet command(B)(int frame,Command!B command){
		enforce(!isCommandWithRaw(command.type));
		Packet p;
		p.type=PacketType.command;
		p.rawDataSize=0;
		p.frame=frame;
		p.networkCommand=toNetwork(command);
		p.size=memberSize!(type,rawDataSize,frame,networkCommand);
		return p;
	}
	static Packet commandRaw(B)(int frame,Command!B command,ulong rawDataSize){
		enforce(isCommandWithRaw(command.type));
		Packet p;
		p.type=PacketType.commandRaw;
		p.rawDataSize=rawDataSize;
		p.frame=frame;
		p.networkCommand=toNetwork(command);
		p.size=memberSize!(type,rawDataSize,frame,networkCommand);
		return p;
	}
	static Packet commit(int player,int frame){
		Packet p;
		p.type=PacketType.commit;
		p.commitPlayer=player;
		p.commitFrame=frame;
		p.size=memberSize!(type,commitPlayer,commitFrame);
		return p;
	}
	static Packet jsonCommand(ulong rawDataSize){
		Packet p;
		p.type=PacketType.jsonCommand;
		p.rawDataSize=rawDataSize;
		p.size=memberSize!(type,rawDataSize);
		return p;
	}
	static Packet updateLoadingProgress(int player,float loadingProgress){
		Packet p;
		p.type=PacketType.updateLoadingProgress;
		p.player=player;
		p.loadingProgress=loadingProgress;
		p.size=memberSize!(type,player,loadingProgress);
		return p;
	}
	static Packet jsonResponse(ulong rawDataSize){
		Packet p;
		p.type=PacketType.jsonResponse;
		p.rawDataSize=rawDataSize;
		p.size=memberSize!(type,rawDataSize);
		return p;
	}
	static Packet lobbyState(ulong rawDataSize){
		Packet p;
		p.type=PacketType.lobbyState;
		p.rawDataSize=rawDataSize;
		p.size=memberSize!(type,rawDataSize);
		return p;
	}
	static Packet lobbyMessage(ulong rawDataSize){
		Packet p;
		p.type=PacketType.lobbyMessage;
		p.rawDataSize=rawDataSize;
		p.size=memberSize!(type,rawDataSize);
		return p;
	}
	static Packet serverMessage(ulong rawDataSize){
		Packet p;
		p.type=PacketType.serverMessage;
		p.rawDataSize=rawDataSize;
		p.size=memberSize!(type,rawDataSize);
		return p;
	}
	static Packet identityChallenge(ulong rawDataSize){
		Packet p;
		p.type=PacketType.identityChallenge;
		p.rawDataSize=rawDataSize;
		p.size=memberSize!(type,rawDataSize);
		return p;
	}
	static Packet identityProof(ulong rawDataSize){
		Packet p;
		p.type=PacketType.identityProof;
		p.rawDataSize=rawDataSize;
		p.size=memberSize!(type,rawDataSize);
		return p;
	}
	static Packet playerView(ulong rawDataSize){
		Packet p;
		p.type=PacketType.playerView;
		p.rawDataSize=rawDataSize;
		p.size=memberSize!(type,rawDataSize);
		return p;
	}
	static Packet commandArrivals(ulong rawDataSize){
		Packet p;
		p.type=PacketType.commandArrivals;
		p.rawDataSize=rawDataSize;
		p.size=memberSize!(type,rawDataSize);
		return p;
	}
	static Packet restartVote(int player){
		Packet p;
		p.type=PacketType.restartVote;
		p.player=player;
		p.size=memberSize!(type,player);
		return p;
	}
	static Packet restartGame(ulong rawDataSize){
		Packet p;
		p.type=PacketType.restartGame;
		p.rawDataSize=rawDataSize;
		p.size=memberSize!(type,rawDataSize);
		return p;
	}
	static Packet gameRestarted(){
		Packet p;
		p.type=PacketType.gameRestarted;
		p.size=memberSize!type;
		return p;
	}
	static Packet lobbyAction(ulong rawDataSize){
		Packet p;
		p.type=PacketType.lobbyAction;
		p.rawDataSize=rawDataSize;
		p.size=memberSize!(type,rawDataSize);
		return p;
	}
	private static Packet relayPacket(PacketType type,int peer,int player=-1,int value=0){
		Packet p;
		p.type=type;
		p.relayPeer=peer;
		p.relayPlayer=player;
		p.relayValue=value;
		p.size=memberSize!(type,relayPeer,relayPlayer,relayValue);
		return p;
	}
	static Packet relayHost(int epoch,int previousHost){ return relayPacket(PacketType.relayHost,epoch,previousHost); }
	static Packet relayGuest(int epoch,int player,int host){ return relayPacket(PacketType.relayGuest,epoch,player,host); }
	static Packet relayPeerJoined(int peer,int player){ return relayPacket(PacketType.relayPeerJoined,peer,player); }
	static Packet relayPeerLeft(int peer){ return relayPacket(PacketType.relayPeerLeft,peer); }
	static Packet relayHostReady(int epoch){ return relayPacket(PacketType.relayHostReady,epoch); }
	static Packet relayClose(int peer){ return relayPacket(PacketType.relayClose,peer); }
	static Packet relayRank(int peer,int player,int rank){ return relayPacket(PacketType.relayRank,peer,player,rank); }
	static Packet relayHandOver(int peer){ return relayPacket(PacketType.relayHandOver,peer); }
	static Packet relayHostLost(int epoch){ return relayPacket(PacketType.relayHostLost,epoch); }
	static Packet relayToHost(int epoch,ulong rawDataSize){
		auto p=relayData(epoch,rawDataSize);
		p.type=PacketType.relayToHost;
		return p;
	}
	static Packet relayData(int peer,ulong rawDataSize){
		Packet p;
		p.type=PacketType.relayData;
		p.rawDataSize=rawDataSize;
		p.relayPeer=peer;
		p.size=memberSize!(type,rawDataSize,relayPeer);
		return p;
	}
}

abstract class Connection{
	abstract bool alive();
	abstract bool ready();
	abstract bool rawReady();
	abstract Packet receive();
	abstract void receiveRaw(scope void delegate(scope ubyte[]));
	float receivingProgress(PacketType type){ return float.nan; } // part of the data of a packet of this type that has arrived (NaN: none)
	abstract void send(Packet packet);
	abstract void send(Packet packet,scope ubyte[] rawData);
	abstract void send(Packet packet,scope ubyte[] rawData1,scope ubyte[] rawData2);
	abstract void close();
}

abstract class ConnectionImpl: Connection{
	protected abstract bool checkAlive();
	protected abstract long tryReceive(scope ubyte[] data);
	protected abstract long trySend(scope ubyte[] data);
	ulong rawDataLimit=ulong.max; // larger packets close the connection, as well as more data that the other side does not
	ulong remainingDataLimit=ulong.max; // read (a dedicated server does not trust the players)
	bool waitOnClose=true; // what was not sent yet is still sent for a while when the connection is closed
	bool detectClose=false; // the connection dies when the other side closes it (otherwise only on errors, see the relay)

	bool alive_=true;
	override bool alive(){
		alive_&=checkAlive;
		return alive_;
	}
	bool ready_=false;
	override bool ready(){
		if(!alive) return false;
		sendRemaining();
		if(ready_) return true;
		receiveData();
		return ready_;
	}
	union{
		Packet packet;
		ubyte[packet.sizeof] data;
	}
	int dataIndex=0;
	override Packet receive(){
		assert(ready_); // (the connection can have died since it was ready)
		auto result=packet;
		ready_=false;
		dataIndex=0;
		if(isHeaderType(packet.type)) rawReady_=true;
		return result;
	}
	bool rawReady_=false;
	Array!ubyte rawData;
	int rawDataIndex=0;
	override bool rawReady(){ return rawReady_; }
	override float receivingProgress(PacketType type){
		if(ready_||rawReady_||dataIndex<Packet.type.offsetof+Packet.type.sizeof||dataIndex<packet.size) return float.nan;
		if(packet.type!=type||!isHeaderType(packet.type)||!rawData.length) return float.nan;
		return float(rawDataIndex)/rawData.length;
	}
	override void receiveRaw(scope void delegate(scope ubyte[]) dg){
		assert(rawReady_);
		dg(rawData.data);
		rawData.length=0;
		rawDataIndex=0;
		rawReady_=false;
	}
	private void receiveData(){
		enum sizeAmount=Packet.size.offsetof+Packet.size.sizeof;
		static assert(sizeAmount==4);
		if(dataIndex<sizeAmount) dataIndex+=tryReceive(data[dataIndex..sizeAmount]);
		if(dataIndex<sizeAmount) return;
		if(packet.size>data.length){
			stderr.writeln("packet too long (",packet.size,")");
			stderr.flush();
			close();
			return;
		}
		if(dataIndex<packet.size) dataIndex+=tryReceive(data[dataIndex..packet.size]);
		if(dataIndex<packet.size) return;
		enum typeAmount=Packet.type.offsetof+Packet.type.sizeof;
		static assert(typeAmount==8);
		if(packet.size<typeAmount){
			stderr.writeln("packet too short (",packet.size,")");
			stderr.flush();
			close();
			return;
		}
		if(!isPacketType(packet.type)){
			stderr.writeln("invalid packet type ",packet.type);
			stderr.flush();
			close();
			return;
		}
		data[packet.size..$]=0;
		if(isHeaderType(packet.type)&&packet.rawDataSize>rawDataLimit){
			stderr.writeln("data of packet too long (",packet.type,", ",packet.rawDataSize,")");
			stderr.flush();
			close();
			return;
		}
		if(isHeaderType(packet.type)){
			if(rawData.length==0) rawData.length=cast(size_t)packet.rawDataSize;
			if(rawDataIndex<rawData.length) rawDataIndex+=tryReceive(rawData.data[rawDataIndex..$]); // (the raw data can be empty)
			if(rawDataIndex==rawData.length)
				ready_=true;
		}else ready_=true;
	}
	Array!ubyte remainingData;
	size_t remainingIndex=0;
	private bool sendRemaining(){
		while(remainingIndex<remainingData.length){
			auto sent=trySend(remainingData.data[remainingIndex..$]);
			if(sent==0) return false;
			remainingIndex+=cast(size_t)sent;
		}
		return true;
	}
	private void bufferData(scope ubyte[] data){
		if(!alive_||!data.length) return;
		if(remainingData.length-remainingIndex+data.length>remainingDataLimit){
			stderr.writeln("too much unread data");
			stderr.flush();
			remainingData.length=0;
			remainingIndex=0;
			close();
			return;
		}
		remainingData~=data;
		if(remainingData.length>4096 && remainingData.length/2<=remainingIndex){
			remainingData.data[0..$-remainingIndex]=remainingData.data[remainingIndex..$];
			remainingData.length=remainingData.length-remainingIndex;
			remainingIndex=0;
		}
	}
	private void send(scope ubyte[] data){
		auto sent=sendRemaining()?trySend(data):0;
		bufferData(data[cast(size_t)sent..$]);
	}
	final override void send(Packet packet){
		/+if(packet.type==PacketType.commit){
			writeln("sending: commit(",packet.commitFrame,",",packet.commitPlayer,")");
			stdout.flush();
		}else if(packet.type==PacketType.command||packet.type==PacketType.commandRaw){
			writeln("sending: command(",packet.frame,",(",packet.networkCommand.side,",",packet.networkCommand.id,",",packet.networkCommand.type,"))");
			stdout.flush();
		}+/
		assert(!isHeaderType(packet.type));
		send((cast(ubyte*)&packet)[0..packet.size]);
	}
	final override void send(Packet packet,scope ubyte[] rawData){
		assert(isHeaderType(packet.type)||rawData.length==0);
		assert(!isHeaderType(packet.type)||packet.rawDataSize==rawData.length);
		send((cast(ubyte*)&packet)[0..packet.size]);
		send(rawData);
	}
	final override void send(Packet packet,scope ubyte[] rawData1,scope ubyte[] rawData2){
		assert(isHeaderType(packet.type)||rawData1.length+rawData2.length==0);
		assert(!isHeaderType(packet.type)||packet.rawDataSize==rawData1.length+rawData2.length);
		send((cast(ubyte*)&packet)[0..packet.size]);
		send(rawData1);
		send(rawData2);
	}
	protected abstract void closeImpl();
	final override void close(){
		if(alive) for(int i=0;alive&&!sendRemaining()&&waitOnClose&&i<10;i++) Thread.sleep(50.dur!"msecs");
		closeImpl();
		destroy(remainingData);
	}
}

version(WebAssembly) import websocket_; // (browsers have no TCP or UDP, same interface over WebSockets)
else{
	import std.socket;
	import wsclient : WSClient = WebSocket;
}
class TCPConnection: ConnectionImpl{
	Socket tcpSocket;
	this(Socket tcpSocket)in{
		assert(!tcpSocket.blocking);
	}do{
		this.tcpSocket=tcpSocket;
		version(WebAssembly){}else{ // small packets are sent at once (otherwise they wait until the other side has confirmed the previous one)
			try tcpSocket.setOption(SocketOptionLevel.TCP,SocketOption.TCP_NODELAY,true);
			catch(Exception){}
		}
	}
	override bool checkAlive(){ return tcpSocket.isAlive;  }
	override protected long tryReceive(scope ubyte[] data){
		auto ret=tcpSocket.receive(data);
		if(ret==Socket.ERROR){
			if(wouldHaveBlocked()) return 0;
			try{
				stderr.writeln(lastSocketError());
				stderr.flush();
			}catch(Exception){
				stderr.writeln("socket error");
				stderr.flush();
			}
			alive_=false;
			tcpSocket.close();
			return 0;
		}
		if(ret==0&&data.length&&detectClose){ // (closed by the other side)
			alive_=false;
			tcpSocket.close();
		}
		return ret;
	}
	override protected long trySend(scope ubyte[] data){
		/+import std.datetime.stopwatch;
		static sw=StopWatch(AutoStart.no);
		if(!sw.running) sw.start();
		static long amountSent=0;
		auto rateLimit=100000; // 100 kbps
		auto limit=rateLimit*sw.peek.total!"msecs"()/1000;
		writeln(sw.peek.total!"msecs");
		auto allowedToSend=max(0,limit-amountSent);
		auto sent=tcpSocket.send(data[0..min(allowedToSend,$)]);
		scope(success) amountSent+=sent;+/
		auto sent=tcpSocket.send(data);
		if(sent==Socket.ERROR){
			if(!wouldHaveBlocked()){
				try{
					stderr.writeln(lastSocketError());
					stderr.flush();
				}catch(Exception){
					stderr.writeln("socket error");
					stderr.flush();
				}
				alive_=false;
				tcpSocket.close();
			}
			sent=0;
		}
		return sent;
	}
	override void closeImpl(){
		tcpSocket.shutdown(SocketShutdown.BOTH);
		tcpSocket.close();
	}
}

version(WebAssembly){}else{
bool isLocalAddress(const(char)[] address){ return address.startsWith("127.")||address=="::1"; }
// an address in the form that is compared for bans (null: it is not one). IPv6: only the network, as each player has many addresses in it
string playerAddress(const(char)[] address){
	import std.format: format;
	if(!address.length||address.length>45||!address.all!(c=>'0'<=c&&c<='9'||'a'<=c&&c<='f'||'A'<=c&&c<='F'||c=='.'||c==':')) return null;
	try{
		if(!address.canFind(':')){
			auto number=InternetAddress.parse(address);
			return number==InternetAddress.ADDR_NONE?null:InternetAddress.addrToString(number);
		}
		auto bytes=Internet6Address.parse(address);
		static immutable ubyte[12] mapped=[0,0,0,0,0,0,0,0,0,0,255,255];
		if(bytes[0..12]==mapped) return format("%d.%d.%d.%d",bytes[12],bytes[13],bytes[14],bytes[15]);
		if(bytes[0..15].all!(b=>b==0)&&bytes[15]==1) return "::1";
		return format("%(%02x%)/64",bytes[0..8]);
	}catch(Exception) return null;
}
}
version(WebAssembly){}else class WebSocketServerConnection: TCPConnection{ // accepted TCP socket that may start with a WebSocket handshake (sniffs "GET ")
	private enum maxHttpHeader=16384;
	private enum maxWsMessage=64*1024*1024;
	private static immutable ubyte[4] getPrefix=['G','E','T',' '];

	private Array!ubyte httpBuf; // bytes read before decision, or HTTP request head + pipelined tail
	private size_t httpPos=0;
	private Array!ubyte leftover; // raw TCP bytes already read during sniffing
	private size_t leftoverPos=0;
	private Array!ubyte wsRaw; // raw WebSocket frame bytes from socket
	private size_t wsRawPos=0;
	private ulong payloadLeft=0; // (of the current frame: it is decoded as it arrives, as anybody can announce a large one)
	private ubyte[4] payloadMask;
	private size_t payloadIndex=0;
	private bool inFragment=false;
	private enum maxBacklog=1<<20, maxRead=1<<18; // (bytes: not read by the game yet, at once)
	private Array!ubyte streamIn; // decoded stream bytes ready for tryReceive
	private size_t streamPos=0;
	private Array!ubyte outBuf; // HTTP 101 response, then unmasked WebSocket frames to send
	private size_t outPos=0;
	private bool decided=false, wsMode=false, wsReady=false, peerEof=false, closed=false;
	// Address of the player according to the last proxy (X-Forwarded-For, null: none). Only to be believed if this proxy can be trusted.
	// The proxy appends to what it receives, so only the end of the list is not chosen by the player. Known once upgraded is true.
	string forwardedAddress;
	string path; // (that was requested, with what comes after "?", known once upgraded is true)
	bool upgraded(){ return wsMode&&wsReady; }
	size_t unsent(){ return outBuf.length-outPos; }
	// (another protocol than the one of the game, see server/zerotierrelay.d)
	long receiveBytes(scope ubyte[] data){ return alive?tryReceive(data):0; }
	bool sendBytes(scope ubyte[] data){ return trySend(data)==data.length; } // (at most 65536 bytes)
	static string lastForwarded(const(char)[] list){
		import std.string: strip, lastIndexOf;
		for(;;){
			auto comma=list.lastIndexOf(',');
			auto address=playerAddress(list[comma+1..$].strip);
			if(!address.length) return null;
			if(!isLocalAddress(address)) return address;
			if(comma==-1) return null;
			list=list[0..comma]; // (another proxy on this computer)
		}
	}
	private MonoTime deadline;

	this(Socket socket){ // socket is non-blocking (same contract as TCPConnection)
		super(socket);
		deadline=MonoTime.currTime+5.seconds; // sniff + HTTP Upgrade deadline
	}

	private void closeSocketNow(){
		if(closed) return;
		closed=true;
		alive_=false;
		try tcpSocket.close();
		catch(Exception){}
	}

	override void closeImpl(){
		if(closed) return;
		if(wsMode&&wsReady){ // best-effort close frame before closing TCP
			ubyte[2] p=[cast(ubyte)3,cast(ubyte)232];
			frameOut(8,p[]);
			flushOut();
		}
		closeSocketNow();
	}

	private bool flushOut(){
		wsCompact(outBuf,outPos);
		while(outPos<outBuf.length){
			auto rem=outBuf.data[outPos..$];
			auto sent=tcpSocket.send(rem);
			if(sent==Socket.ERROR){
				if(wouldHaveBlocked()) return true;
				return false;
			}
			if(sent<=0) return false;
			outPos+=cast(size_t)sent;
			wsCompact(outBuf,outPos);
		}
		return true;
	}

	private bool readSocketTo(ref Array!ubyte buf,ref size_t pos,size_t maxBytes){ // non-blocking read; false on TCP close/error
		wsCompact(buf,pos);
		ubyte[16384] tmp; // stack buffer, no GC
		size_t total=0;
		while(total<maxBytes){
			auto n=tcpSocket.receive(tmp[]);
			if(n==Socket.ERROR){
				if(wouldHaveBlocked()) return true;
				return false;
			}
			if(n<=0) return false;
			buf~=tmp[0..cast(size_t)n];
			total+=cast(size_t)n;
		}
		return true;
	}

	private void frameOut(ubyte opcode,const(ubyte)[] payload){ // server frames are unmasked
		outBuf~=cast(ubyte)(0x80|opcode);
		if(payload.length<126) outBuf~=cast(ubyte)payload.length;
		else if(payload.length<=0xffff){ outBuf~=cast(ubyte)126; outBuf~=cast(ubyte)(payload.length>>8); outBuf~=cast(ubyte)payload.length; }
		else{ outBuf~=cast(ubyte)127; foreach_reverse(i;0..8) outBuf~=cast(ubyte)(ulong(payload.length)>>8*i); }
		wsAppend(outBuf,payload);
	}

	private static bool hasToken(const(char)[] header,const(char)[] token){
		import std.string: split, strip;
		import std.uni: icmp;
		foreach(t;header.split(",")) if(icmp(t.strip,token)==0) return true;
		return false;
	}

	private void failWs(ushort code=1002){
		ubyte[2] p=[cast(ubyte)(code>>8),cast(ubyte)code];
		frameOut(8,p[]);
		flushOut();
		closeSocketNow();
	}

	private void parseWsFrames(){
		while(!closed&&!peerEof){
			if(payloadLeft){
				auto n=cast(size_t)min(payloadLeft,wsRaw.length-wsRawPos);
				if(!n) break;
				auto dst=streamIn.length;
				wsAppend(streamIn,wsRaw.data[wsRawPos..wsRawPos+n]);
				foreach(i;0..n) streamIn[dst+i]^=payloadMask[payloadIndex+i&3];
				payloadIndex=payloadIndex+n&3;
				payloadLeft-=n;
				wsRawPos+=n;
				continue;
			}
			if(wsRaw.length-wsRawPos<2) break;
			ubyte b0=wsRaw[wsRawPos], b1=wsRaw[wsRawPos+1];
			bool fin=!!(b0&0x80);
			ubyte op=b0&15;
			if(b0&0x70||(b1&0x80)==0){ failWs(); return; } // no extensions; client frames must be masked
			size_t len=b1&0x7f, hdr=2;
			if(len==126){
				if(wsRaw.length-wsRawPos<4) break;
				len=(cast(size_t)wsRaw[wsRawPos+2]<<8)|wsRaw[wsRawPos+3]; hdr=4;
			}else if(len==127){
				if(wsRaw.length-wsRawPos<10) break;
				ulong l=0;
				foreach(i;wsRawPos+2..wsRawPos+10) l=l<<8|wsRaw[i];
				if(l>maxWsMessage){ failWs(1009); return; }
				len=cast(size_t)l; hdr=10;
			}
			if(len>maxWsMessage||(op&8)&&(!fin||len>125)){ failWs(1009); return; }
			if(op!=0&&op!=1&&op!=2&&op!=8&&op!=9&&op!=10){ failWs(); return; }
			bool control=!!(op&8);
			size_t total=hdr+4+(control?len:0);
			if(wsRaw.length-wsRawPos<total) break; // incomplete frame: read more next poll
			size_t pstart=wsRawPos+hdr;
			ubyte[4] mask;
			foreach(i;0..4) mask[i]=wsRaw[pstart+i];
			wsRawPos+=total;
			if(!control){ // (part of the byte stream, no matter where messages end)
				if((op==0)!=inFragment){ failWs(); return; }
				inFragment=!fin;
				payloadLeft=len;
				payloadMask=mask;
				payloadIndex=0;
				continue;
			}
			auto payload=wsRaw.data[pstart+4..pstart+4+len];

			switch(op){
				case 9: // ping -> pong
					ubyte[125] pb;
					foreach(i;0..len) pb[i]=payload[i]^mask[i&3];
					frameOut(10,pb[0..len]);
					continue;
				case 10: continue; // pong
				case 8: // close: reply close and stop decoding, deliver already buffered stream first
					if(len>=2){ ubyte[2] cp=[cast(ubyte)(payload[0]^mask[0]),cast(ubyte)(payload[1]^mask[1])]; frameOut(8,cp[]); }
					else frameOut(8,null);
					flushOut();
					peerEof=true;
					continue;
				default: break;
			}
		}
		wsCompact(wsRaw,wsRawPos);
	}

	private void service(){
		if(closed) return;
		if(peerEof){
			flushOut();
			return;
		}
		scope(exit) if(!closed&&!wsReady&&MonoTime.currTime>=deadline) closeSocketNow(); // (after reading: this side may have been busy, e.g. loading a map)
		if(!flushOut()){ closeSocketNow(); return; }

		if(!decided){
			if(!readSocketTo(httpBuf,httpPos,65536)){ closeSocketNow(); return; }
			size_t k=httpBuf.length<4?httpBuf.length:4, matched=0;
			while(matched<k&&httpBuf[matched]==getPrefix[matched]) matched++;
			if(matched<k){ // diverged from "GET ": raw TCP stream (deliver bytes already read in leftover)
				import std.algorithm: move;
				decided=true; wsMode=false; wsReady=true;
				move(httpBuf,leftover); leftoverPos=0; httpPos=0; // moves buffer ownership without realloc
				return;
			}
			if(httpBuf.length<4) return; // partial prefix match: wait for more bytes, non-blocking
			decided=true; wsMode=true;
		}
		if(wsMode&&!wsReady){
			if(!readSocketTo(httpBuf,httpPos,65536)){ closeSocketNow(); return; }
			auto bytes=httpBuf.data;
			size_t end=0;
			for(size_t i=0;i+4<=bytes.length;i++){
				if(bytes[i]=='\r'&&bytes[i+1]=='\n'&&bytes[i+2]=='\r'&&bytes[i+3]=='\n'){ end=i+4; break; }
			}
			if(!end){
				if(httpBuf.length>maxHttpHeader){ closeSocketNow(); return; }
				return;
			}
			import std.string: split;
			auto lines=(cast(const(char)[])bytes[0..end]).split("\r\n"); // one-time per connection handshake
			bool ok=false;
			string wsKey, versionHdr, chosenSub, forwarded;
			if(lines.length&&lines[0].length){
				auto rl=lines[0].split(" ");
				if(rl.length==3&&rl[1].length&&rl[0]=="GET"&&rl[2]=="HTTP/1.1"){
					string upgrade, connection;
					import std.string: strip, indexOf;
					foreach(line;lines[1..$]){
						auto colon=line.indexOf(":");
						if(colon<=0) continue;
						auto name=line[0..colon].strip, value=line[colon+1..$].strip;
						if(!name.length) continue;
						import std.uni: icmp;
						if(icmp(name,"Upgrade")==0) upgrade~=value.idup;
						else if(icmp(name,"Connection")==0) connection~=value.idup~",";
						else if(icmp(name,"Sec-WebSocket-Key")==0) wsKey=value.idup;
						else if(icmp(name,"Sec-WebSocket-Version")==0) versionHdr=value.idup;
						else if(icmp(name,"Sec-WebSocket-Protocol")==0){
							if(hasToken(value,"binary")) chosenSub="binary";
						}else if(icmp(name,"X-Forwarded-For")==0) forwarded~=","~value;
					}
					if(hasToken(upgrade,"websocket")&&hasToken(connection,"upgrade")&&versionHdr=="13"){
						try{
							import std.base64: Base64;
							if(Base64.decode(wsKey).length==16){
								import std.digest.sha: sha1Of;
								string accept=Base64.encode(sha1Of(wsKey~"258EAFA5-E914-47DA-95CA-C5AB0DC85B11")[]).idup;
								string sub=chosenSub.length?"Sec-WebSocket-Protocol: "~chosenSub~"\r\n":"";
								string response="HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: "~accept~"\r\n"~sub~"\r\n";
								wsAppend(outBuf,cast(const(ubyte)[])response);
								ok=true;
							}
						}catch(Exception){}
					}
				}
			}
			if(!ok){
				string err="HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
				wsAppend(outBuf,cast(const(ubyte)[])err);
				flushOut();
				closeSocketNow();
				return;
			}
			if(end<bytes.length) wsAppend(wsRaw,bytes[end..$]); // pipelined WS bytes appended before httpBuf is cleared
			httpBuf.length=0; httpPos=0;
			forwardedAddress=lastForwarded(forwarded);
			path=lines[0].split(" ")[1].idup;
			wsReady=true;
			if(!flushOut()){ closeSocketNow(); return; }
			parseWsFrames();
			flushOut();
			return;
		}
		if(!wsMode) return; // raw TCP pass-through uses TCPConnection methods directly

		// established WebSocket stream
		if(streamIn.length-streamPos<maxBacklog){ // pause socket reads when decoded stream backlog is large
			if(!readSocketTo(wsRaw,wsRawPos,maxRead)){ // socket EOF/error: decode what is complete, deliver remaining stream first
				parseWsFrames();
				peerEof=true;
				flushOut();
				return;
			}
		}
		parseWsFrames();
		flushOut();
	}

	override bool checkAlive(){
		service();
		if(peerEof&&streamPos>=streamIn.length){ closeSocketNow(); }
		return alive_&&!closed;
	}

	override protected long tryReceive(scope ubyte[] data){
		if(!data.length) return 0;
		if(!decided) service();
		if(!wsMode){ // raw TCP
			if(!decided) return 0;
			if(leftoverPos<leftover.length){
				auto n=min(data.length,leftover.length-leftoverPos);
				data[0..n]=leftover.data[leftoverPos..leftoverPos+n];
				leftoverPos+=n;
				wsCompact(leftover,leftoverPos);
				return cast(long)n;
			}
			return super.tryReceive(data);
		}
		if(streamPos>=streamIn.length) service();
		if(streamPos<streamIn.length){
			auto n=min(data.length,streamIn.length-streamPos);
			data[0..n]=streamIn.data[streamPos..streamPos+n];
			streamPos+=n;
			wsCompact(streamIn,streamPos);
			if(peerEof&&streamPos>=streamIn.length) closeSocketNow();
			return cast(long)n;
		}
		return 0;
	}

	override protected long trySend(scope ubyte[] data){
		if(!data.length) return 0;
		if(!decided) service();
		if(!wsMode){ // raw TCP
			if(!decided||closed) return 0;
			return super.trySend(data);
		}
		if(!wsReady) service();
		if(closed||!alive_||!wsReady) return 0;
		if(outBuf.length-outPos>4*1024*1024) return 0; // backpressure
		auto amount=min(data.length,cast(size_t)65536);
		frameOut(2,data[0..amount]);
		if(!flushOut()){ closeSocketNow(); return 0; }
		return cast(long)amount;
	}
}

version(WebAssembly){}else{
import core.stdc.string: memcpy;
private void wsAppend(ref Array!ubyte dst,const(ubyte)[] src){
	if(!src.length) return;
	auto old=dst.length;
	dst.length=old+src.length;
	memcpy(&dst[old],src.ptr,src.length);
}
private void wsCompact(ref Array!ubyte buffer,ref size_t index){
	if(!index) return;
	if(index==buffer.length){ buffer.length=0; index=0; return; }
	if(index>=65536&&2*index>=buffer.length){
		foreach(i;index..buffer.length) buffer[i-index]=buffer[i];
		buffer.length=buffer.length-index;
		index=0;
	}
}
}

version(WebAssembly){}else class WebSocketConnection: ConnectionImpl{ // a byte stream over a binary WebSocket (e.g. via websockify or an HTTPS tunnel)
	private WSClient ws;
	private Array!ubyte incoming;
	private size_t incomingPos=0;
	private void delegate(const(ubyte)[] data) receiveDg; // allocated once in constructor, reused every pump (no per-packet closures)
	private bool closed=false;

	this(WSClient ws){
		this.ws=ws;
		receiveDg=(const(ubyte)[] data){ wsAppend(incoming,data); };
		if(!ws.alive) alive_=false;
	}
	private void pump(){
		if(closed||!ws.alive) return;
		ws.stepBytes(receiveDg);
	}
	bool handshakeDone(){ pump(); return alive_&&ws.handshakeDone(); }
	override bool checkAlive(){
		pump();
		return alive_&&!closed&&(ws.alive||incomingPos<incoming.length); // (what arrived before the connection was closed is still read)
	}
	override protected long tryReceive(scope ubyte[] data){
		if(!data.length) return 0;
		if(incomingPos>=incoming.length) pump();
		if(incomingPos<incoming.length){
			auto amount=min(data.length,incoming.length-incomingPos);
			data[0..amount]=incoming.data[incomingPos..incomingPos+amount];
			incomingPos+=amount;
			wsCompact(incoming,incomingPos);
			return cast(long)amount;
		}
		return 0;
	}
	override protected long trySend(scope ubyte[] data){
		if(!data.length) return 0;
		if(closed||!ws.alive) return 0; // (see checkAlive)
		if(!handshakeDone()) return 0; // (HTTP Upgrade still in progress: ConnectionImpl buffers until established)
		if(ws.pendingSendBytes()>4*1024*1024) return 0; // (backpressure, like worker.js)
		auto amount=min(data.length,cast(size_t)65536); // (keep individual WebSocket messages bounded)
		ws.sendBinary(data[0..amount]);
		pump(); // (also flushes what can be sent now)
		return cast(long)amount;
	}
	override void closeImpl(){
		closed=true;
		if(ws) ws.close();
	}
}

import zerotier;
import std.string: toStringz;
class ZerotierTCPConnection: ConnectionImpl{
	int fd;
	this(int fd)in{
		//assert(!zts_get_blocking(fd));
	}do{
		this.fd=fd;
	}
	override bool checkAlive(){ return fd!=-1/+&&zts_socket_alive(fd)+/;  }
	override protected long tryReceive(scope ubyte[] data){
		auto ret=zts_bsd_read(fd,data.ptr,data.length);
		if(ret<0){
			if(zts_would_have_blocked(fd)) return 0;
			stderr.writeln("zerotier socket error on read");
			stderr.flush();
			alive_=false;
			zts_bsd_close(fd);
			fd=-1;
			return 0;
		}
		if(ret==0&&data.length&&detectClose){ // (closed by the other side)
			alive_=false;
			zts_bsd_close(fd);
			fd=-1;
		}
		return ret;
	}
	override protected long trySend(scope ubyte[] data){
		auto sent=zts_bsd_write(fd,data.ptr,data.length);
		if(sent<0){
			if(zts_would_have_blocked(fd)) return 0;
			stderr.writeln("zerotier socket error on write");
			stderr.flush();
			alive_=false;
			zts_bsd_close(fd);
			fd=-1;
			return 0;
		}
		return sent;
	}
	override void closeImpl(){
		if(fd==-1) return;
		zts_bsd_shutdown(fd,zts_shut_rdwr);
		zts_bsd_close(fd);
		fd=-1;
	}
	~this(){ closeImpl(); }
}

class DelayedConnection(B): ConnectionImpl{
	ConnectionImpl base;
	this(Connection base){
		this.base=cast(ConnectionImpl)base;
		enforce(!!this.base,text("delaying ",base," not supported."));
	}
	override bool checkAlive(){
		if(base.checkAlive())
			updateSent();
		//return base.checkAlive();
		return true;
	}
	override long tryReceive(scope ubyte[] data){
		if(!base.checkAlive) return 0;
		return base.tryReceive(data);
	}
	static struct WithDelay{
		MonoTime time;
		imported!"std.container.array".Array!ubyte data;
	}
	Queue!WithDelay toSend;
	MonoTime lastSpike;
	override long trySend(scope ubyte[] data){
		if(!base.checkAlive) return 0;
		if(data.length>1){
			long r=0;
			for(int i=0;i<data.length;i++){
				if(long cur=trySend(data[i..i+1]))
					r+=cur;
				else return r;
			}
			return r;
		}
		import std.random;
		auto time=B.time();
		Duration delay;
		if(time-lastSpike>4000.msecs&&uniform(0,100)){
			delay=uniform!"[]"(1500,2000).msecs;
			lastSpike=time;
		}else delay=uniform!"[]"(230,250).msecs;
		//auto delay=uniform!"[]"(230,250).msecs;
		auto msg=WithDelay(B.time()+delay);
		if(!toSend.empty) msg.time=max(msg.time,toSend.back.time+msg.data.length*50.msecs); // limit bandwidth
		msg.data.length=data.length;
		msg.data.rawData!ubyte[]=data[];
		toSend.push(move(msg));
		updateSent();
		return data.length;
	}
	private void updateSent(){
		auto time=B.time();
		while(!toSend.empty&&toSend.front.time<=time){
			base.send(toSend.front.data.rawData!ubyte);
			toSend.popFront();
		}
	}
	override void closeImpl(){
		if(!alive) return;
		while(!toSend.empty){
			base.send(toSend.front.data.rawData!ubyte);
			toSend.popFront();
		}
		return base.closeImpl();
	}
}

struct Joiner{
	// non-blocking like tryJoin (lwIP: failure sets POLLERR and SO_ERROR, success sets POLLOUT)
	int joinFdZerotier=-1;
	private void abortJoinZerotier(){
		zts_bsd_close(joinFdZerotier);
		joinFdZerotier=-1;
	}
	Connection tryJoinZerotier(string hostIP, ushort port){
		if(joinFdZerotier==-1){
			int fd=zts_bsd_socket(zts_af_inet, zts_sock_stream, zts_ipproto_tcp);
			enforce(fd!=zts_err_arg,"bad arguments");
			enforce(fd!=zts_err_service,"failed to make socket");
			enforce(fd!=zts_err_socket,"failed to make socket");
			scope(exit) if(fd!=-1) zts_bsd_close(fd);
			zts_sockaddr_in saddr;
			uint addrlen=saddr.sizeof;
			int err=zts_util_ipstr_to_saddr(hostIP.toStringz,port,&saddr,&addrlen);
			enforce(err==zts_err_ok,"bad address");
			err=zts_set_blocking(fd,false);
			enforce(err==zts_err_ok,"failed to set blocking mode");
			err=zts_bsd_connect(fd,&saddr,addrlen); // (zts_err_socket with zts_errno=ZTS_EINPROGRESS while connecting)
			if(err!=zts_err_ok&&err!=zts_err_socket) return null;
			joinFdZerotier=fd;
			fd=-1;
			joinDeadline=MonoTime.currTime+joinTimeout;
		}
		auto pollfd=zts_pollfd(joinFdZerotier,zts_pollout,0);
		int ready=zts_bsd_poll(&pollfd,1,0);
		if(ready<0){ abortJoinZerotier(); return null; }
		enum failure=zts_pollerr|zts_pollhup|zts_pollnval;
		if(!(pollfd.revents&(zts_pollout|failure))){
			if(MonoTime.currTime>=joinDeadline) abortJoinZerotier();
			return null;
		}
		if(pollfd.revents&failure||zts_get_last_socket_error(joinFdZerotier)!=0){ abortJoinZerotier(); return null; }
		int fd=joinFdZerotier;
		joinFdZerotier=-1;
		scope(exit) if(fd!=-1) zts_bsd_close(fd);
		int idletime=5;
		int err=zts_bsd_setsockopt(fd,zts_ipproto_tcp,zts_tcp_keepidle,&idletime,int.sizeof);
		enforce(err==zts_err_ok,"failed to set socket option");
		int idleintvl=1;
		err=zts_bsd_setsockopt(fd,zts_ipproto_tcp,zts_tcp_keepintvl,&idleintvl,int.sizeof);
		enforce(err==zts_err_ok,"failed to set socket option");
		int yes=1;
		err=zts_bsd_setsockopt(fd,zts_ipproto_tcp,zts_tcp_keepalive,&yes,int.sizeof);
		enforce(err==zts_err_ok,"failed to set socket option");
		zts_bsd_setsockopt(fd,zts_ipproto_tcp,zts_tcp_nodelay,&yes,int.sizeof); // (see TCPConnection)
		auto connection=new ZerotierTCPConnection(fd);
		fd=-1;
		return connection;
	}
	// non-blocking: the first call starts connecting, later calls check whether the connection is established
	Socket joinSocket=null;
	MonoTime joinDeadline;
	enum joinTimeout=5.seconds; // give up on unanswered attempts (e.g. unreachable address) and start a new one
	SocketSet joinWriteSet=null, joinErrorSet=null;
	private void abortJoin(){
		joinSocket.close();
		joinSocket=null;
	}
	version(WebAssembly){}else{
		private WebSocketConnection wsJoin;
		private MonoTime wsJoinDeadline, wsRetryAfter;
	}
	void abort(){ // (stops the attempt in progress, if any)
		if(joinSocket) abortJoin();
		if(joinFdZerotier!=-1) abortJoinZerotier();
		version(WebAssembly){}else if(wsJoin){ wsJoin.close(); wsJoin=null; }
	}
	Connection tryJoinServer(string hostIP,ushort port,bool useZerotier,string wsUrl="",string caFile=""){
		version(WebAssembly) return tryJoin(hostIP,port,useZerotier); // browser uses ws_connect with host/port (and ?socket=)
		else return wsUrl.length?tryJoinWebSocket(wsUrl,caFile):tryJoin(hostIP,port,useZerotier);
	}
	version(WebAssembly){}else Connection tryJoinWebSocket(string wsUrl,string caFile=""){
		if(wsJoin){
			if(wsJoin.handshakeDone()){ auto result=wsJoin; wsJoin=null; return result; }
			if(MonoTime.currTime>=wsJoinDeadline||!wsJoin.alive){
				wsJoin.close(); wsJoin=null;
				wsRetryAfter=MonoTime.currTime+1.seconds;
			}
			return null;
		}
		if(MonoTime.currTime<wsRetryAfter) return null;
		auto client=new WSClient(wsUrl,caFile,"binary",5.seconds); // (TCP+TLS connect bounded by 5s; HTTP Upgrade non-blocking after that)
		if(!client.alive){
			wsRetryAfter=MonoTime.currTime+1.seconds;
			return null;
		}
		wsJoin=new WebSocketConnection(client);
		wsJoinDeadline=MonoTime.currTime+joinTimeout;
		if(wsJoin.handshakeDone()){ auto result=wsJoin; wsJoin=null; return result; }
		return null;
	}
	Connection tryJoin(string hostIP, ushort port,bool useZerotier){
		if(useZerotier) return tryJoinZerotier(hostIP, port);
		if(!joinSocket){
			auto hostAddress = new InternetAddress(hostIP, port);
			joinSocket=new Socket(AddressFamily.INET,SocketType.STREAM);
			joinSocket.blocking=false;
			try joinSocket.connect(hostAddress); // (returns immediately if the connection is in progress)
			catch(Exception){ abortJoin(); return null; }
			joinDeadline=MonoTime.currTime+joinTimeout;
		}
		if(!joinWriteSet) joinWriteSet=new SocketSet(1);
		if(!joinErrorSet) joinErrorSet=new SocketSet(1);
		joinWriteSet.reset(); joinWriteSet.add(joinSocket);
		joinErrorSet.reset(); joinErrorSet.add(joinSocket); // (failed connections are reported here on Windows)
		int ready;
		try ready=Socket.select(null,joinWriteSet,joinErrorSet,Duration.zero);
		catch(Exception){ abortJoin(); return null; }
		if(ready<=0){
			if(MonoTime.currTime>=joinDeadline) abortJoin();
			return null;
		}
		int error=0;
		try joinSocket.getOption(SocketOptionLevel.SOCKET,SocketOption.ERROR,error);
		catch(Exception){ error=-1; }
		if(error!=0||joinErrorSet.isSet(joinSocket)){ abortJoin(); return null; }
		joinSocket.enableKeepAlive();
		auto connection=new TCPConnection(joinSocket);
		joinSocket=null;
		return connection;
	}
}

// Phobos supports setKeepAlive only on Windows and Linux. Elsewhere (e.g. on macOS) it throws, and the connection failed.
void enableKeepAlive(Socket socket){
	try socket.setKeepAlive(5,1);
	catch(Exception){
		try socket.setOption(SocketOptionLevel.SOCKET,SocketOption.KEEPALIVE,true); // with the times of the system
		catch(Exception){}
	}
}
struct Listener{
	RelayLink relay=null; // (the host of a game on a relay: the other players arrive through it, the network closes it)
	void makeRelay(RelayLink relay){
		enforce(!accepting,"listener already exists");
		this.relay=relay;
	}
	int fd=-1;
	void makeZerotier(ushort port){
		enforce(fd==-1,"zerotier listener already exists");
		int nfd=zts_bsd_socket(zts_af_inet, zts_sock_stream, zts_ipproto_tcp);
		enforce(nfd!=zts_err_arg,"bad arguments");
		enforce(nfd!=zts_err_service,"failed to make socket");
		enforce(nfd!=zts_err_socket,"failed to make socket");
		int yes=1;
		int err=zts_bsd_setsockopt(nfd,zts_sol_socket,zts_so_reuseaddr,&yes,int.sizeof);
		enforce(err==zts_err_ok,"failed to set socket option");
		zts_sockaddr_in saddr;
		uint addrlen=saddr.sizeof;
		err=zts_util_ipstr_to_saddr("0.0.0.0",port,&saddr,&addrlen);
		enforce(err==zts_err_ok,"bad address");
		err=zts_bsd_bind(nfd,&saddr,addrlen);
		enforce(err==zts_err_ok,"failed to bind");
		zts_bsd_listen(nfd,playerLimit);
		enforce(err==zts_err_ok,"listen failed");
		err=zts_set_blocking(nfd, false);
		enforce(err==zts_err_ok,"failed to set blocking mode");
		fd=nfd;
	}
	Socket listener;
	bool webSocket=true; // native TCP listeners also accept WebSocket connections (sniff "GET "; set false for raw TCP only)
	void make(bool useZerotier,ushort port=listeningPort){
		if(useZerotier) makeZerotier(port);
		version(WebAssembly) if(useZerotier) return; // (browsers cannot listen anywhere else)
		enforce(!listener, "listener already exists");
		listener=new Socket(AddressFamily.INET,SocketType.STREAM);
		listener.setOption(SocketOptionLevel.SOCKET,SocketOption.REUSEADDR,true);
		try{
			listener.bind(new InternetAddress(port));
			listener.listen(playerLimit);
			listener.blocking=false;
		}catch(Exception){
			listener=null;
		}
		enforce(listener!is null,text("cannot host on port ",port));
	}
	Connection acceptZerotier(){
		zts_sockaddr_in saddr;
		uint addrlen=saddr.sizeof;
		auto nfd=zts_bsd_accept(fd,&saddr,&addrlen);
		if(nfd<0) return null;
		int err=zts_set_blocking(nfd, false);
		enforce(err==zts_err_ok,"failed to set blocking mode");
		int idletime=5;
		err=zts_bsd_setsockopt(nfd,zts_ipproto_tcp,zts_tcp_keepidle,&idletime,int.sizeof);
		enforce(err==zts_err_ok,"failed to set socket option");
		int idleintvl=1;
		err=zts_bsd_setsockopt(nfd,zts_ipproto_tcp,zts_tcp_keepintvl,&idleintvl,int.sizeof);
		enforce(err==zts_err_ok,"failed to set socket option");
		int yes=1;
		err=zts_bsd_setsockopt(nfd,zts_ipproto_tcp,zts_tcp_keepalive,&yes,int.sizeof);
		enforce(err==zts_err_ok,"failed to set socket option");
		zts_bsd_setsockopt(nfd,zts_ipproto_tcp,zts_tcp_nodelay,&yes,int.sizeof); // (see TCPConnection)
		return new ZerotierTCPConnection(nfd);
	}
	SocketSet acceptSet=null;
	// Whether accept will find a connection. Without one it throws, and the host asks in every update: the exceptions stay in memory for
	// the whole game (the GC is disabled), each with a malloced stack trace.
	private bool isConnectionPending(){
		if(!acceptSet) acceptSet=new SocketSet(1);
		acceptSet.reset(); acceptSet.add(listener);
		try return Socket.select(acceptSet,null,null,Duration.zero)>0;
		catch(Exception){ return false; }
	}
	Connection accept(){
		if(relay) return relay.accept();
		if(fd!=-1){
			if(auto connection=acceptZerotier())
				return connection;
			if(!listener) return null;
		}
		enforce(listener!is null,"cannot accept connections");
		if(!isConnectionPending) return null;
		Socket socket=null;
		try socket=listener.accept();
		catch(Exception){}
		if(!socket||!socket.isAlive) return null;
		socket.blocking=false;
		socket.enableKeepAlive();
		version(WebAssembly) return new TCPConnection(socket);
		else return webSocket?new WebSocketServerConnection(socket):new TCPConnection(socket);
	}
	void close(){
		relay=null;
		if(fd!=-1){
			zts_bsd_close(fd);
			fd=-1;
		}
		if(listener){
			listener.close();
			listener=null;
		}
	}
	bool accepting(){
		return fd!=-1||listener||relay;
	}
}

struct Broadcaster{
	ulong net_id;
	bool useZerotier=false;
	void make(ulong net_id,bool useZerotier){
		this.net_id=net_id;
		this.useZerotier=useZerotier;
	}

	enum anyIP="0.0.0.0";
	//enum broadcastIP="255.255.255.255";
	//enum broadcastIP="224.0.0.1";
	//enum broadcastIP="10.243.255.255";
	bool listen_addr_initialized=false;
	bool send_addrs_initialized=false;
	zts_sockaddr_in listen_addr;
	Array!zts_sockaddr_in send_addrs;
	Address listenAddress=null;
	Array!Address sendAddresses;
	void initListenAddress(){
		if(listen_addr_initialized) return;
		if(useZerotier){
			uint addrlen=listen_addr.sizeof;
			int err=zts_util_ipstr_to_saddr(anyIP,listeningPort,&listen_addr,&addrlen);
			enforce(err==zts_err_ok,"bad address");
		}else{
			listenAddress=new InternetAddress(anyIP,listeningPort);
		}
		listen_addr_initialized=true;
	}
	void initSendAddresses(){
		if(send_addrs_initialized) return; // TODO: network configuration might change
		send_addrs.length=0;
		sendAddresses.length=0;
		Array!string broadcastIPs;
		if(useZerotier){
			zts_sockaddr_storage storage;
			zts_addr_get(net_id,zts_af_inet,&storage);
			enforce(storage.s2_len<=zts_sockaddr_in.sizeof);
			zts_sockaddr_in address=*cast(zts_sockaddr_in*)&storage;
			uint addr=address.sin_addr.s_addr;
			foreach(netmask;only(0x00ffffffu,0x0000ffffu)){ // TODO: is there a way to get netmask? for now we just try /24 and /16
				uint broadcast=addr|~netmask;
				import std.format:format;
				broadcastIPs~=format!"%d.%d.%d.%d"(broadcast&0xff,(broadcast>>8)&0xff,(broadcast>>16)&0xff,(broadcast>>24)&0xff);
			}
		}else{
			import netutil:getBroadcastAddresses;
			broadcastIPs=getBroadcastAddresses();
		}
		if(!broadcastIPs.length){
			stderr.writeln("warning: unable to broadcast");
			stderr.flush();
		}
		foreach(broadcastIP;broadcastIPs.data){
			if(useZerotier){
				zts_sockaddr_in send_addr;
				uint addrlen=send_addr.sizeof;
				int err=zts_util_ipstr_to_saddr(broadcastIP.toStringz,listeningPort,&send_addr,&addrlen);
				enforce(err==zts_err_ok,"bad address");
				send_addrs~=send_addr;
			}else{
				sendAddresses~=new InternetAddress(broadcastIP,listeningPort);
			}
		}
		send_addrs_initialized=true;
	}


	int listen_fd=-1;
	// ZeroTier needs up to two minutes to tell the others that somebody new listens to broadcasts, but they know it at once if this one
	// sends a broadcast, too. (The others ignore what is in it.)
	MonoTime nextSearch;
	enum searchDelay=1.seconds, search="SacEngine search";
	int listenZerotier(scope ubyte[] buffer,ref string from){
		if(listen_fd==-1){
			int fd=zts_bsd_socket(zts_af_inet,zts_sock_dgram,zts_ipproto_udp);
			enforce(fd!=zts_err_arg,"bad arguments");
			enforce(fd!=zts_err_service,"failed to make socket");
			enforce(fd!=zts_err_socket,"failed to make socket");
			int yes=1;
			int err=zts_bsd_setsockopt(fd,zts_sol_socket,zts_so_reuseaddr,&yes,int.sizeof);
			enforce(err==zts_err_ok,"failed to set socket option");
			//err=zts_bsd_setsockopt(fd,zts_sol_socket,zts_so_broadcast,&yes,int.sizeof);
			//enforce(err==zts_err_ok,"failed to set socket option");
			initListenAddress();
			uint addrlen=listen_addr.sizeof;
			err=zts_bsd_bind(fd,&listen_addr,addrlen);
			enforce(err==zts_err_ok,"failed to bind");
			err=zts_set_blocking(fd,false);
			enforce(err==zts_err_ok,"failed to set blocking mode");
			listen_fd=fd;
		}
		auto time=MonoTime.currTime;
		if(nextSearch<=time&&zts_addr_is_assigned(net_id,zts_af_inet)){
			nextSearch=time+searchDelay;
			ubyte[search.length] data=cast(immutable(ubyte)[search.length])search;
			sendZerotier(data[]);
		}
		zts_sockaddr_in from_addr=listen_addr;
		uint from_addrlen=from_addr.sizeof;
		int flags=0;
		auto ret=zts_bsd_recvfrom(listen_fd,buffer.ptr,buffer.length,flags,&from_addr,&from_addrlen);
		if(ret<=0) return 0;
		if(from_addr.sin_len!=from_addr.sizeof||from_addr.sin_family!=zts_af_inet)
			return 0;
		uint addr=from_addr.sin_addr.s_addr;
		import std.format:format;
		from=format("%d.%d.%d.%d",addr&0xff,(addr>>8)&0xff,(addr>>16)&0xff,(addr>>24)&0xff);
		return to!int(ret);
	}

	int send_fd=-1;
	void sendZerotier(scope ubyte[] buffer){
		if(send_fd==-1){
			int fd=zts_bsd_socket(zts_af_inet,zts_sock_dgram,zts_ipproto_udp);
			enforce(fd!=zts_err_arg,"bad arguments");
			enforce(fd!=zts_err_service,"failed to make socket");
			enforce(fd!=zts_err_socket,"failed to make socket");
			int yes=1;
			int err=zts_bsd_setsockopt(fd,zts_sol_socket,zts_so_reuseaddr,&yes,int.sizeof);
			enforce(err==zts_err_ok,"failed to set socket option");
			err=zts_bsd_setsockopt(fd,zts_sol_socket,zts_so_broadcast,&yes,int.sizeof);
			enforce(err==zts_err_ok,"failed to set socket option");
			err=zts_set_blocking(fd,false);
			enforce(err==zts_err_ok,"failed to set blocking mode");
			send_fd=fd;
		}
		initSendAddresses();
		foreach(ref send_addr;send_addrs.data){
			int flags=0;
			uint send_addrlen=send_addr.sizeof;
			zts_bsd_sendto(send_fd,buffer.ptr,buffer.length,flags,&send_addr,send_addrlen);
		}
	}

	Socket listener=null;
	int listen(scope ubyte[] buffer,ref string from){
		if(useZerotier) return listenZerotier(buffer,from);
		if(!listener){
			listener=new Socket(AddressFamily.INET,SocketType.DGRAM);
			listener.setOption(SocketOptionLevel.SOCKET,SocketOption.REUSEADDR, true);
			initListenAddress();
			listener.bind(listenAddress);
			listener.blocking=false;
		}
		Address fromAddr;
		auto ret=listener.receiveFrom(buffer,fromAddr);
		if(ret==Socket.ERROR||ret==0) return 0;
		from=fromAddr.toAddrString();
		return to!int(ret);
	}
	Socket sender=null;
	void send(scope ubyte[] buffer){
		if(useZerotier) return sendZerotier(buffer);
		if(!sender){
			sender=new Socket(AddressFamily.INET,SocketType.DGRAM);
			sender.setOption(SocketOptionLevel.SOCKET,SocketOption.REUSEADDR, true);
			sender.setOption(SocketOptionLevel.SOCKET,SocketOption.BROADCAST, true);
			sender.blocking=false;
		}
		initSendAddresses();
		foreach(sendAddress;sendAddresses.data){
			auto ret=sender.sendTo(buffer,sendAddress);
		}
	}

	void closeListener(){
		if(listen_fd!=-1){
			zts_bsd_close(listen_fd);
			listen_fd=-1;
		}
		if(listener){
			listener.close();
			listener=null;
		}
	}
	void closeSender(){
		if(send_fd!=-1){
			zts_bsd_close(send_fd);
			send_fd=-1;
		}
		if(sender){
			sender.close();
			sender=null;
		}

	}

	void close(){
		closeListener();
		closeSender();
	}
}

enum PlayerStatus{
	unconnected,
	dropped,
	connected,
	synched,
	commitHashReady,
	mapHashed,
	pendingGameInit,
	waitingOnData,
	readyToLoad,
	lateJoining,
	pendingLoad,
	loading,
	readyToStart,
	pendingStart,
	playing,
	playingBadSynch,
	pausedOnDrop,
	paused,
	desynched,
	readyToResynch,
	stateResynched,
	commitResynched,
	resynched,
	disconnected,
}

bool isConnectedStatus(PlayerStatus status)@nogc{
	return !status.among(PlayerStatus.unconnected,PlayerStatus.dropped,PlayerStatus.disconnected);
}
bool isPausedStatus(PlayerStatus status)@nogc{
	return !!status.among(PlayerStatus.pausedOnDrop,PlayerStatus.paused);
}
bool isDesynchedStatus(PlayerStatus status)@nogc{
	return PlayerStatus.desynched<=status && status<PlayerStatus.resynched;
}
bool isReadyToLoadStatus(PlayerStatus status)@nogc{
	return !!status.among(PlayerStatus.readyToLoad,PlayerStatus.resynched);
}
bool isUnresponsiveStatus(PlayerStatus status)@nogc{
	return PlayerStatus.connected<=status && status<=PlayerStatus.loading;
}
bool isReadyStatus(PlayerStatus status)@nogc{
	return isConnectedStatus(status) && !isDesynchedStatus(status) && PlayerStatus.readyToStart<=status;
}
bool isActiveStatus(PlayerStatus status)@nogc{
	return isConnectedStatus(status) && !isDesynchedStatus(status) && PlayerStatus.pendingStart<=status;
}

struct Player{
	PlayerStatus status;
	Settings settings;
	int slot=-1;

	Connection connection;
	float loadingProgress=0.0f; // in [0,1], for the players' loading progress before the game starts
	bool alive(){ return connection&&connection.alive; }
	void send(Packet p){
		if(alive)
			connection.send(p);
	}
	void send(Packet p,scope ubyte[] rawData){
		if(alive)
			connection.send(p,rawData);
	}
	void send(Packet p,scope ubyte[] rawData1,scope ubyte[] rawData2){
		if(alive)
			connection.send(p,rawData1,rawData2);
	}
	bool ready(){ return connection&&connection.ready; }
	Packet receive()in{
		assert(!!connection);
	}do{
		return connection.receive;
	}
	bool rawReady(){ return connection&&connection.rawReady; }
	void receiveRaw(scope void delegate(scope ubyte[]) dg)in{
		assert(rawReady);
	}do{
		return connection.receiveRaw(dg);
	}

	ubyte[32] challengeKey; // (host: secret key of the challenge that this player has to answer before it gets its id)
	bool challenged=false;
	bool absent=false; // (host: has not joined the continued game yet, see Network.addAbsentPlayer)
	bool initialized=false;
	bool lost=false,won=false;
	bool kicked=false; // (by the host, otherwise a player with status dropped lost the connection)
	bool wantsRestart=false; // (see Network.requestRestart)
	bool restarting=false; // (host: this player does not know yet that the game has started again, see Network.restartGame)
	int committedFrame=0;
	Queue!MonoTime* pingTimes;
	@property MonoTime pingTime(){
		if(!pingTimes||pingTimes.empty) return MonoTime.zero;
		return pingTimes.back;
	}
	MonoTime packetTime;
	Duration packetRelayTime; // (RelayLink.clock at packetTime)
	MonoTime joinTime; // (host: when the player asked to join, see Network.waitForDrop)
	Duration ping=-1.seconds;
	@property MonoTime oldestPingTime(){
		if(!pingTimes||pingTimes.empty) return MonoTime.zero;
		return pingTimes.front;
	}

	void drop()in{
		assert(!connection);
	}do{
		ping=-1.seconds;
		wantsRestart=restarting=false;
	}
	@nogc:
	bool wantsToControlState(){
		if(settings.observer) return false;
		return true;
	}
	bool allowedToControlState(){
		if(!wantsToControlState) return false;
		if(slot==-1) return false;
		if(lost) return false;
		return true;
	}
	bool requiredToControlState(){
		return allowedToControlState()&&!won;
	}
	bool votesOnRestart(){ return wantsToControlState&&slot!=-1; } // (also after the player has lost)
	bool isReadyToControlState(){
		if(!wantsToControlState) return false;
		return isReadyToLoadStatus(status)||isReadyStatus(status);
	}
	bool isControllingState(){
		if(!allowedToControlState) return false;
		return isConnectedStatus(status);
	}
	bool allowedToControlSide(B)(int side,Controller!B controller){
		if(!allowedToControlState()) return false;
		if(!controller) return false;
		auto slot=settings.slot;
		if(slot<0||slot>=controller.state.slots.length) return false;
		auto controlledSide=controller.state.slots[slot].controlledSide;
		return controlledSide==side;
	}
}

enum playerLimit=256;
enum listeningPort=9116;

final class SynchQueue{
	enum maxLength=1024;
	uint[maxLength] hashes;
	int start=0,end=0;
	void capReferences(int frame){
		end=min(end,frame+1);
		start=min(start,end);
	}
	void continueAt(int frame)in{
		assert(start==end);
	}do{
		start=end=frame;
	}
	void addReference(int frame,uint hash)in{
		assert(frame==end,text(frame," ",end));
	}do{
		while(end+1-start>cast(int)hashes.length)
			start++;
		hashes[(end++)%$]=hash;
	}
	bool check(int frame,uint hash){
		if(frame<start) return true; // too old. ignore, can be caused by lag spike
		if(frame>=end) return false; // impossibly recent
		return hashes[frame%$]==hash;
	}
}

final class Network(B){
	Array!Player players;
	//auto connectedPlayerIds(){ return iota(players.length).filter!(i=>isConnectedStatus(players[i].status)); }
	auto connectedPlayerIds(){ return iota(players.length).filterf(closure!((i,self)=>isConnectedStatus(self.players[i].status))(this)); }
	auto connectedPlayers(){
		//ref Player index(size_t i){ return players[i]; }
		//return connectedPlayerIds.map!index;
		static ref Player index(size_t i,typeof(this) self){ return self.players.data[i]; }
		return connectedPlayerIds.mapf(closure!index(this));
	}
	auto initializedPlayerIds(){
		return iota(players.length).filterf(closure!((i,self)=>isConnectedStatus(self.players[i].status)&&self.players[i].initialized)(this));
	}
	auto initializedPlayers(){
		static ref Player index(size_t i,typeof(this) self){ return self.players.data[i]; }
		return initializedPlayerIds.mapf(closure!index(this));
	}
	//auto readyPlayerIds(){ return iota(players.length).filter!(i=>players[i].isReadyToControlState||players[i].wantsToControlState&&(players[i].lost||players[i].won)); }
	auto readyPlayerIds(){ return iota(players.length).filterf(closure!((i,self)=>self.players[i].isReadyToControlState||self.players[i].wantsToControlState&&(self.players[i].lost||self.players[i].won))(this)); }
	auto readyPlayers(){
		//ref Player index(size_t i){ return players[i]; }
		//return readyPlayerIds.map!index;
		static ref Player index(size_t i,typeof(this) self){ return self.players.data[i]; }
		return readyPlayerIds.mapf(closure!index(this));
	}
	size_t numReadyPlayers(){ return readyPlayerIds.walkLength; }
	//auto potentialPlayerIds(){ return iota(players.length).filter!(i=>players[i].allowedToControlState); }
	auto potentialPlayerIds(){ return iota(players.length).filterf(closure!((i,self)=>self.players[i].allowedToControlState)(this)); }
	auto potentialPlayers(){
		//ref Player index(size_t i){ return players[i]; }
		//return potentialPlayerIds.map!index;
		static ref Player index(size_t i,typeof(this) self){ return self.players.data[i]; }
		return potentialPlayerIds.mapf(closure!index(this));

	}
	//auto requiredPlayerIds(){ return iota(players.length).filter!(i=>players[i].requiredToControlState); }
	auto requiredPlayerIds(){ return iota(players.length).filterf(closure!((i,self)=>self.players[i].requiredToControlState)(this)); }
	auto requiredPlayers(){
		//ref Player index(size_t i){ return players[i]; }
		//return requiredPlayerIds.map!index;
		static ref Player index(size_t i,typeof(this) self){ return self.players.data[i]; }
		return requiredPlayerIds.mapf(closure!index(this));
	}
	//auto activePlayerIds(){ return connectedPlayerIds.filter!(i=>players[i].isControllingState); }
	auto activePlayerIds(){ return connectedPlayerIds.filterf(closure!((i,self)=>self.players[i].isControllingState)(this)); }
	auto activePlayers(){
		//ref Player index(size_t i){ return players[i]; }
		//return activePlayerIds.map!index;
		static ref Player index(size_t i,typeof(this) self){ return self.players.data[i]; }
		return activePlayerIds.mapf(closure!index(this));
	}
	size_t numActivePlayers(){ return activePlayerIds.walkLength; }
	//auto requiredOrActivePlayerIds(){ return iota(players.length).filter!(i=>i==host||players[i].requiredToControlState||players[i].isControllingState); }
	auto requiredOrActivePlayerIds(){ return iota(players.length).filterf(closure!((i,self)=>i==self.host||self.players[i].requiredToControlState||self.players[i].isControllingState)(this)); }
	auto requiredOrActivePlayers(){
		//ref Player index(size_t i){ return players[i]; }
		//return requiredOrActivePlayerIds.map!index;
		static ref Player index(size_t i,typeof(this) self){ return self.players.data[i]; }
		return requiredOrActivePlayerIds.mapf(closure!index(this));
	}
	//auto requiredAndActivePlayerIds(){ return iota(players.length).filter!(i=>i==host||players[i].requiredToControlState&&players[i].isControllingState); }
	auto requiredAndActivePlayerIds(){ return iota(players.length).filterf(closure!((i,self)=>i==self.host||self.players[i].requiredToControlState&&self.players[i].isControllingState)(this)); }
	auto requiredAndActivePlayers(){
		//ref Player index(size_t i){ return players[i]; }
		//return requiredAndActivePlayerIds.map!index;
		static ref Player index(size_t i,typeof(this) self){ return self.players.data[i]; }
		return requiredAndActivePlayerIds.mapf(closure!index(this));
	}

	NetworkState!B networkState;
	void sidechannelChatMessage(R,S)(ChatMessageType type,R name,S message,Controller!B controller)in{
		assert(!!controller);
	}do{
		auto controlledSlot=-1,slotFilter=-1;
		if(!name.length) name="Anonymous";
		auto chatMessage=makeChatMessage!B(controlledSlot,slotFilter,type,name,message,controller.currentFrame);
		if(isHost) addCommand(-1,Command!B(-1,chatMessage));
		if(networkState) networkState.chatMessages.addChatMessage(move(chatMessage));
	}
	enum chatMessageLimit=512;
	// checks chat that the host forwards outside of the game state, and puts the host's values into it
	bool authorizeSidechannelChatMessage(int sender,ref ChatMessage!B message,Controller!B controller)in{
		assert(isHost&&!!controller);
	}do{
		bool observer=!players[sender].isControllingState;
		if(message.content.message.length>chatMessageLimit||message.content.title.length>chatMessageLimit){
			report!true(sender,"sent a chat message that is too long");
			return false;
		}
		if(observer){
			if(message.senderSlot!=players[sender].slot){
				report!true(sender,"tried to impersonate another player (slot ",message.senderSlot,")");
				disconnectPlayer(sender,controller);
				return false;
			}
			if(!players[sender].settings.observerChat){
				report!true(sender,"tried to send an observer chat message while muted");
				return false;
			}
			message.slotFilter=-1;
			message.content.type=ChatMessageType.observer;
			auto name=players[sender].settings.name;
			if(!name.length) name="Anonymous";
			message.content.title.length=0;
			foreach(char c;name) message.content.title~=c;
		}else{
			message.senderSlot=players[sender].slot;
			message.content.type=ChatMessageType.standard;
		}
		adjustChatMessage(message,controller.currentFrame);
		return true;
	}
	this(){
		// makeListener
		networkState=new NetworkState!B();
	}
	int host=0; // (the player who created the game, on a relay another player can take over, see updateRelay)
	ulong zerotier_net_id=0;
	bool advertiseGame=true;
	bool dumpTraffic=false;
	bool dumpNetworkStatus=false;
	bool dumpNetworkSettings=false;
	bool checkDesynch=true;
	bool stutterOnDesynch=false;
	bool kickOnDesynch=false;
	bool kickObserversOnDesynch=true;
	bool nudgeTimers=true;
	bool dropOnTimeout=true;
	bool pauseOnDrop=false;
	bool pauseOnDropOnce=false;
	bool resetOnRejoin=true;
	bool testLag=false;
	Duration startCountdown=Duration.zero; // (host) added to all start delays at game start
	bool countdownOnStart=true; // (host) the next synchronized start is the game start
	this(ref Options options){
		this.zerotier_net_id=options.zerotierNetwork;
		this.advertiseGame=options.advertiseGame;
		this.dumpTraffic=options.dumpTraffic;
		this.dumpNetworkStatus=options.dumpNetworkStatus;
		this.dumpNetworkSettings=options.dumpNetworkSettings;
		this.checkDesynch=options.checkDesynch;
		this.stutterOnDesynch=options.stutterOnDesynch;
		this.kickOnDesynch=options.kickOnDesynch;
		this.kickObserversOnDesynch=options.kickObserversOnDesynch;
		this.logDesynch_=options.logDesynch;
		this.nudgeTimers=options.nudgeTimers;
		this.dropOnTimeout=options.dropOnTimeout;
		this.pauseOnDrop=options.pauseOnDrop;
		this.resetOnRejoin=options.resetOnRejoin;
		this.testLag=options.testLag;
		this.startCountdown=(cast(long)(options.startCountdown*1000.0f)).msecs;
		this();
	}

	ubyte[32] identityKey; // (secret key of this player, see Settings.publicKey)
	bool isHost(){ return me==host; }
	SynchQueue synchQueue;
	Listener listener;
	Broadcaster broadcaster;
	void hostGame(Settings settings,bool useZerotier=false)in{
		assert(!players.length);
	}do{
		listener.make(useZerotier);
		broadcaster.make(zerotier_net_id,useZerotier);
		host=0;
		players~=Player(PlayerStatus.synched,settings,settings.slot,null);
		me=0;
		if(checkDesynch) synchQueue=new SynchQueue();
	}
	Joiner joiner;
	Settings joinSettings;
	// server: join (or host) the game of a dedicated server that belongs to its ticket (see internet.d), it is a relay
	bool joinGame(string hostIP, ushort port, Settings playerSettings,bool useZerotier=false,ServerLogin* server=null)in{
		assert(!players.length);
	}do{
		joinSettings=playerSettings;
		if(hostIP=="255.255.255.255"){
			broadcaster.make(zerotier_net_id,useZerotier);
			ubyte[maxAdvertisement] buffer;
			string from;
			while(!buffer[].startsWith(chain("SacEngine ",playerSettings.commit," hosted game"))){
				if(!broadcaster.listen(buffer,from))
					return false;
			}
			hostIP=from;
			broadcaster.closeListener();
		}
		auto connection=joiner.tryJoinServer(hostIP,port,useZerotier,server?server.wsUrl:null,server?server.wsCaFile:null);
		if(!connection) return false;
		if(testLag) connection=new DelayedConnection!B(connection);
		if(server){
			connection=server.secure(connection);
			sendMessage(connection,"play",server.ticket);
		}
		host=0;
		players~=Player(PlayerStatus.connected,Settings.init,-1,connection);
		sendJoin();
		return true;
	}
	void sendJoin(){
		import serialize_;
		joinSettings.serialized((scope ubyte[] settingsData){
			players[host].connection.send(Packet.join(settingsData.length),settingsData);
		});
	}
	// Games on a relay (see relay.d): the address of a joined game was a relay, all players of the game are connected through it.
	// This player hosts the game if it is the first one (as with hostGame, but the relay advertises the game), or once the relay
	// chooses it to replace the host. The other players stay connected and follow the new host.
	// The lobby and the game continue with the state of the new host, see Lobby.hostChanged and Network.takeOver.
	RelayLink relayLink=null;
	bool hostingOnRelay(){ return relayLink&&relayLink.hosting; }
	bool relayLost(){ return hostingOnRelay&&!relayLink.alive; } // (the host lost its connection to the relay: it is out of the game)
	bool tookOver=false; // (this player replaced another host)
	bool temporaryHost=false; // (this player only hosts the game because no active player was left)
	bool returnHost=false; // (the player who created the game was missed and is back: it gets the role again)
	bool creatorHosts=false; // (mission of a campaign: its player created the game and always gets the role back, see Lobby.returnToCampaign)
	bool gameOver=false; // (see endGame)
	void delegate() onHostChanged=null; // (this or another player replaced the host)
	enum creator=0; // (the player who created the game, also after it has left and joined again)
	private void joinedRelay(ref Packet p)in{ // (first packet of the relay)
		assert(!relayLink&&me==-1&&players.length==1);
	}do{
		auto connection=cast(ConnectionImpl)players[host].connection;
		enforce(!!connection,"relay not supported on this connection");
		players[host].connection=null;
		relayLink=new RelayLink(connection);
		relayLink.change=RelayLink.changeOf(p);
		if(!p.type.among(PacketType.relayHost)){
			joinHostOnRelay();
			return;
		}
		relayLink.becomeHost();
		reportedToRelay=null;
		players.length=0;
		host=0;
		listener.makeRelay(relayLink);
		players~=Player(PlayerStatus.synched,joinSettings,joinSettings.slot,null);
		me=0;
		if(checkDesynch) synchQueue=new SynchQueue();
		writeln("hosting the game on the relay");
		stdout.flush();
	}
	private void joinHostOnRelay(){ // (what an earlier host may have sent before it was gone is dropped)
		host=relayLink.change.hostPlayer;
		enforce(0<=host&&host<playerLimit,"bad player id from the relay");
		relayLink.becomeGuest();
		players.length=0;
		players.length=host+1;
		players[host]=Player(PlayerStatus.connected,Settings.init,-1,relayLink.toHost);
		sendJoin();
	}
	private void updateRelay(Controller!B controller){
		if(!relayLink) return;
		relayLink.pump();
		if(relayLink.changed){
			if(relayLink.change.hosting) takeOver(controller);
			else followNewHost(controller);
		}
		if(isHost) updateRelayRanks();
	}
	private void resetConnection(int i,Connection connection){
		players[i].connection=connection;
		players[i].ping=-1.seconds;
		players[i].pingTimes=null;
		confirmConnectivity(i);
	}
	// before the game is initialized, a host with status pendingGameInit starts the game (see Lobby.waitForGameStart):
	// the new host waits in the lobby like the previous one
	private void newHostWaitsInLobby(){
		if(players.data.any!((ref p)=>p.initialized)) return;
		if(players[host].status>PlayerStatus.mapHashed&&isConnectedStatus(players[host].status)) players[host].status=PlayerStatus.mapHashed;
	}
	private void takeOver(Controller!B controller)in{
		assert(relayLink&&relayLink.changed&&me!=-1&&!isHost);
	}do{
		auto previousHost=host;
		players[previousHost].connection=null;
		relayLink.becomeHost();
		reportedToRelay=null;
		host=me;
		tookOver=true;
		listener.makeRelay(relayLink);
		cancelStart();
		foreach(connection;relayLink.peers.byValue){
			if(connection.player==-1) continue; // (joins as usual)
			if(connection.player==me||connection.player>=players.length||players[connection.player].connection||!isConnectedStatus(players[connection.player].status)){
				connection.close();
				continue;
			}
			resetConnection(connection.player,connection);
		}
		if(checkDesynch) synchQueue=new SynchQueue();
		pendingSynchs.length=0;
		lobbyActions.length=0;
		foreach(ref player;players.data) player.restarting=false;
		acceptingNewConnections=true;
		report(me,"hosts the game now");
		newHostWaitsInLobby();
		foreach(i;0..to!int(players.length))
			if(i!=me&&!players[i].connection&&isConnectedStatus(players[i].status)) dropPlayer(i,controller);
		temporaryHost=players[me].initialized&&!players[me].isControllingState&&!activePlayers.any!((ref p)=>true);
		returnHost=false;
		if(onHostChanged) onHostChanged();
		if(players[me].initialized){
			// everyone continues with the state of this player (what the others sent to the previous host may be lost)
			if(controller) controller.continueSynchAsHost();
			foreach(i;0..to!int(players.length))
				if(players[i].initialized&&isConnectedStatus(players[i].status)) updateStatus(i,PlayerStatus.desynched);
		}
		// (a map that the previous host was sending does not arrive anymore)
		foreach(i;0..to!int(players.length))
			if(i!=me&&!players[i].initialized&&players[i].status==PlayerStatus.waitingOnData) requestStatusUpdate(i,PlayerStatus.commitHashReady);
	}
	private void followNewHost(Controller!B controller)in{
		assert(relayLink&&relayLink.changed);
	}do{
		auto change=relayLink.change;
		if(me==-1){
			joinHostOnRelay();
			return;
		}
		if(change.player!=me||change.hostPlayer<0||change.hostPlayer>=players.length||change.hostPlayer==me){ // (the new host does not know this player)
			relayLink.close();
			if(!isHost) dropPlayer(host,controller);
			return;
		}
		if(isHost){ // (handed over)
			listener.relay=null;
			foreach(ref player;players.data) player.connection=null;
			pendingJoin.length=0;
			pendingSynchs.length=0;
			temporaryHost=returnHost=false;
		}else players[host].connection=null;
		relayLink.becomeGuest();
		host=change.hostPlayer;
		resetConnection(host,relayLink.toHost);
		cancelStart();
		report(host,"hosts the game now");
		newHostWaitsInLobby();
		if(onHostChanged) onHostChanged();
	}
	// host: how well the guests could replace it, for when it is gone (0: not at all): they need the state of the game
	// (or in the lobby the map), players who play are preferred over observers
	private int relayRank(ref Player player){
		if(gameOver||!isConnectedStatus(player.status)) return 0;
		if(!players[me].initialized) return player.status<PlayerStatus.pendingGameInit?0:player.requiredToControlState?2:1;
		if(!player.initialized||player.status.among(PlayerStatus.lateJoining,PlayerStatus.pendingLoad,PlayerStatus.waitingOnData)) return 0;
		return (player.isControllingState?2:0)+(isDesynchedStatus(player.status)||player.status==PlayerStatus.playingBadSynch?1:2);
	}
	private void updateRelayRanks()in{
		assert(isHost);
	}do{
		if(!hostingOnRelay) return;
		foreach(i,ref player;players.data)
			if(auto connection=cast(RelayedConnection)player.connection)
				relayLink.setRank(connection,to!int(i),relayRank(player));
	}
	// host on a relay, before it leaves: the game is over for all players, so nobody replaces this one (the relay disconnects the others)
	void endGame(){
		gameOver=true;
		if(isHost) updateRelayRanks();
	}
	private bool returnsHost(){ return me!=creator&&(returnHost||creatorHosts&&isConnectedStatus(players[creator].status)); }
	// host on a relay: gives the role back to the player who created the game if the game had to wait for that player,
	// or to a player who plays if this one only observes and has the role because nobody else was left
	void checkHandOver()in{
		assert(isHost);
	}do{
		if(!hostingOnRelay||!playing||desynched) return;
		int target=-1;
		if(returnsHost) target=creator;
		else if(temporaryHost){
			if(players[me].isControllingState) temporaryHost=false;
			else foreach(i;activePlayerIds) if(target==-1&&i!=me) target=to!int(i);
		}
		if(target==-1||players[target].status!=PlayerStatus.playing) return;
		if(initializedPlayers.any!((ref p)=>p.status!=PlayerStatus.playing)) return; // (nobody is joining at the moment)
		handOver(target);
	}
	// the same in the lobby: the player who created the game always gets the role back, once it has the map
	void checkHandOverInLobby()in{
		assert(isHost);
	}do{
		if(!hostingOnRelay||!returnsHost) return;
		if(players[creator].status==PlayerStatus.pendingGameInit) handOver(creator);
	}
	private void handOver(int target){
		auto connection=cast(RelayedConnection)players[target].connection;
		if(!connection) return;
		temporaryHost=returnHost=false;
		relayLink.handOver(connection);
	}
	private int hostLostReceived=-1; // (see reportHostLost)
	// guest on a relay: nothing arrives from the host anymore, the relay checks this and chooses another host.
	// returns false if there is no answer from the relay either
	private bool reportHostLost(){
		if(!relayLink||relayLink.hosting||!relayLink.alive||hostLostReceived==relayLink.numReceived) return false;
		hostLostReceived=relayLink.numReceived;
		relayLink.reportHostLost();
		return true;
	}
	void abortJoin(){ // (joining from the main menu was canceled, see joinGame)
		joiner.abort();
		broadcaster.close();
	}
	bool synched(){ return me!=-1&&players[me].status>=PlayerStatus.synched; }
	bool hostCommitHashReady(){ return players[host].status>=PlayerStatus.commitHashReady; }
	bool hostMapHashed(){ return players[host].status>=PlayerStatus.mapHashed; }
	bool mapHashed(){ return me!=-1&&players[me].status>=PlayerStatus.mapHashed; }
	bool waitingOnData(){ return me!=-1&&players[me].status==PlayerStatus.waitingOnData; }
	bool pendingGameInit(){
		if(isHost) return requiredAndActivePlayers.any!((ref p)=>p.status==PlayerStatus.pendingGameInit);
		return hasGameInitData();
	}
	bool hostReadyToLoad(){ return isReadyToLoadStatus(players[host].status)||isReadyStatus(players[host].status); }
	/+bool clientsReadyToLoad(){
		return requiredAndActivePlayerIds.filter!(i=>i!=host&&players[i].connection).all!(i=>isReadyToLoadStatus(players[i].status)||isReadyStatus(players[i].status));
	}+/
	bool clientsReadyToLoad(){
		return requiredAndActivePlayerIds.filterf(closure!((i,host,self)=>i!=host&&self.players[i].connection)(host,this))
			.allf(closure!((i,self)=>isReadyToLoadStatus(self.players[i].status)||isReadyStatus(self.players[i].status))(this));
	}
	bool readyToLoad(){ return requiredAndActivePlayers.all!((ref p)=>isReadyToLoadStatus(p.status)||isReadyStatus(p.status)); }
	bool lateJoining(){ return me!=-1&&players[me].status==PlayerStatus.lateJoining; }
	bool loading(){ return me!=-1&&players[me].status==PlayerStatus.loading; }
	bool hostReadyToStart(){ return isReadyStatus(players[host].status); }
	/+bool clientsReadyToStart(){
		return requiredOrActivePlayerIds.filter!(i=>i!=host&&players[i].connection).all!(i=>isReadyStatus(players[i].status));
	}+/
	bool clientsReadyToStart(){
		return requiredOrActivePlayerIds.filterf(closure!((i,host,self)=>i!=host&&self.players[i].connection)(host,this)).allf(closure!((i,self)=>isReadyStatus(self.players[i].status))(this));
	}
	// without pauseOnDrop, the game (re)starts without the players who have dropped
	private bool isAwaited(ref Player p){ return pauseOnDrop||isConnectedStatus(p.status); }
	bool readyToStart(){ return requiredOrActivePlayers.all!((ref p)=>isReadyStatus(p.status)||!isAwaited(p)); }
	bool playing(){ return me!=-1&&players[me].status.among(PlayerStatus.playing,PlayerStatus.playingBadSynch) && !paused; }
	bool paused(){ return isPausedStatus(players[host].status); }
	bool anyoneDropped(){ return requiredPlayers.any!((ref p)=>p.status==PlayerStatus.dropped); }
	bool connectionLost=false; // (nothing arrived anymore, unlike a host who left)
	bool hostDropped(){ return players[host].status==PlayerStatus.dropped||relayLost; }
	bool anyonePending(){ return potentialPlayers.any!((ref p)=>!isActiveStatus(p.status)); }
	bool desynched(){ return initializedPlayers.any!((ref p)=>isDesynchedStatus(p.status)||p.status==PlayerStatus.resynched); }
	bool pendingResynch(){
		if(isHost){
			if(players[me].status.among(PlayerStatus.readyToResynch,PlayerStatus.stateResynched,PlayerStatus.resynched)) // resynch already initiated
				return false;
			return initializedPlayers.any!((ref p)=>isDesynchedStatus(p.status));
		}
		if(players[me].status==PlayerStatus.stateResynched) return false;
		return players[host].status==PlayerStatus.readyToResynch;
	}
	bool readyToResynch(){
		// (also if nobody needs the state of the host: the player who needed it can have dropped, or the host is alone after taking over)
		if(players[host].status!=PlayerStatus.readyToResynch) return false;
		return initializedPlayers.all!((ref p)=>p.status.among(PlayerStatus.readyToResynch,PlayerStatus.stateResynched));
	}
	bool stateResynched(){ return initializedPlayers.all!((ref p)=>p.status.among(PlayerStatus.stateResynched,PlayerStatus.resynched)); }
	int resynchCommittedFrame(){
		if(!isHost) return players[host].committedFrame;
		// the game goes on without dropped players. commands of the others can still be on their way for all later frames:
		if(!pauseOnDrop) return activePlayers.map!((ref p)=>p.committedFrame).fold!min(players[host].committedFrame);
		if(resetOnRejoin) return requiredOrActivePlayers.map!((ref p)=>p.committedFrame).fold!min(players[host].committedFrame);
		return requiredOrActivePlayers.map!((ref p)=>p.committedFrame).fold!max(players[host].committedFrame);
	}
	bool resynched(){ return initializedPlayers.all!((ref p)=>p.status==PlayerStatus.resynched)/+ && initializedPlayers.all!((ref p)=>p.committedFrame==players[host].committedFrame)+/; }
	int committedFrame(){
		if(pauseOnDrop) return requiredOrActivePlayers.map!((ref p)=>p.committedFrame).fold!min(players[isConnectedStatus(players[host].status)?host:me].committedFrame);
		return activePlayers.map!((ref p)=>p.committedFrame).fold!min(players[isConnectedStatus(players[host].status)?host:me].committedFrame);
	}
	int me=-1;
	@property ref settings(){ return players[me].settings; }
	@property int slot(){ return players[me].slot; }
	@property ref hostSettings(){ return players[host].settings; }
	@property hostStatus(){ return players[host].status; }
	void broadcast(Packet p,scope ubyte[] rawData)in{
		assert(purposeFromType(p.type)==PacketPurpose.broadcast);
		if(isHeaderType(p.type)) assert(p.rawDataSize==rawData.length);
		else assert(rawData.length==0);
	}do{
		if(isHost){
			foreach(i;0..players.length)
				players[i].send(p,rawData);
		}else players[host].send(p,rawData);
	}
	bool allowedToUpdateStatus(int actor,int player,PlayerStatus newStatus){
		if(!actor.among(host,player)) return false;
		auto oldStatus=players[player].status;
		if(isPausedStatus(oldStatus)&&newStatus==PlayerStatus.readyToResynch||isPausedStatus(newStatus)) return actor==host;
		if(oldStatus==PlayerStatus.paused&&newStatus==PlayerStatus.playing) return actor==host; // (the game menu closed, see Controller.updateMenuPause)
		return oldStatus<newStatus||
			oldStatus==PlayerStatus.playingBadSynch&&newStatus==PlayerStatus.playing||
			oldStatus==PlayerStatus.resynched&&newStatus==PlayerStatus.loading||
			oldStatus==PlayerStatus.pendingLoad&&newStatus==PlayerStatus.waitingOnData|| // late joining
			oldStatus==PlayerStatus.waitingOnData&&newStatus==PlayerStatus.playing|| // waiting on game state
			oldStatus==PlayerStatus.waitingOnData&&newStatus==PlayerStatus.commitHashReady|| // waiting on map data
			oldStatus.among(PlayerStatus.mapHashed,PlayerStatus.pendingGameInit)&&newStatus==PlayerStatus.commitHashReady|| // the host changed the map in the lobby
			actor==host&&newStatus.among(PlayerStatus.readyToLoad,PlayerStatus.unconnected,PlayerStatus.dropped)||
			actor==host&&newStatus==PlayerStatus.desynched&&isConnectedStatus(oldStatus); // (a new host starts the resynchronization again)
	}
	void requestStatusUpdate(int player,PlayerStatus newStatus)in{
		assert(isHost&&player!=me);
	}do{
		players[player].send(Packet.requestStatusUpdate(newStatus));
	}
	void requestStatusUpdateAll(PlayerStatus newStatus)in{
		assert(isHost);
	}do{
		foreach(i,ref player;players.data){
			if(i!=me) player.send(Packet.requestStatusUpdate(newStatus));
		}
		updateStatus(newStatus);
	}
	void updateStatus(int player,PlayerStatus newStatus)in{
		assert(player==me||isHost);
	}do{
		if(players[player].status==newStatus) return;
		if(!allowedToUpdateStatus(me,player,newStatus)) return;
		broadcast(Packet.updateStatus(player,newStatus),[]);
		players[player].status=newStatus;
	}
	void updateStatus(PlayerStatus newStatus)in{
		assert(me!=-1);
	}do{
		updateStatus(me,newStatus);
	}
	void updateSetting(string setting,T)(int player,T value){
		static if(setting.among("initialized","lost","won","kicked","wantsRestart")) enum path="";
		else enum path=".settings";
		if(mixin(`players[player]`~path~`.`~setting)==value) return;
		static if(setting=="map"){ // TODO: generalize
			enum blockSize=Packet.mapName.length;
			foreach(i;0..(value.length+blockSize-1)/blockSize){
				auto part=value[i*blockSize..min($,(i+1)*blockSize)];
				if(i==0) broadcast(Packet.setMap(player,part),[]);
				else broadcast(Packet.appendMap(player,part),[]);
			}
			broadcast(Packet.confirmMap(player),[]);
		}else static if(is(typeof(mixin(`players[player]`~path~`.`~setting))==S[],S)){ // TODO: generalize
			broadcast(Packet.clearArraySetting!setting(player),[]);
			foreach(entry;value) broadcast(Packet.appendArraySetting!setting(player,entry),[]);
			broadcast(Packet.confirmArraySetting!setting(player),[]);
		}else broadcast(Packet.updateSetting!setting(player,value),[]);
		mixin(`players[player]`~path~`.`~setting)=value;

		static if(setting=="pauseOnDrop"){
			if(player==me) pauseOnDrop=players[me].settings.pauseOnDrop;
		}
	}
	void updateSetting(string setting,T)(T value){
		updateSetting!setting(me,value);
	}
	void synchronizeSetting(string setting)()in{
		assert(isHost);
	}do{
		foreach(player;0..cast(int)players.length)
			updateSetting!setting(player,mixin(`hostSettings.`~setting));
	}
	void updateSettings(int player,Settings newSettings)in{
		assert(0<=player&&player<players.length);
		assert((player==me||isHost)&&players[player].status>=PlayerStatus.synched);
	}do{
		static foreach(setting;__traits(allMembers,Settings))
			updateSetting!setting(player,mixin(`newSettings.`~setting));
	}
	void updateSettings(Settings newSettings)in{
		assert(me!=-1&&players[me].status>=PlayerStatus.synched);
	}do{
		updateSettings(me,newSettings);
	}
	void addCommand(int frame,Command!B command)in{
		assert(playing&&players[me].committedFrame<=frame||command.type==CommandType.surrender||command.type==CommandType.chatMessage,text(players[me].status," ",players[me].committedFrame," ",frame));
	}do{
		tryCommit(frame);
		if(!isCommandWithRaw(command.type))
			broadcast(Packet.command(frame,command),[]);
		else{
			command.withRawCommandData((scope ubyte[] rawData){
				broadcast(Packet.commandRaw(frame,command,rawData.length),rawData);
			});
		}
	}
	void resetCommitted(int i,int frame)in{
		// (only meant to be used if player i is not playing)
		assert(isHost);
		assert(i==-1||i<players.length);
	}do{
		if(i!=-1&&players[i].committedFrame==frame) return;
		//if(i==-1&&players.data.all!((ref player)=>player.committedFrame==frame||player.committedFrame==0)) return;
		if(i==-1&&iota(players.length).allf(closure!((i,self,frame)=>self.players[i].committedFrame==frame||self.players[i].committedFrame==0)(this,frame))) return;
		foreach(k,ref player;players.data){
			if(k!=me) player.send(Packet.resetCommitted(i,frame));
			if(i==k||i==-1&&player.committedFrame!=0) player.committedFrame=frame;
		}
		if(i==me||i==-1) capSynch(frame);
	}
	void resetCommitted(int frame)in{
		assert(isHost&&!playing);
	}do{
		resetCommitted(-1,frame);
	}
	void commit(int i,int frame)in{
		assert(isHost||i==me&&players[me].status.among(PlayerStatus.playing,PlayerStatus.playingBadSynch,PlayerStatus.stateResynched));
	}do{
		broadcast(Packet.commit(i,frame),[]);
		players[i].committedFrame=max(players[i].committedFrame,frame);
	}
	bool canCommit(int frame){
		if(paused||pauseOnDrop&&anyoneDropped||desynched) return false;
		return players[me].committedFrame<frame &&
			players[me].status.among(PlayerStatus.playing,PlayerStatus.playingBadSynch,PlayerStatus.stateResynched);
	}
	void commit(int frame)in{
		assert(canCommit(frame),text(playing," ",players[me].committedFrame," ",frame));
	}do{
		commit(me,frame);
	}
	void tryCommit(int frame){
		if(!canCommit(frame)) return;
		commit(frame);
		if(isHost&&!pauseOnDrop) commitForJoiningPlayers();
	}
	// players who rejoin a running game cannot send commands before they have received the state of the game: meanwhile the
	// host commits for them, such that the others do not have to keep all frames since then (see Controller.updateNetwork,
	// which sets the first frame for which they can send commands together with the status waitingOnData)
	private void commitForJoiningPlayers()in{
		assert(isHost);
	}do{
		foreach(i;activePlayerIds){
			if(i==me||players[i].committedFrame>=players[me].committedFrame) continue;
			if(!players[i].status.among(PlayerStatus.connected,PlayerStatus.synched,PlayerStatus.commitHashReady,PlayerStatus.mapHashed,
			                            PlayerStatus.pendingGameInit,PlayerStatus.lateJoining,PlayerStatus.pendingLoad)) continue;
			commit(cast(int)i,players[me].committedFrame);
		}
	}
	enum AckHandler{
		none,
		measurePing,
	}
	AckHandler ackHandler=AckHandler.measurePing;
	void report(bool error=false,T...)(int player,T action){
		static if(error){
			if(players[player].settings.name=="") stderr.writeln("player ",player," ",action);
			else stderr.writeln(players[player].settings.name," (player ",player,") ",action);
			stderr.flush();
		}else{
			if(players[player].settings.name=="") writeln("player ",player," ",action);
			else writeln(players[player].settings.name," (player ",player,") ",action);
			stdout.flush();
		}
	}
	bool performPacketAction(int sender,ref Packet p,scope ubyte[] rawData,Controller!B controller)in{
		if(isHeaderType(p.type)) assert(p.rawDataSize==rawData.length);
		else assert(rawData.length==0);
	}do{
		if(dumpTraffic){
			writeln("from ",sender,": ",p);
			stdout.flush();
		}
		/+if(p.type==PacketType.commit){
			writeln("commit(",p.commitFrame,",",p.commitPlayer,")");
			stdout.flush();
		}else if(p.type==PacketType.command||p.type==PacketType.commandRaw){
			writeln("command(",p.frame,",(",p.networkCommand.side,",",p.networkCommand.id,",",p.networkCommand.type,"))");
			stdout.flush();
		}+/
		final switch(p.type){
			// relay (see relay.d):
			case PacketType.relayHost,PacketType.relayGuest:
				if(sender!=host||me!=-1||relayLink||players.length!=1){
					stderr.writeln("unexpected relay packet from player ",sender,": ",p);
					stderr.flush();
					return false;
				}
				joinedRelay(p);
				return false;
			case PacketType.relayPeerJoined,PacketType.relayPeerLeft,PacketType.relayData,PacketType.relayToHost,PacketType.relayHostReady,
			     PacketType.relayClose,PacketType.relayRank,PacketType.relayHandOver,PacketType.relayHostLost,PacketType.serverMessage:
				stderr.writeln("unexpected relay packet from player ",sender,": ",p);
				stderr.flush();
				return false;
			// peer to peer:
			case PacketType.nop: return true;
			case PacketType.disconnect:
				/+disconnectPlayer(sender,controller);
				report(sender,"disconnected");+/
				dropPlayer(sender,controller);
				return true;
			case PacketType.ping: players[sender].send(Packet.ack(p.pingId)); return true;
			case PacketType.ack:
				auto pingTime=p.pingId.hnsecs;
				bool found=false;
				while(players[sender].pingTimes&&!players[sender].pingTimes.empty&&(players[sender].pingTimes.front-MonoTime.zero)<=pingTime){
					found=(players[sender].pingTimes.front-MonoTime.zero)==pingTime;
					players[sender].pingTimes.popFront();
					if(found) break;
				}
				if(!found){
					static int numPingWarnings=0;
					if(++numPingWarnings<100){
						stderr.writeln("warning: ack from player ",sender," has no matching ping: ",p);
					}else if(numPingWarnings==100){
						stderr.writeln("warning: suppressing further warnings about bad ack packets");
					}
				}
				final switch(ackHandler) with(AckHandler){
					case none: return true;
					case measurePing:
						players[sender].ping=(B.time()-MonoTime.zero)-pingTime; // TODO: use a median over some window
						return true;
				}
			// host message:
			case PacketType.updatePlayerId:
				if(sender!=host){
					stderr.writeln("non-host player ",sender," attempted to update id: ",p);
					stderr.flush();
					return false;
				}
				if(me!=-1){
					stderr.writeln("host attempted to identify already identified player ",me,": ",p);
					stderr.flush();
					return false;
				}
				if(p.id<0||p.id>=players.length){
					stderr.writeln("attempt to identify to invalid id ",p.id);
					stderr.flush();
					return false;
				}
				me=p.id;
				pauseOnDrop=settings.pauseOnDrop;
				updateStatus(PlayerStatus.synched);
				return true;
			case PacketType.updateSlot:
				if(sender!=host){
					stderr.writeln("non-host player ",sender," attempted to update slot: ",p);
					stderr.flush();
					return false;
				}
				int slot=p.intValue;
				//if(slot!=-1 && players[p.player].slot!=slot && players.any!((ref p)=>p.slot==slot)){
				if(slot!=-1 && players[p.player].slot!=slot && iota(players.length).anyf(closure!((i,self,slot)=>self.players[i].slot==slot)(this,slot))){
					stderr.writeln("host attempted to put multiple players on same slot: ",p);
					stderr.flush();
					return false;
				}
				players[p.player].settings.slot=slot;
				players[p.player].slot=slot;
				return true;
			case PacketType.sendMap:
				if(sender!=host){
					stderr.writeln("non-host player ",sender," attempted to update map: ",p);
					stderr.flush();
					return false;
				}
				mapData.length=cast(size_t)p.rawDataSize;
				mapData.data[]=rawData[];
				return true;
			case PacketType.sendState:
				if(sender!=host){
					stderr.writeln("non-host player ",sender," attempted to update state: ",p);
					stderr.flush();
					return false;
				}
				controller.replaceState(rawData);
				return true;
			case PacketType.initGame:
				if(sender!=host){
					stderr.writeln("non-host player ",sender," attempted to initialize the game: ",p);
					stderr.flush();
					return false;
				}
				gameInitData.length=cast(size_t)p.rawDataSize;
				gameInitData.data[]=rawData[];
				return true;
			case PacketType.loadGame:
				if(sender!=host){
					stderr.writeln("non-host player ",sender," attempted to initiate loading: ",p);
					stderr.flush();
					return false;
				}
				if(!(isReadyToLoadStatus(players[me].status)||isReadyStatus(players[me].status))){
					stderr.writeln("attempt to load game before ready: ",p);
					stderr.flush();
					return false;
				}
				updateStatus(PlayerStatus.loading);
				return true;
			case PacketType.startGame:
				if(sender!=host){
					stderr.writeln("non-host player ",sender," attempted to start game: ",p);
					stderr.flush();
					return false;
				}
				if(!readyToStart){
					stderr.writeln("attempt to start game before ready: ",p);
					stderr.flush();
					return false;
				}
				scheduleStart(p.startDelay.hnsecs,p.startCountdown.hnsecs,false);
				return true;
			case PacketType.setFrame:
				if(sender!=host){
					stderr.writeln("non-host player ",sender," attempted to set frame: ",p);
					stderr.flush();
					return false;
				}
				if(controller) controller.setFrame(p.newFrame);
				return true;
			case PacketType.nudgeTimer:
				if(sender!=host){
					stderr.writeln("non-host player ",sender," attempted to nudge timer: ",p);
					stderr.flush();
					return false;
				}
				if(controller) controller.timer.adjust(p.timerAdjustHnsecs.hnsecs);
				return true;
			case PacketType.resetCommitted:
				if(sender!=host){
					stderr.writeln("non-host player ",sender," attempted to reset committed frame: ",p);
					stderr.flush();
					return false;
				}
				if(p.commitPlayer==-1){
					foreach(ref player;players.data)
						if(player.committedFrame!=0)
							player.committedFrame=p.commitFrame;
				}else players[p.commitPlayer].committedFrame=p.commitFrame;
				return true;
			case PacketType.requestStatusUpdate:
				if(sender!=host){
					stderr.writeln("non-host player ",sender," requested status update: ",p);
					stderr.flush();
					return false;
				}
				if(isDesynchedStatus(players[me].status)&&!isDesynchedStatus(p.requestedStatus)){
					stderr.writeln("warning: ignoring request to leave desynched status: ",p);
					stderr.flush();
					return false;
				}
				updateStatus(p.requestedStatus);
				return true;
			case PacketType.confirmSynch:
				if(!checkDesynch) return true;
				if(desynched){
					stderr.writeln("confirmSynch packet sent while desynched: ",p);
					stderr.flush();
					return false;
				}
				if(isHost){
					stderr.writeln("confirmSynch packet sent to host ",me,": ",p);
					stderr.flush();
					return false;
				}
				//if(controller) controller.confirmSynch(p.synchFrame,p.synchHash);
				return true;
			// host query:
			case PacketType.join:
				stderr.writeln("stray join packet: ",p);
				stderr.flush();
				controller.logDesynch(players[sender].settings.slot,rawData);
				return false;
			case PacketType.checkSynch:
				if(!checkDesynch) return true;
				if(players[sender].status==PlayerStatus.playingBadSynch) return false; // (sent before it got the state, see checkSynchHash)
				if(desynched){
					stderr.writeln("checkSynch packet sent while desynched: ",p);
					stderr.flush();
					return false;
				}
				if(!isHost){
					stderr.writeln("checkSynch packet sent to non-host player ",me,": ",p);
					stderr.flush();
					return false;
				}
				assert(!!synchQueue);
				if(synchQueue.end<=p.synchFrame){ // (the committed state of the host has not reached the frame yet, so it is not known if the hash is wrong)
					addPendingSynch(sender,p.synchFrame,p.synchHash);
					return true;
				}
				checkSynchHash(sender,p.synchFrame,p.synchHash,controller);
				return true;
			case PacketType.logDesynch:
				if(!isHost){
					stderr.writeln("logDesynch packet sent to non-host player ",me,": ",p);
					stderr.flush();
					return false;
				}
				controller.logDesynch(players[sender].settings.slot,rawData);
				return true;
			// broadcast:
			case PacketType.updateSetting,PacketType.clearArraySetting,PacketType.appendArraySetting,PacketType.confirmArraySetting,PacketType.setMap,PacketType.appendMap,PacketType.confirmMap:
				if(!sender.among(host,p.player)){
					stderr.writeln("non-host player ",sender," attempted to update another player's settings: ",p);
					stderr.flush();
					return false;
				}
				static assert(p.player.offsetof is p.mapPlayer.offsetof);
				if(p.player<0||p.player>=playerLimit){
					stderr.writeln("player id out of range: ",p);
					stderr.flush();
					return false;
				}
				if(p.player>=players.length) players.length=p.player+1;
				if(isHost&&p.type.among(PacketType.clearArraySetting,PacketType.appendArraySetting)&&p.optionName[].startsWith("name\0")&&accountNickname(players[p.player])) return false;
				if(players[p.player].status>=PlayerStatus.loading){
					stderr.writeln("attempt to change settings after game started loading: ",p);
					stderr.flush();
					return false;
				}
				if(players[p.player].status>=PlayerStatus.readyToLoad){
					stderr.writeln("attempt to change settings after marked ready to load:  ",p);
					stderr.flush();
					return false;
				}
				if(p.type==PacketType.updateSetting){
					auto len=0;
					while(len<p.optionName.length&&p.optionName[len]!='\0') ++len;
					switch(p.optionName[0..len]){
						static foreach(setting;__traits(allMembers,Settings)){{
							alias T=typeof(mixin(`players[p.player].settings.`~setting));
							static if(!is(T==S[],S)){
								case setting:
									mixin(`players[p.player].settings.`~setting)=p.getValue!T();
									static if(setting=="pauseOnDrop"){
										if(p.player==me) pauseOnDrop=players[me].settings.pauseOnDrop;
									}
									return true;
							}
						}}
						static foreach(status;["initialized","lost","won","kicked","wantsRestart"]){{
							alias T=bool;
							case status:
								mixin(`players[p.player].`~status)=p.getValue!T();
								return true;
						}}
						default:
							stderr.writeln("warning: unknown setting '",p.optionName[0..len],"'");
							stderr.flush();
							return false;
					}
				}else if(p.type==PacketType.clearArraySetting||p.type==PacketType.appendArraySetting){
					auto len=0;
					while(len<p.optionName.length&&p.optionName[len]!='\0') ++len;
					switch(p.optionName[0..len]){
						static foreach(setting;__traits(allMembers,Settings)){{
							alias T=typeof(mixin(`players[p.player].settings.`~setting));
							static if(is(T==S[],S)){
								case setting:
									if(p.type==PacketType.clearArraySetting) mixin(`players[p.player].settings.`~setting)=[];
									else if(p.type==PacketType.appendArraySetting){
										void append(string setting)(){ // (uses GC)
											if(mixin(`players[p.player].settings.`~setting).length<arrayLengthLimit)
												mixin(`players[p.player].settings.`~setting)~=p.getValue!S();
										}
										append!setting();
									}
									return true;
							}
						}}
						default:
							stderr.writeln("warning: unknown array setting '",p.optionName[0..len],"'");
							stderr.flush();
							return false;
					}
				}else if(p.type==PacketType.confirmArraySetting){
					auto len=0;
					while(len<p.optionName.length&&p.optionName[len]!='\0') ++len;
					if(p.optionName[0..len]=="name" && players[p.player].settings.name!=""){
						writeln("player ",p.player," is ",players[p.player].settings.name);
						stdout.flush();
					}
					if(p.optionName[0..len]=="commit" && players[p.player].settings.commit!="") report(p.player,"is at commit ",players[p.player].settings.commit);
				}else if(p.type==PacketType.setMap){
					auto len=0;
					while(len<p.mapName.length&&p.mapName[len]!='\0') ++len;
					players[p.mapPlayer].settings.map=p.mapName[0..len].idup;
				}else if(p.type==PacketType.appendMap){
					auto len=0;
					while(len<p.mapName.length&&p.mapName[len]!='\0') ++len;
					void append(){ // (uses GC)
						if(players[p.mapPlayer].settings.map.length<arrayLengthLimit)
							players[p.mapPlayer].settings.map~=p.mapName[0..len];
					}
					append();
				}else if(p.type==PacketType.confirmMap){
				}else assert(0);
				return true;
			case PacketType.updateStatus:
				if(p.player<0||p.player>=playerLimit){
					stderr.writeln("player id out of range: ",p);
					stderr.flush();
					return false;
				}
				if(p.player>=players.length) players.length=p.player+1;
				if(isHost&&p.newStatus==PlayerStatus.readyToLoad&&players[p.player].settings.commit!=hostSettings.commit){
					report!true(p.player,"tried to join with incompatible version #\n",
					            "they were using version ",players[p.player].settings.commit);
					disconnectPlayer(p.player,controller);
					return false;
				}
				if(allowedToUpdateStatus(sender,p.player,p.newStatus)){
					players[p.player].status=p.newStatus;
					if(p.newStatus==PlayerStatus.dropped||p.newStatus==PlayerStatus.unconnected){
						if(players[p.player].settings.commit!=hostSettings.commit){
							report!true(p.player,"tried to join with incompatible version #");
							stderr.writeln("they were using version ",players[p.player].settings.commit);
							stderr.flush();
						}else report(p.player,"dropped");
						players[p.player].drop();
					}
				}
				return true;
			static foreach(cmd;[PacketType.command,PacketType.commandRaw]){
				case cmd:
					if(controller){
						try{
							static if(cmd==PacketType.command) auto command=fromNetwork!B(p.networkCommand);
							else auto command=fromNetworkRaw!B(p.networkCommand,rawData);
							// sent before the player knew about the resynchronization: the player removes the command again,
							// see Controller.updateNetwork (a surrender is not repeated, therefore it is kept)
							if(isHost&&desynched&&command.id!=0&&command.type!=CommandType.surrender) return false;
							if(controller.state&&controller.state.committedFrame<=p.frame&&command.id!=0){
								if(!isHost||(players[sender].allowedToControlSide(command.side,controller)&&players[sender].isControllingState&&
								             command.type!=CommandType.setSideType)){ // (only the host decides this, see Controller.updateBotsOnDrop)
									controller.addExternalCommand(p.frame,move(command));
									return true;
								}
								report(sender,"sent an unauthorized command");
								return false;
							}
							if(command.type==CommandType.chatMessage&&command.id==0&&networkState){
								// chat that is not part of the game state (observer chat, chat while the game is not running)
								if(isHost&&!authorizeSidechannelChatMessage(sender,command.chatMessage,controller))
									return false;
								controller.addSidechannelChatMessage(command.chatMessage);
								if(isHost){
									command.withRawCommandData((scope ubyte[] rawData){
										forwardPacket(sender,Packet.commandRaw(controller.currentFrame,command,rawData.length),rawData,controller);
									});
									return false;
								}
								return true;
							}
							stderr.writeln("warning: invalid command ignored (frame: ",p.frame,", committed: ",controller.state.committedFrame,").");
							stderr.flush();
							return false;
						}catch(Exception e){
							report!true(sender,"sent a command with wrong encoding: ",e.msg);
							disconnectPlayer(sender,controller);
							return false;
						}
					}
					return true;
			}
			case PacketType.commit:
				players[p.commitPlayer].committedFrame=max(players[p.commitPlayer].committedFrame,p.commitFrame);
				//if(controller) controller.updateCommitted();
				if(isHost&&nudgeTimers){
					ping(p.commitPlayer);
					auto ping=players[p.commitPlayer].ping;
					auto lag=players[p.commitPlayer].oldestPingTime-B.time();
					if(ping>=lag){
						auto frameTime=1.seconds/updateFPS;
						auto deltaFrames=players[p.commitPlayer].committedFrame-players[host].committedFrame;
						auto drift=deltaFrames*frameTime+ping/2;
						auto correction=-drift/60;
						nudgeTimer(p.commitPlayer,correction);
					}
				}
				return true;
			case PacketType.jsonCommand:
				if(!isHost){
					stderr.writeln("jsonCommand packet sent to non-host player ",me,": ",p);
					stderr.flush();
					return false;
				}
				try{
					auto str=cast(const(char)[])rawData;
					import std.utf:validate;
					validate(str);
					import jsonInterface:parseJSONCommand,runJSONCommand;
					runJSONCommand(parseJSONCommand(str),controller,(scope const(char)[] response){
						players[sender].send(Packet.jsonResponse(response.length),cast(ubyte[])response);
					});
					return true;
				}catch(Exception e){
					report!true(sender,"sent an invalid json command: ",e.msg);
					return false;
				}
			case PacketType.jsonResponse:
				report!true(sender,"sent an unsolicited json response");
				return false;
			case PacketType.updateLoadingProgress:
				if(p.player<0||p.player>=playerLimit){
					stderr.writeln("player id out of range: ",p);
					stderr.flush();
					return false;
				}
				if(sender!=host&&sender!=p.player){
					report!true(sender,"tried to update the loading progress of player ",p.player);
					return false;
				}
				if(p.player>=players.length) players.length=p.player+1;
				import std.math: isNaN;
				players[p.player].loadingProgress=isNaN(p.loadingProgress)?0.0f:clamp(p.loadingProgress,0.0f,1.0f);
				return true;
			case PacketType.identityChallenge:
				if(answerChallenge(sender,rawData)) return true;
				stderr.writeln("bad challenge: ",p);
				stderr.flush();
				return false;
			case PacketType.identityProof:
				stderr.writeln("stray proof of identity: ",p);
				stderr.flush();
				return false;
			case PacketType.playerView,PacketType.commandArrivals:
				if(!controller) return false;
				if(isHost){
					if(!players[sender].isControllingState) return false; // (e.g. sent before the player knew about its defeat)
				}else if(sender!=host) return false;
				auto senderSlot=isHost?players[sender].slot:-1;
				if(p.type==PacketType.playerView?controller.receiveViews(rawData,senderSlot):controller.receiveArrivals(rawData,senderSlot)) return true;
				report!true(sender,p.type==PacketType.playerView?"sent an invalid view":"sent invalid arrivals of commands");
				return false;
			case PacketType.restartVote:
				if(p.player<0||p.player>=players.length||!sender.among(host,p.player)||isHost&&!players[p.player].votesOnRestart){
					report!true(sender,"sent an invalid vote to restart the game");
					return false;
				}
				if(players[p.player].wantsRestart) return false;
				players[p.player].wantsRestart=true;
				if(isHost) announceRestartVote(p.player,controller);
				return true;
			case PacketType.restartGame:
				if(sender!=host||isHost){
					stderr.writeln("non-host player ",sender," attempted to restart the game: ",p);
					stderr.flush();
					return false;
				}
				if(me==-1||!players[me].initialized||!controller){ // (still joining: the host sends the game initialization later)
					resetForRestart();
					return true;
				}
				gameInitData.length=cast(size_t)p.rawDataSize;
				gameInitData.data[]=rawData[];
				restartPending=true; // (see Lobby.restart)
				return true;
			case PacketType.gameRestarted:
				if(!isHost){
					stderr.writeln("gameRestarted packet sent to non-host player ",me,": ",p);
					stderr.flush();
					return false;
				}
				players[sender].restarting=false;
				return true;
			case PacketType.lobbyState,PacketType.lobbyMessage:
				if(sender!=host){
					stderr.writeln("non-host player ",sender," attempted to update the lobby: ",p);
					stderr.flush();
					return false;
				}
				if(p.type==PacketType.lobbyState){
					lobbyState.length=rawData.length;
					lobbyState.data[]=rawData[];
					lobbyStateReceived=true;
				}else if(lobbyMessages.length<lobbyQueueLimit) lobbyMessages~=LobbyPacket(sender,Array!ubyte(rawData));
				return true;
			case PacketType.lobbyAction:
				if(!isHost){
					stderr.writeln("lobbyAction packet sent to non-host player ",me,": ",p);
					stderr.flush();
					return false;
				}
				if(rawData.length>lobbyActionLimit||lobbyActions.length>=lobbyQueueLimit){
					report!true(sender,"sent too many or too large lobby actions");
					return false;
				}
				lobbyActions~=LobbyPacket(sender,Array!ubyte(rawData));
				return true;
		}
	}
	// lobby (before the game is initialized): the host replicates the lobby state and sends messages to the other players,
	// who send their actions to the host (the lobby takes them from here, their contents are up to the lobby)
	enum lobbyActionLimit=1024, lobbyQueueLimit=256;
	static struct LobbyPacket{
		int sender;
		Array!ubyte data;
	}
	Array!ubyte lobbyState; // (host: as replicated, other players: as received)
	bool lobbyStateReceived=false;
	Array!LobbyPacket lobbyMessages; // (received from the host)
	Array!LobbyPacket lobbyActions; // (host: received from the other players)
	void replicateLobbyState(scope ubyte[] data)in{
		assert(isHost);
	}do{
		if(lobbyState.data==data) return;
		lobbyState.length=data.length;
		lobbyState.data[]=data[];
		foreach(i,ref player;players.data)
			if(i!=me) player.send(Packet.lobbyState(data.length),data);
	}
	void sendLobbyMessage(scope ubyte[] data)in{
		assert(isHost);
	}do{
		foreach(i,ref player;players.data)
			if(i!=me) player.send(Packet.lobbyMessage(data.length),data);
	}
	void sendLobbyMessage(scope ubyte[] data,int player)in{ // (to this player only)
		assert(isHost);
	}do{
		if(player!=me&&0<=player&&player<players.length) players[player].send(Packet.lobbyMessage(data.length),data);
	}
	void sendLobbyAction(scope ubyte[] data)in{
		assert(!isHost&&data.length<=lobbyActionLimit);
	}do{
		players[host].send(Packet.lobbyAction(data.length),data);
	}
	// broadcasts this player's loading progress (in steps of 1%)
	void updateLoadingProgress(float progress){
		if(me==-1||me>=players.length) return;
		import std.math: floor;
		progress=floor(clamp(progress,0.0f,1.0f)*100.0f)/100.0f;
		if(players[me].loadingProgress==progress) return;
		players[me].loadingProgress=progress;
		broadcast(Packet.updateLoadingProgress(me,progress),[]);
	}
	void forwardPacket(int sender,Packet p,scope ubyte[] rawData,Controller!B controller){
		if(!isHost) return;
		// host forwards state updates to all clients
		// TODO: for commands, allow direct connections, to decrease latency
		final switch(purposeFromType(p.type)) with(PacketPurpose){
			case peerToPeer: break;
			case hostMessage:
				stderr.writeln("host message sent to host: ",p);
				stderr.flush();
				break;
			case broadcast:
				foreach(other;0..players.length){
					if(other==sender) continue;
					players[other].send(p,rawData);
				}
				break;
			case hostQuery: break;
		}
	}
	void handlePacket(int sender,Packet p,scope ubyte[] rawData,Controller!B controller){
		if(players[sender].restarting&&!p.type.among(PacketType.nop,PacketType.disconnect,PacketType.ping,PacketType.ack,PacketType.gameRestarted))
			return; // (belongs to the game before the restart)
		bool ok=performPacketAction(sender,p,rawData,controller);
		if(ok) forwardPacket(sender,p,rawData,controller);
	}
	void sendPlayerData(Connection connection,int player)in{
		assert(isHost);
	}do{
		if(!connection) return;
		static foreach(setting;__traits(allMembers,Settings)){{
			static if(setting=="map"){ // TODO: generalize
				enum blockSize=Packet.mapName.length;
				auto value=players[player].settings.map;
				foreach(i;0..(value.length+blockSize-1)/blockSize){
					auto part=value[i*blockSize..min($,(i+1)*blockSize)];
					if(i==0) connection.send(Packet.setMap(player,part));
					else connection.send(Packet.appendMap(player,part));
				}
				connection.send(Packet.confirmMap(player));
			}else static if(is(typeof(mixin(`players[player].settings.`~setting))==S[],S)){
				connection.send(Packet.clearArraySetting!setting(player));
				foreach(entry;mixin(`players[player].settings.`~setting)) connection.send(Packet.appendArraySetting!setting(player,entry));
				connection.send(Packet.confirmArraySetting!setting(player));
			}else connection.send(Packet.updateSetting!setting(player,mixin(`players[player].settings.`~setting)));
		}}
		connection.send(Packet.updateSlot(player,players[player].slot));
		static foreach(status;["initialized","lost","won","kicked","wantsRestart"])
			connection.send(Packet.updateSetting!status(player,mixin(`players[player].`~status)));
		if(players[player].committedFrame!=0) connection.send(Packet.commit(player,players[player].committedFrame)); // for late joins
		connection.send(Packet.updateStatus(player,players[player].status));
		connection.send(Packet.updateLoadingProgress(player,players[player].loadingProgress));
		// TODO: send address to attempt to establish peer to peer connection
	}
	void updatePlayerId(int newId)in{
		assert(isHost);
		assert(players[newId].status==PlayerStatus.connected);
	}do{
		players[newId].send(Packet.updatePlayerId(newId));
	}
	void updateSlot(int i,int slot)in{
		assert(isHost);
	}do{
		if(players[i].slot==slot){
			updateSetting!"slot"(i,slot);
			return;
		}
		foreach(j;0..players.length)
			players[j].send(Packet.updateSlot(i,slot));
		players[i].settings.slot=slot;
		players[i].slot=slot;
	}
	// host: the nickname that a dedicated server knows for the account of a player, null if there is none
	private static string accountNickname(ref Player player){
		auto connection=cast(RelayedConnection)player.connection;
		return connection&&connection.nickname.length?connection.nickname:null;
	}
	private static bool canReplacePlayer(ref Player cand,ref Player old,bool replaceUnnamed){
		if(old.connection) return false;
		//if(old.status==PlayerStatus.unconnected) return true;
		if(old.settings.observer!=cand.settings.observer) return false;
		if(old.settings.publicKey.length){ // (only the same player, in a continued game also with another name)
			if(old.settings.publicKey!=cand.settings.publicKey) return false;
			return old.settings.name==cand.settings.name||replaceUnnamed&&old.absent;
		}
		if(old.settings.name==cand.settings.name) return true;
		if(replaceUnnamed&&old.settings.name=="") return true;
		return false;
	}
	// a player who lost the connection can be back before the host has noticed this (see dropDelay). it must not get another place
	// in the game then: it would have no wizard, and the game would wait forever for the player who had it. therefore, while there is
	// a connected player with the same name, the new one waits until the old connection is dropped, or until it is known to work.
	// returns whether the player still has to wait
	enum rejoinDelay=1.seconds;
	private bool waitForDrop(ref Player joining,Controller!B controller)in{
		assert(isHost);
	}do{
		if(!joining.settings.name.length) return false;
		auto time=B.time();
		foreach(i;0..cast(int)players.length){
			auto player=&players[i];
			if(i==host||!player.connection) continue;
			if(player.settings.name!=joining.settings.name||player.settings.observer!=joining.settings.observer) continue;
			if(player.settings.publicKey.length&&player.settings.publicKey!=joining.settings.publicKey) continue; // (another player)
			if(player.alive){
				if(player.packetTime>=joining.joinTime+rejoinDelay) continue; // (another player with this name)
				if(time-joining.joinTime<rejoinDelay||time-lastUpdate>=rejoinDelay/2) return true; // (first read what has arrived)
				if(player.packetTime!=MonoTime.init&&silence(i)<(isUnresponsiveStatus(player.status)?dropDelay:rejoinDelay)) return true;
				report!true(i,"joins again, the previous connection is silent");
			}
			dropPlayer(i,controller);
			dumpPlayerInfo();
			return true; // (the game is paused first, as for all players who drop, see Controller.updateNetwork)
		}
		return false;
	}
	int addPlayer(Player player)in{
		assert(isHost);
	}do{
		/+auto validSpots=chain(iota(players.length).filter!(i=>i!=host&&canReplacePlayer(player,players[i],false)),
		                      iota(players.length+1).filter!(i=>i!=host&&(i==players.length||canReplacePlayer(player,players[i],true))));+/
		auto fltr1=closure!((i,host,player,players)=>i!=host&&canReplacePlayer(player,players[i],false))(host,player,players.data);
		auto fltr2=closure!((i,host,player,players)=>i!=host&&(i==players.length||canReplacePlayer(player,players[i],true)))(host,player,players.data);
		auto validSpots=chain(iota(players.length).filterf(fltr1),iota(players.length+1).filterf(fltr2));
		assert(!validSpots.empty);
		int newId=cast(int)validSpots.front;
		if(newId<players.length){
			if(newId==creator) returnHost=!players[me].initialized|| // (in the lobby)
				isPausedStatus(players[me].status)&&players[newId].requiredToControlState; // (the game waits for this player)
			enforce(players[newId].absent||players[newId].settings.name.among("",player.settings.name));
			players[newId].settings.name=player.settings.name;
			players[newId].settings.publicKey=player.settings.publicKey;
			player.settings=players[newId].settings;
			player.slot=players[newId].slot;
			player.settings.pauseOnDrop=pauseOnDrop;
			player.initialized=players[newId].initialized;
			player.lost=players[newId].lost;
			player.won=players[newId].won;
			if(pauseOnDrop) player.committedFrame=players[newId].committedFrame;
			else player.committedFrame=players[me].committedFrame;
			players[newId]=player;
			// the others may know a later frame from before the player dropped (its timer was ahead), and commit packets never go back:
			// without this they would commit frames before the commands of this player are known
			foreach(i,ref other;players.data) if(i!=me&&i!=newId) other.send(Packet.resetCommitted(newId,player.committedFrame));
		}else players~=player;
		//foreach(other;iota(cast(int)players.length).filter(i=>i!=newId))
		foreach(other;iota(cast(int)players.length).filterf(closure!((i,newId)=>i!=newId)(newId)))
			sendPlayerData(players[other].connection,newId);
		foreach(other;0..cast(int)players.length)
			sendPlayerData(players[newId].connection,other);
		if(lobbyState.length) players[newId].send(Packet.lobbyState(lobbyState.length),lobbyState.data);
		updatePlayerId(newId);
		updateRelayRanks();
		return newId;
	}
	bool acceptingNewConnections=true;
	void stopListening(){
		acceptingNewConnections=false;
		listener.close();
	}
	Array!Player pendingJoin;
	MonoTime advertiseTime;
	enum advertiseDelay=200.msecs;
	// what the LAN form of other players shows (see lan.d), set by the lobby of the host
	string advertisedMap=null;
	int advertisedSlots=0;
	private LanGame advertised;
	private string[] reportedToRelay;
	private void updateAdvertised(){
		if(!advertised.id.length) advertised.id=newLanId();
		advertised.host=settings.name;
		import std.path: baseName, stripExtension;
		advertised.map=(advertisedMap.length?advertisedMap:settings.map).replace("\\","/").baseName.stripExtension;
		advertised.players=0;
		foreach(ref player;players.data) if(player.wantsToControlState&&isConnectedStatus(player.status)) advertised.players++;
		advertised.slots=advertisedSlots;
		advertised.playing=players[me].initialized;
	}
	private void reportToRelay(){ // (it advertises the game, a dedicated server ignores this)
		auto time=B.time();
		if(advertiseTime!=MonoTime.init&&time-advertiseTime<advertiseDelay) return;
		advertiseTime=time;
		updateAdvertised();
		auto message=["game",advertised.map,advertised.players.to!string,advertised.slots.to!string,advertised.playing?"playing":"lobby",advertised.host];
		if(message==reportedToRelay||!relayLink.alive) return;
		reportedToRelay=message;
		sendMessage(relayLink.control,message);
	}
	void acceptNewConnections(Controller!B controller){
		if(hostingOnRelay) reportToRelay();
		if(!acceptingNewConnections||!listener.accepting) return;
		if(isHost){
			if(players.length>=playerLimit) return;
			if(advertiseGame&&!hostingOnRelay){
				auto time=B.time();
				auto sinceLastAdvert=time-advertiseTime;
				if(advertiseDelay<=sinceLastAdvert){
					updateAdvertised();
					auto data=advertisement(settings.commit,advertised);
					broadcaster.send(data.data);
					advertiseTime=time;
				}
			}
			for(;;){
				// TODO: detect reconnection attempts
				auto connection=listener.accept();
				if(!connection) break;
				if(testLag) connection=new DelayedConnection!B(connection);
				auto status=PlayerStatus.connected, settings=Settings.init, slot=-1;
				auto newPlayer=Player(status,settings,slot,connection);
				pendingJoin~=newPlayer;
			}
		}else{
			// TODO: accept peer-to-peer connections to decrease latency
		}
		void removePending(int i){
			swap(pendingJoin[i],pendingJoin[$-1]);
			pendingJoin.length=pendingJoin.length-1;
		}
		for(int i=0;i<pendingJoin.length;){
			if(!pendingJoin[i].alive){
				stderr.writeln("failed join attempt");
				stderr.flush();
				pendingJoin[i].connection.close();
				removePending(i);
			}else if(pendingJoin[i].joinTime!=MonoTime.init||pendingJoin[i].ready){
				try{
					if(pendingJoin[i].joinTime==MonoTime.init){
						auto type=pendingJoin[i].receive().type;
						if(!pendingJoin[i].challenged){
							enforce(type==PacketType.join,"no join packet");
							assert(pendingJoin[i].rawReady);
							import serialize_;
							pendingJoin[i].receiveRaw((scope ubyte[] data){ deserialize(pendingJoin[i].settings,ObjectState!B.init,data); });
							if(pendingJoin[i].settings.publicKey.length){
								challenge(pendingJoin[i]);
								i++;
								continue;
							}
						}else{
							if(type.among(PacketType.nop,PacketType.ping,PacketType.ack)) continue;
							enforce(type==PacketType.identityProof,"no proof of identity");
							assert(pendingJoin[i].rawReady);
							pendingJoin[i].receiveRaw((scope ubyte[] data){ checkProof(pendingJoin[i],data); });
						}
						if(auto nickname=accountNickname(pendingJoin[i])) pendingJoin[i].settings.name=nickname;
						pendingJoin[i].joinTime=B.time();
						// this seems to help somewhat with detecting reconnection attempts
						foreach(ref player;players.data) foreach(j;0..10) player.send(Packet.nop);
					}
					if(waitForDrop(pendingJoin[i],controller)){
						i++;
						continue;
					}
					auto newId=addPlayer(pendingJoin[i]);
					report(newId,"joined");
				}catch(Exception e){
					stderr.writeln("bad join attempt: ",e.msg);
					stderr.flush();
					pendingJoin[i].connection.close();
				}
				removePending(i);
			}else i++;
		}
	}
	// the player has to show that it is the one with the public key in its settings (see secure.identityProof)
	private static void challenge(ref Player player){
		import secure: KeyPair, keyFromText;
		keyFromText(player.settings.publicKey); // (throws if it is not valid)
		auto keys=KeyPair.random();
		player.challengeKey=keys.secretKey;
		player.challenged=true;
		player.send(Packet.identityChallenge(keys.publicKey.length),keys.publicKey[]);
	}
	private static void checkProof(ref Player player,scope const(ubyte)[] proof){
		import secure: KeyPair, keyFromText, identityProof;
		auto publicKey=keyFromText(player.settings.publicKey), challenge=KeyPair.fromSecret(player.challengeKey);
		auto expected=identityProof(challenge.secretKey,publicKey,challenge.publicKey,publicKey);
		enforce(proof.length==expected.length&&proof==expected[],"the player does not have its secret key");
	}
	private bool answerChallenge(int sender,scope const(ubyte)[] data){
		import secure: KeyPair, Key, identityProof;
		Key challenge;
		if(sender!=host||isHost||data.length!=challenge.length) return false;
		challenge=data;
		auto identity=KeyPair.fromSecret(identityKey), proof=identityProof(identity.secretKey,challenge,challenge,identity.publicKey);
		players[host].send(Packet.identityProof(proof.length),proof[]);
		return true;
	}
	void disconnectPlayer(int i,Controller!B controller){
		/+if(isHost||i==host){
			if(controller&&!players[i].settings.observer&&players[i].settings.controlledSide!=-1){// surrender
				auto controlledSide=controller.controlledSide;
				controller.controlledSide=players[i].settings.controlledSide;
				scope(exit) controller.controlledSide=controlledSide;
				controller.addCommand(max(controller.currentFrame,players[i].committedFrame),Command!B(players[i].settings.controlledSide));
			}
		}+/
		if(isHost) updateStatus(cast(int)i,PlayerStatus.disconnected);
		players[i].connection.close();
		players[i].connection=null;
		players[i].drop();
	}
	void dropPlayer(int i,Controller!B controller){
		if(!isHost&&i!=host) return;
		if(players[i].settings.commit!=hostSettings.commit){
			report!true(cast(int)i,"tried to join with incompatible version #");
			stderr.writeln("they were using version ",players[i].settings.commit);
			stderr.flush();
		}else report(cast(int)i,"dropped");
		if(controller){
			auto who=i==host?me:i;
			auto message=!players[who].allowedToControlState||players[who].won?"has left the game.":"has been dropped from the game.";
			sidechannelChatMessage(ChatMessageType.network,players[who].settings.name,message,controller);
		}
		if(!isHost){
			assert(i==host);
			players[i].status=PlayerStatus.dropped;
			foreach(ref player;players.data) if(!players[i].connection) player.status=PlayerStatus.dropped;
		}else updateStatus(cast(int)i,PlayerStatus.dropped);
		if(players[i].connection){ // (none: did not follow this player when it took over)
			players[i].connection.close();
			players[i].connection=null;
		}
		players[i].drop();
	}
	void kickPlayer(int i,Controller!B controller)in{
		assert(isHost);
	}do{
		report(cast(int)i,"was kicked");
		if(controller){
			auto message="has been kicked from the game.";
			sidechannelChatMessage(ChatMessageType.network,players[i].settings.name,message,controller);
		}
		updateSetting!"kicked"(cast(int)i,true);
		updateStatus(cast(int)i,PlayerStatus.dropped);
		players[i].connection.close();
		players[i].connection=null;
		players[i].drop();
	}
	enum pingDelay=1.seconds/60;
	enum dropDelay=5.seconds;
	enum unresponsiveDropDelay=61.seconds;
	enum desynchedDropDelay=61.seconds;
	enum unresponsiveDesynchedDropDelay=31.seconds;
	enum ldDelay=1.seconds;
	MonoTime lastUpdate;
	void ping(int i){
		auto time=B.time();
		auto sinceLastPing=time-players[i].pingTime;
		if(sinceLastPing<pingDelay)
			return;
		players[i].send(Packet.ping((time-MonoTime.zero).total!"hnsecs"));
		if(!players[i].pingTimes) players[i].pingTimes=new Queue!MonoTime();
		players[i].pingTimes.push(time);
	}
	void nop(int i){
		auto time=B.time();
		auto sinceLastPing=time-players[i].pingTime;
		if(sinceLastPing<pingDelay)
			return;
		players[i].send(Packet.nop);
	}
	void confirmConnectivity(int i){
		players[i].packetTime=B.time();
		if(relayLink) players[i].packetRelayTime=relayLink.clock;
	}
	// how long nothing has arrived from this player. on a relay, times when nothing arrived from the relay either do not count:
	// then the connection of this player here is the problem (e.g. a lag spike of the host, who must not drop all others)
	private Duration silence(int i){
		auto result=B.time()-players[i].packetTime;
		if(cast(RelayedConnection)players[i].connection) result=min(result,relayLink.clock-players[i].packetRelayTime);
		return result;
	}
	// nothing arrives from the relay: this player is out of the game. (a host waits a bit longer: the relay only replaces it once the
	// others have noticed. if nobody else is there, the relay waits for the host)
	enum relayLostDelay=6.seconds, hostRelayLostDelay=8.seconds;
	private void checkRelayConnectivity(Controller!B controller){
		if(!relayLink||!relayLink.alive||!dropOnTimeout||me==-1) return;
		bool alone=true;
		foreach(i,ref player;players.data) if(i!=me&&player.connection) alone=false;
		auto limit=!isHost?relayLostDelay:alone?RelayGame.timeout:hostRelayLostDelay;
		if(B.time()-relayLink.received<limit) return;
		report!true(me,"lost the connection to the relay");
		connectionLost=true;
		if(isHost) relayLink.close();
		else dropPlayer(host,controller);
	}
	// the host has dropped (or kicked) this player and told it: it does not wait for the connection to be closed
	private void leaveDropped()in{
		assert(!isHost&&me!=-1);
	}do{
		foreach(i,ref player;players.data){
			if(i==me) continue;
			player.status=PlayerStatus.dropped;
			if(!player.connection) continue;
			player.connection.close();
			player.connection=null;
			player.drop();
		}
	}
	void checkConnectivity(int i,Controller!B controller){
		if(!playing) nop(cast(int)i);
		// ignore players in unresponsive state unless we need to resynch:
		bool isUnresponsive=isUnresponsiveStatus(players[i].status)||me!=-1&&isUnresponsiveStatus(players[me].status);
		bool isDesynched=isDesynchedStatus(players[i].status)||me!=-1&&isDesynchedStatus(players[me].status);
		auto sinceLastPacket=silence(i);
		auto limit=isDesynched?
			(isUnresponsive?unresponsiveDesynchedDropDelay:desynchedDropDelay) :
			(isUnresponsive?unresponsiveDropDelay:dropDelay);
		if(dropOnTimeout&&players[i].packetTime!=MonoTime.init&&sinceLastPacket>=limit){
			if(!isHost&&i==host&&reportHostLost()){
				confirmConnectivity(i); // (reported again if nothing changes)
				return;
			}
			report!true(i,"timed out");
			if(!isHost) connectionLost=true;
			dropPlayer(i,controller);
		}
	}
	void timeoutText(scope void delegate(scope const(char)[]) sink){
		if(!dropOnTimeout) return;
		auto time=B.time();
		foreach(k,ref player;players.data){
			Duration sinceLastPacket;
			if(playing&&player.committedFrame!=0&&isConnectedStatus(player.status)&&!isUnresponsiveStatus(player.status)){
				if(k==me) continue;
				sinceLastPacket=max(0,players[me].committedFrame-player.committedFrame)*1.dur!"seconds"/60;
			}else{
				if(!player.connection) continue;
				sinceLastPacket=time-player.packetTime;
			}
			if(sinceLastPacket>=ldDelay){
				sink(player.settings.name==""?"Anonymous":player.settings.name);
				sink(" LD ");
				auto number=(sinceLastPacket-ldDelay).total!"msecs"/100;
				char[64] nm=0;
				int i=0;
				if(number==0){
					nm[0]='0';
					i=1;
				}
				for(i=0;i<nm.length&&number;i++){
					nm[i]='0'+number%10;
					number/=10;
				}
				if(i<2){
					nm[i..2]='0';
					i=2;
				}
				reverse(nm[0..i]);
				sink(nm[0..i-1]);
				sink(".");
				sink(nm[i-1..i]);
				sink("s\n");
			}
		}
	}
	void update(Controller!B controller){
		if(relayLost||restartPending) return;
		bool responsive=lastUpdate!=MonoTime.init&&B.time()-lastUpdate<dropDelay/2; // (otherwise first read what has arrived)
		acceptNewConnections(controller);
		dumpPlayerInfo();
		for(int i=0;i<players.length;i++){
			if(!players[i].connection) continue;
			if(!players[i].alive){
				dropPlayer(cast(int)i,controller);
				dumpPlayerInfo();
				continue;
			}
			while(players[i].ready){
				auto packet=players[i].receive;
				if(isHeaderType(packet.type)){
					assert(players[i].rawReady);
					players[i].receiveRaw((scope ubyte[] rawData){ handlePacket(cast(int)i,packet,rawData,controller); });
				}else handlePacket(cast(int)i,packet,[],controller);
				dumpPlayerInfo();
				confirmConnectivity(cast(int)i);
				if(restartPending) return; // (what follows belongs to the new game)
			}
			if(!isHost&&me!=-1&&!isConnectedStatus(players[me].status)){
				leaveDropped();
				break;
			}
			if(responsive) checkConnectivity(cast(int)i,controller);
		}
		if(responsive) checkRelayConnectivity(controller);
		updateRelay(controller);
		if(readyToRestart(controller)) restartPending=true;
		lastUpdate=B.time();
	}
	void dumpPlayerInfo(){
		if(dumpNetworkStatus){
			static Array!PlayerStatus curStatus;
			auto newStatus=players.data.map!((ref p)=>p.status);
			if(!equal(newStatus,curStatus.data)){
				curStatus.length=players.length;
				copy(newStatus,curStatus.data);
				writeln("player status: ",curStatus," ",players.data.map!((ref p)=>p.initialized));
				stdout.flush();
			}
		}
		if(dumpNetworkSettings){
			static Array!Settings curSettings;
			auto newSettings=players.data.map!((ref p)=>p.settings);
			if(!equal(newSettings,curSettings.data)){
				curSettings.length=players.length;
				copy(newSettings,curSettings.data);
				writeln("player settings: ",curSettings);
				stdout.flush();
			}
		}
	}
	bool idleLobby()in{
		assert(me==-1||players[me].status<=PlayerStatus.loading||players[me].status>max(PlayerStatus.playing,PlayerStatus.playingBadSynch),text(me," ",me!=-1?text(players[me].status):""));
	}do{
		if(me!=-1&&players[me].status==PlayerStatus.disconnected) return false;
		update(null);
		Thread.sleep(1.msecs);
		return true;
	}

	// a player who is not there, but has a slot of the game: it can take the slot as if it had dropped (see Lobby.takeContinuedSeats).
	// with a public key only the player who has the secret key gets the slot
	void addAbsentPlayer(int slot,string name,string publicKey)in{
		assert(isHost);
	}do{
		auto id=to!int(players.length);
		foreach(i,ref player;players.data){ // (the player has left the lobby)
			if(i==me||player.connection||player.slot!=-1||player.settings.name!=name||player.settings.publicKey!=publicKey) continue;
			id=to!int(i);
			break;
		}
		if(id==players.length){
			Player player;
			player.settings.name=name;
			player.settings.publicKey=publicKey;
			player.settings.commit=hostSettings.commit;
			players~=player;
		}
		players[id].status=PlayerStatus.dropped;
		players[id].absent=true;
		players[id].settings.observer=false;
		players[id].settings.slot=players[id].slot=slot;
		foreach(ref player;players.data) sendPlayerData(player.connection,id);
	}
	void sendMap(int i,scope ubyte[] mapData,PlayerStatus nextStatus)in{
		assert(allowedToUpdateStatus(i,i,nextStatus));
	}do{
		players[i].send(Packet.sendMap(mapData.length),mapData);
		requestStatusUpdate(cast(int)i,nextStatus);
	}
	void sendState(int i,scope ubyte[] stateData,scope ubyte[] commandData,PlayerStatus nextStatus)in{
		assert(allowedToUpdateStatus(i,i,nextStatus));
	}do{
		// stderr.writeln("sending state to player ",i);
		players[i].send(Packet.sendState(stateData.length+commandData.length),stateData,commandData);
		requestStatusUpdate(cast(int)i,nextStatus);
	}
	void sendStateAll(alias filter,T...)(scope ubyte[] stateData,scope ubyte[] commandData,PlayerStatus nextStatus,T args){
		foreach(i,ref player;players.data){
			if(i==me) continue;
			if(!filter(cast(int)i,args)) continue;
			sendState(cast(int)i,stateData,commandData,nextStatus);
		}
	}
	Array!ubyte gameInitData;
	bool hasGameInitData(){ return !!gameInitData.length; }
	void clearGameInitData(){ gameInitData.length=0; }
	void initGame(int i,scope ubyte[] gameInitData)in{
		assert(isHost);
	}do{
		players[i].send(Packet.initGame(gameInitData.length),gameInitData);
		updateSetting!"initialized"(i,true);
	}
	void initGame(scope ubyte[] gameInitData)in{
		assert(isHost);
	}do{
		foreach(i;0..players.length){
			if(i==me) continue;
			if(!players[i].status.among(PlayerStatus.pendingGameInit,PlayerStatus.readyToLoad))
				continue;
			initGame(cast(int)i,gameInitData);
		}
		// for late joining:
		updateSetting!"initialized"(true);
		this.gameInitData.length=gameInitData.length;
		this.gameInitData.data[]=gameInitData[];
	}
	// the host changed the map in the lobby (before the game starts): the players hash their copy again and get the map if they need it
	void changeMap(string name,int hash,scope ubyte[] data)in{
		assert(isHost);
	}do{
		updateSetting!"map"(name);
		updateSetting!"mapHash"(hash);
		mapData.length=data.length;
		mapData.data[]=data[];
		foreach(i,ref player;players.data)
			if(i!=me&&player.status.among(PlayerStatus.mapHashed,PlayerStatus.pendingGameInit,PlayerStatus.waitingOnData))
				requestStatusUpdate(cast(int)i,PlayerStatus.commitHashReady);
		updateStatus(PlayerStatus.commitHashReady);
	}
	// part of the map that has arrived from the host (NaN: no map is arriving)
	float mapDownloadProgress(){
		if(isHost||host<0||host>=players.length||!players[host].connection) return float.nan;
		return players[host].connection.receivingProgress(PacketType.sendMap);
	}
	Array!ubyte mapData;
	bool hasMapData(){ return !!mapData.length; }
	void clearMapData(){ mapData.length=0; }
	bool synchronizeMap(scope void delegate(string name) load)in{
		assert(isHost||load!is null);
	}do{
		if(!hostMapHashed) return false;
		auto name=hostSettings.map;
		auto hash=hostSettings.mapHash;
		if(isHost){
			if(hasMapData()){
				foreach(i,ref player;players.data){
					if(i==host) continue;
					if(player.status!=PlayerStatus.mapHashed) continue;
					if(player.settings.mapHash==hash) continue;
					// writeln("SENDING MAP: ",player.settings.mapHash," != ",hash);
					updateStatus(cast(int)i,PlayerStatus.waitingOnData);
					sendMap(cast(int)i,mapData.data,PlayerStatus.commitHashReady);
				}
			}
			return mapHashed;//&&requiredAndActivePlayers.all!((ref p)=>p.settings.map==name&&p.settings.mapHash==hash);
		}else{
			if(settings.map.replace("\\","/")!=name.replace("\\","/")){ // (the host changed the map in the lobby: this player hashes the new one first, data of the old one is dropped)
				clearMapData();
				return false;
			}
			if(settings.mapHash!=hash&&hasMapData()){
				// writeln("SLEEPING AFTER MAP DOWNLOAD"); imported!"core.thread".Thread.sleep(5.seconds);
				import std.digest.crc;
				auto crc32=digest!CRC32(mapData.data);
				static assert(typeof(crc32).sizeof==int.sizeof);
				if(*cast(int*)&crc32==hash){
					import std.path: buildPath, baseName, setExtension;
					auto localName=name;
					version(Windows){}else localName=localName.replace("\\","/"); // hack
					auto downloadPath=buildPath("maps",baseName(localName)); // local file, not the host's path (which need not exist here)
					import file=std.file: exists, rename;
					if(file.exists(downloadPath)){
						import std.format:format;
						auto newName=setExtension(downloadPath,format(".%08x.scp",settings.mapHash));
						file.rename(downloadPath,newName);
						stderr.writeln("existing map '",downloadPath,"' moved to '",newName,"'");
						stderr.flush();
					}
					mapData.data.toFile(downloadPath);
					stderr.writeln("downloaded map '",downloadPath,"'");
					stderr.flush();
					if(load!is null) load(downloadPath);
				}
				clearMapData();
			}
			return mapHashed&&settings.map.replace("\\","/")==name.replace("\\","/")&&settings.mapHash==hash;
		}
	}
	void load(int i)in{
		auto status=players[i].status;
		assert(isHost&&(isReadyToLoadStatus(status)||isReadyStatus(status)));
	}do{
		updateStatus(i,PlayerStatus.pendingLoad);
		players[i].send(Packet.loadGame);
	}
	void load()in{
		assert(isHost&&readyToLoad);
	}do{
		updateStatus(PlayerStatus.loading);
		foreach(i;connectedPlayerIds){
			if(i==me) continue;
			auto status=players[i].status;
			if(isReadyToLoadStatus(status)||isReadyStatus(status))
				load(cast(int)i);
		}
	}
	// synchronized start without blocking: the host calls start each frame while everyone is ready,
	// all players call updateStart each frame until they are playing
	bool measuringStartPings=false;
	bool startScheduled=false;
	bool focusCameraOnStart=false;
	MonoTime startTime;
	Duration scheduledCountdown;
	void scheduleStart(Duration delay,Duration countdown,bool focusCamera){
		startTime=B.time()+delay;
		scheduledCountdown=countdown;
		startScheduled=true;
		focusCameraOnStart=focusCamera;
	}
	// progress of the start countdown in [0,1] (reaches 1 at the same time for everyone), NaN if there is none
	float startCountdownProgress(){
		if(!startScheduled||scheduledCountdown<=Duration.zero) return float.nan;
		auto remaining=startTime-B.time();
		return clamp(1.0f-cast(float)remaining.total!"hnsecs"/scheduledCountdown.total!"hnsecs",0.0f,1.0f);
	}
	// progress of a resynchronization in [0,1] (steps completed by all players), NaN if there is none
	bool resynching=false;
	void updateResynching(){
		if(desynched) resynching=true;
		else if(paused||players[me].status.among(PlayerStatus.playing,PlayerStatus.playingBadSynch)) resynching=false;
	}
	float resynchProgress(){
		if(!resynching) return float.nan;
		static float stage(PlayerStatus status){
			switch(status) with(PlayerStatus){
				case desynched: return 0.0f;
				case readyToResynch: return 0.2f;
				case stateResynched: return 0.4f;
				case resynched, pendingLoad: return 0.6f;
				case loading: return 0.8f;
				default: return 1.0f;
			}
		}
		return initializedPlayers.filter!((ref p)=>isConnectedStatus(p.status)).map!((ref p)=>stage(p.status)).fold!min(1.0f);
	}
	// Restart (victory and defeat forms, game menu): once the game is over for all players (not observers) and each of them wants to play
	// it again, it starts anew from the same game initialization, for everyone at once. A player who has left cannot agree, so the
	// others wait for it to come back. The scene notices restartPending and restarts the game (Lobby.restart), until then no
	// packets are read. Order of the packets: the host sends restartGame, afterwards only packets of the new game, and it ignores
	// what the other players sent before they confirm with gameRestarted
	bool restartPending=false;
	void requestRestart(Controller!B controller){
		if(me==-1||players[me].wantsRestart||!players[me].votesOnRestart) return;
		players[me].wantsRestart=true;
		broadcast(Packet.restartVote(me),[]);
		if(isHost) announceRestartVote(me,controller);
	}
	void countRestartVotes(out int votes,out int total){
		foreach(ref player;players.data){
			if(!player.votesOnRestart) continue;
			total++;
			if(player.wantsRestart) votes++;
		}
	}
	private void announceRestartVote(int player,Controller!B controller)in{
		assert(isHost);
	}do{
		int votes,total;
		countRestartVotes(votes,total);
		if(controller&&total>1) sidechannelChatMessage(ChatMessageType.network,players[player].settings.name,text("wants to restart the game (",votes,"/",total,")."),controller);
	}
	private bool readyToRestart(Controller!B controller){
		if(!isHost||!controller||!controller.hasStarted||!playing) return false;
		int votes,total;
		countRestartVotes(votes,total);
		if(!total||votes!=total) return false;
		foreach(ref player;players.data){
			if(player.votesOnRestart&&!(player.lost||player.won)) return false;
			if(player.initialized&&isConnectedStatus(player.status)&&player.status!=PlayerStatus.playing) return false; // (joining, resynchronizing)
		}
		return true;
	}
	void restartGame(scope ubyte[] gameInitData)in{ // (host)
		assert(isHost&&restartPending);
	}do{
		foreach(i,ref player;players.data){
			if(i==me||!player.connection) continue;
			player.send(Packet.restartGame(gameInitData.length),gameInitData);
			player.restarting=player.initialized;
		}
		this.gameInitData.length=gameInitData.length; // (for late joining)
		this.gameInitData.data[]=gameInitData[];
		resetForRestart();
		if(checkDesynch) synchQueue=new SynchQueue();
		pendingSynchs.length=0;
		acceptingNewConnections=false; // (until the game has started)
		countdownOnStart=true;
	}
	void confirmRestart()in{ // (other players)
		assert(!isHost&&restartPending);
	}do{
		players[host].send(Packet.gameRestarted);
		resetForRestart();
	}
	private void resetForRestart(){ // (every player does this on its own)
		restartPending=false;
		cancelStart();
		resynching=false;
		networkState.chatMessages=typeof(networkState.chatMessages).init; // (the frames are those of the previous game)
		foreach(ref player;players.data){
			player.wantsRestart=false;
			if(!player.initialized) continue;
			player.lost=player.won=false;
			player.committedFrame=0;
			if(isConnectedStatus(player.status)) player.status=PlayerStatus.loading;
		}
	}
	void cancelStart(){
		measuringStartPings=false;
		startScheduled=false;
	}
	void start(Controller!B controller)in{
		assert(isHost&&readyToStart);
	}do{
		if(startScheduled) return;
		if(!measuringStartPings){
			ackHandler=AckHandler.measurePing;
			players[me].ping=Duration.zero;
			measuringStartPings=true;
		}
		if(requiredOrActivePlayers.any!((ref p)=>p.status!=PlayerStatus.desynched&&p.ping==-1.seconds&&isAwaited(p))){
			foreach(i,ref player;players.data)
				ping(cast(int)i);
			return;
		}
		measuringStartPings=false;
		bool hasOtherPlayers=players.data.any!((ref p)=>p.requiredToControlState&&p.alive);
		auto countdown=countdownOnStart&&hasOtherPlayers?startCountdown:Duration.zero;
		countdownOnStart=false;
		auto maxPing=initializedPlayers.map!((ref p)=>p.ping).reduce!max;
		writeln("pings: ",players.data.map!((ref p)=>p.ping.total!"msecs").map!(p=>p<0?-1:p));
		stdout.flush();
		foreach(i;connectedPlayerIds){
			if(players[i].ping==-1.seconds) continue;
			if(players[i].status!=PlayerStatus.readyToStart) continue;
			updateStatus(cast(int)i,PlayerStatus.pendingStart);
			auto delay=(maxPing-players[i].ping)/2+countdown;
			players[i].send(Packet.startGame(delay.total!"hnsecs",countdown.total!"hnsecs"));
		}
		scheduleStart(maxPing/2+countdown,countdown,true);
	}
	// returns true once this player has started playing
	bool updateStart(Controller!B controller){
		if(!startScheduled||B.time()<startTime) return false;
		startScheduled=false;
		updateStatus(PlayerStatus.playing);
		if(focusCameraOnStart&&controller&&controller.state){
			bool hasSlot=0<=slot&&slot<controller.state.slots.length;
			auto wizId=hasSlot?controller.state.slots[slot].wizard:0;
			if(wizId) B.focusCamera(wizId);
		}
		B.unpause();
		return true;
	}
	void setFrame(int player,int frame){
		players[player].send(Packet.setFrame(frame));
	}
	void setFrameAll(int frame){
		foreach(i,ref player;players.data)
			if(i!=me)
				player.send(Packet.setFrame(frame));
	}
	void nudgeTimer(int player,Duration adjustment){
		players[player].send(Packet.nudgeTimer(adjustment.total!"hnsecs"));
	}
	void pause(PlayerStatus status)in{
		assert(isHost);
		assert(isPausedStatus(status));
	}do{
		cancelStart(); // (unpause sets the status to playing)
		updateStatus(status);
	}
	void unpause()in{
		assert(isHost);
		assert(paused);
	}do{
		updateStatus(PlayerStatus.playing);
	}
	void addSynch(int frame,uint hash)in{
		assert(isHost);
	}do{
		synchQueue.addReference(frame,hash);
	}
	void capSynch(int frame)in{
		assert(isHost);
		assert(!!synchQueue);
	}do{
		synchQueue.capReferences(frame);
		removePendingSynchs(frame+1); // (the host computes the later frames again: their hashes may be from before the reset)
	}
	void continueSynchAt(int frame)in{
		assert(isHost);
	}do{
		synchQueue.continueAt(frame);
		pendingSynchs.length=0;
	}
	// hashes that players sent for committed frames that the host has not simulated yet: they are checked once the host
	// gets there on its own (see checkPendingSynchs), instead of simulating ahead when a hash arrives
	static struct PendingSynch{
		int player; // (-1: ignored)
		int frame;
		uint hash;
	}
	Array!PendingSynch pendingSynchs;
	enum pendingSynchLimit=SynchQueue.maxLength;
	void addPendingSynch(int player,int frame,uint hash)in{
		assert(isHost);
	}do{
		if(pendingSynchs.length>=pendingSynchLimit){ // (the oldest one is dropped)
			foreach(i;1..pendingSynchs.length) pendingSynchs[i-1]=pendingSynchs[i];
			pendingSynchs.length=pendingSynchs.length-1;
		}
		pendingSynchs~=PendingSynch(player,frame,hash);
	}
	void removePendingSynchs(int fromFrame){
		size_t j=0;
		foreach(i;0..pendingSynchs.length)
			if(pendingSynchs[i].frame<fromFrame) pendingSynchs[j++]=pendingSynchs[i];
		pendingSynchs.length=j;
	}
	void checkPendingSynchs(Controller!B controller)in{
		assert(isHost&&!!controller);
	}do{
		if(!pendingSynchs.length||!synchQueue) return;
		size_t j=0;
		foreach(i;0..pendingSynchs.length){
			auto pending=pendingSynchs[i];
			if(pending.player==-1) continue; // (see checkSynchHash)
			if(pending.frame>=synchQueue.end){ // (not reached yet)
				pendingSynchs[j++]=pending;
				continue;
			}
			if(!checkDesynch||desynched) continue; // (as when the hash arrived)
			if(pending.player>=players.length) continue;
			auto status=players[pending.player].status;
			if(!isConnectedStatus(status)||status==PlayerStatus.playingBadSynch) continue;
			checkSynchHash(pending.player,pending.frame,pending.hash,controller);
		}
		pendingSynchs.length=j;
	}
	void checkSynchHash(int sender,int frame,uint hash,Controller!B controller)in{
		assert(isHost&&!!synchQueue);
	}do{
		if(!synchQueue.check(frame,hash)&&(playing||frame<synchQueue.end)){
			sidechannelChatMessage(ChatMessageType.network,players[sender].settings.name,"desynchronized.",controller);
			report!true(sender,"desynchronized at frame ",frame);
			if(frame>=synchQueue.end){
				stderr.writeln("tried to synch on non-committed frame (after ",synchQueue.end,") ",players.data.map!((ref p)=>p.committedFrame)," ",players.data.map!((ref p)=>p.status));
				stderr.flush();
			}else{
				stderr.writeln("expected hash ",synchQueue.hashes[frame%$],", got ",hash);
				stderr.flush();
			}
			// --no-stutter-on-desynch: only this player gets the state of the host, nobody waits. the state comes with all commands that
			// the host knows, the player keeps its own commands that are still on their way (see Controller.replaceState)
			if(!stutterOnDesynch&&!kickOnDesynch&&players[sender].status==PlayerStatus.playing){
				updateStatus(sender,PlayerStatus.playingBadSynch); // (its hashes are ignored until it has the state)
				foreach(ref pending;pendingSynchs.data) if(pending.player==sender) pending.player=-1;
				with(controller.state){
					import serialize_;
					committed.serialized((scope ubyte[] stateData){
						commands.serialized((scope ubyte[] commandData){
							sendState(sender,stateData,commandData,PlayerStatus.playing);
						});
					});
				}
			}else if(kickOnDesynch||kickObserversOnDesynch&&!players[sender].allowedToControlState){
				kickPlayer(sender,controller);
			}else updateStatus(sender,PlayerStatus.desynched);
		}//else confirmSynch(sender,frame,hash);
	}
	void checkSynch(int frame,uint hash)in{
		assert(!isHost);
	}do{
		if(desynched) return;
		if(!checkDesynch) return;
		players[host].send(Packet.checkSynch(frame,hash));
		//writeln("checkDesynch(",frame,",",hash,"): ",committedFrame," ",players.map!((ref p)=>p.status)," ",players.map!((ref p)=>p.slot)," ",players.map!((ref p)=>p.committedFrame)," ",activePlayerIds);
	}
	/+void confirmSynch(int player,int frame,uint hash)in{
		assert(isHost);
	}do{
		if(desynched) return;
		if(!checkDesynch) return;
		players[player].send(Packet.confirmSynch(frame,hash));
	}+/
	bool logDesynch_=true;
	void logDesynch(scope ubyte[] stateData)in{
		assert(!isHost);
	}do{
		if(!logDesynch_) return;
		players[host].send(Packet.logDesynch(stateData.length),stateData);
	}

	void shutdown(){
		if(relayLink){ // (the others stay connected to the relay)
			foreach(ref player;players.data) player.connection=null;
			relayLink.close();
		}
		foreach(ref player;players.data){
			if(player.alive){
				player.send(Packet.disconnect());
				player.connection.close();
				player.connection=null;
			}
		}
		listener.close();
		broadcaster.close();
	}
}
