// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// OpenGL drawing of the cloud above convert and desecration rituals (CLOUDPRIM, Game3d.dll 0x1600fff0): an ellipsoid
// whose points are moved along their radius by smooth noise that drifts through the cloud. The opacity of each vertex
// depends on the angle at which the surface is seen, so the outline is soft and the back is invisible.
// The mesh is a static unit sphere (va_Vertex: point on the sphere, va_Texcoord: position within the texture frame).
module ritualcloud;

import dlib.math.vector;
import dagon.core.ownership: Owner;
import dagon.graphics.materials.shadeless: ShadelessColorBackend;
import derelict.opengl;

final class RitualCloudBackend: ShadelessColorBackend{
	private enum cloudVertexShader=q{
		#version 330 core
		precision highp float;
		precision highp int;

		layout (location = 0) in vec3 va_Vertex;
		layout (location = 2) in vec2 va_Texcoord;

		out vec2 texCoord;
		out vec4 vertexColor;

		uniform mat4 modelViewMatrix;
		uniform mat4 projectionMatrix;

		uniform vec3 radii;
		uniform vec3 phase;        // position in the noise, in cells
		uniform vec3 eye;          // relative to the center of the cloud
		uniform vec4 textureFrame; // center, size

		// random number in [0,1) for each point of a lattice with period 32
		float lattice(ivec3 p){
			p &= 31;
			uint h = uint(p.x * 1024 + p.y * 32 + p.z) * 0x9E3779B1u;
			h ^= h >> 15; h *= 0x85EBCA77u;
			h ^= h >> 13; h *= 0xC2B2AE3Du;
			h ^= h >> 16;
			return float(h & 0xFFFFu) / 65536.0;
		}
		float noise(vec3 position){ // linear interpolation
			vec3 cell = floor(position), t = position - cell;
			ivec3 p = ivec3(cell);
			vec4 low = vec4(lattice(p), lattice(p + ivec3(1,0,0)), lattice(p + ivec3(0,1,0)), lattice(p + ivec3(1,1,0)));
			vec4 high = vec4(lattice(p + ivec3(0,0,1)), lattice(p + ivec3(1,0,1)), lattice(p + ivec3(0,1,1)), lattice(p + ivec3(1,1,1)));
			vec4 a = mix(low, high, t.z);
			vec2 b = mix(a.xy, a.zw, t.y);
			return mix(b.x, b.y, t.x);
		}

		void main(){
			vec3 position = radii * va_Vertex * (0.85 + 0.3 * noise(6.0 * va_Vertex + phase));
			vec3 normal = normalize(position / radii);
			float facing = dot(normal, normalize(eye - position));
			vertexColor = vec4(1.0, 1.0, 1.0, facing > 0.0 ? min(1.0, 2.0 * facing * facing) : 0.0);
			texCoord = textureFrame.xy + textureFrame.zw * va_Texcoord;
			gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0);
		}
	};
	// as ShadelessBackend, but the luma is blended too: antialiasing would find edges at the invisible outline otherwise
	private enum cloudFragmentShader=q{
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
	override string vertexShaderSrc(){ return cloudVertexShader; }
	override string fragmentShaderSrc(){ return cloudFragmentShader; }

	private GLint radiiLoc, phaseLoc, eyeLoc, textureFrameLoc;
	this(Owner owner){
		super(owner);
		radiiLoc=glGetUniformLocation(shaderProgram,"radii");
		phaseLoc=glGetUniformLocation(shaderProgram,"phase");
		eyeLoc=glGetUniformLocation(shaderProgram,"eye");
		textureFrameLoc=glGetUniformLocation(shaderProgram,"textureFrame");
	}
	// (the backend is bound)
	void setCloud(Vector3f radii,Vector3f phase,Vector3f eye,Vector4f textureFrame){
		glUniform3fv(radiiLoc,1,radii.arrayof.ptr);
		glUniform3fv(phaseLoc,1,phase.arrayof.ptr);
		glUniform3fv(eyeLoc,1,eye.arrayof.ptr);
		glUniform4fv(textureFrameLoc,1,textureFrame.arrayof.ptr);
	}
}
