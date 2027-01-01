// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// sacplayer: joins a network game as a normal player, without window, graphics and sound. The Warlord bot plays, and somebody else
// (another program, or a person with a text editor) can read reports about the game and give the bot goals, see README.md.
// The other players need nothing special: all orders are sent as the commands of a player.
import headless;
import state, sacmap, sids, sacobject, sacspell, nttData, options, lobby, controller, network, recording_, util, wadmanager;
import bots.warlord;
import ntts: God;
import dlib.math;
import std.stdio, std.format, std.math: isNaN;
import std.string, std.conv, std.algorithm, std.range, std.exception;
import std.file: exists, rename, remove, readText, mkdirRecurse, append, fileWrite=write;
import std.path: buildPath, baseName, extension, stripExtension;
import std.datetime: Clock;
import core.time, core.thread;
import std.typecons: tuple;

alias B=HeadlessBackend;

// ---- what every player did, shown after the game ----

struct Statistics{
	struct Side{
		int seconds, near, withArmy, atEnemy, shielded, ghost;
		float mana=0.0f, army=0.0f, manaliths=0.0f, carried=0.0f, share=0.0f;
		int lost, lostFar, gained, guards, lastSouls=-1;
	}
	Side[int] sides;
	struct Unit{ int side, souls; Vector3f pos; bool guardian; }
	Unit[int] units;
	struct Moment{ int time; bool alive; Vector3f pos; float health, mana; int free, manaliths, army, near, enemies; }
	Moment[][int] moments; // (what every player had, for each second)
	int last=-1;
	void update(ObjectState!B s){ // (once a second)
		if(s.frame/updateFPS==last) return;
		last=s.frame/updateFPS;
		Unit[int] present; struct Wizard{ int id; Vector3f pos; bool alive, shield; float mana, maxMana; int souls; float health; }
		Wizard[int] wizards_;
		s.eachMoving!((ref MovingObject!B o,ObjectState!B s,Unit[int]* present,Wizard[int]* wizards_){
			if(o.isWizard){ if(auto w=s.getWizard(o.id)) (*wizards_)[o.side]=Wizard(o.id,o.position,o.creatureState.mode.isAlive,o.creatureStats.effects.shielded,o.creatureStats.mana,o.creatureStats.maxMana,w.souls,o.creatureStats.health/max(1.0f,o.creatureStats.maxHealth)); }
			else if(o.creatureState.mode.isAlive&&!o.isSacDoctor&&!o.sacObject.isManahoar) (*present)[o.id]=Unit(o.side,o.sacObject.numSouls,o.position,o.creatureStats.effects.isGuardian);
		})(s,&present,&wizards_);
		int[int] manaliths;
		s.eachBuilding!((ref Building!B b,int[int]* m){ if(b.isManalith) (*m)[b.side]++; })(&manaliths);
		foreach(k,ref w;wizards_){
			auto z=&sides.require(k,Side.init);
			z.seconds++;
			if(z.lastSouls!=-1&&w.souls>z.lastSouls) z.gained+=w.souls-z.lastSouls;
			z.lastSouls=w.souls;
			auto moment=Moment(last,w.alive,w.pos,w.health,w.mana/max(1.0f,w.maxMana),w.souls,manaliths.get(k,0));
			foreach(ref u;present) if(u.side==k&&!u.guardian){ moment.army+=u.souls; if(distance2D(u.pos,w.pos)<80.0f) moment.near+=u.souls; }
			foreach(ref u;present) if(!u.guardian&&s.getStance(k,u.side)==Stance.enemy&&distance2D(u.pos,w.pos)<80.0f) moment.enemies+=u.souls;
			moments.require(k,null)~=moment;
			if(!w.alive){ z.ghost++; continue; }
			z.mana+=w.mana/max(1.0f,w.maxMana); z.manaliths+=manaliths.get(k,0); z.carried+=w.souls; z.shielded+=w.shield;
			int all=0, close=0;
			foreach(ref u;present) if(u.side==k){ if(u.guardian){ z.guards++; continue; } all+=u.souls; if(distance2D(u.pos,w.pos)<80.0f) close+=u.souls; }
			z.army+=all;
			if(all){ z.withArmy++; z.share+=float(close)/all; }
			foreach(j,ref e;wizards_) if(s.getStance(k,j)==Stance.enemy&&distance2D(e.pos,w.pos)<100.0f){ z.atEnemy++; break; }
		}
		foreach(id,ref u;units){
			if(id in present||u.side !in sides) continue;
			sides[u.side].lost+=u.souls;
			if(auto w=u.side in wizards_) if(distance2D(w.pos,u.pos)>120.0f) sides[u.side].lostFar+=u.souls;
		}
		units=present;
	}
	// what every player decided to do, and what the situation was at that time
	string decisions(GameState!B game,string delegate(int) name,string delegate(Vector3f) where){
		auto w=appender!string;
		int[string] done; // (time of the same decision before)
		foreach(frame,ref list;game.commands.data) foreach(ref c;list.data){
			string what;
			int pause=10;
			switch(c.type) with(CommandType){
				case castSpell: if(!c.spell) continue; what="casts "~c.spell.name; pause=2; break;
				case useAbility: what="uses an ability"; if(c.spell) what~=": "~c.spell.name; break;
				case retreat: what="army follows"; break;
				case capture: what="army captures"; break;
				case move,advance: what=c.type==move?"army moves":"army advances"; break;
				case guard,guardArea: what="army guards"; break;
				case attack: what="army attacks"; break;
				case surrender: what="surrenders"; break;
				default: continue;
			}
			auto place=c.target.type==TargetType.none||c.type==CommandType.retreat?"":where(c.target.position);
			if(auto n=place.countUntil(" from ")+1) place="near "~place[n+5..$].findSplitBefore(" ")[0]; // ("57 from M6 (1076,1060)")
			if(place.length) what~=" "~place;
			auto time=cast(int)(frame/updateFPS), key=format("%d %s",c.side,what);
			if(auto t=key in done) if(time-*t<pause){ *t=time; continue; }
			done[key]=time;
			w.formattedWrite("%d:%02d %s: %s",time/60,time%60,name(c.side),what);
			if(auto m=c.side in moments){
				Moment now; bool any=false;
				foreach_reverse(ref x;*m) if(x.time<=time){ now=x; any=true; break; }
				if(any) w.formattedWrite("  [%s, health %.0f%%, mana %.0f%%, free souls %d, army %d (%d near), enemies near %d, manaliths %d]",now.alive?where(now.pos):"ghost",100*now.health,100*now.mana,now.free,now.army,now.near,now.enemies,now.manaliths);
			}
			w.put("\n");
		}
		return w.data;
	}
	string summary(GameState!B game,string delegate(int) name){
		auto w=appender!string;
		int[string][int] spells;
		foreach(ref list;game.commands.data) foreach(ref c;list.data) if(c.type==CommandType.castSpell&&c.spell) spells.require(c.side,null)[c.spell.name]++;
		w.formattedWrite("length %d:%02d\n",last/60,last%60);
		foreach(k;sides.keys.sort){
			auto z=sides[k];
			auto n=max(1,z.seconds-z.ghost); auto minutes=max(1.0f,z.seconds/60.0f);
			w.formattedWrite("\n%s: %s\n",name(k),game.current.sid.sides[k].state);
			w.formattedWrite("  mana %.0f%%  manaliths %.1f  guardians %.1f  army %.1f souls, %.0f%% of it near the wizard  carried %.1f souls\n",100*z.mana/n,z.manaliths/n,float(z.guards)/n,z.army/n,100*z.share/max(1,z.withArmy),z.carried/n);
			w.formattedWrite("  near an enemy wizard %.0f%%  shield %.0f%%  ghost %.0f%% of the time\n",100.0f*z.atEnemy/n,100.0f*z.shielded/n,100.0f*z.ghost/max(1,z.seconds));
			w.formattedWrite("  souls lost per minute %.1f (%.0f%% far from the wizard), collected %.1f\n",z.lost/minutes,100.0f*z.lostFar/max(1,z.lost),z.gained/minutes);
			auto mine=spells.get(k,null);
			w.formattedWrite("  spells: %s\n",mine.keys.sort!((a,b)=>mine[a]>mine[b]).map!(x=>format("%s %d",x,mine[x])).join(", "));
		}
		return w.data;
	}
}

// ---- places: names that stay the same during the game ----

struct Place{ string name; Vector3f pos; }

final class Player{
	Options options;
	Lobby!B lobby;
	WarlordAI ai;
	WarlordGoals goals;
	string folder, recordTo;
	Place[] places; // M1, M2, ...: manafounts (with or without a manalith), A0: own altar, A1, ...: the other altars
	int lastFrame=-1, lastThought=-1, lastReport=-1;
	bool paused=false; // the bot gives no orders
	Statistics statistics;

	@property ObjectState!B now(){ return lobby.controller.state.current; }
	@property int side(){ return lobby.controller.controlledSide; }

	// ---- files ----
	void log(string line,bool important=false){
		auto time=lobby&&lobby.controller?timeText(now.frame):"lobby";
		auto text=format("%s%s  %s",important?"! ":"  ",time,line);
		writeln(text); stdout.flush();
		append(buildPath(folder,"log.txt"),text~"\n");
	}
	static string timeText(int frame){ return format("%d:%02d",frame/(60*updateFPS),frame/updateFPS%60); }
	void writeFile(string name,string content){ // (never half written)
		auto temporary=buildPath(folder,name~".tmp");
		fileWrite(temporary,content);
		rename(temporary,buildPath(folder,name));
	}

	// ---- places ----
	string placeName(Vector3f pos,float range=25.0f){
		foreach(ref p;places) if(distance2D(p.pos,pos)<range) return p.name;
		return null;
	}
	string where(Vector3f pos){
		string best; float distance=float.infinity;
		foreach(ref p;places){ auto d=distance2D(p.pos,pos); if(d<distance){ distance=d; best=p.name; } }
		return distance<25.0f?"at "~best:format("%.0f from %s (%.0f,%.0f)",distance,best,pos.x,pos.y);
	}
	void findPlaces(ref WarlordView!B v){
		Vector3f[] founts, altars;
		foreach(ref s;v.sites.data){
			if(s.altar){ if(!s.own) altars~=s.pos; }
			else if(s.freeFount||s.manalith) founts~=s.pos;
		}
		if(v.homeAltar) places~=Place("A0",v.home);
		foreach(i,p;altars.sort!((a,b)=>distance2D(a,v.home)<distance2D(b,v.home)).array) places~=Place(text("A",i+1),p);
		foreach(i,p;founts.sort!((a,b)=>distance2D(a,v.home)<distance2D(b,v.home)).array) places~=Place(text("M",i+1),p);
	}

	// ---- report ----
	string sideName(int s){
		return s==side?"you":playerName(s);
	}
	string[int] names; // (players who have left have no name anymore)
	string playerName(int s){
		auto name=getSideName(s,now);
		if(name.length) names[s]=name;
		return names.get(s,format("side %d",s));
	}
	struct Known{ int side=-1; bool enemy, manalith; }
	Known[string] known; // who owned the places in the last report
	int lastArmySouls=-1; bool wasGhost=false, wasDesecrated=false;
	int lastChat=-1; size_t lastSidechannelChat=0; // (frame, index)
	int[string] lastThreat;

	string unitList(R)(R units){
		int[string] number;
		foreach(ref u;units) number[now.movingObjectById!((ref o)=>o.sacObject.name,()=>"")(u.id)]++;
		return number.keys.sort.map!(k=>number[k]>1?format("%d %s",number[k],k):k).join(", ");
	}
	void report(ref WarlordView!B v){
		auto w=appender!string;
		auto me=v.self;
		w.formattedWrite("time %s  goal: %s%s\n",timeText(now.frame),goalText(),paused?"  (bot paused)":"");
		w.formattedWrite("you: health %.0f/%.0f  mana %.0f/%.0f  free souls %d  %s%s\n",me.health,me.maxHealth,me.mana,me.maxMana,v.souls,where(me.pos),me.ghost?"  GHOST":"");
		w.formattedWrite("army: %d souls, strength %.0f, %s: %s\n",v.mainSouls,v.ownStrength,v.numFighters?where(v.center):"none",unitList(v.own.data.filter!(u=>u.inArmy)));
		w.formattedWrite("level %d, creatures you can summon: %s\n",v.level,v.wizard.getSpells().filter!(e=>e.spell.type==SpellType.creature&&e.level<=v.level).map!(e=>format("%s (%s, %d souls, %.0f mana)",e.spell.name,tagName(e.spell.tag),e.spell.soulCost,e.spell.manaCost)).join(", "));
		if(goals.numCreatures||goals.boldness!=1.0f||!goals.raids) w.formattedWrite("your settings: %s%s%s\n",goals.numCreatures?"make "~goals.creatures[0..goals.numCreatures].map!(t=>tagName(t)).join(", ")~"  ":"",goals.boldness!=1.0f?format("bold %.1f  ",goals.boldness):"",goals.raids?"":"raids off");
		foreach(ref f;v.friends.data) if(f.wizard){
			float enemies=0.0f, own=0.0f;
			foreach(ref e;v.enemies.data) if(!e.ghost&&distance2D(e.pos,f.pos)<130.0f) enemies+=e.strength;
			foreach(ref u;v.friends.data) if(distance2D(u.pos,f.pos)<130.0f) own+=u.strength;
			w.formattedWrite("ally %s: health %.0f/%.0f %s%s\n",sideName(f.side),f.health,f.maxHealth,where(f.pos),enemies>200.0f?format("  FIGHTS, strength %.0f against %.0f",own,enemies):"");
		}
		foreach(k;0..WarlordAI.maxSquads){
			if(!ai.squadTargets[k]) continue;
			foreach(ref s;v.sites.data) if(s.id==ai.squadTargets[k])
				w.formattedWrite("group %d (%s): %s %s\n",k+1,unitList(v.own.data.filter!(u=>u.squad==k)),s.own?"defends":"attacks",placeName(s.pos));
		}
		w.formattedWrite("manahoars %d, guards %d%s\n",v.numHoars,v.numGuards,v.combat?", fighting now":"");
		if(v.homeDesecrated) w.put("YOUR ALTAR IS BEING DESECRATED\n");
		if(v.desecrating) w.put("you are desecrating an enemy altar\n");
		w.put("\nplaces (distance from your altar / from you):\n");
		foreach(ref p;places){
			string owner="gone";
			float threat=0.0f;
			foreach(ref s;v.sites.data){
				if(distance2D(s.pos,p.pos)>15.0f||s.shrine) continue;
				threat=s.threat;
				owner=s.freeFount?"free manafount":format("%s of %s%s%s",s.altar?"altar":"manalith",sideName(s.side),s.enemy?" (enemy)":s.own?"":" (ally)",s.guardians?format(", %d guards",s.guardians):"");
				if(s.manalith) owner~=format(", health %.0f",s.health);
			}
			w.formattedWrite("  %-3s %4.0f,%4.0f  %4.0f / %4.0f  %s%s\n",p.name,p.pos.x,p.pos.y,distance2D(p.pos,v.home),distance2D(p.pos,me.pos),owner,threat>0.0f?format("  UNDER ATTACK (strength %.0f)",threat):"");
		}
		string godOf(int s){ // (the manaliths show it as well)
			auto wizard=now.getWizardForSide(s);
			if(!wizard) return "?";
			God result=God.none; int most=0;
			foreach(g;1..6){
				int number=0;
				foreach(entry;wizard.getSpells()) foreach(ref known;defaultSpells[g]) if(known.tag==entry.spell.tag){ number++; break; }
				if(number>most){ most=number; result=cast(God)g; }
			}
			return text(result);
		}
		w.formattedWrite("\ngods: you %s",godOf(side));
		foreach(s;0..cast(int)now.sid.sides.length){
			if(s==side||now.sid.sides[s].state!=SideState.playing||now.getStance(side,s)!=Stance.enemy) continue;
			auto wizard=now.getWizardForSide(s);
			if(!wizard) continue;
			w.formattedWrite(", %s (enemy) %s, level %d, will probably summon %s",sideName(s),godOf(s),wizard.level,
				wizard.getSpells().filter!(e=>e.spell.type==SpellType.creature&&e.spell.tag!=SpellTag.manahoar&&e.level<=wizard.level&&taste(e.spell.tag)>=30.0f).map!(e=>tagName(e.spell.tag)).join(", "));
		}
		w.put("\n\nenemies seen in the last 43 s:\n");
		bool[int] sides;
		foreach(ref e;v.enemies.data) if(!e.wild) sides[e.side]=true;
		foreach(s;sides.keys.sort){
			float strength=0.0f;
			foreach(ref e;v.enemies.data) if(e.side==s&&!e.ghost&&!e.wizard) strength+=e.strength;
			w.formattedWrite("  %s, creatures with strength %.0f: %s\n",sideName(s),strength,unitList(v.enemies.data.filter!(e=>e.side==s&&!e.wizard)));
			foreach(ref e;v.enemies.data) if(e.side==s&&e.wizard) w.formattedWrite("    wizard: health %.0f/%.0f %s%s%s%s\n",e.health,e.maxHealth,where(e.pos),e.ghost?" GHOST":"",e.shielded?" shielded":"",e.visible?"":" (not visible now)");
			// groups
			auto rest=v.enemies.data.filter!(e=>e.side==s&&!e.wizard&&!e.hoar).array;
			while(rest.length){
				auto first=rest[0].pos;
				auto group=rest.filter!(e=>distance2D(e.pos,first)<80.0f).array;
				rest=rest.filter!(e=>distance2D(e.pos,first)>=80.0f).array;
				w.formattedWrite("    group of %d %s: %s\n",group.length,where(first),unitList(group));
			}
		}
		if(!sides.length) w.put("  none\n");
		auto wild=v.enemies.data.filter!(e=>e.wild).array;
		if(wild.length) w.formattedWrite("  map creatures: %s, first %s\n",unitList(wild),where(wild[0].pos));
		int blue=0, red=0; Vector3f bluePos, redPos;
		float blueDistance=float.infinity, redDistance=float.infinity;
		foreach(ref s;v.soulList.data){
			auto d=distance2D(s.pos,me.pos);
			if(s.blue){ blue+=s.number; if(d<blueDistance){ blueDistance=d; bluePos=s.pos; } }
			else if(s.convertible){ red+=s.number; if(d<redDistance){ redDistance=d; redPos=s.pos; } }
		}
		w.put("\nsouls: ");
		w.formattedWrite("%d to collect%s, %d to convert%s\n",blue,blue?format(" (closest %s)",where(bluePos)):"",red,red?format(" (closest %s)",where(redPos)):"");
		writeFile("situation.txt",w.data);
	}
	// what somebody who does not look all the time should know
	void noticeEvents(ref WarlordView!B v){
		foreach(ref p;places){
			if(p.name[0]!='M') continue;
			Known k;
			foreach(ref s;v.sites.data) if(distance2D(s.pos,p.pos)<=15.0f&&s.manalith){ k=Known(s.side,s.enemy,true); }
			auto old=known.get(p.name,Known.init);
			if(p.name in known&&k!=old){
				if(old.manalith&&!k.manalith) log(format("manalith %s of %s destroyed",p.name,sideName(old.side)),old.side==side);
				else if(k.manalith) log(format("%s now %s a manalith at %s",sideName(k.side),k.side==side?"have":"has",p.name),k.side!=side);
			}
			known[p.name]=k;
			foreach(ref s;v.sites.data) if(s.own&&s.threat>100.0f&&distance2D(s.pos,p.pos)<=15.0f&&now.frame-lastThreat.get(p.name,-10000)>20*updateFPS){
				lastThreat[p.name]=now.frame;
				log(format("enemies near your manalith %s (strength %.0f)",p.name,s.threat),true);
			}
		}
		if(v.self.ghost!=wasGhost){ wasGhost=v.self.ghost; log(wasGhost?"your wizard is a ghost":"your wizard is alive again",true); }
		if(v.homeDesecrated!=wasDesecrated){ wasDesecrated=v.homeDesecrated; log(wasDesecrated?"your altar is being desecrated":"the desecration of your altar has ended",true); }
		auto souls=v.armySouls;
		if(lastArmySouls!=-1&&souls<=lastArmySouls-3){ log(format("your army has lost %d souls, %d are left",lastArmySouls-souls,souls),true); lastArmySouls=souls; }
		else if(souls>lastArmySouls||lastArmySouls==-1) lastArmySouls=souls;
	}
	void readChat(){
		void show(ref ChatMessage!B m){ log(format("chat, %s: %s",m.content.title.data,m.content.message.data),m.content.type.among(ChatMessageType.standard,ChatMessageType.observer)&&m.senderSlot!=lobby.controller.controlledSlot); }
		auto network=lobby.network;
		if(network){
			auto data=network.networkState.chatMessages.messages.data;
			foreach(ref m;data[min(lastSidechannelChat,$)..$]) show(m);
			lastSidechannelChat=data.length;
		}
		int last=lastChat;
		foreach(ref m;lobby.controller.state.committed.obj.opaqueObjects.chatMessages.messages.data){
			if(m.startFrame<=lastChat||!m.visibleToSlot(lobby.controller.controlledSlot,now)) continue;
			show(m);
			last=max(last,m.startFrame);
		}
		lastChat=last;
	}

	// ---- goals ----
	string goalText(){
		if(goals.objective==WarlordObjective.none) return format("none, the bot decides: %s%s",ai.objective,ai.objective!=WarlordObjective.none&&!isNaN(ai.objectivePosition.x)?" "~where(ai.objectivePosition):"");
		return format("%s %s%s",goals.objective,where(goals.position),later.map!(l=>", then "~l).join);
	}
	// position or name of a place
	bool parsePlace(string s,out Vector3f pos){
		foreach(ref p;places) if(icmp(p.name,s)==0){ pos=p.pos; return true; }
		auto parts=s.split(",");
		if(parts.length!=2) return false;
		try pos=Vector3f(parts[0].to!float,parts[1].to!float,0.0f);
		catch(Exception) return false;
		return pos.x>=0.0f&&pos.x<2560.0f&&pos.y>=0.0f&&pos.y<2560.0f;
	}
	int guardians=0; // of the building in goals.guard, before the new one
	string[] later; // goals after the current one
	string make(string[] names){
		goals.numCreatures=0;
		if(!names.length) return "the bot chooses the creatures";
		string[] chosen;
		foreach(name;names){
			bool any=false;
			foreach(entry;now.getWizardForSide(side).getSpells()){
				if(entry.spell.type!=SpellType.creature||icmp(entry.spell.name,name)!=0&&icmp(tagName(entry.spell.tag),name)!=0) continue;
				if(goals.numCreatures<WarlordGoals.maxCreatures) goals.creatures[goals.numCreatures++]=entry.spell.tag;
				chosen~=entry.spell.name; any=true;
			}
			if(!any) return format("unknown creature: %s",name);
		}
		return format("the bot summons %s",chosen.join(", "));
	}
	static string tagName(char[4] tag){ // the English name, whatever the language of the game is
		import std.traits: EnumMembers;
		foreach(t;__traits(allMembers,SpellTag)) if(__traits(getMember,SpellTag,t)==tag) return t;
		return null;
	}
	string say(string line){ // (also possible for observers, and after the game)
		auto text=line.strip["say".length..$].strip;
		if(!text.length||text.length>200) return "say: 1 to 200 characters";
		auto c=lobby.controller;
		auto wizard=side==-1?null:now.getWizardForSide(side);
		bool observing=!wizard||now.isDefeated(side)||!now.isValidTarget(wizard.id); // (chat as in the game: outside of the game state then)
		c.addCommand(Command!B(observing?-1:side,makeChatMessage!B(c.controlledSlot,-1,ChatMessageType.standard,observing?options.name:playerName(side),text,now.frame)));
		return null;
	}
	string give(string line,ref WarlordView!B v){ // answer
		auto words=line.split;
		if(!words.length) return null;
		auto command=words[0].toLower;
		switch(command){
			case "auto": goals=WarlordGoals.init; ai.objective=WarlordObjective.none; paused=false; return "the bot decides everything";
			case "raids":
				if(words.length!=2||!words[1].among("on","off")) return "raids: on or off expected";
				goals.raids=words[1]=="on";
				return format("raids of the bot are %s",words[1]);
			case "bold":
				float value;
				try value=words.length==2?words[1].to!float:float.nan;
				catch(Exception){}
				if(!(value>=0.3f&&value<=3.0f)) return "bold: a number from 0.3 (careful) to 3 (reckless) expected, 1 is normal";
				goals.boldness=value;
				return format("the bot takes its army to be %.1f times as strong",value);
			case "make": return make(line.strip["make".length..$].split(",").map!(x=>x.strip).filter!(x=>x.length).array);
			case "help":
				auto friend=line.strip["help".length..$].strip;
				Vector3f place; bool any=false;
				now.eachWizard!((ref w,Vector3f* place,bool* any,string friend,ObjectState!B s,int side){
					auto o=s.movingObjectById!((ref o)=>tuple(o.side,o.position),()=>tuple(-1,Vector3f.init))(w.id);
					if(o[0]==-1||o[0]==side||s.getStance(side,o[0])!=Stance.ally||friend.length&&icmp(w.name,friend)!=0) return;
					*place=o[1]; *any=true;
				})(&place,&any,friend,now,side);
				if(!any) return "there is no such ally";
				float distance=300.0f; int building=0; Vector3f at;
				foreach(ref s;v.sites.data) if((s.ally||s.own)&&distance2D(s.pos,place)<distance){ distance=distance2D(s.pos,place); building=s.id; at=s.pos; }
				if(building){ goals.objective=WarlordObjective.defend; goals.id=building; goals.position=at; }
				else{ goals.objective=WarlordObjective.hold; goals.id=0; goals.position=place; }
				paused=false;
				return format("goal: help, %s",where(goals.position));
			case "leave": leaving=true; return "leaving";
			case "stop": paused=true; return "the bot gives no more orders until the next goal or auto";
			case "say": return say(line);
			case "attack","destroy","defend","build","hold","collect","convert","hunt","raid","guard": break;
			default: return format("unknown goal: %s",words[0]);
		}
		if(words.length!=2) return format("%s: name of a place or x,y expected",command);
		Vector3f pos;
		if(!parsePlace(words[1],pos)) return format("unknown place: %s",words[1]);
		WarlordObjective goal; int id=0;
		bool found(bool delegate(ref WarlordSite) condition){
			foreach(ref s;v.sites.data) if(distance2D(s.pos,pos)<25.0f&&condition(s)){ id=s.id; pos=s.pos; return true; }
			return false;
		}
		final switch(command){
			case "attack": goal=WarlordObjective.siege; if(!found((ref s)=>s.altar&&s.enemy)) return "there is no enemy altar there"; break;
			case "destroy": goal=WarlordObjective.site; if(!found((ref s)=>(s.manalith||s.shrine)&&s.enemy)) return "there is no enemy manalith or shrine there"; break;
			case "raid":
				if(!found((ref s)=>(s.manalith||s.shrine)&&s.enemy)) return "there is no enemy manalith or shrine there";
				goals.raid=id; paused=false;
				return format("raiders will be sent to %s",words[1]);
			case "defend": goal=WarlordObjective.defend; if(!found((ref s)=>s.own||s.ally)) return "no building of yours or of an ally is there"; break;
			case "guard":
				if(!found((ref s)=>s.own&&s.manalith)) return "none of your manaliths is there";
				goals.guard=id; goal=WarlordObjective.hold;
				foreach(ref s;v.sites.data) if(s.id==id) guardians=s.guardians;
				break;
			case "build": goal=WarlordObjective.fount; if(!found((ref s)=>s.freeFount)) return "there is no free manafount there"; break;
			case "hold": goal=WarlordObjective.hold; break;
			case "collect": goal=WarlordObjective.souls; break;
			case "convert": goal=WarlordObjective.convert; break;
			case "hunt": goal=WarlordObjective.camp; break;
		}
		if(command!="guard") goals.guard=0;
		goals.objective=goal; goals.id=id; goals.position=pos; paused=false;
		return format("goal: %s %s",goal,where(pos));
	}
	void follow(string line,ref WarlordView!B v){
		auto answer=give(line,v);
		log(format("order '%s'%s",line,answer.length?" -> "~answer:""));
	}
	string[] early, lobbyLines; // orders and chat messages from the time in the lobby
	string[] takeOrders(){
		auto name=buildPath(folder,"orders.txt");
		if(!exists(name)) return null;
		string content;
		try{ auto taken=name~".taken"; rename(name,taken); content=readText(taken); remove(taken); } // (somebody may still be writing to it)
		catch(Exception) return null;
		return content.lineSplitter.map!(l=>l.strip).filter!(l=>l.length&&l[0]!='#').map!(l=>l.idup).array;
	}
	// for observers, and for players who are out of the game: only chat and leaving
	void readChatOrders(){
		foreach(line;takeOrders){
			auto command=line.split[0].toLower;
			if(command=="leave") leaving=true;
			auto answer=command=="leave"?"leaving":command=="say"?say(line):"not possible, only say TEXT and leave";
			log(format("order '%s'%s",line,answer.length?" -> "~answer:""));
		}
	}
	bool leaving=false;
	int waitingSince=-1;
	bool unfinished(string line,ref WarlordView!B v){ // the building at this place is still rising (or falling)
		auto words=line.split;
		Vector3f pos;
		if(words.length!=2||!words[0].toLower.among("guard","build","defend","destroy","raid")||!parsePlace(words[1],pos)) return false;
		bool place=false;
		foreach(ref p;places) if(distance2D(p.pos,pos)<25.0f) place=true;
		if(!place) return false;
		foreach(ref s;v.sites.data) if(distance2D(s.pos,pos)<25.0f) return false;
		return true;
	}
	void readOrders(ref WarlordView!B v){
		bool waits=later.length&&unfinished(later[0],v)&&(waitingSince==-1||now.frame-waitingSince<20*updateFPS);
		if(!waits) waitingSince=-1;
		else if(waitingSince==-1) waitingSince=now.frame;
		if(!waits&&later.length&&goals.objective==WarlordObjective.none&&!goals.raid&&!paused){ auto next=later[0]; later=later[1..$]; follow(next,v); }
		auto orders=early~takeOrders; early=null;
		foreach(line;orders){
			auto parts=line.toLower.startsWith("say ")||line.toLower.startsWith("help ")?[line.idup]:line.idup.split(" then ");
			if(!parts[0].split[0].toLower.among("say","make","bold","raids","leave")) { // (a new goal replaces the old ones)
				later=parts[1..$];
				if(unfinished(parts[0],v)){ later=parts; goals.objective=WarlordObjective.none; paused=false; log(format("order '%s' -> as soon as the building there is ready",parts[0])); continue; }
			}
			follow(parts[0],v);
		}
	}

	// ---- game ----
	void think(){
		auto s=now;
		if(s.frame==lastFrame) return;
		lastFrame=s.frame;
		if(side==-1) return;
		auto playing=s.sid.sides[side].state==SideState.playing;
		if(s.frame/6!=lastThought){
			lastThought=s.frame/6;
			WarlordView!B v;
			v.collect(ai,s,side);
			if(v.present){
				if(!places.length) findPlaces(v);
				readOrders(v);
				if(goals.guard){ // done?
					bool open=false;
					foreach(ref t;v.sites.data) if(t.id==goals.guard&&t.own&&t.guardians<=guardians) open=true;
					if(!open){ goals.guard=0; if(goals.objective==WarlordObjective.hold) goals.objective=WarlordObjective.none; log("the guardian is there, or the manalith is lost"); }
				}
				if(lastReport==-1||s.frame-lastReport>=updateFPS){ lastReport=s.frame; noticeEvents(v); readChat(); report(v); }
			}else{
				readChatOrders();
				if(s.frame-lastReport>=updateFPS){ lastReport=s.frame; readChat(); }
			}
			if(playing&&!paused){
				Array!(Command!B) commands;
				planWarlord(ai,goals,s,side,commands);
				foreach(ref c;commands.data) lobby.controller.addCommand(c);
			}
		}
	}
	// for an observer: what everybody has. Nobody is helped by it, the observer only collects data
	void observe(){
		auto s=now;
		if(lastReport!=-1&&s.frame-lastReport<updateFPS) return;
		lastReport=s.frame;
		readChatOrders();
		readChat();
		if(!places.length) s.eachBuilding!((ref Building!B b,ObjectState!B s,Player player,int* altars,int* founts){
			if(b.isAltar) player.places~=Place(text("A",++*altars),b.position(s));
			else if(b.isManafount) player.places~=Place(text("M",++*founts),b.position(s));
		})(s,this,&altars,&founts);
		auto w=appender!string;
		w.formattedWrite("time %s, observing\n",timeText(s.frame));
		int[int] manaliths, guardians_; string[int] owned;
		s.eachBuilding!((ref Building!B b,ObjectState!B s,Player player,int[int]* m,int[int]* g,string[int]* o){
			if(!b.isManalith) return;
			(*m)[b.side]++; (*g)[b.side]+=cast(int)b.guardianIds.length;
			(*o)[b.side]=(*o).get(b.side,"")~" "~player.placeName(b.position(s))~(b.guardianIds.length?format(" (%d guards)",b.guardianIds.length):"");
		})(s,this,&manaliths,&guardians_,&owned);
		foreach(k;0..cast(int)s.sid.sides.length){
			auto wizard=s.getWizardForSide(k);
			if(!wizard) continue;
			string[] units;
			int[string] number;
			int souls=0;
			s.eachMoving!((ref MovingObject!B o,int k,int[string]* number,int* souls){
				if(o.side!=k||o.isWizard||o.isSacDoctor||!o.creatureState.mode.isAlive) return;
				(*number)[o.sacObject.name]++;
				if(!o.sacObject.isManahoar) *souls+=o.sacObject.numSouls;
			})(k,&number,&souls);
			foreach(name;number.keys.sort) units~=number[name]>1?format("%d %s",number[name],name):name;
			auto o=s.movingObjectById!((ref o)=>tuple(o.creatureStats.health,o.creatureStats.maxHealth,o.creatureStats.mana,o.creatureStats.maxMana,o.position,o.isGhost,o.creatureStats.effects.shielded),()=>tuple(0.0f,0.0f,0.0f,0.0f,Vector3f(0.0f,0.0f,0.0f),false,false))(wizard.id);
			w.formattedWrite("\n%s, level %d: health %.0f/%.0f  mana %.0f/%.0f  free souls %d  %s%s%s\n  army %d souls: %s\n  manaliths:%s\n",playerName(k),wizard.level,o[0],o[1],o[2],o[3],wizard.souls,where(o[4]),o[5]?"  GHOST":"",o[6]?"  shielded":"",souls,units.join(", "),owned.get(k," none"));
		}
		writeFile("situation.txt",w.data);
		foreach(ref p;places){
			int owner=-1;
			s.eachBuilding!((ref Building!B b,ObjectState!B s,Vector3f pos,int* owner){ if(b.isManalith&&distance2D(b.position(s),pos)<25.0f) *owner=b.side; })(s,p.pos,&owner);
			auto before=owners.get(p.name,-1);
			if(before==owner) continue;
			log(owner==-1?format("manalith %s of %s destroyed",p.name,playerName(before)):format("%s now has a manalith at %s",playerName(owner),p.name),true);
			owners[p.name]=owner;
		}
		foreach(k,list;statistics.moments){
			if(!list.length) continue;
			if(!list[$-1].alive&&!ghosts.get(k,false)) log(format("the wizard of %s has died, %s",playerName(k),where(list[$-1].pos)),true);
			ghosts[k]=!list[$-1].alive;
			auto army=list[$-1].army, most=armies.get(k,0);
			if(army<=most-3){ log(format("%s has lost %d souls of the army, %d are left",playerName(k),most-army,army),true); armies[k]=army; }
			else if(army>most) armies[k]=army;
		}
	}
	int[string] owners; bool[int] ghosts; int[int] armies; // (for the log of an observer)
	int altars=0, founts=0;
	bool gameOver(){ // no enemies are left (not only for this player)
		auto s=now;
		if(lobby.network&&lobby.network.hostDropped&&!lobby.network.isHost) return true;
		if(s.frame<10*updateFPS) return false;
		foreach(i;0..cast(int)s.sid.sides.length) foreach(k;0..i)
			if(s.sid.sides[i].state==SideState.playing&&s.sid.sides[k].state==SideState.playing&&s.getWizardForSide(i)&&s.getWizardForSide(k)&&s.getStance(i,k)==Stance.enemy) return false;
		return true;
	}
	string match; // folder of this game, once it is over
	void save(){
		auto time=Clock.currTime();
		match=buildPath(folder,"games",format("%04d-%02d-%02d-%02d-%02d",time.year,cast(int)time.month,time.day,time.hour,time.minute));
		mkdirRecurse(match);
		auto summary=statistics.summary(lobby.controller.state,&playerName);
		fileWrite(buildPath(match,"summary.txt"),summary);
		writeFile("summary.txt",summary);
		fileWrite(buildPath(match,"decisions.txt"),statistics.decisions(lobby.controller.state,&playerName,&where));
		saveRecording();
		log("the match is in "~match,true);
		saveLog();
	}
	void saveRecording(){
		if(auto recording=lobby.controller.recording){
			recording.finalize(lobby.controller.state.commands);
			recording.save(recordTo.length?recordTo:buildPath(match,"game.rcp"),options.compressRecording);
			recording.finalized=false; // (it goes on until this player leaves)
		}
	}
	void saveLog(){
		auto logName=buildPath(folder,"log.txt");
		if(exists(logName)) fileWrite(buildPath(match,"log.txt"),readText(logName));
	}
	int team=-1; // in the lobby, -1: the smallest one once all others have chosen
	bool wrongTeam(T)(ref T data,int own){
		if(data.slots[own].observer) return false;
		if(team!=-1) return data.slots[own].team!=team;
		int[3] sizes=0;
		foreach(i,ref slot;data.slots.data){
			if(i==own||slot.observer||!slot.type.among(LobbySlotType.human,LobbySlotType.computer)) continue;
			if(slot.team<0||slot.team>=sizes.length) return false;
			sizes[slot.team]++;
		}
		int smallest=int.max, teams=0;
		foreach(size;sizes) if(size){ smallest=min(smallest,size); teams++; }
		if(teams<2) return false;
		auto current=data.slots[own].team;
		return current<0||current>=sizes.length||!sizes[current]||sizes[current]>smallest;
	}
	int stay=120; // seconds in the game after its end, to talk about it
	void run(){
		B.onLobbyChat=(string s)=>log("lobby chat: "~s,true);
		bool closed=false;
		B.onLobbyClosed=(LobbyClosed reason){ log(reason==LobbyClosed.booted?"removed from the lobby by the host":reason==LobbyClosed.dropped?"the connection was lost":"the host has left"); closed=true; };
		B.onLobby=(LobbyView view){
			if(!view.data||view.me<0) return;
			auto slot=view.data.slotOf(view.me);
			if(slot==-1||B.lobbyActions.length) return;
			foreach(line;takeOrders){ // (chat at once, everything else when the game starts)
				if(line.toLower.startsWith("say ")) lobbyLines~=line["say ".length..$].strip;
				else early~=line;
			}
			if(lobbyLines.length){
				auto message=LobbyAction(LobbyActionType.chat);
				foreach(char c;lobbyLines[0]) message.text~=c;
				lobbyLines=lobbyLines[1..$];
				if(view.allowed(message)) B.lobbyActions~=message;
				return;
			}
			auto next=LobbyAction(LobbyActionType.nextTeam,slot);
			if(wrongTeam(*view.data,slot)&&view.allowed(next)){ B.lobbyActions~=next; return; }
			if(!view.data.slots[slot].notReady) return; // (players are ready by themselves once they have the map)
			B.lobbyActions~=LobbyAction(LobbyActionType.toggleReady,slot);
		};
		lobby=new Lobby!B();
		lobby.initialize(options.observer?-1:options.slot,options);
		writeln(options.host?"waiting for players":"joining "~options.joinIP);
		while(!closed){
			if(lobby.state==LobbyState.initialized&&!lobby.tryConnect(options)){ Thread.sleep(20.msecs); continue; }
			if(lobby.state==LobbyState.incompatibleVersion){ writefln("the host uses version %s, this program was built as version %s. If both are the same, add --commit=%s",lobby.network?lobby.network.hostSettings.commit:"?",options.commit,lobby.network?lobby.network.hostSettings.commit:"HASH"); return; }
			if(lobby.state!=LobbyState.readyToStart&&!lobby.update(options)){ Thread.sleep(5.msecs); continue; }
			break;
		}
		if(closed) return;
		lobby.start(options);
		log("the game has started",true);
		int after=0; bool out_=false;
		while(!leaving){
			lobby.controller.run();
			if(lobby.network&&lobby.network.restartPending){ log("the others play the game again, without you",true); break; } // (TODO: join in)
			if(lobby.controller.waitingOnNetwork||lobby.network&&!lobby.network.playing){ Thread.sleep(5.msecs); if(lobby.network&&lobby.network.hostDropped&&!lobby.network.isHost) break; continue; }
			if(now.frame%updateFPS==0) foreach(k;0..cast(int)now.sid.sides.length) playerName(k);
			if(options.observer) observe();
			else think();
			if(!after) statistics.update(now);
			if(!out_&&side!=-1&&now.sid.sides[side].state!=SideState.playing){ out_=true; log(format("the game is over for you: %s",now.sid.sides[side].state),true); }
			if(gameOver&&!after){
				after=max(1,now.frame);
				log("the game is over",true);
				save();
				if(stay) log(format("still in the game for %d seconds, to talk (say TEXT, leave)",stay));
			}
			if(after&&(now.frame-after>stay*updateFPS||lobby.network&&lobby.network.hostDropped&&!lobby.network.isHost)) break;
			Thread.sleep(2.msecs);
		}
		if(!match.length) save(); // (the connection was lost, or the player has left)
		else{ saveRecording(); saveLog(); } // (with the chat after the game)
	}
}

// ---- asking for the situation from another process ----

int ask(string folder,string[] orders,int seconds){
	if(!exists(folder)){ stderr.writeln("no game has been joined with this folder yet: ",folder); return 1; }
	auto logName=buildPath(folder,"log.txt"), seenName=buildPath(folder,"seen.txt");
	size_t seen=exists(seenName)?readText(seenName).strip.to!size_t:0;
	string lines(){ auto all=exists(logName)?readText(logName):""; if(seen>all.length) seen=0; return all[seen..$]; }
	if(orders.length){
		auto temporary=buildPath(folder,"orders.new");
		fileWrite(temporary,orders.join("\n")~"\n");
		rename(temporary,buildPath(folder,"orders.txt"));
	}
	auto start=MonoTime.currTime;
	if(orders.length) Thread.sleep(700.msecs);
	while(MonoTime.currTime-start<seconds.seconds&&!lines.lineSplitter.any!(l=>l.startsWith("!"))) Thread.sleep(200.msecs);
	auto fresh=lines;
	writeln("since the last time:\n",fresh.length?fresh:"  nothing new\n");
	seen+=fresh.length;
	fileWrite(seenName,text(seen));
	auto situation=buildPath(folder,"situation.txt");
	if(exists(situation)) write(readText(situation));
	return 0;
}

// the files of the game, whatever the case of their names is (the original game has e.g. "Char.wad", the engine looks for "char")
void indexData(){
	import std.file: dirEntries, SpanMode, isDir;
	auto index(string folder,string prefix){
		int number=0;
		foreach(entry;dirEntries(folder,SpanMode.shallow)){
			auto name=baseName(entry.name).stripExtension;
			if(entry.isDir||icmp(extension(entry.name),".wad")!=0) continue;
			wadManager.indexWAD(entry.name,buildPath(prefix,icmp(name,"daniel")==0?"Daniel":name.toLower));
			number++;
		}
		return number;
	}
	int number=index("data","extracted");
	foreach(entry;dirEntries("data",SpanMode.shallow)) if(entry.isDir&&icmp(baseName(entry.name),"local")==0) number+=index(entry.name,buildPath("extracted","local"));
	writeln(number," files of the game");
}

int main(string[] args){
	version(Windows){ import core.sys.windows.windows; SetConsoleOutputCP(CP_UTF8); }
	Options options={ settings: { commit: commit } };
	options.name="Claude";
	options.slot=int.min;
	string folder="claude";
	string[] orders; int seconds=-1, stay=120, team=-1;
	God god=God.none;
	foreach(opt;args[1..$]){
		string value(string prefix){ return opt[prefix.length..$]; }
		if(opt=="--join") options.joinIP="255.255.255.255";
		else if(opt.startsWith("--join=")) options.joinIP=value("--join=");
		else if(opt.startsWith("--name=")) options.name=value("--name=");
		else if(opt.startsWith("--god=")) god=value("--god=").toLower.to!God;
		else if(opt.startsWith("--folder=")) folder=value("--folder=");
		else if(opt.startsWith("--commit=")) options.commit=value("--commit=");
		else if(opt.startsWith("--record=")) options.recordingFilename=value("--record=");
		else if(opt.startsWith("--stay=")) stay=value("--stay=").to!int;
		else if(opt.startsWith("--team=")) team=value("--team=").to!int-1;
		else if(opt.startsWith("--wait=")) seconds=value("--wait=").to!int;
		else if(opt.startsWith("--zerotier=")) options.zerotierNetwork=value("--zerotier=").to!ulong(16);
		else if(opt=="--observe") options.observer=true;
		else if(opt=="--host") options.host=options.autoStart=options.lobby=true;
		else if(opt.startsWith("--slots=")) options.numSlots=value("--slots=").to!int;
		else if(opt.endsWith(".scp")||opt.endsWith(".HMAP")) options.map=opt;
		else if(!opt.startsWith("--")) orders~=opt;
		else{ stderr.writeln("unknown option: ",opt); return 1; }
	}
	if(!options.host&&options.joinIP=="") return ask(folder,orders,seconds==-1?20:seconds);
	mkdirRecurse(folder);
	foreach(name;["log.txt","seen.txt","orders.txt","situation.txt"]) if(exists(buildPath(folder,name))) remove(buildPath(folder,name));
	if(options.slot==int.min) options.slot=0;
	if(god==God.none) options.randomGod=true;
	import std.random: uniform;
	options.god=god==God.none?cast(God)uniform!"[]"(1,5):god;
	options.spellbook=defaultSpells[options.god];
	options.wizard=cast(char[4])wizards[0];
	options.enableParticles=false;
	wadManager=new WadManager;
	indexData();
	initNTTData(true,options.voiceFolder,options.codePage);
	import hotkeys_: initHotkeys;
	initHotkeys();
	auto recordTo=options.recordingFilename;
	if(!recordTo.length) options.recordingFilename=buildPath(folder,"game.rcp"); // (recorded only with a name)
	auto player=new Player;
	player.options=options;
	player.folder=folder;
	player.stay=stay;
	player.team=team;
	player.recordTo=recordTo;
	scope(exit) if(player.lobby&&player.lobby.network) player.lobby.network.shutdown();
	player.run();
	return 0;
}
