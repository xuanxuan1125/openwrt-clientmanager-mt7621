#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
OpenWrt IPK Builder for luci-app-clientmanager
Builds a standard OpenWrt compliant .ipk (tar.gz format containing ./debian-binary, ./data.tar.gz, ./control.tar.gz)
"""

import os
import tarfile
import io
import time
import hashlib

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
REPO_ROOT = os.path.abspath(os.path.join(SCRIPT_DIR, ".."))
LMO_FILE = os.path.join(REPO_ROOT, "po", "zh-cn", "clientmanager.zh-cn.lmo")
DIST_DIR = os.path.join(REPO_ROOT, "dist")
os.makedirs(DIST_DIR, exist_ok=True)

PKG_NAME = "luci-app-clientmanager"
PKG_VER = "1.1.0-6"
PKG_ARCH = "all"
OUTPUT_IPK = os.path.join(DIST_DIR, f"{PKG_NAME}_{PKG_VER}_{PKG_ARCH}.ipk")
OUTPUT_SHA256 = f"{OUTPUT_IPK}.sha256"

# 1. Build data.tar.gz
data_buf = io.BytesIO()
with tarfile.open(fileobj=data_buf, mode='w:gz', format=tarfile.GNU_FORMAT) as tar:
    added_dirs = set()

    def add_dir(dpath):
        parts = dpath.split('/')
        cur = ""
        for p in parts:
            cur = f"{cur}/{p}" if cur else p
            if cur not in added_dirs:
                added_dirs.add(cur)
                ti = tarfile.TarInfo(name=cur)
                ti.type = tarfile.DIRTYPE
                ti.mode = 0o755
                ti.uid = 0
                ti.gid = 0
                ti.mtime = int(time.time())
                tar.addfile(ti)

    def add_file(fpath, data_bytes, mode=0o644):
        dname = os.path.dirname(fpath)
        if dname:
            add_dir(dname)
        if fpath.endswith(('.lua', '.htm', '.sh', '.json', '.txt', '.po', 'clientmanager', 'conffiles', 'control', 'postinst', 'postrm')):
            data_bytes = data_bytes.replace(b'\r\n', b'\n')
        ti = tarfile.TarInfo(name=fpath)
        ti.size = len(data_bytes)
        ti.mode = mode
        ti.uid = 0
        ti.gid = 0
        ti.mtime = int(time.time())
        tar.addfile(ti, io.BytesIO(data_bytes))

    # Add luasrc -> /usr/lib/lua/luci/
    luasrc_base = os.path.join(REPO_ROOT, "luasrc")
    for root, dirs, files in os.walk(luasrc_base):
        dirs.sort()
        rel = os.path.relpath(root, luasrc_base).replace('\\', '/')
        for f in sorted(files):
            full = os.path.join(root, f)
            with open(full, 'rb') as fh:
                content = fh.read()
            tar_path = f"usr/lib/lua/luci/{rel}/{f}" if rel != '.' else f"usr/lib/lua/luci/{f}"
            add_file(tar_path, content, mode=0o644)

    # Add root/ -> /
    root_base = os.path.join(REPO_ROOT, "root")
    for root, dirs, files in os.walk(root_base):
        dirs.sort()
        rel = os.path.relpath(root, root_base).replace('\\', '/')
        for f in sorted(files):
            full = os.path.join(root, f)
            with open(full, 'rb') as fh:
                content = fh.read()
            tar_path = f"{rel}/{f}" if rel != '.' else f
            full_norm = full.replace('\\', '/')
            is_exec = f.endswith('.sh') or '/init.d/' in full_norm or '/libexec/' in full_norm or '/uci-defaults/' in full_norm
            add_file(tar_path, content, mode=0o755 if is_exec else 0o644)

    # Add compiled Chinese translation LMO
    if os.path.exists(LMO_FILE):
        with open(LMO_FILE, 'rb') as fh:
            add_file("usr/lib/lua/luci/i18n/clientmanager.zh-cn.lmo", fh.read(), mode=0o644)

data_tar_gz = data_buf.getvalue()
print(f"data.tar.gz created: {len(data_tar_gz)} bytes")

# 2. Build control.tar.gz
control_content = f"""Package: {PKG_NAME}
Version: {PKG_VER}
Architecture: {PKG_ARCH}
Section: luci
Priority: optional
Depends: libc, luci-base, luci-compat, iptables, ip6tables
Maintainer: OpenWrt Community
Source: https://github.com/zhete/luci-app-clientmanager
Description: Client manager for OpenWrt LuCI with device overview, brand recognition, traffic stats, and safe control
"""

conffiles_content = "/etc/config/clientmanager\n"

postinst_content = """#!/bin/sh
if [ -z "${IPKG_INSTROOT}" ]; then
    chmod +x /usr/libexec/clientmanager-*.sh 2>/dev/null
    chmod +x /etc/init.d/clientmanager 2>/dev/null
    ( . /etc/uci-defaults/luci-clientmanager ) && rm -f /etc/uci-defaults/luci-clientmanager
    rm -f /tmp/luci-indexcache
    rm -rf /tmp/luci-modulecache/* 2>/dev/null
fi
exit 0
"""

postrm_content = """#!/bin/sh
if [ -z "${IPKG_INSTROOT}" ]; then
    /usr/libexec/clientmanager-speedlimit.sh cleanup 2>/dev/null
    /etc/init.d/clientmanager stop 2>/dev/null
    /etc/init.d/clientmanager disable 2>/dev/null
    iptables -D FORWARD -j CLIENTMGR_ACCT 2>/dev/null
    iptables -F CLIENTMGR_ACCT 2>/dev/null
    iptables -X CLIENTMGR_ACCT 2>/dev/null
    which ip6tables >/dev/null 2>&1 && {
        ip6tables -D FORWARD -j CLIENTMGR_ACCT 2>/dev/null
        ip6tables -F CLIENTMGR_ACCT 2>/dev/null
        ip6tables -X CLIENTMGR_ACCT 2>/dev/null
    }
    iptables -D FORWARD -j CLIENTMGR_BLOCK 2>/dev/null
    iptables -D INPUT -j CLIENTMGR_BLOCK 2>/dev/null
    iptables -F CLIENTMGR_BLOCK 2>/dev/null
    iptables -X CLIENTMGR_BLOCK 2>/dev/null
    rm -f /tmp/luci-indexcache
    rm -rf /tmp/luci-modulecache/* 2>/dev/null
fi
exit 0
"""

ctrl_buf = io.BytesIO()
with tarfile.open(fileobj=ctrl_buf, mode='w:gz', format=tarfile.GNU_FORMAT) as tar:
    def add_ctrl_file(name, text, mode=0o644):
        data = text.encode('utf-8')
        ti = tarfile.TarInfo(name=f"./{name}")
        ti.size = len(data)
        ti.mode = mode
        ti.uid = 0
        ti.gid = 0
        ti.mtime = int(time.time())
        tar.addfile(ti, io.BytesIO(data))

    add_ctrl_file("control", control_content, mode=0o644)
    add_ctrl_file("conffiles", conffiles_content, mode=0o644)
    add_ctrl_file("postinst", postinst_content, mode=0o755)
    add_ctrl_file("postrm", postrm_content, mode=0o755)

control_tar_gz = ctrl_buf.getvalue()
print(f"control.tar.gz created: {len(control_tar_gz)} bytes")

# 3. Create OpenWrt IPK archive (tar.gz format)
debian_binary = b'2.0\n'

with tarfile.open(OUTPUT_IPK, mode='w:gz', format=tarfile.GNU_FORMAT) as tar:
    for name, data in [
        ('./debian-binary', debian_binary),
        ('./data.tar.gz', data_tar_gz),
        ('./control.tar.gz', control_tar_gz),
    ]:
        ti = tarfile.TarInfo(name=name)
        ti.size = len(data)
        ti.mode = 0o644
        ti.uid = 0
        ti.gid = 0
        ti.mtime = int(time.time())
        tar.addfile(ti, io.BytesIO(data))

print(f"Successfully generated OpenWrt IPK: {OUTPUT_IPK} ({os.path.getsize(OUTPUT_IPK)} bytes)")

with open(OUTPUT_IPK, "rb") as f:
    sha256 = hashlib.sha256(f.read()).hexdigest()

with open(OUTPUT_SHA256, "w", encoding="utf-8") as f:
    f.write(f"{sha256}  {os.path.basename(OUTPUT_IPK)}\n")

print(f"Generated SHA256: {sha256}")

if "GITHUB_OUTPUT" in os.environ:
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as out:
        out.write(f"pkg_ver={PKG_VER}\n")
        out.write(f"ipk_name={os.path.basename(OUTPUT_IPK)}\n")
        out.write(f"sha_name={os.path.basename(OUTPUT_SHA256)}\n")
    print(f"Recorded outputs to GITHUB_OUTPUT: pkg_ver={PKG_VER}, ipk_name={os.path.basename(OUTPUT_IPK)}")
