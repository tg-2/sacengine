import std.exception, std.algorithm, std.conv: to, text;
import std.range: iota,chain;
import dlib.math;
import util;
import form,txtr,sacfont,nttData;
import menulogo: MenuLogo;


enum FormTexture{
	formBackground,
	formBorder,
	formTitlebar,
	formPart1,
	formPart2,
	formPart3,
	formPart4,
	formPart5,
	formPart6,
	blueButtonBackground,
	buttonBackground,
	entryboxBackground,
	textboxBackground,
	textboxBorder,
	sliderBackground,
	progressbar,
}

struct SacFormPart(B){
	B.Mesh2D[2] mesh; // [inactive, active]
	B.Texture texture;

	this(B.Mesh2D mesh,FormTexture texture){
		this(mesh,mesh,texture);
	}
	this(B.Mesh2D inactiveMesh,B.Mesh2D activeMesh,FormTexture texture){
		this(inactiveMesh,activeMesh,SacForm!B.getTexture(texture));
	}
	this(B.Mesh2D mesh,B.Texture texture){
		this(mesh,mesh,texture);
	}
	this(B.Mesh2D inactiveMesh,B.Mesh2D activeMesh,B.Texture texture){
		this.mesh=[inactiveMesh,activeMesh];
		this.texture=texture;
	}
}


// half a texel cut from the texture rectangles of the form parts at both sides, so that they do not pick up the neighboring
// texels when the forms are drawn scaled with linear filtering; 0 when the forms are drawn pixel-perfectly at their native
// size into a texture (Options.pixelPerfectForms; when it changes, the forms are made again, see SacForm.rebuildAll)
float formTexelInset=0.0f;

enum FormFont{
	standard,
	smallTitle,
	largeTitle,
	largerText, // (text elements with ElementFlags.largerText, e.g. player names in the loading and synchronization forms)
}

FormFont titleFont(bool isLarge){
	return isLarge?FormFont.largeTitle:FormFont.smallTitle;}

FontType formFontType(FormFont which){
	final switch(which) with(FormFont){
		case standard: return FontType.fnwt;
		case smallTitle: return FontType.fn08;
		case largeTitle: return FontType.fn12;
		case largerText: return FontType.ft12; // (the fourth form font; 0x800 is fn12 for the map description in the original)
	}
}
FontType titleFontType(bool isLarge){
	return formFontType(titleFont(isLarge));
}

SacFont!B formSacFont(B)(FormFont which){
	return SacFont!B.get(formFontType(which));
}
SacFont!B titleSacFont(B)(bool isLarge){
	return SacFont!B.get(titleFontType(isLarge));
}

struct SacFormText{
	string text;
	Vector2f position;
	FormFont font;
	bool centerX,centerY;
}

string formTextFromTag(char[4] tag){
	if(tag=="\0\0\0\0") return null;
	return formTexts.get(tag,"");
}

string mouseoverTextFromTag(char[4] tag){
	if(tag=="\0\0\0\0") return null;
	return mouseoverTexts.get(tag,formTexts.get(tag,""));
}

struct SubSacForm(B){
	Vector2f offset;
	SacForm!B form;
}

struct SacFormElement(B){
	ElementType type;
	char[4] id;
	Vector2f offset;
	Vector2f size;
	SacFormPart!B[] parts;
	SacFormText[] texts;
	string mouseoverText;
	int formIndex=-1;
	SubSacForm!B[] subForms;
	// slider, textbox with a scrollbar: the knob (part knobPart, knobSize square) is at knobOffset at the start of its track and moves
	// by up to knobTrack (slider: to the right, scrollbar: down, its arrows are directly before and after the track)
	// as the element's knobPosition goes from 0 to 1
	int knobPart=-1;
	Vector2f knobOffset;
	enum knobSize=16.0f;
	Vector2f knobTrack=Vector2f(0.0f,0.0f);
	bool menuLogo=false; // canvas with the waving logo of the main menu (menulogo.d), its mesh is updated when drawn
}


B.Mesh2D makeQuad(B)(Vector2f offset,Vector2f size,Vector2f texOffset,Vector2f texSize,bool flippedX,bool flippedY,bool swapCoords=false){
	auto mesh=B.makeMesh2D(4,2);
	mesh.vertices[0]=Vector2f(offset.x,offset.y+size.y);
	mesh.vertices[1]=Vector2f(offset.x,offset.y);
	mesh.vertices[2]=Vector2f(offset.x+size.x,offset.y);
	mesh.vertices[3]=Vector2f(offset.x+size.x,offset.y+size.y,0.0f);
	mesh.texcoords[0]=Vector2f(flippedX?texSize.x:0.0f, flippedY?0.0f:texSize.y);
	mesh.texcoords[1]=Vector2f(flippedX?texSize.x:0.0f, flippedY?texSize.y:0.0f);
	mesh.texcoords[2]=Vector2f(flippedX?0.0f:texSize.x, flippedY?texSize.y:0.0f);
	mesh.texcoords[3]=Vector2f(flippedX?0.0f:texSize.x, flippedY?0.0f:texSize.y);
	if(swapCoords) foreach(ref coord;mesh.texcoords) swap(coord.x,coord.y);
	foreach(ref coord;mesh.texcoords) coord+=texOffset;
	mesh.indices[0]=[0,2,1];
	mesh.indices[1]=[0,3,2];
	B.finalizeMesh2D(mesh);
	return mesh;
}

auto makeForm(B)(Vector2f offset,char[4] id,Vector2f size,string title,bool largeTitle,bool background,bool border){
	SacFormPart!B[] parts;
	auto backOffset=offset;
	auto backSize=size;
	if(title){
		backOffset.y+=16;
		backSize.y-=16;
	}
	if(border){
		backOffset+=Vector2f(8.0f,8.0f);
		backSize-=Vector2f(16.0f,16.0f);
	}
	if(background){
		auto back=makeQuad!B(backOffset,backSize,Vector2f(0.0f,0.0f),(1.0f/32.0f)*backSize,false,false);
		parts~=SacFormPart!B(back,FormTexture.formBackground);
	}

	if(border){
		auto cornerOffset=offset;
		auto topCornerOffset=cornerOffset;
		if(title) topCornerOffset.y+=16;

		auto cornerSize=Vector2f(32.0f,32.0f);
		auto cornerTexOffInactive=Vector2f(formTexelInset/64.0f,formTexelInset/64.0f);
		auto cornerTexOffActive=Vector2f(0.5f+formTexelInset/64.0f,formTexelInset/64.0f);
		auto cornerTexSize=Vector2f(0.5f-2.0f*formTexelInset/64.0f,0.5f-2.0f*formTexelInset/64.0f);


		auto outerEdgeSize=Vector2f(16.0f,16.0f);
		auto outerEdgeTexOff=Vector2f(formTexelInset/32.0f,0.5f+(formTexelInset/32.0f));
		auto outerEdgeTexSize=Vector2f(0.5f-2.0f*formTexelInset/32.0f,0.5f-2.0f*formTexelInset/32.0f);

		auto innerEdgeSize=Vector2f(16.0f,16.0f);
		auto innerEdgeTexOff=Vector2f(0.5f+formTexelInset/32.0f,0.5f+(formTexelInset/32.0f));
		auto innerEdgeTexSize=Vector2f(0.5f-2.0f*formTexelInset/32.0f,0.5f-2.0f*formTexelInset/32.0f);

		auto horizontalBorderSize=Vector2f(size.x-2.0f*(cornerSize.x+outerEdgeSize.x+innerEdgeSize.x),16.0f);
		auto verticalBorderSize=Vector2f(16.0f,size.y-2.0f*(cornerSize.y+outerEdgeSize.y+innerEdgeSize.y));
		if(title) verticalBorderSize.y-=16.0f;

		if(horizontalBorderSize.x>0.0f){
			auto horizontalBorderTexOff=(1.0f/16.0f)*Vector2f(formTexelInset,formTexelInset);
			auto horizontalBorderTexSize=(1.0f/16.0f)*(horizontalBorderSize-2.0f*formTexelInset*Vector2f(1.0f,1.0f));

			auto topBorder=makeQuad!B(topCornerOffset+Vector2f(cornerSize.x+outerEdgeSize.x+innerEdgeSize.x,0.0f),horizontalBorderSize,horizontalBorderTexOff,horizontalBorderTexSize,false,true);
			parts~=SacFormPart!B(topBorder,FormTexture.formBorder);

			auto bottomBorder=makeQuad!B(cornerOffset+Vector2f(cornerSize.x+outerEdgeSize.x+innerEdgeSize.x,size.y-horizontalBorderSize.y),horizontalBorderSize,horizontalBorderTexOff,horizontalBorderTexSize,false,false);
			parts~=SacFormPart!B(bottomBorder,FormTexture.formBorder);
		}

		if(verticalBorderSize.y>0.0f){
			auto verticalBorderTexOff=(1.0f/16.0f)*Vector2f(formTexelInset,formTexelInset);
			auto verticalBorderTexSize=(1.0f/16.0f)*(verticalBorderSize-2.0f*formTexelInset*Vector2f(1.0f,1.0f));

			auto leftBorder=makeQuad!B(topCornerOffset+Vector2f(0.0f,cornerSize.y+outerEdgeSize.y+innerEdgeSize.y),verticalBorderSize,verticalBorderTexOff,verticalBorderTexSize,true,false,true);
			parts~=SacFormPart!B(leftBorder,FormTexture.formBorder);

			auto rightBorder=makeQuad!B(topCornerOffset+Vector2f(size.x-verticalBorderSize.x,cornerSize.y+outerEdgeSize.y+innerEdgeSize.y),verticalBorderSize,verticalBorderTexOff,verticalBorderTexSize,false,false,true);
			parts~=SacFormPart!B(rightBorder,FormTexture.formBorder);
		}

		auto leftTopInnerEdge=makeQuad!B(topCornerOffset+Vector2f(0.0f,cornerSize.y+outerEdgeSize.y),outerEdgeSize,innerEdgeTexOff,innerEdgeTexSize,false,false);
		parts~=SacFormPart!B(leftTopInnerEdge,FormTexture.formPart2);
		auto leftTopOuterEdge=makeQuad!B(topCornerOffset+Vector2f(0.0f,cornerSize.y),outerEdgeSize,outerEdgeTexOff,outerEdgeTexSize,false,false);
		parts~=SacFormPart!B(leftTopOuterEdge,FormTexture.formPart2);
		auto topLeftInnerEdge=makeQuad!B(topCornerOffset+Vector2f(cornerSize.x+outerEdgeSize.x,0.0f),outerEdgeSize,innerEdgeTexOff,innerEdgeTexSize,false,false,true);
		parts~=SacFormPart!B(topLeftInnerEdge,FormTexture.formPart2);
		auto topLeftOuterEdge=makeQuad!B(topCornerOffset+Vector2f(cornerSize.x,0.0f),outerEdgeSize,outerEdgeTexOff,outerEdgeTexSize,false,false,true);
		parts~=SacFormPart!B(topLeftOuterEdge,FormTexture.formPart2);
		auto rightTopInnerEdge=makeQuad!B(topCornerOffset+Vector2f(size.x-outerEdgeSize.x,cornerSize.y+outerEdgeSize.y),outerEdgeSize,innerEdgeTexOff,innerEdgeTexSize,true,false);
		parts~=SacFormPart!B(rightTopInnerEdge,FormTexture.formPart2);
		auto rightTopOuterEdge=makeQuad!B(topCornerOffset+Vector2f(size.x-outerEdgeSize.x,cornerSize.y),outerEdgeSize,outerEdgeTexOff,outerEdgeTexSize,true,false);
		parts~=SacFormPart!B(rightTopOuterEdge,FormTexture.formPart2);
		auto topRightInnerEdge=makeQuad!B(topCornerOffset+Vector2f(size.x-cornerSize.x-outerEdgeSize.x-innerEdgeSize.x,0.0f),outerEdgeSize,innerEdgeTexOff,innerEdgeTexSize,true,false,true);
		parts~=SacFormPart!B(topRightInnerEdge,FormTexture.formPart2);
		auto topRightOuterEdge=makeQuad!B(topCornerOffset+Vector2f(size.x-cornerSize.x-outerEdgeSize.x,0.0f),outerEdgeSize,outerEdgeTexOff,outerEdgeTexSize,true,false,true);
		parts~=SacFormPart!B(topRightOuterEdge,FormTexture.formPart2);
		auto leftBottomInnerEdge=makeQuad!B(cornerOffset+Vector2f(0.0f,size.y-cornerSize.y-outerEdgeSize.y-innerEdgeSize.y),outerEdgeSize,innerEdgeTexOff,innerEdgeTexSize,false,true);
		parts~=SacFormPart!B(leftBottomInnerEdge,FormTexture.formPart2);
		auto leftBottomOuterEdge=makeQuad!B(cornerOffset+Vector2f(0.0f,size.y-cornerSize.y-outerEdgeSize.y),outerEdgeSize,outerEdgeTexOff,outerEdgeTexSize,false,true);
		parts~=SacFormPart!B(leftBottomOuterEdge,FormTexture.formPart2);
		auto bottomLeftInnerEdge=makeQuad!B(cornerOffset+Vector2f(cornerSize.x+outerEdgeSize.x,size.y-innerEdgeSize.y),outerEdgeSize,innerEdgeTexOff,innerEdgeTexSize,false,true,true);
		parts~=SacFormPart!B(bottomLeftInnerEdge,FormTexture.formPart2);
		auto bottomLeftOuterEdge=makeQuad!B(cornerOffset+Vector2f(cornerSize.x,size.y-outerEdgeSize.y),outerEdgeSize,outerEdgeTexOff,outerEdgeTexSize,false,true,true);
		parts~=SacFormPart!B(bottomLeftOuterEdge,FormTexture.formPart2);
		auto rightBottomInnerEdge=makeQuad!B(cornerOffset+Vector2f(size.x-outerEdgeSize.x,size.y-cornerSize.x-outerEdgeSize.x-innerEdgeSize.y),outerEdgeSize,innerEdgeTexOff,innerEdgeTexSize,true,true);
		parts~=SacFormPart!B(rightBottomInnerEdge,FormTexture.formPart2);
		auto rightBottomOuterEdge=makeQuad!B(cornerOffset+Vector2f(size.x-outerEdgeSize.x,size.y-cornerSize.y-outerEdgeSize.y),outerEdgeSize,outerEdgeTexOff,outerEdgeTexSize,true,true);
		parts~=SacFormPart!B(rightBottomOuterEdge,FormTexture.formPart2);
		auto bottomRightInnerEdge=makeQuad!B(cornerOffset+Vector2f(size.x-cornerSize.x-outerEdgeSize.x-innerEdgeSize.x,size.y-innerEdgeSize.y),outerEdgeSize,innerEdgeTexOff,innerEdgeTexSize,true,true,true);
		parts~=SacFormPart!B(bottomRightInnerEdge,FormTexture.formPart2);
		auto bottomRightOuterEdge=makeQuad!B(cornerOffset+Vector2f(size.x-cornerSize.x-outerEdgeSize.y,size.y-outerEdgeSize.y),outerEdgeSize,outerEdgeTexOff,outerEdgeTexSize,true,true,true);
		parts~=SacFormPart!B(bottomRightOuterEdge,FormTexture.formPart2);

		auto topLeftInactive=makeQuad!B(topCornerOffset,cornerSize,cornerTexOffInactive,cornerTexSize,false,false);
		auto topLeftActive=makeQuad!B(topCornerOffset,cornerSize,cornerTexOffActive,cornerTexSize,false,false);
		parts~=SacFormPart!B(topLeftInactive,topLeftActive,FormTexture.formPart1);

		auto topRightInactive=makeQuad!B(topCornerOffset+Vector2f(size.x-cornerSize.x,0.0f),cornerSize,cornerTexOffInactive,cornerTexSize,true,false);
		auto topRightActive=makeQuad!B(topCornerOffset+Vector2f(size.x-cornerSize.x,0.0f),cornerSize,cornerTexOffActive,cornerTexSize,true,false);
		parts~=SacFormPart!B(topRightInactive,topRightActive,FormTexture.formPart1);

		auto bottomLeftInactive=makeQuad!B(cornerOffset+Vector2f(0.0f,size.y-cornerSize.y),cornerSize,cornerTexOffInactive,cornerTexSize,false,true);
		auto bottomLeftActive=makeQuad!B(cornerOffset+Vector2f(0.0f,size.y-cornerSize.y),cornerSize,cornerTexOffActive,cornerTexSize,false,true);
		parts~=SacFormPart!B(bottomLeftInactive,bottomLeftActive,FormTexture.formPart1);

		auto bottomRightInactive=makeQuad!B(cornerOffset+Vector2f(size.x-cornerSize.x,size.y-cornerSize.y),cornerSize,cornerTexOffInactive,cornerTexSize,true,true);
		auto bottomRightActive=makeQuad!B(cornerOffset+Vector2f(size.x-cornerSize.x,size.y-cornerSize.y),cornerSize,cornerTexOffActive,cornerTexSize,true,true);
		parts~=SacFormPart!B(bottomRightInactive,bottomRightActive,FormTexture.formPart1);
	}
	SacFormText[] texts;
	if(title){
		auto titleOffset=offset;
		auto cornerSize=Vector2f(32.0f,32.0f);
		auto cornerTexOffInactive=Vector2f((formTexelInset/64.0f),0.5f+(formTexelInset/64.0f));
		auto cornerTexOffActive=Vector2f(0.5f+(formTexelInset/64.0f),0.5f+(formTexelInset/64.0f));
		auto cornerTexSize=Vector2f(0.5f-2.0f*formTexelInset/64.0f,0.5f-2.0f*formTexelInset/64.0f);

		auto cornerLeftInactive=makeQuad!B(titleOffset,cornerSize,cornerTexOffInactive,cornerTexSize,false,false);
		auto cornerLeftActive=makeQuad!B(titleOffset,cornerSize,cornerTexOffActive,cornerTexSize,false,false);
		parts~=SacFormPart!B(cornerLeftInactive,cornerLeftActive,FormTexture.formPart1);

		auto cornerRightInactive=makeQuad!B(titleOffset+Vector2f(size.x-cornerSize.x,0.0f),cornerSize,cornerTexOffInactive,cornerTexSize,true,false);
		auto cornerRightActive=makeQuad!B(titleOffset+Vector2f(size.x-cornerSize.x,0.0f),cornerSize,cornerTexOffActive,cornerTexSize,true,false);
		parts~=SacFormPart!B(cornerRightInactive,cornerRightActive,FormTexture.formPart1);

		auto titlebarSize=Vector2f(size.x-2.0f*cornerSize.x,32.0f);
		auto titlebarTexOff=(1.0f/32.0f)*Vector2f(formTexelInset,formTexelInset);
		auto titlebarTexSize=(1.0f/32.0f)*(titlebarSize-2.0f*formTexelInset*Vector2f(1.0f,1.0f));
		auto titlebar=makeQuad!B(titleOffset+Vector2f(cornerSize.x,0.0f),titlebarSize,titlebarTexOff,titlebarTexSize,false,false);
		parts~=SacFormPart!B(titlebar,FormTexture.formTitlebar);

		auto font=titleSacFont!B(largeTitle);
		auto settings=FormatSettings();
		auto titleSize=font.getSize(title,settings);
		auto position=titleOffset+Vector2f(0.5f*(size.x-titleSize.x),7);
		texts~=SacFormText(title,position,titleFont(largeTitle),true);
	}
	string mouseoverText=null;
	int formIndex=-1;
	return SacFormElement!B(ElementType.form,id,offset,size,parts,texts,mouseoverText,formIndex);
}

auto makeBasicElement(B)(ElementType type,Vector2f offset,char[4] id,Vector2f size,string text,bool largeText,string mouseoverText,int formIndex)in{
	assert(type==ElementType.button||type==ElementType.entrybox||type==ElementType.checkbox||type==ElementType.slider||type==ElementType.dropdown);
}do{
	SacFormPart!B[] parts;
	int knobPart=-1;
	Vector2f knobOffset;
	Vector2f knobTrack=Vector2f(0.0f,0.0f);
	auto cornerSize=Vector2f(16.0f,size.y);
	auto cornerTexOffInactive=Vector2f(formTexelInset/32.0f,formTexelInset/32.0f);
	auto cornerTexOffActive=Vector2f(0.5f+formTexelInset/32.0f,formTexelInset/32.0f);
	auto cornerTexSize=Vector2f(0.5f-2.0f*formTexelInset/32.0f,0.5f-2.0f*formTexelInset/32.0f);

	auto cornerTexture=type==ElementType.slider?FormTexture.formPart5:FormTexture.formPart2;

	auto cornerLeftInactive=makeQuad!B(offset,cornerSize,cornerTexOffInactive,cornerTexSize,false,false);
	auto cornerLeftActive=makeQuad!B(offset,cornerSize,cornerTexOffActive,cornerTexSize,false,false);
	parts~=SacFormPart!B(cornerLeftInactive,cornerLeftActive,cornerTexture);

	auto cornerRightInactive=makeQuad!B(offset+Vector2f(size.x-cornerSize.x,0.0f),cornerSize,cornerTexOffInactive,cornerTexSize,true,false);
	auto cornerRightActive=makeQuad!B(offset+Vector2f(size.x-cornerSize.x,0.0f),cornerSize,cornerTexOffActive,cornerTexSize,true,false);
	parts~=SacFormPart!B(cornerRightInactive,cornerRightActive,cornerTexture);

	auto barOffset=offset;
	auto barSize=Vector2f(size.x-2.0f*cornerSize.x,size.y);
	auto checkSize=Vector2f(16.0f,size.y);

	if(type==ElementType.checkbox){
		barOffset.x+=checkSize.x;
		barSize.x-=checkSize.x;
	}else if(type==ElementType.dropdown){
		barSize.x-=cornerSize.x;
	}

	auto barTexOff=(1.0f/16.0f)*Vector2f(formTexelInset,formTexelInset);
	auto barTexSize=(1.0f/16.0f)*(barSize-2.0f*formTexelInset*Vector2f(1.0f,1.0f));
	auto barTexture=type==ElementType.entrybox||type==ElementType.dropdown?FormTexture.entryboxBackground:type==ElementType.slider?FormTexture.sliderBackground:FormTexture.buttonBackground;
	auto bar=makeQuad!B(barOffset+Vector2f(cornerSize.x,0.0f),barSize,barTexOff,barTexSize,false,false);
	parts~=SacFormPart!B(bar,barTexture);

	if(type==ElementType.checkbox){
		auto checkOffset=offset+Vector2f(cornerSize.x,0.0f);
		auto checkTexOffInactive=Vector2f(formTexelInset/32.0f,formTexelInset/32.0f);
		auto checkTexOffActive=Vector2f(0.5f+formTexelInset/32.0f,formTexelInset/32.0f);
		auto checkTexSize=Vector2f(0.5f-2.0f*formTexelInset/32.0f,0.5f-2.0f*formTexelInset/32.0f);

		auto checkInactive=makeQuad!B(checkOffset,checkSize,checkTexOffInactive,checkTexSize,false,false);
		auto checkActive=makeQuad!B(checkOffset,checkSize,checkTexOffActive,checkTexSize,false,false);
		parts~=SacFormPart!B(checkInactive,checkActive,FormTexture.formPart4);
	}else if(type==ElementType.slider){
		auto sliderOffset=offset+Vector2f(cornerSize.x,0.0f);
		auto sliderSize=Vector2f(16.0f,16.0f);
		auto sliderTexOff=Vector2f(formTexelInset/32.0f,0.5f+formTexelInset/32.0f);
		auto sliderTexSize=Vector2f(0.5f-2.0f*formTexelInset/32.0f,0.5f-2.0f*formTexelInset/32.0f);

		auto slider=makeQuad!B(sliderOffset,sliderSize,sliderTexOff,sliderTexSize,false,false);
		knobPart=to!int(parts.length);
		knobOffset=sliderOffset;
		knobTrack=Vector2f(max(0.0f,barSize.x-sliderSize.x),0.0f); // (the knob moves along the bar)
		parts~=SacFormPart!B(slider,FormTexture.formPart5);
	}else if(type==ElementType.dropdown){
		auto arrowOffset=offset+Vector2f(size.x-2*cornerSize.x,0.0f);

		auto arrowInactive=makeQuad!B(arrowOffset,cornerSize,cornerTexOffInactive,cornerTexSize,true,true,true);
		auto arrowActive=makeQuad!B(arrowOffset,cornerSize,cornerTexOffActive,cornerTexSize,true,true,true);
		parts~=SacFormPart!B(arrowInactive,arrowActive,FormTexture.formPart5);
	}

	SacFormText[] texts;
	if(type!=ElementType.entrybox&&type!=ElementType.slider){
		auto font=titleSacFont!B(largeText);
		Vector2f position;
		if(type!=ElementType.checkbox){
			auto settings=FormatSettings();
			auto textSize=font.getSize(text,settings);
			position=offset+Vector2f(0.5f*(size.x-textSize.x),1.0f);
		}else{
			position=offset+Vector2f(cornerSize.x+checkSize.x+4.0f,1.0f);
		}
		texts~=SacFormText(text,position,titleFont(largeText),type!=ElementType.checkbox);
	}
	auto element=SacFormElement!B(type,id,offset,size,parts,texts,mouseoverText,formIndex);
	element.knobPart=knobPart;
	element.knobOffset=knobOffset;
	element.knobTrack=knobTrack;
	return element;
}

auto makeButton(B)(Vector2f offset,char[4] id,Vector2f size,string text,bool largeText,string mouseoverText,int formIndex){
	return makeBasicElement!B(ElementType.button,offset,id,size,text,largeText,mouseoverText,formIndex);
}
enum bigButtonHeight=24.0f;
// big button (ElementFlags.bigButton, main menu), as drawn by the original:
// caps of 24x32 at both ends (top half of FMp6: left quarter inactive, right quarter active; the right cap mirrored),
// the 32 high caps reach 8 below the 24 high button,
// between them the bar FBbb, 24 high, one texture width per 24 units horizontally and the top 24 rows of the texture
auto makeBigButton(B)(Vector2f offset,char[4] id,Vector2f size,string text,bool largeText,string mouseoverText,int formIndex){
	SacFormPart!B[] parts;
	auto capSize=Vector2f(24.0f,32.0f);
	auto capTexOffInactive=Vector2f(formTexelInset/64.0f,formTexelInset/64.0f);
	auto capTexOffActive=Vector2f(0.5f+formTexelInset/64.0f,formTexelInset/64.0f);
	auto capTexSize=Vector2f(0.5f-2.0f*formTexelInset/64.0f,0.5f-2.0f*formTexelInset/64.0f);

	auto capLeftInactive=makeQuad!B(offset,capSize,capTexOffInactive,capTexSize,false,false);
	auto capLeftActive=makeQuad!B(offset,capSize,capTexOffActive,capTexSize,false,false);
	parts~=SacFormPart!B(capLeftInactive,capLeftActive,FormTexture.formPart6);

	auto capRightOffset=offset+Vector2f(size.x-capSize.x,0.0f);
	auto capRightInactive=makeQuad!B(capRightOffset,capSize,capTexOffInactive,capTexSize,true,false);
	auto capRightActive=makeQuad!B(capRightOffset,capSize,capTexOffActive,capTexSize,true,false);
	parts~=SacFormPart!B(capRightInactive,capRightActive,FormTexture.formPart6);

	auto barSize=Vector2f(size.x-2.0f*capSize.x,size.y);
	auto barTexOff=Vector2f(0.0f,formTexelInset/32.0f);
	auto barTexSize=Vector2f(barSize.x/24.0f,size.y/32.0f-2.0f*formTexelInset/32.0f);
	auto bar=makeQuad!B(offset+Vector2f(capSize.x,0.0f),barSize,barTexOff,barTexSize,false,false);
	parts~=SacFormPart!B(bar,FormTexture.blueButtonBackground);

	// the original centers the text between the caps (from 27 to the width minus 27) and vertically in the 24 high button,
	// i.e. centered on the button and 4 lower than in a 16 high button
	auto font=titleSacFont!B(largeText);
	auto textSize=font.getSize(text,FormatSettings());
	auto position=offset+Vector2f(0.5f*(size.x-textSize.x),1.0f+0.5f*(size.y-16.0f));
	SacFormText[] texts=[SacFormText(text,position,titleFont(largeText),true)];
	return SacFormElement!B(ElementType.button,id,offset,size,parts,texts,mouseoverText,formIndex);
}
auto makeEntrybox(B)(Vector2f offset,char[4] id,Vector2f size,string text,bool largeText,string mouseoverText,int formIndex){
	return makeBasicElement!B(ElementType.entrybox,offset,id,size,text,largeText,mouseoverText,formIndex);
}
auto makeCheckbox(B)(Vector2f offset,char[4] id,Vector2f size,string text,bool largeText,string mouseoverText,int formIndex){
	return makeBasicElement!B(ElementType.checkbox,offset,id,size,text,largeText,mouseoverText,formIndex);
}
auto makeSlider(B)(Vector2f offset,char[4] id,Vector2f size,string mouseoverText,int formIndex){
	return makeBasicElement!B(ElementType.slider,offset,id,size,null,false,mouseoverText,formIndex);
}
auto makeDropdown(B)(Vector2f offset,char[4] id,Vector2f size,string text,bool largeText,string mouseoverText,int formIndex){
	return makeBasicElement!B(ElementType.dropdown,offset,id,size,text,largeText,mouseoverText,formIndex);
}

auto makeSubSacForm(B)(Vector2f offset,char[4] id,Vector2f size,SacForm!B subForm,string mouseoverText,int formIndex){
	// TODO: does size matter?
	return SacFormElement!B(ElementType.form,id,offset,size,[],[],mouseoverText,formIndex,[SubSacForm!B(offset,subForm)]);
}

auto formPicturePath(Element element){
	auto tag=element.picture=="\0\0\0\0"?element.pictureOrForm:element.picture;
	return formIcons.get(tag,formTxtrs.get(tag,null));
}
auto makePicture(B)(Vector2f offset,char[4] id,Vector2f size,B.Texture texture,string mouseoverText,int formIndex){
	SacFormPart!B[] parts;
	auto picture=makeQuad!B(offset,size,Vector2f(0.0f,0.0f),Vector2f(1.0f,1.0f),false,false);
	parts~=SacFormPart!B(picture,texture);
	SacFormText[] texts;
	return SacFormElement!B(ElementType.picture,id,offset,size,parts,texts,mouseoverText,formIndex);
}

auto makeTextbox(B)(Vector2f offset,char[4] id,Vector2f size,string title,bool largeTitle,bool border,bool scrollbar,string mouseoverText,int formIndex){
	int knobPart=-1;
	Vector2f knobOffset;
	Vector2f knobTrack=Vector2f(0.0f,0.0f);
	SacFormPart!B[] parts;
	auto backOffset=offset;
	auto backSize=size;
	if(title){
		backOffset.y+=8.0f;
		backSize.y-=8.0f;
	}
	if(border){
		backOffset+=Vector2f(8.0f,8.0f);
		backSize-=Vector2f(16.0f,16.0f);
	}
	auto back=makeQuad!B(backOffset,backSize,Vector2f(0.0f,0.0f),(1.0f/32.0f)*backSize,false,false);
	parts~=SacFormPart!B(back,FormTexture.textboxBackground);

	if(border){
		auto cornerOffset=offset;
		auto topCornerOffset=cornerOffset;
		if(title) topCornerOffset.y+=8.0f;

		auto cornerSize=Vector2f(8.0f,8.0f);
		auto cornerTexOffInactive=Vector2f(formTexelInset/32.0f,0.5f+formTexelInset/32.0f);
		auto cornerTexOffActive=Vector2f(0.25f+formTexelInset/32.0f,0.5f+formTexelInset/32.0f);
		auto cornerTexSize=Vector2f(0.25f-2.0f*formTexelInset/32.0f,0.25f-2.0f*formTexelInset/32.0f);

		auto horizontalBorderSize=Vector2f(size.x-2.0f*cornerSize.x,8.0f);
		auto verticalBorderSize=Vector2f(8.0f,size.y-2.0f*cornerSize.y);
		if(title) verticalBorderSize.y-=8.0f;

		if(horizontalBorderSize.x>0.0f){
			auto horizontalBorderTexOff=(1.0f/8.0f)*Vector2f(formTexelInset,formTexelInset);
			auto horizontalBorderTexSize=(1.0f/8.0f)*(horizontalBorderSize-2.0f*formTexelInset*Vector2f(1.0f,1.0f));

			auto topBorder=makeQuad!B(topCornerOffset+Vector2f(cornerSize.x,0.0f),horizontalBorderSize,horizontalBorderTexOff,horizontalBorderTexSize,false,true);
			parts~=SacFormPart!B(topBorder,FormTexture.textboxBorder);

			auto bottomBorder=makeQuad!B(cornerOffset+Vector2f(cornerSize.x,size.y-horizontalBorderSize.y),horizontalBorderSize,horizontalBorderTexOff,horizontalBorderTexSize,false,false);
			parts~=SacFormPart!B(bottomBorder,FormTexture.textboxBorder);
		}

		if(verticalBorderSize.y>0.0f){
			auto verticalBorderTexOff=(1.0f/8.0f)*Vector2f(formTexelInset,formTexelInset);
			auto verticalBorderTexSize=(1.0f/8.0f)*(verticalBorderSize-2.0f*formTexelInset*Vector2f(1.0f,1.0f));

			auto leftBorder=makeQuad!B(topCornerOffset+Vector2f(0.0f,cornerSize.y),verticalBorderSize,verticalBorderTexOff,verticalBorderTexSize,true,false,true);
			parts~=SacFormPart!B(leftBorder,FormTexture.textboxBorder);

			auto rightBorder=makeQuad!B(topCornerOffset+Vector2f(size.x-verticalBorderSize.x,cornerSize.y),verticalBorderSize,verticalBorderTexOff,verticalBorderTexSize,false,false,true);
			parts~=SacFormPart!B(rightBorder,FormTexture.textboxBorder);
		}

		auto topLeftInactive=makeQuad!B(topCornerOffset,cornerSize,cornerTexOffInactive,cornerTexSize,false,true);
		auto topLeftActive=makeQuad!B(topCornerOffset,cornerSize,cornerTexOffActive,cornerTexSize,false,true);
		parts~=SacFormPart!B(topLeftInactive,topLeftActive,FormTexture.formPart3);

		auto topRightInactive=makeQuad!B(topCornerOffset+Vector2f(size.x-cornerSize.x,0.0f),cornerSize,cornerTexOffInactive,cornerTexSize,true,true);
		auto topRightActive=makeQuad!B(topCornerOffset+Vector2f(size.x-cornerSize.x,0.0f),cornerSize,cornerTexOffActive,cornerTexSize,true,true);
		parts~=SacFormPart!B(topRightInactive,topRightActive,FormTexture.formPart3);

		auto bottomLeftInactive=makeQuad!B(cornerOffset+Vector2f(0.0f,size.y-cornerSize.y),cornerSize,cornerTexOffInactive,cornerTexSize,false,false);
		auto bottomLeftActive=makeQuad!B(cornerOffset+Vector2f(0.0f,size.y-cornerSize.y),cornerSize,cornerTexOffActive,cornerTexSize,false,false);
		parts~=SacFormPart!B(bottomLeftInactive,bottomLeftActive,FormTexture.formPart3);

		auto bottomRightInactive=makeQuad!B(cornerOffset+Vector2f(size.x-cornerSize.x,size.y-cornerSize.y),cornerSize,cornerTexOffInactive,cornerTexSize,true,false);
		auto bottomRightActive=makeQuad!B(cornerOffset+Vector2f(size.x-cornerSize.x,size.y-cornerSize.y),cornerSize,cornerTexOffActive,cornerTexSize,true,false);
		parts~=SacFormPart!B(bottomRightInactive,bottomRightActive,FormTexture.formPart3);
	}
	if(scrollbar){
		auto arrowSize=Vector2f(16.0f,16.0f);
		auto arrowTexOffInactive=Vector2f(formTexelInset/32.0f,formTexelInset/32.0f);
		auto arrowTexOffActive=Vector2f(0.5f+formTexelInset/32.0f,formTexelInset/32.0f);
		auto arrowTexSize=Vector2f(0.5f-2.0f*formTexelInset/32.0f,0.5f-2.0f*formTexelInset/32.0f);

		auto scrollbarOffset=backOffset+Vector2f(backSize.x-arrowSize.x,0.0f);
		auto topArrowOffset=scrollbarOffset;
		auto bottomArrowOffset=topArrowOffset+Vector2f(0.0f,backSize.y-arrowSize.y);

		auto sliderBackgroundOffset=scrollbarOffset+Vector2f(0.0f,arrowSize.y);
		auto sliderBackgroundSize=Vector2f(16.0f,backSize.y-2.0f*arrowSize.y);
		auto sliderBackgroundTexOff=(1.0f/16.0f)*Vector2f(formTexelInset,formTexelInset);
		auto sliderBackgroundTexSize=(1.0f/16.0f)*(sliderBackgroundSize-2.0f*formTexelInset*Vector2f(1.0f,1.0f));

		auto sliderBackground=makeQuad!B(sliderBackgroundOffset,sliderBackgroundSize,sliderBackgroundTexOff,sliderBackgroundTexSize,true,false,true);
		parts~=SacFormPart!B(sliderBackground,FormTexture.sliderBackground);

		auto topArrowInactive=makeQuad!B(scrollbarOffset,arrowSize,arrowTexOffInactive,arrowTexSize,true,false,true);
		auto topArrowActive=makeQuad!B(scrollbarOffset,arrowSize,arrowTexOffActive,arrowTexSize,true,false,true);
		parts~=SacFormPart!B(topArrowInactive,topArrowActive,FormTexture.formPart5);

		auto bottomArrowInactive=makeQuad!B(bottomArrowOffset,arrowSize,arrowTexOffInactive,arrowTexSize,true,true,true);
		auto bottomArrowActive=makeQuad!B(bottomArrowOffset,arrowSize,arrowTexOffActive,arrowTexSize,true,true,true);
		parts~=SacFormPart!B(bottomArrowInactive,bottomArrowActive,FormTexture.formPart5);

		auto sliderOffset=scrollbarOffset+Vector2f(0.0f,arrowSize.y); // TODO: this should be moveable
		auto sliderSize=Vector2f(16.0f,16.0f);
		auto sliderTexOff=Vector2f(formTexelInset/32.0f,0.5f+formTexelInset/32.0f);
		auto sliderTexSize=Vector2f(0.5f-2.0f*formTexelInset/32.0f,0.5f-2.0f*formTexelInset/32.0f);
		auto slider=makeQuad!B(sliderOffset,sliderSize,sliderTexOff,sliderTexSize,true,false,true);
		knobPart=to!int(parts.length);
		knobOffset=sliderOffset;
		knobTrack=Vector2f(0.0f,max(0.0f,sliderBackgroundSize.y-sliderSize.y));
		parts~=SacFormPart!B(slider,FormTexture.formPart5);
	}
	SacFormText[] texts;
	if(title){
		auto titleOffset=offset;
		auto cornerSize=Vector2f(16.0f,16.0f);
		auto cornerTexOffInactive=Vector2f(formTexelInset/32.0f,formTexelInset/32.0f);
		auto cornerTexOffActive=Vector2f(0.5f+formTexelInset/32.0f,formTexelInset/32.0f);
		auto cornerTexSize=Vector2f(0.5f-2.0f*formTexelInset/32.0f,0.5f-2.0f*formTexelInset/32.0f);

		auto cornerLeftInactive=makeQuad!B(titleOffset,cornerSize,cornerTexOffInactive,cornerTexSize,false,false);
		auto cornerLeftActive=makeQuad!B(titleOffset,cornerSize,cornerTexOffActive,cornerTexSize,false,false);
		parts~=SacFormPart!B(cornerLeftInactive,cornerLeftActive,FormTexture.formPart3);

		auto cornerRightInactive=makeQuad!B(titleOffset+Vector2f(size.x-cornerSize.x,0.0f),cornerSize,cornerTexOffInactive,cornerTexSize,true,false);
		auto cornerRightActive=makeQuad!B(titleOffset+Vector2f(size.x-cornerSize.x,0.0f),cornerSize,cornerTexOffActive,cornerTexSize,true,false);
		parts~=SacFormPart!B(cornerRightInactive,cornerRightActive,FormTexture.formPart3);

		auto titlebarSize=Vector2f(size.x-2.0f*cornerSize.x,16.0f);
		auto titlebarTexOff=(1.0f/16.0f)*Vector2f(formTexelInset,formTexelInset);
		auto titlebarTexSize=(1.0f/16.0f)*(titlebarSize-2.0f*formTexelInset*Vector2f(1.0f,1.0f));
		auto titlebar=makeQuad!B(titleOffset+Vector2f(cornerSize.x,0.0f),titlebarSize,titlebarTexOff,titlebarTexSize,false,false);
		parts~=SacFormPart!B(titlebar,FormTexture.buttonBackground);

		auto font=titleSacFont!B(largeTitle);
		auto settings=FormatSettings();
		auto titleSize=font.getSize(title,settings);
		auto position=titleOffset+Vector2f(0.5f*(size.x-titleSize.x),1);
		texts~=SacFormText(title,position,titleFont(largeTitle),true);
	}

	auto element=SacFormElement!B(ElementType.textbox,id,offset,size,parts,texts,mouseoverText,formIndex);
	element.knobPart=knobPart;
	element.knobOffset=knobOffset;
	element.knobTrack=knobTrack;
	return element;
}

// as in the original: the frame of a text box (without its background), filled inside up to the progress
enum progressbarBorder=8.0f;
auto makeProgressbar(B)(Vector2f offset,char[4] id,Vector2f size,string mouseoverText,int formIndex){
	auto frame=makeTextbox!B(offset,id,size,null,false,true,false,mouseoverText,formIndex);
	SacFormPart!B[] parts=frame.parts[1..$]; // (the first part is the background)
	auto fillOffset=offset+Vector2f(progressbarBorder,progressbarBorder);
	auto fillSize=size-Vector2f(2.0f*progressbarBorder,2.0f*progressbarBorder);
	if(fillSize.x>0.0f&&fillSize.y>0.0f){
		auto fill=makeQuad!B(fillOffset,fillSize,Vector2f(0.0f,0.0f),Vector2f(fillSize.x/fillSize.y,1.0f),false,false); // (texture fills the height and repeats along the bar)
		parts~=SacFormPart!B(fill,FormTexture.progressbar);
	}
	SacFormText[] texts;
	return SacFormElement!B(ElementType.progressbar,id,offset,size,parts,texts,mouseoverText,formIndex);
}
bool hasProgressbarFill(B)(ref SacFormElement!B element){
	return element.size.x>2.0f*progressbarBorder&&element.size.y>2.0f*progressbarBorder;
}
// reveals the given fraction of the fill (last part): moves its right edge and texture coordinates, so the texture does not stretch
void setProgressbarMesh(B)(ref SacFormElement!B element,float progress)in{
	assert(element.type==ElementType.progressbar&&element.hasProgressbarFill);
}do{
	auto fillHeight=element.size.y-2.0f*progressbarBorder;
	auto width=progress*(element.size.x-2.0f*progressbarBorder);
	auto right=element.offset.x+progressbarBorder+width;
	auto mesh=element.parts[$-1].mesh[0];
	if(mesh.vertices[2].x==right) return;
	mesh.vertices[2].x=mesh.vertices[3].x=right;
	mesh.texcoords[2].x=mesh.texcoords[3].x=width/fillHeight;
	B.finalizeMesh2D(mesh); // (uploads the four vertices again into the same buffers)
}

enum menuLogoTexturePath="extracted/main/MAIN.WAD!/titl.FLDR/LOGO.TXTR";
// the waving logo of the main menu: one mesh with a quad per grid cell, the vertices are moved by setMenuLogoMesh
auto makeMenuLogo(B)(Vector2f offset,char[4] id,Vector2f size,string mouseoverText,int formIndex){
	static B.Texture texture;
	if(!texture) texture=B.makeInterfaceTexture(loadTXTR(menuLogoTexturePath));
	auto mesh=B.makeMesh2D(MenuLogo.numVertices,MenuLogo.numFaces);
	foreach(j;0..MenuLogo.numRows){
		foreach(i;0..MenuLogo.numColumns){
			auto q=MenuLogo.quadIndex(i,j);
			foreach(k;0..4){
				auto tc=MenuLogo.texcoord(i,j,k);
				mesh.texcoords[4*q+k]=Vector2f(tc[0],tc[1]);
			}
			// (corners 0: top left, 1: top right, 2: bottom left, 3: bottom right; same winding as makeQuad)
			mesh.indices[2*q]=[4*q+2,4*q+1,4*q];
			mesh.indices[2*q+1]=[4*q+2,4*q+3,4*q+1];
		}
	}
	SacFormPart!B[] parts=[SacFormPart!B(mesh,texture)];
	auto element=SacFormElement!B(ElementType.canvas,id,offset,size,parts,[],mouseoverText,formIndex);
	element.menuLogo=true;
	setMenuLogoMesh!B(element,null);
	return element;
}
// logo: null for the flat grid
void setMenuLogoMesh(B)(ref SacFormElement!B element,const(MenuLogo)* logo)in{
	assert(element.menuLogo);
}do{
	auto mesh=element.parts[0].mesh[0];
	auto cellSize=Vector2f(element.size.x/MenuLogo.numColumns,element.size.y/MenuLogo.numRows);
	foreach(j;0..MenuLogo.numRows){
		foreach(i;0..MenuLogo.numColumns){
			auto q=MenuLogo.quadIndex(i,j);
			foreach(k;0..4){
				int ci=i+(k&1), cj=j+(k>>1);
				auto y=element.offset.y+cj*cellSize.y+(logo&&logo.initialized?logo.offset(ci,cj):0.0f);
				mesh.vertices[4*q+k]=Vector2f(element.offset.x+ci*cellSize.x,y);
			}
		}
	}
	B.finalizeMesh2D(mesh); // (uploads the vertices again into the same buffers)
}

auto makeText(B)(Vector2f offset,char[4] id,Vector2f size,string text,FormFont formFont,bool centerX,bool centerY,string mouseoverText,int formIndex){
	SacFormPart!B[] parts;
	SacFormText[] texts;
	auto font=formSacFont!B(formFont);
	auto settings=FormatSettings();
	auto textSize=font.getSize(text,settings);
	auto textOffset=offset;
	if(centerX) textOffset.x=offset.x+0.5f*(size.x-textSize.x);
	textOffset.y=centerY?offset.y+0.5f*(size.y-textSize.y):offset.y+max(0.0f,size.y-textSize.y); // (otherwise at the bottom)
	texts~=SacFormText(text,textOffset,formFont,centerX,centerY); // TODO: this offset is not fully accurate, but it is not so clear why
	return SacFormElement!B(ElementType.text,id,offset,size,parts,texts,mouseoverText,formIndex);
}

auto makeSacFormElement(B)(Vector2f globalOffset,Vector2f backgroundSize,Element element,int formIndex){
	auto centerX=!!(element.flags&ElementFlags.centerHorizontally);
	auto centerY=!!(element.flags&ElementFlags.centerVertically);
	enum center=q{
		if(centerX) offset.x=0.5f*(backgroundSize.x-size.x);
		if(centerY) offset.y=0.5f*(backgroundSize.y-size.y);
	};
	switch(element.type) with(ElementType){
		case button:
			auto bigButton=!!(element.flags&ElementFlags.bigButton);
			auto offset=globalOffset+Vector2f(element.left,element.top);
			auto size=Vector2f(element.width,bigButton?bigButtonHeight:16.0f);
			mixin(center);
			auto text=formTextFromTag(element.text);
			auto largeText=!!(element.flags&ElementFlags.largeText);
			auto mouseoverText=mouseoverTextFromTag(element.mouseover);
			if(bigButton) return makeBigButton!B(offset,element.id,size,text,largeText,mouseoverText,formIndex);
			return makeButton!B(offset,element.id,size,text,largeText,mouseoverText,formIndex);
		case form:
			auto offset=globalOffset+Vector2f(element.left,element.top);
			auto size=Vector2f(element.width,element.height);
			mixin(center);
			auto form=SacForm!B.get(element.pictureOrForm);
			auto mouseoverText=mouseoverTextFromTag(element.mouseover);
			return makeSubSacForm!B(offset,element.id,size,form,mouseoverText,formIndex);
		case picture:
			auto offset=globalOffset+Vector2f(element.left,element.top);
			auto size=Vector2f(element.width,element.height);
			mixin(center);
			auto filename=formPicturePath(element);
			auto mouseoverText=mouseoverTextFromTag(element.mouseover);
			if(filename){
				auto texture=B.makeInterfaceTexture(loadTXTR(filename));
				return makePicture!B(offset,element.id,size,texture,mouseoverText,formIndex);
			}else{
				// TODO: fix
				auto texture=SacForm!B.getTexture(FormTexture.textboxBackground);
				return makePicture!B(offset,element.id,size,texture,mouseoverText,formIndex);
			}
		case slider:
			auto offset=globalOffset+Vector2f(element.left,element.top);
			auto size=Vector2f(element.width,element.height);
			mixin(center);
			auto mouseoverText=mouseoverTextFromTag(element.mouseover);
			return makeSlider!B(offset,element.id,size,mouseoverText,formIndex);
		case textbox:
			auto offset=globalOffset+Vector2f(element.left,element.top);
			auto size=Vector2f(element.width,element.height);
			mixin(center);
			auto title=formTextFromTag(element.text);
			auto largeTitle=!!(element.flags&ElementFlags.largeText);
			//auto border=!!(element.flags&ElementFlags.border);
			auto border=true;
			auto scrollbar=!(element.flags&ElementFlags.noScrollbar);
			auto mouseoverText=mouseoverTextFromTag(element.mouseover);
			return makeTextbox!B(offset,element.id,size,title,largeTitle,border,scrollbar,mouseoverText,formIndex);
		case entrybox:
			auto offset=globalOffset+Vector2f(element.left,element.top);
			auto size=Vector2f(element.width,16.0f);
			mixin(center);
			auto text=formTextFromTag(element.text);
			auto largeText=!!(element.flags&ElementFlags.largeText);
			auto mouseoverText=mouseoverTextFromTag(element.mouseover);
			return makeEntrybox!B(offset,element.id,size,text,largeText,mouseoverText,formIndex);
		case checkbox:
			auto offset=globalOffset+Vector2f(element.left,element.top);
			auto size=Vector2f(element.width,16.0f);
			mixin(center);
			auto text=formTextFromTag(element.text);
			auto largeText=!!(element.flags&ElementFlags.largeText);
			auto mouseoverText=mouseoverTextFromTag(element.mouseover);
			return makeCheckbox!B(offset,element.id,size,text,largeText,mouseoverText,formIndex);
		case text:
			import std.stdio;
			auto offset=globalOffset+Vector2f(element.left,element.top);
			auto size=Vector2f(element.width,element.height);
			mixin(center);
			auto text=formTextFromTag(element.text);
			//auto whiteText=!!(element.flags&ElementFlags.whiteText); // TODO: does this do anything for basic text?
			auto largerText=!!(element.flags&ElementFlags.largerText);
			auto largeText=!!(element.flags&ElementFlags.largeText);
			auto font=largeText?FormFont.largeTitle:largerText?FormFont.largerText:FormFont.standard;
			auto mouseoverText=mouseoverTextFromTag(element.mouseover);
			return makeText!B(offset,element.id,size,text,font,true,!(element.flags&ElementFlags.alignBottom),mouseoverText,formIndex);
		case dropdown:
			auto offset=globalOffset+Vector2f(element.left,element.top);
			auto size=Vector2f(element.width,16.0f);
			mixin(center);
			auto text=formTextFromTag(element.text);
			auto largeText=!!(element.flags&ElementFlags.largeText);
			auto mouseoverText=mouseoverTextFromTag(element.mouseover);
			return makeDropdown!B(offset,element.id,size,text,largeText,mouseoverText,formIndex);
		case canvas:
			auto offset=globalOffset+Vector2f(element.left,element.top);
			auto size=Vector2f(element.width,element.height);
			mixin(center);
			if(element.unknown19=="ogol") // drawn by the handler "logo" (main menu, form titl)
				return makeMenuLogo!B(offset,element.id,size,mouseoverTextFromTag(element.mouseover),formIndex);
			auto title=formTextFromTag(element.text);
			if(!title) title=""; // e.g., ziws
			auto largeTitle=!!(element.flags&ElementFlags.largeText);
			//auto border=!!(element.flags&ElementFlags.border);
			auto border=true;
			//auto scrollbar=!(element.flags&ElementFlags.noScrollbar);
			auto scrollbar=false;
			auto mouseoverText=mouseoverTextFromTag(element.mouseover);
			auto canvas=makeTextbox!B(offset,element.id,size,title,largeTitle,border,scrollbar,mouseoverText,formIndex);
			canvas.type=ElementType.canvas;
			return canvas;
		case progressbar:
			auto offset=globalOffset+Vector2f(element.left,element.top);
			auto size=Vector2f(element.width,element.height);
			mixin(center);
			auto mouseoverText=mouseoverTextFromTag(element.mouseover);
			return makeProgressbar!B(offset,element.id,size,mouseoverText,formIndex);
		default:
			enforce(0, "TODO");
			assert(0);
	}
	import std.stdio;
	writeln("TODO: ",element);
	return SacFormElement!B();
}

final class SacForm(B){
	static immutable string[] formTexturePaths=[
		FormTexture.formBackground: "extracted/interfac/ifac.WAD!/form.FLDR/FMbg.TXTR",
		FormTexture.formBorder: "extracted/interfac/ifac.WAD!/form.FLDR/FMbo.TXTR",
		FormTexture.formTitlebar: "extracted/interfac/ifac.WAD!/form.FLDR/FMtb.TXTR",
		FormTexture.formPart1: "extracted/interfac/ifac.WAD!/form.FLDR/FMp1.TXTR",
		FormTexture.formPart2: "extracted/interfac/ifac.WAD!/form.FLDR/FMp2.TXTR",
		FormTexture.formPart3: "extracted/interfac/ifac.WAD!/form.FLDR/FMp3.TXTR",
		FormTexture.formPart4: "extracted/interfac/ifac.WAD!/form.FLDR/FMp4.TXTR",
		FormTexture.formPart5: "extracted/interfac/ifac.WAD!/form.FLDR/FMp5.TXTR",
		FormTexture.formPart6: "extracted/interfac/ifac.WAD!/form.FLDR/FMp6.TXTR",
		FormTexture.blueButtonBackground: "extracted/interfac/ifac.WAD!/form.FLDR/FBbb.TXTR",
		FormTexture.buttonBackground: "extracted/interfac/ifac.WAD!/form.FLDR/FBbg.TXTR",
		FormTexture.entryboxBackground: "extracted/interfac/ifac.WAD!/form.FLDR/FEbg.TXTR",
		FormTexture.textboxBackground: "extracted/interfac/ifac.WAD!/form.FLDR/FLbg.TXTR",
		FormTexture.textboxBorder: "extracted/interfac/ifac.WAD!/form.FLDR/FLbo.TXTR",
		FormTexture.sliderBackground: "extracted/interfac/ifac.WAD!/form.FLDR/FSbg.TXTR",
		FormTexture.progressbar: "extracted/interfac/ifac.WAD!/form.FLDR/FMsb.TXTR",
	];
	static B.Texture[FormTexture.max+1] textures;
	static B.Texture getTexture(FormTexture formTexture){
		if(textures[formTexture]) return textures[formTexture];
		return textures[formTexture]=B.makeInterfaceTexture(loadTXTR(formTexturePaths[formTexture]),false);
	}

	char[4] tag;
	immutable(Form)* form;
	SacFormElement!B[] sacElements;

	uint width(){ return form.width; }
	uint height(){ return form.height; }

	char[4] default_(){ return form.default_; }
	char[4] escape(){ return form.escape; }

	string mouseoverText(){ return null; }
	bool returnIsOk(){ return tag=="thci"||tag=="thco"; } // TODO: is there some flag for this?

	bool isChatForm(){ return tag=="thci"||tag=="thco"; }

	private this(char[4] tag){
		this(tag,tag in forms);
	}
	private this(char[4] tag,immutable(Form)* form){
		this.tag=tag;
		this.form=form;
		enforce(!!form,text("form not found: '",tag[],"'"));
		build();
		allForms~=this;
	}
	// all forms made so far (cached or not), so that their meshes can be made again (rebuildAll)
	private static SacForm!B[] allForms;
	// the meshes of the elements (they depend on formTexelInset)
	private void build(){
		sacElements=[];
		auto title=!!(form.flags&FormFlags.title)?formTextFromTag(form.title):null;
		auto background=!!(form.flags&FormFlags.background1);
		auto border=!!(form.flags&FormFlags.border);
		auto offset=Vector2f(0.0f,0.0f);
		auto size=Vector2f(width,height);
		sacElements~=makeForm!B(offset,form.id,size,title,true,background,border);
		auto globalOffset=Vector2f(0.0f,0.0f);
		if(title) globalOffset.y+=16;
		if(border) globalOffset+=Vector2f(16.0f,16.0f);
		foreach(i,ref e;form.elements){
			sacElements~=makeSacFormElement!B(globalOffset,size,e,to!int(i));
		}
	}
	// formTexelInset changed (pixel-perfect forms switched in Engine Options): the meshes of all forms are made again, in place, so
	// that the form states that use them stay valid (the elements are the same; the old meshes belong to the asset manager)
	static void rebuildAll(){
		foreach(form;allForms.dup) form.build();
	}

	static SacForm!B[char[4]] sacForms;
	static SacForm!B get(char[4] tag){
		if(auto r=tag in sacForms) return *r;
		return sacForms[tag]=new SacForm!B(tag);
	}

	// copy of a form with a modified header and elements
	private static SacForm!B derived(char[4] tag,scope void delegate(ref FormHeader header,ref Element[] elements) modify){
		auto original=tag in forms;
		enforce(!!original,text("form not found: '",tag[],"'"));
		auto header=new FormHeader;
		*header=*original.header;
		auto elements=original.elements.dup;
		modify(*header,elements);
		header.numElements=to!ubyte(elements.length);
		auto form=cast(immutable(Form)*)new Form(header,elements);
		return new SacForm!B(tag,form);
	}

	// synchronization form (cnys) with room for numRows players: the original has four (two per line),
	// further lines are copies of the second line, and the form grows accordingly
	enum synchronizationRowsPerLine=2, synchronizationLineHeight=48;
	static char synchronizationRowDigit(int row){ return cast(char)(row<9?'1'+row:'A'+(row-9)); } // (first character of the element ids, e.g. "1man", "1grp")
	static int synchronizationRowIndex(char digit){ return '1'<=digit&&digit<='9'?digit-'1':'A'<=digit&&digit<='Z'?9+(digit-'A'):-1; }
	private static SacForm!B[int] synchronizationForms;
	static SacForm!B synchronization(int numRows){
		auto lines=max(2,(numRows+synchronizationRowsPerLine-1)/synchronizationRowsPerLine);
		if(auto r=lines in synchronizationForms) return *r;
		return synchronizationForms[lines]=derived("cnys",(ref FormHeader header,ref Element[] elements){
			auto original=elements.length;
			foreach(line;2..lines){
				foreach(i;0..original){
					auto row=synchronizationRowIndex(elements[i].id[0]);
					if(row/synchronizationRowsPerLine!=1) continue;
					auto copy=elements[i];
					copy.top+=(line-1)*synchronizationLineHeight;
					copy.id[0]=synchronizationRowDigit(line*synchronizationRowsPerLine+row%synchronizationRowsPerLine);
					elements~=copy;
				}
			}
			header.height+=(lines-2)*synchronizationLineHeight;
		});
	}

	// lobby (ybol) with numSlots slots: the original has room for five slots (stls), further slots are added below
	// and everything below the slots moves down accordingly
	enum lobbySlotsInOriginal=5, lobbySlotSpacing=58;
	static char lobbySlotDigit(int slot){ return synchronizationRowDigit(slot); } // (first character of the slot form ids, e.g. "1#PN")
	// picture with the number of a lobby slot ("\x01non": there is none, the number is drawn as text)
	static char[4] lobbySlotNumber(int slot){
		char[4] tag="1lsl";
		if(slot>=0 && slot<9) tag[0]=cast(char)('1'+slot);
		else if(slot>=9 && slot<32) tag[0]=cast(char)('A'+slot-9);
		else tag="\x01non";
		if(tag!="\x01non" && !SacFormPicture!B.get(tag)) tag="\x01non";
		return tag;
	}
	private static SacForm!B[int] lobbyForms;
	static SacForm!B lobby(int numSlots){
		numSlots=max(lobbySlotsInOriginal,min(numSlots,35));
		if(auto r=numSlots in lobbyForms) return *r;
		auto delta=(numSlots-lobbySlotsInOriginal)*lobbySlotSpacing;
		char[4] slotsTag=['\x01','s','t',cast(char)numSlots]; // (derived forms are registered under tags that do not occur in the game files)
		auto slots=derived("stls",(ref FormHeader header,ref Element[] elements){
			auto original=elements.length;
			foreach(slot;lobbySlotsInOriginal..numSlots){
				auto copy=elements[original-1];
				copy.top+=(slot-(lobbySlotsInOriginal-1))*lobbySlotSpacing;
				copy.id[0]=lobbySlotDigit(slot);
				elements~=copy;
			}
			header.height+=delta;
		});
		sacForms[slotsTag]=slots;
		return lobbyForms[numSlots]=derived("ybol",(ref FormHeader header,ref Element[] elements){
			foreach(ref e;elements){
				if(e.id=="stls"){
					e.pictureOrForm=slotsTag;
					e.height+=delta;
				}else if(e.id!="iPAM") e.top+=delta; // (chat and buttons)
			}
			header.height+=delta;
		});
	}

	// game settings (cgam) with a checkbox for the replays that a dedicated server saves (in the free place of the last row)
	private static SacForm!B internetGameSettingsForm;
	static SacForm!B internetGameSettings(){
		if(internetGameSettingsForm) return internetGameSettingsForm;
		return internetGameSettingsForm=derived("magc",(ref FormHeader header,ref Element[] elements){
			foreach(ref e;elements) if(e.id=="sbvr"){ // (below this one)
				auto copy=e;
				copy.id=copy.text="lpeR";
				copy.mouseover="hpeR";
				copy.top+=20;
				elements~=copy;
				break;
			}
		});
	}

	// game menu (gmnu) in a replay: "Play From Here" instead of Save Game (a replay cannot be saved)
	private static SacForm!B replayMenuForm;
	static SacForm!B replayMenu(){
		if(replayMenuForm) return replayMenuForm;
		return replayMenuForm=derived("unmg",(ref FormHeader header,ref Element[] elements){
			foreach(ref e;elements) if(e.id=="mags"){
				e.id=e.text="yalp";
				e.mouseover="hyal";
			}
		});
	}

	// victory forms (winr in network games, winc otherwise) with the button "Resume Game" (cncl) of the game menu (gmnu) above the
	// original's buttons, where the defeat form of network games (losn) has Observe, and in network games Restart below it
	private static SacForm!B[2][2] victoryForms;
	static SacForm!B victory(bool network,bool restart){
		if(victoryForms[network][restart]) return victoryForms[network][restart];
		return victoryForms[network][restart]=derived(network?"rniw":"cniw",(ref FormHeader header,ref Element[] elements){
			auto menuElements=forms["unmg"].elements;
			auto menuIndex=menuElements.countUntil!(e=>e.id=="lcnc");
			enforce(menuIndex!=-1,"form element not found");
			auto first=firstButton(elements);
			if(restart) insertRestart(header,elements,first);
			insertButton(header,elements,first,"lcnc",menuElements[menuIndex].text,menuElements[menuIndex].mouseover);
			header.default_="lcnc";
		});
	}
	// defeat form of network games (losn) with Restart above the original's buttons, as in the one without network
	private static SacForm!B networkDefeatForm;
	static SacForm!B networkDefeat(){
		if(networkDefeatForm) return networkDefeatForm;
		return networkDefeatForm=derived("nsol",(ref FormHeader header,ref Element[] elements){ insertRestart(header,elements,firstButton(elements)); });
	}
	// game menu (gmnu) with Restart above Exit (for players who have closed the victory or defeat form of a network game)
	private static SacForm!B restartMenuForm;
	static SacForm!B restartMenu(){
		if(restartMenuForm) return restartMenuForm;
		return restartMenuForm=derived("unmg",(ref FormHeader header,ref Element[] elements){
			auto index=elements.countUntil!(e=>e.id=="rrus"||e.id=="tixe"); // (they share a place)
			enforce(index!=-1,"form element not found");
			insertRestart(header,elements,index);
		});
	}

	// puts another button in the place of the one at index: it and everything below move down, the form grows accordingly
	enum buttonSpacing=24;
	private static void insertButton(ref FormHeader header,ref Element[] elements,size_t index,char[4] id,char[4] text,char[4] mouseover){
		auto button=elements[index];
		button.id=id;
		button.text=text;
		button.mouseover=mouseover;
		foreach(ref e;elements) if(e.top>=button.top) e.top+=buttonSpacing;
		elements=elements[0..index]~button~elements[index..$];
		header.height+=buttonSpacing;
	}
	private static size_t firstButton(Element[] elements){
		auto index=elements.countUntil!(e=>e.type==ElementType.button);
		enforce(index!=-1,"form element not found");
		return index;
	}
	// Restart of the original's defeat form without network (lose)
	private static void insertRestart(ref FormHeader header,ref Element[] elements,size_t index){
		insertButton(header,elements,index,"ttsr","ttsr","ttsr");
	}

	// summary of a network game (summ) with texts for numRows players, as the original adds them when the form is opened (0x4710e0):
	// the names of the columns above and the names of the players left of the numbers. The original has up to four players, here the
	// form grows if there are more than fit
	enum summaryColumns=4, summaryRowHeight=16, summaryRowsInOriginal=5;
	enum summaryNamesLeft=8, summaryColumnsLeft=224, summaryNameWidth=summaryColumnsLeft-summaryNamesLeft; // (0x4d0070)
	static char[4] summaryElementId(int column,int row){ // (sm%d%d: column 0 has the names of the players, row 0 those of the columns)
		return [row?synchronizationRowDigit(row-1):'0',cast(char)('0'+column),'m','s'];
	}
	private static SacForm!B[int] summaryForms;
	static SacForm!B summary(int numRows){
		if(auto r=numRows in summaryForms) return *r;
		return summaryForms[numRows]=derived("mmus",(ref FormHeader header,ref Element[] elements){
			enum columnsTop=56, rowsTop=96, columnWidth=76;
			auto delta=summaryRowHeight*max(0,numRows-summaryRowsInOriginal);
			foreach(ref e;elements){
				if(e.type==ElementType.text) e.height=16; // (at least 16 in the original, 0x4b56c2)
				if(e.id=="__ko") e.top+=delta;
			}
			header.height+=delta;
			void addText(int column,int row,int top,int left,int width,uint flags){
				Element element;
				element.type=ElementType.text;
				element.id=summaryElementId(column,row);
				element.text=element.mouseover=element.pictureOrForm=element.picture="\0\0\0\0";
				element.top=top, element.left=left;
				element.width=width, element.height=16;
				element.flags=flags;
				elements~=element;
			}
			foreach(column;0..summaryColumns) addText(column+1,0,columnsTop,summaryColumnsLeft+column*columnWidth,columnWidth,0x42400);
			foreach(row;0..numRows){
				auto top=rowsTop+row*summaryRowHeight;
				addText(0,row+1,top,summaryNamesLeft,summaryNameWidth,0x12800);
				foreach(column;0..summaryColumns) addText(column+1,row+1,top,summaryColumnsLeft+column*columnWidth,columnWidth,0x12400);
			}
		});
	}

	// loading screen (igam) widened to width (at least 640): the main bar spans the whole width, the rest stays centered
	private static SacForm!B[int] loadingScreenForms;
	static SacForm!B loadingScreen(int width){
		width=max(640,width);
		if(auto r=width in loadingScreenForms) return *r;
		return loadingScreenForms[width]=derived("magi",(ref FormHeader header,ref Element[] elements){
			auto dx=(width-header.width)/2;
			foreach(ref e;elements){
				if(e.id=="gorp") e.width=width-2*e.left;
				else e.left+=dx;
			}
			header.width=width;
		});
	}
}

// pictures that form elements can show instead of their default one (ElementState.picture), loaded when they are first used:
// icons from the game files, optional icons from the folder "icons" (slot numbers after 4 for the lobby, not in the game files:
// icons/lsl5.png etc.), "\x01non" (nothing), and previews of maps
final class SacFormPicture(B){
	static B.Texture[char[4]] pictures;
	static B.Texture get(char[4] tag){ // (null: there is no such picture)
		if(auto r=tag in pictures) return *r;
		B.Texture texture=null;
		import dlib.image.color: Color4f;
		if(tag=="\x01non") texture=B.makeInterfaceTexture(makeOnePixelImage(Color4f(0.0f,0.0f,0.0f,0.0f)));
		else if(auto filename=tag in formIcons) texture=B.makeInterfaceTexture(loadTXTR(*filename));
		else{
			import std.file: exists;
			import std.stdio: stderr;
			import dlib.image.io.png: loadPNG;
			string filename="icons/"~[tag[3],tag[2],tag[1],tag[0]]~".png";
			try if(exists(filename)) texture=B.makeInterfaceTexture(loadPNG(filename));
			catch(Exception e) stderr.writeln("warning: failed to load '",filename,"' (",e.msg,")");
		}
		return pictures[tag]=texture;
	}
	static struct MapPreviewCache{
		B.Texture texture;
		bool fileExists;
		ulong size;
		import std.datetime: SysTime;
		SysTime modified;
	}
	static MapPreviewCache[string] mapPreviews;
	static B.Texture mapPreview(string filename){ // (null: the map has no preview)
		// (also cache "no preview", but not permanently for a file that was missing or replaced meanwhile, e.g. downloaded after joining)
		import std.file: exists, getSize, getTimes;
		bool fileExists=exists(filename);
		ulong size=0;
		import std.datetime: SysTime;
		SysTime modified;
		if(fileExists){
			SysTime accessTime;
			try{ size=getSize(filename); getTimes(filename,accessTime,modified); }
			catch(Exception e){ fileExists=false; }
		}
		if(auto r=filename in mapPreviews)
			if((*r).fileExists==fileExists&&(!fileExists||(*r).size==size&&(*r).modified==modified)) return (*r).texture;
		B.Texture texture=null;
		if(fileExists) try{
			import loading: mapPreviewRGB, mapPreviewSize;
			if(auto rgb=mapPreviewRGB(filename)){
				import dlib.image: image;
				auto picture=image(mapPreviewSize,mapPreviewSize,3);
				picture.data[]=rgb[];
				texture=B.makeInterfaceTexture(picture,false);
			}
		}catch(Exception e){
			import std.stdio: stderr;
			stderr.writeln("warning: failed to load map preview (",e.msg,")");
		}
		mapPreviews[filename]=MapPreviewCache(texture,fileExists,size,modified);
		return texture;
	}
}

struct ElementState{
	ElementType type;
	char[4] id;
	string mouseoverText;
	int numChildren=0;
	int parent=-1;
	int sacFormIndex=-1;
	bool enabled=true;
	bool visible=true;
	bool checked=false;
	enum maxTextInputLength=194;
	int textInputWidth;
	Array!char textInput;
	int textCursor;
	int textStart=0;
	int textEnd=0;
	string searchText=null; // entrybox: shown instead of textInput (search for a command, see CommandHistory)
	int searchCursor=0; // (position of the text cursor in searchText)
	float progress=0.0f; // progressbar, in [0,1]
	float knobPosition=0.0f; // slider, textbox with a scrollbar: position of the knob, in [0,1] (0: left, top)
	int knobSteps=0; // slider: number of steps between 0 and 1 that the knob snaps to (0: none)
	char[4] picture=0; // picture: shown instead of the default one (see SacFormPicture, "PREV": preview of the map), 0: default
}

// slider: sets the position of the knob (snapped to its steps), returns whether it changed
bool setKnobPosition(ref ElementState element,float position){
	import std.math: isNaN, round;
	if(isNaN(position)) return false;
	position=min(max(position,0.0f),1.0f);
	if(element.knobSteps>0) position=round(position*element.knobSteps)/element.knobSteps;
	if(position==element.knobPosition) return false;
	element.knobPosition=position;
	return true;
}

// whether the subform at index (as flattened by sacFormInstance, index > 0) is a game settings slider subform: those
// contain the slider control "dils" (reversed "slid"); other subforms in the form are not settings sliders
bool isGameSettingsSliderSubform(const(ElementState)[] elements,size_t index){
	if(index>=elements.length||elements[index].type!=ElementType.form) return false;
	size_t end=index+1+elements[index].numChildren;
	if(end>elements.length) end=elements.length;
	foreach(j;index+1..end)
		if(elements[j].type==ElementType.slider&&elements[j].id=="dils") return true;
	return false;
}
// slider: moves the knob by a number of steps (by tenths without steps)
bool moveKnob(ref ElementState element,int steps){
	auto step=element.knobSteps>0?1.0f/element.knobSteps:0.1f;
	return element.setKnobPosition(element.knobPosition+steps*step);
}

bool activate(ref ElementState element){
	if(!element.enabled) return false;
	final switch(element.type) with(ElementType){
		case unknown0: return false;
		case button: element.checked=true; return true;
		case form: return false;
		case picture: return false;
		case slider: return false;
		case textbox: return false;
		case entrybox: return false;
		case checkbox: element.checked^=1; return true;
		case text: return false;
		case dropdown: return false;
		case canvas: return false;
		case progressbar: return false;
	}
}

void fitTextStart(B)(ref ElementState element,bool expand=true){
	// TODO: faster algorithm?
	auto font=formSacFont!B(FormFont.standard);
	auto smallData=expand?element.textInput.data[0..element.textEnd]:element.textInput.data[element.textStart..element.textEnd];
	int curWidth=0;
	while(curWidth<=element.textInputWidth){
		element.textStart=to!int(smallData.ptr+smallData.length-element.textInput.data.ptr);
		if(!smallData.length) break;
		import std.utf,std.typecons;
		dchar c=smallData.decodeBack!(Yes.useReplacementDchar);
		curWidth+=font.getCharWidth(c);
	}
}

void fitTextEnd(B)(ref ElementState element,bool expand=true){
	// TODO: faster algorithm?
	auto font=formSacFont!B(FormFont.standard);
	auto smallData=expand?element.textInput.data[element.textStart..$]:element.textInput.data[element.textStart..element.textEnd];
	int curWidth=0;
	while(curWidth<=element.textInputWidth){
		element.textEnd=to!int(smallData.ptr-element.textInput.data.ptr);
		if(!smallData.length) break;
		import std.utf,std.typecons;
		dchar c=smallData.decodeFront!(Yes.useReplacementDchar);
		curWidth+=font.getCharWidth(c);
	}
}

bool moveLeft(B)(ref ElementState element){
	if(element.textCursor<=0) return false;
	import std.utf:strideBack;
	element.textCursor-=element.textInput.data[].strideBack(element.textCursor);
	auto left=element.textCursor;
	if(left<element.textStart){
		element.textStart=left;
		element.fitTextEnd!B(false);
	}
	return true;
}
bool moveRight(B)(ref ElementState element){
	if(element.textCursor>=element.textInput.length) return false;
	import std.utf:stride;
	element.textCursor+=element.textInput.data[].stride(element.textCursor);
	auto right=min(element.textInput.length,element.textCursor+1);
	if(element.textEnd<right){
		element.textEnd=max(element.textEnd,right);
		element.fitTextStart!B(false);
	}
	return true;
}

bool enterDchar(B)(ref ElementState element,dchar d){
	import std.uni:isWhite;
	if(isWhite(d)&&d!=' ') return false;
	import std.utf:encode;
	char[4] buf;
	auto numCodeUnits=encode(buf,d);
	if(element.textInput.length+numCodeUnits>element.maxTextInputLength)
		return false;
	foreach(c;buf[0..numCodeUnits]) element.textInput~=c;
	import std.algorithm;
	bringToFront(element.textInput.data[element.textCursor..$-numCodeUnits],element.textInput.data[$-numCodeUnits..$]); // TODO: faster algorithm?
	element.moveRight!B();
	element.fitTextEnd!B();
	return true;
}

bool deleteDchar(B)(ref ElementState element){
	if(element.textCursor<=0) return false;
	import std.utf:strideBack;
	auto numCodeUnits=element.textInput.data[].strideBack(element.textCursor);
	import std.algorithm:bringToFront;
	bringToFront(element.textInput.data[element.textCursor-numCodeUnits..element.textCursor],element.textInput.data[element.textCursor..$]);
	element.textInput.length=element.textInput.length-numCodeUnits;
	element.textEnd=min(element.textEnd,to!int(element.textInput.length));
	element.textStart=min(element.textStart,element.textEnd);
	element.textCursor-=numCodeUnits;
	element.textStart=min(element.textStart,element.textCursor);
	element.fitTextEnd!B();
	return true;
}
bool deleteDcharForward(B)(ref ElementState element){
	if(element.textCursor>=element.textInput.length) return false;
	import std.utf:stride;
	element.textCursor+=element.textInput.data[].stride(element.textCursor);
	return element.deleteDchar!B();
}

struct SacFormState(B){
	SacForm!B sacForm;
	Array!ElementState elements;
	int activeIndex;
	int defaultIndex=-1;
	int escapeIndex=-1;
	int okIndex=-1;

	ref activeElement(){ return elements[activeIndex]; }
	@property bool returnIsOk(){ return sacForm.returnIsOk; }
}

bool activeOk(B)(ref SacFormState!B form){
	if(form.okIndex<0||form.okIndex>=form.elements.length) return false;
	form.activeIndex=form.okIndex;
	return true;
}
bool activeDefault(B)(ref SacFormState!B form){
	if(form.defaultIndex<0||form.defaultIndex>=form.elements.length) return false;
	form.activeIndex=form.defaultIndex;
	return true;
}
bool activeEscape(B)(ref SacFormState!B form){
	if(form.escapeIndex<0||form.escapeIndex>=form.elements.length) return false;
	form.activeIndex=form.escapeIndex;
	return true;
}

void focusType(B)(ref SacFormState!B form,ElementType type){
	if(form.elements[form.activeIndex].type==type) return;
	foreach(i;chain(iota(form.activeIndex+1,to!int(form.elements.length)),iota(0,form.activeIndex))){
		if(form.elements[i].type==type){
			form.activeIndex=i;
			break;
		}
	}
}
bool isTabbable(ElementType type){
	final switch(type) with(ElementType){
		case unknown0,form,picture,text,canvas,progressbar:
			return false;
		case button,slider,textbox,entrybox,checkbox,dropdown:
			return true;
	}
}
// index of the (sub)form element that contains the element, -1 for the form itself (the parent of an element that is not a form is
// that of the form that contains it)
int containingForm(B)(ref SacFormState!B form,int index){
	for(int i=index-1;i>=0;i--)
		if(form.elements[i].type==ElementType.form&&i+form.elements[i].numChildren>=index) return i;
	return -1;
}
// the element and the subforms that contain it are visible
bool isShown(B)(ref SacFormState!B form,int index){
	for(int i=index;i!=-1;i=form.containingForm(i))
		if(!form.elements[i].visible) return false;
	return true;
}

void tabActive(B)(ref SacFormState!B form){
	foreach(i;chain(iota(form.activeIndex+1,to!int(form.elements.length)),iota(0,form.activeIndex))){
		if(form.elements[i].type.isTabbable&&form.elements[i].enabled&&form.isShown(i)){
			form.activeIndex=i;
			break;
		}
	}
}

SacFormState!B sacFormInstance(B)(char[4] tag){
	return sacFormInstance(SacForm!B.get(tag));
}

SacFormState!B sacFormInstance(B)(SacForm!B form){
	Array!ElementState elements;
	int activeIndex=0;
	int defaultIndex=-1;
	int escapeIndex=-1;
	int okIndex=-1;
	void addForm(SacForm!B currentForm,int parent,int parentSacFormIndex,string mouseoverText=null){
		int current=to!int(elements.length);
		elements~=ElementState(ElementType.form,currentForm.tag,currentForm.mouseoverText,0,parent,parentSacFormIndex); // TODO: enabled, visible?
		foreach(sacFormIndex,ref sacElement;currentForm.sacElements){
			if(sacFormIndex==0) continue; // form itself is always first sacElement
			if(sacElement.type!=ElementType.form){
				enforce(sacElement.subForms.length==0);
				if(sacElement.id==currentForm.default_){
					defaultIndex=to!int(elements.length);
					activeIndex=defaultIndex;
				}
				if(sacElement.id==currentForm.escape){
					escapeIndex=to!int(elements.length);
				}
				if(sacElement.id=="__ko"||sacElement.id=="dnes"){
					okIndex=to!int(elements.length);
				}
				auto flags=currentForm.form.elements[sacElement.formIndex].flags;
				auto enabled=!(flags&ElementFlags.disabled);
				auto visible=!(flags&ElementFlags.hidden);
				auto isSlider=sacElement.type==ElementType.slider; // (the text of a slider is the one of its subform)
				elements~=ElementState(sacElement.type,sacElement.id,isSlider&&!sacElement.mouseoverText.length?mouseoverText:sacElement.mouseoverText,0,parent,to!int(sacFormIndex),enabled,visible);
				if(sacElement.type==ElementType.entrybox){
					elements[$-1].textInputWidth=max(0,cast(int)(sacElement.size.x+0.5f)-40);
				}
			}else{
				enforce(sacElement.subForms.length==1);
				addForm(sacElement.subForms[0].form,current,to!int(sacFormIndex),sacElement.mouseoverText);
			}
		}
		elements[current].numChildren=to!int(elements.length)-(current+1);
	}
	addForm(form,-1,-1);
	return SacFormState!B(form,move(elements),activeIndex,defaultIndex,escapeIndex,okIndex);
}
