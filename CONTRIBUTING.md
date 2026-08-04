# Contributing to SysVitals

Thank you for your interest in contributing! Here's everything you need to get started.

---

## Getting Started

1. **Fork** the repository on GitHub
2. **Clone** your fork:
   ```bash
   git clone https://github.com/lekejosh/sysvitals.git
   cd sysvitals
   ```
3. **Build** to confirm everything compiles:
   ```bash
   ./build.sh
   ```

---

## Making Changes

### Branch naming
```
feature/short-description    # New features
fix/short-description        # Bug fixes
docs/short-description       # Documentation only
chore/short-description      # Maintenance, deps, refactors
```

### Code style
- Follow Swift API design guidelines
- No third-party dependencies — standard library and Apple frameworks only
- Keep all metrics fetching on the background `fetchQueue` serial queue
- Published properties must be set on `DispatchQueue.main`
- Use `defer` for all `vm_deallocate` and `freeifaddrs` calls

### Commit messages
Use [Conventional Commits](https://www.conventionalcommits.org/):
```
feat: add GPU usage metric
fix: correct memory calculation on M3 Ultra
docs: update README installation steps
chore: update .gitignore
```

---

## Submitting a Pull Request

1. Ensure `./build.sh` completes with no errors
2. Test the running app manually (menu bar appears, popover opens, metrics update)
3. Push your branch and open a PR against `main`
4. Fill in the PR template — describe what changed and why

---

## Reporting Bugs

Open an issue and include:
- macOS version (`sw_vers`)
- Mac model and chip (`system_profiler SPHardwareDataType | grep -E "Model|Chip"`)
- Steps to reproduce
- Contents of `/tmp/sysvitals.err` if the app crashes

---

## Feature Requests

Open an issue with the label `enhancement` and describe:
- What metric or feature you'd like added
- Which macOS API you'd suggest using (if you know it)
- Why it's useful for users

---

## Project Structure

```
sysvitals/
├── SystemMonitor.swift    # All data polling — add new metrics here
├── DropdownView.swift     # All UI — add new UI sections here
├── SysMonitorApp.swift    # Entry point and menu bar — minimal changes needed
├── build.sh               # Build + install script
├── Package.swift          # SPM manifest
├── Info.plist             # App bundle config
└── Sources/SysVitals/     # SPM source root (symlinks to above Swift files)
```

---

## License

By contributing, you agree that your contributions will be licensed under the [MIT License](LICENSE).
