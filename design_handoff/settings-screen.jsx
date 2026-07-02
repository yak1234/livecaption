// Settings — full ASR / Parakeet controls + general preferences.

function SettingsScreen({ confidenceThreshold, setConfidenceThreshold }){
  const [section, setSection] = useState('asr');
  return (
    <div style={{flex:1, minHeight:0, display:'flex'}}>
      {/* Left rail */}
      <div style={{
        width:220, flexShrink:0, borderRight:'1px solid var(--line)',
        padding:'24px 12px', display:'flex', flexDirection:'column', gap:2,
      }}>
        <div style={{font:'500 10px/1 var(--mono)', color:'var(--ink-4)', letterSpacing:'.1em', padding:'4px 12px 12px'}}>SETTINGS</div>
        <SettingsNavItem icon="waveform" active={section==='asr'}      onClick={()=>setSection('asr')}>Transcription</SettingsNavItem>
        <SettingsNavItem icon="cloud"    active={section==='translation'} onClick={()=>setSection('translation')}>Translation</SettingsNavItem>
        <SettingsNavItem icon="captions" active={section==='subs'}     onClick={()=>setSection('subs')}>Subtitles</SettingsNavItem>
        <SettingsNavItem icon="book"     active={section==='dict'}     onClick={()=>setSection('dict')}>Dictionaries</SettingsNavItem>
        <SettingsNavItem icon="folder"   active={section==='lib'}      onClick={()=>setSection('lib')}>Library & sources</SettingsNavItem>
        <SettingsNavItem icon="cpu"      active={section==='compute'}  onClick={()=>setSection('compute')}>Compute</SettingsNavItem>
        <SettingsNavItem icon="settings" active={section==='general'}  onClick={()=>setSection('general')}>General</SettingsNavItem>
      </div>

      {/* Body */}
      <div style={{flex:1, minWidth:0, overflowY:'auto'}}>
        {section === 'asr' && <ASRSettings confidenceThreshold={confidenceThreshold} setConfidenceThreshold={setConfidenceThreshold} />}
        {section !== 'asr' && <ComingSoon section={section} />}
      </div>
    </div>
  );
}

function SettingsNavItem({ icon, children, active, onClick }){
  return (
    <button onClick={onClick} style={{
      appearance:'none', border:0, cursor:'pointer',
      display:'flex', alignItems:'center', gap:10,
      padding:'8px 12px', borderRadius:7,
      background: active ? 'rgba(255,255,255,.05)' : 'transparent',
      color: active ? 'var(--ink)' : 'var(--ink-3)',
      font:'500 12.5px/1 var(--sans)', letterSpacing:'-.005em',
      textAlign:'left',
    }}>
      <Icon name={icon} size={14} />
      {children}
    </button>
  );
}

function ASRSettings({ confidenceThreshold, setConfidenceThreshold }){
  const [lang, setLang] = useState('fr');
  const models = {
    fr: [
      { id:'parakeet-tdt-1.1b',     name:'parakeet-tdt-1.1b',     vendor:'NVIDIA NeMo', size:'2.4 GB', streaming:true, recommended:true, note:'Best for French · WER 4.1%' },
      { id:'parakeet-tdt-0.6b',     name:'parakeet-tdt-0.6b',     vendor:'NVIDIA NeMo', size:'1.2 GB', streaming:true, note:'Lighter; WER 5.8%' },
      { id:'whisper-large-v3',      name:'whisper-large-v3',      vendor:'OpenAI',      size:'3.1 GB', streaming:false, note:'Offline files only · most robust' },
      { id:'whisper-streaming',     name:'whisper-streaming',     vendor:'OpenAI/comm.', size:'1.5 GB',streaming:true, note:'Live transcription · higher latency' },
    ],
    ar: [
      { id:'whisper-large-v3',      name:'whisper-large-v3',      vendor:'OpenAI',      size:'3.1 GB', streaming:false, recommended:true, note:'Best Arabic accuracy currently' },
      { id:'seamless-m4t-v2',       name:'seamless-m4t-v2',       vendor:'Meta FAIR',   size:'4.6 GB', streaming:false, note:'Joint ASR + translation' },
      { id:'parakeet-multilingual', name:'parakeet-multilingual', vendor:'NVIDIA NeMo', size:'1.9 GB', streaming:true, note:'Experimental — limited Arabic coverage' },
    ],
    es: [
      { id:'parakeet-tdt-1.1b',     name:'parakeet-tdt-1.1b',     vendor:'NVIDIA NeMo', size:'2.4 GB', streaming:true, recommended:true, note:'WER 3.7%' },
      { id:'whisper-large-v3',      name:'whisper-large-v3',      vendor:'OpenAI',      size:'3.1 GB', streaming:false, note:'Offline files only' },
    ],
  };
  const [picked, setPicked] = useState({ fr:'parakeet-tdt-1.1b', ar:'whisper-large-v3', es:'parakeet-tdt-1.1b' });

  return (
    <div style={{padding:'28px 32px 60px', maxWidth:920}}>
      <SectionTitle title="Transcription engine" sub="Pick the speech-to-text model per language. Models run locally on your machine." />

      {/* Language tabs */}
      <div style={{display:'flex', gap:2, marginBottom:18, padding:2, background:'var(--bg-1)', border:'1px solid var(--line)', borderRadius:8, width:'fit-content'}}>
        {[['fr','Français'],['ar','العربية'],['es','Español']].map(([k,lbl]) => (
          <button key={k} onClick={()=>setLang(k)} style={{
            appearance:'none', border:0, cursor:'pointer',
            padding:'6px 14px', borderRadius:6,
            background: lang===k ? 'rgba(255,255,255,.07)' : 'transparent',
            color: lang===k ? 'var(--ink)' : 'var(--ink-3)',
            font:`500 12.5px/1 ${k==='ar'?'var(--arabic)':'var(--sans)'}`,
          }}>{lbl}</button>
        ))}
      </div>

      <div style={{display:'flex', flexDirection:'column', gap:8, marginBottom:24}}>
        {models[lang].map(m => (
          <ModelRow key={m.id} model={m} picked={picked[lang]===m.id} onPick={()=>setPicked({...picked, [lang]:m.id})} />
        ))}
      </div>

      <SectionTitle title="Tuning" sub="Knobs for transcription quality, latency, and how strict captions filter low-confidence chunks." />

      <SettingRow label="Confidence threshold" hint="Tokens below this are hidden or marked uncertain in subs.">
        <SliderField value={confidenceThreshold} min={0} max={1} step={0.01} unit="" onChange={setConfidenceThreshold} format={v => `${Math.round(v*100)}%`} />
      </SettingRow>
      <SettingRow label="Beam size" hint="Higher = more accurate, slower.">
        <SegmentedField value={4} options={[1,2,4,6,8]} />
      </SettingRow>
      <SettingRow label="Chunk size" hint="Audio buffer sent to the model each tick.">
        <SegmentedField value="320 ms" options={['160 ms','240 ms','320 ms','640 ms','1.0 s']} />
      </SettingRow>
      <SettingRow label="VAD (voice activity detection)" hint="Suppress transcription during silence.">
        <Toggle value={true} />
      </SettingRow>
      <SettingRow label="Vocabulary boost" hint="Domain-specific terms passed to the decoder.">
        <Btn size="sm" kind="ghost">general + film · 612 terms <Icon name="chevRight" size={12} style={{marginLeft:4}} /></Btn>
      </SettingRow>

      <SectionTitle title="Compute" sub="Where Parakeet (and friends) actually run." />

      <SettingRow label="Device" hint="">
        <SegmentedField value="CUDA" options={['CUDA','MPS','CPU']} />
      </SettingRow>
      <SettingRow label="GPU"          hint="">
        <Pill icon="cpu">NVIDIA RTX 4070 · 12 GB</Pill>
      </SettingRow>
      <SettingRow label="VRAM ceiling" hint="Prevent Polyglot from using more than this.">
        <SliderField value={4.0} min={2} max={12} step={0.5} unit=" GB" />
      </SettingRow>
      <SettingRow label="Precision"   hint="">
        <SegmentedField value="fp16" options={['fp32','fp16','int8']} />
      </SettingRow>
      <SettingRow label="Background load" hint="Keep model warm even when paused.">
        <Toggle value={false} />
      </SettingRow>
    </div>
  );
}

function ModelRow({ model, picked, onPick }){
  return (
    <div onClick={onPick} style={{
      padding:'14px 16px',
      border:`1px solid ${picked ? 'color-mix(in oklch, var(--accent) 32%, transparent)' : 'var(--line)'}`,
      background: picked ? 'color-mix(in oklch, var(--accent) 6%, transparent)' : 'var(--bg-1)',
      borderRadius:10,
      display:'flex', alignItems:'center', gap:14, cursor:'pointer',
    }}>
      {/* radio */}
      <div style={{
        width:16, height:16, borderRadius:'50%',
        border:`1.5px solid ${picked?'var(--accent)':'var(--line-3)'}`,
        background: picked ? 'var(--accent)' : 'transparent',
        display:'flex',alignItems:'center',justifyContent:'center', flexShrink:0,
      }}>
        {picked && <div style={{width:5, height:5, borderRadius:'50%', background:'var(--bg)'}} />}
      </div>
      <div style={{minWidth:0, flex:1}}>
        <div style={{display:'flex', alignItems:'center', gap:8, flexWrap:'wrap'}}>
          <span style={{font:'500 13px/1.2 var(--mono)', color:'var(--ink)'}}>{model.name}</span>
          <span style={{font:'500 11px/1 var(--sans)', color:'var(--ink-3)'}}>· {model.vendor}</span>
          {model.recommended && <Badge tone="accent">RECOMMENDED</Badge>}
          {model.streaming && <Badge tone="default">STREAMING</Badge>}
        </div>
        <div style={{font:'400 12px/1.4 var(--sans)', color:'var(--ink-3)', marginTop:4}}>{model.note}</div>
      </div>
      <div style={{display:'flex', flexDirection:'column', alignItems:'flex-end', gap:4, flexShrink:0}}>
        <span style={{font:'500 11px/1 var(--mono)', color:'var(--ink-3)'}}>{model.size}</span>
        <Icon name="check" size={12} style={{color:picked?'var(--accent)':'var(--ink-5)'}} />
      </div>
    </div>
  );
}

function SectionTitle({ title, sub }){
  return (
    <div style={{marginBottom:14, marginTop:6}}>
      <h2 style={{font:'600 16px/1.2 var(--sans)', margin:0, color:'var(--ink)', letterSpacing:'-.01em'}}>{title}</h2>
      {sub && <div style={{font:'400 12.5px/1.5 var(--sans)', color:'var(--ink-3)', marginTop:4, maxWidth:560}}>{sub}</div>}
    </div>
  );
}

function SettingRow({ label, hint, children }){
  return (
    <div style={{
      display:'grid', gridTemplateColumns:'1fr 280px', alignItems:'center',
      padding:'14px 0', borderBottom:'1px solid var(--line)', gap:18,
    }}>
      <div style={{minWidth:0}}>
        <div style={{font:'500 12.5px/1.2 var(--sans)', color:'var(--ink)'}}>{label}</div>
        {hint && <div style={{font:'400 11.5px/1.4 var(--sans)', color:'var(--ink-3)', marginTop:3}}>{hint}</div>}
      </div>
      <div style={{display:'flex', justifyContent:'flex-end'}}>{children}</div>
    </div>
  );
}

function SliderField({ value, min, max, step, unit, onChange, format }){
  const pct = ((value - min) / (max - min)) * 100;
  return (
    <div style={{display:'flex', alignItems:'center', gap:10, width:'100%'}}>
      <div style={{flex:1, position:'relative', height:18, display:'flex', alignItems:'center'}}>
        <div style={{position:'absolute', left:0, right:0, height:3, background:'rgba(255,255,255,.06)', borderRadius:2}} />
        <div style={{position:'absolute', left:0, width:`${pct}%`, height:3, background:'var(--accent)', borderRadius:2}} />
        <div style={{position:'absolute', left:`${pct}%`, top:'50%', transform:'translate(-50%,-50%)', width:12, height:12, borderRadius:'50%', background:'#fff'}} />
        {onChange && (
          <input type="range" min={min} max={max} step={step} value={value} onChange={e=>onChange(parseFloat(e.target.value))}
                 style={{position:'absolute', inset:0, opacity:0, cursor:'pointer'}} />
        )}
      </div>
      <span style={{font:'500 11.5px/1 var(--mono)', color:'var(--ink-2)', minWidth:54, textAlign:'right'}}>
        {format ? format(value) : `${value}${unit||''}`}
      </span>
    </div>
  );
}

function SegmentedField({ value, options }){
  return (
    <div style={{display:'flex', gap:2, padding:2, background:'var(--bg-1)', border:'1px solid var(--line)', borderRadius:7}}>
      {options.map(o => (
        <button key={o} style={{
          appearance:'none', border:0, cursor:'pointer',
          padding:'4px 9px', borderRadius:5,
          background: value === o ? 'rgba(255,255,255,.07)' : 'transparent',
          color: value === o ? 'var(--ink)' : 'var(--ink-3)',
          font:'500 11.5px/1 var(--mono)',
        }}>{o}</button>
      ))}
    </div>
  );
}

function Toggle({ value }){
  return (
    <div style={{
      width:34, height:18, borderRadius:9,
      background: value ? 'var(--accent)' : 'rgba(255,255,255,.08)',
      position:'relative', cursor:'pointer',
      border:'1px solid '+(value?'transparent':'var(--line-2)'),
      transition:'background .15s',
    }}>
      <div style={{
        position:'absolute', top:1, left: value ? 17 : 1,
        width:14, height:14, borderRadius:'50%',
        background:'#fff', transition:'left .15s',
        boxShadow:'0 1px 3px rgba(0,0,0,.4)',
      }} />
    </div>
  );
}

function ComingSoon({ section }){
  return (
    <div style={{padding:'28px 32px'}}>
      <SectionTitle title={
        section==='translation' ? 'Translation' :
        section==='subs' ? 'Subtitle rendering' :
        section==='dict' ? 'Dictionaries & lookups' :
        section==='lib' ? 'Library & sources' :
        section==='compute' ? 'Compute' : 'General'
      } sub="This section will live here. The transcription panel is the showcase for now." />
      <div style={{
        padding:32, border:'1px dashed var(--line-2)', borderRadius:10,
        font:'400 13px/1.5 var(--sans)', color:'var(--ink-3)', textAlign:'center',
      }}>Section placeholder · open Transcription to see the full settings pattern.</div>
    </div>
  );
}

Object.assign(window, { SettingsScreen });
