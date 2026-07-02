// Live screen — IPTV channels, YouTube live, radio, screen capture.

function LiveScreen({ onWatchLive, confidenceThreshold }) {
  const [tab, setTab] = useState('iptv'); // iptv | youtube | radio | capture
  const [active, setActive] = useState('fr-cine'); // currently selected
  return (
    <div style={{flex:1, minHeight:0, display:'flex', flexDirection:'column'}}>
      {/* Header */}
      <div style={{padding:'24px 28px 0'}}>
        <div style={{font:'500 10px/1 var(--mono)', color:'var(--ink-4)', letterSpacing:'.1em', marginBottom:8}}>
          LIVE · 8 SOURCES CONNECTED · LAST SYNC 12s AGO
        </div>
        <div style={{display:'flex', alignItems:'flex-end', justifyContent:'space-between'}}>
          <h1 style={{font:'600 24px/1.1 var(--sans)', letterSpacing:'-.02em', margin:0, color:'var(--ink)'}}>Live & streaming</h1>
          <div style={{display:'flex', gap:6}}>
            <Btn size="sm" kind="ghost" icon="download">Import M3U</Btn>
            <Btn size="sm" kind="default" icon="plus">Add source</Btn>
          </div>
        </div>
      </div>

      {/* Tabs */}
      <div style={{padding:'18px 28px 0', display:'flex', gap:2, borderBottom:'1px solid var(--line)'}}>
        <BigTab active={tab==='iptv'}    onClick={()=>setTab('iptv')}    icon="tv"    badge="8">IPTV</BigTab>
        <BigTab active={tab==='youtube'} onClick={()=>setTab('youtube')} icon="yt"    badge="3 live">YouTube Live</BigTab>
        <BigTab active={tab==='radio'}   onClick={()=>setTab('radio')}   icon="radio" badge="4">Radio</BigTab>
        <BigTab active={tab==='capture'} onClick={()=>setTab('capture')} icon="cam">Screen / Mic</BigTab>
      </div>

      <div style={{flex:1, minHeight:0, display:'flex'}}>
        {/* Left list */}
        <div style={{
          width: 360, flexShrink:0,
          borderRight:'1px solid var(--line)',
          display:'flex', flexDirection:'column',
        }}>
          {tab === 'iptv' && <IPTVList active={active} onSelect={setActive} />}
          {tab === 'radio' && <RadioList />}
          {tab === 'youtube' && <YouTubeList />}
          {tab === 'capture' && <CaptureSetup />}
        </div>

        {/* Right preview */}
        <div style={{flex:1, minWidth:0, display:'flex', flexDirection:'column'}}>
          {tab === 'iptv' && <LivePreview channel={CHANNELS.find(c=>c.id===active)} onWatch={onWatchLive} confidenceThreshold={confidenceThreshold} />}
          {tab === 'radio' && <RadioPreview confidenceThreshold={confidenceThreshold} />}
          {tab === 'youtube' && <YouTubePreview confidenceThreshold={confidenceThreshold} />}
          {tab === 'capture' && <CapturePreview confidenceThreshold={confidenceThreshold} />}
        </div>
      </div>
    </div>
  );
}

function BigTab({ active, onClick, icon, children, badge }){
  return (
    <button onClick={onClick} style={{
      appearance:'none', border:0, background:'transparent', cursor:'pointer',
      padding:'12px 16px', display:'inline-flex', alignItems:'center', gap:8,
      color: active ? 'var(--ink)' : 'var(--ink-3)',
      font:'500 13px/1 var(--sans)', letterSpacing:'-.01em',
      borderBottom: active ? '1.5px solid var(--accent)' : '1.5px solid transparent',
      marginBottom:-1,
    }}>
      <Icon name={icon} size={15} />
      {children}
      {badge && <span style={{
        font:'500 9.5px/1 var(--mono)', color:'var(--ink-4)',
        padding:'2px 5px', borderRadius:4,
        background:'rgba(255,255,255,.05)',
        letterSpacing:'.04em',
      }}>{badge}</span>}
    </button>
  );
}

function IPTVList({ active, onSelect }){
  const cats = [
    { id:'all',     name:'All channels',   count: CHANNELS.length },
    { id:'news',    name:'News',           count: CHANNELS.filter(c=>c.cat==='news').length },
    { id:'culture', name:'Culture',        count: CHANNELS.filter(c=>c.cat==='culture').length },
    { id:'film',    name:'Film',           count: CHANNELS.filter(c=>c.cat==='film').length },
    { id:'sport',   name:'Sport',          count: CHANNELS.filter(c=>c.cat==='sport').length },
    { id:'doc',     name:'Docs',           count: CHANNELS.filter(c=>c.cat==='doc').length },
  ];
  const [cat, setCat] = useState('all');
  const filtered = CHANNELS.filter(c => cat === 'all' || c.cat === cat);

  return (
    <>
      <div style={{padding:'12px 16px 8px', borderBottom:'1px solid var(--line)'}}>
        <SearchInputSmall placeholder="Filter channels" />
      </div>
      <div style={{display:'flex', gap:2, padding:'10px 12px', borderBottom:'1px solid var(--line)', overflowX:'auto'}}>
        {cats.map(c => (
          <button key={c.id} onClick={()=>setCat(c.id)} style={{
            appearance:'none', border:0, cursor:'pointer',
            padding:'4px 9px', borderRadius:5, flexShrink:0,
            background: cat === c.id ? 'rgba(255,255,255,.07)' : 'transparent',
            color: cat === c.id ? 'var(--ink)' : 'var(--ink-3)',
            font:'500 11.5px/1 var(--sans)',
          }}>{c.name}<span style={{color:'var(--ink-4)', marginLeft:6, font:'500 10px/1 var(--mono)'}}>{c.count}</span></button>
        ))}
      </div>
      <div style={{flex:1, overflowY:'auto', padding:'8px 8px 24px'}}>
        {filtered.map(c => (
          <ChannelRow key={c.id} ch={c} active={c.id === active} onClick={()=>onSelect(c.id)} />
        ))}
      </div>
      <div style={{padding:'10px 16px', borderTop:'1px solid var(--line)', display:'flex', alignItems:'center', justifyContent:'space-between'}}>
        <div style={{font:'500 10px/1 var(--mono)', color:'var(--ink-4)', letterSpacing:'.06em'}}>
          M3U · my-playlist.m3u8 · 8 ch
        </div>
        <Btn size="sm" kind="ghost">Reload</Btn>
      </div>
    </>
  );
}

function ChannelRow({ ch, active, onClick }){
  return (
    <div onClick={onClick} style={{
      display:'flex', alignItems:'center', gap:12,
      padding:'10px 10px', borderRadius:8, cursor:'pointer',
      background: active ? 'rgba(255,255,255,.05)' : 'transparent',
      border: active ? '1px solid var(--line-2)' : '1px solid transparent',
      marginBottom:2,
    }}>
      <div style={{
        width:44, height:44, borderRadius:7, flexShrink:0,
        background:`linear-gradient(135deg, oklch(0.18 0.03 ${ch.lang==='fr'?240:ch.lang==='ar'?40:120}), oklch(0.12 0.02 ${ch.lang==='fr'?260:ch.lang==='ar'?20:140}))`,
        border:'1px solid var(--line)',
        display:'flex', alignItems:'center', justifyContent:'center',
        font:'600 11px/1 var(--mono)', color:'rgba(255,255,255,.75)', letterSpacing:'.02em',
        fontFamily: ch.lang==='ar' ? 'var(--arabic)' : 'var(--mono)',
      }}>{ch.lang==='ar' ? ch.name.slice(0,2) : ch.name.split(' ').map(w=>w[0]).slice(0,2).join('')}</div>
      <div style={{minWidth:0, flex:1}}>
        <div style={{
          display:'flex', alignItems:'center', gap:6, marginBottom:2,
          fontFamily: ch.lang==='ar' ? 'var(--arabic)' : 'var(--sans)',
          direction: ch.lang==='ar' ? 'rtl' : 'ltr',
        }}>
          <span style={{font:'600 13px/1.2 var(--sans)', color:'var(--ink)', letterSpacing:'-.01em',
            fontFamily: ch.lang==='ar' ? 'var(--arabic)' : 'var(--sans)',
          }}>{ch.name}</span>
        </div>
        <div style={{font:'400 11.5px/1.25 var(--sans)', color:'var(--ink-3)',
          overflow:'hidden', textOverflow:'ellipsis', whiteSpace:'nowrap',
          direction: ch.lang==='ar' ? 'rtl' : 'ltr',
          fontFamily: ch.lang==='ar' ? 'var(--arabic)' : 'var(--sans)',
        }}>{ch.now}</div>
      </div>
      <div style={{display:'flex', flexDirection:'column', alignItems:'flex-end', gap:4}}>
        <Badge tone="live"><LED color="var(--live)" pulse /> &nbsp; LIVE</Badge>
        <span style={{font:'500 10px/1 var(--mono)', color:'var(--ink-4)'}}>{ch.viewers}</span>
      </div>
    </div>
  );
}

function LivePreview({ channel, onWatch, confidenceThreshold }){
  if (!channel) return null;
  return (
    <div style={{flex:1, display:'flex', flexDirection:'column'}}>
      {/* Stage */}
      <div style={{
        flex:1, minHeight:0,
        margin:18, borderRadius:10,
        position:'relative',
        background:'#000', overflow:'hidden',
        border:'1px solid var(--line)',
      }}>
        <VideoStill title={channel.name} sub={channel.now} lang={channel.lang} />

        {/* HUD */}
        <div style={{position:'absolute', top:14, left:14, display:'flex', gap:6, alignItems:'center'}}>
          <Badge tone="live"><LED color="var(--live)" pulse /> &nbsp; LIVE · {channel.signal}</Badge>
          <Badge><LED color="var(--good)" pulse /> &nbsp; PARAKEET STREAMING</Badge>
          <Badge>BUF 1.2s</Badge>
        </div>
        <div style={{position:'absolute', top:14, right:14, display:'flex', gap:6}}>
          <Badge>{channel.viewers} viewers</Badge>
        </div>

        {/* Caption strip — rolling */}
        <div style={{
          position:'absolute', left:18, right:18, bottom:18,
          padding:'14px 18px',
          background:'rgba(8,8,10,.78)',
          backdropFilter:'blur(8px)',
          WebkitBackdropFilter:'blur(8px)',
          border:'1px solid var(--line-2)',
          borderRadius:10,
        }}>
          {LIVE_CAPTIONS_FR.map((c, i) => {
            const live = c.t === 'live';
            return (
              <div key={i} style={{
                display:'flex', alignItems:'flex-start', gap:14,
                padding:'4px 0',
                opacity: live ? 1 : (0.5 - i*0.08),
              }}>
                <div style={{
                  font:'500 10px/1.4 var(--mono)', color: live?'var(--accent)':'var(--ink-4)',
                  width:46, flexShrink:0, paddingTop:5, letterSpacing:'.04em',
                }}>{live ? 'LIVE' : c.t}</div>
                <div style={{minWidth:0, flex:1}}>
                  <div style={{font:'500 17px/1.35 var(--sans)', color:'var(--ink)'}}>
                    {c.target}
                    {c.partial && <span style={{display:'inline-block', width:2, height:14, marginLeft:3, background:'var(--accent)', verticalAlign:'-2px', animation:'caret 1s infinite'}} />}
                  </div>
                  <div style={{font:'400 13px/1.4 var(--sans)', color:'var(--ink-3)', marginTop:2}}>{c.native}</div>
                </div>
                <div style={{flexShrink:0, paddingTop:6}}>
                  <ConfidenceBar value={c.conf} threshold={confidenceThreshold} />
                </div>
              </div>
            );
          })}
        </div>
      </div>

      {/* Bottom bar */}
      <div style={{padding:'8px 18px 18px', display:'flex', alignItems:'center', gap:12}}>
        <button onClick={()=>onWatch(channel)} style={{
          appearance:'none', border:0, cursor:'pointer',
          padding:'10px 16px', borderRadius:8,
          background:'var(--ink)', color:'var(--bg)',
          font:'600 13px/1 var(--sans)', letterSpacing:'-.005em',
          display:'inline-flex', alignItems:'center', gap:8,
        }}><Icon name="play" size={14} /> Watch fullscreen</button>
        <Btn size="md" kind="default" icon="captions">Captions on</Btn>
        <Btn size="md" kind="ghost" icon="bookmark">Record from now</Btn>
        <div style={{flex:1}} />
        <span style={{font:'500 11px/1 var(--mono)', color:'var(--ink-4)'}}>NEXT · {channel.next}</span>
      </div>
    </div>
  );
}

function ConfidenceBar({ value, threshold=0.6 }){
  const pct = Math.round(value*100);
  const tone = value < threshold ? 'var(--warn)' : value < 0.85 ? 'var(--ink-2)' : 'var(--good)';
  return (
    <div style={{display:'flex', alignItems:'center', gap:6}}>
      <div style={{width:36, height:3, background:'rgba(255,255,255,.06)', borderRadius:2}}>
        <div style={{width:`${pct}%`, height:'100%', background:tone, borderRadius:2}} />
      </div>
      <span style={{font:'500 10px/1 var(--mono)', color:tone}}>{pct}</span>
    </div>
  );
}

function RadioList(){
  return (
    <>
      <div style={{padding:'12px 16px 8px', borderBottom:'1px solid var(--line)'}}>
        <SearchInputSmall placeholder="Filter radio" />
      </div>
      <div style={{flex:1, overflowY:'auto', padding:'8px 8px 24px'}}>
        {RADIO.map(r => (
          <div key={r.id} style={{
            display:'flex', alignItems:'center', gap:12, padding:'10px 10px',
            borderRadius:8, cursor:'pointer', marginBottom:2,
            background: r.id==='fr-inter' ? 'rgba(255,255,255,.05)' : 'transparent',
          }}>
            <div style={{
              width:44, height:44, borderRadius:7, flexShrink:0,
              background:'rgba(255,255,255,.04)', border:'1px solid var(--line)',
              display:'flex',alignItems:'center',justifyContent:'center', color:'var(--ink-2)',
            }}><Icon name="radio" size={18} /></div>
            <div style={{minWidth:0, flex:1}}>
              <div style={{font:'600 13px/1.2 var(--sans)', color:'var(--ink)', marginBottom:3,
                fontFamily: r.lang==='ar'?'var(--arabic)':'var(--sans)',
                direction: r.lang==='ar'?'rtl':'ltr',
              }}>{r.name}</div>
              <div style={{font:'400 11.5px/1.25 var(--sans)', color:'var(--ink-3)',
                overflow:'hidden', textOverflow:'ellipsis', whiteSpace:'nowrap',
                fontFamily: r.lang==='ar'?'var(--arabic)':'var(--sans)',
                direction: r.lang==='ar'?'rtl':'ltr',
              }}>{r.now}</div>
            </div>
            <Badge tone="live"><LED color="var(--live)" pulse /> &nbsp; ON AIR</Badge>
          </div>
        ))}
      </div>
    </>
  );
}

function RadioPreview({ confidenceThreshold }){
  return (
    <div style={{flex:1, padding:18, display:'flex', flexDirection:'column'}}>
      <div style={{
        flex:1, borderRadius:10, border:'1px solid var(--line)',
        background:'linear-gradient(180deg, oklch(0.13 0.015 240), oklch(0.09 0.01 240))',
        padding:32, display:'flex', flexDirection:'column',
      }}>
        <div style={{display:'flex', alignItems:'center', gap:14, marginBottom:24}}>
          <div style={{
            width:80, height:80, borderRadius:14, flexShrink:0,
            background:'rgba(255,255,255,.04)', border:'1px solid var(--line-2)',
            display:'flex',alignItems:'center',justifyContent:'center', color:'var(--accent)',
          }}><Icon name="radio" size={36} stroke={1.4} /></div>
          <div>
            <div style={{font:'500 10px/1 var(--mono)', color:'var(--ink-4)', letterSpacing:'.1em', marginBottom:6}}>NOW PLAYING</div>
            <div style={{font:'600 22px/1.15 var(--sans)', color:'var(--ink)', letterSpacing:'-.01em'}}>Radio Inter</div>
            <div style={{font:'400 14px/1.3 var(--sans)', color:'var(--ink-2)', marginTop:4}}>Le grand entretien — invitée : Sophie L.</div>
          </div>
        </div>

        {/* Big waveform */}
        <div style={{
          padding:'16px 18px',
          background:'rgba(255,255,255,.025)', border:'1px solid var(--line)', borderRadius:10,
          marginBottom:18,
        }}>
          <div style={{display:'flex',alignItems:'center', gap:10, marginBottom:10}}>
            <LED color="var(--good)" pulse />
            <span style={{font:'500 10.5px/1 var(--mono)', color:'var(--ink-2)', letterSpacing:'.06em'}}>STREAMING · 128 kbps · MP3 · fr-FR</span>
            <div style={{flex:1}} />
            <span style={{font:'500 10.5px/1 var(--mono)', color:'var(--ink-3)'}}>4.2k listeners</span>
          </div>
          <BigWave />
        </div>

        {/* Captions */}
        <div style={{
          flex:1, padding:'14px 18px',
          background:'rgba(255,255,255,.025)', border:'1px solid var(--line)', borderRadius:10,
        }}>
          <div style={{font:'500 10px/1 var(--mono)', color:'var(--ink-4)', letterSpacing:'.08em', marginBottom:10}}>
            LIVE CAPTIONS · FR → EN · PARAKEET
          </div>
          {LIVE_CAPTIONS_FR.map((c,i) => (
            <div key={i} style={{
              padding:'8px 0',
              borderBottom: i < LIVE_CAPTIONS_FR.length-1 ? '1px dashed var(--line)' : 0,
              opacity: c.t==='live' ? 1 : (0.6 - i*0.1),
            }}>
              <div style={{display:'flex', alignItems:'center', gap:8, marginBottom:3}}>
                <span style={{font:'500 10px/1 var(--mono)', color: c.t==='live'?'var(--accent)':'var(--ink-4)'}}>
                  {c.t==='live' ? 'LIVE' : c.t}
                </span>
                <ConfidenceBar value={c.conf} threshold={confidenceThreshold} />
              </div>
              <div style={{font:'500 16px/1.35 var(--sans)', color:'var(--ink)'}}>{c.target}
                {c.partial && <span style={{display:'inline-block', width:2, height:13, marginLeft:3, background:'var(--accent)', verticalAlign:'-2px', animation:'caret 1s infinite'}} />}
              </div>
              <div style={{font:'400 12.5px/1.4 var(--sans)', color:'var(--ink-3)', marginTop:2}}>{c.native}</div>
            </div>
          ))}
        </div>
      </div>
    </div>
  );
}

function BigWave(){
  const bars = Array.from({length:120}, (_,i) => 6 + Math.abs(Math.sin(i*0.4) + Math.cos(i*0.15)*0.8) * 22);
  return (
    <svg viewBox={`0 0 ${120*3} 60`} width="100%" height="60" preserveAspectRatio="none">
      {bars.map((h,i) => (
        <rect key={i} x={i*3} y={(60-h)/2} width={1.8} height={h} rx={1}
          fill={i < 80 ? 'var(--accent)' : 'rgba(255,255,255,.15)'} />
      ))}
    </svg>
  );
}

function YouTubeList(){
  return (
    <>
      <div style={{padding:'12px 16px 8px', borderBottom:'1px solid var(--line)'}}>
        <SearchInputSmall placeholder="Paste a YouTube URL or filter" />
      </div>
      <div style={{flex:1, overflowY:'auto', padding:'8px 8px 24px'}}>
        <YTRow title="France Info — Le 20h" sub="Live · journal du soir" lang="fr" viewers="4.2k" active />
        <YTRow title="Le Monde — Direct" sub="En direct · actualités" lang="fr" viewers="1.1k" />
        <YTRow title="Al Jazeera Arabic — مباشر" sub="بث مباشر · نشرة الأخبار" lang="ar" viewers="12.4k" />
        <div style={{font:'500 10px/1 var(--mono)', color:'var(--ink-4)', letterSpacing:'.08em', padding:'14px 8px 8px'}}>
          SUBSCRIPTIONS · NOT LIVE
        </div>
        <YTRow title="Easy French" sub="Last upload · 2 days ago" lang="fr" />
        <YTRow title="Inner French" sub="Last upload · 5 days ago" lang="fr" />
      </div>
    </>
  );
}

function YTRow({ title, sub, lang, viewers, active }){
  return (
    <div style={{
      display:'flex', alignItems:'center', gap:12, padding:'10px 10px',
      borderRadius:8, cursor:'pointer', marginBottom:2,
      background: active ? 'rgba(255,255,255,.05)' : 'transparent',
    }}>
      <div style={{
        width:64, height:36, borderRadius:5, flexShrink:0,
        background:'linear-gradient(135deg, oklch(0.18 0.04 25), oklch(0.12 0.02 15))',
        border:'1px solid var(--line)',
        display:'flex',alignItems:'center',justifyContent:'center',
      }}><Icon name="yt" size={16} style={{color:'rgba(255,255,255,.6)'}} /></div>
      <div style={{minWidth:0, flex:1}}>
        <div style={{font:'600 13px/1.2 var(--sans)', color:'var(--ink)',
          fontFamily: lang==='ar'?'var(--arabic)':'var(--sans)',
          direction: lang==='ar'?'rtl':'ltr',
        }}>{title}</div>
        <div style={{font:'400 11.5px/1.25 var(--sans)', color:'var(--ink-3)', marginTop:2,
          fontFamily: lang==='ar'?'var(--arabic)':'var(--sans)',
          direction: lang==='ar'?'rtl':'ltr',
        }}>{sub}</div>
      </div>
      {viewers && <Badge tone="live"><LED color="var(--live)" pulse /> &nbsp; LIVE</Badge>}
    </div>
  );
}

function YouTubePreview({ confidenceThreshold }){
  return (
    <div style={{flex:1, padding:18, display:'flex', flexDirection:'column'}}>
      <div style={{
        flex:1, borderRadius:10, border:'1px solid var(--line)',
        background:'#000', position:'relative', overflow:'hidden', marginBottom:14,
      }}>
        <VideoStill title="France Info — Le 20h" sub="Live · journal du soir" lang="fr" />
        <div style={{position:'absolute', top:14, left:14, display:'flex', gap:6}}>
          <Badge tone="live"><LED color="var(--live)" pulse /> &nbsp; YOUTUBE LIVE</Badge>
          <Badge><LED color="var(--good)" pulse /> &nbsp; CAPTIONS · MIX (YT + PARAKEET)</Badge>
        </div>
        <div style={{
          position:'absolute', left:18, right:18, bottom:18,
          padding:'12px 18px',
          background:'rgba(8,8,10,.78)',
          backdropFilter:'blur(8px)',
          border:'1px solid var(--line-2)',
          borderRadius:10, textAlign:'center',
        }}>
          <div style={{font:'500 18px/1.35 var(--sans)', color:'var(--ink)'}}>
            Le sommet européen s'est ouvert ce matin à Strasbourg.
          </div>
          <div style={{font:'400 13px/1.4 var(--sans)', color:'var(--ink-3)', marginTop:2}}>
            The European summit opened this morning in Strasbourg.
          </div>
        </div>
      </div>
      <div style={{
        padding:'12px 16px', borderRadius:10, border:'1px solid var(--line)',
        background:'rgba(255,255,255,.025)', display:'flex', alignItems:'center', gap:12,
      }}>
        <Icon name="yt" size={18} style={{color:'var(--ink-3)'}} />
        <div style={{minWidth:0, flex:1}}>
          <div style={{font:'500 10px/1 var(--mono)', color:'var(--ink-4)', letterSpacing:'.08em', marginBottom:4}}>SOURCE URL</div>
          <div style={{font:'500 12px/1.2 var(--mono)', color:'var(--ink-2)',
            overflow:'hidden', textOverflow:'ellipsis', whiteSpace:'nowrap',
          }}>https://www.youtube.com/watch?v=•••••&feature=live</div>
        </div>
        <Btn size="sm" kind="default">Caption source</Btn>
      </div>
    </div>
  );
}

function CaptureSetup(){
  return (
    <div style={{flex:1, padding:18}}>
      <div style={{font:'500 10px/1 var(--mono)', color:'var(--ink-4)', letterSpacing:'.08em', marginBottom:14}}>
        SOURCES
      </div>
      <CaptureCard icon="cam" title="Screen / window" body="Pick any window or full screen. Audio from system mix." active />
      <CaptureCard icon="mic" title="Microphone" body="Default input · Macbook Pro Mic" />
      <CaptureCard icon="tv"  title="HDMI capture" body="Elgato HD60 X · not detected" disabled />
      <div style={{height:14}} />
      <div style={{font:'500 10px/1 var(--mono)', color:'var(--ink-4)', letterSpacing:'.08em', marginBottom:8}}>
        OPTIONS
      </div>
      <Row label="Source language" value={<Pill>fr-FR · auto-detect</Pill>} />
      <div style={{height:6}} />
      <Row label="Target gloss"    value={<Pill>en-US</Pill>} />
      <div style={{height:6}} />
      <Row label="Audio loopback"  value={<Pill icon="check">Enabled</Pill>} />
    </div>
  );
}

function CaptureCard({ icon, title, body, active, disabled }){
  return (
    <div style={{
      padding:'12px 14px', marginBottom:8,
      border:`1px solid ${active ? 'color-mix(in oklch, var(--accent) 32%, transparent)' : 'var(--line)'}`,
      background: active ? 'color-mix(in oklch, var(--accent) 8%, transparent)' : 'rgba(255,255,255,.025)',
      borderRadius:8, opacity: disabled ? .5 : 1,
      display:'flex', alignItems:'flex-start', gap:12, cursor: disabled ? 'not-allowed' : 'pointer',
    }}>
      <div style={{
        width:32, height:32, borderRadius:7, flexShrink:0,
        background:'rgba(255,255,255,.04)', border:'1px solid var(--line)',
        display:'flex',alignItems:'center',justifyContent:'center',
        color: active ? 'var(--accent)' : 'var(--ink-3)',
      }}><Icon name={icon} size={15} /></div>
      <div style={{minWidth:0, flex:1}}>
        <div style={{font:'600 13px/1.2 var(--sans)', color:'var(--ink)'}}>{title}</div>
        <div style={{font:'400 11.5px/1.4 var(--sans)', color:'var(--ink-3)', marginTop:3}}>{body}</div>
      </div>
      {active && <Icon name="check" size={14} style={{color:'var(--accent)'}} />}
    </div>
  );
}

function CapturePreview({ confidenceThreshold }){
  return (
    <div style={{flex:1, padding:18, display:'flex', flexDirection:'column'}}>
      <div style={{
        flex:1, borderRadius:10, border:'1px dashed var(--line-2)',
        background:'rgba(255,255,255,.015)',
        display:'flex',alignItems:'center',justifyContent:'center',
        flexDirection:'column', gap:14,
      }}>
        <div style={{width:48, height:48, borderRadius:12, border:'1px solid var(--line-2)', display:'flex',alignItems:'center',justifyContent:'center',color:'var(--ink-3)'}}>
          <Icon name="cam" size={22} stroke={1.4} />
        </div>
        <div style={{textAlign:'center'}}>
          <div style={{font:'600 14px/1.2 var(--sans)', color:'var(--ink)', marginBottom:4}}>Pick a window to capture</div>
          <div style={{font:'400 12.5px/1.5 var(--sans)', color:'var(--ink-3)', maxWidth:320}}>
            Polyglot will capture system audio and run Parakeet on the live stream. Use this for video calls, Twitch, anything not in your library.
          </div>
        </div>
        <Btn size="md" kind="primary" icon="cam">Start screen capture</Btn>
      </div>
    </div>
  );
}

Object.assign(window, { LiveScreen });
