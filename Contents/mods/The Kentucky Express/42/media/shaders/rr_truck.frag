// Railroader / rr_truck.frag -- the fragment shader for a truck (bogie) entity.
//
// rr_loco.frag WITHOUT the headlight block, i.e. plain vanilla animalEffect lighting.
//
// The lamps live on the carbody and only on the carbody, so a truck has no lens to light --
// and keeping the magenta key out of this file is the point rather than an omission. The
// truck's islands are grimy near-black metal; if a future re-bake ever drifted one of those
// texels toward purple, the key would light it up in the dark for no reason anybody could
// explain. RETOPO_BRIEF's "nowhere except the lenses may min(R,B)-G exceed 15" rule protects
// the carbody's shader; this file protects the truck by not having the rule at all.
//
// A model script names ONE shader for both stages, so a `.frag` has to exist next to
// rr_truck.vert. This is it.
#version 110

varying vec3 vertNormal;
varying vec2 texCoords;

uniform sampler2D Texture;
uniform float Alpha;

uniform vec3 TintColour;
uniform vec3 AmbientColour;
uniform vec3 Light0Direction;
uniform vec3 Light0Colour;
uniform vec3 Light1Direction;
uniform vec3 Light1Colour;
uniform vec3 Light2Direction;
uniform vec3 Light2Colour;
uniform vec3 Light3Direction;
uniform vec3 Light3Colour;
uniform vec3 Light4Direction;
uniform vec3 Light4Colour;

// --- the form light ---------------------------------------------------------------------
// The full argument lives in rr_loco.frag: PZ's outdoor rig is two opposed fill lights that
// hand a roof and a side wall the same 0.283, so nothing in the engine reads our geometry as
// having a top. This is the carbody's term, copied verbatim.
//
// THESE TWO NUMBERS MUST TRACK rr_loco.frag'S. A truck is its own IsoAnimal with its own
// shader (Task 3.C), it sits directly under the frame, and it wears islands of the SAME
// atlas -- so if the two files disagree the bogies read as a different shade of the same
// metal, which is exactly the seam the split was built to avoid.
const float FORM_SKY    = 1.20;   // multiplier on a face pointing straight up
const float FORM_GROUND = 0.72;   // multiplier on a face pointing straight down

void main()
{
	vec3 normal = normalize(vertNormal);
	vec4 texSample = texture2D(Texture, texCoords);

	if (texSample.w < 0.01)
	{
		discard;
	}

	vec3 col = texSample.xyz;

	vec3 lighting = vec3(0.0);
	lighting += Light0Colour * max(dot(normal, normalize(Light0Direction)), 0.0);
	lighting += Light1Colour * max(dot(normal, normalize(Light1Direction)), 0.0);
	lighting += Light2Colour * max(dot(normal, normalize(Light2Direction)), 0.0);
	lighting += Light3Colour * max(dot(normal, normalize(Light3Direction)), 0.0);
	lighting += Light4Colour * max(dot(normal, normalize(Light4Direction)), 0.0);
	lighting += AmbientColour;
	lighting = min(lighting, vec3(1.0));

	// --- the form light ---------------------------------------------------------------
	lighting *= mix(FORM_GROUND, FORM_SKY, normal.y * 0.5 + 0.5);   // model space is Y-up
	// -----------------------------------------------------------------------------------

	col = col * TintColour * lighting;

	gl_FragColor = vec4(Alpha * col, Alpha * texSample.w);
}
