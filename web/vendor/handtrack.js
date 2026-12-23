// handtrack.js — drop-in, on-device replacement for MediaPipe's HandLandmarker /
// PoseLandmarker. Nothing here talks to Google or the internet: each video frame is
// sent over a localhost WebSocket to the Hand Control menu bar app, which runs
// Apple's Vision framework (VNDetectHumanHandPoseRequest / VNDetectHumanBodyPoseRequest)
// right on the Mac and sends back landmarks in MediaPipe's format:
//   hands: 21 points per hand (0 wrist, 4 thumb tip, 8 index tip, ... 20 pinky tip)
//   poses: 33 points per body (0 nose, 11/12 shoulders, 15/16 wrists, 23/24 hips ...)
// x/y are 0..1 in the raw (un-mirrored) video frame, y down — same as MediaPipe.
const WS_URL = `ws://${location.hostname || '127.0.0.1'}:8745/track`;
const MODE = { hand: 1, pose: 2 };

// ---- One Euro filter: kills jitter when still, almost no lag when moving fast ----
class OneEuro {
  constructor(minCutoff = 1.2, beta = 2.5, dCutoff = 1.0) {
    this.minCutoff = minCutoff; this.beta = beta; this.dCutoff = dCutoff;
    this.x = null; this.dx = 0; this.t = 0;
  }
  static alpha(cutoff, dt) { const r = 2 * Math.PI * cutoff * dt; return r / (r + 1); }
  filter(x, t) {
    if (this.x === null || t <= this.t) { this.x = x; this.t = t; return x; }
    const dt = Math.min(0.2, (t - this.t) / 1000); this.t = t;
    const dx = (x - this.x) / dt;
    this.dx += OneEuro.alpha(this.dCutoff, dt) * (dx - this.dx);
    const cutoff = this.minCutoff + this.beta * Math.abs(this.dx);
    this.x += OneEuro.alpha(cutoff, dt) * (x - this.x);
    return this.x;
  }
}

class Smoother {           // keeps one filter bank per tracked hand/body, matched by anchor point
  constructor(n, anchor) { this.n = n; this.anchor = anchor; this.tracks = []; }
  apply(list, t) {
    const used = new Set(), next = [];
    const out = list.map((lm) => {
      const a = lm[this.anchor];
      let best = null, bestD = 0.25;
      for (const tr of this.tracks) {
        if (used.has(tr)) continue;
        const d = Math.hypot(tr.ax - a.x, tr.ay - a.y);
        if (d < bestD) { best = tr; bestD = d; }
      }
      if (!best) best = { f: Array.from({ length: this.n }, () => [new OneEuro(), new OneEuro()]) };
      used.add(best); next.push(best);
      best.ax = a.x; best.ay = a.y;
      return lm.map((p, i) => ({ ...p, x: best.f[i][0].filter(p.x, t), y: best.f[i][1].filter(p.y, t) }));
    });
    this.tracks = next;
    return out;
  }
}

class Tracker {
  constructor(kind, opts) {
    this.kind = kind;
    this.max = Math.max(1, Math.min(4, opts.numHands || opts.numPoses || (kind === 'hand' ? 1 : 1)));
    this.smooth = opts.smoothing !== false ? new Smoother(kind === 'hand' ? 21 : 33, 0) : null;
    this.canvas = document.createElement('canvas');
    this.ctx = this.canvas.getContext('2d', { willReadFrequently: false });
    this.inFlight = 0; this.nextId = 1;
    this.result = this.empty();
    this.lastResultAt = 0;
    this.closed = false;
  }
  empty() {
    return this.kind === 'hand'
      ? { landmarks: [], worldLandmarks: [], handedness: [], handednesses: [] }
      : { landmarks: [], worldLandmarks: [] };
  }
  connect() {
    return new Promise((resolve, reject) => {
      let ws;
      try { ws = new WebSocket(WS_URL); } catch (e) { reject(e); return; }
      ws.binaryType = 'arraybuffer';
      const timer = setTimeout(() => { ws.close(); reject(new Error(NOT_RUNNING)); }, 3000);
      ws.onopen = () => { clearTimeout(timer); this.ws = ws; this.inFlight = 0; resolve(); };
      ws.onerror = () => { clearTimeout(timer); reject(new Error(NOT_RUNNING)); };
      ws.onmessage = (ev) => this.onMessage(ev.data);
      ws.onclose = () => {
        if (this.ws !== ws) return;
        this.ws = null;
        if (!this.closed) setTimeout(() => this.connect().catch(() => {}), 1000); // auto-reconnect
      };
    });
  }
  onMessage(data) {
    this.inFlight = Math.max(0, this.inFlight - 1);
    let msg; try { msg = JSON.parse(data); } catch { return; }
    if (msg.error) { console.warn('[handtrack]', msg.error); return; }
    const t = performance.now();
    const raw = (msg.items || []).map((it) => it.lm.map(([x, y, c]) =>
      ({ x, y, z: 0, visibility: c, presence: c })));
    const lms = this.smooth ? this.smooth.apply(raw, t) : raw;
    const r = this.empty();
    r.landmarks = lms;
    r.worldLandmarks = lms.map((l) => l.map((p) => ({ x: p.x - 0.5, y: p.y - 0.5, z: 0 })));
    if (this.kind === 'hand') {
      r.handedness = r.handednesses = (msg.items || []).map((it, i) =>
        [{ categoryName: it.side || 'Unknown', displayName: it.side || 'Unknown', score: it.score ?? 1, index: i }]);
    }
    this.result = r;
    this.lastResultAt = t;
  }
  // Same signature as MediaPipe. Returns immediately with the newest result
  // (pipelined: frames are analysed on the Mac while the game keeps drawing).
  detectForVideo(video, ts) {
    if (this.ws && this.ws.readyState === 1 && this.inFlight < 2 && video.videoWidth) this.send(video);
    if (performance.now() - this.lastResultAt > 500) this.result = this.empty(); // stale -> no hands
    return this.result;
  }
  detect(image) { return this.detectForVideo(image, performance.now()); }
  send(video) {
    const vw = video.videoWidth, vh = video.videoHeight;
    const w = Math.min(640, vw), h = Math.round(vh * (w / vw));
    if (this.canvas.width !== w || this.canvas.height !== h) { this.canvas.width = w; this.canvas.height = h; }
    this.ctx.drawImage(video, 0, 0, w, h);
    this.inFlight++;
    const id = this.nextId++ >>> 0;
    this.canvas.toBlob(async (blob) => {
      if (!blob || !this.ws || this.ws.readyState !== 1) { this.inFlight = Math.max(0, this.inFlight - 1); return; }
      const jpg = new Uint8Array(await blob.arrayBuffer());
      const buf = new Uint8Array(6 + jpg.length);
      buf[0] = MODE[this.kind]; buf[1] = this.max;
      new DataView(buf.buffer).setUint32(2, id, true);
      buf.set(jpg, 6);
      this.ws.send(buf);
    }, 'image/jpeg', 0.75);
  }
  setOptions(opts) { if (opts.numHands || opts.numPoses) this.max = opts.numHands || opts.numPoses; }
  close() { this.closed = true; if (this.ws) this.ws.close(); }
}

const NOT_RUNNING = 'Hand Control app is not running. Start it (hand icon in the menu bar, or double-click ' +
  '"Start Hand Control" in Desktop/Codie/hand_control/current), then reload this page.';

async function create(kind, opts = {}) {
  const t = new Tracker(kind, opts);
  await t.connect();
  return t;
}

export const FilesetResolver = { forVisionTasks: async () => ({ onDevice: true }) };
export const HandLandmarker = { createFromOptions: (_v, opts) => create('hand', opts) };
export const PoseLandmarker = { createFromOptions: (_v, opts) => create('pose', opts) };
export { OneEuro };
