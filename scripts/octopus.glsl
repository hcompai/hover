#version 330
// The octopus, a single piece of gel: rays go through it, bend, take its colour, and leave. Colour comes from thickness alone.
// It stands upright (y up, its head a ball of radius 1 around the origin); the camera looks at it from a little above.
uniform float res, zoom, pitchC, pitchS, eyesOn, keysOn, phonesOn;
uniform float cut;          // leave out what is around it
uniform uint pass_;
uniform vec2 middle;        // what the camera looks at
uniform vec3 headAt, skyA, skyB;
uniform vec3 flat_;        // how wide, high and deep the head is, 1 when nothing pushes it
uniform vec3 arm[42];       // six arms, right then left, front to back: seven points each, three curves that follow on
uniform vec4 key;           // how far each key is pressed
#ifdef ARROW
uniform float turn;         // where the light is on its slow round, in radians
#endif
out vec4 o;

const float SQUASH = .555, FAR = 9., LIFT = 1.05, IOR = 1.32, ROUGH = .07, REACH = 1.62;
const vec2 RADIUS = vec2(.2927, .1751), EYE = vec2(.382, .1);
const vec3 EYE_SIZE = vec3(.1547, .2361, .1);
mat3 V;                     // from the octopus to the camera

uint st;
float rnd() { st = st * 747796405u + 2891336453u; uint w = ((st >> ((st >> 28u) + 4u)) ^ st) * 277803737u; return float((w >> 22u) ^ w) / 4294967296.; }
vec3 ball() { float z = rnd() * 2. - 1., a = 6.2831853 * rnd(), r = sqrt(1. - z * z); return vec3(r * cos(a), r * sin(a), z) * pow(rnd(), .3333); }
float smin(float a, float b, float k) { float h = max(k - abs(a - b), 0.) / k; return min(a, b) - h * h * h * k / 6.; }
float egg(vec3 p, vec3 r) { float a = length(p / r), b = length(p / (r * r)); return a * (a - 1.) / max(b, 1e-4); }

// The distance to a curve, and where along it.
vec2 curve(vec3 p, vec3 A, vec3 B, vec3 C) {
  vec3 a = B - A, b = A - 2. * B + C, c = a * 2., d = A - p;
  if (dot(b, b) < 1e-6) b += vec3(1e-3, 0, 0);
  float kk = 1. / dot(b, b), kx = kk * dot(a, b), ky = kk * (2. * dot(a, a) + dot(d, b)) / 3., kz = kk * dot(d, a);
  float P = ky - kx * kx, q = kx * (2. * kx * kx - 3. * ky) + kz, h = q * q + 4. * P * P * P;
  if (h >= 0.) {
    h = sqrt(h); vec2 x = (vec2(h, -h) - q) / 2., uv = sign(x) * pow(abs(x), vec2(1. / 3.));
    float t = clamp(uv.x + uv.y - kx, 0., 1.);
    return vec2(length(d + (c + b * t) * t), t);
  }
  float z = sqrt(-P), v = acos(clamp(q / (P * z * 2.), -1., 1.)) / 3., m = cos(v), n = sin(v) * 1.732050808;
  vec2 t = clamp(vec2(m + m, -n - m) * z - kx, 0., 1.);
  float d0 = length(d + (c + b * t.x) * t.x), d1 = length(d + (c + b * t.y) * t.y);
  return d0 < d1 ? vec2(d0, t.x) : vec2(d1, t.y);
}
float limb(vec3 p, int i) {
  float d = 9.;
  for (int j = 0; j < 3; j++) {
    vec2 a = curve(p, arm[i * 7 + 2 * j], arm[i * 7 + 2 * j + 1], arm[i * 7 + 2 * j + 2]);
    d = min(d, a.x - mix(RADIUS.x, RADIUS.y, smoothstep(-.1, 1., (float(j) + a.y) / 3.)));
  }
  return d;
}
float half_(vec3 p, float body, int first) {
  float k = mix(.1, .46, smoothstep(-1.45, -.75, p.y)), d = body;
  for (int i = 0; i < 3; i++) d = smin(d, limb(p, first + i), i == 0 ? max(k, mix(.16, 1., smoothstep(-1.55, -1., p.y))) : k);
  return d;
}
#ifdef ARROW
// Hover's pointer, a cushion of the same gel: its tip, one wing, the curve between the wings, the other wing.
const vec2 EDGE[12] = vec2[12](vec2(-.6, .68), vec2(.6, .14),
  vec2(.445, .11), vec2(.3429, .0792), vec2(.2529, .0403), vec2(.1751, -.0068), vec2(.1095, -.0619), vec2(.0561, -.1252), vec2(.0148, -.1966), vec2(-.0143, -.276), vec2(-.0311, -.3634),
  vec2(-.12, -.62));
float map(vec3 p) {
  float d = 1e9, s = 1.;
  for (int i = 0, j = 11; i < 12; j = i, i++) {
    vec2 e = EDGE[j] - EDGE[i], w = p.xy - EDGE[i], b = w - e * clamp(dot(w, e) / dot(e, e), 0., 1.); d = min(d, dot(b, b));
    bvec3 c = bvec3(p.y >= EDGE[i].y, p.y < EDGE[j].y, e.x * w.y > e.y * w.x); if (all(c) || all(not(c))) s = -s;
  }
  return (length(vec2(max(s * sqrt(d) + .18, 0.), p.z)) - .38) * .8;
}
#else
float map(vec3 p) {
  p.z /= SQUASH;
  float body = smin((length((p - headAt) / flat_) - 1.) * min(flat_.x, flat_.y), egg(p - vec3(0, -.76, 0) - headAt * .5, vec3(.6, .4, .6)), .34), d = 9.;
  if (p.x > -.4) d = half_(p, body, 0);
  if (p.x < .4) d = min(d, half_(p, body, 3));
  return d * SQUASH;
}
#endif
vec3 normal(vec3 p) { vec2 e = vec2(.0015, -.0015); return normalize(e.xyy * map(p + e.xyy) + e.yyx * map(p + e.yyx) + e.yxy * map(p + e.yxy) + e.xxx * map(p + e.xxx)); }

// The keys and the headphones, all on the circle of the orb. `kind`: 1 to 4 a key, 5 the band, 6 a cup.
float things(vec3 p, out int kind) {
  float d = 9.; kind = 0;
  if (keysOn > .02) {
    vec3 q = V * p - vec3(middle, .30); float r = length(q.xy), a = atan(q.x, -q.y);
    for (int i = 0; i < 4; i++) {
      float at = radians(-51. + 34. * float(i)), mid = 1.480 + .10 * key[i];
      vec3 b = abs(vec3((a - at) * mid, r - mid, q.z)) - vec3(.42, .092, .07) * vec3(mix(.6, 1., keysOn), keysOn, keysOn) + .06;
      float e = length(max(b, 0.)) + min(max(b.x, max(b.y, b.z)), 0.) - .06;
      if (e < d) { d = e; kind = i + 1; }
    }
  }
  if (phonesOn > .02) {
    vec3 q = p - headAt - vec3(0, .06 * (1. - phonesOn), 0); q.x = abs(q.x);
    float band = length(vec2(length(q.xy - vec2(0, -.02)) - 1.115, q.z)) - .062 * phonesOn; if (q.y < 0.) band = 9.;
    float cup = egg(q - vec3(1.10, -.05, .04), vec3(.155, .335, .23) * phonesOn);
    if (band < d) { d = band; kind = 5; }
    if (cup < d) { d = cup; kind = 6; }
  }
  return d;
}
vec3 thing(vec3 p, int kind) {
  int k; vec2 e = vec2(.002, -.002);
  vec3 n = V * normalize(e.xyy * things(p + e.xyy, k) + e.yyx * things(p + e.yyx, k) + e.yxy * things(p + e.yxy, k) + e.xxx * things(p + e.xxx, k));
  float light = .5 + .6 * clamp(.3 + .7 * dot(n, normalize(vec3(-.35, .75, .56))), 0., 1.), rim = pow(1. - clamp(n.z, 0., 1.), 2.5);
  vec3 c = kind == 5 ? vec3(.40, .20, .92) : kind == 6 ? vec3(.66, .50, .98) : kind == 1 || kind == 4 ? vec3(.36, .46, .98) : vec3(.60, .36, .98);
  if (kind > 0 && kind < 5) c = mix(c, vec3(1.05, .93, 1.08), key[kind - 1]);
  return c * light + rim * vec3(.22, .16, .34) + pow(clamp(dot(n, normalize(vec3(-.2, .5, .85))), 0., 1.), 24.) * .16;
}

vec3 inEye(vec3 p) {
  float side = sign(p.x); p -= headAt * vec3(1, 1, SQUASH); p.x = abs(p.x);
  vec3 n = vec3(EYE, sqrt(1. - dot(EYE, EYE))); p -= n * vec3(1, 1, SQUASH) * .95; n = normalize(n / vec3(1, 1, SQUASH));
  vec3 b = normalize(vec3(0, n.z, -n.y)), t = cross(b, n);
  return vec3(dot(p, t) * side, dot(p, b), dot(p, n));
}
float eyes(vec3 p) { return eyesOn > 0. ? egg(inEye(p), EYE_SIZE) : 9.; }
vec3 iris(vec3 p) {
  vec2 q = inEye(p).xy / EYE_SIZE.xy;
  vec3 c = mix(vec3(.006, .002, .02), vec3(.2, .05, .62), smoothstep(.15, -1.05, q.y) * smoothstep(.45, 1., length(q)) * .24);
  return c + vec3(1.2, 1.16, 1.25) * smoothstep(1., .8, length((q - vec2(-.28, .44)) / vec2(.27, .21))) + vec3(.52, .42, .77) * smoothstep(1., .7, length((q - vec2(.3, -.4)) / vec2(.13, .095)));
}

float hash(vec3 p) { p = fract(p * .3183099 + .1) * 17.; return fract(p.x * p.y * p.z * (p.x + p.y + p.z)); }
float noise(vec3 x) {
  vec3 i = floor(x), f = fract(x); f = f * f * (3. - 2. * f); vec2 e = vec2(1, 0);
  return mix(mix(mix(hash(i), hash(i + e.xyy), f.x), mix(hash(i + e.yxy), hash(i + e.xxy), f.x), f.y), mix(mix(hash(i + e.yyx), hash(i + e.xyx), f.x), mix(hash(i + e.yxx), hash(i + e.xxx), f.x), f.y), f.z);
}
#ifdef ARROW
// The colours of the octopus from its head to its arms, without its ink: at this size it would look like dirt.
float along(vec3 p) { return p.y - .3 * p.x + .16 * sin(turn + 1.6 * p.x); }
vec3 sigma(vec3 p) {
  float y = along(p); vec3 s = mix(vec3(.62, 1.95, .07), vec3(.34, 2.05, .12), smoothstep(-.6, .8, y));
  return 1.6 * mix(s, vec3(2.3, 1.02, .05), .9 * smoothstep(-.15, -1.2, y));
}
vec3 glow(vec3 p) { return .58 * mix(vec3(.12, .1, .85), vec3(.62, .1, .75), smoothstep(-.9, .8, along(p))); }
float haze(vec3 p) { return .8; }
vec3 hazeColor(vec3 p) { return mix(vec3(.2, .06, .98), vec3(.62, .12, .9), smoothstep(-.8, .8, along(p))); }
const vec2 SKIN = vec2(3.2, .065);
#else
const vec2 SKIN = vec2(2.1, .045);
// Ink thinned in the gel.
float ink(vec3 p) { vec3 q = (p * vec3(.8, 1.05, .8) + vec3(3.1, 1.7, .4)) * 1.3; return smoothstep(.22, .78, noise(q * 1.2 + 2.6 * vec3(noise(q), noise(q + 5.2), noise(q + 9.7)))); }
// A raised arm keeps the colours of one that hangs.
float height(vec3 p) { return mix(p.y, -1.2, smoothstep(1.03, 1.24, length((p - headAt * vec3(1, 1, SQUASH)) / vec3(1, 1, SQUASH))) * smoothstep(-.8, -.45, p.y)); }
// What the gel keeps of each colour, by place.
vec3 sigma(vec3 p) {
  float y = height(p), wide = length(p.xz), q = ink(p), swirl = .75 * mix(1., .45, smoothstep(-.7, -1.1, y));
  vec3 s = mix(vec3(.6, 2.05, .07), vec3(.42, 2., .12), smoothstep(-.95, .85, y + .22 * p.x - .1 * p.z));
  s = mix(s, vec3(2.3, 1.02, .05), smoothstep(.55, REACH, length(p + vec3(0, .75, 0))) * smoothstep(-.15, -1.15, y + .1 * wide));
  s *= mix(vec3(1), mix(vec3(.62, 1.05, 1.6), vec3(1.45, .95, .6), q), swirl) * mix(1., .55 + 1.05 * q, swirl);
  return s * 1.2 * mix(3., 1., smoothstep(-1.75, -.25, y - .16 * wide)) * mix(1., mix(.36, 1., smoothstep(.1, .95, wide)), smoothstep(-.25, -.85, y));
}
vec3 glow(vec3 p) { float y = height(p); return .36 * mix(vec3(.1, .1, .8), vec3(.55, .1, .75), smoothstep(-1.1, .9, y + .35 * p.x)) * max(smoothstep(1.25, .1, length(p)), .35 * smoothstep(-.7, -1., y)); }
// A little light scattered at the neck, which hides where the arms begin.
float haze(vec3 p) { return 2.6 * smoothstep(-.18, -.72, p.y) * smoothstep(-1.85, -1.2, p.y); }
vec3 hazeColor(vec3 p) {
  vec3 c = mix(vec3(.165, .045, .98), vec3(.56, .085, .86), smoothstep(-.95, .85, p.y + .22 * p.x - .1 * p.z));
  c = mix(c, vec3(.15, .4, 1.02), smoothstep(.75, REACH, length(p + vec3(0, .75, 0))) * smoothstep(-.15, -1.15, p.y + .1 * length(p.xz)));
  return c * mix(mix(1.22, .74, ink(p)), 1.14, smoothstep(-.3, -.75, p.y));
}
#endif

vec3 sky(vec3 d) {
  vec3 c = mix(mix(skyB, skyA, .5 + .5 * d.y) * .85 + .06, vec3(.1, .07, .2), smoothstep(.35, .95, d.z) * .85);
  return c + vec3(2.6, 2.52, 2.6) * smoothstep(.7, .98, dot(d, normalize(vec3(-.42, .8, .42)))) + vec3(.217, .175, .35) * smoothstep(.8, 1., dot(d, normalize(vec3(.93, .2, .25))));
}
// The light that still comes across the octopus, and its colour.
vec3 through(vec3 p, vec3 d) {
  float t = .02; vec3 tr = vec3(1);
  for (int i = 0; i < 60 && t < 7.; i++) { vec3 q = p + d * t; float m = map(q); if (m < 0.) { float s = max(-m, .03); tr *= exp(-sigma(q) * s * .62); t += s; } else t += max(m, .02); }
  return tr;
}
vec3 ground(vec3 p) {
  vec2 q = ((V * p).xy * FAR / (FAR + LIFT) - middle) / (1.907 * zoom);
  vec3 a = through(p, normalize(vec3(-.12, .46, 1.05) + ball() * .3) * V), b = through(p, normalize(vec3(0, 0, 1) + ball() * .98) * V);
  return mix(skyA, skyB, clamp(.5 - .5 * q.y, 0., 1.)) * (a * .7 + b * .33);
}

void main() {
  V = transpose(mat3(1, 0, 0, 0, pitchC, -pitchS, 0, pitchS, pitchC));
  st = uint(gl_FragCoord.x) * 1973u + uint(gl_FragCoord.y) * 9277u + pass_ * 26699u; rnd(); st ^= pass_ * 7919u; rnd();
  vec2 u = ((gl_FragCoord.xy + vec2(rnd(), rnd()) - .5) / res * 2. - 1.) * 2.3704 * zoom + middle;
  vec3 eye = vec3(middle, FAR), d = normalize(vec3(u, 0) - eye), p = (eye + d * (FAR - 3.2) / -d.z) * V, acc = vec3(0), thr = vec3(1);
  d = d * V;
  bool inside = false; float lit = 1., seen = 0.;
  for (int b = 0; b < 8; b++) {
    float t = 0.; bool hit = false; int kind = 0;
    if (!inside) {
      vec3 pv = V * p, dv = V * d; float tg = dv.z < -.001 ? (-LIFT - pv.z) / dv.z : 1e9;
      for (int i = 0; i < 120; i++) {
        vec3 q = p + d * t; int k; float m = map(q), e = things(q, k);
        if (min(m, e) < .0009) { hit = true; kind = e < m ? k : 0; break; }
        t += min(m, e) * .85; if (t > tg || t > 12.) break;
      }
      if (!hit && cut > 0. && seen == 0.) break;
      if (!hit) { acc += thr * (tg < 14. ? ground(p + d * tg) : sky(dv)); break; }
      seen = 1.; p += d * t;
      if (kind > 0) { acc += thr * thing(p, kind); break; }
    } else {
      vec3 tr = vec3(1), em = vec3(0); bool eyed = false; t = rnd() * .012;
      for (int i = 0; i < 130 && t < 5.; i++) {
        vec3 q = p + d * t; float m = -map(q), e = eyes(q);
        if (e < .0015) { eyed = true; break; }
        if (m < .0007 && t > .004) break;
        float s = clamp(min(m, e) * .85, .0025, .034), hz = haze(q);
        // A skin barely smoked: nothing from the front, slate blue along the edge.
        float skin = SKIN.x * (1. - smoothstep(.0135, SKIN.y, m));
        em += tr * (glow(q) + hz * hazeColor(q) * lit + skin * vec3(.085, .105, .27)) * s;
        tr *= exp(-(sigma(q) + hz + skin) * s); t += s;
      }
      acc += thr * em; thr *= tr; p += d * t;
      if (eyed) { acc += thr * iris(p); break; }
    }
    vec3 n = normal(p), m = normalize(n + ball() * ROUGH); if (dot(m, n) < .05) m = n;
    if (!inside) {
      lit = .52 + .62 * clamp(.35 + .65 * dot(V * n, normalize(vec3(-.35, .75, .56))), 0., 1.);
      float f = .035 + .965 * pow(1. - max(dot(-d, m), 0.), 5.); bool back = rnd() < (b == 0 ? .5 : f);
      if (b == 0) thr *= 2. * (back ? f : 1. - f);   // both ways from the first face: far less grain
      if (back) { d = reflect(d, m); p += n * .004; } else { d = refract(d, m, 1. / IOR); p -= n * .004; inside = true; }
    } else {
      vec3 r = refract(d, -m, IOR); float f = .035 + .965 * pow(1. - max(dot(d, m), 0.), 5.);
      if (dot(r, r) < .01 || rnd() < f) { d = reflect(d, -m); p -= n * .004; } else { d = r; p += n * .004; inside = false; }
    }
    if (b > 3) { float q = clamp(max(thr.r, max(thr.g, thr.b)), .05, 1.); if (rnd() > q) break; thr /= q; }
  }
  o = vec4(min(acc, vec3(9)), seen);
}
