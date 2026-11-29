import React from "react";
import { Easing, interpolate, useCurrentFrame } from "remotion";

// Folio's tokens (site/styles.css, dark theme). Blue only where something is acted on or folded.
export const C = {
  bg: "#060607", surface: "#18181B", surface2: "#232325", border: "#28282C", sep: "#212124",
  fg: "#FCFCFC", muted: "#9F9FA9", accent: "#0485F7", accentFg: "#61A8FB", accentSoft: "rgba(4,133,247,0.16)",
  success: "#17C964",
};
export const F = '-apple-system, BlinkMacSystemFont, "SF Pro Text", system-ui, sans-serif';
export const FD = '-apple-system, BlinkMacSystemFont, "SF Pro Display", system-ui, sans-serif';
export const MONO = 'ui-monospace, "SF Mono", Menlo, monospace';
export const SERIF = '"New York", "Iowan Old Style", Georgia, "Times New Roman", serif';

export const ease = Easing.bezier(0.25, 1, 0.5, 1);
// 0 to 1 over `d` frames starting at `s`, eased out.
export const p = (f: number, s: number, d: number) =>
  interpolate(f, [s, s + d], [0, 1], { extrapolateLeft: "clamp", extrapolateRight: "clamp", easing: ease });
export const lerp = (a: number, b: number, t: number) => a + (b - a) * t;
export const typed = (text: string, f: number, start: number, cps = 24) =>
  text.slice(0, Math.max(0, Math.floor(((f - start) * cps) / 30)));

export const Abs: React.FC<{ style?: React.CSSProperties; children?: React.ReactNode }> = ({ style, children }) => (
  <div style={{ position: "absolute", ...style }}>{children}</div>
);

// A scene fades and settles in over 10 frames and out over the last 10.
export const Scene: React.FC<{ dur: number; label?: string; children: React.ReactNode }> = ({ dur, label, children }) => {
  const f = useCurrentFrame();
  const o = Math.min(p(f, 0, 10), 1 - p(f, dur - 10, 10));
  const y = lerp(10, 0, p(f, 0, 14));
  return (
    <div style={{ position: "absolute", inset: 0, opacity: o, transform: `translateY(${y}px)` }}>
      {children}
      {label && (
        <div style={{
          position: "absolute", left: 0, right: 0, bottom: 56, textAlign: "center", fontFamily: FD, fontWeight: 500,
          fontSize: 28, letterSpacing: "-0.01em", color: C.muted, opacity: p(f, 14, 14), transform: `translateY(${lerp(6, 0, p(f, 14, 14))}px)`,
        }}>{label}</div>
      )}
    </div>
  );
};

export const Cursor: React.FC<{ x: number; y: number; o?: number; press?: number }> = ({ x, y, o = 1, press = 0 }) => (
  <svg width="30" height="30" viewBox="0 0 24 24" style={{ position: "absolute", left: x - 6, top: y - 3, opacity: o, transform: `scale(${1 - press * 0.1})`, transformOrigin: "6px 3px", filter: "drop-shadow(0 2px 4px rgba(0,0,0,.5))" }}>
    <path d="M6 3l12 9-5.5 1.2L10 19z" fill="#FCFCFC" stroke="#060607" strokeWidth="1.2" strokeLinejoin="round" />
  </svg>
);

export const Icon: React.FC<{ d: string; size?: number; color?: string; sw?: number; fill?: string }> = ({ d, size = 22, color = C.muted, sw = 1.5, fill = "none" }) => (
  <svg width={size} height={size} viewBox="0 0 24 24" fill={fill} stroke={color} strokeWidth={sw} strokeLinecap="round" strokeLinejoin="round"><path d={d} /></svg>
);
export const D = {
  search: "M11 4a7 7 0 1 0 0 14 7 7 0 0 0 0-14zM20 20l-4-4",
  doc: "M14 3H7a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V8zM14 3v5h5",
  pdf: "M14 3H7a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V8zM14 3v5h5M9 13h6M9 17h4",
  folder: "M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z",
  tool: "M4 20 14 10M15 4v3M15 13v3M11 9h3M18 9h3",
  gear: "M12 9a3 3 0 1 0 0 6 3 3 0 0 0 0-6zM12 3v2M12 19v2M3 12h2M19 12h2M5.6 5.6l1.4 1.4M17 17l1.4 1.4M5.6 18.4 7 17M17 7l1.4-1.4",
  sheet: "M5 4h14a2 2 0 0 1 2 2v12a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2zM3 10h18M3 15h18M9 4v16",
  check: "M5 12.5 10 17.5 19 7",
  cursor: "M6 3l12 9-5.5 1.2L10 19z",
  pen: "M4 20l4-1 10-10-3-3L5 16zM13 7l3 3",
  sign: "M3 17c3-1 4-9 6-9s0 9 2 9 3-5 4-5 1 3 3 3 2-2 3-2M3 21h18",
  hl: "M9 4h6l-1 9h-4zM7 20h10M10 13l-1 4h6l-1-4",
  redact: "M4 8h16v8H4z",
};

// A sheet of paper with the brand's folded corner: the top corner is cut and the reverse is Folio Blue.
export const Page: React.FC<{ w: number; h: number; style?: React.CSSProperties; children?: React.ReactNode; fold?: number }> = ({ w, h, style, children, fold = 44 }) => (
  <div style={{ position: "absolute", width: w, height: h, filter: "drop-shadow(0 30px 40px rgba(0,0,0,.55))", ...style }}>
    <div style={{ position: "absolute", inset: 0, background: "#fff", clipPath: `polygon(0 0, ${w - fold}px 0, 100% ${fold}px, 100% 100%, 0 100%)`, overflow: "hidden", fontFamily: F, color: "#18181B" }}>{children}</div>
    <div style={{ position: "absolute", left: w - fold, top: 0, width: fold, height: fold, background: C.accent, clipPath: "polygon(0 0, 0 100%, 100% 100%)" }} />
  </div>
);
export const Bar: React.FC<{ w: number | string; h?: number; c?: string; mb?: number }> = ({ w, h = 8, c = "#D4D4D8", mb = 10 }) => (
  <div style={{ width: w, height: h, background: c, borderRadius: h / 2, marginBottom: mb }} />
);

export const Window: React.FC<{ x: number; y: number; w: number; h: number; title?: string; children?: React.ReactNode; style?: React.CSSProperties }> = ({ x, y, w, h, title, children, style }) => (
  <div style={{ position: "absolute", left: x, top: y, width: w, height: h, background: C.surface, borderRadius: 16, boxShadow: `0 0 0 1px ${C.border}, 0 50px 90px -30px rgba(0,0,0,.9)`, overflow: "hidden", fontFamily: F, color: C.fg, ...style }}>
    <div style={{ height: 44, display: "flex", alignItems: "center", gap: 8, padding: "0 18px", borderBottom: `1px solid ${C.sep}` }}>
      {["#FF5F57", "#FEBC2E", "#28C840"].map((c) => <i key={c} style={{ width: 12, height: 12, borderRadius: 6, background: c, display: "block" }} />)}
      {title && <span style={{ marginLeft: 12, fontSize: 15, color: C.muted }}>{title}</span>}
    </div>
    <div style={{ position: "absolute", left: 0, right: 0, top: 44, bottom: 0 }}>{children}</div>
  </div>
);

export const Key: React.FC<{ children: React.ReactNode; down?: number; size?: number }> = ({ children, down = 0, size = 96 }) => (
  <div style={{ width: size, height: size, borderRadius: size * 0.22, background: C.surface2, boxShadow: `0 0 0 1px ${C.border}, 0 ${lerp(8, 2, down)}px 0 #0d0d0f, 0 ${lerp(16, 6, down)}px 24px rgba(0,0,0,.5)`, transform: `translateY(${down * 6}px)`, display: "grid", placeItems: "center", fontFamily: FD, fontSize: size * 0.4, fontWeight: 500, color: C.fg }}>{children}</div>
);
