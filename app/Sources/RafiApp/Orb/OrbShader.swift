/// Compiled when the app starts, so a build needs no Metal toolchain.
/// One shape for every state: a circle that stretches into a capsule, and
/// down into a card. It is matte watercolour: blue, sage, rose, sand and plum
/// run into each other on grained paper, with no shine and no glow of its own.
let orbShader = """
#include <metal_stdlib>
using namespace metal;
struct U { float2 view; float2 half_; float phase; float energy; float level; float open; float press; float scale; float spin; float corner; float middle; float ear; float3 pad; };
struct V { float4 pos [[position]]; };
vertex V vmain(uint i [[vertex_id]]) {
    float2 p = float2((i << 1) & 2, i & 2); V o; o.pos = float4(p * 2 - 1, 0, 1); return o;
}
float hash(float3 p) { p = fract(p * float3(.1031, .1030, .0973)); p += dot(p, p.yxz + 33.33); return fract((p.x + p.y) * p.z); }
float noise(float3 p) {
    float3 i = floor(p), f = fract(p); f = f*f*f*(f*(f*6-15)+10);
    return mix(mix(mix(hash(i), hash(i+float3(1,0,0)), f.x), mix(hash(i+float3(0,1,0)), hash(i+float3(1,1,0)), f.x), f.y),
               mix(mix(hash(i+float3(0,0,1)), hash(i+float3(1,0,1)), f.x), mix(hash(i+float3(0,1,1)), hash(i+float3(1,1,1)), f.x), f.y), f.z);
}
float flow(float2 p, float t) {
    float2 w = float2(noise(float3(p * .75, t)), noise(float3(p * .75 + 7.3, t + 4.1))) - .5;
    return noise(float3((p + w * 2.4) * .85, t * .7 + 2.));
}
// Where two washes meet the pigment gathers a little.
float pool(float f, float at) { float x = (f - at) / .07; return exp(-x * x); }
// A drop falls on the wet paint and spreads: a pale middle, pigment at its rim.
// x lightens, y darkens. Each drop lands somewhere else.
float2 bloom(float2 q, float t, float n) {
    float at = t * .30 + n * .5, i = floor(at), age = fract(at);
    float2 mid = (float2(hash(float3(i, n, 1.)), hash(float3(i, n, 2.))) - .5) * 1.1;
    float r = length(q - mid) + (noise(float3(q * 3.2, i + n * 9.)) - .5) * .34;
    float edge = r - 1.05 * sqrt(age), fade = smoothstep(0., .12, age) * (1. - age);
    return float2(smoothstep(.10, -.45, edge), exp(-edge * edge / .014)) * fade;
}
float3 paint(float2 q, float t, float energy) {
    // The washes curl around the middle, first one way, then the other.
    float turn = (.7 * sin(t * .45) + .8 * energy) * exp(-dot(q, q) * 1.3);
    q = float2(q.x * cos(turn) - q.y * sin(turn), q.x * sin(turn) + q.y * cos(turn));
    float tide = .05 * sin(t * .31);   // warm and cool take turns
    float a = flow(q * .72, t), b = flow(q * .78 + 11.4, t * .8 + 9.) + tide, c = flow(q * .66 + 23.7, t * .6 + 17.) + tide;
    float3 col = mix(float3(.45, .57, .71), float3(.59, .72, .67), smoothstep(.28, .70, a));
    col = mix(col, float3(.84, .63, .61), smoothstep(.40, .77, b) * .95);
    col = mix(col, float3(.93, .83, .70), smoothstep(.45 - .10 * energy, .80 - .10 * energy, c));
    col = mix(col, float3(.53, .47, .66), smoothstep(.46, .16, b) * .8);
    float2 wet = bloom(q, t, 0.) + bloom(q, t, 1.);
    col = mix(col, float3(.97, .93, .88), min(.55, wet.x * (.26 + .20 * energy)));
    return col * (1. - .055 * pool(a, .50) - .06 * pool(b, .56) - .06 * min(1., wet.y));
}
// Now and then the waves gather into two soft strokes, up and to the left,
// where the logo has its eyes, and run apart again. 0 to 1.
float eyes(float2 q, float t) {
    float age = fract(t / 4.4 + .45), k = smoothstep(.42, .62, age) * (1. - smoothstep(.80, .98, age));
    if (k <= 0.) return 0.;
    float2 drift = float2(noise(float3(q * 2.1, t * 1.3)), noise(float3(q * 2.1 + 5.7, t * 1.3))) - .5;
    q += drift * mix(1.1, .16, k);
    float d = min(length(float2(q.x + .34, max(abs(q.y + .20) - .13, 0.))),
                  length(float2(q.x - .11, max(abs(q.y + .20) - .13, 0.))));
    return k * smoothstep(.21, .01, d);
}
float box(float2 p, float2 h, float r) { float2 q = abs(p) - h + r; return length(max(q, 0.)) + min(max(q.x, q.y), 0.) - r; }

fragment float4 fmain(V in [[stage_in]], constant U& u [[buffer(0)]]) {
    float2 p = in.pos.xy / u.scale - float2(u.view.x * .5, u.middle);
    float R = u.corner;
    // The voice ripples the edge, only while it is a circle.
    float a = atan2(p.y, p.x);
    float rip = (noise(float3(cos(a) * 1.6, sin(a) * 1.6, u.phase * 2.2)) - .5) * u.level * R * .34 * (1. - u.open);
    // Paint never ends in a perfect line.
    float wet = (noise(float3(p * .09, 3.)) - .5) * .9 * (1. - u.open);
    float d = box(p, u.half_, R) - rip - wet;
    float inside = saturate(.5 - d * u.scale);

    float c = cos(u.spin), s = sin(u.spin);
    float2 q = p / R;
    float2 qs = mix(float2(c*q.x - s*q.y, s*q.x + c*q.y) , q * float2(.22, .34), u.open);
    float3 col = paint(qs, u.phase, u.energy);
    // Not turned with the paint: a face stays upright.
    col = mix(col, col * float3(.50, .48, .62), eyes(q, u.phase) * .62 * (1. - u.open));
    float grain = noise(float3(in.pos.xy * .55, 1.)) - .5 + .6 * (noise(float3(in.pos.xy * .17, 5.)) - .5);
    float rim = exp(-max(-d, 0.) / 2.4);

    float3 ball = col * (1. + .07 * u.energy) * (1. - .05 * q.y);   // flat light from above
    ball = ball * (1. - .13 * rim) + grain * .05;
    // Opened: the same paint as a deep, quiet wash that white text reads on.
    float3 field = float3(.290, .325, .385) + (col - .62) * .34 + grain * .022 + col * rim * .12;
    float3 rgb = mix(ball, field, smoothstep(.25, .92, u.open));

    // A thin wash bleeding into the paper around it, stronger when awake.
    float od = max(d, 0.);
    float edge = smoothstep(0., 14., min(min(in.pos.x / u.scale, u.view.x - in.pos.x / u.scale),
                                         min(in.pos.y / u.scale, u.view.y - in.pos.y / u.scale)));
    float g = (mix(.06, .26, u.energy) + u.level * .25) * (1. - .75 * u.open) * exp(-od / mix(5., 7., u.energy)) * (1. - inside) * edge;
    float shadow = .22 * exp(-max(box(p - float2(0., 3.), u.half_, R), 0.) / 7.) * (1. - inside) * edge;
    float4 orb = float4(rgb * inside + col * g, saturate(inside + g + shadow * (1. - g)));
    // The microphone is open: a green ring around the shape, wider with the voice.
    float ring = u.ear * edge * saturate(1.6 + 1.6 * u.level - abs(d - 6. - 2. * u.level));
    return mix(orb, float4(.20, .84, .45, 1.), ring);
}
"""
