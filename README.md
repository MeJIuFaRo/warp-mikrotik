# Cloudflare WARP на MikroTik

[warp-native.rsc](warp-native.rsc) регистрирует MikroTik в потребительском Cloudflare WARP и поднимает WireGuard средствами RouterOS. Ключевую пару создаёт сам роутер. Для установки достаточно терминала RouterOS и доступа в интернет. После перезагрузки туннель работает из сохранённой конфигурации.

**Основной маршрут сохраняется.** Для запросов через WARP скрипт создаёт отдельную VRF `vrf-warp`. Обычный трафик роутера и клиентов LAN продолжает следовать существующим правилам. На MikroTik CHR с RouterOS **7.25.2** проверены регистрация, повторный импорт, выход по IPv4 и IPv6 и сохранение основного шлюза.

## Перед установкой

- Скрипт рассчитан на RouterOS 7.25 и новее. Нужны штатный WireGuard, разрешённый `fetch` и учётная запись с правами на настройку сети и запись файлов.
- Проверьте DNS, дату и время и доступ по HTTPS к `api.cloudflareclient.com`. RouterOS должен доверять сертификатам сервера. Для загрузки прямо из GitHub понадобится также `raw.githubusercontent.com`.
- Разрешите исходящий UDP до endpoint, который вернёт Cloudflare, и обратный трафик. Типичный порт назначения — UDP 2408. Открывать входящий порт для произвольных подключений из интернета скрипту не требуется.
- По умолчанию используются имена `wg-warp` и `vrf-warp`. Если они уже заняты вашей конфигурацией, выберите другие значения `wgName` и `vrfName` в начале файла **до первого импорта**. В примерах ниже используются имена по умолчанию.

Это независимая интеграция с потребительским API WARP. При первом запуске роутер отправляет Cloudflare публичный ключ, версию RouterOS, модель `MikroTik RouterOS` и время принятия условий. Запускайте регистрацию, если принимаете условия сервиса. Cloudflare может изменить API. [Условия WARP](https://www.cloudflare.com/application/terms/) · [Конфиденциальность](https://www.cloudflare.com/application/privacypolicy/) · [Проект wgcf, по которому сверена схема API](https://github.com/ViRb3/wgcf/tree/v2.3.1)

## Установка из терминала MikroTik

**1. Запишите исходный основной маршрут.** Так после установки можно сравнить шлюз, интерфейс и distance. Вторая команда может вернуть пустой результат, если в `main` нет маршрута IPv6 по умолчанию.

```routeros
/ip route print detail where routing-table=main and dst-address=0.0.0.0/0
/ipv6 route print detail where routing-table=main and dst-address=::/0
```

**2. Загрузите проверенную версию.** Ссылка привязана к конкретному коммиту. Команда сохраняет файл в `Files` под именем `warp-native.rsc`. Если у вас там своя копия с правками, сначала сохраните её под другим именем.

```routeros
/tool fetch url="https://raw.githubusercontent.com/MeJIuFaRo/warp-mikrotik/e0e06d303a0fd8dffe0b926f1c712a13b8efed21/warp-native.rsc" check-certificate=yes dst-path=warp-native.rsc
```

**3. Проверьте SHA-512 и импортируйте файл.** Вставьте блок целиком. При несовпадении суммы выполнение остановится до импорта.

```routeros
{
    :local src [/file get [find where name="warp-native.rsc"] contents]
    :local expected "6575ac596d6f30fdf7ca3b63f08682c3925630b52fa6b5b4c4c4676ea9ba7e65bec55b8132c042c9ccdd8173f18730ba0245bd4f6da698c8dcbd0d097ca1bcdd"
    :if ([:convert $src from=raw to=hex transform=sha512] != $expected) do={ :error "SHA-512 mismatch" }
    /import file-name=warp-native.rsc
}
```

Если вы намеренно изменили имена или другие параметры, проверьте исходную копию до редактирования. Изучив изменения, импортируйте свою копию командой `/import file-name=warp-native.rsc`.

При первой успешной регистрации терминал напечатает `WARP: registered new device`. В последней строке будут указаны имя интерфейса, VRF, адреса, признак настройки IPv6 и endpoint. Разным устройствам Cloudflare может выдать одинаковый внутренний IPv4. Внешний IP проверяется отдельно.

## Что появится на роутере

| Объект | Назначение |
|---|---|
| `wg-warp` | WireGuard с MTU 1280. Локальный UDP-порт выбирается начиная с 52870 с пропуском портов, занятых другими WireGuard-интерфейсами. Зашифрованные пакеты к Cloudflare выходят через `main`. |
| Peer Cloudflare | Публичный ключ и endpoint берутся из профиля зарегистрированного устройства. Интервал keepalive — 25 секунд. |
| `vrf-warp` | В эту VRF включается только `wg-warp`. Она располагается перед общими правилами VRF, чтобы именно она приняла туннельный интерфейс. |
| Адреса и маршруты | IPv4 `/32` и маршрут `0.0.0.0/0` в `vrf-warp`. Если Cloudflare выдал IPv6 и IPv6 включён в RouterOS, добавляются также `/128` и `::/0`. Шлюз туннельных маршрутов — `wg-warp@vrf-warp`. |
| `wg-warp-account.json` | ID устройства, токен доступа и публичный ключ. При наличии `flash/` файл записывается туда, иначе в корень `Files`. Приватный ключ хранится в самом WireGuard-интерфейсе. |

Маршруты внутри VRF действуют для трафика, направленного в неё явно. Скрипт не добавляет правила маршрутизации для LAN, masquerade или правила firewall, не меняет DNS. Параметр WireGuard `allowed-address=0.0.0.0/0,::/0` определяет, что peer может передавать внутри туннеля. Для клиентов LAN выбор пути по-прежнему определяется конфигурацией вашего роутера. [WireGuard в RouterOS](https://manual.mikrotik.com/docs/virtual-private-networks/wireguard/) · [VRF в RouterOS](https://manual.mikrotik.com/docs/user-guides/routing-and-networking-protocols/vrf/)

## Проверка трафика

**Сначала сравните два HTTPS-запроса.** Первый явно использует WARP. В ответе найдите `warp=on`, внешний адрес в `ip=` и код узла Cloudflare в `colo=`. Второй использует обычную маршрутизацию. Если основной выход сам не использует WARP, ожидается `warp=off`.

```routeros
:put ([/tool fetch url="https://1.1.1.1/cdn-cgi/trace" address=@vrf-warp check-certificate=yes output=user as-value]->"data")
:put ([/tool fetch url="https://1.1.1.1/cdn-cgi/trace" check-certificate=yes output=user as-value]->"data")
```

Для независимой проверки HTTPS первая команда ниже должна вернуть `204`. При включённом IPv6 вторая показывает внешний IPv6 через туннель.

```routeros
:put ([/tool fetch url="https://www.google.com/generate_204" address=@vrf-warp check-certificate=yes output=user as-value]->"code")
:put ([/tool fetch url="https://api6.ipify.org/" address=@vrf-warp check-certificate=yes output=user as-value]->"data")
```

Состояние peer и маршрутов можно проверить локально. После запросов ожидаются недавний `last-handshake`, рост `rx` и `tx` и флаг `A` у туннельного маршрута по умолчанию. Повторите команды из шага 1 и сравните `main` с исходным состоянием. [Fetch в отдельной VRF](https://manual.mikrotik.com/docs/system-information-and-utilities/fetch/)

```routeros
/interface wireguard peers print detail proplist=interface,endpoint-address,current-endpoint-address,endpoint-port,last-handshake,rx,tx where interface="wg-warp"
/ip route print detail where routing-table="vrf-warp"
/ipv6 route print detail where routing-table="vrf-warp"
```

## Повторный запуск и хранение ключей

Для повторного запуска используйте `/import file-name=warp-native.rsc`. При наличии исходного интерфейса и соответствующего файла учётной записи появится `WARP: reusing saved registration`. Скрипт сверит публичный ключ, запросит профиль у Cloudflare и продолжит настройку с сохранённой регистрацией. Для повторного импорта нужен HTTPS-доступ к API.

**Токен в JSON хранится открытым текстом.** Не публикуйте файл и не прикладывайте его к issue. Для восстановления того же устройства сохраните в защищённом месте и файл учётной записи, и приватный ключ интерфейса. Одного JSON недостаточно. Для нового роутера используйте отдельную регистрацию.

Чтобы временно остановить WARP и сохранить регистрацию, отключите созданный интерфейс. Для возобновления включите его обратно.

```routeros
/interface wireguard disable [find where name="wg-warp" and comment="warp-native"]
```

```routeros
/interface wireguard enable [find where name="wg-warp" and comment="warp-native"]
```

## Если установка остановилась

| Симптом | Что проверить |
|---|---|
| Ошибка DNS или TLS | Проверьте `/system clock print`, `:put [:resolve api.cloudflareclient.com]`, доступ к HTTPS и доверенные корневые сертификаты. Оставьте `check-certificate=yes`. |
| `registration POST failed` или `existing key has no account file` | Посмотрите комментарий у `wg-warp` и наличие `wg-warp-account.json` в корне или в `flash/`. Если ответ потерялся, Cloudflare уже мог создать устройство. Скрипт оставляет исходный ключ и блокирует повторную регистрацию. Если есть резервная копия файла для этого ключа, восстановите её и повторите импорт. |
| Сообщение о конфликте интерфейса, VRF или чужого peer | Проверьте имена и комментарии объектов. Для отдельной новой установки выберите свободные имена. Не переименовывайте существующую регистрацию посередине настройки. |
| Handshake отсутствует, растёт только `tx` | Проверьте разрешение имени endpoint и исходящий UDP к адресу и порту из профиля через `main`. Начните с вывода peer из раздела проверки. |
| Handshake есть, но запрос выходит с обычного адреса | Укажите `address=@vrf-warp` в `/tool fetch`. Проверьте флаг `A` и значение `immediate-gw` у маршрута внутри этой VRF. |
| Повторный импорт сообщает о несовпадении ключей | Проверьте, относятся ли интерфейс и JSON к одному устройству. Сохраните оба объекта до восстановления из резервной копии. |
