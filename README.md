# MindFriend — mobile (Flutter)

Мобильное приложение MindFriend: локальное ядро (offline, без аккаунта и ИИ).
Спецификация: [mindfriend-docs](https://github.com/nurgeldiserikbay/mindfriend-docs) (зафиксированный коммит — в [docs/s0-baseline.md](docs/s0-baseline.md)).

Статус: разработка на синтетических данных. Контент программ — черновик, не прошёл клиническую проверку.

## Запуск
Flutter 3.50.1 (Dart 3.14).

```sh
flutter pub get
flutter gen-l10n
flutter test
flutter run                                   # dev-сборка (показывает DRAFT-контент с пометкой)
flutter run --dart-define=MF_PUBLIC_BUILD=true # скрывает неутверждённый контент
```

## Структура
- `lib/app` — оболочка, тема, настройки, навигация.
- `lib/features` — экраны (U01–U22 из 30-mobile-screen-spec).
- `lib/l10n` — строки RU (шаблон), KK, EN.
- `test` — тесты; имена ссылаются на ID сценариев из документации.
