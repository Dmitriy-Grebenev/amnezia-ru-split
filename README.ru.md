# amnezia-ru-split

[![CI](https://github.com/Dmitriy-Grebenev/amnezia-ru-split/actions/workflows/ci.yml/badge.svg)](https://github.com/Dmitriy-Grebenev/amnezia-ru-split/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

**Российские IPv4-подсети идут напрямую, минуя AmneziaWG VPN на Linux и
Windows.** Остальной трафик — через VPN.

[English version](README.md)

## Зачем

Встроенный site split-tunneling Amnezia на Linux иногда ломается с ошибкой:

```
LinuxRouteMonitor : No default gateway available, skipping exclusion route
```

После этого kill-switch (`blockAll`) блокирует прямой трафик, и исключённые
сайты перестают открываться. Этот проект применяет исключения сам:

- добавляет более конкретные маршруты российских подсетей через физический шлюз;
- разрешает эти подсети в фаерволе Amnezia;
- поддерживает всё это небольшим systemd-таймером (идемпотентно).

Конфиг Amnezia и VPN-ключи **не трогаются**.

## Поддержка платформ

| Платформа | Статус |
| --- | --- |
| Linux (systemd + nftables + AmneziaWG, интерфейс `amn0`) | ✅ |
| Windows 10/11 (PowerShell 5.1 + WFP + AmneziaWG) | ✅ — см. [`windows/README.md`](windows/README.md) |
| Android | ⏳ позже |

## Как работает

1. `ip route replace <cidr> via <физический-шлюз>` для каждой российской
   IPv4-подсети. Эти маршруты конкретнее VPN-маршрутов `0.0.0.0/1` /
   `128.0.0.0/1`, поэтому RU-трафик уходит напрямую.
2. nft-set `ru_direct` и правило `accept` в цепочке Amnezia `*allowNets`,
   чтобы kill-switch не резал прямой трафик.
3. Таймер `amnezia-ru-direct.timer` раз в 15 секунд переприменяет оба пункта
   после переподключения или перезагрузки. Если всё уже на месте — сразу выходит.
4. Если DNS-менеджер Amnezia недоступен и DNS сломан (kill-switch пропускает
   только DNS VPN), helper прописывает в `/etc/resolv.conf` серверы
   `1.1.1.1`/`1.0.0.1`. Бэкап сохраняется в
   `/etc/resolv.conf.amnezia-ru-split.bak`.

На Windows то же самое реализовано иначе: маршруты добавляются с метрикой
исключений Amnezia (`24178` / `0x5E72`, протокол `NetMgmt`), kill-switch
обходится разрешениями в отдельном WFP-слее с максимальным весом (правил
Windows Firewall недостаточно), DNS переключается на `1.1.1.1`/`1.0.0.1`
только если он сломан, а задача планировщика от `SYSTEM` переприменяет всё
каждые 15 секунд. Подробности — в [`windows/README.md`](windows/README.md).

## Требования

- Linux с **systemd** и **nftables** либо Windows 10/11 с Windows PowerShell 5.1;
- AmneziaVPN, подключённый по **AmneziaWG** (интерфейс `amn0` на Linux,
  адаптер `AmneziaVPN`/Wintun на Windows);
- права администратора / root.

OpenVPN / обычный WireGuard используют другие имена интерфейсов и адаптеров —
установщик из коробки их не определяет.

## Установка

```bash
git clone https://github.com/Dmitriy-Grebenev/amnezia-ru-split.git
cd amnezia-ru-split
sudo ./install.sh
```

Если `data/ru_cidrs.txt` отсутствует, установщик скачает актуальный список.

### Windows

В **запущенной от администратора** PowerShell:

```powershell
git clone https://github.com/Dmitriy-Grebenev/amnezia-ru-split.git
cd amnezia-ru-split
powershell -ExecutionPolicy Bypass -File .\windows\install.ps1
```

Установщик копирует скрипты в Program Files, сохраняет список и состояние в
ProgramData, регистрирует задачу `AmneziaRuSplit` (от SYSTEM, при старте),
копирует GUI и создаёт ярлык в меню «Пуск».

## Как пользоваться

Для пользователя всё сводится к четырём шагам, причём первые два нужны каждый раз:

1. Один раз установить проект (см. выше).
2. Открыть AmneziaVPN и подключиться к серверу.
3. Подождать около 15 секунд — фоновая задача сама добавит маршруты и WFP-разрешения. Российские сайты пойдут напрямую, остальное — через VPN.
4. Больше ничего делать не нужно. GUI (ниже) опционален: он показывает состояние и позволяет включить/отключить разделение вручную.

**Не включай** встроенный переключатель раздельного туннелирования в AmneziaVPN: адреса там показаны для наглядности, но Amnezia не выдерживает тысячи исключений и зависает. Применением занимается наша задача.

### Графический интерфейс Windows

Открой **Amnezia RU Split** в меню «Пуск» (или запусти
`%ProgramFiles%\amnezia-ru-split\AmneziaRuSplit.GUI.cmd`). Окно показывает
текущее состояние VPN, маршрутов и WFP-фильтров и имеет одну кнопку:

- **Включить разделение** — применить маршруты, WFP-разрешения и DNS-fallback;
- **Отключить разделение** — удалить всё, что добавил инструмент.

GUI запрашивает права администратора (UAC), выполняет работу в фоне и пишет
процесс в окно лога. Закрытие окна сворачивает его в область уведомлений; меню
в трее позволяет открыть окно, включить/отключить разделение и выйти.
**Ctrl+Alt+R** переключает разделение из любого приложения.

Установщик также записывает список CIDR в настройки AmneziaVPN, поэтому
адреса **видны** в *Настройки → Раздельное туннелирование*. Встроенный
переключатель Amnezia при этом принудительно выключен; прежние настройки
сохраняются в бэкап и восстанавливаются при удалении.

### Графический интерфейс Linux

`sudo ./install.sh` устанавливает `amnezia-ru-split-gui` в `/usr/local/bin`
и добавляет **Amnezia RU Split** в меню приложений. Это небольшое окно на
Tkinter с одной кнопкой-переключателем и живым логом; привилегированные
команды выполняются через `pkexec`.

```bash
amnezia-ru-split-gui
```

Для GUI нужны `python3` с `tkinter` (`sudo pacman -S tk` на Arch/Manjaro,
`sudo apt install python3-tk` на Debian/Ubuntu) и Polkit (`pkexec`).
Systemd-таймер работает и без GUI.

Для глобальной горячей клавиши назначь в настройках рабочего стола команду:

```bash
amnezia-ru-split-gui --toggle
```

`amnezia-ru-split-gui --status` печатает состояние без открытия окна.

### Проверка

```bash
ip route get 5.255.255.242   # ya.ru -> via <шлюз> (напрямую), не amn0
ip route get 1.1.1.1         #       -> dev amn0 (через VPN)
curl -s ifconfig.me          # IP выхода VPN
```

На Windows:

```powershell
powershell -ExecutionPolicy Bypass -File .\windows\install.ps1 -Verify
Find-NetRoute -RemoteIPAddress 5.255.255.242 | Select-Object -First 1
Find-NetRoute -RemoteIPAddress 1.1.1.1       | Select-Object -First 1
```

## Обновление списка подсетей

```bash
./tools/update-ru-cidrs.sh
sudo ./install.sh
```

На Windows запусти те же скрипты из git bash/WSL и повтори
`windows\install.ps1`.

## Удаление

```bash
sudo ./install.sh --uninstall
```

Уже добавленные маршруты исчезнут после переподключения/перезагрузки.

На Windows:

```powershell
powershell -ExecutionPolicy Bypass -File .\windows\install.ps1 -Uninstall
```

## Ограничения

- **Разделение клиентское.** В WireGuard/AmneziaWG маршрутизацию решает клиент
  через `AllowedIPs`; сервер не может заставить клиента обходить туннель.
  Ставить нужно на каждое устройство.
- **Исключения по IP, а не по домену.** `.ru`/`.рф`-сайты на российском
  хостинге идут напрямую; `.ru`-сайт на зарубежном CDN — через VPN;
  иностранный сайт на российском хостинге — напрямую. Так же работает и
  встроенный split у Amnezia.
- Firewall-часть ищет цепочку `*allowNets` в таблице `ip filter`. Если будущая
  версия Amnezia переименует её, маршруты продолжат работать, но прямой трафик
  снова может блокироваться — тогда обнови шаблон имени в
  `scripts/amnezia-ru-direct.sh`. На Windows kill-switch обходится установкой
  permit-фильтров в собственный WFP-слой Amnezia; если будущая версия Amnezia
  переименует его, обнови `FindAmneziaSubLayer` в
  `windows/AmneziaRuSplit.psm1`.
- Если Amnezia не может настроить DNS (например, не запущен `systemd-resolved`),
  Linux-helper может переписать `/etc/resolv.conf` на `1.1.1.1`/`1.0.0.1`.
  Бэкап сохраняется. Windows-helper меняет DNS-серверы физического адаптера и
  возвращает их при удалении.
- Список подсетей — только **IPv4**.

## Участие

Issues и PR приветствуются. Следующий шаг — поддержка Android.

## Лицензия

MIT — см. [LICENSE](LICENSE).
