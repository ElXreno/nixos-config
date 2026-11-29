"use strict";
(() => {
  const G = (window.MemGfx = window.MemGfx || {});
  const T = G.theme;
  const C = T.c;
  const TAU = 6.283185307179586;
  const HULL_STEPS = 48;
  const create = (canvas) => {
    const ctx = canvas.getContext("2d");
    let nodes = [],
      links = [],
      topics = [],
      tsData = null;
    const setTopics = (ts) => {
      topics = ts;
    };
    const pushTopicState = (d) => {
      tsData = d;
    };
    const setData = (ns, ls) => {
      nodes = ns;
      links = ls;
      ns.forEach((n, i) => {
        n.gi = i;
      });
    };
    const pushState = () => {};
    const pushPos = () => {};
    const setHulls = () => {};
    const traceShape = (x, y, r, shape) => {
      ctx.beginPath();
      if (shape === 1) {
        const d = r * 1.3;
        ctx.moveTo(x, y - d);
        ctx.lineTo(x + d, y);
        ctx.lineTo(x, y + d);
        ctx.lineTo(x - d, y);
        ctx.closePath();
      } else if (shape === 2) {
        const ri = r * 0.74;
        ctx.moveTo(x, y - ri * 2);
        ctx.lineTo(x + ri * 1.732, y + ri);
        ctx.lineTo(x - ri * 1.732, y + ri);
        ctx.closePath();
      } else {
        ctx.arc(x, y, r, 0, TAU);
      }
    };
    const traceHull = (t, k, cx, cy) => {
      const X = t.ax * k + cx,
        Y = t.ay * k + cy;
      ctx.beginPath();
      if (G.terrain && t.hull && t.hull.length === G.terrain.HULL) {
        for (let j = 0; j < HULL_STEPS; j++) {
          const a = -Math.PI + (j / HULL_STEPS) * TAU;
          const r = G.terrain.radiusAt(t, a) * k;
          const px = X + Math.cos(a) * r,
            py = Y + Math.sin(a) * r;
          if (j === 0) ctx.moveTo(px, py);
          else ctx.lineTo(px, py);
        }
        ctx.closePath();
      } else {
        ctx.arc(X, Y, t.R * k, 0, TAU);
      }
    };
    const draw = (v) => {
      const cam = v.cam,
        k = cam.k,
        W = v.W,
        H = v.H;
      const sc = v.W ? canvas.width / v.W : 1;
      ctx.setTransform(sc, 0, 0, sc, 0, 0);
      ctx.fillStyle = C.canvas;
      ctx.fillRect(0, 0, W, H);
      ctx.lineWidth = 1;
      for (let ti = 0; ti < topics.length; ti++) {
        const t = topics[ti];
        if (!(t.R > 0) || !t.members.length) continue;
        const X = t.ax * k + cam.x,
          Y = t.ay * k + cam.y,
          R = t.R * k * 1.6;
        if (X + R < 0 || X - R > W || Y + R < 0 || Y - R > H) continue;
        const dim =
          tsData && ti * 4 + 2 < tsData.length ? tsData[ti * 4 + 2] : 1;
        ctx.globalAlpha = Math.max(0, Math.min(1, dim));
        traceHull(t, k, cam.x, cam.y);
        ctx.fillStyle = C.fill;
        ctx.fill();
        ctx.strokeStyle = C.contour;
        ctx.stroke();
      }
      ctx.globalAlpha = 1;
      const fn = v.focus >= 0 ? nodes[v.focus] : null;
      if (fn) {
        ctx.lineWidth = 1.3;
        for (const l of links) {
          if (l.a !== fn && l.b !== fn) continue;
          const o = l.a === fn ? l.b : l.a;
          if (o.hl < 0.02) continue;
          const ax = l.a.x * k + cam.x,
            ay = l.a.y * k + cam.y,
            bx = l.b.x * k + cam.x,
            by = l.b.y * k + cam.y;
          const mx = (ax + bx) / 2 - (by - ay) * T.curve,
            my = (ay + by) / 2 + (bx - ax) * T.curve;
          ctx.strokeStyle = T.rgba(o.color, 0.65 * fn.hl + 0.1);
          ctx.beginPath();
          ctx.moveTo(ax, ay);
          ctx.quadraticCurveTo(mx, my, bx, by);
          ctx.stroke();
        }
      }
      for (const n of nodes) {
        if (n.hl < 0.01) continue;
        const X = n.x * k + cam.x,
          Y = n.y * k + cam.y;
        if (X < -30 || X > W + 30 || Y < -30 || Y > H + 30) continue;
        const r = Math.max(n.r * 0.78 * (0.35 + 0.65 * n.sc) * k, 1.5);
        const fl = v.now - n.flashAt,
          fa =
            fl >= 0 && fl < 9000
              ? v.reduced
                ? 1
                : Math.pow(1 - fl / 9000, 1.4)
              : 0;
        const sh = n.shape || 0;
        ctx.globalAlpha = Math.max(n.hl, fa);
        if (n.status !== "current") {
          ctx.fillStyle = C.canvas;
          traceShape(X, Y, r, sh);
          ctx.fill();
          ctx.strokeStyle = n.status === "retired" ? C.m2 : n.color;
          ctx.lineWidth = Math.max(1.3, r * 0.2);
          ctx.setLineDash([Math.max(r * 0.55, 1.6), Math.max(r * 0.42, 1.3)]);
          ctx.stroke();
          ctx.setLineDash([]);
        } else {
          ctx.fillStyle = sh === 2 ? T.mix(n.color, C.bright, 0.55) : n.color;
          traceShape(X, Y, r, sh);
          ctx.fill();
        }
        if (fa > 0) {
          if (v.reduced) {
            ctx.strokeStyle = T.rgba(C.live, 0.9);
            ctx.lineWidth = 1.8;
            traceShape(X, Y, r + 3.5, sh);
            ctx.stroke();
          } else {
            ctx.fillStyle = T.rgba(C.live, fa * 0.85);
            traceShape(X, Y, r, sh);
            ctx.fill();
          }
        }
        if (n.dangerous || n.core) {
          ctx.strokeStyle = n.dangerous ? C.danger : C.bright;
          ctx.lineWidth = Math.max(1.2, r * 0.2);
          traceShape(X, Y, r + Math.max(1.5, r * 0.28), sh);
          ctx.stroke();
        }
        if (v.sel === n.gi) {
          ctx.strokeStyle = C.bright;
          ctx.lineWidth = 1.6;
          traceShape(X, Y, r + (n.dangerous ? 6 + r * 0.3 : 4), sh);
          ctx.stroke();
        }
      }
      ctx.globalAlpha = 1;
    };
    return {
      name: "lite",
      setData,
      setTopics,
      setHulls,
      pushTopicState,
      pushState,
      pushPos,
      draw,
      sync() {},
    };
  };
  G.lite = { create };
})();
