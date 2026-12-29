// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// OpenGL drawing of the tunnels in teleportation arches and in the statues of the gods (BEZIERCYLINDER, Game3d.dll
// 0x1600b0a0): a tube whose center line, radius and opacity are cubic Bezier curves. The texture surrounds the tube once
// and runs from its bright far end to its dark mouth. Its alpha channel makes the edge of the mouth soft.
// The mesh is a static grid (va_Texcoord: position around the tube, position from the far end to the mouth). The far end
// is first in it: the tube is drawn without writing depth, so the parts closer to the mouth have to cover it.
module buildingportal;

import dlib.math.vector;
import dagon.core.ownership: Owner;
import dagon.graphics.materials.shadeless: ShadelessColorBackend;
import derelict.opengl;

final class BuildingPortalBackend: ShadelessColorBackend{
	private enum portalVertexShader=q{
		#version 330 core
		precision highp float;

		layout (location = 0) in vec3 va_Vertex;
		layout (location = 2) in vec2 va_Texcoord;

		out vec2 texCoord;
		out vec4 vertexColor;

		uniform mat4 modelViewMatrix;
		uniform mat4 projectionMatrix;

		uniform vec2 centers[4]; // control points of the center line
		uniform vec4 radii;      // control points of the radius
		uniform vec4 opacities;  // control points of the opacity
		uniform float depth;
		uniform float angle;

		void main(){
			float t = 1.0 - va_Texcoord.y, b = 1.0 - t; // (0: mouth)
			vec4 weights = vec4(b*b*b, 3.0*b*b*t, 3.0*b*t*t, t*t*t);
			vec2 center = weights.x*centers[0] + weights.y*centers[1] + weights.z*centers[2] + weights.w*centers[3];
			float phi = angle - 6.2831853 * va_Texcoord.x;
			vec3 position = vec3(center + dot(weights, radii) * vec2(sin(phi), cos(phi)), -depth * t);
			vertexColor = vec4(1.0, 1.0, 1.0, dot(weights, opacities));
			texCoord = va_Texcoord;
			gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0);
		}
	};
	// as ShadelessBackend, but the luma is blended too: antialiasing would find edges at the invisible end otherwise
	private enum portalFragmentShader=q{
		#version 330 core
		precision highp float;

		uniform sampler2D diffuseTexture;
		uniform vec3 color;
		uniform float alpha;
		uniform float energy;
		uniform vec4 information;

		in vec2 texCoord;
		in vec4 vertexColor;

		layout(location = 0) out vec4 frag_color;
		layout(location = 1) out vec4 frag_luma;
		layout(location = 2) out vec4 frag_information;

		void main(){
			vec4 col = texture(diffuseTexture, texCoord);
			float opacity = col.a * alpha * vertexColor.a;
			if (opacity <= 0.0) discard;
			frag_color = vec4(pow(col.rgb * color, vec3(2.2)) * energy, opacity);
			frag_luma = vec4(energy * dot(col.rgb, vec3(0.27, 0.67, 0.06)), 0.0, 0.0, opacity);
			frag_information = information;
		}
	};
	override string vertexShaderSrc(){ return portalVertexShader; }
	override string fragmentShaderSrc(){ return portalFragmentShader; }

	private GLint centersLoc, radiiLoc, opacitiesLoc, depthLoc, angleLoc;
	this(Owner owner){
		super(owner);
		centersLoc=glGetUniformLocation(shaderProgram,"centers");
		radiiLoc=glGetUniformLocation(shaderProgram,"radii");
		opacitiesLoc=glGetUniformLocation(shaderProgram,"opacities");
		depthLoc=glGetUniformLocation(shaderProgram,"depth");
		angleLoc=glGetUniformLocation(shaderProgram,"angle");
	}
	// (the backend is bound)
	void setPortal(ref const(Vector2f)[4] centers,Vector4f radii,Vector4f opacities,float depth,float angle){
		glUniform2fv(centersLoc,4,centers[0].arrayof.ptr);
		glUniform4fv(radiiLoc,1,radii.arrayof.ptr);
		glUniform4fv(opacitiesLoc,1,opacities.arrayof.ptr);
		glUniform1f(depthLoc,depth);
		glUniform1f(angleLoc,angle);
	}
}
