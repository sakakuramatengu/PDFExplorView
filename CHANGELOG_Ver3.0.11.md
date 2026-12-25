# Ver3.0.11 (build 32)

- Indexed ZIP32 supports CP932 names when UTF-8 flag is absent and UTF-8 decoding fails. Existing unsupported/encrypted fallback retained. Direct indexed reads available regardless of NAS cache toggle. Cache ON still starts background full copy for indexed NAS books; OFF avoids it. Remote prefetch limited to 3 pages, local cache uses existing setting. Reuse central directory bytes from tail and combine local name/extra/payload reads.
- In-memory last-open cumulative timing with copy button, no new configuration values, filenames or passwords logged. Existing toggles retained for testing. No build workflow change. Device timing and encoding compatibility pending.
