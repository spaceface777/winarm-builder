#!/usr/bin/env python3
"""Host orchestrator. Requires Python 3.10+, Apple Silicon macOS. No pip deps."""
import argparse, contextlib, secrets, base64, xml.etree.ElementTree as ET, datetime as dt, hashlib, json, os, pathlib as p, plistlib, re, shlex, shutil, subprocess as sp, sys, uuid, zipfile
ROOT=p.Path(__file__).resolve().parent
R=p.Path(os.environ.get('WINARM_RUNTIME',str(ROOT/'runtime'))).expanduser().resolve(); LOG=R/'logs'; M=p.Path('/Volumes/WINARM_WORK'); WORK=R/'work.raw'
CFG=ROOT/'config'/'local.json'; STATE=R/'state.json'; LOCK=R/'lock'
SSH_CABS=('OpenSSH-Server-Package.cab','OpenSSH-Server-Package-arm64.cab','OpenSSH-Server-Package-arm64_e5f44f05.cab')
SSH_CANONICAL='OpenSSH-Server-Package~31bf3856ad364e35~arm64~~.cab'
STAGES=('probe','service','prune-prep','prune-extra','cleanup','finalize-offline','prune','deploy','deploy-next','reference','reference-report','recapture','factory-capture','deploy-final')

def now(): return dt.datetime.now(dt.timezone.utc).isoformat()
def fail(s): raise RuntimeError(s)
def atomic(path,obj):
    tmp=path.with_suffix('.tmp'); tmp.write_text(json.dumps(obj,indent=2)+'\n'); os.replace(tmp,path)
def normalize_master_marker(marker):
    """Accept only a known master marker; normalize it for WinPE FINDSTR."""
    raw=marker.read_bytes() if marker.is_file() else b''
    if raw not in (b'master', b'master\n', b'master\r\n'):
        fail(f'Unexpected offline-source marker: {raw[:120]!r}; refusing to change it')
    if raw != b'master\r\n':
        tmp=marker.with_suffix('.normalize.tmp')
        tmp.write_bytes(b'master\r\n'); os.replace(tmp,marker)
    return raw
def cfg():
    if not CFG.exists(): fail('Copy config/local.example.json to config/local.json and edit it.')
    c=json.loads(CFG.read_text()); return c
def state(): return json.loads(STATE.read_text()) if STATE.exists() else {'jobs':[], 'mount_owned':False}
def save(s): atomic(STATE,s)
def path(s): return p.Path(s).expanduser().resolve()
def run(args,check=True,log=None):
    args=list(map(str,args)); print('+',shlex.join(args),flush=True)
    if log:
        with open(log,'ab') as f:
            f.write(('\n+ '+shlex.join(args)+'\n').encode()); f.flush()
            proc=sp.Popen(args,stdout=sp.PIPE,stderr=sp.STDOUT)
            for chunk in iter(proc.stdout.readline,b''):
                f.write(chunk); f.flush(); sys.stdout.buffer.write(chunk); sys.stdout.buffer.flush()
            rc=proc.wait()
    else: rc=sp.call(args)
    if check and rc: fail(f'Exit {rc}: {args[0]}')
    return rc
def out(args): return sp.check_output(list(map(str,args)),stderr=sp.STDOUT).decode(errors='replace')
def digest(f,algo='sha256'):
    h=hashlib.new(algo)
    with open(f,'rb') as s:
        for b in iter(lambda:s.read(8*1024*1024),b''): h.update(b)
    return h.hexdigest()
def mounted():
    return any(f' on {M} (' in line for line in out(['mount']).splitlines())
def attach():
    if mounted(): fail(f'{M} already mounted; unmount first (no concurrent access).')
    if state().get('vm_active'): fail('A VM lease is active; inspect process and use recover only after it exits.')
    if not WORK.is_file(): fail('Run init-work first.')
    if M.is_symlink() or (M.exists() and not M.is_dir()): fail(f'Unsafe mount path: {M}')
    if M.exists() and any(M.iterdir()): fail(f'Nonempty unmounted directory: {M}; inspect before mounting.')
    log=LOG/'mount.log'
    # anylinuxfs can remove the mount directory on every unmount.
    run(['sudo','mkdir','-p',M],log=log)
    run(['sudo','anylinuxfs','mount','-t',cfg().get('ntfs_driver','ntfs3'),'--window','false',str(WORK)+'@s1',M],log=log)
    if not mounted(): fail('Mount did not appear at expected path.')
    s=state(); s['mount_owned']=True; save(s)
    if not (M/'WINARM-WORK.ID').is_file(): fail('Missing WORK identity marker; refusing workspace writes. Unmount manually.')
    if (M/'WINARM-WORK.ID').read_text().strip()!='WINARM-WORK-V1': fail('Wrong WORK identity marker.')
def detach():
    if not mounted(): return
    run(['sync'],log=LOG/'mount.log'); run(['sudo','anylinuxfs','unmount','--wait-for-vm=120',str(M)],log=LOG/'mount.log')
    if mounted(): fail('WORK still mounted; refusing VM boot.')
    s=state(); s['mount_owned']=False; save(s)
@contextlib.contextmanager
def workspace():
    attach()
    try: yield M
    finally: detach()
@contextlib.contextmanager
def iso_mount(iso):
    raw=sp.check_output(['hdiutil','attach','-readonly','-nobrowse','-plist',str(iso)])
    ents=plistlib.loads(raw)['system-entities']; vols=[e for e in ents if 'mount-point' in e]; dev=next((e['dev-entry'] for e in ents if 'dev-entry' in e),None)
    try:
        if not vols: fail('No mounted ISO volume')
        yield p.Path(vols[-1]['mount-point'])
    finally:
        if dev: run(['hdiutil','detach',dev])
def firmware(c):
    if c.get('firmware'): f=path(c['firmware'])
    else: f=p.Path(out(['brew','--prefix']).strip())/'share/qemu/edk2-aarch64-code.fd'
    if not f.is_file(): fail(f'Firmware not found: {f}; configure firmware path.')
    return f
def iso(c):
    f=path(c['iso']);
    if not f.is_file(): fail(f'ISO not found: {f}')
    return f
def check_no_mount():
    if mounted(): fail('WORK mounted; unmount before starting QEMU.')
    if any(' on /Volumes/WINARM_INSTANCE (' in line for line in out(['mount']).splitlines()): fail('Instance mounted; unmount before starting QEMU.')
    if state().get('vm_active'): fail('Existing VM lease; recover only after verifying no VM is running.')
    if state().get('mount_owned'): fail('Unreleased WORK mount lease; check anylinuxfs status and recover.')
    # anylinuxfs status is also logged; script cannot police external processes.
    run(['anylinuxfs','status'],check=False)
def network_backend(port, isolated=False):
    return f'user,id=net,restrict={"on" if isolated else "off"},hostfwd=tcp:127.0.0.1:{port}-:22'

def vm(c,tag,with_work=True,disk=None,boot_pe=True,net=False):
    check_no_mount(); f=firmware(c); args=['qemu-system-aarch64','-machine','virt,highmem=on','-accel','hvf','-cpu','host','-smp',str(c.get('cpus',4)),'-m',str(c.get('ram_mb',6144)),'-bios',str(f),'-display','cocoa','-device','ramfb','-device','qemu-xhci,id=xhci','-device','usb-kbd','-device','usb-tablet','-serial','stdio','-monitor','none']
    # Explicit raw format and no physical disks. Use inbox NVMe rather than virtio storage.
    if with_work: args+=['-drive',f'if=none,id=work,format=raw,file={WORK}','-device','nvme,drive=work,serial=WINARMWORK,bootindex=3']
    if disk: args+=['-drive',f'if=none,id=target,format=raw,file={disk}','-device','nvme,drive=target,serial=WINARMTARGET,bootindex=2']
    if boot_pe:
        media=R/'pe.raw'
        if media.is_file() and c.get('use_custom_pe',False): args+=['-drive',f'if=none,id=pe,format=raw,readonly=on,file={media}','-device','usb-storage,drive=pe,bootindex=1']
        else: args+=['-drive',f'if=none,id=pe,media=cdrom,format=raw,readonly=on,file={iso(c)}','-device','usb-storage,drive=pe,bootindex=1']
    if net:
        port=int(c.get('ssh_port',2222)); args+=['-netdev',network_backend(port,c.get('isolated',False)),'-device','virtio-net-pci,netdev=net']
    else: args+=['-nic','none']
    if any(',' in str(x) for x in [WORK,disk or '',iso(c)]): fail('Comma in QEMU backing path unsupported by this version.')
    s=state(); s['vm_active']={'tag':tag,'started':now(),'host_pid':os.getpid()}; save(s)
    # Interrupted parent leaves lease intentionally; recover manually after process check.
    try: rc=run(args,check=False,log=LOG/(tag+'.qemu.log'))
    except BaseException: raise
    else:
        s=state(); s.pop('vm_active',None); s['last_vm_exit']=rc; save(s)
        if rc: fail(f'QEMU exited {rc}; inspect log.')
def preflight(_):
    commands=[['uname','-a'],['sw_vers'],['sysctl','-n','kern.hv_support'],['df','-h',ROOT],['df','-h',R],['brew','--prefix'],['qemu-system-aarch64','--version'],['qemu-system-aarch64','-accel','help'],['qemu-img','--version'],['wimlib-imagex','--version'],['anylinuxfs','--version'],['anylinuxfs','mount','--help'],['anylinuxfs','unmount','--help'],['mformat','-V']]
    f=LOG/'preflight.log'
    for cmd in commands:
        try: run(cmd,check=False,log=f)
        except FileNotFoundError: print('Missing:',cmd[0]); f.open('a').write('Missing: '+cmd[0]+'\n')
    if CFG.exists():
        c=cfg(); print('ISO:',iso(c)); print('Firmware:',firmware(c)); print('Runtime:',R);
        with f.open('a') as fp: fp.write(f'Runtime: {R}\nRuntime free GiB: {shutil.disk_usage(R).free/2**30:.1f}\n')
        with iso_mount(iso(c)) as vol:
            for n in ('sources/install.wim','sources/boot.wim'):
                run(['wimlib-imagex','info',vol/n],check=False,log=f)
    print('Preflight log:',f)
def init_work(_):
    c=cfg(); check_no_mount()
    if WORK.exists(): fail('work.raw already exists; use boot-pe to retry. Never overwrite it.')
    run(['qemu-img','create','-f','raw',WORK,c.get('work_size','256G')]); print('Only WORK is attached; initialize it manually as README instructs, then wpeutil shutdown.'); vm(c,'init-work')
def copy_verified(src,dst):
    if not src.is_file(): fail(f'Not a file: {src}')
    dst.parent.mkdir(parents=True,exist_ok=True)
    sha=digest(src); match=re.search(r'_([0-9a-f]{40})\.msu$',src.name,re.I)
    if match and digest(src,'sha1').lower()!=match.group(1).lower(): fail(f'MSU filename SHA1 mismatch: {src}')
    if dst.exists() and digest(dst)==sha: return sha
    tmp=dst.with_name(dst.name+'.partial'); shutil.copyfile(src,tmp)
    if digest(tmp)!=sha: fail(f'Copy verification failed: {dst}')
    os.replace(tmp,dst); return sha
def ssh_inputs(c):
    folder=path(c.get('openssh_dir') or c['updates_dir'])
    files=[folder/n for n in SSH_CABS]
    missing=[str(f) for f in files if not f.is_file() or f.stat().st_size==0]
    if missing: fail('Missing/empty OpenSSH UUP CABs: '+', '.join(missing))
    return files

def stage_ssh_source(w):
    folder=w/'inputs/openssh'
    payload=folder/SSH_CABS[1]
    if not payload.is_file() or not payload.stat().st_size: fail('Missing staged ARM64 OpenSSH CAB')
    canonical=folder/SSH_CANONICAL
    sha=copy_verified(payload,canonical)
    for f in folder.iterdir():
        if f.name.startswith('._') and f.suffix.lower()=='.cab' and f.is_file() and not f.is_symlink():
            with f.open('rb') as fp: magic=fp.read(4)
            if magic!=b'\x00\x05\x16\x07': fail(f'Unexpected hidden CAB: {f}')
            f.unlink()
    with (LOG/'inputs-check.log').open('a') as l: l.write(f'OpenSSH canonical source: {canonical.name} sha256={sha}\n')
    return sha

def check_ssh_resume(w, s, base):
    # One-time migration from v0.1.4's exact known pre-LCU failure, not generic resume.
    if base!='original.wim': fail('SSH resume requires original.wim base')
    jobs=[j for j in s['jobs'] if j['stage']=='service']
    if not jobs: fail('SSH resume needs the prior failed service job')
    prior=jobs[-1]
    if prior['status']!='failed': fail('Most recent service job is not failed')
    d=w/'jobs'/prior['id']
    request=json.loads((d/'request.json').read_text())
    last=(d/'last.txt').read_text(errors='replace').lower()
    console=(d/'console.log').read_text(errors='replace').lower()
    normalized=console.replace(chr(92),'/')
    if (request.get('base')!='original.wim' or request.get('openssh_install_method')!='package'
        or request.get('resume_from_ssh') or '0x800f081f' not in last or 'openssh-server-package' not in last
        or '/add-package /packagepath:' not in console or '/inputs/openssh/openssh-server-package-arm64.cab' not in normalized
        or any(x in normalized for x in ('/inputs/prereq/','/inputs/os/','/inputs/dotnet/'))):
        fail('Prior job does not match the known OpenSSH failure before updates; manual review needed')
    if not (w/'offline/Windows/System32/config/SYSTEM').is_file(): fail('Missing existing offline Windows tree')
    if (w/'offline-source.txt').exists() or any((w/'artifacts').glob('vanilla-candidate*')): fail('Existing candidate or offline source marker; refusing SSH resume')
    return prior['id']

def msu_files(folder):
    """Real, visible MSU names only; pathlib.glob also matches AppleDouble files."""
    if not folder.is_dir(): return []
    return sorted((f for f in folder.iterdir() if not f.name.startswith('.') and f.suffix.lower()=='.msu' and f.is_file() and not f.is_symlink()), key=lambda f:f.name.lower())

def kb_matches(files,kb):
    if not re.fullmatch(r'kb[0-9]+',kb,re.I): fail(f'Invalid configured KB: {kb!r}')
    return [f for f in files if re.search(r'-'+re.escape(kb)+r'-arm64(?:[_.-]|$)',f.name,re.I)]

def package_cohorts(w,c):
    """Validate every MSU cohort before DISM sees its directory; keep evidence on host."""
    log=LOG/'inputs-check.log'; errors=[]; selected={}
    with log.open('a') as l:
        def note(msg):
            print(msg,flush=True); l.write(msg+'\n'); l.flush()
        note(f'\n{now()} MSU inventory; target={c.get("target_kb")!r}; prerequisite={c.get("prereq_target_kb")!r}')
        for category,kbs in [('os',c['os_kbs']),('prereq',c.get('prereq_kbs',[])),('dotnet',c['dotnet_kbs'])]:
            folder=w/'inputs'/category
            note(f'{folder}: configured={kbs!r}')
            if not folder.is_dir(): errors.append(f'Missing directory: {folder}'); continue
            # Only remove verified AppleDouble metadata from the staging directories, never source downloads.
            for f in sorted(folder.iterdir()):
                note(f'  {f.name!r} ({f.stat().st_size} bytes)' if f.is_file() else f'  {f.name!r} (not a file)')
                if f.name.startswith('._') and f.suffix.lower()=='.msu' and f.is_file() and not f.is_symlink():
                    with f.open('rb') as fp: magic=fp.read(4)
                    if magic==b'\x00\x05\x16\x07':
                        f.unlink(); note(f'  Removed AppleDouble metadata: {f.name!r}')
                    else: errors.append(f'Unexpected hidden MSU (not AppleDouble): {f}')
            files=msu_files(folder)
            for f in folder.iterdir():
                if f.suffix.lower()=='.msu' and f not in files: errors.append(f'Unexpected MSU entry: {f}')
            for kb in kbs:
                matches=kb_matches(files,kb); note(f'  {kb}: {len(matches)} match(es): {[f.name for f in matches]}')
                if len(matches)!=1: errors.append(f'{category}: expected exactly one {kb}, got {len(matches)}: {[f.name for f in matches]}')
                elif matches[0].stat().st_size==0: errors.append(f'Empty MSU: {matches[0]}')
                elif not re.fullmatch(r'[A-Za-z0-9_.-]+',matches[0].name): errors.append(f'Unsafe MSU name: {matches[0].name}')
                else: selected[(category,kb.lower())]=matches[0].name
            for f in files:
                if not any(kb_matches([f],kb) for kb in kbs): errors.append(f'Unexpected MSU in cohort: {f}')
        if ('os',c['target_kb'].lower()) not in selected: errors.append(f'Target LCU {c["target_kb"]!r} not selected in OS cohort')
        if c.get('prereq_target_kb') and ('prereq',c['prereq_target_kb'].lower()) not in selected: errors.append(f'Prerequisite {c["prereq_target_kb"]!r} not selected')
        for error in errors: note('ERROR: '+error)
    if errors: fail(f'MSU inventory failed; see {log}. Run prepare if a required file is missing, or correct local.json if the configured cohort is wrong.')
    return selected

def check_inputs(_):
    with workspace() as w: package_cohorts(w,cfg())
    print('MSU inventory passed.')

def prepare(_):
    c=cfg(); source=path(c['updates_dir']); wtools=path(c['wimlib_arm64_dir'])
    cabs=ssh_inputs(c)
    if not (wtools/'wimlib-imagex.exe').is_file(): fail('Extract ARM64 wimlib ZIP; wimlib-imagex.exe must be directly in wimlib_arm64_dir')
    if c['install_index']!=2: fail('This specific ISO requires install_index=2 (IoTEnterpriseS). Correct local.json before prepare.')
    free=shutil.disk_usage(R).free/2**30; minimum=float(c.get('prepare_min_free_gib',60))
    print(f'Runtime volume {R}: {free:.1f} GiB free; initial prepare threshold {minimum:.1f} GiB')
    if free<minimum: fail('Insufficient host free space for initial build. Move runtime to a roomier APFS volume using WINARM_RUNTIME; threshold is an estimate, not a space guarantee.')
    with workspace() as w:
        for n in ('inputs/os','inputs/prereq','inputs/dotnet','inputs/openssh','inputs/drivers','tools/wimlib','guest','config','jobs','artifacts','scratch'): (w/n).mkdir(parents=True,exist_ok=True)
        manifest={'created':now(),'files':{},'target_kb':c['target_kb']}
        with iso_mount(iso(c)) as vol:
            dest=w/'inputs/original.wim'
            source_marker=w/'inputs/original-source.json'
            identity={'iso':str(iso(c)),'size':iso(c).stat().st_size,'mtime_ns':iso(c).stat().st_mtime_ns,'index':c['install_index']}
            if dest.exists() and (not source_marker.exists() or json.loads(source_marker.read_text())!=identity): fail('Existing original.wim source/index differs or is untracked; archive it before re-exporting')
            if not dest.exists():
                tmp=dest.with_name('original.partial.wim')
                if tmp.exists(): fail('Partial original export exists; remove manually after checking')
                run(['wimlib-imagex','export',vol/'sources/install.wim',str(c['install_index']),tmp,'--compress=lzx'])
                run(['wimlib-imagex','verify',tmp]); tmp.rename(dest); atomic(source_marker,identity)
            run(['wimlib-imagex','info',dest],log=LOG/'prepare.log')
            manifest['files']['inputs/original.wim']=digest(dest)
        for category, kbs in [('os',c['os_kbs']),('prereq',c.get('prereq_kbs',[])),('dotnet',c['dotnet_kbs'])]:
            folder=w/'inputs'/category
            # Exact configured cohort only; move stale packages away rather than silently adding them.
            for f in msu_files(folder):
                if not any(kb_matches([f],k) for k in kbs): fail(f'Stale package in {folder}: {f.name}; archive/remove manually before continuing.')
            for kb in kbs:
                matches=kb_matches(msu_files(source),kb)
                if len(matches)!=1: fail(f'Expected exactly one ARM64 {kb} MSU in {source}, found {len(matches)}')
                dst=folder/matches[0].name; manifest['files'][str(dst.relative_to(w))]=copy_verified(matches[0],dst)
        if not (wtools/'wimlib-imagex.exe').is_file(): fail('Extract ARM64 wimlib ZIP; wimlib-imagex.exe must be directly in wimlib_arm64_dir')
        for f in wtools.iterdir():
            if f.is_file(): copy_verified(f,w/'tools/wimlib'/f.name)
        for f in (w/'inputs/openssh').glob('*.cab'):
            if f.name not in (*SSH_CABS,SSH_CANONICAL) and not f.name.startswith('._'): fail(f'Unexpected OpenSSH CAB {f}; archive before continuing.')
        for f in cabs:
            manifest['files']['inputs/openssh/'+f.name]=copy_verified(f,w/'inputs/openssh'/f.name)
        manifest['files']['inputs/openssh/'+SSH_CANONICAL]=stage_ssh_source(w)
        if c.get('drivers_dir'):
            d=path(c['drivers_dir']);
            if not d.is_dir(): fail('drivers_dir missing')
            shutil.copytree(d,w/'inputs/drivers',dirs_exist_ok=True)
        if c.get('ssh_public_key'):
            key=path(c['ssh_public_key']); text=key.read_text().strip()
            if not re.fullmatch(r'(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(?:256|384|521)) [A-Za-z0-9+/=]+(?: [^\r\n]*)?',text): fail('ssh_public_key must be one OpenSSH PUBLIC key')
            copy_verified(key,w/'config'/'ssh-public-key.pub')
        for f in (ROOT/'guest').iterdir():
            if f.is_file(): copy_verified(f,w/'guest'/f.name)
        for f in (ROOT/'config').glob('*.txt'): copy_verified(f,w/'config'/f.name)
        package_cohorts(w,c)
        atomic(w/'inputs/manifest.json',manifest)
    print('Prepared WORK; run probe next.')
def make_pe(_):
    c=cfg(); dest=R/'pe.raw'; tmp=R/'pe-building.raw'; bw=R/'boot-builder.wim'; bootindex=str(c.get('boot_index',2))
    if dest.exists() or tmp.exists() or bw.exists(): fail('Existing PE media/temp files; rename or remove manually before rebuilding.')
    with iso_mount(iso(c)) as vol:
        shutil.copyfile(vol/'sources/boot.wim',bw)
        cmds='\n'.join([f'add "{ROOT}/guest/bootstrap.cmd" /Windows/System32/winarm-bootstrap.cmd',f'add "{ROOT}/guest/winpeshl.ini" /Windows/System32/winpeshl.ini'])+'\n'
        sp.run(['wimlib-imagex','update',str(bw),bootindex],input=cmds.encode(),check=True)
        run(['wimlib-imagex','info',bw,bootindex,'--boot'])
        run(['qemu-img','create','-f','raw',tmp,'2G']); run(['mformat','-i',tmp,'-F','-v','WINARMPE','::'])
        for n in ('efi','boot'):
            run(['mcopy','-s','-i',tmp,vol/n,'::/'])
        run(['mmd','-i',tmp,'::/sources']); run(['mcopy','-i',tmp,bw,'::/sources/boot.wim'])
        for n in ('bootmgr.efi','bootmgr'):
            if (vol/n).is_file(): run(['mcopy','-i',tmp,vol/n,'::/'])
    tmp.rename(dest); bw.unlink(); print('Experimental PE boot media created. Original ISO is the fallback.')
def stage_pe_tools(w):
    src=w/'inputs/original.wim'
    if not src.is_file(): fail('Original WIM missing; run prepare first.')
    dest=w/'tools/pe/findstr.exe'; dest.parent.mkdir(parents=True,exist_ok=True)
    tmp=dest.with_suffix('.partial')
    args=['wimlib-imagex','extract',str(src),'1','/Windows/System32/findstr.exe','--to-stdout']
    log=LOG/'pe-tools.log'
    print('+',shlex.join(args),flush=True)
    with log.open('ab') as l, tmp.open('wb') as f:
        l.write(('\n+ '+shlex.join(args)+'\n').encode()); l.flush()
        rc=sp.call(args,stdout=f,stderr=l)
    if rc: fail(f'Could not extract findstr.exe (exit {rc}); see {log}')
    data=tmp.read_bytes()
    if not is_arm64_pe(data): fail('Extracted findstr.exe is not an ARM64/ARM64X PE executable; see pe-tools.log')
    if dest.exists() and digest(dest)==digest(tmp): tmp.unlink()
    else: os.replace(tmp,dest)
    with log.open('a') as l: l.write(f'{dest.name} sha256={digest(dest)} size={dest.stat().st_size}\n')

def is_arm64_pe(data):
    if len(data)<64 or data[:2]!=b'MZ': return False
    off=int.from_bytes(data[60:64],'little')
    return off+6<=len(data) and data[off:off+4]==b'PE\0\0' and int.from_bytes(data[off+4:off+6],'little') in (0xaa64,0xa64e)

def stage_netkvm(w,c):
    src=path(c.get('netkvm_dir') or str(path(c['updates_dir'])/'netkvm'))
    if not src.is_dir(): fail(f'NetKVM folder missing: {src}; set netkvm_dir in config/local.json')
    files={f.name.lower():f for f in src.iterdir() if f.is_file() and not f.name.startswith('.')}
    for name in ('netkvm.inf','netkvm.sys','netkvm.cat'):
        if name not in files: fail(f'Missing {name} in {src}')
    # A dedicated input directory prevents injecting unrelated driver packages.
    dst=w/'inputs/netkvm'
    dst.mkdir(parents=True,exist_ok=True)
    for name,f in sorted(files.items()):
        if not re.fullmatch(r'[a-z0-9_.-]+',name): fail(f'Unexpected NetKVM filename: {f.name}')
        if name.endswith('.inf') and name!='netkvm.inf': fail(f'Unexpected extra INF: {f.name}')
    hashes={name:copy_verified(f,dst/name) for name,f in sorted(files.items())}
    atomic(dst/'hashes.json',hashes)
    return hashes

def component_report(_):
    """Read-only source inspection; no servicing or filesystem changes to the offline tree."""
    dest=R/'component-metadata.zip'
    tmp=dest.with_suffix('.partial.zip')
    pattern=re.compile(r'defender|antimalware|edge|windowsupdate|updateclient|updateorchestr|usoclient|telemetry|xbox|gaming|sense|deliveryoptimization|usosvc|waasmedic|wuauserv',re.I)
    with workspace() as w:
        win=w/'offline/Windows'
        if not (win/'System32/config/SYSTEM').is_file(): fail('Offline Windows tree missing')
        folders=[(win/'servicing/Packages','*.mum',False),(win/'WinSxS/Manifests','*.manifest',True)]
        counts={}
        with zipfile.ZipFile(tmp,'w',zipfile.ZIP_DEFLATED) as archive:
            for folder,glob,filtered in folders:
                count=0
                for f in sorted(folder.glob(glob)):
                    if f.name.startswith('.') or (filtered and not pattern.search(f.name)): continue
                    archive.write(f,f.relative_to(win))
                    count+=1
                counts[str(folder.relative_to(win))]=count
                print(folder.name,count,flush=True)
            # Explicit paths only; no traversal of reparse points or Windows hardlinks.
            paths=['Program Files (x86)/Microsoft/Edge','Program Files (x86)/Microsoft/EdgeWebView',
                   'Program Files (x86)/Microsoft/EdgeUpdate','Program Files/Windows Defender',
                   'Program Files/Windows Defender Advanced Threat Protection',
                   'ProgramData/Microsoft/Windows Defender','Windows/System32/Recovery/Winre.wim']
            inventory={}
            for rel in paths:
                f=w/'offline'/rel
                entry={'exists':f.exists()}
                if f.is_file(): entry['bytes']=f.stat().st_size
                if f.is_dir(): entry['children']=sorted(x.name for x in f.iterdir() if not x.name.startswith('.'))
                inventory[rel]=entry
            archive.writestr('paths.json',json.dumps(inventory,indent=2))
            archive.writestr('counts.json',json.dumps(counts,indent=2))
    os.replace(tmp,dest)
    print('Component metadata:',dest)

def check_extra_resume(w,s):
    """Resume only the documented v0.1.8 failure before any removal completed."""
    jobs=[j for j in s.get('jobs',[]) if j.get('stage')=='prune-extra']
    if not jobs or jobs[-1].get('status')!='failed':
        fail('No failed prune-extra job to resume; review state.')
    job=jobs[-1]['id']
    if not re.fullmatch(r'[A-Za-z0-9-]+',job): fail('Invalid prior job ID')
    d=w/'jobs'/job
    checkpoint=(d/'checkpoint.txt').read_text().splitlines()
    if checkpoint!=['preflight-complete','START capability Microsoft.Windows.Sense.Client~~~~']:
        fail('Unexpected prior pruning checkpoints; manual review required.')
    if (d/'status.txt').read_text().strip()!='failed':
        fail('Prior guest job not marked failed.')
    if '0x800f0825' not in (d/'last.txt').read_text(errors='replace').lower():
        fail('Unexpected prior error; manual review required.')
    trace=(d/'dism.log').read_text(errors='replace')
    if not re.search(r'Permanent package cannot be uninstalled: Microsoft-Windows-SenseClient-FoD-Package~[^\r\n]+: 800f0825',trace,re.I):
        fail('No matching permanent Sense rejection in prior DISM trace.')
    return job

def check_cleanup_ready(w,s):
    marker=w/'offline-source.txt'
    if not marker.is_file() or marker.read_bytes() not in (b'prune-extra-complete', b'prune-extra-complete\n', b'prune-extra-complete\r\n'):
        fail('Cleanup requires exact prune-extra-complete marker. Interrupted cleanup needs review; no automatic reset.')
    for rel in ('artifacts/vanilla-updated.wim','artifacts/master.json','offline/Windows/System32/config/SYSTEM'):
        if not (w/rel).is_file(): fail('Missing '+rel)
    jobs=[j for j in s.get('jobs',[]) if j.get('stage')=='prune-extra']
    if not jobs or jobs[-1].get('status')!='success': fail('Collect successful prune-extra job before cleanup.')
    job=jobs[-1]['id']
    d=w/'jobs'/job
    if not (d/'status.txt').is_file() or (d/'status.txt').read_text().strip()!='success':
        fail('Missing successful guest status')
    if not (d/'checkpoint.txt').is_file() or 'extra-pass-complete' not in (d/'checkpoint.txt').read_text().splitlines():
        fail('Missing completed extra-pass checkpoint')
    return job

def check_final_offline(w):
    marker=w/'offline-source.txt'
    if not marker.is_file() or marker.read_text().strip() not in ('cleanup-complete','cleanup-in-progress'):
        fail('Expected existing cleanup derivative; no automatic reapply or retry.')
    for rel in ('artifacts/vanilla-updated.wim','artifacts/master.json','artifacts/pruned.wim','offline/Windows/System32/config/SYSTEM'):
        if not (w/rel).is_file(): fail('Missing '+rel)
    for rel in ('artifacts/pruned-next.wim','artifacts/pruned-next.wim.partial.wim'):
        if (w/rel).exists(): fail('Next artifact already exists: '+rel)
    if (w/'offline/Windows/WinSxS/pending.xml').exists(): fail('Pending servicing; review before finalizing.')

def stage(a):
    c=cfg(); s=state(); tag=dt.datetime.now(dt.timezone.utc).strftime('%Y%m%dT%H%M%S')+'-'+a.stage+'-'+uuid.uuid4().hex[:6]
    if a.stage in ('prune-prep','prune-extra','cleanup','finalize-offline','prune','deploy','deploy-next','factory-capture','deploy-final') and not a.approve: fail('Explicit --approve required after reviewing previous inventory and pending servicing.')
    if a.stage=='service' and a.base not in ('original.wim','vanilla-updated.wim'): fail('Invalid base')
    if a.resume_from_ssh and a.stage!='service': fail('--resume-from-ssh is only valid for service')
    disk=None
    resume_extra=False
    if a.stage in ('deploy','deploy-next','deploy-final','reference'):
        disk=R/{'deploy':'target.raw','deploy-next':'target-next.raw','deploy-final':'target-final.raw','reference':'reference.raw'}[a.stage]
        if disk.exists(): fail(f'{disk} exists; move it aside before creating a new blank disk.')
    if a.stage in ('recapture','reference-report'):
        disk=R/'reference.raw'
        if not disk.is_file() or (a.stage=='recapture' and not a.approve): fail('Requires reference.raw; recapture requires --approve after sysprep/shutdown.')
    if a.stage=='factory-capture':
        disk=R/'factory.raw'
        if not disk.is_file() or not (R/'factory-input.json').is_file(): fail('Missing prepared factory.raw or its input record')
    with workspace() as w:
        if not (w/'inputs/manifest.json').is_file() or not (w/'tools/wimlib/wimlib-imagex.exe').is_file(): fail('Preparation incomplete; run prepare first.')
        selected=package_cohorts(w,c) if a.stage=='service' else {}
        prior=check_ssh_resume(w,s,a.base) if a.resume_from_ssh else ''
        if a.stage=='service': stage_ssh_source(w)
        stage_pe_tools(w)
        j=w/'jobs'/tag; j.mkdir()
        if a.stage=='service' and not (w/'inputs'/a.base).exists() and a.base=='original.wim': fail('Run prepare')
        if a.stage=='service' and a.base=='vanilla-updated.wim' and not (w/'artifacts'/a.base).exists(): fail('No promoted master')
        required={'prune-prep':'vanilla-updated.wim','prune-extra':'vanilla-updated.wim','cleanup':'vanilla-updated.wim','prune':'vanilla-updated.wim','deploy':'pruned.wim','deploy-next':'pruned-next.wim','deploy-final':'pruned-final.wim','reference':'vanilla-candidate.wim'}.get(a.stage)
        if required and not (w/'artifacts'/required).is_file(): fail('Missing '+required)
        if a.stage in ('prune-prep','prune'):
            marker=w/'offline-source.txt'
            origin=marker.read_text().strip() if marker.is_file() else ''
            if a.stage=='prune-prep':
                if origin!='master' or not (w/'offline/Windows/System32/config/SYSTEM').is_file():
                    fail('prune-prep requires the existing promoted master tree (marker master); no automatic WIM reapply.')
                if not (w/'artifacts/master.json').is_file(): fail('Master promotion evidence missing')
                raw=normalize_master_marker(marker)
                with (LOG/'prune-preflight.log').open('a') as f: f.write(f'{now()} {tag} master marker before normalization: {raw!r}; validated WIM, master.json and SYSTEM hive\n')
            elif origin.startswith(('prune-prep','prune-extra','cleanup','finalize-offline')):
                fail('Staged pruning tree exists; do not run legacy prune or reapply master. Review prune-prep logs.')
        if a.stage=='prune-extra':
            marker=w/'offline-source.txt'
            origin=marker.read_text().strip() if marker.is_file() else ''
            if origin=='prune-extra-in-progress':
                prior=check_extra_resume(w,s)
                resume_extra=True
            elif origin!='prune-prep-complete':
                fail('prune-extra requires completed prep or a verified previous Sense rejection.')
            if not (w/'artifacts/master.json').is_file() or not (w/'offline/Windows/System32/config/SYSTEM').is_file():
                fail('Missing master evidence or offline SYSTEM hive')
            stage_netkvm(w,c)
        if a.stage=='cleanup':
            prior=check_cleanup_ready(w,s)
        if a.stage=='finalize-offline':
            check_final_offline(w)
        if a.stage=='factory-capture':
            if min(shutil.disk_usage(w).free,shutil.disk_usage(R).free) < 10*1024**3: fail('Need 10 GiB free in both WORK and host for final WIM capture; run space and retire obsolete artifacts')
            if not (w/'artifacts/master.json').is_file(): fail('Missing master evidence')
            if any((w/'artifacts'/n).exists() for n in ('pruned-final.wim','pruned-final.wim.partial.wim')): fail('Final WIM or partial already exists; inspect before retry')
        if a.stage=='deploy-final':
            if shutil.disk_usage(R).free < 12*1024**3: fail('Need 12 GiB host free for compact deployment; run space')
            if not any(j.get('stage')=='factory-capture' and j.get('status')=='success' for j in s.get('jobs',[])): fail('Successful factory capture required')
        if a.stage=='deploy-next':
            if (w/'offline-source.txt').read_text().strip()!='finalize-offline-complete': fail('Next WIM not marked complete')
        if a.stage in ('deploy','deploy-next','deploy-final','reference'):
            run(['qemu-img','create','-f','raw',disk,c.get('target_size','32G')])
        # job IDs and stage tokens are generated, not shell input.
        latest=selected.get(('os',c['target_kb'].lower()),'')
        prereq=selected.get(('prereq',c.get('prereq_target_kb','').lower()),'')
        # v0.1.4's package setting is migrated to the verified capability method.
        ssh_method='capability'
        request=f'@set "JOBID={tag}"\n@set "STAGE={a.stage}"\n@set "BASE={a.base}"\n@set "LCU={latest}"\n@set "PREREQ={prereq}"\n@set "SSH_METHOD={ssh_method}"\n@set "RESUME_SSH={int(a.resume_from_ssh)}"\n@set "RESUME_EXTRA={int(resume_extra)}"\n'
        (w/'request.cmd').write_bytes(request.replace('\n','\r\n').encode('ascii'))
        atomic(j/'request.json',{'job':tag,'stage':a.stage,'base':a.base,'openssh_install_method':ssh_method,'resume_from_ssh':a.resume_from_ssh,'resume_extra':resume_extra,'prior_job':prior,'created':now()})
        for f in (ROOT/'guest').iterdir():
            if f.is_file(): copy_verified(f,w/'guest'/f.name)
        for f in (ROOT/'config').glob('*.txt'): copy_verified(f,w/'config'/f.name)
        copy_verified(ROOT/'guest'/'r.cmd',w/'r.cmd')
    s=state(); s['jobs'].append({'id':tag,'stage':a.stage,'status':'queued'}); save(s)
    print('Setup: Shift+F10, diskpart, list vol, exit, then C:\\r (replace C with WORK letter). For disk stages follow the manual partition prompts.')
    vm(c,tag,disk=disk)
    collect(argparse.Namespace(job=tag))
def collect(a):
    s=state(); jobs=[j for j in s['jobs'] if not a.job or j['id']==a.job];
    if not jobs: fail('No matching jobs')
    with workspace() as w:
        for j in jobs:
            src=w/'jobs'/j['id']; dst=LOG/j['id'];
            if src.exists(): shutil.copytree(src,dst,dirs_exist_ok=True)
            status=dst/'status.txt'; j['status']=status.read_text(errors='replace').strip() if status.exists() else 'no-result'; print(j['id'],j['status'])
    save(s)
def promote(a):
    if not a.approve: fail('Requires --approve after reviewing online scan, pending state and health. This is a manual assertion, not automated certification.')
    with workspace() as w:
        art=w/'artifacts'; src=art/'vanilla-candidate.wim'; dst=art/'vanilla-updated.wim'
        if not src.exists(): fail('No candidate')
        # Verify WIM integrity; online evidence remains a human-reviewed assertion.
        run(['wimlib-imagex','verify',src]); sha=digest(src)
        if dst.exists(): dst.rename(art/('vanilla-'+uuid.uuid4().hex[:8]+'.wim'))
        src.rename(dst); atomic(art/'master.json',{'sha256':sha,'approved_at':now(),'evidence':a.evidence})
        marker=w/'offline-source.txt'
        if marker.exists() and marker.read_text().strip()=='candidate': marker.write_bytes(b'master\r\n')
    print('Master promoted; preserve an independent copy of this WIM.')
def backup(a):
    dest=path(a.directory); dest.mkdir(parents=True,exist_ok=True)
    with workspace() as w:
        for n in ('vanilla-updated.wim','master.json'):
            src=w/'artifacts'/n
            if not src.is_file(): fail('No promoted master: '+n)
            target=dest/n
            if target.exists() and digest(target)!=digest(src): fail(f'Backup would overwrite a different version: {target}')
            copy_verified(src,target)
    print('Master backup:',dest)

def plan(a):
    # Suggest candidates, never convert substring matches into deletion commands.
    folders=[d for d in LOG.iterdir() if d.is_dir() and (d/'after-Packages.txt').exists()]
    if not folders: fail('Collect service inventory first')
    d=LOG/a.job if a.job else sorted(folders)[-1]
    pattern=re.compile(r'defender|antimalware|edge|windowsupdate|updateclient|usoclient|updateorchestr|printing|speech|handwriting|biometric|search|xbox|retaildemo|mixedreality|telemetry',re.I)
    print('CANDIDATES ONLY: do not copy these blindly into remove-packages.txt. Source:',d)
    for name in ('after-Packages.txt','after-Capabilities.txt','after-Features.txt','after-appx.txt'):
        f=d/name
        if f.exists():
            print('\n--- '+name+' ---')
            for line in f.read_text(errors='replace').splitlines():
                if pattern.search(line): print(line)

def public_key_file(c, explicit=None):
    if explicit or c.get('ssh_public_key'):
        f=path(explicit or c['ssh_public_key'])
    else:
        candidates=[p.Path.home()/'.ssh'/n for n in ('id_ed25519.pub','id_ecdsa.pub','id_rsa.pub')]
        f=next((x for x in candidates if x.is_file()),None)
        if f is None: fail('Supply --key /path/to/public-key.pub (never a private key).')
    if not f.is_file(): fail(f'Public key missing: {f}')
    value=f.read_text().strip()
    if not re.fullmatch(r'(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(?:256|384|521)) [A-Za-z0-9+/=]+(?: [^\r\n]*)?',value): fail('Expected a single supported OpenSSH public key.')
    try: base64.b64decode(value.split()[1],validate=True)
    except ValueError: fail('Invalid public key encoding')
    return value

def instance_name(name):
    if not re.fullmatch(r'[A-Za-z0-9_-]{1,64}',name): fail('Invalid instance name')
    return name

def unattend(password):
    # Setup password only, unique per instance. Never embed it in a WIM or log.
    if not re.fullmatch(r'[A-Za-z0-9_-]{20,128}',password): fail('Invalid generated password')
    return (ROOT/'guest/unattend.xml').read_text().replace('WINARM_GENERATED_PASSWORD',password)

@contextlib.contextmanager
def instance_mount(disk,readonly):
    check_no_mount()
    m=p.Path('/Volumes/WINARM_INSTANCE')
    if m.is_symlink() or (m.exists() and (not m.is_dir() or any(m.iterdir()))): fail('Unsafe or occupied instance mount point')
    if any(f' on {m} (' in line for line in out(['mount']).splitlines()): fail('Instance volume already mounted')
    log=LOG/'instance-mount.log'
    run(['sudo','mkdir','-p',m],log=log)
    args=['sudo','anylinuxfs','mount','-t',cfg().get('ntfs_driver','ntfs3'),'--window','false']
    if readonly: args+=['-o','ro']
    run(args+[str(disk)+'@s3',m],log=log)
    try:
        if not any(f' on {m} (' in line for line in out(['mount']).splitlines()): fail('Instance mount not visible')
        if (m/'WINARM-WORK.ID').exists() or not (m/'Windows/System32/config/SYSTEM').is_file(): fail('Unexpected instance partition')
        yield m
    finally:
        run(['sync'],log=log)
        run(['sudo','anylinuxfs','unmount','--wait-for-vm=120',m],log=log)
        if any(f' on {m} (' in line for line in out(['mount']).splitlines()): fail('Instance still mounted')

def prepare_instance(a):
    name=instance_name(a.name); key=public_key_file(cfg(),a.key); check_no_mount()
    src=R/({'baseline':'target.raw','next':'target-next.raw','final':'target-final.raw'}[getattr(a,'source','baseline')]); d=R/'instances'; d.mkdir(exist_ok=True); clone=d/(name+'.raw'); private=d/(name+'.login.txt'); meta=d/(name+'.provision.json')
    if not src.is_file(): fail(f'Source disk missing: {src}')
    if src.name in ('target-next.raw','target-final.raw'):
        jobs=[j for j in state().get('jobs',[]) if j.get('stage')==('deploy-final' if src.name=='target-final.raw' else 'deploy-next')]
        if not jobs or jobs[-1].get('status')!='success': fail('Collect successful deploy-next job before preparing an instance.')
    if any(x.exists() for x in (clone,private,meta)): fail('Instance already exists; choose a new name. No overwrite.')
    password='Aa9-'+secrets.token_urlsafe(30)
    xml=unattend(password); ET.fromstring(xml)
    with os.fdopen(os.open(private,os.O_WRONLY|os.O_CREAT|os.O_EXCL,0o600),'w') as f:
        f.write('Username: dev\nTemporary local password: '+password+'\n')
    atomic(meta,{'name':name,'source':src.name,'state':'cloning','created':now()})
    run(['cp','-c',src,clone]); atomic(meta,{'name':name,'source':src.name,'state':'cloned','created':now()})
    with instance_mount(clone,False) as m:
        win=m/'Windows'; panther=win/'Panther'; answer=panther/'unattend.xml'; payload=win/'Setup'/'Scripts'/'WinArmRuntime'
        # Refuse ambiguous competing answer files. No registry edits on macOS.
        for f in (answer,panther/'Unattend'/'Unattend.xml',m/'unattend.xml',win/'System32'/'Sysprep'/'unattend.xml'):
            if f.exists(): fail(f'Existing answer file: {f}; inspect clone before proceeding')
        if payload.exists(): fail('Existing runtime provisioning directory')
        payload.mkdir(parents=True); panther.mkdir(exist_ok=True)
        for n in ('specialize.cmd','specialize.ps1','finish.ps1','accept.ps1'):
            (payload/n).write_bytes((ROOT/'guest'/n).read_text().replace('\n','\r\n').encode('ascii'))
        for n in ('test.ps1','arm64.exe','x86.exe','x64.exe'):
            copy_verified(ROOT/'guest'/'compat'/n,payload/'compat'/n)
        (payload/'authorized.pub').write_bytes((key+'\r\n').encode('utf-8'))
        # Write answer last, after all scripts exist.
        answer.write_bytes(xml.encode('utf-8'))
    atomic(meta,{'name':name,'source':src.name,'state':'prepared','created':now()})
    print('Prepared instance:',clone)
    print('Local console fallback credentials (do not share):',private)
    print(f'Boot: python3 builder.py boot-target --network --name {name}')

def prepare_factory(a):
    check_no_mount()
    source=R/'target-next.raw'; disk=R/'factory.raw'; installer=path(a.webview2)
    if not source.is_file() or disk.exists(): fail('Require target-next.raw and no existing factory.raw')
    if not any(j.get('stage')=='deploy-next' and j.get('status')=='success' for j in state().get('jobs',[])): fail('Successful deploy-next required')
    if not installer.is_file() or installer.stat().st_size < 40*1024**2: fail('Supply full ARM64 Evergreen standalone installer, not bootstrapper')
    if shutil.disk_usage(R).free < 12*1024**3: fail('Need at least 12 GiB host free for audit servicing; inspect space first')
    sha=digest(installer)
    run(['cp','-c',source,disk])
    with instance_mount(disk,False) as m:
        if (m/'Users/dev').exists() or any((m/'ProgramData/ssh').glob('ssh_host_*_key')) or (m/'ProgramData/ssh/administrators_authorized_keys').exists() or (m/'Windows/Panther/unattend.xml').exists(): fail('Expected never-booted disk with no credentials or answer file')
        d=m/'factory'; d.mkdir()
        for n in ('factory.ps1','finish.ps1','factory.cmd'):
            copy_verified(ROOT/'guest'/n,d/n)
        if copy_verified(installer,d/'webview2.exe')!=sha: fail('Installer hash changed')
        (d/'installer.sha256').write_text(sha+'\n')
        (d/'WINARM-FACTORY.ID').write_bytes(b'WINARM-FACTORY-V1\r\n')
    atomic(R/'factory-input.json',{'sha256':sha,'bytes':installer.stat().st_size,'source':'target-next.raw','created':now()})
    print('Factory clone prepared. Installer SHA256:',sha)

def boot_factory(_):
    disk=R/'factory.raw'
    if not disk.is_file() or not (R/'factory-input.json').is_file(): fail('Run prepare-factory first')
    vm(cfg(),'factory-'+uuid.uuid4().hex[:6],with_work=False,disk=disk,boot_pe=False,net=False)

def space(_):
    check_no_mount()
    def show(f):
        if f.is_file():
            st=f.stat(); print(f'{st.st_size/2**30:8.2f} GiB logical {st.st_blocks*512/2**30:8.2f} GiB allocated  {f}')
    print(f'Host free: {shutil.disk_usage(R).free/2**30:.2f} GiB')
    for f in sorted(R.glob('*.raw')): show(f)
    for f in sorted((R/'instances').glob('*.raw')): show(f)
    with workspace() as w:
        print(f'WORK NTFS free: {shutil.disk_usage(w).free/2**30:.2f} GiB')
        for f in sorted((w/'artifacts').glob('*.wim')): show(f)
    print('APFS clone allocations overlap; totals are not additive. No files deleted.')

def instance_report(a):
    name=instance_name(a.name); disk=R/'instances'/(name+'.raw'); dest=R/('instance-'+name+'-report.zip')
    if not disk.is_file(): fail('Instance disk missing')
    with instance_mount(disk,True) as m:
        src=m/'ProgramData'/'WinArm'/'runtime'
        if not src.is_dir(): fail('Provisioning log directory missing; inspect Setup logs locally (may contain credentials).')
        with zipfile.ZipFile(dest,'w',zipfile.ZIP_DEFLATED) as z:
            for f in src.iterdir():
                if f.is_file() and f.name in ('specialize.log','specialize-status.txt','finish.log','runtime.json','compat.json','accept.json','accept.log'):
                    z.write(f,f.name)
    print('Review for sensitive content before sharing:',dest)

def boot_target(a):
    c=cfg()
    if getattr(a,'isolated',False):
        if not a.network: fail('--isolated requires --network for SSH forwarding')
        c['isolated']=True
    if getattr(a,'ram_mb',None) is not None:
        if not 512 <= a.ram_mb <= 65536: fail('Invalid RAM size')
        c['ram_mb']=a.ram_mb
    if a.port is not None:
        if not 1024 <= a.port <= 65535: fail('Invalid SSH forwarded port')
        c['ssh_port']=a.port
    disk=R/('reference.raw' if a.reference else 'target.raw')
    if a.reference and not disk.exists(): fail('Disk missing')
    if not a.reference:
        name=a.name or ('test-'+uuid.uuid4().hex[:8])
        if not re.fullmatch(r'[A-Za-z0-9_-]{1,64}',name): fail('Invalid instance name')
        d=R/'instances'; d.mkdir(exist_ok=True); clone=d/(name+'.raw')
        if clone.exists():
            meta=d/(name+'.provision.json')
            if meta.exists() and json.loads(meta.read_text()).get('state')!='prepared': fail('Instance preparation incomplete; inspect or choose a new name.')
            if not a.name: fail('Instance name collision')
            print('Rebooting existing instance:',clone)
        else:
            # APFS clone; no fallback to an intentional full copy from this runner.
            if not disk.is_file(): fail('Source disk missing; prepare an instance from --source next or final')
            run(['cp','-c',disk,clone]); print('Created instance:',clone)
        disk=clone
    vm(c,'boot-'+disk.stem+'-'+uuid.uuid4().hex[:6],with_work=False,disk=disk,boot_pe=False,net=a.network)
def report(_):
    f=R/'diagnostics.zip';
    with zipfile.ZipFile(f,'w',zipfile.ZIP_DEFLATED) as z:
        for x in LOG.rglob('*'):
            if x.is_file(): z.write(x,x.relative_to(R))
        if STATE.exists(): z.write(STATE,'state.json')
    print(f'Review for local paths, identifiers or sensitive contents before sharing: {f}')
def recover(a):
    if not a.confirm: fail('Confirm all VM and mount processes are stopped via --confirm. Never use while active.')
    if mounted(): fail('WORK still mounted')
    s=state(); s.pop('vm_active',None); s['mount_owned']=False; save(s); print('Cleared lease. Check NTFS clean state before next mount.')
def main():
    ap=argparse.ArgumentParser(); sub=ap.add_subparsers(dest='cmd',required=True)
    for name,fn in [('preflight',preflight),('init-work',init_work),('prepare',prepare),('check-inputs',check_inputs),('component-report',component_report),('make-pe',make_pe),('report',report),('status',lambda a: print(json.dumps(state(),indent=2))),('boot-pe',lambda a:vm(cfg(),'manual-pe-'+uuid.uuid4().hex[:6])),('mount',lambda a:attach()),('unmount',lambda a:detach())]: sub.add_parser(name).set_defaults(fn=fn)
    p1=sub.add_parser('run'); p1.add_argument('stage',choices=STAGES); p1.add_argument('--base',default='original.wim',choices=['original.wim','vanilla-updated.wim']); p1.add_argument('--approve',action='store_true'); p1.add_argument('--resume-from-ssh',action='store_true',help='reuse existing offline tree after the verified v0.1.4 SSH failure only'); p1.set_defaults(fn=stage)
    p1=sub.add_parser('collect'); p1.add_argument('--job'); p1.set_defaults(fn=collect)
    p1=sub.add_parser('promote'); p1.add_argument('--approve',action='store_true'); p1.add_argument('--evidence',required=True); p1.set_defaults(fn=promote)
    p1=sub.add_parser('prepare-instance'); p1.add_argument('--name',required=True); p1.add_argument('--key'); p1.add_argument('--source',choices=['baseline','next','final'],default='baseline'); p1.set_defaults(fn=prepare_instance)
    p1=sub.add_parser('prepare-factory'); p1.add_argument('--webview2',required=True); p1.set_defaults(fn=prepare_factory)
    sub.add_parser('boot-factory').set_defaults(fn=boot_factory)
    sub.add_parser('space').set_defaults(fn=space)
    p1=sub.add_parser('instance-report'); p1.add_argument('--name',required=True); p1.set_defaults(fn=instance_report)
    p1=sub.add_parser('boot-target'); p1.add_argument('--reference',action='store_true'); p1.add_argument('--network',action='store_true'); p1.add_argument('--name'); p1.add_argument('--port',type=int); p1.add_argument('--ram-mb',type=int); p1.add_argument('--isolated',action='store_true',help='block guest outbound network while retaining loopback SSH forwarding'); p1.set_defaults(fn=boot_target)
    p1=sub.add_parser('backup'); p1.add_argument('directory'); p1.set_defaults(fn=backup)
    p1=sub.add_parser('plan'); p1.add_argument('--job'); p1.set_defaults(fn=plan)
    p1=sub.add_parser('recover'); p1.add_argument('--confirm',action='store_true'); p1.set_defaults(fn=recover)
    a=ap.parse_args(); R.mkdir(parents=True,exist_ok=True); LOG.mkdir(exist_ok=True)
    # A crash leaves lock directory; inspect processes before removing it manually.
    try: LOCK.mkdir()
    except FileExistsError: fail(f'Host lock exists: {LOCK}. Inspect running processes; remove only if stale.')
    try: a.fn(a)
    finally: LOCK.rmdir()
if __name__=='__main__':
    try: main()
    except (RuntimeError,OSError,sp.CalledProcessError,ValueError) as e: print('ERROR:',e,file=sys.stderr); sys.exit(1)
