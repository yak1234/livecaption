// Top-level shell: sidebar + screen router + tweaks panel.

const TWEAK_DEFAULTS = /*EDITMODE-BEGIN*/{
  "palette": "graphite",
  "layout": "stacked",
  "dimUnderlay": true,
  "confidenceThreshold": 0.6,
  "showFurigana": false
}/*EDITMODE-END*/;

function App(){
  const [t, setTweak] = useTweaks(TWEAK_DEFAULTS);
  const [screen, setScreen] = useState('library');  // library | player | live | decks | settings
  const [filter, setFilter] = useState({ lang:'all', type:'all', source:'local', q:'' });
  const [savedSet, setSavedSet] = useState(new Set(['gare','reçu',"j'ai"]));

  const playItem = (it) => { setScreen('player'); };
  const handleSave = (word) => {
    setSavedSet(prev => { const n = new Set(prev); n.add(word); return n; });
  };

  // Apply palette accent
  useEffect(() => {
    const p = PALETTES[t.palette] || PALETTES.graphite;
    document.documentElement.style.setProperty('--accent', p.accent);
  }, [t.palette]);

  return (
    <div style={{
      display:'flex', height:'100vh', width:'100vw', minWidth: 1180,
      background:'var(--bg)', color:'var(--ink)',
    }}>
      <Sidebar screen={screen} setScreen={setScreen} />
      <main style={{flex:1, minWidth:0, display:'flex', flexDirection:'column', position:'relative'}}>
        {screen === 'library' && <Library filter={filter} setFilter={setFilter} onPlay={playItem} />}
        {screen === 'player' && (
          <PlayerScreen
            onBack={()=>setScreen('library')}
            layout={t.layout}
            savedSet={savedSet}
            onSave={handleSave}
            dimUnderlay={t.dimUnderlay}
            confidenceThreshold={t.confidenceThreshold}
          />
        )}
        {screen === 'live' && <LiveScreen onWatchLive={()=>setScreen('player')} confidenceThreshold={t.confidenceThreshold} />}
        {screen === 'decks' && <DecksScreen onStartReview={()=>setScreen('review')} />}
        {screen === 'review' && <ReviewScreen onExit={()=>setScreen('decks')} />}
        {screen === 'settings' && (
          <SettingsScreen
            confidenceThreshold={t.confidenceThreshold}
            setConfidenceThreshold={(v)=>setTweak('confidenceThreshold', v)}
          />
        )}
      </main>

      <TweaksPanel>
        <TweakSection label="Visual theme" />
        <TweakColor
          label="Accent palette"
          value={t.palette}
          options={Object.keys(PALETTES)}
          renderOption={null}
          onChange={(v)=>setTweak('palette', v)}
        />
        <PaletteRadioInline value={t.palette} onChange={(v)=>setTweak('palette', v)} />

        <TweakSection label="Subtitle layout" />
        <TweakRadio
          label="Style"
          value={t.layout}
          options={['stacked','overlay','reader']}
          onChange={(v)=>setTweak('layout', v)}
        />
        <TweakToggle
          label="Dim background under subs"
          value={t.dimUnderlay}
          onChange={(v)=>setTweak('dimUnderlay', v)}
        />

        <TweakSection label="Transcription" />
        <TweakSlider
          label="Confidence threshold"
          value={t.confidenceThreshold}
          min={0} max={1} step={0.01}
          unit=""
          onChange={(v)=>setTweak('confidenceThreshold', v)}
        />
      </TweaksPanel>
    </div>
  );
}

function PaletteRadioInline({ value, onChange }){
  return (
    <div style={{display:'flex', flexWrap:'wrap', gap:6, marginTop:-2}}>
      {Object.entries(PALETTES).map(([k,p]) => (
        <button key={k} onClick={()=>onChange(k)} title={p.name} style={{
          appearance:'none', cursor:'pointer',
          padding:'5px 9px 5px 7px', borderRadius:6,
          background: value===k ? 'rgba(0,0,0,.06)' : 'transparent',
          border:'1px solid '+(value===k ? 'rgba(0,0,0,.18)' : 'rgba(0,0,0,.08)'),
          display:'inline-flex', alignItems:'center', gap:6,
          font:'500 11px/1 ui-sans-serif, system-ui, sans-serif',
          color:'#29261b',
        }}>
          <span style={{width:10, height:10, borderRadius:'50%', background:p.preview, boxShadow:'0 0 0 1px rgba(0,0,0,.1) inset'}} />
          {p.name}
        </button>
      ))}
    </div>
  );
}

// ── Sidebar ──────────────────────────────────────────────────────
function Sidebar({ screen, setScreen }){
  return (
    <aside style={{
      width: 220, flexShrink:0,
      borderRight:'1px solid var(--line)',
      background: 'var(--bg-1)',
      display:'flex', flexDirection:'column',
      padding:'12px 10px',
    }}>
      {/* Brand */}
      <div style={{
        display:'flex', alignItems:'center', gap:9, padding:'6px 8px 14px',
      }}>
        <BrandMark />
        <div style={{minWidth:0}}>
          <div style={{font:'600 13.5px/1.1 var(--sans)', color:'var(--ink)', letterSpacing:'-.01em'}}>Polyglot</div>
          <div style={{font:'500 9.5px/1 var(--mono)', color:'var(--ink-4)', marginTop:3, letterSpacing:'.06em'}}>v0.4 · DEV</div>
        </div>
      </div>

      {/* Search */}
      <div style={{padding:'2px 4px 14px'}}>
        <SearchInputSmall placeholder="Search · ⌘K" />
      </div>

      <NavGroup label="Workspace">
        <NavItem icon="library"  active={screen==='library'}  onClick={()=>setScreen('library')}>Library</NavItem>
        <NavItem icon="live"     active={screen==='live'}     onClick={()=>setScreen('live')} badge="LIVE">Live & streams</NavItem>
        <NavItem icon="decks"    active={screen==='decks'}    onClick={()=>setScreen('decks')} count="14">Decks</NavItem>
      </NavGroup>

      <NavGroup label="Languages">
        <LangNav code="fr" name="Français" items={5} active />
        <LangNav code="ar" name="العربية"  items={4} />
        <LangNav code="es" name="Español"  items={2} />
        <NavItem icon="plus" muted>Add language pack</NavItem>
      </NavGroup>

      <div style={{flex:1}} />

      {/* Engine status footer */}
      <div style={{
        margin:'8px 4px 6px',
        padding:'10px 12px',
        background:'rgba(255,255,255,.025)',
        border:'1px solid var(--line)',
        borderRadius:8,
      }}>
        <div style={{display:'flex', alignItems:'center', gap:8, marginBottom:6}}>
          <LED color="var(--good)" pulse />
          <span style={{font:'500 10px/1 var(--mono)', color:'var(--ink-2)', letterSpacing:'.06em'}}>ENGINE READY</span>
          <div style={{flex:1}} />
          <span style={{font:'500 9.5px/1 var(--mono)', color:'var(--ink-4)'}}>184ms</span>
        </div>
        <div style={{font:'500 10.5px/1.2 var(--mono)', color:'var(--ink-3)'}}>parakeet-tdt-1.1b</div>
        <div style={{font:'400 10.5px/1.3 var(--sans)', color:'var(--ink-4)', marginTop:4}}>CUDA · 2.4/3.8 GB · fp16</div>
      </div>

      <NavItem icon="settings" active={screen==='settings'} onClick={()=>setScreen('settings')}>Settings</NavItem>
    </aside>
  );
}

function BrandMark(){
  // Minimal wordmark — two stacked bars suggesting subtitles
  return (
    <div style={{
      width:28, height:28, borderRadius:7,
      background:'linear-gradient(135deg, oklch(0.22 0.02 240), oklch(0.14 0.01 240))',
      border:'1px solid var(--line-2)',
      display:'flex', flexDirection:'column', alignItems:'center', justifyContent:'center', gap:3,
    }}>
      <div style={{width:14, height:2.5, background:'var(--ink)', borderRadius:1.5}} />
      <div style={{width:10, height:2.5, background:'var(--accent)', borderRadius:1.5}} />
    </div>
  );
}

function NavGroup({ label, children }){
  return (
    <div style={{marginBottom:14}}>
      <div style={{
        font:'500 9.5px/1 var(--mono)', color:'var(--ink-4)',
        letterSpacing:'.1em', padding:'4px 10px 6px',
      }}>{label.toUpperCase()}</div>
      {children}
    </div>
  );
}

function NavItem({ icon, children, active, onClick, badge, count, muted }){
  const [h,setH] = useState(false);
  return (
    <button onClick={onClick} onMouseEnter={()=>setH(true)} onMouseLeave={()=>setH(false)} style={{
      appearance:'none', border:0, cursor:'pointer', width:'100%', textAlign:'left',
      display:'flex', alignItems:'center', gap:9,
      padding:'7px 10px', borderRadius:7,
      background: active ? 'rgba(255,255,255,.06)' : (h ? 'rgba(255,255,255,.025)' : 'transparent'),
      color: active ? 'var(--ink)' : (muted ? 'var(--ink-4)' : 'var(--ink-2)'),
      font:'500 12.5px/1 var(--sans)', letterSpacing:'-.005em',
      marginBottom:1,
    }}>
      <Icon name={icon} size={14} />
      <span>{children}</span>
      <div style={{flex:1}} />
      {badge && <span style={{
        font:'500 9px/1 var(--mono)', color:'var(--live)', letterSpacing:'.06em',
        padding:'2px 5px', borderRadius:4,
        background:'color-mix(in oklch, var(--live) 14%, transparent)',
      }}>{badge}</span>}
      {count && <span style={{
        font:'500 10px/1 var(--mono)', color:'var(--ink-4)',
        padding:'2px 5px', borderRadius:4,
        background:'rgba(255,255,255,.04)',
      }}>{count}</span>}
    </button>
  );
}

function LangNav({ code, name, items, active }){
  const meta = LANG_FLAG[code];
  const [h,setH] = useState(false);
  return (
    <button onMouseEnter={()=>setH(true)} onMouseLeave={()=>setH(false)} style={{
      appearance:'none', border:0, cursor:'pointer', width:'100%', textAlign:'left',
      display:'flex', alignItems:'center', gap:9,
      padding:'7px 10px', borderRadius:7,
      background: active ? 'rgba(255,255,255,.06)' : (h?'rgba(255,255,255,.025)':'transparent'),
      color: active ? 'var(--ink)' : 'var(--ink-2)',
      font:'500 12.5px/1 var(--sans)',
      marginBottom:1,
    }}>
      <span style={{
        display:'inline-flex', alignItems:'center', justifyContent:'center',
        width:14, height:14, borderRadius:4,
        background: meta.tag, opacity:.8,
        font:'600 8px/1 var(--mono)', color:'rgba(0,0,0,.55)',
      }}>{meta.code}</span>
      <span style={{
        fontFamily: code==='ar' ? 'var(--arabic)' : 'var(--sans)',
        direction: code==='ar' ? 'rtl' : 'ltr',
      }}>{name}</span>
      <div style={{flex:1}} />
      <span style={{font:'500 10px/1 var(--mono)', color:'var(--ink-4)'}}>{items}</span>
    </button>
  );
}

// Mount
ReactDOM.createRoot(document.getElementById('root')).render(<App />);
