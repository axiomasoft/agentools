# Ревизия v1

**Статус:** единственная ревизия протокола. Предшественника и лестницы миграции нет.
Публичный тег не выпускается.

**Назначение:** самодостаточная ревизия, включая hardening semantics
(confirmation, token replay, lease/fencing idempotency, EventStore/audit).
Нормативные hardening-правила — `12_hardening-semantics.md` (префикс `HRD-`).
Корпус — `fixtures/v1/`.

Lockstep: идентификатор `v1` совпадает с каталогом `spec/v1`.
Digest-qualified lock — `revision.lock.json` (генерируется tooling; ручная правка запрещена).

Пин MCP: [`spec/vendor/mcp/2026-07-28/PIN.md`](../vendor/mcp/2026-07-28/PIN.md).

## Состав

| Документ | Префикс | Назначение |
|:--|:--|:--|
| `00_overview.md` … `11_conformance-harness.md` | как в заголовках документов | каркас ревизии |
| `12_hardening-semantics.md` | `HRD-` | hardening semantics, bounds |

Схемы — `schema/*.json`, `$id` вида `https://agentools.dev/schema/v1/<file>`.
Закрытый авторинг — `schema/authoring/` (`tools/close_schema.py`).

Производные: `rules.json` (`tools/rules_index.py`), `semantic-manifest.json`
(`tools/semantic_manifest.py`), `revision.lock.json`.

## Проверка

```
python3 tools/spec_lint.py spec/v1
python3 tools/rules_index.py --check spec/v1
python3 tools/close_schema.py spec/v1 --check
python3 tools/spec_lint.py --fixtures-check fixtures/v1
```
