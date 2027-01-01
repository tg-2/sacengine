// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

import std.algorithm, std.range;
import std.uni: toLower;

enum commandHistoryFile="command-history.txt"; // (--persist-command-history)

// the commands ("/...") that the player has entered in the chat boxes of the lobby, the Internet screen and the game:
// Up and Down go through them, Ctrl+R searches them (the keys are handled in dagonBackend.d, this is the state)
struct CommandHistory{
	enum maxCommands=1000, maxLength=194; // (maxLength: as the entry boxes, see ElementState)
	string[] commands; // oldest first
	private string file; // new commands are appended to this file (null: not saved)

	static bool isCommand(scope const(char)[] text){ return text.length>1&&text[0]=='/'; }

	// reads the commands of earlier sessions, one per line, and saves the new ones in the same file
	void persist(string file){
		import std.file: exists, read;
		import std.string: lineSplitter;
		import std.utf: validate;
		this.file=file;
		try{
			if(!exists(file)) return;
			foreach(line;(cast(const(char)[])read(file)).lineSplitter){
				try validate(line);
				catch(Exception) continue;
				if(line.length<=maxLength) remember(line);
			}
		}catch(Exception e) warn("read",e);
	}
	void add(scope const(char)[] text){
		if(remember(text)&&file){
			import std.file: append;
			try append(file,commands[$-1]~"\n");
			catch(Exception e){
				warn("write",e);
				file=null; // (only one warning)
			}
		}
		reset();
	}
	private bool remember(scope const(char)[] text){
		if(!isCommand(text)||commands.length&&commands[$-1]==text) return false;
		if(commands.length>=maxCommands) commands=commands[$-maxCommands+1..$];
		commands~=text.idup;
		return true;
	}
	private void warn(string action,Exception e){
		import std.stdio: stderr;
		stderr.writefln!"warning: cannot %s %s: %s"(action,file,e.msg);
	}

	// Up, Down
	private size_t newer=0; // number of commands from the shown one to the newest one (0: none is shown, but the player's own text)
	private string draft; // the player's own text, which comes back after the newest command
	void reset(){
		newer=0;
		draft=null;
		searching=false;
	}
	private void show(size_t index,scope const(char)[] current){
		if(!newer) draft=current.idup;
		newer=commands.length-index;
	}
	// these return whether the text in the entry box changes from current to text
	bool previous(scope const(char)[] current,out string text){
		if(newer>=commands.length) return false;
		show(commands.length-newer-1,current);
		text=commands[$-newer];
		return true;
	}
	bool next(out string text){
		if(!newer) return false;
		newer--;
		text=newer?commands[$-newer]:draft;
		return true;
	}

	// Ctrl+R: incremental search from the newest to the oldest command, ignoring case
	bool searching=false;
	string query;
	private string lastQuery;
	private size_t match; // index of the command that was found, commands.length: none
	bool found(){ return searching&&match<commands.length; }
	string foundCommand(){ return found?commands[match]:null; }
	private bool search(size_t end){ // finds the newest command before end
		foreach_reverse(i,command;commands[0..end]){
			if(!command.map!toLower.canFind(query.map!toLower)) continue;
			if(found&&i!=match&&command==commands[match]) continue; // (the same command again)
			match=i;
			return true;
		}
		return false;
	}
	private void searchAgain(size_t end){
		match=commands.length;
		if(query.length) search(end);
	}
	// starts the search, or finds the next older command (without a query: uses the last one again)
	void searchOlder(){
		if(!searching){
			searching=true;
			query=null;
			match=commands.length;
		}else if(query.length){
			if(found) search(match); // (stays at the oldest one)
		}else{
			query=lastQuery;
			searchAgain(commands.length);
		}
	}
	void enterDchar(dchar d){
		import std.uni: isWhite, isControl;
		import std.utf: encode;
		if(isControl(d)||isWhite(d)&&d!=' ') return;
		char[4] buffer;
		auto length=encode(buffer,d);
		if(query.length+length>maxLength) return;
		query~=buffer[0..length];
		lastQuery=query;
		searchAgain(found?match+1:commands.length);
	}
	void deleteDchar(){
		import std.utf: strideBack;
		if(!query.length) return;
		query=query[0..$-strideBack(query)];
		if(query.length) lastQuery=query;
		searchAgain(commands.length);
	}
	// ends the search, returns whether the text in the entry box changes from current to text, the command that was found
	bool finishSearch(scope const(char)[] current,out string text){
		scope(exit) searching=false;
		if(!found) return false;
		show(match,current);
		text=commands[match];
		return true;
	}
}
