// The phone app's language: the phone's own (its first preference) when it is French or English, else Crew's app
// language, which the server writes into the page.
export const LANGUAGES = ["fr", "en"];

export const phoneLanguage = (languages = [], fallback = "en") => {
  const first = String(languages[0] ?? "").toLowerCase().split("-")[0];
  if (LANGUAGES.includes(first)) return first;
  return LANGUAGES.includes(fallback) ? fallback : "en";
};
