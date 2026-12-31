// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// Campaign Options: how custom campaigns are played, on a screen that the list of the custom campaigns (form ccmp) opens with a button.
// The original has nothing like it, so the forms are built in memory from copies of its elements and the texts are translated, as in
// engineoptions.d. Ids and text tags are as in memory (the original's tags are reversed).
//
// A new option needs an entry here, a setting in options.campaignSettings, a rule in campaign.CampaignRules, and its two cases in
// SacScene (openCampaignOptions and campaignOptionChanged, dagonBackend.d).
module campaignoptions;
import form, nttData;
import std.exception: enforce;
import std.conv: to;

struct CampaignOption{ // (a checkbox)
	char[4] id; // (also the tag of its label and mouseover text)
	string label;
	string help; // (mouseover text)
}
static immutable CampaignOption[] campaignOptions=[
	{"~cwl","Warlord bot for enemy wizards","A stronger opponent (--custom-campaign-warlords)"},
	{"~clb","Lobby before every mission","Shows who plays the other wizards of the map (--custom-campaign-lobby)"},
	{"~cmp","Multiplayer lobby","Other players can join and play the other wizards (--custom-campaign-multiplayer)"},
];

enum char[4] campaignOptionsFormTag="~pcc"; // (opened by the button with the same id in the form "pmcc", the list of the campaigns)
enum char[4] campaignOptionsOkId="koc~"; // (its OK button, back to the list)

private enum campaignOptionsWidth=320, optionTop=8, optionPitch=24, buttonPitch=24, belowLastButton=72; // (as in the original's forms)

private Element findElement(char[4] formTag,char[4] id){
	foreach(ref e;forms[formTag].elements) if(e.id==id) return e;
	enforce(0,"element not found");
	assert(0);
}
private void addForm(char[4] tag,FormHeader header,Element[] elements){
	auto h=new FormHeader;
	*h=header;
	h.id=tag;
	h.numElements=to!ubyte(elements.length);
	(cast(Form[char[4]])forms)[tag]=Form(h,elements);
}
private void addText(char[4] tag,string text){
	enforce(tag !in formTexts,"campaign option text tag already used");
	import translation: translated;
	(cast(string[char[4]])formTexts)[tag]=translated(text);
}
private void addMouseoverText(char[4] tag,string text){
	import translation: translated;
	(cast(string[char[4]])mouseoverTexts)[tag]=translated(text);
}

// adds the texts in the current language (whenever the texts have been loaded, see nttData.loadLanguage)
void addCampaignOptionsTexts(){
	addText(campaignOptionsFormTag,"Campaign Options");
	addMouseoverText(campaignOptionsFormTag,"How the custom campaigns are played.");
	foreach(ref option;campaignOptions){
		addText(option.id,option.label);
		addMouseoverText(option.id,option.help);
	}
}

// adds the form and its button to the forms of the WADs (after initNTTData has loaded them)
void addCampaignOptionsForms(){
	if("pmcc" !in forms||"tpoc" !in forms||"oggi" !in forms) return; // (no menus)
	// the options, with OK as in Graphics Options (iggo)
	Element[] elements;
	foreach(i,ref option;campaignOptions){
		auto e=findElement("tpoc","xcsw"); // (Other Options: Window Scroll X)
		e.id=e.text=e.mouseover=option.id;
		e.left=32;
		e.top=optionTop+optionPitch*to!int(i);
		e.width=campaignOptionsWidth-2*e.left;
		elements~=e;
	}
	auto ok=findElement("oggi","koog");
	ok.id=campaignOptionsOkId;
	ok.left=(campaignOptionsWidth-to!int(ok.width))/2;
	ok.top=optionTop+optionPitch*to!int(campaignOptions.length)+16;
	elements~=ok;
	FormHeader header=*forms["oggi"].header;
	header.title=campaignOptionsFormTag;
	header.width=campaignOptionsWidth;
	header.height=ok.top+belowLastButton;
	header.default_=header.escape=campaignOptionsOkId;
	addForm(campaignOptionsFormTag,header,elements);
	// ccmp: the button between OK and Cancel
	auto list=forms["pmcc"];
	auto button=findElement("pmcc","lcnc");
	button.id=button.text=button.mouseover=campaignOptionsFormTag;
	Element[] listElements;
	foreach(ref original;list.elements){
		Element e=original;
		if(e.id=="lcnc"){
			listElements~=button;
			e.top+=buttonPitch;
		}
		listElements~=e;
	}
	FormHeader listHeader=*list.header;
	listHeader.height+=buttonPitch;
	addForm("pmcc",listHeader,listElements);
}
