import hashlib, pathlib, tempfile, unittest, sys
sys.path.insert(0,str(pathlib.Path(__file__).resolve().parents[1]))
import builder
class Helpers(unittest.TestCase):
    def test_digest_and_copy(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=pathlib.Path(tmp); content=b'abc123'; h=hashlib.sha1(content).hexdigest()
            src=root/f'windows11.0-kb0000000-arm64_{h}.msu'; src.write_bytes(content)
            dest=root/'nested'/src.name
            self.assertEqual(builder.copy_verified(src,dest),hashlib.sha256(content).hexdigest())
            self.assertEqual(dest.read_bytes(),content)
            self.assertEqual(builder.copy_verified(src,dest),builder.digest(src))
    def test_bad_msu_hash(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=pathlib.Path(tmp); src=root/('test_'+'0'*40+'.msu'); src.write_bytes(b'wrong')
            with self.assertRaises(RuntimeError): builder.copy_verified(src,root/'out.msu')
    def test_ssh_inputs_exact(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=pathlib.Path(tmp)
            for name in builder.SSH_CABS: (root/name).write_bytes(b'cab')
            self.assertEqual([f.name for f in builder.ssh_inputs({'updates_dir':tmp})],list(builder.SSH_CABS))
            (root/builder.SSH_CABS[0]).unlink()
            with self.assertRaises(RuntimeError): builder.ssh_inputs({'updates_dir':tmp})
    def test_arm64_pe(self):
        data=bytearray(128); data[:2]=b'MZ'; data[60:64]=(64).to_bytes(4,'little'); data[64:68]=b'PE\0\0'
        for machine in (0xaa64,0xa64e):
            data[68:70]=machine.to_bytes(2,'little'); self.assertTrue(builder.is_arm64_pe(data))
        data[68:70]=(0x8664).to_bytes(2,'little'); self.assertFalse(builder.is_arm64_pe(data))
        self.assertFalse(builder.is_arm64_pe(b'MZ'))
    def test_atomic(self):
        with tempfile.TemporaryDirectory() as tmp:
            f=pathlib.Path(tmp)/'state.json'; builder.atomic(f,{'status':'queued'}); builder.atomic(f,{'status':'done'})
            self.assertEqual(builder.json.loads(f.read_text()),{'status':'done'})
            self.assertFalse(f.with_suffix('.tmp').exists())
    def test_guest_call_help_not_forwarded(self):
        # CMD CALL intercepts /? even when intended for a subroutine argument.
        root=pathlib.Path(__file__).resolve().parents[1]
        for script in (root/'guest').glob('*.cmd'):
            for i,line in enumerate(script.read_text().splitlines(),1):
                if line.strip().lower().startswith('call '):
                    self.assertNotIn('/?',line,f'{script.name}:{i}')
        probe=(root/'guest'/'run.cmd').read_text().split(':probe\n',1)[1].split(':service\n',1)[0]
        self.assertIn('/Get-WimInfo',probe)
    def test_msu_selection_ignores_metadata_and_matches_case(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=pathlib.Path(tmp)
            good=root/'windows11.0-KB5132061-arm64_abc.MSU'; good.write_bytes(b'payload')
            (root/('._'+good.name)).write_bytes(b'\x00\x05\x16\x07metadata')
            (root/'windows11.0-kb51320610-arm64_abc.msu').write_bytes(b'payload')
            self.assertEqual(builder.kb_matches(builder.msu_files(root),'kb5132061'),[good])
    def test_cohort_logs_and_cleans_verified_sidecars(self):
        from unittest.mock import patch
        with tempfile.TemporaryDirectory() as tmp:
            root=pathlib.Path(tmp); logs=root/'logs'; logs.mkdir()
            for cat in ('os','prereq','dotnet'): (root/'inputs'/cat).mkdir(parents=True)
            good=root/'inputs/os/windows11.0-kb5132061-arm64_abc.msu'; good.write_bytes(b'payload')
            side=good.with_name('._'+good.name); side.write_bytes(b'\x00\x05\x16\x07metadata')
            c={'os_kbs':['kb5132061'],'target_kb':'kb5132061','dotnet_kbs':[]}
            with patch.object(builder,'LOG',logs):
                self.assertEqual(builder.package_cohorts(root,c)[('os','kb5132061')],good.name)
                self.assertFalse(side.exists())
                side.write_bytes(b'not metadata')
                with self.assertRaises(RuntimeError): builder.package_cohorts(root,c)
                self.assertTrue(side.exists())
                self.assertIn('not AppleDouble',(logs/'inputs-check.log').read_text())
    def test_canonical_ssh_source(self):
        from unittest.mock import patch
        with tempfile.TemporaryDirectory() as tmp:
            root=pathlib.Path(tmp); logs=root/'logs'; logs.mkdir()
            folder=root/'inputs/openssh'; folder.mkdir(parents=True)
            payload=folder/builder.SSH_CABS[1]; payload.write_bytes(b'MSCFtest')
            with patch.object(builder,'LOG',logs):
                sha=builder.stage_ssh_source(root)
                self.assertEqual((folder/builder.SSH_CANONICAL).read_bytes(),payload.read_bytes())
                self.assertEqual(sha,builder.digest(payload))
                self.assertEqual(builder.stage_ssh_source(root),sha)
    def test_resume_guard(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=pathlib.Path(tmp); job='old'; d=root/'jobs'/job; d.mkdir(parents=True)
            builder.atomic(d/'request.json',{'base':'original.wim','openssh_install_method':'package'})
            (d/'last.txt').write_text('OpenSSH-Server-Package: Error 0x800f081f')
            log=d/'console.log'
            log.write_text('dism /Add-Package /PackagePath:"C:/inputs/openssh/OpenSSH-Server-Package-arm64.cab"')
            hive=root/'offline/Windows/System32/config/SYSTEM'; hive.parent.mkdir(parents=True); hive.touch()
            state={'jobs':[{'id':job,'stage':'service','status':'failed'}]}
            self.assertEqual(builder.check_ssh_resume(root,state,'original.wim'),job)
            with self.assertRaises(RuntimeError): builder.check_ssh_resume(root,state,'vanilla-updated.wim')
            log.write_text(log.read_text()+'\ndism /Add-Package /PackagePath:C:/inputs/os/update.msu')
            with self.assertRaises(RuntimeError): builder.check_ssh_resume(root,state,'original.wim')
    def test_resume_branch_skips_apply(self):
        script=(pathlib.Path(__file__).resolve().parents[1]/'guest/run.cmd').read_text()
        service=script.split(':service\n',1)[1].split(':prune\n',1)[0]
        self.assertLess(service.index('goto resumessh'),service.index('/Apply-Image'))
        self.assertNotIn('/Apply-Image',service.split(':resumessh\n',1)[1])
        self.assertIn('pre-lcu-ssh-verified',service)
if __name__=='__main__': unittest.main()
