// The demo's world, all fictional: Tidy, a team notes app, its inbox of ~25 tickets, its git repo and its agents.
// Usage: node demo/fixtures/make.mjs <dir>   (DEMO_LANG=en: the English version of the content, French by default)
// Writes <dir>/inbox.db (the engine's own schema, from notion.mjs), <dir>/origin.git and <dir>/repo (the repo agents get
// worktrees of), <dir>/wt, <dir>/browser, <dir>/images (Tidy's screenshots, rendered locally) and <dir>/script.json (the
// scripted agents, ENGINE_DEMO). Nothing here comes from a real inbox, and nothing leaves the machine.
import { execFileSync } from "node:child_process";
import { cpSync, existsSync, mkdirSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { openDb } from "../../notion.mjs";
import { createMemories } from "../../engine/memory.mjs";

const here = dirname(fileURLToPath(import.meta.url));
const dir = process.argv[2];
if (!dir) { console.error("usage: node demo/fixtures/make.mjs <dir>"); process.exit(2); }
const lang = process.env.DEMO_LANG === "en" ? "en" : "fr";
const t = (fr, en) => (lang === "en" ? en : fr);
for (const f of ["inbox.db", "inbox.db-wal", "inbox.db-shm", "wt", "browser", "repo", "origin.git", "engine.json"]) rmSync(join(dir, f), { recursive: true, force: true });
mkdirSync(join(dir, "wt"), { recursive: true });
mkdirSync(join(dir, "browser"), { recursive: true });

// The repo: a small TypeScript app, pushed to a local bare "origin" (worktrees start from origin/main).
const git = (cwd, ...args) => execFileSync("git", ["-C", cwd, ...args], { stdio: ["ignore", "pipe", "pipe"],
  env: { ...process.env, GIT_AUTHOR_NAME: "Tidy", GIT_AUTHOR_EMAIL: "dev@tidy.example", GIT_COMMITTER_NAME: "Tidy", GIT_COMMITTER_EMAIL: "dev@tidy.example" } });
execFileSync("git", ["init", "-q", "--bare", "-b", "main", join(dir, "origin.git")]);
cpSync(join(here, "repo"), join(dir, "repo"), { recursive: true });
// Its tests are kept as *.test.ts.fixture here, out of the root `node --test`.
for (const f of ["src/export/csv.test.ts", "src/search/index.test.ts"]) renameSync(join(dir, "repo", `${f}.fixture`), join(dir, "repo", f));
git(join(dir, "repo"), "init", "-q", "-b", "main");
git(join(dir, "repo"), "add", "-A");
git(join(dir, "repo"), "commit", "-q", "-m", "Tidy 2.4");
git(join(dir, "repo"), "remote", "add", "origin", join(dir, "origin.git"));
git(join(dir, "repo"), "push", "-q", "origin", "main");

const db = openDb(join(dir, "inbox.db"));
const now = Date.now();
const iso = (minAgo) => new Date(now - minAgo * 60_000).toISOString();

// People: the user and their team, first names only.
const people = { alex: "Alex", lea: "Léa", hugo: "Hugo", ines: "Inès", malik: "Malik", chloe: "Chloé", theo: "Théo", nora: "Nora", sami: "Sami" };
for (const [id, name] of Object.entries(people)) db.prepare("INSERT INTO people (id, name, checked_at) VALUES (?, ?, datetime('now'))").run(`u-${id}`, name);

// Tickets: id, title, state (triaged | doing | done), Notion status, parent, creator, reported by, minutes since the last
// event, unread, kind of the last event, the log's last line.
const T = [
  [101, "Éditeur : le collage depuis Google Docs perd les listes à puces", "doing", "In progress", "Éditeur", "lea", null, 35, false, "comment", "Léa : ça marche pour les titres, pas pour les listes imbriquées"],
  [102, "Partage : le lien public ignore le mode lecture seule", "triaged", "Not started", "Partage", "hugo", "nora", 50, true, "assigned", "Assigné à toi"],
  [103, "Recherche : ajouter le filtre par auteur", "triaged", "Not started", "Recherche", "chloe", null, 240, false, "assigned", "Assigné à toi"],
  [104, "Export CSV : les accents disparaissent dans Excel", "triaged", "Not started", "Export v2", "lea", "sami", 18, false, "comment", "Sami : un client de Lyon ne peut plus ouvrir ses exports, « é » devient « Ã© »"],
  [105, "Mobile : le clavier masque la barre d’outils", "triaged", "Not started", "Mobile", "theo", null, 600, false, "assigned", "Assigné à toi"],
  [106, "Notes épinglées : l’ordre change après un rechargement", "doing", "In review", "Éditeur", "ines", null, 90, false, "status", "In progress → In review"],
  [107, "Bouton Partager : le menu se ferme au survol", "doing", "In review", "Partage", "nora", "nora", 25, false, "comment", "Nora : la PR est prête, il reste à vérifier sur Safari"],
  [108, "Corbeille : vider la corbeille ne libère pas le quota", "triaged", "Not started", "Stockage", "malik", null, 1300, false, "assigned", "Assigné à toi"],
  [109, "Raccourci ⌘⇧N : nouvelle note dans le dossier courant", "triaged", "Not started", "Éditeur", "chloe", null, 2000, false, "assigned", "Assigné à toi"],
  [110, "Recherche : les notes archivées remontent dans les résultats", "doing", "In review", "Recherche", "hugo", "chloe", 12, false, "status", "In progress → In review"],
  [111, "Export PDF : les images sont coupées en bas de page", "triaged", "Not started", "Export v2", "sami", "sami", 140, false, "assigned", "Assigné à toi"],
  [112, "Export : garder les liens internes entre notes", "triaged", "Not started", "Export v2", "lea", null, 400, false, "mention", "Léa t’a mentionné : tu peux regarder avant la démo ?"],
  [113, "Tags : renommer un tag ne met pas à jour les filtres", "doing", "In review", "Organisation", "theo", null, 70, false, "status", "In progress → In review"],
  [114, "Onboarding : le modèle « Réunion » est vide", "triaged", "Not started", "Onboarding", "nora", null, 900, false, "assigned", "Assigné à toi"],
  [115, "Synchro : conflit quand deux appareils éditent hors ligne", "doing", "In progress", "Synchro", "malik", null, 45, false, "comment", "Malik : je te laisse la main, je pars sur la migration"],
  [116, "Dossiers : le glisser-déposer duplique la note", "doing", "Ready for prod", "Organisation", "ines", null, 30, false, "status", "In review → Ready for prod"],
  [117, "Mode sombre : le texte des tableaux est illisible", "triaged", "Not started", "Mobile", "theo", "theo", 3000, false, "assigned", "Assigné à toi"],
  [118, "Ajouter l’export Markdown avec les pièces jointes", "triaged", "Not started", "Export v2", "lea", null, 1500, false, "assigned", "Assigné à toi"],
  [119, "Notifications : regrouper les mentions du même fil", "triaged", "Not started", "Collaboration", "ines", null, 200, false, "comment", "Inès : la maquette arrive demain"],
  [120, "Historique : la restauration écrase les commentaires", "triaged", "Not started", "Collaboration", "hugo", "hugo", 330, false, "assigned", "Assigné à toi"],
  [121, "Import Evernote : les dates de création sont perdues", "doing", "In progress", "Import", "chloe", null, 60, false, "status", "Not started → In progress"],
  [122, "Recherche : surligner les mots trouvés dans l’aperçu", "triaged", "Not started", "Recherche", "chloe", null, 800, false, "assigned", "Assigné à toi"],
  [123, "Export : le nom du fichier ignore le titre de la note", "triaged", "Not started", "Export v2", "sami", null, 1100, false, "assigned", "Assigné à toi"],
  [124, "Partage : afficher qui consulte la note en ce moment", "triaged", "Not started", "Partage", "nora", null, 4000, false, "assigned", "Assigné à toi"],
  [125, "Raccourcis : la palette ne trouve pas « Dupliquer »", "done", "Released", "Éditeur", "theo", null, 5000, false, "status", "Ready for prod → Released"],
];
// The English version: each ticket's title and last log line, and the parents' names.
const EN = {
  101: ["Editor: pasting from Google Docs loses bullet lists", "Léa: works for headings, not for nested lists"],
  102: ["Sharing: the public link ignores read-only mode", "Assigned to you"],
  103: ["Search: add a filter by author", "Assigned to you"],
  104: ["CSV export: accents get mangled in Excel", "Sami: a customer in Lyon can no longer open their exports, “é” turns into “Ã©”"],
  105: ["Mobile: the keyboard hides the toolbar", "Assigned to you"],
  106: ["Pinned notes: the order changes after a reload", "In progress → In review"],
  107: ["Share button: the menu closes on hover", "Nora: the PR is ready, Safari still needs a check"],
  108: ["Trash: emptying the trash does not free the quota", "Assigned to you"],
  109: ["⌘⇧N shortcut: new note in the current folder", "Assigned to you"],
  110: ["Search: archived notes show up in results", "In progress → In review"],
  111: ["PDF export: images are cut at the bottom of the page", "Assigned to you"],
  112: ["Export: keep internal links between notes", "Léa mentioned you: can you take a look before the demo?"],
  113: ["Tags: renaming a tag does not update the filters", "In progress → In review"],
  114: ["Onboarding: the “Meeting” template is empty", "Assigned to you"],
  115: ["Sync: conflict when two devices edit offline", "Malik: over to you, I’m moving on to the migration"],
  116: ["Folders: drag and drop duplicates the note", "In review → Ready for prod"],
  117: ["Dark mode: table text is unreadable", "Assigned to you"],
  118: ["Add Markdown export with attachments", "Assigned to you"],
  119: ["Notifications: group mentions from the same thread", "Inès: the mockup lands tomorrow"],
  120: ["History: restoring overwrites comments", "Assigned to you"],
  121: ["Evernote import: creation dates are lost", "Not started → In progress"],
  122: ["Search: highlight matches in the preview", "Assigned to you"],
  123: ["Export: the file name ignores the note’s title", "Assigned to you"],
  124: ["Sharing: show who is viewing the note right now", "Assigned to you"],
  125: ["Shortcuts: the palette can’t find “Duplicate”", "Ready for prod → Released"],
};
const PARENTS = { "Éditeur": "Editor", Partage: "Sharing", Recherche: "Search", Stockage: "Storage", Organisation: "Organization",
  Synchro: "Sync", Raccourcis: "Shortcuts" };
if (lang === "en") {
  for (const row of T) {
    [row[1], row[10]] = EN[row[0]];
    row[4] = PARENTS[row[4]] ?? row[4];
  }
}
const ASSIGNED = t("Assigné à toi", "Assigned to you");
const topic = db.prepare(`INSERT INTO topics (id, page_id, title, url, kinds, log, state, created_at, updated_at, event_at, seen_at, last_kind,
  notion_status, notion_closed, creator, parent_id, parent_title) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`);
const page = db.prepare("INSERT INTO pages (id, snapshot) VALUES (?, ?)");
for (const [id, title, state, status, parent, by, reporter, min, unread, kind, last] of T) {
  const pageId = `tidy-${id}`;
  const log = [`${iso(min + 2880)} assigned: ${ASSIGNED}`, `${iso(min)} ${kind}: ${last}`].join("\n");
  topic.run(id, pageId, title, `https://notion.example/tidy/${pageId}`, `assigned,${kind}`, log, state, iso(min + 2880), iso(min), iso(min),
    unread ? null : iso(Math.max(0, min - 5)), kind, status, status === "Released" ? 1 : 0, `u-${by}`, `parent-${parent}`, parent);
  page.run(pageId, JSON.stringify({ Status: { type: "status", value: status }, Dev: { type: "people", value: ["u-alex"] },
    Owners: { type: "people", value: [`u-${by}`] }, ...(reporter ? { "Bug reported by": { type: "people", value: [`u-${reporter}`] } } : {}) }));
}
db.prepare("INSERT INTO meta (k, v) VALUES ('last_poll', strftime('%Y-%m-%dT%H:%M:%fZ','now'))").run();
db.prepare("INSERT INTO meta (k, v) VALUES ('setting.prod.url', 'http://localhost:5173/api/version')").run();

// Summaries, already written (the demo engine never asks a model for one).
const summaries = lang === "en" ? {
  104: "CSV exports opened in Excel show “Ã©” instead of accents: the file is UTF-8 without a BOM, which Excel reads as Windows-1252. A customer in Lyon is blocked.",
  107: "The Share button’s menu closes as soon as the mouse moves over its options. PR #482 fixes it; the flow still needs a check in the browser.",
  110: "Archived notes show up in search. PR #479 filters the index on archived = false; Chloé is waiting for the review.",
} : {
  104: "Les exports CSV ouverts dans Excel affichent « Ã© » à la place des accents : le fichier part en UTF-8 sans BOM, qu’Excel lit en Windows-1252. Un client de Lyon est bloqué.",
  107: "Le menu du bouton Partager se ferme dès que la souris passe sur ses options. La PR #482 le corrige, reste à vérifier le parcours dans le navigateur.",
  110: "Les notes archivées sortent dans la recherche. La PR #479 filtre l’index sur archived = false ; Chloé attend la revue.",
};
for (const [id, text] of Object.entries(summaries)) {
  db.prepare("INSERT INTO summaries (topic_id, text, since, upto, at) VALUES (?, ?, NULL, (SELECT event_at FROM topics WHERE id = ?), strftime('%Y-%m-%dT%H:%M:%fZ','now'))").run(Number(id), text, Number(id));
}

// PRs on tidy/app, as the watch read them last.
const pr = db.prepare(`INSERT INTO prs (url, number, topic_id, agent_id, created_at, title, state, draft, checks, review, head)
  VALUES (?, ?, ?, ?, ?, ?, ?, 0, ?, ?, ?)`);
const prUrl = (n) => `https://github.example/tidy/app/pull/${n}`;

// Agents, with the transcript they left. host 'engine': the demo engine resumes them when asked.
const agent = db.prepare(`INSERT INTO agents (id, topic_id, kind, session_id, started_at, status, status_at, host, cwd)
  VALUES (?, ?, ?, ?, ?, ?, ?, 'engine', ?)`);
const seqs = new Map();
const event = (id, type, data, min) => {
  const seq = (seqs.get(id) ?? 0) + 1;
  seqs.set(id, seq);
  db.prepare("INSERT INTO agent_events (agent_id, seq, type, data, at) VALUES (?, ?, ?, ?, ?)").run(id, seq, type, JSON.stringify(data), iso(min));
};
const worktree = (topicId) => {
  const wt = join(dir, "wt", `ticket-${topicId}`);
  git(join(dir, "repo"), "worktree", "add", "-q", "--detach", wt, "main");
  return wt;
};
let tool = 0;
const call = (id, name, input, out, min) => {
  const tid = `toolu_seed_${++tool}`;
  event(id, "tool", { id: tid, name, input }, min);
  event(id, "tool_result", { tool_use_id: tid, is_error: false, preview: out }, min);
};
const SUMMARY = (done, now, next) => t(`**Fait** : ${done}\n**En cours** : ${now}\n**Suite** : ${next}`, `**Done**: ${done}\n**In progress**: ${now}\n**Next**: ${next}`);
// The first message of a fix or an analyse, as the engine words it.
const fixAsk = (id) => t(`Corrige le ticket Notion https://notion.example/tidy/tidy-${id} (topic inbox #${id}).`, `Fix the Notion ticket https://notion.example/tidy/tidy-${id} (inbox topic #${id}).`);
const analyseAsk = (id) => t(`Analyse le ticket https://notion.example/tidy/tidy-${id}`, `Analyse the Notion ticket https://notion.example/tidy/tidy-${id} (inbox topic #${id}).`);

// 107: the fix is pushed, a verify card waits (scene "verify").
agent.run(41, 107, "fix", "00000000-0000-4000-8000-000000000041", iso(80), "input", iso(25), worktree(107));
event(41, "status", { status: "working" }, 80);
event(41, "user", { text: fixAsk(107) }, 80);
event(41, "init", { model: "claude-demo", session_id: "00000000-0000-4000-8000-000000000041" }, 80);
event(41, "text", { text: t("Le menu se ferme parce que `onMouseLeave` est posé sur le bouton, pas sur le menu entier : passer sur une option, c’est quitter le bouton.",
  "The menu closes because `onMouseLeave` sits on the button, not on the whole menu: moving onto an option means leaving the button.") }, 78);
call(41, "Read", { file_path: "src/share/ShareMenu.tsx" }, "", 77);
call(41, "Edit", { file_path: "src/share/ShareMenu.tsx", old_string: "<button onMouseLeave={close}>", new_string: "<div onMouseLeave={close}>\n  <button>" }, "", 76);
call(41, "Bash", { command: "npm test -- share" }, "✓ share menu stays open while hovering its options\n\n Tests  9 passed (9)", 75);
call(41, "Bash", { command: "gh pr create --title \"fix(share): keep the menu open while hovering it\"" }, prUrl(482), 74);
event(41, "text", { text: t(SUMMARY("PR #482, 9 tests verts.", "CI de #482.", "vérifier le parcours dans le navigateur avant la revue."),
  SUMMARY("PR #482, 9 tests green.", "CI of #482.", "check the flow in the browser before the review.")) }, 73);
event(41, "proposal", lang === "en"
  ? { id: "c0ffee07", reason: "Check the Share menu in the browser before the review", actions: [{ topic_id: 107, title: "Share menu", op: "verify",
    text: "Open a note on http://localhost:5173\nClick Share\nHover “Public link”: the menu stays open\nPick “Read only”: the link is copied" }] }
  : { id: "c0ffee07", reason: "Vérifier le menu Partager dans le navigateur avant la revue", actions: [{ topic_id: 107, title: "Menu Partager", op: "verify",
    text: "Ouvrir une note sur http://localhost:5173\nCliquer sur Partager\nSurvoler « Lien public » : le menu reste ouvert\nChoisir « Lecture seule » : le lien est copié" }] }, 25);
event(41, "result", { subtype: "success", cost_usd: 0, turns: 1, duration_ms: 64000 }, 25);
event(41, "status", { status: "input" }, 25);
pr.run(prUrl(482), 482, 107, 41, iso(74), "fix(share): keep the menu open while hovering it", "open", "pass", "required", "a1b2c3d");

// 110: its PR is open, CI running (scene "ci" turns it red).
agent.run(42, 110, "fix", "00000000-0000-4000-8000-000000000042", iso(140), "input", iso(12), worktree(110));
event(42, "status", { status: "working" }, 140);
event(42, "user", { text: fixAsk(110) }, 140);
event(42, "init", { model: "claude-demo", session_id: "00000000-0000-4000-8000-000000000042" }, 140);
call(42, "Grep", { pattern: "archived", path: "src/search" }, "src/search/index.ts:18", 138);
call(42, "Edit", { file_path: "src/search/index.ts", old_string: "return index.search(query)", new_string: "return index.search(query).filter((n) => !n.archived)" }, "", 136);
call(42, "Bash", { command: "npm test -- search" }, "Tests  14 passed (14)", 134);
call(42, "Bash", { command: "gh pr create --title \"fix(search): leave archived notes out of results\"" }, prUrl(479), 130);
event(42, "text", { text: t(SUMMARY("PR #479 ouverte, 14 tests verts.", "CI de #479.", "suivre la CI jusqu’au vert."),
  SUMMARY("PR #479 opened, 14 tests green.", "CI of #479.", "follow the CI until it is green.")) }, 12);
event(42, "result", { subtype: "success", cost_usd: 0, turns: 1, duration_ms: 51000 }, 12);
event(42, "status", { status: "input" }, 12);
pr.run(prUrl(479), 479, 110, 42, iso(130), "fix(search): leave archived notes out of results", "open", "pending", "required", "e4f5a6b");

// 115: an agent stopped on an error.
agent.run(43, 115, "analyse", "00000000-0000-4000-8000-000000000043", iso(60), "failed", iso(45), worktree(115));
event(43, "user", { text: analyseAsk(115) }, 60);
event(43, "text", { text: t("Je reproduis le conflit avec deux clients hors ligne.", "Reproducing the conflict with two offline clients.") }, 58);
event(43, "error", { message: t("Le serveur de synchro local ne répond pas sur :8787", "The local sync server does not answer on :8787") }, 45);
event(43, "status", { status: "failed" }, 45);

// 121: an analyse that finished, not read yet.
agent.run(44, 121, "analyse", "00000000-0000-4000-8000-000000000044", iso(70), "input", iso(20), worktree(121));
event(44, "user", { text: analyseAsk(121) }, 70);
call(44, "Read", { file_path: "src/import/evernote.ts" }, "", 68);
event(44, "text", { text: t("L’import lit `created` comme une chaîne locale et le perd à la conversion.\n\n" + SUMMARY("cause trouvée, `src/import/evernote.ts:42`.", "rien.", "je lance le fix si tu valides."),
  "The import reads `created` as a local string and loses it in the conversion.\n\n" + SUMMARY("cause found, `src/import/evernote.ts:42`.", "nothing.", "I start the fix if you agree.")) }, 20);
event(44, "status", { status: "input" }, 20);

// 101: a free agent at work earlier today, waiting.
agent.run(45, 101, "chat", "00000000-0000-4000-8000-000000000045", iso(200), "input", iso(150), worktree(101));
event(45, "user", { text: t("Pourquoi les listes imbriquées sautent au collage ?", "Why do nested lists break on paste?") }, 200);
event(45, "text", { text: t("Le nettoyage du HTML collé aplatit les `<ul>` imbriqués. " + SUMMARY("cause trouvée.", "rien.", "corriger `sanitize()` si tu veux."),
  "Cleaning the pasted HTML flattens nested `<ul>`s. " + SUMMARY("cause found.", "nothing.", "fix `sanitize()` if you want.")) }, 150);
event(45, "status", { status: "input" }, 150);

// Today's assistant: the user asked where to start this morning.
mkdirSync(join(dir, "assistant"), { recursive: true });
agent.run(46, null, "assistant", "00000000-0000-4000-8000-000000000046", iso(40), "input", iso(38), join(dir, "assistant"));
// Never shown: the app reads its first words for the hint above the transcript, and only knows the French ones.
event(46, "context", { text: "Tu es l'assistant d'Alex sur son inbox de tickets." }, 40);
event(46, "user", { text: t("Par quoi je commence ce matin ?", "What do I start with this morning?") }, 40);
event(46, "tickets", { groups: lang === "en" ? [
  { title: "First, what blocks", items: [{ topic_id: 107, note: "One check to run: PR #482 is ready otherwise." },
    { topic_id: 115, note: "The analysis stopped: the local sync server was down." }] },
  { title: "Then, what unblocks", items: [{ topic_id: 113, note: "CI red on #476, nobody on it." },
    { topic_id: 116, note: "PR #471 merged: the ticket can be closed." }] },
] : [
  { title: "D’abord, ce qui bloque", items: [{ topic_id: 107, note: "Une vérification à lancer : la PR #482 est prête sinon." },
    { topic_id: 115, note: "L’analyse s’est arrêtée : le serveur de synchro local était coupé." }] },
  { title: "Ensuite, ce qui débloque", items: [{ topic_id: 113, note: "CI rouge sur #476, personne dessus." },
    { topic_id: 116, note: "PR #471 mergée : le ticket peut être clos." }] },
] }, 39);
event(46, "text", { text: t("Commence par #107 : une vérification de deux minutes, et Nora peut relire. #104 arrive juste derrière, un client attend.",
  "Start with #107: a two-minute check, and Nora can review. #104 comes right after, a customer is waiting.") }, 38);
event(46, "result", { subtype: "success", cost_usd: 0, turns: 1, duration_ms: 9000 }, 38);
event(46, "status", { status: "input" }, 38);

// More PRs: one red with no agent, one merged, one approved and green.
pr.run(prUrl(476), 476, 113, null, iso(300), "fix(tags): refresh saved filters on rename", "open", "fail", "required", "0a0b0c0");
pr.run(prUrl(471), 471, 116, null, iso(900), "fix(folders): move instead of copy on drop", "merged", "pass", "approved", "1d2e3f4");
pr.run(prUrl(468), 468, 106, null, iso(400), "fix(pins): keep pinned order on reload", "open", "pass", "approved", "5a6b7c8");

// Reminders: one came due, one later today.
const tomorrow = new Date(now + 26 * 3600_000).toISOString();
db.prepare("INSERT INTO reminders (topic_id, kind, due_at, text, created_at, fired_at) VALUES (119, 'date', ?, ?, ?, ?)").run(iso(10), t("relancer Inès sur la maquette", "follow up with Inès on the mockup"), iso(2000), iso(10));
db.prepare("INSERT INTO reminders (topic_id, kind, due_at, text, created_at) VALUES (117, 'date', ?, ?, ?)").run(tomorrow, t("reprendre avec Théo après sa démo", "pick it up with Théo after the demo"), iso(3000));

// The user's habits, as the IDE learnt them: pushes run without asking (never to master, never forced), PRs open too.
createMemories(db).remember("Bash", { command: "git push" }, { cwd: dir }, "demo");
createMemories(db).remember("Bash", { command: "gh pr create --fill" }, { cwd: dir }, "demo");
db.close();

// The scripted agents, with the images they show.
// One folder of screens per language.
const { scriptFor } = await import("./script.mjs");
const images = join(dir, lang === "en" ? "images-en" : "images");
writeFileSync(join(dir, "script.json"), JSON.stringify({ ...scriptFor(lang), images }, null, 1));
if (!existsSync(join(images, "pdf-check.png")) || process.argv.includes("--shots")) {
  execFileSync(process.execPath, [join(here, "shots.mjs"), images], { stdio: "inherit", env: { ...process.env, DEMO_LANG: lang } });
}
console.log(`demo inbox in ${dir}: ${T.length} tickets`);
