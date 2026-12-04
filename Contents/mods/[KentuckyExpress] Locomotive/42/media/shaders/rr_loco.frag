// Railroader / rr_loco.frag -- the locomotive's fragment shader: vanilla lighting, PLUS a
// self-illuminated headlight.
//
// THE PROBLEM IT SOLVES. PZ gives a non-vehicle model no emissive channel at all. Vanilla's
// animalEffect.frag ends with
//     lighting = min(lighting + AmbientColour, 1.0);   col = albedo * Tint * lighting;
// -- a hard clamp, so a lit model can NEVER exceed its own albedo, and at night `lighting`
// falls to ~0 and the whole loco goes black with the world. The vehicle emissive path
// (TextureLights / textureLightsEnables) is a field on VehicleModelInstance only, behind
// `if (effect.isVehicleShader())`. There is no Lua-settable emissive input anywhere. So a
// headlight simply painted on the texture would be DARK exactly when a headlight matters.
//
// THE TRICK. The headlight lenses are painted on the loco's texture in KEY MAGENTA
// (255, 0, 255). Nothing on a weathered navy/white/rust locomotive comes anywhere near
// magenta, so it is a safe sentinel. Wherever the texture is magenta, this shader ignores
// the lighting entirely and writes a fixed warm sealed-beam white -- full-bright, at
// midnight as at noon. That IS the lamp being on.
//
// THE NUMBER BOARDS USE THE SAME KEY (2026-08-26). A number board is a lamp sealed in a box
// behind translucent numerals -- the NUMBER glows, the ground under it stays dark -- and a
// painted digit here is dark exactly when a number board matters, for the same reason a
// painted lens was. So the road number's digits are stamped in the same key magenta by
// tools/make_boards_tex.py and land on this same branch.
//
// What is magenta is decided by WHICH TEXTURE is bound, and the texture is swapped from Lua
// (AnimalVisual.setSkinTextureName + resetModelNextFrame). Three variants:
//     RR_LocoTest         nothing magenta             (a flat battery: she is dark)
//     RR_LocoTest_boards  the road number magenta     (powered, headlight off)
//     RR_LocoTest_bright  the number AND both lenses  (headlight on)
// That is the only per-instance channel PZ offers a modder here; there is no way to push a
// custom uniform. Since 2026-10-16 there are FIVE: the boards and bright skins each have a
// _cab twin with the cab glass lit (see WINDOW_LIGHT below). The cost of a skin is payload,
// ~2.2 MB a texture, not a channel.
//
// "Magenta-ness" is measured as min(r,b) - g and fed through a smoothstep rather than a
// hard equality test, for two reasons: bilinear filtering and mipmaps blend the lens edge
// with the dark housing around it, and a hard test would leave a jagged dark-purple fringe.
// The gradient turns that fringe into a soft glow edge instead.
//
// Everything else is vanilla animalEffect.frag. HueChange and LightingAmount are dropped:
// nothing sets them on our loco, and omitting a uniform is safe (Shader's setters silently
// no-op when glGetUniformLocation returns -1). Dropping HueChange also lets us drop the
// #include of util/hueShift, so this file has no include dependencies at all.
//
// THE CUT-AWAY DITHER (2026-09-25, RR_CutawayClient): below 0.999 Alpha is not a blend weight
// but a DITHER THRESHOLD, exactly as in rr_car.frag -- a fragment is drawn fully opaque or
// discarded by a 4x4 Bayer pattern, so a carbody dissolving away writes no depth over the
// frame and the trucks drawn after it (S4: any visible alpha on this pipeline deletes what is
// drawn after it). At 0.999 and above -- which is where the anti-cull pin holds her every
// other moment -- nothing changes. HIDDEN (0.005) is below the smallest threshold and draws
// nothing while staying above the 0 that makes sceneCullAnimals destroy the model.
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

// A warm sealed beam, near white. This is written straight to the framebuffer, so it is
// literally the on-screen colour of a burning lens.
const vec3 LAMP_COLOUR = vec3(1.0, 0.95, 0.84);

// THE LIT CAB WINDOWS (owner, 2026-10-16): the caboose's warm lamp light (rr_cb.frag's
// WINDOW_LIGHT), drawn over the cab glass while the dome burns. Two more skins carry the
// glass in the window key: RR_LocoTest_boards_cab and RR_LocoTest_bright_cab.
const vec3 WINDOW_LIGHT = vec3(0.86, 0.66, 0.38);

// --- the form light ------------------------------------------------------------------
// WHY IT EXISTS. PZ cannot tell a roof from a side wall on our model, and that is
// arithmetic rather than an opinion. Outdoors, ModelInstance.java:735-742 gives a
// character exactly TWO fill lights -- at (x-2, y-2, z+1) and (x+2, y+2, z+1), colour
// `ambient * 1.7 / 4` each, radius 5000 -- on top of AmbientColour, which startCharacter
// (Shader.java:265) sets to `ambient * 0.45`. That is the entire rig. The two directions
// normalise to (-0.667, -0.667, 0.333) and (+0.667, +0.667, 0.333): the vertical part is
// only a third, and the horizontal parts oppose, so at full daylight (ambient 1.0)
//     a face pointing straight up  : 2 * 0.425 * 0.333 = 0.283
//     a face pointing sideways     :     0.425 * 0.667 = 0.283   <-- the same number
//     a face pointing straight down:                     0.0
// Vanilla art gets away with this because a tile is a hand-painted SPRITE with its light
// already in the paint; a 3D model has nothing painting it, so it reads flat. This term is
// that paint.
//
// WHY IN THE SHADER AND NOT IN THE BAKE. Two reasons, and the second is the important one.
//   * Model space is Y-UP (Shader.java:530-532 swaps world Z into the shader's Y; our FBX
//     leaves Blender with axis_up="Y", tools/retopo/stage10_export.py:127) and the engine
//     rotates the light directions into model space by the character's rendered angle
//     every frame. So +Y is up whatever way the locomotive is pointing: a term keyed to it
//     is yaw-invariant BY CONSTRUCTION, where a directional key baked into the atlas would
//     swing round with the body and light the wrong flank on half the compass.
//   * It multiplies `lighting`, not `col`, and therefore FADES WITH THE SCENE. Baked into
//     the albedo it would go on shading the loco at midnight -- a top-lit machine standing
//     in pitch darkness, which is the same class of lie as a face that samples nothing
//     baking pure black (tools/retopo/HANDOFF_NEXT.md rule 12).
// Applied AFTER the clamp so it still reads if a scene ever saturates `lighting` at 1.0.
// It CANNOT brighten a dark scene: at night `lighting` is ~0.05, and 0.05 * SKY is still
// ~0.05. Anything that glows at midnight is coming from somewhere else.
//
// TUNING. There is no live knob and there cannot be one: PZ offers no way to push a custom
// uniform at a non-vehicle model (see the header above), so these are edited here and the
// game is restarted. A vertical face lands on the midpoint, (SKY + GROUND) / 2.
// Keep rr_truck.frag's copy in step or the bogies will not match the carbody's tone.
//
// A 1.60 / 0.45 pass was run once (2026-08-13) to settle whether the effect was visible at
// all, and it answered yes -- loudly enough that three up-facing areas (the nose end and its
// cheeks, the cab roof, the short hood's crown) read as TEXTURE defects rather than as
// shading. They are not: a texture cannot know which way a face points, and those are the
// three most sky-facing surfaces on the locomotive. That is the standing warning about this
// term -- it is strong enough to be mistaken for paint, so a complaint about a light patch
// is worth testing against the constants BEFORE anybody re-bakes an atlas to chase it. A
// baked correction would be permanent and wrong the moment these numbers move.
const float FORM_SKY    = 1.20;   // multiplier on a face pointing straight up
const float FORM_GROUND = 0.72;   // multiplier on a face pointing straight down

// rr_car.frag's, verbatim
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

	float drawAlpha = Alpha;
	if (drawAlpha < 0.999)
	{
		if (rrBayer4(gl_FragCoord.xy) > drawAlpha)
		{
			discard;
		}
		drawAlpha = 1.0;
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

	// --- the headlight ---------------------------------------------------------------
	float key = min(texSample.r, texSample.b) - texSample.g;   // how magenta is this texel?
	float emissive = smoothstep(0.15, 0.55, key);
	// The cab glass is keyed too, but with blue at 0.75 of red (tools/make_cab_windows.py):
	// r - b marks it as WINDOW and r carries the pane's strength. Lenses and digits are pure
	// magenta (r == b), so they stay LAMP_COLOUR.
	float win = smoothstep(0.08, 0.16, texSample.r - texSample.b);
	vec3 glow = mix(LAMP_COLOUR, WINDOW_LIGHT * texSample.r, win);
	col = mix(col, glow, emissive);
	// ---------------------------------------------------------------------------------

	gl_FragColor = vec4(drawAlpha * col, drawAlpha * texSample.w);
}
