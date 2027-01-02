// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// Engine Options: sacengine's own settings (not the game settings of the lobby), on a screen of the main menu's Options (button Engine
// Options below the original's buttons, subform EOPT) and of the in-game options (button Engine Options in igop, form ieop with OK).
// The forms are built in memory from copies of elements of the original's Options forms, so they are handled as any other form; their
// texts are translated with languages/*.txt (the original's WADs have none for them, see translation.d). Ids and text tags are as in memory (the original's tags are reversed).
module engineoptions;
import form, nttData;
import std.exception: enforce;
import std.conv: to;

enum EngineOptionKind{
	checkbox,
	slider, // (a subform as the original's SLID: name, slider, number)
	cycle, // (a text and a button that cycles through the values, as Texture Filtering Mode)
}

struct EngineOption{
	char[4] id; // (also the tag of its label and mouseover text)
	EngineOptionKind kind;
	string label;
	string help; // (mouseover text)
}

enum char[4] engineOptionsFormTag="tpoe"; // (subform of the main menu's Options, "eopt")
enum char[4] engineOptionsSubformId="TPOE"; // (its element in opts, "EOPT"; the button that shows it: "tpoe")
enum char[4] engineOptionsTitleTag="~eop";
enum char[4] gameEngineOptionsFormTag="poei"; // (in the game, "ieop", opened by the button "poei" of igop)
enum char[4] gameEngineOptionsOkId="koei"; // (its OK button, back to igop)

// the checkboxes in two columns (left: window and interface, right: graphics and lobby), then the sliders and the cycle buttons
static immutable EngineOption[] engineOptions=[
	{"~cpm",EngineOptionKind.checkbox,"Capture mouse","Keeps the mouse inside the window (--capture-mouse)."},
	{"~fos",EngineOptionKind.checkbox,"Focus on start","Brings the window to the front when a game starts (--focus-on-start)."},
	{"~mwi",EngineOptionKind.checkbox,"Mute when inactive","No sounds and music while another window is active (--mute-when-inactive)."},
	{"~stf",EngineOptionKind.checkbox,"Scale to fit","Scales the image to fit the window (--scale-to-fit)."},
	{"~ctv",EngineOptionKind.checkbox,"Center viewport","Centers the image in the window (--center-viewport)."},
	{"~ftf",EngineOptionKind.checkbox,"FreeType fonts","High-resolution fonts (--freetype-fonts)."},
	{"~ppf",EngineOptionKind.checkbox,"Pixel-perfect menus","Menus and HUD drawn at their native size, then scaled with the menu filter (--pixel-perfect-forms)."},
	{"~obo",EngineOptionKind.checkbox,"Objectives overlay","Shows the mission objectives at the top left (--objectives-overlay)."},
	{"~sfr",EngineOptionKind.checkbox,"Show current frame","Shows the number of the current frame of the game at the top left, also in replays (--show-frame)."},
	{"~xmn",EngineOptionKind.checkbox,"X-menu","The X-menu around the cursor (--xmenu)."},
	{"~hdr",EngineOptionKind.checkbox,"HDR lighting","The previous HDR environment and terrain lighting (--hdr)."},
	{"~lit",EngineOptionKind.checkbox,"Dynamic lights","Lights of creatures, buildings, effects and lava (--lights)."},
	{"~ntl",EngineOptionKind.checkbox,"NTT lighting","Lighting of the objects by the environment pass (--ntt-lighting)."},
	{"~glw",EngineOptionKind.checkbox,"Glow","Glow around bright effects (--glow)."},
	{"~sao",EngineOptionKind.checkbox,"Ambient occlusion","Screen-space ambient occlusion (--ssao)."},
	{"~mpb",EngineOptionKind.checkbox,"Map bottom","The underside of the map at its edges (--map-bottom)."},
	{"~fdw",EngineOptionKind.checkbox,"Fade widgets","Plants and other small decorations on the ground fade out with the distance (--fade-widgets)."},
	{"~rfl",EngineOptionKind.checkbox,"Reduce flashing","The image only gets brighter slowly, for photosensitive players (--reduce-flashing)."},
	{"~lbm",EngineOptionKind.checkbox,"Lobby music","Music of the menus in the lobby (--lobby-music)."},
	{"~lbt",EngineOptionKind.checkbox,"Lobby tunnel","The moving tunnel of the menus behind the lobby (--lobby-tunnel)."},
	{"~scl",EngineOptionKind.slider,"Scale","Size of the window relative to the resolution; without Scale to fit also the scale of the image (--scale)."},
	{"~asp",EngineOptionKind.slider,"Aspect distortion","Horizontal stretch of the 3D view (--aspect-distortion)."},
	{"~glb",EngineOptionKind.slider,"Glow brightness","Brightness of the glow (--glow-brightness)."},
	{"~csz",EngineOptionKind.slider,"Cursor size","Size of the cursor in pixels; Auto: scaled with the HUD (--cursor-size)."},
	{"~xhs",EngineOptionKind.slider,"X-menu hidden scale","Size of the X-menu's icons while it is hidden (--xmenu-hidden-scale)."},
	{"~cms",EngineOptionKind.slider,"Camera mouse speed","Speed of the camera when it is turned with the mouse (--camera-mouse-sensitivity)."},
	{"~mws",EngineOptionKind.slider,"Mouse wheel speed","Speed of the mouse wheel zoom (--mouse-wheel-sensitivity)."},
	{"~sxf",EngineOptionKind.slider,"Window scroll X","Speed of horizontal window scrolling (--window-scroll-x-factor)."},
	{"~syf",EngineOptionKind.slider,"Window scroll Y","Speed of vertical window scrolling (--window-scroll-y-factor)."},
	{"~ffl",EngineOptionKind.cycle,"Menu filter","How menus and the HUD are scaled to the screen: Sharp, Nearest or Linear (--form-filter)."},
	{"~smr",EngineOptionKind.cycle,"Shadow resolution","Resolution of the shadow maps (--shadow-map-resolution)."},
	{"~lng",EngineOptionKind.cycle,"Language","Language of the texts, from the installed language files (--text-folder)."},
	{"~voi",EngineOptionKind.cycle,"Voices","Language of the voices; Automatic: as the texts if there are any (--voice-folder)."},
];

// id of the text element on the left of a cycle button
char[4] engineOptionLabelId(char[4] id){
	auto result=id;
	result[0]='^';
	return result;
}

// layout (as the original's Options: checkboxes as Other Options, sliders as SLID, cycle buttons as Texture Filtering Mode)
enum engineLeftCheckboxes=10, engineCheckboxTop=6, engineCheckboxPitch=16, engineSliderTop=168, engineSliderPitch=18, engineCycleTop=332,
	engineCyclePitch=18, engineOkTop=411;

private Element findElement(char[4] formTag,char[4] id){
	auto form=formTag in forms;
	enforce(!!form,"form not found");
	foreach(ref e;form.elements) if(e.id==id) return e;
	enforce(0,"element not found");
	assert(0);
}

// the elements of the options (offset: of the left column)
private Element[] engineOptionElements(int left){
	auto checkboxTemplate=findElement("tpoc","xcsw"); // (Other Options: Window Scroll X)
	auto sliderTemplate=findElement("tpoc","clbd"); // (Other Options: Double Click Speed, a SLID subform)
	auto labelTemplate=findElement("tpog","LIFT"); // (Graphics Options: Texture Filtering Mode)
	auto buttonTemplate=findElement("tpog","lift");
	Element[] result;
	int checkbox=0,slider=0,cycle=0;
	foreach(ref option;engineOptions){
		final switch(option.kind){
			case EngineOptionKind.checkbox:
				auto e=checkboxTemplate;
				e.id=e.text=e.mouseover=option.id;
				e.left=left+(checkbox<engineLeftCheckboxes?24:232);
				e.top=engineCheckboxTop+engineCheckboxPitch*(checkbox<engineLeftCheckboxes?checkbox:checkbox-engineLeftCheckboxes);
				e.width=184;
				result~=e;
				checkbox++;
				break;
			case EngineOptionKind.slider:
				auto e=sliderTemplate;
				e.id=e.mouseover=option.id;
				e.left=left;
				e.top=engineSliderTop+engineSliderPitch*slider;
				result~=e;
				slider++;
				break;
			case EngineOptionKind.cycle:
				auto label=labelTemplate;
				label.id=engineOptionLabelId(option.id);
				label.text=label.mouseover=option.id;
				label.left=left;
				label.top=engineCycleTop+engineCyclePitch*cycle;
				result~=label;
				auto button=buttonTemplate;
				button.id=button.mouseover=option.id;
				button.left=left+192;
				button.top=label.top;
				result~=button;
				cycle++;
				break;
		}
	}
	return result;
}

private void addForm(char[4] tag,FormHeader header,Element[] elements){
	auto h=new FormHeader;
	*h=header;
	h.id=tag;
	h.numElements=to!ubyte(elements.length);
	(cast(Form[char[4]])forms)[tag]=Form(h,elements);
}
private void addText(char[4] tag,string text){
	enforce(tag !in formTexts,"engine option text tag already used");
	import translation: translated;
	(cast(string[char[4]])formTexts)[tag]=translated(text);
}
private void addMouseoverText(char[4] tag,string text){
	import translation: translated;
	(cast(string[char[4]])mouseoverTexts)[tag]=translated(text);
}

// Graphics Options: the resolutions of the list (--resolution-options) can be edited in a form that a button below the list opens
enum char[4] resolutionFormTag="~res"; // (also the id of the button)
enum char[4] resolutionEntryId="~ren", resolutionHelpId="~reh", resolutionOkId="~rok";
private void addResolutionForm(){
	if("ipct" !in forms) return;
	enum buttonHeight=24, width=448, left=16;
	auto graphics=forms["tpog"];
	Element[] elements;
	foreach(ref original;graphics.elements){
		Element e=original;
		if(e.id=="nser"){
			e.height-=buttonHeight;
			elements~=e;
			auto button=findElement("tpog","lift"); // (Texture Filtering Mode)
			button.id=button.text=button.mouseover=resolutionFormTag;
			button.left=e.left;
			button.top=e.top+e.height+4;
			button.width=e.width;
			elements~=button;
		}else elements~=e;
	}
	addForm("tpog",*graphics.header,elements);
	auto entry=findElement("ipct","__pi"); // (TCP/IP: the address)
	entry.id=entry.mouseover=resolutionEntryId;
	entry.left=left;
	entry.top=8;
	entry.width=width-2*left-24; // (as the original's entry boxes: their ends are drawn outside)
	auto help=findElement("ipct","__PI");
	help.id=help.text=resolutionHelpId;
	help.left=left;
	help.top=36;
	help.width=width-2*left;
	auto ok=findElement("ipct","nioj");
	ok.id=resolutionOkId;
	ok.text=findElement("oggi","koog").text;
	ok.mouseover="\0\0\0\0";
	ok.left=(width-to!int(ok.width))/2-8;
	ok.top=64;
	auto cancel=findElement("ipct","lcnc");
	cancel.left=ok.left;
	cancel.top=ok.top+buttonHeight;
	FormHeader header=*forms["ipct"].header;
	header.title=resolutionFormTag;
	header.width=width;
	header.height=cancel.top+72;
	header.default_=resolutionOkId;
	header.escape="lcnc";
	addForm(resolutionFormTag,header,[entry,help,ok,cancel]);
}

// adds their texts in the current language (whenever the texts have been loaded, see nttData.loadLanguage)
void addEngineOptionsTexts(){
	addText(engineOptionsTitleTag,"Engine Options");
	foreach(ref option;engineOptions){
		addText(option.id,option.label);
		addMouseoverText(option.id,option.help);
	}
	addText(resolutionFormTag,"Edit Resolutions");
	addMouseoverText(resolutionFormTag,"Changes the list of resolutions (--resolution-options).");
	addText(resolutionHelpId,"Separated by commas, e.g. 1280x720,1920x1080");
	addMouseoverText(resolutionEntryId,"The resolutions to choose from (--resolution-options).");
}

// adds the forms of the Engine Options to the forms of the WADs (after initNTTData has loaded them)
void addEngineOptionsForms(){
	if("stpo" !in forms||"tpoc" !in forms||"tpog" !in forms||"pogi" !in forms||"oggi" !in forms) return; // (no menus)
	// subform of the main menu's Options (as Other Options)
	FormHeader header=*forms["tpoc"].header;
	header.title=engineOptionsTitleTag;
	addForm(engineOptionsFormTag,header,engineOptionElements(8));
	// opts: button below the original's buttons (in the free space above Defaults) and the subform
	auto options=forms["stpo"];
	auto elements=options.elements.dup;
	auto button=findElement("stpo","tpmc"); // (System Information)
	button.id=engineOptionsFormTag;
	button.text=button.mouseover=engineOptionsTitleTag;
	button.top+=32;
	auto subform=findElement("stpo","TPMC");
	subform.id=engineOptionsSubformId;
	subform.pictureOrForm=engineOptionsFormTag;
	// (the buttons before the subforms, as the original)
	size_t firstSubform=elements.length;
	foreach(i,ref e;elements) if(e.type==ElementType.form){ firstSubform=i; break; }
	elements=elements[0..firstSubform]~button~elements[firstSubform..$]~subform;
	addForm("stpo",*options.header,elements);
	// in the game: a form as Graphics Options (iggo) with OK, opened by a button of igop above the original's buttons
	FormHeader gameHeader=*forms["oggi"].header;
	gameHeader.title=engineOptionsTitleTag;
	gameHeader.height=480;
	gameHeader.default_=gameHeader.escape=gameEngineOptionsOkId;
	auto gameElements=engineOptionElements(8);
	auto ok=findElement("oggi","koog");
	ok.id=gameEngineOptionsOkId;
	ok.top=engineOkTop;
	gameElements~=ok;
	addForm(gameEngineOptionsFormTag,gameHeader,gameElements);
	auto gameOptions=forms["pogi"];
	auto gameOptionsElements=gameOptions.elements.dup;
	auto gameButton=findElement("pogi","pogi"); // (Graphics Options)
	gameButton.id=gameEngineOptionsFormTag;
	gameButton.text=gameButton.mouseover=engineOptionsTitleTag;
	gameButton.top=208;
	size_t firstButton=gameOptionsElements.length; // (before the original's buttons)
	foreach(i,ref e;gameOptionsElements) if(e.type==ElementType.button){ firstButton=i; break; }
	gameOptionsElements=gameOptionsElements[0..firstButton]~gameButton~gameOptionsElements[firstButton..$];
	addForm("pogi",*gameOptions.header,gameOptionsElements);
	addResolutionForm();
}
