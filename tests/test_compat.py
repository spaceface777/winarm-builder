import unittest,struct
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
class CompatTests(unittest.TestCase):
    def test_pe_machine_types(self):
        for name,machine in [('arm64',0xaa64),('x86',0x14c),('x64',0x8664)]:
            b=(ROOT/'guest'/'compat'/(name+'.exe')).read_bytes()
            self.assertEqual(b[:2],b'MZ')
            off=struct.unpack_from('<I',b,60)[0]
            self.assertEqual(b[off:off+4],b'PE\0\0')
            self.assertEqual(struct.unpack_from('<H',b,off+4)[0],machine)
            for n in [b'GetCurrentProcess',b'IsWow64Process2',b'ExitProcess',b'GetStdHandle',b'WriteFile']:
                self.assertIn(n+b'\0',b)
    def test_report_and_staging(self):
        s=(ROOT/'builder.py').read_text()
        self.assertIn("'compat.json'",s)
        self.assertIn("payload/'compat'/n",s)

    def test_process_capture(self):
        s=(ROOT/'guest'/'compat'/'test.ps1').read_text()
        self.assertIn('System.Diagnostics.Process',s)
        self.assertIn('$p.StartInfo.UseShellExecute = $false',s)
        self.assertIn('[int]$p.ExitCode',s)
        self.assertIn('WaitForExit(30000)',s)
        self.assertEqual(s.count('ReadToEndAsync()'),2)
        self.assertNotIn('Start-Process',s)
        self.assertNotIn('Get-Content',s)
