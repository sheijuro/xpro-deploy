# Contributing · Участие в разработке

## Changes and review

1. Read the [operations and routing guide](docs/OPERATIONS.md) and [audit](docs/AUDIT.md). Open an issue for a proposed change that affects routing, service ownership, persistence, or access policy. Use [private reporting](SECURITY.md) for security issues.
2. Keep the patch focused. Describe the affected versions, deployment path, and compatibility. For an update or migration, describe the backup and rollback assumptions.
3. Run the relevant checks from the [workflow](.github/workflows/checks.yml). Record the commands, outcomes, and any checks left for Linux or a disposable VPS. Follow [SERVER_TEST.md](docs/SERVER_TEST.md) when touching systemd, Nginx routing, access policy, or upgrades.
4. Update both READMEs when changing behavior. For user-facing changes, also update the [changelog](CHANGELOG.md) or relevant release notes. Keep diagrams consistent and add only verified screenshots.

Run privileged integration checks only on a disposable Linux runner or a test VPS you control. Use synthetic data for fixtures. Review screenshots and logs before attaching them, including browser bars and terminal history. See the [screenshot checklist](docs/screenshots/README.md).

## Как подготовить изменение

Опишите затронутый сценарий, версии, совместимость и границы патча. Для миграций укажите правила резервирования и условия отката. Запустите подходящие проверки из [workflow](.github/workflows/checks.yml) и разделите локальные результаты и фактическую приёмку на VPS. Обновляйте оба README при изменении поведения. Удалите секреты из примеров, журналов и изображений. Для уязвимостей используется [приватный порядок сообщения](SECURITY.md).
