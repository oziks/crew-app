// The scripted agents of the demo (ENGINE_DEMO, engine/demo.mjs): what each one "says" and "does", step by step, with
// its delays. Everything about Tidy is fictional. make.mjs writes it to <dir>/script.json.
const pr = (n) => `https://github.example/tidy/app/pull/${n}`;
const SUMMARY = (done, now, next) => `**Fait** : ${done}\n**En cours** : ${now}\n**Suite** : ${next}`;
// Tomorrow 10:00, local time: when the user asks the assistant to remind them (scene "sync").
const tomorrow10 = (() => { const d = new Date(); d.setDate(d.getDate() + 1); d.setHours(10, 0, 0, 0); return d; })();
const checks = (...c) => c.map((x) => (x === "pending" ? { state: "PENDING" } : { conclusion: x }));

// A pilot's child: reads its file, edits it, tests, opens its PR, ends with its trio. ms: how long it takes, to stagger
// the queue.
const TITLES = { 104: "Export CSV : les accents disparaissent dans Excel", 111: "Export PDF : les images sont coupées en bas de page",
  112: "Export : garder les liens internes entre notes", 118: "Ajouter l’export Markdown avec les pièces jointes", 123: "Export : le nom du fichier ignore le titre de la note" };
const child = (topic, file, edit, test, ms, prNumber) => ({
  kind: "fix", child: true, topic, turns: [{ steps: [
    { think: 150 + ms * 0.06 },
    { tool: "Read", input: { file_path: file }, ms: 150 + ms * 0.1 },
    { tool: "Edit", input: { file_path: file, old_string: edit[0], new_string: edit[1] }, ms: 150 + ms * 0.12 },
    { tool: "Bash", input: { command: `npm test -- ${test}` }, result: ` Tests  ${4 + (topic % 5)} passed (${4 + (topic % 5)})`, ms: 200 + ms * 0.2 },
    { tool: "Bash", input: { command: `gh pr create --fill` }, result: pr(prNumber), ms: 150 + ms * 0.1 },
    { say: SUMMARY(`correctif dans \`${file}\`, tests export verts, PR #${prNumber}.`, "rien.", "la revue."), ms: 150 + ms * 0.1 },
  ] }],
});

export default {
  model: "claude-opus-demo",
  rules: {}, // the demo's agents need no rule, and their first message stays short on screen
  usage: { seven_day: { percent: 34, resets_at: null }, five_hour: { percent: 12, resets_at: null } },
  summaries: {},
  // GitHub, as `gh pr view` would answer for the PRs the demo changes.
  github: {
    [pr(479)]: { title: "fix(search): leave archived notes out of results", state: "OPEN", isDraft: false, reviewDecision: "REVIEW_REQUIRED",
      statusCheckRollup: checks("pending", "SUCCESS", "SUCCESS"), headRefOid: "e4f5a6b0c1d2" },
    [pr(468)]: { title: "fix(pins): keep pinned order on reload", state: "OPEN", isDraft: false, reviewDecision: "APPROVED",
      statusCheckRollup: checks("SUCCESS", "SUCCESS", "SUCCESS"), headRefOid: "5a6b7c8d9e0f" },
    [pr(482)]: { title: "fix(share): keep the menu open while hovering it", state: "OPEN", isDraft: false, reviewDecision: "REVIEW_REQUIRED",
      statusCheckRollup: checks("SUCCESS", "SUCCESS", "SUCCESS"), headRefOid: "a1b2c3d4e5f6" },
  },
  // Played when the demo app asks (POST /demo/:name): the world changing under the user's eyes.
  triggers: {
    "ci-red": [{ gh: { url: pr(479), statusCheckRollup: checks("FAILURE", "SUCCESS", "SUCCESS"), headRefOid: "e4f5a6b0c1d2" } }],
    // Scene "sync": #468 merged on GitHub (the real PR watch, then the engine's merged card), and Notion following:
    // the ticket's status moved by the team's Notion automation, read back as the poller would.
    "merge-468": [{ gh: { url: pr(468), state: "MERGED" } }],
    // The next morning, 10:01: the engine's own reminder tick, on a clock moved forward.
    "next-day": [{ jumpTo: new Date(tomorrow10.getTime() + 60_000).toISOString() }],
    "notion-106": [{ notion: { page: "tidy-106", status: "Ready for prod", event: { kind: "status", detail: "In review → Ready for prod" } } }],
  },
  agents: [
    // Scene "sync": the user asks today's assistant for a reminder; it proposes the card, they apply it.
    { kind: "assistant", turns: [{ on: "rappel", steps: [
      { think: 300 },
      { tool: "mcp__assistant__propose_actions", ms: 300, input: { reason: "Vérifier #468 en prod demain matin",
        actions: [{ topic_id: 106, op: "remind", when: tomorrow10.toISOString(), text: "vérifier en prod que l’ordre des notes épinglées tient après rechargement" }] } },
      { say: "Carte prête : #106 revient demain à 10:00 avec ce qu’il faut vérifier.", ms: 300 },
    ] }] },
    // Scene "fix": Corriger on #104, from the ticket's page.
    { kind: "fix", topic: 104, child: false, turns: [{ steps: [
      { think: 400 },
      { tool: "mcp__notion__notion-fetch", input: { id: "https://notion.example/tidy/tidy-104" }, ms: 500,
        result: "# Export CSV : les accents disparaissent dans Excel\nStatus: Not started · Signalé par : support\n« Café » devient « CafÃ© » à l’ouverture dans Excel (Windows, FR). LibreOffice : OK." },
      { tool: "Read", input: { file_path: "src/export/csv.ts" }, ms: 450,
        result: "const cell = (v: string) => `\"${v}\"`;\nexport const toCsv = (notes: Note[]) => …\nexport const download = (notes: Note[]) => new Blob([toCsv(notes)], { type: \"text/csv\" });" },
      { tool: "Grep", input: { pattern: "text/csv", path: "src" }, result: "src/export/csv.ts:9", ms: 350 },
      { say: "Cause : le CSV part en UTF-8 **sans BOM**. Excel l’ouvre alors en Windows-1252, d’où « CafÃ© » ; LibreOffice devine l’UTF-8, d’où le OK du ticket. J’ajoute le BOM, je garde le « ; » qu’Excel FR attend, et un test le verrouille.", ms: 600, after: 300 },
      { tool: "Edit", ms: 400, input: { file_path: "src/export/csv.ts",
        old_string: "new Blob([toCsv(notes)], { type: \"text/csv\" })",
        new_string: "new Blob([\"\\uFEFF\" + toCsv(notes)], { type: \"text/csv;charset=utf-8\" })" },
        result: "--- a/src/export/csv.ts\n+++ b/src/export/csv.ts\n@@ -9 +9 @@\n-export const download = (notes: Note[]) => new Blob([toCsv(notes)], { type: \"text/csv\" });\n+// Excel reads a CSV as Windows-1252 unless it starts with a BOM.\n+export const download = (notes: Note[]) => new Blob([\"\\uFEFF\" + toCsv(notes)], { type: \"text/csv;charset=utf-8\" });" },
      { tool: "Edit", ms: 400, input: { file_path: "src/export/csv.test.ts",
        old_string: "describe(\"toCsv\", () => {",
        new_string: "describe(\"toCsv\", () => {\n  it(\"starts with a BOM so Excel reads UTF-8\", async () => {\n    const text = await download([note(\"Café\")]).text();\n    expect(text.charCodeAt(0)).toBe(0xfeff);\n  });" } },
      { tool: "Bash", input: { command: "npm test -- export" }, ms: 800,
        result: " ✓ src/export/csv.test.ts (2 tests) 4ms\n   ✓ quotes every cell\n   ✓ starts with a BOM so Excel reads UTF-8\n\n Test Files  1 passed (1)\n      Tests  2 passed (2)" },
      { tool: "Bash", input: { command: "git switch -c fix/csv-bom && git commit -qam \"fix(export): add a BOM so Excel reads accents\"" }, ms: 400,
        result: "[fix/csv-bom 7f3a2c1] fix(export): add a BOM so Excel reads accents\n 2 files changed, 6 insertions(+), 1 deletion(-)" },
      { say: "Corrigé : Excel lit maintenant les accents, et le test échoue si le BOM disparaît.\n\n"
        + SUMMARY("BOM ajouté dans `src/export/csv.ts`, test « starts with a BOM » vert (2/2), commit `7f3a2c1`.", "rien.", "j’ouvre la PR si tu valides."), ms: 600 },
    ] }] },

    // Scene "verify": the user applies the verify card of #107; the agent plays it in its test browser.
    { kind: "fix", topic: 107, child: false, turns: [{ on: "joue ce scénario", steps: [
      { say: "Je joue le scénario sur la stack locale.", ms: 500 },
      { tool: "mcp__browser__browser_navigate", input: { url: "http://localhost:5173/notes/budget-q1" }, ms: 600,
        result: "- Page URL: http://localhost:5173/notes/budget-q1\n- Page Title: Budget Q1 · Tidy" },
      { tool: "mcp__browser__browser_take_screenshot", input: {}, image: "notes.png", ms: 350,
        result: "- Page URL: http://localhost:5173/notes/budget-q1" },
      { tool: "mcp__browser__browser_click", input: { element: "Partager", ref: "e12" }, ms: 450,
        result: "- Page URL: http://localhost:5173/notes/budget-q1" },
      { tool: "mcp__browser__browser_hover", input: { element: "Lien public", ref: "e31" }, ms: 400,
        result: "- Page URL: http://localhost:5173/notes/budget-q1" },
      { tool: "mcp__browser__browser_take_screenshot", input: { element: "menu Partager" }, image: "share-hover.png", ms: 350,
        result: "- Page URL: http://localhost:5173/notes/budget-q1" },
      { tool: "mcp__browser__browser_click", input: { element: "Lecture seule", ref: "e33" }, ms: 450,
        result: "- Page URL: http://localhost:5173/notes/budget-q1" },
      { tool: "mcp__browser__browser_take_screenshot", input: {}, image: "share-copied.png", ms: 350,
        result: "- Page URL: http://localhost:5173/notes/budget-q1" },
      { say: "Le menu reste ouvert au survol de « Lien public », et « Lecture seule » copie le lien : conforme au ticket.\n\n"
        + SUMMARY("scénario joué, 3 captures, tout correspond.", "rien.", "demander la revue de #482 à Nora."), ms: 600 },
    ] }] },

    // Scene "ci": the CI of #479 goes red; Crew tells the agent, which isolates the test and proposes the fix.
    { kind: "fix", topic: 110, child: false, turns: [
      { on: "CI de #479 est rouge", steps: [
        { think: 500 },
        { tool: "Bash", input: { command: "gh pr checks 479" }, ms: 500, result: "test   fail  1m12s\nlint   pass  22s\nbuild  pass  48s" },
        { tool: "Bash", input: { command: "npm test -- search" }, ms: 600, error: true,
          result: " ✗ src/search/index.test.ts > leaves archived notes out\n   Expected: [\"n1\"]\n   Received: []\n\n      Tests  1 failed | 13 passed (14)" },
        { say: "Le test part d’une fixture `budget` marquée archivée depuis le dernier seed : le filtre l’écarte, à raison. C’est la fixture qu’il faut corriger, pas le code.", ms: 800 },
        { tool: "mcp__crew__propose", ms: 200, input: { reason: "CI rouge sur #479 : une fixture archivée casse le test de recherche",
          actions: [{ op: "fixci", title: "Corriger la CI de #479", text: "search › leaves archived notes out : la fixture n1 est archivée depuis le seed, le test attend qu’elle sorte." }] } },
        { say: SUMMARY("test isolé : `search › leaves archived notes out`.", "rien.", "corriger la fixture : carte « Corriger la CI »."), ms: 500 },
      ] },
      { on: "corrige la CI", steps: [
        { tool: "Edit", input: { file_path: "src/search/fixtures.ts", old_string: "{ id: \"n1\", title: \"budget\", archived: true }", new_string: "{ id: \"n1\", title: \"budget\", archived: false }" }, ms: 400 },
        { tool: "Bash", input: { command: "npm test -- search" }, ms: 600, result: " ✓ src/search/index.test.ts (14 tests) 9ms\n\n      Tests  14 passed (14)" },
        { tool: "Bash", input: { command: "git commit -qam \"test(search): unarchive the budget fixture\" && git push" }, ms: 700,
          result: "To github.example:tidy/app.git\n   e4f5a6b..9c8d7e6  fix/search-archived -> fix/search-archived" },
        { gh: { url: pr(479), statusCheckRollup: checks("pending", "pending", "pending"), headRefOid: "9c8d7e6f7a8b" } },
        { say: "Poussé : la CI repart sur `9c8d7e6`.", ms: 300 },
        { wait: 700 },
        { tool: "Bash", input: { command: "gh pr checks 479 --watch" }, ms: 600, result: "test   pass  1m08s\nlint   pass  21s\nbuild  pass  47s" },
        { gh: { url: pr(479), statusCheckRollup: checks("SUCCESS", "SUCCESS", "SUCCESS"), headRefOid: "9c8d7e6f7a8b" } },
        // The review loop: the review bot's comment, answered in code, until the PR is approved.
        { tool: "Bash", input: { command: "gh pr view 479 --comments" }, ms: 450,
          result: "tidy-bot (review) : la fixture n1 change de sens sans explication, dis dans le test pourquoi elle n’est plus archivée." },
        { tool: "Edit", input: { file_path: "src/search/fixtures.ts", old_string: "{ id: \"n1\"", new_string: "// n1 stays searchable: the test checks archived notes against it\n{ id: \"n1\"" }, ms: 350 },
        { tool: "Bash", input: { command: "git commit -qam \"test(search): say why n1 is not archived\" && git push" }, ms: 500,
          result: "To github.example:tidy/app.git\n   9c8d7e6..b2a1c0d  fix/search-archived -> fix/search-archived" },
        { gh: { url: pr(479), statusCheckRollup: checks("SUCCESS", "SUCCESS", "SUCCESS"), headRefOid: "b2a1c0d9e8f7", reviewDecision: "APPROVED" } },
        { say: SUMMARY("CI de #479 verte, revue de tidy-bot traitée : PR approuvée.", "rien.", "merger #479."), ms: 500 },
      ] },
    ] },

    // Scene "pilot": the user gives the intent (Demo.swift pilotBrief), the pilot reads the queue, the tickets in Notion
    // and the code, proposes waves and waits for their go, as PILOT_PROMPT asks.
    { kind: "pilot", turns: [
      { steps: [
        { tool: "mcp__pilot__list_queue", input: {}, ms: 400 },
        ...[104, 111, 112, 118, 123].map((t) => ({ tool: "mcp__notion__notion-fetch", input: { id: `https://notion.example/tidy/tidy-${t}` }, ms: 220,
          result: `# ${TITLES[t]}\nStatus: Not started · Parent: Export v2\nMaquette : « Export v2 » (frame ${t === 111 ? "« PDF A4, marges 18 mm »" : "« Export »"})` })),
        { tool: "Grep", input: { pattern: "export(Csv|Pdf|Markdown)|fileName|internalLinks", path: "src/export" }, ms: 500,
          result: "src/export/csv.ts\nsrc/export/pdf.ts\nsrc/export/filename.ts\nsrc/export/links.ts\nsrc/export/zip.ts" },
        { think: 600 },
        { tool: "mcp__pilot__set_plan", ms: 300, input: { items: [
          { topic_id: 104, wave: 1, area: ["src/export/csv.ts"] }, { topic_id: 111, wave: 1, area: ["src/export/pdf.ts"] },
          { topic_id: 123, wave: 1, area: ["src/export/filename.ts"] },
          { topic_id: 112, wave: 2, area: ["src/export/pdf.ts", "src/export/links.ts"], after: 111 },
          { topic_id: 118, wave: 2, area: ["src/export/pdf.ts", "src/export/zip.ts"], after: 112 },
        ] } },
        { say: "Plan pour les 5 tickets Export :\n\n"
          + "**Vague 1, en parallèle** : #104 `csv.ts`, #111 `pdf.ts`, #123 `filename.ts` (zones séparées).\n"
          + "**Vague 2** : #112 puis #118, sur la branche de #111 (ils touchent aussi `pdf.ts`).\n"
          + "**Pour chaque ticket** : test d’export, rendu vérifié dans son navigateur contre la maquette Export v2, une PR.\n"
          + "**Risque** : #118 change le zip, je garde le format actuel.\n\nOn y va ?", ms: 700 },
      ] },
      { on: "^(go|vas-y|ok)\\b", steps: [
        { tool: "mcp__pilot__start_agent", input: { topic_ids: [104], area: ["src/export/csv.ts"], instructions: "Ajoute le BOM UTF-8 à l’export CSV, test inclus. Séparateur « ; » inchangé." }, ms: 200 },
        { tool: "mcp__pilot__start_agent", input: { topic_ids: [111], area: ["src/export/pdf.ts"], instructions: "Coupe les images à la page, vérifie le PDF contre la maquette Export v2 (marges 18 mm)." }, ms: 200 },
        { tool: "mcp__pilot__start_agent", input: { topic_ids: [123], area: ["src/export/filename.ts"], instructions: "Nomme le fichier d’après le titre de la note, comme la maquette Export v2. Test inclus." }, ms: 200 },
        { say: "Vague 1 lancée : 3 agents.", ms: 200 },
      ] },
      { on: "sur #123 ", steps: [{ tool: "mcp__pilot__mark_ticket", input: { topic_id: 123, state: "handled", note: "PR #484" }, ms: 150 }] },
      { on: "sur #104 ", steps: [{ tool: "mcp__pilot__mark_ticket", input: { topic_id: 104, state: "handled", note: "PR #483" }, ms: 150 }] },
      { on: "sur #111 ", steps: [
        { tool: "mcp__pilot__mark_ticket", input: { topic_id: 111, state: "handled", note: "PR #485, PDF conforme à la maquette" }, ms: 150 },
        { say: "Vague 1 verte : 3 PR, tests d’export verts, rendus conformes à la maquette. Vague 2 : #112, sur la branche de #111.", ms: 400 },
        { tool: "mcp__pilot__start_agent", input: { topic_ids: [112], area: ["src/export/pdf.ts", "src/export/links.ts"], instructions: "Pars de la branche de #111. Garde les liens internes entre notes dans le PDF exporté." }, ms: 200 },
      ] },
      { on: "sur #112 ", steps: [
        { tool: "mcp__pilot__mark_ticket", input: { topic_id: 112, state: "handled", note: "PR #486" }, ms: 150 },
        { tool: "mcp__pilot__start_agent", input: { topic_ids: [118], area: ["src/export/pdf.ts", "src/export/zip.ts"], instructions: "Pars de la branche de #112 : export Markdown avec ses pièces jointes, format du zip actuel inchangé." }, ms: 200 },
      ] },
      { on: "sur #118 ", steps: [
        { tool: "mcp__pilot__mark_ticket", input: { topic_id: 118, state: "handled", note: "PR #487" }, ms: 150 },
        { say: SUMMARY("5 tickets, 5 PR (#483 à #487), tests d’export verts, rendus vérifiés contre la maquette Export v2.", "les CI.", "tes revues."), ms: 400 },
      ] },
    ] },
    child(104, "src/export/csv.ts", ["new Blob([toCsv(notes)]", "new Blob([\"\\uFEFF\" + toCsv(notes)]"], "export", 1600, 483),
    // #111 checks its PDF in its test browser against the maquette before its PR.
    { kind: "fix", child: true, topic: 111, turns: [{ steps: [
      { think: 250 },
      { tool: "Read", input: { file_path: "src/export/pdf.ts" }, ms: 300 },
      { tool: "Edit", input: { file_path: "src/export/pdf.ts", old_string: "image.fit = \"pixel\"", new_string: "image.fit = \"page\"" }, ms: 300 },
      { tool: "Bash", input: { command: "npm test -- export" }, result: " Tests  9 passed (9)", ms: 500 },
      { tool: "mcp__browser__browser_navigate", input: { url: "http://localhost:5173/notes/budget-q1/export.pdf" }, ms: 500,
        result: "- Page URL: http://localhost:5173/notes/budget-q1/export.pdf" },
      { tool: "mcp__browser__browser_take_screenshot", input: {}, image: "pdf-check.png", ms: 400,
        result: "- Page URL: http://localhost:5173/notes/budget-q1/export.pdf" },
      { tool: "Bash", input: { command: "gh pr create --title \"fix(export): fit images to the page in PDF exports\"" }, result: "https://github.example/tidy/app/pull/485", ms: 400 },
      { say: SUMMARY("images coupées à la page, PDF conforme à la maquette Export v2 (marges 18 mm), 9 tests verts, PR #485.", "rien.", "la revue."), ms: 300 },
    ] }] },
    child(123, "src/export/filename.ts", ["return \"export\"", "return slug(note.title)"], "filename", 900, 484),
    child(112, "src/export/pdf.ts", ["link: note.url", "link: anchorOf(note)"], "links", 1000, 486),
    child(118, "src/export/zip.ts", ["files: [md]", "files: [md, ...attachments(note)]"], "markdown", 1100, 487),
  ],
};
