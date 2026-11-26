#!/usr/bin/env bash
# Remnawave + CDN. Ubuntu 24.04 LTS. Version 1.0.0
# Site archives and mobile ASN lists: maninmv-creator/remnanode-installer.
# Optional scanner protection: Flecksis/rkn-guard (MIT), pinned release.
set -Eeuo pipefail
umask 077
VERSION=1.0.0
PROVIDER=turtleguard
STATE=/var/lib/remna-tg-installer
CONFIG=$STATE/config.json
NODE_DIR=/opt/remnanode
BUNDLE=/opt/remnanode/turtleguard
SITE_COMMIT=78f7c8b553eba74ef4ada83e5580d8838894675d
SITE_BASE=https://raw.githubusercontent.com/maninmv-creator/remnanode-installer/$SITE_COMMIT
MOBILE_SOURCE=https://raw.githubusercontent.com/maninmv-creator/remnanode-installer/b28753b1a4f0d33b31f42fb28d54bd8d5a8401cf/install-yandex-cdn.sh
MOBILE_SHA=8b86463403a787a52715911d0a2eaa98808c00bc6e5846dbaa482e27a165d9cc
RKN_VERSION=v4.0.1
RKN_SHA=0477e839af90f31976e20f290df9c02c5f1bea4a26acc0c4a6db8f6f0894d8b4
RKN_MANAGER=fce03d70d394f1fa262625e09f71f0f543ea43dd
ORIGIN= CDN= PANEL_IP= NGINX_FILE= TAG= SITE_URL= EMAIL=
NODE_PORT=2222
BACKEND_PORT=10085
VPN_PATH=/content/media/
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
 TAG=${TAG:-TG_XHTTP_$(printf '%s' "$ORIGIN" | tr '.-' '__')}
 validate_settings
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
host=f"""ПРОФИЛЬ: отдельный профиль TG CDN, inbound {d['TAG']}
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
cdn_steps=f"""2. СОЗДАНИЕ CDN В КАБИНЕТЕ TURTLEGUARD
Откройте https://turtleguard.cloud/panel/cdn/new
Источник: {d['ORIGIN']}; порт 443; префикс /; Забирать по HTTPS — включить.
Название произвольное. Адрес ресурса можно сгенерировать; запишите выданное
имя вида ИМЯ.cdn.turtleguard.cloud. В разделе Имена добавьте {d['CDN']}.
У DNS-провайдера создайте CNAME с {d['CDN']} на ВЫДАННОЕ имя CDN,
TTL 300. Значение без https:// и без /. TXT для этой CNAME-привязки не нужен.
У DNS-провайдера не включайте дополнительное проксирование поверх CNAME CDN
(например, в Cloudflare используйте DNS only / серое облако).
Не меняйте A-запись {d['ORIGIN']} на CDN: иначе получится петля.
Дождитесь в Имена статуса Работает / сертификат выпущен. Выпуск автоматический.
В Настройки: кеш на узлах ВЫКЛЮЧИТЬ для VPN, не ограничивать передачу
GET, query string и заголовка X-Playback-Token. Эти параметры несут данные XHTTP.
Не включайте CAPTCHA/JS challenge на {d['VPN_PATH']}.
TLS/SNI соединения с источником должен соответствовать {d['ORIGIN']}.
Проверьте https://{d['ORIGIN']}/ и https://{d['CDN']}/ — сайт должен открываться.
CDN платный: проверяйте тариф и задайте подходящий лимит трафика в кабинете.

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

Вариант из инструкции с внешним Certbot — выпуск через DNS-01 и загрузка
собственного сертификата. Запустите на сервере с Certbot:
  certbot certonly --manual --preferred-challenges dns -d {d['CDN']}
Добавьте у DNS-провайдера TXT для _acme-challenge.{d['CDN']} со свежим значением
из текущего запуска Certbot. Если DNS-панель сама дописывает зону example.com
и домен — cdn.example.com, в поле имени укажите _acme-challenge.cdn.
Дождитесь появления TXT в публичном DNS и только затем продолжите в Certbot.
Файлы validation и issue.log из примера относятся к отдельному скрипту.
Обычный Certbot показывает значение в терминале и не создаёт эти файлы.
Загрузите fullchain.pem и privkey.pem для {d['CDN']} через «Загрузить собственный
сертификат» в Selectel. При ручном DNS-01 запланируйте повторный выпуск
и загрузку обновлённого сертификата до истечения срока.

После любого из двух вариантов откройте карточку ресурса → «Сертификаты».
Включите «Раздача по HTTPS через CNAME» (в интерфейсе также может называться
«Раздача по HTTPS через персональный домен»), выберите сертификат и примените.
Дождитесь ACTIVE и проверьте https://{d['CDN']}/ перед продолжением установки.
Для XHTTP отключите кеш на {d['VPN_PATH']}, сохраните query string и заголовки XHTTP.
Проверьте HTTPS источника и клиентского имени. Фильтр проверяет X-Real-IP.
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
Для XHTTP отключите кеш на {d['VPN_PATH']}, сохраните query string и заголовки XHTTP.
Проверьте HTTPS источника и клиентского домена.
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
Не добавляйте 0.0.0.0/0 в доверенные прокси.

4. ПРОФИЛЬ В REMNAWAVE
Профили конфигурации → создать отдельный профиль, например TG CDN RU obhod.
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
502 origin_unreachable — проверить источник, HTTPS:443 и запущенный nginx.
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
Исключения: текущий SSH-клиент, панель на управляющем порту и проверенные узлы CDN:443.
После смены CDN обновите доверенные IP через --verify-cdn и исключения rkn-guard при необходимости.
Rkn-guard устанавливается только при ответе да на соответствующий вопрос.
Меню управления — sudo rkn. Резервные копии — /var/lib/remna-tg-installer/backups.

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
  '  0) Простая страница ok (по умолчанию)' \
  '  1) Радио — КВН от дяди Миши' \
  '  2) Игра «Курятник»' \
  '  3) Клипотека' \
  '  4) Радио — оригинальный шаблон' \
  '  r) Случайный шаблон' \
  '  u) Свой ZIP по ссылке'
 local choice
 local archives=(radio.zip eggs.zip tube.zip radio-original.zip)
 while true; do
  ask choice 'Выбор' 0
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
 export ORIGIN CDN BACKEND_PORT VPN_PATH NGINX_FILE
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

adopt_settings() {
 if [[ -z $ORIGIN || -z $CDN || -z $PANEL_IP ]]; then settings; fi
 if [[ -z $NGINX_FILE ]]; then ask NGINX_FILE 'Полный путь существующего файла Nginx с VPN location' "/etc/nginx/sites-available/$ORIGIN"; fi
 python3 - "$NGINX_FILE" "$VPN_PATH" <<'PY'
import pathlib,sys,re
p=pathlib.Path(sys.argv[1]).resolve()
if not p.is_relative_to('/etc/nginx') or not p.is_file():raise SystemExit('Нужен существующий файл внутри /etc/nginx.')
if not re.search(r'location\s+(?:\^~\s+)?'+re.escape(sys.argv[2])+r'\s*\{',p.read_text()):raise SystemExit('В конфигурации не найден нужный VPN location.')
PY
 save_config
}

verify_cdn() {
 adopt_settings
 export ORIGIN CDN VPN_PATH NGINX_FILE PROVIDER
 python3 - "$STATE" <<'PY'
import pathlib,os,json,secrets,subprocess,urllib.request,socket,ipaddress
state=pathlib.Path(__import__('sys').argv[1]);p=pathlib.Path(os.environ['NGINX_FILE']);original=p.read_text()
path='/_remna_tg_probe_'+secrets.token_hex(12)
location=' location = '+path+' { default_type text/plain; add_header Cache-Control "no-store" always; return 200 "$realip_remote_addr|'+('$http_x_real_ip' if os.environ['PROVIDER']=='selectel' else '$http_x_forwarded_for')+'\\n"; }\n'
# Insert into the server listening on 443, without trusting any new address yet.
import re
matches=[]
for m in re.finditer(r'\bserver\s*\{',original):
 start=m.end();depth=1;i=start
 while i<len(original) and depth:
  if original[i]=='{':depth+=1
  elif original[i]=='}':depth-=1
  i+=1
 block=original[start:i]
 if re.search(r'listen\s+[^;]*\b443\b',block) and os.environ['ORIGIN'] in block:matches.append(start)
if len(matches)!=1:raise SystemExit('Не удалось однозначно найти HTTPS server источника.')
trusted=set()
def curl(url,*args):
 return subprocess.check_output(['curl','--disable','-fsS','--retry','3','--retry-all-errors','--retry-delay','1','--retry-max-time','30','--connect-timeout','5','--max-time','15',*args,url],stderr=subprocess.DEVNULL).decode().strip()
try:
 p.write_text(original[:matches[0]]+'\n'+location+original[matches[0]:]);subprocess.run(['nginx','-t'],check=True);subprocess.run(['systemctl','reload','nginx'],check=True)
 origin=os.environ['ORIGIN'];cdn=os.environ['CDN']
 # systemctl reload is asynchronous: readiness is polled with a bounded timeout.
 import time
 deadline=time.monotonic()+8
 while True:
  try:
   direct=curl('https://'+origin+path);ip=direct.split('|')[0];ipaddress.ip_address(ip);break
  except Exception:
   if time.monotonic()>=deadline:raise
   time.sleep(.25)
 ips=sorted({r[4][0] for r in socket.getaddrinfo(cdn,443,socket.AF_INET)})
 if not ips or len(ips)>16:raise SystemExit('Неожиданный список IPv4 CDN.')
 for edge in ips:
  normal=curl('https://'+cdn+path,'--resolve',cdn+':443:'+edge)
  forged=curl('https://'+cdn+path,'--resolve',cdn+':443:'+edge,'-H','X-Forwarded-For: 8.8.8.8, 1.1.1.1','-H','X-Real-IP: 8.8.4.4')
  a=normal.split('|');b=forged.split('|')
  def client(parts):
   if len(parts)!=2:return ''
   return parts[1].split(',')[-1].strip() if os.environ['PROVIDER']=='yandex' else parts[1]
  if client(a)!=ip or client(b)!=ip:raise SystemExit('CDN не передаёт проверяемый IP клиента. Фильтр не включён.')
  for peer in (a[0],b[0]):
   parsed=ipaddress.ip_address(peer)
   if not parsed.is_global or peer==ip:raise SystemExit('Источник не видит отдельный публичный адрес CDN.')
   trusted.add(peer)
 if not trusted:raise SystemExit('Не определены адреса CDN.')
 f=state/'trusted-cdn.json';f.write_text(json.dumps(sorted(trusted)));f.chmod(0o600)
 print('Проверены egress-IP CDN:',', '.join(sorted(trusted)))
finally:
 p.write_text(original);subprocess.run(['nginx','-t'],check=True);subprocess.run(['systemctl','reload','nginx'],check=True)
PY
}

install_filter() {
 adopt_settings
 info "Создайте CDN и сертификат для $CDN по NEXT-STEPS.txt. Кеш VPN должен быть выключен."
 if [[ ${1:-} != --verified ]]; then
  confirm 'CDN уже настроен и сайт по клиентскому домену открывается?' || { info 'Фильтр пока не включён. Повторите установку после настройки CDN.'; return; }
  verify_cdn
 fi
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
 export NGINX_FILE VPN_PATH PROVIDER
 python3 - "$STATE" <<'PY'
import pathlib,os,json,sys,re,datetime,subprocess
state=pathlib.Path(sys.argv[1]);p=pathlib.Path(os.environ['NGINX_FILE']);original=p.read_text()
backup=state/'backups'/('mobile-'+datetime.datetime.now(datetime.timezone.utc).strftime('%Y%m%dT%H%M%S'));backup.mkdir(parents=True)
(backup/'nginx.conf').write_text(original)
conf=pathlib.Path('/etc/nginx/conf.d/20-remna-tg-mobile.conf');prev=conf.read_text() if conf.exists() else None
trust=pathlib.Path('/etc/nginx/remna-tg-mobile/trusted-realip.conf');oldtrust=trust.read_text() if trust.exists() else None
ips=json.loads((state/'trusted-cdn.json').read_text())
trusttext='# Verified CDN addresses only.\n'+''.join('set_real_ip_from '+ip+';\n' for ip in ips)+'real_ip_header X-Forwarded-For;\nreal_ip_recursive on;\n'
if os.environ['PROVIDER']=='selectel':trusttext=trusttext.replace('X-Forwarded-For','X-Real-IP')
if os.environ['PROVIDER']=='yandex':trusttext=trusttext.replace('real_ip_recursive on','real_ip_recursive off')
text='# Managed by remna-tg installer.\ngeo $remote_addr $remna_tg_mobile_allowed {\n default 0;\n include /etc/nginx/remna-tg-mobile/ranges.conf;\n}\n'
pattern=r'(location\s+(?:\^~\s+)?'+re.escape(os.environ['VPN_PATH'])+r'\s*\{)'
updated=original
if '# remna-tg-mobile-gate' not in original:
 updated,n=re.subn(pattern,r'\1\n  # remna-tg-mobile-gate\n  if ($remna_tg_mobile_allowed = 0) { return 403; }',original)
 if n!=1:raise SystemExit('VPN location найден не один раз.')
marker=' include /etc/nginx/remna-tg-mobile/trusted-realip.conf;'
if marker not in updated:
 # Include at server scope immediately before the VPN location.
 updated,n=re.subn(r'(?m)^(\s*location\s+(?:\^~\s+)?'+re.escape(os.environ['VPN_PATH'])+r'\s*\{)',marker+'\n'+r'\1',updated)
 if n!=1:raise SystemExit('Не удалось добавить доверие CDN в server scope.')
try:
 conf.write_text(text);conf.chmod(0o644);trust.write_text(trusttext);trust.chmod(0o644);p.write_text(updated)
 subprocess.run(['nginx','-t'],check=True);subprocess.run(['systemctl','reload','nginx'],check=True)
except Exception:
 p.write_text(original)
 if prev is None:conf.unlink(missing_ok=True)
 else:conf.write_text(prev)
 if oldtrust is None:trust.unlink(missing_ok=True)
 else:trust.write_text(oldtrust)
 raise
print('Фильтр включён. Резервная копия:',backup)
PY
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

install_rkn() {
 [[ $(uname -m) == x86_64 ]] || die 'Закреплённый релиз rkn-guard в этой версии установщика рассчитан на amd64.'
 if command -v rkn-guard >/dev/null && [[ ! -f $STATE/rkn-installed ]]; then die 'Уже установлен внешний rkn-guard. Его конфигурация не изменена.'; fi
 if [[ -f $STATE/rkn-installed ]]; then info 'rkn-guard уже установлен. Управление: rkn'; return; fi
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
 download "https://raw.githubusercontent.com/Flecksis/rkn-guard/$RKN_MANAGER/install.sh" "$tmp/manager.sh"
 bash -n "$tmp/manager.sh"
 install -m 755 "$tmp/rkn-guard" /usr/local/bin/rkn-guard
 install -m 755 "$tmp/manager.sh" /opt/rkn-guard-manager.sh
 printf '#!/usr/bin/env bash\nexec /opt/rkn-guard-manager.sh "$@"\n' >/usr/local/bin/rkn
 chmod 755 /usr/local/bin/rkn
 rkn-guard firewall-select nftables
 export PANEL_IP NODE_PORT BACKEND_PORT
 python3 - "$STATE" <<'PY'
import os,pathlib,json,subprocess,datetime,ipaddress,sys
state=pathlib.Path(sys.argv[1]);backup=state/'backups'/('rkn-'+datetime.datetime.now(datetime.timezone.utc).strftime('%Y%m%dT%H%M%S'));backup.mkdir(parents=True)
(backup/'nftables.txt').write_bytes(subprocess.check_output(['nft','list','ruleset']))
ssh=os.environ.get('SSH_CONNECTION','').split()
if not ssh:raise SystemExit('Для rkn-guard запустите установщик в SSH-сеансе.')
ipaddress.ip_address(ssh[0]);port=int(ssh[3])
entries=[{'ip':ssh[0],'protocol':'tcp','port':port},{'ip':os.environ['PANEL_IP'],'protocol':'tcp','port':int(os.environ['NODE_PORT'])},{'ip':'127.0.0.1','protocol':'tcp','port':int(os.environ['BACKEND_PORT'])}]
trusted=state/'trusted-cdn.json'
if trusted.exists():entries += [{'ip':x,'protocol':'tcp','port':443} for x in json.loads(trusted.read_text())]
p=pathlib.Path('/etc/rkn-guard/exceptions.json');p.parent.mkdir(exist_ok=True)
old=json.loads(p.read_text()) if p.exists() else []
for e in entries:
 if e not in old:old.append(e)
p.write_text(json.dumps(old));p.chmod(0o600)
PY
 systemctl enable --now rsyslog
 systemd-run --unit=remna-tg-rkn-rollback --on-active=10min /usr/local/bin/rkn-guard uninstall --yes
 rkn-guard full --firewall nftables --enable-logging --managed-lists \
  -u https://raw.githubusercontent.com/shadow-netlab/traffic-guard-lists/refs/heads/main/public/government_networks.list \
  -u https://raw.githubusercontent.com/shadow-netlab/traffic-guard-lists/refs/heads/main/public/antiscanner.list \
  -u https://raw.githubusercontent.com/shadow-netlab/traffic-guard-lists/refs/heads/main/public/skipa.list \
  -u https://raw.githubusercontent.com/C24Be/AS_Network_List/main/blacklists/blacklist.txt \
  -u https://raw.githubusercontent.com/tread-lightly/CyberOK_Skipa_ips/main/lists/skipa_cidr.txt
 rkn panel-schedule-set interval 24
 rkn-guard firewall-status
 if [[ -n $CDN ]]; then curl -fsS --max-time 15 "https://$CDN/" >/dev/null; fi
 info 'rkn-guard включён. Откройте НОВОЙ SSH-сессией этот VPS и проверьте доступ.'
 if confirm 'Новый SSH-сеанс и сайт работают? Отменить автоматический откат?'; then
  systemctl stop remna-tg-rkn-rollback.timer; touch "$STATE/rkn-installed"
 else die 'Откат rkn-guard сработает через 10 минут. Не закрывайте текущую SSH-сессию.'; fi
 rm -f "$tmp/rkn-guard" "$tmp/manager.sh"; rmdir "$tmp"
}

show_instructions() {
 if [[ -n $ORIGIN && -n $CDN && -n $PANEL_IP ]]; then
  [[ -n $TAG ]] || TAG=TG_XHTTP_$(printf '%s' "$ORIGIN" | tr '.-' '__')
  generate_bundle "$BUNDLE"
  cat "$BUNDLE/NEXT-STEPS.txt"
  printf '\n===== СЕРВЕРНЫЙ ПРОФИЛЬ =====\n'; cat "$BUNDLE/xray-profile.json"
  printf '\n===== XHTTP EXTRA ДЛЯ HOST =====\n'; cat "$BUNDLE/xhttp-host-extra.json"
  printf '\n===== XRAY JSON RU obhod (ПРИМЕР КЛИЕНТА) =====\n'; cat "$BUNDLE/xray-json-ru-obhod.json"
  printf '\nВсе инструкции и JSON сохранены в %s\n' "$BUNDLE"
 else info 'Параметры ноды ещё не заданы. Для установки ноды выберите пункт 1.'; fi
}
configure_cdn_step() {
 show_instructions
 info "Создайте ресурс в кабинете $PROVIDER по инструкции выше."
 read -r -p 'После настройки DNS, сертификата и отключения кеша нажмите Enter для проверки CDN: ' _ </dev/tty
 if [[ ${1:-} == --check-ip ]]; then verify_cdn; fi
 curl -fsS --max-time 15 "https://$ORIGIN/" >/dev/null
 curl -fsS --max-time 15 "https://$CDN/" >/dev/null
 info 'Источник и CDN проверены по HTTPS.'
}
install_workflow() {
 local want_filter want_rkn filter_label=нет rkn_label=нет choice
 if [[ ! -f $CONFIG ]]; then
  printf '\n1) Yandex Cloud CDN\n2) TurtleGuard CDN\n3) Selectel CDN\n'
  ask choice 'Выберите CDN' 2
  case "$choice" in
   1) PROVIDER=yandex; VPN_PATH=/api/uploadFile/ ;;
   2) PROVIDER=turtleguard ;;
   3) PROVIDER=selectel; VPN_PATH=/api/upload/chunk/ ;;
   *) die 'Выберите 1, 2 или 3.' ;;
  esac
 else info "Сохранённый CDN: $PROVIDER"; fi
 choose_component want_filter 'Установить мобильный фильтр'
 choose_component want_rkn 'Установить rkn-guard'
 install_node
 if [[ $want_filter == 1 || $want_rkn == 1 ]]; then configure_cdn_step --check-ip; else configure_cdn_step; fi
 if [[ $want_filter == 1 ]]; then install_filter --verified; filter_label=да; fi
 if [[ $want_rkn == 1 ]]; then install_rkn; rkn_label=да; fi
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
Remnawave + CDN installer 1.0.0
Ubuntu 24.04 LTS, root, интерактивная SSH-сессия.
Запуск: bash install-cdn-node.sh
Также поддерживается bash <(curl -fsSL URL_ЭТОГО_ФАЙЛА).
--help                  справка без установки
--render-example DIR    создать пример JSON и инструкции в DIR без установки
--instructions          показать сохранённые инструкции и JSON
--check                 диагностика установленной ноды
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
   PROVIDER=${3:-turtleguard}
   case "$PROVIDER" in selectel) VPN_PATH=/api/upload/chunk/ ;; yandex) VPN_PATH=/api/uploadFile/ ;; turtleguard) ;; *) die 'Неизвестный CDN.' ;; esac
   ORIGIN=origin.example.com; CDN=cdn.example.com; PANEL_IP=203.0.113.10; TAG=TG_XHTTP_EXAMPLE
   generate_bundle "$2"; return ;;
  ''|--instructions|--check|--verify-cdn) ;;
  *) die 'Неизвестный аргумент. Используйте --help.' ;;
 esac
 [[ $EUID == 0 ]] || die 'Запустите от root.'
 [[ -r /dev/tty ]] || die 'Нужна интерактивная SSH-сессия.'
 . /etc/os-release
 [[ $ID == ubuntu && $VERSION_ID == 24.04 ]] || die 'Поддерживается Ubuntu 24.04 LTS.'
 install -d -m 700 "$STATE" "$STATE/backups"
 exec 9>/run/lock/remna-tg-installer.lock; flock -n 9 || die 'Уже выполняется другой экземпляр.'
 packages; load_config
 case "${1:-}" in
  --instructions) show_instructions; return ;;
  --check) diagnostics; return ;;
  --verify-cdn)
   verify_cdn
   if [[ -f /etc/nginx/conf.d/20-remna-tg-mobile.conf ]]; then install_filter --verified; fi
   return ;;
 esac
 while true; do
  printf '\n=== Remnawave + CDN %s ===\n1) Установить ноду с CDN и защитой\n0) Выход\n' "$VERSION"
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
