#!/bin/bash
# The inbox's actions on inbox.db, for the apps (app/) and the engine (engine/server.mjs).
# Usage: ticket-action.sh <json|seen-all|pr-event NUMBER LINE…|link-pr TOPIC PR|unlink-pr TOPIC PR|newticket ARGS…|
#                          seen|prompt|triaged|doing|ignored|done> [TOPIC_ID]
# A ticket is unread while a Notion event came after the user last acted on it here; acting on a ticket marks it read.
# The schema is owned by notion.mjs (openDb).
set -euo pipefail
DB="${NOTION_INBOX_DB:-$HOME/.notion-inbox/inbox.db}"
action="${1:?action}" id="${2:-}"

HERE=$(cd "$(dirname "$0")" && pwd)
NOW="strftime('%Y-%m-%dT%H:%M:%fZ','now')"
UNREAD="(t.event_at IS NOT NULL AND (t.seen_at IS NULL OR t.event_at > t.seen_at))" # same as UNREAD in notion.mjs

q() { sqlite3 -cmd ".timeout 3000" -separator $'\t' "$DB" "$1"; }
# SQL expression ranking an agent row, best first: 5 needs input, 4 failed, 3 working, 2 live (no status yet),
# 1 ended (resumable). An engine agent is live until it ends: the engine marks the ones it was running ended when it
# restarts. Agents from before the engine (host not 'engine') are only resumable.
# label_sql ID_COLUMN: an agent's default name, the user's first own message to it (the kick-off prompt, slash commands
# and one-word replies skipped), cut at 40 characters. Same expression as Engine.LABEL in engine/engine.mjs.
label_sql() {
  cat <<SQL
(SELECT substr(trim(replace(json_extract(e.data, '$.text'), char(10), ' ')), 1, 40) FROM agent_events e
      WHERE e.agent_id = $1 AND e.type = 'user' AND length(trim(json_extract(e.data, '$.text'))) >= 6
        AND json_extract(e.data, '$.text') NOT LIKE '/%' AND json_extract(e.data, '$.text') NOT LIKE 'Analyse le ticket%'
        AND json_extract(e.data, '$.text') NOT LIKE 'Corrige le ticket%'
        AND json_extract(e.data, '$.text') NOT LIKE 'Analyse the Notion ticket%' AND json_extract(e.data, '$.text') NOT LIKE 'Fix the Notion ticket%'
        AND json_extract(e.data, '$.text') NOT LIKE 'This session is being continued%'
        AND json_extract(e.data, '$.text') NOT LIKE 'You take over the work of a previous agent%'
        AND json_extract(e.data, '$.text') NOT LIKE 'Tu reprends le travail d%'
        AND json_extract(e.data, '$.text') NOT LIKE 'Go ahead:%' AND json_extract(e.data, '$.text') NOT LIKE 'Vas-y :%' ORDER BY e.seq LIMIT 1)
SQL
}

rank_sql() {
  echo "CASE WHEN host = 'engine' AND status <> 'ended' THEN CASE status WHEN 'input' THEN 5 WHEN 'failed' THEN 4 WHEN 'working' THEN 3 WHEN 'preparing' THEN 3 ELSE 2 END ELSE 1 END"
}

if [ "$action" = json ]; then
  # The topics for the Spotlight panel (app/), as one JSON object, in the same sections and order as list: the open
  # ones, then the closed ones it only shows while searching (done or ignored in the last 14 days, or with a PR, so a
  # PR number still finds its ticket): {"poll_minutes", "topics": [{id, title, url, state,
  # section (you|todo|doing|later|done|ignored; later: set aside until its reminder), unread, kind, minutes,
  # notion_status, notion_closed, muted, log (its tail, "<ISO> <kind>: <detail>" lines), reminder {kind, due_at, text,
  # fired_at} or null, pilot (a pilot's own ticket: its agent id), held_by (the ticket of the live pilot whose queue
  # holds it), agents [{id, kind, rank,
  # started_at, status_at}]
  # best first, prs [{number, url}]}]}. rank as in rank_sql: 5 needs input … 1 closed, resumable.
  rank=$(rank_sql)
  # The engine creates it too (notion.mjs); here as well so the feed never breaks on an inbox from before reminders.
  q "CREATE TABLE IF NOT EXISTS reminders (topic_id INTEGER PRIMARY KEY, kind TEXT NOT NULL, due_at TEXT, text TEXT NOT NULL DEFAULT '',
    created_at TEXT NOT NULL, fired_at TEXT)" >/dev/null
  # A pilot is a ticket too (pilots.topic_id, from the engine): its agent, and the pilot whose live queue holds a ticket.
  # NULL on an inbox the engine has not migrated yet, so the feed never breaks.
  pilot_sql=NULL held_sql=NULL
  # The PR's last change (engine/prs.mjs), once the engine has added its columns.
  pr_event_sql="'event', NULL, 'event_at', NULL"
  [ "$(q "SELECT count(*) FROM pragma_table_info('prs') WHERE name = 'event_at'")" = 1 ] && pr_event_sql="'event', event, 'event_at', event_at"
  if [ "$(q "SELECT count(*) FROM pragma_table_info('pilots') WHERE name = 'topic_id'")" = 1 ]; then
    pilot_sql="(SELECT agent_id FROM pilots WHERE topic_id = t.id)"
    held_sql="(SELECT p.topic_id FROM pilot_items i JOIN pilots p ON p.agent_id = i.pilot_id JOIN agents pa ON pa.id = p.agent_id
      WHERE i.topic_id = t.id AND pa.status <> 'ended' AND i.state NOT IN ('handled', 'skipped') AND p.topic_id IS NOT NULL
      ORDER BY p.agent_id DESC LIMIT 1)"
  fi
  q "WITH a AS (SELECT topic_id, max($rank) AS r, max(CASE WHEN status IN ('input', 'failed') THEN status_at END) AS input_at
      FROM agents GROUP BY topic_id),
    rows AS (SELECT t.*, coalesce(a.r, 0) AS r, $UNREAD AS unread,
      CASE WHEN a.r >= 4 THEN a.input_at ELSE coalesce(t.event_at, t.updated_at) END AS at
      FROM topics t LEFT JOIN a ON a.topic_id = t.id WHERE t.state NOT IN ('done','ignored')
        OR t.updated_at > strftime('%Y-%m-%dT%H:%M:%fZ', 'now', '-14 days') OR t.id IN (SELECT topic_id FROM prs))
    SELECT json_object(
      'poll_minutes', (SELECT CAST((julianday('now') - julianday(v)) * 1440 AS INTEGER) FROM meta WHERE k = 'last_poll'),
      'topics', (SELECT coalesce(json_group_array(json(o)), json('[]')) FROM (SELECT json_object(
        'id', t.id, 'title', coalesce(t.title, ''), 'url', coalesce(t.url, ''), 'state', t.state,
        'section', CASE WHEN t.state IN ('done','ignored') THEN t.state
          WHEN EXISTS (SELECT 1 FROM reminders rm WHERE rm.topic_id = t.id AND rm.fired_at IS NULL) THEN 'later'
          WHEN t.unread OR t.r >= 4 THEN 'you'
          WHEN t.state = 'doing' THEN 'doing' ELSE 'todo' END,
        'unread', json(CASE WHEN t.unread THEN 'true' ELSE 'false' END),
        'kind', coalesce(t.last_kind, ''), 'minutes', max(0, CAST((julianday('now') - julianday(t.at)) * 1440 AS INTEGER)),
        'notion_status', coalesce(t.notion_status, ''), 'notion_closed', json(CASE WHEN t.notion_closed THEN 'true' ELSE 'false' END),
        'muted', json(CASE WHEN EXISTS (SELECT 1 FROM muted_authors m WHERE m.id = t.creator) THEN 'true' ELSE 'false' END),
        'log', substr(t.log, -4000), 'seen_at', t.seen_at,
        'parent', t.parent_title,
        'pilot', $pilot_sql, 'held_by', $held_sql,
        'reminder', (SELECT json_object('kind', kind, 'due_at', due_at, 'text', text, 'fired_at', fired_at)
          FROM reminders WHERE topic_id = t.id),
        'by', (SELECT coalesce(json_group_array(name), json('[]')) FROM (SELECT name FROM people WHERE id = t.creator AND name IS NOT NULL
          UNION SELECT pe.name FROM pages pg, json_each(pg.snapshot) p, json_each(p.value, '\$.value') u JOIN people pe ON pe.id = u.value
            WHERE pg.id = t.page_id AND p.key LIKE '%reported by%' AND pe.name IS NOT NULL)),
        'people', (SELECT coalesce(json_group_array(name), json('[]')) FROM (SELECT name FROM people WHERE id = t.creator AND name IS NOT NULL
          UNION SELECT pe.name FROM pages pg, json_each(pg.snapshot) p, json_each(p.value, '\$.value') u JOIN people pe ON pe.id = u.value
            WHERE pg.id = t.page_id AND json_extract(p.value, '\$.type') = 'people' AND pe.name IS NOT NULL)),
        'agents', (SELECT coalesce(json_group_array(json_object('id', id, 'kind', kind, 'rank', rk,
            'started_at', started_at, 'status_at', status_at, 'label', label, 'parent_name', parent_name)), json('[]'))
          FROM (SELECT ag.id, ag.kind, $rank AS rk, ag.started_at, ag.status_at, $(label_sql ag.id) AS label,
              (SELECT name FROM pilots p WHERE p.agent_id = ag.parent_id) AS parent_name
            FROM agents ag WHERE ag.topic_id = t.id ORDER BY rk DESC, ag.id DESC)),
        'prs', (SELECT coalesce(json_group_array(json_object('number', number, 'url', url, 'title', title, 'state', state,
            'draft', json(CASE WHEN draft THEN 'true' ELSE 'false' END), 'checks', checks, 'review', review,
            'loop', json(CASE WHEN loop_at > strftime('%Y-%m-%dT%H:%M:%fZ', 'now', '-10 minutes') THEN 'true' ELSE 'false' END),
            'loop_event', loop_event, $pr_event_sql)), json('[]'))
          FROM (SELECT * FROM prs WHERE topic_id = t.id ORDER BY created_at DESC))
      ) AS o FROM rows t
      ORDER BY CASE t.state WHEN 'done' THEN 3 WHEN 'ignored' THEN 4 ELSE
        CASE WHEN t.unread OR t.r >= 4 THEN 0 WHEN t.state = 'doing' THEN 2 ELSE 1 END END, t.at DESC)))"
  exit
fi

if [ "$action" = seen-all ]; then
  q "UPDATE topics SET seen_at = $NOW WHERE state NOT IN ('done','ignored') AND $(sed 's/t\.//g' <<<"$UNREAD")"
  exit
fi

if [ "$action" = pr-event ]; then
  # pr-event NUMBER LINE…: what a PR watch loop (watch_prs.sh) sees on a PR, live. "tick" each pass (the loop is alive),
  # else one of its lines: "STATE OPEN merge=… decision=APPROVED", "CHECK <name> FAILURE", a review or comment.
  [[ "$id" =~ ^[0-9]+$ ]] || exit 0
  shift 2 || true
  line="$*"
  where="url LIKE '%/pull/$id'"
  sets="loop_at = $NOW"
  if [ "$line" != tick ] && [ -n "$line" ]; then
    sets="$sets, loop_event = '$(printf '%s' "${line:0:200}" | sed "s/'/''/g")'"
    if [[ "$line" =~ STATE\ ([A-Z]+).*decision=([A-Z_]*) ]]; then
      sets="$sets, state = lower('${BASH_REMATCH[1]}')"
      case "${BASH_REMATCH[2]}" in APPROVED) sets="$sets, review = 'approved'" ;; CHANGES_REQUESTED) sets="$sets, review = 'changes'" ;; REVIEW_REQUIRED) sets="$sets, review = 'required'" ;; esac
    elif [[ "$line" =~ CHECK\ .*(FAILURE|CANCELLED|TIMED_OUT) ]]; then
      sets="$sets, checks = 'fail'"
    fi
  fi
  q "UPDATE prs SET $sets WHERE $where"
  exit 0
fi

if [ "$action" = link-pr ] || [ "$action" = unlink-pr ]; then
  # link-pr TOPIC PR: tie a PR opened outside the inbox agents (URL, or a number of the configured GitHub repo) to a ticket.
  [[ "$id" =~ ^[0-9]+$ ]] && [ -n "${3:-}" ] || { echo "usage: $0 $action TOPIC PR_URL|NUMBER" >&2; exit 1; }
  exec node --input-type=module -e '
    import { openDb } from "'"$HERE"'/notion.mjs";
    import { linkPr, unlinkPr } from "'"$HERE"'/engine/prs.mjs";
    const [action, id, pr] = process.argv.slice(1);
    const db = openDb();
    try {
      if (action === "unlink-pr") {
        const r = unlinkPr(db, Number(id), pr);
        console.log(r.removed ? `topic ${id}: ${r.url} unlinked` : `topic ${id}: ${r.url} was not linked`);
      } else {
        const r = linkPr(db, Number(id), pr);
        if (r.topic_id !== Number(id)) throw new Error(`${r.url} is already linked to topic ${r.topic_id}`);
        console.log(`topic ${id}: ${r.url} ${r.added ? "linked" : "already linked"}`);
      }
    } catch (e) { console.error(e.message); process.exit(1); }
  ' "$action" "$id" "$3"
fi

# Key actions leave a trace (fzf runs them silently): ~/.notion-inbox/pane.log, with their errors.
if [ "$action" != json ]; then # json runs on every refresh
  LOG="$(dirname "$DB")/pane.log"
  echo "$(date '+%F %T') $action ${id:--}" >>"$LOG"
  exec 2>>"$LOG"
  trap 'rc=$?; [ $rc -eq 0 ] || echo "$(date "+%F %T") $action $id failed: exit $rc" >>"$LOG"' EXIT
fi

if [ "$action" = newticket ]; then
  # newticket dbs | adopt URL | create DB_ID TITLE: new.mjs for the apps, its error on stdout (they show it).
  shift
  exec node --no-warnings "$HERE/new.mjs" "$@" 2>&1
fi

[[ "$id" =~ ^[0-9]+$ ]] || { echo "topic id expected" >&2; exit 1; }
url=$(q "SELECT url FROM topics WHERE id = $id")
title=$(q "SELECT title FROM topics WHERE id = $id")

set_state() { q "UPDATE topics SET state = '$1', updated_at = $NOW WHERE id = $id"; }
mark_seen() { q "UPDATE topics SET seen_at = $NOW WHERE id = $id"; }

# PRs the ticket's agents already opened, as context for the next agent.
prs_context() {
  local list
  list=$(q "SELECT url FROM prs WHERE topic_id = $id ORDER BY created_at" | paste -sd' ' -)
  [ -n "$list" ] && printf ' PR(s) already open for this ticket: %s: start from there.' "$list"
}

# The user's own Claude Code command for a full fix (config "commands": {"fix": "/ticket"}): the fix agent's first
# message is then that command and the ticket's URL; without it, a built-in instruction. The prompts are English; the
# engine adds the language the agent talks to the user in (engine/language.mjs).
CONFIG="${CREW_CONFIG:-$HOME/.notion-inbox/config.json}"
fix_command=""
[ -f "$CONFIG" ] && command -v jq >/dev/null && fix_command=$(jq -r '.commands.fix // empty' "$CONFIG" 2>/dev/null || true)
analyse_prompt="Analyse the Notion ticket $url (inbox topic #$id).$(prs_context || true) Read it with its comments, check in the code on the up-to-date main branch, then give: what is asked, whether it is real, the likely cause (file:line), the fix plan, the regression test to add. READ ONLY: write nothing to Notion (no status, no Dev, no comment), change no code, no branch nor commit. End by asking me whether I start ${fix_command:-the fix}."
fix_prompt="Fix the Notion ticket $url (inbox topic #$id).$(prs_context || true) Read it in full with its comments, reproduce the problem, find the cause, then fix it on a dedicated branch with a regression test that fails before the fix and passes after. Then open the PR. Write nothing to Notion (status, comment, fields) without my go."

case "$action" in
  seen) mark_seen ;;
  prompt) # prompt TOPIC analyse|fix|chat|chat: the first message of a new agent, for the IDE engine (chat: the context put
    # before the user's own first message)
    case "${3:-analyse}" in
      chat) # a free agent: it starts from the ticket itself, read in full, before the user's first words
        nstatus=$(q "SELECT coalesce(notion_status, '') FROM topics WHERE id = $id")
        parent=$(q "SELECT coalesce(parent_title, '') FROM topics WHERE id = $id")
        printf 'Context: Notion ticket "%s" %s (inbox topic #%s%s%s), in your worktree.%s Before answering, read the ticket in full with its comments (Notion), and the linked PRs if any; then answer my message based on them. Write nothing to Notion, the code or GitHub without my go.\n\n' \
          "$title" "$url" "$id" "${nstatus:+, status $nstatus}" "${parent:+, parent \"$parent\"}" "$(prs_context || true)" ;;
      analyse) printf '%s' "$analyse_prompt" ;;
      fix) if [ -n "$fix_command" ]; then printf '%s %s%s' "$fix_command" "$url" "$(prs_context || true)"; else printf '%s' "$fix_prompt"; fi ;;
      *) echo "unknown kind: $3" >&2; exit 1 ;;
    esac
    ;;
  triaged|doing|ignored|done) mark_seen; set_state "$action" ;;
  *) echo "Unknown action: $action" >&2; exit 1 ;;
esac
