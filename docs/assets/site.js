// Interactive demos on the Clip site. They run on fixed sample content and
// never touch the visitor's screen. Text comes from data-* attributes so the
// same script serves every language.
(function () {
  "use strict";
  const reduce = window.matchMedia("(prefers-reduced-motion: reduce)").matches;
  const wait = (ms) => new Promise((r) => setTimeout(r, reduce ? 0 : ms));
  const $ = (root, sel) => root.querySelector(sel);
  const $$ = (root, sel) => Array.from(root.querySelectorAll(sel));

  // Every demo stage that asks for it gets a copy of the mock window.
  const mockTpl = document.getElementById("mock-window");
  $$(document, "[data-mock]").forEach((el) => {
    if (mockTpl) el.prepend(mockTpl.content.cloneNode(true));
  });

  function localPoint(stage, e) {
    const r = stage.getBoundingClientRect();
    const p = e.touches ? e.touches[0] : e;
    return {
      x: Math.max(0, Math.min(r.width, p.clientX - r.left)),
      y: Math.max(0, Math.min(r.height, p.clientY - r.top)),
      w: r.width,
      h: r.height,
    };
  }

  function onDrag(stage, start, move, end) {
    let active = false;
    const down = (e) => {
      if (e.button !== undefined && e.button !== 0) return;
      active = true;
      start(localPoint(stage, e));
      e.preventDefault();
    };
    const mv = (e) => { if (active) move(localPoint(stage, e)); };
    const up = (e) => { if (active) { active = false; end && end(); } };
    stage.addEventListener("mousedown", down);
    stage.addEventListener("touchstart", down, { passive: false });
    window.addEventListener("mousemove", mv);
    window.addEventListener("touchmove", mv, { passive: true });
    window.addEventListener("mouseup", up);
    window.addEventListener("touchend", up);
  }

  // Region: drag a selection, L brings back the last one.
  $$(document, '[data-demo="region"]').forEach((demo) => {
    const stage = $(demo, ".demo-stage");
    const sel = $(demo, ".region-sel");
    const size = $(demo, ".region-size");
    const hint = $(demo, ".stage-hint");
    let last = null;
    let current = null;
    let origin = null;
    const draw = (r) => {
      current = r;
      Object.assign(sel.style, { left: r.x + "px", top: r.y + "px", width: r.w + "px", height: r.h + "px" });
      sel.classList.add("show");
      const scale = 2;
      size.textContent = Math.round(r.w * scale) + " × " + Math.round(r.h * scale);
      // Like Clip, the toolbar moves inside when there is no room below.
      sel.classList.toggle("tools-inside", r.y + r.h + 40 > stage.clientHeight);
      if (hint) hint.style.display = "none";
    };
    const fromFraction = (f, p) => ({ x: f[0] * p.w, y: f[1] * p.h, w: f[2] * p.w, h: f[3] * p.h });
    onDrag(stage, (p) => { origin = p; }, (p) => {
      const r = { x: Math.min(origin.x, p.x), y: Math.min(origin.y, p.y), w: Math.abs(p.x - origin.x), h: Math.abs(p.y - origin.y) };
      if (r.w > 4 && r.h > 4) draw(r);
    }, () => {
      if (current && current.w > 4) {
        const r = stage.getBoundingClientRect();
        last = [current.x / r.width, current.y / r.height, current.w / r.width, current.h / r.height];
      }
    });
    const rect = () => stage.getBoundingClientRect();
    const sample = () => { const r = rect(); draw(fromFraction([0.36, 0.2, 0.5, 0.46], { w: r.width, h: r.height })); };
    $(demo, '[data-act="sample"]').addEventListener("click", () => {
      sample();
      const r = rect();
      last = [current.x / r.width, current.y / r.height, current.w / r.width, current.h / r.height];
    });
    const recall = () => {
      const r = rect();
      if (last) draw(fromFraction(last, { w: r.width, h: r.height }));
    };
    $(demo, '[data-act="last"]').addEventListener("click", recall);
    $(demo, '[data-act="reset"]').addEventListener("click", () => {
      sel.classList.remove("show");
      current = null;
      if (hint) hint.style.display = "";
    });
    stage.tabIndex = 0;
    stage.addEventListener("keydown", (e) => { if (e.key === "l" || e.key === "L") recall(); });
  });

  // Annotate: pick a tool and drag on the screenshot.
  $$(document, '[data-demo="annotate"]').forEach((demo) => {
    const stage = $(demo, ".demo-stage");
    const svg = $(demo, "svg");
    const NS = "http://www.w3.org/2000/svg";
    let tool = "rect";
    let shape = null;
    let start = null;
    let number = 1;
    const history = [];
    const tools = $$(demo, "[data-tool]");
    tools.forEach((b) => b.addEventListener("click", () => {
      tool = b.dataset.tool;
      tools.forEach((t) => t.classList.toggle("on", t === b));
    }));
    const el = (name, attrs) => {
      const n = document.createElementNS(NS, name);
      for (const k in attrs) n.setAttribute(k, attrs[k]);
      return n;
    };
    const arrowHead = () => {
      if (!$(svg, "#ah")) {
        const defs = el("defs", {});
        const m = el("marker", { id: "ah", viewBox: "0 0 10 10", refX: "6", refY: "5", markerWidth: "4", markerHeight: "4", orient: "auto-start-reverse" });
        m.appendChild(el("path", { d: "M0,0 L10,5 L0,10 z", fill: "#ff3b30" }));
        defs.appendChild(m);
        svg.appendChild(defs);
      }
    };
    onDrag(stage, (p) => {
      start = p;
      if (tool === "number") {
        const g = el("g", {});
        g.appendChild(el("circle", { cx: p.x, cy: p.y, r: 12, fill: "#ff3b30" }));
        const t = el("text", { x: p.x, y: p.y + 4.5, "text-anchor": "middle", fill: "#fff", "font-size": "13", "font-weight": "700", "font-family": "-apple-system, sans-serif" });
        t.textContent = number++;
        g.appendChild(t);
        svg.appendChild(g);
        history.push(g);
        shape = null;
        return;
      }
      if (tool === "arrow") {
        arrowHead();
        shape = el("line", { x1: p.x, y1: p.y, x2: p.x, y2: p.y, stroke: "#ff3b30", "stroke-width": 4, "stroke-linecap": "round", "marker-end": "url(#ah)" });
      } else if (tool === "mosaic") {
        shape = el("rect", { x: p.x, y: p.y, width: 0, height: 0, fill: "url(#mosaic)" });
        if (!$(svg, "#mosaic")) {
          const defs = el("defs", {});
          const pat = el("pattern", { id: "mosaic", width: 12, height: 12, patternUnits: "userSpaceOnUse" });
          [["#9aa3b5", 0, 0], ["#c4cad6", 6, 0], ["#b3bac8", 0, 6], ["#8d97ab", 6, 6]].forEach(([c, x, y]) => pat.appendChild(el("rect", { x, y, width: 6, height: 6, fill: c })));
          defs.appendChild(pat);
          svg.appendChild(defs);
        }
      } else {
        shape = el("rect", { x: p.x, y: p.y, width: 0, height: 0, rx: 4, fill: "none", stroke: "#ff3b30", "stroke-width": 3 });
      }
      svg.appendChild(shape);
      history.push(shape);
    }, (p) => {
      if (!shape) return;
      if (tool === "arrow") {
        shape.setAttribute("x2", p.x);
        shape.setAttribute("y2", p.y);
      } else {
        shape.setAttribute("x", Math.min(start.x, p.x));
        shape.setAttribute("y", Math.min(start.y, p.y));
        shape.setAttribute("width", Math.abs(p.x - start.x));
        shape.setAttribute("height", Math.abs(p.y - start.y));
      }
    }, () => { shape = null; });
    $(demo, '[data-act="undo"]').addEventListener("click", () => {
      const last = history.pop();
      if (!last) return;
      if (last.tagName === "g") number = Math.max(1, number - 1);
      last.remove();
    });
  });

  // OCR: highlight each line of the sample image and copy the text.
  $$(document, '[data-demo="ocr"]').forEach((demo) => {
    const lines = $$(demo, ".ocr-line");
    const out = $(demo, ".ocr-out");
    const scan = $(demo, ".ocr-scan");
    const copy = $(demo, '[data-act="copy"]');
    let running = false;
    const run = async () => {
      if (running) return;
      running = true;
      $$(out, "p, .placeholder").forEach((p) => p.remove());
      lines.forEach((l) => l.classList.remove("hit"));
      scan.style.transition = "none";
      scan.style.top = "0";
      scan.style.opacity = "1";
      await wait(30);
      scan.style.transition = "top 1s linear";
      scan.style.top = "100%";
      await wait(1000);
      scan.style.opacity = "0";
      for (const l of lines) {
        l.classList.add("hit");
        const p = document.createElement("p");
        p.textContent = l.textContent;
        out.appendChild(p);
        await wait(20);
        p.classList.add("show");
        await wait(320);
      }
      running = false;
    };
    $(demo, '[data-act="run"]').addEventListener("click", run);
    copy.addEventListener("click", async () => {
      const text = lines.map((l) => l.textContent).join("\n");
      try { await navigator.clipboard.writeText(text); copy.textContent = copy.dataset.done; } catch (e) {}
      setTimeout(() => { copy.textContent = copy.dataset.label; }, 1400);
    });
  });

  // Long screenshot: scroll the chat and grow the stitched strip.
  $$(document, '[data-demo="long"]').forEach((demo) => {
    const feed = $(demo, ".long-feed");
    const view = $(demo, ".long-view");
    const strip = $$(demo, ".long-strip .msg");
    const run = async () => {
      feed.style.transition = "none";
      feed.style.transform = "translateY(0)";
      strip.forEach((m) => m.classList.remove("show"));
      await wait(40);
      const travel = Math.max(0, feed.scrollHeight - (view.clientHeight - 30) + 10);
      feed.style.transition = "";
      feed.style.transform = "translateY(" + -travel + "px)";
      for (const m of strip) {
        m.classList.add("show");
        await wait(2600 / strip.length);
      }
    };
    $(demo, '[data-act="run"]').addEventListener("click", run);
  });

  // Pin: drag the pin, change opacity, let clicks pass through.
  $$(document, '[data-demo="pin"]').forEach((demo) => {
    const stage = $(demo, ".demo-stage");
    const pin = $(demo, ".pin");
    const range = $(demo, 'input[type="range"]');
    const value = $(demo, "[data-value]");
    const through = $(demo, '[data-act="through"]');
    const hint = $(demo, ".stage-hint");
    let offset = null;
    let opacity = 1;
    const apply = () => {
      const on = pin.classList.contains("through");
      pin.style.opacity = on && opacity > 0.99 ? 0.5 : opacity;
    };
    pin.addEventListener("mousedown", (e) => {
      const r = pin.getBoundingClientRect();
      offset = { x: e.clientX - r.left, y: e.clientY - r.top };
      e.preventDefault();
    });
    window.addEventListener("mousemove", (e) => {
      if (!offset) return;
      const s = stage.getBoundingClientRect();
      pin.style.left = Math.max(0, Math.min(s.width - pin.offsetWidth, e.clientX - s.left - offset.x)) + "px";
      pin.style.top = Math.max(0, Math.min(s.height - pin.offsetHeight, e.clientY - s.top - offset.y)) + "px";
    });
    window.addEventListener("mouseup", () => { offset = null; });
    range.addEventListener("input", () => {
      opacity = range.value / 100;
      value.textContent = range.value + "%";
      apply();
    });
    through.addEventListener("click", () => {
      const on = !pin.classList.contains("through");
      pin.classList.toggle("through", on);
      through.classList.toggle("on", on);
      through.textContent = on ? through.dataset.restore : through.dataset.label;
      if (hint) hint.style.display = on ? "" : "none";
      apply();
    });
    if (hint) hint.style.display = "none";
  });

  // Record: timer, click rings and shortcut capsule.
  $$(document, '[data-demo="record"]').forEach((demo) => {
    const stage = $(demo, ".demo-stage");
    const hud = $(demo, ".rec-hud");
    const time = $(demo, "[data-time]");
    const key = $(demo, ".keycap");
    const toast = $(demo, ".rec-toast");
    const showInput = $(demo, '[data-act="input"]');
    let running = false;
    showInput.addEventListener("click", () => showInput.classList.toggle("on"));
    const ring = (fx, fy) => {
      if (!showInput.classList.contains("on")) return;
      const r = document.createElement("span");
      r.className = "ring";
      r.style.left = fx * 100 + "%";
      r.style.top = fy * 100 + "%";
      stage.appendChild(r);
      setTimeout(() => r.remove(), 700);
    };
    const press = async (text) => {
      if (!showInput.classList.contains("on")) return;
      key.textContent = text;
      key.classList.add("show");
      await wait(900);
      key.classList.remove("show");
    };
    $(demo, '[data-act="run"]').addEventListener("click", async () => {
      if (running) return;
      running = true;
      toast.classList.remove("show");
      hud.classList.add("live");
      let s = 0;
      const timer = setInterval(() => { s++; time.textContent = "00:0" + Math.min(s, 9); }, 600);
      await wait(500); ring(0.42, 0.38);
      await wait(700); press("⌘C");
      await wait(1100); ring(0.62, 0.56);
      await wait(600); press("⌘V");
      await wait(1100); ring(0.5, 0.7);
      await wait(800);
      clearInterval(timer);
      hud.classList.remove("live");
      toast.classList.add("show");
      running = false;
    });
  });

  // AI: replay a short conversation that calls Clip through MCP.
  $$(document, '[data-demo="ai"]').forEach((demo) => {
    const rows = $$(demo, ".term .row");
    // Rows stay visible without JavaScript; hide them only to replay.
    $(demo, ".term").classList.add("pending");
    const run = async () => {
      rows.forEach((r) => r.classList.remove("show"));
      for (const r of rows) {
        await wait(r.dataset.delay ? Number(r.dataset.delay) : 650);
        r.classList.add("show");
      }
    };
    $(demo, '[data-act="run"]').addEventListener("click", run);
    // Play once when it scrolls into view.
    if ("IntersectionObserver" in window) {
      const io = new IntersectionObserver((entries) => {
        if (entries.some((e) => e.isIntersecting)) { run(); io.disconnect(); }
      }, { threshold: 0.5 });
      io.observe(demo);
    } else {
      rows.forEach((r) => r.classList.add("show"));
    }
  });
})();
