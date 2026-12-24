struct Uniforms {
    res: vec2f,
    time: f32,
    fade: f32,
    seed: f32,
    // 1 on the main monitor (and in the preview), 0 on the others.
    main_screen: f32,
    // Where this screen's centre sits from the main one's, in main screen heights (y up), its
    // height relative to it, and a seed that all screens share.
    offset: vec2f,
    scale: f32,
    world: f32,
    // How fast things move; 1 is as designed.
    pace: f32,
    koi: f32,
    water_drops: f32,
}

@group(0) @binding(0) var<uniform> u: Uniforms;
@group(0) @binding(1) var<storage, read> data: array<f32>;

@vertex
fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {
    let uv = vec2f(f32((i << 1u) & 2u), f32(i & 2u));
    return vec4f(uv * 2.0 - 1.0, 0.0, 1.0);
}

fn hash(n: f32) -> f32 {
    var x = bitcast<u32>(n + 1.5);
    x = (x ^ (x >> 16u)) * 0x45d9f3bu;
    x = (x ^ (x >> 16u)) * 0x45d9f3bu;
    x = x ^ (x >> 16u);
    return f32(x >> 8u) / 16777216.0;
}

fn hash2(a: f32, b: f32) -> f32 {
    return hash(a + hash(b) * 4099.0);
}

// Smooth 1D value noise.
fn noise(x: f32) -> f32 {
    let i = floor(x);
    let f = x - i;
    return mix(hash(i), hash(i + 1.0), f * f * (3.0 - 2.0 * f));
}

const RIPPLES = 196u;

fn noise2(p: vec2f) -> f32 {
    let i = floor(p);
    let f = smoothstep(vec2f(0.0), vec2f(1.0), p - i);
    return mix(mix(hash2(i.x, i.y), hash2(i.x + 1.0, i.y), f.x),
               mix(hash2(i.x, i.y + 1.0), hash2(i.x + 1.0, i.y + 1.0), f.x), f.y);
}

// How far the water surface tilts the view, and the glint on ripple crests.
fn water(p: vec2f) -> vec3f {
    var offset = vec2f(sin(p.y * 17.0 + u.time * 0.9), sin(p.x * 13.0 - u.time * 0.7)) * 0.0022;
    var glint = 0.0;
    for (var i = 0u; i < u32(data[1]); i++) {
        let at = RIPPLES + i * 4u;
        let d = p - vec2f(data[at], data[at + 1u]);
        let age = data[at + 2u];
        let r = length(d);
        let x = r - age * 0.16;
        let fade = data[at + 3u] * (1.0 - age / 5.0);
        let wave = sin(x * 150.0) * exp(-x * x * 900.0) * fade;
        offset += d / max(r, 0.001) * wave * 0.012;
        glint += max(wave, 0.0) * 0.11;
    }
    return vec3f(offset, glint);
}

fn pond_floor(p: vec2f) -> vec3f {
    let stones = noise2(p * 9.0) * 0.6 + noise2(p * 23.0) * 0.4;
    var col = mix(vec3f(0.010, 0.040, 0.042), vec3f(0.035, 0.085, 0.066), stones);
    // Wavering light on the bottom.
    let w = vec2f(noise2(p * 4.0 + u.time * 0.13), noise2(p * 4.0 - u.time * 0.11 + 7.0));
    let n = noise2(p * 7.0 + w * 3.0);
    col += vec3f(0.035, 0.065, 0.045) * pow(1.0 - abs(n * 2.0 - 1.0), 7.0);
    return col;
}

struct Fish {
    body: f32,  // coverage of body, tail and head
    fin: f32,   // coverage of the see-through fins
    s: f32,     // 0 at the nose, 1 at the tail root
    side: f32,  // -1..1 across the body
}

fn swim_shape(p: vec2f, at: u32, soft: f32) -> Fish {
    var out = Fish(0.0, 0.0, 0.0, 0.0);
    let len = data[at + 4u];
    let d = p - vec2f(data[at], data[at + 1u]);
    if (dot(d, d) > len * len) {
        return out;
    }
    let head = vec2f(data[at + 2u], data[at + 3u]);
    // s runs backwards from the nose, t sideways, both in body lengths.
    let s = 0.5 - dot(d, head) / len;
    var t = dot(d, vec2f(-head.y, head.x)) / len;
    let back = clamp(s, 0.0, 1.35);
    t -= sin(data[at + 5u] - back * 4.2) * 0.085 * back * back;
    t += data[at + 6u] * 0.16 * (back - 0.35) * (back - 0.35);

    let e = soft / len;
    var width = 0.0;
    if (s > 0.0 && s < 0.36) {
        width = 0.135 * sqrt(max(0.0, 1.0 - pow((0.36 - s) / 0.36, 2.0)));
    } else if (s >= 0.36 && s <= 1.0) {
        width = mix(0.135, 0.028, smoothstep(0.36, 1.0, s));
    }
    if (width > 0.0) {
        out.body = smoothstep(width + e, width - e, abs(t));
        out.s = s;
        out.side = t / width;
    }
    // Tail: a forked fan.
    if (s > 0.94 && s < 1.32) {
        let k = (s - 0.94) / 0.38;
        let spread = 0.025 + 0.13 * k;
        let cut = 0.11 * max(0.0, (k - 0.45) / 0.55);
        out.fin = smoothstep(spread + e, spread - e, abs(t)) * smoothstep(cut - 2.0 * e, cut, abs(t))
                * (1.0 - smoothstep(0.85, 1.0, k));
    }
    // Pectoral and pelvic fins.
    for (var k = 0; k < 2; k++) {
        let along = select(0.33, 0.66, k == 1);
        let size = select(1.0, 0.6, k == 1);
        let flap = sin(data[at + 5u] * 1.0 + f32(k)) * 0.15;
        var q = vec2f(s - along, abs(t) - 0.14 * size - 0.01);
        let a = 0.75 + flap;
        q = vec2f(q.x * cos(a) + q.y * sin(a), -q.x * sin(a) + q.y * cos(a));
        let r = length(q / (vec2f(0.11, 0.048) * size));
        out.fin = max(out.fin, smoothstep(1.0 + e * 12.0, 1.0 - e * 12.0, r));
    }
    return out;
}

fn markings(f: Fish, variety: f32) -> vec3f {
    let kind = i32(variety);
    let k = fract(variety) * 71.0;
    let q = vec2f(f.s * 5.5 + k, f.side * 1.6 + k * 1.7);
    let n = noise2(q) + 0.3 * noise2(q * 2.6);
    let m = noise2(q * 1.7 + 19.0) + 0.3 * noise2(q * 4.0);

    let white = vec3f(0.86, 0.84, 0.78);
    let red = vec3f(0.88, 0.22, 0.03);
    let black = vec3f(0.035, 0.03, 0.035);
    var col = white;
    switch kind {
        case 0: { col = mix(white, red, smoothstep(0.62, 0.68, n)); }
        case 1: {
            col = mix(white, red, smoothstep(0.66, 0.72, n));
            col = mix(col, black, smoothstep(0.84, 0.89, m));
        }
        case 2: { col = mix(vec3f(0.95, 0.55, 0.05), vec3f(1.0, 0.76, 0.25), n * 0.7); }
        case 3: { col = mix(black, red, smoothstep(0.66, 0.73, n)); }
        default: {
            let cap = smoothstep(0.075, 0.055, length(vec2f((f.s - 0.17) * 1.1, f.side * 0.1)));
            col = mix(white, red, cap);
        }
    }
    return col;
}

fn lily(p: vec2f, col: vec3f) -> vec3f {
    let aspect = u.res.x / u.res.y;
    var out = col;
    // Pads gather around two corners and bob gently.
    for (var i = 0; i < 9; i++) {
        let k = f32(i) * 13.0 + u.seed;
        let corner = select(vec2f(0.06, 0.12), vec2f(aspect - 0.08, 0.86), i % 2 == 0);
        // Each pad drifts slowly across the pond and comes back on the other side.
        let span = aspect + 0.4;
        let start = corner.x + (hash(k) - 0.5) * 0.42 + 0.2;
        let x = fract((start + u.time * (0.004 + 0.002 * hash(k + 5.0))) / span) * span - 0.2;
        let c = vec2f(x - (hash(k) - 0.5) * 0.42, corner.y) + (vec2f(hash(k), hash(k + 1.0)) - 0.5) * vec2f(0.42, 0.3)
              + 0.004 * vec2f(sin(u.time * 0.4 + k), cos(u.time * 0.33 + k));
        let r = 0.045 + 0.05 * hash(k + 2.0);
        let d = p - c;
        let turn = hash(k + 3.0) * 6.283 + 0.06 * sin(u.time * 0.2 + k);
        let q = vec2f(d.x * cos(turn) + d.y * sin(turn), -d.x * sin(turn) + d.y * cos(turn));
        let notch = q.x > 0.0 && abs(q.y) < q.x * 0.22;
        let dist = length(d);
        out *= 1.0 - 0.45 * smoothstep(r * 1.15, r * 0.8, length(p - c - vec2f(0.022, -0.028)));
        if (dist < r && !notch) {
            let vein = pow(abs(cos(atan2(q.y, q.x) * 6.0)), 30.0) * 0.35;
            var pad = mix(vec3f(0.035, 0.17, 0.075), vec3f(0.08, 0.27, 0.085), hash(k + 4.0));
            pad *= 0.8 + 0.3 * noise2(d * 60.0) + vein * dist / r;
            out = mix(out, pad, smoothstep(r, r - 0.003, dist));
        }
        // A couple of them are in flower.
        if (i < 3) {
            let petal = r * 0.42 * (0.62 + 0.38 * abs(cos(atan2(q.y, q.x) * 4.0)));
            if (dist < petal) {
                out = mix(vec3f(0.95, 0.62, 0.74), vec3f(0.96, 0.9, 0.9), dist / petal);
                if (dist < r * 0.09) { out = vec3f(0.95, 0.75, 0.15); }
            }
        }
    }
    return out;
}

fn scene(p: vec2f) -> vec3f {
    let soft = 1.2 / u.res.y;
    let w = water(p);
    let q = p + w.xy;
    var col = pond_floor(q);
    let count = u32(data[0]);

    for (var i = 0u; i < count; i++) {
        let f = swim_shape(q - vec2f(0.028, -0.04), 4u + i * 8u, 0.012);
        col *= 1.0 - 0.45 * max(f.body, f.fin * 0.5);
    }
    for (var i = 0u; i < count; i++) {
        let at = 4u + i * 8u;
        let f = swim_shape(q, at, soft);
        if (f.body + f.fin <= 0.0) {
            continue;
        }
        let variety = data[at + 7u];
        let base = markings(Fish(1.0, 0.0, f.s, f.side), variety);
        let fin = mix(base, vec3f(0.85, 0.87, 0.85), 0.55);
        col = mix(col, fin, f.fin * 0.5);
        // Rounded back, darker towards the flanks.
        var skin = base * (0.5 + 0.55 * sqrt(max(0.0, 1.0 - f.side * f.side)));
        skin *= 1.0 - 0.12 * smoothstep(0.1, 0.0, abs(f.side)) * step(0.35, f.s);
        let eye = length(vec2f((f.s - 0.1) * 1.0, (abs(f.side) - 0.72) * 0.11));
        skin = mix(skin, vec3f(0.01), smoothstep(0.022, 0.015, eye));
        col = mix(col, skin, f.body);
    }

    // Water tint and ripple glints sit over the fish; lilies float on top.
    col = mix(col, vec3f(0.012, 0.06, 0.065), 0.14) + w.z;
    col = lily(p + w.xy * 0.4, col);
    let edge = (p / vec2f(u.res.x / u.res.y, 1.0) - 0.5) * 2.0;
    return col * (1.0 - 0.3 * dot(edge * edge * edge * edge, vec2f(1.0)));
}

// p: y runs 0 (bottom) to 1 (top), x runs 0 to the aspect ratio.
@fragment
fn fs(@builtin(position) pos: vec4f) -> @location(0) vec4f {
    let p = vec2f(pos.x, u.res.y - pos.y) / u.res.y;
    var col = scene(p);
    col += (fract(52.9829189 * fract(dot(pos.xy, vec2f(0.06711056, 0.00583715)))) - 0.5) / 255.0;
    return vec4f(col * u.fade, 1.0);
}
