// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

// OpenGL drawing of the beam above highlighted objects (CYLINDER with material flag 8, Game3d.dll 0x16022290), see
// beaconvisuals.d. The mesh is static (va_Vertex: direction from the axis, 0 at the star and 1 at the target).
module beaconbeam;

import dlib.math.vector;
import dagon.core.ownership: Owner;
import dagon.graphics.materials.shadeless: ShadelessColorBackend;
import derelict.opengl;

final class BeaconBeamBackend: ShadelessColorBackend{
	private enum beamVertexShader=q{
		#version 330 core
		precision highp float;

		layout (location = 0) in vec3 va_Vertex;
		layout (location = 2) in vec2 va_Texcoord;

		out vec2 texCoord;
		out vec2 normal;

		uniform mat4 modelViewMatrix;
		uniform mat4 projectionMatrix;

		uniform vec3 beam; // radius at the star, radius at the target, length

		void main(){
			texCoord = va_Texcoord;
			normal = va_Vertex.xy;
			vec3 position = vec3(mix(beam.x, beam.y, va_Vertex.z) * va_Vertex.xy, beam.z * va_Vertex.z);
			gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0);
		}
	};
	// as ShadelessBackend, but the luma is blended too: antialiasing would find edges at the invisible outline otherwise
	private enum beamFragmentShader=q{
		#version 330 core
		precision highp float;

		uniform sampler2D diffuseTexture;
		uniform vec3 color;
		uniform float alpha;
		uniform float energy;
		uniform vec4 information;

		uniform vec2 facing; // direction to the camera

		in vec2 texCoord;
		in vec2 normal;

		layout(location = 0) out vec4 frag_color;
		layout(location = 1) out vec4 frag_luma;
		layout(location = 2) out vec4 frag_information;

		void main(){
			vec4 col = texture(diffuseTexture, texCoord);
			float cosine = dot(normalize(normal), facing);
			float opacity = col.a * alpha * cosine * cosine * cosine * cosine;
			frag_color = vec4(pow(col.rgb * color, vec3(2.2)) * energy, opacity);
			frag_luma = vec4(energy * dot(col.rgb, vec3(0.27, 0.67, 0.06)), 0.0, 0.0, opacity);
			frag_information = information;
		}
	};
	override string vertexShaderSrc(){ return beamVertexShader; }
	override string fragmentShaderSrc(){ return beamFragmentShader; }

	private GLint beamLoc, facingLoc;
	this(Owner owner){
		super(owner);
		beamLoc=glGetUniformLocation(shaderProgram,"beam");
		facingLoc=glGetUniformLocation(shaderProgram,"facing");
	}
	// (the backend is bound)
	void setBeam(float sourceRadius,float targetRadius,float length,Vector2f facing){
		glUniform3f(beamLoc,sourceRadius,targetRadius,length);
		glUniform2f(facingLoc,facing.x,facing.y);
	}
}
