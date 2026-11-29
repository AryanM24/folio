import React from "react";
import { AbsoluteFill, Img, Sequence, staticFile, useCurrentFrame, interpolate } from "remotion";
import { Abs, Bar, C, Cursor, D, F, FD, Icon, Key, MONO, Page, SERIF, Scene, Window, lerp, p, typed } from "./ui";

// Scene lengths in frames at 30 fps; scenes overlap by OV frames so they cross-fade.
const OV = 10;
const DUR = [150, 120, 150, 180, 140, 130, 100];
const STARTS = DUR.map((_, i) => DUR.slice(0, i).reduce((a, b) => a + b, 0) - OV * i);
export const TOTAL = STARTS[6] + DUR[6];

// Wallpaper.jpg from the workspace screenshot, used as raw footage and as a file thumbnail.
const Wallpaper: React.FC<{ w: number; h: number; style?: React.CSSProperties }> = ({ w, h, style }) => {
  const s = w / 198;
  return <div style={{ width: w, height: h, backgroundImage: `url(${staticFile("workspace-dark.png")})`, backgroundSize: `${1600 * s}px ${1030 * s}px`, backgroundPosition: `${-1336 * s}px ${-(466 + 20) * s}px`, ...style }} />;
};

/* ------------------------------------------------------------------ 1. Menu bar shelf */
const S1 = () => {
  const f = useCurrentFrame();
  const glyphX = 1384, dropX = 1382, dropY = 168;
  // Cursor carries the file: up to the menu bar icon, then into the shelf.
  const a = p(f, 8, 46), b = p(f, 58, 20);
  const cx = lerp(lerp(300, glyphX, a), dropX, b), cy = lerp(lerp(560, 26, a), dropY, b);
  const grab = p(f, 4, 6) * (1 - p(f, 78, 4));
  const open = p(f, 46, 14);
  const dropped = p(f, 76, 6);
  const prog = p(f, 82, 26);
  const done = p(f, 110, 8);
  const chipO = (1 - dropped) * p(f, 0, 8);
  const chipScale = lerp(1, 0.5, b);
  return (
    <Scene dur={DUR[0]} label="Drop a file on the menu bar. It converts.">
      <Img src={staticFile("workspace-dark.png")} style={{ position: "absolute", inset: 0, width: 1600, height: 1000, objectFit: "cover", opacity: 0.22, filter: "blur(10px)" }} />
      {/* menu bar */}
      <Abs style={{ left: 0, right: 0, top: 0, height: 44, background: "rgba(30,30,34,.85)", borderBottom: `1px solid ${C.sep}`, fontFamily: F, fontSize: 15, color: C.muted, display: "flex", alignItems: "center", padding: "0 24px", gap: 26 }}>
        <b style={{ color: C.fg, fontWeight: 600 }}>Finder</b><span>File</span><span>Edit</span><span>View</span><span>Go</span><span>Window</span>
      </Abs>
      <Abs style={{ left: 1300, top: 11, color: C.muted }}><Icon d={D.search} size={20} /></Abs>
      <Abs style={{ left: glyphX - 17, top: 5, width: 34, height: 34, borderRadius: 8, background: `rgba(255,255,255,${0.18 * open})`, display: "grid", placeItems: "center" }}>
        <svg width="22" height="22" viewBox="17 14 32 37"><path d="M20 16H40L46 22V24H28V30H40V38H28V48H20Z" fill={C.fg} /><path d="M40 16V22H46Z" fill={C.accent} /></svg>
        <svg width="34" height="34" viewBox="0 0 34 34" style={{ position: "absolute", inset: 0, opacity: prog > 0 && done < 1 ? 1 : 0, transform: "rotate(-90deg)" }}>
          <circle cx="17" cy="17" r="15" fill="none" stroke={C.accent} strokeWidth="2" strokeLinecap="round" pathLength={1} strokeDasharray={`${prog} 1`} />
        </svg>
      </Abs>
      <Abs style={{ left: 1420, top: 0, height: 44, display: "flex", alignItems: "center", fontFamily: F, fontSize: 15, color: C.fg }}>Thu 27 Nov  9:41</Abs>

      {/* shelf */}
      <Abs style={{ left: 1212, top: 52, width: 340, opacity: open, transform: `scale(${lerp(0.96, 1, open)})`, transformOrigin: "172px 0", background: C.surface, borderRadius: 18, boxShadow: `0 0 0 1px #2E2E31, 0 30px 70px rgba(0,0,0,.7)`, padding: 14, fontFamily: F }}>
        <div style={{ height: 150, borderRadius: 12, border: `1.5px dashed ${dropped > 0 ? C.accent : "#3a3a40"}`, background: dropped > 0 ? C.accentSoft : "transparent", display: "grid", placeItems: "center", textAlign: "center" }}>
          {done < 1 ? (
            <div>
              <Icon d={D.doc} size={30} color={C.muted} />
              <div style={{ fontSize: 15, fontWeight: 600, marginTop: 6, color: C.fg }}>{dropped > 0 ? "Photo.heic to JPEG" : "Drop files to convert"}</div>
              <div style={{ fontSize: 13, color: C.muted, marginTop: 2 }}>{dropped > 0 ? "Converting" : "or click to choose"}</div>
              {dropped > 0 && <div style={{ width: 170, height: 4, borderRadius: 2, background: "#2e2e33", margin: "12px auto 0", overflow: "hidden" }}><div style={{ width: `${prog * 100}%`, height: "100%", background: C.accent }} /></div>}
            </div>
          ) : (
            <div style={{ opacity: done }}>
              <div style={{ width: 34, height: 34, borderRadius: 17, background: C.success, display: "grid", placeItems: "center", margin: "0 auto" }}><Icon d={D.check} size={20} color="#06210f" sw={2.4} /></div>
              <div style={{ fontSize: 15, fontWeight: 600, marginTop: 8 }}>Photo.jpg</div>
              <div style={{ fontSize: 13, color: C.muted, marginTop: 2 }}>Next to the original</div>
            </div>
          )}
        </div>
        <div style={{ fontSize: 13, color: C.muted, margin: "14px 4px 6px" }}>Recent</div>
        {[["Photo.jpg", "−78 %", true], ["Launch clip.mp4", "−82 %", false], ["Q3 report.pdf", "−21 %", false]].map(([n, d, isNew], i) => {
          const hide = isNew ? done : 1;
          return (
            <div key={n as string} style={{ display: i === 0 && done === 0 ? "none" : "flex", alignItems: "center", gap: 10, height: 38, padding: "0 6px", borderRadius: 8, background: isNew ? `rgba(4,133,247,${0.14 * done})` : "transparent", opacity: hide, fontSize: 14 }}>
              <span style={{ width: 16, height: 20, borderRadius: 3, background: "#33333a" }} />
              <span style={{ flex: 1 }}>{n}</span><b style={{ fontWeight: 500, color: isNew ? C.accentFg : C.muted }}>{d}</b>
            </div>
          );
        })}
      </Abs>

      {/* the file */}
      <Abs style={{ left: cx - 56, top: cy + 6, width: 112, opacity: chipO, transform: `scale(${chipScale}) rotate(${lerp(0, -3, grab)}deg)`, transformOrigin: "50% 0", textAlign: "center", fontFamily: F }}>
        <Wallpaper w={112} h={94} style={{ borderRadius: 10, boxShadow: "0 18px 30px rgba(0,0,0,.6), 0 0 0 1px rgba(255,255,255,.12)" }} />
        <div style={{ marginTop: 8, display: "inline-block", fontSize: 14, padding: "3px 8px", borderRadius: 6, background: "rgba(40,40,46,.9)", color: C.fg }}>Photo.heic</div>
      </Abs>
      {/* the result lands where the file started, next to the original */}
      <Abs style={{ left: 244, top: 566, width: 112, opacity: done, transform: `translateY(${lerp(10, 0, done)}px)`, textAlign: "center", fontFamily: F }}>
        <Wallpaper w={112} h={94} style={{ borderRadius: 10, boxShadow: "0 18px 30px rgba(0,0,0,.6), 0 0 0 1px rgba(255,255,255,.12)" }} />
        <div style={{ marginTop: 8, display: "inline-block", fontSize: 14, padding: "3px 8px", borderRadius: 6, background: "rgba(40,40,46,.9)", color: C.fg }}>Photo.jpg</div>
        <div style={{ marginTop: 6, fontSize: 14, color: C.accentFg, fontWeight: 600 }}>−78 %</div>
      </Abs>
      <Cursor x={cx} y={cy} press={grab > 0.5 ? 1 : 0} o={1 - p(f, 112, 10)} />
    </Scene>
  );
};

/* ------------------------------------------------------------------ 2. Command search */
const Row: React.FC<{ icon: string; color?: string; name: string; kind: string; sel?: boolean }> = ({ icon, color = C.muted, name, kind, sel }) => (
  <div style={{ display: "flex", alignItems: "center", gap: 14, height: 54, padding: "0 16px", margin: "0 8px", borderRadius: 12, background: sel ? C.accentSoft : "transparent", boxShadow: sel ? `inset 0 0 0 1px rgba(4,133,247,.35)` : "none" }}>
    <Icon d={icon} size={22} color={color} /><span style={{ flex: 1, fontSize: 19, fontFamily: F, color: C.fg }}>{name}</span><span style={{ fontSize: 15, color: C.muted, fontFamily: F }}>{kind}</span>
  </div>
);
const S2 = () => {
  const f = useCurrentFrame();
  const keys = 1 - p(f, 22, 10);
  const pal = p(f, 18, 14);
  const q = typed("pdf", f, 38, 9);
  const results = p(f, 52, 10);
  const sel = f < 84 ? 0 : f < 96 ? 1 : 2;
  return (
    <Scene dur={DUR[1]} label="⌘K searches everything.">
      <Img src={staticFile("workspace-dark.png")} style={{ position: "absolute", inset: 0, width: 1600, height: 1000, objectFit: "cover", opacity: 0.35, filter: "blur(6px)" }} />
      <AbsoluteFill style={{ background: "rgba(6,6,7,.55)" }} />
      <Abs style={{ left: 0, right: 0, top: 420, display: "flex", justifyContent: "center", gap: 22, opacity: keys, transform: `scale(${lerp(0.94, 1, p(f, 0, 12))})` }}>
        <Key down={p(f, 10, 4) * (1 - p(f, 16, 4))}>⌘</Key><Key down={p(f, 12, 4) * (1 - p(f, 18, 4))}>K</Key>
      </Abs>
      <Abs style={{ left: 410, top: 190, width: 780, opacity: pal, transform: `scale(${lerp(0.97, 1, pal)}) translateY(${lerp(-8, 0, pal)}px)`, transformOrigin: "50% 0", background: C.surface, borderRadius: 22, boxShadow: `0 0 0 1px #2E2E31, 0 40px 90px rgba(0,0,0,.75)`, overflow: "hidden", paddingBottom: 12 }}>
        <div style={{ display: "flex", alignItems: "center", gap: 14, height: 72, padding: "0 24px", borderBottom: `1px solid ${C.sep}` }}>
          <Icon d={D.search} size={26} />
          <span style={{ flex: 1, fontFamily: F, fontSize: 26, color: q ? C.fg : C.muted }}>{q || "Search files, tools and settings"}<span style={{ display: "inline-block", width: 2, height: 28, background: C.accent, marginLeft: 2, verticalAlign: "-5px", opacity: Math.floor(f / 15) % 2 }} /></span>
          <span style={{ fontFamily: F, fontSize: 15, color: C.muted, border: `1px solid ${C.border}`, borderRadius: 8, padding: "3px 8px" }}>⌘K</span>
        </div>
        <div style={{ opacity: results, transform: `translateY(${lerp(8, 0, results)}px)` }}>
          <div style={{ fontFamily: F, fontSize: 14, color: C.muted, padding: "14px 24px 6px" }}>Files</div>
          <Row icon={D.pdf} color="#F0554F" name="Studio proposal.pdf" kind="Recent" sel={sel === 0} />
          <Row icon={D.pdf} color="#F0554F" name="Q3 report.pdf" kind="Documents" />
          <div style={{ fontFamily: F, fontSize: 14, color: C.muted, padding: "14px 24px 6px" }}>Tools</div>
          <Row icon={D.tool} name="Combine PDFs" kind="Tool" sel={sel === 1} />
          <Row icon={D.tool} name="Markdown to PDF" kind="Tool" sel={sel === 2} />
        </div>
      </Abs>
    </Scene>
  );
};

/* ------------------------------------------------------------------ 3. Combine and sign */
const PageA = () => (
  <div style={{ padding: "44px 36px" }}>
    <div style={{ fontSize: 21, fontWeight: 700, letterSpacing: "-0.01em", marginBottom: 18, fontFamily: FD }}>Studio relocation proposal</div>
    <Bar w="92%" /><Bar w="88%" /><Bar w="94%" /><Bar w="60%" mb={26} />
    <div style={{ fontSize: 14, fontWeight: 700, marginBottom: 12 }}>Options</div>
    <Bar w="90%" /><Bar w="84%" /><Bar w="70%" mb={26} />
    <div style={{ height: 70, border: "1px solid #D4D4D8", borderRadius: 4, marginBottom: 26 }} />
    <Bar w="86%" /><Bar w="92%" />
  </div>
);
const PageB = () => (
  <div style={{ padding: "44px 36px" }}>
    <div style={{ fontSize: 21, fontWeight: 700, letterSpacing: "-0.01em", marginBottom: 18, fontFamily: FD }}>Budget</div>
    {[0, 1, 2, 3, 4, 5].map((i) => <div key={i} style={{ display: "flex", gap: 14, padding: "10px 0", borderBottom: "1px solid #E4E4E7" }}><Bar w="46%" mb={0} /><Bar w="18%" mb={0} c="#E4E4E7" /><Bar w="12%" mb={0} c="#E4E4E7" /></div>)}
    <div style={{ marginTop: 26 }}><Bar w="80%" /><Bar w="65%" /></div>
  </div>
);
const S3 = () => {
  const f = useCurrentFrame();
  const join = p(f, 26, 30);
  const tools = p(f, 70, 12);
  const sign = p(f, 96, 36);
  const done = p(f, 134, 10);
  const W = 480, H = 620, cx = 800 - W / 2, top = 200;
  const aX = lerp(cx - 250, cx, join), bX = lerp(cx + 250, cx + 22, join);
  return (
    <Scene dur={DUR[2]} label="Combine PDFs. Sign them.">
      <Abs style={{ left: 0, top: 0 }}>
        <Page w={W} h={H} style={{ left: bX, top: top - 18 * join, opacity: 0.96 }}><PageB /></Page>
        <Page w={W} h={H} style={{ left: aX, top }}>
          <PageA />
          <Abs style={{ left: 36, top: H - 126, width: 200, height: 70 }}>
            <svg width="200" height="70" viewBox="0 0 200 70" fill="none" stroke={C.accent} strokeWidth="3.2" strokeLinecap="round" strokeLinejoin="round">
              <path d="M6 48C20 8 30 8 34 40S46 54 56 30 72 14 78 36C82 50 94 40 102 28 110 16 114 44 126 38S152 22 178 30" pathLength={1} strokeDasharray="1" strokeDashoffset={1 - sign} />
            </svg>
          </Abs>
          <Abs style={{ left: 36, top: H - 60, width: 220, height: 1.5, background: "#A1A1AA" }} />
        </Page>
      </Abs>
      {/* page count after combining */}
      <Abs style={{ left: 800 - 62, top: 850, opacity: p(f, 54, 10), transform: `translateY(${lerp(8, 0, p(f, 54, 10))}px)`, fontFamily: F, fontSize: 16, color: C.fg, background: C.surface, boxShadow: `0 0 0 1px ${C.border}`, borderRadius: 999, padding: "7px 16px" }}>Combined · 2 pages</Abs>
      {/* toolbar */}
      <Abs style={{ left: 800 - 156, top: 96, width: 312, height: 56, opacity: tools, transform: `translateY(${lerp(-10, 0, tools)}px)`, background: C.surface, borderRadius: 999, boxShadow: `0 0 0 1px #2E2E31, 0 20px 40px rgba(0,0,0,.5)`, display: "flex", alignItems: "center", justifyContent: "space-around", padding: "0 14px" }}>
        {[D.cursor, D.pen, D.hl, D.sign, D.redact].map((d, i) => (
          <div key={i} style={{ width: 44, height: 40, borderRadius: 999, display: "grid", placeItems: "center", background: i === 3 && f > 90 ? C.accentSoft : "transparent" }}>
            <Icon d={d} size={22} color={i === 3 && f > 90 ? C.accentFg : C.muted} fill={i === 0 || i === 4 ? (i === 0 ? C.muted : C.muted) : "none"} />
          </div>
        ))}
      </Abs>
      <Abs style={{ left: 800 + 270, top: 560, opacity: done, transform: `translateY(${lerp(8, 0, done)}px)`, display: "flex", alignItems: "center", gap: 10, fontFamily: F, fontSize: 18, color: C.fg, background: C.surface, boxShadow: `0 0 0 1px ${C.border}`, borderRadius: 999, padding: "8px 16px 8px 10px" }}>
        <span style={{ width: 22, height: 22, borderRadius: 11, background: C.success, display: "grid", placeItems: "center" }}><Icon d={D.check} size={14} color="#06210f" sw={2.6} /></span>Signed
      </Abs>
    </Scene>
  );
};

/* ------------------------------------------------------------------ 4. Video timeline */
const Clip: React.FC<{ l: number; r: number; label?: string; kind?: "v" | "t" | "a"; gap?: number; sel?: boolean; o?: number }> = ({ l, r, label, kind = "v", gap = 0, sel, o = 1 }) => {
  const bg = kind === "t" ? "#3a2f5a" : kind === "a" ? "#1f4a3a" : "#2c3a52";
  return (
    <div style={{ position: "absolute", left: `${l}%`, width: `calc(${r - l}% - ${gap}px)`, top: 4, bottom: 4, borderRadius: 7, background: bg, opacity: o, boxShadow: sel ? `0 0 0 2px ${C.accent}` : "inset 0 0 0 1px rgba(255,255,255,.08)", fontFamily: F, fontSize: 13, color: "rgba(255,255,255,.85)", padding: "0 10px", display: "flex", alignItems: "center", overflow: "hidden", whiteSpace: "nowrap" }}>
      {kind === "a" ? <div style={{ position: "absolute", inset: "10px 0", display: "flex", alignItems: "center", gap: 3 }}>{Array.from({ length: 110 }).map((_, i) => <i key={i} style={{ flex: 1, height: `${20 + Math.abs(Math.sin(i * 1.7) * Math.cos(i * 0.31)) * 70}%`, background: "rgba(255,255,255,.28)", borderRadius: 1 }} />)}</div> : label}
    </div>
  );
};
const Slider: React.FC<{ name: string; v: number }> = ({ name, v }) => (
  <div style={{ marginBottom: 22, fontFamily: F }}>
    <div style={{ display: "flex", justifyContent: "space-between", fontSize: 15, color: C.muted, marginBottom: 10 }}><span>{name}</span><span style={{ fontVariantNumeric: "tabular-nums", color: C.fg }}>{(v * 100 - 50 >= 0 ? "+" : "−") + Math.abs(Math.round(v * 100 - 50) / 10).toFixed(1)}</span></div>
    <div style={{ height: 4, borderRadius: 2, background: "#34343a", position: "relative" }}>
      <div style={{ position: "absolute", left: "50%", width: `${Math.abs(v - 0.5) * 100}%`, transform: v < 0.5 ? "translateX(-100%)" : "none", top: 0, bottom: 0, background: C.accent, borderRadius: 2 }} />
      <div style={{ position: "absolute", left: `${v * 100}%`, top: -6, width: 16, height: 16, marginLeft: -8, borderRadius: 8, background: "#fff", boxShadow: "0 2px 6px rgba(0,0,0,.5)" }} />
    </div>
  </div>
);
const S4 = () => {
  const f = useCurrentFrame();
  const ph = lerp(14, 58, p(f, 8, 44)) + (f > 62 ? lerp(0, 0, 1) : 0);
  const playhead = f < 62 ? ph : lerp(58, 44, p(f, 74, 20));
  const cut1 = f >= 40, cut2 = f >= 60;
  const g1 = cut1 ? 3 : 0, g2 = cut2 ? 3 : 0;
  const midGone = p(f, 70, 10);
  const shift = -14 * p(f, 76, 22);
  const grade = p(f, 104, 34);
  const cap = p(f, 134, 12);
  const flash = Math.max(1 - Math.abs(f - 40) / 4, 1 - Math.abs(f - 60) / 4, 0);
  const filter = `saturate(${lerp(0.35, 0.92, grade)}) contrast(${lerp(0.72, 1.04, grade)}) brightness(${lerp(1.22, 0.96, grade)})`;
  const TX = 24 + 52, TW = 1340 - 2 * 24 - 52;
  const px = (pct: number) => TX + (TW * pct) / 100;
  return (
    <Scene dur={DUR[3]} label="Cut, grade and caption on a timeline.">
      <Window x={130} y={96} w={1340} h={776} title="Launch.folio-video">
        {/* preview */}
        <Abs style={{ left: 24, top: 22, width: 800, height: 450, borderRadius: 12, overflow: "hidden", boxShadow: `0 0 0 1px ${C.border}` }}>
          <Wallpaper w={800} h={450} style={{ filter }} />
          <Abs style={{ left: 0, right: 0, bottom: 34, textAlign: "center", opacity: cap, transform: `translateY(${lerp(6, 0, cap)}px)` }}>
            <span style={{ fontFamily: F, fontWeight: 600, fontSize: 28, color: "#fff", background: "rgba(0,0,0,.6)", borderRadius: 8, padding: "6px 14px" }}>drop any file on it</span>
          </Abs>
        </Abs>
        {/* grade */}
        <Abs style={{ left: 856, top: 22, width: 436, height: 450, background: "#1d1d20", borderRadius: 12, padding: "26px 30px", boxShadow: `0 0 0 1px ${C.border}` }}>
          <div style={{ fontFamily: F, fontSize: 17, fontWeight: 600, marginBottom: 26 }}>Grade</div>
          <Slider name="Exposure" v={lerp(0.5, 0.44, grade)} />
          <Slider name="Contrast" v={lerp(0.5, 0.6, grade)} />
          <Slider name="Saturation" v={lerp(0.5, 0.62, grade)} />
          <Slider name="Temperature" v={lerp(0.5, 0.56, grade)} />
        </Abs>
        {/* timeline */}
        <Abs style={{ left: 24, right: 24, top: 496, bottom: 20, fontFamily: F }}>
          <div style={{ display: "flex", justifyContent: "space-between", paddingLeft: 52, height: 22, fontSize: 12, color: C.muted }}>{["00:00", "00:05", "00:10", "00:15"].map((t) => <span key={t}>{t}</span>)}</div>
          {[["V2", 22], ["V1", 22 + 54], ["A1", 22 + 108], ["CC", 22 + 162]].map(([t, y]) => (
            <div key={t as string} style={{ position: "absolute", left: 0, right: 0, top: y as number, height: 48 }}>
              <b style={{ position: "absolute", left: 0, width: 44, top: 0, bottom: 0, display: "grid", placeItems: "center", fontSize: 12, color: C.muted, fontWeight: 600 }}>{t}</b>
              <div style={{ position: "absolute", left: 52, right: 0, top: 0, bottom: 0, background: "#1d1d20", borderRadius: 8 }} />
            </div>
          ))}
          <div style={{ position: "absolute", left: 52, right: 0, top: 22, height: 48 }}><Clip kind="t" l={6} r={22} label="Title" /></div>
          <div style={{ position: "absolute", left: 52, right: 0, top: 76, height: 48 }}>
            <Clip l={0} r={34} label="Intro.mov" gap={3} />
            <Clip l={34} r={44} label="Demo.mov" gap={g1} />
            <Clip l={44} r={58} gap={g2} sel={f >= 64 && midGone < 1} o={1 - midGone} />
            <div style={{ position: "absolute", inset: 0, transform: `translateX(${(TW * shift) / 100}px)` }}>
              <Clip l={58} r={74} gap={3} />
              <Clip l={74} r={100} label="Outro.mov" />
            </div>
          </div>
          <div style={{ position: "absolute", left: 52, right: 0, top: 130, height: 48 }}><Clip kind="a" l={0} r={100} /></div>
          <div style={{ position: "absolute", left: 52, right: 0, top: 184, height: 48 }}>
            {[[4, 24, "So here's the idea"], [36, 56, "drop any file on it"], [62, 84, "and it just opens"]].map(([l, r, t], i) => {
              const o = p(f, 118 + i * 8, 10);
              return <div key={i} style={{ position: "absolute", left: `${l}%`, width: `${(r as number) - (l as number)}%`, top: 4, bottom: 4, borderRadius: 7, background: C.accentSoft, color: C.accentFg, fontSize: 13, padding: "0 10px", display: "flex", alignItems: "center", opacity: o, whiteSpace: "nowrap", overflow: "hidden" }}>{t}</div>;
            })}
          </div>
          <div style={{ position: "absolute", left: 52 + (TW * playhead) / 100 - 52 + 0, top: 18, bottom: -4, width: 0 }}>
            <div style={{ position: "absolute", left: 52 - 1, top: 0, bottom: 0, width: 2, background: C.fg, boxShadow: flash ? `0 0 0 ${flash * 3}px rgba(4,133,247,.5)` : "none" }} />
          </div>
        </Abs>
      </Window>
    </Scene>
  );
};

/* ------------------------------------------------------------------ 5. Agent drives Folio */
const S5 = () => {
  const f = useCurrentFrame();
  const l1 = typed("Turn notes.md into a PDF report", f, 14, 26);
  const tool = p(f, 62, 6);
  const ok = p(f, 74, 4);
  const pdf = p(f, 74, 7);
  const line: React.CSSProperties = { fontFamily: MONO, fontSize: 22, lineHeight: "40px", color: C.fg, whiteSpace: "pre" };
  return (
    <Scene dur={DUR[4]} label="Agents drive Folio over MCP.">
      <Window x={110} y={260} w={780} h={440} title="Terminal">
        <Abs style={{ left: 30, top: 26, right: 30 }}>
          <div style={{ display: "flex", alignItems: "center", gap: 10, marginBottom: 18, fontFamily: F, fontSize: 16, color: C.muted }}>
            <Img src={staticFile("claude.png")} style={{ width: 26, height: 26 }} />Claude Code
          </div>
          <div style={line}><span style={{ color: C.muted }}>{"> "}</span>{l1}<span style={{ opacity: f < 60 ? Math.floor(f / 15) % 2 : 0, color: C.accentFg }}>▌</span></div>
          <div style={{ ...line, opacity: tool, marginTop: 14 }}><span style={{ color: C.accentFg }}>●</span> folio_make_pdf</div>
          <div style={{ ...line, opacity: tool, color: C.muted }}>{"    notes.md"}</div>
          <div style={{ ...line, opacity: ok, color: C.fg, marginTop: 14 }}><span style={{ color: C.success }}>✓</span> notes.pdf</div>
        </Abs>
      </Window>
      <Abs style={{ left: 960, top: 190, opacity: pdf, transform: `scale(${lerp(0.97, 1, pdf)}) translateY(${lerp(10, 0, pdf)}px)`, transformOrigin: "50% 50%" }}>
        <Page w={440} h={580} style={{ left: 0, top: 0 }}>
          <div style={{ padding: "48px 40px" }}>
            <div style={{ fontSize: 13, color: "#71717A", marginBottom: 8 }}>Notes</div>
            <div style={{ fontFamily: FD, fontSize: 30, fontWeight: 700, letterSpacing: "-0.02em", marginBottom: 22 }}>Q3 report</div>
            <Bar w="94%" /><Bar w="88%" /><Bar w="62%" mb={28} />
            <div style={{ fontFamily: FD, fontSize: 16, fontWeight: 700, marginBottom: 12 }}>Highlights</div>
            {[0, 1, 2].map((i) => <div key={i} style={{ display: "flex", gap: 10, alignItems: "center", marginBottom: 12 }}><i style={{ width: 6, height: 6, borderRadius: 3, background: "#18181B" }} /><Bar w={`${80 - i * 12}%`} mb={0} /></div>)}
            <div style={{ marginTop: 26, border: "1px solid #E4E4E7", borderRadius: 6 }}>
              {[0, 1, 2].map((i) => <div key={i} style={{ display: "flex", gap: 12, padding: "10px 12px", borderTop: i ? "1px solid #E4E4E7" : "none" }}><Bar w="40%" mb={0} /><Bar w="20%" mb={0} c="#E4E4E7" /></div>)}
            </div>
          </div>
        </Page>
      </Abs>
    </Scene>
  );
};

/* ------------------------------------------------------------------ 6. LaTeX */
const SRC: [string, string][] = [
  ["\\documentclass{article}", "c"], ["\\usepackage{amsmath}", "c"], ["\\title{On Folding}", "c"], ["\\begin{document}", "c"], ["\\maketitle", "c"],
  ["\\begin{equation}", "c"], ["  e^{i\\pi} + 1 = 0", "m"], ["\\end{equation}", "c"], ["\\end{document}", "c"],
];
const S6 = () => {
  const f = useCurrentFrame();
  const compile = p(f, 62, 6), ready = p(f, 84, 8);
  const spin = (f * 12) % 360;
  return (
    <Scene dur={DUR[5]} label="LaTeX compiles in Folio, coming in 0.2.5.">
      <Window x={130} y={120} w={1340} h={720} title="On Folding.tex">
        <Abs style={{ left: 0, top: 0, width: 640, bottom: 0, background: "#131316", borderRight: `1px solid ${C.sep}`, padding: "28px 0" }}>
          {SRC.map(([t, k], i) => {
            const o = p(f, 8 + i * 5, 6);
            return (
              <div key={i} style={{ display: "flex", fontFamily: MONO, fontSize: 21, lineHeight: "44px", opacity: o }}>
                <span style={{ width: 56, textAlign: "right", paddingRight: 22, color: "#4a4a52" }}>{i + 1}</span>
                <span style={{ color: k === "c" ? C.accentFg : C.fg, whiteSpace: "pre" }}>{t}</span>
              </div>
            );
          })}
        </Abs>
        <Abs style={{ left: 641, right: 0, top: 0, bottom: 0 }}>
          <Abs style={{ right: 24, top: 18, display: "flex", alignItems: "center", gap: 10, fontFamily: F, fontSize: 15, color: C.muted, background: C.surface2, borderRadius: 999, padding: "6px 14px", opacity: compile }}>
            {ready < 1 ? (<><svg width="16" height="16" viewBox="0 0 16 16" style={{ transform: `rotate(${spin}deg)` }}><circle cx="8" cy="8" r="6" fill="none" stroke={C.accent} strokeWidth="2" strokeDasharray="20 40" strokeLinecap="round" /></svg>Compiling</>) : (<><Icon d={D.check} size={16} color={C.success} sw={2.4} />PDF ready</>)}
          </Abs>
          <Page w={400} h={500} style={{ left: 150, top: 82 }} fold={36}>
            <div style={{ fontFamily: SERIF, color: "#18181B", textAlign: "center", paddingTop: 70, opacity: ready }}>
              <div style={{ fontSize: 36, marginBottom: 8 }}>On Folding</div>
              <div style={{ fontSize: 16, color: "#52525B", marginBottom: 56 }}>Folio</div>
              <div style={{ position: "relative", margin: "0 40px", fontSize: 30, fontStyle: "italic" }}>
                e<sup style={{ fontSize: 18 }}>iπ</sup> + 1 = 0
                <span style={{ position: "absolute", right: 0, top: 6, fontSize: 16, fontStyle: "normal" }}>(1)</span>
              </div>
            </div>
          </Page>
        </Abs>
      </Window>
    </Scene>
  );
};

/* ------------------------------------------------------------------ 7. End */
const S7 = () => {
  const f = useCurrentFrame();
  const g = p(f, 6, 18), fold = p(f, 22, 14), t = p(f, 30, 16), u = p(f, 44, 16);
  return (
    <Scene dur={DUR[6]}>
      <Abs style={{ left: 0, right: 0, top: 290, display: "grid", justifyItems: "center", textAlign: "center" }}>
        <svg width="150" height="174" viewBox="17 14 32 37" style={{ opacity: g, transform: `scale(${lerp(0.94, 1, g)})` }}>
          <path d="M20 16H40L46 22V24H28V30H40V38H28V48H20Z" fill={C.fg} />
          <path d="M40 16V22H46Z" fill={C.accent} style={{ opacity: fold, transformOrigin: "46px 22px", transform: `scale(${lerp(0.3, 1, fold)})` }} />
        </svg>
        <div style={{ marginTop: 40, fontFamily: FD, fontWeight: 600, fontSize: 84, letterSpacing: "-0.035em", color: C.fg, opacity: t, transform: `translateY(${lerp(10, 0, t)}px)` }}>One fold. Every file.</div>
        <div style={{ marginTop: 24, fontFamily: F, fontSize: 26, color: C.muted, opacity: u }}>Free · Open source · MIT</div>
        <div style={{ marginTop: 14, fontFamily: MONO, fontSize: 22, color: C.accentFg, opacity: u }}>github.com/AryanM24/folio</div>
      </Abs>
    </Scene>
  );
};

export const Hero: React.FC = () => (
  <AbsoluteFill style={{ background: C.bg }}>
    {[S1, S2, S3, S4, S5, S6, S7].map((S, i) => (
      <Sequence key={i} from={STARTS[i]} durationInFrames={DUR[i]} layout="none"><S /></Sequence>
    ))}
  </AbsoluteFill>
);
