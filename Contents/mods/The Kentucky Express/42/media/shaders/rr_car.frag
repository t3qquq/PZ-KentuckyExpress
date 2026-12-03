// Railroader / rr_car.frag -- a CAR's body and the parts of its cut-away interior.
//
// rr_truck.frag, with ONE change: Alpha is not a blend weight here, it is a DITHER THRESHOLD.
// A fragment is either drawn fully opaque or discarded, by a 4x4 Bayer pattern against Alpha.
//
// WHY (ROLLING_STOCK_DESIGN 8.5, S4, 2026-09-09). On this pipeline any visible alpha still
// writes depth (Model.java:344-348 enables the depth test and never masks the write), so a
// wall at 0.55 does not fade -- it deletes the floor and the far wall drawn after it on the
// same square, and S4 recorded smooth fading as impossible. A DISCARDED fragment writes no
// depth. So a dissolving wall is screen-door transparency: the fraction Alpha of its pixels
// is drawn, the rest are holes the interior shows through, and over RR_CarInterior.FADE_TIME
// (0.18 s) that reads as a quick dissolve rather than a cut (owner, 2026-09-24).
//
// Alpha at or above 0.999 draws everything, i.e. exactly what rr_truck draws for an opaque
// model; HIDDEN (0.005) is below the smallest threshold (0.5/16 = 0.031) and draws nothing,
// while staying above the 0 that makes sceneCullAnimals destroy the model.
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

	if (Alpha < 0.999 && rrBayer4(gl_FragCoord.xy) > Alpha)
	{
		discard;
	}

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

	gl_FragColor = vec4(col, texSample.w);
}
