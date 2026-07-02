// Library screen — Plex-style grid of saved videos.

function Library({ onPlay, filter, setFilter }) {
  const lang = filter.lang;
  const type = filter.type;
  const q = (filter.q || '').toLowerCase();
  const items = LIBRARY.filter(it => {
    if (lang !== 'all' && it.lang !== lang) return false;
    if (type !== 'all' && it.type !== type) return false;
    if (q) {
      const hay = `${it.title} ${it.subtitle} ${it.titleLatin||''}`.toLowerCase();
      if (!hay.includes(q)) return false;
    }
    return true;
  });

  const continueWatching = LIBRARY.filter(x => x.progress > 0 && x.progress < 1).slice(0, 4);

  return (
    <div style={{flex:1, minHeight:0, overflowY:'auto'}}>
      {/* Header */}
      <div style={{padding:'24px 28px 12px', display:'flex', alignItems:'flex-end', justifyContent:'space-between', gap:16}}>
        <div>
          <div style={{font:'500 10px/1 var(--mono)', color:'var(--ink-4)', letterSpacing:'.1em', marginBottom:8}}>LIBRARY · 12 ITEMS · 4.2 GB INDEXED</div>
          <h1 style={{font:'600 24px/1.1 var(--sans)', letterSpacing:'-.02em', margin:0, color:'var(--ink)'}}>Saved videos</h1>
        </div>
        <div style={{display:'flex', gap:6, alignItems:'center'}}>
          <SearchInput value={filter.q} onChange={v => setFilter({...filter, q:v})} />
          <Btn icon="plus" kind="default" size="sm" style={{whiteSpace:'nowrap'}}>Add source</Btn>
          <Btn icon="download" kind="ghost" size="sm" style={{whiteSpace:'nowrap'}}>Import</Btn>
        </div>
      </div>

      {/* Filter strip */}
      <div style={{padding:'8px 28px 16px', display:'flex', gap:18, alignItems:'center', borderBottom:'1px solid var(--line)', position:'sticky', top:0, background:'var(--bg)', zIndex:5}}>
        <FilterPills label="Source" value={filter.source||'local'} onChange={v=>setFilter({...filter, source:v})} options={[
          ['local','Local'],['youtube','YouTube'],['cloud','Cloud'],['all','All']
        ]} />
        <Divider />
        <FilterPills label="Language" value={lang} onChange={v=>setFilter({...filter, lang:v})} options={[
          ['all','All'],['fr','FR'],['ar','AR'],['es','ES']
        ]} />
        <Divider />
        <FilterPills label="Type" value={type} onChange={v=>setFilter({...filter, type:v})} options={[
          ['all','All'],['series','Series'],['film','Film'],['doc','Doc']
        ]} />
        <div style={{flex:1}} />
        <div style={{display:'flex', gap:4, alignItems:'center'}}>
          <span style={{font:'500 10px/1 var(--mono)', color:'var(--ink-4)', letterSpacing:'.08em', marginRight:8}}>SORT</span>
          <Btn size="sm" kind="ghost">Recently added <Icon name="chevDown" size={12} style={{marginLeft:2}} /></Btn>
          <div style={{width:1, height:18, background:'var(--line)', margin:'0 4px'}} />
          <IconBtn icon="grid" active size={28} />
          <IconBtn icon="list" size={28} />
        </div>
      </div>

      {/* Continue watching shelf */}
      {continueWatching.length > 0 && lang === 'all' && type === 'all' && !q && (
        <div style={{padding:'22px 28px 6px'}}>
          <ShelfHeader label="Continue watching" sub={`${continueWatching.length} in progress`} />
          <div style={{display:'grid', gridTemplateColumns:'repeat(4, 1fr)', gap:16}}>
            {continueWatching.map(it => <BigCard key={it.id} item={it} onPlay={onPlay} />)}
          </div>
        </div>
      )}

      {/* All */}
      <div style={{padding:'22px 28px 40px'}}>
        <ShelfHeader label={(lang!=='all'||type!=='all'||q) ? 'Results' : 'All titles'} sub={`${items.length} title${items.length===1?'':'s'}`} />
        <div style={{
          display:'grid',
          gridTemplateColumns:'repeat(auto-fill, minmax(212px, 1fr))',
          gap:18,
        }}>
          {items.map(it => <Card key={it.id} item={it} onPlay={onPlay} />)}
        </div>
        {items.length === 0 && (
          <div style={{padding:'60px 0', textAlign:'center', color:'var(--ink-3)', font:'400 13px/1.5 var(--sans)'}}>
            No titles match these filters.
          </div>
        )}
      </div>
    </div>
  );
}

function ShelfHeader({ label, sub }){
  return (
    <div style={{display:'flex',alignItems:'baseline',justifyContent:'space-between', marginBottom:12}}>
      <div style={{display:'flex',alignItems:'baseline',gap:10}}>
        <h2 style={{font:'600 14px/1 var(--sans)', letterSpacing:'-.01em', margin:0, color:'var(--ink)', whiteSpace:'nowrap'}}>{label}</h2>
        <span style={{font:'500 10px/1 var(--mono)', color:'var(--ink-4)', letterSpacing:'.06em', whiteSpace:'nowrap'}}>{sub}</span>
      </div>
      <a style={{font:'500 12px/1 var(--sans)', color:'var(--ink-3)', cursor:'pointer'}}>See all</a>
    </div>
  );
}

function Divider(){ return <div style={{width:1, height:14, background:'var(--line)'}} />; }

function FilterPills({ label, options, value, onChange }){
  return (
    <div style={{display:'flex', alignItems:'center', gap:6}}>
      <span style={{font:'500 10px/1 var(--mono)', color:'var(--ink-4)', letterSpacing:'.08em', marginRight:2}}>{label.toUpperCase()}</span>
      <div style={{display:'flex', gap:2, padding:2, background:'rgba(255,255,255,.025)', border:'1px solid var(--line)', borderRadius:7}}>
        {options.map(([k, lbl]) => {
          const active = value === k;
          return (
            <button key={k} onClick={()=>onChange(k)} style={{
              appearance:'none', border:0, cursor:'pointer',
              padding:'4px 9px', borderRadius:5,
              background: active ? 'rgba(255,255,255,.08)' : 'transparent',
              color: active ? 'var(--ink)' : 'var(--ink-3)',
              font:'500 11.5px/1 var(--sans)', letterSpacing:'-.005em',
              transition:'background .12s, color .12s',
            }}>{lbl}</button>
          );
        })}
      </div>
    </div>
  );
}

function SearchInput({ value, onChange }){
  return (
    <div style={{
      display:'flex',alignItems:'center',gap:6,
      padding:'6px 10px', borderRadius:7,
      background:'rgba(255,255,255,.025)',
      border:'1px solid var(--line)',
      minWidth:200,
    }}>
      <Icon name="search" size={13} style={{color:'var(--ink-4)'}} />
      <input value={value||''} onChange={e=>onChange(e.target.value)} placeholder="Search library" style={{
        appearance:'none',border:0,outline:0,background:'transparent',color:'var(--ink)',
        font:'400 12.5px/1 var(--sans)', flex:1, minWidth:0,
      }} />
      <Kbd>⌘K</Kbd>
    </div>
  );
}

function Card({ item, onPlay }){
  const [h, setH] = useState(false);
  return (
    <div onClick={()=>onPlay(item)} onMouseEnter={()=>setH(true)} onMouseLeave={()=>setH(false)} style={{cursor:'pointer'}}>
      <div style={{position:'relative'}}>
        <ThumbPlaceholder title={item.title} sub={item.subtitle} hue={item.tint} lang={item.lang} kind={item.type === 'film' ? 'still' : item.type === 'doc' ? 'doc' : 'episode'} />
        {/* Progress bar */}
        {item.progress > 0 && (
          <div style={{
            position:'absolute', left:0, right:0, bottom:0,
            height:3, background:'rgba(0,0,0,.4)',
            borderBottomLeftRadius:8, borderBottomRightRadius:8, overflow:'hidden',
          }}>
            <div style={{width:`${Math.min(100, item.progress*100)}%`, height:'100%', background:'var(--accent)'}} />
          </div>
        )}
        {/* Hover overlay */}
        <div style={{
          position:'absolute', inset:0, borderRadius:8,
          background: h ? 'linear-gradient(180deg, rgba(0,0,0,.0) 30%, rgba(0,0,0,.55))' : 'transparent',
          display:'flex', alignItems:'flex-end', justifyContent:'space-between',
          padding:10, opacity: h ? 1 : 0, transition:'opacity .15s',
        }}>
          <div style={{
            width:32, height:32, borderRadius:'50%',
            background:'rgba(255,255,255,.92)', color:'#0B0B0D',
            display:'flex', alignItems:'center', justifyContent:'center',
          }}><Icon name="play" size={14} /></div>
          <div style={{display:'flex', gap:4}}>
            <IconBtn icon="plus" size={28} />
            <IconBtn icon="bookmark" size={28} />
          </div>
        </div>
        {/* Badges */}
        {item.badge && (
          <div style={{position:'absolute', left:8, top:8}}>
            <Badge tone={item.badge === 'NEW' ? 'accent' : 'default'}>{item.badge}</Badge>
          </div>
        )}
        {/* Duration */}
        <div style={{
          position:'absolute', right:8, bottom: item.progress>0 ? 10 : 8,
          padding:'2px 5px', borderRadius:4,
          background:'rgba(0,0,0,.65)',
          font:'500 10px/1 var(--mono)', color:'#fff', letterSpacing:'.04em',
        }}>{item.duration}</div>
      </div>
      <div style={{padding:'10px 2px 0', display:'flex', gap:8, alignItems:'flex-start'}}>
        <div style={{minWidth:0, flex:1}}>
          <div style={{
            font:'600 13.5px/1.25 var(--sans)', color:'var(--ink)',
            fontFamily: item.lang==='ar' ? 'var(--arabic)' : 'var(--sans)',
            letterSpacing: item.lang==='ar' ? 0 : '-.01em',
            whiteSpace:'nowrap', overflow:'hidden', textOverflow:'ellipsis',
            direction: item.lang==='ar' ? 'rtl' : 'ltr',
          }}>{item.title}</div>
          <div style={{
            font:'400 11.5px/1.3 var(--sans)', color:'var(--ink-3)',
            marginTop:3, whiteSpace:'nowrap', overflow:'hidden', textOverflow:'ellipsis',
            direction: item.lang==='ar' ? 'rtl' : 'ltr',
            fontFamily: item.lang==='ar' ? 'var(--arabic)' : 'var(--sans)',
          }}>{item.subtitle}</div>
        </div>
        <LangChip lang={item.lang} />
      </div>
    </div>
  );
}

function BigCard({ item, onPlay }){
  const [h, setH] = useState(false);
  return (
    <div onClick={()=>onPlay(item)} onMouseEnter={()=>setH(true)} onMouseLeave={()=>setH(false)} style={{cursor:'pointer'}}>
      <div style={{position:'relative'}}>
        <ThumbPlaceholder title={item.title} sub={item.subtitle} hue={item.tint} lang={item.lang} aspect="16/9" kind="resume" big />
        <div style={{
          position:'absolute', left:0, right:0, bottom:0,
          height:4, background:'rgba(0,0,0,.5)',
          borderBottomLeftRadius:8, borderBottomRightRadius:8, overflow:'hidden',
        }}>
          <div style={{width:`${Math.min(100, item.progress*100)}%`, height:'100%', background:'var(--accent)'}} />
        </div>
        <div style={{
          position:'absolute', inset:0, borderRadius:8,
          background: h ? 'linear-gradient(180deg, rgba(0,0,0,.0) 30%, rgba(0,0,0,.55))' : 'linear-gradient(180deg, rgba(0,0,0,.0) 60%, rgba(0,0,0,.35))',
          display:'flex', alignItems:'flex-end', padding:14,
          transition:'background .15s',
        }}>
          <div style={{display:'flex',alignItems:'center',gap:10}}>
            <div style={{
              width:36, height:36, borderRadius:'50%',
              background:'rgba(255,255,255,.94)', color:'#0B0B0D',
              display:'flex', alignItems:'center', justifyContent:'center',
            }}><Icon name="play" size={15} /></div>
            <div>
              <div style={{
                font:'600 13px/1.2 var(--sans)', color:'#fff', letterSpacing:'-.01em',
                fontFamily: item.lang==='ar' ? 'var(--arabic)' : 'var(--sans)',
                direction: item.lang==='ar' ? 'rtl' : 'ltr',
              }}>{item.title}</div>
              <div style={{
                font:'500 10px/1 var(--mono)', color:'rgba(255,255,255,.7)',
                marginTop:4, letterSpacing:'.06em',
              }}>RESUME · {Math.round(item.progress*100)}%</div>
            </div>
          </div>
        </div>
      </div>
    </div>
  );
}

Object.assign(window, { Library });
