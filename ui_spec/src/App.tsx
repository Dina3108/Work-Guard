import { useState, type ReactNode } from 'react'

type Screen = 'Dashboard' | 'Workers' | 'Live Tracking' | 'Zones' | 'Machines' | 'Alerts'
type IconName = 'grid' | 'users' | 'pin' | 'zones' | 'machine' | 'bell' | 'search' | 'plus' | 'filter' | 'more' | 'arrow' | 'check' | 'warning' | 'clock' | 'chevron' | 'menu' | 'x' | 'radio' | 'battery'

const navItems: { label: Screen; icon: IconName }[] = [
  { label: 'Dashboard', icon: 'grid' },
  { label: 'Workers', icon: 'users' },
  { label: 'Live Tracking', icon: 'pin' },
  { label: 'Zones', icon: 'zones' },
  { label: 'Machines', icon: 'machine' },
  { label: 'Alerts', icon: 'bell' },
]

function Icon({ name, size = 18 }: { name: IconName; size?: number }) {
  const common = { width: size, height: size, viewBox: '0 0 24 24', fill: 'none', stroke: 'currentColor', strokeWidth: 1.8, strokeLinecap: 'round' as const, strokeLinejoin: 'round' as const }
  const paths: Record<IconName, ReactNode> = {
    grid: <><rect x="3" y="3" width="7" height="7" rx="1"/><rect x="14" y="3" width="7" height="7" rx="1"/><rect x="3" y="14" width="7" height="7" rx="1"/><rect x="14" y="14" width="7" height="7" rx="1"/></>,
    users: <><path d="M16 21v-2a4 4 0 0 0-4-4H6a4 4 0 0 0-4 4v2"/><circle cx="9" cy="7" r="4"/><path d="M22 21v-2a4 4 0 0 0-3-3.87M16 3.13a4 4 0 0 1 0 7.75"/></>,
    pin: <><path d="M20 10c0 5-8 11-8 11S4 15 4 10a8 8 0 1 1 16 0Z"/><circle cx="12" cy="10" r="2.5"/></>,
    zones: <><path d="m12 3 8.5 4.5L12 12 3.5 7.5 12 3Z"/><path d="m3.5 12 8.5 4.5 8.5-4.5M3.5 16.5 12 21l8.5-4.5"/></>,
    machine: <><path d="M4 15h14l3 3v2H3v-3l1-2Z"/><path d="M7 15V8h6l3 7M9 8V4h4l2 4"/><circle cx="7" cy="20" r="1.5"/><circle cx="17" cy="20" r="1.5"/></>,
    bell: <><path d="M18 8a6 6 0 0 0-12 0c0 7-3 7-3 9h18c0-2-3-2-3-9"/><path d="M10 21h4"/></>,
    search: <><circle cx="11" cy="11" r="7"/><path d="m20 20-4-4"/></>,
    plus: <><path d="M12 5v14M5 12h14"/></>,
    filter: <><path d="M4 6h16M7 12h10M10 18h4"/></>,
    more: <><circle cx="5" cy="12" r="1" fill="currentColor"/><circle cx="12" cy="12" r="1" fill="currentColor"/><circle cx="19" cy="12" r="1" fill="currentColor"/></>,
    arrow: <><path d="M5 12h14M14 7l5 5-5 5"/></>,
    check: <path d="m5 12 4 4L19 6"/>,
    warning: <><path d="M10.3 3.7 2.4 18a2 2 0 0 0 1.8 3h15.6a2 2 0 0 0 1.8-3L13.7 3.7a2 2 0 0 0-3.4 0Z"/><path d="M12 9v4M12 17h.01"/></>,
    clock: <><circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/></>,
    chevron: <path d="m9 18 6-6-6-6"/>,
    menu: <path d="M4 7h16M4 12h16M4 17h16"/>,
    x: <path d="m6 6 12 12M18 6 6 18"/>,
    radio: <><circle cx="12" cy="12" r="8"/><circle cx="12" cy="12" r="3" fill="currentColor"/></>,
    battery: <><rect x="3" y="7" width="17" height="10" rx="2"/><path d="M22 10v4"/><path d="M7 10v4M10 10v4M13 10v4"/></>,
  }
  return <svg {...common}>{paths[name]}</svg>
}

function Status({ tone, children }: { tone: 'green' | 'amber' | 'red' | 'gray' | 'blue'; children: ReactNode }) {
  return <span className={`status status-${tone}`}><i />{children}</span>
}

function Avatar({ name, color = 'navy' }: { name: string; color?: string }) {
  return <span className="avatar" style={{ background: color }}>{name.split(' ').map(x => x[0]).join('').slice(0, 2)}</span>
}

function PageHeader({ title, subtitle, action, onAction }: { title: string; subtitle: string; action?: string; onAction?: () => void }) {
  return <div className="page-header">
    <div><h1>{title}</h1><p>{subtitle}</p></div>
    {action && <button className="primary" onClick={onAction}><Icon name="plus" size={16}/>{action}</button>}
  </div>
}

function Toolbar({ placeholder = 'Search', children }: { placeholder?: string; children?: ReactNode }) {
  return <div className="toolbar">
    <label className="search"><Icon name="search" size={17}/><input aria-label={placeholder} placeholder={placeholder}/></label>
    <div className="toolbar-actions">{children}<button className="secondary"><Icon name="filter" size={16}/>Filters</button></div>
  </div>
}

const workers = [
  ['Marcus Chen', 'MC', 'Site supervisor', 'Zone A · Foundation', 'On site', 'green', 92],
  ['Sarah Mitchell', 'SM', 'Safety officer', 'Zone C · Loading bay', 'On site', 'green', 76],
  ['Diego Ramirez', 'DR', 'Electrician', 'Zone B · Level 2', 'Break', 'amber', 38],
  ['Aisha Okafor', 'AO', 'Machine operator', 'North yard', 'On site', 'green', 64],
  ['Liam Wilson', 'LW', 'Contractor', '—', 'Off site', 'gray', 18],
] as const

const alerts = [
  { level: 'Critical', title: 'Worker entered restricted zone', place: 'Zone D · Crane radius', person: 'Noah Williams', time: '2 min ago', tone: 'red' as const },
  { level: 'Warning', title: 'High noise exposure detected', place: 'Zone B · Level 2', person: 'Diego Ramirez', time: '12 min ago', tone: 'amber' as const },
  { level: 'Warning', title: 'Machine inspection overdue', place: 'North yard', person: 'Excavator EX-204', time: '38 min ago', tone: 'amber' as const },
]

function Dashboard({ go }: { go: (s: Screen) => void }) {
  return <>
    <section className="mobile-hero">
      <div className="hero-copy"><span className="eyebrow">MONDAY, 24 JUNE</span><h1>Good morning,<br/>Alex</h1><p>Riverside Construction is operating safely.</p></div>
      <div className="safety-score"><span><b>94</b><small>/100</small></span><p>Safety score</p><i><Icon name="arrow" size={13}/>&nbsp; 4%</i></div>
      <span className="hero-orb orb-one"/><span className="hero-orb orb-two"/>
    </section>
    <div className="section-heading"><div><h2>Site overview</h2><p>Live data · updated now</p></div><button onClick={() => go('Live Tracking')}>View map <Icon name="chevron" size={13}/></button></div>
    <div className="kpi-grid">
      <Kpi icon="users" label="On site" value="124" meta="+8 this morning" tone="blue"/>
      <Kpi icon="machine" label="Machines" value="18" meta="3 currently idle" tone="green"/>
      <Kpi icon="zones" label="Active zones" value="8" meta="2 restricted" tone="violet"/>
      <Kpi icon="warning" label="Open alerts" value="6" meta="1 needs action" tone="red"/>
    </div>
    <div className="section-heading"><div><h2>Critical attention</h2><p>Requires immediate action</p></div><button onClick={() => go('Alerts')}>View all <Icon name="chevron" size={13}/></button></div>
    <button className="critical-card" onClick={() => go('Alerts')}>
      <span className="critical-card-icon"><Icon name="warning" size={22}/></span>
      <span><b>Restricted zone breach</b><small>Noah Williams · Crane radius</small><em><i/> Detected 2 min ago</em></span>
      <span className="critical-arrow"><Icon name="chevron" size={17}/></span>
    </button>
    <div className="dashboard-grid">
      <section className="card activity-card">
        <div className="card-title"><div><h2>Live site map</h2><p>Worker distribution</p></div><button className="text-button" onClick={() => go('Live Tracking')}>Expand <Icon name="arrow" size={15}/></button></div>
        <SiteMap compact />
      </section>
      <section className="card">
        <div className="card-title"><div><h2>Active alerts</h2><p>Prioritized by severity</p></div><button className="icon-button"><Icon name="more"/></button></div>
        <div className="alert-list">
          {alerts.map((a, i) => <div className="alert-row" key={a.title}>
            <span className={`alert-icon ${a.tone}`}><Icon name="warning" size={18}/></span>
            <div><strong>{a.title}</strong><p>{a.place}</p><small>{a.time}</small></div>
            {i === 0 && <span className="critical-pulse">Action</span>}
          </div>)}
        </div>
        <button className="full-button" onClick={() => go('Alerts')}>View all alerts <Icon name="arrow" size={15}/></button>
      </section>
      <section className="card wide">
        <div className="card-title"><div><h2>Today’s site activity</h2><p>Worker presence over the last 8 hours</p></div><select><option>Today</option><option>This week</option></select></div>
        <div className="chart">
          <div className="y-labels"><span>150</span><span>100</span><span>50</span><span>0</span></div>
          <svg viewBox="0 0 800 180" preserveAspectRatio="none" aria-label="Worker activity chart">
            <defs><linearGradient id="area" x1="0" y1="0" x2="0" y2="1"><stop offset="0%" stopColor="#315fe9" stopOpacity=".2"/><stop offset="100%" stopColor="#315fe9" stopOpacity="0"/></linearGradient></defs>
            <path className="chart-grid" d="M0 20H800M0 70H800M0 120H800M0 170H800"/>
            <path fill="url(#area)" d="M0 150 C80 146 95 105 160 112 S255 76 320 82 S415 49 480 58 S575 29 640 40 S730 22 800 28 V180H0Z"/>
            <path className="chart-line" d="M0 150 C80 146 95 105 160 112 S255 76 320 82 S415 49 480 58 S575 29 640 40 S730 22 800 28"/>
          </svg>
          <div className="x-labels"><span>6 AM</span><span>8 AM</span><span>10 AM</span><span>12 PM</span><span>2 PM</span></div>
        </div>
      </section>
    </div>
  </>
}

function Kpi({ icon, label, value, meta, tone }: { icon: IconName; label: string; value: string; meta: string; tone: string }) {
  return <div className="card kpi"><span className={`kpi-icon ${tone}`}><Icon name={icon}/></span><div><p>{label}</p><strong>{value}</strong><small>{meta}</small></div></div>
}

function DeviceHealth({ value, compact = false }: { value: number; compact?: boolean }) {
  const level = value <= 20 ? 'low' : value <= 40 ? 'medium' : 'good'
  return <span className={`device-health ${level} ${compact ? 'compact' : ''}`} title={`Wearable battery ${value}%`}>
    <Icon name="battery" size={compact ? 14 : 16}/>
    <span><b>{value}%</b>{!compact && <small>Battery</small>}</span>
  </span>
}

function Workers() {
  return <>
    <PageHeader title="Workers" subtitle="Manage your workforce, credentials, and site presence." action="Add worker"/>
    <section className="card table-card">
      <Toolbar placeholder="Search workers..."><select><option>All roles</option><option>Supervisor</option><option>Contractor</option></select><select><option>All statuses</option><option>On site</option><option>Off site</option></select></Toolbar>
      <div className="table-wrap"><table><thead><tr><th>Worker</th><th>Role</th><th>Current location</th><th>Status</th><th>Device health</th><th>Last update</th><th></th></tr></thead>
      <tbody>{workers.map((w, i) => <tr key={w[0]}><td><div className="person"><Avatar name={w[0]} color={['#203756','#8b5e4f','#2f6573','#66527d','#586476'][i]}/><div><strong>{w[0]}</strong><small>ID · WG-{1048 + i}</small></div></div></td><td>{w[2]}</td><td>{w[3]}</td><td><Status tone={w[5]}>{w[4]}</Status></td><td className="device-cell"><DeviceHealth value={w[6]}/></td><td>{i < 3 ? `${i + 1} min ago` : i === 3 ? '8 min ago' : 'Yesterday'}</td><td><button className="icon-button"><Icon name="more"/></button></td></tr>)}</tbody></table></div>
      <div className="table-footer"><span>Showing 1–5 of 124 workers</span><div><button disabled>Previous</button><button>Next</button></div></div>
    </section>
  </>
}

function SiteMap({ compact = false }: { compact?: boolean }) {
  return <div className={`site-map ${compact ? 'compact' : ''}`}>
    <div className="road road-a"/><div className="road road-b"/>
    <div className="building b1">FOUNDATION<br/><small>ZONE A</small></div>
    <div className="building b2">LEVEL 2<br/><small>ZONE B</small></div>
    <div className="building b3">LOADING BAY<br/><small>ZONE C</small></div>
    <div className="restricted">RESTRICTED</div>
    {[[22,25,'green','12'],[37,58,'green','8'],[57,30,'amber','4'],[75,68,'green','15'],[83,25,'red','1']].map(([x,y,t,n], i) => <span key={i} className={`map-marker ${t}`} style={{left:`${x}%`,top:`${y}%`}}>{n}</span>)}
    <div className="map-key"><span><i className="green"/>Active</span><span><i className="amber"/>Attention</span><span><i className="red"/>Alert</span></div>
  </div>
}

function LiveTracking() {
  const [selected, setSelected] = useState('Marcus Chen')
  return <>
    <PageHeader title="Live tracking" subtitle="Real-time locations of workers and connected equipment." />
    <div className="tracking-layout">
      <section className="card tracking-panel">
        <Toolbar placeholder="Search people or assets..."/>
        <div className="tracking-tabs"><button className="active">Workers <b>124</b></button><button>Machines <b>22</b></button></div>
        <div className="tracking-list">{workers.slice(0,4).map((w,i) => <button key={w[0]} onClick={()=>setSelected(w[0])} className={selected===w[0]?'selected':''}><Avatar name={w[0]} color={['#203756','#8b5e4f','#2f6573','#66527d'][i]}/><span><strong>{w[0]}</strong><small>{w[3]}</small></span><DeviceHealth value={w[6]} compact/><i className="online"/></button>)}</div>
      </section>
      <section className="card map-large"><SiteMap/><div className="map-tools"><button>+</button><button>−</button></div><div className="map-detail"><Avatar name={selected}/><div><strong>{selected}</strong><small>Location updated just now</small></div><button className="secondary">View profile</button></div></section>
    </div>
  </>
}

const zones = [
  ['Zone A — Foundation', 'Standard', '32 workers', 'Active', 'green'],
  ['Zone B — Level 2', 'PPE required', '27 workers', 'Active', 'green'],
  ['Zone C — Loading Bay', 'Vehicle traffic', '18 workers', 'Active', 'green'],
  ['Zone D — Crane Radius', 'Restricted', '0 workers', 'Alert', 'red'],
  ['North Yard', 'Standard', '16 workers', 'Active', 'green'],
  ['South Perimeter', 'Restricted', '0 workers', 'Inactive', 'gray'],
] as const

function Zones() {
  return <>
    <PageHeader title="Zones" subtitle="Define site boundaries, access rules, and safety requirements." action="Create zone"/>
    <Toolbar placeholder="Search zones..."><select><option>All zone types</option><option>Restricted</option><option>Standard</option></select></Toolbar>
    <div className="zone-grid">{zones.map((z,i)=><article className="card zone-card" key={z[0]}>
      <div className={`zone-visual z${i+1}`}><Icon name="zones" size={28}/><span>{z[2].split(' ')[0]}</span></div>
      <div className="zone-body"><div className="card-title"><div><h2>{z[0]}</h2><p>{z[1]}</p></div><button className="icon-button"><Icon name="more"/></button></div>
      <div className="zone-meta"><span><Icon name="users" size={16}/>{z[2]}</span><Status tone={z[4]}>{z[3]}</Status></div></div>
    </article>)}</div>
  </>
}

const machines = [
  ['Excavator EX-204', 'Caterpillar 320', 'North yard', 'Running', 'green', '2,480 h'],
  ['Tower Crane TC-02', 'Liebherr 125 EC-B', 'Zone D', 'Running', 'green', '5,102 h'],
  ['Forklift FL-118', 'Toyota 8FGCU25', 'Loading bay', 'Idle', 'amber', '1,226 h'],
  ['Generator GN-09', 'Atlas Copco QAS', 'Zone B', 'Service due', 'red', '3,840 h'],
  ['Excavator EX-199', 'Komatsu PC210', 'South yard', 'Offline', 'gray', '4,013 h'],
] as const

function Machines() {
  return <>
    <PageHeader title="Machines" subtitle="Monitor fleet status, utilization, and maintenance." action="Add machine"/>
    <div className="mini-stats"><div><Status tone="green">Running</Status><b>18</b></div><div><Status tone="amber">Idle</Status><b>3</b></div><div><Status tone="red">Service due</Status><b>1</b></div><div><Status tone="gray">Offline</Status><b>2</b></div></div>
    <section className="card table-card">
      <Toolbar placeholder="Search machines..."><select><option>All equipment</option><option>Heavy equipment</option></select></Toolbar>
      <div className="table-wrap"><table><thead><tr><th>Machine</th><th>Location</th><th>Status</th><th>Runtime</th><th>Last signal</th><th></th></tr></thead>
      <tbody>{machines.map((m,i)=><tr key={m[0]}><td><div className="person"><span className="machine-thumb"><Icon name="machine"/></span><div><strong>{m[0]}</strong><small>{m[1]}</small></div></div></td><td>{m[2]}</td><td><Status tone={m[4]}>{m[3]}</Status></td><td>{m[5]}</td><td>{i<3?'Just now':i===3?'14 min ago':'2 days ago'}</td><td><button className="icon-button"><Icon name="more"/></button></td></tr>)}</tbody></table></div>
    </section>
  </>
}

function Alerts() {
  const [active, setActive] = useState(0)
  const all = [...alerts,
    { level:'Info',title:'Worker checked in after scheduled start',place:'Main gate',person:'Liam Wilson',time:'1 hr ago',tone:'blue' as const },
    { level:'Resolved',title:'PPE compliance restored',place:'Zone A · Foundation',person:'Marcus Chen',time:'2 hrs ago',tone:'green' as const },
  ]
  return <>
    <PageHeader title="Alerts" subtitle="Review, acknowledge, and resolve safety events." />
    <div className="alert-summary"><button className="active"><b>6</b><span>Open alerts</span></button><button><b className="red-text">1</b><span>Critical</span></button><button><b>14</b><span>Resolved today</span></button></div>
    <div className="alerts-layout">
      <section className="card alert-inbox">
        <Toolbar placeholder="Search alerts..."/>
        <div className="inbox-tabs"><button className="active">Open <b>6</b></button><button>Resolved</button><button>All activity</button></div>
        {all.map((a,i)=><button className={`inbox-item ${active===i?'selected':''}`} onClick={()=>setActive(i)} key={a.title}>
          <span className={`alert-icon ${a.tone}`}><Icon name={a.tone==='green'?'check':'warning'} size={18}/></span>
          <span><span className="inbox-top"><Status tone={a.tone}>{a.level}</Status><small>{a.time}</small></span><strong>{a.title}</strong><small>{a.place} · {a.person}</small></span>
          <Icon name="chevron" size={16}/>
        </button>)}
      </section>
      <aside className="card alert-detail">
        <div className="detail-head"><span className="alert-icon red"><Icon name="warning"/></span><div><Status tone="red">Critical</Status><h2>Restricted zone breach</h2></div></div>
        <p className="detail-copy">A worker entered the active crane operating radius without required clearance.</p>
        <dl><div><dt>Worker</dt><dd><Avatar name="Noah Williams"/>Noah Williams</dd></div><div><dt>Location</dt><dd>Zone D · Crane radius</dd></div><div><dt>Detected</dt><dd>Today, 10:42 AM</dd></div><div><dt>Event ID</dt><dd>#ALT-2048</dd></div></dl>
        <div className="protocol"><strong><Icon name="radio" size={16}/>Recommended protocol</strong><p>Contact the worker immediately and pause crane operations until the area is clear.</p></div>
        <div className="detail-actions"><button className="danger-button">Acknowledge alert</button><button className="secondary">Contact worker</button></div>
        <button className="resolve"><Icon name="check" size={16}/>Mark as resolved</button>
      </aside>
    </div>
  </>
}

function App() {
  const [screen, setScreen] = useState<Screen>('Dashboard')
  const [mobileOpen, setMobileOpen] = useState(false)
  const navigate = (s: Screen) => { setScreen(s); setMobileOpen(false) }
  const bottomItems: { label: string; screen?: Screen; icon: IconName }[] = [
    { label: 'Home', screen: 'Dashboard', icon: 'grid' },
    { label: 'Workers', screen: 'Workers', icon: 'users' },
    { label: 'Track', screen: 'Live Tracking', icon: 'pin' },
    { label: 'Alerts', screen: 'Alerts', icon: 'bell' },
    { label: 'More', icon: 'more' },
  ]
  return <div className="android-stage">
    <div className="android-shell">
      <header className="app-bar">
        <button className="app-brand" onClick={() => navigate('Dashboard')}><span><Icon name="check" size={17}/></span><b>WORK<em>GUARD</em></b></button>
        <button className="site-pill"><i/>Riverside Site<Icon name="chevron" size={12}/></button>
        <button className="notification" onClick={() => navigate('Alerts')}><Icon name="bell"/><i/></button>
      </header>
      <main>
        {screen==='Dashboard'&&<Dashboard go={navigate}/>}
        {screen==='Workers'&&<Workers/>}
        {screen==='Live Tracking'&&<LiveTracking/>}
        {screen==='Zones'&&<Zones/>}
        {screen==='Machines'&&<Machines/>}
        {screen==='Alerts'&&<Alerts/>}
      </main>
      <nav className="bottom-nav">
        {bottomItems.map(item => <button key={item.label} className={(item.screen===screen || (item.label==='More'&&(screen==='Zones'||screen==='Machines')))?'active':''} onClick={() => item.screen ? navigate(item.screen) : setMobileOpen(true)}>
          <span><Icon name={item.icon} size={20}/>{item.label==='Alerts'&&<i>6</i>}</span><small>{item.label}</small>
        </button>)}
      </nav>
      {mobileOpen&&<>
        <button className="sheet-scrim" aria-label="Close menu" onClick={()=>setMobileOpen(false)}/>
        <section className="more-sheet">
          <div className="sheet-handle"/><div className="sheet-head"><div><h2>More tools</h2><p>Manage your active worksite</p></div><button onClick={()=>setMobileOpen(false)}><Icon name="x"/></button></div>
          <div className="sheet-grid">
            <button onClick={()=>navigate('Zones')}><span className="sheet-icon violet"><Icon name="zones"/></span><span><b>Safety zones</b><small>8 active areas</small></span><Icon name="chevron" size={15}/></button>
            <button onClick={()=>navigate('Machines')}><span className="sheet-icon orange"><Icon name="machine"/></span><span><b>Machines</b><small>22 connected assets</small></span><Icon name="chevron" size={15}/></button>
          </div>
          <div className="profile-strip"><Avatar name="Alex Morgan" color="#523cc5"/><span><b>Alex Morgan</b><small>Safety manager</small></span><button><Icon name="chevron" size={15}/></button></div>
        </section>
      </>}
    </div>
  </div>
}

export default App
