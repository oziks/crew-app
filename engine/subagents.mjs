// The sub-agents the engine's agents delegate to, in place of Claude Code's own (same names, so an agent that asks for
// general-purpose or Explore gets these): low effort by default (models.mjs, use "subagent"), each told to stop early
// and answer NEEDS_MEDIUM when the task needs more, and a -medium variant (use "subagent_medium") its parent relaunches
// it with. Without this, every sub-agent ran on the parent's model at its effort.
import { choiceFor } from "./models.mjs";

export const NEEDS_MEDIUM = "NEEDS_MEDIUM";

const LOW = `You run at low effort. If the task needs deeper reasoning than low effort allows (a delicate design, a subtle cause to untangle, a trade-off between options), stop early and answer only: ${NEEDS_MEDIUM}: <the reason, one line>. Your agent will run you again at medium effort.`;
const MEDIUM = "You run at medium effort: your agent ran you again because a low-effort pass was not enough (its reason is in your instructions).";
const SOBER = "Sobriety: targeted grep and file excerpts before whole files, bounded outputs (head, limit; count before printing).";

const GENERAL = `You are a sub-agent of a Crew agent: do the task your instructions describe, fully, then give back a short and precise report (absolute paths, excerpts only when the exact text matters). ${SOBER}`;
const EXPLORE = `You are a read-only research sub-agent of a Crew agent: you locate (files, symbols, conventions, calls), you change nothing. Give back the conclusion (path:line and what answers the question), not the contents. ${SOBER}`;
const READ_ONLY = ["Edit", "Write", "MultiEdit", "NotebookEdit", "Agent"];

// The `agents` option of an agent's session: the low ones under Claude Code's names, the medium ones as named variants.
export const subagents = (db) => {
  const low = choiceFor(db, "subagent");
  const medium = choiceFor(db, "subagent_medium");
  const general = (choice, effortLine, description) => ({ description, prompt: `${GENERAL}\n${effortLine}`, model: choice.model, effort: choice.effort });
  const explore = (choice, effortLine, description) => ({ description, prompt: `${EXPLORE}\n${effortLine}`, model: choice.model, effort: choice.effort,
    disallowedTools: READ_ONLY, omitClaudeMd: true });
  const gp = general(low, LOW, `General-purpose agent: search, read and carry out a multi-step task. Low effort. If it answers ${NEEDS_MEDIUM}: <reason>, run the same task again with general-purpose-medium, adding the reason.`);
  return {
    "general-purpose": gp,
    // Claude Code's catch-all, the type used when none is named: the same low one.
    claude: gp,
    Explore: explore(low, LOW, `Read-only search in the code: locate files, symbols, conventions; gives back the conclusion without the contents. Low effort. If it answers ${NEEDS_MEDIUM}: <reason>, run the same search again with Explore-medium, adding the reason.`),
    "general-purpose-medium": general(medium, MEDIUM, `general-purpose at medium effort: only to run again a task whose sub-agent answered ${NEEDS_MEDIUM}.`),
    "Explore-medium": explore(medium, MEDIUM, `Explore at medium effort: only to run again a search whose sub-agent answered ${NEEDS_MEDIUM}.`),
  };
};
