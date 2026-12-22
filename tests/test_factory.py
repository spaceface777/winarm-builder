import pathlib, sys, unittest
sys.path.insert(0,str(pathlib.Path(__file__).resolve().parents[1]))
import builder
class Factory(unittest.TestCase):
    def test_factory_sequence(self):
        s=(builder.ROOT/'guest/factory.ps1').read_text()
        for k in ('Get-AuthenticodeSignature','Get-FileHash','/silent /install','/ResetBase','/ScanHealth','/verifyonly','/generalize /oobe /shutdown','NoAutoUpdate'):
            self.assertIn(k,s)
        self.assertLess(s.index('/silent /install'),s.index('-File "$root\\finish.ps1"'))
        self.assertLess(s.index('/ResetBase'),s.index('/ScanHealth'))
        self.assertLess(s.index('/verifyonly'),s.index('/generalize /oobe /shutdown'))
    def test_capture(self):
        s=(builder.ROOT/'guest/run.cmd').read_text()
        b=s.split('\n:factorycapture\n')[1].split('\n:recapture\n')[0]
        for k in ('IMAGE_STATE_GENERALIZE_RESEAL_TO_OOBE','/Compress:max','/ConfigFile:','echo \\factory','echo \\ProgramData\\WinArm','pruned-final.wim.partial.wim','verify','ssh_host_*_key'):
            self.assertIn(k,b)
        self.assertLess(b.index('verify'),b.index('move '))
        self.assertNotIn('vanilla-updated.wim',b)
        self.assertIn('factory-capture',builder.STAGES)
        self.assertIn('deploy-final',builder.STAGES)
    def test_normal_network(self):
        self.assertIn('restrict=off',builder.network_backend(2222))
        self.assertIn('restrict=on',builder.network_backend(2222,True))
