# PROGRESS.md — реализация OPTIMIZATION_PLAN.md

**Ветка:** `optimization/deepseek` (worktree `C:/Users/canye/Downloads/v/mxgram-opt`, база `d083f9d`).
**Ограничения:** `main` и `test/mx70-delete-diag` не изменяются; коммиты только в `optimization/deepseek`; без merge/force push.

## Stage 0 — baseline (выполнено)

- [x] Создан отдельный git worktree и ветка `optimization/deepseek` от `d083f9d`.
- [x] `AUDIT.md` и `OPTIMIZATION_PLAN.md` сохранены в ветке; план скорректирован:
  - добавлен Stage 10 (P0-5) — только после отдельного согласования;
  - Stage 7d — двойная запись (файл + старые ключи `UserDefaults`) для безпотерьного отката миграции;
  - Stage 5b — generation counters, порядок записей, flush при уходе в фон;
  - составные ключи `accountId + peerId + messageId` (с namespace в peer-кодировке);
  - Stage 3 — жизненный цикл `selfDestructingMessageIds` без искусственного лимита (account-scoped + очистка при logout/remove);
  - Stage 7e (бэкап) — вынесен в «требует согласования», не реализуется.
- [x] Python-тесты до изменений: `Ran 198 tests in 0.499s — OK (skipped=1)`.
- [ ] Сборка `Mx.dylib` (Codemagic/Theos) — **недоступна в текущем окружении (Windows, нет Theos/Xcode)**.
- [ ] Instruments baseline на физическом iPhone — **недоступно в текущем окружении**.

## Stage 1 — P1-2 `applyTTLIndicator` / ложный `modified` (выполнено)

- Изменён `Sources/tgapi/TLParser.swift`:
  - `applyTTLIndicator`: ранний `guard shouldApply else { return (message, entities) }` (сохраняет `nil`, не читает defaults впустую);
  - `stripTTLMessage`: сравнение эффективных количеств entities (`?? 0`).
- Добавлен тест `tests/test_optimization_stage1_ttl_indicator.py` (статический инвариант + логическая модель).
- Тесты: `Ran 202 tests in 0.788s — OK (skipped=1)`.
- Компиляция Swift (Theos/Codemagic) и iPhone-проверка — **не выполнялись** (недоступны в окружении).
- Откат: `git revert <commit Stage 1>`.

## Stage 2 — P0-4 main-thread `MxMessageEditedRealtime` (выполнено)

- Изменён `Sources/tgapi/TLParser.swift`: публикация `MxMessageEditedRealtime` обёрнута в `DispatchQueue.main.async`.
- Изменён `Sources/tgapi/UI/UIHooks.xm`: в начале `handleMessagesChanged:` добавлен guard `!NSThread.isMainThread` → `dispatch_async(main)`.
- Добавлен тест `tests/test_optimization_stage2_main_thread.py`.
- Тесты: `Ran 204 tests in 0.595s — OK (skipped=1)`.
- Компиляция и Main Thread Checker на iPhone — **не выполнялись**.
- Откат: `git revert <commit Stage 2>`.

## Stage 3 — P0-3 `selfDestructingMessageIds` lock + lifecycle (выполнено)

- Изменён `Sources/tgapi/TLParser.swift`:
  - `selfDestructingMessageIds` заменён на `selfDestructIdsByAccount: [Int64: Set<Int32>]` под `NSLock` (`selfDestructLock`);
  - helper'ы `rememberSelfDestructingMessage`, `isSelfDestructingMessageId` (объединение по всем аккаунтам — прежняя семантика), `adoptUnscopedSelfDestructIds` (перенос id из ключа 0 при подтверждении аккаунта), `clearSelfDestructIds` (очистка только своего аккаунта при `clearAccountMapping` и `invalidateConfirmedActiveAccount` для `logout`/`account_removed`);
  - искусственных лимитов количества записей не введено; `autoDeleteMessageIds`/`isMessageAutoDelete` не тронуты.
- Добавлен тест `tests/test_optimization_stage3_selfdestruct.py` (инварианты + модель жизненного цикла).
- Тесты: `Ran 210 tests in 0.577s — OK (skipped=1)`.
- Компиляция Swift/ObjC, TSan и проверка на iPhone — **не выполнялись**.
- Откат: `git revert <commit Stage 3>`.

## Непроведённые проверки (накопленно)

- Компиляция Swift/ObjC (Theos/Codemagic) — не выполнялась (нет тулчейна на Windows).
- Нативные ObjC-тесты (`tests/*.m`) — не выполнялись (требуют macOS).
- Instruments / физический iPhone — не выполнялись.
- Python-тесты проверяют статические инварианты/логику-модели, но не доказывают корректность нативного Swift/ObjC.

## Требует проверки на iPhone (после сборки)

- Stage 1: отсутствие лишней пересборки ответов (Instruments), корректность TTL-маркера.
- Stage 2: Main Thread Checker при редактировании, обновление бейджа.
- Stage 3: TTL-медиа под нагрузкой, multi-account logout/remove.
