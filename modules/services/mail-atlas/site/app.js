import { startQiField } from "./particles.js";

const API = "/api";
const LIMIT = 48;

const state = {
  q: "",
  cat: "",
  // The working set, not a Gmail label: `inbox` is what has not been decided
  // yet, and a decision removes a letter from it.
  box: "inbox",
  counts: { inbox: 0, queued: 0 },
  // How many rows are already in the list, so "more" is a continuation and not
  // a second first page.
  offset: 0,
  taxonomy: [],
  glyphs: {},
  results: [],
  focus: -1,
  total: 0,
  // Rows marked with the space bar. A decision applies to this set when it is
  // not empty, and to the focused row otherwise — the reason the list can queue
  // thirty newsletters in one keystroke pair.
  selected: new Set(),
  queued: new Map(),
  reader: { messageId: null, actions: [] },
  views: [],
  activeView: null,
  // The page as the archive answered it, and the slice of it on screen: an
  // untagged view filters what is loaded, it does not ask a second question.
  rows: [],
  untagged: false,
  suggestions: [],
  recent: [],
};

const el = {
  q: document.getElementById("q"),
  form: document.getElementById("search-form"),
  chips: document.getElementById("chips"),
  savedViews: document.getElementById("saved-views"),
  savedViewChips: document.getElementById("saved-view-chips"),
  saveView: document.getElementById("save-view"),
  analytics: document.getElementById("analytics"),
  analyticsOpen: document.getElementById("analytics-open"),
  analyticsClose: document.getElementById("analytics-close"),
  analyticsBody: document.getElementById("analytics-body"),
  threadTimeline: document.getElementById("thread-timeline"),
  hint: document.getElementById("hint"),
  categories: document.getElementById("categories"),
  results: document.getElementById("results"),
  count: document.getElementById("result-count"),
  batchState: document.getElementById("batch-state"),
  meta: document.getElementById("result-meta"),
  letters: document.getElementById("stat-letters"),
  tagged: document.getElementById("stat-tagged"),
  inbox: document.getElementById("stat-inbox"),
  queuedStat: document.getElementById("stat-queued"),
  boxTabs: document.getElementById("box-tabs"),
  boxTitle: document.getElementById("box-title"),
  actionBar: document.getElementById("action-bar"),
  more: document.getElementById("more"),
  hermesOpen: document.getElementById("hermes-open"),
  sources: document.getElementById("sources"),
  sourcesOpen: document.getElementById("sources-open"),
  sourcesClose: document.getElementById("sources-close"),
  sourcesQ: document.getElementById("sources-q"),
  sourcesSort: document.getElementById("sources-sort"),
  sourcesList: document.getElementById("sources-list"),
  sourcesFoot: document.getElementById("sources-foot"),
  command: document.getElementById("command"),
  commandForm: document.getElementById("command-form"),
  commandText: document.getElementById("command-text"),
  commandState: document.getElementById("command-state"),
  commandClose: document.getElementById("command-close"),
  dot: document.getElementById("link-dot"),
  link: document.getElementById("link-state"),
  readoutHits: document.getElementById("ro-hits"),
  readoutMs: document.getElementById("ro-ms"),
  viewTags: document.getElementById("view-tags"),
  graphNote: document.getElementById("graph-note"),
  graphTip: document.getElementById("graph-tip"),
  reader: document.getElementById("reader"),
  readerKicker: document.getElementById("reader-kicker"),
  readerSubject: document.getElementById("reader-subject"),
  readerMeta: document.getElementById("reader-meta"),
  readerBody: document.getElementById("reader-body"),
  act: {
    archive: document.getElementById("act-archive"),
    delete: document.getElementById("act-delete"),
    hermes: document.getElementById("act-hermes"),
  },
  actState: document.getElementById("act-state"),
  instruct: document.getElementById("instruct-form"),
  instruction: document.getElementById("instruction"),
};

const ESC = { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" };
const esc = (s) => String(s ?? "").replace(/[&<>"']/g, (c) => ESC[c]);

// A JSON column and a text[] column can arrive as a string or as an array,
// depending on the driver: normalise once, here.
function toArray(value) {
  if (Array.isArray(value)) return value;
  if (typeof value === "string" && value.trim() !== "") {
    try {
      const parsed = JSON.parse(value);
      return Array.isArray(parsed) ? parsed : [];
    } catch {
      return value
        .split(",")
        .map((v) => v.trim())
        .filter(Boolean);
    }
  }
  return [];
}

async function getJSON(path) {
  const response = await fetch(path, { headers: { accept: "application/json" } });
  if (!response.ok) throw new Error(`HTTP ${response.status} on ${path}`);
  return response.json();
}

async function postJSON(path, body) {
  const response = await fetch(path, {
    method: "POST",
    headers: { accept: "application/json", "content-type": "application/json" },
    body: JSON.stringify(body),
  });
  if (!response.ok) throw new Error(`HTTP ${response.status} on ${path}`);
  return response.json();
}

async function deleteJSON(path, body = {}) {
  const response = await fetch(path, {
    method: "DELETE",
    headers: { accept: "application/json", "content-type": "application/json" },
    body: JSON.stringify(body),
  });
  if (!response.ok) throw new Error(`HTTP ${response.status} on ${path}`);
  return response.json();
}

// Postgres renders an offset as `+00`. V8 accepts that only while there are no
// fractional seconds — with them it returns Invalid Date, which is how every
// `now()` timestamp reached the page as a blank.
function parseTime(value) {
  if (!value) return null;
  const d = new Date(String(value).replace(/([+-]\d{2})$/, "$1:00"));
  return Number.isNaN(d.getTime()) ? null : d;
}

function when(value) {
  const d = parseTime(value);
  return d ? d.toISOString().slice(0, 10) : "";
}

// A box change is read as "how long ago", not as a date: a handled row is
// asking whether the thing you asked for has happened yet.
function since(value) {
  const d = parseTime(value);
  if (!d) return "";
  const minutes = Math.round((Date.now() - d.getTime()) / 60000);
  if (minutes < 1) return "just now";
  if (minutes < 60) return `${minutes} min ago`;
  const hours = Math.round(minutes / 60);
  if (hours < 24) return `${hours} h ago`;
  const days = Math.round(hours / 24);
  return days < 31 ? `${days} d ago` : when(value);
}

function debounce(fn, ms) {
  let timer = null;
  return (...args) => {
    clearTimeout(timer);
    timer = setTimeout(() => fn(...args), ms);
  };
}

function hash(text) {
  let h = 2166136261;
  for (let i = 0; i < text.length; i++) {
    h ^= text.charCodeAt(i);
    h = Math.imul(h, 16777619);
  }
  return (h >>> 0) / 4294967295;
}

/* ------------------------------------------------------------------ */
/* fuzzy matching: one classifier, two renderers                       */
/* ------------------------------------------------------------------ */

// 0 = untouched, 1 = exact substring, 2 = subsequence ("fuzzy"). The list and
// the graph labels both read this, so a hit looks the same in both places.
function classify(text, tokens) {
  const src = String(text ?? "");
  const lower = src.toLowerCase();
  const out = new Array(src.length).fill(0);
  if (!tokens.length || !src) return out;

  for (const token of tokens) {
    let from = 0;
    for (;;) {
      const at = lower.indexOf(token, from);
      if (at < 0) break;
      for (let k = at; k < at + token.length; k++) out[k] = 1;
      from = at + token.length;
    }
  }

  for (const token of tokens) {
    if (lower.includes(token)) continue;
    // Greedy subsequence, but only inside a window: without one, "invoice"
    // would match letters scattered across a 200-character subject.
    const window = Math.min(lower.length, token.length * 4 + 6);
    let cursor = 0;
    const hits = [];
    for (const ch of token) {
      const at = lower.indexOf(ch, cursor);
      if (at < 0 || at - cursor > window) break;
      hits.push(at);
      cursor = at + 1;
    }
    if (hits.length === token.length) for (const k of hits) if (!out[k]) out[k] = 2;
  }

  return out;
}

function markHTML(text, tokens) {
  const src = String(text ?? "");
  const cls = classify(src, tokens);
  let html = "";
  let run = 0;
  let buffer = "";
  const flush = () => {
    if (!buffer) return;
    html += run === 1 ? `<mark>${buffer}</mark>` : run === 2 ? `<mark class="fz">${buffer}</mark>` : buffer;
    buffer = "";
  };
  for (let i = 0; i < src.length; i++) {
    if (cls[i] !== run) {
      flush();
      run = cls[i];
    }
    buffer += esc(src[i]);
  }
  flush();
  return html;
}

/* ------------------------------------------------------------------ */
/* the field of relations                                              */
/* ------------------------------------------------------------------ */

const field = (() => {
  const canvas = document.getElementById("atlas-graph");
  const empty = document.getElementById("graph-empty");
  const ctx = canvas.getContext("2d");
  const dpr = Math.min(window.devicePixelRatio || 1, 2);

  const CAT = [240, 201, 135];
  const TAG = [62, 240, 221];
  const MAIL = [228, 251, 246];
  const QUERY = [255, 214, 160];
  // Canvas text needs the Han family spelled out: without it every gate glyph
  // falls back to whatever the OS happens to have and turns into tofu.
  const FONT = '"Atlas Han", ui-monospace, monospace';

  let nodes = [];
  let links = [];
  let width = 0;
  let height = 0;
  let alpha = 0;
  let hovered = null;
  // The node whose cluster is lit: a tag-hub and the letters and gate around it.
  let focus = null;
  let openMail = null;
  let onTag = null;
  let onCategory = null;
  let onClear = null;
  // One clock for the whole session. Resetting it on hover made the sweep and
  // every spark jump backwards under the pointer, which read as jitter.
  const start = performance.now();
  let tokens = [];
  let hitCount = 0;
  let raf = null;

  const rgba = (c, a) => `rgba(${c[0]}, ${c[1]}, ${c[2]}, ${a.toFixed(3)})`;

  function resize() {
    const rect = canvas.getBoundingClientRect();
    if (!rect.width || !rect.height) return;
    width = rect.width;
    height = rect.height;
    canvas.width = Math.round(width * dpr);
    canvas.height = Math.round(height * dpr);
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    anchors();
    kick();
  }

  function ringRadius() {
    return Math.max(64, Math.min(width, height) * 0.27);
  }

  function anchorFor(node) {
    const r1 = ringRadius();
    const cx = width / 2;
    const cy = height / 2;
    const kind = node.kind;
    if (kind === "query") return { x: cx, y: cy, r: 0 };
    const radius =
      kind === "category" ? r1 : kind === "tag" ? r1 * 1.42 : r1 * (1.66 + hash(node.id) * 0.38);
    const angle = node.angle;
    return {
      x: cx + Math.cos(angle) * radius * (width > height ? 1.12 : 0.95),
      y: cy + Math.sin(angle) * radius,
      r: radius,
    };
  }

  function anchors() {
    for (const node of nodes) {
      const a = anchorFor(node);
      node.ax = a.x;
      node.ay = a.y;
      if (node.x == null) {
        node.x = a.x;
        node.y = a.y;
      }
    }
  }

  // One link away from the focused node, plus itself. A tag-hub answers with its
  // letters and the gate that owns it; a letter answers with the path it came
  // by. Anything outside the set is drawn back rather than removed, so the shape
  // of the whole field stays visible around the part being read.
  function clusterIds() {
    if (!focus) return null;
    const ids = new Set([focus]);
    for (const link of links) {
      if (link.from === focus) ids.add(link.to);
      else if (link.to === focus) ids.add(link.from);
    }
    return ids;
  }

  function setFocus(id) {
    if (focus === id) return;
    focus = id;
    const ids = clusterIds();
    canvas.dataset.focus = id || "";
    canvas.dataset.cluster = ids ? String(ids.size) : "";
    kick();
  }

  // Stable identity: a node keeps its position across keystrokes and only its
  // heat and anchor move, so typing looks like the field responding rather
  // than the graph being rebuilt.
  function setData({ query, results, taxonomy }) {
    tokens = query
      .toLowerCase()
      .split(/[\s,;:]+/)
      .filter((t) => t.length > 1)
      .slice(0, 6);

    const previous = new Map(nodes.map((n) => [n.id, n]));
    const catOrder = taxonomy.map((c) => c.id);
    const tagOwner = new Map();
    for (const cat of taxonomy) {
      for (const tag of cat.tags || []) tagOwner.set(tag.id, cat.id);
    }

    const top = results.slice(0, 30);
    const catHits = new Map();
    const tagHits = new Map();
    let maxScore = 0;
    for (const mail of top) {
      maxScore = Math.max(maxScore, mail.score);
      for (const c of mail.categories) catHits.set(c, (catHits.get(c) || 0) + 1);
      for (const t of mail.tags) tagHits.set(t, (tagHits.get(t) || 0) + 1);
    }
    const maxCat = Math.max(1, ...catHits.values());
    const maxTag = Math.max(1, ...tagHits.values());

    const next = [];
    const add = (node) => {
      const old = previous.get(node.id);
      next.push({
        x: old ? old.x : null,
        y: old ? old.y : null,
        vx: old ? old.vx : 0,
        vy: old ? old.vy : 0,
        ...node,
      });
    };

    add({ id: "query", kind: "query", label: query, heat: query ? 1 : 0.2, angle: 0 });

    catOrder.forEach((id, index) => {
      const cat = taxonomy[index];
      const hits = catHits.get(id) || 0;
      const base = cat.mailCount || 0;
      add({
        id: `cat:${id}`,
        kind: "category",
        label: cat.label,
        glyph: cat.glyph,
        count: base,
        hits,
        heat: query ? hits / maxCat : Math.min(1, base / Math.max(1, ...taxonomy.map((c) => c.mailCount || 0))),
        angle: (index / Math.max(catOrder.length, 1)) * Math.PI * 2 - Math.PI / 2,
        cat: id,
      });
    });

    const tagList = [...tagHits.entries()]
      .sort((a, b) => b[1] - a[1])
      .slice(0, 14)
      .map(([tag, hits]) => ({ tag, hits, heat: hits / maxTag }));

    tagList.forEach(({ tag, hits, heat }, index) => {
      const owner = tagOwner.get(tag);
      const cat = next.find((n) => n.id === `cat:${owner}`);
      const baseAngle = cat ? cat.angle : -Math.PI / 2;
      const spread = 0.42;
      const offset = tagList.length > 1 ? (index / (tagList.length - 1) - 0.5) * spread * 2 : 0;
      add({
        id: `tag:${tag}`,
        kind: "tag",
        label: tag,
        hits,
        heat,
        angle: baseAngle + offset,
        cat: owner || null,
      });
    });

    const catIndexAngle = new Map(next.filter((n) => n.kind === "category").map((n) => [n.cat, n.angle]));
    const tagAngle = new Map(next.filter((n) => n.kind === "tag").map((n) => [n.id.slice(4), n.angle]));

    top.forEach((mail, index) => {
      const heat = maxScore > 0 ? Math.max(0.12, mail.score / maxScore) : 0.3;
      const tag = mail.tags.find((t) => tagAngle.has(t));
      // Golden-ratio spread rather than per-id noise: successive letters fan out
      // around their tag instead of stacking into a radial line.
      const spread = (index * 0.61803398875) % 1;
      const angle = tag
        ? tagAngle.get(tag) + (spread - 0.5) * 0.6
        : (catIndexAngle.get(mail.categories[0]) ?? -Math.PI / 2) + (spread - 0.5) * 0.7;
      add({
        id: `mail:${mail.id}`,
        kind: "mail",
        label: mail.subject,
        sender: mail.sender,
        date: when(mail.sentAt),
        mailId: mail.id,
        tags: mail.tags,
        heat,
        angle,
      });
    });

    const nextLinks = [];
    const linked = new Set();
    for (const node of next) {
      if (node.kind === "category") {
        nextLinks.push({ from: "query", to: node.id, heat: node.heat, rest: ringRadius() });
      }
      if (node.kind === "tag") {
        const from = node.cat ? `cat:${node.cat}` : "query";
        nextLinks.push({ from, to: node.id, heat: node.heat, rest: ringRadius() * 0.42 });
      }
    }
    for (const mail of top) {
      const nodeId = `mail:${mail.id}`;
      const viaTag = mail.tags
        .map((t) => `tag:${t}`)
        .filter((id) => next.some((n) => n.id === id))
        .slice(0, 2);
      const viaCat = mail.categories.map((c) => `cat:${c}`).filter((id) => next.some((n) => n.id === id));
      const seen = new Set();
      for (const from of [...viaTag, ...viaCat]) {
        if (seen.has(from)) continue;
        seen.add(from);
        linked.add(nodeId);
        nextLinks.push({ from, to: nodeId, heat: (mail.score / Math.max(1, maxScore)) * 0.9, rest: ringRadius() * 0.46 });
      }
      if (!seen.size) {
        nextLinks.push({ from: "query", to: nodeId, heat: 0.4, rest: ringRadius() * 0.9 });
        linked.add(nodeId);
      }
    }

    nodes = next;
    links = nextLinks;
    anchors();
    hitCount = results.length;
    empty.classList.toggle("hidden", results.length > 0 || Boolean(query));
    kick();

    canvas.dataset.hot = String(nodes.filter((n) => n.heat > 0.15).length);
    canvas.dataset.layout = `${nodes.length}/${links.length}`;
    canvas.setAttribute(
      "aria-label",
      results.length
        ? `Relation graph: ${results.length} letters across ${catHits.size} gates`
        : "Relation graph of the taxonomy",
    );
  }

  function step() {
    alpha *= 0.982;
    const byId = new Map(nodes.map((n) => [n.id, n]));

    for (let i = 0; i < nodes.length; i++) {
      const a = nodes[i];
      for (let j = i + 1; j < nodes.length; j++) {
        const b = nodes[j];
        let dx = b.x - a.x;
        let dy = b.y - a.y;
        let d2 = dx * dx + dy * dy;
        if (d2 < 4) {
          dx = (hash(a.id + b.id) - 0.5) * 2;
          dy = (hash(b.id + a.id) - 0.5) * 2;
          d2 = 4;
        }
        const weight = (a.kind === "mail" ? 0.35 : 1) * (b.kind === "mail" ? 0.35 : 1);
        const f = (2400 / d2) * weight;
        const d = Math.sqrt(d2);
        const fx = (dx / d) * f;
        const fy = (dy / d) * f;
        a.vx -= fx;
        a.vy -= fy;
        b.vx += fx;
        b.vy += fy;
      }
    }

    for (const link of links) {
      const a = byId.get(link.from);
      const b = byId.get(link.to);
      if (!a || !b) continue;
      const dx = b.x - a.x;
      const dy = b.y - a.y;
      const d = Math.hypot(dx, dy) || 1;
      const f = (d - link.rest) * 0.0085 * (0.5 + link.heat);
      const fx = (dx / d) * f;
      const fy = (dy / d) * f;
      a.vx += fx;
      a.vy += fy;
      b.vx -= fx;
      b.vy -= fy;
    }

    for (const node of nodes) {
      if (node.kind === "query") {
        node.x += (width / 2 - node.x) * 0.3;
        node.y += (height / 2 - node.y) * 0.3;
        node.vx = 0;
        node.vy = 0;
        continue;
      }
      const pull = node.kind === "mail" ? 0.05 : node.kind === "tag" ? 0.032 : 0.02;
      node.vx += (node.ax - node.x) * pull;
      node.vy += (node.ay - node.y) * pull;
      node.vx *= 0.82;
      node.vy *= 0.82;
      const cap = 9;
      node.vx = Math.max(-cap, Math.min(cap, node.vx));
      node.vy = Math.max(-cap, Math.min(cap, node.vy));
      node.x += node.vx;
      node.y += node.vy;
      const pad = 26;
      node.x = Math.max(pad, Math.min(width - pad, node.x));
      node.y = Math.max(pad + 8, Math.min(height - pad, node.y));
    }
  }

  function curve(link, byId) {
    const a = byId.get(link.from);
    const b = byId.get(link.to);
    if (!a || !b) return null;
    const mx = (a.x + b.x) / 2;
    const my = (a.y + b.y) / 2;
    const dx = b.x - a.x;
    const dy = b.y - a.y;
    const bow = (hash(link.from + link.to) - 0.5) * 0.28;
    return { a, b, cx: mx - dy * bow, cy: my + dx * bow };
  }

  function pointOn(c, t) {
    const u = 1 - t;
    return {
      x: u * u * c.a.x + 2 * u * t * c.cx + t * t * c.b.x,
      y: u * u * c.a.y + 2 * u * t * c.cy + t * t * c.b.y,
    };
  }

  function guides() {
    const r1 = ringRadius();
    const cx = width / 2;
    const cy = height / 2;
    ctx.save();
    ctx.strokeStyle = "rgba(62, 240, 221, 0.055)";
    ctx.lineWidth = 1;
    for (const scale of [1, 1.42, 1.88]) {
      ctx.beginPath();
      ctx.ellipse(cx, cy, r1 * scale * (width > height ? 1.12 : 0.95), r1 * scale, 0, 0, 6.283185);
      ctx.stroke();
    }
    ctx.strokeStyle = "rgba(62, 240, 221, 0.08)";
    for (let i = 0; i < 72; i++) {
      const angle = (i / 72) * Math.PI * 2;
      const inner = r1 * 1.86;
      const outer = inner + (i % 6 === 0 ? 6 : 2.5);
      ctx.beginPath();
      ctx.moveTo(cx + Math.cos(angle) * inner * (width > height ? 1.12 : 0.95), cy + Math.sin(angle) * inner);
      ctx.lineTo(cx + Math.cos(angle) * outer * (width > height ? 1.12 : 0.95), cy + Math.sin(angle) * outer);
      ctx.stroke();
    }
    ctx.restore();
  }

  // A label drawn run by run, so a matched token is gold inside the word the
  // way `mark` is in the list — the graph reads with the same eye as the page.
  function drawLabel(text, x, y, opts = {}) {
    const { size = 9, color = "rgba(133, 179, 168, 0.9)", align = "center", tokens: toks = null } = opts;
    ctx.font = `${size}px ${FONT}`;
    ctx.textBaseline = "middle";
    ctx.textAlign = "left";
    const cls = toks ? classify(text, toks) : null;
    const widths = [];
    let total = 0;
    for (const ch of text) {
      const w = ctx.measureText(ch).width;
      widths.push(w);
      total += w;
    }
    // A label that runs off the canvas is a label nobody reads: clamp it to
    // the panel, but only after it has been measured.
    const left = align === "center" ? x - total / 2 : align === "right" ? x - total : x;
    const clamped = Math.max(6, Math.min(left, width - total - 6));
    let cursor = clamped;
    let i = 0;
    while (i < text.length) {
      const level = cls ? cls[i] : 0;
      let slice = "";
      let widthSum = 0;
      while (i < text.length && (cls ? cls[i] : 0) === level) {
        slice += text[i];
        widthSum += widths[i];
        i++;
      }
      ctx.fillStyle =
        level === 1 ? "rgba(240, 201, 135, 0.98)" : level === 2 ? "rgba(240, 201, 135, 0.7)" : color;
      ctx.fillText(slice, cursor, y);
      cursor += widthSum;
    }
  }

  function draw(now) {
    ctx.clearRect(0, 0, width, height);
    if (!nodes.length) return;
    guides();
    const byId = new Map(nodes.map((n) => [n.id, n]));
    const elapsed = (now - start) / 1000;
    // A phone-sized field cannot hold thirty labels: thin them to what is hot.
    const narrow = width < 520;

    // A slow sweep around the outer ring: the instrument is running, not a
    // picture. Twenty-six short arcs trailing the leading edge is enough.
    {
      const r1 = ringRadius();
      const cx = width / 2;
      const cy = height / 2;
      const rx = r1 * 1.88 * (width > height ? 1.12 : 0.95);
      const sweep = (elapsed * 0.22) % (Math.PI * 2);
      for (let i = 0; i < 26; i++) {
        const a = sweep - i * 0.02;
        ctx.strokeStyle = `rgba(62, 240, 221, ${(0.15 * (1 - i / 26)).toFixed(3)})`;
        ctx.lineWidth = 1;
        ctx.beginPath();
        ctx.ellipse(cx, cy, rx, r1 * 1.88, 0, a - 0.02, a);
        ctx.stroke();
      }
    }

    const cluster = clusterIds();
    // Links: bowed, and the hotter the link the brighter the current in it.
    for (const link of links) {
      const c = curve(link, byId);
      if (!c) continue;
      ctx.globalAlpha = cluster && !(cluster.has(link.from) && cluster.has(link.to)) ? 0.16 : 1;
      const heat = link.heat;
      const strong = link.from === "query";
      ctx.strokeStyle = strong
        ? `rgba(62, 240, 221, ${(0.08 + heat * 0.4).toFixed(3)})`
        : `rgba(62, 240, 221, ${(0.06 + heat * 0.3).toFixed(3)})`;
      ctx.lineWidth = strong ? 1 : 0.75;
      ctx.beginPath();
      ctx.moveTo(c.a.x, c.a.y);
      ctx.quadraticCurveTo(c.cx, c.cy, c.b.x, c.b.y);
      ctx.stroke();

      if (heat > 0.32) {
        const phase = (elapsed * (0.16 + heat * 0.34) + hash(link.to)) % 1;
        const p = pointOn(c, phase);
        ctx.fillStyle = `rgba(240, 201, 135, ${(0.25 + heat * 0.6).toFixed(3)})`;
        ctx.shadowColor = "rgba(240, 201, 135, 0.8)";
        ctx.shadowBlur = 7;
        ctx.beginPath();
        ctx.arc(p.x, p.y, 1.05 + heat * 1.1, 0, 6.283185);
        ctx.fill();
        ctx.shadowBlur = 0;
      }
      ctx.globalAlpha = 1;
    }

    for (const node of nodes) {
      ctx.globalAlpha = cluster && !cluster.has(node.id) ? 0.16 : 1;
      const heat = node.heat;
      const breathe = 0.5 + 0.5 * Math.sin(elapsed * 1.7 + hash(node.id) * 6.28);
      if (node.kind === "category") {
        const r = 5 + heat * 3.4;
        ctx.strokeStyle = rgba(CAT, 0.2 + heat * 0.7);
        ctx.lineWidth = 1.2;
        ctx.beginPath();
        ctx.arc(node.x, node.y, r, 0, 6.283185);
        ctx.stroke();
        ctx.fillStyle = rgba(CAT, 0.1 + heat * 0.8);
        ctx.beginPath();
        ctx.arc(node.x, node.y, 2.1 + heat * 1.7, 0, 6.283185);
        ctx.fill();
        // The gauge: how much of this gate's mail the current query touches.
        ctx.strokeStyle = rgba(CAT, 0.1);
        ctx.lineWidth = 1.6;
        ctx.beginPath();
        ctx.arc(node.x, node.y, r + 4.5, 0, 6.283185);
        ctx.stroke();
        if (heat > 0.02) {
          ctx.strokeStyle = rgba(CAT, 0.3 + heat * 0.6);
          ctx.beginPath();
          ctx.arc(node.x, node.y, r + 4.5, -Math.PI / 2, -Math.PI / 2 + Math.PI * 2 * Math.min(1, heat));
          ctx.stroke();
        }
        if (heat > 0.3) {
          ctx.fillStyle = rgba(CAT, 0.04 + heat * 0.09 * breathe);
          ctx.beginPath();
          ctx.arc(node.x, node.y, r * 2.1, 0, 6.283185);
          ctx.fill();
        }
        drawLabel(narrow && heat < 0.2 ? node.glyph : `${node.glyph} ${node.label}`, node.x, node.y - r - 12, {
          size: narrow ? 8.6 : 9.5,
          color: heat > 0.1 ? "rgba(240, 201, 135, 0.95)" : "rgba(133, 179, 168, 0.3)",
          tokens: tokens.length && heat > 0.1 ? tokens : null,
        });
        if (node.hits) {
          drawLabel(`${node.hits}`, node.x, node.y + r + 12, {
            size: 8,
            color: "rgba(62, 240, 221, 0.8)",
          });
        }
      } else if (node.kind === "tag") {
        const r = 2.6 + heat * 3.2;
        ctx.save();
        ctx.translate(node.x, node.y);
        ctx.rotate(Math.PI / 4);
        ctx.strokeStyle = rgba(TAG, 0.25 + heat * 0.65);
        ctx.lineWidth = 1;
        ctx.strokeRect(-r, -r, r * 2, r * 2);
        ctx.fillStyle = rgba(TAG, 0.12 + heat * 0.6);
        ctx.fillRect(-r * 0.55, -r * 0.55, r * 1.1, r * 1.1);
        ctx.restore();
        if (heat > 0.16 && (!narrow || heat > 0.45)) {
          drawLabel(node.label, node.x, node.y - r - 8, {
            size: 8.6,
            color: "rgba(62, 240, 221, 0.88)",
            tokens,
          });
        }
      } else if (node.kind === "mail") {
        const r = 1.7 + heat * 3;
        if (heat > 0.55) {
          ctx.shadowColor = "rgba(62, 240, 221, 0.75)";
          ctx.shadowBlur = 8;
        }
        ctx.fillStyle = rgba(MAIL, 0.28 + heat * 0.68);
        ctx.beginPath();
        ctx.arc(node.x, node.y, r, 0, 6.283185);
        ctx.fill();
        ctx.shadowBlur = 0;
        if (node === hovered) {
          ctx.strokeStyle = rgba(TAG, 0.95);
          ctx.lineWidth = 1;
          ctx.beginPath();
          ctx.arc(node.x, node.y, r + 4.5, 0, 6.283185);
          ctx.stroke();
        }
      } else if (node.kind === "query") {
        const pulse = 0.6 + 0.4 * Math.sin(elapsed * 2);
        // A soft well at the centre: everything on the chart is held by it.
        const well = ctx.createRadialGradient(node.x, node.y, 0, node.x, node.y, ringRadius() * 0.85);
        well.addColorStop(0, `rgba(62, 240, 221, ${(0.05 + pulse * 0.05).toFixed(3)})`);
        well.addColorStop(1, "rgba(62, 240, 221, 0)");
        ctx.fillStyle = well;
        ctx.beginPath();
        ctx.arc(node.x, node.y, ringRadius() * 0.85, 0, 6.283185);
        ctx.fill();
        ctx.save();
        ctx.translate(node.x, node.y);
        ctx.rotate(Math.PI / 4);
        ctx.strokeStyle = rgba(QUERY, 0.85);
        ctx.lineWidth = 1.2;
        ctx.strokeRect(-5.5, -5.5, 11, 11);
        ctx.fillStyle = rgba(QUERY, 0.12 + pulse * 0.18);
        ctx.fillRect(-5.5, -5.5, 11, 11);
        ctx.restore();
        ctx.strokeStyle = rgba(QUERY, 0.5);
        ctx.lineWidth = 1;
        for (const [dx, dy] of [
          [-13, 0],
          [13, 0],
          [0, -13],
          [0, 13],
        ]) {
          ctx.beginPath();
          ctx.moveTo(node.x + dx * 0.72, node.y + dy * 0.72);
          ctx.lineTo(node.x + dx, node.y + dy);
          ctx.stroke();
        }
        if (node.label) {
          ctx.shadowColor = "rgba(255, 214, 160, 0.55)";
          ctx.shadowBlur = 10;
          drawLabel(node.label, node.x, node.y - 21, {
            size: 11.5,
            color: "rgba(255, 232, 195, 0.98)",
            tokens,
          });
          ctx.shadowBlur = 0;
        }
      }
      ctx.globalAlpha = 1;
    }

    // A second ring around the hovered or focused node: the pointer's anchor, and
    // the thing the rail is talking about when the pointer is elsewhere.
    const ringed = hovered || (focus ? byId.get(focus) : null);
    if (ringed) {
      ctx.strokeStyle = focus ? "rgba(240, 201, 135, 0.85)" : "rgba(62, 240, 221, 0.5)";
      ctx.lineWidth = 1;
      ctx.beginPath();
      ctx.arc(ringed.x, ringed.y, focus ? 12.5 : 11, 0, 6.283185);
      ctx.stroke();
    }
  }

  // The sweep and the sparks move with the clock, so the clock has to keep
  // ticking. Stopping the loop at rest made the pointer the only thing that
  // drew a settled graph, and every mousemove then re-timed the sweep in one
  // jump — the jitter. Idle frames are drawn too, just at half rate.
  let lastPaint = 0;
  function loop(now) {
    const busy = alpha > 0.02;
    if (busy) step();
    if (busy || now - lastPaint > 46) {
      draw(now);
      lastPaint = now;
    }
    raf = requestAnimationFrame(loop);
  }

  function kick() {
    alpha = 1;
    if (!raf) raf = requestAnimationFrame(loop);
  }

  // Nothing outside the loop paints the canvas. Not the pointer: a mousemove
  // that drew its own frame changed the phase of the sweep and the sparks, and
  // the field moved at pointer speed instead of at its own. The hover ring
  // lands on the next frame, which nobody can see.

  function hit(event) {
    const rect = canvas.getBoundingClientRect();
    const x = event.clientX - rect.left;
    const y = event.clientY - rect.top;
    let best = null;
    let bestD = Infinity;
    for (const node of nodes) {
      const reach = node.kind === "mail" ? 9 : 15;
      const d = Math.hypot(node.x - x, node.y - y);
      if (d < reach && d < bestD) {
        best = node;
        bestD = d;
      }
    }
    return best;
  }

  function tipFor(node) {
    if (node.kind === "mail") {
      return `<span class="tip-kind">letter · ${esc(node.date || "")}</span>
        <span class="tip-sub">${esc(node.label)}</span>
        <span class="tip-meta">${esc(node.sender || "")}</span>
        ${node.tags.length ? `<span class="tip-tags">${node.tags.map((t) => `#${esc(t)}`).join(" ")}</span>` : ""}`;
    }
    if (node.kind === "tag") {
      return `<span class="tip-kind">tag</span><span class="tip-sub">${esc(node.label)}</span>
        <span class="tip-meta">${node.hits} of ${hitCount} letters in view</span>`;
    }
    if (node.kind === "category") {
      return `<span class="tip-kind">gate</span><span class="tip-sub">${esc(node.glyph)} ${esc(node.label)}</span>
        <span class="tip-meta">${node.hits ? `${node.hits} matched now · ` : ""}${node.count} placed</span>`;
    }
    return `<span class="tip-kind">query</span><span class="tip-sub">${esc(node.label || "the whole sea")}</span>`;
  }

  canvas.addEventListener("mousemove", (event) => {
    const node = hit(event);
    hovered = node;
    setFocus(node ? node.id : null);
    const rect = canvas.getBoundingClientRect();
    if (node) {
      el.graphTip.style.display = "block";
      el.graphTip.innerHTML = tipFor(node);
      const x = Math.max(60, Math.min(rect.width - 60, node.x));
      el.graphTip.style.left = `${x}px`;
      el.graphTip.style.top = `${node.y}px`;
      canvas.style.cursor = node.kind === "mail" ? "pointer" : "crosshair";
    } else {
      el.graphTip.style.display = "none";
      canvas.style.cursor = "crosshair";
    }
  });

  canvas.addEventListener("mouseleave", () => {
    hovered = null;
    setFocus(null);
    el.graphTip.style.display = "none";
  });

  canvas.addEventListener("click", (event) => {
    const node = hit(event);
    if (!node) return;
    if (node.kind === "mail" && openMail) openMail(node.mailId);
    else if (node.kind === "tag" && onTag) onTag(node.label);
    else if (node.kind === "category" && onCategory) onCategory(node.cat);
    else if (node.kind === "query" && onClear) onClear();
  });

  const observer = new ResizeObserver(debounce(resize, 90));
  observer.observe(canvas.parentElement);

  return {
    setData,
    resize,
    onOpen(fn) {
      openMail = fn;
    },
    onTag(fn) {
      onTag = fn;
    },
    onCategory(fn) {
      onCategory = fn;
    },
    onClear(fn) {
      onClear = fn;
    },
    focusTag(tag) {
      setFocus(tag ? `tag:${tag}` : null);
    },
  };
})();

/* ------------------------------------------------------------------ */
/* results                                                             */
/* ------------------------------------------------------------------ */

function normalize(row) {
  return {
    id: row.id,
    messageId: row.messageId,
    sender: plain(row.sender) || "",
    // `plain()` reduces `<addr>` as if it were markup, so the address survives
    // only here — and the address is what a sender filter needs.
    senderRaw: String(row.sender ?? ""),
    subject: plain(row.subject) || "(no subject)",
    sentAt: row.sentAt,
    snippet: row.snippet || "",
    score: Number(row.score || 0),
    box: row.box || "inbox",
    boxChangedAt: row.boxChangedAt || null,
    boxReason: row.boxReason || "",
    tags: toArray(row.tags).filter((t) => typeof t === "string"),
    categories: toArray(row.categories),
    bodyLength: row.bodyLength,
    attachmentPath: row.attachmentPath,
  };
}

/* Bodies are markdown by design: the importer runs html2markdown, so what is
 * stored is a faithful conversion, not clean prose. Rendering that verbatim is
 * what put `###` and `‌` runs on the page, so presentation runs one
 * cleaner over it. The stored body is never rewritten — it is the record. */
const INVISIBLE =
  /[\u0000-\u0008\u000B-\u001F\u007F\u00AD\u034F\u061C\u115F\u1160\u17B4\u17B5\u180B-\u180E\u200B-\u200F\u202A-\u202E\u2060-\u206F\u3164\uFE00-\uFE0F\uFEFF\uFFA0]/g;

// html2markdown escapes what it does not understand, and some senders
// double-escape on the way: `\u00E4` and `&ldquo;` reach the page as literal
// punctuation unless they are unpacked here and now.
const ENTITIES = {
  amp: "&",
  lt: "<",
  gt: ">",
  quot: '"',
  apos: "'",
  nbsp: " ",
  ensp: " ",
  emsp: " ",
  thinsp: " ",
  zwnj: "",
  zwj: "",
  shy: "",
  ndash: "–",
  mdash: "—",
  hellip: "…",
  lsquo: "‘",
  rsquo: "’",
  ldquo: "“",
  rdquo: "”",
  laquo: "«",
  raquo: "»",
  sbquo: "‚",
  bdquo: "„",
  middot: "·",
  bull: "•",
  dagger: "†",
  sect: "§",
  para: "¶",
  copy: "©",
  reg: "®",
  trade: "™",
  deg: "°",
  plusmn: "±",
  times: "×",
  divide: "÷",
  frac12: "½",
  euro: "€",
  pound: "£",
  yen: "¥",
  cent: "¢",
  szlig: "ß",
  eacute: "é",
  egrave: "è",
  auml: "ä",
  ouml: "ö",
  uuml: "ü",
  Auml: "Ä",
  Ouml: "Ö",
  Uuml: "Ü",
};

function unescapeEntities(s) {
  return s.replace(/&(#[xX]?[0-9a-fA-F]+|[a-zA-Z][a-zA-Z0-9]{1,9});/g, (whole, name) => {
    if (name[0] === "#") {
      const code =
        name[1] === "x" || name[1] === "X" ? parseInt(name.slice(2), 16) : Number(name.slice(1));
      if (!Number.isFinite(code) || code <= 0 || code > 0x10ffff) return " ";
      try {
        return String.fromCodePoint(code);
      } catch {
        return " ";
      }
    }
    const named = ENTITIES[name] ?? ENTITIES[name.toLowerCase()];
    return named === undefined ? " " : named;
  });
}

function cleanLine(line) {
  return line
    .replace(/^\s{0,3}#{1,6}\s*/, "")
    .replace(/^\s{0,3}>\s?/, "")
    .replace(/^\s*```.*$/, "")
    .replace(/^\s*\[[^\]]+\]:\s*\S+\s*$/, "")
    .replace(/^\s*[\[\]]{1,2}\s*$/, "")
    // A rule line the emphasis pass has already eaten down to two characters.
    .replace(/^[\s_*\-=~|+#]{1,6}$/, "")
    .replace(/^\s*[-*+]\s+/, "· ")
    .replace(/^\s*([-*_])\1{2,}\s*$/, "")
    .replace(/\s+$/, "");
}

// `lines` keeps paragraph breaks for the reader; the list wants one line.
function plain(text, { lines = false } = {}) {
  let s = String(text ?? "").replace(/\r\n?/g, "\n");
  s = s.replace(/<!--[\s\S]*?-->/g, " ");
  // Before tags: an angle autolink is the one thing inside <…> worth keeping.
  s = s.replace(/<((?:https?|mailto):[^>\s]+)>/g, "$1");
  // Entities first, tags second, entities again: `&lt;video …&gt;` is HTML
  // that was escaped twice, and stripping it as text would print the tag.
  s = unescapeEntities(s);
  s = s.replace(/<\/?[a-zA-Z][^>]*>/g, " ");
  s = unescapeEntities(s);
  s = s.replace(/\u00a0/g, " ");
  s = s.replace(INVISIBLE, "");
  s = s.replace(/\\(u[0-9a-fA-F]{4}|x[0-9a-fA-F]{2}|.)/g, (whole, seq) => {
    if (/^u/i.test(seq) || /^x/i.test(seq)) {
      const code = parseInt(seq.slice(1), 16);
      return code > 0 && code <= 0x10ffff ? String.fromCharCode(code) : "";
    }
    // `\n` as two characters is a line an importer could not resolve, not a
    // path; a backslash in `%USERPROFILE%\Desktop` is a backslash.
    if (seq === "n" || seq === "r") return lines ? "\n" : " ";
    if (seq === "t") return " ";
    return /[\\`*_{}\[\]()#+\-.!~>|/]/.test(seq) ? seq : whole;
  });
  // Senders double-escape one more time than they mean to: `\\u00FC` is `ü`.
  if (s.includes("\\")) s = s.replace(/\\(u[0-9a-fA-F]{4})/g, (whole, seq) => {
    const code = parseInt(seq.slice(1), 16);
    return code > 0 && code <= 0x10ffff ? String.fromCharCode(code) : "";
  });
  s = s.replace(/!\[([^\]]*)\]\([^)]*\)/g, "$1");
  s = s.replace(/!?\[([^\]]*)\]\([^)]*\)/g, "$1");
  s = s.replace(/!?\[([^\]]*)\]\[[^\]]*\]/g, "$1");
  // html2markdown nests an image inside a link inside a line break, and the
  // text regex above cannot pair a bracket whose partner is on another line.
  // What is left of such a link is `](url)` — the URL is already gone.
  s = s.replace(/\]\((?:[^()\s]|\([^)]*\)){0,2000}\)/g, "");
  // eBay-style templates bracket a reference id to keep it out of markdown:
  // `[#a08-epuho7evfw#]` is the id, not a link.
  s = s.replace(/\[\s*(#[^\]\n]{1,80}#)\s*\]/g, "$1");
  s = s.replace(/#_(?=#)/g, "# ");
  s = s.replace(/(\*\*|__)([\s\S]+?)\1/g, "$2");
  s = s.replace(/~~([\s\S]+?)~~/g, "$1");
  s = s.replace(/`([^`\n]+)`/g, "$1");
  s = s.replace(/(^|\s)\*([^*\n]+)\*(?=\s|$)/g, "$2");
  s = s.replace(/(^|\s)_([^_\n]+)_(?=\s|$)/g, "$2");
  // Line-level markdown (`###`, `-`, `>`, a rule) is stripped in *both* modes:
  // the list wants one line, but a heading is still a heading, and a separator
  // run that survives the single-line collapse is the one thing that reads as
  // broken markdown.
  s = s
    .split("\n")
    .map(cleanLine)
    .join(lines ? "\n" : " ");
  // An emphasis marker whose partner fell on the other side of a line break,
  // or was never there at all, is punctuation the page should not repeat.
  s = s.replace(/(^|[\s([{·>])(\*{1,3}|_{2,3})(?=\S)/g, "$1");
  s = s.replace(/(\S)(\*{2,3}|_{2,3})(?=[\s.,;:!?)\]}]|$)/g, "$1");
  s = s.replace(/(^|\s)[*_]{2,}(?=\s|$)/g, " ");
  s = s.replace(/^[*+]\s+/gm, "· ");
  if (!lines) return s.replace(/\s+/g, " ").trim();
  return s.replace(/\n{3,}/g, "\n\n").trim();
}

function snippetHTML(text, tokens) {
  const clean = plain(text);
  const marked = esc(clean).replace(/&lt;&lt;/g, "\u0001").replace(/&gt;&gt;/g, "\u0002");
  // ts_headline already decided what matched: keep its choice, add the fuzzy
  // pass only where it found nothing.
  if (marked.includes("\u0001")) {
    return marked.replace(/\u0001(.*?)\u0002/g, "<mark>$1</mark>");
  }
  return markHTML(clean, tokens);
}

function currentTokens() {
  return state.q
    .toLowerCase()
    .split(/[\s,;:]+/)
    .filter((t) => t.length > 1)
    .slice(0, 6);
}

function renderResults() {
  el.results.textContent = "";
  el.count.textContent = state.results.length ? `· ${state.results.length}` : "";
  const tokens = currentTokens();
  const max = Math.max(1, ...state.results.map((r) => r.score));

  if (!state.results.length) {
    const li = document.createElement("li");
    li.className = "empty";
    li.textContent = state.untagged
      ? "every letter on this page carries a tag · page for more, or clear the chip"
      : state.q
        ? "nothing in the sea answers to that"
        : "the archive is quiet";
    el.results.append(li);
    return;
  }

  state.results.forEach((mail, index) => {
    const li = document.createElement("li");
    li.className = `letter${index === state.focus ? " focus" : ""}${index < 3 ? " top" : ""}`;
    li.dataset.index = String(index);
    li.tabIndex = -1;

    const idx = document.createElement("div");
    idx.className = "idx";
    idx.textContent = String(index + 1).padStart(2, "0");
    const check = document.createElement("span");
    check.className = "check";
    check.setAttribute("role", "checkbox");
    check.setAttribute("aria-checked", String(state.selected.has(mail.messageId)));
    check.title = "space marks this letter";
    check.addEventListener("click", (event) => {
      event.stopPropagation();
      toggleSelect(index);
    });
    if (state.selected.has(mail.messageId)) li.dataset.selected = "1";
    if (state.queued.has(mail.messageId)) li.dataset.queued = state.queued.get(mail.messageId);
    li.dataset.box = mail.box;

    const body = document.createElement("div");

    const top = document.createElement("div");
    top.className = "top";
    const gate = state.glyphs[mail.categories[0]];
    if (gate) {
      const mark = document.createElement("span");
      mark.className = "cgate";
      mark.textContent = gate;
      mark.title = mail.categories[0];
      top.append(mark);
    }
    const sender = document.createElement("span");
    sender.className = "sender";
    sender.innerHTML = markHTML(mail.sender, tokens);
    const date = document.createElement("span");
    date.className = "when";
    date.textContent = when(mail.sentAt);
    top.append(sender, date);
    if (mail.box && mail.box !== "inbox") {
      const mark = document.createElement("span");
      mark.className = `boxmark ${mail.box}`;
      const ago = since(mail.boxChangedAt);
      mark.textContent = ago ? `${mail.box} · ${ago}` : mail.box;
      if (mail.boxReason) mark.title = mail.boxReason;
      top.append(mark);
    }

    const subject = document.createElement("div");
    subject.className = "subject";
    subject.innerHTML = markHTML(mail.subject, tokens);

    body.append(top, subject);

    if (mail.snippet) {
      const snippet = document.createElement("p");
      snippet.className = "snippet";
      snippet.innerHTML = snippetHTML(mail.snippet, tokens);
      body.append(snippet);
    }

    if (mail.tags.length) {
      const tags = document.createElement("div");
      tags.className = "tags";
      for (const tag of mail.tags.slice(0, 6)) {
        const span = document.createElement("span");
        const cls = classify(tag, tokens);
        span.className = `tag${cls.some((v) => v > 0) ? " hot" : ""}`;
        span.innerHTML = markHTML(tag, tokens);
        tags.append(span);
      }
      body.append(tags);
    }

    const heat = document.createElement("span");
    heat.className = "heat";
    const bar = document.createElement("i");
    bar.style.transform = `scaleX(${(mail.score / max).toFixed(3)})`;
    heat.append(bar);

    li.append(check, idx, body, heat);
    li.addEventListener("click", () => openReader(mail.id));
    el.results.append(li);
  });
}

/* ------------------------------------------------------------------ */
/* a list of decisions, not one letter at a time                       */
/* ------------------------------------------------------------------ */

const BATCH_LABEL = { archive: "archive", delete: "delete", hermes: "Hermes" };
let batchArmedUntil = 0;
let batchTimer = null;

// The focused row is the fallback target, so a decision never needs a second
// gesture: mark rows with space, or just walk to one and press the letter.
// Decisions are keyed by Message-ID, never by row id: the archive keys on the
// header, and a re-import renumbers the row but not the message.
function targetIds() {
  if (state.selected.size) return [...state.selected];
  // No walk yet means the first row, not nothing: a search then `x` should arm
  // something instead of looking like a dead key.
  const mail = state.results[state.focus] ?? state.results[0];
  return mail?.messageId ? [mail.messageId] : [];
}

function toggleSelect(index) {
  const mail = state.results[index];
  if (!mail?.messageId) return;
  state.focus = index;
  if (state.selected.has(mail.messageId)) state.selected.delete(mail.messageId);
  else state.selected.add(mail.messageId);
  renderResults();
  renderSelection();
  el.results.children[index]?.scrollIntoView({ block: "nearest" });
}

function renderSelection() {
  const n = state.selected.size;
  el.batchState.textContent = n
    ? `${n} marked · a archive · x delete · space clear`
    : "space marks · a archive · x delete";
  el.batchState.classList.toggle("live", n > 0);
}

function resetBatch() {
  batchArmedUntil = 0;
  clearTimeout(batchTimer);
  state.selected.clear();
  renderSelection();
}

// One request per row is honest and idempotent: the endpoint upserts a single
// (message, kind), so a retried batch is the same batch. Concurrency is capped
// because fifty sockets to loopback help nobody.
async function postActions(ids, kind, instruction) {
  const queue = [...ids];
  const done = [];
  const workers = Array.from({ length: Math.min(6, queue.length) }, async () => {
    for (;;) {
      const id = queue.shift();
      if (!id) return;
      try {
        await postJSON(`${API}/atlas-act`, { messageId: id, kind, instruction });
        done.push(id);
      } catch (error) {
        console.error(error);
      }
    }
  });
  await Promise.all(workers);
  return done;
}

async function batch(kind) {
  const ids = targetIds();
  if (!ids.length) return;

  // Deletion is irreversible enough to ask twice — in the list as well as in
  // the reader, and for the whole marked set at once.
  if (kind === "delete") {
    if (Date.now() > batchArmedUntil) {
      batchArmedUntil = Date.now() + 4000;
      el.batchState.textContent = `press x again to queue ${ids.length} for deletion`;
      el.batchState.classList.add("live", "armed");
      clearTimeout(batchTimer);
      batchTimer = setTimeout(() => {
        el.batchState.classList.remove("armed");
        renderSelection();
      }, 4000);
      return;
    }
    batchArmedUntil = 0;
    clearTimeout(batchTimer);
    el.batchState.classList.remove("armed");
  }

  const instruction = kind === "hermes" ? el.instruction.value.trim() : "";
  if (kind === "hermes" && !instruction) {
    revealInstruction();
    return;
  }

  el.batchState.textContent = `queueing ${ids.length}…`;
  el.batchState.classList.add("live");
  const done = await postActions(ids, kind, instruction);
  for (const id of done) state.queued.set(id, kind);
  state.selected.clear();
  renderSelection();
  for (const id of done) leaveWorkingSet(id);
  renderResults();
  el.batchState.textContent = done.length
    ? `${done.length} queued · ${BATCH_LABEL[kind]}`
    : `the archive did not answer`;
  el.batchState.classList.add("live");
}

/* ------------------------------------------------------------------ */
/* taxonomy + chips                                                    */
/* ------------------------------------------------------------------ */

function renderCategories() {
  el.categories.textContent = "";
  const total = state.taxonomy.reduce((sum, c) => sum + (c.mailCount || 0), 0);

  const all = document.createElement("button");
  all.className = `cat${state.cat === "" ? " active" : ""}`;
  all.type = "button";
  all.innerHTML = `<span class="glyph">總</span><span>All gates</span><span class="n">${total}</span>`;
  all.addEventListener("click", () => setCategory(""));
  el.categories.append(all);

  for (const cat of state.taxonomy) {
    const button = document.createElement("button");
    button.type = "button";
    button.className = `cat${state.cat === cat.id ? " active" : ""}`;
    button.title = cat.description;
    const glyph = document.createElement("span");
    glyph.className = "glyph";
    glyph.textContent = cat.glyph;
    const label = document.createElement("span");
    label.textContent = cat.label;
    const n = document.createElement("span");
    n.className = "n";
    n.textContent = String(cat.mailCount ?? 0);
    button.append(glyph, label, n);
    button.addEventListener("click", () => setCategory(cat.id));
    el.categories.append(button);
  }
}

// What the answer is made of, in the rail: tags by how much of the result set
// they claim. Clicking one is the same act as clicking it in the graph.
function renderViewTags() {
  el.viewTags.textContent = "";
  const counts = new Map();
  if (state.results.length) {
    for (const mail of state.results) {
      for (const tag of mail.tags) counts.set(tag, (counts.get(tag) || 0) + 1);
    }
  } else {
    for (const cat of state.taxonomy) {
      for (const tag of cat.tags || []) if (tag.count > 0) counts.set(tag.id, tag.count);
    }
  }
  const list = [...counts.entries()].sort((a, b) => b[1] - a[1]).slice(0, 9);
  if (!list.length) {
    const none = document.createElement("span");
    none.className = "vt empty-tag";
    none.textContent = "nothing placed yet";
    el.viewTags.append(none);
    return;
  }
  for (const [tag, count] of list) {
    const button = document.createElement("button");
    button.type = "button";
    button.className = "vt";
    button.title = `letters tagged ${tag} · hover or focus to light the cluster`;
    button.innerHTML = `${esc(tag)} <span class="n">${count}</span>`;
    button.addEventListener("click", () => {
      el.q.value = tag;
      runSearch({ inhale: true });
    });
    // The rail is the keyboard path into the graph: the same hub the pointer
    // can hover is the one a tab stop can focus.
    button.addEventListener("mouseenter", () => field.focusTag(tag));
    button.addEventListener("focus", () => field.focusTag(tag));
    button.addEventListener("mouseleave", () => field.focusTag(null));
    button.addEventListener("blur", () => field.focusTag(null));
    el.viewTags.append(button);
  }
}

const RECENT_KEY = "atlas.recent";
const RECENT_MAX = 5;

// The last few things asked, kept in the browser: the archive has no opinion
// about what you were looking for an hour ago, and a shortcut that survives a
// reload is worth more than one that only lives in the tab.
function recentQueries() {
  try {
    const raw = JSON.parse(localStorage.getItem(RECENT_KEY) || "[]");
    return Array.isArray(raw) ? raw.filter((item) => typeof item === "string" && item) : [];
  } catch {
    return [];
  }
}

function rememberQuery(q) {
  const next = [q, ...recentQueries().filter((item) => item !== q)].slice(0, RECENT_MAX);
  state.recent = next;
  try {
    localStorage.setItem(RECENT_KEY, JSON.stringify(next));
  } catch {
    /* no storage: the chips still work for this tab */
  }
}

function renderChips() {
  el.chips.textContent = "";

  const label = (text) => {
    const span = document.createElement("span");
    span.className = "label";
    span.textContent = text;
    el.chips.append(span);
  };

  const chip = (text, count, onClick, { gold = false, on = false, title = "" } = {}) => {
    const button = document.createElement("button");
    button.type = "button";
    button.className = `chip${gold ? " gold" : ""}${on ? " on" : ""}`;
    if (title) button.title = title;
    if (on) button.setAttribute("aria-pressed", "true");
    button.innerHTML = `${esc(text)}${count == null ? "" : ` <span class="n">${count}</span>`}`;
    button.addEventListener("click", onClick);
    el.chips.append(button);
  };

  // Triage first: how much of this page the taxonomy never placed. It is a view
  // over rows already fetched — the API pages, so "untagged" can only mean
  // "untagged among these" — and the chip stays visible while it is on so the
  // way back is never the thing that disappeared.
  if (state.rows.length || state.untagged) {
    const loose = state.rows.filter((mail) => !mail.tags.length).length;
    chip(
      state.untagged ? "× untagged" : "untagged",
      state.rows.length && !state.untagged ? loose : null,
      () => {
        state.untagged = !state.untagged;
        renderChips();
        runSearch({ inhale: true });
      },
      {
        on: state.untagged,
        title: state.untagged
          ? "showing only letters with no tag · click to show the whole page"
          : "letters on this page the taxonomy never placed · page for more",
      },
    );
  }

  // With no query there is no suggestion to make: the inbox is the inbox, and a
  // row of "most worn" tags above it is noise in the one view that is not about
  // searching. Recent queries are the exception, because they are yours.
  const suggestions = state.suggestions.filter((s) => s.id !== state.q && s.mailCount > 0).slice(0, 5);
  if (suggestions.length) {
    label("did you mean");
    for (const item of suggestions) {
      chip(
        item.id,
        item.mailCount,
        () => {
          el.q.value = item.id;
          runSearch();
        },
        { gold: true },
      );
    }
  } else if (state.q) {
    const seen = [];
    for (const cat of state.taxonomy) {
      for (const tag of cat.tags || []) if (tag.count > 0) seen.push({ id: tag.id, count: tag.count });
    }
    const list = seen
      .sort((a, b) => b.count - a.count)
      .filter((item) => item.id !== state.q)
      .slice(0, 5);
    if (list.length) {
      label("also in the sea");
      for (const item of list) {
        chip(item.id, item.count, () => {
          el.q.value = item.id;
          runSearch();
        });
      }
    }
  }

  const recent = state.recent.filter((item) => item !== state.q).slice(0, state.q ? 3 : RECENT_MAX);
  if (recent.length) {
    label("recent");
    for (const item of recent) {
      chip(item, null, () => {
        el.q.value = item;
        runSearch({ inhale: true });
      }, { title: `search again for ${item}` });
    }
  }

  if (state.cat) {
    chip(`× ${state.cat}`, null, () => setCategory(""));
  }
}

/* ------------------------------------------------------------------ */
/* saved views + archive analytics                                     */
/* ------------------------------------------------------------------ */

function renderSavedViews() {
  el.savedViewChips.textContent = "";
  for (const view of state.views) {
    const wrap = document.createElement("span");
    wrap.className = `saved-view${state.activeView === view.id ? " on" : ""}`;

    const apply = document.createElement("button");
    apply.type = "button";
    apply.className = "chip gold";
    apply.title = [view.q && `query: ${view.q}`, view.cat && `gate: ${view.cat}`, view.box && `box: ${view.box}`, view.sender && `sender: ${view.sender}`, view.tier && `triage: ${view.tier}`]
      .filter(Boolean)
      .join(" · ");
    apply.textContent = view.name;
    apply.addEventListener("click", () => runSavedView(view));

    const remove = document.createElement("button");
    remove.type = "button";
    remove.className = "saved-view-delete";
    remove.textContent = "×";
    remove.title = `delete saved view ${view.name}`;
    remove.addEventListener("click", async (event) => {
      event.stopPropagation();
      try {
        await deleteJSON(`${API}/atlas-view-delete`, { id: view.id });
        state.views = state.views.filter((item) => item.id !== view.id);
        if (state.activeView === view.id) state.activeView = null;
        renderSavedViews();
      } catch (error) {
        console.error(error);
      }
    });

    wrap.append(apply, remove);
    el.savedViewChips.append(wrap);
  }
}

async function loadSavedViews() {
  try {
    const rows = await getJSON(`${API}/atlas-views?lim=40`);
    state.views = (Array.isArray(rows) ? rows : []).map((view) => ({
      ...view,
      id: Number(view.id),
      q: view.q || "",
      cat: view.cat || "",
      box: view.box || "inbox",
      sender: view.sender || "",
      tier: view.tier || "",
    }));
    renderSavedViews();
  } catch (error) {
    console.error(error);
  }
}

function runSavedView(view) {
  state.activeView = view.id;
  state.untagged = false;
  el.q.value = view.q || "";
  state.cat = view.cat || "";
  renderCategories();
  state.box = view.box || "inbox";
  renderBoxTabs();
  runSearch({ inhale: true });
}

el.saveView.addEventListener("click", async () => {
  const fallback = el.q.value.trim() || state.cat || `${state.box} mail`;
  const name = window.prompt("name this view", fallback);
  if (!name || !name.trim()) return;
  try {
    const rows = await postJSON(`${API}/atlas-view-save`, {
      name: name.trim(),
      q: el.q.value.trim(),
      cat: state.cat,
      box: state.box,
      sender: "",
      tier: "",
      pinned: true,
    });
    const saved = Array.isArray(rows) ? rows[0] : rows;
    if (saved) {
      state.views = [...state.views.filter((view) => view.id !== Number(saved.id)), { ...saved, id: Number(saved.id) }];
      state.views.sort((a, b) => String(a.name).localeCompare(String(b.name)));
      renderSavedViews();
    }
  } catch (error) {
    console.error(error);
  }
});

function metricList(title, rows, labelKey, countKey, emptyText) {
  const items = (Array.isArray(rows) ? rows : []).slice(0, 8);
  const max = Math.max(1, ...items.map((row) => Number(row[countKey] || 0)));
  return `<section class="analytics-section"><h3>${esc(title)}</h3>${
    items.length
      ? items
          .map((row) => {
            const count = Number(row[countKey] || 0);
            const width = Math.max(3, Math.round((count / max) * 100));
            return `<div class="analytics-row"><span class="analytics-label">${esc(row[labelKey] ?? "unknown")}</span><span class="analytics-bar"><i style="width:${width}%"></i></span><b>${count}</b></div>`;
          })
          .join("")
      : `<p class="dim">${esc(emptyText)}</p>`
  }</section>`;
}

function asObject(value) {
  if (!value) return {};
  if (typeof value === "string") {
    try {
      return JSON.parse(value);
    } catch (error) {
      return {};
    }
  }
  return value;
}

function rankedRows(rows, labelKey, countKey, valueText) {
  const items = (Array.isArray(rows) ? rows : []).slice(0, 8);
  const max = Math.max(1, ...items.map((row) => Number(row[countKey] || 0)));
  return items
    .map((row) => {
      const count = Number(row[countKey] || 0);
      const width = Math.max(3, Math.round((count / max) * 100));
      const value = valueText ? valueText(row) : count;
      return `<div class="analytics-row"><span class="analytics-label">${esc(row[labelKey] ?? "unknown")}</span><span class="analytics-bar"><i style="width:${width}%"></i></span><b>${value}</b></div>`;
    })
    .join("");
}

async function loadAnalytics() {
  el.analyticsBody.innerHTML = '<p class="dim">listening…</p>';
  try {
    const rows = await getJSON(`${API}/atlas-analytics?days=90&lim=12`);
    const data = Array.isArray(rows) ? rows[0] : rows;
    const totals = asObject(data.totals);
    const timeline = toArray(data.timeline);
    const recent = timeline.slice(-14);
    const maxDay = Math.max(1, ...recent.map((row) => Number(row.letters || 0)));
    const triageSummary = asObject(data.triageSummary);
    const handling = asObject(data.handling);
    const actionKinds = toArray(data.actionKinds);
    const dealSummary = asObject(data.dealSummary);
    const dealTags = toArray(data.dealTags);
    const dealDomains = toArray(data.dealDomains);
    const careerSummary = asObject(data.careerSummary);
    const careerTags = toArray(data.careerTags);
    const careerAnswered = asObject(data.careerAnswered);
    const coverage = asObject(data.coverage);
    const taggedShare = Number(coverage.letters || 0) > 0
      ? Math.round((Number(coverage.tagged || 0) / Number(coverage.letters || 0)) * 100)
      : 0;
    el.analyticsBody.innerHTML = `
      <div class="analytics-total">
        <span><b>${Number(totals.letters || 0)}</b> letters</span>
        <span><b>${Number(totals.threads || 0)}</b> threads</span>
        <span><b>${Number(totals.attachments || 0)}</b> attachments</span>
        <span><b>${Number(totals.senders || 0)}</b> senders</span>
      </div>
      <section class="analytics-section"><h3>last fourteen days</h3><div class="analytics-days">${recent
        .map((row) => `<span title="${esc(row.day)} · ${Number(row.letters || 0)} letters"><i style="height:${Math.max(4, Math.round((Number(row.letters || 0) / maxDay) * 44))}px"></i></span>`)
        .join("")}</div></section>
      <div class="analytics-grid">
        ${metricList("domains", toArray(data.domains), "domain", "letters", "no domains in this window")}
        ${metricList("tags", toArray(data.tags), "tag", "letters", "no tags in this window")}
        ${metricList("triage", toArray(data.triage), "tier", "verdicts", "no verdicts in this window")}
      </div>
      <section class="analytics-section"><h3>triage & handling</h3>
        <div class="analytics-total">
          <span><b>${Number(triageSummary.open || 0)}</b> open verdicts</span>
          <span><b>${Number(triageSummary.resolved || 0)}</b> resolved</span>
          <span><b>${triageSummary.medianResolveH ?? 0}h</b> median resolve</span>
          <span><b>${triageSummary.oldestOpenH ?? 0}h</b> oldest open</span>
        </div>
        <div class="analytics-total">
          <span><b>${Number(handling.requested || 0)}</b> requests</span>
          <span><b>${Number(handling.done || 0)}</b> done</span>
          <span><b>${Number(handling.dismissed || 0)}</b> dismissed</span>
          <span><b>${Number(handling.pending || 0)}</b> pending</span>
          <span><b>${handling.medianCloseMin ?? 0}m</b> median close</span>
        </div>
        ${actionKinds.length
          ? rankedRows(actionKinds, "kind", "requested", (row) => `${Number(row.done || 0)}✓ ${Number(row.dismissed || 0)}✗ ${Number(row.pending || 0)}…`)
          : '<p class="dim">no actions in this window</p>'}
      </section>
      <div class="analytics-grid">
        <section class="analytics-section"><h3>deals — orders, invoices & marketplaces</h3>
          <div class="analytics-total">
            <span><b>${Number(dealSummary.letters || 0)}</b> letters</span>
            <span><b>${Number(dealSummary.facets || 0)}</b> facets</span>
          </div>
          ${dealTags.length ? rankedRows(dealTags, "tag", "letters") : '<p class="dim">no deal mail in this window</p>'}
          ${dealDomains.length ? rankedRows(dealDomains, "domain", "letters") : ''}
        </section>
        <section class="analytics-section"><h3>job offers — applications, interviews & recruiters</h3>
          <div class="analytics-total">
            <span><b>${Number(careerSummary.applications || 0)}</b> applications</span>
            <span><b>${Number(careerSummary.applicationThreads || 0)}</b> threads</span>
            <span><b>${Number(careerSummary.interviews || 0)}</b> interviews</span>
            <span><b>${Number(careerSummary.recruiters || 0)}</b> recruiters</span>
            <span><b>${Number(careerAnswered.interviewAfterApplication || 0)}</b> threads reached interview</span>
          </div>
          ${careerTags.length ? rankedRows(careerTags, "tag", "letters", (row) => `${Number(row.letters || 0)} · ${Number(row.threads || 0)} threads`) : '<p class="dim">no career mail in this window</p>'}
        </section>
      </div>
      <section class="analytics-section"><h3>search readiness</h3>
        <div class="analytics-total">
          <span><b>${taggedShare}%</b> tagged</span>
          <span><b>${Number(coverage.tagged || 0)}</b> tagged letters</span>
          <span><b>${Number(coverage.untagged || 0)}</b> untagged</span>
          <span><b>${Number(coverage.categories || 0)}/10</b> categories covered</span>
          <span><b>${coverage.lastTaggedAt ? esc(String(coverage.lastTaggedAt).slice(0, 16)) : "—"}</b> last tagger run</span>
        </div>
      </section>
      <div id="appflow-analytics"><p class="dim">reading the pipeline…</p></div>`;
    loadAppflowAnalytics();
  } catch (error) {
    console.error(error);
    el.analyticsBody.innerHTML = '<p class="dim">the archive did not answer</p>';
  }
}

function unpackReport(rows) {
  const row = Array.isArray(rows) ? rows[0] : rows;
  if (!row) return null;
  const out = {};
  for (const key of Object.keys(row)) {
    const value = row[key];
    out[key] = typeof value === "string" && value.startsWith("{") || typeof value === "string" && value.startsWith("[")
      ? JSON.parse(value)
      : value;
  }
  return out;
}

async function loadAppflowAnalytics() {
  const mount = document.getElementById("appflow-analytics");
  if (!mount) return;
  try {
    const rows = await getJSON(`${API}/application-analytics`);
    const report = unpackReport(rows);
    if (!report || !report.funnel) {
      mount.innerHTML = "";
      return;
    }
    const f = report.funnel;
    const timing = report.timing || {};
    const channels = toArray(report.by_channel).filter((c) => Number(c.total) >= 3);
    const maxChan = Math.max(1, ...channels.map((c) => Number(c.total)));
    const langs = toArray(report.by_language);
    mount.innerHTML = `
      <section class="analytics-section"><h3>the job search — what is going right, what is going wrong</h3>
        <div class="analytics-total">
          <span><b>${Number(f.total || 0)}</b> applications</span>
          <span><b>${f.response_rate ?? 0}%</b> answered</span>
          <span><b>${f.interview_rate ?? 0}%</b> interviews</span>
          <span><b>${Number(f.rejected || 0)}</b> rejections</span>
          <span><b>${Number(f.active_no_response || 0)}</b> unanswered</span>
        </div>
        <p class="dim">median first answer ${timing.median_days_to_response ?? "—"} days · mean ${timing.avg_days_to_response ?? "—"} · mean rejection ${timing.avg_days_to_rejection ?? "—"} days</p>
        <h3>by channel</h3>${channels.length
          ? channels
              .map((c) => {
                const width = Math.max(3, Math.round((Number(c.total) / maxChan) * 100));
                return `<div class="analytics-row" title="${Number(c.responses)} answered · ${Number(c.interviews)} interviews · ${Number(c.rejections)} rejections"><span class="analytics-label">${esc(c.channel)}</span><span class="analytics-bar"><i style="width:${width}%"></i></span><b>${c.response_rate}%↩ ${c.interview_rate}%⌘</b></div>`;
              })
              .join("")
          : '<p class="dim">no channel shape yet</p>'}
        ${langs.length ? `<h3>by language</h3>${langs
          .map(
            (l) =>
              `<div class="analytics-row"><span class="analytics-label">${esc(l.language)}</span><span class="analytics-bar"><i style="width:${Math.max(3, Number(l.total) / 2)}%"></i></span><b>${l.response_rate}%↩ ${l.interview_rate}%⌘ ${l.rejection_rate}%✗</b></div>`,
          )
          .join("")}` : ""}
      </section>`;
  } catch (error) {
    console.error(error);
    mount.innerHTML = "";
  }
}

el.analyticsOpen.addEventListener("click", () => {
  el.analytics.showModal();
  loadAnalytics();
});
el.analyticsClose.addEventListener("click", () => el.analytics.close());
el.analytics.addEventListener("click", (event) => {
  if (event.target === el.analytics) el.analytics.close();
});

/* ------------------------------------------------------------------ */
/* search                                                              */
/* ------------------------------------------------------------------ */

let qi = null;
let request = 0;

function searchPoint() {
  const rect = el.form.getBoundingClientRect();
  return { x: rect.left + 42, y: rect.top + rect.height / 2 };
}

async function runSearch({ updateURL = true, inhale = false, append = false } = {}) {
  const q = el.q.value.trim();
  state.q = q;
  if (!append) {
    state.focus = -1;
    state.offset = 0;
    // A selection belongs to the list it was made in. A new answer is a new list.
    state.selected.clear();
    state.queued.clear();
  }

  if (updateURL) {
    const params = new URLSearchParams();
    if (q) params.set("q", q);
    if (state.cat) params.set("cat", state.cat);
    if (state.box !== "inbox") params.set("box", state.box);
    const next = params.toString();
    history.replaceState(null, "", next ? `?${next}` : location.pathname);
  }

  const point = searchPoint();
  if (inhale && qi) qi.inhale(point.x, point.y);
  if (qi) qi.react({ hits: null });

  const started = performance.now();
  el.meta.innerHTML = '<span class="spinner"></span>seeking';
  el.readoutHits.textContent = "—";
  el.readoutMs.textContent = "…";

  const url = state.activeView
    ? `${API}/atlas-view-run?id=${encodeURIComponent(state.activeView)}&off=${state.offset}&lim=${LIMIT}`
    : `${API}/atlas-search?q=${encodeURIComponent(q)}&cat=${encodeURIComponent(
        state.cat,
      )}&box=${encodeURIComponent(state.box)}&off=${state.offset}&lim=${LIMIT}`;

  const mine = ++request;
  try {
    const rows = await getJSON(url);
    if (mine !== request) return;
    const elapsed = Math.round(performance.now() - started);
    const page = (Array.isArray(rows) ? rows : []).map(normalize);
    state.rows = append ? [...state.rows, ...page] : page;
    state.results = state.untagged ? state.rows.filter((mail) => !mail.tags.length) : state.rows;
    state.offset += page.length;
    if (q.length >= 2) rememberQuery(q);
    // A full page means the cap, not the end: the list says so instead of
    // pretending forty-eight is the whole inbox.
    el.more.hidden = page.length < LIMIT;
    el.dot.className = "dot live";
    el.link.textContent = "linked";
    el.meta.textContent = q ? `by likeness · ${elapsed} ms` : `newest · ${elapsed} ms`;
    el.readoutHits.textContent = String(state.results.length);
    el.readoutMs.textContent = String(elapsed);
    document.body.dataset.void = state.results.length ? "0" : q ? "1" : "0";

    const cats = new Set();
    const tags = new Set();
    for (const mail of state.results) {
      for (const c of mail.categories) cats.add(c);
      for (const t of mail.tags) tags.add(t);
    }
    el.graphNote.textContent = `${state.results.length} letters · ${cats.size} gates · ${tags.size} tags`;
    field.setData({ query: q, results: state.results, taxonomy: state.taxonomy });
    if (qi) {
      qi.react({ hits: state.results.length, ms: elapsed });
      // A heartbeat where the answer landed: the field pushes out from the
      // graph's centre, then draws back in behind it.
      const graph = document.getElementById("atlas-graph").getBoundingClientRect();
      const cx = graph.left + graph.width / 2;
      const cy = graph.top + graph.height / 2;
      qi.burst(cx, cy, 15000);
      setTimeout(() => qi.burst(cx, cy, -9000), 190);
    }
  } catch (error) {
    console.error(error);
    if (mine !== request) return;
    state.results = [];
    el.dot.className = "dot down";
    el.link.textContent = "unreachable";
    el.meta.textContent = "the archive did not answer";
    el.readoutHits.textContent = "!";
    el.readoutMs.textContent = "—";
    if (qi) qi.react({ hits: 0 });
  } finally {
    if (mine === request) {
      renderResults();
      renderViewTags();
    }
  }

  if (q.length >= 2) {
    try {
      const suggestions = await getJSON(`${API}/atlas-tags?q=${encodeURIComponent(q)}&lim=7`);
      state.suggestions = Array.isArray(suggestions) ? suggestions : [];
    } catch {
      state.suggestions = [];
    }
  } else {
    state.suggestions = [];
  }
  renderChips();
}

function setCategory(cat) {
  state.activeView = null;
  renderSavedViews();
  state.cat = state.cat === cat ? "" : cat;
  renderCategories();
  runSearch({ inhale: true });
}

/* ------------------------------------------------------------------ */
/* the working set: inbox / queued / handled / all                     */
/* ------------------------------------------------------------------ */

const BOX_TITLE = { inbox: "Inbox", queued: "Queued", done: "Handled", all: "Every letter" };

function renderBoxTabs() {
  for (const tab of el.boxTabs.querySelectorAll("button")) {
    tab.setAttribute("aria-selected", String(tab.dataset.box === state.box));
  }
  el.boxTitle.textContent = BOX_TITLE[state.box] || "Inbox";
}

function setBox(box) {
  if (state.box === box) return;
  state.activeView = null;
  renderSavedViews();
  state.box = box;
  renderBoxTabs();
  runSearch({ inhale: true });
}

function renderCounts() {
  el.inbox.textContent = String(state.counts.inbox ?? 0);
  el.queuedStat.textContent = String(state.counts.queued ?? 0);
  // Coverage is honest, not total: mail no rule claims is searchable but not
  // placed, and the header should say so rather than imply a complete map.
  if (el.tagged) {
    const total = state.total || 0;
    const tagged = Number(state.counts.tagged ?? 0);
    el.tagged.textContent = total ? `${Math.round((tagged / total) * 100)}%` : "—";
    el.tagged.title = total
      ? `${tagged} of ${total} letters carry a tag; the rest are searchable by body only`
      : "";
  }
  // A queue that stopped draining and an empty queue show the same count; the
  // age is the honest signal, so it rides in the tooltip.
  const mins = Number(state.counts.oldestQueuedMin ?? 0);
  el.queuedStat.title =
    state.counts.queued && mins
      ? `oldest decision waiting ${mins >= 60 ? `${Math.round(mins / 60)}h` : `${mins}m`}`
      : "";
}

// A decision takes the letter out of the working set the moment it is asked
// for. The server has already moved its box; this keeps the list honest without
// a round trip, and `queued` is where the letter can be found again.
function leaveWorkingSet(messageId) {
  const mail = state.results.find((m) => m.messageId === messageId);
  if (!mail) return;
  mail.box = "queued";
  // The local move is a real one, so its age starts now instead of showing the
  // previous box's date until the next search.
  mail.boxChangedAt = new Date().toISOString();
  mail.boxReason = "decision queued";
  state.counts.inbox = Math.max(0, (state.counts.inbox ?? 0) - 1);
  state.counts.queued = (state.counts.queued ?? 0) + 1;
  renderCounts();
  if (state.box !== "inbox") return;
  state.results = state.results.filter((m) => m.messageId !== messageId);
  state.focus = Math.min(state.focus, state.results.length - 1);
  renderResults();
  renderViewTags();
}

/* ------------------------------------------------------------------ */
/* reader                                                              */
/* ------------------------------------------------------------------ */

/* ------------------------------------------------------------------ */
/* the three decisions                                                */
/* ------------------------------------------------------------------ */

const ACT_LABEL = { archive: "archive", delete: "queue deletion", hermes: "send to Hermes" };

let armedUntil = 0;
let armTimer = null;

function renderActions() {
  const byKind = new Map(state.reader.actions.map((a) => [a.kind, a]));
  for (const [kind, button] of Object.entries(el.act)) {
    const row = byKind.get(kind);
    button.dataset.status = row ? row.status : "";
    button.querySelector(".act-label").textContent =
      row && row.status === "pending"
        ? `${kind === "hermes" ? "Hermes" : kind} · queued`
        : ACT_LABEL[kind];
  }
  const pending = state.reader.actions.filter((a) => a.status === "pending");
  if (pending.length) {
    el.actState.textContent = pending.map((a) => `${a.kind} queued`).join(" · ");
    el.actState.classList.add("live");
  } else {
    el.actState.textContent = "";
    el.actState.classList.remove("live");
  }
}

function revealInstruction() {
  el.instruct.hidden = false;
  el.instruction.focus();
}

async function act(kind) {
  const { messageId } = state.reader;
  if (!messageId) return;

  // Deletion is a request an agent executes, not a button that fires once: the
  // first press arms it, the second queues it, four seconds to change your mind.
  if (kind === "delete") {
    if (Date.now() > armedUntil) {
      armedUntil = Date.now() + 4000;
      el.act.delete.dataset.armed = "1";
      el.act.delete.querySelector(".act-label").textContent = "press again to queue";
      clearTimeout(armTimer);
      armTimer = setTimeout(() => {
        el.act.delete.dataset.armed = "";
        renderActions();
      }, 4000);
      return;
    }
    armedUntil = 0;
    el.act.delete.dataset.armed = "";
    clearTimeout(armTimer);
  }

  const instruction = kind === "hermes" ? el.instruction.value.trim() : "";
  if (kind === "hermes" && !instruction) {
    revealInstruction();
    return;
  }

  el.actState.textContent = "sending…";
  el.actState.classList.add("live");
  try {
    const rows = await postJSON(`${API}/atlas-act`, { messageId, kind, instruction });
    const row = Array.isArray(rows) ? rows[0] : rows;
    state.reader.actions = [
      ...state.reader.actions.filter((a) => a.kind !== kind),
      {
        kind,
        status: row?.status ?? "pending",
        instruction,
        requestedAt: row?.requestedAt ?? null,
      },
    ];
    if (kind === "hermes") {
      el.instruct.hidden = true;
      el.instruction.value = "";
    }
    renderActions();
    // The reader is about to close on a letter the list no longer holds.
    leaveWorkingSet(messageId);
  } catch (error) {
    console.error(error);
    el.actState.textContent = "the archive did not answer";
    el.actState.classList.remove("live");
  }
}

for (const [kind, button] of Object.entries(el.act)) {
  button.addEventListener("click", () => {
    if (kind === "hermes" && el.instruct.hidden) revealInstruction();
    else act(kind);
  });
}

el.instruct.addEventListener("submit", (event) => {
  event.preventDefault();
  act("hermes");
});

el.instruction.addEventListener("keydown", (event) => {
  if (event.key === "Enter" && (event.metaKey || event.ctrlKey)) {
    event.preventDefault();
    act("hermes");
  }
});

// A stored body is markdown flattened to text, and senders separate paragraphs
// three different ways: a blank line, one sentence per line, or a hard wrap at
// 72. The rule that reads all three — a line ends a paragraph when it ends in
// terminal punctuation or stands alone as a bullet; anything else is a wrapped
// continuation of the line above.
function bodyBlocks(text) {
  const blocks = [];
  let current = "";
  const flush = () => {
    if (current.trim()) blocks.push(current.trim());
    current = "";
  };
  for (const raw of String(text || "").replace(/\r\n?/g, "\n").split("\n")) {
    const line = raw.trim();
    if (!line) {
      flush();
      continue;
    }
    const bullet = /^(?:[>•*\-–—]|\d+[.)])\s/.test(line);
    if (bullet) flush();
    current = current ? `${current} ${line}` : line;
    if (bullet || /[.!?…:;]$/.test(line)) flush();
  }
  flush();
  return blocks;
}

// One <p> per block is the difference between a letter and a scrollbar of prose.
function renderBody(text) {
  el.readerBody.replaceChildren();
  const blocks = bodyBlocks(text).slice(0, 400);
  if (!blocks.length) {
    const empty = document.createElement("p");
    empty.textContent = "(no text body)";
    el.readerBody.append(empty);
    return;
  }
  for (const block of blocks) {
    const p = document.createElement("p");
    p.textContent = block;
    el.readerBody.append(p);
  }
}

// A sender arrives as `Name <addr>` or as a bare address. The address is the
// part that names one correspondent, and it is what the search matches.
function senderNeedle(sender) {
  const text = String(sender ?? "");
  const angled = text.match(/<([^<>\s]+@[^<>\s]+)>/);
  if (angled) return angled[1].toLowerCase();
  const bare = text.match(/[^\s<>",;]+@[^\s<>",;]+\.[^\s<>",;]+/);
  return (bare ? bare[0] : text).trim().toLowerCase();
}

// Two quick filters, both of which are a query: `from this sender` and `this
// tag`. The taxonomy ranks tags against the typed string, so a tag is already a
// search — the page does not need a second parameter to say so.
function filterQuery(needle) {
  const value = String(needle ?? "").trim();
  if (!value) return;
  el.q.value = value;
  runSearch({ inhale: true });
}

function filterBySender(sender) {
  filterQuery(senderNeedle(sender));
}

function filterByTag(tag) {
  filterQuery(tag);
}

async function openReader(id) {
  try {
    const rows = await getJSON(`${API}/atlas-message?id=${encodeURIComponent(id)}`);
    const mail = Array.isArray(rows) ? rows[0] : rows;
    if (!mail) return;
    const tags = toArray(mail.tags);
    state.reader = {
      messageId: mail.messageId,
      actions: toArray(mail.actions),
      sender: mail.sender || "",
      tags,
    };
    armedUntil = 0;
    el.act.delete.dataset.armed = "";
    el.instruct.hidden = true;
    el.instruction.value = "";
    renderActions();
    el.readerKicker.textContent = [
      "letter",
      when(mail.sentAt) || "undated",
      mail.box && mail.box !== "inbox" ? mail.box : "",
    ]
      .filter(Boolean)
      .join(" · ");
    el.readerSubject.textContent = plain(mail.subject) || "(no subject)";
    const trail = toArray(mail.boxHistory);
    el.readerMeta.innerHTML = [
      `<button type="button" class="meta-filter" data-needle="${esc(senderNeedle(mail.sender))}" title="every letter from this sender (f)">from <b>${esc(mail.sender || "unknown")}</b></button>`,
      tags.length
        ? `<span class="rtag">${tags
            .map(
              (t) =>
                `<button type="button" class="meta-filter tag-filter" data-needle="${esc(t)}" title="every letter carrying this tag">#${esc(t)}</button>`,
            )
            .join(" ")}</span>`
        : "",
      mail.attachmentPath ? "<span>attachment</span>" : "",
      trail.length
        ? `<span class="rtrail">${trail
            .slice(-4)
            .map((move) => `${esc(move.box)} ${esc(since(move.at))}`)
            .join(" → ")}</span>`
        : "",
    ]
      .filter(Boolean)
      .join("");
    renderBody(plain(mail.bodyPlain ?? mail.body_plain ?? "", { lines: true }));
    loadThreadTimeline(id, mail.messageId);
    el.reader.showModal();
  } catch (error) {
    console.error(error);
  }
}

async function loadThreadTimeline(id, currentMessageId) {
  el.threadTimeline.hidden = true;
  el.threadTimeline.textContent = "";
  try {
    const rows = await getJSON(`${API}/atlas-thread?id=${encodeURIComponent(id)}&lim=80`);
    const letters = (Array.isArray(rows) ? rows : []).map(normalize);
    if (!letters.length) return;
    const first = rows[0];
    const participants = toArray(first.participants).filter(Boolean);
    el.threadTimeline.innerHTML = [
      `<div class="thread-head"><b>${letters.length}</b> letter${letters.length === 1 ? "" : "s"} in thread · ${participants.length || 1} participant${participants.length === 1 ? "" : "s"}</div>`,
      ...letters.map((mail) => {
        const current = mail.messageId === currentMessageId;
        return `<button type="button" class="thread-letter${current ? " current" : ""}" data-id="${esc(mail.id)}" ${current ? "disabled" : ""}>
          <span class="thread-when">${esc(when(mail.sentAt) || "undated")}</span>
          <span class="thread-sender">${esc(mail.sender || "unknown")}</span>
          <span class="thread-subject">${esc(mail.subject)}</span>
          ${mail.attachmentPath ? '<span class="thread-attachment">attachment</span>' : ""}
        </button>`;
      }),
    ].join("");
    el.threadTimeline.hidden = false;
  } catch (error) {
    console.error(error);
  }
}

el.threadTimeline.addEventListener("click", (event) => {
  const button = event.target.closest("button[data-id]");
  if (!button || button.disabled) return;
  openReader(button.dataset.id);
});

document.getElementById("reader-close").addEventListener("click", () => el.reader.close());
el.reader.addEventListener("click", (event) => {
  if (event.target === el.reader) el.reader.close();
});

// The sender and the tags in the reader are filters: closing the letter is not a
// loss, because the query that replaces it names the same correspondent.
el.readerMeta.addEventListener("click", (event) => {
  const target = event.target.closest("button[data-needle]");
  if (!target) return;
  event.preventDefault();
  el.reader.close();
  filterQuery(target.dataset.needle);
});

/* ------------------------------------------------------------------ */
/* keyboard + boot                                                     */
/* ------------------------------------------------------------------ */

el.form.addEventListener("submit", (event) => {
  event.preventDefault();
  runSearch({ inhale: true });
});

el.q.addEventListener(
  "input",
  debounce(() => {
    state.activeView = null;
    renderSavedViews();
    const point = searchPoint();
    if (qi) qi.caret(point.x, point.y);
    runSearch();
  }, 150),
);

document.addEventListener("keydown", (event) => {
  const typing = document.activeElement === el.q;

  // Inside the reader the letter keys are the decisions. Esc is left to the
  // dialog, which closes natively.
  if (el.reader.open) {
    if (document.activeElement === el.instruction) return;
    if (event.key === "f") {
      event.preventDefault();
      el.reader.close();
      filterBySender(state.reader.sender);
      return;
    }
    const kind = event.key === "a" ? "archive" : event.key === "x" ? "delete" : event.key === "h" ? "hermes" : null;
    if (kind) {
      event.preventDefault();
      if (kind === "hermes" && el.instruct.hidden) revealInstruction();
      else act(kind);
    }
    return;
  }

  if (event.key === "/" && !typing) {
    event.preventDefault();
    el.q.focus();
    el.q.select();
    return;
  }
  // `H` (shift-h) is the mailbox-wide command, `h` in the reader is the same
  // instruction scoped to one letter.
  if (event.key === "H" && !typing) {
    event.preventDefault();
    openCommand();
    return;
  }
  // `S` opens the sources drawer before any result exists: "who writes to me" is
  // the question you have with an empty search box, not after one.
  if (event.key === "S" && !typing) {
    event.preventDefault();
    openSources();
    return;
  }
  // Esc also disarms a half-pressed `x`, not just the marks: an armed bar that
  // survives the key that clears everything reads as a stuck state.
  if (event.key === "Escape" && (state.selected.size || Date.now() <= batchArmedUntil)) {
    resetBatch();
    renderResults();
    return;
  }
  if (event.key === "Escape" && typing) {
    el.q.value = "";
    runSearch({ inhale: true });
    el.q.blur();
    return;
  }
  if (!state.results.length) return;

  // Quick filters from the row you walked to: `f` asks who else wrote, `t` asks
  // what else carries its first tag. Neither needs the reader.
  const focusedMail = state.results[state.focus >= 0 ? state.focus : 0];
  if (event.key === "f" && !typing && focusedMail) {
    event.preventDefault();
    filterBySender(focusedMail.senderRaw || focusedMail.sender);
    return;
  }
  if (event.key === "t" && !typing && focusedMail?.tags?.length) {
    event.preventDefault();
    filterByTag(focusedMail.tags[0]);
    return;
  }
  if ((event.key === "Home" || event.key === "End") && !typing) {
    event.preventDefault();
    state.focus = event.key === "Home" ? 0 : state.results.length - 1;
    renderResults();
    return;
  }

  // The list is a workspace, not just an index: space marks, `a` archives,
  // `x` queues deletion (twice), and the marked set is what they apply to.
  if (event.key === " " && !typing) {
    event.preventDefault();
    toggleSelect(state.focus >= 0 ? state.focus : 0);
    return;
  }
  if ((event.key === "a" || event.key === "x") && !typing) {
    event.preventDefault();
    batch(event.key === "a" ? "archive" : "delete");
    return;
  }

  if (event.key === "ArrowDown" || (event.key === "j" && !typing)) {
    event.preventDefault();
    state.focus = Math.min(state.focus + 1, state.results.length - 1);
    renderResults();
    el.results.children[state.focus]?.scrollIntoView({ block: "nearest" });
    return;
  }
  if (event.key === "ArrowUp" || (event.key === "k" && !typing)) {
    event.preventDefault();
    state.focus = Math.max(state.focus - 1, 0);
    renderResults();
    el.results.children[state.focus]?.scrollIntoView({ block: "nearest" });
    return;
  }

  // Enter opens the focused letter even with the caret still in the search box
  // — but only while that box still holds the query the list was built from, so
  // Enter after typing a new word searches instead of opening a stale result.
  const focused = state.focus >= 0 && (!typing || el.q.value.trim() === state.q);
  if (event.key === "Enter" && focused) {
    event.preventDefault();
    openReader(state.results[state.focus].id);
  }
});

/* ------------------------------------------------------------------ */
/* the controls: boxes, the action bar, one command for Hermes         */
/* ------------------------------------------------------------------ */

el.more.addEventListener("click", () => runSearch({ append: true, updateURL: false }));

el.boxTabs.addEventListener("click", (event) => {
  const tab = event.target.closest("button[data-box]");
  if (tab) setBox(tab.dataset.box);
});

// Folding the field is a preference, not a route: it survives a reload and a
// search, and it is the difference between a decoration and a usable list on a
// small machine.
const workspace = document.querySelector(".workspace");
const fieldFold = document.getElementById("field-fold");

function setField(folded) {
  workspace.dataset.field = folded ? "folded" : "open";
  fieldFold.textContent = folded ? "unfold" : "fold";
  try {
    localStorage.setItem("atlas.field", folded ? "folded" : "open");
  } catch {
    /* a private window still folds */
  }
  if (!folded) requestAnimationFrame(() => field.resize());
}

fieldFold.addEventListener("click", () => {
  setField(workspace.dataset.field !== "folded");
});

for (const button of el.actionBar.querySelectorAll(".ab-actions button")) {
  button.addEventListener("click", () => {
    if (button.dataset.kind === "clear") {
      resetBatch();
      renderResults();
      return;
    }
    batch(button.dataset.kind);
  });
}

/* ------------------------------------------------------------------ */
/* sources — who writes, by domain                                     */
/* ------------------------------------------------------------------ */

// The rail answers "what is in this answer"; this answers "who keeps sending
// it". Volume alone would rank one noisy CI bot above a bank, so `untagged` sits
// beside it and can become the sort: mail the taxonomy never placed is mail a
// person still has to decide about.
let sources = [];
let sourcesSort = "volume";

function renderSources() {
  el.sourcesList.textContent = "";
  const rows = [...sources].sort((a, b) =>
    sourcesSort === "untagged"
      ? b.untagged - a.untagged || b.letters - a.letters
      : b.letters - a.letters
  );
  if (!rows.length) {
    const none = document.createElement("li");
    none.className = "src empty";
    none.textContent = el.sourcesQ.value ? "no domain matches" : "no senders yet";
    el.sourcesList.append(none);
    return;
  }
  const top = rows[0].letters || 1;
  for (const row of rows) {
    const item = document.createElement("li");
    item.className = "src";
    const button = document.createElement("button");
    button.type = "button";
    button.className = "src-row";
    button.title = `${row.letters} letters from ${row.domain} — search them`;

    const domain = document.createElement("span");
    domain.className = "src-domain";
    domain.textContent = row.domain;

    // The bar is the share of the busiest shore, not of the whole archive: a
    // mailbox's head is always one sender, and a bar scaled to 3500 letters
    // would draw every other row as a hairline.
    const bar = document.createElement("span");
    bar.className = "src-bar";
    bar.style.setProperty("--w", `${Math.max(2, Math.round((row.letters / top) * 100))}%`);

    const counts = document.createElement("span");
    counts.className = "src-counts";
    counts.innerHTML = `<b>${row.letters}</b>${row.untagged ? `<i class="untagged" title="letters the taxonomy never placed">${row.untagged} untagged</i>` : ""}`;

    const when = document.createElement("span");
    when.className = "src-when mono-xs";
    when.textContent = since(row.newest);

    button.append(domain, bar, counts, when);
    button.addEventListener("click", () => {
      el.sources.close();
      el.q.value = row.domain;
      runSearch({ inhale: true });
    });
    item.append(button);
    el.sourcesList.append(item);
  }
}

async function loadSources() {
  el.sourcesList.textContent = "";
  const note = document.createElement("li");
  note.className = "src loading";
  note.textContent = "listening…";
  el.sourcesList.append(note);
  try {
    const rows = await getJSON(
      `${API}/atlas-senders?lim=40&q=${encodeURIComponent(el.sourcesQ.value.trim())}`
    );
    sources = toArray(rows);
    const untagged = sources.reduce((sum, row) => sum + (row.untagged || 0), 0);
    const letters = sources.reduce((sum, row) => sum + (row.letters || 0), 0);
    el.sourcesFoot.textContent = `${sources.length} domains · ${letters} letters · ${untagged} untagged`;
    renderSources();
  } catch (error) {
    console.error(error);
    el.sourcesList.textContent = "";
    const failed = document.createElement("li");
    failed.className = "src empty";
    failed.textContent = "the archive did not answer";
    el.sourcesList.append(failed);
    el.sourcesFoot.textContent = "";
  }
}

function openSources() {
  el.sources.showModal();
  el.sourcesQ.focus();
  loadSources();
}

el.sourcesOpen.addEventListener("click", openSources);
el.sourcesClose.addEventListener("click", () => el.sources.close());
el.sourcesSort.addEventListener("click", () => {
  sourcesSort = sourcesSort === "volume" ? "untagged" : "volume";
  el.sourcesSort.textContent = `sort: ${sourcesSort}`;
  el.sourcesSort.setAttribute("aria-pressed", String(sourcesSort === "untagged"));
  renderSources();
});
el.sourcesQ.addEventListener("input", debounce(loadSources, 220));

function openCommand() {
  el.commandState.textContent = "";
  el.commandState.classList.remove("live");
  el.command.showModal();
  el.commandText.focus();
}

el.hermesOpen.addEventListener("click", openCommand);
el.commandClose.addEventListener("click", () => el.command.close());

// The instruction is a sentence, so Enter is a newline; queueing is ⌘↵ (or the
// button), the same gesture as the per-letter instruction box.
el.commandText.addEventListener("keydown", (event) => {
  if ((event.metaKey || event.ctrlKey) && event.key === "Enter") {
    event.preventDefault();
    el.commandForm.requestSubmit();
  }
});

el.commandForm.addEventListener("submit", async (event) => {
  event.preventDefault();
  const instruction = el.commandText.value.trim();
  if (!instruction) {
    el.commandText.focus();
    return;
  }
  el.commandState.textContent = "queueing…";
  el.commandState.classList.add("live");
  try {
    await postJSON(`${API}/atlas-command`, { instruction });
    el.commandText.value = "";
    el.commandState.textContent = "";
    el.commandState.classList.remove("live");
    el.command.close();
    state.counts.commands = (state.counts.commands ?? 0) + 1;
    el.batchState.textContent = `${state.counts.commands} command${state.counts.commands === 1 ? "" : "s"} waiting for Hermes`;
    el.batchState.classList.add("live");
  } catch (error) {
    console.error(error);
    el.commandState.textContent = "the archive did not answer";
    el.commandState.classList.remove("live");
  }
});

field.onOpen(openReader);
field.onTag((tag) => {
  el.q.value = tag;
  runSearch({ inhale: true });
});
field.onCategory((cat) => setCategory(cat));
// Clicking the query node is the way back to the whole sea: the node that names
// the search is the node that clears it.
field.onClear(() => {
  el.q.value = "";
  runSearch({ inhale: true });
});

(async function boot() {
  qi = await startQiField(document.getElementById("qi-field"));
  document.addEventListener("click", (event) => {
    if (event.target.closest("a, button, input")) return;
    qi.burst(event.clientX, event.clientY, 11000);
  });

  const params = new URLSearchParams(location.search);
  state.cat = params.get("cat") || "";
  state.box = params.get("box") || "inbox";
  el.q.value = params.get("q") || "";

  try {
    const [taxonomy, stats] = await Promise.all([
      getJSON(`${API}/atlas-taxonomy`),
      getJSON(`${API}/atlas-stats`),
    ]);
    state.taxonomy = (Array.isArray(taxonomy) ? taxonomy : []).map((c) => ({
      ...c,
      tags: toArray(c.tags),
      mailCount: Number(c.mailCount || 0),
    }));
    for (const cat of state.taxonomy) state.glyphs[cat.id] = cat.glyph;
    // The graph labels draw gate glyphs on a canvas, which has no fallback
    // chain to lean on: wait for the subset before the first frame.
    try {
      await document.fonts.load('12px "Atlas Han"');
    } catch {
      /* the CSS fallback still renders */
    }
    const headline = Array.isArray(stats) ? stats[0] : stats;
    state.total = Number(headline?.letters || 0);
    el.letters.textContent = String(state.total);
    state.counts.inbox = Number(headline?.inbox ?? 0);
    state.counts.queued = Number(headline?.queued ?? 0);
    state.counts.commands = Number(headline?.commands ?? 0);
    state.counts.tagged = Number(headline?.tagged ?? 0);
    state.counts.oldestQueuedMin = Number(headline?.oldest_queued_min ?? 0);
    renderCounts();
    renderBoxTabs();
    renderSelection();
    if (state.total) {
      el.hint.textContent = `${state.counts.inbox} in · ${state.counts.queued} queued · ↑↓ walk · ↵ read · f sender · t tag`;
    }
    el.dot.className = "dot live";
    el.link.textContent = "linked";
    renderCategories();
    state.recent = recentQueries();
    renderChips();
    loadSavedViews();
    try {
      if (localStorage.getItem("atlas.field") === "folded") setField(true);
    } catch {
      /* no storage: the field stays open */
    }
    field.resize();
  } catch (error) {
    console.error(error);
    el.dot.className = "dot down";
    el.link.textContent = "unreachable";
  }

  await runSearch({ updateURL: false, inhale: true });
})();
