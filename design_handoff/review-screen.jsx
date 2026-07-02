// Review — flashcard session for due deck items, FSRS-style.
// Distinct from generic Anki because the "source context" (line + clip + timestamp from the
// video where you saved this word) is a first-class element — that's the entire point of
// learning from video. Replay the moment, hear the word in context, then rate.

function ReviewScreen({ onExit }) {
  // Session: cycle through due deck items
  const queue = DECK_ITEMS.filter(it => it.srs === 'review' || it.srs === 'learning' || it.srs === 'new');
  const [idx, setIdx] = useState(0);
  const [revealed, setRevealed] = useState(false);
  const [cardType, setCardType] = useState('recognize'); // recognize | cloze | listen
  const [answered, setAnswered] = useState({ again:0, hard:0, good:0, easy:0 });
  const [showContext, setShowContext] = useState(true);

  const card = queue[idx];
  const isLast = idx >= queue.length - 1;
  const isArabic = card?.lang === 'ar';

  // Keyboard shortcuts
  useEffect(() => {
    const onKey = (e) => {
      if (e.key === ' ' || e.key === 'Enter') { e.preventDefault(); if (!revealed) setRevealed(true); }
      if (revealed && ['1','2','3','4'].includes(e.key)) {
        const r = {'1':'again','2':'hard','3':'good','4':'easy'}[e.key];
        rate(r);
      }
      if (e.key === 'Escape') onExit?.();
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  });

  const rate = (kind) => {
    setAnswered(a => ({ ...a, [kind]: a[kind]+1 }));
    if (isLast) {
      // session done — bounce to summary state
      setIdx(idx+1);
    } else {
      setIdx(idx+1);
      setRevealed(false);
    }
  };

  if (!card) {
    return <ReviewDone counts={answered} onExit={onExit} total={queue.length} />;
  }

  const progressPct = (idx / queue.length) * 100;

  return (
    <div style={{flex:1, minHeight:0, display:'flex', flexDirection:'column', background:'var(--bg)'}}>
      {/* Top bar */}
      <div style={{
        display:'flex', alignItems:'center', gap:14,
        padding:'12px 20px', borderBottom:'1px solid var(--line)',
      }}>
        <Btn icon="x" size="sm" kind="ghost" onClick={onExit}>End session</Btn>
        <Divider3 />
        <div style={{minWidth:0, flex:1}}>
          <div style={{display:'flex', alignItems:'center', gap:8, marginBottom:6}}>
            <span style={{font:'500 10px/1 var(--mono)', color:'var(--ink-4)', letterSpacing:'.08em'}}>REVIEW SESSION</span>
            <span style={{font:'500 11.5px/1 var(--mono)', color:'var(--ink-2)'}}>
              {idx+1} / {queue.length}
            </span>
            <div style={{flex:1}} />
            <SessionTallies counts={answered} />
          </div>
          <div style={{height:3, background:'rgba(255,255,255,.05)', borderRadius:2, overflow:'hidden'}}>
            <div style={{width:`${progressPct}%`, height:'100%', background:'var(--accent)', transition:'width .25s'}} />
          </div>
        </div>
        <Divider3 />
        <CardTypePicker value={cardType} onChange={setCardType} />
      </div>

      {/* Card area */}
      <div style={{
        flex:1, minHeight:0, display:'flex', alignItems:'flex-start', justifyContent:'center',
        overflowY:'auto', padding:'40px 28px 24px',
      }}>
        <div style={{
          width: '100%', maxWidth: 720,
          display:'flex', flexDirection:'column', gap:16,
        }}>
          {/* Card meta strip */}
          <div style={{display:'flex', alignItems:'center', gap:8, justifyContent:'space-between'}}>
            <div style={{display:'flex', alignItems:'center', gap:8}}>
              <SRSChip kind={card.srs} />
              <LangChip lang={card.lang} />
              <Badge>{cardType === 'recognize' ? 'RECOGNIZE' : cardType === 'cloze' ? 'CLOZE' : 'LISTEN'}</Badge>
            </div>
            <button onClick={()=>setShowContext(c=>!c)} style={{
              appearance:'none', border:0, cursor:'pointer', background:'transparent',
              font:'500 10.5px/1 var(--mono)', color:'var(--ink-3)', letterSpacing:'.06em',
              display:'inline-flex', alignItems:'center', gap:6,
            }}>
              <Icon name={showContext ? 'check' : 'plus'} size={12} />
              {showContext ? 'CONTEXT VISIBLE' : 'SHOW CONTEXT'}
            </button>
          </div>

          {/* Main card */}
          <div style={{
            background:'var(--bg-1)',
            border:'1px solid var(--line)',
            borderRadius:14,
            overflow:'hidden',
            boxShadow:'var(--shadow)',
          }}>
            {/* FRONT — prompt */}
            <div style={{
              padding:'42px 36px',
              borderBottom: revealed ? '1px solid var(--line)' : 0,
              display:'flex', flexDirection:'column', alignItems:'center', gap:16,
            }}>
              <span style={{font:'500 10px/1 var(--mono)', color:'var(--ink-4)', letterSpacing:'.1em'}}>
                {cardType === 'recognize' ? 'WHAT DOES THIS MEAN?' : cardType === 'cloze' ? 'FILL THE BLANK' : 'TYPE WHAT YOU HEAR'}
              </span>

              {cardType === 'cloze' ? (
                <ClozePrompt card={card} />
              ) : cardType === 'listen' ? (
                <ListenPrompt />
              ) : (
                <div style={{
                  font: isArabic ? '600 56px/1.15 var(--arabic)' : '600 56px/1.1 var(--sans)',
                  color:'var(--ink)', letterSpacing: isArabic ? 0 : '-.025em',
                  textAlign:'center', direction: isArabic ? 'rtl' : 'ltr',
                }}>{card.token}</div>
              )}

              <div style={{display:'flex', gap:6, alignItems:'center'}}>
                <Btn size="sm" kind="ghost" icon="vol">Pronounce</Btn>
                <Btn size="sm" kind="ghost" icon="play">Replay clip</Btn>
              </div>
            </div>

            {/* BACK — answer (revealed) */}
            {revealed && (
              <div style={{padding:'28px 36px 32px', animation:'captionIn .18s ease-out'}}>
                <div style={{font:'500 10px/1 var(--mono)', color:'var(--ink-4)', letterSpacing:'.1em', marginBottom:14, textAlign:'center'}}>
                  ANSWER
                </div>
                <div style={{textAlign:'center', marginBottom:18}}>
                  <div style={{font:'600 26px/1.2 var(--sans)', color:'var(--ink)', letterSpacing:'-.015em'}}>{card.gloss}</div>
                  {card.lemma !== '—' && (
                    <div style={{font:'500 12px/1 var(--mono)', color:'var(--ink-3)', marginTop:6, letterSpacing:'.04em'}}>
                      lemma → <span style={{color:'var(--ink-2)'}}>{card.lemma}</span>
                    </div>
                  )}
                </div>

                {/* Quick grammar / pos chip row */}
                <div style={{display:'flex', justifyContent:'center', gap:6, marginBottom:18, flexWrap:'wrap'}}>
                  <Pill>noun · f.</Pill>
                  <Pill>frequency · top 4 000</Pill>
                  <Pill>CEFR · A2</Pill>
                </div>

                {/* Conjugation strip (for verbs) — only show for the right card */}
                {card.token === 'reçu' && (
                  <ConjugationStrip />
                )}
              </div>
            )}
          </div>

          {/* SOURCE CONTEXT — the differentiator */}
          {showContext && (
            <SourceContext card={card} />
          )}

          {/* Action zone */}
          {!revealed ? (
            <div style={{display:'flex', justifyContent:'center', marginTop:6}}>
              <button onClick={()=>setRevealed(true)} style={{
                appearance:'none', border:'1px solid var(--line-2)', cursor:'pointer',
                background:'rgba(255,255,255,.04)', color:'var(--ink)',
                padding:'12px 22px', borderRadius:10,
                font:'500 13.5px/1 var(--sans)', letterSpacing:'-.005em',
                display:'inline-flex', alignItems:'center', gap:10,
              }}>
                Show answer
                <Kbd>Space</Kbd>
              </button>
            </div>
          ) : (
            <RatingRow onRate={rate} />
          )}

          {/* Hint footer */}
          <div style={{
            display:'flex', justifyContent:'center', gap:18,
            font:'500 10px/1 var(--mono)', color:'var(--ink-4)', letterSpacing:'.06em',
            marginTop:6,
          }}>
            <span><Kbd>Space</Kbd> reveal</span>
            <span><Kbd>1</Kbd> again · <Kbd>2</Kbd> hard · <Kbd>3</Kbd> good · <Kbd>4</Kbd> easy</span>
            <span><Kbd>Esc</Kbd> end</span>
          </div>
        </div>
      </div>
    </div>
  );
}

function Divider3(){ return <div style={{width:1, height:24, background:'var(--line)'}} />; }

function SessionTallies({ counts }){
  const items = [
    { k:'again', label:'AGAIN', tone:'var(--live)' },
    { k:'hard',  label:'HARD',  tone:'var(--warn)' },
    { k:'good',  label:'GOOD',  tone:'var(--accent)' },
    { k:'easy',  label:'EASY',  tone:'var(--good)' },
  ];
  return (
    <div style={{display:'flex', gap:10}}>
      {items.map(it => (
        <span key={it.k} style={{
          display:'inline-flex', alignItems:'center', gap:5,
          font:'500 10.5px/1 var(--mono)', color: counts[it.k] > 0 ? it.tone : 'var(--ink-4)',
          letterSpacing:'.04em',
        }}>
          <span style={{
            width:6, height:6, borderRadius:'50%',
            background: counts[it.k] > 0 ? it.tone : 'rgba(255,255,255,.08)',
          }} />
          {it.label} {counts[it.k]}
        </span>
      ))}
    </div>
  );
}

function CardTypePicker({ value, onChange }){
  return (
    <div style={{display:'flex', gap:2, padding:2, background:'var(--bg-1)', border:'1px solid var(--line)', borderRadius:7}}>
      {[['recognize','Recognize'],['cloze','Cloze'],['listen','Listen']].map(([k, lbl]) => (
        <button key={k} onClick={()=>onChange(k)} style={{
          appearance:'none', border:0, cursor:'pointer',
          padding:'5px 10px', borderRadius:5,
          background: value === k ? 'rgba(255,255,255,.07)' : 'transparent',
          color: value === k ? 'var(--ink)' : 'var(--ink-3)',
          font:'500 11.5px/1 var(--sans)',
        }}>{lbl}</button>
      ))}
    </div>
  );
}

function ClozePrompt({ card }){
  // Use the source sentence with the card token blanked out.
  const sample = card.token === 'reçu'
    ? "Marc, j'ai _____ une lettre ce matin."
    : card.token === 'gare'
      ? "Tu te souviens du café près de la _____ ?"
      : "_____ vient de Bruxelles.";
  const parts = sample.split('_____');
  return (
    <div style={{
      font:'500 28px/1.4 var(--sans)', color:'var(--ink-2)', letterSpacing:'-.015em',
      textAlign:'center', maxWidth:560,
    }}>
      {parts[0]}
      <span style={{
        display:'inline-block', minWidth:84, padding:'0 14px',
        borderBottom:'2px solid var(--accent)',
        color:'var(--accent)',
        margin:'0 2px',
      }}>?</span>
      {parts[1]}
    </div>
  );
}

function ListenPrompt(){
  return (
    <div style={{display:'flex', flexDirection:'column', alignItems:'center', gap:14}}>
      <button style={{
        appearance:'none', border:'1px solid var(--line-2)', cursor:'pointer',
        background:'rgba(255,255,255,.03)', color:'var(--accent)',
        width:80, height:80, borderRadius:'50%',
        display:'inline-flex', alignItems:'center', justifyContent:'center',
      }}><Icon name="play" size={24} /></button>
      <div style={{display:'flex', alignItems:'center', gap:3}}>
        {Array.from({length:32}, (_,i) => (
          <div key={i} style={{
            width:3,
            height: 6 + Math.abs(Math.sin(i*0.5)+Math.cos(i*0.2))*14,
            background: i < 18 ? 'var(--accent)' : 'rgba(255,255,255,.18)',
            borderRadius:1.5,
          }} />
        ))}
      </div>
      <span style={{font:'500 11px/1 var(--mono)', color:'var(--ink-4)', letterSpacing:'.06em'}}>0:00 / 0:02 · 0.75×</span>
    </div>
  );
}

function ConjugationStrip(){
  const rows = [
    { person:'je',         val:'reçois'    },
    { person:'tu',         val:'reçois'    },
    { person:'il / elle',  val:'reçoit'    },
    { person:'nous',       val:'recevons'  },
    { person:'vous',       val:'recevez'   },
    { person:'ils / elles',val:'reçoivent' },
  ];
  return (
    <div style={{
      background:'rgba(255,255,255,.025)', border:'1px solid var(--line)',
      borderRadius:8, padding:'12px 16px',
    }}>
      <div style={{font:'500 9.5px/1 var(--mono)', color:'var(--ink-4)', letterSpacing:'.1em', marginBottom:10}}>
        RECEVOIR · INDICATIF PRÉSENT
      </div>
      <div style={{display:'grid', gridTemplateColumns:'repeat(3, 1fr)', gap:'8px 18px'}}>
        {rows.map(r => (
          <div key={r.person} style={{display:'flex', alignItems:'baseline', gap:8}}>
            <span style={{font:'500 11px/1.3 var(--mono)', color:'var(--ink-4)', minWidth:60}}>{r.person}</span>
            <span style={{font:'500 13px/1.3 var(--sans)', color:'var(--ink)'}}>{r.val}</span>
          </div>
        ))}
      </div>
    </div>
  );
}

function SourceContext({ card }){
  // Highlight the saved token within the source sentence.
  const isArabic = card.lang === 'ar';
  const sentence = card.token === 'reçu'
    ? "Marc, j'ai reçu une lettre ce matin."
    : card.token === 'gare'
      ? "Tu te souviens du café près de la gare ?"
      : card.token === "j'ai reçu une lettre"
        ? "Marc, j'ai reçu une lettre ce matin."
        : card.token === 'بيت'
          ? "هذا بيت قديم جداً في وسط المدينة."
          : card.token === 'مساء الخير'
            ? "مساء الخير، تفضل بالدخول."
            : card.token === 'patio'
              ? "El patio cerrado guarda muchos secretos."
              : card.token === 'chemin'
                ? "On s'est trompés de chemin."
                : `${card.token} — example sentence.`;
  const native = card.token === 'reçu' ? "Marc, I got a letter this morning."
    : card.token === 'gare' ? "Do you remember the café near the station?"
    : card.token === "j'ai reçu une lettre" ? "Marc, I got a letter this morning."
    : card.token === 'بيت' ? "This is a very old house in the city center."
    : card.token === 'مساء الخير' ? "Good evening, please come in."
    : card.token === 'patio' ? "The closed courtyard keeps many secrets."
    : card.token === 'chemin' ? "We took the wrong path."
    : "—";
  // Highlight token inside sentence
  const idx = sentence.indexOf(card.token);
  const before = idx >= 0 ? sentence.slice(0, idx) : sentence;
  const hit = idx >= 0 ? card.token : '';
  const after = idx >= 0 ? sentence.slice(idx + card.token.length) : '';

  return (
    <div style={{
      background:'rgba(255,255,255,.018)',
      border:'1px solid var(--line)',
      borderRadius:12,
      overflow:'hidden',
      display:'grid', gridTemplateColumns:'180px 1fr',
    }}>
      {/* clip thumbnail */}
      <div style={{position:'relative', borderRight:'1px solid var(--line)'}}>
        <ThumbPlaceholder title={card.source} sub={card.ts} lang={card.lang} kind="clip" aspect="4/3" />
        <div style={{
          position:'absolute', inset:0,
          display:'flex', alignItems:'center', justifyContent:'center',
          background:'rgba(0,0,0,.25)',
        }}>
          <button style={{
            appearance:'none', border:0, cursor:'pointer',
            width:38, height:38, borderRadius:'50%',
            background:'rgba(255,255,255,.92)', color:'#0B0B0D',
            display:'inline-flex', alignItems:'center', justifyContent:'center',
          }}><Icon name="play" size={14} /></button>
        </div>
        <div style={{
          position:'absolute', bottom:8, left:8, right:8,
          font:'500 9.5px/1 var(--mono)', color:'rgba(255,255,255,.7)',
          letterSpacing:'.06em', display:'flex', justifyContent:'space-between',
        }}>
          <span>{card.ts}</span>
          <span>±3s LOOP</span>
        </div>
      </div>

      {/* sentence */}
      <div style={{padding:'14px 18px'}}>
        <div style={{font:'500 10px/1 var(--mono)', color:'var(--ink-4)', letterSpacing:'.08em', marginBottom:8}}>
          SOURCE · {card.source.toUpperCase()} · @{card.ts}
        </div>
        <div style={{
          font: isArabic ? '500 18px/1.45 var(--arabic)' : '500 17px/1.4 var(--sans)',
          color:'var(--ink-2)', direction: isArabic?'rtl':'ltr',
          textWrap:'pretty',
        }}>
          {before}
          <span style={{
            background:'color-mix(in oklch, var(--accent) 18%, transparent)',
            color:'var(--ink)',
            padding:'0 3px', borderRadius:3,
            borderBottom:'1.5px solid color-mix(in oklch, var(--accent) 60%, transparent)',
          }}>{hit}</span>
          {after}
        </div>
        <div style={{
          font:'400 13px/1.4 var(--sans)', color:'var(--ink-3)', marginTop:6,
        }}>{native}</div>
      </div>
    </div>
  );
}

function RatingRow({ onRate }){
  const buttons = [
    { kind:'again', label:'Again', sub:'<1m',  tone:'live',   key:'1' },
    { kind:'hard',  label:'Hard',  sub:'8m',   tone:'warn',   key:'2' },
    { kind:'good',  label:'Good',  sub:'1d',   tone:'accent', key:'3' },
    { kind:'easy',  label:'Easy',  sub:'4d',   tone:'good',   key:'4' },
  ];
  return (
    <div style={{display:'grid', gridTemplateColumns:'repeat(4, 1fr)', gap:8}}>
      {buttons.map(b => <RatingBtn key={b.kind} {...b} onClick={()=>onRate(b.kind)} />)}
    </div>
  );
}

function RatingBtn({ kind, label, sub, tone, onKey, key:kbd, onClick }){
  const [h,setH] = useState(false);
  const colorMap = {
    live:   { base:'var(--live)' },
    warn:   { base:'var(--warn)' },
    accent: { base:'var(--accent)' },
    good:   { base:'var(--good)' },
  }[tone];
  return (
    <button onClick={onClick} onMouseEnter={()=>setH(true)} onMouseLeave={()=>setH(false)} style={{
      appearance:'none', cursor:'pointer',
      padding:'14px 12px', borderRadius:10,
      background: h
        ? `color-mix(in oklch, ${colorMap.base} 18%, transparent)`
        : `color-mix(in oklch, ${colorMap.base} 7%, transparent)`,
      border:`1px solid color-mix(in oklch, ${colorMap.base} 28%, transparent)`,
      color: colorMap.base,
      display:'flex', flexDirection:'column', alignItems:'center', gap:4,
      transition:'background .12s',
    }}>
      <div style={{display:'flex', alignItems:'center', gap:8}}>
        <span style={{font:'600 14px/1 var(--sans)', letterSpacing:'-.005em'}}>{label}</span>
        <Kbd>{kbd}</Kbd>
      </div>
      <span style={{font:'500 10.5px/1 var(--mono)', color:'var(--ink-3)', letterSpacing:'.04em'}}>
        next · {sub}
      </span>
    </button>
  );
}

function ReviewDone({ counts, onExit, total }){
  const accuracy = total === 0 ? 0 : Math.round(((counts.good + counts.easy) / total) * 100);
  return (
    <div style={{flex:1, display:'flex', alignItems:'center', justifyContent:'center', padding:40}}>
      <div style={{
        width:'100%', maxWidth:480,
        background:'var(--bg-1)', border:'1px solid var(--line)',
        borderRadius:14, padding:'32px 32px 28px',
        boxShadow:'var(--shadow)', textAlign:'center',
      }}>
        <div style={{
          width:54, height:54, borderRadius:'50%',
          background:'color-mix(in oklch, var(--good) 18%, transparent)',
          border:'1px solid color-mix(in oklch, var(--good) 40%, transparent)',
          color:'var(--good)',
          display:'flex',alignItems:'center',justifyContent:'center',
          margin:'0 auto 18px',
        }}><Icon name="check" size={22} /></div>
        <h2 style={{font:'600 22px/1.2 var(--sans)', margin:0, color:'var(--ink)', letterSpacing:'-.015em'}}>
          Session complete
        </h2>
        <div style={{font:'400 13px/1.5 var(--sans)', color:'var(--ink-3)', marginTop:6}}>
          {total} card{total===1?'':'s'} reviewed · {accuracy}% retained · streak 43 days
        </div>

        <div style={{
          display:'grid', gridTemplateColumns:'repeat(4, 1fr)', gap:8,
          padding:'24px 0 18px', borderBottom:'1px solid var(--line)', marginBottom:18,
        }}>
          <DoneStat label="Again" value={counts.again} tone="var(--live)" />
          <DoneStat label="Hard"  value={counts.hard}  tone="var(--warn)" />
          <DoneStat label="Good"  value={counts.good}  tone="var(--accent)" />
          <DoneStat label="Easy"  value={counts.easy}  tone="var(--good)" />
        </div>

        <div style={{display:'flex', gap:8, justifyContent:'center'}}>
          <Btn size="md" kind="primary" icon="play">Review 4 more</Btn>
          <Btn size="md" kind="default" onClick={onExit}>Back to decks</Btn>
        </div>
      </div>
    </div>
  );
}

function DoneStat({ label, value, tone }){
  return (
    <div style={{padding:'10px 0', borderRadius:7}}>
      <div style={{font:'600 22px/1 var(--sans)', color:tone}}>{value}</div>
      <div style={{font:'500 10px/1 var(--mono)', color:'var(--ink-4)', letterSpacing:'.08em', marginTop:6}}>{label.toUpperCase()}</div>
    </div>
  );
}

Object.assign(window, { ReviewScreen });
