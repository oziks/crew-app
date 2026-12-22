// For the tests: Playwright's Chrome faked, so no real window ever opens.
// A fake Playwright: one browser per launch, its context's state whatever the test sets.
export const fakeChrome = () => {
  const launched = [];
  const launch = async () => {
    const handlers = {};
    // Its frames: one per origin of the state, each reading its own localStorage.
    const page = { url: null, handlers: {}, async goto(u) { this.url = u; }, on(ev, fn) { this.handlers[ev] = fn; },
      frames() { return context.state.origins.map((o) => ({ async evaluate() { if (!context.open) throw new Error("closed"); return o; } })); } };
    const context = { opts: null, state: { cookies: [], origins: [] }, open: true, storageStateCalls: 0,
      async newPage() { return page; }, pages() { return this.open ? [page] : []; },
      async cookies() { if (!this.open) throw new Error("closed"); return this.state.cookies; },
      // Playwright's opens a tab per origin in a visible window: Crew must never call it.
      async storageState() { this.storageStateCalls += 1; if (!this.open) throw new Error("closed"); return this.state; } };
    const browser = { context, page, closed: false, async newContext(o) { context.opts = o; return context; },
      async close() { this.closed = true; context.open = false; }, on(ev, fn) { handlers[ev] = fn; }, handlers };
    launched.push(browser);
    return browser;
  };
  return { launch, launched };
};
