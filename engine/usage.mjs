// The user's Claude plan usage (what /usage shows in Claude Code): the 7-day and 5-hour windows, in %. Read with Claude
// Code's own OAuth token from the keychain, sent only to Anthropic; kept a minute so the apps can poll it freely.
import { execFileSync } from "node:child_process";

const token = () => {
  const raw = execFileSync("security", ["find-generic-password", "-s", "Claude Code-credentials", "-w"], { encoding: "utf8" });
  return JSON.parse(raw).claudeAiOauth.accessToken;
};

const window_ = (w) => (w ? { percent: Math.round(w.utilization_precise ?? w.utilization ?? 0), resets_at: w.resets_at ?? null } : null);

// Kept 5 minutes: the plan's % moves slowly, and Anthropic answers 429 to a client that asks too often. A refusal
// keeps the last value (shown as it was) and waits before asking again: Retry-After when given, else 10 minutes.
export const createUsage = ({ fetchFn = fetch, read = token, ttl = 5 * 60_000, backoff = 10 * 60_000, now = Date.now } = {}) => {
  let cached = null;
  let at = 0;
  let quietUntil = 0;
  return async () => {
    if (cached && now() - at < ttl) return cached;
    if (now() < quietUntil) {
      if (cached) return cached;
      throw Object.assign(new Error("usage: waiting before asking again"), { status: 502 });
    }
    const res = await fetchFn("https://api.anthropic.com/api/oauth/usage", {
      headers: { Authorization: `Bearer ${read()}`, "anthropic-beta": "oauth-2025-04-20", "User-Agent": "notion-inbox-engine" },
    });
    if (!res.ok) {
      const after = Number(res.headers?.get?.("retry-after"));
      quietUntil = now() + (after > 0 ? after * 1000 : backoff);
      if (cached) return cached;
      throw Object.assign(new Error(`usage: ${res.status}`), { status: 502 });
    }
    const body = await res.json();
    cached = { seven_day: window_(body.seven_day), five_hour: window_(body.five_hour) };
    at = now();
    return cached;
  };
};
