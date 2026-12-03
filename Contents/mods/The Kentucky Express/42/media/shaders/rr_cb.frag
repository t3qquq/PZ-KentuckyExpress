// Railroader / rr_cb.frag -- the CABOOSE's closed body (Task 3.F; owner, 2026-10-15).
//
// rr_car.frag, word for word, plus ONE block at the end: the LIT WINDOWS. PZ gives a non-vehicle
// model no emissive channel at all, so lit glass is rr_loco.frag's trick (its header carries the whole
// argument): wherever the texture is MAGENTA (min(r,b) - g) the shader ignores the scene's light and
// writes WINDOW_LIGHT instead. Which texels are magenta is decided by WHICH TEXTURE is bound, and the
// texture is swapped from Lua (RR_CaboosePowerClient.applySkin) the moment the cabin light burns:
//     RR_CB       nothing magenta   (the lamps off, or no power: the glass is dark)
//     RR_CB_lit   the glass magenta (tools/make_caboose.py paints the ONE atlas rect every pane uses)
// The magenta in RR_CB_lit is NOT flat: its strength (min(r,b) - g) runs 1.00 at the top of a pane to
// 0.80 at the bottom with a faint grain, and the glow is WINDOW_LIGHT * that strength -- so a pane reads
// as lit glass and not as a sticker. Everything from 0.55 up keys fully (emissive = 1), so no albedo
// shows through and a lit pane never reads purple in daylight (rr_loco's trap).
//
// "Not too bright, but you can see it is light inside" (owner): a warm lamp light at ~0.6 luminance --
// against the night's near-black car body that is plainly lit; by day it reads as a lamp behind glass.
//
// Its own shader rather than a key in rr_car: rr_car draws the boxcar, the loco's frame and every inside
// part, and a key there would light any texel of theirs that happened to be magenta. THE FORM LIGHT AND
// THE DITHER MUST TRACK rr_car.frag (the cut-away dissolves this body exactly as it does a boxcar's).
//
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

// --- the lit windows (see the header) ---
const vec3 WINDOW_LIGHT = vec3(0.86, 0.66, 0.38);   // warm lamp light, ~0.6 luminance at full key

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

	// --- the lit windows ------------------------------------------------------------
	float key = min(texSample.r, texSample.b) - texSample.g;   // how magenta is this texel?
	float emissive = smoothstep(0.15, 0.55, key);
	col = mix(col, WINDOW_LIGHT * clamp(key, 0.0, 1.0), emissive);
	// ---------------------------------------------------------------------------------

	gl_FragColor = vec4(col, texSample.w);
}
