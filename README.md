<p align="center"><img src="docs/icon.png" width="128" alt="Crew"></p>

<h1 align="center">Crew</h1>

A macOS app that turns your Notion tickets into an inbox, and runs a Claude agent per ticket.

Crew watches the Notion databases you work in and shows only what changed for you: a ticket assigned to you, a
mention, a comment or a status change by someone else, a new ticket in your team. From any ticket you start an agent
(Claude Code, through the Claude Agent SDK) in its own git worktree: it analyses the ticket, or fixes it on a branch
and opens the pull request. Agents ask before anything that needs you, and everything they wait on shows up in one
place.

> **A personal project.** I built Crew for my own daily use and share the code as it is. I haven't really planned for
> other setups or for outside contributions, so expect rough edges. It is MIT licensed: read it, fork it, adapt it.

The interface and the agents are available in English and French.

## What you get

- **Crew.app**: the inbox on the left (what waits for you first), one tab per agent with its live conversation, its
  permission requests and its proposals as cards you accept or ignore, the ticket on the right (Notion, worktree, PRs,
  activity). A Network view shows the agents, Notion and GitHub talking, live.
- **Inbox Panel**: `⌥Space` from any app opens a Spotlight-like panel over the same inbox.
- **Agents per ticket**: *analyse* (read-only: what is asked, likely cause, plan, regression test) and *fix* (branch,
  fix, test, PR). A *pilot* takes several tickets, plans them in waves so agents never edit the same area at once, and
  starts one agent per ticket after your go. An *assistant* answers questions about your inbox.
- **PR follow-up**: Crew watches your PRs on GitHub (checks, reviews, merge) and hands a failing CI or a review comment
  back to the ticket's agent.
- **Reminders**: put a ticket aside until a date, or until its PRs are in production.
- **Claude Code integration**: an MCP server (`notion-inbox`) gives any Claude Code session your inbox: list topics,
  move them, find similar tickets, draft new ones.

Nothing is written to Notion, code or GitHub without your explicit go.

## Requirements

- macOS 15 or later, with Xcode or its command line tools (Swift 6)
- Node.js 22.5 or later
- [Claude Code](https://claude.com/claude-code), logged in: agents run on your Claude Code login (subscription or API
  key), through the [Claude Agent SDK](https://www.npmjs.com/package/@anthropic-ai/claude-agent-sdk), which is under
  Anthropic's own terms
- [GitHub CLI](https://cli.github.com), logged in (`gh auth login`)
- `jq` and `sqlite3` (both ship with macOS 15)
- A Notion workspace where you can create an integration

## Install

### 1. Create the Notion integration

1. Go to <https://www.notion.so/profile/integrations> and create an **internal** integration in your workspace.
2. Capabilities: *Read content*, *Update content*, *Insert content*, *Read comments*, *Insert comments*, and *Read
   user information including email addresses*.
3. Copy its secret (`ntn_…`).
4. In Notion, open each database that holds your tickets, then **••• > Connections > add your integration**. Crew
   only sees what is shared with it.

### 2. Run the setup

```sh
git clone https://github.com/oziks/crew-app.git ~/Projects/crew
cd ~/Projects/crew
./setup.sh
```

The script checks the tools above, stores the Notion secret in your Keychain (service `notion-inbox`), then asks:

- your first name (agents call you by it);
- your Notion email, to find you among the workspace's members;
- which shared databases to watch;
- your team, as written in a `Squad` property (optional: new tickets of your team then show up too);
- the git repository agents work in.

It then installs the Node dependencies, builds **Crew.app** and **Inbox Panel.app** into `~/Applications`, starts
the poller and the engine at login (launchd), and registers the `notion-inbox` MCP server with Claude Code.

Run it again any time: each step skips what is already done, and your previous answers are the defaults.

### 3. Open Crew

Open **Crew** from Spotlight. The first poll fills the inbox within a minute; `⌥Space` opens the panel.

## Configuration

Your answers live in `~/.notion-inbox/config.json` (see [`config.example.json`](config.example.json)):

| Key | What it does |
|---|---|
| `name` | Your first name, as agents and messages call you |
| `notion.userId` | Your Notion user id |
| `notion.watchedDatabases` | Databases whose new tickets and changes Crew follows |
| `notion.squad` | Your team in the databases' `Squad` property: its new tickets show up |
| `repo` | The repository agents work in (one worktree per ticket) |
| `branch` | The branch worktrees start from (default: the remote's default branch) |
| `worktrees` | Where ticket worktrees go (default `~/Projects/worktree`) |
| `github.repo` | `owner/name`, so a bare PR number (`#123`) means a PR of that repository |
| `links.github`, `links.notion` | What Crew's GitHub and Notion buttons open |
| `commands.fix` | Your own Claude Code command for a fix (e.g. `/ticket`): the fix agent starts with it instead of the built-in instruction |
| `devUrl` | Your app's local URL, for the agents' test browser |
| `settings` | Starting values for the settings page: `github.rereview` (a login asked to review again after each commit), `prod.url` (a URL answering the commit in production, for "in production" reminders) |

Environment variables of the same meaning win over the file (`NOTION_USER_ID`, `NOTION_WATCHED_DBS`, `NOTION_SQUAD`,
`NOTION_INBOX_REPO`, `NOTION_INBOX_BRANCH`, `NOTION_INBOX_WORKTREES`, `CREW_GITHUB_REPO`, `CREW_USER_NAME`), and
`CREW_CONFIG` points at another file. The rest is set in the app (`⌘,`).

## How it works

- **The poller** (`poller.mjs`, plain Node) reads the pages changed in your workspace every minute, diffs them
  against the last snapshot and records what concerns you in `~/.notion-inbox/inbox.db` (SQLite): one topic per
  ticket, with a state (to do, doing, done, ignored) and unread when a Notion event came after you last acted on it.
  Your own edits raise nothing.
- **The engine** (`engine/`) runs the agents through the Claude Agent SDK, one session per agent, in a git worktree
  per ticket. It serves the apps on `127.0.0.1:47821` with a token kept in `~/.notion-inbox/engine.json`.
- **The apps** (`app/`, SwiftUI) read the inbox and talk to the engine.
- **The MCP server** (`server.mjs`) exposes the inbox to Claude Code sessions.

Logs: `~/.notion-inbox/poller.log` and `engine.log`. `./service.sh status` and `engine/service.sh status` say whether
the services run.

## Uninstall

```sh
./service.sh uninstall
engine/service.sh uninstall
app/build.sh uninstall
claude mcp remove -s user notion-inbox
rm -rf ~/Applications/Crew.app ~/Applications/"Inbox Panel.app"
security delete-generic-password -s notion-inbox
rm -rf ~/.notion-inbox   # your inbox and settings
```

## Development

```sh
npm test                          # Node tests (poller, engine, MCP server)
cd app && swift run -q checks     # Swift checks (prints one line per check: ok or FAIL)
app/build.sh                      # rebuild and reinstall the apps
```

`NOTION_INBOX_DB`, `ENGINE_CONFIG` and `ENGINE_PORT` point the apps and the engine at a test inbox and engine;
`ENGINE_NOTION_FAKE=1` gives the engine a stand-in Notion.

## Limits

- macOS only.
- A mention in a page not shared with the integration is not seen; property changes can surface one or two minutes
  late (Notion batches `last_edited_time`).
- Status names and the `Squad` property follow common Notion setups; unusual schemas may need a tweak in
  `detect.mjs` and `engine/notion-status.mjs`.

## License

[MIT](LICENSE)
