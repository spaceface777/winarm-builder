#!/usr/bin/env python3
"""Rebuild the freestanding Win32 probes with clang and lld-link."""
from pathlib import Path
import subprocess as sp
import tempfile
root=Path(__file__).resolve().parent
names=['GetCurrentProcess','IsWow64Process2','ExitProcess','GetStdHandle','WriteFile']
sizes=[0,12,4,4,20]
with tempfile.TemporaryDirectory() as tmp:
    tmp=Path(tmp)
    for arch,triple in [('arm64','aarch64-pc-windows-msvc'),('x86','i686-pc-windows-msvc'),('x64','x86_64-pc-windows-msvc')]:
        deff=tmp/'kernel.def'; lib=tmp/'kernel.lib'; obj=tmp/'probe.obj'
        exports=names if arch!='x86' else [f'_{n}@{a}={n}' for n,a in zip(names,sizes)]
        deff.write_text('LIBRARY KERNEL32.dll\nEXPORTS\n'+'\n'.join(exports)+'\n')
        sp.run(['lld-link','/lib','/def:'+str(deff),'/machine:'+arch,'/out:'+str(lib)],check=True)
        sp.run(['clang','-target',triple,'-ffreestanding','-fno-stack-protector','-O1','-c',str(root/'probe.c'),'-o',str(obj)],check=True)
        exe=root/(arch+'.exe')
        sp.run(['lld-link','/entry:entry','/subsystem:console','/nodefaultlib','/machine:'+arch,'/out:'+str(exe),str(obj),str(lib)],check=True)
        if arch=='x86':
            # MSVC stdcall symbols are decorated; Windows DLL exports are not.
            # The generated import strings have room for the undecorated name.
            raw=exe.read_bytes()
            for n,a in zip(names,sizes):
                old=f'{n}@{a}\0'.encode()
                if raw.count(old)!=1: raise RuntimeError('Unexpected x86 import: '+n)
                raw=raw.replace(old,n.encode().ljust(len(old),b'\0'))
            exe.write_bytes(raw)
