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
    def test_prune_prep_no_apply_capture_or_cleanup(self):
        script=(pathlib.Path(__file__).resolve().parents[1]/'guest/run.cmd').read_text()
        section=script.split(':pruneprep\n',1)[1].split(':prune\n',1)[0]
        for forbidden in ('/Apply-Image','call :fresh','call :capture','/ResetBase'):
            self.assertNotIn(forbidden,section)
        self.assertIn('prune-prep-in-progress',section)
        self.assertIn('prune-prep-complete',section)
        self.assertIn('call :deepinventory before',section)
        self.assertIn('prune-prep',builder.STAGES)
    def test_master_marker_normalization(self):
        with tempfile.TemporaryDirectory() as tmp:
            marker=pathlib.Path(tmp)/'offline-source.txt'
            for raw in (b'master', b'master\n', b'master\r\n'):
                marker.write_bytes(raw)
                self.assertEqual(builder.normalize_master_marker(marker),raw)
                self.assertEqual(marker.read_bytes(),b'master\r\n')
            for raw in (b'candidate\n',b'prune-prep-in-progress\r\n',b'master\nother\n'):
                marker.write_bytes(raw)
                with self.assertRaises(RuntimeError): builder.normalize_master_marker(marker)
                self.assertEqual(marker.read_bytes(),raw)
    def test_prune_preflight_has_explicit_marker_diagnostics(self):
        script=(pathlib.Path(__file__).resolve().parents[1]/'guest/run.cmd').read_text()
        section=script.split(':pruneprep\n',1)[1].split(':prepcap\n',1)[0]
        self.assertIn('set /p "ORIGIN="',section)
        self.assertIn('Offline source marker is not master',section)
        self.assertIn('Master marker accepted',section)
        self.assertLess(section.index('Preflight complete'),section.index('echo prune-prep-in-progress'))
    def test_extra_stage_reuses_tree(self):
        script=(pathlib.Path(__file__).resolve().parents[1]/'guest/run.cmd').read_text()
        section=script.split(':pruneextra\n',1)[1].split(':reference\n',1)[0]
        for forbidden in ('/Apply-Image','call :fresh','call :capture','/ResetBase','/ForceUnsigned'):
            self.assertNotIn(forbidden,section)
        self.assertIn('prune-prep-complete',section)
        self.assertIn('prune-extra-in-progress',section)
        self.assertIn('prune-extra-complete',section)
        self.assertIn('prune-extra',builder.STAGES)
    def test_netkvm_staging(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=pathlib.Path(tmp)
            src=root/'driver'; src.mkdir()
            w=root/'work'; w.mkdir()
            for name in ('netkvm.inf','netkvm.sys','netkvm.cat'):
                (src/name).write_bytes(name.encode())
            hashes=builder.stage_netkvm(w,{'netkvm_dir':str(src)})
            self.assertEqual(len(hashes),3)
            self.assertTrue((w/'inputs/netkvm/netkvm.inf').is_file())
            (src/'extra.inf').touch()
            with self.assertRaises(RuntimeError): builder.stage_netkvm(w,{'netkvm_dir':str(src)})
    def test_extra_resume_guard(self):
        with tempfile.TemporaryDirectory() as tmp:
            w=pathlib.Path(tmp); job='prune-extra-abc'; d=w/'jobs'/job; d.mkdir(parents=True)
            (d/'checkpoint.txt').write_text('preflight-complete\nSTART capability Microsoft.Windows.Sense.Client~~~~\n')
            (d/'status.txt').write_text('failed\n')
            (d/'last.txt').write_text('Error: 0x800f0825\n')
            trace=d/'dism.log'
            trace.write_text('CBS Permanent package cannot be uninstalled: Microsoft-Windows-SenseClient-FoD-Package~31bf3856ad364e35~arm64~~10.0.26100.9974: 800f0825\n')
            st={'jobs':[{'id':job,'stage':'prune-extra','status':'failed'}]}
            self.assertEqual(builder.check_extra_resume(w,st),job)
            trace.write_text('Dependency failure: 800f0825\n')
            with self.assertRaises(RuntimeError): builder.check_extra_resume(w,st)
    def test_fixedpoint_static_guards(self):
        script=(pathlib.Path(__file__).resolve().parents[1]/'guest/run.cmd').read_text()
        loop=script.split('\n:fixedpoint\n',1)[1].split(':sshstate\n',1)[0]
        self.assertIn('if %FP_PASS% GTR 32',loop)
        self.assertIn('if not "%FP_CHANGED%"=="0" goto fppass',loop)
        self.assertIn('blocked-permanent',loop)
        self.assertIn('disabled-payload-unverified',loop)
        self.assertIn('Unexpected removal failure',loop)
        self.assertIn('Pending package state detected',loop)
        self.assertIn('if not "%FP_BEFORE%"=="%FP_STATE%" set /a FP_CHANGED+=1',loop)
        for forbidden in ('/Apply-Image','call :capture','/ResetBase'):
            self.assertNotIn(forbidden,loop)
    def test_cleanup_guard(self):
        with tempfile.TemporaryDirectory() as tmp:
            w=pathlib.Path(tmp)
            marker=w/'offline-source.txt'
            marker.write_bytes(b'prune-extra-complete\r\n')
            for rel in ('artifacts/vanilla-updated.wim','artifacts/master.json','offline/Windows/System32/config/SYSTEM'):
                f=w/rel; f.parent.mkdir(parents=True,exist_ok=True); f.touch()
            d=w/'jobs'/'extra'; d.mkdir(parents=True)
            (d/'status.txt').write_text('success\n')
            (d/'checkpoint.txt').write_text('extra-pass-complete\n')
            s={'jobs':[{'id':'extra','stage':'prune-extra','status':'success'}]}
            self.assertEqual(builder.check_cleanup_ready(w,s),'extra')
            marker.write_text('cleanup-in-progress')
            with self.assertRaises(RuntimeError): builder.check_cleanup_ready(w,s)
            marker.write_text('prune-extra-complete')
            (d/'status.txt').write_text('failed')
            with self.assertRaises(RuntimeError): builder.check_cleanup_ready(w,s)
    def test_cleanup_static(self):
        script=(pathlib.Path(__file__).resolve().parents[1]/'guest/run.cmd').read_text()
        section=script.split('\n:cleanup\n',1)[1]
        self.assertLess(section.index('echo cleanup-in-progress'),section.index('/StartComponentCleanup /ResetBase'))
        self.assertLess(section.index('/ScanHealth'),section.index('echo cleanup-complete'))
        self.assertIn('before-store.txt',section)
        self.assertIn('after-store.txt',section)
        for forbidden in ('/Apply-Image','call :capture','call :fresh'):
            self.assertNotIn(forbidden,section)
        self.assertIn('cleanup',builder.STAGES)
    def test_instance_unattend(self):
        import xml.etree.ElementTree as ET
        secret='Aa9-'+('x'*32)
        xml=builder.unattend(secret)
        root=ET.fromstring(xml)
        ns={'u':'urn:schemas-microsoft-com:unattend'}
        self.assertEqual(root.find('.//u:LocalAccount/u:Name',ns).text,'dev')
        self.assertEqual(root.find('.//u:LocalAccount/u:Password/u:Value',ns).text,secret)
        self.assertNotIn('AutoLogon',xml)
        self.assertNotIn('WINARM_GENERATED_PASSWORD',xml)
        with self.assertRaises(RuntimeError): builder.unattend('unsafe <password>')
    def test_instance_name(self):
        self.assertEqual(builder.instance_name('runtime01'),'runtime01')
        for n in ('../target','a/b','', 'a'*65):
            with self.assertRaises(RuntimeError): builder.instance_name(n)
    def test_public_key(self):
        with tempfile.TemporaryDirectory() as tmp:
            f=pathlib.Path(tmp)/'k.pub'
            f.write_text('ssh-ed25519 YWJj test\n')
            self.assertEqual(builder.public_key_file({},str(f)),'ssh-ed25519 YWJj test')
            f.write_text('-----BEGIN OPENSSH PRIVATE KEY-----')
            with self.assertRaises(RuntimeError): builder.public_key_file({},str(f))
    def test_provisioning_files_ascii(self):
        for n in ('specialize.cmd','specialize.ps1','finish.ps1'):
            (builder.ROOT/'guest'/n).read_text().encode('ascii')
    def test_finish_runtime_guards(self):
        script=(builder.ROOT/'guest/finish.ps1').read_text()
        for name in ('WSearch','Spooler','DiagTrack','CDPSvc','wuauserv'):
            self.assertIn("'"+name+"'",script)
        self.assertIn('if ($cs.AutomaticManagedPagefile -or $active.Count)',script)
        self.assertIn('if (-not $KeepEdge)',script)
        self.assertIn('$proc.ExitCode -notin @(0,19)',script)
        self.assertIn('Cannot establish WebView2 registration and executable',script)
        self.assertIn('WebView2 registration or executable lost',script)
        self.assertNotIn('--force-uninstall',script)
        self.assertIn('commitLimitBytes=$mem.CommitLimit',script)
    def test_finish_service_scope_and_winre_guards(self):
        script=(builder.ROOT/'guest/finish.ps1').read_text()
        self.assertIn('function Step($StepLabel,[scriptblock]$Body,[object[]]$StepArguments=@())',script)
        self.assertIn('& $Body @StepArguments',script)
        self.assertNotIn('function Step($Name,',script)
        section=script.split('Step "Disable service $name" {',1)[1].split('if (-not $KeepEdge)',1)[0]
        self.assertIn('param([string]$ServiceName)',section)
        self.assertIn('} @($name)',section)
        self.assertNotIn('Get-Service -Name $name',section)
        winre=script.split("Step 'Remove WinRE' {",1)[1].split('foreach ($name',1)[0]
        self.assertLess(winre.index('reagentc.exe /info'),winre.index('reagentc.exe /disable'))
        self.assertIn('WinRE already disabled',winre)
        self.assertIn('$disableRc -notin @(0,2)',winre)
        self.assertLess(winre.index('Could not verify WinRE disabled'),winre.index('Remove-Item -LiteralPath $f'))
if __name__=='__main__': unittest.main()
