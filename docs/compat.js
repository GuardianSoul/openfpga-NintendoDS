// SPDX-License-Identifier: MIT
// The game list on compatibility.html: players' votes (worker/vote.js), the
// "Game report" issues (.github/ISSUE_TEMPLATE/compatibility.yml) and the
// maintainer's tests in compatibility.json, grouped into one entry per game
// and region. It follows the PlayStation core's game list.
//
// A new vote or report below Playable must say what goes wrong: the kinds of
// problem, where in the game it happens and what you see or hear. A new report
// that doesn't is listed but doesn't set the game's status; votes and reports
// from before the rule keep counting.
//
// games.tsv (No-Intro names and game codes) gives each game code its game,
// so reports with differently spelled names but one code merge. A report
// without a code is matched by its name and region. The same list drives
// the search that starts a new report. tools/compat_page/test_compat_page.py
// covers the grouping.
(function (exports) {
  'use strict';

  const REPO = 'GuardianSoul/openfpga-NintendoDS';
  const LABEL = 'compatibility';
  // Reports with these labels, or closed as not planned, are left off the list.
  const HIDDEN = new Set(['invalid', 'duplicate', 'spam']);
  // Best first.
  const STATUSES = ['Playable', 'Minor issues', 'Major issues', 'Boots', "Doesn't boot"];
  const REGIONS = ['USA', 'Europe', 'Japan', 'Other'];
  // What goes wrong: [id, the issue form's option, short label]. A report may tick
  // several; GitHub joins them with ", ", so the options have no commas.
  const KINDS = [
    ['graphics', 'Graphics glitches or lines', 'Graphics'],
    ['slowdown', 'Slowdown or low frame rate', 'Slowdown'],
    ['audio', 'Sound or music', 'Sound'],
    ['crash', 'Crash or freeze', 'Crash or freeze'],
    ['save', 'Saving or loading a save', 'Saves'],
    ['controls', 'Controls or touch', 'Controls'],
    ['boot', "Doesn't start (black or white screen)", "Doesn't start"],
    ['other', 'Something else', 'Other'],
    ['none', 'Nothing: it plays fine', 'Plays fine'],
  ];
  // What a vote with each status must say (the vote service checks the same).
  const EXPLAINED = { 'Minor issues': ['kinds', 'scene', 'text'], 'Major issues': ['kinds', 'scene', 'text'],
                      "Doesn't boot": ['kinds', 'scene', 'text'], 'Boots': ['scene', 'text'] };
  const MIN_TEXT = 10;

  // What a vote's problem ({ kinds, scene, text }) with this status still has to say, or ''.
  function missing(status, problem) {
    const need = EXPLAINED[status] || [], p = problem || {};
    if (need.includes('kinds') && !(p.kinds || []).filter((k) => k !== 'none').length) return 'Pick what goes wrong.';
    if (need.includes('scene') && !String(p.scene || '').trim()) return 'Say where in the game it happens.';
    if (need.includes('text') && String(p.text || '').trim().length < MIN_TEXT) return 'Say what you see or hear.';
    return '';
  }
  const FIELDS = { 'Game': 'game', 'Game code': 'code', 'Region': 'region', 'Status': 'status',
                   'Core version': 'version', 'What kind of problem': 'kinds', 'Where in the game': 'where',
                   'What goes wrong': 'notes', 'Notes': 'notes', 'Core settings you changed': 'settings' };
  const PLACES = /\b(USA|Europe|Japan|Asia|Australia|Canada|Korea|Taiwan|China|Brazil|Russia|Scandinavia|Germany|France|Italy|Spain|Netherlands|Sweden|Portugal|Denmark|Norway|Finland|Belgium|Austria|Switzerland|Greece|Poland|UK|World)\b/;
  const ROMAN = { ii: 2, iii: 3, iv: 4, v: 5, vi: 6, vii: 7, viii: 8, ix: 9, x: 10 };

  // "### Label\n\nvalue" sections, as GitHub writes an issue form's answers.
  function parseBody(body) {
    const out = {};
    const parts = String(body || '').replace(/\r\n/g, '\n').split(/^### +(.+?) *$/m);
    for (let i = 1; i + 1 < parts.length; i += 2) {
      const key = FIELDS[parts[i].trim()];
      const value = parts[i + 1].trim();
      if (key) out[key] = value === '_No response_' ? '' : value;
    }
    return out;
  }

  // "NTR-CPUE-USA", "cpue" or "CPUE" → "CPUE". Only a code alone, or in its label form, counts.
  function normalCode(text) {
    const t = String(text || '').trim().toUpperCase();
    const m = /^(?:(?:NTR|TWL)[\s-]*)?([A-Z0-9]{4})(?:[\s-]+[A-Z]{3})?$/.exec(t) || /\b(?:NTR|TWL)-([A-Z0-9]{4})\b/.exec(t);
    return m && /[A-Z]/.test(m[1]) ? m[1] : '';
  }

  // The last letter of a game code is the region it was sold in.
  function regionOfCode(code) {
    const c = String(code || '').slice(3, 4);
    if (!c) return '';
    if ('EO'.includes(c)) return 'USA';
    if (c === 'J') return 'Japan';
    if ('PDFHISXYZVWL'.includes(c)) return 'Europe';
    return 'Other';
  }

  function normalStatus(text) {
    const t = String(text || '').toLowerCase().replace(/’/g, "'");
    if (t.startsWith("doesn't") || t.startsWith('does not')) return "Doesn't boot";
    return STATUSES.find((s) => t.startsWith(s.toLowerCase())) || '';
  }

  function normalRegion(text) {
    const t = String(text || '').trim();
    return REGIONS.includes(t) ? t : '';
  }

  // The form's ticked options ("Graphics glitches or lines, Sound or music"), or kind ids, as ids.
  function normalKinds(text) {
    const list = Array.isArray(text) ? text : String(text || '').split(/[,\n]+/);
    const ids = [];
    for (const item of list) {
      const t = String(item).trim().toLowerCase().replace(/’/g, "'");
      if (!t) continue;
      const kind = KINDS.find(([id, label, short]) => [id, label.toLowerCase(), short.toLowerCase()].includes(t));
      if (kind && !ids.includes(kind[0])) ids.push(kind[0]);
    }
    return ids;
  }

  const kindLabel = (id) => (KINDS.find((k) => k[0] === id) || [id, id, id])[2];

  // The game's name without region, language and revision tags.
  function baseName(name) {
    return String(name || '').replace(/\s*\(([^)]*)\)/g, (all, tag) =>
      PLACES.test(tag) || /^rev\s*\w+$|^v\d[\d.]*$|^(?:nds|ds)i enhanced$/i.test(tag.trim())
        || /^[A-Z][a-z](?:,[A-Z][a-z])*$/.test(tag.trim()) ? '' : all)
      .replace(/\s+/g, ' ').trim().replace(/^(.+?), The( - .+)?$/, (all, head, rest) => `The ${head}${rest || ''}`);
  }

  // Lower-case words, with accents, punctuation and Roman numerals evened out.
  function words(name) {
    return String(name || '').normalize('NFKD').replace(/[̀-ͯ]/g, '').toLowerCase()
      .replace(/&/g, ' and ').replace(/'/g, '').split(/[^a-z0-9]+/).filter(Boolean)
      .map((w) => (w in ROMAN ? String(ROMAN[w]) : w));
  }

  // Same key for "The World Ends with You" and "World Ends with You, The".
  function nameKey(name) {
    const w = words(baseName(name));
    if (w[0] === 'the') w.shift();
    else if (w[w.length - 1] === 'the') w.pop();
    return w.join('');
  }

  // Sorts "0.5.10" after "0.5.3"; no number sorts first.
  function versionKey(text) {
    const m = /\d+(?:\.\d+)*/.exec(String(text || ''));
    return m ? m[0].split('.').map(Number) : [];
  }

  function compareVersions(a, b) {
    const x = versionKey(a), y = versionKey(b);
    for (let i = 0; i < Math.max(x.length, y.length); i++) {
      const d = (x[i] || 0) - (y[i] || 0);
      if (d) return d;
    }
    return 0;
  }

  // games.tsv: "code<TAB>region<TAB>No-Intro name" lines; # starts a comment.
  function loadGames(text) {
    const bySerial = new Map(), byKey = new Map(), byName = new Map();
    for (const line of String(text || '').split('\n')) {
      if (!line || line[0] === '#') continue;
      const [code, region, full] = line.split('\t');
      if (!full) continue;
      const name = baseName(full), key = `${nameKey(name)}|${region}`;
      // A code listed in several regions belongs to the one its last letter names.
      const old = bySerial.get(code);
      if (!old || (old.region !== regionOfCode(code) && region === regionOfCode(code))) bySerial.set(code, { name, region, key });
      if (!byKey.has(key)) byKey.set(key, { name, region, key, serials: [], words: words(name) });
      if (!byName.has(nameKey(name))) byName.set(nameKey(name), name);
      const game = byKey.get(key);
      if (!game.serials.includes(code)) game.serials.push(code);
    }
    return { bySerial, byKey, byName };
  }

  const MINOR = /\b(demo|kiosk|trial|preview|beta|proto|taikenban)\b/i;

  // Games whose name has every typed word (or the start of it), best match first.
  function search(games, query, region, limit = 20) {
    const typed = words(query);
    if (!typed.length || !games) return [];
    const code = normalCode(query);
    const found = [];
    for (const game of games.byKey.values()) {
      if (region && game.region !== region) continue;
      if (code && game.serials.includes(code)) { found.push({ game, score: -1 }); continue; }
      if (!typed.every((t) => game.words.some((w) => w.startsWith(t)))) continue;
      const score = (game.words[0].startsWith(typed[0]) ? 0 : 2)
        + (typed.every((t, i) => game.words[i] === t) ? 0 : 1) + (MINOR.test(game.name) ? 4 : 0);
      found.push({ game, score });
    }
    return found.sort((a, b) => a.score - b.score || a.game.name.length - b.game.name.length
      || a.game.name.localeCompare(b.game.name)).slice(0, limit).map((f) => f.game);
  }

  // The listed game a report belongs to, if the list knows it.
  function lookup(games, report) {
    if (!games) return null;
    if (report.serial && games.bySerial.has(report.serial)) {
      const hit = games.bySerial.get(report.serial);
      // The code names the game; the reporter's region picks among its releases.
      return games.byKey.get(`${hit.key.split('|')[0]}|${report.region}`) || games.byKey.get(hit.key);
    }
    const key = nameKey(report.game);
    if (!key || !report.region) return null;
    const exact = games.byKey.get(`${key}|${report.region}`);
    if (exact) return exact;
    // A shortened name ("Pokemon Platinum") is used only when it fits one game.
    const typed = words(baseName(report.game));
    const starts = [...games.byKey.values()].filter((g) => g.region === report.region && !MINOR.test(g.name)
      && typed.every((t) => g.words.includes(t)));
    return starts.length === 1 ? starts[0] : null;
  }

  // A new report below Playable says what goes wrong: a kind of problem, where it
  // happens and what you see or hear ("Boots": how far and what was seen); the
  // issue form requires it. Reports from before the form asked for these keep
  // counting, like the votes from before.
  function explicit(report, legacy) {
    if (legacy || report.status === 'Playable' || !report.status) return true;
    const p = report.problems[0] || { kinds: [] };
    return !missing(report.status, { ...p, scene: p.where });
  }

  function fromIssue(issue) {
    if (issue.pull_request) return null;
    if (issue.state_reason === 'not_planned') return null;
    const labels = (issue.labels || []).map((l) => String(typeof l === 'string' ? l : l.name).toLowerCase());
    if (labels.some((l) => HIDDEN.has(l))) return null;
    // Players vote on reports with 👍 and 👎; one that more people reject than back is left off.
    const up = Number(issue.reactions?.['+1']) || 0, down = Number(issue.reactions?.['-1']) || 0;
    if (down >= 2 && down > up) return null;
    const f = parseBody(issue.body);
    const titleGame = String(issue.title || '').replace(/^\s*\[(?:compatibility|problem|report)\]\s*/i, '').trim();
    const serial = normalCode(f.code) || normalCode(titleGame.match(/\b(?:NTR|TWL)-[A-Z0-9]{4}\b/i)?.[0]);
    const report = {
      game: baseName(f.game || titleGame).slice(0, 120), serial,
      region: normalRegion(f.region) || regionOfCode(serial),
      status: normalStatus(f.status), version: (f.version || '').trim().slice(0, 20),
      problems: [{ kinds: normalKinds(f.kinds), where: (f.where || '').trim().slice(0, 200), text: (f.notes || '').slice(0, 2000) }],
      settings: (f.settings || '').trim().slice(0, 200),
      date: (issue.created_at || '').slice(0, 10), at: Date.parse(issue.created_at || '') || 0, number: Number(issue.number) || 0,
      url: /^https:\/\/github\.com\//.test(issue.html_url || '') ? issue.html_url : '',
      author: String(issue.user?.login || '').toLowerCase(), votes: 1 + Math.max(0, up - down),
      resolved: issue.state === 'closed',   // fixed: listed, but no longer sets the status
    };
    report.vague = !explicit(report, !('kinds' in f));
    return report.game || report.serial ? report : null;
  }

  // compatibility.json: { game, code, region, status, version, tested, date, problems: [{ kinds, where, text }] }
  function fromSeed(entry) {
    const serial = normalCode(entry.code);
    return {
      game: baseName(entry.game), serial, region: normalRegion(entry.region) || regionOfCode(serial),
      status: normalStatus(entry.status), version: entry.version || '', rank: entry.version || '',
      problems: (entry.problems || []).map((p) => ({ kinds: normalKinds(p.kinds), where: p.where || '', text: p.text || '' })),
      date: entry.date || '', tested: entry.tested || 'Maintainer test',
    };
  }

  function group(reports, games) {
    const parent = new Map();
    const find = (k) => { while (parent.get(k) !== k) { parent.set(k, parent.get(parent.get(k))); k = parent.get(k); } return k; };
    const add = (k) => { if (!parent.has(k)) parent.set(k, k); return k; };
    const union = (a, b) => { const x = find(add(a)), y = find(add(b)); if (x !== y) parent.set(y, x); };
    const known = new Map();
    for (const r of reports) {
      const game = lookup(games, r);
      if (game) { known.set(r, game); if (!r.region) r.region = game.region; }
    }
    const keysOf = (r) => {
      const keys = [];
      if (known.has(r)) keys.push('g:' + known.get(r).key);
      else if (r.serial) keys.push(`s:${r.serial}|${r.region}`);
      if (nameKey(r.game)) keys.push(`n:${nameKey(r.game)}|${r.region}`);
      return keys.length ? keys : ['r:' + reports.indexOf(r)];
    };
    for (const r of reports) {
      const keys = keysOf(r);
      add(keys[0]);
      for (const k of keys.slice(1)) union(keys[0], k);
    }
    // A report without a region joins the game's only regional entry.
    const regions = new Map();
    for (const r of reports) {
      const n = nameKey(known.get(r)?.name || r.game);
      if (!r.region || !n) continue;
      if (!regions.has(n)) regions.set(n, new Set());
      regions.get(n).add(find(keysOf(r)[0]));
    }
    for (const r of reports) {
      const n = nameKey(r.game);
      if (r.region || !n || !regions.has(n)) continue;
      const roots = new Set([...regions.get(n)].map(find));
      if (roots.size === 1) union([...roots][0], keysOf(r)[0]);
    }

    const groups = new Map();
    for (const r of reports) {
      const root = find(keysOf(r)[0]);
      if (!groups.has(root)) groups.set(root, []);
      groups.get(root).push(r);
    }
    return [...groups.values()].map((list) => entryOf(list, known, games));
  }

  function entryOf(reports, known, games) {
    reports = reports.slice().sort((a, b) => compareVersions(b.rank, a.rank) || b.date.localeCompare(a.date)
      || (b.number || 0) - (a.number || 0));
    // One report per GitHub account and game: its newest.
    const authors = new Set();
    reports = reports.filter((r) => !r.author || (!authors.has(r.author) && authors.add(r.author)));
    const game = reports.map((r) => known.get(r)).find(Boolean);
    const names = new Map();
    for (const r of reports) if (r.game) names.set(r.game, (names.get(r.game) || 0) + 1);
    // The listed name, else the most used one; ties go to a capitalised one, then the newest report.
    const capitalised = (n) => (n !== n.toLowerCase() ? 1 : 0);
    const used = [...names.entries()].sort((a, b) => b[1] - a[1] || capitalised(b[0]) - capitalised(a[0]))[0]?.[0]
      || reports[0].serial;
    const name = game?.name || games?.byName.get(nameKey(used)) || used;
    const region = reports.find((r) => r.region)?.region || '';
    const serials = [...new Set([...reports.map((r) => r.serial), ...(game?.serials || [])].filter(Boolean))].sort();
    const key = game?.key || (region && nameKey(name) ? `${nameKey(name)}|${region}` : '');
    return { key, game, name, region, serials, reports, sortName: name.replace(/^the\s+/i, '').toLowerCase() };
  }

  // An entry's status: the most votes on the newest released version anyone
  // voted or reported on; older versions' votes and reports don't count. Each
  // vote counts once, each report once plus its net 👍. A tie goes to the
  // status voted or reported most recently (latest: the vote service's newest
  // vote time per game and version), and if that can't tell, to the worse status. Votes and reports below Playable
  // that don't say what goes wrong don't count (the vote service leaves such
  // votes out). votes: { "<key>|<version>": { status: n } }.
  // only: a core version; the status on that version alone ("" if nobody rated it there).
  // kinds: the kinds of problem the counted reports on that version name.
  function decide(entry, votes, released, only = '', latest = {}) {
    const known = released ? new Set(released) : null;
    const versions = Object.keys(votes || {}).filter((k) => entry.key && k.startsWith(entry.key + '|'))
      .map((k) => k.slice(entry.key.length + 1)).filter((v) => !known || known.has(v));
    const rated = entry.reports.filter((r) => r.status && !r.resolved && !r.vague);
    const all = [...versions, ...rated.map((r) => r.rank)].filter((v) => !only || (v && !compareVersions(v, only)));
    const newest = all.sort((a, b) => compareVersions(b, a))[0] ?? '';
    const tally = {}, when = {};
    const voted = Number((latest || {})[`${entry.key}|${newest}`]) || 0;
    for (const [status, n] of Object.entries((votes || {})[`${entry.key}|${newest}`] || {})) {
      if (!STATUSES.includes(status) || !(Number(n) > 0)) continue;
      tally[status] = (tally[status] || 0) + Number(n);
      when[status] = Math.max(when[status] || 0, voted);
    }
    const current = rated.filter((r) => !compareVersions(r.rank, newest) && (!only || all.length));
    for (const r of current) {
      tally[r.status] = (tally[r.status] || 0) + (r.votes || 1);
      when[r.status] = Math.max(when[r.status] || 0, r.at || Date.parse(r.date) || 0);
    }
    const status = Object.entries(tally).filter(([, n]) => n > 0)
      .sort((a, b) => b[1] - a[1] || when[b[0]] - when[a[0]] || STATUSES.indexOf(b[0]) - STATUSES.indexOf(a[0]))[0]?.[0] || '';
    // A game rated Playable shows no problem kinds, though a report on that version named some.
    const kinds = status === 'Playable' ? [] : sortKinds(current.filter((r) => r.status !== 'Playable').flatMap((r) => r.problems.flatMap((p) => p.kinds)));
    return Object.assign(entry, { status, version: all.length ? newest : '', tally, kinds });
  }

  const sortKinds = (list) => [...new Set(list)].filter((k) => k !== 'none')
    .sort((a, b) => KINDS.findIndex((k) => k[0] === a) - KINDS.findIndex((k) => k[0] === b));

  // All report issues, a page of 100 at a time.
  async function fetchIssues(fetchImpl = fetch, repo = REPO) {
    const issues = [];
    for (let page = 1; page <= 20; page++) {
      const url = `https://api.github.com/repos/${repo}/issues?labels=${LABEL}&state=all&per_page=100&page=${page}`;
      const response = await fetchImpl(url, { headers: { Accept: 'application/vnd.github+json' } });
      if (!response.ok) {
        const limited = response.status === 403 || response.status === 429;
        throw new Error(limited ? 'GitHub is limiting requests from this network for now' : `GitHub answered ${response.status}`);
      }
      const batch = await response.json();
      issues.push(...batch);
      if (batch.length < 100) break;
    }
    return issues;
  }

  // Released core versions, newest first ("0.5.4"). The vote service's list
  // comes first, so the page offers what the service accepts; if it can't
  // answer, GitHub's releases, and when GitHub answers those with [] for
  // signed-out visitors, the version tags.
  async function fetchVersions(fetchImpl = fetch, repo = REPO, base = VOTES) {
    if (base) {
      try {
        const response = await fetchImpl(`${base}/versions`);
        const listed = response.ok ? (await response.json()).versions : null;
        if (Array.isArray(listed) && listed.length) return listed.map(String).sort((a, b) => compareVersions(b, a));
      } catch (e) { /* GitHub below */ }
    }
    const get = async (path) => {
      const response = await fetchImpl(`https://api.github.com/repos/${repo}/${path}?per_page=30`,
                                       { headers: { Accept: 'application/vnd.github+json' } });
      if (!response.ok) throw new Error(`GitHub answered ${response.status}`);
      return response.json();
    };
    let tags = (await get('releases')).filter((r) => !r.draft && !r.prerelease).map((r) => r.tag_name);
    if (!tags.length) tags = (await get('tags')).map((t) => t.name).filter((n) => /^v\d+(\.\d+)*$/i.test(n));
    if (!tags.length) throw new Error('GitHub listed no releases');
    return tags.map((t) => String(t).replace(/^v/i, '')).sort((a, b) => compareVersions(b, a));
  }

  // released: the published core versions. A report naming any other version
  // is listed but ranks below them, so a made-up "9.9" can't set a status; the
  // maintainer's tests of a test build count once that version is released.
  // only: rate every game on that core version alone.
  // votes: the vote service's counts; a game nobody reported yet gets an entry
  // from its votes, if the game list knows it.
  // latest: the vote service's newest vote time per game and version, for ties.
  function build(issues, seeds, games, released, votes, only = '', latest = {}) {
    const known = released ? new Set(released) : null;
    const ranked = (r) => ({ ...r, rank: !known || known.has(r.version.replace(/^v/i, '')) ? r.version : '' });
    const reports = [...(seeds || []).map(fromSeed), ...(issues || []).map(fromIssue).filter(Boolean)].map(ranked);
    let entries = group(reports, games);
    const keys = new Set(entries.map((e) => e.key));
    for (const k of Object.keys(votes || {})) {
      const key = k.split('|').slice(0, 2).join('|'), game = games?.byKey.get(key);
      if (!game || keys.has(key)) continue;
      keys.add(key);
      entries.push(entryFor(game));
    }
    // A game listed in only one region takes that region.
    entries.forEach((e, i) => {
      if (e.region || !games) return;
      const n = nameKey(e.name), only = REGIONS.map((r) => games.byKey.get(`${n}|${r}`)).filter(Boolean);
      if (only.length !== 1 || keys.has(only[0].key)) return;
      keys.add(only[0].key);
      entries[i] = { ...entryFor(only[0]), reports: e.reports };
    });
    // An entry without a region gives way to the same game's regional entries:
    // its reports move into each of them as older reports.
    const regional = new Map();
    for (const e of entries) if (e.region) {
      const n = nameKey(e.name);
      if (!regional.has(n)) regional.set(n, []);
      regional.get(n).push(e);
    }
    entries = entries.filter((e) => {
      const targets = !e.region && regional.get(nameKey(e.name));
      if (!targets) return true;
      for (const t of targets) t.reports = [...t.reports, ...e.reports].sort((a, b) => compareVersions(b.rank, a.rank));
      return false;
    });
    return entries.map((e) => decide(e, votes, released, only, latest))
      .sort((a, b) => a.sortName.localeCompare(b.sortName) || a.region.localeCompare(b.region));
  }

  // An empty entry for a listed game.
  function entryFor(game) {
    return { key: game.key, game, name: game.name, region: game.region, serials: game.serials.slice().sort(),
             reports: [], sortName: game.name.replace(/^the\s+/i, '').toLowerCase() };
  }

  // The vote service (worker/vote.js); empty hides voting.
  const VOTES = 'https://nintendo-ds-game-list.guardiansoul.workers.dev';

  async function fetchVotes(fetchImpl = fetch, base = VOTES) {
    // no-cache: the browser asks again each load, so a reload shows a vote just cast.
    const response = await fetchImpl(`${base}/votes`, { cache: 'no-cache' });
    if (!response.ok) throw new Error(`the vote service answered ${response.status}`);
    return response.json();
  }

  // When each game last got a vote: { "<key>|<version>": ms }. {} if the service can't tell.
  async function fetchLatest(fetchImpl = fetch, base = VOTES) {
    const response = await fetchImpl(`${base}/latest`, { cache: 'no-cache' });
    return response.ok ? response.json() : {};
  }

  // Players' notes: { "<key>|<version>": [{ status, place, kinds, scene, text, at }] }, newest first.
  async function fetchNotes(fetchImpl = fetch, base = VOTES) {
    const response = await fetchImpl(`${base}/notes`, { cache: 'no-cache' });
    return response.ok ? response.json() : {};
  }

  async function fetchMyNotes(fetchImpl = fetch, base = VOTES) {
    const response = await fetchImpl(`${base}/mynotes`, { cache: 'no-store' });
    return response.ok ? response.json() : {};
  }

  async function fetchMine(fetchImpl = fetch, base = VOTES) {
    const response = await fetchImpl(`${base}/mine`, { cache: 'no-store' });
    return response.ok ? response.json() : {};
  }

  // note: { place: "handheld", "dock" or "both"; kinds; scene; text }; all empty removes it.
  async function sendNote(game, version, note, fetchImpl = fetch, base = VOTES) {
    const response = await fetchImpl(`${base}/note`, {
      method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ game, version, ...note }),
    });
    if (!response.ok) throw new Error((await response.json().catch(() => ({}))).error || `the vote service answered ${response.status}`);
  }

  // status "" withdraws the vote. Below Playable, problem ({ kinds, scene, text, place }) says what goes wrong.
  async function sendVote(game, version, status, problem, fetchImpl = fetch, base = VOTES) {
    const response = await fetchImpl(`${base}/vote`, {
      method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ game, version, status, problem }),
    });
    if (!response.ok) throw new Error((await response.json().catch(() => ({}))).error || `the vote service answered ${response.status}`);
  }

  // The GitHub form, filled in with what is known about the game.
  function reportUrl(game, version, repo = REPO) {
    const q = new URLSearchParams({ template: 'compatibility.yml' });
    if (version) q.set('version', version);
    if (game) {
      q.set('title', `[Report] ${game.name}${game.region ? ` (${game.region})` : ''}`);
      q.set('game', game.name);
      if (game.serials?.length === 1) q.set('code', game.serials[0]);
      if (game.region) q.set('region', game.region);
    }
    return `https://github.com/${repo}/issues/new?${q}`;
  }

  Object.assign(exports, { REPO, STATUSES, REGIONS, KINDS, parseBody, normalCode, regionOfCode, normalStatus,
                           normalKinds, kindLabel, baseName, nameKey, compareVersions, loadGames, search, lookup,
                           fromIssue, fromSeed, group, build, decide, entryFor, fetchIssues, fetchVersions, reportUrl,
                           EXPLAINED, missing, sortKinds, VOTES, fetchVotes, fetchLatest, fetchMine, sendVote, fetchNotes,
                           fetchMyNotes, sendNote });
})(typeof module === 'object' && module.exports ? module.exports : (globalThis.Compat = {}));
