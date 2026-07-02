// Subtitle renderers + word lookup popup.

const { useState: useStateSubs, useEffect: useEffectSubs, useRef: useRefSubs } = React;

// Single token in a target-language line — clickable for dictionary lookup.
function Token({ text, lang, active, onLookup, saved }) {
  const [h, setH] = useStateSubs(false);
  const isArabic = lang === 'ar';
  return (
    <span
      onMouseEnter={()=>setH(true)} onMouseLeave={()=>setH(false)}
      onClick={()=>onLookup(text)}
      style={{
        cursor:'pointer',
        position:'relative',
        padding: isArabic ? '0 1px' : '0 1px',
        borderRadius: 3,
        background: h ? 'color-mix(in oklch, var(--accent) 18%, transparent)' : (saved ? 'color-mix(in oklch, var(--accent) 10%, transparent)' : 'transparent'),
        color: active ? 'var(--ink)' : 'var(--ink-2)',
        transition:'background .1s, color .1s',
        borderBottom: saved ? '1px solid color-mix(in oklch, var(--accent) 45%, transparent)' : '1px solid transparent',
      }}
    >{text}</span>
  );
}

// Render a target-language line as a row of tokens with the surrounding punctuation kept inline.
// `target` is the raw text; `tokens` is the list of words we treat as clickable lookups.
function TargetLine({ target, tokens, lang, active, onLookup, savedSet, layout }) {
  // Walk target text and split around each token (first occurrence per token, then next, etc.).
  // Naive but good enough for the prototype.
  const parts = [];
  let rest = target;
  const isArabic = lang === 'ar';
  tokens.forEach((tok, i) => {
    const idx = rest.indexOf(tok);
    if (idx === -1) { return; }
    if (idx > 0) parts.push({ kind:'text', text: rest.slice(0, idx), key:`t${i}` });
    parts.push({ kind:'tok', text: tok, key:`tk${i}` });
    rest = rest.slice(idx + tok.length);
  });
  if (rest) parts.push({ kind:'text', text: rest, key:'rest' });

  const fontSize = layout === 'reader' ? 24 : (layout === 'overlay' ? 30 : 28);
  const family = isArabic ? 'var(--arabic)' : 'var(--sans)';
  return (
    <div
      dir={isArabic ? 'rtl' : 'ltr'}
      style={{
        font: `500 ${fontSize}px/1.32 ${family}`,
        letterSpacing: isArabic ? '0' : '-.012em',
        color: active ? 'var(--ink)' : 'var(--ink-3)',
        textWrap:'pretty',
        opacity: active ? 1 : 0.55,
        transition:'opacity .25s, color .25s',
      }}>
      {parts.map(p => p.kind === 'tok'
        ? <Token key={p.key} text={p.text} lang={lang} active={active} onLookup={onLookup} saved={savedSet?.has(p.text)} />
        : <span key={p.key} style={{color:'inherit'}}>{p.text}</span>)}
    </div>
  );
}

function NativeLine({ text, active, layout }) {
  const fontSize = layout === 'reader' ? 16 : 17;
  return (
    <div style={{
      font:`400 ${fontSize}px/1.4 var(--sans)`,
      color: active ? 'var(--ink-3)' : 'var(--ink-4)',
      letterSpacing:'-.005em',
      transition:'color .25s',
      textWrap:'pretty',
    }}>{text}</div>
  );
}

// Dictionary popover — anchored to the right rail near where you tapped.
function WordPopover({ word, entry, onClose, onSave, anchor }) {
  if (!word) return null;
  const meta = entry || {
    pos:'—', lemma: word, gloss:'(no entry found)', def:'No dictionary match for this token in the current language pack.', ex:''
  };
  return (
    <div style={{
      position:'absolute',
      left: anchor?.x ?? '50%',
      top:  anchor?.y ?? '50%',
      transform: anchor ? 'translate(-50%, calc(-100% - 12px))' : 'translate(-50%, -50%)',
      width: 320,
      background:'rgba(20,20,24,.92)',
      backdropFilter:'blur(16px) saturate(140%)',
      WebkitBackdropFilter:'blur(16px) saturate(140%)',
      border:'1px solid var(--line-2)',
      borderRadius:10,
      boxShadow:'var(--shadow)',
      padding:'12px 14px 12px',
      zIndex:30,
      animation:'captionIn .14s ease-out',
    }}>
      <div style={{display:'flex',alignItems:'flex-start',justifyContent:'space-between',gap:10}}>
        <div style={{minWidth:0}}>
          <div style={{font:'600 18px/1.1 var(--sans)', color:'var(--ink)'}}>{word}</div>
          <div style={{font:'500 10.5px/1 var(--mono)', color:'var(--ink-3)', marginTop:4, letterSpacing:'.04em'}}>
            {meta.pos.toUpperCase()} · LEMMA → {meta.lemma}
          </div>
        </div>
        <IconBtn icon="x" label="close" onClick={onClose} size={26} />
      </div>
      <div style={{height:1, background:'var(--line)', margin:'10px -14px'}} />
      <div style={{font:'500 14px/1.4 var(--sans)', color:'var(--ink)', marginBottom:6}}>{meta.gloss}</div>
      <div style={{font:'400 12.5px/1.5 var(--sans)', color:'var(--ink-2)'}}>{meta.def}</div>
      {meta.ex && (
        <div style={{marginTop:8, padding:'8px 10px', background:'rgba(255,255,255,.025)', borderRadius:6, borderLeft:'2px solid color-mix(in oklch, var(--accent) 50%, transparent)'}}>
          <div style={{font:'500 9.5px/1 var(--mono)', color:'var(--ink-4)', letterSpacing:'.08em', marginBottom:4}}>EXAMPLE</div>
          <div style={{font:'400 12.5px/1.4 var(--sans)', color:'var(--ink-2)'}}>{meta.ex}</div>
        </div>
      )}
      <div style={{display:'flex', gap:6, marginTop:10, alignItems:'center'}}>
        <Btn icon="plus" kind="primary" size="sm" onClick={()=>onSave(word)}>Save to deck</Btn>
        <Btn size="sm" kind="ghost">Conjugate</Btn>
        <Btn size="sm" kind="ghost">Listen</Btn>
        <div style={{flex:1}} />
        <span style={{font:'500 9.5px/1 var(--mono)', color:'var(--ink-4)', letterSpacing:'.08em'}}>WIKTIONARY</span>
      </div>
    </div>
  );
}

// Layout 1 — stacked under the video (default).
function SubtitleStacked({ script, currentIdx, onLookup, savedSet, dim }) {
  const cur = script.lines[currentIdx];
  const prev = script.lines[currentIdx - 1];
  return (
    <div style={{
      padding:'24px 28px 28px',
      background: dim ? 'rgba(0,0,0,.35)' : 'transparent',
      borderTop:'1px solid var(--line)',
      backdropFilter: dim ? 'blur(8px)' : 'none',
      WebkitBackdropFilter: dim ? 'blur(8px)' : 'none',
    }}>
      <div style={{maxWidth: 920, margin:'0 auto', display:'flex',flexDirection:'column',gap:14}}>
        {prev && (
          <div style={{opacity:.42}}>
            <TargetLine {...prev} lang={script.targetLang} active={false} onLookup={onLookup} savedSet={savedSet} layout="stacked" />
            <NativeLine text={prev.native} active={false} layout="stacked" />
          </div>
        )}
        <div style={{position:'relative'}}>
          <div style={{position:'absolute', left:-18, top:6, width:3, height:'calc(100% - 12px)', background:'var(--accent)', borderRadius:2, opacity:.85}} />
          <TargetLine {...cur} lang={script.targetLang} active onLookup={onLookup} savedSet={savedSet} layout="stacked" />
          <div style={{height:6}} />
          <NativeLine text={cur.native} active layout="stacked" />
        </div>
      </div>
    </div>
  );
}

// Layout 2 — overlay over the video, classic. Compact two-line block sitting on a vignette.
function SubtitleOverlay({ script, currentIdx, onLookup, savedSet }) {
  const cur = script.lines[currentIdx];
  return (
    <div style={{
      position:'absolute', left:0, right:0, bottom:64,
      display:'flex', justifyContent:'center', pointerEvents:'none',
    }}>
      <div style={{
        pointerEvents:'auto',
        maxWidth:'80%',
        padding:'14px 22px 16px',
        textAlign:'center',
        background:'linear-gradient(180deg, rgba(0,0,0,.0), rgba(0,0,0,.55) 30%, rgba(0,0,0,.55))',
        borderRadius:10,
        textShadow:'0 1px 8px rgba(0,0,0,.85)',
      }}>
        <TargetLine {...cur} lang={script.targetLang} active onLookup={onLookup} savedSet={savedSet} layout="overlay" />
        <div style={{height:4}} />
        <NativeLine text={cur.native} active layout="overlay" />
      </div>
    </div>
  );
}

// Layout 3 — reader / transcript panel beside the video.
function SubtitleReader({ script, currentIdx, onLookup, savedSet, onSeek }) {
  const wrapRef = useRefSubs();
  useEffectSubs(() => {
    const el = wrapRef.current?.querySelector('[data-active="true"]');
    if (el) el.parentElement.scrollTop = el.offsetTop - el.parentElement.offsetTop - 80;
  }, [currentIdx]);
  return (
    <div ref={wrapRef} style={{
      flex:1, minHeight:0,
      overflowY:'auto',
      padding:'12px 16px 40px',
    }}>
      <div style={{font:'500 10px/1 var(--mono)', color:'var(--ink-4)', letterSpacing:'.08em', padding:'8px 4px 12px'}}>
        TRANSCRIPT · {script.targetLabel.toUpperCase()} → {script.nativeLabel.toUpperCase()}
      </div>
      {script.lines.map((ln, i) => {
        const active = i === currentIdx;
        const past = i < currentIdx;
        return (
          <div key={i} data-active={active}
            onClick={()=>onSeek?.(i)}
            style={{
              padding:'10px 12px',
              borderRadius:8,
              marginBottom:4,
              cursor:'pointer',
              background: active ? 'color-mix(in oklch, var(--accent) 9%, transparent)' : 'transparent',
              borderLeft: active ? '2px solid var(--accent)' : '2px solid transparent',
              opacity: past && !active ? 0.55 : 1,
              transition:'background .15s, opacity .2s',
            }}>
            <div style={{font:'500 9.5px/1 var(--mono)', color:'var(--ink-4)', marginBottom:4, letterSpacing:'.06em'}}>
              {formatTime(ln.t)}
            </div>
            <TargetLine {...ln} lang={script.targetLang} active={active} onLookup={onLookup} savedSet={savedSet} layout="reader" />
            <div style={{height:4}} />
            <NativeLine text={ln.native} active={active} layout="reader" />
          </div>
        );
      })}
    </div>
  );
}

function formatTime(s){
  s = Math.floor(s);
  const m = Math.floor(s/60), ss = s%60;
  return `${String(m).padStart(2,'0')}:${String(ss).padStart(2,'0')}`;
}

Object.assign(window, { SubtitleStacked, SubtitleOverlay, SubtitleReader, WordPopover, formatTime });
