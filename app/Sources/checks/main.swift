import Foundation
import InboxCore

// Logic checks for the panel (./test.sh). One line per check; exit 1 when one fails.
// --board <ticket-action.sh json> <engine /agents json>: prints the live queue as BallRules sorts it, to check the rule
// on real data (seen: none, so every agent's last turn counts as unread).
if let i = CommandLine.arguments.firstIndex(of: "--board"), CommandLine.arguments.count > i + 2 {
  struct Agents: Decodable { var agents: [EngineAgent] }
  let feed = try! Feed.decode(Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[i + 1])))
  let agents = BallRules.attach(try! EngineEvent.decoder.decode(Agents.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[i + 2]))).agents, to: feed.topics)
  let seen = Dictionary(agents.map { ($0.id, $0.lastSeq) }, uniquingKeysWith: max) // as if every turn were read
  let placed = feed.topics.compactMap { t in BallRules.of(t, agents: agents, seen: seen).map { (t, $0.ball, $0.why) } }
  for ball in Ball.allCases {
    let rows = placed.filter { $0.1 == ball }.sorted { ($0.2, $0.0.minutes) < ($1.2, $1.0.minutes) }
    print("\n\(ball.title) (\(rows.count))")
    for (t, _, why) in rows { print("  #\(t.id) \(t.title.prefix(60)) · \(BallRules.line(t, why: why, agents: agents).prefix(110))") }
  }
  exit(0)
}
var failed = 0
func check(_ name: String, _ ok: Bool, _ got: @autoclosure () -> Any = "") {
  print("\(ok ? "ok  " : "FAIL") \(name)\(ok ? "" : " (got \(got()))")")
  if !ok { failed += 1 }
}

// The checks read the French texts: French whatever the Mac's language; English is checked where it is set.
L10n.language = "fr"
L10n.language = "en"
check("l10n: English gives a translation, the French text when it has none, and formats arguments",
      InboxCore.tr("Rien ne t’attend.") == "Nothing waits for you." && InboxCore.tr("Texte sans traduction") == "Texte sans traduction"
      && InboxCore.tr("#%d remis comme avant", 12) == "#12 restored")
L10n.language = "fr"
check("l10n: French gives the text itself", InboxCore.tr("Rien ne t’attend.") == "Rien ne t’attend.")

// Log parsing
let log = """
2026-12-14T09:00:00.000Z assigned: Assigné à toi (Dev)
2026-12-15T10:00:00.000Z comment: Commentaire sur ton ticket : première ligne
deuxième ligne du commentaire

2026-12-15T11:00:00.000Z status: Statut de ton ticket, Lifecycle : 🔨 Ongoing → 💻 In Code Review
"""
let e = Entry.parse(log)
check("log: one entry per event, a comment's extra lines stay with it", e.count == 3, e.count)
check("log: comment body keeps its lines", e[1].body == "première ligne\ndeuxième ligne du commentaire", e[1].body ?? "nil")
check("log: comment headline", e[1].headline == "Commentaire sur ton ticket", e[1].headline)
check("log: status reads as one line", e[2].headline == "Statut : 🔨 Ongoing → 💻 In Code Review" && e[2].body == nil, e[2].headline)
check("log: dates parsed", e.allSatisfy { $0.date != nil })
check("log: assigned keeps its detail", e[0].headline == "Assigné à toi (Dev)", e[0].headline)

// Titles
let tagged = Topic(id: 1, title: "[Security PF-5] Écran OAuth")
check("tag split from the title", tagged.tag == "Security PF-5" && tagged.bareTitle == "Écran OAuth", "\(tagged.tag ?? "nil") / \(tagged.bareTitle)")
check("no tag, title untouched", Topic(id: 1, title: "Make it resizable").tag == nil)
check("a title that is only a tag stays whole", Topic(id: 1, title: "[WIP]").bareTitle == "[WIP]")

// Next step, by priority
let now = Clock.parse("2026-12-15T12:00:00.000Z")!
func next(_ t: Topic) -> NextStep { NextStep.of(t, now: now) }
let waiting = Agent(id: 7, kind: "fix", rank: 5, statusAt: "2026-12-15T11:36:00.000Z")
let n1 = next(Topic(id: 1, title: "t", unread: true, notionClosed: true, agents: [waiting]))
check("a waiting agent comes first", n1.action == .goAgent(7) && n1.tone == .blue, n1)
check("waiting since, in the subtitle", n1.subtitle.hasPrefix("Depuis 24 min"), n1.subtitle)
check("a failed agent next", next(Topic(id: 1, title: "t", agents: [Agent(id: 3, kind: "fix", rank: 4)])).tone == .red)
check("closed in Notion → done", next(Topic(id: 1, title: "t", unread: true, notionStatus: "Solved", notionClosed: true)).action == .done)
let unread = next(Topic(id: 1, title: "t", unread: true, log: log))
check("unread → Notion, headline of the last event", unread.action == .openNotion && unread.title == "Nouveau : statut : 🔨 Ongoing → 💻 In Code Review", unread.title)
check("working agent → watch it", next(Topic(id: 1, title: "t", agents: [Agent(id: 2, kind: "fix", rank: 3)])).action == .goAgent(2))
check("resumable agent → resume", next(Topic(id: 1, title: "t", agents: [Agent(id: 2, kind: "fix", rank: 1)])).button == "Reprendre l’agent")
check("nothing going on → analyse, never fix", next(Topic(id: 1, title: "t")).action == .analyse)
check("closed ticket → reopen", next(Topic(id: 1, title: "t", state: "done", agents: [waiting])).action == .reopen)

// Feed decoding
let json = #"{"poll_minutes":1,"topics":[{"id":5,"title":"T","url":"u","state":"doing","section":"doing","unread":false,"kind":"comment","minutes":3,"notion_status":"","notion_closed":false,"muted":false,"log":"","agents":[{"id":1,"kind":"fix","rank":3,"started_at":"2026-12-15T10:00:00.000Z","status_at":null}],"prs":[{"number":9,"url":"https://github.com/o/r/pull/9"}]}]}"#
let feed = try? Feed.decode(Data(json.utf8))
check("feed decodes agents and PRs", feed?.topics.first?.agents.first?.startedAt != nil && feed?.topics.first?.prs.first?.number == 9)
check("PR labels", PR(number: 1, url: "", state: "open", draft: true).stateLabel == "brouillon" && PR(number: 1, url: "", state: "merged").stateLabel == "fusionnée")
let red = PR(number: 23559, url: "", state: "open", draft: false, checks: "fail", review: "changes")
check("pr: finds a PR by status or number", red.matches("failing") && red.matches("changes") && red.matches("open") && red.matches("2355")
      && !red.matches("merged") && !PR(number: 2, url: "", state: "merged", checks: "fail").matches("failing"))

// Search: filters and words
func found(_ q: String, _ t: Topic) -> Bool { SearchQuery.parse(q).matches(t) }
let fixing = Topic(id: 120, title: "[Security PF-5] Écran OAuth", state: "doing", section: "you", minutes: 5000,
                   notionStatus: "In Code Review", agents: [Agent(id: 1, kind: "fix", rank: 5)],
                   prs: [PR(number: 23614, url: "https://github.com/o/r/pull/23614")])
let quiet = Topic(id: 7, title: "Run modal layout", unread: true, kind: "mention", minutes: 30, notionStatus: "Solved", notionClosed: true)
check("pr:23614 finds its ticket", found("pr:23614", fixing) && !found("pr:23614", quiet))
check("pr:any / pr:none", found("pr:any", fixing) && found("pr:none", quiet) && !found("pr:none", fixing))
check("agent:blocked, agent:none, agent:fix", found("agent:blocked", fixing) && found("agent:none", quiet) && found("agent:fix", fixing))
check("agent:waiting,failed is an or", found("agent:failed,waiting", fixing))
check("notion:open / notion:closed / notion:review", found("notion:open", fixing) && found("notion:closed", quiet) && found("notion:review", fixing))
check("is:unread is:stale is:doing", found("is:unread", quiet) && found("is:stale", Topic(id: 9, title: "x", minutes: 5000)) && !found("is:stale", fixing) && found("is:doing", fixing) && !found("is:doing", quiet))
check("filters and words combine", found("oauth agent:blocked", fixing) && !found("oauth agent:none", fixing))
check("-agent:any negates", found("-agent:any", quiet) && !found("-agent:any", fixing))
check("age:>3j and age:<1h", found("age:>3j", fixing) && found("age:<1h", quiet) && !found("age:>3j", quiet))
check("tag: and event:", found("tag:security", fixing) && found("event:mention", quiet))
check("accents and case ignored", found("ECRAN", fixing) && found("notion:REVIEW", fixing))
check("#120 is the id, a bare number also finds a PR", found("#120", fixing) && !found("#12", fixing) && found("2361", fixing))
check("unknown key stays a word", SearchQuery.parse("http://x foo:bar").words.count == 2)
check("closed tickets wanted only when looked for", !SearchQuery.parse("agent:blocked").wantsClosed && SearchQuery.parse("pr:1").wantsClosed && SearchQuery.parse("is:done").wantsClosed)
check("matched PR for its row", SearchQuery.parse("pr:2361").matchedPR(fixing)?.number == 23614)

// Suggestions
let s1 = SearchQuery.suggestions(for: "oauth ag")
check("a key is offered while typing it", s1.map(\.query) == ["oauth agent:", "oauth age:"], s1.map(\.query))
let s2 = SearchQuery.suggestions(for: "agent:w")
check("then its values", s2.map(\.query) == ["agent:waiting ", "agent:working "], s2.map(\.query))
check("after a comma, the next value", SearchQuery.suggestions(for: "agent:waiting,f").first?.query == "agent:waiting,failed ")
check("negation kept", SearchQuery.suggestions(for: "-pr:n").first?.query == "-pr:none ")
check("empty field → ready-made combinations", SearchQuery.suggestions(for: "").first?.query == "agent:blocked ")
check("nothing after a space", SearchQuery.suggestions(for: "agent:waiting ").isEmpty)

// Engine transcript
func ev(_ seq: Int, _ type: String, _ json: String) -> EngineEvent {
  let raw = #"{"agent_id":1,"seq":\#(seq),"type":"\#(type)","at":"","data":\#(json)}"#
  return try! EngineEvent.decoder.decode(EngineEvent.self, from: Data(raw.utf8))
}
var tr = Transcript()
for e in [
  ev(1, "user", #"{"text":"/ticket u"}"#), ev(2, "init", #"{"model":"claude-opus-5-5"}"#),
  ev(3, "text", #"{"text":"Je regarde."}"#),
  ev(4, "tool", #"{"id":"t1","name":"Read","input":{"file_path":"src/csp.js"}}"#),
  ev(5, "tool_result", #"{"tool_use_id":"t1","is_error":false,"preview":"export …"}"#),
  ev(6, "tool", #"{"id":"t2","name":"Bash","input":{"command":"npx vitest run\nsecond line","description":"tests"}}"#),
  ev(7, "permission", #"{"request_id":"r1","tool":"Bash","input":{"command":"npx vitest run"}}"#),
  ev(8, "permission", #"{"request_id":"r2","tool":"AskUserQuestion","input":{"questions":[{"question":"Portée ?","header":"Scope","multiSelect":false,"options":[{"label":"Une route","description":"a"},{"label":"Deux","description":"b"}]}]}}"#),
  ev(9, "status", #"{"status":"input"}"#),
] { tr.apply(e) }
check("transcript: model and status", tr.model == "claude-opus-5-5" && tr.status == "input", "\(tr.model ?? "nil") \(tr.status)")
check("transcript: tool result lands on its call", tr.items.contains { if case .tool(_, "t1", "Read", "src/csp.js", .ok, "export …") = $0 { return true }; return false })
check("transcript: running tool, command on one line", tr.items.contains { if case .tool(_, "t2", _, "npx vitest run", .running, _) = $0 { return true }; return false })
check("transcript: a held call and a question wait", tr.waiting.count == 2, tr.waiting.count)
if case .question(_, _, let qs, _, _) = tr.waiting[1] {
  check("transcript: question options parsed", qs.first?.options.map(\.label) == ["Une route", "Deux"], qs)
} else { check("transcript: AskUserQuestion becomes a question", false, tr.waiting[1]) }
tr.apply(ev(10, "answer", #"{"request_id":"r1","allow":false}"#))
tr.apply(ev(10, "text", #"{"text":"doublon"}"#))
check("transcript: an answer resolves its request only", tr.waiting.count == 1 && tr.items.contains { if case .permission(_, "r1", _, _, _, false) = $0 { return true }; return false })
check("transcript: an event already applied is ignored", !tr.items.contains { if case .text(_, "doublon") = $0 { return true }; return false })
tr.apply(ev(11, "result", #"{"subtype":"success","turns":3,"duration_ms":4200}"#))
check("transcript: result keeps turns and seconds", tr.items.last == .result(seq: 11, ok: true, turns: 3, seconds: 4.2), tr.items.last!)
let answered = Transcript.answering(.object(["questions": .array([])]), ["Portée ?": "Deux"])
check("answering keeps the questions and adds the answers", (answered["answers"] as? [String: String]) == ["Portée ?": "Deux"] && answered["questions"] != nil)
let agents = try! EngineEvent.decoder.decode([EngineAgent].self, from: Data(#"[{"id":3,"topic_id":120,"kind":"fix","status":"input","started_at":"x","status_at":null,"cwd":"/w","title":"T","last_seq":9,"pending":["r1"]}]"#.utf8))
check("engine agents decode", agents.first?.topicId == 120 && agents.first?.pending == ["r1"], agents)


// Markdown blocks and highlighting
let md = Markdown.blocks("# Plan\nVoici :\n```ts\nconst a = 1; // un\n```\n---\nfin")
check("markdown: heading, prose, code, rule, prose", md == [.heading(level: 1, text: "Plan"), .text("Voici :"), .code(language: "ts", code: "const a = 1; // un"), .rule, .text("fin")])
check("markdown: an unclosed fence is still code", Markdown.blocks("```\nx") == [.code(language: nil, code: "x")])
let tk = Highlight.tokens("const a = \"x // y\"; // c", language: "c")
check("highlight: a comment inside a string stays string", tk.map(\.kind) == [.keyword, .string, .comment], tk.map(\.kind))
check("highlight: diff lines", Highlight.tokens("--- a\n-old\n+new", language: "diff").map(\.kind) == [.meta, .removed, .added])
check("highlight: bash command, flag, variable", Highlight.tokens("git log --oneline $REF", language: "bash").map(\.kind) == [.keyword, .meta, .type])
check("language: guessed json and diff", Highlight.language(nil, "{\"a\": 1}") == "json" && Highlight.language(nil, "@@ -1 +1 @@") == "diff" && Highlight.language(nil, "hello") == nil)

let rich = Markdown.blocks("Intro\nsuite\n\n- un\n  - deux\n1. trois\n> note\n| a | b |\n|---|---|\n| 1 | 2 |")
check("markdown: paragraph, list, quote, table", rich == [.text("Intro\nsuite"), .list([ListItem(depth: 0, marker: nil, text: "un"), ListItem(depth: 1, marker: nil, text: "deux"), ListItem(depth: 0, marker: "1.", text: "trois")]), .quote("note"), .table(header: ["a", "b"], rows: [["1", "2"]])], rich)

// The ticket's actions: one list for the panel and the IDE
let open = Topic(id: 1, title: "t", agents: [Agent(id: 2, kind: "fix", rank: 5)])
let panelActions = TicketActions.of(open), ideActions = TicketActions.of(open, inIDE: true)
check("actions: the IDE has the panel's list, less opening the IDE", panelActions.filter { $0.op != .openIDE } == ideActions)
let keys = panelActions.map(\.key).filter { !$0.isEmpty }
check("actions: no key is used twice", Set(keys).count == keys.count, keys)
check("actions: ↵ is the suggested next step", panelActions.first?.key == "↵" && panelActions.first?.op == .next(NextStep.of(open).action))
check("actions: a waiting agent's step opens it", NextStep.of(open).action == .goAgent(2))

// A request waiting for the user is pinned, an answered one goes back to the history
var pinned = Transcript()
pinned.apply(EngineEvent(agentId: 1, seq: 1, type: "permission", data: .object(["request_id": .string("r1"), "tool": .string("Write"), "input": .object([:])])))
check("a held call waits for Alex", pinned.items.last?.waiting == true)
pinned.apply(EngineEvent(agentId: 1, seq: 2, type: "answer", data: .object(["request_id": .string("r1"), "allow": .bool(true)])))
check("once answered it no longer waits", pinned.items.contains { $0.waiting } == false, pinned.items)

// The conversation leaves out a restart's empty turns and repeated notes
let noisy: [TranscriptItem] = [.note(seq: 1, text: "Le moteur a redémarré"), .result(seq: 2, ok: true, turns: 0, seconds: 0),
  .note(seq: 3, text: "Le moteur a redémarré"), .text(seq: 4, text: "ok"), .result(seq: 5, ok: true, turns: 3, seconds: 9)]
check("empty turns and repeated notes are left out", TranscriptItem.calm(noisy).map(\.id) == [1, 4, 5], TranscriptItem.calm(noisy).map(\.id))
// An agent is named after the user's first message, else its kind and number
check("an agent takes its label as name", AgentNames.display(9001, kind: "fix", label: "le lien expire quand ?", startedAt: nil) == "le lien expire quand ?")
check("without one it reads its kind and number", AgentNames.display(9001, kind: "chat", label: nil, startedAt: nil) == "discussion #9001")

// Three tool calls in a row fold into one block, two stay as rows; an allowed call is not drawn twice
func tool(_ seq: Int, _ name: String = "Bash") -> TranscriptItem { .tool(seq: seq, id: "t\(seq)", name: name, summary: "ls", state: .ok, output: "") }
let run: [TranscriptItem] = [tool(1), tool(2), tool(3), .text(seq: 4, text: "x"), tool(5), tool(6)]
check("three tools fold, two stay rows", TranscriptItem.blocks(run.map { if case .tool(let s, let i, _, let sum, let st, let o) = $0 { return .tool(seq: s, id: i, name: "Read", summary: sum, state: st, output: o) }; return $0 }).map(\.id) == [1, 4, 5, 6])
check("commands between two messages fold, even two", TranscriptItem.blocks(run).map(\.id) == [1, 4, 5], TranscriptItem.blocks(run).map(\.id))
check("one command folds too: the line says what ran", TranscriptItem.blocks([tool(1)]).first.map { if case .tools = $0 { return true }; return false } == true)
check("one or two reads stay rows", TranscriptItem.blocks([tool(1, "Read"), tool(2, "Grep")]).count == 2)
let failedRun: [TranscriptItem] = [tool(1), .tool(seq: 2, id: "t2", name: "Bash", summary: "npm test", state: .failed, output: "1 failing"), tool(3)]
check("a failed command never hides: it breaks the run, whole", TranscriptItem.blocks(failedRun).map(\.id) == [1, 2, 3]
  && TranscriptItem.blocks(failedRun)[1] == .item(failedRun[1]), TranscriptItem.blocks(failedRun).map(\.id))
var sh = Transcript()
sh.apply(EngineEvent(agentId: 1, seq: 1, type: "tool", data: .object(["id": .string("t1"), "name": .string("Bash"), "input": .object(["command": .string("cd x &&\\\n  npm test")])])))
check("a command is kept whole", sh.commands["t1"] == "cd x &&\\\n  npm test", sh.commands)
let allowed: [TranscriptItem] = [tool(1, "Write"), .permission(seq: 2, request: "r", tool: "Write", summary: "ls", input: .null, resolved: true),
  .permission(seq: 3, request: "s", tool: "Write", summary: "ls", input: .null, resolved: false)]
check("an allowed call shows once, a refusal stays", TranscriptItem.calm(allowed).map(\.id) == [1, 3], TranscriptItem.calm(allowed).map(\.id))

// A held call keeps the engine's reason, by request
var why = Transcript()
why.apply(EngineEvent(agentId: 1, seq: 1, type: "permission", data: .object(["request_id": .string("r9"), "tool": .string("Write"), "input": .object([:]), "reason": .string("écrit hors du worktree")])))
check("a held call says why it waits", why.reasons["r9"] == "écrit hors du worktree", why.reasons)
var keep = Transcript()
keep.apply(EngineEvent(agentId: 1, seq: 1, type: "proposal", data: .object(["id": .string("k1"), "reason": .string("Retenir pour les prochains agents ?"),
  "actions": .array([.object(["topic_id": .number(0), "title": .string(""), "op": .string("remember"), "text": .string("Stack sur 55001"), "when": .string("agent:fix")])])])))
check("a rule to keep reads who it goes to", keep.items.contains { if case .proposal(_, "k1", _, let a, nil) = $0 { return a.first?.label() == "Pour tes agents fix" && a.first?.text == "Stack sur 55001" }; return false }
  && ProposedAction.scopeLabel("agent:chat") == "Pour tes agents de discussion" && ProposedAction.scopeLabel("global") == "Pour tous tes agents", keep.items)
// The assistant assigns the user and starts a pilot in one card; applied, the pilot comes back as a link.
var piloted = Transcript()
piloted.apply(EngineEvent(agentId: 1, seq: 1, type: "proposal", data: .object(["id": .string("p1"), "reason": .string("Même cause"), "actions": .array([
  .object(["topic_id": .number(3), "title": .string("Export"), "op": .string("assign")]),
  .object(["topic_id": .number(0), "title": .string("Import"), "op": .string("assign"), "text": .string("https://notion.so/x")]),
  .object(["topic_id": .number(3), "title": .string("Exports"), "op": .string("pilot"), "text": .string("go"), "topics": .array([.number(3), .number(5)])])])])))
piloted.apply(EngineEvent(agentId: 1, seq: 2, type: "assigned", data: .object(["topic_id": .number(3), "changed": .bool(true)])))
piloted.apply(EngineEvent(agentId: 1, seq: 3, type: "pilot_started", data: .object(["id": .number(42), "name": .string("Exports")])))
let pilotCard: [ProposedAction] = piloted.items.compactMap { if case .proposal(_, _, _, let a, _) = $0 { return a }; return nil }.first ?? []
check("assign and pilot: one card says the pilot and its tickets, assigned ones counted once",
  ProposedAction.headline(pilotCard) == "M’assigner et lancer le pilote « Exports » sur 3 tickets"
  && Set(pilotCard.map(\.id)).count == 3 && pilotCard.last?.topics == [3, 5]
  && ProposedAction.headline([ProposedAction(topicId: 3, title: "Export", op: "assign")]) == "M’assigner #3 Export dans Notion"
  && ProposedAction.headline([ProposedAction(topicId: 3, title: "Solo", op: "pilot", text: "go", topics: [3])]) == "Lancer le pilote « Solo » sur 1 ticket"
  && ProposedAction.headline([ProposedAction(topicId: 3, title: "a", op: "assign"), ProposedAction(topicId: 4, title: "b", op: "assign")]) == "M’assigner 2 tickets dans Notion",
  ProposedAction.headline(pilotCard) ?? "")
check("a started pilot is a link in the conversation, the assignment a note",
  piloted.items.contains { if case .pilotStarted(3, 42, "Exports") = $0 { return true }; return false }
  && piloted.items.contains { if case .note(2, "Assigné à #3 dans Notion") = $0 { return true }; return false }, piloted.items)
var learnt = Transcript()
learnt.apply(EngineEvent(agentId: 1, seq: 1, type: "permission", data: .object(["request_id": .string("p1"), "tool": .string("Bash"), "input": .object([:]), "learn": .string("git push (jamais vers main, jamais en force)")])))
learnt.apply(EngineEvent(agentId: 1, seq: 2, type: "allowed", data: .object(["tool": .string("Bash"), "memory": .number(3), "text": .string("gh pr edit")])))
check("a learnable call offers its rule, a call let through says which rule", learnt.learns["p1"] == "git push (jamais vers main, jamais en force)"
  && learnt.items.contains { if case .note(_, "Autorisé par ta règle « gh pr edit »") = $0 { return true }; return false }, learnt.items)

// parent: finds tickets by their parent's title
let child = Topic(id: 7, title: "Bug", parent: "Workflows v2")
check("parent: finds by the parent's title", found("parent:workflows", child) && !found("parent:none", child) && found("parent:none", Topic(id: 8, title: "x")))

// Terminal colors in a command's output become colors, the codes disappear
let ansi = Ansi.runs("\u{1B}[36m[fastify]\u{1B}[0m ok [33mwarn[0m")
check("ANSI codes become colors, not text", ansi.map(\.text).joined() == "[fastify] ok warn" && ansi.first?.tone == .cyan && ansi.last?.tone == .amber, ansi)

// People: by: is who raised it, people: anyone on it; both suggest the names found on the tickets
var sacha = Topic(id: 30, title: "Retour"); sacha.by = ["Sacha Martin"]; sacha.people = ["Sacha Martin", "Alex"]
var dev = Topic(id: 31, title: "Autre"); dev.people = ["Sacha Martin"]
check("by: matches who raised it", SearchQuery.parse("by:sach").matches(sacha) && !SearchQuery.parse("by:sach").matches(dev))
check("people: matches anyone on it", SearchQuery.parse("people:sacha").matches(dev) && !SearchQuery.parse("people:zoe").matches(dev))
let ns = SearchQuery.suggestions(for: "people:s", topics: [sacha, dev])
check("people: suggests names", ns.first?.query == "people:sacha " && ns.first?.hint == "Sacha Martin · 2 tickets en cours", ns)
var gone = Topic(id: 32, title: "Fini", state: "done"); gone.by = ["Zoé Roux"]; gone.people = ["Zoé Roux", "Sacha Martin"]
let openNames = SearchQuery.suggestions(for: "people:", topics: [sacha, dev, gone])
check("only open tickets count, people with none left are not offered", openNames.map(\.query) == ["people:sacha ", "people:alex "] && openNames.first?.hint == "Sacha Martin · 2 tickets en cours", openNames)

// A context note's brief, by its opener: the engine's English prompts first, the French ones of older transcripts too.
func contextNote(_ text: String) -> String? {
  var t = Transcript()
  t.apply(EngineEvent(agentId: 9, seq: 1, type: "context", data: .object(["text": .string(text)])))
  if case .note(_, let n)? = t.items.first { return n }
  return nil
}
let pilotNote = "Pilote : il a la file et ta consigne, il propose un plan avant de lancer"
let crewNote = "Crew lit toute l’inbox et te propose des rangements, sans rien changer seul"
check("context note: the pilot's and the assistant's briefs, in English and French",
      contextNote("You are the pilot of a queue of Alex's tickets.") == pilotNote && contextNote("Tu es le pilote d'une file") == pilotNote
      && contextNote("You are Alex's assistant on their inbox of Notion tickets.") == crewNote && contextNote("Tu es l'assistant de Alex") == crewNote
      && contextNote("Fix the Notion ticket") != pilotNote && contextNote("Fix the Notion ticket") != crewNote,
      [contextNote("You are the pilot of a queue of Alex's tickets."), contextNote("You are Alex's assistant on their inbox of Notion tickets.")])
// Pilots: a child's report and the pilot's brief are set apart from the user's words; the queue's phases
var pt = Transcript()
pt.apply(EngineEvent(agentId: 9, seq: 1, type: "context", data: .object(["text": .string("Tu es le pilote d'une file")])))
pt.apply(EngineEvent(agentId: 9, seq: 2, type: "child", data: .object(["text": .string("[Agent 12 sur #125 « Bug » : tour fini (input). Son dernier message :]\nPR ouverte."), "topic_id": .number(125), "status": .string("input")])))
pt.apply(EngineEvent(agentId: 9, seq: 3, type: "child", data: .object(["text": .string("[La file reprend]"), "resumed": .bool(true)])))
var ct = Transcript()
ct.apply(EngineEvent(agentId: 12, seq: 1, type: "user", data: .object(["text": .string("Regarde aussi #126"), "from": .string("pilot")])))
check("a child's report is a report, not Alex's message", pt.items == [
  .note(seq: 1, text: "Pilote : il a la file et ta consigne, il propose un plan avant de lancer"),
  .report(seq: 2, title: "#125 · l’agent a fini son tour", text: "PR ouverte."), .note(seq: 3, text: "La file reprend")], pt.items)
check("the pilot's brief to a child is a report", ct.items == [.report(seq: 1, title: "Consigne du pilote", text: "Regarde aussi #126")], ct.items)
check("queue phases", [PilotItem(topicId: 1), PilotItem(topicId: 2, state: "started", childId: 5, childStatus: "working"),
  PilotItem(topicId: 3, state: "started", childId: 6, childStatus: "input", waiting: true), PilotItem(topicId: 4, state: "started", childId: 7, childStatus: "input"),
  PilotItem(topicId: 5, state: "handled")].map(\.phase) == [.todo, .working, .waiting, .reported, .handled])
let pq = try! EngineEvent.decoder.decode(PilotQueue.self, from: Data(#"{"name":"Retours","query":"by:c","parallel":1,"paused":false,"total":2,"done":1,"items":[{"topic_id":5,"pos":0,"state":"handled","child_id":3,"note":"PR #1","title":"T","notion_status":"","topic_state":"doing","child_status":"input","child_kind":"fix","waiting":false}]}"#.utf8))
check("a pilot's queue decodes", pq.items.first?.note == "PR #1" && pq.done == 1, pq)
let pa = try! EngineEvent.decoder.decode([EngineAgent].self, from: Data(#"[{"id":9,"topic_id":null,"kind":"pilot","status":"input","started_at":"x","last_seq":3,"pending":[],"parent_id":null,"pilot":{"name":"Retours","query":null,"parallel":2,"paused":false,"total":4,"done":1}}]"#.utf8))
check("a pilot agent has no ticket", pa.first?.topicId == nil && pa.first?.pilot?.parallel == 2, pa)

// A pilot's plan: the queue reads by wave, unplanned last; each ticket's zone in a word
let plan = PilotQueue(name: "R", parallel: 2, paused: false, total: 3, done: 0, items: [
  PilotItem(topicId: 1, wave: 2, area: ["src/field/Input.tsx"], afterTopic: 2), PilotItem(topicId: 2, wave: 1, area: ["src/field/", "src/x.ts"]),
  PilotItem(topicId: 3)])
check("waves in order, unplanned last", plan.waves.map(\.wave) == [1, 2, nil] && plan.waves[0].items.first?.zone == "field +1" && plan.waves[1].items.first?.zone == "Input.tsx", plan.waves.map(\.wave))
check("set_plan in words", Transcript.summary("mcp__pilot__set_plan", .object(["items": .array([.object(["wave": .number(1)]), .object(["wave": .number(2)]), .object(["wave": .number(1)])])])) == "3 tickets en 2 vagues")

// "Nouveau ticket": a one-line title makes a ticket, anything longer goes to the drafting agent; the last base comes back
check("a title is one ticket", !NewTicket.isDraft("  Export CSV coupe les accents \n"))
check("several lines or a long text are cut into tickets", NewTicket.isDraft("Bug 1\nBug 2") && NewTicket.isDraft(String(repeating: "a", count: 141)))
let nb = [NotionBase(id: "a", title: "Stories"), NotionBase(id: "b", title: "Roadmap")]
check("the base used last, while still watched", NewTicket.base(nb, last: "b") == "b" && NewTicket.base(nb, last: "gone") == "a" && NewTicket.base([], last: "b") == nil)
let made = try! EngineEvent.decoder.decode(CreatedTicket.self, from: Data(#"{"topic_id":155,"title":"Export","existed":false}"#.utf8))
check("the engine's answer decodes", made == CreatedTicket(topicId: 155, title: "Export", existed: false), made)
check("a drafter is named by what it does", AgentNames.display(70, kind: "tickets", label: "Découpe ce texte en tickets Notion", startedAt: nil) == "Nouveaux tickets #70")

// Inbox IDE 2's scopes: what waits on the user, most urgent first; a finished turn is news until they have seen it
func ag(_ json: String) -> EngineAgent { try! EngineEvent.decoder.decode(EngineAgent.self, from: Data(json.utf8)) }
let asking = ag(#"{"id":1,"topic_id":10,"kind":"fix","status":"input","started_at":"x","last_seq":9,"pending":["r1"],"suite":"ton go"}"#)
let done = ag(#"{"id":2,"topic_id":11,"kind":"fix","status":"input","started_at":"x","last_seq":9,"pending":[],"suite":"captures dans la PR"}"#)
let busy = ag(#"{"id":3,"topic_id":12,"kind":"fix","status":"working","started_at":"x","last_seq":4,"pending":[]}"#)
let all = [asking, done, busy]
check("a held request waits on Alex first", ScopeRules.reason(Topic(id: 10, title: "a"), agents: all, seen: [:])?.0 == .request)
check("a finished turn he has not seen is news", ScopeRules.reason(Topic(id: 11, title: "b"), agents: all, seen: [2: 5])?.0 == .finished)
check("seen, it waits no more", ScopeRules.reason(Topic(id: 11, title: "b"), agents: all, seen: [2: 9]) == nil)
check("an agent born since, never opened, is news", ScopeRules.reason(Topic(id: 11, title: "b"), agents: all, seen: [:])?.0 == .finished)
let proposing = try! EngineEvent.decoder.decode([EngineAgent].self, from: Data(#"[{"id":7,"topic_id":13,"kind":"chat","status":"input","started_at":"x","last_seq":4,"pending":[],"proposals":[{"id":"p2","reason":"Créer link-pr"},{"id":"p1","reason":"Rappel lundi"}]}]"#.utf8))
let proposal = ScopeRules.reason(Topic(id: 13, title: "d"), agents: proposing, seen: [7: 4])
check("an agent's open card waits on Alex, said with its reason", proposal?.0 == .proposal
  && ScopeRules.line(Topic(id: 13, title: "d"), reason: .proposal, agent: proposal?.1) == "Rappel lundi", proposal as Any)
// Opening a ticket for a request lands on the agent asking: requests before cards, the oldest ask first
let newer = ag(#"{"id":21,"topic_id":30,"kind":"fix","status":"input","started_at":"x","last_seq":3,"pending":["r2"],"pending_since":"2026-12-18T10:05:00.000Z"}"#)
let older = ag(#"{"id":22,"topic_id":30,"kind":"chat","status":"input","started_at":"x","last_seq":3,"pending":["r3"],"pending_since":"2026-12-18T09:00:00.000Z"}"#)
let carder = ag(#"{"id":20,"topic_id":30,"kind":"analyse","status":"input","started_at":"x","last_seq":3,"pending":[],"proposals":[{"id":"c2","at":"2026-12-18T11:00:00.000Z"},{"id":"c1","at":"2026-12-18T08:00:00.000Z"}]}"#)
let carder2 = ag(#"{"id":23,"topic_id":30,"kind":"fix","status":"input","started_at":"x","last_seq":3,"pending":[],"proposals":[{"id":"c3","at":"2026-12-18T08:30:00.000Z"}]}"#)
let endedAsker = ag(#"{"id":19,"topic_id":30,"kind":"fix","status":"ended","started_at":"x","last_seq":3,"pending":["r0"],"pending_since":"2026-12-18T07:00:00.000Z"}"#)
check("asking: the oldest request among several agents", ScopeRules.asking([newer, carder, older, endedAsker])?.id == 22, ScopeRules.asking([newer, carder, older, endedAsker])?.id as Any)
check("asking: a request before an older card", ScopeRules.asking([carder, newer])?.id == 21)
check("asking: among cards, the agent whose oldest card came first", ScopeRules.asking([carder2, carder])?.id == 20)
check("asking: no time known, the oldest agent; nobody asking, none", ScopeRules.asking([ag(#"{"id":9,"topic_id":1,"kind":"fix","status":"input","started_at":"x","last_seq":1,"pending":["a"]}"#),
  ag(#"{"id":8,"topic_id":1,"kind":"fix","status":"input","started_at":"x","last_seq":1,"pending":["b"]}"#)])?.id == 8 && ScopeRules.asking([done, busy]) == nil)
check("the T'attend row speaks for the agent asking longest", ScopeRules.reason(Topic(id: 30, title: "f"), agents: [newer, carder, older], seen: [:]).map { ($0.0, $0.1?.id) }.map { $0 == (.request, 22) } == true)
check("the panel hands Crew a request with its agent, old links unchanged",
      InboxLinks.ide(topic: 30, "agent", agent: 21, request: true) == "inbox-ide://topic/30?do=agent&agent=21&request=1"
      && InboxLinks.ide(topic: 30, "agent", agent: 21) == "inbox-ide://topic/30?do=agent&agent=21" && InboxLinks.ide(topic: 30, "open") == "inbox-ide://topic/30?do=open")
check("Répondre dans l’IDE answers the waiting agent only", NextStep.answers(Topic(id: 1, title: "", agents: [Agent(id: 2, kind: "fix", rank: 5)]), agent: 2)
  && !NextStep.answers(Topic(id: 1, title: "", agents: [Agent(id: 2, kind: "fix", rank: 3)]), agent: 2))
check("a card says what applying it does, before why", ProposedAction.headline([ProposedAction(topicId: 147, title: "", op: "remind", when: "prod", text: "vérifier le X")]) == "vérifier le X"
  && ProposedAction.headline([ProposedAction(topicId: 147, title: "", op: "remind", when: "prod")]) == "Rappel quand c’est en prod"
  && Transcript.requestHeadline("Bash", .object(["command": .string("git push -u origin x")])) == "Lancer git push -u origin x"
  && ProposedAction.headline([ProposedAction(topicId: 0, title: "Réparer les tests", op: "build")]) == "Confier à un agent : « Réparer les tests »"
  && ProposedAction.headline([ProposedAction(topicId: 0, title: "", op: "remember", when: "agent:chat", text: "Stack sur 55001")]) == "Retenir « Stack sur 55001 »"
  && ProposedAction.headline([ProposedAction(topicId: 3, title: "a", op: "done"), ProposedAction(topicId: 4, title: "b", op: "done")]) == "2 tickets → Terminé"
  && ProposedAction.headline([ProposedAction(topicId: 3, title: "", op: "done")], title: { _ in "Export CSV" }) == "#3 Export CSV → Terminé", "headline")
check("an agent with no cards decodes as before", agents.first?.openProposals.isEmpty == true)
check("a working agent does not wait on him", ScopeRules.reason(Topic(id: 12, title: "c"), agents: all, seen: [:]) == nil && ScopeRules.working(Topic(id: 12, title: "c"), agents: all))
let merged = Topic(id: 13, title: "d", section: "doing", notionStatus: "Ongoing", prs: [PR(number: 5, url: "", state: "merged")])
check("a merged PR on an open ticket waits for its closing", ScopeRules.reason(merged, agents: [], seen: [:])?.0 == .merged)
check("the merged line names Notion's status", ScopeRules.line(merged, reason: .merged, agent: nil) == "PR #5 mergée · Notion « Ongoing »", ScopeRules.line(merged, reason: .merged, agent: nil))
check("a done ticket waits on nobody", ScopeRules.reason(Topic(id: 13, title: "d", state: "done", prs: [PR(number: 5, url: "", state: "merged")]), agents: [], seen: [:]) == nil)
check("red CI", ScopeRules.reason(Topic(id: 14, title: "e", prs: [PR(number: 6, url: "", state: "open", checks: "fail")]), agents: [], seen: [:])?.0 == .ciRed)
check("the row speaks the agent's Suite", ScopeRules.line(Topic(id: 11, title: "b"), reason: .finished, agent: done) == "captures dans la PR")
check("PR groups", ScopeRules.prGroup(Topic(id: 1, title: "", prs: [PR(number: 1, url: "", state: "open", draft: false, checks: "pass", review: "approved")])) == "Prêtes à merger"
  && ScopeRules.prGroup(Topic(id: 1, title: "", prs: [PR(number: 1, url: "", state: "open", draft: true)])) == "Brouillons")
check("scopes: new holds unread and À toi, doing and todo their sections", ScopeRules.inScope(.new, Topic(id: 1, title: "", unread: true))
  && ScopeRules.inScope(.new, Topic(id: 1, title: "", section: "you")) && ScopeRules.inScope(.doing, Topic(id: 1, title: "", section: "doing"))
  && !ScopeRules.inScope(.todo, Topic(id: 1, title: "", state: "done", section: "todo")))
check("every scope has its own G letter", Set(Scope.allCases.map(\.key)).count == Scope.allCases.count)

// Reminders written in one line (ReminderText), on Thursday 17/12/2026 15:00.
var paris = Calendar(identifier: .gregorian); paris.timeZone = TimeZone(identifier: "Europe/Paris")!
let thu = paris.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 15))!
func at(_ d: Int, _ h: Int, _ m: Int = 0, month: Int = 12, year: Int = 2026) -> Date { paris.date(from: DateComponents(year: year, month: month, day: d, hour: h, minute: m))! }
func rt(_ s: String) -> ReminderText? { ReminderText.parse(s, now: thu, calendar: paris) }
check("prod: the when, and what to do", rt("en prod : lancer le backfill") == ReminderText(kind: "prod", due: nil, text: "Lancer le backfill"), rt("en prod : lancer le backfill") as Any)
check("prod, said after", rt("lancer le backfill quand c'est en prod") == ReminderText(kind: "prod", due: nil, text: "Lancer le backfill"), rt("lancer le backfill quand c'est en prod") as Any)
check("tomorrow, no hour: 10:00", rt("demain lancer le backfill") == ReminderText(kind: "date", due: at(18, 10), text: "Lancer le backfill"), rt("demain lancer le backfill") as Any)
check("tomorrow at an hour", rt("demain 14h30 relancer Sacha")?.due == at(18, 14, 30) && rt("demain 14h30 relancer Sacha")?.text == "Relancer Sacha", rt("demain 14h30 relancer Sacha") as Any)
check("a weekday is the next one", rt("lundi vérifier les logs")?.due == at(21, 10), rt("lundi vérifier les logs") as Any)
check("in two hours", rt("dans 2h vérifier le drift")?.due == at(17, 17), rt("dans 2h vérifier le drift") as Any)
check("an hour alone: today if to come, else tomorrow", rt("16h point")?.due == at(17, 16) && rt("9h point")?.due == at(18, 9), (rt("16h point") as Any, rt("9h point") as Any))
check("a day of the month", rt("le 22/12 à 11h clore")?.due == at(22, 11) && rt("le 3/01 relancer")?.due == at(3, 10, month: 1, year: 2027), rt("le 3/01 relancer") as Any)
check("the asking words go", rt("rappelle-moi de lancer le backfill demain")?.text == "Lancer le backfill", rt("rappelle-moi de lancer le backfill demain") as Any)
check("no when: nothing to set", rt("lancer le backfill") == nil)
check("a reminder set aside leaves the lists for Plus tard, and comes back as a reminder",
  ScopeRules.inScope(.later, Topic(id: 1, title: "", section: "doing", reminder: Reminder(kind: "prod")))
  && !ScopeRules.inScope(.doing, Topic(id: 1, title: "", section: "doing", reminder: Reminder(kind: "prod")))
  && ScopeRules.reason(Topic(id: 1, title: "", unread: true, prs: [PR(number: 5, url: "", state: "merged")], reminder: Reminder(kind: "prod", firedAt: "2026-12-18T09:10:00Z")), agents: [], seen: [:])?.0 == .reminder
  && ScopeRules.reason(Topic(id: 1, title: "", prs: [PR(number: 5, url: "", state: "merged")], reminder: Reminder(kind: "prod")), agents: [], seen: [:]) == nil)
check("a reminder come due stays in T'attend once read, until Alex acts on it",
  ScopeRules.reason(Topic(id: 1, title: "", unread: false, reminder: Reminder(kind: "date", firedAt: "2026-12-18T09:10:00Z")), agents: [], seen: [:])?.0 == .reminder
  && ScopeRules.reason(Topic(id: 1, title: "", state: "done", reminder: Reminder(kind: "date", firedAt: "2026-12-18T09:10:00Z")), agents: [], seen: [:]) == nil)

// The day's brief: what waits on them, what unblocks others, what came back, today's reminders; nothing closed or idle.
let brief = DailyBrief.make(topics: [
  Topic(id: 10, title: "a"), Topic(id: 11, title: "b"), Topic(id: 12, title: "c"),
  Topic(id: 20, title: "ready", prs: [PR(number: 7, url: "", state: "open", draft: false, checks: "pass", review: "approved")]),
  Topic(id: 21, title: "red", prs: [PR(number: 8, url: "", state: "open", checks: "fail")]),
  Topic(id: 22, title: "later", reminder: Reminder(kind: "date", dueAt: "2026-12-17T16:30:00+01:00")),
  Topic(id: 23, title: "monday", reminder: Reminder(kind: "date", dueAt: "2026-12-21T10:00:00+01:00")),
  Topic(id: 24, title: "closed", state: "done", prs: [PR(number: 9, url: "", state: "open", checks: "fail")]),
], agents: [asking, done, busy], seen: [:], now: thu, calendar: paris)
check("brief: the sections in order", brief.sections.map(\.title) == ["T’attend", "Débloque la suite", "Revenu vers toi", "Rappels aujourd’hui"], brief.sections.map(\.title))
check("brief: each ticket where it belongs", brief.sections.map { $0.items.map(\.topic.id) } == [[10], [21, 20], [11], [22]], brief.sections.map { $0.items.map(\.topic.id) })
check("brief: as text for the assistant", brief.text.contains("- #20 ready : PR #7 prête à merger"), brief.text)
let mixed = DailyBrief.make(topics: [Topic(id: 49, title: "dialer", prs: [
  PR(number: 24230, url: "", state: "open", draft: false, checks: "pass", review: "approved"),
  PR(number: 21098, url: "", state: "closed", draft: true, review: "approved")])], agents: [], seen: [:])
check("brief: names the PR that is ready, not a closed one after it", mixed.text.contains("PR #24230 prête à merger"), mixed.text)
check("brief: an empty day says so", DailyBrief.make(topics: [], agents: [], seen: [:]).text == "Rien ne t’attend aujourd’hui.")

// Links in an agent's words: known tickets and PRs only, never inside code.
let linked = InboxLinks.link("**#49** Dialer : #24230 prête, #19782 inconnu, `#49` en code, [#49](x) déjà lié", topics: [49], prs: [24230: "https://github.com/o/r/pull/24230"])
check("links: a known ticket opens its tab", linked.hasPrefix("**[#49](inbox-ide://open/49)** Dialer"), linked)
check("links: a known PR its page", linked.contains("[#24230](https://github.com/o/r/pull/24230) prête"), linked)
check("links: unknown numbers, code and existing links stay", linked.contains("#19782 inconnu") && linked.contains("`#49` en code") && linked.contains("[#49](x) déjà lié"), linked)
check("links: the ticket a link opens", InboxLinks.topic(URL(string: "inbox-ide://open/49")!) == 49 && InboxLinks.topic(URL(string: "https://x/49")!) == nil)

let plumbing = TranscriptItem.forAssistant([.tool(seq: 1, id: "a", name: "ToolSearch", summary: "", state: .ok, output: ""),
  .tool(seq: 2, id: "b", name: "mcp__assistant__inbox_overview", summary: "", state: .ok, output: ""),
  .tool(seq: 3, id: "c", name: "mcp__assistant__show_tickets", summary: "", state: .ok, output: ""), .text(seq: 4, text: "ok")])
check("assistant: its plumbing goes, its read is a line", plumbing == [.note(seq: 2, text: "A lu l’inbox"), .text(seq: 4, text: "ok")], plumbing)

let tabScript = BrowserTab.script(url: "https://x.test/a?q=\"b\"\\", tabId: "42")
check("browser tab: the link is one AppleScript string, its quotes and backslashes escaped",
      tabScript.contains("set URL of t to \"https://x.test/a?q=\\\"b\\\"\\\\\""), tabScript)
check("browser tab: the tab kept from last time is looked up by its id", tabScript.contains("is \"42\" then"), tabScript)
check("browser tab: no tab kept yet, a new one is made", BrowserTab.script(url: "https://x.test", tabId: nil).contains("is \"\" then"), "")

let fixCard = [ProposedAction(topicId: 147, title: "add() soustrait", op: "fix", when: nil, text: "Inclure le libellé du chip")]
check("fix card: it says it launches the fix, a ticket move", ProposedAction.headline(fixCard) == "Lancer le fix sur #147 add() soustrait" && ProposedAction.kind(fixCard) == .ticket,
      ProposedAction.headline(fixCard) ?? "nil")

let verifyCard = [ProposedAction(topicId: 147, title: "", op: "verify", when: nil, text: "Ouvre /campaigns\nClique « Enregistrer »")]
check("verify card: named by its scenario's first step, a ticket card", ProposedAction.headline(verifyCard) == "Vérifier « Ouvre /campaigns » dans le navigateur"
      && ProposedAction.kind(verifyCard) == .ticket && verifyCard[0].label() == "Vérifier dans le navigateur", ProposedAction.headline(verifyCard) ?? "nil")
check("verify card: its short name when it has one",
      ProposedAction.headline([ProposedAction(topicId: 147, title: "Chip", op: "verify", text: "x")]) == "Vérifier « Chip » dans le navigateur", "")

var browsing = Transcript()
browsing.apply(EngineEvent(agentId: 1, seq: 1, type: "tool", data: .object(["id": .string("b1"), "name": .string("mcp__browser__browser_navigate"),
  "input": .object(["url": .string("http://localhost:3000/campaigns")])])))
browsing.apply(EngineEvent(agentId: 1, seq: 2, type: "tool", data: .object(["id": .string("b2"), "name": .string("mcp__browser__browser_click"),
  "input": .object(["element": .string("Enregistrer"), "ref": .string("e4")])])))
browsing.apply(EngineEvent(agentId: 1, seq: 3, type: "tool", data: .object(["id": .string("b3"), "name": .string("mcp__browser__browser_take_screenshot"), "input": .object([:])])))
browsing.apply(EngineEvent(agentId: 1, seq: 4, type: "tool_result", data: .object(["tool_use_id": .string("b3"), "preview": .string("### Result"),
  "images": .array([.string("/tmp/b/agent-1/out/page-1.png")])])))
let lines = browsing.items.compactMap { if case .tool(_, _, let n, let s, _, _) = $0 { return Transcript.toolName(n) + " " + s }; return nil }
check("browser calls read as one quiet line each", lines == ["Ouvre localhost:3000/campaigns", "Clique « Enregistrer »", "Capture "], lines)
check("a Notion page read says so, whatever the Notion server's name", Transcript.toolName("mcp__claude_ai_Notion__notion-fetch") == "Lit la page Notion",
      Transcript.toolName("mcp__claude_ai_Notion__notion-fetch"))
check("a screenshot comes right under its call, as its file", browsing.items.last == .shots(seq: 4, paths: ["/tmp/b/agent-1/out/page-1.png"]), browsing.items.last.map { "\($0)" } ?? "nil")
check("a screenshot breaks a run of calls: it is never folded away", TranscriptItem.blocks(browsing.items).count == 2, TranscriptItem.blocks(browsing.items).count)
check("an off-site page asks in words", Transcript.requestHeadline("mcp__browser__browser_navigate", .object(["url": .string("https://app.example.com/x")]))
      == "Navigateur de test : Ouvre app.example.com/x", Transcript.requestHeadline("mcp__browser__browser_navigate", .object(["url": .string("https://app.example.com/x")])))

let fixciCard = [ProposedAction(topicId: 147, title: "", op: "fixci", when: nil, text: "export.test.mjs: la date sort en UTC\nle runner CI est en UTC")]
check("fixci card: named by the failing test, a ticket card", ProposedAction.headline(fixciCard) == "Corriger la CI : export.test.mjs: la date sort en UTC"
      && ProposedAction.kind(fixciCard) == .ticket && fixciCard[0].label() == "Corriger la CI", ProposedAction.headline(fixciCard) ?? "nil")

let nextCard = [ProposedAction(topicId: 147, title: "Suite proposée", op: "next", when: nil, text: "j'ouvre la PR « [Export CSV] » via gh, puis je suis sa CI.")]
check("next card: the agent's Suite is its title, a ticket card", ProposedAction.headline(nextCard) == "j'ouvre la PR « [Export CSV] » via gh, puis je suis sa CI."
      && ProposedAction.kind(nextCard) == .ticket && nextCard[0].label() == "Ton agent continue", ProposedAction.headline(nextCard) ?? "nil")

let trio = TurnSummary.parse("PR ouverte.\n\n**Fait** : PR #24301 ouverte, tests verts\n**En cours** : CI\n**Suite** : je suis la CI jusqu’au vert\n")
check("summary trio: bold labels, body kept above", trio == TurnSummary(body: "PR ouverte.", done: "PR #24301 ouverte, tests verts", running: "CI", next: "je suis la CI jusqu’au vert"),
      trio.map { "\($0)" } ?? "nil")
let plainTrio = TurnSummary.parse("Fait: rien\n- en cours : rien\nSUITE :** propose la carte fixci")
check("summary trio: without bold, any case, list markers", plainTrio == TurnSummary(body: "", done: "rien", running: "rien", next: "propose la carte fixci"),
      plainTrio.map { "\($0)" } ?? "nil")
check("summary trio: bold around the colon", TurnSummary.parse("**Fait :** a\n**En cours :** b\n**Suite :** c")?.next == "c", "")
check("summary trio: a missing line is no trio", TurnSummary.parse("**Fait** : a\n**Suite** : c") == nil
      && TurnSummary.parse("**Fait** : a\nautre chose\n**Suite** : c") == nil, "")
check("summary trio: only at the end of the text", TurnSummary.parse("**Fait** : a\n**En cours** : b\n**Suite** : c\nEt encore une ligne.") == nil, "")
check("summary trio: a label without a value is no trio", TurnSummary.parse("**Fait** : a\n**En cours** :\n**Suite** : c") == nil, "")
check("summary trio: Faites is not Fait", TurnSummary.parse("Faites : a\n**En cours** : b\n**Suite** : c") == nil, "")

var crewTold = Transcript()
crewTold.apply(EngineEvent(agentId: 1, seq: 1, type: "user", data: .object(["text": .string("La CI de #7 est rouge"), "from": .string("crew")])))
check("Crew's words to an agent are not Alex's", crewTold.items == [.report(seq: 1, title: "Crew", text: "La CI de #7 est rouge")], crewTold.items)
// ⌘K palette: tickets through the panel's search, agents by name, PRs by number, actions then tabs when empty.
let paletteTopics = [
  Topic(id: 12, title: "Export CSV perd les accents", state: "doing", section: "doing", prs: [PR(number: 23614, url: "", state: "open")]),
  Topic(id: 147, title: "add() soustrait au lieu d’ajouter", section: "todo"),
  Topic(id: 1470, title: "Ancien ticket", state: "done", section: "done"),
  Topic(id: 5, title: "Reformater le CSV", section: "you"),
  Topic(id: 90, title: "Addresse mal formatée", section: "you"),
]
let paletteAgents = [
  Palette.AgentEntry(id: 31, topicId: 147, kind: "fix", name: "Corrige le calcul", state: "au travail", live: true),
  Palette.AgentEntry(id: 32, topicId: nil, kind: "pilot", name: "Dépile Sacha", state: "au repos", live: true),
]
let paletteActs = [Palette.Hit(id: "action:a", target: .action("a"), title: "Terminé", detail: "Statut", key: "⌘D")]
let paletteTabs = [Palette.Hit(id: "tab:t12", target: .ticket(12), title: "Export CSV perd les accents")]
func palette(_ q: String) -> [Palette.Group] {
  Palette.groups(query: q, actions: paletteActs, recent: paletteTabs, topics: paletteTopics, agents: paletteAgents,
                 spaces: [Palette.Place(target: .space("prs"), title: "PR", symbol: "")], settings: [Palette.Place(target: .settings(nil), title: "Réglages", symbol: "")])
}
let firstHit = { (q: String) in palette(q).first?.hits.first?.target }
check("palette: #147 puts that ticket first", firstHit("#147") == .ticket(147) && palette("#147").first?.title == "Tickets", palette("#147").map(\.title))
check("palette: #147 lists its agents, not the closed #1470", palette("#147").first { $0.title == "Agents et pilotes" }?.hits.map(\.target) == [.agent(31)]
      && !palette("#147").flatMap(\.hits).contains { $0.target == .ticket(1470) }, palette("#147").flatMap(\.hits).map(\.id))
check("palette: a word of an agent's name finds that agent", firstHit("calcul") == .agent(31) && firstHit("dépile") == .agent(32), palette("calcul").map(\.title))
check("palette: pr:23614 opens the ticket that holds it", palette("pr:23614").first { $0.title == "PR" }?.hits.first?.target == .ticket(12), palette("pr:23614").map(\.title))
check("palette: #23614 finds the PR too", palette("#23614").first?.title == "PR" && firstHit("#23614") == .ticket(12), palette("#23614").map(\.title))
let emptyPalette = palette("")
check("palette: empty, the ticket's actions then the recent tabs", emptyPalette.map(\.title) == ["Actions", "Onglets récents"] && emptyPalette[1].hits == paletteTabs, emptyPalette.map(\.title))
let formatHits = palette("format").flatMap(\.hits).map(\.target)
check("palette: a word starting a title's word ranks before one inside a word", formatHits == [.ticket(90), .ticket(5)], formatHits)
let addHits = palette("add").flatMap(\.hits).map(\.target)
check("palette: equal fits keep the panel's order", addHits == [.ticket(90), .ticket(147)], addHits)
check("palette: groups keep their order", palette("ter").map(\.title).first == "Actions", palette("ter").map(\.title))
check("palette: a filter only answers with tickets", palette("is:doing").map(\.title) == ["Tickets"] && firstHit("is:doing") == .ticket(12), palette("is:doing").map(\.title))
check("palette: places by their name", firstHit("régl") == .settings(nil) && palette("pr").contains { $0.title == "Espaces" }, palette("régl").map(\.title))
let loginCard = [ProposedAction(topicId: 147, title: "app.example.com", op: "login", text: "https://app.example.com/login")]
check("login card: names the site, a permission in blue, Me connecter", ProposedAction.headline(loginCard) == "Connexion requise sur app.example.com"
      && ProposedAction.kind(loginCard) == .permission && loginCard[0].label() == "Me connecter" && ProposedAction.Kind.permission.label == "Autorisation",
      ProposedAction.headline(loginCard) ?? "nil")
check("login card: the host from its URL when the engine gave no title",
      ProposedAction.headline([ProposedAction(topicId: 1, title: "", op: "login", text: "https://crm.example.org/signin")]) == "Connexion requise sur crm.example.org", "")
let loggedCard = [ProposedAction(topicId: 147, title: "app.example.com", op: "logged", text: "https://app.example.com/login")]
check("logged card: says what to do in the window, then confirm", ProposedAction.headline(loggedCard) == "Connecte-toi dans la fenêtre Chrome, puis confirme la connexion"
      && ProposedAction.kind(loggedCard) == .permission && loggedCard[0].label() == "C’est fait", ProposedAction.headline(loggedCard) ?? "nil")
let autonomyCard = [ProposedAction(topicId: 147, title: "app.example.com", op: "autonomy", text: "app.example.com : cliquer sur Enregistrer")]
check("autonomy card: asks for that exact site, a permission", ProposedAction.headline(autonomyCard) == "Agir en autonomie sur app.example.com ?"
      && ProposedAction.kind(autonomyCard) == .permission && autonomyCard[0].label() == "Autoriser sur ce site", ProposedAction.headline(autonomyCard) ?? "nil")
check("autonomy card: the host from its text's first word",
      ProposedAction.headline([ProposedAction(topicId: 1, title: "", op: "autonomy", text: "shop.example.net: acheter")]) == "Agir en autonomie sur shop.example.net ?", "")
check("a reminder or Crew's own card keeps its kind beside a site card",
      ProposedAction.kind(loginCard + [ProposedAction(topicId: 147, title: "", op: "remember", text: "x")]) == .crew, "")

let settingsSections = SettingsMap.pages.flatMap(\.sections).map(\.title)
check("settings: every page and section is a ⌘K place that opens it", (SettingsMap.pages.map(\.title) + settingsSections).allSatisfy { t in
  SettingsMap.places.contains { $0.target == .settings(t) } }, settingsSections)
check("settings: one page per menu, under App, Agents and Données; a section opens its page",
      SettingsMap.groups.map(\.title) == ["App", "Agents", "Données"]
      && SettingsMap.pages.map(\.title) == ["Général", "Rappels", "Mémoire et autorisations", "Navigateur de test", "Modèles", "Téléphone", "Notion", "GitHub", "Stockage"]
      && SettingsMap.page(of: "Mise en prod") == "Rappels" && SettingsMap.page(of: "Nettoyage") == "Stockage" && SettingsMap.page(of: "Revue après commit") == "GitHub"
      && SettingsMap.page(of: "Agents") == "Mémoire et autorisations" && SettingsMap.page(of: "Navigateur de test") == "Navigateur de test",
      SettingsMap.pages.map(\.title))
check("settings: the list's search keeps pages by name or words, accents ignored",
      SettingsMap.pages(matching: "ttl").map(\.title) == ["Stockage"] && SettingsMap.pages(matching: "memoire").map(\.title) == ["Mémoire et autorisations"] && SettingsMap.pages(matching: "reviewer").map(\.title) == ["GitHub"]
      && SettingsMap.pages(matching: "").count == SettingsMap.pages.count && SettingsMap.pages(matching: "zzz").isEmpty, SettingsMap.pages(matching: "ttl").map(\.title))
func settingsHit(_ q: String) -> Palette.Target? {
  Palette.groups(query: q, actions: [], recent: [], topics: [], agents: [], spaces: [], settings: SettingsMap.places)
    .first { $0.title == "Réglages" }?.hits.first?.target
}
check("settings: ⌘K finds the test browser by its words, and a group by its name",
      settingsHit("navigateur") == .settings("Navigateur de test") && settingsHit("sessions") == .settings("Navigateur de test")
      && settingsHit("stockage") == .settings("Stockage") && settingsHit("mise en prod") == .settings("Mise en prod"), settingsHit("navigateur").map { "\($0)" } ?? "nil")

let marks = Palette.marks("Écran add()", query: "ecran #147")
check("palette: the typed words are marked, accents aside", marks.count == 1 && "Écran add()"[marks[0]] == "Écran", marks.count)
check("panel order: by section, as the panel lists them", SearchQuery.ordered(paletteTopics).map(\.id) == [5, 90, 147, 12, 1470], SearchQuery.ordered(paletteTopics).map(\.id))

// A transcript following its bottom (TranscriptView)
let atEnd = ScrollSpot(offset: 400, content: 1000, container: 600)
let grown = Follow.next(atEnd, ScrollSpot(offset: 400, content: 1018, container: 600), following: true)
check("follow: a streamed message growing by a line scrolls down at once", grown.follow && grown.scroll, grown)
let card = Follow.next(atEnd, ScrollSpot(offset: 400, content: 1000, container: 480), following: true)
check("follow: a card opening above the composer scrolls down", card.follow && card.scroll, card)
let up = Follow.next(atEnd, ScrollSpot(offset: 300, content: 1000, container: 600), following: true)
check("follow: Alex scrolling up stops it, nothing scrolls", !up.follow && !up.scroll, up)
let read = Follow.next(ScrollSpot(offset: 300, content: 1000, container: 600), ScrollSpot(offset: 300, content: 1200, container: 600), following: false)
check("follow: once stopped, new messages leave him where he reads", !read.follow && !read.scroll, read)
let back = Follow.next(ScrollSpot(offset: 300, content: 1000, container: 600), ScrollSpot(offset: 395, content: 1000, container: 600), following: false)
check("follow: back at the bottom, it follows again", back.follow, back)
let jump = Follow.next(atEnd, ScrollSpot(offset: 340, content: 1018, container: 600), following: true)
check("follow: the layout moving the offset is not a scroll up", jump.follow && jump.scroll, jump)

// The screenshot gallery (GET /topics/:id/shots)
let shotJSON = #"{"shots":[{"agent_id":44,"kind":"chat","label":null,"seq":20,"index":0,"at":"2026-12-18T10:25:15.000Z","path":"/b/agent-44/out/page-4.png","url":"http://localhost:3000/settings/account","page":"/settings/account","step":"Ouvre la page","verify":"Bouton effacer","full_page":true,"element":null,"prompt":"Vas-y : joue ce scénario dans ton navigateur","prompt_seq":17},{"agent_id":43,"kind":"chat","seq":9,"index":0,"at":"2026-12-18T09:41:35.000Z","path":"/b/agent-43/out/page-2.png"}]}"#
let shotList = (try? Shot.decode(Data(shotJSON.utf8))) ?? []
check("shots: decoded from the engine's snake case", shotList.count == 2 && shotList[0].fullPage == true && shotList[0].verify == "Bouton effacer", shotList)
check("shots: titled by the page, else the file", shotList.map(\.title) == ["/settings/account", "page-2.png"], shotList.map(\.title))
check("shots: the step, else what it is", shotList.map(\.detail) == ["Ouvre la page", "Capture"], shotList.map(\.detail))
check("shots: one id per agent, event and image", shotList[0].id == "44-20-0", shotList[0].id)
check("shots: ← → stop at the ends", ShotGallery.step(shotList, from: "44-20-0", by: -1) == "44-20-0" && ShotGallery.step(shotList, from: "44-20-0", by: 1) == "43-9-0")
check("shots: the viewer's counter", ShotGallery.position(shotList, of: "43-9-0") == "2 / 2")
check("shots: each with the prompt of its turn, when known", shotList[0].prompt == "Vas-y : joue ce scénario dans ton navigateur"
  && shotList[0].promptSeq == 17 && shotList[1].prompt == nil, shotList.map(\.prompt))
let agentShots = ShotGallery.scoped(shotList, agent: 43)
check("shots: an agent's scope keeps its own only", agentShots.map(\.id) == ["43-9-0"], agentShots.map(\.id))
check("shots: no scope, the whole ticket", ShotGallery.scoped(shotList, agent: nil) == shotList)
check("shots: an agent without screenshots, none (its side column hides them)", ShotGallery.scoped(shotList, agent: 99).isEmpty)
check("shots: ← → within the agent's scope", ShotGallery.step(agentShots, from: "43-9-0", by: -1) == "43-9-0"
  && ShotGallery.position(agentShots, of: "43-9-0") == "1 / 1")
check("shots: a desktop page fills its tile from the top", ShotGallery.fit(width: 1280, height: 720, tile: 1.6) == .fillTop)
check("shots: a full page too, read from its top", ShotGallery.fit(width: 1280, height: 2400, tile: 1.6, fullPage: true) == .fillTop)
check("shots: a phone viewport is fitted whole", ShotGallery.fit(width: 390, height: 844, tile: 1.6) == .fit)
let crisp = ShotGallery.decodeSize(width: 1280, height: 2400, tileWidth: 192, tile: 1.6, fit: .fillTop, scale: 2)
check("shots: a tall page decodes tall enough for a crisp width", crisp >= 720 && crisp % 128 == 0, crisp)
check("shots: never decoded past the file's size", ShotGallery.decodeSize(width: 400, height: 300, tileWidth: 900, tile: 1.6, fit: .fillTop, scale: 2) == 400)

// Crew's Notion status cards and the settings' roles per database.
let reviewCard = [ProposedAction(topicId: 147, title: "Bug export", op: "notion_status", when: "review", text: "Code review")]
check("notion_status card: the ticket and its status, a ticket card", ProposedAction.headline(reviewCard) == "#147 Bug export → Code review"
      && ProposedAction.kind(reviewCard) == .ticket && reviewCard[0].label() == "Notion · Code review", ProposedAction.headline(reviewCard) ?? "nil")
let deployCard = [ProposedAction(topicId: 147, title: "Bug export", op: "notion_status", when: "next_deploy", text: "Fixed next deploy"),
                  ProposedAction(topicId: 147, title: "Bug export", op: "remind", when: "prod", text: "Vérifier en prod, puis clore le ticket")]
check("all-merged card: still a ticket card with its prod reminder, the status first", ProposedAction.kind(deployCard) == .ticket
      && ProposedAction.headline(deployCard) == "#147 Bug export → Fixed next deploy (+1)", ProposedAction.headline(deployCard) ?? "nil")
var told = Transcript()
told.apply(EngineEvent(agentId: 1, seq: 1, type: "notion", data: .object(["topic_id": .number(147), "status": .string("Ongoing"), "from": .string("Not started")])))
check("a status written to Notion is a note in the transcript", told.items == [.note(seq: 1, text: "#147 passé en « Ongoing » dans Notion")], told.items)
let statusJSON = """
{"databases":[{"id":"b1","title":"Bugs","prop":"Status","type":"status","at":1,
 "options":[{"name":"Not started","group":"To-do"},{"name":"Ongoing","group":"In progress"},{"name":"Code review","group":null},{"name":"Fixed next deploy","group":"Complete"}],
 "guess":{"doing":"Ongoing","review":"Code review","next_deploy":"Fixed next deploy"},
 "override":{"review":""},
 "roles":{"doing":"Ongoing","review":null,"next_deploy":"Fixed next deploy"}}]}
"""
let bases = (try? NotionStatuses.decode(Data(statusJSON.utf8))) ?? []
check("statuses: one database decoded, null roles kept as none", bases.count == 1 && bases[0].role(.review) == nil && bases[0].role(.doing) == "Ongoing", bases)
if let b = bases.first {
  check("statuses: none reads Aucun, a role its status", b.value(.review) == "Aucun" && b.value(.nextDeploy) == "Fixed next deploy", b.value(.review))
  check("statuses: the menu is Aucun then the base's statuses", b.choices.map(\.0) == ["", "Not started", "Ongoing", "Code review", "Fixed next deploy"]
        && b.choices.first?.1 == "Aucun", b.choices.map(\.1))
  check("statuses: a guess says so, Alex's choice does not", b.detail(.doing) == "Quand tu lances un fix, directement · deviné du nom"
        && b.detail(.review) == "Carte quand une PR s’ouvre", [b.detail(.doing), b.detail(.review)])
}
check("statuses: the three roles, in the order of the work", NotionStatuses.Role.allCases.map(\.label) == ["En cours", "En revue", "Prochain déploiement"]
      && NotionStatuses.Role.nextDeploy.rawValue == "next_deploy")
check("settings: Statuts Notion is a section of its own page, reachable from ⌘K", SettingsMap.page(of: "Statuts Notion") == "Notion"
      && SettingsMap.places.contains { $0.title == "Statuts Notion" })
// Conversations with Crew
var cParis = Calendar(identifier: .gregorian); cParis.timeZone = TimeZone(identifier: "Europe/Paris")!
let cNow = ISO8601DateFormatter().date(from: "2026-12-19T09:30:00Z")! // a Saturday, 10:30 in Paris
let cAt = { (s: String) in ISO8601DateFormatter().date(from: s)! }
check("conversations: no title, no message: « Nouvelle conversation »", Conversations.title(nil) == "Nouvelle conversation" && Conversations.title("  ") == "Nouvelle conversation")
check("conversations: a short first message is the name", Conversations.title("Par quoi je commence ?") == "Par quoi je commence ?")
let cutTitle = Conversations.title("Release de Sacha : qu’est-ce qui reste a")
check("conversations: a first message cut at 40 ends on a whole word", cutTitle == "Release de Sacha : qu’est-ce qui reste…", cutTitle)
check("conversations: today, the hour", Conversations.when(cAt("2026-12-19T06:40:00Z"), now: cNow, calendar: cParis) == "07:40", Conversations.when(cAt("2026-12-19T06:40:00Z"), now: cNow, calendar: cParis))
check("conversations: yesterday, « Hier »", Conversations.when(cAt("2026-12-18T16:00:00Z"), now: cNow, calendar: cParis) == "Hier")
check("conversations: this week, the day", Conversations.when(cAt("2026-12-15T10:00:00Z"), now: cNow, calendar: cParis) == "Mardi", Conversations.when(cAt("2026-12-15T10:00:00Z"), now: cNow, calendar: cParis))
check("conversations: older, the date", Conversations.when(cAt("2026-12-11T14:00:00Z"), now: cNow, calendar: cParis) == "11 déc.", Conversations.when(cAt("2026-12-11T14:00:00Z"), now: cNow, calendar: cParis))
check("conversations: grouped by last activity", ["2026-12-19T06:40:00Z", "2026-12-18T16:00:00Z", "2026-12-15T10:00:00Z", "2026-12-11T14:00:00Z"]
  .map { Conversations.group(cAt($0), now: cNow, calendar: cParis) } == Conversations.groups)
check("conversations: a late evening in Paris is still that day", Conversations.group(cAt("2026-12-18T23:30:00Z"), now: cNow, calendar: cParis) == "Aujourd’hui")
let cBand = { (archived: Bool, last: String?, written: Bool, tokens: Int?) in
  Conversations.band(archived: archived, last: last.map(cAt), written: written, tokens: tokens, now: cNow, calendar: cParis)
}
check("conversations: last used today, no band", cBand(false, "2026-12-19T06:40:00Z", true, 2000) == nil)
check("conversations: last used yesterday, the new-day band", cBand(false, "2026-12-18T16:00:00Z", true, 2000) == .newDay)
check("conversations: never written to, no band whatever its day", cBand(false, "2026-12-18T16:00:00Z", false, nil) == nil)
check("conversations: a long context says so before the day", cBand(false, "2026-12-18T16:00:00Z", true, 152_000) == .long(152))
check("conversations: archived says how to reopen, first", cBand(true, "2026-12-18T16:00:00Z", true, 152_000) == .archived)
check("conversations: just under the threshold, quiet", cBand(false, "2026-12-19T06:40:00Z", true, Conversations.longContext - 1) == nil)
let pendingPR = PR(number: 7, url: "u", state: "open", checks: "pending")
check("agent band: a long ticket session offers a fresh start, from 150 k", Conversations.agentBand(kind: "fix", status: "input", tokens: 182_000, prs: [])
      == .long(182) && Conversations.agentBand(kind: "fix", status: "input", tokens: Conversations.agentLongContext - 1, prs: []) == nil)
check("agent band: long first, then the CI Crew watches while the agent waits", Conversations.agentBand(kind: "fix", status: "input", tokens: 200_000, prs: [pendingPR]) == .long(200)
      && Conversations.agentBand(kind: "chat", status: "input", tokens: 40_000, prs: [pendingPR]) == .ciWatched(7))
check("agent band: no CI line while it works, for an analysis, a green PR or a merged one",
      Conversations.agentBand(kind: "fix", status: "working", tokens: nil, prs: [pendingPR]) == nil
      && Conversations.agentBand(kind: "analyse", status: "input", tokens: nil, prs: [pendingPR]) == nil
      && Conversations.agentBand(kind: "fix", status: "input", tokens: nil, prs: [PR(number: 7, url: "u", state: "open", checks: "pass")]) == nil
      && Conversations.agentBand(kind: "fix", status: "input", tokens: nil, prs: [PR(number: 7, url: "u", state: "merged", checks: "pending")]) == nil)
check("agent band: none for an ended agent, a pilot or the assistant", Conversations.agentBand(kind: "fix", status: "ended", tokens: 300_000, prs: []) == nil
      && Conversations.agentBand(kind: "pilot", status: "input", tokens: 300_000, prs: []) == nil
      && Conversations.agentBand(kind: "assistant", status: "input", tokens: 300_000, prs: []) == nil)

// The settings' Modèles: each use of the engine, its model and effort, the default said so.
let modelsJSON = """
{"models":["claude-opus-5-5","claude-sonnet-5-5","claude-haiku-5-5"],"efforts":["low","medium","high","xhigh","max"],"uses":[
 {"use":"assistant","default":{"model":"claude-opus-5-5","effort":"low"},"override":{},"choice":{"model":"claude-opus-5-5","effort":"low"}},
 {"use":"fix","default":{"model":"claude-opus-5-5","effort":"medium"},"override":{"effort":"high"},"choice":{"model":"claude-opus-5-5","effort":"high"}},
 {"use":"analyse","default":{"model":"claude-opus-5-5","effort":"medium"},"override":{},"choice":{"model":"claude-opus-5-5","effort":"medium"}},
 {"use":"chat","default":{"model":"claude-opus-5-5","effort":"medium"},"override":{"model":"claude-sonnet-5-5"},"choice":{"model":"claude-sonnet-5-5","effort":"medium"}},
 {"use":"pilot","default":{"model":"claude-opus-5-5","effort":"medium"},"override":{},"choice":{"model":"claude-opus-5-5","effort":"medium"}},
 {"use":"tickets","default":{"model":"claude-opus-5-5","effort":"low"},"override":{},"choice":{"model":"claude-opus-5-5","effort":"low"}},
 {"use":"summary","default":{"model":"claude-opus-5-5","effort":"low"},"override":{},"choice":{"model":"claude-opus-5-5","effort":"low"}},
 {"use":"subagent","default":{"model":"claude-opus-5-5","effort":"low"},"override":{},"choice":{"model":"claude-opus-5-5","effort":"low"}},
 {"use":"subagent_medium","default":{"model":"claude-opus-5-5","effort":"medium"},"override":{},"choice":{"model":"claude-opus-5-5","effort":"medium"}}]}
"""
let modelUses = (try? AgentModels.decode(Data(modelsJSON.utf8))) ?? []
check("models: the nine uses decoded, in the engine's order, named for Alex", modelUses.map(\.label)
      == ["Assistant Crew", "Fix", "Analyse", "Discussion", "Pilote", "Découpage en tickets", "Résumés de tickets", "Sous-agents", "Sous-agents renforcés"], modelUses.map(\.label))
if modelUses.count == 9 {
  let (assistant, fix, chat) = (modelUses[0], modelUses[1], modelUses[3])
  check("models: a use as by default says so, one Alex set does not", assistant.detail == "Tes conversations avec Crew, ⌘J · par défaut"
        && fix.detail == "Corrige le ticket et ouvre la PR" && !assistant.isSet && fix.isSet && chat.isSet, [assistant.detail, fix.detail])
  check("models: values in French, effort and model", assistant.value(.effort) == "Faible" && fix.value(.effort) == "Élevé"
        && chat.value(.model) == "Sonnet 5.5" && fix.value(.model) == "Opus 5.5", [fix.value(.effort), chat.value(.model)])
  check("models: the effort menu, low to max, its default marked", fix.choices(.effort).map(\.0) == ["low", "medium", "high", "xhigh", "max"]
        && fix.choices(.effort).map(\.1) == ["Faible", "Moyen · par défaut", "Élevé", "Très élevé", "Max"], fix.choices(.effort).map(\.1))
  check("models: the model menu, Opus 5.5 by default, exact ids", chat.choices(.model).map(\.0) == ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5"]
        && chat.choices(.model).map(\.1) == ["Opus 5.5 · par défaut", "Sonnet 5.5", "Haiku 5.5"], chat.choices(.model).map(\.1))
}
check("models: an unknown value shows as is, never empty", AgentModels.Use(use: "fix", default: .init(model: "claude-x", effort: "turbo")).value(.effort) == "turbo")
check("settings: Modèle et effort is a section of its own page, reachable from ⌘K", SettingsMap.page(of: "Modèle et effort") == "Modèles"
      && SettingsMap.places.contains { $0.title == "Modèle et effort" && $0.target == .settings("Modèle et effort") }
      && SettingsMap.places.contains { $0.title == "Modèles" && $0.target == .settings("Modèles") }
      && settingsHit("effort") == .settings("Modèle et effort") && settingsHit("opus") == .settings("Modèle et effort"), settingsHit("effort").map { "\($0)" } ?? "nil")

// Where an agent is, without asking it: one line from its status, what waits on the user, the CI Crew watches, its trio.
let whereTrio = AgentTurn(done: "cellules en liens", running: "rien", next: "ton go pour pousser et ouvrir la PR")
func whereIs(_ status: String, pending: Int = 0, proposal: String? = nil, unread: Bool = false, activity: String? = nil,
             turn: AgentTurn? = whereTrio, suite: String? = nil, ci: Int? = nil) -> AgentWhere {
  AgentWhere.of(status: status, pending: pending, proposal: proposal, unread: unread, activity: activity, turn: turn, suite: suite, ciPR: ci)
}
check("where: at rest, its Suite in its words", whereIs("input") == AgentWhere(head: "En pause", detail: "Suite : ton go pour pousser et ouvrir la PR", tone: .rest), whereIs("input"))
check("where: a finished turn not read says so", whereIs("input", unread: true).head == "Fini" && whereIs("input", unread: true).tone == .finished)
check("where: waiting on CI Crew watches, before its Suite", whereIs("input", ci: 24230) == AgentWhere(head: "Attend la CI", detail: "Crew surveille #24230 et le réveille quand elle finit.", tone: .ci))
check("where: a permission to give comes first, even mid-turn", whereIs("working", pending: 1, activity: "Lit le code…").head == "Attend ton ok"
      && whereIs("working", pending: 2).detail == "2 autorisations à donner.")
check("where: working, what it does now", whereIs("working", activity: "Exécute une commande…").detail == "Exécute une commande…"
      && whereIs("working", ci: 1).head == "Travaille")
check("where: a card at rest is a proposal, not the CI", whereIs("input", proposal: "Passer en terminé", ci: 3) == AgentWhere(head: "Attend ton ok", detail: "Passer en terminé", tone: .waits))
check("where: no trio, the engine's Suite, else nothing", whereIs("input", turn: nil, suite: "je relance").detail == "Suite : je relance"
      && whereIs("input", turn: nil).detail == nil)
check("where: ended and failed", whereIs("ended").head == "Terminé" && whereIs("ended").detail == "Fait : cellules en liens" && whereIs("failed").tone == .failed)
check("branch: why there is no PR yet", BranchState(name: "fix/x", ahead: 2, pushed: false, unpushed: 2).noPR == "fix/x · 2 commits en local"
      && BranchState(name: "fix/x", ahead: 3, pushed: true, unpushed: 1).noPR == "fix/x · poussée, 1 commit à pousser"
      && BranchState(name: "fix/x", ahead: 3, pushed: true, unpushed: 0).noPR == "fix/x · poussée"
      && BranchState(name: nil, ahead: 0, pushed: false, unpushed: 0).noPR == "Pas encore de branche"
      && BranchState(name: "fix/x", ahead: 0, pushed: false, unpushed: 0).noPR == "fix/x · rien de commité")
let agentJSON = #"{"id":1,"topic_id":2,"kind":"fix","status":"input","started_at":"x","last_seq":3,"pending":[],"turn":{"done":"a","running":"b","next":"c"}}"#
let decodedAgent = try? EngineEvent.decoder.decode(EngineAgent.self, from: Data(agentJSON.utf8))
check("where: the engine's trio decodes on the agent", decodedAgent?.turn == AgentTurn(done: "a", running: "b", next: "c"), decodedAgent as Any)

check("menu bar: the crow alone, one dot while something waits on Alex, ! while the engine is down",
      MenuBarState.mark(waiting: 0, connected: true) == .calm && MenuBarState.mark(waiting: 3, connected: true) == .waiting
      && MenuBarState.mark(waiting: 3, connected: false) == .down, "")
check("menu bar: the tooltip says what waits and what works, the engine down first",
      MenuBarState.tooltip(waiting: 3, working: 5, connected: true) == "Crew · 3 t’attendent · 5 travaillent"
      && MenuBarState.tooltip(waiting: 1, working: 0, connected: false) == "Crew · moteur arrêté · 1 t’attend"
      && MenuBarState.tooltip(waiting: 0, working: 0, connected: true) == "Crew · rien en cours", "")
check("menu bar: Crew leaves the Dock once its window is closed, comes back with it",
      !MenuBarState.inDock(visibleWindows: 0) && MenuBarState.inDock(visibleWindows: 1), "")

let act = { (op: String) in ProposedAction(topicId: 165, title: "", op: op) }
check("card button: a verb and its object (Clore le ticket, Lancer le fix, Clore les 2 tickets, a mix: Appliquer les 2 actions)",
      ProposedAction.verb([act("done")]) == "Clore le ticket"
      && ProposedAction.verb([ProposedAction(topicId: 165, title: "", op: "notion_status", text: "Review")]) == "Passer en « Review »"
      && ProposedAction.verb([act("done"), ProposedAction(topicId: 166, title: "", op: "done")]) == "Clore les 2 tickets"
      && ProposedAction.verb([act("done"), act("remind")]) == "Appliquer les 2 actions"
      && ProposedAction.verb([act("fix")]) == "Lancer le fix" && ProposedAction.verb([act("next")]) == "Continuer"
      && ProposedAction.verb([act("autonomy")]) == "Autoriser sur ce site", "")
let cardOps = ["done", "doing", "todo", "ignored", "remind", "unremind", "analyse", "build", "fix", "verify", "fixci", "remember", "next", "login", "logged", "autonomy", "assign", "pilot"]
let bareVerbs = cardOps.filter { $0 != "next" && ProposedAction.verb([act($0)]).split(separator: " ").count < 2 }
check("card button: every op's button says what it acts on, never a lone verb (Continuer resumes the agent on its own step)", bareVerbs.isEmpty, bareVerbs.map { ($0, ProposedAction.verb([act($0)])) })

// Network view: the graph from the inbox and the engine's agents, its layout, the live events as lights.
let netAgents = try! EngineEvent.decoder.decode([EngineAgent].self, from: Data(#"[{"id":7,"topic_id":null,"kind":"pilot","status":"working","started_at":"x","last_seq":1,"pending":[],"parent_id":null,"pilot":{"name":"Fixes","query":null,"parallel":2,"paused":false,"total":2,"done":0}},{"id":8,"topic_id":165,"kind":"fix","status":"input","started_at":"x","cwd":"/Users/m/Projects/worktree/ticket-165","last_seq":2,"pending":[],"parent_id":7},{"id":9,"topic_id":null,"kind":"assistant","status":"idle","started_at":"x","cwd":"/Users/m/.notion-inbox/assistant","last_seq":2,"pending":[]},{"id":10,"topic_id":12,"kind":"fix","status":"ended","started_at":"x","last_seq":2,"pending":[]}]"#.utf8))
let netTopics = [Topic(id: 165, title: "Notif error", state: "doing", prs: [PR(number: 1204, url: "https://github.com/acme/web-app/pull/1204")]), Topic(id: 12, title: "Old", state: "doing")]
let ng = NetworkBuild.graph(topics: netTopics, agents: netAgents, waiting: [8])
check("network: the inbox, Notion, GitHub, the live agents (ended ones out), a child under its pilot, its repo (its ticket in its name)",
      Set(ng.nodes.map(\.id)) == ["inbox", "svc:notion", "svc:github", "agent:7", "agent:8", "agent:9", "repo:web-app"]
      && ng.node("agent:8")?.parent == "agent:7" && ng.node("agent:8")?.state == .waiting && ng.node("agent:7")?.kind == .pilot
      && ng.edges.contains(NetEdge("agent:8", "repo:web-app")) && ng.edges.contains(NetEdge("repo:web-app", "svc:github")),
      ng.nodes.map(\.id))
let calm = NetworkBuild.graph(topics: netTopics, agents: netAgents, waiting: [8], resting: false)
check("network: at rest, an agent stays out unless asked (its pilot shows for a busy child); input alone is not waiting",
      calm.node("agent:9") == nil && calm.node("agent:8") != nil && calm.node("agent:7") != nil
      && NetworkBuild.state("input", waiting: false) == .idle && NetworkBuild.state("input", waiting: true) == .waiting, calm.nodes.map(\.id))
let closedNet = NetworkBuild.graph(topics: [Topic(id: 165, title: "x", state: "done")], agents: netAgents, waiting: [8], hidden: [9])
check("network: a closed ticket's agent, an archived one, a closed tab never show",
      closedNet.node("agent:8") == nil && closedNet.node("agent:9") == nil && closedNet.node("agent:10") == nil, closedNet.nodes.map(\.id))
check("network: the secondary tickets join only on request", NetworkBuild.graph(topics: netTopics + [Topic(id: 3, title: "x")], agents: [], secondary: true).node("task:3") != nil
      && NetworkBuild.graph(topics: netTopics + [Topic(id: 3, title: "x")], agents: []).node("task:3") == nil, "")
check("network: a repo from the PR, else the folder; the assistant's folder has none",
      NetworkBuild.repo(cwd: nil, prURL: "https://github.com/acme/docs/pull/360") == "docs"
      && NetworkBuild.repo(cwd: "/Users/m/Projects/worktree/ticket-1", defaultRepo: "app") == "app" && NetworkBuild.repo(cwd: "/Users/m/Projects/notion-inbox") == "notion-inbox"
      && NetworkBuild.repo(cwd: "/Users/m/.notion-inbox/assistant") == nil, "")
var netLayout = NetLayout()
netLayout.update(ng)
let placed = netLayout.positions
let overlap = ng.nodes.contains { a in ng.nodes.contains { b in a.id < b.id && ((placed[a.id]! - placed[b.id]!) * (placed[a.id]! - placed[b.id]!)).sum() < 9 } }
netLayout.update(ng)
let moved = ng.nodes.map { n -> Double in let d = placed[n.id]! - netLayout.positions[n.id]!; return (d * d).sum().squareRoot() }.max() ?? 0
check("network: the layout keeps the inbox at the center, nobody on top of another, and what is placed barely moves after",
      placed["inbox"] == .zero && !overlap && moved < 25, moved)
let ev = { (type: String, data: String) in EngineEvent(agentId: 8, seq: 1, type: type, data: try! JSONDecoder().decode(JSONValue.self, from: Data(data.utf8))) }
let push = NetworkSignals.effect(ev("tool", #"{"id":"t1","name":"Bash","input":{"command":"git push -u origin fix"}}"#), agent: nil, repo: "web-app")
let sub = NetworkSignals.effect(ev("tool", #"{"id":"t2","name":"Agent","input":{"description":"Read","subagent_type":"Explore"}}"#), agent: nil, repo: nil)
check("network: a push lights the repo then GitHub in green; a sub-agent is born, its result ends it; a request goes amber to the inbox",
      push.signals.map(\.to) == ["repo:web-app", "svc:github"] && push.signals.last?.tone == .success
      && sub.spawn == NetEffect.Spawn(id: "sub:t2", parent: "agent:8", label: "Explore")
      && NetworkSignals.effect(ev("tool_result", #"{"tool_use_id":"t2"}"#), agent: nil, repo: nil).end == "sub:t2"
      && NetworkSignals.effect(ev("permission", #"{"tool":"Bash"}"#), agent: nil, repo: nil).signals.first?.tone == .warning
      && NetworkSignals.effect(ev("result", #"{}"#), agent: nil, repo: nil).marks == [.init(node: "agent:8", mark: .wave)]
      && NetworkSignals.effect(ev("text", #"{"text":"hi"}"#), agent: nil, repo: nil) == NetEffect(), push.signals)

let secret = Scramble.text("#145 Run results JSON ?")
check("scramble: letters and digits replaced by their kind, the rest kept, the same each time",
      secret != "#145 Run results JSON ?" && secret.count == 23 && secret == Scramble.text("#145 Run results JSON ?")
      && secret.hasPrefix("#") && secret.hasSuffix(" ?") && secret.split(separator: " ").map(\.count) == [4, 3, 7, 4, 1]
      && secret.dropFirst().prefix(3).allSatisfy(\.isNumber) && secret.dropFirst(5).first!.isUppercase, secret)
let hidden = Scramble.graph(ng)
check("scramble: a graph's tickets, agents, pilots and repos hidden; Crew, Notion, GitHub kept",
      hidden.node("inbox")?.label == "Crew" && hidden.node("svc:notion")?.label == "Notion" && hidden.node("svc:github")?.label == "GitHub"
      && hidden.node("agent:8")?.label != ng.node("agent:8")?.label && hidden.node("repo:web-app")?.label != "web-app"
      && hidden.node("agent:9")?.label.hasPrefix("Crew · ") == true && hidden.nodes.map(\.id) == ng.nodes.map(\.id),
      hidden.nodes.map(\.label))

// Network replay: a past day on a video clock, pauses capped, agents' state rebuilt from their events.
let clock = ReplayClock.times([0, 30, 60, 3660, 3661], speed: 60, idle: 2)
check("replay: active time runs 60 times faster, a pause (lunch) lasts 2 s at most", clock == [0, 0.5, 1, 3, 3 + 1.0 / 60], clock)
check("replay: the clock shown runs through a skipped pause, then on",
      ReplayClock.real(at: 2, real: [0, 30, 60, 3660, 3661], video: clock) == 1860
      && ReplayClock.real(at: -1, real: [0, 30, 60, 3660, 3661], video: clock) == 0, ReplayClock.real(at: 2, real: [0, 30, 60, 3660, 3661], video: clock))
let dayTimes: [Double] = (0..<500).map { Double($0 * 60) } + [30_000 + 3600] // 500 minutes of work, then an hour of lunch
let fitted = ReplayClock.speed(fitting: 27, real: dayTimes, idle: 2)
check("replay: the speed found makes the day last the asked length, lunch still 2 s",
      abs((ReplayClock.times(dayTimes, speed: fitted, idle: 2).last ?? 0) - 27) < 0.01, fitted)
check("replay: fit counts the last lights in the length", abs(NetworkReplay(moments: dayTimes.map { ($0, .signal(NetSignal(from: "a", to: "b", what: ""))) },
      agents: [], topics: [], fit: 30).duration - 30) < 0.01, "")
check("replay: idle 2 and speed 1 keep short gaps real", ReplayClock.times([0, 1.5, 10], speed: 1, idle: 2) == [0, 1.5, 3.5], "")
func rev(_ type: String, _ data: String) -> NetworkReplay.Moment {
  .event(EngineEvent(agentId: 8, seq: 0, type: type, data: try! JSONDecoder().decode(JSONValue.self, from: Data(data.utf8))))
}
var replay = NetworkReplay(moments: [
  (100, rev("status", #"{"status":"working"}"#)),
  (110, rev("tool", #"{"id":"t1","name":"Bash","input":{"command":"ls"}}"#)),
  (120, rev("permission", #"{"request_id":"r1","tool":"Bash"}"#)),
  (130, rev("proposal", #"{"id":"p1"}"#)),
  (140, rev("answer", #"{"request_id":"r1","allow":true}"#)),
  (150, .signal(NetSignal(from: NetworkBuild.notion, to: NetworkBuild.inbox, what: "nouveau ticket #3"))),
  (160, rev("proposal_answer", #"{"proposal_id":"p1","applied":true}"#)),
  (170, rev("status", #"{"status":"input"}"#)),
], agents: [ReplayAgent(id: 8, topicId: 165, kind: "fix", startedAt: "x", cwd: nil, parentId: nil, status: "input")], topics: netTopics)
let start = replay.advance(to: 0)
let atWork = (replay.agents[8]?.status, replay.activity[8]?.state)
_ = replay.advance(to: 1 / 6.0) // the tool
let tooling = replay.activity[8]?.tool
_ = replay.advance(to: 0.5) // the request and the card
let asked = replay.waiting
_ = replay.advance(to: 2 / 3.0) // the request answered, a Notion light
let oneLeft = replay.waiting
_ = replay.advance(to: 10)
check("replay: an agent works, runs a tool, waits on its request and card until answered, rests at the end",
      start.count == 1 && atWork.0 == "working" && atWork.1 == "thinking" && tooling == "Bash" && asked == [8] && oneLeft == [8]
      && replay.waiting.isEmpty && replay.agents[8]?.status == "input" && replay.activity[8] == nil && replay.done,
      (atWork, tooling, asked, oneLeft, replay.waiting))
check("replay: its graph is the live one's (a working agent shows, at rest it goes)",
      NetworkBuild.graph(topics: netTopics, agents: Array(replay.agents.values), resting: false).node("agent:8") == nil, "")

// Who holds the ball: the one rule behind the board. Cases from the user's queue of 2026-12-22.
func ball(_ t: Topic, _ a: [EngineAgent] = []) -> (Ball, BallWhy)? { BallRules.of(t, agents: a, seen: [:]).map { ($0.ball, $0.why) } }
let openPR = PR(number: 24768, url: "u", state: "open", checks: "pass", review: "changes")
check("ball: a done ticket whose PR is still open comes back to Alex (#190)", ball(Topic(id: 190, title: "Switch", state: "done", section: "done", prs: [openPR]))! == (.me, .closedPR))
check("ball: a done ticket with nothing open leaves the board", ball(Topic(id: 1, title: "t", state: "done", section: "done", prs: [PR(number: 1, url: "u", state: "merged")])) == nil)
check("ball: an agent's request is Alex's", ball(Topic(id: 10, title: "a"), all)! == (.me, .request))
let robin = Reminder(kind: "wait", dueAt: "2026-12-23T09:00:00.000Z", text: "Robin")
check("ball: waiting on someone, until the follow-up date (#49)", ball(Topic(id: 49, title: "Dialer", state: "doing", section: "later", reminder: robin))! == (.waiting, .waitingOn))
var vinceDue = robin; vinceDue.firedAt = "2026-12-23T09:00:00.000Z"
let followUp = Topic(id: 49, title: "Dialer", state: "doing", section: "doing", unread: true, reminder: vinceDue)
check("ball: the follow-up date comes, Alex follows up", ball(followUp)! == (.me, .followUp) && BallRules.line(followUp, why: .followUp) == "Relancer Robin ?", BallRules.line(followUp, why: .followUp))
let prodRem = Reminder(kind: "prod", text: "Lancer le backfill")
check("ball: waiting for prod (#176)", ball(Topic(id: 176, title: "W1502", state: "doing", section: "later", reminder: prodRem))! == (.ship, .prod))
check("ball: a Notion mention on a ticket set aside is not hidden", ball(Topic(id: 2, title: "t", section: "later", unread: true, reminder: prodRem))! == (.me, .notion))
check("ball: merged, to close (#170)", ball(Topic(id: 170, title: "t", state: "doing", section: "doing", prs: [PR(number: 1, url: "u", state: "merged")]))! == (.ship, .merged))
check("ball: approved and green, to merge (#24230)", ball(Topic(id: 3, title: "t", section: "todo", prs: [PR(number: 24230, url: "u", state: "open", draft: false, checks: "pass", review: "approved")]))! == (.ship, .toMerge))
check("ball: in review waits on others (#22052)", ball(Topic(id: 4, title: "t", section: "todo", prs: [PR(number: 22052, url: "u", state: "open", draft: false, checks: "pass", review: "required")]))! == (.waiting, .review))
check("ball: an agent at work", ball(Topic(id: 12, title: "c"), all)! == (.agent, .working))
check("ball: in progress with nothing moving is Alex's", ball(Topic(id: 5, title: "t", state: "doing", section: "doing"))! == (.me, .idle))
check("ball: a read idea with no next step waits for later (#95)", ball(Topic(id: 95, title: "t"))! == (.later, .someday))
let planGo = ag(#"{"id":132,"topic_id":191,"kind":"fix","status":"input","started_at":"x","last_seq":9,"pending":[],"suite":"ton go sur le plan (objet bounce) ; ensuite je code."}"#)
check("ball: an agent waiting on Alex's go in words is Alex's (#191)", ball(Topic(id: 191, title: "bounce", state: "doing", section: "doing"), [planGo])! == (.me, .question))
check("asks: a go, a choice, decisions, a merge, a question", ["la refonte attend ton go.", "ton choix entre deux options :", "Il me faut deux décisions : le numéro", "tu merges après avoir vu Robin", "je poste les 4 points ?"].allSatisfy { BallRules.asks($0) })
check("asks: a plain status asks nothing", !BallRules.asks("rien à faire sur ce sujet. Ta stack tourne toujours.") && !BallRules.asks("traiter la CI à son arrivée") && !BallRules.asks(nil))
// A pilot is a ticket: its agent speaks for its own ticket, the tickets of its queue go with it.
let pilotAgent = ag(#"{"id":130,"kind":"pilot","status":"input","started_at":"x","last_seq":9,"pending":[],"suite":"ton choix entre deux options :"}"#)
var pilotTicket = Topic(id: 300, title: "Composants ready Sacha", state: "doing", section: "doing"); pilotTicket.pilot = 130
let attached = BallRules.attach([pilotAgent, planGo], to: [pilotTicket])
check("pilot: its agent speaks for its ticket, the others untouched", attached[0].topicId == 300 && attached[1].topicId == 191)
check("pilot: asking Alex, its ticket is in À moi like any other", ball(pilotTicket, attached)! == (.me, .question), ball(pilotTicket, attached) as Any)
var held = Topic(id: 185, title: "New lead attempted", unread: true); held.heldBy = 300
check("pilot: a ticket of its queue goes with it, even unread", ball(held, attached) == nil)
var heldAsking = held; heldAsking.id = 10
check("pilot: a request of the ticket's own agent still comes to Alex", ball(heldAsking, attached + [asking])! == (.me, .request))
check("pilot: no fix, analyse or Notion on a pilot; its next step opens it",
      !TicketActions.of(pilotTicket).contains { [.fix, .analyse, .chat, .notion].contains($0.op) } && NextStep.of(pilotTicket).action == .goAgent(130))
// Dernière action: the latest of Notion (and who), PR, agent; new after the last read, with the other news counted.
let byWho = Entry.parse("2026-12-23T10:00:00.000Z status@Vincent Mazza: Statut de ton ticket, Status : In progress → Code review")
check("a log line says who: kind@who", byWho.first?.kind == "status" && byWho.first?.who == "Vincent Mazza", byWho)
var la = Topic(id: 8, title: "Export", unread: true, log: "2026-12-23T09:00:00.000Z comment@Ana: Commentaire sur ton ticket : vu\n2026-12-23T10:00:00.000Z status@Vincent Mazza: Statut de ton ticket, Status : In progress → Code review")
la.seenAt = "2026-12-23T08:00:00.000Z"
let l1 = LastAction.of(la)
check("last action: the latest Notion event, who first", l1?.text == "Vincent Mazza · Statut In progress → Code review" && l1?.new == true && l1?.more == 1, l1 as Any)
la.prs = [PR(number: 24924, url: "u", state: "merged")]; la.prs[0].event = "merged"; la.prs[0].eventAt = "2026-12-23T11:00:00.000Z"
check("last action: a PR change after it wins", LastAction.of(la)?.text == "PR #24924 mergée" && LastAction.of(la)?.tone == "merged", LastAction.of(la) as Any)
la.seenAt = "2026-12-23T12:00:00.000Z"
check("last action: read since, grey and no count", LastAction.of(la)?.new == false && LastAction.of(la)?.more == 0)
check("last action: a comment without who keeps its words", LastAction.notionLine(Entry.parse("2026-12-23T09:00:00.000Z comment: Commentaire sur ton ticket : on en parle ?")[0])?.text == "Commentaire : on en parle ?")
// A notification's mark in the history: under the Notion step it is about; an agent's is a step of its own; echoes out.
let steps = Activity.of(Topic(id: 3, title: "t", log: "2026-12-23T10:00:00.000Z comment@Ana: Commentaire sur ton ticket : vu\n2026-12-23T11:00:00.000Z status: Statut de ton ticket, Status : A → B"), agents: false)
let noticesIn = [Notice(id: 1, at: "2026-12-23T10:00:20.000Z", eventAt: "2026-12-23T10:00:00.000Z"),
          Notice(id: 2, at: "2026-12-23T11:02:00.000Z"), // an old one without its event's time: the step just before
          Notice(id: 3, at: "2026-12-23T11:02:01.000Z", mac: "crew"), // the poller's echo of Crew's
          Notice(id: 4, at: "2026-12-23T12:00:00.000Z", agentId: 158, seq: 4200)]
let placedNs = Notice.place(noticesIn, in: steps)
let commentStep = steps.first { $0.kind == "comment" }!.id, statusStep = steps.first { $0.kind == "status" }!.id
check("notice: under the step it is about", placedNs.under[commentStep]?.map(\.id) == [1] && placedNs.under[statusStep]?.map(\.id) == [2], placedNs.under)
check("notice: an agent's is a step of its own, an echo is left out", placedNs.own.map(\.id) == [4], placedNs.own.map(\.id))
check("notice: where it went in a few words", Notice(id: 5, at: "2026-12-23T13:07:00.000Z", mac: "shown", phone: 1).mark.hasPrefix("Mac et téléphone "))
// Notifications: a ticket entering À moi, once; a newer Notion event is news again; several at once, one message.
let mention = Topic(id: 7, title: "Export", unread: true, log: "2026-12-22T10:00:00.000Z mention: @Alex")
let a1 = Attention.entries([mention, Topic(id: 95, title: "Idée")], agents: [], seen: [:])
check("attention: only what enters À moi for a reason worth it", a1.map(\.id) == [7], a1.map(\.id))
check("attention: the first run ever tells nothing, then knows it all", Attention.news(a1, known: nil).isEmpty)
check("attention: already told, not again", Attention.news(a1, known: Set(a1.map(\.key))).isEmpty)
var again = mention; again.log += "\n2026-12-22T11:00:00.000Z comment: une autre"
check("attention: a new comment on a ticket still unread is news", Attention.news(Attention.entries([again], agents: [], seen: [:]), known: Set(a1.map(\.key))).count == 1)
let idle = Topic(id: 5, title: "t", state: "doing", section: "doing")
check("attention: a ticket left in progress stays silent", Attention.entries([idle], agents: [], seen: [:]).isEmpty)
let two = Attention.entries([mention, Topic(id: 190, title: "Switch", state: "done", section: "done", prs: [openPR])], agents: [], seen: [:])
check("attention: several at once, one message", Attention.message(two)?.title == "2 choses t’attendent", Attention.message(two) as Any)
check("attention: one, its ticket and why", Attention.message([a1[0]])?.title == "#7 Export" && Attention.message([a1[0]])?.body == "Nouveau dans Notion")
check("ball: within À moi, a request before a Notion event", BallWhy.request < BallWhy.notion && BallWhy.followUp < BallWhy.notion)

// "J'attends Robin, relance jeudi": the wait reminder in one line
let w1 = rt("j'attends Robin, relance jeudi")
check("wait: who and the follow-up day", w1?.kind == "wait" && w1?.text == "Robin" && paris.component(.weekday, from: w1!.due!) == 5 && paris.component(.hour, from: w1!.due!) == 10, w1 as Any)
let w2 = rt("en attente de Camille pour les exemples")
check("wait: no date, the next working day at 10", w2?.kind == "wait" && w2?.text == "Camille pour les exemples" && w2?.due != nil && !paris.isDateInWeekend(w2!.due!), w2 as Any)
check("wait: the preview says who and when", w2?.preview(now: thu).hasPrefix("J’attends Camille pour les exemples · relance ") == true, w2?.preview(now: thu) ?? "nil")
check("a plain reminder is not a wait", rt("demain relancer Sacha")?.kind == "date")

// The end-of-turn block in English (agents' language "en"), and either set whatever the setting.
let enTrio = TurnSummary.parse("PR opened.\n\n**Done**: PR #24301 opened, tests green\n**In progress**: CI (Crew is watching)\n**Next**: I'll follow the CI to green\n")
check("summary trio: the English labels", enTrio == TurnSummary(body: "PR opened.", done: "PR #24301 opened, tests green", running: "CI (Crew is watching)", next: "I'll follow the CI to green"),
      enTrio as Any)
check("summary trio: English without bold, any case, list markers", TurnSummary.parse("done: nothing\n- in progress : nothing\nNEXT :** propose the fixci card")?.next == "propose the fixci card")
check("summary trio: English bold around the colon", TurnSummary.parse("**Done:** a\n**In progress:** b\n**Next:** c")?.running == "b")
check("summary trio: a mixed block still reads", TurnSummary.parse("**Done**: a\n**En cours** : b\n**Next**: c")?.next == "c")
check("summary trio: English, in that order only", TurnSummary.parse("**Done**: a\n**Next**: c\n**In progress**: b") == nil)
check("summary trio: Doneness is not Done", TurnSummary.parse("Doneness: a\n**In progress**: b\n**Next**: c") == nil)

// MARK: l10n: the English UI
// Every tr("…") literal of the apps has its English entry (L10nEnglish.swift), with the same placeholders; none is
// built by interpolation (it would never match a key). Read from the sources: the table is the lines `"fr": "en",`.
let l10nSources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
func l10nLiterals(_ pattern: String, in text: String) -> [String] {
  let re = try! NSRegularExpression(pattern: pattern)
  return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range(at: 1), in: text).map { String(text[$0]) } }
}
let l10nTableText = (try? String(contentsOf: l10nSources.appendingPathComponent("InboxCore/L10nEnglish.swift"), encoding: .utf8)) ?? ""
var l10nTable: [String: String] = [:]
var l10nDuplicates: [String] = []
for line in l10nTableText.split(separator: "\n") {
  let kv = l10nLiterals(#"^\s*"((?:[^"\\]|\\.)*)": ""#, in: String(line))
  guard let key = kv.first else { continue }
  if l10nTable[key] != nil { l10nDuplicates.append(key) }
  l10nTable[key] = l10nLiterals(#"": "((?:[^"\\]|\\.)*)",?\s*$"#, in: String(line)).first ?? ""
}
var l10nKeys: [String: String] = [:] // key → the file it is in
for case let file as URL in FileManager.default.enumerator(at: l10nSources, includingPropertiesForKeys: nil)!
where file.pathExtension == "swift" && !file.path.contains("/checks/") && file.lastPathComponent != "L10nEnglish.swift" {
  let code = ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n")
    .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
  for key in l10nLiterals(#"\btr\("((?:[^"\\]|\\.)*)""#, in: code) { l10nKeys[key] = file.lastPathComponent }
}
func l10nPlaceholders(_ s: String) -> [String] {
  l10nLiterals(#"%(?:\d+\$)?([-+ 0#]*\d*(?:\.\d+)?l{0,2}[@dfsu]|%)"#, in: s).filter { $0 != "%" }
    .map { $0.replacingOccurrences(of: #"^[-+ 0#]*\d*(\.\d+)?"#, with: "", options: .regularExpression) }
}
let l10nMissing = l10nKeys.keys.filter { l10nTable[$0] == nil }.sorted().map { "\(l10nKeys[$0]!): \($0)" }
check("l10n: every tr(\"…\") of the apps has an English entry", !l10nKeys.isEmpty && l10nMissing.isEmpty, "\(l10nMissing.count) missing:\n  " + l10nMissing.joined(separator: "\n  "))
let l10nInterpolated = l10nKeys.keys.filter { $0.contains("\\(") }.sorted()
check("l10n: no tr() key is interpolated (format placeholders instead)", l10nInterpolated.isEmpty, l10nInterpolated)
check("l10n: no key twice in the English table", l10nDuplicates.isEmpty, l10nDuplicates)
let l10nBadArgs = l10nTable.filter { l10nPlaceholders($0.key).sorted() != l10nPlaceholders($0.value).sorted() }.keys.sorted()
check("l10n: each translation keeps its text's placeholders", l10nBadArgs.isEmpty, l10nBadArgs)


// The texts in English: actions, a toast, the settings' titles; their ids stay French.
L10n.language = "en"
let enActions = TicketActions.of(open, inIDE: true)
check("l10n en: a ticket's actions in English", enActions.contains { $0.label == "Fix" && $0.op == .fix }
      && enActions.contains { $0.label == "Open in Notion" } && enActions.contains { $0.label == "Mark all read" }, enActions.map(\.label))
check("l10n en: the done toast", enActions.first { $0.op == .status("done") }?.done == "→ Done", enActions.first { $0.op == .status("done") }?.done ?? "nil")
check("l10n en: a settings page shown in English, found in both languages, its id kept",
      InboxCore.tr(SettingsMap.pages[2].title) == "Memory and permissions" && SettingsMap.pages(matching: "permissions").map(\.title).contains("Mémoire et autorisations")
      && SettingsMap.pages(matching: "langue").map(\.title) == ["Général"] && SettingsMap.pages(matching: "language").map(\.title) == ["Général"]
      && SettingsMap.places.contains { $0.title == "Memory and permissions" && $0.target == .settings("Mémoire et autorisations") },
      SettingsMap.pages(matching: "language").map(\.title))
check("l10n en: dates follow the language", L10n.locale.identifier == "en_US" && Clock.ago(Date(timeIntervalSinceNow: -180)) == "3 min")
L10n.language = "fr"
check("l10n fr: back to French", TicketActions.of(open, inIDE: true).contains { $0.label == "Corriger" } && L10n.locale.identifier == "fr_FR")

// MARK: one vocabulary: a board section and its filter name one reason the same way, in both languages
func vocabulary() -> [String] {
  var bad: [String] = []
  for w in BallWhy.allCases where w.label.isEmpty || w.plural.isEmpty { bad.append("empty \(w)") }
  for r in WaitReason.allCases where r.group != r.why.plural { bad.append("group \(r)") }
  if Ball.waiting.title != BallWhy.waitingOn.label || Ball.agent.title != BallWhy.working.label { bad.append("ball titles") }
  let states: [AgentState] = [.needsOk, .question, .working, .preparing, .finished, .failed, .paused, .ended, .open]
  for st in states {
    let l = st.label.lowercased()
    if l.isEmpty || l.contains("non lu") || l.contains("unread") { bad.append("state \(st): \(st.label)") }
  }
  for k in ["fix", "analyse", "pilot", "chat"] where states.contains(where: { $0.label.contains(AgentKind.label(k)) }) { bad.append("kind in a state: \(k)") }
  return bad
}
let boardPairs = [(BallWhy.request, "Autorisation à donner", "Autorisations"), (.question, "Question pour toi", "Questions"),
                  (.proposal, "Proposition à valider", "Propositions"), (.finished, "Agent a fini", "Agents ayant fini"),
                  (.working, "Agent en cours", "Agents en cours"), (.waitingOn, "En attente de quelqu’un", "En attente de quelqu’un")]
check("vocabulary fr: each section and its filter from one source, none says unread", vocabulary().isEmpty
      && boardPairs.allSatisfy { $0.0.label == $0.1 && $0.0.plural == $0.2 } && Ball.ship.title == "À merger / en prod", vocabulary())
check("vocabulary fr: agent states and kinds", AgentState.needsOk.label == "attend ton ok" && AgentState.paused.label == "en pause"
      && AgentState.finished.label == "fini" && AgentKind.label("chat") == "discussion" && AgentState.of(status: "input").quiet)
let askingAgents = try! EngineEvent.decoder.decode([EngineAgent].self, from: Data(#"[{"id":5,"topic_id":40,"kind":"fix","status":"input","started_at":"x","last_seq":3,"pending":[],"suite":"ton go sur le plan ?"}]"#.utf8))
check("a row's line does not repeat its section", BallRules.line(Topic(id: 40, title: "q"), why: .question, agents: askingAgents) == "ton go sur le plan ?"
      && AgentState.of(askingAgents[0], seen: 0) == .question, BallRules.line(Topic(id: 40, title: "q"), why: .question, agents: askingAgents))
L10n.language = "en"
check("l10n en: a browser step quotes in English, « » stays French",
      Transcript.requestHeadline("mcp__browser__browser_type", .object(["text": .string("Save")])).contains("“Save”"),
      Transcript.requestHeadline("mcp__browser__browser_type", .object(["text": .string("Save")])))
let enPairs = [(BallWhy.request, "Needs your permission", "Permissions"), (.question, "Question for you", "Questions"),
               (.proposal, "Proposal to review", "Proposals"), (.finished, "Agent finished", "Finished"), (.working, "Agent working", "Agents working"),
               (.waitingOn, "Waiting on someone", "Waiting on someone")]
check("vocabulary en: the same pairs, none says unread", vocabulary().isEmpty && enPairs.allSatisfy { $0.0.label == $0.1 && $0.0.plural == $0.2 }
      && Ball.ship.title == "To merge / release" && AgentState.needsOk.label == "needs your ok" && AgentKind.label("chat") == "chat"
      && ProposedAction.verb([act("next")]) == "Continue" && ProposedAction.verb([act("fix")]) == "Start the fix"
      && ProposedAction.verb([act("done"), act("remind")]) == "Apply 2 actions" && InboxCore.tr("Ignorer") == "Dismiss",
      vocabulary() + enPairs.map { "\($0.0.label) / \($0.0.plural)" })
L10n.language = "fr"

// MARK: reminders typed in English, whatever the UI language (ReminderText), on Thursday 17/12/2026 15:00
check("en: tomorrow at an hour, am", rt("tomorrow 10am run the backfill") == ReminderText(kind: "date", due: at(18, 10), text: "Run the backfill"), rt("tomorrow 10am run the backfill") as Any)
check("en: tomorrow at 10", rt("tomorrow at 10 check the logs") == ReminderText(kind: "date", due: at(18, 10), text: "Check the logs"), rt("tomorrow at 10 check the logs") as Any)
check("en: a weekday is the next one", rt("monday check the logs")?.due == at(21, 10) && rt("on friday at 2pm demo")?.due == at(18, 14), rt("on friday at 2pm demo") as Any)
check("en: next week, its Monday at 10", rt("next week clean up the flags") == ReminderText(kind: "date", due: at(21, 10), text: "Clean up the flags"), rt("next week clean up the flags") as Any)
check("en: in days, in hours", rt("in 3 days follow up")?.due == at(20, 15) && rt("in 2 hours check the drift")?.due == at(17, 17) && rt("in an hour ping")?.due == at(17, 16),
      (rt("in 3 days follow up") as Any, rt("in 2 hours check the drift") as Any))
check("en: the time formats", rt("10:30pm deploy")?.due == at(17, 22, 30) && rt("14:00 sync")?.due == at(18, 14) && rt("tomorrow 12am x")?.due == at(18, 0)
      && rt("tomorrow 9 pm x")?.due == at(18, 21), (rt("10:30pm deploy") as Any, rt("14:00 sync") as Any))
check("en: on release, in prod, when in production: the prod kind", rt("on release: run the backfill") == ReminderText(kind: "prod", due: nil, text: "Run the backfill")
      && rt("run the backfill in prod") == ReminderText(kind: "prod", due: nil, text: "Run the backfill")
      && rt("check the export when in production") == ReminderText(kind: "prod", due: nil, text: "Check the export")
      && rt("once it's released close it")?.kind == "prod", rt("check the export when in production") as Any)
check("en: the release notes are not a release", rt("read the release notes tomorrow")?.kind == "date", rt("read the release notes tomorrow") as Any)
let we1 = rt("waiting for Sam on the examples")
check("en: waiting for someone, the next working day at 10", we1?.kind == "wait" && we1?.text == "Sam on the examples" && we1?.due == at(18, 10), we1 as Any)
let we2 = rt("waiting for Robin, follow up thursday")
check("en: waiting, the follow-up day", we2?.kind == "wait" && we2?.text == "Robin" && we2?.due == at(24, 10), we2 as Any)
check("en: the asking words go", rt("remind me to run the backfill tomorrow")?.text == "Run the backfill", rt("remind me to run the backfill tomorrow") as Any)
check("en: a date follows the UI's order unless the numbers say", ReminderText.parse("12/22 at 11am close", now: thu, calendar: paris, monthFirst: true)?.due == at(22, 11)
      && ReminderText.parse("22/12 close", now: thu, calendar: paris, monthFirst: true)?.due == at(22, 10)
      && ReminderText.parse("03/01 x", now: thu, calendar: paris, monthFirst: true)?.due == at(1, 10, month: 3, year: 2027)
      && rt("03/01 x")?.due == at(3, 10, month: 1, year: 2027))
check("fr still: next week and the day after tomorrow", rt("la semaine prochaine ranger")?.due == at(21, 10) && rt("après-demain 9h point")?.due == at(19, 9))
L10n.language = "en"
check("en: the preview in English", we1?.preview(now: thu).hasPrefix("Waiting for Sam on the examples · follow up ") == true
      && rt("on release: run the backfill")?.preview(now: thu) == "When it’s in production · Run the backfill", we1?.preview(now: thu) ?? "nil")
let iso = ISO8601DateFormatter()
func again(_ r: Reminder) -> ReminderText? { ReminderText.parse(ReminderText.line(r, now: thu, calendar: paris), now: thu, calendar: paris) }
let soon = Reminder(kind: "date", dueAt: iso.string(from: at(21, 10)), text: "Check"), far = Reminder(kind: "date", dueAt: iso.string(from: at(30, 9, 30)), text: "")
let waitOn = Reminder(kind: "wait", dueAt: iso.string(from: at(18, 10)), text: "Sam")
check("en: a reminder's line, to change it, reads back the same", ReminderText.line(soon, now: thu, calendar: paris) == "monday 10:00: Check" && again(soon)?.due == at(21, 10)
      && ReminderText.line(far, now: thu, calendar: paris) == "12/30 at 09:30" && again(far)?.due == at(30, 9, 30)
      && ReminderText.line(waitOn, now: thu, calendar: paris) == "waiting for Sam, follow up tomorrow 10:00" && again(waitOn) == ReminderText(kind: "wait", due: at(18, 10), text: "Sam")
      && again(Reminder(kind: "prod", text: "Run it")) == ReminderText(kind: "prod", due: nil, text: "Run it"),
      (ReminderText.line(soon, now: thu, calendar: paris), ReminderText.line(far, now: thu, calendar: paris), ReminderText.line(waitOn, now: thu, calendar: paris)))
let enLog = Entry.parse("2026-12-15T10:00:00.000Z comment: Comment on your ticket: Léa : still broken\n2026-12-15T11:00:00.000Z status: Status of your ticket, Lifecycle: Ongoing → Review")
check("en: the engine's English journal lines read as the French ones", enLog[0].headline == "Comment on your ticket" && enLog[0].body == "Léa : still broken"
      && enLog[1].headline == "Status: Ongoing → Review", enLog.map(\.headline))
L10n.language = "fr"
check("fr: a reminder's line, to change it, reads back the same", ReminderText.line(soon, now: thu, calendar: paris) == "lundi 10:00 : Check" && again(soon)?.due == at(21, 10)
      && ReminderText.line(far, now: thu, calendar: paris) == "30/12 à 09:30" && again(far)?.due == at(30, 9, 30)
      && again(waitOn) == ReminderText(kind: "wait", due: at(18, 10), text: "Sam"),
      (ReminderText.line(soon, now: thu, calendar: paris), ReminderText.line(far, now: thu, calendar: paris), ReminderText.line(waitOn, now: thu, calendar: paris)))

exit(failed == 0 ? 0 : 1)
