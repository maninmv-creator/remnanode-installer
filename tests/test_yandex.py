"""Yandex CDN feed validation and upgrade of the original peer gate."""
import sys
import tempfile
import types
import unittest
from unittest.mock import patch

import test_cdn_installer as common
from test_cdn_installer import blocks, execute


class YandexTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        if sys.platform == 'win32':
            sys.modules.setdefault('fcntl', types.ModuleType('fcntl'))
        cls.helper = {'__name__': 'test'}
        with patch.object(sys, 'argv', ['update-remna-yandex-cdn-ips']):
            exec(compile(blocks('install_vk_cdn_helper')[0], '<yandex-updater>', 'exec'), cls.helper)

    def test_feed_exact_addresses_and_ipv6_not_expanded(self):
        result = self.helper['parse_feed']({'prefixes': ['188.72.103.0/24', '188.72.103.0/28', '2a0d:d6c7:14::/64']})
        self.assertEqual(len(result), 256)
        self.assertEqual(result[0], '188.72.103.0')
        self.assertEqual(result[-1], '188.72.103.255')

    def test_invalid_or_dangerously_broad_feed_rejected(self):
        for value in ('10.0.0.0/24', '188.72.102.0/23', '188.72.103.1/24', 'ff00::/64', '2a0d::/32', 42):
            with self.subTest(value=value), self.assertRaises(ValueError):
                self.helper['parse_feed']({'prefixes': ['188.72.103.0/24', value]})
        with self.assertRaises(ValueError):
            self.helper['parse_feed']({'prefixes': []})

    def test_rkn_both_origin_ports_preserving_other_services(self):
        old = [dict(ip='8.8.8.8', protocol='tcp', port=p) for p in (22, 80, 443, 2222)]
        result = self.helper['rkn_entries'](old, ['8.8.8.8'], ['1.1.1.1'])
        self.assertIn(old[0], result)
        self.assertIn(old[3], result)
        self.assertNotIn(old[1], result)
        self.assertNotIn(old[2], result)
        for port in (80, 443):
            self.assertIn(dict(ip='1.1.1.1', protocol='tcp', port=port), result)
        self.assertIn('geo $realip_remote_addr $remna_yandex_cdn_peer', self.helper['render_peers'](['1.1.1.1']))
        self.assertIn('real_ip_recursive off;', self.helper['render_trust'](['1.1.1.1']))

    def test_upgrade_old_filter_adds_peer_gate_once_on_both_ports(self):
        import pathlib
        real_path = pathlib.Path
        with tempfile.TemporaryDirectory() as tmp:
            directory = real_path(tmp)
            env = common.ConfigTests().environment('yandex', directory)
            execute(blocks('write_nginx')[0], env=env)
            (directory / 'trusted-cdn.json').write_text('["188.72.103.1"]')
            def mapped(value):
                value = str(value)
                return directory / value.lstrip('/') if value.startswith('/etc/') else real_path(value)
            for name in ('/etc/nginx/conf.d', '/etc/nginx/remna-tg-mobile'):
                mapped(name).mkdir(parents=True)
            with patch('pathlib.Path', side_effect=mapped), patch('subprocess.run'):
                execute(blocks('install_filter')[-1], [tmp], env)
                site = directory / 'site.conf'
                original = site.read_text()
                self.assertEqual(original.count('if ($remna_yandex_cdn_peer = 0)'), 2)
                site.write_text(original.replace('  if ($remna_yandex_cdn_peer = 0) { return 403; }\n', ''))
                execute(blocks('install_filter')[-1], [tmp], env)
                self.assertEqual(site.read_text(), original)
                execute(blocks('install_filter')[-1], [tmp], env)
                self.assertEqual(site.read_text(), original)


if __name__ == '__main__':
    unittest.main()
