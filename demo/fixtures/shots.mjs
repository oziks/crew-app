// Tidy's screens, as the verify agent's test browser shows them: a fictional notes app rendered locally (headless
// Chrome through the Playwright that @playwright/mcp brings, page content set inline: no server, no network).
// Usage: node demo/fixtures/shots.mjs <out dir>   (DEMO_LANG=en: Tidy in English, French by default)
import { mkdirSync } from "node:fs";
import { createRequire } from "node:module";
import { join } from "node:path";

const out = process.argv[2];
if (!out) { console.error("usage: node demo/fixtures/shots.mjs <out dir>"); process.exit(2); }
mkdirSync(out, { recursive: true });
const req = createRequire(createRequire(import.meta.url).resolve("@playwright/mcp/package.json"));
const { chromium } = req("playwright");
const en = process.env.DEMO_LANG === "en";
const t = (fr, e) => (en ? e : fr);

const notes = en ? [
  ["Q1 budget", "Finance", "5 min ago"], ["Sprint 42 retro", "Team", "1 h ago"], ["Launch plan", "Product", "yesterday"],
  ["Onboarding ideas", "Product", "yesterday"], ["Thursday recipes", "Personal", "Monday"], ["Customer interviews", "Research", "Dec 12"],
] : [
  ["Budget Q1", "Finance", "il y a 5 min"], ["Rétro sprint 42", "Équipe", "il y a 1 h"], ["Plan de lancement", "Produit", "hier"],
  ["Idées d’onboarding", "Produit", "hier"], ["Recettes du jeudi", "Perso", "lundi"], ["Entretiens clients", "Recherche", "12 déc."],
];
const page = ({ menu = false, hover = false, toast = false } = {}) => `<!doctype html><html><head><meta charset="utf-8"><style>
  * { box-sizing: border-box; margin: 0; }
  body { font: 14px/1.45 -apple-system, "SF Pro Text", "Helvetica Neue", sans-serif; color: #1d1d1f; background: #fbfbfa; display: flex; height: 100vh; }
  aside { width: 240px; background: #f3f2ef; border-right: 1px solid #e6e4df; padding: 18px 12px; }
  .brand { display: flex; align-items: center; gap: 8px; font-weight: 650; font-size: 16px; padding: 0 8px 18px; }
  .logo { width: 22px; height: 22px; border-radius: 6px; background: linear-gradient(135deg, #34c38f, #1f9d6f); }
  .search { background: #fff; border: 1px solid #e6e4df; border-radius: 8px; padding: 7px 10px; color: #8a8780; margin-bottom: 14px; }
  .item { padding: 7px 10px; border-radius: 7px; margin-bottom: 2px; }
  .item small { display: block; color: #8a8780; font-size: 12px; }
  .item.on { background: #fff; box-shadow: 0 1px 2px rgba(0,0,0,.06); }
  main { flex: 1; padding: 22px 56px; position: relative; }
  .bar { display: flex; justify-content: space-between; align-items: center; margin-bottom: 34px; color: #8a8780; }
  .share { position: relative; }
  .btn { background: #1f9d6f; color: #fff; border-radius: 8px; padding: 7px 14px; font-weight: 600; display: inline-block; }
  .menu { position: absolute; right: 0; top: 42px; width: 250px; background: #fff; border: 1px solid #e6e4df; border-radius: 10px;
    box-shadow: 0 12px 32px rgba(0,0,0,.12); padding: 6px; }
  .opt { padding: 9px 11px; border-radius: 7px; display: flex; justify-content: space-between; }
  .opt.hover { background: #eef7f2; }
  .opt small { color: #8a8780; }
  h1 { font-size: 30px; font-weight: 700; margin-bottom: 8px; }
  .meta { color: #8a8780; margin-bottom: 26px; }
  p { max-width: 640px; margin-bottom: 14px; }
  table { border-collapse: collapse; margin-top: 8px; }
  td, th { border-bottom: 1px solid #eceae5; padding: 8px 18px 8px 0; text-align: left; }
  .toast { position: absolute; bottom: 28px; left: 50%; transform: translateX(-50%); background: #1d1d1f; color: #fff;
    padding: 10px 16px; border-radius: 10px; font-weight: 500; }
</style></head><body>
<aside><div class="brand"><div class="logo"></div>Tidy</div><div class="search">${t("Rechercher", "Search")}</div>
${notes.map(([t, f, w], i) => `<div class="item${i === 0 ? " on" : ""}">${t}<small>${f} · ${w}</small></div>`).join("")}</aside>
<main>${en ? pageEn({ menu, hover, toast }) : `<div class="bar"><span>Finance / Budget Q1</span><div class="share"><span class="btn">Partager</span>
${menu ? `<div class="menu"><div class="opt${hover ? " hover" : ""}">Lien public <small>activé</small></div>
<div class="opt">Lecture seule <small>✓</small></div><div class="opt">Inviter des membres</div></div>` : ""}</div></div>
<h1>Budget Q1</h1><div class="meta">Modifié par Léa · il y a 5 min</div>
<p>Objectif : tenir les dépenses outils sous 4 000 € par mois, en gardant la marge pour le recrutement de mars.</p>
<table><tr><th>Poste</th><th>Janvier</th><th>Février</th><th>Mars</th></tr>
<tr><td>Hébergement</td><td>1 240 €</td><td>1 260 €</td><td>1 300 €</td></tr>
<tr><td>Outils</td><td>890 €</td><td>910 €</td><td>910 €</td></tr><tr><td>Recrutement</td><td>0 €</td><td>0 €</td><td>2 400 €</td></tr></table>
${toast ? `<div class="toast">Lien copié · lecture seule</div>` : ""}`}</main></body></html>`;
// The same note in English.
function pageEn({ menu, hover, toast }) {
  return `<div class="bar"><span>Finance / Q1 budget</span><div class="share"><span class="btn">Share</span>
${menu ? `<div class="menu"><div class="opt${hover ? " hover" : ""}">Public link <small>on</small></div>
<div class="opt">Read only <small>✓</small></div><div class="opt">Invite members</div></div>` : ""}</div></div>
<h1>Q1 budget</h1><div class="meta">Edited by Léa · 5 min ago</div>
<p>Goal: keep tool spending under €4,000 a month, leaving room for the March hire.</p>
<table><tr><th>Item</th><th>January</th><th>February</th><th>March</th></tr>
<tr><td>Hosting</td><td>€1,240</td><td>€1,260</td><td>€1,300</td></tr>
<tr><td>Tools</td><td>€890</td><td>€910</td><td>€910</td></tr><tr><td>Hiring</td><td>€0</td><td>€0</td><td>€2,400</td></tr></table>
${toast ? `<div class="toast">Link copied · read only</div>` : ""}`;
}

// The PDF export of a note next to the « Export v2 » maquette its ticket links: what #111's agent checks before its PR.
const pdfCheck = `<!doctype html><html><head><meta charset="utf-8"><style>
  * { box-sizing: border-box; margin: 0; }
  body { font: 13px/1.45 -apple-system, "SF Pro Text", "Helvetica Neue", sans-serif; color: #1d1d1f; background: #e9e8e4;
    display: flex; gap: 40px; justify-content: center; align-items: flex-start; padding: 34px; height: 100vh; }
  .col { display: flex; flex-direction: column; gap: 10px; align-items: center; }
  .label { font-weight: 600; color: #55534e; }
  .label small { font-weight: 400; color: #8a8780; margin-left: 6px; }
  .sheet { width: 420px; height: 594px; background: #fff; box-shadow: 0 6px 24px rgba(0,0,0,.12); padding: 51px; position: relative; }
  .sheet h2 { font-size: 20px; margin-bottom: 6px; }
  .sheet .meta { color: #8a8780; font-size: 11px; margin-bottom: 16px; }
  .sheet p { font-size: 11px; margin-bottom: 10px; color: #3a3935; }
  .img { width: 100%; height: 190px; border-radius: 4px; background: linear-gradient(135deg, #bfe3d3, #7cc4a4 55%, #3f9d77); margin: 8px 0 12px; }
  .frame { outline: 1px dashed #e2683c; outline-offset: -51px; }
  .tag { position: absolute; font-size: 10px; color: #e2683c; }
  .ok { color: #1f9d6f; font-weight: 600; }
</style></head><body>
${en ? `<div class="col"><div class="label">q1-budget.pdf <small>export preview, localhost:5173</small></div>
<div class="sheet"><h2>Q1 budget</h2><div class="meta">Finance · exported Dec 18</div>
<p>Goal: keep tool spending under €4,000 a month, leaving room for the March hire.</p>
<div class="img"></div><p>Hosting €1,240 · Tools €890 · Hiring €2,400 in March.</p></div>
<div class="ok">✓ whole image, 18 mm margins</div></div>
<div class="col"><div class="label">“Export v2” mockup <small>PDF A4, 18 mm margins</small></div>
<div class="sheet frame"><span class="tag" style="top:30px;left:51px">18 mm</span><span class="tag" style="top:280px;left:10px">18 mm</span>
<h2>Note title</h2><div class="meta">Folder · exported on …</div><p>The note’s text, across the usable width.</p>
<div class="img" style="background:#eceae5"></div><p>The image fits the page: never cut at the bottom.</p></div>
<div class="label"><small>linked in Notion ticket #111</small></div></div>` : `<div class="col"><div class="label">budget-q1.pdf <small>aperçu de l’export, localhost:5173</small></div>
<div class="sheet"><h2>Budget Q1</h2><div class="meta">Finance · exporté le 18 déc.</div>
<p>Objectif : tenir les dépenses outils sous 4 000 € par mois, en gardant la marge pour le recrutement de mars.</p>
<div class="img"></div><p>Hébergement 1 240 € · Outils 890 € · Recrutement 2 400 € en mars.</p></div>
<div class="ok">✓ image entière, marges 18 mm</div></div>
<div class="col"><div class="label">Maquette « Export v2 » <small>PDF A4, marges 18 mm</small></div>
<div class="sheet frame"><span class="tag" style="top:30px;left:51px">18 mm</span><span class="tag" style="top:280px;left:10px">18 mm</span>
<h2>Titre de la note</h2><div class="meta">Dossier · exporté le …</div><p>Texte de la note, sur la largeur utile.</p>
<div class="img" style="background:#eceae5"></div><p>L’image tient dans la page : jamais coupée en bas.</p></div>
<div class="label"><small>liée dans le ticket Notion #111</small></div></div>`}
</body></html>`;

const browser = await chromium.launch({ channel: "chrome", headless: true });
const ctx = await browser.newContext({ viewport: { width: 1280, height: 800 }, deviceScaleFactor: 1 });
const tab = await ctx.newPage();
for (const [name, opts] of [["notes", {}], ["share-menu", { menu: true }], ["share-hover", { menu: true, hover: true }], ["share-copied", { toast: true }]]) {
  await tab.setContent(page(opts));
  await tab.screenshot({ path: join(out, `${name}.png`) });
}
await tab.setContent(pdfCheck);
await tab.screenshot({ path: join(out, "pdf-check.png") });
await browser.close();
console.log(`Tidy screens in ${out}`);
