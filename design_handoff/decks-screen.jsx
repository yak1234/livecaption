// Decks — saved words & phrases for spaced-repetition review.

function DecksScreen({ onStartReview }){
  const [lang, setLang] = useState('all');
  const items = DECK_ITEMS.filter(it => lang==='all' || it.lang===lang);
  const counts = {
    new: DECK_ITEMS.filter(i=>i.srs==='new').length,
    learning: DECK_ITEMS.filter(i=>i.srs==='learning').length,
    review: DECK_ITEMS.filter(i=>i.srs==='review').length,
    mature: DECK_ITEMS.filter(i=>i.srs==='mature').length,
  };
  return (
    <div style={{flex:1, minHeight:0, overflowY:'auto'}}>
      <div style={{padding:'24px 28px 12px'}}>
        <div style={{font:'500 10px/1 var(--mono)', color:'var(--ink-4)', letterSpacing:'.1em', marginBottom:8}}>DECKS · FSRS · DUE TODAY 14</div>
        <div style={{display:'flex', alignItems:'flex-end', justifyContent:'space-between'}}>
          <h1 style={{font:'600 24px/1.1 var(--sans)', letterSpacing:'-.02em', margin:0}}>Words & phrases</h1>
          <Btn size="md" kind="primary" icon="play" onClick={onStartReview}>Review 14 due</Btn>
        </div>
      </div>

      {/* SRS stat strip */}
      <div style={{padding:'10px 28px 20px', display:'flex', gap:10}}>
        <SRSStat label="New" value={counts.new} tone="default" />
        <SRSStat label="Learning" value={counts.learning} tone="warn" />
        <SRSStat label="Review" value={counts.review} tone="accent" />
        <SRSStat label="Mature" value={counts.mature} tone="good" />
        <SRSStat label="Today's streak" value="42d" tone="default" />
        <div style={{flex:1}} />
        <FilterPills label="Language" value={lang} onChange={setLang} options={[['all','All'],['fr','FR'],['ar','AR'],['es','ES']]} />
      </div>

      {/* Table */}
      <div style={{padding:'0 28px 40px'}}>
        <div style={{
          background:'var(--bg-1)', border:'1px solid var(--line)',
          borderRadius:10, overflow:'hidden',
        }}>
          <div style={{
            display:'grid', gridTemplateColumns:'1.6fr 1.4fr 60px 1.6fr 100px 110px 40px',
            padding:'10px 16px',
            font:'500 9.5px/1 var(--mono)', color:'var(--ink-4)', letterSpacing:'.08em',
            borderBottom:'1px solid var(--line)',
            background:'rgba(255,255,255,.02)',
          }}>
            <div>TOKEN / PHRASE</div>
            <div>GLOSS</div>
            <div>LANG</div>
            <div>SOURCE</div>
            <div>SRS</div>
            <div>ADDED</div>
            <div></div>
          </div>
          {items.map((it, i) => (
            <DeckRow key={it.id} item={it} last={i===items.length-1} />
          ))}
        </div>
      </div>
    </div>
  );
}

function SRSStat({ label, value, tone }){
  const toneColor = {
    default:'var(--ink-2)', warn:'var(--warn)', accent:'var(--accent)', good:'var(--good)',
  }[tone];
  return (
    <div style={{
      padding:'10px 14px', borderRadius:8,
      background:'var(--bg-1)', border:'1px solid var(--line)',
      minWidth:96, display:'flex', flexDirection:'column', gap:4,
    }}>
      <span style={{font:'500 10px/1 var(--mono)', color:'var(--ink-4)', letterSpacing:'.06em'}}>{label.toUpperCase()}</span>
      <span style={{font:'600 18px/1 var(--sans)', color:toneColor, letterSpacing:'-.01em'}}>{value}</span>
    </div>
  );
}

function DeckRow({ item, last }){
  const isArabic = item.lang === 'ar';
  return (
    <div style={{
      display:'grid', gridTemplateColumns:'1.6fr 1.4fr 60px 1.6fr 100px 110px 40px',
      padding:'12px 16px', alignItems:'center',
      borderBottom: last ? 0 : '1px solid var(--line)',
      cursor:'pointer',
    }}>
      <div style={{minWidth:0,
        font: isArabic ? '500 16px/1.2 var(--arabic)' : '500 14px/1.2 var(--sans)',
        color:'var(--ink)', direction: isArabic?'rtl':'ltr',
      }}>
        {item.token}
        <span style={{font:'400 11px/1 var(--mono)', color:'var(--ink-4)', marginLeft:8, marginRight:8}}>{item.lemma!=='—' ? `→ ${item.lemma}` : ''}</span>
      </div>
      <div style={{font:'400 12.5px/1.2 var(--sans)', color:'var(--ink-2)'}}>{item.gloss}</div>
      <div><LangChip lang={item.lang} /></div>
      <div style={{font:'400 12px/1.2 var(--sans)', color:'var(--ink-3)'}}>
        {item.source}
        <span style={{font:'500 10.5px/1 var(--mono)', color:'var(--ink-4)', marginLeft:6}}>@{item.ts}</span>
      </div>
      <div><SRSChip kind={item.srs} /></div>
      <div style={{font:'500 11px/1 var(--mono)', color:'var(--ink-3)'}}>{item.added}</div>
      <div style={{display:'flex',justifyContent:'flex-end'}}>
        <IconBtn icon="chevRight" size={24} />
      </div>
    </div>
  );
}

function SRSChip({ kind }){
  const map = {
    new:      { lbl:'NEW',      tone:'default' },
    learning: { lbl:'LEARNING', tone:'warn' },
    review:   { lbl:'REVIEW',   tone:'accent' },
    mature:   { lbl:'MATURE',   tone:'good' },
    phrase:   { lbl:'PHRASE',   tone:'default' },
  }[kind];
  return <Badge tone={map.tone}>{map.lbl}</Badge>;
}

Object.assign(window, { DecksScreen });
