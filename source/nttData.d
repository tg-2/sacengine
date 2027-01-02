// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

module nttData;
import std.path, std.stdio, std.algorithm, std.range, std.string, std.exception;
import bldg, spells, sset;
import util;
import dlib.math.vector;

immutable string[] bldgFolders=["extracted/joby/joby.WAD!/ethr.FLDR",
                                "extracted/joby/joby.WAD!/prsc.FLDR",
                                "extracted/pyromod/PMOD.WAD!/bild.FLDR",
                                "extracted/jamesmod/JMOD.WAD!/bild.FLDR",
                                "extracted/stratmod/SMOD.WAD!/bild.FLDR",
                                "extracted/joby/joby.WAD!/ch_a.FLDR"].fixPaths;

immutable string[] bldgModlFolders=["extracted/joby/joby.WAD!/ethr.FLDR",
                                    "extracted/joby/joby.WAD!/prsc.FLDR",
                                    "extracted/pyromod/PMOD.WAD!/modl.FLDR",
                                    "extracted/jamesmod/JMOD.WAD!/modl.FLDR",
                                    "extracted/stratmod/SMOD.WAD!/modl.FLDR",
                                    "extracted/joby/joby.WAD!/ch_a.FLDR"].fixPaths;

immutable char[4][] manafountTags=["nfcp","tnfj","nfac","nofp","fmts"];
immutable char[4][] manalithTags=["amac","namj","anam","amyp","mats"];
immutable char[4][] shrineTags=["hscp","rhsj","psac","hsyp","rhss"];
immutable char[4][] altarTags=["1tla","laaj","a_ac","layp","lats",
                               "_aup","auaj","_auc","auyp","auts"];
immutable char[4][] altarRingTags=["r_ae","otla","gnrj","raac","gryp","gras",
                                          "raup","2uaj","rauc","2uyp","2uts"];
immutable char[4][] altarBaseTags=["b_ae","abla","tipj","baac","tpyp","tprc",
                                          "caup",       "bauc",             ];
enum char[4] pyrodraulicDynamoTag="onyd";
enum char[4] pyrosMagnifryerTag="gamp";

auto makeFileIndex(bool multi=false,bool lowerCase=false)(bool readFromWads,const string[] folders,char[4] extension,bool noDup=true){
	static if(multi) string[][char[4]] result;
	else string[char[4]] result;
	void handle(string file){
		char[4] tag=unnormalizeFilename(file)[$-9..$-5];
		reverse(tag[]);
		static if(lowerCase){
			import std.ascii: toLower;
			foreach(ref x;tag) x=toLower(x);
		}
		static if(!multi){
			if(noDup) enforce(tag !in result);
			result[tag]=file;
		}else result[tag]~=file;
	}
	foreach(folder;folders){
		if(readFromWads){
			enforce(!!wadManager);
			foreach(file;wadManager.byExt.get(extension,[])){
				if(file.startsWith(folder))
					handle(file);
			}
		}else{
			import std.file;
			foreach(file;dirEntries(folder,"*."~cast(immutable)extension[],SpanMode.depth))
				handle(file);
		}
	}
	return result;
}
immutable(typeof(load("")))[char[4]] makeByTag(alias load)(bool readFromWads,const string[] folders,char[4] extension,bool noDup=true){
	typeof(load(""))[char[4]] result;
	void handle(string file){
		char[4] tag=unnormalizeFilename(file)[$-9..$-5];
		reverse(tag[]);
		if(noDup) enforce(tag !in result,tag);
		result[tag]=load(file);
	}
	foreach(folder;folders){
		if(readFromWads){
			enforce(!!wadManager);
			foreach(file;wadManager.byExt.get(extension,[])){
				if(file.startsWith(folder))
					handle(file);
			}
		}else{
			import std.file;
			foreach(file;dirEntries(folder,"*."~cast(immutable)extension[],SpanMode.depth))
				handle(file);
		}
	}
	return cast(typeof(return))result;

}

immutable(Bldg)[char[4]] makeBldgByTag(bool readFromWads){
	return makeByTag!loadBldg(readFromWads,bldgFolders,"BLDG");
}
immutable(char[4])[immutable(Bldg)*] makeBldgTags(){
	char[4][immutable(Bldg)*] result;
	foreach(k,ref v;bldgs){
		assert(&v !in result);
		result[&v]=k;
	}
	return cast(typeof(return))result;
}

string[char[4]] makeBldgModlByTag(bool readFromWads){
	return makeFileIndex(readFromWads,bldgModlFolders,"MRMM");
}

immutable(Bldg)[char[4]] bldgs;
immutable(char[4])[immutable(Bldg)*] bldgTags;
string[char[4]] bldgModls;

immutable landFolders=["extracted/ethr/ethr.WAD!/ethr.LAND",
                       "extracted/prsc/prsc.WAD!/prsc.LAND",
                       "extracted/pyro_a/PY_A.WAD!/PY_A.LAND",
                       "extracted/james_a/JA_A.WAD!/JA_A.LAND",
                       "extracted/strato_a/ST_A.WAD!/ST_A.LAND",
                       "extracted/char/char.WAD!/char.LAND"].fixPaths;

immutable godThemes=["data/music/God Realm.mp3",
                     "data/music/persephone_normal.mp3",
                     "data/music/pyro_normal.mp3",
                     "data/music/james_normal.mp3",
                     "data/music/stratos_normal.mp3",
                     "data/music/charnel_normal.mp3"].fixPaths;

string[char[4]] makeWidgModlByTag(bool readFromWads){
	return makeFileIndex(readFromWads,landFolders,"WIDG");
}
string[char[4]] widgModls;

immutable string[] spellsFolders=["extracted/spells"].fixPaths;

immutable char[4][] peasantTags=["zepa","zepd","zepe","zepf","saep"];

immutable(T)[char[4]] makeSpellByTag(T)(bool readFromWads){
	enum char[4] ext=toUpper(T.stringof);
	auto result=cast(T[char[4]])makeByTag!(mixin(`load`~T.stringof))(readFromWads,spellsFolders,ext);
	static if(is(T==Cre8)){
		foreach(k,ref spell;result) if(spell.creatureSSET=="tsif") swap(spell.creatureSSET,spell.meleeSSET);
		// dragon hatchlings have flying animations, but cannot fly
		// peasants have pulling animations stored in flying animations
		static immutable nonFlyingTags=["rdbO","tshg"];
		foreach(char[4] tag;nonFlyingTags){
			void fixAnimations(ref Cre8 c){
				c.animations.takeoff=0;
				c.animations.fly=0;
				c.animations.land=0;
			}
			fixAnimations(result[tag]);
		}
		void fixLocust(ref Cre8 c){
			c.animations.stance1=c.animations.hover;
			c.creatureType="mron";
			c.animations.death[0]=c.animations.death[1];
			c.animations.death[1]=c.animations.death[2];
			c.animations.death[2]=0;
			assert(c.animations.run==c.animations.fly);
			c.animations.run=0;
		}
		fixLocust(result["pazb"]);
		void fixGammel(ref Cre8 c){
			c.animations.falling=result["kace"].animations.falling;
		}
		fixGammel(result["magH"]);
		void fixFamiliar(ref Cre8 c){
			c.creatureType="ylfo";
			c.animations.flyDamage=c.animations.doubletake;
			c.animations.stance1=c.animations.hover;
			c.animations.takeoff=0;
			c.animations.land=0;
			c.animations.run=0;
			c.animations.death[]="\0\0\0\0";
		}
		fixFamiliar(result["imaf"]);
		fixFamiliar(result["tnem"]);
		void fixRhinok(ref Cre8 c){
			//c.animations.thrash="????";
			//c.animations.rise="????";
			c.animations.corpseRise="pcdE";
		}
		fixRhinok(result["gard"]);
	}
	return cast(typeof(return))result;
}

immutable(char[4])[char[4]] makeTagBySaxsModelTag(bool readFromWads){
	char[4][char[4]] result;
	static char[4] load(T)(string file){
		return mixin(`load`~T.stringof)(file).saxsModel;
	}
	foreach(T;Seq!(Cre8,Wizd)){
		enum ext=toUpper(T.stringof);
		foreach(k,v;makeByTag!(load!T)(readFromWads,spellsFolders,ext))
			result[v]=k;
	}
	return cast(typeof(return))result;
}

immutable(Cre8)[char[4]] cre8s;
immutable(Wizd)[char[4]] wizds;
immutable(Spel)[char[4]] spels;
immutable(Strc)[char[4]] strcs;

immutable(char[4])[char[4]] tagsFromModel;

immutable string[] saxsModlFolders=["extracted/saxs/mrtd.WAD!",
                                    "extracted/saxs_add/AADD.WAD!",
                                    "extracted/saxs_odd/sxod.WAD!",
                                    "extracted/saxs_r1/sxr1.WAD!",
                                    "extracted/saxs_r2/sxr2.WAD!",
                                    "extracted/saxs_r3/sxr3.WAD!",
                                    "extracted/saxs_r4/sxr4.WAD!",
                                    "extracted/saxs_r5/sxr5.WAD!",
                                    "extracted/saxs_r6/sxr6.WAD!",
                                    "extracted/saxs_r7/sxr7.WAD!",
                                    "extracted/saxs_r8/sxr8.WAD!",
                                    "extracted/saxs_r9/sxr9.WAD!",
                                    "extracted/saxs_r10/sr10.WAD!",
                                    "extracted/saxs_r11/sr11.WAD!",
                                    "extracted/saxshero/hero.WAD!",
                                    "extracted/saxs_wiz/sxwz.WAD!"].fixPaths;

string[char[4]] makeSaxsModlByTag(bool readFromWads){
	return makeFileIndex(readFromWads,saxsModlFolders,"SXMD");
}
string[][char[4]] makeSaxsAnimByTag(bool readFromWads){
	return makeFileIndex!(true,true)(readFromWads,saxsModlFolders,"SXSK");
}
string[char[4]] saxsModls;
string[][char[4]] saxsAnims;

string getSaxsAnim(string saxsModlFile, char[4] tag){
	string r=null;
	size_t best=0;
	import std.ascii: toLower;
	foreach(ref x;tag) x=toLower(x);
	foreach(anim;saxsAnims.get(tag,[])){
		size_t cur=zip(anim,saxsModlFile).until!"a[0]!=a[1]".walkLength;
		if(cur>=best){
			best=cur;
			r=anim;
		}
	}
	return r;
}

immutable string[] iconFolders=["extracted/main/MAIN.WAD!/icon.FLDR"].fixPaths;
string[char[4]] icons;
string[char[4]] makeIconByTag(bool readFromWads){
	// some icons seem to be replicated, e.g. rded.ICON
	return makeFileIndex(readFromWads,iconFolders,"ICON",false);
}

immutable string[] ssetFolders=["extracted/sounds/SFX_.WAD!"].fixPaths;
immutable(Sset)[char[4]] ssets;
immutable(Sset)[char[4]] makeSsetByTag(bool readFromWads){
	return makeByTag!loadSSET(readFromWads,ssetFolders,"SSET");
}
immutable string[] sampFolders=["extracted/sounds/SFX_.WAD!"].fixPaths; // (and the voices, see makeSampByTag)
immutable char[4][] commandAppliedSoundTags=["1lcI","2lcI"];
immutable char[4][] menuActionSoundTags=["1lcM","2lcM","3lcM","4lcM"];

// Languages: the texts, voices and some pictures are in lang_*.wad, langp3_*.wad, sfx_*.wad and gfx_*.wad. These can be
// - next to each other in data/local, e.g. lang_english.wad and lang_german.wad: the languages "english" and "german",
// - in a folder in data/local, e.g. data/local/Deutsch/lang_german.wad: the language "Deutsch",
// - in a folder in data, e.g. data/Lokal/sfx_english.wad (Polish): the language "Lokal".
// A language does not need to have all of them. To add one, it is enough to put its files there. The names are compared ignoring
// their case. "local" is the default language: English if it is in data/local, otherwise the first one that is installed.
private struct LanguageWad{
	string folder; // "local", "local/Deutsch" or "Lokal" (with /, as spelled there)
	string prefix,suffix; // e.g. "lang_", "german"
	string root; // the root folder of the WAD. Its name depends on the language (e.g. SFXg.WAD!, and the one in lang_german.wad has no name)
}
private LanguageWad[] languageWads(bool readFromWads){
	import std.uni: icmp;
	LanguageWad[] result;
	bool[string] known;
	void handle(string root){ // e.g. "extracted/local/Deutsch/lang_german/LANG.WAD!"
		if(root in known) return;
		known[root]=true;
		auto parts=pathSplitter(root).array;
		if(parts[0]!="extracted"||parts.length<4||parts.length>5||parts.length==5&&icmp(parts[1],"local")!=0) return;
		static immutable prefixes=["lang_","langp3_","sfx_","gfx_"];
		foreach(prefix;prefixes){
			auto name=parts[$-2];
			if(name.length<=prefix.length||icmp(name[0..prefix.length],prefix)!=0) continue;
			result~=LanguageWad(parts[1..$-2].join("/"),prefix,name[prefix.length..$],root);
		}
	}
	enum rootExtension=".WAD!";
	if(readFromWads){
		enforce(!!wadManager);
		static immutable char[4][3] extensions=["TEXT","SAMP","ICON"];
		foreach(extension;extensions)
			foreach(file;wadManager.byExt.get(extension,[])){
				auto end=file.indexOf(rootExtension);
				if(end!=-1) handle(file[0..end+rootExtension.length]);
			}
	}else{
		import std.file: dirEntries, SpanMode, exists;
		void search(string folder,int depth){
			foreach(entry;dirEntries(folder,SpanMode.shallow)){
				if(!entry.isDir) continue;
				if(entry.name.endsWith(rootExtension)) handle(entry.name);
				else if(depth) search(entry.name,depth-1);
			}
		}
		if(exists("extracted")) search("extracted",3);
	}
	static string key(ref LanguageWad wad){ // (English first)
		import std.uni: toLower;
		return wad.folder.toLower~"/"~(icmp(wad.suffix,"english")==0?"":wad.suffix.toLower);
	}
	result.sort!((a,b)=>key(a)<key(b),SwapStrategy.stable);
	return result;
}
private string findLanguageWad(LanguageWad[] wads,string folder,string prefix,string suffix=null){ // (suffix null: any)
	import std.uni: icmp;
	foreach(ref wad;wads)
		if(icmp(wad.folder,folder)==0&&wad.prefix==prefix&&(!suffix.length||icmp(wad.suffix,suffix)==0)) return wad.root;
	return null;
}
// the name of the default language, null: there are no texts
private string defaultLanguage(LanguageWad[] wads){
	import std.uni: icmp;
	foreach(ref wad;wads) if(icmp(wad.folder,"local")==0&&wad.prefix=="lang_") return wad.suffix;
	foreach(ref wad;wads) if(wad.prefix=="lang_") return wad.folder.pathSplitterLast;
	return null;
}
// the name of the language that localizedFolder finds for "local", null: there is none
private string defaultLanguageOf(LanguageWad[] wads,string prefix){
	import std.uni: icmp;
	auto root=localizedFolder(wads,"local",prefix);
	foreach(ref wad;wads) if(root&&wad.root==root) return icmp(wad.folder,"local")==0?wad.suffix:wad.folder.pathSplitterLast;
	return null;
}
private string pathSplitterLast(string folder){ return folder[folder.lastIndexOf('/')+1..$]; }
private string localizedFolder(LanguageWad[] wads,string language,string prefix){
	import std.uni: icmp;
	while(language.length&&isDirSeparator(language[$-1])) language=language[0..$-1]; // (e.g. completed by the shell)
	if(!language.length) return null;
	if(icmp(language,"local")==0){
		if(auto name=defaultLanguage(wads)) if(icmp(name,"local")!=0) if(auto result=localizedFolder(wads,name,prefix)) return result;
		return findLanguageWad(wads,"local",prefix);
	}
	if(auto result=findLanguageWad(wads,"local/"~language,prefix)) return result;
	if(auto result=findLanguageWad(wads,"local",prefix,language)) return result;
	return findLanguageWad(wads,language,prefix);
}
// the root folder of the WAD of a language, e.g. "extracted/local/Deutsch/lang_german/LANG.WAD!" for "Deutsch", "lang_", null: there is none
string localizedFolder(bool readFromWads,string language,string prefix){ return localizedFolder(languageWads(readFromWads),language,prefix); }

// the languages that are installed, sorted, without the default one
struct AvailableLanguages{
	string[] textFolders,voiceFolders;
}
AvailableLanguages availableLanguages;
string shownTextFolder,shownVoiceFolder; // the names of the ones that are used (not "local"), also for maps (see maplanguage.d)
AvailableLanguages findLanguages(bool readFromWads){
	import std.uni: icmp;
	auto wads=languageWads(readFromWads);
	string[] list(string prefix){
		string[] result;
		auto default_=localizedFolder(wads,"local",prefix);
		foreach(ref wad;wads){
			if(wad.prefix!=prefix) continue;
			auto name=icmp(wad.folder,"local")==0?wad.suffix:wad.folder.pathSplitterLast;
			if(localizedFolder(wads,name,prefix)!=default_&&!result.any!(other=>icmp(other,name)==0)) result~=name;
		}
		result.sort!((a,b)=>icmp(a,b)<0);
		return result;
	}
	return AvailableLanguages(list("lang_"),list("sfx_"));
}

string[char[4]] samps;
// voiceFolder: the language of the localized sounds (voices), e.g. "Lokal" for the Polish dubbing. This only changes what the
// local player hears: the game logic uses fixed reference durations for these sounds (see sounddurations.d) and sampleExists.
string[char[4]] makeSampByTag(bool readFromWads,string voiceFolder="local"){
	import sounddurations: referenceSoundDuration;
	import std.uni: icmp;
	auto r=makeFileIndex(readFromWads,sampFolders,"SAMP",false);
	size_t add(string language){
		auto folder=localizedFolder(readFromWads,language,"sfx_");
		if(!folder) return 0;
		auto voices=makeFileIndex(readFromWads,[folder],"SAMP",false);
		bool all=icmp(folder.dirName,buildPath("extracted","local","sfx_english"))==0; // (it can have been changed)
		foreach(tag,file;voices) if(all||referenceSoundDuration(tag)!=-1) r[tag]=file; // (all players have to have the same samples)
		return voices.length;
	}
	if(!add("local")) stderr.writeln("warning: no voices found in data/local (sfx_*.wad)");
	if(voiceFolder!="local"){
		if(auto number=add(voiceFolder)) writeln("using voices: ",voiceFolder," (",number," samples)");
		else stderr.writeln("warning: no voices found for '",voiceFolder,"' (sfx_*.wad), using default voices");
	}
	// The names flp1 to flp5 are used twice: for wingflap1.wav to wingflap5.wav (comn) and for fireloop1.wav to fireloop5.wav (pyro).
	// The original loads the samples in the order of the WAD and plays the first one with the tag (Sound.dll 0x12004b20): those in
	// comn, also for fire (Xfir in spel.SSET: firewall, rings of fire, explosion). The ones in pyro cannot be reached by their tag.
	static immutable char[4][5] flapTags=["1plf","2plf","3plf","4plf","5plf"];
	foreach(tag;flapTags) r[tag]="extracted/sounds/SFX_.WAD!/comn.FLDR/flp"~tag[0]~".SAMP";
	return r;
}
// for the game logic: does not depend on the installed languages (the file can be missing in the one of this player)
bool sampleExists(char[4] tag){
	import sounddurations: referenceSoundDuration;
	return referenceSoundDuration(tag)!=-1||(tag in samps)!is null;
}

// SCAR resources: images that are blended into the terrain textures (blood stains, scorch marks, cracks, ...)
struct ScarImage{
	int width,height;
	ubyte[3][256] palette;
	ubyte[2][] texels; // palette index, alpha (0 to 8)
}
ScarImage loadScar(string filename){
	auto data=readFile(filename);
	enforce(data.length>=16+1024,"bad SCAR file");
	ScarImage result;
	result.width=cast(int)parseLE(data[8..12]);
	result.height=cast(int)parseLE(data[12..16]);
	enforce(0<result.width&&result.width<=1024&&0<result.height&&result.height<=1024,"bad SCAR size");
	enforce(data.length==16+1024+2*result.width*result.height,"bad SCAR size");
	foreach(k;0..256) result.palette[k]=[data[16+4*k+2],data[16+4*k+1],data[16+4*k]]; // stored as BGRX
	result.texels=cast(ubyte[2][])data[16+1024..$].dup;
	foreach(texel;result.texels) enforce(texel[1]<=8,"bad SCAR alpha");
	return result;
}
immutable(ScarImage)[char[4]] scarImages;

// (as shown, in the language of the player. What all players of a game have to agree on is in referencetexts.d)
immutable(string)[char[4]] texts;
char[4][] tipTags;
void makeTipIndex(bool readFromWads,const string[] folders){
	auto files=makeFileIndex(readFromWads,folders.map!(folder=>buildPath(folder,"spit.FLDR")).filter!(folder=>readFromWads||folderExists(folder)).array,"TEXT",false);
	tipTags=files.keys;
	sort(tipTags);
}
private bool folderExists(string folder){ static import std.file; return std.file.exists(folder); }

string randomWizardName(){ // random wizard names are in wnam.FLDR/rw00-49.TEXT
	import std.random: uniform;
	import std.string: stripRight;
	char[4] tag="rw00";
	auto i=uniform!"[)"(0,50);
	tag[2]=cast(char)('0'+i/10), tag[3]=cast(char)('0'+i%10);
	reverse(tag[]);
	if(auto name=tag in texts) return (*name).stripRight;
	return "";
}

immutable string[] formTextFolders=["extracted/menus/MENU.WAD!"].fixPaths; // ("TCP/IP", "IP:" of the form tcpi; the localized texts take precedence)
immutable(string)[char[4]] formTexts;
immutable(string)[char[4]] mouseoverTexts;

immutable string[] formIconFolders=["extracted/main/MAIN.WAD!/icon.FLDR"].fixPaths;
immutable(string)[char[4]] formIcons;

immutable string[] formTxtrFolders=["extracted/main/MAIN.WAD!/titl.FLDR"].fixPaths;
immutable(string)[char[4]] formTxtrs;
immutable(string)[char[4]] makeFormTxtrByTag(bool readFromWads){
	// TODO: split into even more tables to avoid duplicate tags...
	return makeByTag!(x=>x)(readFromWads,formTxtrFolders,"TXTR",false);
}


immutable string[] formFolders=["extracted/menus/MENU.WAD!"].fixPaths;

import form: loadForm, Form;
immutable(Form)[char[4]] forms;
immutable(Form)[char[4]] makeFormByTag(bool readFromWads){
	return makeByTag!loadForm(readFromWads,formFolders,"FORM",true);
}


// the folders with the texts and pictures of a language
struct LocalizedFolders{
	string[] texts,formTexts,mouseoverTexts,formIcons;
}
LocalizedFolders localizedFolders(bool readFromWads,string textFolder){
	LocalizedFolders result;
	if(auto lang=localizedFolder(readFromWads,textFolder,"lang_")){
		result.texts~=buildPath(lang,"ENGL.LANG");
		result.formTexts~=buildPath(lang,"ENGL.LANG","menu.FLDR");
		result.mouseoverTexts~=buildPath(lang,"ENGL.LANG","hlpt.FLDR");
	}
	if(auto langp3=localizedFolder(readFromWads,textFolder,"langp3_")){
		result.texts~=buildPath(langp3,"addl.LANG");
		result.formTexts~=buildPath(langp3,"addl.LANG");
	}
	if(auto gfx=localizedFolder(readFromWads,textFolder,"gfx_")) result.formIcons~=gfx;
	return result;
}
immutable(string)[char[4]] replaceByTag(alias load)(bool readFromWads,immutable(string)[char[4]] original,const string[] folders,char[4] extension){
	if(!folders.length) return original;
	string[char[4]] result;
	foreach(tag,value;original) result[tag]=value;
	auto replacements=makeByTag!load(readFromWads,folders,extension,false);
	foreach(tag,value;replacements) result[tag]=value;
	// (languages have one of these, for the order of owner and creature)
	if("NfoW" in replacements&&"WfoN" !in replacements) result.remove("WfoN");
	return cast(immutable(string)[char[4]])result;
}

CodePage detectCodePage(bool readFromWads,const string[] textFolders){
	import text_: CodePageDetector;
	CodePageDetector detector;
	foreach(tag,files;makeFileIndex!true(readFromWads,textFolders,"TEXT"))
		foreach(file;files) detector.put(readFile(file));
	return detector.codePage;
}

void initNTTData(bool readFromWads,string voiceFolder="local",CodePage page=CodePage.automatic,string textFolder="local"){
	loadLanguage(readFromWads,voiceFolder,page,textFolder);
	bldgs=makeBldgByTag(readFromWads);
	bldgTags=makeBldgTags();
	bldgModls=makeBldgModlByTag(readFromWads);

	widgModls=makeWidgModlByTag(readFromWads);

	cre8s=makeSpellByTag!Cre8(readFromWads);
	wizds=makeSpellByTag!Wizd(readFromWads);
	spels=makeSpellByTag!Spel(readFromWads);
	strcs=makeSpellByTag!Strc(readFromWads);

	tagsFromModel=makeTagBySaxsModelTag(readFromWads);

	saxsModls=makeSaxsModlByTag(readFromWads);
	saxsAnims=makeSaxsAnimByTag(readFromWads);

	icons=makeIconByTag(readFromWads);

	ssets=makeSsetByTag(readFromWads);

	scarImages=makeByTag!loadScar(readFromWads,["extracted"],"SCAR",false);
	makeTipIndex(readFromWads,localizedFolders(readFromWads,"local").texts);
	formTxtrs=makeFormTxtrByTag(readFromWads);
	forms=makeFormByTag(readFromWads);
	import engineoptions: addEngineOptionsForms;
	addEngineOptionsForms(); // (sacengine's own settings)
	import campaignoptions: addCampaignOptionsForms;
	addCampaignOptionsForms(); // (how custom campaigns are played)
	import replaylist: addReplayForms;
	addReplayForms(); // (Load Game: the recorded games)
}

// Loads what depends on the language: texts, voices and pictures of forms. Can be called again to change the language while the program
// is running, what has been made from the previous texts then has to be updated (see SacScene.applyLanguage). If it throws, the
// previous language is kept.
// textFolder, voiceFolder: names of languages (see languageWads), "local": the default one, voiceFolder empty: the one of the texts if it has voices
void loadLanguage(bool readFromWads,string voiceFolder,CodePage page,string textFolder){
	import text_: loadText;
	import translation: loadTranslations;
	auto previousCodePage=codePage;
	scope(failure) codePage=previousCodePage;
	auto available=findLanguages(readFromWads);
	if(!textFolder.length) textFolder="local";
	if(!voiceFolder.length) voiceFolder=textFolder!="local"&&localizedFolder(readFromWads,textFolder,"sfx_")?textFolder:"local";
	auto wads=languageWads(readFromWads);
	auto defaultName=defaultLanguage(wads);
	// the texts of the default language, and the ones of the chosen language, which replace them where they exist
	auto defaults=localizedFolders(readFromWads,"local");
	LocalizedFolders localized;
	if(textFolder!="local"){
		localized=localizedFolders(readFromWads,textFolder);
		if(localized.texts.length) writeln("using texts: ",textFolder);
		else stderr.writeln("warning: no texts found for '",textFolder,"' (lang_*.wad), using default texts");
	}
	if(!defaults.texts.length) stderr.writeln("warning: no texts found in data/local (lang_*.wad)");
	auto textLanguage=localized.texts.length?textFolder:"local";
	auto lang=localizedFolder(readFromWads,textLanguage,"lang_"); // (e.g. "extracted/local/Deutsch/lang_german/LANG.WAD!": "Deutsch", "german")
	codePage=page!=CodePage.automatic&&!localized.texts.length?page:detectCodePage(readFromWads,defaults.texts);
	auto shownCodePage=page!=CodePage.automatic?page:localized.texts.length?detectCodePage(readFromWads,localized.texts):codePage;
	auto newSamps=makeSampByTag(readFromWads,voiceFolder);
	// TODO: split into multiple tables to avoid duplicate tags
	auto newTexts=makeByTag!loadText(readFromWads,defaults.texts,"TEXT",false);
	auto newFormTexts=makeByTag!loadText(readFromWads,formTextFolders~defaults.formTexts,"TEXT",false);
	auto newMouseoverTexts=makeByTag!loadText(readFromWads,defaults.mouseoverTexts,"TEXT",false);
	auto newFormIcons=makeByTag!(x=>x)(readFromWads,defaults.formIcons~formIconFolders,"ICON",false);
	codePage=shownCodePage;
	newTexts=replaceByTag!loadText(readFromWads,newTexts,localized.texts,"TEXT");
	newFormTexts=replaceByTag!loadText(readFromWads,newFormTexts,localized.formTexts,"TEXT");
	newMouseoverTexts=replaceByTag!loadText(readFromWads,newMouseoverTexts,localized.mouseoverTexts,"TEXT");
	newFormIcons=replaceByTag!(x=>x)(readFromWads,newFormIcons,localized.formIcons,"ICON");
	// (nothing below can fail)
	availableLanguages=available;
	shownTextFolder=textFolder=="local"?defaultName:textFolder;
	shownVoiceFolder=voiceFolder=="local"?defaultLanguageOf(wads,"sfx_"):voiceFolder; // (can be another one than defaultName)
	samps=newSamps;
	texts=newTexts;
	formTexts=newFormTexts;
	mouseoverTexts=newMouseoverTexts;
	formIcons=newFormIcons;
	if(lang) loadTranslations(textLanguage=="local"?defaultName:textFolder,lang.dirName.baseName["lang_".length..$]);
	else loadTranslations();
	addOwnFormTexts();
}
// texts of forms that are not in the WADs
private void addOwnFormTexts(){
	import translation: translated;
	import engineoptions: addEngineOptionsTexts;
	import campaignoptions: addCampaignOptionsTexts;
	import replaylist: addReplayTexts;
	addEngineOptionsTexts();
	addCampaignOptionsTexts();
	addReplayTexts();
	void add(char[4] tag,string text){ if(tag !in formTexts) (cast(string[char[4]])formTexts)[tag]=translated(text); }
	add("lpeR","Save replay"); // (SacForm.internetGameSettings)
	add("hpeR","The server saves a replay, if all players agree");
	add("yalp","Play From Here"); // (SacForm.replayMenu)
	add("hyal","Plays on from this point of the replay, alone or with others");
	add("ybls","Open Lobby"); // (SacForm.scenario)
	add("ybos","Plays this scenario with others, who can also take the other wizards of the map");
	add("?rbk","Reset all key bindings to the default?");
}


enum RotateOnGround{
	no,
	sideways,
	completely,
}

enum HitboxType{
	large,
	small,
	largeZ,
	largeZbot,
}

enum StunnedBehavior{
	normal,
	onMeleeDamage,
	onDamage,
}

enum RangedType{
	melee,
	ranged,
	friendlyRanged,
}

immutable struct CreatureData{
	char[4] tag;
	string name; // TODO: internationalization
	string model;
	string stance;
	auto rotateOnGround=RotateOnGround.no;
	auto hitboxType=HitboxType.large;
	auto stunnedBehavior=StunnedBehavior.normal;
	bool continuousRegeneration=false;
	auto soulDisplacement=Vector3f(0.0f,0.0f,0.0f);
	RangedType ranged=RangedType.melee; // TODO: is this in creature data?
}

CreatureData abomination={
	tag: "ctug",
	name: "Abomination",
	ranged: RangedType.ranged,
	// hitboxType: ?
};

CreatureData astaroth={
	tag: "RAMH",
	name: "Astaroth",
};

CreatureData basilisk={
	tag: "guls",
	name: "Basilisk",
	rotateOnGround: RotateOnGround.completely,
	ranged: RangedType.ranged,
};

CreatureData blight={
	tag: "kacd",
	name: "Blight",
	rotateOnGround: RotateOnGround.sideways,
};

CreatureData bombard={
	tag: "wlcf",
	name: "Bombard",
	rotateOnGround: RotateOnGround.sideways,
	soulDisplacement: Vector3f(0.0f,-1.0f,0.0f),
	ranged: RangedType.ranged,
};

CreatureData boulderdash={
	tag: "llab",
	name: "Boulderdash",
	rotateOnGround: RotateOnGround.sideways,
	ranged: RangedType.ranged,
};

CreatureData brainiac={
	tag: "bobs",
	name: "Brainiac",
	ranged: RangedType.ranged,
};

CreatureData cog={
	tag: "zidf",
	name: "Cog",
};

CreatureData deadeye={
	tag: "plfd",
	name: "Deadeye",
	// hitboxType: ?
	stunnedBehavior: StunnedBehavior.onDamage,
	ranged: RangedType.ranged,
};

CreatureData dragon={
	tag: "grdg",
	name: "Dragon",
	rotateOnGround: RotateOnGround.completely,
	hitboxType: HitboxType.largeZ,
};

CreatureData dragonHatchling={
	tag: "rdbO",
	name: "Dragon Hatchling",
	rotateOnGround: RotateOnGround.completely,
	hitboxType: HitboxType.largeZ, // ?
};

CreatureData druid={
	tag: "nmuh",
	name: "Druid",
};

CreatureData earthfling={
	tag: "palk",
	name: "Earthfling",
	ranged: RangedType.ranged,
};

CreatureData ent={
	tag: "mtsl",
	name: "Ent",
	rotateOnGround: RotateOnGround.completely,
	hitboxType: HitboxType.largeZ,
	soulDisplacement: Vector3f(0.0f,-1.0f,0.0f),
};

CreatureData faestus1={
	tag: "ehtH",
	name: "Faestus",
	ranged: RangedType.ranged,
};

CreatureData faestus2={
	tag: "EHTH",
	name: "Faestus",
	ranged: RangedType.ranged,
};

CreatureData fallen={
	tag: "dplk",
	name: "Fallen",
	ranged: RangedType.ranged,
};

CreatureData familiar={
	tag: "imaf",
	name: "Familiar",
	continuousRegeneration: true,
};

CreatureData farmer={
	tag: "zepe",
	name: "Farmer",
	hitboxType: HitboxType.largeZ,
};

CreatureData firefist={
	tag: "lrtf",
	name: "Firefist",
};

CreatureData flameminion={
	tag: "fplk",
	name: "Flame Minion",
	ranged: RangedType.ranged,
};

CreatureData flummox={
	tag: "wlce",
	name: "Flummox",
	rotateOnGround: RotateOnGround.sideways,
	ranged: RangedType.ranged,
};

CreatureData flurry={
	tag: "wlca",
	name: "Flurry",
	rotateOnGround: RotateOnGround.sideways,
	soulDisplacement: Vector3f(0.0f,0.6f,0.0f),
	ranged: RangedType.ranged,
};

CreatureData frostwolf={ // TODO: this is screwed up, why?
	tag: "lbog",
	name: "Frostwolf",
};

CreatureData gammel={
	tag: "magH",
	name: "Gammel",
	rotateOnGround: RotateOnGround.sideways,
};

CreatureData gangrel={
	tag: "ramH",
	name: "Gangrel",
};

CreatureData gargoyle={
	tag: "sohe",
	name: "Gargoyle",
	ranged: RangedType.ranged,
};

CreatureData ghost={
	tag: "tshg",
	name: "Ghost",
	hitboxType: HitboxType.largeZ,
};

CreatureData gnome={
	tag: "plfl",
	name: "Gnome",
	// hitboxType: ?
	stunnedBehavior: StunnedBehavior.onDamage,
	ranged: RangedType.ranged,
};

CreatureData gremlin={
	tag: "lrps",
	name: "Gremlin",
	rotateOnGround: RotateOnGround.sideways,
};

CreatureData hellmouth={
	tag: "nomd",
	name: "Hellmouth",
	rotateOnGround: RotateOnGround.completely,
	ranged: RangedType.ranged,
};

CreatureData ikarus={
	tag: "kace",
	name: "Ikarus",
	rotateOnGround: RotateOnGround.sideways,
};

CreatureData jabberocky={
	tag: "mtse",
	name: "Jabberocky",
	rotateOnGround: RotateOnGround.completely,
	hitboxType: HitboxType.largeZ,
	soulDisplacement: Vector3f(0.0f,-1.0f,0.0f),
};

CreatureData locust={
	tag: "pazb",
	name: "Locust",
	ranged: RangedType.ranged,
};

CreatureData lordSurtur={
	tag: "uslH",
	name: "Lord Surtur",
};

CreatureData manahoar={
	tag: "oham",
	name: "Manahoar",
	rotateOnGround: RotateOnGround.completely,
};

CreatureData mutant={
	tag: "cbab",
	name: "Mutant",
	// hitboxType: ?
	stunnedBehavior: StunnedBehavior.onDamage,
	ranged: RangedType.ranged,
};

CreatureData necryl={
	tag: "glsd",
	name: "Necryl",
	rotateOnGround: RotateOnGround.completely,
	ranged: RangedType.ranged,
};

CreatureData netherfiend={
	tag: "crpd",
	name: "Netherfiend",
	hitboxType: HitboxType.small,
};

CreatureData peasant={
	tag: "saep",
	name: "Peasant",
	hitboxType: HitboxType.largeZ,
};

CreatureData phoenix={
	tag: "grdr",
	name: "Phoenix",
	ranged: RangedType.ranged,
};

CreatureData pyrodactyl={
	tag: "kacf",
	name: "Pyrodactyl",
	rotateOnGround: RotateOnGround.sideways,
};

CreatureData pyromaniac={
	tag: "plff",
	name: "Pyromaniac",
	stunnedBehavior: StunnedBehavior.onDamage,
	ranged: RangedType.ranged,
};

CreatureData ranger={
	tag: "amuh",
	name: "Ranger",
	ranged: RangedType.ranged,
};

CreatureData rhinok={
	tag: "gard",
	name: "Rhinok",
	rotateOnGround: RotateOnGround.completely,
	// hitboxType: ?
	ranged: RangedType.ranged,
};

CreatureData sacDoctor={
	tag: "dcas",
	name: "Sac Doctor",
	continuousRegeneration: true,
};

CreatureData saraBella={
	tag: "pezH",
	name: "Sara Bella",
	ranged: RangedType.ranged,
};

CreatureData scarab={
	tag: "cara",
	name: "Scarab",
	rotateOnGround: RotateOnGround.completely,
	ranged: RangedType.friendlyRanged,
};

CreatureData scythe={
	tag: "dzid",
	name: "Scythe",
};

CreatureData seraph={
	tag: "grps",
	name: "Seraph",
	rotateOnGround: RotateOnGround.sideways,
};

CreatureData shrike={
	tag: "tbsh",
	name: "Shrike",
	ranged: RangedType.ranged,
};

CreatureData silverback={
	tag: "grdb",
	name: "Silverback",
	rotateOnGround: RotateOnGround.completely,
	soulDisplacement: Vector3f(0.0f,0.0f,2.0f),
	ranged: RangedType.ranged,
};

CreatureData sirocco={
	tag: "risH",
	name: "Sirocco",
	rotateOnGround: RotateOnGround.completely,
	hitboxType: HitboxType.largeZ,
};

CreatureData slave={
	tag: "zepf",
	name: "Slave",
	hitboxType: HitboxType.largeZ,
};

CreatureData snowman={
	tag: "zepa",
	name: "Snowman",
	hitboxType: HitboxType.largeZ,
};

CreatureData spitfire={
	tag: "sohf",
	name: "Spitfire",
	ranged: RangedType.ranged,
};

CreatureData squall={
	tag: "alab",
	name: "Squall",
	rotateOnGround: RotateOnGround.sideways,
	ranged: RangedType.ranged,
};

CreatureData stormGiant={
	tag: "rgos",
	name: "Storm Giant",
};

CreatureData styx={
	tag: "nugd",
	name: "Styx",
	// hitboxType: ?
	stunnedBehavior: StunnedBehavior.onMeleeDamage,
	ranged: RangedType.ranged,
};

CreatureData sylph={
	tag: "ahcr",
	name: "Sylph",
	ranged: RangedType.ranged,
};

CreatureData taurock={
	tag: "raeb",
	name: "Taurock",
	rotateOnGround: RotateOnGround.completely,
};

CreatureData thestor={
	tag: "eafH",
	name: "Thestor",
	ranged: RangedType.ranged,
};

CreatureData tickferno={
	tag: "craf",
	name: "Tickferno",
	rotateOnGround: RotateOnGround.completely,
	ranged: RangedType.ranged,
};

CreatureData toldor={
	tag: "oohH",
	name: "Toldor",
	rotateOnGround: RotateOnGround.completely,
	hitboxType: HitboxType.largeZ,
	soulDisplacement: Vector3f(0.0f,-1.2f,0.4f),
};

CreatureData trogg={
	tag: "ycro",
	name: "Trogg",
};

CreatureData troll={
	tag: "lort",
	name: "Troll",
	continuousRegeneration: true,
};

CreatureData vortick={
	tag: "craa",
	name: "Vortick",
	rotateOnGround: RotateOnGround.completely,
	ranged: RangedType.ranged,
};

CreatureData warmonger={
	tag: "nugf",
	name: "Warmonger",
	// hitboxType: ?
	stunnedBehavior: StunnedBehavior.onMeleeDamage,
	ranged: RangedType.ranged,
};

CreatureData yeti={
	tag: "ycrp",
	name: "Yeti",
};

CreatureData zombie={
	tag: "zepd",
	name: "Zombie",
};

CreatureData zyzyx={
	tag: "tnem",
	name: "Zyzyx",
	continuousRegeneration: true,
};


CreatureData abraxus={
	tag: "0ewc",
	name: "Abraxus",
};

CreatureData acheron={
	tag: "1dwc",
	name: "Acheron",
};

CreatureData ambassadorButa={
	tag: "0fwc",
	name: "Ambassador Buta",
	rotateOnGround: RotateOnGround.sideways,
};

CreatureData charlotte={
	tag: "2fwc",
	name: "Charlotte",
	rotateOnGround: RotateOnGround.completely,
};

CreatureData eldred={
	tag: "2ewc",
	name: "Eldred",
};

CreatureData grakkus={
	tag: "1fwc",
	name: "Grakkus",
};

CreatureData hachimen={
	tag: "2lwc",
	name: "Hachimen",
	rotateOnGround: RotateOnGround.sideways,
};

CreatureData jadugarr={
	tag: "0awc",
	name: "Jadugarr",
	rotateOnGround: RotateOnGround.completely,
};

CreatureData marduk={
	tag: "2awc",
	name: "Marduk",
};

CreatureData mithras={
	tag: "1ewc",
	name: "Mithras",
	rotateOnGround: RotateOnGround.completely,
};

CreatureData seerix={
	tag: "1awc",
	name: "Seerix",
	rotateOnGround: RotateOnGround.completely,
};

CreatureData shakti={
	tag: "0lwc",
	name: "Shakti",
};

CreatureData sorcha={
	tag: "2dwc",
	name: "Sorcha",
};

CreatureData theRagman={
	tag: "0dwc",
	name: "The Ragman",
};

CreatureData yogo={
	tag: "1lwc",
	name: "Yogo",
};


CreatureData dizzy={
	tag: "yzzd",
	name: "Dizzy",
};

CreatureData executioner={
	tag: "mwas",
	name: "Sawman",
	rotateOnGround: RotateOnGround.completely,
};

CreatureData maelstrom={
	tag: "nuga",
	name: "Maelstrom",
	ranged: RangedType.ranged,
};

CreatureData scarpy={
	tag: "racs",
	name: "Scarpy",
	ranged: RangedType.ranged,
};

CreatureData scorpion={
	tag: "rocs",
	name: "Scorpion",
	ranged: RangedType.ranged,
};

CreatureData wrecktangle={
	tag: "mtsf",
	name: "Wrecktangle",
	rotateOnGround: RotateOnGround.completely,
	ranged: RangedType.ranged,
};


CreatureData fireWizard={
	tag: "hros",
	name: "Fire Wizard",
};


CreatureData* creatureDataByTag(char[4] tag){
Lswitch: switch(tag){
		static foreach(dataName;__traits(allMembers, nttData)){
			static if(is(typeof(mixin(`nttData.`~dataName))==CreatureData)){
				static if(mixin(`nttData.`~dataName).tag!=(char[4]).init)
				case mixin(`nttData.`~dataName).tag:{
					if(!mixin(`nttData.`~dataName).name)
						return null;
					else return &mixin(`nttData.`~dataName);
				}
			}
		}
		case "10af": return &nttData.scarpy; // TODO: get rid of this
		default:
			import std.stdio;
			stderr.writeln("WARNING: unknown creature tag '",tag,"'");
			return null;
	}
}
char[4] tagFromCreatureName(string name){
Lswitch: switch(name){
		static foreach(dataName;__traits(allMembers, nttData)){
			static if(is(typeof(mixin(`nttData.`~dataName))==CreatureData)&&mixin(`nttData.`~dataName).name!="Faestus"){
				static if(mixin(`nttData.`~dataName).tag!=(char[4]).init)
				case mixin(`nttData.`~dataName).name, toLower(mixin(`nttData.`~dataName).name):
					return mixin(`nttData.`~dataName).tag;
			}
		}
		case "Buta","buta": return tagFromCreatureName("Ambassador Buta");
		case "Ragman","ragman": return tagFromCreatureName("The Ragman");
		default: return (char[4]).init;
	}
}

enum SpellTag:char[4]{
	// neutral creatures:
	manahoar="oham",
	sacDoctor="dcas",
	familiar="imaf",
	zyzyx="tnem",
	// neutral spells:
	speedup="pups",
	heal="laeh",
	// persephone creatures:
	druid="nmuh",
	ranger="amuh",
	shrike="tbsh",
	scarab="cara",
	troll="lort",
	gnome="plfl",
	gremlin="lrps",
	mutant="cbab",
	ent="mtsl",
	dragon="grdg",
	// persephone heroes:
	dragonHatchling="rdbO",
	faestus1="ehtH",
	toldor="oohH",
	sirocco="risH",
	// persephone spells
	wrath="oalf",
	etherealForm="mrfe",
	graspingVines="eniv",
	rainbow="wobr",
	rainOfFrogs="grfr",
	healingAura="ruah",
	vinewall="lawv",
	charm="mrhc",
	meanstalks="rter",
	// pyro creatures:
	cog="zidf",
	flameMinion="fplk",
	spitfire="sohf",
	tickferno="craf",
	firefist="lrtf",
	pyromaniac="plff",
	pyrodactyl="kacf",
	bombard="wlcf",
	warmonger="nugf",
	phoenix="grdr",
	// pyro heroes:
	faestus2="EHTH",
	// pyro spells:
	fireball="brif",
	fireform="mrff",
	ringsOfFire="rapf",
	dragonfire="rifd",
	explosion="pxef",
	firewall="lwrf",
	rainOfFire="rifr",
	blindRage="egar",
	volcano="clov",
	// james creatures:
	trogg="ycro",
	earthfling="palk",
	gargoyle="sohe",
	basilisk="guls",
	taurock="raeb",
	flummox="wlce",
	ikarus="kace",
	boulderdash="llab",
	jabberocky="mtse",
	rhinok="gard",
	// james heroes:
	gammel="magH",
	// james spells:
	rock="kcor",
	skinOfStone="niks",
	soulMole="pmcd",
	erupt="tpre",
	haloOfEarth="olah",
	wallOfSpikes="laws",
	bombardment="rtem",
	bovineIntervention="ivob",
	bore="erob",
	// stratos creatures:
	frostwolf="lbog",
	sylph="ahcr",
	brainiac="bobs",
	vortick="craa",
	squall="alab",
	stormGiant="rgos",
	seraph="grps",
	flurry="wlca",
	yeti="ycrp",
	silverback="grdb",
	// stratos heroes:
	saraBella="pezH",
	lordSurtur="uslH",
	// stratos spells:
	lightning="ntil",
	airShield="dlhs",
	freeze="zerf",
	chainLightning="ntlc",
	soulWind="dnws",
	frozenGround="zorf",
	fence="cnef",
	cloudkill="likc",
	tornado="nrot",
	// charnel creatures:
	scythe="dzid",
	fallen="dplk",
	locust="pazb",
	necryl="glsd",
	blight="kacd",
	netherfiend="crpd",
	deadeye="plfd",
	abomination="ctug",
	styx="nugd",
	hellmouth="nomd",
	// charnel heroes:
	gangrel="ramH",
	astaroth="RAMH",
	thestor="eafH",
	// charnel spells:
	insectSwarm="mrws",
	protectiveSwarm="rwsp",
	slime="htel",
	animateDead="deda",
	demonicRift="tfir",
	wailingWall="laww",
	plague="galp",
	intestinalVaporization="pavi",
	death="taed",
	// structure spells:
	manalith="htlm",
	guardian="ndrg",
	convert="ccas",
	desecrate="ucas",
	teleport="elet",
	shrine="pcas",
	// creature abilities:
	runAway="!nur",
	playDead="dedp",
	rockForm="dihk",
	stealth="ivni",
	lifeShield="hsba",
	divineSight="eesd",
	blightMites="liba",
	callLightning="gsba",
	devour="ifna",
	webPull="psla",
	cagePull="psaa",
	stickyBomb="acia",
	oil="kcfa",
	protector="HSba",
	quake="kauq",
	firewalk="wfhg",
	rend="dner",
	haloOfEarthAbility="HRba",
	breathOfLife="filb",
	// passive abilities:
	steamCloud="goc@",
	poisonCloud="cen@",
	taurockPassive="korq",
	firefistPassive="ahtf",
	lightningCharge="gcil",
	healingShower="tum@",
	phoenixShield="rifl",
	ghost="tsg@",
	// buildings (BldgComponent.spell):
	portal="trop",
	gatePortal="hcra",
	miniVolcano="clvm",
	pyrodraulicDynamo="nydp",
	magnifryer="yrfm",
	magnifryerBracket="brfm",
	megalith="ptMM",
	megalithStrut="tsMM",
	pusWart="wsup",

	// ranged attacks:
	brainiacShoot="bsba",
	shrikeShoot="absh",
	locustShoot="zbba",
	spitfireShoot="fhba",
	gargoyleShoot="ehba",
	earthflingShoot="ekba",
	flameMinionShoot="fkba",
	fallenShoot="dkba",
	sylphShoot="aaba",
	rangerShoot="wobf",

	necrylShoot="cena",
	scarabShoot="slba",
	basiliskShoot="dpsf",
	tickfernoShoot="sfba",
	vortickShoot="cita",

	squallShoot="amba",

	flummoxShoot="crba",
	pyromaniacShoot="lffa",
	gnomeShoot="plfa",

	deadeyeShoot="lfda",

	mutantShoot="babt",
	abominationShoot="tugt",
	bombardShoot="cfba",
	flurryShoot="caba",
	boulderdashShoot="emba",

	warmongerShoot="fhga",
	styxShoot="dhga",

	phoenixShoot="rdra",
	silverbackShoot="rdba",
	hellmouthShoot="mhba",
	rhinokShoot="hrba",
}

enum WizardTag:char[4]{
	abraxus="0ewc",
	acheron="1dwc",
	ambassadorButa="0fwc",
	charlotte="2fwc",
	eldred="2ewc",
	grakkus="1fwc",
	hachimen="2lwc",
	jadugarr="0awc",
	marduk="2awc",
	mithras="1ewc",
	seerix="1awc",
	shakti="0lwc",
	sorcha="2dwc",
	theRagman="0dwc",
	yogo="1lwc",
}


import ntts: God;
private alias ST=SpellTag;
private template cat(args...){ // work around DMD regression: cannot concatenate ST[].
	enum head=args[0];
	static if(args.length==1) enum cat=head;
	else enum cat=head~cat!(args[1..$]);
}
immutable ST[] neutralCreatures=[ST.manahoar];
immutable ST[] persephoneCreatures=[ST.druid,ST.ranger,ST.shrike,ST.scarab,ST.troll,ST.gnome,ST.gremlin,ST.mutant,ST.ent,ST.dragon];
immutable ST[] pyroCreatures=[ST.cog,ST.flameMinion,ST.spitfire,ST.tickferno,ST.firefist,ST.pyromaniac,ST.pyrodactyl,ST.bombard,ST.warmonger,ST.phoenix];
immutable ST[] jamesCreatures=[ST.trogg,ST.earthfling,ST.gargoyle,ST.basilisk,ST.taurock,ST.flummox,ST.ikarus,ST.boulderdash,ST.jabberocky,ST.rhinok];
immutable ST[] stratosCreatures=[ST.frostwolf,ST.sylph,ST.brainiac,ST.vortick,ST.squall,ST.stormGiant,ST.seraph,ST.flurry,ST.yeti,ST.silverback];
immutable ST[] charnelCreatures=[ST.scythe,ST.fallen,ST.locust,ST.necryl,ST.blight,ST.netherfiend,ST.deadeye,ST.abomination,ST.styx,ST.hellmouth];
immutable ST[][6] creatureSpells=[neutralCreatures,cat!(neutralCreatures,persephoneCreatures),cat!(neutralCreatures,pyroCreatures),cat!(neutralCreatures,jamesCreatures),cat!(neutralCreatures,stratosCreatures),cat!(neutralCreatures,charnelCreatures)];
static assert(creatureSpells.length==God.max+1);
immutable ST[] neutralSpells=[ST.speedup,ST.heal];
immutable ST[] persephoneSpells=[ST.wrath,ST.etherealForm,ST.graspingVines,ST.rainbow,ST.rainOfFrogs,ST.healingAura,ST.vinewall,ST.charm,ST.meanstalks];
immutable ST[] pyroSpells=[ST.fireball,ST.fireform,ST.ringsOfFire,ST.dragonfire,ST.explosion,ST.firewall,ST.rainOfFire,ST.blindRage,ST.volcano];
immutable ST[] jamesSpells=[ST.rock,ST.skinOfStone,ST.soulMole,ST.erupt,ST.haloOfEarth,ST.wallOfSpikes,ST.bombardment,ST.bovineIntervention,ST.bore];
immutable ST[] stratosSpells=[ST.lightning,ST.airShield,ST.freeze,ST.chainLightning,ST.soulWind,ST.frozenGround,ST.fence,ST.cloudkill,ST.tornado];
immutable ST[] charnelSpells=[ST.insectSwarm,ST.protectiveSwarm,ST.slime,ST.animateDead,ST.demonicRift,ST.wailingWall,ST.plague,ST.intestinalVaporization,ST.death];
immutable ST[][6] normalSpells=[neutralSpells,cat!(neutralSpells,persephoneSpells),cat!(neutralSpells,pyroSpells),cat!(neutralSpells,jamesSpells),cat!(neutralSpells,stratosSpells),cat!(neutralSpells,charnelSpells)];
static assert(normalSpells.length==God.max+1);
immutable ST[] structureSpells=[ST.manalith,ST.guardian,ST.convert,ST.desecrate,ST.teleport,ST.shrine];

immutable ST[] specialCreatures=[ST.dragonHatchling]; // TODO: is this treated like a hero creature?
immutable ST[] heroCreatures=[ST.faestus1,ST.toldor,ST.sirocco,ST.faestus2,ST.gammel,ST.saraBella,ST.lordSurtur,ST.gangrel,ST.astaroth,ST.thestor];
immutable ST[] familiarCreatures=[ST.familiar,ST.zyzyx];

God getSpellGod(char[4] tag){ // TODO: figure out where this is stored
	static God[SpellTag] getIndex(){
		God[SpellTag] index;
		import std.traits: EnumMembers;
		foreach(god;EnumMembers!God){
			foreach(tag;chain(creatureSpells[god],normalSpells[god]))
				if(tag!in index) index[tag]=god;
		}
		return index;
	}
	switch(tag){
		static foreach(stag,god;getIndex())
		case stag: return god;
		default: return God.none;
	}

}

import std.traits:EnumMembers;
static immutable wizards=[EnumMembers!WizardTag];

//static immutable manalithCastingTimes=[15.0f,13.0f,12.0f,12.0f,10.0f,9.0f,8.5f,8.0f,8.0f,8.0f];
//static immutable shrineCastingTimes=[15.0f,15.0f,15.0f,13.0f,12.0f,11.5f,10.0f,8.0f,8.0f,8.0f];

static immutable xpForLevel=[0,8000,16000,24000,32000,48000,64000,80000,96000,128000,132000,164000,196000,220000,236000,264000,296000]; // TODO: sacrifice wiki states 120000 for lv9

enum globalMinLevel=0, globalMaxLevel=xpForLevel.length-2;
static assert(globalMaxLevel==15);
