"""Exercise generated configurations without installing services or changing a firewall."""
import ast
import contextlib
import io
import json
import os
from pathlib import Path
import re
import shutil
import shlex
import subprocess
import sys
import tempfile
import types
import unittest
from unittest.mock import patch
import zipfile

ROOT = Path(__file__).resolve().parents[1]
SOURCE = (ROOT / 'install-cdn-node.sh').read_text(encoding='utf-8')


def blocks(function):
    section = SOURCE.split('\n' + function + '() {', 1)[1]
    section = re.split(r'\n[a-z_]+\(\) \{', section, maxsplit=1)[0]
    return re.findall(r"<<'PY'\n(.*?)\nPY\n", section, re.S)


def execute(code, argv=(), env=None):
    with patch.object(sys, 'argv', ['embedded'] + list(argv)), patch.dict(os.environ, env or {}), contextlib.redirect_stdout(io.StringIO()):
        exec(compile(code, '<embedded>', 'exec'), {'__name__': 'test'})


class ConfigTests(unittest.TestCase):
    def test_python_ubuntu_compatibility(self):
        for i, block in enumerate(re.findall(r"<<'PY'\n(.*?)\nPY\n", SOURCE, re.S)):
            ast.parse(block, filename=f'heredoc-{i}', feature_version=(3, 12))

    def environment(self, provider, directory):
        return dict(PROVIDER=provider, ORIGIN='origin.example.com', CDN='cdn.example.com',
                    PANEL_IP='203.0.113.10', NODE_PORT='2222', TAG='TEST_XHTTP',
                    BACKEND_PORT='5447', VPN_PATH='/api/upload/chunk/',
                    NGINX_FILE=str(directory / 'site.conf'))

    def test_matching_xhttp_and_tls(self):
        for provider in ('vk', 'yandex', 'selectel'):
            with self.subTest(provider=provider), tempfile.TemporaryDirectory() as tmp:
                directory = Path(tmp)
                execute(blocks('generate_bundle')[0], [tmp], self.environment(provider, directory))
                server = json.loads((directory / 'xray-profile.json').read_text())['inbounds'][0]
                client = json.loads((directory / 'xray-json-ru-obhod.json').read_text())['outbounds'][0]
                host = json.loads((directory / 'xhttp-host-extra.json').read_text())
                settings = server['streamSettings']['xhttpSettings']
                self.assertEqual(settings['extra'], client['streamSettings']['xhttpSettings']['extra'])
                self.assertEqual(settings['extra'], {k: v for k, v in host.items() if k != 'path'})
                self.assertEqual(settings['path'], host['path'])
                self.assertEqual(server['listen'], '127.0.0.1')
                self.assertFalse(client['streamSettings']['tlsSettings']['allowInsecure'])
                if provider == 'vk':
                    self.assertEqual(settings['extra']['uplinkDataKey'], 'X-Payload')
                    self.assertEqual(settings['extra']['uplinkHTTPMethod'], 'GET')

    def test_origin_protocol(self):
        for provider in ('vk', 'yandex', 'selectel'):
            with self.subTest(provider=provider), tempfile.TemporaryDirectory() as tmp:
                directory = Path(tmp)
                execute(blocks('write_nginx')[0], env=self.environment(provider, directory))
                config = (directory / 'site.conf').read_text()
                self.assertEqual(config.count('proxy_pass http://127.0.0.1:5447;'), 2 if provider in ('vk', 'yandex') else 1)
                self.assertEqual('return 301' in config, provider == 'selectel')
                self.assertIn('ssl_certificate /etc/letsencrypt/live/origin.example.com/fullchain.pem;', config)

    def test_filter_both_ports_idempotent_and_rollback(self):
        import pathlib
        real_path = pathlib.Path
        for provider in ('vk', 'yandex', 'selectel'):
            with self.subTest(provider=provider), tempfile.TemporaryDirectory() as tmp:
                directory = real_path(tmp)
                env = self.environment(provider, directory)
                execute(blocks('write_nginx')[0], env=env)
                (directory / 'trusted-cdn.json').write_text('["178.176.153.8"]')
                (directory / 'cdn-ip-policy.json').write_text('{"provider":"selectel","header":"X-Forwarded-For","tail":1,"source_peers":["178.176.153.8"]}')
                def mapped(value):
                    value = str(value)
                    return directory / value.lstrip('/') if value.startswith('/etc/') else real_path(value)
                for name in ('/etc/nginx/conf.d', '/etc/nginx/remna-tg-mobile'):
                    mapped(name).mkdir(parents=True)
                with patch('pathlib.Path', side_effect=mapped), patch('subprocess.run'):
                    execute(blocks('install_filter')[-1], [tmp], env)
                    first = (directory / 'site.conf').read_text()
                    execute(blocks('install_filter')[-1], [tmp], env)
                    self.assertEqual(first, (directory / 'site.conf').read_text())
                    count = 2 if provider in ('vk', 'yandex') else 1
                    self.assertEqual(first.count('# remna-tg-mobile-gate'), count)
                    self.assertEqual(first.count('include /etc/nginx/remna-tg-mobile/trusted-realip.conf;'), count)
                    if provider == 'vk':
                        self.assertEqual(first.count('if ($remna_vk_cdn_peer = 0)'), 2)
                original = (directory / 'site.conf').read_bytes()
                with patch('pathlib.Path', side_effect=mapped), patch('subprocess.run', side_effect=RuntimeError('nginx failed')):
                    with self.assertRaises(RuntimeError):
                        execute(blocks('install_filter')[-1], [tmp], env)
                self.assertEqual(original, (directory / 'site.conf').read_bytes())

    def test_radio_archive(self):
        with zipfile.ZipFile(ROOT / 'radio.zip') as archive:
            self.assertIn('КВН от дяди Миши', archive.read('index.html').decode())
            channels = json.loads(archive.read('assets/channels-misha.json'))
            self.assertTrue(all(c['hls'].startswith('https://') for c in channels))
        self.assertIn("ask choice 'Выбор' 1", SOURCE.split('choose_site() {')[1].split('deploy_site() {')[0])

    @unittest.skipUnless(sys.platform != 'win32' and shutil.which('bash'), 'requires Linux bash')
    def test_rkn_generated_commands_and_schedule(self):
        # Generate the real service/wrapper into a temporary filesystem; mock only systemctl/binary.
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp)
            for name in ('etc/systemd/system', 'usr/local/sbin', 'usr/local/bin', 'locks'):
                (directory / name).mkdir(parents=True, exist_ok=True)
            section = SOURCE.split('\ninstall_rkn_updates() {', 1)[1].split('\ninstall_rkn_manager() {', 1)[0]
            section = 'install_rkn_updates() {' + section
            section = section.replace('/etc/', tmp + '/etc/').replace('/usr/local/', tmp + '/usr/local/').replace('/run/lock', tmp + '/locks')
            command = 'source ' + shlex.quote(str(ROOT / 'install-cdn-node.sh')) + '\nsystemctl() { :; }\n' + section + '\ninstall_rkn_updates\n'
            subprocess.run(['bash', '-c', command], check=True, capture_output=True, text=True)
            fake = directory / 'usr/local/bin/rkn-guard'
            fake.write_text('#!/usr/bin/env python3\nimport sys,json\nprint(json.dumps(sys.argv[1:]))\n')
            fake.chmod(0o755)
            wrapper = directory / 'usr/local/sbin/remna-cdn-rkn-refresh'
            subprocess.run(['bash', '-n', str(wrapper)], check=True)
            for flag, operation in (([], 'update'), (['--reapply'], 'full')):
                result = subprocess.run(['bash', str(wrapper)] + flag, capture_output=True, text=True, check=True)
                args = json.loads(result.stdout)
                self.assertEqual(args[0], operation)
                self.assertEqual(args.count('-u'), 5)
                self.assertIn('--managed-lists', args)
            (directory / 'etc/rkn-guard-sources.list').write_text('# custom list\n  https://example.com/list.txt  \n')
            result = subprocess.run(['bash', str(wrapper)], capture_output=True, text=True, check=True)
            args = json.loads(result.stdout)
            self.assertEqual(args.count('-u'), 1)
            self.assertEqual(args[-1], 'https://example.com/list.txt')
            self.assertEqual((directory / 'etc/rkn-guard-update.conf').read_text(), 'hours=23:00\n')
            self.assertIn('03:00:00 Asia/Barnaul', (directory / 'etc/systemd/system/rkn-guard-update.timer').read_text())

    @unittest.skipUnless(shutil.which('nginx') and shutil.which('openssl'), 'requires Linux nginx and openssl')
    def test_real_nginx_configuration(self):
        import pathlib
        real_path = pathlib.Path
        for provider in ('vk', 'yandex', 'selectel'):
            with self.subTest(provider=provider), tempfile.TemporaryDirectory() as tmp:
                directory = real_path(tmp)
                env = self.environment(provider, directory)
                execute(blocks('write_nginx')[0], env=env)
                (directory / 'trusted-cdn.json').write_text('["178.176.153.8"]')
                (directory / 'cdn-ip-policy.json').write_text('{"provider":"selectel","header":"X-Forwarded-For","tail":1,"source_peers":["178.176.153.8"]}')
                def mapped(value):
                    value = str(value)
                    return directory / value.lstrip('/') if value.startswith('/etc/') else real_path(value)
                for name in ('/etc/nginx/conf.d', '/etc/nginx/remna-tg-mobile'):
                    mapped(name).mkdir(parents=True)
                with patch('pathlib.Path', side_effect=mapped), patch('subprocess.run'):
                    execute(blocks('install_filter')[-1], [tmp], env)
                mapped('/etc/nginx/remna-tg-mobile/ranges.conf').write_text('1.1.1.1/32 1;\n')
                subprocess.run(['openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '1',
                                '-subj', '/CN=origin.example.com', '-keyout', str(directory / 'key.pem'),
                                '-out', str(directory / 'cert.pem')], check=True, capture_output=True)
                config = (directory / 'site.conf').read_text()
                config = config.replace('/etc/letsencrypt/live/origin.example.com/fullchain.pem', str(directory / 'cert.pem'))
                config = config.replace('/etc/letsencrypt/live/origin.example.com/privkey.pem', str(directory / 'key.pem'))
                config = config.replace('/etc/nginx/', str(directory / 'etc/nginx') + '/')
                config = config.replace('listen 80;', 'listen 127.0.0.1:18080;').replace('listen 443 ssl http2;', 'listen 127.0.0.1:18443 ssl http2;')
                global_config = mapped('/etc/nginx/conf.d/20-remna-tg-mobile.conf').read_text().replace('/etc/nginx/', str(directory / 'etc/nginx') + '/')
                main = directory / 'nginx.conf'
                # -t opens its pid file; /dev/null also permits a read-only test container.
                main.write_text(f'pid /dev/null;\nerror_log stderr;\nevents {{}}\nhttp {{ access_log off;\n{global_config}\n{config}\n}}\n')
                result = subprocess.run(['nginx', '-t', '-p', tmp + '/', '-c', str(main)], capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, result.stderr)


class PeerTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # fcntl is used only by the Linux entry point, not these pure functions.
        if sys.platform == 'win32':
            sys.modules.setdefault('fcntl', types.ModuleType('fcntl'))
        cls.helper = {'__name__': 'test'}
        exec(compile(blocks('install_vk_cdn_helper')[0], '<vk-updater>', 'exec'), cls.helper)

    def feed(self):
        return {'addresses': [f'178.176.153.{i}/32' for i in range(1, 121)], 'addresses_v6': ['2a00:1fa0::1/128']}

    def test_exact_public_addresses_only(self):
        parse = self.helper['parse_feed']
        self.assertEqual(len(parse(self.feed())), 121)
        for invalid in ('10.0.0.1/32', '178.176.153.0/24', 'ff00::1/128', '2a00:1fa0::1/128', 42):
            data = self.feed()
            data['addresses'][0] = invalid
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                parse(data)
        with self.assertRaises(ValueError):
            parse({'addresses': [], 'addresses_v6': []})

    def test_rkn_preserves_unrelated_exceptions(self):
        existing = [dict(ip='1.1.1.1', protocol='tcp', port=p) for p in (22, 80, 443)]
        result = self.helper['rkn_entries'](existing, ['1.1.1.1'], ['8.8.8.8'])
        self.assertIn(existing[0], result)
        self.assertIn(existing[2], result)
        self.assertNotIn(existing[1], result)
        self.assertIn(dict(ip='8.8.8.8', protocol='tcp', port=80), result)

    def test_trust_defaults(self):
        self.assertIn('real_ip_recursive off;', self.helper['render_trust'](['8.8.8.8']))
        self.assertIn('default 0;', self.helper['render_peers'](['8.8.8.8']))

    def test_failed_firewall_refresh_restores_files_and_owned_table(self):
        import pathlib
        real_path = pathlib.Path
        with tempfile.TemporaryDirectory() as tmp:
            directory = real_path(tmp)
            state = directory / 'state'
            state.mkdir()
            (state / 'config.json').write_text('{"PROVIDER":"vk"}')
            (state / 'rkn-installed').touch()
            previous = ['178.176.153.8']
            (state / 'trusted-cdn.json').write_text(json.dumps(previous))
            (state / 'rkn-cdn-peers.json').write_text(json.dumps(previous))
            firewall = directory / 'etc/rkn-guard-firewall.json'
            exceptions = directory / 'etc/rkn-guard/exceptions.json'
            exceptions.parent.mkdir(parents=True)
            firewall.write_text('{"backend":"nftables"}')
            exceptions.write_text('[{"ip":"178.176.153.8","protocol":"tcp","port":80}]')
            watched = [firewall, exceptions, state / 'trusted-cdn.json', state / 'rkn-cdn-peers.json']
            original = {p: p.read_bytes() for p in watched}
            def mapped(value):
                value = str(value)
                return directory / value.lstrip('/') if value.startswith('/etc/') else real_path(value)
            def run(args, **kwargs):
                if '--reapply' in args:
                    firewall.write_text('{"backend":"nftables","changed":true}')
                    raise RuntimeError('simulated failed apply')
                return subprocess.CompletedProcess(args, 0)
            snapshot = b'table inet rkn_guard { }\n'
            with patch.dict(self.helper, STATE=state, fetch=lambda: ['178.176.153.10']), patch('pathlib.Path', side_effect=mapped), patch('subprocess.check_output', return_value=snapshot), patch('subprocess.run', side_effect=run) as commands:
                with self.assertRaises(RuntimeError):
                    self.helper['refresh']()
            self.assertEqual(original, {p: p.read_bytes() for p in watched})
            rollback = commands.call_args_list[-1]
            self.assertEqual(rollback.args[0], ['nft', '-f', '-'])
            self.assertEqual(rollback.kwargs['input'], b'delete table inet rkn_guard\n' + snapshot)


if __name__ == '__main__':
    unittest.main()
