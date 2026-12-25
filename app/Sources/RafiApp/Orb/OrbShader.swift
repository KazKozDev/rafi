/// Compiled when the app starts, so a build needs no Metal toolchain.
/// One shape for every state: a steering wheel whose rim stretches into the
/// frame of a text field, and down into a card. It is matte watercolour:
/// honey, sunflower, tangerine and coral run into each other. `make_icon.swift` draws the app icon and the logo with it.
let orbShader = """
#include <metal_stdlib>
using namespace metal;
struct U { float2 view; float2 half_; float phase; float energy; float level; float open; float press; float scale; float steer; float corner; float middle; float ear; float side; float horn; float wake; };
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
float box(float2 p, float2 h, float r) { float2 q = abs(p) - h + r; return length(max(q, 0.)) + min(max(q.x, q.y), 0.) - r; }
float smin(float a, float b, float k) { float h = saturate(.5 + .5 * (b - a) / k); return mix(b, a, h) - k * h * (1. - h); }
float2 turned(float2 q, float a) { float c = cos(a), s = sin(a); return float2(c * q.x + s * q.y, c * q.y - s * q.x); }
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
    // Honey and sunflower, tangerine and a little coral, and light.
    float3 col = mix(float3(.95, .68, .16), float3(.99, .79, .25), smoothstep(.28, .70, a));
    col = mix(col, float3(.95, .51, .19), smoothstep(.42, .74, b) * .92);
    col = mix(col, float3(.99, .86, .47), smoothstep(.49 - .10 * energy, .82 - .10 * energy, c) * .85);
    col = mix(col, float3(.92, .43, .29), smoothstep(.40, .16, b) * .8);
    float2 wet = bloom(q, t, 0.) + bloom(q, t, 1.);
    col = mix(col, float3(1., .93, .66), min(.55, wet.x * (.26 + .20 * energy)));
    return col * (1. - .055 * pool(a, .50) - .06 * pool(b, .56) - .06 * min(1., wet.y));
}
// The steering wheel, 1 = its radius. It has two gaps, never three: two small
// ones and a big one make a face. Opened, the rim runs out into the frame of the field.
float wheel(float2 p, float2 q, constant U& u) {
    float loose = 1. - .7 * smoothstep(0., .6, u.open);
    // Paint never ends in a perfect line, and the voice ripples it.
    float wet = ((noise(float3(q * 3.1, 3.)) - .5) * .040 + (noise(float3(q * 2.2, u.phase * 2.2)) - .5) * u.level * .06) * loose;
    float t = mix(.135, .045, smoothstep(0., .8, u.open));
    float rim = abs(box(p, u.half_ - t * u.side, max(u.corner - t * u.side, 1.)) / u.side) - t;
    float r = length(q);
    // Wings: two arms that hang from the hub.
    float hold = smin(length(q - float2(0., .06)) - .27, max(abs(q.y - .05 - .34 * q.x * q.x) - .092 - .03 * abs(q.x), r - .80), .14);
    hold -= .06 * u.horn * smoothstep(.6, .2, r);
    return smin(rim, hold + 1.3 * smoothstep(0., .45, u.open), .13) + wet;
}
fragment float4 fmain(V in [[stage_in]], constant U& u [[buffer(0)]]) {
    float2 p = in.pos.xy / u.scale - float2(u.view.x * .5, u.middle);
    float shut = 1. - smoothstep(0., .45, u.open), opened = smoothstep(.10, .70, u.open);
    float2 q = p / u.side, turn = turned(q, u.steer * shut);
    float d = box(p, u.half_, u.corner), hole = saturate(.5 - d * u.scale) * opened;
    float3 col = paint(mix(turn * 1.15, q * float2(.22, .34), u.open), u.phase, u.energy);
    // It wakes up: a wave of light paint runs from the hub over the rim.
    float crest = (length(q) - 1.35 * u.wake) / .20;
    col = mix(col, float3(1., .95, .72), .85 * exp(-crest * crest) * (1. - u.wake) * smoothstep(0., .08, u.wake));
    float grain = noise(float3(in.pos.xy * .55, 1.)) - .5 + .6 * (noise(float3(in.pos.xy * .17, 5.)) - .5);

    float w = wheel(p, turn, u) * u.side, solid = saturate(.5 - w * u.scale);
    float3 ink = col * (1. - .10 * exp(-max(-w, 0.) / 1.3)) + grain * .04;
    // Opened: nearly black, so that white text reads on it.
    float3 field = float3(.110, .108, .102) + grain * .008;

    float edge = smoothstep(0., 14., min(min(in.pos.x / u.scale, u.view.x - in.pos.x / u.scale),
                                         min(in.pos.y / u.scale, u.view.y - in.pos.y / u.scale)));
    float2 low = p - float2(0., 2.);
    float shadow = .07 * smoothstep(5., -3., wheel(low, turned(low / u.side, u.steer * shut), u) * u.side) * edge * (1. - hole);
    float4 c = float4(field * hole, hole);
    c = float4(c.rgb * (1. - shadow), shadow + c.a * (1. - shadow));
    c = float4(saturate(ink) * solid + c.rgb * (1. - solid), solid + c.a * (1. - solid));
    // The microphone is open: a ring around the shape, wider with the voice. A
    // brush draws it once round from the top; closed, it breathes softly.
    float round_ = fract(atan2(p.x, -p.y) / 6.28318 + 1.), drawn = u.wake * 1.12;
    float tip = 1. - smoothstep(drawn - .12, drawn, round_);
    float brush = (noise(float3(normalize(p + .001) * 1.7, u.phase * 1.4)) - .5) * (.6 + 1.8 * u.level) * (1. - u.open);
    float breath = sin(u.phase * 6.5) * smoothstep(.96, 1., u.wake) * (1. - u.open);
    float ring = saturate(1.15 + 1.2 * u.level + .30 * breath + brush + tip * (1. - tip) - abs(d - 6. - .8 * breath - 2. * u.level)) * tip * (.92 + .08 * breath);
    // Each loud word sends a thin ring further out.
    float far = fract(u.phase * 1.3), echo = saturate(1. - abs(d - 9. - 9. * far)) * (1. - far) * saturate(u.level * 1.5) * (1. - u.open);
    float3 glow = mix(float3(.96, .56, .14), float3(.99, .76, .20), noise(float3(normalize(p + .001) * 1.4, u.phase * .7)));
    return mix(c, float4(glow, 1.), u.ear * edge * max(ring, echo * .8));
}
"""
