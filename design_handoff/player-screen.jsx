// Player screen — video + dual subtitles + controls + ASR sidebar.

function PlayerScreen({ onBack, layout, savedSet, onSave, dimUnderlay, confidenceThreshold }) {
  const script = SCRIPT_FR;
  const [currentIdx, setCurrentIdx] = useState(6); // mid-conversation by default
  const [playing, setPlaying] = useState(true);
  const [speed, setSpeed] = useState(1.0);
  const [looping, setLooping] = useState(false);
  const [popover, setPopover] = useState(null);    // { word, anchor }
  const [rightTab, setRightTab] = useState('asr'); // 'asr' | 'notes' | 'words'
  const stageRef = useRef(null);

  // Mock playback time — clamp to script window
  const t = script.lines[currentIdx]?.t || 0;

  // Looping demo: when looping, auto-loop the current line every few seconds.
  useEffect(() => {
    if (!playing || !looping) return;
    const id = setTimeout(() => { /* visual cue only */ }, 3500);
    return () => clearTimeout(id);
  }, [currentIdx, looping, playing]);

  const handleLookup = (word) => {
    setPopover({ word, anchor: null });
  };
  const handleSaveWord = (word) => {
    onSave(word);
    setPopover(null);
  };

  const showStacked = layout === 'stacked';
  const showOverlay = layout === 'overlay';
  const showReader  = layout === 'reader';

  return (
    <div style={{flex:1, minHeight:0, display:'flex', flexDirection:'column'}}>
      {/* Top bar */}
      <div style={{
        display:'flex', alignItems:'center', gap:12,
        padding:'12px 20px',
        borderBottom:'1px solid var(--line)',
      }}>
        <Btn icon="chevLeft" size="sm" kind="ghost" onClick={onBack}>Library</Btn>
        <Divider2 />
        <div style={{display:'flex',alignItems:'center',gap:8, minWidth:0, overflow:'hidden'}}>
          <Icon name="folder" size={13} style={{color:'var(--ink-4)', flexShrink:0}} />
          <span style={{font:'500 11.5px/1 var(--mono)', color:'var(--ink-3)', letterSpacing:'.02em', whiteSpace:'nowrap', overflow:'hidden', textOverflow:'ellipsis', minWidth:0, flexShrink:1}}>
            local / french / cafe-du-quai / s2
          </span>
          <span style={{font:'500 11.5px/1 var(--mono)', color:'var(--ink-3)', flexShrink:0}}>/</span>
          <span style={{font:'500 12.5px/1 var(--sans)', color:'var(--ink)', letterSpacing:'-.01em', whiteSpace:'nowrap', flexShrink:0}}>{script.videoTitle}</span>
          <span style={{font:'500 11.5px/1 var(--mono)', color:'var(--ink-3)', whiteSpace:'nowrap', overflow:'hidden', textOverflow:'ellipsis', minWidth:0}}>· {script.videoSub}</span>
        </div>
        <div style={{flex:1}} />
        <LangChip lang={script.targetLang} />
        <span style={{color:'var(--ink-4)', font:'500 10px/1 var(--mono)'}}>→</span>
        <LangChip lang={script.nativeLang} />
        <Divider2 />
        <Btn size="sm" kind="ghost" icon="captions">Subs</Btn>
        <Btn size="sm" kind="ghost" icon="pip">PiP</Btn>
        <Btn size="sm" kind="ghost" icon="fullscreen">Full</Btn>
      </div>

      {/* Main split: video+subs / right rail */}
      <div style={{flex:1, minHeight:0, display:'flex'}}>
        {/* LEFT — video + sub area */}
        <div style={{flex:1, minWidth:0, display:'flex', flexDirection:'column'}}>
          <div style={{flex: showReader ? 'none' : 1, display:'flex', flexDirection:'column', minHeight:0}}>
            <div ref={stageRef} style={{
              flex:1, position:'relative',
              background:'#000', display:'flex',
              alignItems:'center', justifyContent:'center',
              minHeight: showReader ? 360 : 0,
            }}>
              {/* video placeholder */}
              <VideoStill title={script.videoTitle} sub={script.videoSub} lang={script.targetLang} />

              {/* overlay subtitles (variant) */}
              {showOverlay && (
                <SubtitleOverlay script={script} currentIdx={currentIdx} onLookup={handleLookup} savedSet={savedSet} />
              )}

              {/* Word popover (positioned relative to stage) */}
              {popover && (
                <div style={{position:'absolute', inset:0, pointerEvents:'none'}}>
                  <div style={{pointerEvents:'auto'}}>
                    <WordPopover
                      word={popover.word}
                      entry={DICT_FR[popover.word] || DICT_FR[popover.word?.toLowerCase()]}
                      anchor={{ x:'50%', y:'50%' }}
                      onClose={()=>setPopover(null)}
                      onSave={handleSaveWord}
                    />
                  </div>
                </div>
              )}

              {/* Loop badge */}
              {looping && (
                <div style={{position:'absolute', top:14, right:14}}>
                  <Badge tone="accent">A→B LOOP · LINE {currentIdx+1}</Badge>
                </div>
              )}

              {/* Live ASR confidence chip (just to show the engine running) */}
              <div style={{position:'absolute', top:14, left:14, display:'flex', gap:6}}>
                <Badge tone="default"><LED color="var(--good)" pulse /> &nbsp; PARAKEET-TDT-1.1B</Badge>
                <Badge>CONF {(0.93).toFixed(2)}</Badge>
              </div>
            </div>

            {/* Stacked subs */}
            {showStacked && (
              <SubtitleStacked script={script} currentIdx={currentIdx} onLookup={handleLookup} savedSet={savedSet} dim={dimUnderlay} />
            )}
          </div>

          {/* Reader transcript fills the remainder */}
          {showReader && (
            <div style={{
              display:'flex', flexDirection:'column', minHeight:0, flex:1,
              borderTop:'1px solid var(--line)',
            }}>
              <SubtitleReader script={script} currentIdx={currentIdx} onLookup={handleLookup} savedSet={savedSet} onSeek={setCurrentIdx} />
            </div>
          )}

          {/* Transport bar */}
          <TransportBar
            script={script}
            currentIdx={currentIdx}
            playing={playing}
            looping={looping}
            speed={speed}
            onSetIdx={setCurrentIdx}
            onTogglePlay={()=>setPlaying(p=>!p)}
            onToggleLoop={()=>setLooping(l=>!l)}
            onSetSpeed={setSpeed}
          />
        </div>

        {/* RIGHT — ASR / notes rail */}
        <div style={{
          width: 340, flexShrink:0,
          borderLeft:'1px solid var(--line)',
          display:'flex', flexDirection:'column',
          background:'var(--bg-1)',
        }}>
          <div style={{display:'flex', padding:'8px 8px 0', gap:2, borderBottom:'1px solid var(--line)'}}>
            <RailTab active={rightTab==='asr'} onClick={()=>setRightTab('asr')} icon="waveform">Engine</RailTab>
            <RailTab active={rightTab==='words'} onClick={()=>setRightTab('words')} icon="book">Words</RailTab>
            <RailTab active={rightTab==='notes'} onClick={()=>setRightTab('notes')} icon="bookmark">Notes</RailTab>
          </div>
          {rightTab === 'asr'   && <ASREngineRail confidenceThreshold={confidenceThreshold} />}
          {rightTab === 'words' && <WordsRail script={script} savedSet={savedSet} />}
          {rightTab === 'notes' && <NotesRail />}
        </div>
      </div>
    </div>
  );
}

function Divider2(){ return <div style={{width:1, height:18, background:'var(--line)'}} />; }

function VideoStill({ title, sub, lang }){
  // A "scene" placeholder — dark gradient with subtle texture suggesting a frame.
  return (
    <div style={{
      width:'100%', height:'100%',
      background:`
        radial-gradient(80% 60% at 30% 35%, oklch(0.18 0.02 220) 0%, transparent 70%),
        radial-gradient(60% 50% at 70% 60%, oklch(0.16 0.02 35) 0%, transparent 70%),
        #050507`,
      position:'relative',
      display:'flex', alignItems:'center', justifyContent:'center',
      overflow:'hidden',
    }}>
      {/* film grain stripe */}
      <div style={{position:'absolute',inset:0,background:'repeating-linear-gradient(0deg, transparent 0 2px, rgba(255,255,255,.012) 2px 3px)'}} />
      <div style={{
        font:'500 11px/1 var(--mono)', color:'rgba(255,255,255,.35)',
        letterSpacing:'.12em', textTransform:'uppercase',
        padding:'8px 14px', borderRadius:6,
        border:'1px solid rgba(255,255,255,.08)',
        background:'rgba(0,0,0,.3)',
      }}>VIDEO FRAME · {LANG_FLAG[lang].code} · {title}</div>
      {/* corners */}
      <Corner pos="tl" /><Corner pos="tr" /><Corner pos="bl" /><Corner pos="br" />
    </div>
  );
}
function Corner({ pos }){
  const map = { tl:{top:12,left:12,bw:'1px 0 0 1px'}, tr:{top:12,right:12,bw:'1px 1px 0 0'}, bl:{bottom:12,left:12,bw:'0 0 1px 1px'}, br:{bottom:12,right:12,bw:'0 1px 1px 0'} };
  const s = map[pos];
  return <div style={{position:'absolute', width:14, height:14, borderColor:'rgba(255,255,255,.18)', borderStyle:'solid', borderWidth:s.bw, top:s.top, bottom:s.bottom, left:s.left, right:s.right}} />;
}

function TransportBar({ script, currentIdx, playing, looping, speed, onSetIdx, onTogglePlay, onToggleLoop, onSetSpeed }){
  const cur = script.lines[currentIdx];
  const total = script.durationSec;
  const elapsed = cur?.t || 0;
  const pct = (elapsed / total) * 100;

  return (
    <div style={{
      padding:'10px 18px 14px',
      borderTop:'1px solid var(--line)',
      background:'var(--bg-1)',
    }}>
      {/* Scrub track */}
      <div style={{display:'flex', alignItems:'center', gap:10, marginBottom:8}}>
        <span style={{font:'500 11px/1 var(--mono)', color:'var(--ink-3)', minWidth:54}}>{formatTime(elapsed)}</span>
        <div style={{flex:1, position:'relative', height:6, display:'flex', alignItems:'center'}}>
          <div style={{position:'absolute', inset:'2px 0', borderRadius:2, background:'rgba(255,255,255,.05)'}} />
          {/* sub line markers */}
          {script.lines.map((ln,i) => (
            <div key={i} style={{
              position:'absolute', left:`${(ln.t/total)*100}%`, top:0, bottom:0,
              width:2, background: i <= currentIdx ? 'color-mix(in oklch, var(--accent) 70%, transparent)' : 'rgba(255,255,255,.12)',
              transform:'translateX(-1px)', borderRadius:2,
            }} />
          ))}
          <div style={{position:'absolute', left:0, top:'2px', bottom:'2px', width:`${pct}%`, background:'var(--accent)', borderRadius:2}} />
          <div style={{position:'absolute', left:`${pct}%`, top:'50%', transform:'translate(-50%,-50%)', width:12, height:12, borderRadius:'50%', background:'#fff', boxShadow:'0 1px 4px rgba(0,0,0,.5)'}} />
        </div>
        <span style={{font:'500 11px/1 var(--mono)', color:'var(--ink-3)', minWidth:54, textAlign:'right'}}>{formatTime(total)}</span>
      </div>

      {/* Controls */}
      <div style={{display:'flex', alignItems:'center', gap:6}}>
        <IconBtn icon="back10" size={32} />
        <IconBtn icon="skipBack" size={32} onClick={()=>onSetIdx(Math.max(0, currentIdx-1))} />
        <button onClick={onTogglePlay} style={{
          appearance:'none', border:0, cursor:'pointer',
          width:40, height:40, borderRadius:'50%',
          background:'var(--ink)', color:'var(--bg)',
          display:'flex',alignItems:'center',justifyContent:'center',
          margin:'0 4px',
        }}>
          <Icon name={playing?'pause':'play'} size={16} />
        </button>
        <IconBtn icon="skipFwd" size={32} onClick={()=>onSetIdx(Math.min(script.lines.length-1, currentIdx+1))} />
        <IconBtn icon="fwd10" size={32} />
        <Divider2 />
        <IconBtn icon="loop" active={looping} size={32} onClick={onToggleLoop} title="Loop current line" />
        <SpeedControl value={speed} onChange={onSetSpeed} />
        <Divider2 />
        <IconBtn icon="vol" size={32} />
        <div style={{width:80, height:4, borderRadius:2, background:'rgba(255,255,255,.06)'}}>
          <div style={{width:'62%', height:'100%', borderRadius:2, background:'var(--ink-3)'}} />
        </div>

        <div style={{flex:1}} />
        <span style={{font:'500 10px/1 var(--mono)', color:'var(--ink-4)', letterSpacing:'.06em'}}>LINE {currentIdx+1} / {script.lines.length}</span>
      </div>
    </div>
  );
}

function SpeedControl({ value, onChange }){
  const opts = [0.5, 0.75, 1.0, 1.25, 1.5];
  const [open, setOpen] = useState(false);
  return (
    <div style={{position:'relative'}}>
      <Btn size="sm" kind="ghost" icon="speed" onClick={()=>setOpen(o=>!o)}>
        <span style={{font:'500 11.5px/1 var(--mono)'}}>{value.toFixed(2)}×</span>
      </Btn>
      {open && (
        <div style={{
          position:'absolute', bottom:'calc(100% + 6px)', left:0,
          padding:6, background:'var(--bg-2)',
          border:'1px solid var(--line-2)', borderRadius:8,
          boxShadow:'var(--shadow)', zIndex:20, display:'flex', flexDirection:'column', gap:2,
          minWidth:128,
        }}>
          <div style={{font:'500 9.5px/1 var(--mono)', color:'var(--ink-4)', letterSpacing:'.08em', padding:'4px 6px'}}>
            SPEED · PRESERVE PITCH
          </div>
          {opts.map(o => (
            <button key={o} onClick={()=>{onChange(o); setOpen(false);}} style={{
              appearance:'none', border:0, cursor:'pointer',
              padding:'5px 8px', borderRadius:5, textAlign:'left',
              background: value === o ? 'rgba(255,255,255,.07)' : 'transparent',
              color: value === o ? 'var(--ink)' : 'var(--ink-2)',
              font:'500 12px/1 var(--mono)',
              display:'flex', alignItems:'center', justifyContent:'space-between',
            }}>
              <span>{o.toFixed(2)}×</span>
              {value===o && <Icon name="check" size={12} />}
            </button>
          ))}
        </div>
      )}
    </div>
  );
}

function RailTab({ active, onClick, icon, children }){
  return (
    <button onClick={onClick} style={{
      appearance:'none', border:0, cursor:'pointer', background:'transparent',
      padding:'10px 12px', display:'inline-flex', alignItems:'center', gap:6,
      color: active ? 'var(--ink)' : 'var(--ink-3)',
      font:'500 12px/1 var(--sans)',
      borderBottom: active ? '1.5px solid var(--accent)' : '1.5px solid transparent',
      marginBottom:-1,
    }}>
      <Icon name={icon} size={13} />
      {children}
    </button>
  );
}

// ── ASR engine rail ─────────────────────────────────────────────
function ASREngineRail({ confidenceThreshold }){
  return (
    <div style={{flex:1, overflowY:'auto', padding:'14px 16px 24px'}}>
      <RailSection label="Speech-to-text engine">
        <Row label="Model"        value={<ModelPill name="parakeet-tdt-1.1b" type="streaming" />} />
        <Row label="Language hint" value={<Pill>fr-FR · auto</Pill>} />
        <Row label="Vocabulary"   value={<Pill>general + film</Pill>} />
        <Row label="Backend"      value={<Pill icon="cpu">CUDA · RTX 4070</Pill>} />
        <Row label="VRAM"         value={<ProgressMicro pct={62} note="2.4 / 3.8 GB" />} />
        <Row label="Latency"      value={<span style={{font:'500 11.5px/1 var(--mono)', color:'var(--good)'}}>184 ms</span>} />
      </RailSection>

      <RailSection label="Subtitle pipeline">
        <Row label="Source"        value={<Pill>auto (Parakeet)</Pill>} />
        <Row label="Alignment"     value={<Pill>WhisperX · word-level</Pill>} />
        <Row label="Translation"   value={<Pill>NLLB-200 · local</Pill>} />
        <Row label="Confidence ≥"  value={
          <span style={{font:'500 11.5px/1 var(--mono)', color:'var(--accent)'}}>
            {Math.round(confidenceThreshold*100)}%
          </span>
        } />
      </RailSection>

      <RailSection label="Live monitor">
        <div style={{
          marginTop:6, padding:'10px 12px',
          background:'rgba(255,255,255,.02)',
          border:'1px solid var(--line)', borderRadius:8,
        }}>
          <div style={{display:'flex', alignItems:'center', gap:8, marginBottom:8}}>
            <LED color="var(--good)" pulse />
            <span style={{font:'500 10.5px/1 var(--mono)', color:'var(--ink-2)', letterSpacing:'.06em'}}>STREAMING · 16kHz · MONO</span>
          </div>
          <Wave />
          <div style={{display:'flex', justifyContent:'space-between', marginTop:8, font:'500 9.5px/1 var(--mono)', color:'var(--ink-4)', letterSpacing:'.06em'}}>
            <span>VAD ACTIVE</span>
            <span>WER ~ 4.1%</span>
          </div>
        </div>
      </RailSection>

      <RailSection label="Buffers">
        <Row label="Window"     value={<span style={{font:'500 11.5px/1 var(--mono)', color:'var(--ink-2)'}}>6.0 s</span>} />
        <Row label="Chunk"      value={<span style={{font:'500 11.5px/1 var(--mono)', color:'var(--ink-2)'}}>320 ms</span>} />
        <Row label="Beam size"  value={<span style={{font:'500 11.5px/1 var(--mono)', color:'var(--ink-2)'}}>4</span>} />
      </RailSection>

      <div style={{marginTop:10, display:'flex', gap:6}}>
        <Btn size="sm" kind="default" icon="sliders" style={{flex:1, justifyContent:'center'}}>All engine settings</Btn>
      </div>
    </div>
  );
}

function ModelPill({ name, type }){
  return (
    <span style={{
      display:'inline-flex', alignItems:'center', gap:6,
      padding:'3px 7px 3px 5px', borderRadius:5,
      background:'color-mix(in oklch, var(--accent) 8%, transparent)',
      border:'1px solid color-mix(in oklch, var(--accent) 20%, transparent)',
      font:'500 10.5px/1 var(--mono)', color:'var(--accent)', letterSpacing:'.02em',
    }}>
      <LED color="var(--accent)" pulse />{name}
      <span style={{color:'var(--ink-4)', marginLeft:4}}>· {type}</span>
    </span>
  );
}

function Pill({ children, icon }){
  return (
    <span style={{
      display:'inline-flex', alignItems:'center', gap:5,
      padding:'3px 7px', borderRadius:5,
      background:'rgba(255,255,255,.04)',
      border:'1px solid var(--line)',
      font:'500 11px/1 var(--mono)', color:'var(--ink-2)',
    }}>
      {icon && <Icon name={icon} size={11} />}
      {children}
    </span>
  );
}

function ProgressMicro({ pct, note }){
  return (
    <div style={{display:'flex', alignItems:'center', gap:6}}>
      <div style={{width:60, height:4, borderRadius:2, background:'rgba(255,255,255,.06)'}}>
        <div style={{width:`${pct}%`, height:'100%', background:'var(--accent)', borderRadius:2}} />
      </div>
      <span style={{font:'500 10.5px/1 var(--mono)', color:'var(--ink-3)'}}>{note}</span>
    </div>
  );
}

function Wave(){
  // tiny static waveform — just SVG bars
  const bars = Array.from({length:48}, (_,i) => 4 + Math.abs(Math.sin(i*0.6) + Math.sin(i*0.21)*0.7) * 11);
  return (
    <svg viewBox={`0 0 ${48*4} 28`} width="100%" height="28" preserveAspectRatio="none">
      {bars.map((h,i) => (
        <rect key={i} x={i*4} y={(28-h)/2} width={2.4} height={h} rx={1} fill={i < 32 ? 'var(--accent)' : 'rgba(255,255,255,.2)'} />
      ))}
    </svg>
  );
}

function RailSection({ label, children }){
  return (
    <div style={{marginBottom:18}}>
      <div style={{
        font:'500 10px/1 var(--mono)', color:'var(--ink-4)',
        letterSpacing:'.1em', textTransform:'uppercase', padding:'2px 0 10px',
      }}>{label}</div>
      <div style={{display:'flex', flexDirection:'column', gap:8}}>{children}</div>
    </div>
  );
}

function Row({ label, value }){
  return (
    <div style={{display:'flex', alignItems:'center', justifyContent:'space-between'}}>
      <span style={{font:'400 12px/1 var(--sans)', color:'var(--ink-3)'}}>{label}</span>
      {value}
    </div>
  );
}

function WordsRail({ script, savedSet }){
  // Words from the current script with simple frequency / difficulty signals
  const all = Array.from(new Set(script.lines.flatMap(l => l.tokens)));
  const items = all.map(w => ({
    word: w,
    entry: DICT_FR[w] || DICT_FR[w.toLowerCase()],
    saved: savedSet.has(w),
  }));
  return (
    <div style={{flex:1, overflowY:'auto', padding:'14px 16px 24px'}}>
      <div style={{display:'flex', gap:6, padding:'2px 0 10px'}}>
        <SearchInputSmall placeholder="Filter words in scene" />
      </div>
      <div style={{font:'500 10px/1 var(--mono)', color:'var(--ink-4)', letterSpacing:'.08em', padding:'4px 0 10px'}}>
        SCENE VOCABULARY · {items.length} UNIQUE
      </div>
      <div style={{display:'flex', flexDirection:'column', gap:2}}>
        {items.map(it => (
          <div key={it.word} style={{
            display:'flex', alignItems:'center', gap:10, padding:'7px 8px',
            borderRadius:6,
            background: it.saved ? 'color-mix(in oklch, var(--accent) 6%, transparent)' : 'transparent',
            cursor:'pointer',
          }}>
            <div style={{minWidth:0, flex:1}}>
              <div style={{font:'500 13px/1.2 var(--sans)', color:'var(--ink)'}}>{it.word}</div>
              <div style={{font:'400 11px/1.3 var(--sans)', color:'var(--ink-3)'}}>
                {it.entry ? `${it.entry.gloss} · ${it.entry.pos}` : <span style={{color:'var(--ink-4)'}}>no entry</span>}
              </div>
            </div>
            {it.saved
              ? <Icon name="check" size={13} style={{color:'var(--accent)'}} />
              : <IconBtn icon="plus" size={24} />
            }
          </div>
        ))}
      </div>
    </div>
  );
}

function SearchInputSmall({ placeholder }){
  return (
    <div style={{
      display:'flex',alignItems:'center',gap:6,
      padding:'5px 8px', borderRadius:6,
      background:'rgba(255,255,255,.03)',
      border:'1px solid var(--line)',
      flex:1,
    }}>
      <Icon name="search" size={12} style={{color:'var(--ink-4)'}} />
      <input placeholder={placeholder} style={{
        appearance:'none',border:0,outline:0,background:'transparent',color:'var(--ink)',
        font:'400 12px/1 var(--sans)', flex:1, minWidth:0,
      }} />
    </div>
  );
}

function NotesRail(){
  return (
    <div style={{flex:1, overflowY:'auto', padding:'14px 16px 24px'}}>
      <RailSection label="Bookmarks">
        <NoteItem ts="07:34" body="The expression 'se tromper de chemin' here is figurative." />
        <NoteItem ts="10:13" body="Compare 'gare' (station) with 'garer' (to park) — same root." />
        <NoteItem ts="10:26" body="Letter from Bruxelles → key plot point, watch tone shift." />
      </RailSection>
      <RailSection label="Quick capture">
        <textarea placeholder="Add a note at current timestamp…" style={{
          width:'100%', minHeight:80, resize:'vertical',
          background:'rgba(255,255,255,.03)',
          border:'1px solid var(--line)',
          borderRadius:7, padding:'8px 10px',
          color:'var(--ink)',
          font:'400 12.5px/1.45 var(--sans)',
          outline:'none',
        }} />
        <div style={{display:'flex', gap:6}}>
          <Btn size="sm" kind="primary" icon="plus">Save at 10:26</Btn>
          <Btn size="sm" kind="ghost">Clear</Btn>
        </div>
      </RailSection>
    </div>
  );
}

function NoteItem({ ts, body }){
  return (
    <div style={{
      padding:'8px 10px', borderRadius:7,
      background:'rgba(255,255,255,.025)',
      border:'1px solid var(--line)',
    }}>
      <div style={{font:'500 10px/1 var(--mono)', color:'var(--ink-4)', letterSpacing:'.06em', marginBottom:4}}>{ts}</div>
      <div style={{font:'400 12.5px/1.45 var(--sans)', color:'var(--ink-2)'}}>{body}</div>
    </div>
  );
}

Object.assign(window, { PlayerScreen });
