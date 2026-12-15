# Elephant-Goldfish Model (EGM), copia para Nudge

Estas habilidades y agentes vienen del plugin **Elephant-Goldfish Model** de Google LLC:
https://github.com/google/elephant-goldfish-model (licencia Apache-2.0, ver `EGM-LICENSE`).

- Versión copiada: plugin 0.2.0, commit `fc9f3631c7708287358426948a11fe517d14e866` (2026-12-09).
- Se copian aquí (y no se instalan como plugin) porque los hilos de proyecto en la nube
  cargan `.claude/skills/` y `.claude/agents/` del repo, pero no los marketplaces que declara
  `.claude/settings.json`.

## Qué se copió

| Origen | Destino |
| :- | :- |
| `skills/<egm-*>/SKILL.md` y `references/` | `.claude/skills/<egm-*>/` |
| `agents/*.md` (persona) + `.claude-plugin/agents/*.md` (frontmatter de Claude) | `.claude/agents/*.md`, un solo archivo por agente |
| `resources/` | `.claude/resources/` |
| `docs/claude.md`, `docs/harnesses.md`, `docs/codex.md` | `.claude/docs/` |

## Cambios respecto al original

- La raíz del plugin es la carpeta `.claude/` del repo: `${CLAUDE_PLUGIN_ROOT}` se reemplazó
  por `.claude`, y las rutas relativas (`../../resources/...`, `agents/<archivo>.md`) funcionan
  sin cambios.
- Los tipos de agente `egm:egm-*` se llaman `egm-*` (sin el prefijo del plugin).
- Cada agente une la persona canónica con las restricciones de herramientas del adaptador
  de Claude (`tools`, `model`, `omitClaudeMd`). Los revisores siguen siendo de solo lectura.
- No se copiaron pruebas, íconos, sitio web ni archivos de otros editores (Copilot, Windsurf,
  Gemini, OpenAI). El plugin no trae hooks, servidores MCP ni scripts.

Para actualizar: vuelve a copiar desde una versión nueva del repo de Google y repite los
cambios de arriba.
