// SPDX-License-Identifier: MPL-2.0
// The labelling page. Every text of a dump goes in as text, never as HTML.
"use strict";

const $ = (id) => document.getElementById(id);
const el = (tag, props = {}, ...children) => {
  const node = Object.assign(document.createElement(tag), props);
  node.append(...children);
  return node;
};

const ROLES = [["main", "фильм или серия"], ["part", "часть (cd1, cd2)"], ["extra", "дополнение"],
  ["sample", "сэмпл"], ["sidecar", "субтитры, картинки"], ["ignore", "мусор"], ["unknown", "не опознать"]];
const EXTRAS = ["trailer", "teaser", "featurette", "behind_the_scenes", "deleted_scene", "interview",
  "short", "scene", "opening", "ending", "menu", "preview", "other"];
const TYPES = [["regular", "обычная"], ["special", "спешл"], ["credit", "опенинг, эндинг"],
  ["trailer", "трейлер"], ["parody", "пародия"], ["other", "другое"], ["recap", "рекап"]];
const KINDS = [["movie", "фильм"], ["show", "сериал"], ["anime", "аниме"]];
const ANIME = ["tv", "ova", "ona", "movie", "special", "music_video"];
const EDITIONS = ["", "theatrical", "directors_cut", "extended", "unrated", "uncut", "remastered",
  "imax", "special_edition", "final_cut", "other"];
const IDS = [["tmdb", "TMDB"], ["anidb", "AniDB"], ["tvdb", "TVDB"], ["imdb", "IMDb"]];
const CATS = ["Абсолютная нумерация аниме", "Сезон как отдельный тайтл", "Нумерация «внутри куска»",
  "Спешлы, OVA, ONA, рекапы, NCOP/NCED", "Ромадзи, английское и японское название", "Релиз-группа и хэш",
  "Кириллица и русские релизы", "Нет года, ремейки, одноимённые", "Несколько серий в файле",
  "Дополнения, трейлеры, сэмплы", "Ежедневные шоу", "Структура диска", "Разбитые файлы",
  "Цифры в названии", "Общая папка-свалка", "Порядок «DVD, эфир, абсолютный»", "Фильмы аниме-франшиз"];
const SIDECAR = /\.(srt|ass|ssa|sub|idx|sup|vtt|nfo|jpe?g|png|webp)$/i;

let state = null;
let current = null; // {id, works, rows}

const api = async (path, body) => {
  const answer = await fetch(path, body && {
    method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body),
  });
  const data = await answer.json();
  if (!answer.ok) throw new Error(data.error);
  return data;
};

const select = (options, value, onchange) => {
  const node = el("select");
  for (const o of options) {
    const [v, name] = Array.isArray(o) ? o : [o, o || "—"];
    node.append(el("option", { value: v, textContent: name }));
  }
  node.value = value ?? "";
  node.onchange = () => onchange(node.value);
  return node;
};
const input = (value, oninput, props = {}) => {
  const node = el("input", { value: value ?? "", ...props });
  node.oninput = () => oninput(node.value.trim());
  return node;
};

// "5", "5-7" and "5, 7" to numbers.
const numbers = (text) => (text || "").split(",").flatMap((part) => {
  const range = part.trim().match(/^(\d+)(?:\s*-\s*(\d+))?$/);
  if (!range) return [];
  const from = +range[1], to = +(range[2] ?? range[1]);
  return Array.from({ length: Math.min(Math.max(to - from + 1, 0), 200) }, (_, i) => from + i);
});

function rowsOf(files) {
  const rows = new Map();
  for (const f of files) {
    const disc = f.path.match(/^(.+)\/(BDMV|VIDEO_TS)\//i);
    const path = disc ? disc[1] : f.path;
    if (rows.has(path)) {
      rows.get(path).count++;
      continue;
    }
    rows.set(path, {
      path, count: 1, file: f, unit: disc ? disc[2].toLowerCase() : "file",
      role: disc ? "main" : SIDECAR.test(path) ? "sidecar" : /(^|[\W_])sample([\W_]|$)/i.test(path) ? "sample" : "main",
      work: "", type: "regular", eps: {}, season: {}, date: "", part: "", extra: "trailer", edition: "",
      checked: false,
    });
  }
  return [...rows.values()];
}

// A saved record back into the form.
function restore(rows, saved) {
  const byPath = new Map(rows.map((r) => [r.path, r]));
  for (const label of saved.labels.files) {
    const row = byPath.get(label.path);
    if (!row) continue;
    row.role = label.role;
    row.work = label.work ?? "";
    row.part = label.part ?? "";
    row.extra = label.extra_type ?? row.extra;
    row.edition = label.edition ?? "";
    if (label.parse) row.parse = label.parse;
    const eps = label.episodes ?? [];
    if (eps.length) row.type = eps[0].type;
    row.date = eps.map((e) => e.air_date).filter(Boolean).join(", ");
    for (const scheme of ["tmdb", "tvdb_aired", "tvdb_dvd", "anidb", "tvdb_absolute"]) {
      const all = eps.map((e) => e.numbering?.[scheme]).filter((n) => n !== undefined);
      if (!all.length) continue;
      row.eps[scheme] = all.map((n) => n.episode ?? n.number ?? n).join(", ");
      row.season[scheme] = all[0].season ?? "";
      if (scheme === "anidb") row.anidbType = all[0].type;
    }
  }
}

function episodesOf(row, work) {
  const list = {};
  for (const scheme of Object.keys(row.eps)) list[scheme] = numbers(row.eps[scheme]);
  const dates = row.date.split(",").map((d) => d.trim()).filter(Boolean);
  const n = Math.max(dates.length, ...Object.values(list).map((l) => l.length), 0);
  return Array.from({ length: n }, (_, i) => {
    const numbering = {};
    for (const [scheme, l] of Object.entries(list)) {
      if (l[i] === undefined || (scheme === "anidb" && work?.kind !== "anime")) continue;
      if (scheme === "anidb") numbering.anidb = { type: row.type === "recap" ? row.anidbType ?? "special" : row.type, number: l[i] };
      else if (scheme === "tvdb_absolute") numbering[scheme] = l[i];
      else numbering[scheme] = { season: +(row.season[scheme] || 0), episode: l[i] };
    }
    const ep = { type: row.type };
    if (Object.keys(numbering).length) ep.numbering = numbering;
    if (dates[i]) ep.air_date = dates[i];
    return ep;
  });
}

function labels() {
  const works = current.works.map((w, i) => {
    const ids = {};
    for (const [name] of IDS) {
      if (w.ids[name]) ids[name] = name === "anidb" ? +w.ids[name] : w.ids[name];
    }
    const out = { ...w.rest, ref: `w${i + 1}`, kind: w.kind, title: w.title, ids: { ...w.otherIds, ...ids } };
    if (w.kind === "anime") out.anime_type = w.anime;
    if (w.year) out.year = +w.year;
    return out;
  });
  const files = current.rows.map((r) => {
    const out = { path: r.path, role: r.role };
    if (r.unit !== "file") out.unit = r.unit;
    const work = works.find((w) => w.ref === r.work);
    if (work && !["ignore", "unknown"].includes(r.role)) out.work = r.work;
    if (r.role === "part") out.part = +r.part;
    if (r.role === "extra") out.extra_type = r.extra;
    if (r.edition) out.edition = r.edition;
    if (["main", "part", "extra"].includes(r.role)) {
      const eps = episodesOf(r, work);
      if (eps.length) out.episodes = eps;
    }
    const parse = r.parse ?? current.parses[r.path];
    if ($("parse-checked").checked && parse && Object.keys(parse).length && r.role !== "sidecar") out.parse = parse;
    return out;
  });
  return { works, files };
}

function drawWorks() {
  const refs = [["", "—"], ...current.works.map((w, i) => [`w${i + 1}`, w.title || `работа ${i + 1}`])];
  $("works").replaceChildren(...current.works.map((w, i) => {
    const field = (name, node) => el("label", {}, name, node);
    const q = encodeURIComponent(w.title);
    const link = (name, href) => el("a", { href, target: "_blank", rel: "noreferrer noopener", textContent: name });
    return el("div", { className: "work" },
      field("Название", input(w.title, (v) => { w.title = v; }, { className: "title", onchange: drawAll })),
      field("Год", input(w.year, (v) => { w.year = v; }, { className: "year", inputMode: "numeric" })),
      field("Вид", select(KINDS, w.kind, (v) => { w.kind = v; drawAll(); })),
      ...(w.kind === "anime" ? [field("Тип", select(ANIME, w.anime, (v) => { w.anime = v; }))] : []),
      ...IDS.map(([id, name]) => field(name, input(w.ids[id], (v) => { w.ids[id] = v; },
        { placeholder: { tmdb: w.kind === "movie" ? "movie:27205" : "tv:1399", anidb: "4563", tvdb: "series:81797", imdb: "tt0133093" }[id] }))),
      el("span", {}, "Искать: ",
        link("TMDB", `https://www.themoviedb.org/search?query=${q}`), " ",
        link("AniDB", `https://anidb.net/anime/?adb.search=${q}&do.search=1`), " ",
        link("TVDB", `https://thetvdb.com/search?query=${q}`)),
      el("button", {
        type: "button", textContent: "Убрать", onclick: () => {
          current.works.splice(i, 1);
          for (const r of current.rows) {
            const n = +r.work.slice(1);
            if (n === i + 1) r.work = "";
            else if (n > i + 1) r.work = `w${n - 1}`;
          }
          drawAll();
        },
      }));
  }));
  $("bulk-work").replaceChildren(...refs.map(([v, name]) => el("option", { value: v, textContent: name })));
  if (refs.length > 1) $("bulk-work").value = "w1";
  return refs;
}

const techOf = (f) => [
  f.duration_ms && `${Math.round(f.duration_ms / 60000)} мин`,
  f.video?.width && `${f.video.width}×${f.video.height}`,
  f.audio_langs?.length && `звук ${f.audio_langs.join(", ")}`,
  f.sub_langs?.length && `субтитры ${f.sub_langs.join(", ")}`,
  ...Object.entries(f.embedded_tags ?? {}).map(([k, v]) => `${k}: ${v}`),
].filter(Boolean).join(" · ");
const parseOf = (p) => p && Object.entries(p).map(([k, v]) => `${k}: ${Array.isArray(v) ? v.join(", ") : v}`).join(" · ");

function drawFiles(refs) {
  const schemes = [["tmdb", "TMDB"], ...(current.works.some((w) => w.kind === "anime") ? [["anidb", "AniDB"]] : []),
    ...($("tvdb").checked ? [["tvdb_aired", "TVDB эфир"], ["tvdb_dvd", "TVDB DVD"], ["tvdb_absolute", "TVDB сквозной"]] : [])];
  const all = el("input", { type: "checkbox", ariaLabel: "Отметить все", checked: current.rows.every((r) => r.checked) });
  all.onchange = () => { current.rows.forEach((r) => { r.checked = all.checked; }); drawAll(); };
  const head = el("tr", {}, el("th", {}, all),
    ...["Файл", "Роль", "Работа", "Серия"].map((t) => el("th", { textContent: t })),
    ...schemes.map(([, name]) => el("th", { textContent: name })), el("th", { textContent: "Дата эфира" }),
    el("th", { textContent: "Издание" }));
  const body = current.rows.map((r) => {
    const box = el("input", { type: "checkbox", checked: r.checked, ariaLabel: "Отметить" });
    box.onchange = () => { r.checked = box.checked; };
    const parse = r.parse ?? current.parses[r.path];
    const parseLine = el("small", { textContent: parseOf(parse) ? `Из имени: ${parseOf(parse)}` : "" });
    const edit = el("button", { type: "button", textContent: "Исправить разбор" });
    edit.onclick = () => {
      const area = el("textarea", { value: JSON.stringify(parse ?? {}, null, 1), rows: 8, cols: 48, ariaLabel: "Разбор имени" });
      area.onchange = () => {
        try {
          r.parse = JSON.parse(area.value);
          area.setCustomValidity("");
          drawAll();
        } catch (e) {
          area.setCustomValidity(`Не JSON: ${e.message}`);
          area.reportValidity();
        }
      };
      edit.replaceWith(area);
      area.focus();
    };
    const role = el("td", {}, select(ROLES, r.role, (v) => { r.role = v; drawAll(); }));
    if (r.role === "part") role.append(input(r.part, (v) => { r.part = v; }, { className: "short", placeholder: "№", ariaLabel: "Номер части" }));
    if (r.role === "extra") role.append(select(EXTRAS, r.extra, (v) => { r.extra = v; }));
    const plays = ["main", "part", "extra"].includes(r.role);
    return el("tr", {}, el("td", {}, box),
      el("td", { className: "path" }, r.path + (r.count > 1 ? ` (файлов: ${r.count})` : ""),
        el("small", { textContent: techOf(r.file) }), parseLine, ...(r.role === "sidecar" ? [] : [edit])),
      role,
      el("td", {}, select(refs, r.work, (v) => { r.work = v; })),
      el("td", {}, ...(plays ? [select(TYPES, r.type, (v) => { r.type = v; })] : [])),
      ...schemes.map(([s, name]) => el("td", {}, ...(plays ? [
        ...(["anidb", "tvdb_absolute"].includes(s) ? [] : [input(r.season[s], (v) => { r.season[s] = v; },
          { className: "short", placeholder: "сезон", ariaLabel: `${name}: сезон` })]),
        input(r.eps[s], (v) => { r.eps[s] = v; }, { className: "short", placeholder: "серия", ariaLabel: `${name}: серия` })] : []))),
      el("td", {}, ...(plays ? [input(r.date, (v) => { r.date = v; }, { placeholder: "2024-01-31", className: "short", ariaLabel: "Дата эфира" })] : [])),
      el("td", {}, ...(plays ? [select(EDITIONS, r.edition, (v) => { r.edition = v; })] : [])));
  });
  $("files").replaceChildren(el("thead", {}, head), el("tbody", {}, ...body));
}

const drawAll = () => drawFiles(drawWorks());

function drawList() {
  const done = state.cases.filter((c) => c.status).length;
  $("progress").textContent = `Готово ${done} из ${state.cases.length}, разметчик ${state.annotator}`;
  const want = $("filter").value;
  const shown = state.cases.filter((c) => want === "all" || (want === "todo" ? !c.status || c.id === current?.id : c.status === want));
  const names = { verified: "проверено", draft: "черновик", disputed: "спорный" };
  // A big dump has thousands of folders: the next ones are enough.
  $("cases").replaceChildren(...shown.slice(0, 200).map((c) => {
    const button = el("button", { type: "button", onclick: () => open(c.id) }, c.name,
      el("small", { textContent: `файлов: ${c.files}${c.status ? `, ${names[c.status]}` : ""}` }));
    if (c.id === current?.id) button.setAttribute("aria-current", "true");
    return el("li", {}, button);
  }));
}

async function open(id) {
  const data = await api(`/api/case?id=${encodeURIComponent(id)}`);
  const saved = data.saved;
  current = { id, parses: data.parses, rows: rowsOf(data.files), works: [] };
  if (saved) {
    current.works = saved.labels.works.map(({ ref, kind, title, year, anime_type: anime, ids, ...rest }) => ({
      kind, title, year: year ?? "", anime: anime ?? "tv", ids: { ...ids }, rest,
      otherIds: Object.fromEntries(Object.entries(ids).filter(([k]) => !IDS.some(([n]) => n === k))),
    }));
    restore(current.rows, saved);
  } else {
    const first = current.rows.map((r) => data.parses[r.path]).find((p) => p?.title);
    addWork(first?.title ?? "", first?.year ?? "");
    current.rows.forEach((r) => { r.work = "w1"; });
  }
  $("name").textContent = state.cases.find((c) => c.id === id).name;
  $("notes").value = saved?.review.notes ?? "";
  $("parse-checked").checked = !!saved?.labels.files.some((f) => f.parse);
  $("problems").replaceChildren();
  $("bulk-season").value = ""; // of the previous series
  $("bulk-shift").value = "0";
  $("cats").replaceChildren(...CATS.map((name, i) => el("label", {},
    el("input", { type: "checkbox", value: `A${i + 1}`, checked: !!saved?.categories.includes(`A${i + 1}`) }), ` A${i + 1} ${name}`)));
  document.querySelector("main").hidden = false;
  document.querySelector("main").scrollTop = 0;
  drawAll();
  drawList();
}

function addWork(title = "", year = "") {
  current.works.push({ kind: "movie", title, year, anime: "tv", ids: {}, otherIds: {}, rest: {} });
}

async function save(status) {
  const categories = [...$("cats").querySelectorAll(":checked")].map((c) => c.value);
  const problems = (list) => $("problems").replaceChildren(...list.map((t) => el("li", { textContent: t })));
  if (!categories.length) {
    problems(["Отметьте, чем труден случай: хотя бы один пункт."]);
    return;
  }
  let result;
  try {
    result = await api("/api/case", { id: current.id, status, categories, labels: labels(), notes: $("notes").value.trim() });
  } catch (e) {
    problems([`Не сохранено: ${e.message}`]);
    return;
  }
  problems(result.saved ? result.problems : ["Не сохранено:", ...result.problems]);
  if (!result.saved) return;
  const at = state.cases.findIndex((c) => c.id === current.id);
  state.cases[at].status = status;
  const next = [...state.cases.slice(at + 1), ...state.cases.slice(0, at)].find((c) => !c.status);
  if (status === "verified" && next) await open(next.id);
  else drawList();
}

$("add-work").onclick = () => { addWork(); drawAll(); };
$("filter").onchange = drawList;
$("tvdb").onchange = drawAll;
$("bulk-role").replaceChildren(...ROLES.map(([v, name]) => el("option", { value: v, textContent: name })));
$("bulk-apply").onclick = () => {
  for (const r of current.rows.filter((r) => r.checked)) {
    r.role = $("bulk-role").value;
    r.work = $("bulk-work").value;
  }
  drawAll();
};
$("bulk-numbers").onclick = () => {
  const scheme = $("bulk-scheme").value, season = $("bulk-season").value.trim(), shift = +$("bulk-shift").value || 0;
  for (const r of current.rows.filter((r) => r.checked)) {
    const p = r.parse ?? current.parses[r.path];
    const read = p?.episodes ?? p?.absolute;
    if (!read) continue;
    r.eps[scheme] = read.map((n) => n + shift).filter((n) => Number.isInteger(n) && n >= 0).join(", ");
    r.season[scheme] = season || (p.season ?? 1);
  }
  drawAll();
};
for (const b of document.querySelectorAll("[data-status]")) b.onclick = () => save(b.dataset.status);

(async () => {
  state = await api("/api/state");
  const first = state.cases.find((c) => !c.status) ?? state.cases[0];
  if (first) await open(first.id);
  else drawList();
})();
