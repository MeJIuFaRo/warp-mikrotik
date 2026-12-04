# Cloudflare WARP на MikroTik

[warp-native.rsc](warp-native.rsc) регистрирует MikroTik в потребительском Cloudflare WARP и поднимает WireGuard средствами RouterOS. Ключевую пару создаёт сам роутер. Для установки достаточно терминала RouterOS и доступа в интернет. После перезагрузки туннель работает из сохранённой конфигурации.

**Шлюз по умолчанию в `main` сохраняется.** Интерфейс `wg-warp` и его подключённые адреса находятся в `main`. Маршруты по умолчанию через туннель находятся в отдельной FIB-таблице `to-warp`. Через неё идут запросы роутера с явно заданным WARP-адресом источника и трафик, для которого администратор отдельно настроил выбор этой таблицы.

На CHR с RouterOS 7.25.2 проверены миграция старой установки с сохранением регистрации, повторный импорт и HTTPS по IPv4 и IPv6. Для одного действующего SSTP-клиента отдельно проверено новое TCP-соединение с ответными данными через WARP. Проверка не требовала переподключать клиентов.

## Перед установкой

- Скрипт рассчитан на RouterOS 7.25 и новее. Нужны штатный WireGuard, разрешённый `fetch` и учётная запись с правами на настройку сети и запись файлов.
- Проверьте DNS, дату и время и доступ по HTTPS к `api.cloudflareclient.com`. RouterOS должен доверять сертификатам сервера. Для загрузки прямо из GitHub понадобится также `raw.githubusercontent.com`.
- Разрешите исходящий UDP до endpoint, который вернёт Cloudflare, и обратный трафик. Типичный порт назначения — UDP 2408. Открывать входящий порт для произвольных подключений из интернета скрипту не требуется.
- По умолчанию используются интерфейс `wg-warp` и таблица `to-warp`. Для отдельной новой установки при конфликте имён выберите свободные имена в начале файла **до первого импорта**. Для обновления существующей установки сохраните имя интерфейса и соответствующий ему JSON. В примерах ниже используются имена по умолчанию.

Это независимая интеграция с потребительским API WARP. При первом запуске роутер отправляет Cloudflare публичный ключ, версию RouterOS, модель `MikroTik RouterOS` и время принятия условий. Запускайте регистрацию, если принимаете условия сервиса. Cloudflare может изменить API. [Условия WARP](https://www.cloudflare.com/application/terms/) · [Конфиденциальность](https://www.cloudflare.com/application/privacypolicy/) · [Проект wgcf, по которому сверена схема API](https://github.com/ViRb3/wgcf/tree/v2.3.1)

## Установка из терминала MikroTik

**1. Запишите исходный основной маршрут.** Так после установки можно сравнить шлюз, интерфейс и distance. Вторая команда может вернуть пустой результат, если в `main` нет маршрута IPv6 по умолчанию.

```routeros
/ip route print detail where routing-table=main and dst-address=0.0.0.0/0
/ipv6 route print detail where routing-table=main and dst-address=::/0
```

**2. Загрузите проверенную версию.** Ссылка привязана к конкретному коммиту. Команда сохраняет файл в `Files` под именем `warp-native.rsc`. Если у вас там своя копия с правками, сначала сохраните её под другим именем.

```routeros
/tool fetch url="https://raw.githubusercontent.com/MeJIuFaRo/warp-mikrotik/63a519b8e8110b85db88da37cfb7bbf0dafa9933/warp-native.rsc" check-certificate=yes dst-path=warp-native.rsc
```

**3. Проверьте SHA-512 и импортируйте файл.** Вставьте блок целиком. При несовпадении суммы выполнение остановится до импорта.

```routeros
{
    :local src [/file get [find where name="warp-native.rsc"] contents]
    :local expected "dbac7d9905d090f8c39b440613f0ff6730407abe1240c883d6d25f05a1688be9d0fe6cbb53318935416b3a8cb269abdc893a172984b93e1777d7686eb640e3ee"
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
| Peer Cloudflare | Публичный ключ и endpoint берутся из профиля зарегистрированного устройства. Интервал keepalive — 25 секунд. |
| `to-warp` | Отдельная таблица с включённым FIB. В ней находится маршрут `0.0.0.0/0` через `wg-warp`. Если Cloudflare выдал IPv6 и IPv6 включён в RouterOS, добавляется также `::/0`. |
| Адреса и правила выбора пути | Назначенные WARP IPv4 `/32` и, при наличии, IPv6 `/128` находятся на `wg-warp` в `main`. Правила с этими адресами источника используют `lookup-only-in-table` для `to-warp`. |
| `wg-warp-account.json` | ID устройства, токен доступа и публичный ключ. При наличии `flash/` файл записывается туда, иначе в корень `Files`. Приватный ключ хранится в самом WireGuard-интерфейсе. |

Скрипт настраивает выбор таблицы по собственным WARP-адресам роутера. Транзитный трафик LAN и SSTP продолжает следовать действующим правилам. Настройка для транзита, NAT, firewall и изменение DNS в установку не входят. [WireGuard в RouterOS](https://manual.mikrotik.com/docs/virtual-private-networks/wireguard/) · [Policy Routing в RouterOS](https://manual.mikrotik.com/docs/user-guides/routing-and-networking-protocols/policy-routing/)

## Обновление со старой `vrf-warp`

Импорт новой версии автоматически переносит установку, если старая `vrf-warp` создана этим скриптом и содержит только его конфигурацию. Скрипт убирает свою старую VRF, оставляет `wg-warp` в `main` и настраивает `to-warp`. Исходная ключевая пара и JSON остаются на роутере. При совпадении ключа с сохранённой записью используется существующая регистрация Cloudflare.

Если в старой VRF есть добавленные вручную объекты, сначала проверьте, как они используются. При конфликте скрипт остановится. Запросы со старым `address=@vrf-warp` замените на `src-address` из следующего раздела. Если ранее настраивали правила для клиентов, проверьте ссылки на старую VRF перед обновлением и после него. [VRF в RouterOS](https://manual.mikrotik.com/docs/user-guides/routing-and-networking-protocols/vrf/)

## Проверка трафика

**Сначала сравните два HTTPS-запроса.** Посмотрите адреса `wg-warp` и подставьте назначенный IPv4 без `/32` вместо `<WARP_IPV4>`. В первом ответе найдите `warp=on`, внешний адрес в `ip=` и код узла Cloudflare в `colo=`. Второй запрос использует обычный адрес источника. Если основной выход сам не использует WARP, ожидается `warp=off`.

```routeros
/ip address print where interface="wg-warp"
/ipv6 address print where interface="wg-warp"
:put ([/tool fetch url="https://1.1.1.1/cdn-cgi/trace" src-address=<WARP_IPV4> check-certificate=yes output=user as-value]->"data")
:put ([/tool fetch url="https://1.1.1.1/cdn-cgi/trace" check-certificate=yes output=user as-value]->"data")
```

Для независимой проверки HTTPS первая команда ниже должна вернуть `204`. Если скрипт настроил IPv6, во второй команде подставьте назначенный WARP IPv6 без `/128` вместо `<WARP_IPV6>`. Она покажет внешний IPv6 через туннель.

```routeros
:put ([/tool fetch url="https://www.google.com/generate_204" ip-type=ipv4 src-address=<WARP_IPV4> check-certificate=yes output=user as-value]->"code")
:put ([/tool fetch url="https://api6.ipify.org/" ip-type=ipv6 src-address=<WARP_IPV6> check-certificate=yes output=user as-value]->"data")
```

Состояние peer, маршрутов и правил можно проверить локально. После запросов ожидаются недавний `last-handshake`, рост `rx` и `tx` и флаг `A` у туннельного маршрута по умолчанию. Повторите команды из шага 1 и сравните маршруты по умолчанию в `main`. Подключённые маршруты к WARP-адресам появятся в `main` вместе с интерфейсом. [Fetch в RouterOS](https://manual.mikrotik.com/docs/system-information-and-utilities/fetch/)

```routeros
/interface wireguard peers print detail proplist=interface,endpoint-address,current-endpoint-address,endpoint-port,last-handshake,rx,tx where interface="wg-warp"
/ip route print detail where routing-table="to-warp"
/ipv6 route print detail where routing-table="to-warp"
/routing rule print detail where table="to-warp"
```

## Дополнительно — один SSTP-клиент через WARP

Применяйте этот пример вручную, отдельно от установки. Он рассчитан на IPv4 и помечает **новые** соединения одного SSTP-клиента. Подставьте его туннельный адрес вместо `192.0.2.10/32`, а вместо `<WARP_IPV4>` — IPv4 интерфейса `wg-warp` без `/32`. Список интерфейсов `SSTP` должен содержать входной интерфейс этого клиента. Если ему нужен прямой доступ к другим частным подсетям, добавьте соответствующие исключения перед маркировкой. `dst-address-type=!local` исключает адреса самого роутера.

Проверьте порядок имеющихся правил. Маркировка клиента должна предшествовать правилам, которые уже выбирают маршрут для него, а специальный `src-nat` — первому общему NAT, который может совпасть. При штатном порядке `/routing settings` правило в `chain=mangle` с действием `lookup-only-in-table` ограничивает поиск для помеченного пакета таблицей `to-warp`. Селектор клиента создаётся выключенным, чтобы сначала подготовить NAT, MSS и исключение FastTrack.

```routeros
/ip firewall mangle add chain=prerouting in-interface-list=SSTP src-address=192.0.2.10/32 dst-address-type=!local connection-state=new,related connection-mark=no-mark action=mark-connection new-connection-mark=sstp-to-warp passthrough=yes disabled=yes comment="example-sstp-selector"
/ip firewall mangle add chain=prerouting in-interface-list=SSTP src-address=192.0.2.10/32 dst-address-type=!local connection-mark=sstp-to-warp action=mark-routing new-routing-mark=to-warp passthrough=no comment="example-sstp-to-warp"
/routing rule add chain=mangle src-address=192.0.2.10/32 routing-mark=to-warp action=lookup-only-in-table table=to-warp comment="example-sstp-to-warp"
/ip firewall nat add chain=srcnat src-address=192.0.2.10/32 out-interface=wg-warp connection-mark=sstp-to-warp action=src-nat to-addresses=<WARP_IPV4> comment="example-sstp-to-warp"
/ip firewall mangle add chain=forward connection-mark=sstp-to-warp protocol=tcp tcp-flags=syn tcp-mss=1241-65535 action=change-mss new-mss=1240 passthrough=yes comment="example-sstp-to-warp"
```

Исключите метку `sstp-to-warp` из FastTrack в обоих направлениях. Например, для обычного правила `fasttrack-connection` без условия по метке добавьте `connection-mark=!sstp-to-warp`. Сохраните действующие ограничения firewall для цепочки `forward`. Ответы WARP после обратного NAT используют маршрут SSTP-клиента в `main`.

Включите селектор после настройки FastTrack:

```routeros
/ip firewall mangle enable [find where comment="example-sstp-selector"]
```

Создайте с SSTP-клиента новое соединение к `https://1.1.1.1/cdn-cgi/trace` и проверьте `warp=on`, счётчики mangle и `src-nat`. Старые подключения могут сохранить предыдущий NAT. [FastTrack и поток пакетов](https://manual.mikrotik.com/docs/firewall-and-quality-of-service/packet-flow-in-routeros/) · [NAT в RouterOS](https://manual.mikrotik.com/docs/firewall-and-quality-of-service/firewall/nat/)

Чтобы прекратить отправлять новые соединения в WARP, отключите `example-sstp-selector`. Дайте существующим помеченным соединениям завершиться, после чего можно отключить оставшиеся правила примера и вернуть прежнее условие FastTrack. Для проверки обычного выхода установите новое соединение.

## Все клиенты из списка SSTP через WARP

Этот пример направляет новые IPv4-соединения через `to-warp` по входному интерфейсу. Он подходит и для динамических SSTP-интерфейсов: когда PPP-профиль добавляет новый сеанс в список `SSTP`, правила начинают действовать и для него. Проверьте состав списка и активные сеансы:

```routeros
/interface list member print where list=SSTP
/ppp profile print proplist=name,interface-list
/ppp active print proplist=name,address where service=sstp
```

Для трафика к **любому собственному IPv4-адресу MikroTik** оба правила маркировки содержат `dst-address-type=!local`. Запросы к DNS, WinBox или SSH на роутере продолжат обрабатываться цепочкой `input` с действующими правами доступа. Запрос к внешнему DNS-серверу пойдёт через WARP. Если через обычный маршрут должны быть доступны ещё и сети за роутером, задайте для них отдельные исключения.

### Настройка

**Если уже работает пример для одного клиента**, расширьте его четыре правила командами ниже. Сначала подготовьте выбор таблицы, NAT и маркировку маршрута, затем расширьте селектор соединений. Существующее правило MSS и исключение FastTrack уже действуют для общей метки. Блок для новой установки в этом случае пропустите.

```routeros
/routing rule set [find where comment="example-sstp-to-warp" and routing-mark=to-warp] src-address=0.0.0.0/0
/ip firewall nat set [find where comment="example-sstp-to-warp" and chain=srcnat] src-address=0.0.0.0/0
/ip firewall mangle set [find where comment="example-sstp-to-warp" and action=mark-routing] src-address=0.0.0.0/0
/ip firewall mangle set [find where comment="example-sstp-selector" and action=mark-connection] src-address=0.0.0.0/0
```

**Для новой установки** выполните следующий блок один раз. Подставьте в `to-addresses` IPv4-адрес `wg-warp` без длины префикса. Если на роутере уже есть общие правила NAT или другие правила маркировки, разместите правила примера перед теми, которые могут первыми обработать этот трафик.

```routeros
/routing rule add chain=mangle routing-mark=to-warp action=lookup-only-in-table table=to-warp comment="example-sstp-to-warp"
/ip firewall nat add chain=srcnat connection-mark=sstp-to-warp out-interface=wg-warp action=src-nat to-addresses=<WARP_IPV4> comment="example-sstp-to-warp"
/ip firewall mangle add chain=prerouting in-interface-list=SSTP dst-address-type=!local connection-state=new,related connection-mark=no-mark action=mark-connection new-connection-mark=sstp-to-warp passthrough=yes disabled=yes comment="example-sstp-selector"
/ip firewall mangle add chain=prerouting in-interface-list=SSTP dst-address-type=!local connection-mark=sstp-to-warp action=mark-routing new-routing-mark=to-warp passthrough=no comment="example-sstp-to-warp"
/ip firewall mangle add chain=forward connection-mark=sstp-to-warp protocol=tcp tcp-flags=syn tcp-mss=1241-65535 action=change-mss new-mss=1240 passthrough=yes comment="example-sstp-to-warp"
```

Если включён FastTrack, исключите соединения с меткой `sstp-to-warp` из ускорения в обоих направлениях. Например, для стандартного правила `fasttrack-connection` без условия по метке можно добавить условие `connection-mark=!sstp-to-warp`. Сохраните прочие условия своего firewall. Затем включите селектор:

```routeros
/ip firewall mangle enable [find where comment="example-sstp-selector"]
```

### Проверка по счётчикам

1. Выполните команды ниже и запомните значения `PACKETS`. С SSTP-клиента откройте **новое** HTTPS-соединение к `https://1.1.1.1/cdn-cgi/trace`. Ожидается `warp=on`. Повторите команды и сравните значения.

   ```routeros
   /ip firewall mangle print stats where comment~"^example-sstp-"
   /ip firewall nat print stats where comment="example-sstp-to-warp"
   ```

   У селектора `mark-connection` и у `src-nat` появятся срабатывания на новых соединениях. У `mark-routing` растёт счётчик исходящих пакетов. NAT выбирается на первом пакете соединения, поэтому счётчики NAT и маршрутизации могут различаться. Правило MSS срабатывает на TCP SYN с MSS выше 1240.

2. Проверьте **ответы по каждому активному клиенту**. Блок для RouterOS 7.25 выводит назначенный PPP-адрес и число текущих соединений с этим источником, меткой WARP, выполненным SNAT и полученным ответом.

   ```routeros
   :foreach session in=[/ppp active find where service=sstp] do={
       :local clientIP [/ppp active get $session address]
       :local replies [:len [/ip firewall connection find where src-address=$clientIP and connection-mark=sstp-to-warp and srcnat=yes and seen-reply=yes]]
       :put ($clientIP . "  replied=" . $replies)
   }
   ```

   Это снимок conntrack. У простаивающего клиента возможен ноль. Открытые до переключения соединения могут сохранять прежний NAT и FastTrack до завершения. Если за SSTP-клиентом находится маршрутизируемая LAN без NAT, её соединения учитываются по адресам устройств LAN; общий счётчик правила по входному интерфейсу включает и этот трафик. [Connection tracking в RouterOS](https://manual.mikrotik.com/docs/firewall-and-quality-of-service/connection-tracking/)

3. С клиента обратитесь к разрешённому локальному сервису, например отправьте DNS-запрос на адрес SSTP-сервера. Подставьте **этот адрес** вместо `<ROUTER_SSTP_IP>`. Ожидаемый результат первой команды — `0`; второй — тот же шлюз в `main`, что и до настройки.

   ```routeros
   /ip firewall connection print count-only where connection-mark=sstp-to-warp and dst-address=<ROUTER_SSTP_IP>
   /ip route print detail where routing-table=main and dst-address=0.0.0.0/0
   ```

## Повторный запуск и хранение ключей

Для повторного запуска используйте `/import file-name=warp-native.rsc`. При наличии исходного интерфейса и соответствующего файла учётной записи появится `WARP: reusing saved registration`. Скрипт сверит публичный ключ, запросит профиль у Cloudflare и продолжит настройку с сохранённой регистрацией. Для повторного импорта нужен HTTPS-доступ к API.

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
| Handshake есть, но запрос выходит с обычного адреса | Укажите назначенный WARP-адрес в `src-address` у `/tool fetch`. Проверьте правило для этого адреса, флаг `A` и значение `immediate-gw` маршрута в `to-warp`. |
| Запросы роутера работают, а клиент SSTP выходит напрямую | Для нового соединения проверьте интерфейс в списке `SSTP`, порядок mangle, правило `lookup-only-in-table`, исключение FastTrack и счётчик `src-nat`. |
| Повторный импорт сообщает о несовпадении ключей | Проверьте, относятся ли интерфейс и JSON к одному устройству. Сохраните оба объекта до восстановления из резервной копии. |
