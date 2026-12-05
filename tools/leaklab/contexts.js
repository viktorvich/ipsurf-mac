// Serve both files from one HTTPS test origin. UDP listeners are optional:
// a capture on the observer can establish that a packet arrived before a handshake.
(async function measure() {
  const worker = typeof document === 'undefined';
  const query = new URLSearchParams(location.search);
  const context = worker ? 'worker' : window.parent === window ? 'page' : 'frame';
  const nonce = query.get('run') || crypto.randomUUID().slice(0,8);
  const report = {context, zone:Intl.DateTimeFormat().resolvedOptions().timeZone,
    timezoneOffset:new Date().getTimezoneOffset(), rtcAPI:typeof RTCPeerConnection,
    transportAPI:typeof WebTransport, passkeyAPI:typeof PublicKeyCredential};
  const delay = ms => new Promise(resolve => setTimeout(resolve, ms));
  const port = {page:34484,frame:34485,worker:34486}[context];
  async function transport() {
    if (typeof WebTransport === 'undefined') return;
    let connection;
    try {
      connection = new WebTransport('https://' + location.hostname + ':' + port + '/');
      connection.closed.catch(() => {});
      report.transport = await Promise.race([connection.ready.then(()=>'connected',()=>'rejected'), delay(5000).then(()=>'timeout')]);
    } catch { report.transport = 'rejected'; }
    finally { if (connection) { try { connection.close(); } catch {} } }
  }
  async function rtc() {
    if (typeof RTCPeerConnection === 'undefined') return;
    let pc;
    report.ice = [];
    try {
      pc = new RTCPeerConnection({iceServers:[{urls:'stun:' + location.hostname + ':' + (port+3)}]});
      pc.onicecandidate = event => {
        if (event.candidate) report.ice.push({type:event.candidate.type, protocol:event.candidate.protocol,
          // A raw candidate can contain personal addresses; store only the address family.
          addressType:event.candidate.address?.includes(':')?'IPv6':
                      /^\d+\.\d+\.\d+\.\d+$/.test(event.candidate.address || '')?'IPv4':'obscured'});
      };
      pc.createDataChannel('probe');
      await pc.setLocalDescription(await pc.createOffer());
      await delay(5000);
    } catch { report.rtc = 'rejected'; }
    finally { if (pc) pc.close(); }
  }
  if (context !== 'page') {
    await Promise.all([rtc(),transport()]);
    if (worker) self.postMessage(report);
    else parent.postMessage(report, location.origin);
    return;
  }
  const output = document.getElementById('result');
  const results = {run:nonce, contexts:[], done:false};
  const show = () => {output.textContent = JSON.stringify(results,null,2);};
  const frame = document.createElement('iframe');
  frame.src = 'contexts.html?' + new URLSearchParams({run:nonce});
  const peers = new Map();
  function receive(name, data) {
    if (data?.context !== name || peers.has(name)) return;
    peers.set(name,data);
  }
  window.addEventListener('message', e => {
    if (e.origin === location.origin && e.source === frame.contentWindow) receive('frame',e.data);
  });
  document.body.append(frame);
  const child = new Worker('contexts.js?' + new URLSearchParams({run:nonce}));
  child.onmessage = e => receive('worker', e.data);
  for (const [prefix,rel] of [['p','dns-prefetch'],['c','preconnect']]) {
    const link=document.createElement('link');
    link.rel=rel; link.href='https://iq' + prefix + nonce + '.' + location.hostname;
    results[rel]=new URL(link.href).hostname;
    document.head.append(link);
  }
  async function exitIP() {
    try {
      const r=await fetch('echo?ipsurf=' + encodeURIComponent(nonce),{cache:'no-store',signal:AbortSignal.timeout(6000)});
      if (!r.ok) throw Error();
      const ip=(await r.json()).observed_ip;
      results.exit=typeof ip === 'string' ? ip : 'unavailable';
    } catch {results.exit='unavailable';}
  }
  // An operator supplies the marker only on the first visit to profile A.
  // B and the return to A only read what was already there.
  function socketPeer() {
    return new Promise(resolve => {
      const url = new URL('socket',location.href);
      url.protocol = 'wss:';
      const ws = new WebSocket(url);
      const timer = setTimeout(()=>{results.websocket='timeout'; ws.close(); resolve();},6000);
      ws.onmessage=e=>{results.websocket=e.data;};
      ws.onerror=()=>{results.websocket='error';};
      ws.onclose=()=>{clearTimeout(timer); resolve();};
    });
  }
  const key='ipsurf-qa-' + (query.get('case') || nonce);
  const prior=document.cookie.split('; ').find(v=>v.startsWith(key+'='));
  results.priorCookie=prior ? prior.split('=')[1] : null;
  results.priorLocalStorage=localStorage.getItem(key);
  if (query.get('write')==='1') {
    document.cookie=key+'=A; Max-Age=3600; Secure; SameSite=Strict; Path='+location.pathname;
    localStorage.setItem(key,'A');
    results.cookieWritten=document.cookie.split('; ').includes(key+'=A');
  }
  try {results.geoPermission=(await navigator.permissions.query({name:'geolocation'})).state;}
  catch {results.geoPermission='unavailable';}
  await Promise.all([rtc(),transport(),exitIP(),socketPeer(),delay(8500)]);
  results.contexts=[report,...peers.values()];
  results.missing=['frame','worker'].filter(k=>!peers.has(k)); results.done=true;
  child.terminate(); frame.remove(); show();
  if (query.get('report')==='1') {
    try {
      await fetch('report',{method:'POST',headers:{'Content-Type':'application/json'},
        body:JSON.stringify(results),credentials:'omit'});
    } catch { /* The local result remains readable after an interrupted tunnel. */ }
  }
  if (query.get('watch')==='1') {
    for(let i=0;i<60;i++) {
      try { await fetch('tick?run='+encodeURIComponent(nonce),{cache:'no-store',signal:AbortSignal.timeout(1000)}); }
      catch { /* Independent packet capture measures the outage. */ }
      await delay(500);
    }
  }
})();
