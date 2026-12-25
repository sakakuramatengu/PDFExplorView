# Ver3.0.12 (build 33)
- Indexed ZIP/CBZ and PDF: no whole-file temporary copy. Legacy NAS archives retain pre-open temporary copy; on copy failure (except cancellation) try direct reading.
- Remove background full-copy job and two user settings. Fixed lookahead of 3 for indexed and locally cached archive readers. Existing 64 MiB advisory decoded-image cache retained.
- Cache hits bypass serial I/O queue; speculative reads skip when foreground requests are pending. In-flight synchronous provider reads cannot be forcibly preempted. Legacy archive copy must finish before opening when no index is available; cancel remains available. No promise of partial archive decoding.
- Existing history, passwords, bundle ID, source files and cache cleanup retained. Timing copy retained.
- Device verification pending. No build.yml change.
