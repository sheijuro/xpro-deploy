# Security policy · Политика безопасности

## Reporting privately

Use **Security → Report a vulnerability** on GitHub if the repository offers that option. See [GitHub's private reporting instructions](https://docs.github.com/en/code-security/how-tos/report-and-fix-vulnerabilities/report-privately). If private reporting is unavailable, check the [maintainer's profile](https://github.com/sheijuro) for a private contact method. If none is listed, request a private reporting channel in a public issue without describing the vulnerability.

Include the xpro version or commit, operating system, affected component versions, the access mode, prerequisites, suspected impact, and the smallest safe reproduction you can provide. Describe behavior on an instance you own or are authorized to test. Include logs or screenshots only after sanitizing them.

Keep credentials, tokens, subscription URLs, private keys, client identifiers, client IPs, database files, and raw configuration out of the report. Keep exploit details private while the maintainer assesses the report and coordinates disclosure. For a dependency issue, use the upstream project's reporting channel and describe its relevance to xpro privately.

The [audit](docs/AUDIT.md) records the current security scope and known limitations. Fixes and compatibility notes appear in [Releases](https://github.com/sheijuro/xpro-deploy/releases) when published.

## Сообщение об уязвимости

Откройте **Security → Report a vulnerability**, если репозиторий предлагает приватную форму. Если она недоступна, проверьте, опубликован ли способ приватной связи в [профиле сопровождающего](https://github.com/sheijuro). При отсутствии такого способа запросите приватный канал в публичном issue без описания уязвимости.

Укажите версию или коммит xpro, ОС, версии затронутых компонентов, режим доступа, предпосылки, возможные последствия и минимальный безопасный пример. Описывайте результаты со стенда, которым вы владеете или имеете право управлять. Перед отправкой обезличьте журналы и скриншоты.

Исключите пароли, токены, ссылки подписок, приватные ключи, идентификаторы и адреса клиентов, базы и сырые конфиги. До согласования раскрытия сохраняйте детали в приватном канале. Об уязвимостях зависимостей сообщайте по правилам соответствующих проектов. Область проверок xpro описана в [аудите](docs/AUDIT.md).

## Xpro 1.7.2

Treat /etc/xpro, SQLite snapshots and legacy summaries as private. Never publish terminal recordings containing setup credentials. Rotate exposed secrets.

Храните /etc/xpro, снимки БД и прежние сводки в закрытом хранилище. Не публикуйте запись терминала с паролями. Смените раскрытые секреты.
