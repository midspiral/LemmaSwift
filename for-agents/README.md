# LemmaSwift for Coding Agents

Drop-in agent instructions and a cross-agent `lemmaswift` skill so coding agents (Antigravity, Claude Code, Codex, Cursor, etc.) stay inside LemmaSwift's verified subset, protect unverified boundaries, and follow the proof and audit workflow.

## What's included

- `AGENTS.md` — concise project rules (`Core` / `App` split, unverified-boundary safety, proof ownership, and Definition of Done).
- `.agents/skills/lemmaswift/` — progressive-disclosure Agent Skill (`SKILL.md` + offline `references/` cheat sheets for the verified subset, proof patterns, and diagnostics).

## How to use

Copy the files into the root of your Swift / iOS repository:

```sh
cp -R /path/to/LemmaSwift/for-agents/{AGENTS.md,.agents} .
```

If your repo already has an `AGENTS.md`, append the LemmaSwift sections rather than overwriting it. See the [Get Started guide](../Docs/GET_STARTED_IOS.md) for setting up `lemmaswift.toml` and verifying your first module.
