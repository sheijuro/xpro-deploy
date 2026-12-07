# Совместимость и сетевые настройки xpro 1.8.0-rc.1

| Профиль VLESS | REALITY | TLS |
| --- | --- | --- |
| TCP | Отдельный SNI, Xray принимает PROXY protocol | Отдельный домен и сертификат Xray |
| gRPC | Отдельный SNI, TLS завершает Xray | TLS на основном домене, grpc_pass к Xray по h2c |
| XHTTP | Отдельный SNI, TLS завершает Xray | TLS на основном домене, grpc_pass к Xray по h2c |

Расширенный режим сохраняет комбинации VLESS, Trojan и Shadowsocks 2022 из [README](../README.md). WebSocket использует HTTP/1.1 Upgrade. TCP и RAW учитываются как один транспорт при редактировании. XTLS Vision относится к клиентам VLESS TCP и настраивается в панели. Используйте пустой flow для XHTTP. [Транспорты Project X](https://xtls.github.io/en/config/transports/) · [VLESS inbound](https://xtls.github.io/en/config/inbounds/vless.html)

## TLS fingerprint

Fingerprint относится к исходящему ClientHello. При REALITY xpro записывает значение в `realitySettings.settings.fingerprint`, а при TCP+TLS с отдельным сертификатом — в `tlsSettings.settings.fingerprint`. В просмотренном исходнике 3x-ui соответствующие значения используются при формировании URI (`fp`) и JSON. Overrides адресов и импортёр приложения влияют на конечный результат. Для TLS на Nginx действуют отдельные настройки адресов в `hosts` или `externalProxy` старой панели. Кандидат оставляет этот механизм в прежнем виде.

Стандарт для новых подключений — `firefox`, как в xpro 1.7.0. Для REALITY выбор ограничен `chrome` и `firefox`. Для прямого TCP+TLS также доступны `safari`, `ios`, `android` и `edge`. Наличие пресета в карте uTLS не подтверждает совместимость сборки с REALITY и её требованиями к обмену ключами, включая X25519+ML-KEM при его использовании. При редактировании с прежней защитой сохранённое значение действует до явного выбора. `default` возвращает значение xpro. Матрица импорта входит в [план приёмки](TRANSPORT_TESTS.md). [Пресеты Xray](https://github.com/XTLS/Xray-core/blob/v26.11.9/transport/internet/tls/tls.go) · [URI 3x-ui](https://github.com/MHSanaei/3x-ui/blob/main/internal/sub/service.go) · [JSON 3x-ui](https://github.com/MHSanaei/3x-ui/blob/main/internal/sub/json_service.go)

## XHTTP и XMUX

| Режим XHTTP | Поведение клиента Xray | Что измерять |
| --- | --- | --- |
| `auto` | В просмотренной реализации выбирает `packet-up` без REALITY, `stream-one` при REALITY и `stream-up` при REALITY с отдельными `downloadSettings` | Фактический режим после импорта, версия HTTP и восстановление |
| `packet-up` | Несколько запросов отправляют порции uplink; downlink идёт отдельным потоком | Частота запросов, буфер очереди, число TCP-соединений |
| `stream-up` | Отдельный HTTP-поток на каждое направление | Независимые обрывы направлений, буферизацию посредников |
| `stream-one` | Оба направления идут через один HTTP-запрос | Одновременный uplink/downlink и реакцию посредника на потоковое тело |

Xray выбирает HTTP/2 для REALITY. TLS ALPN может изменить выбор HTTP клиента. В расширенных настройках XHTTP REALITY кандидат поддерживает все четыре режима. Прямая передача в этих режимах подтверждена между двумя экземплярами Xray 26.11.9 на loopback. У Nginx сохраняется `auto` до отдельной проверки потоковой отправки и приёма. `auto` остаётся стандартом для новых записей. Ручная настройка `path`, `host`, ALPN, HTTP/3, padding и тайм-аутов отложена. Поле `extra` зависит от формата сериализации конкретных версий Xray и 3x-ui. [XHTTP upstream](https://github.com/XTLS/Xray-core/discussions/4113) · [Клиент Xray](https://github.com/XTLS/Xray-core/blob/main/transport/internet/splithttp/dialer.go) · [Сервер Xray](https://github.com/XTLS/Xray-core/blob/main/transport/internet/splithttp/hub.go)

XMUX работает на стороне клиента XHTTP. `maxConcurrency` управляет конкурентным использованием HTTP-клиента, `maxConnections` ограничивает число объектов HTTP-клиента в пуле. Эти способы настройки взаимоисключающие. Предел пула сам по себе не доказывает предел физических TCP-соединений. `cMaxReuseTimes` задаёт лимит использований, `hMaxRequestTimes` — бюджет HTTP-запросов, `hMaxReusableSecs` — возраст повторного использования, `hKeepAlivePeriod` — интервал проверки соединения. В 26.11.9 первые пять полей читаются как Int32Range, а интервал — как целое число в секундах. Когда вся структура пуста, Xray 26.11.9 устанавливает 3 HTTP-клиента, 600–900 запросов и 1800–3000 секунд повторного использования. Эти значения относятся именно к этой версии. Отдельная настройка XMUX в xpro отложена до проверки экспортёра и импортёра и измерения физических соединений. Размер и очередь POST, интервалы и padding проверяются вместе с используемыми режимами. [Парсер Xray 26.11.9](https://github.com/XTLS/Xray-core/blob/v26.11.9/infra/conf/transport_method.go#L253) · [Реализация пула Xray](https://github.com/XTLS/Xray-core/blob/main/transport/internet/splithttp/mux.go) · [Отчёт о соединениях и OOM](https://github.com/XTLS/Xray-core/issues/6797)

## Ядро, подписки и резервные профили

Кандидат сохраняет обновление ядра вместе с архивом 3x-ui. Отдельная подмена бинарника отложена: панель зависит от набора полей, проверок и миграций конкретного ядра. Перед очередным обновлением запишите версию панели и поставляемого Xray, сделайте снимок, проверьте релиз на копии и выполните проверку отката. На момент исследования в заметках 3x-ui указан Xray 26.11.9. [Релизы 3x-ui](https://github.com/MHSanaei/3x-ui/releases)

Для нового клиента создайте нужные профили по одному и выберите нужные inbound при добавлении пользователя через [2] Управление пользователями или панель 3x-ui. Одна стандартная подписка 3x-ui выдаёт доступные профили. Для имеющегося клиента проверьте редактирование привязок в установленной версии панели, сохранность UUID и идентификатора подписки. Ручной выбор запасного профиля доступен в клиенте; его автоматическое переключение и учёт трафика проверяются при приёмке.
