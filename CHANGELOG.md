# Changelog

## 1.7.2 — Update & CLI Improvements

- [5] → [1] предлагает Latest Release по умолчанию и Main по выбору. Для одной версии с разным содержимым требуется подтверждение замены.
- Проверка загрузки, резервная копия и атомарная замена скрипта. Переход на более старый релиз требует ввода yes, проверки совместимости и резервирования.
- В [3] → [11] режимы доступа занимают пункты [1]–[4], управление списком и базой — [5]–[7]. [0] возвращает в настройки.
- В меню RU/EN уточнены недоступные действия и сообщения об ошибках. В README добавлены однострочные команды установки.

## 1.7.1 — Reliability Update

### Русский

- Снимки Nginx и Dashboard используют относительные пути от / для совместимости с GNU Coreutils 9.1. Сохранены права, владелец, группа и время изменения.
- При первой установке отсутствие службы Dashboard и файла ECharts обрабатывается отдельно. Загруженный ресурс проверяется по SHA-256.
- Внешние процессы не удерживают блокировку CLI. Транзакции Bash сохраняют её во время отката.
- GeoIP поддерживает несколько стран, независимый административный список, проверку и резерв MMDB. Снимок Nginx сохраняется до записи состояния.
- Закреплены 3x-ui 3.13.0 и Xray-core 26.12.22. Проверяются SHA-256, размер, состав и архитектура архива, версии бинарников. Штатное меню извлекается из того же архива.
- Редактирование больше не удаляет все Hosts. При смене протокола проверяются привязки и статистика. Удалённые узлы исключены из локальной маршрутизации.
- Локальная команда обновляется с резервной копией. Новые пароли панели не записываются в сводку. Удаление Xpro оставляет общие пакеты, сертификаты и UFW.

### English

- Fixed absolute-path snapshot failures with GNU Coreutils 9.1. Preserved ownership, modes and modification times.
- Handled missing Dashboard units and assets during first install. Retained ECharts SHA-256 verification.
- Prevented external processes from retaining the CLI lock while keeping shell rollback serialized.
- Added multiple GeoIP countries, independent admin allowlists, MMDB validation and backup. Kept Nginx snapshots until state persistence.
- Pinned 3x-ui 3.13.0 and Xray-core 26.12.22. Checked archive hash, size, layout, CPU type and executable versions. Used the bundled menu.
- Preserved Hosts on edits, checked memberships and usage before protocol changes, and excluded remote nodes from local routing.
- Backed up the replaced CLI. Stopped writing new panel passwords to the summary. Kept shared packages, certificates and UFW during Xpro removal.

[Acceptance matrix](docs/SERVER_TEST.md) · [Audit](docs/AUDIT.md)
