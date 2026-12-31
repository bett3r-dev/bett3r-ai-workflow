# bett3r-ai-workflow (marketplace)

A private Claude Code **marketplace** for Bett3r's internal AI development tooling. One repo, two
plugins that co-evolve:

| Plugin | What it is | Install in |
|--------|------------|------------|
| [`bett3r-ai-workflow`](./plugins/bett3r-ai-workflow) | The **methodology** — a vertical-slice, dual-gated flow (start → design → plan → build → verify-build → capture-learnings → evolve). Project-agnostic; reads each host repo's conventions at runtime. | Any repo |
| [`bett3r-blueprint`](./plugins/bett3r-blueprint) | The **Blueprint client** — the `blueprint-pv4` MCP server and CLI, conversation capture, memory in every prompt, the pull request check, the sidekick session that follows a conversation's design work, the board hooks and the `blueprint-*` skills and commands. Split out of `bett3r-ai-workflow` 0.130.0 so the workflow can be disabled while a session stays a Blueprint client. | Any repo the organisation has in Blueprint (alone, or beside the workflow) |
| [`bett3r-pv3-ai-skills`](./plugins/bett3r-pv3-ai-skills) | The **PV3 DDD framework skills** — `create-*` scaffolders + `ddd-patterns` reference. Reads packages/paths from each repo's `.blueprint.config.json`. | Any PV3 repo |
| [`bett3r-routine`](./plugins/bett3r-routine) | The **Blueprint routine's lane** — `/implement` runs plan → build → verify unattended from the board's agreed `blueprint.md` and signals done or needs-human by git trailer. No `/design`, no PR. Calls into `bett3r-ai-workflow`. | A Blueprint routine's cloud environment |
| [`bett3r-pv4`](./plugins/bett3r-pv4) | The **pv4 + Blueprint plugin** — `framework-adapter`, the pv4 vocabulary (manifest term → board kind, naming, files) a Blueprint design run reads before modelling. Later pv4/Blueprint skills join it. | A pv4 repo's Blueprint design runs (declared in `designPlugins`) |

A PV3 repo (e.g. Teselly) installs both; a non-PV3 repo installs just the workflow plugin.

## Install

```bash
# add this private marketplace (git auth via SSH key / gh token with repo access)
/plugin marketplace add bett3r-dev/bett3r-ai-workflow

# install the plugins you want
/plugin install bett3r-ai-workflow@bett3r-ai-workflow
/plugin install bett3r-blueprint@bett3r-ai-workflow
/plugin install bett3r-pv3-ai-skills@bett3r-ai-workflow
```

(The `@bett3r-ai-workflow` suffix is the marketplace name, set in `.claude-plugin/marketplace.json`.)

## Layout

```
.
├── .claude-plugin/
│   └── marketplace.json          # lists the plugins below
└── plugins/
    ├── bett3r-ai-workflow/        # the workflow plugin
    │   └── .claude-plugin/plugin.json
    ├── bett3r-blueprint/          # the Blueprint client plugin
    │   └── .claude-plugin/plugin.json
    └── bett3r-pv3-ai-skills/      # the PV3 framework-skills plugin
        └── .claude-plugin/plugin.json
```

Each plugin has its own README under `plugins/<name>/`. Add a new plugin by dropping it under
`plugins/` and adding an entry to `marketplace.json`.
