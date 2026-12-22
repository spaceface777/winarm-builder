import tempfile, pathlib, unittest, sys
sys.path.insert(0,str(pathlib.Path(__file__).resolve().parents[1]))
import builder

class FinalOffline(unittest.TestCase):
    def test_gate(self):
        with tempfile.TemporaryDirectory() as td:
            w=pathlib.Path(td)
            for rel in ('artifacts/vanilla-updated.wim','artifacts/master.json','artifacts/pruned.wim','offline/Windows/System32/config/SYSTEM'):
                f=w/rel; f.parent.mkdir(parents=True,exist_ok=True); f.touch()
            m=w/'offline-source.txt'
            for marker in ('cleanup-in-progress','cleanup-complete'):
                m.write_text(marker+'\r\n'); builder.check_final_offline(w)
            for marker in ('master','finalize-offline-in-progress','finalize-offline-complete','prune-extra-complete'):
                m.write_text(marker)
                with self.assertRaises(RuntimeError): builder.check_final_offline(w)
            m.write_text('cleanup-in-progress')
            f=w/'artifacts/pruned-next.wim.partial.wim'; f.touch()
            with self.assertRaises(RuntimeError): builder.check_final_offline(w)
            f.unlink(); f=w/'offline/Windows/WinSxS/pending.xml'; f.parent.mkdir(); f.touch()
            with self.assertRaises(RuntimeError): builder.check_final_offline(w)
    def test_isolation_and_late_caps(self):
        s=(builder.ROOT/'guest/run.cmd').read_text()
        section=s.split('\n:finalizeoffline\n',1)[1].split('\n:cleanup\n',1)[0]
        self.assertIn('call :capture "%OFF%" "%ART%\\pruned-next.wim"',section)
        self.assertNotIn('/StartComponentCleanup',section)
        self.assertNotIn('/Apply-Image',section)
        self.assertLess(section.index('call :finalchecks after'),section.index('call :capture'))
        self.assertLess(section.index('call :offlineprofile'),section.index('call :capture'))
        self.assertIn('"PagingFiles"=hex^(7^):00,00,00,00',section)
        self.assertIn('reg unload HKLM\\WINARM_FINALSYSTEM',section)
        self.assertIn('WSearch Spooler DiagTrack CDPSvc wuauserv',section)
        expected={'Microsoft.Windows.MSPaint~~~~0.0.1.0','Microsoft.Windows.SnippingTool~~~~0.0.1.0','Microsoft.Windows.PowerShell.ISE~~~~0.0.1.0','App.StepsRecorder~~~~0.0.1.0'}
        for f in ('late-capabilities.txt','prep-capabilities.txt','extra-capabilities.txt'):
            self.assertTrue(expected.issubset(set((builder.ROOT/'config'/f).read_text().splitlines())))
        self.assertIn('set "SOURCE=%ART%\\pruned-next.wim"',s)
        self.assertIn('deploy-next',builder.STAGES)
