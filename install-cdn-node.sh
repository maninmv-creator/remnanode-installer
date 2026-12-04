#!/usr/bin/env bash
# Remnawave + Yandex / VK Cloud / Selectel CDN. Ubuntu 24.04 LTS.
# Site archives and mobile ASN lists: maninmv-creator/remnanode-installer.
# Optional scanner protection: Flecksis/rkn-guard (MIT), pinned release.
set -Eeuo pipefail
umask 077
INSTALLER_VERSION=1.2.3
PROVIDER=vk
# Retain existing state and service paths for Yandex/Selectel installations.
STATE=/var/lib/remna-tg-installer
CONFIG=$STATE/config.json
NODE_DIR=/opt/remnanode
BUNDLE=/opt/remnanode/cdn
VK_CDN_IPS_URL=https://api.lk.cdn.megafon.ru/cdn/public_ips_list
SITE_COMMIT=78f7c8b553eba74ef4ada83e5580d8838894675d
SITE_BASE=https://raw.githubusercontent.com/maninmv-creator/remnanode-installer/$SITE_COMMIT
MOBILE_SOURCE=https://raw.githubusercontent.com/maninmv-creator/remnanode-installer/b28753b1a4f0d33b31f42fb28d54bd8d5a8401cf/install-yandex-cdn.sh
MOBILE_SHA=8b86463403a787a52715911d0a2eaa98808c00bc6e5846dbaa482e27a165d9cc
RKN_VERSION=v4.0.1
RKN_SHA=0477e839af90f31976e20f290df9c02c5f1bea4a26acc0c4a6db8f6f0894d8b4
RKN_MANAGER=fce03d70d394f1fa262625e09f71f0f543ea43dd
ORIGIN= CDN= PANEL_IP= NGINX_FILE= TAG= SITE_URL= EMAIL=
NODE_PORT=2222
BACKEND_PORT=5447
VPN_PATH=/api/upload/chunk/
RKN_URLS=(
 https://raw.githubusercontent.com/shadow-netlab/traffic-guard-lists/refs/heads/main/public/government_networks.list
 https://raw.githubusercontent.com/shadow-netlab/traffic-guard-lists/refs/heads/main/public/antiscanner.list
 https://raw.githubusercontent.com/shadow-netlab/traffic-guard-lists/refs/heads/main/public/skipa.list
 https://raw.githubusercontent.com/C24Be/AS_Network_List/main/blacklists/blacklist.txt
 https://raw.githubusercontent.com/tread-lightly/CyberOK_Skipa_ips/main/lists/skipa_cidr.txt
)
provider_defaults() {
 case "$PROVIDER" in
  yandex) BACKEND_PORT=10085; VPN_PATH=/api/uploadFile/ ;;
  vk) BACKEND_PORT=5447; VPN_PATH=/api/upload/chunk/ ;;
  selectel) BACKEND_PORT=10085; VPN_PATH=/api/upload/chunk/ ;;
  *) die 'Поддерживаются только yandex, vk и selectel. Сохранённая установка другого CDN не изменена.' ;;
 esac
}
TTY_SAVED=
restore_tty() { if [[ -n $TTY_SAVED ]]; then stty "$TTY_SAVED" </dev/tty 2>/dev/null || true; fi; }
trap restore_tty EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
info() { printf '\n[+] %s\n' "$*"; }
die() { printf '\nОШИБКА: %s\n' "$*" >&2; exit 1; }
ask() { local _remna_reply; read -r -p "$2${3:+ [$3]}: " _remna_reply </dev/tty; printf -v "$1" '%s' "${_remna_reply:-${3:-}}"; }
confirm() { local answer; read -r -p "$1 [да/НЕТ]: " answer </dev/tty; [[ ${answer,,} =~ ^(y|yes|да)$ ]]; }
choose_component() {
 local answer
 while true; do
  ask answer "$2 (да/нет)" да
  case "${answer,,}" in
   y|yes|да|д) printf -v "$1" '%s' 1; return ;;
   n|no|нет|н) printf -v "$1" '%s' 0; return ;;
   *) printf 'Ответьте да или нет.\n' ;;
  esac
 done
}
backup() { [[ ! -e $1 ]] || cp -a -- "$1" "$1.bak.$(date -u +%Y%m%dT%H%M%S).$$"; }
download() { curl --disable -fLsS --retry 2 --connect-timeout 10 --max-time 120 --proto '=https' --proto-redir '=https' "$1" -o "$2"; }
trap 'printf "\nСбой в строке %s. Выполненные шаги сохранены; повторный запуск — через меню.\n" "$LINENO" >&2' ERR

load_config() {
 [[ ! -f $CONFIG ]] || eval "$(python3 - "$CONFIG" <<'PY'
import json,shlex,sys
d=json.load(open(sys.argv[1]))
for k in ('ORIGIN','CDN','PANEL_IP','NODE_PORT','BACKEND_PORT','VPN_PATH','NGINX_FILE','TAG','SITE_URL','EMAIL','PROVIDER'):
 if k in d: print(k+'='+shlex.quote(str(d[k])))
PY
)"
 case "$PROVIDER" in yandex|vk|selectel) ;; *) die 'Сохранённый CDN больше не поддерживается; существующая нода не изменена.' ;; esac
}
save_config() {
 export ORIGIN CDN PANEL_IP NODE_PORT BACKEND_PORT VPN_PATH NGINX_FILE TAG SITE_URL EMAIL PROVIDER
 python3 - "$CONFIG" <<'PY'
import os,json,pathlib,sys
p=pathlib.Path(sys.argv[1]);p.parent.mkdir(parents=True,exist_ok=True,mode=0o700)
keys=('ORIGIN','CDN','PANEL_IP','NODE_PORT','BACKEND_PORT','VPN_PATH','NGINX_FILE','TAG','SITE_URL','EMAIL','PROVIDER')
t=p.with_suffix('.tmp');t.write_text(json.dumps({k:os.environ[k] for k in keys},indent=2));t.chmod(0o600);t.replace(p)
PY
}
validate_settings() {
 export ORIGIN CDN PANEL_IP NODE_PORT BACKEND_PORT VPN_PATH TAG PROVIDER
 python3 - <<'PY'
import os,re,ipaddress
for k in ('ORIGIN','CDN'):
 v=os.environ[k]
 if len(v)>253 or not re.fullmatch(r'(?=.{1,253}$)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}',v):raise SystemExit('Некорректный домен: '+k)
if os.environ['ORIGIN']==os.environ['CDN']:raise SystemExit('Нужны разные домены источника и CDN.')
ip=ipaddress.ip_address(os.environ['PANEL_IP'])
if ip.version!=4 or not ip.is_global:raise SystemExit('Нужен публичный IPv4 панели.')
ports=[int(os.environ[k]) for k in ('NODE_PORT','BACKEND_PORT')]
if any(p<1024 or p>65535 or p in (80,443) for p in ports) or ports[0]==ports[1]:raise SystemExit('Некорректные порты.')
if not re.fullmatch(r'/[A-Za-z0-9_/-]+/',os.environ['VPN_PATH']):raise SystemExit('Путь должен начинаться и заканчиваться /, например /content/media/.')
if not re.fullmatch(r'[A-Za-z0-9_-]{3,70}',os.environ['TAG']):raise SystemExit('Некорректный TAG.')
PY
}
settings() {
 ask ORIGIN 'Домен источника (A на IPv4 этого VPS)' "$ORIGIN"; ORIGIN=${ORIGIN,,}
 ask CDN 'Ваш клиентский домен CDN' "$CDN"; CDN=${CDN,,}
 ask PANEL_IP 'Публичный IPv4 панели Remnawave' "$PANEL_IP"
 ask NODE_PORT 'Управляющий порт ноды' "$NODE_PORT"
 ask BACKEND_PORT 'Локальный порт Xray' "$BACKEND_PORT"
 ask VPN_PATH 'Путь XHTTP' "$VPN_PATH"
 TAG=${TAG:-${PROVIDER^^}_XHTTP_$(printf '%s' "$ORIGIN" | tr '.-' '__')}
 validate_settings || return $?
 save_config
}
packages() {
 export DEBIAN_FRONTEND=noninteractive
 apt-get update -qq
 apt-get install -y -qq ca-certificates curl python3 iproute2 openssl util-linux
}

generate_bundle() {
 export ORIGIN CDN PANEL_IP NODE_PORT BACKEND_PORT VPN_PATH TAG PROVIDER
 python3 - "$1" <<'PY'
import os,json,pathlib,copy,sys
p=pathlib.Path(sys.argv[1]);p.mkdir(parents=True,exist_ok=True)
d={k:os.environ[k] for k in ('ORIGIN','CDN','PANEL_IP','NODE_PORT','BACKEND_PORT','VPN_PATH','TAG')}
extra={'xmux':{'cMaxReuseTimes':1000,'maxConcurrency':'16-32','maxConnections':0,'hKeepAlivePeriod':20,'hMaxRequestTimes':'600-900','hMaxReusableSecs':'1800-3000'},'seqKey':'offset','seqPlacement':'query','sessionIDKey':'sid','sessionIDPlacement':'query','uplinkDataKey':'X-Playback-Token','uplinkHTTPMethod':'GET','uplinkDataPlacement':'header','xPaddingKey':'q','xPaddingBytes':'48-256','xPaddingMethod':'tokenish','xPaddingObfsMode':True,'xPaddingPlacement':'query','noSSEHeader':False}
if os.environ['PROVIDER']=='vk':
 extra={'xmux':copy.deepcopy(extra['xmux']),'uplinkHTTPMethod':'GET','uplinkDataPlacement':'header','uplinkDataKey':'X-Payload','scMaxEachPostBytes':4096,'noSSEHeader':True}
if os.environ['PROVIDER']=='selectel':extra['scMaxEachPostBytes']=4096
xs={'mode':'packet-up','path':d['VPN_PATH'],'extra':copy.deepcopy(extra)}
profile={'log':{'loglevel':'warning'},'inbounds':[{'tag':d['TAG'],'listen':'127.0.0.1','port':int(d['BACKEND_PORT']),'protocol':'vless','settings':{'clients':[],'decryption':'none'},'sniffing':{'enabled':True,'destOverride':['http','tls'],'routeOnly':True},'streamSettings':{'network':'xhttp','security':'none','xhttpSettings':xs}}],'outbounds':[{'tag':'DIRECT','protocol':'freedom'},{'tag':'BLOCK','protocol':'blackhole'}],'routing':{'domainStrategy':'AsIs','rules':[{'type':'field','ip':['0.0.0.0/8','10.0.0.0/8','100.64.0.0/10','127.0.0.0/8','169.254.0.0/16','172.16.0.0/12','192.168.0.0/16','224.0.0.0/4','::/128','::1/128','fc00::/7','fe80::/10','ff00::/8'],'outboundTag':'BLOCK'},{'type':'field','protocol':['bittorrent'],'outboundTag':'BLOCK'}]}}
host_extra=copy.deepcopy(extra);host_extra['path']=d['VPN_PATH']
stream=copy.deepcopy(profile['inbounds'][0]['streamSettings']);stream['security']='tls';stream['tlsSettings']={'serverName':d['CDN'],'allowInsecure':False,'alpn':['h2','http/1.1']};stream['xhttpSettings']['host']=d['CDN']
client={'remarks':'Xray JSON RU obhod','log':{'loglevel':'warning'},'inbounds':[{'tag':'socks','listen':'127.0.0.1','port':10808,'protocol':'socks','settings':{'auth':'noauth','udp':True}}],'outbounds':[{'tag':'proxy','protocol':'vless','settings':{'vnext':[{'address':d['CDN'],'port':443,'users':[{'id':'REPLACE_WITH_USER_VLESS_UUID','encryption':'none'}]}]},'streamSettings':stream},{'tag':'direct','protocol':'freedom'},{'tag':'block','protocol':'blackhole'}]}
client['routing']={'domainStrategy':'IPIfNonMatch','rules':[
 {'type':'field','domain':['domain:ru','domain:su','domain:xn--p1ai'],'outboundTag':'direct'},
 {'type':'field','ip':['geoip:ru'],'outboundTag':'direct'}]}
for name,obj in [('xray-profile.json',profile),('xhttp-host-extra.json',host_extra),('xray-json-ru-obhod.json',client)]:
 (p/name).write_text(json.dumps(obj,ensure_ascii=False,indent=2)+'\n')
host=f"""ПРОФИЛЬ: отдельный профиль {os.environ['PROVIDER'].upper()} CDN, inbound {d['TAG']}
Address: {d['CDN']}
Port: 443
Security Layer: TLS
SNI: {d['CDN']}
Host: {d['CDN']}
Path: {d['VPN_PATH']}
ALPN: h2,http/1.1
Fingerprint: chrome
Flow: пусто (не Vision)
Нода: выбрать эту ноду в Опции → Ноды.
XHTTP Extra: вставить весь xhttp-host-extra.json и сохранить редактор, затем карточку Host.
"""
cdn_steps=f"""2. НАСТРОЙКА VK CLOUD CDN
В VK Cloud создайте CDN-ресурс с персональным доменом {d['CDN']}.
Доступ конечных пользователей: включён. Источник: {d['ORIGIN']}, протокол HTTP,
порт 80. Изменение Host: пересылать; источник принимает оба имени.
В DNS создайте CNAME {d['CDN']} на выданное VK имя cl-….service.cdn.msk.vkcs.cloud.
Копируйте точное значение из карточки своего ресурса, без https:// и без /.
Не направляйте A-запись {d['ORIGIN']} на CDN: она остаётся на IPv4 VPS.
Включите Let's Encrypt для клиентского домена и дождитесь выдачи сертификата.
Сертификат HTTPS самого источника установщик выпускает и продлевает отдельно.
Отключите кеш CDN и браузера для VPN, очистите старый кеш после изменения origin.
Разрешите методы GET и HEAD; сохраните query string и заголовок X-Payload.
Отключите challenge/CAPTCHA и преобразование запросов на {d['VPN_PATH']}.
Не включайте перенаправление HTTP → HTTPS на origin: VK обращается к нему по HTTP.
Сайт-заглушка и XHTTP доступны на origin:80, прямой HTTPS сайта тоже работает.
Мобильный фильтр использует настоящий IP посетителя из X-Forwarded-For;
доверие выдаётся только полному официальному списку узлов VK CDN.
Список узлов обновляется ежедневно, при ошибке сохраняется прежний.
Справка VK Cloud и официальный список адресов:
https://github.com/vk-cs/docs-public/blob/master/docs/ru/networks/cdn/faq/faq.md
https://api.lk.cdn.megafon.ru/cdn/public_ips_list
"""
if os.environ['PROVIDER']=='selectel':
 cdn_steps=f"""2. НАСТРОЙКА SELECTEL CDN
Продукты → CDN → Создать ресурс → Статика. Адрес источника {d['ORIGIN']}.
Вкладка Источник: HTTPS, Hostname и имя SNI {d['ORIGIN']}, проверка сертификата включена.
В DNS создайте CNAME {d['CDN']} на выданное имя *.selcdn.net.
Дождитесь ACTIVE и добавьте {d['CDN']} на вкладке «Основное» как персональный домен.

Сертификат для {d['CDN']} в Selectel нужно выпустить и затем привязать к ресурсу.
Штатный вариант: Продукты → CDN → Сертификаты для CDN-ресурсов →
«Выпустить SSL-сертификат». Выберите ресурс и нажмите «Выпустить».
Для штатного выпуска используйте проверку, которую предлагает Selectel.

Вариант со своим сертификатом: установщик предложит найти действующий сертификат
и соответствующий приватный ключ либо выпустить новый через DNS-01.
Этот шаг можно вызвать отдельно: bash install-cdn-node.sh --selectel-cert
При новом выпуске актуальный TXT выводится в терминале. Скрипт покажет полное имя
_acme-challenge.{d['CDN']} и короткий хост для указанной вами DNS-зоны.
Он дождётся этого значения на 1.1.1.1 и 8.8.8.8 до продолжения Certbot.
Значение заявки: /opt/domen-cert-dns/{d['CDN']}/validation
Журнал: /opt/domen-cert-dns/{d['CDN']}/issue.log
При повторной установке выберите существующий сертификат, чтобы не создавать
новую заявку. Старый TXT не заменяет проверку новой заявки и не используется повторно.
Можно также пропустить локальный выпуск, если сертификат обслуживает Selectel.
Загрузите fullchain.pem и privkey.pem для {d['CDN']} через «Загрузить собственный
сертификат» в Selectel. При ручном DNS-01 запланируйте повторный выпуск
и загрузку обновлённого сертификата до истечения срока.

После любого из двух вариантов откройте карточку ресурса → «Сертификаты».
Включите «Раздача по HTTPS через CNAME» (в интерфейсе также может называться
«Раздача по HTTPS через персональный домен»), выберите сертификат и примените.
Дождитесь ACTIVE и проверьте https://{d['CDN']}/ перед продолжением установки.
Для XHTTP отключите кеш на {d['VPN_PATH']}, сохраните query string и заголовки XHTTP.
Проверьте HTTPS источника и клиентского имени. Скрипт проверит цепочку
X-Forwarded-For и устойчивость к подмене заголовков. X-Real-IP от посетителя
может сохраняться CDN без изменения, поэтому доверять ему без проверки нельзя.
https://docs.selectel.ru/cdn/quickstart/
https://docs.selectel.ru/cdn/resources/tls-ssl-certificates/
"""
elif os.environ['PROVIDER']=='yandex':
 cdn_steps=f"""2. НАСТРОЙКА YANDEX CLOUD CDN
Создайте группу источников с основным сервером {d['ORIGIN']}:443.
В Certificate Manager выпустите сертификат для {d['CDN']} и подтвердите DNS.
Создайте CDN-ресурс с этой группой, HTTPS к источнику, Host и SNI {d['ORIGIN']}.
Укажите {d['CDN']} и сертификат из Certificate Manager.
Создайте CNAME на выданный адрес *.topology.gslb.yccdn.ru.
Рекомендуется HTTPS к источнику. HTTP:80 также поддерживается без редиректа;
для HTTP укажите порт 80 в группе источников. Протокол и порт должны совпадать.
Для XHTTP отключите кеш на {d['VPN_PATH']}, сохраните query string и заголовки XHTTP.
Проверьте HTTPS источника и клиентского домена.
Фильтр доверяет только официальным IPv4 Yandex CDN и проверяет адрес посредника.
Адреса CDN обновляются ежедневно; при ошибке остаётся предыдущий рабочий список.
https://tech.cdn.yandex.net/prefixes/yc.json
https://yandex.cloud/ru/docs/cdn/
"""
text=f"""REMNAWAVE + {os.environ["PROVIDER"].upper()} CDN — ПОЛНАЯ ИНСТРУКЦИЯ

1. DNS И НОДА В REMNAWAVE
Создайте A-запись {d['ORIGIN']} на публичный IPv4 этого VPS. Источник должен
указывать прямо на VPS, а клиентский домен CDN должен быть другим.
В Remnawave: Ноды → создать ноду. Название произвольное, адрес {d['ORIGIN']},
Node Port {d['NODE_PORT']}. Скопируйте SECRET_KEY из Compose именно этой ноды.
На VPS установщик запрашивает этот ключ скрыто. Не публикуйте Compose или node.env.
Управляющий порт доступен только адресу панели {d['PANEL_IP']}.

{cdn_steps}
3. МОБИЛЬНЫЙ ФИЛЬТР
Этот шаг выполняется только при выборе «Установить мобильный фильтр — да».
После настройки CDN вернитесь в установщик и нажмите Enter.
Скрипт проверяет подмену X-Forwarded-For и определяет текущие egress-IP CDN.
Доверие к XFF выдаётся только этим проверенным IP, а не всему интернету.
Для {d['VPN_PATH']} разрешены только адреса из списка операторов;
остальные получают HTTP 403. Сайт и assets остаются общедоступными.
ASN-списки определяют провайдера, а не факт подключения по Wi-Fi.
Диапазоны могут включать домашний интернет; IPv6 не входит в мобильный список.
Списки обновляются ежедневно. Свои исключения сетей: /etc/mobile-filter/custom-ips.conf;
свои ASN: /etc/mobile-filter/custom-asns.conf. Обновление:
sudo /usr/local/bin/update-remna-mobile-ranges
После смены узлов CDN выполните --verify-cdn для проверки и обновления доверия.
Для VK полный официальный список обновляет remna-vk-cdn-update.timer ежедневно
в 01:30 по времени сервера; ручная команда: sudo update-remna-vk-cdn-ips.
Не добавляйте 0.0.0.0/0 в доверенные прокси.

4. ПРОФИЛЬ В REMNAWAVE
Профили конфигурации → создать отдельный профиль, например {os.environ['PROVIDER'].upper()} CDN RU obhod.
Вставьте ВЕСЬ файл xray-profile.json, сохраните после проверки Xray config is valid.
Это серверный профиль; clients пустой — пользователей добавляет панель.
Ноды → ваша нода → Конфигурация ядра → этот профиль, inbound {d['TAG']} → сохранить.
Дождитесь состояния Подключена. На VPS должен появиться 127.0.0.1:{d['BACKEND_PORT']}:
ss -lntp | grep ':{d['BACKEND_PORT']}'
Не ставьте несуществующий локальный адрес и не открывайте этот порт в интернет.

5. СКВАД И ПОЛЬЗОВАТЕЛИ
Внутренние сквады → нужный сквад → включить inbound {d['TAG']} → сохранить.
Убедитесь, что активный тестовый пользователь входит в этот сквад.
Без привязки сквада нода может быть онлайн, но клиент не авторизуется.

6. ХОСТ В REMNAWAVE
Подписка → Хосты → создать. Выбрать профиль и inbound из пункта 4.
{host}
Серверный порт {d['BACKEND_PORT']} и путь относятся к локальному Xray;
публичный клиентский порт ВСЕГДА 443, без 2222 и {d['BACKEND_PORT']}.

7. XRAY JSON RU obhod
xray-json-ru-obhod.json — пример отдельного КЛИЕНТСКОГО конфига Xray,
не серверный профиль и не шаблон подписок Remnawave.
Замените REPLACE_WITH_USER_VLESS_UUID на VLESS UUID своего активного пользователя.
В примере зоны .ru, .su, .рф и IP из geoip:ru идут напрямую, остальной трафик через VPN.
Для geoip:ru нужен geoip.dat с этим набором на устройстве клиента.
Для обычного использования импортируйте подписку из панели — UUID подставит панель.
Не копируйте этот файл в серверный Config Profile и не публикуйте реальный UUID.

8. ПРОВЕРКА И ДИАГНОСТИКА
Обновите подписку в VPN-приложении. Для проверки VPN выключите Wi-Fi и используйте
мобильный интернет. С домашнего/серверного IP HTTP 403 на VPN-маршруте ожидаем.
HTTP 400 на пустой GET к XHTTP без сессии тоже нормален; он не доказывает работу VPN.
Нужен реальный запрос через VPN-клиент. Сайт / при этом должен возвращать 200.
502 origin_unreachable — проверить источник, {'HTTP:80' if os.environ['PROVIDER']=='vk' else 'HTTPS:443'} и запущенный nginx.
502 на VPN-маршруте — проверить локальный Xray и применённый профиль.
403 только через CDN — выполнить --verify-cdn и проверить реальные IP посетителя.
Нода offline — проверить SECRET_KEY, адрес панели, порт {d['NODE_PORT']} и firewall.
Команды:
  nginx -t
  systemctl status nginx --no-pager
  docker logs --tail 50 remnanode
  ss -lntp
  journalctl -u remna-mobile-update.service -n 50 --no-pager
  rkn-guard firewall-status
  rkn
  journalctl -u rkn-guard-update.service -n 50 --no-pager

9. RKN-GUARD
Это отдельная фильтрация прямых входящих соединений по спискам IPv4/IPv6.
За CDN firewall видит IP узла CDN, а не IP посетителя.
Правила RKN не заменяют мобильный фильтр Nginx и не гарантируют защиту от блокировок.
Исключения: текущий SSH-клиент, панель на управляющем порту и узлы CDN:{'80 и 443' if os.environ['PROVIDER']=='yandex' else (80 if os.environ['PROVIDER']=='vk' else 443)}.
После смены CDN обновите доверенные IP через --verify-cdn и исключения rkn-guard при необходимости.
Rkn-guard устанавливается только при ответе да на соответствующий вопрос.
Меню управления — sudo rkn. Резервные копии — /var/lib/remna-tg-installer/backups.
Ежедневное обновление в 03:00 по Барнаулу (23:00 МСК): rkn-guard-update.timer.
Команда обновления явно сохраняет выбранные URL списков.

10. СЕРТИФИКАТЫ И ПОВТОРНЫЙ ЗАПУСК
Сертификат источника продлевает certbot.timer через webroot, с reload Nginx.
Клиентский сертификат {d['CDN']} выдаёт или обслуживает выбранный CDN.
Установщик не меняет базу и учётные данные панели Remnawave.
Повторная установка ноды не перезаписывает существующий Compose.
Для другого домена используйте отдельный сервер либо отдельную конфигурацию.
"""
(p/'HOST.txt').write_text(host);(p/'NEXT-STEPS.txt').write_text(text)
print('Созданы: xray-profile.json, xhttp-host-extra.json, xray-json-ru-obhod.json, HOST.txt, NEXT-STEPS.txt')
PY
}

choose_site() {
 printf '\nСайт-заглушка для CDN:\n'
 printf '%s\n' \
  '  0) Простая страница ok' \
  '  1) Радио — КВН от дяди Миши, как на slon1 (по умолчанию)' \
  '  2) Игра «Курятник»' \
  '  3) Клипотека' \
  '  4) Радио — оригинальный шаблон' \
  '  r) Случайный шаблон' \
  '  u) Свой ZIP по ссылке'
 local choice
 local archives=(radio.zip eggs.zip tube.zip radio-original.zip)
 while true; do
  ask choice 'Выбор' 1
  case "${choice,,}" in
   0) SITE_URL=''; break ;;
   1|2|3|4) SITE_URL=$SITE_BASE/${archives[choice-1]}; break ;;
   r) SITE_URL=$SITE_BASE/${archives[RANDOM % ${#archives[@]}]}; break ;;
   u)
    ask SITE_URL 'Прямая ссылка на ZIP (https://…)' ''
    [[ $SITE_URL == https://?* ]] || { printf 'Нужна HTTPS-ссылка.\n'; continue; }
    break ;;
   *) printf 'Выберите 0–4, r или u.\n' ;;
  esac
 done
 save_config
}
deploy_site() {
 local staging; staging=$(mktemp -d "$STATE/site.XXXXXX")
 if [[ -n $SITE_URL ]]; then download "$SITE_URL" "$staging/site.zip"; fi
 python3 - "$staging" "/var/www/remna-tg-$ORIGIN" <<'PY'
import pathlib,zipfile,shutil,stat,sys,time
t=pathlib.Path(sys.argv[1]);dest=pathlib.Path(sys.argv[2]);new=t/'html';new.mkdir()
if (t/'site.zip').exists():
 with zipfile.ZipFile(t/'site.zip') as z:
  if sum(i.file_size for i in z.infolist())>256*1024*1024:raise SystemExit('ZIP после распаковки больше 256 МБ.')
  for i in z.infolist():
   p=pathlib.PurePosixPath(i.filename.replace('\\','/'))
   if p.is_absolute() or '..' in p.parts or ':' in str(p) or stat.S_ISLNK(i.external_attr>>16):raise SystemExit('Небезопасный путь в ZIP.')
  unpack=t/'unpack';z.extractall(unpack)
  indexes=[p for p in unpack.rglob('*') if p.is_file() and p.name in ('index.html','index.htm') and '__MACOSX' not in p.parts]
  if not indexes:raise SystemExit('В архиве нет index.html или index.htm.')
  root=min(indexes,key=lambda p:(len(p.parts),str(p))).parent
  shutil.copytree(root,new,dirs_exist_ok=True,ignore=shutil.ignore_patterns('__MACOSX'))
else:(new/'index.html').write_text('ok\n')
for p in new.rglob('*'):p.chmod(0o755 if p.is_dir() else 0o644)
new.chmod(0o755)
# Staging is under /var/lib and /var/www can be another filesystem.
nextdir=dest.with_name(dest.name+'.new-'+str(time.time_ns()));shutil.copytree(new,nextdir)
if dest.exists():dest.rename(dest.with_name(dest.name+'.backup-'+str(time.time_ns())))
nextdir.rename(dest);shutil.rmtree(t)
PY
}

write_nginx() {
 export ORIGIN CDN BACKEND_PORT VPN_PATH NGINX_FILE PROVIDER
 python3 - <<'PY'
import os,pathlib
d=os.environ;origin=d['ORIGIN'];cdn=d['CDN'];path=d['VPN_PATH'];port=d['BACKEND_PORT']
s='''# Managed by install-cdn-node.sh
server {
 listen 80;
 server_name ORIGIN CDN;
 location ^~ /.well-known/acme-challenge/ { root /var/www/letsencrypt; }
 location / { return 301 https://ORIGIN$request_uri; }
}
server {
 listen 443 ssl http2;
 server_name ORIGIN CDN;
 ssl_certificate /etc/letsencrypt/live/ORIGIN/fullchain.pem;
 ssl_certificate_key /etc/letsencrypt/live/ORIGIN/privkey.pem;
 ssl_protocols TLSv1.2 TLSv1.3;
 server_tokens off;
 root /var/www/remna-tg-ORIGIN;
 index index.html index.htm;
 client_max_body_size 0;
 client_header_buffer_size 16k;
 large_client_header_buffers 8 64k;
 location ^~ VPN_PATH {
  proxy_pass http://127.0.0.1:BACKEND_PORT;
  proxy_http_version 1.1;
  proxy_set_header Host $host;
  proxy_set_header Connection "";
  proxy_set_header X-Forwarded-For $remote_addr;
  proxy_set_header X-Real-IP $remote_addr;
  proxy_set_header X-Forwarded-Proto https;
  proxy_buffering off;
  proxy_request_buffering off;
  proxy_cache off;
  gzip off;
  proxy_connect_timeout 10s;
  proxy_read_timeout 3600s;
  proxy_send_timeout 3600s;
  add_header Cache-Control "no-store" always;
  access_log off;
 }
 location ^~ /assets/ { try_files $uri =404; add_header Cache-Control "public, max-age=3600" always; }
 location / { try_files $uri $uri/ =404; add_header Cache-Control "no-cache" always; }
}
'''
if d['PROVIDER'] in ('vk','yandex'):
 # Serve the same site and protected XHTTP on HTTP origin and direct HTTPS.
 # HTTP upstreams must serve content directly, including Yandex HTTP origins.
 https=s[s.index('server {\n listen 443'):]
 shared=s[s.index(' server_tokens off;'):]
 s=('# Managed by install-cdn-node.sh\nserver {\n listen 80;\n server_name ORIGIN CDN;\n'
    ' location ^~ /.well-known/acme-challenge/ { root /var/www/letsencrypt; }\n'+shared+https)
for key,value in [('ORIGIN',origin),('CDN',cdn),('VPN_PATH',path),('BACKEND_PORT',port)]:s=s.replace(key,value)
pathlib.Path(d['NGINX_FILE']).write_text(s)
PY
 chmod 644 "$NGINX_FILE"
}
node_firewall() {
 export PANEL_IP NODE_PORT
 python3 - <<'PY'
import os,pathlib,json
p=pathlib.Path('/etc/remna-tg-node-guard.json');p.write_text(json.dumps({'panel':os.environ['PANEL_IP'],'port':int(os.environ['NODE_PORT'])}));p.chmod(0o600)
PY
 cat >/usr/local/sbin/remna-tg-node-guard <<'PY'
#!/usr/bin/env python3
import json,subprocess
d=json.load(open('/etc/remna-tg-node-guard.json'));p=str(d['port'])
for command,family in [('iptables','4'),('ip6tables','6')]:
 def run(args,check=True):return subprocess.run([command,'-w']+args,check=check,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
 run(['-N','REMNA_TG_NODE'],False);run(['-F','REMNA_TG_NODE'])
 if family=='4':run(['-A','REMNA_TG_NODE','-s',d['panel'],'-p','tcp','--dport',p,'-j','ACCEPT'])
 run(['-A','REMNA_TG_NODE','-p','tcp','--dport',p,'-j','DROP'])
 if run(['-C','INPUT','-j','REMNA_TG_NODE'],False).returncode:run(['-I','INPUT','1','-j','REMNA_TG_NODE'])
PY
 chmod 755 /usr/local/sbin/remna-tg-node-guard
 cat >/etc/systemd/system/remna-tg-node-guard.service <<'UNIT'
[Unit]
Description=Restrict Remnawave node API to its panel
After=network-pre.target
Before=docker.service
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/remna-tg-node-guard
RemainAfterExit=yes
[Install]
WantedBy=multi-user.target
UNIT
 systemctl daemon-reload
 systemctl enable --now remna-tg-node-guard.service
 /usr/local/sbin/remna-tg-node-guard
}
install_node() {
 if [[ -f $NODE_DIR/docker-compose.yml ]]; then
  [[ -f $CONFIG ]] || die 'Существующая нода обнаружена. Compose не перезаписан. Для фильтра используйте пункт 2.'
  info 'Обнаружена существующая нода. Compose и ключ не изменены; проверьте их соответствие инструкции.'
  generate_bundle "$BUNDLE"; return
 fi
 if [[ -n $(ss -H -ltn '( sport = :80 or sport = :443 )') ]]; then
  [[ -f $STATE/node-preparing && -n $NGINX_FILE && -f $NGINX_FILE ]] || die '80/443 заняты. Установка ноды рассчитана на чистый сервер.'
  info 'Продолжение незавершённой установки с сохранёнными параметрами.'
 fi
 settings
 [[ -z $(ss -H -ltn "( sport = :$NODE_PORT or sport = :$BACKEND_PORT )") ]] || die 'Выбранный порт занят.'
 local public_ip; public_ip=$(curl -4 -fsS --max-time 10 https://api.ipify.org)
 python3 - "$ORIGIN" "$public_ip" <<'PY'
import socket,sys
ips={r[4][0] for r in socket.getaddrinfo(sys.argv[1],443,socket.AF_INET)}
if ips!={sys.argv[2]}:raise SystemExit('A-запись источника должна указывать только на IPv4 этого VPS: '+sys.argv[2])
try:ipv6=socket.getaddrinfo(sys.argv[1],443,socket.AF_INET6)
except socket.gaierror:ipv6=[]
if ipv6:raise SystemExit('Уберите AAAA источника перед установкой этой IPv4-конфигурации.')
PY
 choose_site
 ask EMAIL "Email Let's Encrypt (пусто — без email)" ''
 [[ -z $EMAIL || $EMAIL =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]] || die 'Некорректный email.'
 local secret oldstty
 info "В Remnawave создайте ноду: $ORIGIN, Node Port $NODE_PORT. Скопируйте SECRET_KEY."
 oldstty=$(stty -g </dev/tty)
 TTY_SAVED=$oldstty
 printf 'SECRET_KEY (скрытый ввод): '
 stty -echo -icanon min 1 time 0 </dev/tty
 IFS= read -r secret </dev/tty || { stty "$oldstty" </dev/tty; die 'Ввод ключа прерван.'; }
 stty "$oldstty" </dev/tty; TTY_SAVED=; printf '\n'
 secret=${secret%$'\r'}
 [[ $secret =~ ^[A-Za-z0-9_./+=-]{40,}$ ]] || die 'Нужно только значение SECRET_KEY из панели.'
 apt-get install -y -qq nginx certbot iptables
 if ! command -v docker >/dev/null; then
  if dpkg -s docker-ce >/dev/null 2>&1; then die 'Проверьте установку Docker CE.'; fi
  apt-get install -y -qq docker.io docker-compose-v2
 fi
 if ! docker compose version >/dev/null 2>&1; then
  if dpkg -s docker-ce >/dev/null 2>&1; then apt-get install -y -qq docker-compose-plugin; else apt-get install -y -qq docker-compose-v2; fi
 fi
 systemctl enable --now docker
 NGINX_FILE=/etc/nginx/sites-available/remna-tg-$ORIGIN.conf
 if [[ -e $NGINX_FILE ]]; then
  [[ -f $STATE/node-preparing ]] || die 'Конфигурация Nginx уже существует.'
  backup "$NGINX_FILE"
 fi
 touch "$STATE/node-preparing"
 save_config
 install -d -m 755 /var/www/letsencrypt
 printf 'server { listen 80; server_name %s; location ^~ /.well-known/acme-challenge/ { root /var/www/letsencrypt; } location / { return 404; } }\n' "$ORIGIN" >"$NGINX_FILE"
 chmod 644 "$NGINX_FILE"
 [[ -L /etc/nginx/sites-enabled/$(basename "$NGINX_FILE") ]] || ln -s "$NGINX_FILE" /etc/nginx/sites-enabled/"$(basename "$NGINX_FILE")"
 nginx -t; systemctl enable --now nginx; systemctl reload nginx
 if command -v ufw >/dev/null && ufw status | grep -q '^Status: active'; then ufw allow 80/tcp; ufw allow 443/tcp; fi
 local acme=(--register-unsafely-without-email)
 [[ -z $EMAIL ]] || acme=(-m "$EMAIL")
 certbot certonly --webroot -w /var/www/letsencrypt -d "$ORIGIN" --non-interactive --agree-tos "${acme[@]}"
 deploy_site
 write_nginx; nginx -t; systemctl reload nginx
 install -d -m 700 "$NODE_DIR"
 printf 'NODE_PORT=%s\nSECRET_KEY=%s\n' "$NODE_PORT" "$secret" >"$NODE_DIR/node.env"
 unset secret; chmod 600 "$NODE_DIR/node.env"
 cat >"$NODE_DIR/docker-compose.yml" <<'COMPOSE'
services:
  remnanode:
    image: remnawave/node:latest
    container_name: remnanode
    hostname: remnanode
    network_mode: host
    restart: unless-stopped
    env_file:
      - ./node.env
COMPOSE
 node_firewall
 docker compose -f "$NODE_DIR/docker-compose.yml" up -d
 [[ $(docker inspect -f '{{.State.Running}}' remnanode) == true ]] || die 'Контейнер не запущен.'
 install -d -m 755 /etc/letsencrypt/renewal-hooks/deploy
 printf '#!/bin/sh\n/usr/sbin/nginx -t && /bin/systemctl reload nginx\n' >/etc/letsencrypt/renewal-hooks/deploy/remna-tg-nginx.sh
 chmod 755 /etc/letsencrypt/renewal-hooks/deploy/remna-tg-nginx.sh
 systemctl enable --now certbot.timer
 save_config
 generate_bundle "$BUNDLE"
 docker exec -i remnanode xray run -test -config stdin: <"$BUNDLE/xray-profile.json"
 curl -fsS --max-time 15 "https://$ORIGIN/" >/dev/null
 rm -f "$STATE/node-preparing"
 touch "$STATE/node-installed"
 info 'Нода и сайт установлены. Xray начнёт слушать backend после применения профиля в панели.'
}

find_selectel_certificate() {
 python3 - "$CDN" <<'PY'
import pathlib,subprocess,sys
domain=sys.argv[1]
for cert in sorted(pathlib.Path('/etc/letsencrypt/live').glob('*/fullchain.pem')):
 key=cert.with_name('privkey.pem')
 if not key.is_file():continue
 try:
  hostcheck=subprocess.check_output(['openssl','x509','-in',str(cert),'-noout','-checkhost',domain],stderr=subprocess.DEVNULL).decode()
  if 'does match certificate' not in hostcheck:continue
  subprocess.run(['openssl','x509','-in',str(cert),'-noout','-checkend','0'],check=True,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
  public=subprocess.check_output(['openssl','x509','-in',str(cert),'-pubkey','-noout'],stderr=subprocess.DEVNULL)
  private_public=subprocess.check_output(['openssl','pkey','-in',str(key),'-pubout','-passin','pass:'],stderr=subprocess.DEVNULL)
  if public!=private_public:continue
 except subprocess.CalledProcessError:continue
 print(cert);print(key);break
PY
}

install_selectel_dns_hook() {
 local certdir=$1
 cat >"$certdir/auth-hook.py" <<'PY'
#!/usr/bin/env python3
"""Display this ACME request's TXT and wait until both public resolvers see it."""
import json,os,pathlib,shlex,subprocess,sys

def visible(name,value,resolver):
 result=subprocess.run(['dig','@'+resolver,'+short','+time=4','+tries=1','TXT',name],capture_output=True,text=True,timeout=8)
 if result.returncode:return False
 # DNS may split a TXT value across adjacent quoted strings.
 return any(line.lstrip().startswith('"') and ''.join(shlex.split(line))==value for line in result.stdout.splitlines())

def authenticate(directory,reader,tty):
 settings=json.loads((directory/'settings.json').read_text())
 domain=os.environ.get('CERTBOT_DOMAIN') or os.environ.get('CERTBOT_IDENTIFIER')
 value=os.environ.get('CERTBOT_VALIDATION','')
 if domain!=settings['domain'] or not value:raise SystemExit('Домен проверки Certbot не совпадает с текущей заявкой.')
 name='_acme-challenge.'+domain
 short=name[:-len(settings['zone'])-1] if name.endswith('.'+settings['zone']) else name
 (directory/'validation').write_text(value+'\n');(directory/'validation').chmod(0o600)
 (directory/'challenge.json').write_text(json.dumps({'domain':domain,'record':name,'value':value,'status':'pending'}))
 tty.write('\nДобавьте TXT в DNS:\nТип: TXT\nПолное имя: '+name+'\nХост в зоне '+settings['zone']+': '+short+'\nЗначение: '+value+'\nФайл текущего значения: '+str(directory/'validation')+'\n')
 while True:
  tty.write('\nСохраните TXT в DNS. Enter — проверить его появление; 0 — отменить выпуск: ');tty.flush()
  answer=reader.readline()
  if not answer or answer.strip()=='0':raise SystemExit('Выпуск отменён. При следующем запросе TXT может измениться.')
  found=[]
  for resolver in ('1.1.1.1','8.8.8.8'):
   try:ok=visible(name,value,resolver)
   except (OSError,ValueError,subprocess.TimeoutExpired):ok=False
   if ok:found.append(resolver)
  if len(found)==2:
   tty.write('Оба DNS-резолвера видят текущий TXT. Продолжаем проверку Certbot.\n');tty.flush();return
  tty.write('Текущий TXT ещё не виден на обоих резолверах. Certbot не продолжен; код остаётся прежним.\nПроверьте имя записи, DNS-зону и дождитесь распространения.\n')

if __name__=='__main__':
 directory=pathlib.Path(__file__).resolve().parent
 try:
  reader=open('/dev/tty','r');writer=open('/dev/tty','w',buffering=1)
 except OSError:raise SystemExit('Для ручного DNS-01 нужен интерактивный терминал. Повторите --selectel-cert через SSH.') from None
 with reader,writer:authenticate(directory,reader,writer)
PY
 chmod 700 "$certdir/auth-hook.py"
}

selectel_certificate_step() {
 [[ $PROVIDER == selectel ]] || return 0
 local existing=() choice default=2 certdir="/opt/domen-cert-dns/$CDN" zone acme=()
 mapfile -t existing < <(find_selectel_certificate)
 info "Сертификат клиентского домена Selectel: $CDN"
 if [[ ${#existing[@]} == 2 ]]; then
  info "Найден действующий сертификат и соответствующий ключ: ${existing[0]}"
  default=1
 fi
 printf '%s\n' '1) Использовать найденный действующий сертификат и ключ (без нового TXT)' \
  '2) Выпустить новый через DNS-01: показать TXT и дождаться его появления' \
  '3) Сертификат уже настроен в Selectel / выпустить в панели Selectel (локальный не нужен)' \
  '0) Отмена'
 while true; do
  ask choice 'Нужен выпуск сертификата или использовать существующий?' "$default"
  case "$choice" in
   1)
    [[ ${#existing[@]} == 2 ]] || { info 'Подходящего действующего сертификата с ключом не найдено. Выберите 2 или 3.'; continue; }
    break ;;
   2)
    zone=${CDN#*.}; ask zone 'DNS-зона в панели (для radiofast1.krtsdm.ru — krtsdm.ru)' "$zone"
    python3 - "$CDN" "$zone" <<'PY'
import re,sys
domain,zone=sys.argv[1:]
if not re.fullmatch(r'[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?',zone) or not (domain==zone or domain.endswith('.'+zone)):
 raise SystemExit('DNS-зона должна совпадать с доменом или быть его родительской зоной.')
PY
    apt-get install -y -qq certbot dnsutils
    install -d -m 700 /opt/domen-cert-dns "$certdir"
    backup "$certdir/validation"; backup "$certdir/challenge.json"
    rm -f "$certdir/validation" "$certdir/challenge.json"
    python3 - "$certdir/settings.json" "$CDN" "$zone" <<'PY'
import json,pathlib,sys
p=pathlib.Path(sys.argv[1]);p.write_text(json.dumps({'domain':sys.argv[2],'zone':sys.argv[3]}));p.chmod(0o600)
PY
    install_selectel_dns_hook "$certdir"
    if [[ -n $EMAIL ]]; then acme=(--email "$EMAIL"); else acme=(--register-unsafely-without-email); fi
    info 'Новый TXT будет показан ниже. Пока эта заявка открыта, используйте только её значение.'
    if certbot certonly --manual --preferred-challenges dns --manual-auth-hook "$certdir/auth-hook.py" \
      --non-interactive --agree-tos "${acme[@]}" --cert-name "$CDN" -d "$CDN" --force-renewal 2>&1 | tee -a "$certdir/issue.log"; then
     printf 'issued\n' >"$certdir/status"
    else
     printf 'failed\n' >"$certdir/status"
     die "Сертификат не выпущен. Журнал: $certdir/issue.log. Старый TXT нельзя переносить в новую заявку."
    fi
    mapfile -t existing < <(find_selectel_certificate)
    [[ ${#existing[@]} == 2 ]] || die 'После выпуска не найден действующий сертификат с соответствующим ключом.'
    break ;;
   3) info 'Локальный выпуск пропущен. В Selectel привяжите сертификат к этому персональному домену.'; return ;;
   0) die 'Шаг сертификата отменён. Настройки ноды сохранены.' ;;
   *) info 'Выберите 0, 1, 2 или 3.' ;;
  esac
 done
 printf '\nДля загрузки в Selectel:\nСертификат (полная цепочка): %s\nПриватный ключ: %s\n' "${existing[0]}" "${existing[1]}"
 openssl x509 -in "${existing[0]}" -noout -dates
 info "Selectel → Сертификаты для CDN-ресурсов → Загрузить собственный сертификат. Затем ресурс $CDN → Сертификаты → Раздача по HTTPS через CNAME → выбрать загруженный сертификат. Дождитесь ACTIVE."
 info 'Ручной DNS-01 требует вашего участия при продлении и повторной загрузки в Selectel.'
}

check_cdn_tls() {
 export CDN PROVIDER
 python3 - <<'PY'
import os,socket,ssl
domain=os.environ['CDN'];provider=os.environ['PROVIDER']
try:ips=sorted({x[4][0] for x in socket.getaddrinfo(domain,443,socket.AF_INET,socket.SOCK_STREAM)})
except socket.gaierror:raise SystemExit('DNS не вернул IPv4 CDN '+domain+'. Проверьте CNAME и дождитесь обновления DNS.') from None
if not ips or len(ips)>16:raise SystemExit('Неожиданный список IPv4 CDN; Nginx и доверие не изменены.')
context=ssl.create_default_context()
for ip in ips:
 try:
  with socket.create_connection((ip,443),timeout=10) as raw:
   with context.wrap_socket(raw,server_hostname=domain):pass
 except (OSError,ssl.SSLError) as error:
  hint=('В Selectel загрузите/выпустите сертификат для '+domain+', включите «Раздача по HTTPS через CNAME», выберите сертификат и дождитесь ACTIVE.' if provider=='selectel' else 'Проверьте сертификат клиентского домена в кабинете CDN.')
  raise SystemExit('Не пройдена проверка TLS CDN '+domain+' на '+ip+': '+str(error)+'\n'+hint+'\nПроверка IP не начата. Nginx и доверенные адреса не изменены. После исправления повторите --verify-cdn.') from None
print('Сертификат CDN проверен на всех текущих IPv4:',len(ips))
PY
}

adopt_settings() {
 if [[ -z $ORIGIN || -z $CDN || -z $PANEL_IP ]]; then settings || return $?; fi
 if [[ -z $NGINX_FILE ]]; then ask NGINX_FILE 'Полный путь существующего файла Nginx с VPN location' "/etc/nginx/sites-available/$ORIGIN"; fi
 python3 - "$NGINX_FILE" "$VPN_PATH" <<'PY'
import pathlib,sys,re
p=pathlib.Path(sys.argv[1]).resolve()
if not p.is_relative_to('/etc/nginx') or not p.is_file():raise SystemExit('Нужен существующий файл внутри /etc/nginx.')
if not re.search(r'location\s+(?:\^~\s+)?'+re.escape(sys.argv[2])+r'\s*\{',p.read_text()):raise SystemExit('В конфигурации не найден нужный VPN location.')
PY
 [[ $? == 0 ]] || return 1
 save_config
}

verify_cdn() {
 adopt_settings || return $?
 check_cdn_tls || return $?
 if [[ $PROVIDER == vk || $PROVIDER == yandex ]]; then install_vk_cdn_helper || return $?; fi
 export ORIGIN CDN VPN_PATH NGINX_FILE PROVIDER VK_CDN_IPS_URL
 python3 - "$STATE" <<'PY'
import pathlib,os,json,secrets,subprocess,urllib.request,socket,ipaddress
state=pathlib.Path(__import__('sys').argv[1]);p=pathlib.Path(os.environ['NGINX_FILE']);original=p.read_text()
origin=os.environ['ORIGIN'];cdn=os.environ['CDN']
def resolve_ipv4(name,role):
 try:
  result=sorted({r[4][0] for r in socket.getaddrinfo(name,443,socket.AF_INET,socket.SOCK_STREAM)})
 except socket.gaierror:
  hint=('Проверьте CNAME на домен, выданный вашим CDN-провайдером.' if role=='CDN' else 'Проверьте A-запись на публичный IPv4 этой ноды.')
  raise SystemExit('DNS не вернул IPv4 для '+role+' '+name+'. '+hint+' Дождитесь обновления DNS и повторите --verify-cdn. Nginx и доверенные адреса не изменены.') from None
 if not result:raise SystemExit('DNS вернул пустой список IPv4 для '+role+' '+name+'.')
 return result
# Validate DNS before adding a probe or reloading the live configuration.
resolve_ipv4(origin,'источника')
ips=resolve_ipv4(cdn,'CDN')
if len(ips)>16:raise SystemExit('Неожиданный список IPv4 CDN: '+str(len(ips))+'. Проверка остановлена до изменения Nginx.')
required_edges=set(ips)
if os.environ['PROVIDER']=='selectel':
 # Test observed origin peers as HTTPS endpoints before trusting them. A matching
 # certificate plus this random origin probe authenticates the additional CDN path.
 candidates=set()
 names=('selectel-peer-candidates.json',) if os.environ.get('SELECTEL_PEER_REFRESH')=='1' else ('trusted-cdn.json','selectel-peer-candidates.json')
 for name in names:
  file=state/name
  if file.exists():candidates.update(json.loads(file.read_text()))
 log=pathlib.Path('/var/log/nginx/remna-selectel-peers.log')
 if log.exists() and os.environ.get('SELECTEL_PEER_REFRESH')!='1':
  with log.open('rb') as stream:
   stream.seek(max(0,log.stat().st_size-65536));lines=stream.read().decode(errors='replace').splitlines()
  candidates.update(line.strip() for line in lines[-512:])
 valid=[]
 for candidate in candidates:
  try:address=ipaddress.ip_address(candidate)
  except ValueError:continue
  if address.version==4 and address.is_global and not address.is_multicast:valid.append(str(address))
 ips+=sorted(set(valid)-required_edges)[:32]
path='/_remna_tg_probe_'+secrets.token_hex(12)
persistent=False
if os.environ['PROVIDER']=='selectel' and (state/'selectel-probe.json').exists():
 saved=json.loads((state/'selectel-probe.json').read_text()).get('path','')
 if __import__('re').fullmatch(r'/_remna_selectel_probe_[a-f0-9]{32}',saved) and ('location = '+saved+' {') in original:
  path=saved;persistent=True
location=' location = '+path+' { default_type text/plain; add_header Cache-Control "no-store" always; return 200 "$realip_remote_addr|$http_x_forwarded_for|$http_x_real_ip\\n"; }\n'
# Probe both Yandex origin protocols without trusting any new peer yet.
import re
port=80 if os.environ['PROVIDER']=='vk' else 443
scheme='http' if port==80 else 'https'
matches=[]
for m in re.finditer(r'\bserver\s*\{',original):
 start=m.end();depth=1;i=start
 while i<len(original) and depth:
  if original[i]=='{':depth+=1
  elif original[i]=='}':depth-=1
  i+=1
 block=original[start:i]
 ports=(80,443) if os.environ['PROVIDER']=='yandex' else (port,)
 if any(re.search(r'listen\s+[^;]*\b'+str(n)+r'\b',block) for n in ports) and os.environ['ORIGIN'] in block:matches.append(start)
expected=(1,2) if os.environ['PROVIDER']=='yandex' else (1,)
if len(matches) not in expected:raise SystemExit('Не удалось найти server источника для проверки CDN: '+str(len(matches)))
trusted=set();selectel_tail=None;selectel_header=None;selectel_tails=set()
class ProbeError(RuntimeError):pass
def curl(url,*args):
 result=subprocess.run(['curl','--disable','-fsS','--retry','3','--retry-all-errors','--retry-delay','1','--retry-max-time','30','--connect-timeout','5','--max-time','15',*args,url],capture_output=True,text=True)
 if result.returncode:
  hint=' Проверьте привязку сертификата клиентского домена к CDN.' if result.returncode==60 else ' Проверьте доступность origin/CDN, протокол источника и кеш.'
  raise ProbeError('Проверка '+url+' не выполнена: curl '+str(result.returncode)+'. '+result.stderr.strip()+hint+' Конфигурация Nginx будет восстановлена.')
 return result.stdout.strip()
try:
 if not persistent:
  updated=original
  for offset in sorted(matches,reverse=True):updated=updated[:offset]+'\n'+location+updated[offset:]
  p.write_text(updated);subprocess.run(['nginx','-t'],check=True);subprocess.run(['systemctl','reload','nginx'],check=True)
 origin=os.environ['ORIGIN'];cdn=os.environ['CDN']
 # systemctl reload is asynchronous: readiness is polled with a bounded timeout.
 import time
 deadline=time.monotonic()+8
 while True:
  try:
   direct=curl(scheme+'://'+origin+path);ip=direct.split('|')[0];ipaddress.ip_address(ip);break
  except Exception:
   if time.monotonic()>=deadline:raise
   time.sleep(.25)
 # Use the IPv4 set validated before changing Nginx.
 for edge in ips:
  limits=[] if edge in required_edges else ['--retry','0','--connect-timeout','3','--max-time','6']
  try:
   normal=curl('https://'+cdn+path,'--resolve',cdn+':443:'+edge,*limits)
   forged=curl('https://'+cdn+path,'--resolve',cdn+':443:'+edge,*limits,'-H','X-Forwarded-For: 8.8.8.8, 1.1.1.1','-H','X-Real-IP: 8.8.4.4')
  except ProbeError:
   if edge in required_edges:raise
   print('Дополнительный адрес не подтверждён TLS/запросом к origin:',edge);continue
  if normal.lstrip().startswith('<') or forged.lstrip().startswith('<'):
   if edge not in required_edges:continue
   raise SystemExit('CDN вернул HTML вместо IP-проверки. Проверьте протокол источника, редиректы и кеш. Заголовки IP ещё не проверены.')
  a=normal.split('|');b=forged.split('|')
  if os.environ['PROVIDER']=='selectel':
   samples=[a,b]
   for header in ('X-Forwarded-For: 8.8.8.8, 1.1.1.1','X-Real-IP: 8.8.4.4'):
    samples.append(curl('https://'+cdn+path,'--resolve',cdn+':443:'+edge,*limits,'-H',header).split('|'))
   if any(len(x)!=3 for x in samples):raise SystemExit('Неверный формат IP-проверки Selectel. Отключите кеш и изменение ответов на CDN.')
   try:
    chains=[[str(ipaddress.ip_address(part.strip())) for part in x[1].split(',')] for x in samples]
   except ValueError:chains=[]
   candidates=[]
   if chains and chains[0].count(ip)==1:
    tail=len(chains[0])-chains[0].index(ip)-1
    # Prefixes supplied by a visitor must not change the client position counted from the right.
    if 0<=tail<=4 and all(len(chain)>tail and chain[-tail-1]==ip and (tail==0 or chain[-tail:]==chains[0][-tail:]) for chain in chains):candidates.append(('X-Forwarded-For',tail))
   if all(x[2].strip()==ip for x in samples):candidates.append(('X-Real-IP',0))
   if not candidates:
    raise SystemExit('Selectel не передаёт IP, устойчивый к подмене. Обычный ответ: '+normal+'; с подставленными заголовками: '+forged+'. Фильтр не изменён. Проверьте заголовки источника и отключите кеш CDN.')
   header,tail=candidates[0]
   if selectel_header is not None and header!=selectel_header:raise SystemExit('Узлы Selectel передают разные IP-заголовки; фильтр не изменён.')
   selectel_header=header
   if selectel_tail is None:selectel_tail=tail
   selectel_tails.add(tail)
   if header=='X-Forwarded-For' and tail:
    for hop in chains[0][-tail:]:
     address=ipaddress.ip_address(hop)
     if not address.is_global or address.is_multicast:raise SystemExit('Непубличный промежуточный узел Selectel; доверие не изменено.')
     trusted.add(hop)
   if edge not in required_edges:trusted.add(edge)
   for sample in samples:
    peer=ipaddress.ip_address(sample[0])
    if not peer.is_global or str(peer)==ip:raise SystemExit('Selectel не показал отдельный публичный адрес источника CDN.')
    trusted.add(str(peer))
   print('Selectel: проверен '+header+', узлов после клиента в цепочке: '+str(tail)+'. Подмена заголовков не меняет IP клиента.')
   continue
  def client(parts):
   if len(parts)!=3:return ''
   return parts[1].split(',')[-1].strip()
  if client(a)!=ip or client(b)!=ip:raise SystemExit('CDN не передаёт проверяемый IP клиента. Фильтр не включён.')
  for peer in (a[0],b[0]):
   parsed=ipaddress.ip_address(peer)
   if not parsed.is_global or peer==ip:raise SystemExit('Источник не видит отдельный публичный адрес CDN.')
   trusted.add(peer)
 if not trusted:raise SystemExit('Не определены адреса CDN.')
 if os.environ['PROVIDER'] in ('vk','yandex'):
  official=set(json.loads(subprocess.check_output(['/usr/local/bin/update-remna-'+os.environ['PROVIDER']+'-cdn-ips','--print-ips'])))
  if not trusted.issubset(official):raise SystemExit('Адрес CDN отсутствует в официальном списке '+os.environ['PROVIDER']+'; доверие не изменено.')
  trusted=official
 if os.environ['PROVIDER']=='selectel':
  policy=state/'cdn-ip-policy.json'
  if os.environ.get('SELECTEL_PEER_REFRESH')=='1' and policy.exists():
   previous=json.loads(policy.read_text())
   if previous.get('header')!=selectel_header:raise SystemExit('Изменился заголовок Selectel. Автообновление остановлено до ручной проверки.')
   trusted.update(previous.get('source_peers',[]))
  policy.write_text(json.dumps({'provider':'selectel','header':selectel_header,'tail':selectel_tail,'tails':sorted(selectel_tails),'mode':'known-proxies','source_peers':sorted(trusted)}));policy.chmod(0o600)
 f=state/'trusted-cdn.json';f.write_text(json.dumps(sorted(trusted)));f.chmod(0o600)
 print('Проверка передачи реального IP пройдена. Доверенных адресов CDN:',len(trusted))
except ProbeError as error:
 raise SystemExit(str(error)) from None
finally:
 if not persistent:
  p.write_text(original);subprocess.run(['nginx','-t'],check=True);subprocess.run(['systemctl','reload','nginx'],check=True)
PY
}

install_filter() {
 adopt_settings
 if [[ $PROVIDER == selectel || $PROVIDER == yandex ]]; then ensure_selectel_worker_timeout; fi
 info "Создайте CDN и сертификат для $CDN по NEXT-STEPS.txt. Кеш VPN должен быть выключен."
 if [[ ${1:-} != --verified && ${1:-} != --verified-peers ]]; then
  confirm 'CDN уже настроен и сайт по клиентскому домену открывается?' || { info 'Фильтр пока не включён. Повторите установку после настройки CDN.'; return; }
  verify_cdn
 fi
 if [[ ${1:-} != --verified-peers ]]; then
 export MOBILE_SOURCE MOBILE_SHA
 python3 - <<'PY'
import urllib.request,pathlib,hashlib,os
s=urllib.request.urlopen(os.environ['MOBILE_SOURCE'],timeout=30).read()
if hashlib.sha256(s).hexdigest()!=os.environ['MOBILE_SHA']:raise SystemExit('Исходник мобильных списков не прошёл проверку SHA256.')
s=s.decode();base=pathlib.Path('/etc/mobile-filter');base.mkdir(exist_ok=True)
for name in ('base-asns.conf','static-ips.conf'):
 start="cat > /etc/mobile-filter/"+name+" <<'EOF'\n"
 text=s.split(start,1)[1].split('\nEOF',1)[0]+'\n'
 f=base/name
 if not f.exists():f.write_text(text)
for name in ('custom-asns.conf','custom-ips.conf'):(base/name).touch(exist_ok=True)
PY
 install -d -m 755 /etc/nginx/remna-tg-mobile
 cat >/usr/local/bin/update-remna-mobile-ranges <<'PY'
#!/usr/bin/env python3
import concurrent.futures,urllib.request,json,ipaddress,pathlib,subprocess,fcntl,sys,os
lock=open('/run/lock/remna-tg-mobile-update.lock','w');fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
base=pathlib.Path('/etc/mobile-filter');target=pathlib.Path('/etc/nginx/remna-tg-mobile/ranges.conf')
def clean(name):
 return [line.split('#',1)[0].strip() for line in (base/name).read_text().splitlines() if line.split('#',1)[0].strip()]
asns={int(x.upper().removeprefix('AS')) for name in ('base-asns.conf','custom-asns.conf') for x in clean(name)}
def fetch(asn):
 url='https://stat.ripe.net/data/announced-prefixes/data.json?resource=AS'+str(asn)
 last=None
 for attempt in range(3):
  try:
   d=json.load(urllib.request.urlopen(url,timeout=30))
   if d.get('status')!='ok':raise ValueError('RIPE response not ok')
   prefixes=[ipaddress.ip_network(x['prefix']) for x in d['data']['prefixes'] if ':' not in x['prefix']]
   if not prefixes:raise ValueError('Empty ASN '+str(asn))
   return prefixes
  except Exception as e:last=e
 raise RuntimeError('Не обновлён AS'+str(asn)+': '+str(last))
networks=[]
with concurrent.futures.ThreadPoolExecutor(max_workers=6) as ex:
 for prefixes in ex.map(fetch,sorted(asns)):networks.extend(prefixes)
for name in ('static-ips.conf','custom-ips.conf'):
 for text in clean(name):
  n=ipaddress.ip_network(text,strict=False)
  if n.version!=4:raise SystemExit('Мобильный список принимает только IPv4: '+text)
  networks.append(n)
unique=sorted(set(networks),key=lambda n:(int(n.network_address),n.prefixlen))
old=target.read_text() if target.exists() else None
oldcount=len(old.splitlines()) if old else 0
if len(unique)<100 or oldcount and len(unique)<oldcount*.5:raise SystemExit('Список пуст или резко уменьшился; прежний сохранён.')
content=''.join(str(n)+' 1;\n' for n in unique)
temp=target.with_name(target.name+'.next');temp.write_text(content);temp.chmod(0o644);os.replace(temp,target)
if '--build' not in sys.argv:
 try:
  subprocess.run(['nginx','-t'],check=True);subprocess.run(['systemctl','reload','nginx'],check=True)
 except Exception:
  if old is not None:target.write_text(old)
  else:target.unlink(missing_ok=True)
  raise
if old:(target.with_suffix('.conf.prev')).write_text(old)
print('Мобильные IPv4-диапазоны:',len(unique))
PY
 chmod 755 /usr/local/bin/update-remna-mobile-ranges
 /usr/local/bin/update-remna-mobile-ranges --build
 fi
 export NGINX_FILE VPN_PATH PROVIDER
 python3 - "$STATE" <<'PY'
import pathlib,os,json,sys,re,datetime,subprocess
state=pathlib.Path(sys.argv[1]);p=pathlib.Path(os.environ['NGINX_FILE']);original=p.read_text()
backup=state/'backups'/('mobile-'+datetime.datetime.now(datetime.timezone.utc).strftime('%Y%m%dT%H%M%S.%f'));backup.mkdir(parents=True)
(backup/'nginx.conf').write_text(original)
conf=pathlib.Path('/etc/nginx/conf.d/20-remna-tg-mobile.conf');prev=conf.read_text() if conf.exists() else None
trust=pathlib.Path('/etc/nginx/remna-tg-mobile/trusted-realip.conf');oldtrust=trust.read_text() if trust.exists() else None
is_selectel=os.environ['PROVIDER']=='selectel'
is_yandex=os.environ['PROVIDER']=='yandex'
peers=trust.with_name('selectel-cdn-peers.conf' if is_selectel else ('yandex-cdn-peers.conf' if is_yandex else 'vk-cdn-peers.conf'));oldpeers=peers.read_text() if peers.exists() else None
ips=json.loads((state/'trusted-cdn.json').read_text())
trusttext='# Verified CDN addresses only.\n'+''.join('set_real_ip_from '+ip+';\n' for ip in ips)+'real_ip_header X-Forwarded-For;\nreal_ip_recursive on;\n'
selectel_map=''
if is_selectel:
 policy=json.loads((state/'cdn-ip-policy.json').read_text())
 if policy.get('provider')!='selectel' or policy.get('header') not in ('X-Forwarded-For','X-Real-IP') or type(policy.get('tail')) is not int or not 0<=policy['tail']<=4:
  raise SystemExit('Отсутствует проверенная IP-политика Selectel. Выполните --verify-cdn.')
 if set(policy.get('source_peers',[]))!=set(ips):raise SystemExit('IP-политика Selectel устарела. Выполните --verify-cdn.')
 header='$http_x_forwarded_for' if policy['header']=='X-Forwarded-For' else '$http_x_real_ip'
 ipv4='[0-9]{1,3}(?:[.][0-9]{1,3}){3}'
 hops='(?:'+'|'.join(re.escape(ip).replace('\\.','[.]') for ip in sorted(ips))+')'
 direct='^[[:space:]]*(?<remna_selectel_direct_ip>'+ipv4+')[[:space:]]*$'
 chain='(?:^|,)[[:space:]]*(?<remna_selectel_chain_ip>'+ipv4+')[[:space:]]*(?:,[[:space:]]*'+hops+'[[:space:]]*){1,4}$'
 selectel_map='map '+header+' $remna_selectel_client_ip {\n default 0.0.0.0;\n "~'+direct+'" $remna_selectel_direct_ip;\n "~'+chain+'" $remna_selectel_chain_ip;\n}\n'
 trusttext='# Selectel: client IP comes from the verified header map; no X-Real-IP rewriting.\n'
if os.environ['PROVIDER'] in ('yandex','vk'):trusttext=trusttext.replace('real_ip_recursive on','real_ip_recursive off')
text='# Managed by remna-tg installer.\ngeo $remote_addr $remna_tg_mobile_allowed {\n default 0;\n include /etc/nginx/remna-tg-mobile/ranges.conf;\n}\n'
if is_selectel:text=selectel_map+text.replace('geo $remote_addr','geo $remna_selectel_client_ip')+'include /etc/nginx/remna-tg-mobile/selectel-cdn-peers.conf;\n'
if is_selectel:
 text+='map "$remna_selectel_peer:$remna_selectel_client_ip" $remna_selectel_unknown_peer { "~^0:" 1; "1:0.0.0.0" 1; default 0; }\n'
 text+='map $http_x_forwarded_for $remna_selectel_last_hop { default 0.0.0.0; "~(?:^|,)[[:space:]]*(?<remna_selectel_last_ipv4>'+ipv4+')[[:space:]]*$" $remna_selectel_last_ipv4; }\n'
 text+='log_format remna_selectel_peer_only "$realip_remote_addr\\n$remna_selectel_last_hop";\n'
is_vk=os.environ['PROVIDER']=='vk'
if is_vk:text+='include /etc/nginx/remna-tg-mobile/vk-cdn-peers.conf;\n'
if is_yandex:text+='include /etc/nginx/remna-tg-mobile/yandex-cdn-peers.conf;\n'
pattern=r'(location\s+(?:\^~\s+)?'+re.escape(os.environ['VPN_PATH'])+r'\s*\{)'
count=len(re.findall(pattern,original))
if count not in ((1,2) if os.environ['PROVIDER'] in ('vk','yandex') else (1,)):raise SystemExit('Неожиданное число VPN location: '+str(count))
updated=original
gate='\n  # remna-tg-mobile-gate\n'
if is_vk:gate+='  if ($remna_vk_cdn_peer = 0) { return 403; }\n'
if is_yandex:gate+='  if ($remna_yandex_cdn_peer = 0) { return 403; }\n'
if is_selectel:gate+='  if ($remna_selectel_peer = 0) { return 403; }\n'
gate+='  if ($remna_tg_mobile_allowed = 0) { return 403; }'
updated=re.sub(pattern+r'(?!\s*# remna-tg-mobile-gate)',lambda m:m.group(0)+gate,original)
if is_yandex:
 updated=re.sub(r'(# remna-tg-mobile-gate\n)(?![ \t]*if \(\$remna_yandex_cdn_peer = 0\))',r'\g<1>  if ($remna_yandex_cdn_peer = 0) { return 403; }\n',updated)
marker=' include /etc/nginx/remna-tg-mobile/trusted-realip.conf;'
# Add one server-scoped include to each HTTP/HTTPS block, including partial installs.
def add_include(m):
 return m.group(0) if updated[:m.start()].rstrip().endswith(marker.strip()) else marker+'\n'+m.group(0)
updated=re.sub(r'(?m)^([ \t]*location\s+(?:\^~\s+)?'+re.escape(os.environ['VPN_PATH'])+r'\s*\{)',add_include,updated)
if is_selectel:
 # Only rewrite headers inside the VPN locations; other virtual-host proxies are preserved.
 for match in reversed(list(re.finditer(pattern,updated))):
  end=match.end();depth=1
  while end<len(updated) and depth:
   if updated[end]=='{':depth+=1
   elif updated[end]=='}':depth-=1
   end+=1
  body=updated[match.end():end]
  body=body.replace('proxy_set_header X-Forwarded-For $remote_addr;','proxy_set_header X-Forwarded-For $remna_selectel_client_ip;').replace('proxy_set_header X-Real-IP $remote_addr;','proxy_set_header X-Real-IP $remna_selectel_client_ip;')
  body=body.replace('access_log off;','access_log /var/log/nginx/remna-selectel-peers.log remna_selectel_peer_only if=$remna_selectel_unknown_peer;')
  updated=updated[:match.end()]+body+updated[end:]
try:
 if is_vk:peers.write_text('geo $realip_remote_addr $remna_vk_cdn_peer {\n default 0;\n'+''.join(' '+ip+' 1;\n' for ip in ips)+'}\n');peers.chmod(0o644)
 if is_yandex:peers.write_text('geo $realip_remote_addr $remna_yandex_cdn_peer {\n default 0;\n'+''.join(' '+ip+' 1;\n' for ip in ips)+'}\n');peers.chmod(0o644)
 if is_selectel:peers.write_text('geo $realip_remote_addr $remna_selectel_peer {\n default 0;\n'+''.join(' '+ip+' 1;\n' for ip in ips)+'}\n');peers.chmod(0o644)
 conf.write_text(text);conf.chmod(0o644);trust.write_text(trusttext);trust.chmod(0o644);p.write_text(updated)
 subprocess.run(['nginx','-t'],check=True);subprocess.run(['systemctl','reload','nginx'],check=True)
except Exception:
 p.write_text(original)
 if prev is None:conf.unlink(missing_ok=True)
 else:conf.write_text(prev)
 if oldtrust is None:trust.unlink(missing_ok=True)
 else:trust.write_text(oldtrust)
 if oldpeers is None:peers.unlink(missing_ok=True)
 else:peers.write_text(oldpeers)
 raise
print('Фильтр включён. Резервная копия:',backup)
PY
 if [[ $PROVIDER == selectel || $PROVIDER == yandex ]]; then retire_stale_selectel_workers; fi
 [[ ${1:-} != --verified-peers ]] || return 0
 cat >/etc/systemd/system/remna-mobile-update.service <<'UNIT'
[Unit]
Description=Update mobile operator IPv4 ranges
After=network-online.target
Wants=network-online.target
[Service]
Type=oneshot
ExecStart=/usr/local/bin/update-remna-mobile-ranges
UNIT
 cat >/etc/systemd/system/remna-mobile-update.timer <<'UNIT'
[Unit]
Description=Daily mobile operator ranges update
[Timer]
OnCalendar=*-*-* 02:00:00
RandomizedDelaySec=10m
Persistent=true
[Install]
WantedBy=timers.target
UNIT
 systemctl daemon-reload; systemctl enable --now remna-mobile-update.timer
 info 'Фильтр работает только на VPN location. Проверьте VPN с мобильного интернета.'
}

ensure_selectel_worker_timeout() {
 python3 - "$STATE" <<'PY'
import pathlib,re,sys,subprocess,datetime
state=pathlib.Path(sys.argv[1]);file=pathlib.Path('/etc/nginx/nginx.conf');old=file.read_text()
if re.search(r'(?m)^\s*worker_shutdown_timeout\s+',old):raise SystemExit(0)
backup=state/'backups'/('nginx-main-'+datetime.datetime.now(datetime.timezone.utc).strftime('%Y%m%dT%H%M%S.%f'));backup.mkdir(parents=True,mode=0o700);(backup/'nginx.conf').write_text(old)
try:
 file.write_text('worker_shutdown_timeout 15s;\n'+old)
 subprocess.run(['nginx','-t'],check=True)
except Exception:
 file.write_text(old);raise
# Workers started before this directive existed have no graceful-exit deadline.
(state/'retire-stale-nginx-workers').touch()
PY
}

retire_stale_selectel_workers() {
 [[ -f $STATE/retire-stale-nginx-workers ]] || return 0
 python3 - "$STATE" <<'PY'
import os,pathlib,signal,subprocess,sys,time
state=pathlib.Path(sys.argv[1]);master=int(pathlib.Path('/run/nginx.pid').read_text())
killed=set()
for attempt in range(3):
 # reload is asynchronous; wait for the old generation to acquire its shutdown title.
 time.sleep(.25)
 for line in subprocess.check_output(['ps','-eo','pid=,ppid=,args=']).decode().splitlines():
  parts=line.strip().split(None,2)
  if len(parts)==3 and int(parts[1])==master and int(parts[0]) not in killed and parts[2]=='nginx: worker process is shutting down':
   try:os.kill(int(parts[0]),signal.SIGTERM)
   except ProcessLookupError:pass
   killed.add(int(parts[0]))
(state/'retire-stale-nginx-workers').unlink(missing_ok=True)
print('Старые соединения Nginx переведены на проверенную политику фильтра.')
PY
}

sync_cdn_rkn_exceptions() {
 [[ -f $STATE/rkn-installed ]] || return 0
 export PROVIDER
 python3 - "$STATE" <<'PY'
import pathlib,json,subprocess,sys,os,datetime
state=pathlib.Path(sys.argv[1]);file=pathlib.Path('/etc/rkn-guard/exceptions.json');before=file.read_bytes();entries=json.loads(before)
ports=(80,443) if os.environ['PROVIDER']=='yandex' else ((80,) if os.environ['PROVIDER']=='vk' else (443,))
for ip in json.loads((state/'trusted-cdn.json').read_text()):
 for port in ports:
  item={'ip':ip,'protocol':'tcp','port':port}
  if item not in entries:entries.append(item)
if entries==json.loads(before):raise SystemExit(0)
config=pathlib.Path('/etc/rkn-guard-firewall.json');oldconfig=config.read_bytes()
if json.loads(oldconfig).get('backend')!='nftables':raise SystemExit('Backend RKN изменён; исключения CDN не обновлены.')
snapshot=subprocess.check_output(['nft','list','table','inet','rkn_guard'])
backup=state/'backups'/('cdn-rkn-'+datetime.datetime.now(datetime.timezone.utc).strftime('%Y%m%dT%H%M%S.%f'));backup.mkdir(parents=True,mode=0o700)
(backup/'exceptions.json').write_bytes(before);(backup/'firewall.json').write_bytes(oldconfig);(backup/'table.nft').write_bytes(snapshot)
try:
 file.write_text(json.dumps(entries));file.chmod(0o600)
 subprocess.run(['/usr/local/sbin/remna-cdn-rkn-refresh','--reapply'],check=True)
except Exception:
 file.write_bytes(before);config.write_bytes(oldconfig)
 subprocess.run(['nft','-f','-'],input=b'delete table inet rkn_guard\n'+snapshot,check=True)
 raise
print('Исключения RKN для проверенных узлов CDN обновлены.')
PY
}

install_selectel_peer_updates() {
 [[ $PROVIDER == selectel ]] || return 0
 install_selectel_probe
 # Serialize the loaded functions: /dev/fd/63 is an exhausted pipe when launched via curl.
 local saved=$STATE/selectel-maintenance.sh
 {
  printf '#!/usr/bin/env bash\nset -Eeuo pipefail\numask 077\n'
  declare -p STATE CONFIG PROVIDER ORIGIN CDN PANEL_IP NODE_PORT BACKEND_PORT VPN_PATH NGINX_FILE TAG SITE_URL EMAIL MOBILE_SOURCE MOBILE_SHA VK_CDN_IPS_URL
  declare -f load_config refresh_selectel_peers verify_cdn adopt_settings check_cdn_tls install_filter ensure_selectel_worker_timeout retire_stale_selectel_workers sync_cdn_rkn_exceptions info die settings ask validate_settings save_config confirm install_vk_cdn_helper
  cat <<'SH'
[[ $EUID == 0 && ${1:-} == --refresh-selectel ]] || exit 2
exec 9>/run/lock/remna-selectel-refresh.lock
flock -n 9 || exit 0
load_config
refresh_selectel_peers
SH
 } >"$saved.next"
 bash -n "$saved.next"; chmod 700 "$saved.next"; mv -f "$saved.next" "$saved"
 cat >/etc/systemd/system/remna-selectel-peers.service <<UNIT
[Unit]
Description=Verify new Selectel CDN peers and update protection
After=network-online.target nginx.service
Wants=network-online.target
[Service]
Type=oneshot
ExecStart=/bin/bash $saved --refresh-selectel
TimeoutStartSec=600
UNIT
 cat >/etc/systemd/system/remna-selectel-peers.timer <<'UNIT'
[Unit]
Description=Check observed unknown Selectel peers
[Timer]
OnActiveSec=20s
OnUnitActiveSec=30s
AccuracySec=5s
[Install]
WantedBy=timers.target
UNIT
 cat >/etc/logrotate.d/remna-selectel-peers <<'LOG'
/var/log/nginx/remna-selectel-peers.log {
 daily
 maxsize 5M
 rotate 2
 missingok
 notifempty
 copytruncate
 compress
}
LOG
 systemctl daemon-reload; systemctl enable --now remna-selectel-peers.timer
}

install_selectel_probe() {
 python3 - "$STATE" <<'PY'
import pathlib,json,sys,re,secrets,subprocess,datetime
state=pathlib.Path(sys.argv[1]);config=json.loads((state/'config.json').read_text());file=pathlib.Path(config['NGINX_FILE']);old=file.read_text();meta=state/'selectel-probe.json'
previous=meta.read_bytes() if meta.exists() else None
path=json.loads(previous).get('path','') if previous else ''
if re.fullmatch(r'/_remna_selectel_probe_[a-f0-9]{32}',path) and ('location = '+path+' {') in old:raise SystemExit(0)
path='/_remna_selectel_probe_'+secrets.token_hex(16)
matches=[]
for match in re.finditer(r'\bserver\s*\{',old):
 end=match.end();depth=1
 while end<len(old) and depth:
  if old[end]=='{':depth+=1
  elif old[end]=='}':depth-=1
  end+=1
 block=old[match.end():end]
 if re.search(r'listen\s+[^;]*\b443\b',block) and config['ORIGIN'] in block:matches.append(match.end())
if len(matches)!=1:raise SystemExit('Не удалось однозначно определить HTTPS server Selectel.')
location='\n location = '+path+' { default_type text/plain; add_header Cache-Control "no-store" always; access_log off; return 200 "$realip_remote_addr|$http_x_forwarded_for|$http_x_real_ip\\n"; }\n'
backup=state/'backups'/('selectel-probe-'+datetime.datetime.now(datetime.timezone.utc).strftime('%Y%m%dT%H%M%S.%f'));backup.mkdir(parents=True,mode=0o700);(backup/'nginx.conf').write_text(old)
try:
 file.write_text(old[:matches[0]]+location+old[matches[0]:]);meta.write_text(json.dumps({'path':path}));meta.chmod(0o600)
 subprocess.run(['nginx','-t'],check=True);subprocess.run(['systemctl','reload','nginx'],check=True)
except Exception:
 file.write_text(old)
 if previous is None:meta.unlink(missing_ok=True)
 else:meta.write_bytes(previous)
 raise
PY
}

refresh_selectel_peers() {
 [[ $PROVIDER == selectel && -f /etc/nginx/conf.d/20-remna-tg-mobile.conf ]] || return 0
 local pending
 pending=$(python3 - "$STATE" <<'PY'
import pathlib,json,sys,ipaddress,time
state=pathlib.Path(sys.argv[1]);log=pathlib.Path('/var/log/nginx/remna-selectel-peers.log')
if not log.exists():raise SystemExit(0)
trusted=set(json.loads((state/'trusted-cdn.json').read_text()));cache=state/'selectel-peer-attempts.json';attempts=json.loads(cache.read_text()) if cache.exists() else {}
with log.open('rb') as stream:
 stream.seek(max(0,log.stat().st_size-65536));lines=stream.read().decode(errors='replace').splitlines()
pending=[];now=time.time()
for value in reversed(lines):
 value=value.strip()
 try:address=ipaddress.ip_address(value)
 except ValueError:continue
 if address.version!=4 or not address.is_global or address.is_multicast or value in trusted or value in pending or now-attempts.get(value,0)<120:continue
 pending.append(value)
 if len(pending)>=8:break
if pending:
 for value in pending:attempts[value]=now
 cache.write_text(json.dumps({ip:t for ip,t in attempts.items() if now-t<3600}));cache.chmod(0o600)
 file=state/'selectel-peer-candidates.json';file.write_text(json.dumps(pending));file.chmod(0o600)
 print(len(pending))
PY
)
 [[ -n $pending ]] || return 0
 local before; before=$(cat "$STATE/trusted-cdn.json")
 export SELECTEL_PEER_REFRESH=1
 verify_cdn
 [[ $(cat "$STATE/trusted-cdn.json") != "$before" ]] || return 0
 install_filter --verified-peers
 sync_cdn_rkn_exceptions
}

install_vk_cdn_helper() {
 local helper=/usr/local/bin/update-remna-${PROVIDER}-cdn-ips
 cat >"$helper" <<'PY'
#!/usr/bin/env python3
"""Refresh official CDN peers; preserve the last working setup on failure."""
import datetime,fcntl,ipaddress,json,os,pathlib,subprocess,sys,urllib.request

STATE=pathlib.Path('/var/lib/remna-tg-installer')
PROVIDER='yandex' if 'yandex' in pathlib.Path(sys.argv[0]).name else 'vk'
URL='https://tech.cdn.yandex.net/prefixes/yc.json' if PROVIDER=='yandex' else 'https://api.lk.cdn.megafon.ru/cdn/public_ips_list'

def parse_feed(data):
 if PROVIDER=='yandex':
  if not isinstance(data,dict) or not isinstance(data.get('prefixes'),list):raise ValueError('Некорректный официальный список Yandex CDN')
  result=set();total=0
  for value in data['prefixes']:
   if not isinstance(value,str):raise ValueError('Префикс CDN должен быть строкой')
   network=ipaddress.ip_network(value,strict=True)
   if not network.is_global or network.is_multicast:raise ValueError('Ожидалась публичная сеть CDN: '+value)
   if network.version==6:
    if network.prefixlen<48:raise ValueError('Слишком широкая IPv6-сеть CDN')
    continue  # This origin listens on IPv4; do not expand IPv6 /64 into hosts.
   if network.prefixlen<24:raise ValueError('Слишком широкая IPv4-сеть CDN: '+value)
   total+=network.num_addresses
   if total>20000:raise ValueError('Слишком большой официальный список Yandex CDN')
   result.update(str(address) for address in network)
  if not 100<=len(result)<=10000:raise ValueError('Неожиданный размер списка Yandex CDN')
  return sorted(result,key=lambda x:int(ipaddress.ip_address(x)))
 if not isinstance(data,dict) or any(not isinstance(data.get(k),list) for k in ('addresses','addresses_v6')):
  raise ValueError('Некорректный официальный список VK CDN')
 result=set()
 for key,version in [('addresses',4),('addresses_v6',6)]:
  for value in data[key]:
   if not isinstance(value,str):raise ValueError('IP должен быть строкой')
   n=ipaddress.ip_network(value,strict=True)
   if n.version!=version or n.prefixlen!=n.max_prefixlen or not n.is_global or n.is_multicast:
    raise ValueError('Ожидался точный публичный адрес CDN: '+value)
   result.add(str(n.network_address))
 if not 100<=len(result)<=10000:raise ValueError('Неожиданный размер списка VK CDN')
 return sorted(result,key=lambda x:(ipaddress.ip_address(x).version,int(ipaddress.ip_address(x))))

def fetch():
 with urllib.request.urlopen(URL,timeout=30) as r:return parse_feed(json.load(r))

def render_trust(ips):
 return '# Official '+PROVIDER+' CDN: '+URL+'\n'+''.join('set_real_ip_from '+x+';\n' for x in ips)+'real_ip_header X-Forwarded-For;\nreal_ip_recursive off;\n'

def render_peers(ips):
 return 'geo $realip_remote_addr $remna_'+PROVIDER+'_cdn_peer {\n default 0;\n'+''.join(' '+x+' 1;\n' for x in ips)+'}\n'

def rkn_entries(existing,previous,ips):
 owned=set(previous)
 ports=(80,443) if PROVIDER=='yandex' else (80,)
 kept=[x for x in existing if not (x.get('ip') in owned and x.get('protocol')=='tcp' and x.get('port') in ports)]
 for ip in ips:
  for port in ports:
   item={'ip':ip,'protocol':'tcp','port':port}
   if item not in kept:kept.append(item)
 return kept

def refresh():
 config=json.loads((STATE/'config.json').read_text())
 if config.get('PROVIDER')!=PROVIDER:raise SystemExit('Не совпадает провайдер обновления CDN')
 ips=fetch();trusted=STATE/'trusted-cdn.json'
 old=json.loads(trusted.read_text()) if trusted.exists() else []
 if len(old)>=100 and len(ips)<len(old)*.8:raise ValueError('Список '+PROVIDER+' CDN резко уменьшился; прежний сохранён')
 changes={trusted:json.dumps(ips).encode()}
 mobile=pathlib.Path('/etc/nginx/remna-tg-mobile')
 has_filter=pathlib.Path('/etc/nginx/conf.d/20-remna-tg-mobile.conf').exists()
 if has_filter:
  changes[mobile/'trusted-realip.conf']=render_trust(ips).encode()
  changes[mobile/(PROVIDER+'-cdn-peers.conf')]=render_peers(ips).encode()
 reapply=False;nft_backup=None
 if (STATE/'rkn-installed').exists():
  tracking=STATE/'rkn-cdn-peers.json';previous=json.loads(tracking.read_text()) if tracking.exists() else []
  if set(previous)!=set(ips):
   exceptions=pathlib.Path('/etc/rkn-guard/exceptions.json')
   existing=json.loads(exceptions.read_text())
   changes[exceptions]=json.dumps(rkn_entries(existing,previous,ips)).encode()
   changes[tracking]=json.dumps(ips).encode();reapply=True
   firewall=pathlib.Path('/etc/rkn-guard-firewall.json')
   if json.loads(firewall.read_text()).get('backend')!='nftables':raise ValueError('Неожиданный backend RKN; автоматическое изменение отменено')
   nft_backup=subprocess.check_output(['nft','list','table','inet','rkn_guard'])
   changes[firewall]=firewall.read_bytes()
 changed={p:v for p,v in changes.items() if not p.exists() or p.read_bytes()!=v}
 if not changed and not reapply:
  print('Список '+PROVIDER+' CDN актуален:',len(ips));return
 watched=set(changed)
 if reapply:watched.add(pathlib.Path('/etc/rkn-guard-firewall.json'))
 before={p:p.read_bytes() if p.exists() else None for p in watched}
 backup=STATE/'backups'/(PROVIDER+'-ips-'+datetime.datetime.now(datetime.timezone.utc).strftime('%Y%m%dT%H%M%S.%f'))
 backup.mkdir(parents=True,mode=0o700)
 for index,(p,data) in enumerate(before.items()):
  if data is not None:(backup/(str(index)+'-'+p.name)).write_bytes(data)
 try:
  for p,data in changed.items():
   p.parent.mkdir(parents=True,exist_ok=True);p.write_bytes(data);p.chmod(0o644 if p.suffix=='.conf' else 0o600)
  if has_filter:subprocess.run(['nginx','-t'],check=True)
  if reapply:subprocess.run(['/usr/local/sbin/remna-cdn-rkn-refresh','--reapply'],check=True)
  if has_filter:subprocess.run(['systemctl','reload','nginx'],check=True)
 except Exception:
  for p,data in before.items():
   if data is None:p.unlink(missing_ok=True)
   else:p.write_bytes(data)
  if nft_backup is not None:
   subprocess.run(['nft','-f','-'],input=b'delete table inet rkn_guard\n'+nft_backup,check=True)
  if has_filter:
   subprocess.run(['nginx','-t'],check=True);subprocess.run(['systemctl','reload','nginx'],check=True)
  raise
 print('Обновлены точные адреса '+PROVIDER+' CDN:',len(ips),'Резервная копия:',backup)

def main():
 if sys.argv[1:]==['--print-ips']:print(json.dumps(fetch()));return
 if sys.argv[1:]:raise SystemExit('Использование: update-remna-'+PROVIDER+'-cdn-ips [--print-ips]')
 if os.geteuid()!=0:raise SystemExit('Запустите от root')
 with open('/run/lock/remna-'+PROVIDER+'-cdn-update.lock','w') as lock:
  fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB);refresh()

if __name__=='__main__':main()
PY
 chmod 755 "$helper"
}

install_vk_cdn_updates() {
 [[ $PROVIDER == vk || $PROVIDER == yandex ]] || return 0
 install_vk_cdn_helper
 local unit=remna-${PROVIDER}-cdn-update helper=/usr/local/bin/update-remna-${PROVIDER}-cdn-ips
 cat >/etc/systemd/system/$unit.service <<UNIT
[Unit]
Description=Refresh official $PROVIDER CDN peer addresses
After=network-online.target nginx.service
Wants=network-online.target
[Service]
Type=oneshot
ExecStart=/usr/bin/flock -w 240 /run/lock/remna-tg-installer.lock $helper
TimeoutStartSec=300
UNIT
 cat >/etc/systemd/system/$unit.timer <<'UNIT'
[Unit]
Description=Daily refresh of official CDN peers
[Timer]
OnCalendar=*-*-* 01:30:00
RandomizedDelaySec=5m
Persistent=true
[Install]
WantedBy=timers.target
UNIT
 "$helper"
 systemctl daemon-reload; systemctl enable --now "$unit.timer"
}

install_rkn_updates() {
 # The manager stores arbitrary hours in Moscow time; 23:00 MSK is 03:00 Barnaul.
 printf 'hours=23:00\n' >/etc/rkn-guard-update.conf
 chmod 600 /etc/rkn-guard-update.conf
 {
  printf '#!/usr/bin/env bash\nset -euo pipefail\n'
  declare -p RKN_URLS
  cat <<'SH'
exec 9>/run/lock/remna-cdn-rkn-refresh.lock
flock -w 240 9
if [[ -f /etc/rkn-guard-sources.list ]]; then
 RKN_URLS=()
 while IFS= read -r url || [[ -n $url ]]; do
  url=${url%%#*}
  url="${url#"${url%%[![:space:]]*}"}"
  url="${url%"${url##*[![:space:]]}"}"
  [[ -z $url ]] || RKN_URLS+=("$url")
 done </etc/rkn-guard-sources.list
fi
args=()
for url in "${RKN_URLS[@]}"; do args+=(-u "$url"); done
case "${1:-}" in
 --reapply) exec /usr/local/bin/rkn-guard full --firewall nftables --enable-logging --managed-lists "${args[@]}" ;;
 '') exec /usr/local/bin/rkn-guard update --managed-lists "${args[@]}" ;;
 *) exit 2 ;;
esac
SH
 } >/usr/local/sbin/remna-cdn-rkn-refresh
 chmod 755 /usr/local/sbin/remna-cdn-rkn-refresh
 cat >/etc/systemd/system/remna-cdn-rkn-boot.service <<'UNIT'
[Unit]
Description=Restore CDN RKN protection after reboot
After=network-online.target
Wants=network-online.target
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/remna-cdn-rkn-refresh --reapply
RemainAfterExit=yes
TimeoutStartSec=300
[Install]
WantedBy=multi-user.target
UNIT
 cat >/etc/systemd/system/rkn-guard-update.service <<'UNIT'
[Unit]
Description=Refresh configured RKN lists without resetting counters
After=network-online.target
Wants=network-online.target
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/remna-cdn-rkn-refresh
TimeoutStartSec=300
UNIT
 cat >/etc/systemd/system/rkn-guard-update.timer <<'UNIT'
[Unit]
Description=Daily RKN lists update at 03:00 Barnaul
[Timer]
OnCalendar=*-*-* 03:00:00 Asia/Barnaul
Persistent=true
[Install]
WantedBy=timers.target
UNIT
 systemctl daemon-reload
 systemctl enable remna-cdn-rkn-boot.service
 systemctl enable --now rkn-guard-update.timer
}

install_rkn_manager() {
 local manager; manager=$(mktemp "$STATE/rkn-manager.XXXXXX")
 download "https://raw.githubusercontent.com/Flecksis/rkn-guard/$RKN_MANAGER/install.sh" "$manager"
 bash -n "$manager"
 install -m 755 "$manager" /opt/rkn-guard-manager.sh
 printf '#!/usr/bin/env bash\nexec /opt/rkn-guard-manager.sh "$@"\n' >/usr/local/bin/rkn
 chmod 755 /usr/local/bin/rkn
 rm -f "$manager"
}

install_rkn() {
 [[ $(uname -m) == x86_64 ]] || die 'Закреплённый релиз rkn-guard в этой версии установщика рассчитан на amd64.'
 if command -v rkn-guard >/dev/null && [[ ! -f $STATE/rkn-installed ]]; then die 'Уже установлен внешний rkn-guard. Его конфигурация не изменена.'; fi
 if [[ -f $STATE/rkn-installed ]]; then
  [[ -x /usr/local/bin/rkn-guard ]] || die 'Отсутствует бинарный файл rkn-guard; сначала восстановите установку.'
  install_rkn_manager
  install_rkn_updates
  sync_cdn_rkn_exceptions
  systemctl start rkn-guard-update.service
  rkn-guard firewall-status
  info 'Обновление RKN проверено. Управление: rkn; журнал: journalctl -u rkn-guard-update.service'
  return
 fi
 [[ -n $PANEL_IP ]] || ask PANEL_IP 'IPv4 панели Remnawave для исключения rkn-guard' ''
 python3 - "$PANEL_IP" <<'PY'
import ipaddress,sys
p=ipaddress.ip_address(sys.argv[1]);assert p.version==4 and p.is_global
PY
 apt-get install -y -qq nftables rsyslog logrotate
 local tmp; tmp=$(mktemp -d "$STATE/rkn.XXXXXX")
 download "https://github.com/Flecksis/rkn-guard/releases/download/$RKN_VERSION/rkn-guard-linux-amd64" "$tmp/rkn-guard"
 printf '%s  %s\n' "$RKN_SHA" "$tmp/rkn-guard" | sha256sum -c -
 chmod 755 "$tmp/rkn-guard"; "$tmp/rkn-guard" --version
 install -m 755 "$tmp/rkn-guard" /usr/local/bin/rkn-guard
 install_rkn_manager
 rkn-guard firewall-select nftables
 export PANEL_IP NODE_PORT BACKEND_PORT PROVIDER
 python3 - "$STATE" <<'PY'
import os,pathlib,json,subprocess,datetime,ipaddress,sys
state=pathlib.Path(sys.argv[1]);backup=state/'backups'/('rkn-'+datetime.datetime.now(datetime.timezone.utc).strftime('%Y%m%dT%H%M%S'));backup.mkdir(parents=True)
(backup/'nftables.txt').write_bytes(subprocess.check_output(['nft','list','ruleset']))
ssh=os.environ.get('SSH_CONNECTION','').split()
if not ssh:raise SystemExit('Для rkn-guard запустите установщик в SSH-сеансе.')
ipaddress.ip_address(ssh[0]);port=int(ssh[3])
entries=[{'ip':ssh[0],'protocol':'tcp','port':port},{'ip':os.environ['PANEL_IP'],'protocol':'tcp','port':int(os.environ['NODE_PORT'])},{'ip':'127.0.0.1','protocol':'tcp','port':int(os.environ['BACKEND_PORT'])}]
trusted=state/'trusted-cdn.json'
if trusted.exists():
 ips=json.loads(trusted.read_text())
 entries += [{'ip':x,'protocol':'tcp','port':origin_port} for x in ips for origin_port in ((80,443) if os.environ['PROVIDER']=='yandex' else ((80,) if os.environ['PROVIDER']=='vk' else (443,)))]
 if os.environ['PROVIDER'] in ('vk','yandex'):(state/'rkn-cdn-peers.json').write_text(json.dumps(ips))
p=pathlib.Path('/etc/rkn-guard/exceptions.json');p.parent.mkdir(exist_ok=True)
old=json.loads(p.read_text()) if p.exists() else []
for e in entries:
 if e not in old:old.append(e)
p.write_text(json.dumps(old));p.chmod(0o600)
PY
 systemctl enable --now rsyslog
 systemd-run --unit=remna-tg-rkn-rollback --on-active=10min /usr/local/bin/rkn-guard uninstall --yes
 local args=() url
 for url in "${RKN_URLS[@]}"; do args+=(-u "$url"); done
 rkn-guard full --firewall nftables --enable-logging --managed-lists "${args[@]}"
 rkn-guard firewall-status
 if [[ -n $CDN ]]; then curl -fsS --max-time 15 "https://$CDN/" >/dev/null; fi
 info 'rkn-guard включён. Откройте НОВОЙ SSH-сессией этот VPS и проверьте доступ.'
 if confirm 'Новый SSH-сеанс и сайт работают? Отменить автоматический откат?'; then
  systemctl stop remna-tg-rkn-rollback.timer; touch "$STATE/rkn-installed"
  install_rkn_updates
 else die 'Откат rkn-guard сработает через 10 минут. Не закрывайте текущую SSH-сессию.'; fi
 rm -f "$tmp/rkn-guard" "$tmp/manager.sh"; rmdir "$tmp"
}

show_instructions() {
 if [[ -n $ORIGIN && -n $CDN && -n $PANEL_IP ]]; then
  [[ -n $TAG ]] || TAG=${PROVIDER^^}_XHTTP_$(printf '%s' "$ORIGIN" | tr '.-' '__')
  generate_bundle "$BUNDLE"
  cat "$BUNDLE/NEXT-STEPS.txt"
  printf '\n===== СЕРВЕРНЫЙ ПРОФИЛЬ =====\n'; cat "$BUNDLE/xray-profile.json"
  printf '\n===== XHTTP EXTRA ДЛЯ HOST =====\n'; cat "$BUNDLE/xhttp-host-extra.json"
  printf '\n===== XRAY JSON RU obhod (ПРИМЕР КЛИЕНТА) =====\n'; cat "$BUNDLE/xray-json-ru-obhod.json"
  printf '\nВсе инструкции и JSON сохранены в %s\n' "$BUNDLE"
 else info 'Параметры ноды ещё не заданы. Для установки ноды выберите пункт 1.'; fi
}
wait_for_cdn() {
 local answer
 CDN_READY=0
 while true; do
  read -r -p 'После настройки DNS, сертификата и кеша нажмите Enter для проверки CDN (0 — сохранить и выйти): ' answer </dev/tty || return 0
  if [[ $answer == 0 ]]; then info 'Настройка приостановлена. Нода сохранена; защиту можно продолжить повторным запуском.'; return 0; fi
  if [[ ${1:-} == --check-ip ]]; then
   if ! verify_cdn; then info 'Проверка CDN не пройдена. Исправьте указанные настройки и нажмите Enter для повторной проверки.'; continue; fi
  else
   if ! check_cdn_tls; then info 'Исправьте сертификат или DNS в кабинете CDN и повторите проверку.'; continue; fi
  fi
  if ! curl --disable -fsS --connect-timeout 5 --max-time 15 "https://$ORIGIN/" >/dev/null; then
   info "Источник https://$ORIGIN/ недоступен. Проверьте DNS источника, Nginx и сертификат; затем повторите проверку."; continue
  fi
  if ! curl --disable -fsS --connect-timeout 5 --max-time 15 "https://$CDN/" >/dev/null; then
   info "CDN https://$CDN/ недоступен. Проверьте персональный домен, привязку сертификата, HTTPS через CNAME и статус ACTIVE; затем повторите проверку."; continue
  fi
  CDN_READY=1
  info 'Источник, сертификат CDN и передача запросов проверены.'
  return 0
 done
}
configure_cdn_step() {
 show_instructions
 selectel_certificate_step
 info "Создайте ресурс в кабинете $PROVIDER по инструкции выше."
 wait_for_cdn "${1:-}"
}
install_workflow() {
 local want_filter want_rkn filter_label=нет rkn_label=нет choice
 if [[ ! -f $CONFIG ]]; then
  printf '\n1) Yandex Cloud CDN\n2) VK Cloud CDN\n3) Selectel CDN\n'
  ask choice 'Выберите CDN' 2
  case "$choice" in
   1) PROVIDER=yandex ;;
   2) PROVIDER=vk ;;
   3) PROVIDER=selectel ;;
   *) die 'Выберите 1, 2 или 3.' ;;
  esac
  provider_defaults
 else info "Сохранённый CDN: $PROVIDER"; fi
 choose_component want_filter 'Установить мобильный фильтр'
 choose_component want_rkn 'Установить rkn-guard'
 install_node
 if [[ $want_filter == 1 || $want_rkn == 1 ]]; then configure_cdn_step --check-ip; else configure_cdn_step; fi
 [[ $CDN_READY == 1 ]] || return 0
 if [[ $want_filter == 1 ]]; then install_filter --verified; filter_label=да; fi
 if [[ $want_rkn == 1 ]]; then install_rkn; rkn_label=да; fi
 if [[ $want_filter == 1 || $want_rkn == 1 ]]; then install_vk_cdn_updates; fi
 if [[ $want_filter == 1 ]]; then install_selectel_peer_updates; fi
 show_instructions
 printf '\nГотово. Нода и CDN: установлены/проверены. Мобильный фильтр выбран: %s. rkn-guard выбран: %s.\n' "$filter_label" "$rkn_label"
}
diagnostics() {
 command -v nginx >/dev/null && nginx -t
 command -v docker >/dev/null && docker ps --format '{{.Names}} {{.Status}}'
 ss -lntp
 if [[ -n $ORIGIN ]]; then curl -sS --max-time 10 -o /dev/null -w 'Источник HTTPS: %{http_code}\n' "https://$ORIGIN/"; fi
 if [[ -n $CDN ]]; then curl -sS --max-time 10 -o /dev/null -w 'CDN HTTPS: %{http_code}\n' "https://$CDN/"; fi
 if command -v rkn-guard >/dev/null; then rkn-guard firewall-status; fi
}
usage() {
 cat <<'HELP'
Remnawave + CDN installer 1.2.3 — Yandex / VK Cloud / Selectel
Ubuntu 24.04 LTS, root, интерактивная SSH-сессия.
Запуск: bash install-cdn-node.sh
Также поддерживается bash <(curl -fsSL URL_ЭТОГО_ФАЙЛА).
--help                  справка без установки
--render-example DIR [yandex|vk|selectel]    JSON и инструкции без установки (по умолчанию vk)
--instructions          показать сохранённые инструкции и JSON
--check                 диагностика установленной ноды
--selectel-cert         выпуск DNS-01 либо выбор существующего сертификата Selectel
--rkn                   установить или проверить обновление RKN для этой ноды
--verify-cdn            повторить проверку CDN и обновить установленный фильтр
Один пункт установки: «Установить ноду с CDN и защитой».
Внутри: мобильный фильтр — да/нет; rkn-guard — да/нет.
Нода ставится на чистый сервер. Фильтр можно добавить отдельно к существующему
Nginx, указав файл конфигурации и путь XHTTP. Compose чужой ноды не меняется.
HELP
}
main() {
 case "${1:-}" in
  --help|-h) usage; return ;;
  --render-example)
   [[ $# == 2 || $# == 3 ]] || die 'Укажите каталог и опционально провайдера.'
   PROVIDER=${3:-vk}; provider_defaults
   ORIGIN=origin.example.com; CDN=cdn.example.com; PANEL_IP=203.0.113.10; TAG=${PROVIDER^^}_XHTTP_EXAMPLE
   generate_bundle "$2"; return ;;
  ''|--instructions|--check|--verify-cdn|--rkn|--selectel-cert|--refresh-selectel) ;;
  *) die 'Неизвестный аргумент. Используйте --help.' ;;
 esac
 [[ $EUID == 0 ]] || die 'Запустите от root.'
 if [[ ${1:-} == --refresh-selectel ]]; then
  exec 9>/run/lock/remna-selectel-refresh.lock; flock -n 9 || return 0
  load_config; refresh_selectel_peers; return
 fi
 [[ -r /dev/tty ]] || die 'Нужна интерактивная SSH-сессия.'
 . /etc/os-release
 [[ $ID == ubuntu && $VERSION_ID == 24.04 ]] || die 'Поддерживается Ubuntu 24.04 LTS.'
 install -d -m 700 "$STATE" "$STATE/backups"
 exec 9>/run/lock/remna-tg-installer.lock; flock -n 9 || die 'Уже выполняется другой экземпляр.'
 exec 8>/run/lock/remna-selectel-refresh.lock
 if ! flock -n 8; then info 'Ожидание завершения фоновой проверки CDN…'; flock -w 120 8 || die 'Фоновая проверка CDN не завершилась; повторите запуск позже.'; fi
 packages; load_config
 case "${1:-}" in
  --instructions) show_instructions; return ;;
  --check) diagnostics; return ;;
  --selectel-cert)
   [[ $PROVIDER == selectel && -n $CDN ]] || die 'Нужны сохранённые настройки Selectel и клиентский домен.'
   selectel_certificate_step; return ;;
  --rkn)
   [[ -f $CONFIG ]] || die 'Сначала настройте ноду через установщик.'
   verify_cdn
   if [[ -f /etc/nginx/conf.d/20-remna-tg-mobile.conf ]]; then install_filter --verified; fi
   install_rkn
   if [[ $PROVIDER == vk || $PROVIDER == yandex ]]; then install_vk_cdn_updates; fi
   return ;;
  --verify-cdn)
   wait_for_cdn --check-ip
   [[ $CDN_READY == 1 ]] || return 0
   if [[ -f /etc/nginx/conf.d/20-remna-tg-mobile.conf ]]; then install_filter --verified; fi
   sync_cdn_rkn_exceptions
   if [[ $PROVIDER == selectel && -f /etc/nginx/conf.d/20-remna-tg-mobile.conf ]]; then install_selectel_peer_updates; fi
   if [[ $PROVIDER == vk || $PROVIDER == yandex ]]; then install_vk_cdn_updates; fi
   return ;;
 esac
 while true; do
  printf '\n=== Remnawave + CDN %s ===\n1) Установить ноду с CDN и защитой\n0) Выход\n' "$INSTALLER_VERSION"
  local choice; ask choice 'Выбор' 1
  case "$choice" in
   1)
    install_workflow
    return ;;
   0) return ;;
   *) printf 'Выберите пункт 1 или 0.\n' ;;
  esac
 done
}
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main "$@"; fi
