# Cloudflare WARP на MikroTik

[warp-native.rsc](warp-native.rsc) регистрирует MikroTik в потребительском Cloudflare WARP и поднимает IPv4-туннель WireGuard средствами RouterOS. Ключевую пару создаёт сам роутер. Для установки достаточно терминала RouterOS и доступа в интернет. После перезагрузки туннель работает из сохранённой конфигурации.

**Шлюз по умолчанию в `main` сохраняется.** Интерфейс `wg-warp` и его подключённые адреса находятся в `main`. Маршруты по умолчанию через туннель находятся в отдельной FIB-таблице `to-warp`. Через неё идут запросы роутера с явно заданным WARP-адресом источника и трафик, для которого администратор отдельно настроил выбор этой таблицы.

На CHR с RouterOS 7.25.2 проверены миграция старой установки с сохранением регистрации, повторный импорт и выход по HTTPS с `172.16.0.2/30` через `172.16.0.1`. В отдельной проверке IPv4-транзита все активные SSTP-клиенты получили ответы через WARP с прямой маркировкой маршрута и общим WAN masquerade.

## Перед установкой

- Скрипт рассчитан на RouterOS 7.25 и новее. Нужны штатный WireGuard, разрешённый `fetch` и учётная запись с правами на настройку сети и запись файлов.
- Проверьте, что адреса `172.16.0.0/30` свободны в вашей сети. Подключённый маршрут к этому префиксу в `main` получит приоритет над более широкими маршрутами, например к корпоративной сети `172.16.0.0/16`.
- Проверьте DNS, дату и время и доступ по HTTPS к `api.cloudflareclient.com`. RouterOS должен доверять сертификатам сервера. Для загрузки прямо из GitHub понадобится также `raw.githubusercontent.com`.
- Разрешите исходящий UDP до IPv4-адреса endpoint Cloudflare и обратный трафик. Типичный порт назначения — UDP 2408. Открывать входящий порт для произвольных подключений из интернета скрипту не требуется.
- По умолчанию используются интерфейс `wg-warp` и таблица `to-warp`. Для отдельной новой установки при конфликте имён выберите свободные имена в начале файла **до первого импорта**. Для обновления существующей установки сохраните имя интерфейса и соответствующий ему JSON. В примерах ниже используются имена по умолчанию.

Это независимая интеграция с потребительским API WARP. При первом запуске роутер отправляет Cloudflare публичный ключ, версию RouterOS, модель `MikroTik RouterOS` и время принятия условий. Запускайте регистрацию, если принимаете условия сервиса. Cloudflare может изменить API. [Условия WARP](https://www.cloudflare.com/application/terms/) · [Конфиденциальность](https://www.cloudflare.com/application/privacypolicy/) · [Проект wgcf, по которому сверена схема API](https://github.com/ViRb3/wgcf/tree/v2.3.1)

## Установка из терминала MikroTik

**1. Запишите исходный основной маршрут.** Так после установки можно сравнить шлюз, интерфейс и distance.

```routeros
/ip route print detail where routing-table=main and dst-address=0.0.0.0/0
```

**2. Загрузите проверенную версию.** Ссылка привязана к конкретному коммиту. Команда сохраняет файл в `Files` под именем `warp-native.rsc`. Если у вас там своя копия с правками, сначала сохраните её под другим именем.

```routeros
/tool fetch url="https://raw.githubusercontent.com/MeJIuFaRo/warp-mikrotik/fc561cd8bcd9d5fe5222698edf0c39763af9830f/warp-native.rsc" check-certificate=yes dst-path=warp-native.rsc
```

**3. Проверьте SHA-512 и импортируйте файл.** Вставьте блок целиком. При несовпадении суммы выполнение остановится до импорта.

```routeros
{
    :local src [/file get [find where name="warp-native.rsc"] contents]
    :local expected "077fdf2cb9fb1fc9bbfa65d7be3cb7dcfaf77ce2951c94790bd88fb7bd3293b479e93df8a778d311ea0fe61027ae17536be43fa0213a13f003433d28ce921207"
    :if ([:convert $src from=raw to=hex transform=sha512] != $expected) do={ :error "SHA-512 mismatch" }
    /import file-name=warp-native.rsc
}
```

Если вы намеренно изменили имена или другие параметры, проверьте исходную копию до редактирования. Изучив изменения, импортируйте свою копию командой `/import file-name=warp-native.rsc`.

При первой успешной регистрации терминал напечатает `WARP: registered new device`. Разным устройствам Cloudflare может выдать одинаковый внутренний IPv4. Внешний IP проверяется отдельно.

## Что появится на роутере

| Объект | Назначение |
|---|---|
| `wg-warp` | WireGuard с MTU 1280. Локальный UDP-порт выбирается начиная с 52870 с пропуском портов, занятых другими WireGuard-интерфейсами. Зашифрованные пакеты к Cloudflare выходят через `main`. |
| Peer Cloudflare | Публичный ключ берётся из профиля зарегистрированного устройства. Для endpoint используется IPv4 из профиля или A-записи имени. Интервал keepalive — 25 секунд. Разрешённый адрес внутри туннеля — `0.0.0.0/0`. |
| `to-warp` | Отдельная FIB-таблица с маршрутом `0.0.0.0/0` через `gateway=172.16.0.1` с `check-gateway=ping`. Активный маршрут разрешается как `immediate-gw=172.16.0.1%wg-warp`. |
| Адрес и правило выбора пути | На `wg-warp` в `main` настроен IPv4 `172.16.0.2/30`. Правило выбирает `to-warp` через `lookup-only-in-table` только для источника `172.16.0.2/32`. |
| `wg-warp-account.json` | ID устройства, токен доступа и публичный ключ. При наличии `flash/` файл записывается туда, иначе в корень `Files`. Приватный ключ хранится в самом WireGuard-интерфейсе. |

Скрипт рассчитан на профиль, в котором Cloudflare выдал устройству IPv4 `172.16.0.2`. Маску `/30` он задаёт локально, чтобы RouterOS разрешал шлюз `172.16.0.1` через `wg-warp`. При другом IPv4 из профиля импорт останавливается. В ранее полученном ответе Cloudflare `172.16.0.1:2480` фигурировал как HTTP-прокси. Работоспособность `172.16.0.1` как шлюза подтверждена отдельно для проверенного профиля на RouterOS 7.25.2.

Скрипт настраивает выбор таблицы по собственным WARP-адресам роутера. Транзитный трафик LAN и SSTP продолжает следовать действующим правилам. Настройка для транзита, NAT, firewall и изменение DNS в установку не входят. [WireGuard в RouterOS](https://manual.mikrotik.com/docs/virtual-private-networks/wireguard/) · [Policy Routing в RouterOS](https://manual.mikrotik.com/docs/user-guides/routing-and-networking-protocols/policy-routing/)

## Обновление со старой `vrf-warp`

Импорт новой версии автоматически переносит установку, если старая `vrf-warp` создана этим скриптом и содержит только его конфигурацию. Скрипт убирает свою старую VRF, оставляет `wg-warp` в `main` и настраивает `to-warp`. Исходная ключевая пара и JSON остаются на роутере. При совпадении ключа с сохранённой записью используется существующая регистрация Cloudflare.

Если в старой VRF есть добавленные вручную объекты, сначала проверьте, как они используются. При конфликте скрипт остановится. Запросы со старым `address=@vrf-warp` замените на `src-address` из следующего раздела. Если ранее настраивали правила для клиентов, проверьте ссылки на старую VRF перед обновлением и после него. [VRF в RouterOS](https://manual.mikrotik.com/docs/user-guides/routing-and-networking-protocols/vrf/)

## Проверка трафика

**Сначала сравните два HTTPS-запроса.** В первом запросе `src-address=172.16.0.2` выбирает `to-warp` по правилу для `172.16.0.2/32`. В ответе найдите `warp=on`, внешний адрес в `ip=` и код узла Cloudflare в `colo=`. Второй запрос использует обычный адрес источника. Если основной выход сам не использует WARP, ожидается `warp=off`.

```routeros
/ip address print where interface="wg-warp"
:put ([/tool fetch url="https://1.1.1.1/cdn-cgi/trace" src-address=172.16.0.2 check-certificate=yes output=user as-value]->"data")
:put ([/tool fetch url="https://1.1.1.1/cdn-cgi/trace" check-certificate=yes output=user as-value]->"data")
```

Для независимой проверки HTTPS следующая команда должна вернуть `204`.

```routeros
:put ([/tool fetch url="https://www.google.com/generate_204" ip-type=ipv4 src-address=172.16.0.2 check-certificate=yes output=user as-value]->"code")
```

Состояние peer, маршрутов и правил можно проверить локально. После запросов ожидаются недавний `last-handshake` и рост `rx` и `tx`. При доступном шлюзе у маршрута по умолчанию в `to-warp` ожидаются `check-gateway=ping`, флаг `A` и `immediate-gw=172.16.0.1%wg-warp`. В `main` будет видна подключённая сеть `172.16.0.0/30` на `wg-warp`. Повторите команду из шага 1 и сравните маршрут по умолчанию в `main`. [Fetch в RouterOS](https://manual.mikrotik.com/docs/system-information-and-utilities/fetch/)

```routeros
/interface wireguard peers print detail proplist=interface,endpoint-address,current-endpoint-address,endpoint-port,last-handshake,rx,tx where interface="wg-warp"
/ip route print detail where routing-table=main and dst-address=172.16.0.0/30
/ip route print detail where routing-table="to-warp" and dst-address=0.0.0.0/0
/routing nexthop print detail where address=172.16.0.1
/routing rule print detail where table="to-warp"
/ping 172.16.0.1 src-address=172.16.0.2 interface=wg-warp count=3
```

`check-gateway=ping` проверяет ICMP-ответ внутреннего шлюза `172.16.0.1`. При успешной проверке RouterOS показывает для этого шлюза флаг `R` и `gw-check-ok=yes` в `/routing nexthop`. Для проверки выхода в интернет используйте HTTPS-запросы выше. Проверка маршрута использует действующие общие таймеры RouterOS. [Проверка шлюза в RouterOS](https://manual.mikrotik.com/docs/user-guides/routing-and-networking-protocols/routing-decision/#nexthop-lookup)

## Все клиенты из списка SSTP через WARP

В этой схеме одно правило `mark-routing` выбирает таблицу `to-warp` для входящего IPv4-трафика из списка `SSTP`. Отдельная метка соединения не требуется. Ответы после обратного NAT идут к клиенту по его PPP-маршруту в `main`. Команды этого раздела выполняются вручную после установки WARP.

### Интерфейсы, NAT и FastTrack

1. Убедитесь, что активные SSTP-интерфейсы входят в список `SSTP`. Для динамического добавления укажите `interface-list=SSTP` в выделенном PPP-профиле этих клиентов. Проверьте также список `WAN` и существующие правила, которые на него ссылаются.

   ```routeros
   /ppp profile print proplist=name,interface-list
   /interface list member print where list=SSTP
   /interface list member print where list=WAN
   /ip firewall filter print detail where in-interface-list=WAN
   /ip firewall nat print detail where chain=srcnat
   ```

2. Используйте общий `masquerade` для выходных интерфейсов из `WAN`. В списке должны быть обычный интернет-интерфейс и `wg-warp`. С добавлением `wg-warp` на него также распространяются правила firewall для `WAN`. Если соответствующее членство или правило NAT уже есть, пропустите соответствующую команду. Если старый masquerade ограничен одним физическим интерфейсом, его можно заменить общим при сохранении прежних ограничений вашей конфигурации.

   ```routeros
   /interface list member add list=WAN interface=wg-warp
   /ip firewall nat add chain=srcnat out-interface-list=WAN action=masquerade comment="WAN masquerade"
   ```

3. В этом варианте IPv4 FastTrack выключен для всего `forward`. Его ускоренный путь использует `main` и может обходить маркировку. Следующая команда выключает действующие правила FastTrack в этой цепочке. Уже ускоренные соединения могут сохранить прежний путь до завершения или тайм-аута. [FastTrack в RouterOS](https://manual.mikrotik.com/docs/firewall-and-quality-of-service/packet-flow-in-routeros/#fasttrack)

   ```routeros
   /ip firewall filter disable [find where chain=forward and action=fasttrack-connection and disabled=no]
   ```

### Маршрутизация и TCP MSS

Добавьте правила один раз. Поместите `mark-routing` перед другими правилами `prerouting`, которые могут завершить обработку тех же пакетов. Условие `dst-address-type=!local` оставляет обращения к собственным адресам роутера в `input`. Доступ к DNS, WinBox и SSH регулируют обычные правила `input`. Для сохранения прямого доступа к сетям **за** роутером потребуются отдельные исключения.

```routeros
/ip firewall mangle add chain=prerouting in-interface-list=SSTP dst-address-type=!local action=mark-routing new-routing-mark=to-warp passthrough=no comment="SSTP WARP route"
/ip firewall mangle add chain=forward protocol=tcp tcp-flags=syn action=change-mss new-mss=clamp-to-pmtu passthrough=yes comment="SSTP WARP MSS"
```

**Область действия MSS.** В приведённом правиле нет фильтра по интерфейсам: оно проверяет все транзитные IPv4 TCP-пакеты с флагом SYN, включая SYN-ACK. При MTU WireGuard 1280 в проверенных соединениях MSS исходящего SYN уменьшался с 1460 до 1240. В ответном SYN-ACK клиент получил 1460. Счётчик правила показывает совпадение с условиями, даже если значение MSS осталось прежним.

Если требуется ограничение именно для пары SSTP ↔ WARP в обоих направлениях, **это отдельный вариант**. Следующие команды сужают предыдущее правило до исходящего направления и добавляют правило для обратного. При необходимости сохраните прежнее поведение для других туннелей отдельно.

```routeros
/ip firewall mangle set [find where chain=forward and action=change-mss and comment="SSTP WARP MSS"] in-interface-list=SSTP out-interface=wg-warp
/ip firewall mangle add chain=forward in-interface=wg-warp out-interface-list=SSTP protocol=tcp tcp-flags=syn tcp-mss=1241-65535 action=change-mss new-mss=1240 passthrough=yes comment="SSTP WARP MSS return"
```

**Поведение при отказе.** Если `172.16.0.1` перестанет отвечать на проверочные ICMP-запросы, RouterOS может снять флаг `A` у маршрута в `to-warp`. При отсутствии другого активного маршрута к назначению и строгого правила для метки `to-warp` помеченный SSTP-трафик может выйти через `main`. Если шлюз отвечает, а внешний ресурс недоступен, маршрут может остаться активным и трафик продолжит идти в туннель. Чтобы запретить SSTP выход через обычный WAN, отдельно добавьте `/routing rule add chain=mangle routing-mark=to-warp action=lookup-only-in-table table=to-warp`. [Порядок выбора маршрута](https://manual.mikrotik.com/docs/user-guides/routing-and-networking-protocols/routing-decision/#routing-table-lookup)

### Один SSTP-клиент и переход со старого примера

Для пробного запуска добавьте `src-address=<CLIENT_IPV4>/32` только к правилу `SSTP WARP route`. Чтобы затем охватить весь список `SSTP`, установите на этом правиле `src-address=0.0.0.0/0`. Входной список и исключение локальных адресов сохраняются.

Если ранее были установлены правила `example-sstp-…` из предыдущей версии README, сначала подготовьте общий NAT и выключите FastTrack. Затем переключите маршрутизацию на новое правило без `connection-mark`. Отключите прежнюю пару `mark-connection`/`mark-routing` и старое правило MSS с меткой соединения. Для воспроизведения варианта с обычным выходом при исчезновении маршрута отключите и прежнее строгое правило для `routing-mark=to-warp`. Учитывайте порядок правил NAT: первый пакет определяет трансляцию на всё соединение. Проверяйте результат на новых соединениях.

### Проверка по счётчикам

Снимите показания, откройте с SSTP-клиента новое HTTPS-соединение к `https://1.1.1.1/cdn-cgi/trace` и повторите команды. На клиенте ожидается `warp=on`. Должны расти счётчики `mark-routing`; счётчик `change-mss` меняется при прохождении подходящих SYN. Общий `masquerade` считает новые соединения через **все** выходы из `WAN`, поэтому его прирост сам по себе не подтверждает выход через WARP.

```routeros
/ip firewall mangle print stats where comment~"^SSTP WARP"
/ip firewall nat print stats where chain=srcnat and action=masquerade and out-interface-list=WAN
```

Этот блок выводит для каждого активного SSTP-клиента число текущих соединений с ответом именно через WARP. Проверяются SNAT и `reply-dst-address`, равный назначенному адресу `wg-warp`. Метка соединения для проверки не нужна.

```routeros
{
    :local warpId [/ip address find where interface="wg-warp" and disabled=no and dynamic=no and comment="warp-native"]
    :if ([:len $warpId] != 1) do={ :error "Expected one WARP IPv4 address" }
    :local prefix [/ip address get $warpId address]
    :local warpIP [:toip [:pick $prefix 0 [:find $prefix "/"]]]
    :foreach session in=[/ppp active find where service=sstp] do={
        :local clientIP [/ppp active get $session address]
        :local replies [:len [/ip firewall connection find where src-address=$clientIP and reply-dst-address=$warpIP and srcnat=yes and seen-reply=yes]]
        :put ($clientIP . "  WARP replied=" . $replies)
    }
}
```

У простаивающего клиента возможен ноль: это снимок conntrack. Если из туннеля приходят маршрутизируемые сети без NAT на стороне клиента, их соединения учитываются по адресам устройств LAN. Для проверки локальной доставки обратитесь с клиента к разрешённому сервису на SSTP-адресе роутера, например запросите DNS. Сразу после ответа можно проверить запись без SNAT и сверить основной шлюз с исходным.

```routeros
/ip firewall connection print count-only where src-address=<CLIENT_IPV4> and dst-address=<ROUTER_SSTP_IP> and srcnat=no and seen-reply=yes
/ip route print detail where routing-table=main and dst-address=0.0.0.0/0
```

[Connection tracking](https://manual.mikrotik.com/docs/firewall-and-quality-of-service/connection-tracking/) · [NAT](https://manual.mikrotik.com/docs/firewall-and-quality-of-service/firewall/nat/) · [Изменение MSS](https://manual.mikrotik.com/docs/firewall-and-quality-of-service/firewall/mangle/#change-mss)

## Повторный запуск и хранение ключей

Для повторного запуска используйте `/import file-name=warp-native.rsc`. При наличии исходного интерфейса и соответствующего файла учётной записи появится `WARP: reusing saved registration`. Скрипт сверит публичный ключ, запросит профиль у Cloudflare и продолжит настройку с сохранённой регистрацией. Для повторного импорта нужен HTTPS-доступ к API.

При обновлении старого `172.16.0.2/32` импорт меняет маску управляемого адреса `wg-warp` на `/30` и переводит маршрут IPv4 по умолчанию в `to-warp` на `172.16.0.1`. Правило источника сохраняет `172.16.0.2/32`. Если адрес и шлюз уже настроены, повторный импорт использует их и выставляет `check-gateway=ping` на существующем управляемом маршруте. Регистрация сохраняется. Сохраните комментарии объектов скрипта: они помогают отличить их от чужих записей.

При переходе на IPv4-only импорт удаляет прежние объекты IPv6, созданные скриптом для WARP: адрес `/128` на `wg-warp`, маршрут `::/0` и правило с WARP-адресом источника. Системные параметры IPv6 и конфигурация других интерфейсов сохраняются.

**Токен в JSON хранится открытым текстом.** Не публикуйте файл и не прикладывайте его к issue. Для восстановления того же устройства сохраните в защищённом месте и файл учётной записи, и приватный ключ интерфейса. Одного JSON недостаточно. Для нового роутера используйте отдельную регистрацию.

Чтобы временно остановить WARP и сохранить регистрацию, отключите созданный интерфейс. Для возобновления включите его обратно.

```routeros
/interface wireguard disable [find where name="wg-warp" and comment="warp-native FIB to-warp"]
```

```routeros
/interface wireguard enable [find where name="wg-warp" and comment="warp-native FIB to-warp"]
```

## Если установка остановилась

| Симптом | Что проверить |
|---|---|
| Ошибка DNS или TLS | Проверьте `/system clock print`, `:put [:resolve api.cloudflareclient.com]`, доступ к HTTPS и доверенные корневые сертификаты. Оставьте `check-certificate=yes`. |
| `registration POST failed` или `existing key has no account file` | Посмотрите комментарий у `wg-warp` и наличие `wg-warp-account.json` в корне или в `flash/`. Если ответ потерялся, Cloudflare уже мог создать устройство. Скрипт оставляет исходный ключ и блокирует повторную регистрацию. Если есть резервная копия файла для этого ключа, восстановите её и повторите импорт. |
| Сообщение о конфликте интерфейса, таблицы, старой VRF или чужого peer | Проверьте имена, комментарии объектов и зависимости старой VRF. Для отдельной новой установки выберите свободные имена. При обновлении сохраните исходный интерфейс и JSON. |
| Handshake отсутствует, растёт только `tx` | Проверьте разрешение имени endpoint и исходящий UDP к адресу и порту из профиля через `main`. Начните с вывода peer из раздела проверки. |
| У IPv4 default в `to-warp` отсутствует флаг `A` | Проверьте `check-gateway`, `immediate-gw` и ответ `172.16.0.1` на диагностический ping с источником `172.16.0.2`. |
| Handshake есть, но запрос выходит с обычного адреса | Укажите `src-address=172.16.0.2` у `/tool fetch`. Проверьте правило `src-address=172.16.0.2/32`, флаг `A` и `immediate-gw=172.16.0.1%wg-warp` у IPv4 default в `to-warp`. |
| Запросы роутера работают, а клиент SSTP выходит напрямую | Для нового IPv4-соединения проверьте членство интерфейса в `SSTP`, счётчик `mark-routing`, активный маршрут в `to-warp`, членство `wg-warp` в `WAN` и состояние FastTrack. В conntrack сравните `reply-dst-address` с адресом `wg-warp`. |
| Повторный импорт сообщает о несовпадении ключей | Проверьте, относятся ли интерфейс и JSON к одному устройству. Сохраните оба объекта до восстановления из резервной копии. |
