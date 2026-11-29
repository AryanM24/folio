// Easing and timing. Every value on screen is a pure function of time, so any frame renders the same on any page.
export const clamp = (v, a = 0, b = 1) => Math.min(b, Math.max(a, v));
export const lerp = (a, b, k) => a + (b - a) * k;
export const outCubic = (k) => 1 - (1 - k) ** 3;
export const outQuint = (k) => 1 - (1 - k) ** 5;
export const expoOut = (k) => (k >= 1 ? 1 : 1 - 2 ** (-9 * k));
// Progress of a tween that starts at `a` and lasts `d` seconds.
export const p = (t, a, d, curve = outCubic) => curve(clamp((t - a) / d));

// CSS-style cubic-bezier, solved numerically, so motion uses the same curves as design tools.
export function bezier(x1, y1, x2, y2) {
  const cx = 3 * x1, bx = 3 * (x2 - x1) - cx, ax = 1 - cx - bx;
  const cy = 3 * y1, by = 3 * (y2 - y1) - cy, ay = 1 - cy - by;
  const x = (u) => ((ax * u + bx) * u + cx) * u, y = (u) => ((ay * u + by) * u + cy) * u;
  const dx = (u) => (3 * ax * u + 2 * bx) * u + cx;
  return (k) => {
    if (k <= 0) return 0;
    if (k >= 1) return 1;
    let u = k;
    for (let i = 0; i < 8; i++) { const e = x(u) - k, d = dx(u); if (Math.abs(e) < 1e-6 || Math.abs(d) < 1e-6) break; u -= e / d; }
    return y(clamp(u));
  };
}
// A long deceleration with no overshoot (springs read as cheap), and a smooth in-out for exits and camera moves.
export const glide = bezier(0.16, 1, 0.3, 1);
export const ease = bezier(0.65, 0, 0.35, 1);
// Numbers that look random but are the same on every frame and every renderer page.
export const rand = (seed) => { const x = Math.sin(seed * 127.1 + 311.7) * 43758.5453; return x - Math.floor(x); };
// The one transform every moving layer uses: perspective() keeps Chrome moving it smoothly instead of snapping to
// whole pixels, and a layer at rest keeps the same compositing path, so it never pops when it lands.
export const move = (x = 0, y = 0, scale = 1) =>
  `perspective(100px) translate3d(${x.toFixed(3)}px, ${y.toFixed(3)}px, 0)${scale === 1 ? "" : ` scale(${scale.toFixed(5)})`}`;
