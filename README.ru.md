# amnezia-ru-split

[![CI](https://github.com/Dmitriy-Grebenev/amnezia-ru-split/actions/workflows/ci.yml/badge.svg)](https://github.com/Dmitriy-Grebenev/amnezia-ru-split/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

**Российские IPv4-подсети идут напрямую, минуя AmneziaWG VPN на Linux.**
Остальной трафик — через VPN.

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
| Windows (AmneziaWG) | 🚧 планируется — см. [`windows/README.md`](windows/README.md) |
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

## Требования

- Linux с **systemd** и **nftables**;
- AmneziaVPN, подключённый по **AmneziaWG** (интерфейс `amn0`);
- root (`sudo`).

OpenVPN / обычный WireGuard используют другое имя интерфейса — установщик
из коробки их не поддерживает.

## Установка

```bash
git clone https://github.com/Dmitriy-Grebenev/amnezia-ru-split.git
cd amnezia-ru-split
sudo ./install.sh
```

Если `data/ru_cidrs.txt` отсутствует, установщик скачает актуальный список.

### Проверка

```bash
ip route get 5.255.255.242   # ya.ru -> via <шлюз> (напрямую), не amn0
ip route get 1.1.1.1         #       -> dev amn0 (через VPN)
curl -s ifconfig.me          # IP выхода VPN
```

## Обновление списка подсетей

```bash
./tools/update-ru-cidrs.sh
sudo ./install.sh
```

## Удаление

```bash
sudo ./install.sh --uninstall
```

Уже добавленные маршруты исчезнут после переподключения/перезагрузки.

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
  `scripts/amnezia-ru-direct.sh`.
- Если Amnezia не может настроить DNS (например, не запущен `systemd-resolved`),
  helper может переписать `/etc/resolv.conf` на `1.1.1.1`/`1.0.0.1`. Бэкап сохраняется.
- Список подсетей — только **IPv4**.

## Участие

Issues и PR приветствуются. Следующий шаг — поддержка Windows, см.
[`windows/README.md`](windows/README.md).

## Лицензия

MIT — см. [LICENSE](LICENSE).
