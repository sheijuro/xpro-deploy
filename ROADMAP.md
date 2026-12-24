# Roadmap · Планы развития

Приоритет после 1.7.1 — приёмка на VPS с постоянным диском, реальными подписками, обновлением и продлением сертификатов. См. [матрицу](docs/SERVER_TEST.md).

Ниже — исследовательские задачи и предложения. Сроки и гарантии реализации не установлены. Текущие возможности описаны в [README](README.md) и [README.en.md](README.en.md).

| Направление | Что проверить |
| --- | --- |
| XHTTP и uTLS | Сопоставить Advanced XHTTP и конфигурацию uTLS fingerprint с версиями серверов и клиентов. Проверить формат экспорта, сохранение существующих профилей и запасной путь обновления |
| TLS, REALITY и совместимость | Разработать диагностический сценарий с версиями, SNI, ALPN, сертификатами, передачей трафика и оценкой latency. Сравнить TCP, WebSocket, gRPC и XHTTP на воспроизводимой матрице |
| Работа при сетевых ограничениях | Исследовать поведение в разных сетях и варианты резервного подключения. Измерять успешность соединения, стабильность сессии и влияние на эксплуатацию |
| Ресурсы и восстановление | Изучить длительный мониторинг с ограниченным объёмом данных, анализ памяти в нагрузке и после простоя, резервирование и проверяемое восстановление |
| Поставка | Исследовать подпись релизов. Определить модель доверия, проверку подписи и процедуру ротации ключей |

Приоритет можно обсудить через [Issues](https://github.com/sheijuro/xpro-deploy/issues) с указанием конкретного сценария и проверяемого результата.

## English summary

Research proposals cover additional XHTTP settings, configurable uTLS fingerprints, TLS and REALITY diagnostics, a client and transport compatibility matrix, behavior under network filtering, alternate connections, resource monitoring, backup and recovery drills, and signed releases. Evaluate interoperability, operational cost, and rollback before committing to a change. See [Contributing](CONTRIBUTING.md) to propose work.
