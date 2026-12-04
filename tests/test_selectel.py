"""Selectel ACME, certificate reuse, TLS diagnostics and interactive retry regression checks."""
import contextlib
import io
import json
import os
import re
from pathlib import Path
import shutil
import shlex
import ssl
import subprocess
import tempfile
import time
import unittest
from unittest.mock import patch, MagicMock

from test_cdn_installer import ROOT, SOURCE, blocks, execute


def hook():
    namespace = {'__name__': 'test'}
    exec(compile(blocks('install_selectel_dns_hook')[0], '<auth-hook>', 'exec'), namespace)
    return namespace


class DnsTests(unittest.TestCase):
    def test_txt_value_waits_for_both_resolvers_without_changing_token(self):
        code = hook()
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp)
            (directory / 'settings.json').write_text(json.dumps({'domain': 'radiofast1.krtsdm.ru', 'zone': 'krtsdm.ru'}))
            (directory / 'validation').write_text('OLD_TOKEN')
            output = io.StringIO()
            with patch.dict(os.environ, CERTBOT_DOMAIN='radiofast1.krtsdm.ru', CERTBOT_VALIDATION='NEW_TOKEN'), patch.dict(code, visible=MagicMock(side_effect=[False, True, True, True])):
                code['authenticate'](directory, io.StringIO('\n\n'), output)
            self.assertEqual((directory / 'validation').read_text(), 'NEW_TOKEN\n')
            self.assertIn('Хост в зоне krtsdm.ru: _acme-challenge.radiofast1', output.getvalue())
            self.assertIn('Certbot не продолжен', output.getvalue())
            self.assertIn('Оба DNS-резолвера', output.getvalue())
            self.assertNotIn('OLD_TOKEN', output.getvalue())

    def test_cancel_never_continues_acme(self):
        code = hook()
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp)
            (directory / 'settings.json').write_text('{"domain":"cdn.example.com","zone":"example.com"}')
            with patch.dict(os.environ, CERTBOT_DOMAIN='cdn.example.com', CERTBOT_VALIDATION='TOKEN'), patch.dict(code, visible=MagicMock()) as state:
                with self.assertRaises(SystemExit):
                    code['authenticate'](directory, io.StringIO('0\n'), io.StringIO())
                state['visible'].assert_not_called()

    def test_dns_chunks_and_cname_are_not_mistaken_for_txt(self):
        code = hook()
        with patch('subprocess.run', return_value=subprocess.CompletedProcess([], 0, 'target.example.com.\n"AB" "CD"\n', '')):
            self.assertTrue(code['visible']('_acme-challenge.example.com', 'ABCD', '1.1.1.1'))
            self.assertFalse(code['visible']('_acme-challenge.example.com', 'target.example.com.', '1.1.1.1'))

    def test_wrong_certbot_domain_is_rejected(self):
        code = hook()
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp)
            (directory / 'settings.json').write_text('{"domain":"cdn.example.com","zone":"example.com"}')
            with patch.dict(os.environ, CERTBOT_DOMAIN='wrong.example.com', CERTBOT_VALIDATION='TOKEN'), self.assertRaises(SystemExit):
                code['authenticate'](directory, io.StringIO('\n'), io.StringIO())
            self.assertFalse((directory / 'validation').exists())


class MaintenanceTests(unittest.TestCase):
    def test_only_retiring_workers_of_the_current_master_are_signalled(self):
        import pathlib
        import signal
        real_path = pathlib.Path
        with tempfile.TemporaryDirectory() as tmp:
            directory = real_path(tmp)
            (directory / 'nginx.pid').write_text('100')
            (directory / 'retire-stale-nginx-workers').touch()
            def mapped(value):return directory / 'nginx.pid' if str(value)=='/run/nginx.pid' else real_path(value)
            processes=b'100 1 nginx: master process\n101 100 nginx: worker process\n102 100 nginx: worker process is shutting down\n103 999 nginx: worker process is shutting down\n'
            with patch('pathlib.Path', side_effect=mapped), patch('subprocess.check_output', return_value=processes), patch('os.kill') as kill, patch('time.sleep'):
                execute(blocks('retire_stale_selectel_workers')[0], [tmp])
            kill.assert_called_once_with(102, signal.SIGTERM)
            self.assertFalse((directory / 'retire-stale-nginx-workers').exists())

    def test_only_new_public_peers_are_queued_and_failed_attempts_are_throttled(self):
        import pathlib
        real_path = pathlib.Path
        with tempfile.TemporaryDirectory() as tmp:
            directory = real_path(tmp)
            log = directory / 'peers.log'
            log.write_text('10.0.0.1\n151.236.98.61\n8.8.8.8\n78.159.252.29\ninvalid\n')
            (directory / 'trusted-cdn.json').write_text('["151.236.98.61"]')
            (directory / 'selectel-peer-attempts.json').write_text('{"8.8.8.8":990}')
            def mapped(value):
                return log if str(value) == '/var/log/nginx/remna-selectel-peers.log' else real_path(value)
            with patch('pathlib.Path', side_effect=mapped), patch('time.time', return_value=1000):
                execute(blocks('refresh_selectel_peers')[0], [tmp])
            self.assertEqual(json.loads((directory / 'selectel-peer-candidates.json').read_text()), ['78.159.252.29'])

    def test_rkn_sync_failure_rolls_back_only_owned_rules(self):
        import pathlib
        real_path = pathlib.Path
        with tempfile.TemporaryDirectory() as tmp:
            directory = real_path(tmp)
            exception = directory / 'etc/rkn-guard/exceptions.json'
            exception.parent.mkdir(parents=True)
            exception.write_text('[{"ip":"8.8.8.8","protocol":"tcp","port":22}]')
            config = directory / 'etc/rkn-guard-firewall.json'
            config.write_text('{"backend":"nftables"}')
            (directory / 'trusted-cdn.json').write_text('["151.236.98.61"]')
            old = exception.read_bytes()
            def mapped(value):
                return directory / str(value).lstrip('/') if str(value).startswith('/etc/') else real_path(value)
            def run(args, **kwargs):
                if '--reapply' in args:raise RuntimeError('failed apply')
                return subprocess.CompletedProcess(args, 0)
            with patch('pathlib.Path', side_effect=mapped), patch('subprocess.check_output', return_value=b'table inet rkn_guard {}\n'), patch('subprocess.run', side_effect=run) as commands:
                with self.assertRaises(RuntimeError):execute(blocks('sync_cdn_rkn_exceptions')[0], [tmp], {'PROVIDER':'selectel'})
            self.assertEqual(exception.read_bytes(), old)
            self.assertEqual(commands.call_args_list[-1].args[0], ['nft', '-f', '-'])
            self.assertTrue(commands.call_args_list[-1].kwargs['input'].startswith(b'delete table inet rkn_guard\n'))


class TlsTests(unittest.TestCase):
    def test_selectel_shield_chain_ignores_forged_x_real_ip(self):
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp)
            config = directory / 'site.conf'
            fixed_probe='/_remna_selectel_probe_'+'a'*32
            config.write_text('server { listen 443 ssl; server_name origin.example.com; location = '+fixed_probe+' { return 200; } location / { return 200; } }\n')
            (directory / 'selectel-probe.json').write_text(json.dumps({'path':fixed_probe}))
            original = config.read_bytes()
            (directory / 'selectel-peer-candidates.json').write_text('["78.159.252.29"]')
            def run(args, **kwargs):
                if args[0] != 'curl':return subprocess.CompletedProcess(args, 0)
                if args[-1].startswith('https://origin.example.com/'):
                    return subprocess.CompletedProcess(args, 0, '13.143.129.166|||\n', '')
                forwarded = '13.143.129.166, 151.236.112.29'
                if any(str(arg).endswith(':78.159.252.29') for arg in args):forwarded = '13.143.129.166'
                real = '13.143.129.166'
                if 'X-Forwarded-For: 8.8.8.8, 1.1.1.1' in args:forwarded = '8.8.8.8, 1.1.1.1, ' + forwarded
                if 'X-Real-IP: 8.8.4.4' in args:real = '8.8.4.4'
                return subprocess.CompletedProcess(args, 0, '78.159.252.29|' + forwarded + '|' + real, '')
            env = dict(ORIGIN='origin.example.com', CDN='cdn.example.com', NGINX_FILE=str(config), PROVIDER='selectel')
            real_path = Path
            def mapped(value):return directory / 'no-live-peer-log' if str(value)=='/var/log/nginx/remna-selectel-peers.log' else real_path(value)
            with patch('pathlib.Path', side_effect=mapped), patch('socket.getaddrinfo', return_value=[(2, 1, 6, '', ('151.236.112.29', 443))]), patch('subprocess.run', side_effect=run) as commands:
                execute(blocks('verify_cdn')[0], [tmp], env)
            self.assertFalse(any(call.args[0][0] in ('nginx','systemctl') for call in commands.call_args_list))
            policy = json.loads((directory / 'cdn-ip-policy.json').read_text())
            self.assertEqual(policy['header'], 'X-Forwarded-For')
            self.assertEqual(policy['tail'], 1)
            self.assertEqual(policy['tails'], [0, 1])
            self.assertEqual(policy['source_peers'], ['151.236.112.29', '78.159.252.29'])
            self.assertEqual(json.loads((directory / 'trusted-cdn.json').read_text()), ['151.236.112.29', '78.159.252.29'])
            self.assertEqual(config.read_bytes(), original)


@unittest.skipUnless(os.name != 'nt' and shutil.which('nginx'), 'requires Linux nginx')
class SelectelFilterIntegrationTests(unittest.TestCase):
    def test_real_nginx_allows_client_and_rejects_spoofed_prefix_and_x_real_ip(self):
        import http.server
        import pathlib
        import socket
        import threading
        import urllib.request
        import urllib.error
        real_path = pathlib.Path
        seen = []
        class Backend(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                seen.append(self.headers.get('X-Real-IP'))
                self.send_response(204)
                self.end_headers()
            def log_message(self, *args):pass
        backend = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Backend)
        thread = threading.Thread(target=backend.serve_forever, daemon=True)
        thread.start()
        try:
            with tempfile.TemporaryDirectory() as tmp:
                directory = real_path(tmp)
                with socket.socket() as sock:
                    sock.bind(('127.0.0.1', 0))
                    port = sock.getsockname()[1]
                site = directory / 'site.conf'
                site.write_text('server {\n listen 127.0.0.1:'+str(port)+';\n location ^~ /vpn/ {\n proxy_pass http://127.0.0.1:'+str(backend.server_port)+';\n proxy_set_header X-Real-IP $remote_addr;\n proxy_set_header X-Forwarded-For $remote_addr;\n }\n}\n')
                (directory / 'trusted-cdn.json').write_text('["127.0.0.1","151.236.112.29"]')
                (directory / 'cdn-ip-policy.json').write_text('{"provider":"selectel","header":"X-Forwarded-For","tail":1,"source_peers":["127.0.0.1","151.236.112.29"]}')
                def mapped(value):
                    value = str(value)
                    return directory / value.lstrip('/') if value.startswith('/etc/') else real_path(value)
                for name in ('/etc/nginx/conf.d', '/etc/nginx/remna-tg-mobile'):
                    mapped(name).mkdir(parents=True)
                env = dict(PROVIDER='selectel', NGINX_FILE=str(site), VPN_PATH='/vpn/')
                with patch('pathlib.Path', side_effect=mapped), patch('subprocess.run'):
                    execute(blocks('install_filter')[-1], [tmp], env)
                mapped('/etc/nginx/remna-tg-mobile/ranges.conf').write_text('1.1.1.1/32 1;\n')
                global_config = mapped('/etc/nginx/conf.d/20-remna-tg-mobile.conf').read_text()
                main = directory / 'nginx.conf'
                text = 'pid '+str(directory / 'nginx.pid')+';\nerror_log stderr;\nevents {}\nhttp { access_log off;\n'+global_config+'\n'+site.read_text()+'\n}\n'
                main.write_text(text.replace('/etc/nginx/', str(directory / 'etc/nginx') + '/'))
                process = subprocess.Popen(['nginx', '-g', 'daemon off;', '-p', tmp+'/', '-c', str(main)], stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
                try:
                    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
                    def get(forwarded, real=''):
                        request = urllib.request.Request('http://127.0.0.1:'+str(port)+'/vpn/', headers={'X-Forwarded-For':forwarded,'X-Real-IP':real})
                        try:
                            with opener.open(request, timeout=2) as response:return response.status
                        except urllib.error.HTTPError as error:return error.code
                    deadline = time.monotonic()+5
                    while True:
                        try:
                            allowed = get('8.8.8.8, 1.1.1.1, 151.236.112.29')
                            break
                        except urllib.error.URLError:
                            if time.monotonic()>=deadline:raise
                            time.sleep(.05)
                    self.assertEqual(allowed, 204)
                    self.assertEqual(seen[-1], '1.1.1.1')
                    self.assertEqual(get('1.1.1.1, 8.8.8.8, 151.236.112.29', '1.1.1.1'), 403)
                    self.assertEqual(get('8.8.8.8, 151.236.112.29', '1.1.1.1'), 403)
                    self.assertEqual(get('', '1.1.1.1'), 403)
                    self.assertEqual(get('1.1.1.1'), 204)
                    # A new carrier CDN hop must fail closed until authenticated by the maintenance task.
                    self.assertEqual(get('8.8.8.8, 1.1.1.1'), 403)
                finally:
                    process.terminate()
                    process.communicate(timeout=5)
        finally:
            backend.shutdown()
            backend.server_close()
            thread.join(timeout=5)

class CertificateTests(unittest.TestCase):
    def test_wrong_certificate_has_actionable_error(self):
        context = MagicMock()
        context.wrap_socket.side_effect = ssl.SSLCertVerificationError('hostname mismatch')
        with patch('socket.getaddrinfo', return_value=[(2, 1, 6, '', ('151.236.112.29', 443))]), patch('socket.create_connection', return_value=MagicMock()), patch('ssl.create_default_context', return_value=context):
            with self.assertRaises(SystemExit) as error:
                execute(blocks('check_cdn_tls')[0], env={'CDN': 'radiofast1.krtsdm.ru', 'PROVIDER': 'selectel'})
        self.assertIn('radiofast1.krtsdm.ru', str(error.exception))
        self.assertIn('HTTPS через CNAME', str(error.exception))
        self.assertIn('Nginx и доверенные адреса не изменены', str(error.exception))

    def test_tls_failure_during_probe_restores_original_nginx_and_trust(self):
        # A CDN edge can change after the TLS preflight. The runtime failure must also roll back.
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp)
            config = directory / 'site.conf'
            config.write_text('server { listen 443 ssl; server_name origin.example.com; location / { return 200; } }\n')
            original = config.read_bytes()
            trust = directory / 'trusted-cdn.json'
            trust.write_text('["178.176.153.8"]')
            oldtrust = trust.read_bytes()
            def run(args, **kwargs):
                if args[0] == 'curl':
                    if args[-1].startswith('https://origin.example.com/'):
                        return subprocess.CompletedProcess(args, 0, '8.8.8.8|\n', '')
                    return subprocess.CompletedProcess(args, 60, '', 'SSL: no alternative certificate subject name matches')
                return subprocess.CompletedProcess(args, 0)
            env = dict(ORIGIN='origin.example.com', CDN='cdn.example.com', NGINX_FILE=str(config), PROVIDER='selectel')
            with patch('socket.getaddrinfo', return_value=[(2, 1, 6, '', ('151.236.112.29', 443))]), patch('subprocess.run', side_effect=run):
                with self.assertRaises(SystemExit) as error:
                    execute(blocks('verify_cdn')[0], [tmp], env)
            self.assertIn('curl 60', str(error.exception))
            self.assertEqual(config.read_bytes(), original)
            self.assertEqual(trust.read_bytes(), oldtrust)

    @unittest.skipUnless(shutil.which('openssl'), 'requires openssl')
    def test_reuse_requires_matching_hostname_and_private_key(self):
        import pathlib
        real_path = pathlib.Path
        with tempfile.TemporaryDirectory() as tmp:
            directory = real_path(tmp)
            for name, hostname in [('a-wrong-host', 'origin.example.com'), ('b-wrong-key', 'cdn.example.com'), ('c-valid', 'cdn.example.com')]:
                folder = directory / name
                folder.mkdir()
                subprocess.run(['openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '1',
                                '-subj', '/CN=' + hostname, '-addext', 'subjectAltName=DNS:' + hostname,
                                '-keyout', str(folder / 'privkey.pem'), '-out', str(folder / 'fullchain.pem')], check=True, capture_output=True)
            shutil.copyfile(directory / 'a-wrong-host/privkey.pem', directory / 'b-wrong-key/privkey.pem')
            def mapped(value):
                return directory if str(value) == '/etc/letsencrypt/live' else real_path(value)
            namespace = {'__name__': 'test'}
            output = io.StringIO()
            with patch('pathlib.Path', side_effect=mapped), patch('sys.argv', ['embedded', 'cdn.example.com']), contextlib.redirect_stdout(output):
                exec(compile(blocks('find_selectel_certificate')[0], '<finder>', 'exec'), namespace)
            self.assertEqual(output.getvalue().splitlines(), [str(directory / 'c-valid/fullchain.pem'), str(directory / 'c-valid/privkey.pem')])


@unittest.skipUnless(os.name != 'nt' and shutil.which('bash'), 'requires Linux bash')
class InteractiveTests(unittest.TestCase):
    def bash(self, text, input=''):
        return subprocess.run(['bash', '-c', 'source ' + shlex.quote(str(ROOT / 'install-cdn-node.sh')) + '\n' + text], input=input, capture_output=True, text=True, timeout=15)

    def wait_function(self):
        body = SOURCE.split('\nwait_for_cdn() {', 1)[1].split('\nconfigure_cdn_step() {', 1)[0]
        return 'wait_for_cdn() {' + body.replace('/dev/tty', '/dev/stdin')

    def test_tls_failure_can_be_corrected_in_same_installation(self):
        text = self.wait_function() + '''
attempts=0
verify_cdn() { attempts=$((attempts+1)); if [[ $attempts == 1 ]]; then echo 'curl 60: исправьте сертификат' >&2; return 1; fi; }
curl() { return 0; }
wait_for_cdn --check-ip
[[ $CDN_READY == 1 && $attempts == 2 ]]
echo CONTINUED
'''
        result = self.bash(text, '\n\n')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('CONTINUED', result.stdout)
        self.assertIn('повторной проверки', result.stdout)
        self.assertNotIn('Сбой в строке', result.stderr)

    def test_cancel_after_error_preserves_pause(self):
        text = self.wait_function() + '''
verify_cdn() { return 1; }
curl() { echo UNEXPECTED; return 90; }
wait_for_cdn --check-ip
[[ $CDN_READY == 0 ]]
echo PAUSED
'''
        result = self.bash(text, '\n0\n')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('PAUSED', result.stdout)
        self.assertNotIn('UNEXPECTED', result.stdout)

    def test_preflight_failure_stops_before_probe_even_in_conditional(self):
        result = self.bash('''
adopt_settings() { return 0; }
check_cdn_tls() { return 60; }
install_vk_cdn_helper() { echo UNEXPECTED; return 0; }
PROVIDER=vk
if verify_cdn; then exit 90; fi
echo PRESERVED
''')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('PRESERVED', result.stdout)
        self.assertNotIn('UNEXPECTED', result.stdout)

    def test_existing_certificate_is_reused_without_certbot(self):
        result = self.bash('''
PROVIDER=selectel
CDN=cdn.example.com
find_selectel_certificate() { printf '/tmp/fullchain.pem\\n/tmp/privkey.pem\\n'; }
ask() { printf -v "$1" '1'; }
openssl() { return 0; }
certbot() { echo UNEXPECTED; return 90; }
selectel_certificate_step
echo REUSED
''')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('REUSED', result.stdout)
        self.assertNotIn('UNEXPECTED', result.stdout)

    def test_maintenance_snapshot_survives_process_substitution(self):
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp)
            for name in ('state', 'etc/systemd/system', 'etc/logrotate.d', 'locks'):
                (directory / name).mkdir(parents=True, exist_ok=True)
            (directory / 'config.json').write_text('{}')
            body = re.split(r'\n[a-z_]+\(\) \{', SOURCE.split('\ninstall_selectel_peer_updates() {', 1)[1], maxsplit=1)[0]
            body = 'install_selectel_peer_updates() {' + body.replace('/etc/', tmp+'/etc/')
            text = 'STATE='+shlex.quote(str(directory/'state'))+'\nCONFIG='+shlex.quote(str(directory/'config.json'))+'''\nPROVIDER=selectel
systemctl() { :; }
install_selectel_probe() { :; }
refresh_selectel_peers() { echo WORKER_OK; }
'''+body+'''
install_selectel_peer_updates
bash -n "$STATE/selectel-maintenance.sh"
'''
            # Source through a pipe, like bash <(curl ...), then generate the worker after EOF.
            result = subprocess.run(['bash','-c','source <(cat '+shlex.quote(str(ROOT/'install-cdn-node.sh'))+')\n'+text], capture_output=True, text=True, timeout=15)
            self.assertEqual(result.returncode, 0, result.stderr)
            generated = (directory / 'state/selectel-maintenance.sh').read_text()
            self.assertIn('WORKER_OK', generated)
            self.assertIn('sync_cdn_rkn_exceptions', generated)
            self.assertGreater(len(generated), 10000)

    def test_unconfirmed_candidate_does_not_reload_or_reapply_filter(self):
        with tempfile.TemporaryDirectory() as tmp:
            directory=Path(tmp)
            (directory / 'etc/nginx/conf.d').mkdir(parents=True)
            (directory / 'etc/nginx/conf.d/20-remna-tg-mobile.conf').touch()
            (directory / 'var/log/nginx').mkdir(parents=True)
            (directory / 'var/log/nginx/remna-selectel-peers.log').write_text('8.8.8.8\n')
            (directory / 'trusted-cdn.json').write_text('["151.236.98.61"]')
            body=SOURCE.split('\nrefresh_selectel_peers() {',1)[1].split('\ninstall_vk_cdn_helper() {',1)[0]
            body='refresh_selectel_peers() {'+body.replace('/etc/',tmp+'/etc/').replace('/var/log/',tmp+'/var/log/')
            text='STATE='+shlex.quote(tmp)+'\nPROVIDER=selectel\n'+body+'''
verify_cdn() { return 0; }
install_filter() { echo UNEXPECTED; return 90; }
sync_cdn_rkn_exceptions() { echo UNEXPECTED; return 90; }
refresh_selectel_peers
echo STABLE
'''
            result=self.bash(text)
            self.assertEqual(result.returncode,0,result.stderr)
            self.assertIn('STABLE',result.stdout)
            self.assertNotIn('UNEXPECTED',result.stdout)


if __name__ == '__main__':
    unittest.main()
