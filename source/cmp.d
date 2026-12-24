// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// campaign descriptions maps/Campaign/<name>.cmp (or .txt, not encrypted), maps in maps/Campaign/<name>/
// (Sacrifice.exe: decryption 0x49f400, parser 0x49f060, the PARSER class is in Share.dll)
module cmp;

import std.exception, std.string, std.conv: text;

// The last two bytes are the key of the first byte and what is added to the key after each byte, there is no header.
// (Leaving out the first four bytes changes the key by 4*delta: that is where a shift of the text by 4 seems to come from.)
string decryptCMP(const(ubyte)[] data){
	enforce(data.length>=2,"campaign: missing key");
	ubyte key=data[$-2], delta=data[$-1];
	auto result=new char[](data.length-2);
	foreach(i,ref c;result){
		c=cast(char)cast(ubyte)(data[i]-key);
		key+=delta;
	}
	return result.assumeUnique;
}
ubyte[] encryptCMP(const(char)[] data,ubyte key,ubyte delta){
	auto result=new ubyte[](data.length+2);
	result[$-2]=key, result[$-1]=delta;
	foreach(i,c;data){
		result[i]=cast(ubyte)(c+key);
		key+=delta;
	}
	return result;
}

enum CampaignChoice{ // index of a mission in its level, for the gods this is ntts.God
	default_, // done first, usually the ethereal realm where the player chooses one of the others
	life, // Persephone
	fire, // Pyro
	earth, // James
	air, // Stratos
	death, // Charnel
	map7,
	map8,
}
struct CampaignLevel{
	bool exists=false;
	string[CampaignChoice.max+1] missions; // file names, null: no such mission
}
enum numCampaignLevels=14;

struct Campaign{
	string title;
	char[4][] wizards; // wizards the player can choose from
	CampaignLevel[numCampaignLevels] levels;

	// first level from the given one that exists, -1: none (0x49ed40)
	int findLevel(int level){
		if(level<0) level=0;
		foreach(i;level..numCampaignLevels) if(levels[i].exists) return i;
		return -1;
	}
}

struct CampaignWizard{ char[4] tag; string name; }
// 0x4d3838
static immutable CampaignWizard[15] campaignWizards=[
	{"2ewc","Eldred"},{"0lwc","Shakti"},{"0fwc","Ambassador Buta"},{"0ewc","Abraxus"},{"0awc","Jadugarr"},
	{"0dwc","The Ragman"},{"1lwc","Yogo"},{"1fwc","Grakkus"},{"1awc","Seerix"},{"1dwc","Acheron"},
	{"2lwc","Hachimen"},{"2fwc","Charlotte"},{"2dwc","Sorcha"},{"1ewc","Mithras"},{"2awc","Marduk"},
];

// Compares bytes, ignoring the case of the letters a to z (as _stricmp in the original, which never sets a locale). The texts of
// localized versions and the names in saved wizards are in a Windows code page: they need not be valid UTF-8 (std.uni.icmp throws).
int compareNoCase(const(char)[] a,const(char)[] b){
	import std.ascii: toLower;
	foreach(i;0..min(a.length,b.length)){
		int difference=cast(ubyte)toLower(a[i])-cast(ubyte)toLower(b[i]);
		if(difference) return difference;
	}
	return a.length<b.length?-1:a.length>b.length;
}

private const(char)[] nextWord(ref const(char)[] line){
	size_t i=0;
	while(i<line.length&&line[i]<=' ') i++;
	auto start=i;
	while(i<line.length&&line[i]>' ') i++;
	auto word=line[start..i];
	line=line[i..$];
	return word;
}
private const(char)[] nextString(ref const(char)[] line){ // word or "string"
	size_t i=0;
	while(i<line.length&&line[i]<=' ') i++;
	if(i==line.length||line[i]!='"') return nextWord(line);
	auto start=++i;
	while(i<line.length&&line[i]!='"') i++;
	auto result=line[start..i];
	line=line[min(i+1,line.length)..$];
	return result;
}
private string upperCase(const(char)[] word){
	import std.ascii: toUpper;
	auto result=word.dup;
	foreach(ref c;result) c=toUpper(c);
	return result.assumeUnique;
}
private size_t min(size_t a,size_t b){ return a<b?a:b; }

Campaign parseCampaign(const(char)[] data){
	import std.conv: to;
	Campaign campaign;
	int current=-1; // level
	bool anyWizard=false;
	foreach(line;data.lineSplitter){
		auto rest=line;
		auto keyword=nextWord(rest);
		if(!keyword.length||keyword[0]==';') continue;
	Lkeyword:
		switch(upperCase(keyword)){
			case "NAME":
				enforce(current==-1,"campaign: cannot define NAME inside LEVEL section");
				import text_: parseText;
				campaign.title=parseText(cast(ubyte[])nextString(rest).dup);
				break;
			case "WIZARDTYPE":
				enforce(current==-1,"campaign: cannot define WIZARDTYPE inside LEVEL section");
				auto name=nextString(rest);
				foreach(ref wizard;campaignWizards) if(!compareNoCase(wizard.name,name)){
					campaign.wizards~=wizard.tag;
					break;
				}
				break;
			case "LEVEL":
				enforce(current==-1,"campaign: cannot define LEVEL inside LEVEL section");
				current=to!int(nextWord(rest));
				enforce(0<=current&&current<numCampaignLevels,text("campaign: illegal level # ",current));
				enforce(!campaign.levels[current].exists,text("campaign: level ",current," already defined"));
				campaign.levels[current].exists=true;
				break;
			case "ENDLEVEL":
				enforce(current!=-1,"campaign: illegal ENDLEVEL");
				current=-1;
				break;
			static foreach(i,choice;["DEFAULT","LIFE","FIRE","EARTH","AIR","DEATH","MAP7","MAP8"]){
				case choice:
					enforce(current!=-1,"campaign: cannot specify a mission outside of a LEVEL");
					enforce(!campaign.levels[current].missions[i].length,text("campaign: mission ",choice," already defined in level ",current));
					campaign.levels[current].missions[i]=nextWord(rest).idup;
					break Lkeyword;
			}
			default: // (the original reports the line and ignores it)
				import std.stdio: stderr;
				stderr.writeln("campaign: error in line: ",line);
				break;
		}
	}
	enforce(current==-1,"campaign: cannot end while in LEVEL section");
	if(!campaign.wizards.length) foreach(ref wizard;campaignWizards) campaign.wizards~=wizard.tag;
	return campaign;
}

Campaign loadCampaign(string filename){
	import std.file: read;
	auto data=cast(const(ubyte)[])read(filename);
	return parseCampaign(filename.length>=4&&!compareNoCase(filename[$-4..$],".cmp")?decryptCMP(data):cast(const(char)[])data);
}
