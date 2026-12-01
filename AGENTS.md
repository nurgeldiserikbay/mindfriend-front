# AGENTS.md — mindfriend-front

Спецификация живёт в mindfriend-docs; сначала прочитайте её `AGENTS.md` и `docs/s0-baseline.md` здесь (зафиксированный SHA, открытые решения).

- Ядро работает офлайн, без аккаунта и ИИ. Никаких HTTP-вызовов до S4.
- Бизнес-логика в `lib/core` (чистый Dart). UI в `lib/features`. Хранилище в `lib/data`.
- Тест на каждое правило из документации называется по ID сценария (ENG-07, BR-T05, L03…).
- Никаких текстов дневника/артефактов в логах и `task_event.payload` (22, NFR08).
- Draft-контент и `pending` кризисные ресурсы не показываются в public-сборке.
- Перед PR: `flutter gen-l10n && dart format lib test && flutter analyze && flutter test`.
