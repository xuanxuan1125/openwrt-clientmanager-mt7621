import gzip
import hashlib
import io
import tarfile
from pathlib import Path

import argparse

parser = argparse.ArgumentParser(description="Package the ClientManager IPK for OpenWrt APK.")
parser.add_argument("ipk", type=Path)
ipk = parser.parse_args().ipk
with tarfile.open(ipk) as package:
    source = tarfile.open(fileobj=io.BytesIO(package.extractfile('./data.tar.gz').read()))
    scripts = tarfile.open(fileobj=io.BytesIO(package.extractfile('./control.tar.gz').read()))

fields = dict(line.split(": ", 1) for line in scripts.extractfile('./control').read().decode().splitlines() if ": " in line)
version, release = fields["Version"].rsplit("-", 1)
apk_version = f"{version}-r{release}"
if fields["Package"] != "luci-app-clientmanager" or fields["Architecture"] != "all":
    raise ValueError("Expected an architecture-independent ClientManager IPK")

payload = io.BytesIO()
installed_size = 0
with tarfile.open(fileobj=payload, mode='w', format=tarfile.PAX_FORMAT) as archive:
    for member in source:
        if member.isfile():
            data = source.extractfile(member).read()
            member.pax_headers['APK-TOOLS.checksum.SHA1'] = hashlib.sha1(data).hexdigest()
            installed_size += (len(data) + 4095) // 4096 * 4096
            archive.addfile(member, io.BytesIO(data))
        else:
            archive.addfile(member)
data_archive = gzip.compress(payload.getvalue(), mtime=0)
metadata = f"""pkgname = luci-app-clientmanager
pkgver = {apk_version}
pkgdesc = LuCI client management and traffic statistics
url = https://github.com/xuanxuan1125/openwrt-clientmanager-mt7621
size = {installed_size}
arch = noarch
license = Apache-2.0
depend = libc
depend = luci-base
depend = luci-compat
depend = iptables
depend = ip6tables
datahash = {hashlib.sha256(data_archive).hexdigest()}
"""
postinst = scripts.extractfile('./postinst').read().replace(b'\nexit 0\n', b'\n')
enable = b'if [ -z "${IPKG_INSTROOT}" ]; then /etc/init.d/clientmanager enable && /etc/init.d/clientmanager start; fi\n'
restart = b'if [ -z "${IPKG_INSTROOT}" ] && /etc/init.d/clientmanager running; then /etc/init.d/clientmanager restart; fi\n'
control = io.BytesIO()
with tarfile.open(fileobj=control, mode='w') as archive:
    for name, body in [
        ('.PKGINFO', metadata.encode()),
        ('.post-install', postinst + enable),
        ('.post-upgrade', postinst + restart),
        ('.pre-deinstall', b'#!/bin/sh\n/etc/init.d/clientmanager stop\n/etc/init.d/clientmanager disable\nexit 0\n'),
        ('.post-deinstall', scripts.extractfile('./postrm').read()),
    ]:
        member = tarfile.TarInfo(name)
        member.size = len(body)
        member.mode = 0o644 if name == '.PKGINFO' else 0o755
        archive.addfile(member, io.BytesIO(body))
    end = archive.offset
out = ipk.with_name(f'luci-app-clientmanager-{apk_version}.apk')
out.write_bytes(gzip.compress(control.getvalue()[:end], mtime=0) + data_archive)
print(out.name, hashlib.sha256(out.read_bytes()).hexdigest())
