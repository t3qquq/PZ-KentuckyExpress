// Railroader / rr_plate.frag -- a car's NUMBER PLATE (2026-10-03). rr_car.frag with two changes.
//
// (1) UN-PREMULTIPLY. The engine premultiplies every model texture by its alpha when it builds the
// mip chain (ImageData.getMipMapData -> performPreMultipliedAlpha), and this pipeline draws an
// opaque fragment without blending -- so a texel at alpha 0.4 came out at 0.4 of its colour: the
// first plates had a DARK FRINGE round every glyph and dark speckle wherever the paint was worn
// (owner, 2026-10-03: "very dirty, a strange outline, hard to read"). The colour is divided back
// by the alpha here.
// (2) A HARD ALPHA TEST at PLATE_CUT (0.5) instead of 0.01, and the fragment written opaque: the
// edge of a glyph is where the filtered alpha crosses one half, the way alpha-tested foliage is
// cut -- crisp, and never a half-transparent pixel the pipeline cannot blend.
// The rest (the cut-away dither on Alpha, the lighting, the form light) is rr_car.frag's, so the
// lettering is lit exactly like the side it is painted on.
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
const float PLATE_CUT   = 0.5;    // where a glyph's filtered alpha becomes its edge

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

	if (texSample.w < PLATE_CUT)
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
