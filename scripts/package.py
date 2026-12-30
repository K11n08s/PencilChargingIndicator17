#!/usr/bin/env python3
"""Checks, signs and packages the slices produced by build-linux.sh."""
import os, re, shutil, struct, subprocess, sys

TC = sys.argv[1]
NAME = 'PencilChargingIndicator17'
CPU_ARM64, SUB_ARM64E = 0x100000C, 0x80000002
# Sections whose contents differ between the old and the current arm64e ABI.
FORBIDDEN = ('__cfstring', '__objc_classlist', '__objc_catlist', '__objc_protolist', '__gcc_except_tab')


def tool(name, *args):
    return subprocess.run([os.path.join(TC, name), *args], check=True, capture_output=True, text=True).stdout


def prepare(arch):
    path = f'build/{arch}.dylib'
    sections = tool('otool', '-l', path)
    symbols = tool('nm', '-u', path)
    bad = [s for s in FORBIDDEN if s in sections] + re.findall(r'\S*(?:NSConcrete\w+Block|CFConstantString)\S*', symbols)
    if bad:
        sys.exit(f'{arch}: ABI-sensitive constructs found: {bad}. See the note at the top of Tweak.m.')
    if arch == 'arm64e':
        # The code is ABI-neutral, so mark the slice with the current ptrauth ABI version.
        data = bytearray(open(path, 'rb').read())
        struct.pack_into('<I', data, 8, SUB_ARM64E)
        open(path, 'wb').write(data)
    tool('ldid', '-S', path)
    return open(path, 'rb').read()


slices = [(0, prepare('arm64')), (SUB_ARM64E, prepare('arm64e'))]
header, body, offset = struct.pack('>II', 0xCAFEBABE, len(slices)), b'', 0x4000
for subtype, data in slices:
    header += struct.pack('>IIIII', CPU_ARM64, subtype, offset, len(data), 14)
    data += b'\0' * (-len(data) % 0x4000)
    body += data
    offset += len(data)

root = 'build/pkg'
shutil.rmtree(root, ignore_errors=True)
shutil.copytree('layout', f'{root}/var/jb')
libs = f'{root}/var/jb/Library/MobileSubstrate/DynamicLibraries'
os.makedirs(libs)
os.makedirs(f'{root}/DEBIAN')
open(f'{libs}/{NAME}.dylib', 'wb').write(header.ljust(0x4000, b'\0') + body)
shutil.copy(f'{NAME}.plist', libs)

control = open('control').read()
size = sum(os.path.getsize(os.path.join(d, f)) for d, _, fs in os.walk(f'{root}/var') for f in fs)
open(f'{root}/DEBIAN/control', 'w').write(control.rstrip() + f'\nInstalled-Size: {size // 1024 + 1}\n')
for d, _, files in os.walk(root):
    os.chmod(d, 0o755)
    for f in files:
        os.chmod(os.path.join(d, f), 0o755 if f.endswith('.dylib') else 0o644)

fields = dict(re.findall(r'^(\S+): (.*)$', control, re.M))
os.makedirs('packages', exist_ok=True)
out = f"packages/{fields['Package']}_{fields['Version']}_{fields['Architecture']}.deb"
subprocess.check_call(['dpkg-deb', '--root-owner-group', '-Zgzip', '-b', root, out])
