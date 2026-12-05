
/* Small animation kit on top of GSAP. Everything is placed on one paused timeline at absolute seconds,
   so every frame is a function of time alone (HyperFrames seeks frame by frame). */
(function () {
  const tl = gsap.timeline({ paused: true });
  const K = { tl: tl, counters: [] };
  const D = (o, k, v) => (o && o[k] !== undefined ? o[k] : v);
  K.fin = (s, t, o) => tl.fromTo(s, { opacity: 0, x: D(o, "x", 0), y: D(o, "y", 26) },
    { opacity: D(o, "to", 1), x: 0, y: 0, duration: D(o, "d", 0.6), ease: D(o, "e", "expo.out"), stagger: D(o, "st", 0) }, t);
  K.blur = (s, t, o) => tl.fromTo(s, { opacity: 0, filter: "blur(14px)" },
    { opacity: D(o, "to", 1), filter: "blur(0px)", duration: D(o, "d", 0.5), ease: "power3.out", stagger: D(o, "st", 0) }, t);
  K.pop = (s, t, o) => {
    const from = { opacity: 0, scale: D(o, "s", 0.6) }, to = { opacity: 1, scale: 1, duration: D(o, "d", 0.55),
      ease: D(o, "e", "back.out(1.7)"), stagger: D(o, "st", 0) };
    if (o && o.so) from.svgOrigin = o.so; else from.transformOrigin = "50% 50%";
    return tl.fromTo(s, from, to, t);
  };
  K.to = (s, t, v, d, e) => tl.to(s, Object.assign({ duration: d, ease: e || "power2.inOut" }, v), t);
  K.draw = (s, t, d, o) => {
    tl.fromTo(s, { strokeDashoffset: 1 }, { strokeDashoffset: 0, duration: d, ease: D(o, "e", "power2.inOut"), stagger: D(o, "st", 0) }, t);
    tl.fromTo(s, { opacity: 0 }, { opacity: D(o, "to", 1), duration: 0.02, stagger: D(o, "st", 0) }, t);
  };
  K.flow = (s, t0, t1, speed, to) => {
    tl.fromTo(s, { strokeDashoffset: 0 }, { strokeDashoffset: -speed * (t1 - t0), duration: t1 - t0, ease: "none" }, t0);
    tl.fromTo(s, { opacity: 0 }, { opacity: to, duration: 0.5, ease: "power2.out" }, t0);
  };
  K.wipe = (s, t, d, e) => tl.fromTo(s, { clipPath: "inset(0% 100% 0% 0%)" }, { clipPath: "inset(0% 0% 0% 0%)", duration: d, ease: e || "none" }, t);
  K.words = (s, t, o) => {
    const el = document.querySelector(s);
    const parts = el.textContent.split(" ");
    el.textContent = "";
    const spans = parts.map((w, i) => {
      const sp = document.createElement("span");
      sp.textContent = w;
      sp.style.display = "inline-block";
      sp.style.whiteSpace = "pre";
      el.appendChild(sp);
      if (i < parts.length - 1) el.appendChild(document.createTextNode(" "));
      return sp;
    });
    tl.fromTo(spans, { opacity: 0, filter: "blur(10px)", y: D(o, "y", 14) },
      { opacity: 1, filter: "blur(0px)", y: 0, duration: D(o, "d", 0.42), ease: "power3.out", stagger: D(o, "st", 0.07) }, t);
  };
  const EASE = { out: (p) => 1 - Math.pow(1 - p, 3), lin: (p) => p, inout: (p) => (p < 0.5 ? 4 * p * p * p : 1 - Math.pow(-2 * p + 2, 3) / 2) };
  K.fmt = (v, o) => {
    let s = v.toFixed(o.dec || 0);
    if (o.sep !== false) { const q = s.split("."); q[0] = q[0].replace(/\B(?=(\d{3})+(?!\d))/g, ","); s = q.join("."); }
    return (o.pre || "") + s + (o.suf || "");
  };
  K.count = (s, a, b, t, d, o) => {
    const el = document.querySelector(s);
    el.textContent = K.fmt(a, o);
    K.counters.push({ el: el, a: a, b: b, t: t, d: d, o: o, last: null });
  };
  K.cseq = (s, st, o) => {
    const el = document.querySelector(s);
    el.textContent = K.fmt(st[0][2], o);
    K.counters.push({ el: el, seq: st, o: o, last: null });
  };
  K.sync = (time) => {
    for (const c of K.counters) {
      let v;
      if (c.seq) {
        v = c.seq[0][2];
        for (const q of c.seq) if (time >= q[0]) v = q[2] + (q[3] - q[2]) * EASE.out(Math.min(1, (time - q[0]) / q[1]));
      } else {
        const p = Math.min(1, Math.max(0, (time - c.t) / c.d));
        v = c.a + (c.b - c.a) * EASE[c.o.e || "out"](p);
      }
      const txt = K.fmt(v, c.o);
      if (txt !== c.last) { c.el.textContent = txt; c.last = txt; }
    }
    for (const h of (K.hooks || [])) h(time);
  };
  K.scene = (s, t0, t1, kind) => {
    const from = { opacity: 0 }, to = { opacity: 1, duration: 0.6, ease: "expo.out" };
    if (kind === "rise") { from.y = 44; to.y = 0; }
    else if (kind === "left") { from.x = 110; to.x = 0; }
    else if (kind === "right") { from.x = -110; to.x = 0; }
    else if (kind === "zoom") { from.scale = 1.07; to.scale = 1; from.transformOrigin = "50% 50%"; }
    else if (kind === "in") { from.scale = 0.93; to.scale = 1; from.transformOrigin = "50% 50%"; }
    from.filter = "blur(12px)"; to.filter = "blur(0px)";
    if (kind !== "none") tl.fromTo(s, from, to, t0 + 0.02);      // "none": complete on the very first frame (the cover)
    tl.to(s, { opacity: 0, filter: "blur(10px)", duration: 0.3, ease: "power2.in" }, t1 - 0.32);
  };
  K.hooks = [];
  /* a number that follows a series sampled evenly between t0 and t1 */
  K.series = (sel, t0, t1, vals, o) => {
    const el = document.querySelector(sel);
    let last = null;
    K.hooks.push((time) => {
      const p = Math.min(1, Math.max(0, (time - t0) / Math.max(1e-6, t1 - t0)));
      const f = p * (vals.length - 1), k = Math.min(vals.length - 2, Math.floor(f)), w = f - k;
      const v = vals.length > 1 ? vals[k] + (vals[k + 1] - vals[k]) * w : vals[0];
      const txt = K.fmt(v, o || {});
      if (txt !== last) { el.textContent = txt; last = txt; }
    });
  };
  K.done = (id) => {
    tl.eventCallback("onUpdate", () => K.sync(tl.time()));
    window.addEventListener("hf-seek", (e) => K.sync(e.detail.time));
    window.__timelines = window.__timelines || {};
    window.__timelines[id] = tl;
    K.sync(0);
  };
  window.K = K;
})();
