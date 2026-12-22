// Loaded before every test file (npm test: node --import ./setup-tests.mjs --test): the user is "Alex" and no config
// file is read, so tests never depend on whoever runs them.
process.env.CREW_USER_NAME = "Alex";
process.env.CREW_CONFIG = "/nonexistent/crew-config.json";
