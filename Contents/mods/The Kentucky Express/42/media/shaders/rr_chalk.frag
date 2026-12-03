// Railroader / rr_chalk.frag -- the CHALK MONIKER on a boxcar (Hollow Bill, 2026-10-06).
// rr_plate.frag with ONE change: the texture's alpha is not CUT, it is DITHERED.
//
// WHY. The number plate is paint and is meant to be crisp; a chalk mark is not. Cut at one half
// (rr_plate) the first mark read in game as sharp-edged and far crisper than the car's soft,
// worn paint (owner, 2026-10-06: "too clear compared with the rest of the texture"). This pipeline
// cannot blend a fragment (any visible alpha still writes depth -- rr_car.frag's header), so a
// soft edge is drawn the only way it can be: a fragment is kept when the texture's alpha (times
// the cut-away Alpha) clears the 4x4 Bayer threshold at that pixel, and discarded otherwise. A
// stroke's feathered edge and the texture's worn, half-alpha body become a fine stipple through
// which the car's own paint shows -- chalk rubbed onto a dirty side, not a sticker on it.
// The colour is un-premultiplied as in rr_plate; the lighting and the form light are rr_car's.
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

float rrBayer4(vec2 p)
{
	float x = mod(floor(p.x), 4.0);
	float y = mod(floor(p.y), 4.0);
	float a = mod(x, 2.0);
	float b = mod(y, 2.0);
	float c = floor(x / 2.0);
	float d = floor(y / 2.0);
	float inner = 2.0 * a + 3.0 * b - 4.0 * a * b;     // 2x2 Bayer: 0 2 / 3 1
	float outer = 2.0 * c + 3.0 * d - 4.0 * c * d;
	return (4.0 * inner + outer + 0.5) / 16.0;
}

void main()
{
	vec3 normal = normalize(vertNormal);
	vec4 texSample = texture2D(Texture, texCoords);

	// the texture's coverage and the cut-away's Alpha as ONE threshold (see the header)
	if (texSample.w < 0.02 || rrBayer4(gl_FragCoord.xy) > texSample.w * Alpha)
	{
		discard;
	}

	vec3 col = min(texSample.xyz / texSample.w, vec3(1.0));   // un-premultiply (see the header)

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

	gl_FragColor = vec4(col, 1.0);
}
