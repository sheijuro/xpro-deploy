# Roadmap · Планы развития

Ниже — исследовательские задачи и предложения. Сроки и гарантии реализации не установлены. Текущие возможности описаны в [README](README.md) и [README.en.md](README.en.md).

Для локального кандидата 1.8.0 подготовлены профили, ограниченный выбор fingerprint и режимов XHTTP REALITY, диагностика маршрутов и сравнение серий памяти. Для продвижения кандидата нужны реальная серверная матрица, проверка подписок и ручные испытания iOS. [Матрица](docs/TRANSPORT_TESTS.md) · [Приёмка на iPhone](docs/IOS_TROUBLESHOOTING.md)

| Направление | Что проверить |
| --- | --- |
| XHTTP и uTLS | Сопоставить Advanced XHTTP и конфигурацию uTLS fingerprint с версиями серверов и клиентов. Проверить формат экспорта, сохранение существующих профилей и запасной путь обновления |
| TLS, REALITY и совместимость | Разработать диагностический сценарий с версиями, SNI, ALPN, сертификатами, передачей трафика и оценкой latency. Сравнить TCP, WebSocket, gRPC и XHTTP на воспроизводимой матрице |
| Работа при сетевых ограничениях | Исследовать поведение в разных сетях и варианты резервного подключения. Измерять успешность соединения, стабильность сессии и влияние на эксплуатацию |
| Ресурсы и восстановление | Изучить длительный мониторинг с ограниченным объёмом данных, анализ памяти в нагрузке и после простоя, резервирование и проверяемое восстановление |
| Поставка | Исследовать подпись релизов. Определить модель доверия, проверку подписи и процедуру ротации ключей |

Приоритет можно обсудить через [Issues](https://github.com/sheijuro/xpro-deploy/issues) с указанием конкретного сценария и проверяемого результата.

## English summary

The local 1.8.0 candidate adds connection profiles, a limited selection of fingerprints and XHTTP REALITY modes, route diagnostics, and memory series. The release still needs external VPS acceptance, subscription import checks, and hands-on iOS testing. Future work covers additional XHTTP/XMUX controls, network resilience, resource measurements, recovery drills, and release signatures. [Transport matrix](docs/TRANSPORT_TESTS.md) · [iPhone acceptance](docs/IOS_TROUBLESHOOTING.md)
