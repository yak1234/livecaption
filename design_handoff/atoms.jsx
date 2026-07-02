// Small shared visual atoms used across screens.

const { useState, useEffect, useRef, useMemo } = React;

// Striped SVG placeholder for video thumbnails / poster art.
// Encodes title + hue into a deterministic stripe pattern so the library has visual variety
// without needing real artwork. Pro-tool minimal aesthetic — no AI slop.
function ThumbPlaceholder({ title, sub, hue=220, lang='fr', kind='still', aspect='16/9', big=false }) {
  // hash title for a sub-hue variation
  const h2 = (hue + (title?.length||0)*7) % 360;
  const bg = `linear-gradient(135deg, oklch(0.16 0.02 ${hue}) 0%, oklch(0.11 0.015 ${h2}) 100%)`;
  const stripe = `repeating-linear-gradient(115deg, transparent 0 22px, rgba(255,255,255,0.025) 22px 23px)`;
  const isArabic = lang === 'ar';
  return (
    <div style={{
      position:'relative', width:'100%', aspectRatio:aspect, overflow:'hidden',
      borderRadius:8, background:bg, isolation:'isolate',
      border:'1px solid var(--line)',
    }}>
      <div style={{position:'absolute',inset:0,background:stripe,mixBlendMode:'screen'}} />
      {/* glyph */}
      <div style={{
        position:'absolute', inset:0, display:'flex', alignItems:'center', justifyContent:'center',
        opacity:.18, color:'#fff',
        fontFamily: isArabic ? 'var(--arabic)' : 'var(--sans)',
        fontWeight:700, fontSize: big ? 220 : 88, letterSpacing:'-.04em',
        textTransform: isArabic ? 'none' : 'uppercase',
      }}>{(title||'?').slice(0, isArabic ? 2 : 2)}</div>
      {/* meta corner */}
      <div style={{
        position:'absolute', left:10, top:10,
        font:'500 9.5px/1 var(--mono)', color:'rgba(255,255,255,.55)',
        letterSpacing:'.08em', textTransform:'uppercase',
      }}>{kind}</div>
      <div style={{
        position:'absolute', right:10, top:10,
        font:'500 9.5px/1 var(--mono)', color:'rgba(255,255,255,.55)',
      }}>{(LANG_FLAG[lang]||{}).code}</div>
      {/* footer label */}
      {sub && (
        <div style={{
          position:'absolute', left:10, bottom:10, right:10,
          font:'500 10px/1.2 var(--mono)', color:'rgba(255,255,255,.45)',
          letterSpacing:'.04em',
          overflow:'hidden', textOverflow:'ellipsis', whiteSpace:'nowrap'
        }}>{sub}</div>
      )}
      {/* faint corner-frame */}
      <svg style={{position:'absolute',inset:0,pointerEvents:'none'}} width="100%" height="100%">
        <rect x="0.5" y="0.5" width="99.5%" height="99.5%" rx="7" fill="none" stroke="rgba(255,255,255,0.04)" />
      </svg>
    </div>
  );
}

function LangChip({ lang, size='sm' }) {
  const meta = LANG_FLAG[lang] || LANG_FLAG.fr;
  const sm = size === 'sm';
  return (
    <span style={{
      display:'inline-flex', alignItems:'center', gap:5,
      padding: sm ? '2px 6px' : '3px 8px',
      borderRadius:4,
      background:'rgba(255,255,255,.04)',
      border:'1px solid var(--line)',
      font: `500 ${sm?9.5:10.5}px/1 var(--mono)`,
      letterSpacing:'.06em',
      color:'var(--ink-2)',
    }}>
      <span style={{width:5,height:5,borderRadius:'50%',background:meta.tag,opacity:.85}} />
      {meta.code}
    </span>
  );
}

function Badge({ children, tone='default' }) {
  const toneStyle = {
    default: { bg:'rgba(255,255,255,.05)', fg:'var(--ink-2)', bd:'var(--line)' },
    accent:  { bg:'color-mix(in oklch, var(--accent) 12%, transparent)', fg:'var(--accent)', bd:'color-mix(in oklch, var(--accent) 22%, transparent)' },
    live:    { bg:'color-mix(in oklch, var(--live) 18%, transparent)',  fg:'var(--live)',  bd:'color-mix(in oklch, var(--live) 30%, transparent)' },
    warn:    { bg:'color-mix(in oklch, var(--warn) 14%, transparent)',  fg:'var(--warn)',  bd:'color-mix(in oklch, var(--warn) 28%, transparent)' },
    good:    { bg:'color-mix(in oklch, var(--good) 14%, transparent)',  fg:'var(--good)',  bd:'color-mix(in oklch, var(--good) 28%, transparent)' },
  }[tone] || {};
  return (
    <span style={{
      display:'inline-flex', alignItems:'center', gap:5,
      padding:'2px 6px', borderRadius:4,
      background:toneStyle.bg, color:toneStyle.fg,
      border:`1px solid ${toneStyle.bd}`,
      font:'500 9.5px/1 var(--mono)', letterSpacing:'.08em', textTransform:'uppercase',
    }}>{children}</span>
  );
}

// Icon — line icons only, sized to match Geist's stroke weight feel
function Icon({ name, size=14, stroke=1.5, style }) {
  const props = { width:size, height:size, viewBox:'0 0 24 24', fill:'none', stroke:'currentColor', strokeWidth:stroke, strokeLinecap:'round', strokeLinejoin:'round', style };
  const I = {
    library:   <><rect x="3" y="3" width="7" height="7" rx="1"/><rect x="14" y="3" width="7" height="7" rx="1"/><rect x="3" y="14" width="7" height="7" rx="1"/><rect x="14" y="14" width="7" height="7" rx="1"/></>,
    live:      <><path d="M5 12a7 7 0 0 1 14 0"/><path d="M8 12a4 4 0 0 1 8 0"/><circle cx="12" cy="12" r="1.4" fill="currentColor"/></>,
    decks:     <><path d="M4 7l8-4 8 4-8 4-8-4z"/><path d="M4 12l8 4 8-4"/><path d="M4 17l8 4 8-4"/></>,
    settings:  <><circle cx="12" cy="12" r="3"/><path d="M19.4 15a1.6 1.6 0 0 0 .3 1.7l.1.1a2 2 0 0 1-2.8 2.8l-.1-.1a1.6 1.6 0 0 0-1.7-.3 1.6 1.6 0 0 0-1 1.5V21a2 2 0 0 1-4 0v-.1a1.6 1.6 0 0 0-1-1.5 1.6 1.6 0 0 0-1.7.3l-.1.1a2 2 0 0 1-2.8-2.8l.1-.1a1.6 1.6 0 0 0 .3-1.7 1.6 1.6 0 0 0-1.5-1H3a2 2 0 0 1 0-4h.1a1.6 1.6 0 0 0 1.5-1 1.6 1.6 0 0 0-.3-1.7l-.1-.1a2 2 0 0 1 2.8-2.8l.1.1a1.6 1.6 0 0 0 1.7.3H9a1.6 1.6 0 0 0 1-1.5V3a2 2 0 0 1 4 0v.1a1.6 1.6 0 0 0 1 1.5 1.6 1.6 0 0 0 1.7-.3l.1-.1a2 2 0 0 1 2.8 2.8l-.1.1a1.6 1.6 0 0 0-.3 1.7V9a1.6 1.6 0 0 0 1.5 1H21a2 2 0 0 1 0 4h-.1a1.6 1.6 0 0 0-1.5 1z"/></>,
    play:      <><polygon points="6 4 20 12 6 20 6 4" fill="currentColor" stroke="none"/></>,
    pause:     <><rect x="6" y="4" width="4" height="16" fill="currentColor" stroke="none"/><rect x="14" y="4" width="4" height="16" fill="currentColor" stroke="none"/></>,
    skipBack:  <><polygon points="19 20 9 12 19 4" fill="currentColor" stroke="none"/><line x1="5" y1="19" x2="5" y2="5"/></>,
    skipFwd:   <><polygon points="5 4 15 12 5 20" fill="currentColor" stroke="none"/><line x1="19" y1="5" x2="19" y2="19"/></>,
    back10:    <><path d="M3 12a9 9 0 1 0 3-6.7"/><polyline points="3 4 3 9 8 9"/><text x="12" y="15" fontSize="7" fontFamily="Geist Mono" fill="currentColor" stroke="none" textAnchor="middle">10</text></>,
    fwd10:     <><path d="M21 12a9 9 0 1 1-3-6.7"/><polyline points="21 4 21 9 16 9"/><text x="12" y="15" fontSize="7" fontFamily="Geist Mono" fill="currentColor" stroke="none" textAnchor="middle">10</text></>,
    loop:      <><polyline points="17 1 21 5 17 9"/><path d="M3 11V9a4 4 0 0 1 4-4h14"/><polyline points="7 23 3 19 7 15"/><path d="M21 13v2a4 4 0 0 1-4 4H3"/></>,
    speed:     <><path d="M21 12a9 9 0 1 1-9-9"/><polyline points="12 7 12 12 16 14"/></>,
    star:      <><polygon points="12 2 15 9 22 9.3 16.5 14 18.5 21 12 17 5.5 21 7.5 14 2 9.3 9 9 12 2"/></>,
    starF:     <><polygon points="12 2 15 9 22 9.3 16.5 14 18.5 21 12 17 5.5 21 7.5 14 2 9.3 9 9 12 2" fill="currentColor"/></>,
    bookmark:  <><path d="M19 21l-7-5-7 5V5a2 2 0 0 1 2-2h10a2 2 0 0 1 2 2z"/></>,
    search:    <><circle cx="11" cy="11" r="7"/><line x1="21" y1="21" x2="16.5" y2="16.5"/></>,
    plus:      <><line x1="12" y1="5" x2="12" y2="19"/><line x1="5" y1="12" x2="19" y2="12"/></>,
    grid:      <><rect x="3" y="3" width="7" height="7"/><rect x="14" y="3" width="7" height="7"/><rect x="3" y="14" width="7" height="7"/><rect x="14" y="14" width="7" height="7"/></>,
    list:      <><line x1="8" y1="6" x2="21" y2="6"/><line x1="8" y1="12" x2="21" y2="12"/><line x1="8" y1="18" x2="21" y2="18"/><line x1="3" y1="6" x2="3.01" y2="6"/><line x1="3" y1="12" x2="3.01" y2="12"/><line x1="3" y1="18" x2="3.01" y2="18"/></>,
    chevDown:  <><polyline points="6 9 12 15 18 9"/></>,
    chevRight: <><polyline points="9 18 15 12 9 6"/></>,
    chevLeft:  <><polyline points="15 18 9 12 15 6"/></>,
    sliders:   <><line x1="4" y1="21" x2="4" y2="14"/><line x1="4" y1="10" x2="4" y2="3"/><line x1="12" y1="21" x2="12" y2="12"/><line x1="12" y1="8" x2="12" y2="3"/><line x1="20" y1="21" x2="20" y2="16"/><line x1="20" y1="12" x2="20" y2="3"/><line x1="1" y1="14" x2="7" y2="14"/><line x1="9" y1="8" x2="15" y2="8"/><line x1="17" y1="16" x2="23" y2="16"/></>,
    captions:  <><rect x="3" y="5" width="18" height="14" rx="2"/><path d="M7 13a2 2 0 0 0 3 1"/><path d="M14 13a2 2 0 0 0 3 1"/></>,
    radio:     <><circle cx="12" cy="12" r="2"/><path d="M4.9 4.9a10 10 0 0 1 14.2 0"/><path d="M7.8 7.8a6 6 0 0 1 8.5 0"/><path d="M19.1 4.9a10 10 0 0 1 0 14.2"/><path d="M16.2 7.8a6 6 0 0 1 0 8.5"/></>,
    tv:        <><rect x="2" y="6" width="20" height="13" rx="2"/><polyline points="7 3 12 6 17 3"/></>,
    yt:        <><rect x="2" y="6" width="20" height="12" rx="3"/><polygon points="10 9 15 12 10 15 10 9" fill="currentColor" stroke="none"/></>,
    cam:       <><polygon points="23 7 16 12 23 17 23 7"/><rect x="1" y="5" width="15" height="14" rx="2"/></>,
    folder:    <><path d="M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/></>,
    download:  <><path d="M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4"/><polyline points="7 10 12 15 17 10"/><line x1="12" y1="15" x2="12" y2="3"/></>,
    check:     <><polyline points="20 6 9 17 4 12"/></>,
    x:         <><line x1="18" y1="6" x2="6" y2="18"/><line x1="6" y1="6" x2="18" y2="18"/></>,
    pip:       <><rect x="3" y="4" width="18" height="14" rx="2"/><rect x="12" y="11" width="7" height="5" rx="1" fill="currentColor"/></>,
    fullscreen:<><polyline points="4 9 4 4 9 4"/><polyline points="20 9 20 4 15 4"/><polyline points="4 15 4 20 9 20"/><polyline points="20 15 20 20 15 20"/></>,
    vol:       <><polygon points="11 5 6 9 2 9 2 15 6 15 11 19 11 5"/><path d="M15.5 8.5a5 5 0 0 1 0 7"/><path d="M18.5 5.5a9 9 0 0 1 0 13"/></>,
    cpu:       <><rect x="4" y="4" width="16" height="16" rx="2"/><rect x="9" y="9" width="6" height="6"/><line x1="9" y1="2" x2="9" y2="4"/><line x1="15" y1="2" x2="15" y2="4"/><line x1="9" y1="20" x2="9" y2="22"/><line x1="15" y1="20" x2="15" y2="22"/><line x1="20" y1="9" x2="22" y2="9"/><line x1="20" y1="15" x2="22" y2="15"/><line x1="2" y1="9" x2="4" y2="9"/><line x1="2" y1="15" x2="4" y2="15"/></>,
    mic:       <><rect x="9" y="2" width="6" height="12" rx="3"/><path d="M5 11a7 7 0 0 0 14 0"/><line x1="12" y1="18" x2="12" y2="22"/></>,
    waveform:  <><line x1="2" y1="12" x2="2" y2="12"/><line x1="6" y1="8" x2="6" y2="16"/><line x1="10" y1="4" x2="10" y2="20"/><line x1="14" y1="9" x2="14" y2="15"/><line x1="18" y1="6" x2="18" y2="18"/><line x1="22" y1="11" x2="22" y2="13"/></>,
    cloud:     <><path d="M17 18h2a4 4 0 0 0 0-8 6 6 0 0 0-11.5-1.5A4 4 0 0 0 7 18h2"/><polyline points="8 14 12 10 16 14"/><line x1="12" y1="10" x2="12" y2="21"/></>,
    book:      <><path d="M4 4h12a4 4 0 0 1 4 4v12H8a4 4 0 0 1-4-4z"/><path d="M4 16a4 4 0 0 1 4-4h12"/></>,
  };
  return <svg {...props}>{I[name] || I.settings}</svg>;
}

// Tiny LED — used to indicate live signal, GPU, etc.
function LED({ color='var(--good)', pulse=false }) {
  return (
    <span style={{
      display:'inline-block', width:6, height:6, borderRadius:'50%',
      background:color, boxShadow:`0 0 6px ${color}`,
      animation: pulse ? 'led-pulse 1.4s ease-in-out infinite' : 'none',
    }} />
  );
}

// Inject a few keyframes once
(function(){
  if (document.getElementById('atoms-keyframes')) return;
  const s = document.createElement('style');
  s.id = 'atoms-keyframes';
  s.textContent = `
    @keyframes led-pulse{0%,100%{opacity:.55}50%{opacity:1}}
    @keyframes caret{0%,100%{opacity:0}50%{opacity:1}}
    @keyframes captionIn{from{opacity:0;transform:translateY(4px)}to{opacity:1;transform:translateY(0)}}
    @keyframes shimmer{0%{background-position:-200px 0}100%{background-position:200px 0}}
  `;
  document.head.appendChild(s);
})();

// IconButton
function IconBtn({ icon, label, onClick, active=false, danger=false, size=32, children, title }) {
  const [h,setH] = useState(false);
  const bg = active ? 'rgba(255,255,255,.07)' : (h ? 'rgba(255,255,255,.04)' : 'transparent');
  const fg = danger ? 'var(--live)' : (active ? 'var(--ink)' : 'var(--ink-2)');
  return (
    <button onClick={onClick} onMouseEnter={()=>setH(true)} onMouseLeave={()=>setH(false)} title={title||label} style={{
      appearance:'none', border:'1px solid '+(active?'var(--line-2)':'transparent'),
      background:bg, color:fg, width:size, height:size, borderRadius:8,
      display:'inline-flex',alignItems:'center',justifyContent:'center',cursor:'pointer',
      transition:'background .12s, color .12s, border-color .12s'
    }}>
      {icon && <Icon name={icon} size={size>=40?18:15} />}
      {children}
    </button>
  );
}

// Button (text)
function Btn({ children, onClick, kind='default', size='md', icon, style }) {
  const [h,setH] = useState(false);
  const sizes = {
    sm: { pad:'5px 10px', fs:11.5, ih:13 },
    md: { pad:'7px 12px', fs:12.5, ih:14 },
    lg: { pad:'10px 16px', fs:13.5, ih:15 },
  }[size] || {};
  const kinds = {
    default: {
      bg: h?'rgba(255,255,255,.06)':'rgba(255,255,255,.035)',
      fg:'var(--ink)', bd:'var(--line-2)',
    },
    primary: {
      bg: h?'color-mix(in oklch, var(--accent) 22%, transparent)':'color-mix(in oklch, var(--accent) 14%, transparent)',
      fg:'var(--accent)', bd:'color-mix(in oklch, var(--accent) 32%, transparent)',
    },
    ghost: {
      bg: h?'rgba(255,255,255,.04)':'transparent',
      fg:'var(--ink-2)', bd:'transparent',
    },
    danger: {
      bg: h?'color-mix(in oklch, var(--live) 20%, transparent)':'color-mix(in oklch, var(--live) 10%, transparent)',
      fg:'var(--live)', bd:'color-mix(in oklch, var(--live) 28%, transparent)',
    },
  }[kind];
  return (
    <button onClick={onClick} onMouseEnter={()=>setH(true)} onMouseLeave={()=>setH(false)} style={{
      appearance:'none', border:`1px solid ${kinds.bd}`,
      background:kinds.bg, color:kinds.fg,
      padding:sizes.pad, borderRadius:7,
      font:`500 ${sizes.fs}px/1 var(--sans)`, letterSpacing:'-.01em',
      display:'inline-flex', alignItems:'center', gap:6, cursor:'pointer',
      transition:'background .12s, border-color .12s',
      ...style,
    }}>
      {icon && <Icon name={icon} size={sizes.ih} />}
      {children}
    </button>
  );
}

// Kbd
function Kbd({ children }){
  return <span style={{
    display:'inline-flex',alignItems:'center',justifyContent:'center',
    minWidth:18, height:18, padding:'0 5px',
    borderRadius:4, border:'1px solid var(--line-2)',
    background:'rgba(255,255,255,.03)',
    font:'500 10px/1 var(--mono)', color:'var(--ink-2)',
  }}>{children}</span>;
}

Object.assign(window, { ThumbPlaceholder, LangChip, Badge, Icon, LED, IconBtn, Btn, Kbd });
