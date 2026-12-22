// The sub-agents the engine's agents delegate to, in place of Claude Code's own (same names, so an agent that asks for
// general-purpose or Explore gets these): low effort by default (models.mjs, use "subagent"), each told to stop early
// and answer NEEDS_MEDIUM when the task needs more, and a -medium variant (use "subagent_medium") its parent relaunches
// it with. Without this, every sub-agent ran on the parent's model at its effort.
import { choiceFor } from "./models.mjs";

export const NEEDS_MEDIUM = "NEEDS_MEDIUM";

const LOW = `Tu tournes en effort bas. Si la tâche demande un raisonnement plus profond que ce que l'effort bas permet (une conception délicate, une cause subtile à démêler, un arbitrage entre options), arrête-toi tôt et réponds seulement : ${NEEDS_MEDIUM}: <la raison, une ligne>. Ton agent te relancera en effort moyen.`;
const MEDIUM = "Tu tournes en effort moyen : ton agent t'a relancé parce qu'une passe en effort bas ne suffisait pas (sa raison est dans ta consigne).";
const SOBER = "Sobriété : grep ciblé et extraits de fichiers avant les fichiers entiers, sorties bornées (head, limit ; compter avant d'afficher).";

const GENERAL = `Tu es un sous-agent d'un agent Crew : fais la tâche décrite dans ta consigne, entièrement, puis rends un compte rendu court et précis (chemins absolus, extraits seulement quand le texte exact compte). ${SOBER}`;
const EXPLORE = `Tu es un sous-agent de recherche en lecture seule d'un agent Crew : tu localises (fichiers, symboles, conventions, appels), tu ne modifies rien. Rends la conclusion (chemin:ligne et ce qui répond à la question), pas les contenus. ${SOBER}`;
const READ_ONLY = ["Edit", "Write", "MultiEdit", "NotebookEdit", "Agent"];

// The `agents` option of an agent's session: the low ones under Claude Code's names, the medium ones as named variants.
export const subagents = (db) => {
  const low = choiceFor(db, "subagent");
  const medium = choiceFor(db, "subagent_medium");
  const general = (choice, effortLine, description) => ({ description, prompt: `${GENERAL}\n${effortLine}`, model: choice.model, effort: choice.effort });
  const explore = (choice, effortLine, description) => ({ description, prompt: `${EXPLORE}\n${effortLine}`, model: choice.model, effort: choice.effort,
    disallowedTools: READ_ONLY, omitClaudeMd: true });
  const gp = general(low, LOW, `Agent généraliste : chercher, lire et mener une tâche en plusieurs étapes. Effort bas. S'il répond ${NEEDS_MEDIUM}: <raison>, relance la même tâche avec general-purpose-medium en ajoutant la raison.`);
  return {
    "general-purpose": gp,
    // Claude Code's catch-all, the type used when none is named: the same low one.
    claude: gp,
    Explore: explore(low, LOW, `Recherche en lecture seule dans le code : localiser des fichiers, des symboles, des conventions ; rend la conclusion sans les contenus. Effort bas. S'il répond ${NEEDS_MEDIUM}: <raison>, relance la même recherche avec Explore-medium en ajoutant la raison.`),
    "general-purpose-medium": general(medium, MEDIUM, `general-purpose en effort moyen : seulement pour relancer une tâche dont le sous-agent a répondu ${NEEDS_MEDIUM}.`),
    "Explore-medium": explore(medium, MEDIUM, `Explore en effort moyen : seulement pour relancer une recherche dont le sous-agent a répondu ${NEEDS_MEDIUM}.`),
  };
};
