# BookExView Ver3.0.4 (build 25)

- Keychain service scoped count and confirmed bulk deletion.
- Successful in-app file/folder deletion removes matching credentials; move/rename migrates credentials without overwriting a conflicting destination. Partial filesystem success is respected.
- External moves detected by existing tracking with matching resource identity migrate credentials. External deletion is not inferred from missing files: offline NAS/provider errors can look like deletion. Manual cleanup remains available.
- XcodeGen 2.49.1 release ZIP with SHA-256 check, Homebrew fallback, separate timing steps. Cache native iOS libraries, headers and license files keyed by SDK/compiler and native build inputs. First build cold; subsequent cache hit required to measure improvement.
- Bundle ID, runner and existing reading data unchanged. Device testing pending.
