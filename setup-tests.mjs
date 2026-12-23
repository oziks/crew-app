// Loaded before every test file (npm test: node --import ./setup-tests.mjs --test): the user is "Alex", agents talk
// English, Crew's own texts stay French (the tests were written against them) and no config file is read, so tests never depend on whoever runs them.
process.env.CREW_USER_NAME = "Alex";
process.env.CREW_AI_LANGUAGE = "en";
process.env.CREW_CONFIG = "/nonexistent/crew-config.json";
process.env.CREW_LANGUAGE = "fr";
