# Ver4.0.24 Build 64
- Two entry points: existing automatic metadata lookup and manual Google search / paste / direct input.
- No automated Google Search scraping; manual selection only on Google pages.
- One bounded feature extraction call, no tag IDs or full tag list; 1200 characters, 512 output tokens, 15-second UI deadline. Web synopsis extraction bounded separately at 10 seconds.
- Feature-to-tag conversion requires independent lexical evidence in cited context; conservative additional candidates only.
- Automatic Google AI overview retrieval remains blocked by service policy. Translation removed from classification hot path; non-Japanese coverage may regress and requires testing.
- Bundle ID, deployment target and build workflow unchanged. Device tests pending.
