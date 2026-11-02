# Project Conventions — Meeting Copilot

## Git Workflow (Strict)

**ALL code changes go through git commits and branches. Never use Agent worktree isolation.**

- ❌ NEVER pass `isolation: "worktree"` to the Agent tool
- ❌ NEVER call `git worktree add` to spawn parallel working copies
- ✅ ALWAYS work in the single main working directory at the project root
- ✅ ALWAYS create a feature branch off `main` for any non-trivial work:
  ```
  git checkout main
  git pull            # if a remote exists
  git checkout -b feat/short-name
  ```
- ✅ Commit logically grouped changes with descriptive messages
- ✅ Merge back to `main` with `--no-ff` so the branch history is preserved
- ✅ Delete the feature branch after merge: `git branch -d feat/...`

### Branch naming

| Prefix | Use for |
|---|---|
| `feat/` | New user-facing functionality |
| `fix/` | Bug fixes |
| `refactor/` | Code restructuring without behavior change |
| `chore/` | Tooling, build config, gitignore, dependencies |
| `docs/` | Documentation only |

### Commit message style

Follow conventional-commit-ish prefix + imperative present tense, e.g.
- `feat: main window with always-visible recording controls`
- `fix: stuck .summarizing status on app crash`
- `refactor: .md as single source of truth, drop .json metadata`

Body explains *why*, not *what* (the diff shows the what).

## Build System

This project uses **XcodeGen** (`project.yml` → `MeetingRecorder.xcodeproj`).
After editing `project.yml`, run `xcodegen generate` to regenerate the Xcode project.

Entitlements live in `MeetingRecorder/App/MeetingRecorder.entitlements` AND must be
declared inline in `project.yml` under `entitlements.properties` — otherwise
xcodegen wipes them on every regeneration.

### Build configuration policy (development phase)

**Default to Debug builds. Do NOT generate Release / DMG / codesign /
distribute artifacts unless the user explicitly asks for a release.**

While we're iterating:
- ✅ `xcodebuild -scheme MeetingRecorder -configuration Debug build` for
  compile verification
- ✅ User runs the app from Xcode (Cmd+R) so they can see console logs
- ❌ Don't run `codesign`, don't build DMGs, don't write to `dist/`
- ❌ Don't repeatedly re-sign Release builds — every ad-hoc resign creates
  a new TCC entry and accumulates permission grants the user has to manage

When the user explicitly says "release" / "打包" / "出一版 DMG", then:

```
xcodebuild -scheme MeetingRecorder -configuration Release \
  -derivedDataPath build/release-export clean build \
  CODE_SIGN_IDENTITY="-" CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO
codesign --force --deep --sign - \
  --entitlements MeetingRecorder/App/MeetingRecorder.entitlements \
  --options runtime \
  "build/release-export/Build/Products/Release/Meeting Copilot.app"
```

DMG assembled in `dist/`.

## Storage Format

Each meeting is stored as a single `.md` file under
`~/Documents/Meeting Copilot/{YYYY-MM-DD}/`. The `.md` is the **only** source of
truth. Format:

- YAML frontmatter (between `---` lines) for system fields: id, dates, audio
  filename, folder, status, generatedAt, appName
- Markdown body with the user-facing content (title, sections, bullets,
  action items, decisions)

External agents (e.g. Feishu sync agents) may freely edit the body. The app
re-parses on next load and reflects the changes. Do not introduce parallel
metadata files (no .json, no .plist) for meeting content.
