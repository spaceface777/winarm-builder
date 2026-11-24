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
    def test_atomic(self):
        with tempfile.TemporaryDirectory() as tmp:
            f=pathlib.Path(tmp)/'state.json'; builder.atomic(f,{'status':'queued'}); builder.atomic(f,{'status':'done'})
            self.assertEqual(builder.json.loads(f.read_text()),{'status':'done'})
            self.assertFalse(f.with_suffix('.tmp').exists())
if __name__=='__main__': unittest.main()
