// What Crew itself shows the user (errors, cards, notifications, journal lines) in its UI language: each call site
// gives both texts, `ui("Rappel", "Reminder")`, picked when called so a change of the setting needs no restart.
// Values the app compares (statuses, ops, kinds) never go through it.
import { uiLanguage } from "../config.mjs";

export const ui = (fr, en) => (uiLanguage() === "fr" ? fr : en);

// Said by more than one module.
export const noNotion = () => ui("Notion n'est pas branché sur ce moteur", "Notion is not connected to this engine");
