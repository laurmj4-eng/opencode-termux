# Playbook: конфликт Tailscale ⇄ VPN (global-tunnel клиент). Диагностика и починка

> Документ для агента, который чинит ту же проблему на **Ubuntu**.
> Часть 1 — суть и метод диагностики (универсально).
> Часть 2 — разобранный кейс на **macOS + Shadowrocket** (что нашли и что поменяли).
> Часть 3 — перенос решения на **Ubuntu** (конкретные команды).

---

## 0. TL;DR — в чём вообще проблема

VPN-клиент в режиме «global/full tunnel» (Shadowrocket, Hiddify, sing-box, Clash, NekoBox…) забирает себе **весь** трафик. Tailscale живёт в CGNAT-диапазоне **`100.64.0.0/10`** (RFC 6598) и его MagicDNS — на **`100.100.100.100`**. VPN-клиент перехватывает этот диапазон и пытается протащить его через свой удалённый прокси/сервер, который до приватных tailnet-адресов достучаться не может. Итог: **пиры tailnet недоступны, пока включён VPN**.

**Ключевое понимание: ломается в ДВУХ независимых местах.** Починив только одно, получишь «наполовину работает» и потеряешь часы (мы потеряли):

| Слой | Кто страдает | Механизм поломки |
|---|---|---|
| **1. Маршрутизация** | CLI, ping, ssh, curl, любые приложения | TUN VPN-а перехватывает `100.64.0.0/10` (или его «bypass-логика» уводит диапазон на LAN-шлюз) |
| **2. Прокси** | Браузеры и всё, что читает системный прокси | VPN поднимает HTTP-прокси; хостнеймы `*.ts.net` уходят в прокси, а он до `100.x` не дотягивается |

Оба слоя надо чинить **отдельно**.

---

## 1. Метод диагностики (делай в этом порядке)

### 1.1. Проверь, что сам туннель Tailscale жив
```bash
tailscale status
tailscale ping <peer-name-or-ip>     # напр. tailscale ping 100.95.226.21
```
`tailscale ping` идёт **через собственный сокет tailscaled и НЕ зависит от системной таблицы маршрутов**.

- **`tailscale ping` работает, а обычный `ping`/`curl` — нет** → туннель здоров, **проблема в маршрутизации ОС**. Это 90% случаев.
- `tailscale ping` тоже не работает → проблема в транспорте (VPN ломает исходящий UDP/DERP), это другой разговор.

### 1.2. Посмотри, куда ОС реально шлёт пакеты к пиру
```bash
# Linux
ip route get 100.95.226.21
ip rule show
ip route show table all | grep -E '100\.64|100\.100'
ip route show table 52          # Tailscale на Linux держит свои маршруты в таблице 52

# macOS
route -n get 100.95.226.21
netstat -rn -f inet | grep -E '100\.64/10|default'
```
Смотришь: интерфейс должен быть **tailscale0** (Linux) / **utunN Tailscale-а** (macOS). Если там `tun0`/`utun6` VPN-а или физический шлюз (`192.168.x.1`, `eth0`) — **вот она, поломка**.

### 1.3. 🔴 ГЛАВНАЯ ЛОВУШКА: фальшивый TCP-хэндшейк
TUN VPN-клиента **локально принимает TCP-соединение** ещё до того, как достучится до цели. Поэтому:
```bash
nc -z -v 100.95.226.21 22      # -> "succeeded!"  ← ЛОЖЬ, это ответил TUN VPN-а
```
`nc -z` говорит «succeeded» на **любом** порту, а данные не идут. **Не верь `nc -z`.** Проверяй на уровне приложения:
```bash
# SSH-баннер — живой sshd ВСЕГДА шлёт его сразу:
(sleep 2) | nc -G 4 100.95.226.21 22 | head -1
# ожидаемо: SSH-2.0-OpenSSH_...  или  SSH-2.0-Tailscale
# пусто -> до сервиса ты НЕ доходишь, тебя обманул TUN

curl -sS --noproxy '*' -m 6 http://100.95.226.21:8787/    # "Empty reply from server" = тот же обман
```
Мы на этом попались: `ping` заработал, `nc -z` на 22/80/443/8787 говорил «succeeded» — казалось, что всё чинено. А SSH-баннер был **пустой** → на самом деле весь TCP по-прежнему глотал VPN.

### 1.4. Проверь слой прокси (для браузера)
```bash
# macOS
scutil --proxy                                  # смотри ExceptionsList и ExcludeSimpleHostnames

# Linux
env | grep -i proxy                             # http_proxy/https_proxy/no_proxy
gsettings get org.gnome.system.proxy mode
gsettings get org.gnome.system.proxy ignore-hosts
```
И сравни два curl-а:
```bash
curl -sS --noproxy '*' -o /dev/null -w '%{http_code}\n' https://<node>.<tailnet>.ts.net/   # напрямую
curl -sS -x http://127.0.0.1:<proxy-port> -o /dev/null -w '%{http_code}\n' https://<node>.<tailnet>.ts.net/  # через прокси
```
**Напрямую 200, через прокси 503/000** → маршрут починен, но браузер ходит через прокси → чини слой 2.

---

## 2. Разобранный кейс: macOS + Shadowrocket (наш пример)

### 2.1. Что нашли
**Интерфейсы:**
- `utun6` — Shadowrocket, fake-ip `198.18.0.1`, MTU 4064.
- `utun12` — Tailscale, свой IP `100.110.235.111`.

**Маршруты Shadowrocket (global TUN)** — покрывают всё IPv4 не одним `0.0.0.0/0`, а «расчёской»:
```
default → utun6
1, 2/7, 4/6, 8/5, 16/4, 32/3, 64/2, 128.0/1  → utun6      ← 100.x попадает под 64/2
198.18.0/15 → utun6                                        ← его fake-ip пул
```

**Маршруты Tailscale:**
```
100.64/10          link#30   UCSI    utun12     ← флаг I = IFSCOPE
100.100.100.100/32 link#30   UCS     utun12
```

**🔴 Виновник №1 — лишний маршрут:**
```
100.64/10   192.168.2.1   UGSc   en0     ← весь диапазон Tailscale уходил на ДОМАШНИЙ РОУТЕР
```
Откуда: в конфиге Shadowrocket (`rule.db`) есть список `tun-excluded-routes` с «зарезервированными» диапазонами:
```
10.0.0.0/8, 100.64.0.0/10, 127.0.0.0/8, 169.254.0.0/16, 172.16.0.0/12,
192.0.0.0/24, 192.0.2.0/24, 192.88.99.0/24, 192.168.0.0/16, ...
```
Клиент считает `100.64.0.0/10` «приватным» и «выводит его из туннеля» — вешая маршрут **на физический шлюз**. Для настоящих LAN-сетей это правильно, а для CGNAT-диапазона Tailscale **смертельно**: роутер про `100.95.x.x` ничего не знает, пакеты умирают.

**🔴 Виновник №2 — специфика macOS (IFSCOPE):**
Маршруты Tailscale помечены флагом `I` (IFSCOPE — привязаны к интерфейсу). При обычном `connect()` ядро использует **немасштабированную** таблицу, где ifscope-маршруты **не рассматриваются**. Поэтому даже более специфичный `100.64/10 → utun12` (/10) проигрывал немасштабированному `64/2 → utun6` (/2) Shadowrocket-а.
> ⚠️ **На Linux этого механизма НЕТ** — там policy routing (см. часть 3). Это чисто macOS-нюанс.

**🔴 Виновник №3 — системный прокси:**
```
HTTPEnable=1, HTTPSEnable=1, HTTPProxy=127.0.0.1, HTTPPort=1082
ExcludeSimpleHostnames = 1
ExceptionsList = captive.apple.com, localhost, 10.0.0.0/8, *.local,
                 172.16.0.0/12, 198.18.0.0/15, 192.168.0.0/16      ← НЕТ *.ts.net и 100.64/10
```
Из-за этого браузер:
- `http://macmini-server:8787` (имя **без точек**) → **работал**, потому что `ExcludeSimpleHostnames=1` пропускает простые имена мимо прокси;
- `https://macmini-server.tail5c9f7a.ts.net` (имя **с точками**) → уходил в прокси → **503**.

### 2.2. Что поменяли (macOS)

**Слой 1 — маршрут.** Снести кривой и поставить свой, **немасштабированный** (побеждает по longest-prefix и не имеет IFSCOPE):
```bash
sudo route -n delete -net 100.64.0.0/10 192.168.2.1
sudo route -n add    -net 100.64.0.0/10 -interface utun12
```
Проверка: `route -n get <peer>` → `interface: utun12`.

**Персистентность.** Маршрут слетает при каждом переподключении VPN → сделали **LaunchDaemon**, который раз в 10 сек переставляет его (и сам находит utun Tailscale-а, т.к. номер может меняться):
- `~/Library/Scripts/tailscale-route-keeper.sh`
- `/Library/LaunchDaemons/com.slava.tailscale-route-keeper.plist` (`RunAtLoad=true`, `StartInterval=10`)

Логика скрипта:
```sh
TS_IP=$(tailscale ip -4 | head -1)
TS_IF=$(ifconfig | awk -v ip="$TS_IP" '/^utun/{n=$1;sub(/:/,"",n)} $1=="inet" && $2==ip {print n; exit}')
CUR=$(route -n get -net 100.64.0.0 | awk '/interface:/{print $2}')
if [ "$CUR" != "$TS_IF" ]; then
  route -n delete -net 100.64.0.0/10 2>/dev/null
  route -n add -net 100.64.0.0/10 -interface "$TS_IF"
fi
```

**Слой 2 — прокси.** В конфиге Shadowrocket, секция `[General]`, директива **`skip-proxy`** (именно она формирует системный `ExceptionsList`, который читает браузер):
```
skip-proxy = 127.0.0.1, 192.168.0.0/16, 10.0.0.0/8, ..., localhost, *.local, *.ts.net, 100.64.0.0/10
```
→ переподключить VPN → в `scutil --proxy` появляется `*.ts.net`.

> ❌ Что **НЕ** помогло и на что не трать время: правила `[Rule] DOMAIN-SUFFIX,ts.net,DIRECT` и записи `[Host]`. Они управляют трафиком, который **уже попал** в прокси, и на решение браузера «идти или не идти в прокси» **не влияют**. Также бесполезен `networksetup -setproxybypassdomains` — VPN-клиент перетирает системный список своим.

**Слой 3 (бонус) — красивое HTTPS-имя.** На сервере: `tailscale serve --bg 8787` → `https://<node>.<tailnet>.ts.net` (443, валидный Let's Encrypt-сертификат, без порта). Требует включённых **HTTPS Certificates** в админке tailnet (DNS tab).

### 2.3. Как проверили, что починилось
```
route get <peer>                      → utun12                       ✅
SSH-баннер                            → SSH-2.0-Tailscale            ✅ (реальный сквозной ответ)
ping                                  → 0% loss, 1-5 ms              ✅
curl --noproxy https://<node>.ts.net/ → 200, cert=Let's Encrypt      ✅
scutil --proxy | grep ts.net          → *.ts.net в ExceptionsList    ✅
route get 1.1.1.1                     → utun6  (интернет всё ещё в VPN) ✅
```

---

## 3. Перенос на Ubuntu — что делать агенту

**Главное отличие:** на Linux Tailscale использует **policy routing**, а не ifscope:
- интерфейс **`tailscale0`**;
- маршруты лежат в **таблице 52** (`ip route show table 52`);
- правила — `ip rule` с приоритетами ~5210–5270 и fwmark `0x80000/0xff0000`.

Плюс на Linux VPN-клиенты часто перехватывают трафик не только маршрутами, но и **nftables/iptables (TPROXY/REDIRECT)** — это надо проверять отдельно.

### 3.1. Диагностика на Ubuntu
```bash
tailscale status
tailscale ping <peer>                       # жив ли туннель (не зависит от маршрутов ОС)

ip route get <peer-ip>                      # какой интерфейс выбирает ядро? нужен tailscale0
ip rule show                                # приоритеты правил: кто раньше — VPN или Tailscale (5270→table 52)
ip route show table 52 | grep 100.64        # маршруты Tailscale
ip route show table all | grep -E '100\.64|default'   # кто ещё претендует на диапазон
ip -br addr show                            # tun0/wg0/tailscale0 и их адреса

# перехват на уровне фаервола (частая причина на Linux!):
sudo nft list ruleset | grep -iE 'tproxy|redirect|dnat|100\.64'
sudo iptables -t nat -L -n -v | head -40
sudo iptables -t mangle -L -n -v | head -40

# прокси-слой
env | grep -i proxy
gsettings get org.gnome.system.proxy mode
gsettings get org.gnome.system.proxy ignore-hosts
```
И обязательно **проверка на фальшивый TCP** (см. 1.3) — SSH-баннер, а не `nc -z`.

### 3.2. Починка слоя 1 (маршрутизация) — по убыванию правильности

**Вариант A (самый правильный): исключить `100.64.0.0/10` в самом VPN-клиенте.**
Почти все клиенты умеют «direct/bypass» по IP-CIDR:
- **Hiddify / sing-box**: в route-правилах добавить
  ```json
  { "ip_cidr": ["100.64.0.0/10"], "outbound": "direct" }
  ```
  (и убедиться, что клиент **не** вешает при этом маршрут на физический шлюз — как это сделал Shadowrocket на маке; проверь `ip route get <peer>` после применения).
- **Clash / Mihomo**: в `rules:` добавить **выше** финального правила
  ```yaml
  - IP-CIDR,100.64.0.0/10,DIRECT,no-resolve
  - DOMAIN-SUFFIX,ts.net,DIRECT
  ```
- Часто есть готовый тумблер «Bypass LAN / Обход локальных сетей» — но проверь, что он трактует `100.64/10` правильно, а не шлёт на шлюз.

**Вариант B (надёжный, аналог нашего macOS-фикса): своё `ip rule` с высоким приоритетом.**
Заставляем ядро искать tailnet-адреса в таблице Tailscale **раньше**, чем сработают правила VPN:
```bash
# приоритет МЕНЬШЕ, чем у правил VPN-клиента (посмотри `ip rule show` и возьми число меньше)
sudo ip rule add to 100.64.0.0/10 lookup 52 priority 5000
# проверка:
ip route get 100.95.226.21        # должно быть dev tailscale0
```
Если в таблице 52 нужного маршрута нет — добавить явно:
```bash
sudo ip route add 100.64.0.0/10 dev tailscale0 table 52
```

**Вариант C: снести конкурирующий маршрут**, если VPN повесил `100.64.0.0/10` на шлюз (полный аналог нашего бага):
```bash
ip route show | grep 100.64
sudo ip route del 100.64.0.0/10                # убрать кривой
sudo ip route add 100.64.0.0/10 dev tailscale0 # или положиться на table 52 + rule из варианта B
```

**Если перехват идёт через nftables/TPROXY** — добавить исключение в цепочку клиента, до redirect/tproxy:
```bash
# пример: не трогать трафик к CGNAT-диапазону
sudo nft insert rule inet <table> <chain> ip daddr 100.64.0.0/10 return
```
(конкретные table/chain смотри в `nft list ruleset`; у Hiddify/sing-box обычно своя таблица).

### 3.3. Персистентность на Ubuntu (аналог нашего LaunchDaemon)
Маршрут/правило слетают при переподключении VPN → **systemd-таймер или сервис-«сторож»**.

`/usr/local/bin/tailscale-route-keeper.sh`:
```sh
#!/bin/sh
# держим tailnet-диапазон за Tailscale, что бы ни делал VPN-клиент
CUR=$(ip route get 100.64.0.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev") print $(i+1)}')
if [ "$CUR" != "tailscale0" ]; then
  ip rule del to 100.64.0.0/10 lookup 52 priority 5000 2>/dev/null
  ip rule add to 100.64.0.0/10 lookup 52 priority 5000
  ip route replace 100.64.0.0/10 dev tailscale0 table 52 2>/dev/null
  logger -t ts-route-keeper "re-pinned 100.64.0.0/10 -> tailscale0 (was: ${CUR:-none})"
fi
```
`/etc/systemd/system/tailscale-route-keeper.service`:
```ini
[Unit]
Description=Keep 100.64.0.0/10 routed via Tailscale
[Service]
Type=oneshot
ExecStart=/usr/local/bin/tailscale-route-keeper.sh
```
`/etc/systemd/system/tailscale-route-keeper.timer`:
```ini
[Unit]
Description=Run tailscale-route-keeper every 10s
[Timer]
OnBootSec=10
OnUnitActiveSec=10
AccuracySec=1s
[Install]
WantedBy=timers.target
```
```bash
sudo chmod +x /usr/local/bin/tailscale-route-keeper.sh
sudo systemctl daemon-reload && sudo systemctl enable --now tailscale-route-keeper.timer
journalctl -t ts-route-keeper -f
```
> Альтернатива поизящнее: `networkd-dispatcher` / NetworkManager-dispatcher хук на событие поднятия интерфейса.

### 3.4. Починка слоя 2 (прокси) на Ubuntu
Если VPN-клиент поднимает системный/HTTP-прокси:

**a) Переменные окружения** (CLI-инструменты):
```bash
export no_proxy="localhost,127.0.0.1,.ts.net,100.64.0.0/10"
export NO_PROXY="$no_proxy"
```
⚠️ Поддержка CIDR в `no_proxy` **неровная** — суффикс `.ts.net` работает надёжнее, чем `100.64.0.0/10`. Дублируй оба.

**b) GNOME (браузеры читают его):**
```bash
gsettings get org.gnome.system.proxy ignore-hosts
gsettings set org.gnome.system.proxy ignore-hosts \
  "['localhost', '127.0.0.0/8', '::1', '.ts.net', '100.64.0.0/10']"
```

**c) Внутри самого VPN-клиента** — то, что у нас на маке было `skip-proxy`. Если у клиента есть свой список исключений прокси/«skip-proxy»/«bypass domains» — добавь **`*.ts.net`** и **`100.64.0.0/10`** туда: как выяснилось, клиент **перетирает системные настройки своими**, и правка в ОС может не сработать.

**d) Браузер напрямую** (если ничего не помогает): Chromium-based можно запустить с
```bash
chromium --proxy-bypass-list="*.ts.net;100.64.0.0/10"
```

### 3.5. Красивые имена (опционально)
На каждом узле с веб-мордой:
```bash
sudo tailscale serve --bg <порт>      # напр. 8787
tailscale serve status
```
→ `https://<node>.<tailnet>.ts.net` без порта, валидный сертификат. Требует **HTTPS Certificates** в админке tailnet.

---

## 4. Чек-лист проверки (гони после каждой правки)

```bash
# 1) туннель жив
tailscale ping <peer>                       # pong ... via <endpoint>

# 2) маршрут правильный
ip route get <peer-ip>                      # dev tailscale0   (НЕ tun0/eth0)

# 3) РЕАЛЬНЫЙ сквозной TCP (не nc -z!)
(sleep 2) | nc -q 4 <peer-ip> 22 | head -1  # SSH-2.0-...  ← пусто = всё ещё сломано

# 4) сервис
curl -sS --noproxy '*' -o /dev/null -w '%{http_code}\n' http://<peer-ip>:<port>/

# 5) браузерный путь (прокси)
curl -sS -o /dev/null -w '%{http_code}\n' https://<node>.<tailnet>.ts.net/   # с системным прокси

# 6) РЕГРЕСС: обычный интернет всё ещё через VPN
curl -sS https://ifconfig.me                # должен показать IP VPN-сервера
ip route get 1.1.1.1                        # dev tun0 (VPN)
```

---

## 5. Грабли, на которых мы уже постояли (не наступай)

1. **`nc -z` врёт.** TUN VPN-а принимает TCP локально → «succeeded» на любом порту. Проверяй SSH-баннером/реальным ответом.
2. **`tailscale ping` работает ≠ всё хорошо.** Он не использует таблицу маршрутов ОС. Он доказывает лишь, что туннель жив.
3. **«Bypass reserved IPs» у VPN-клиента — враг.** Он уводит `100.64.0.0/10` на **физический шлюз**, который CGNAT не маршрутизирует. Для LAN правильно, для Tailscale — смертельно.
4. **Починка маршрута НЕ чинит браузер.** Это разные слои. Браузер идёт через системный прокси → нужен отдельный bypass (`skip-proxy` / `ignore-hosts`).
5. **Правила прокси-движка (`DIRECT`-rules) ≠ bypass прокси.** `DOMAIN-SUFFIX,ts.net,DIRECT` не заставит браузер обойти прокси.
6. **Имена без точек ведут себя иначе.** На macOS `ExcludeSimpleHostnames=1` пропускает `hostname` мимо прокси, а `hostname.tailnet.ts.net` — нет. Отсюда «по короткому имени работает, по полному — нет».
7. **Правки слетают при переподключении VPN.** Без сторожа (systemd timer / LaunchDaemon) починка живёт до первого реконнекта.
8. **Номер интерфейса меняется** (`utun12` сегодня ≠ завтра). Скрипт должен находить интерфейс Tailscale **динамически**.
9. **Конфиг VPN-клиента может быть бинарным** (у Shadowrocket — plist-блобы в sqlite). Не пытайся править снаружи, только через его UI/конфиг-файл.
10. **Не выключай глобальный режим VPN «чтобы заработало»** — цель в том, чтобы работали **оба**: tailnet мимо VPN, весь остальной трафик — в VPN.

---

## 6. Что именно менялось у нас (сводка для примера)

| Что | Было | Стало |
|---|---|---|
| Маршрут `100.64.0.0/10` | `→ 192.168.2.1 (en0)` от VPN-клиента | `→ utun12 (Tailscale)`, немасштабированный, держится демоном |
| Персистентность | нет | LaunchDaemon, проверка раз в 10с, авто-поиск utun |
| `skip-proxy` (VPN) | без `ts.net` | `..., *.ts.net, 100.64.0.0/10` |
| Системный ExceptionsList | без `ts.net` | `*.ts.net`, `100.64.0.0/10` |
| Сервер (веб-морда) | http на `:8787` | + `tailscale serve --bg 8787` → `https://<node>.ts.net` |
| Порты в игре | — | `100.64.0.0/10` (tailnet), `100.100.100.100` (MagicDNS), `41641/udp` (WireGuard), `3389` (RDP), `8787` (веб), `443` (serve), `1082` (HTTP-прокси VPN) |
