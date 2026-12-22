import pathlib, sys, unittest
sys.path.insert(0,str(pathlib.Path(__file__).resolve().parents[1]))
import builder
class Acceptance(unittest.TestCase):
    def test_network(self):
        self.assertEqual(builder.network_backend(2222,True),'user,id=net,restrict=on,hostfwd=tcp:127.0.0.1:2222-:22')
        self.assertIn('restrict=off',builder.network_backend(2222))
    def test_accept(self):
        s=(builder.ROOT/'guest/accept.ps1').read_text()
        s.encode('ascii')
        for needle in ('/StartComponentCleanup','/ScanHealth','/verifyonly','noPendingServicing','noPendingAfter','NotPresent','compat\\test.ps1','afterCleanupBytes'):
            self.assertIn(needle,s)
        self.assertNotIn('/ResetBase',s)
        self.assertNotIn('/RestoreHealth',s)
        self.assertIn('not performed',s)
        self.assertIn('accept.ps1',(builder.ROOT/'builder.py').read_text())
