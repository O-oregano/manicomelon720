# Ponytail integration

This branch adds a project-level, instruction-based adaptation of Ponytail from https://github.com/DietrichGebert/ponytail.

## What is included

- `AGENTS.md`: project guardrails plus the compact Ponytail working principles.
- `.agents/skills/ponytail/SKILL.md`: smallest complete change principles.
- `.agents/skills/ponytail-audit/SKILL.md`: read-only repository audit workflow.
- `.agents/skills/ponytail-review/SKILL.md`: read-only change review workflow.

The upstream project is MIT-licensed. The skill files in this branch are adapted for this repository; consult the upstream repository for the complete, current distribution and host-specific installers.

## What this does and does not activate

These files provide persistent project instructions to compatible coding agents that read root `AGENTS.md` and/or discover `.agents/skills/`. They do not install a native ChatGPT plugin, register slash commands in ChatGPT, install lifecycle hooks, or change GitHub Actions.

This ChatGPT session can apply the documented audit and review procedures while working through the GitHub connector, but it does not execute Ponytail's native plugin runtime or spawn Ponytail's independent review agents.

The upstream `ponytail-task-to-pr` workflow is intentionally not copied: it expects a local Git worktree, authenticated `gh` CLI, and fresh reviewer agents. Those capabilities are not established by this repository-only integration.

## Safety boundaries for this project

- This branch is based on the verified #254 source commit.
- Do not merge this branch until its diff and workflow impact have been reviewed.
- No application source, XeniOS runtime, Flycast source, build workflow, or IPA packaging logic is changed by this integration.
- All future implementation work remains isolated and requires explicit user approval before merge.
