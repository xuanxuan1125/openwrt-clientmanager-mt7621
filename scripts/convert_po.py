import re
import struct
import sys

def sfh_hash(data):
    if isinstance(data, str):
        data = data.encode('utf-8')
    length = len(data)
    if length == 0:
        return 0
    hash_val = length
    rem = length & 3
    length >>= 2
    i = 0
    while length > 0:
        hash_val = (hash_val + (data[i] | (data[i+1] << 8))) & 0xFFFFFFFF
        tmp = ((data[i+2] | (data[i+3] << 8)) << 11) ^ hash_val
        hash_val = ((hash_val << 16) ^ tmp) & 0xFFFFFFFF
        hash_val = (hash_val + (hash_val >> 11)) & 0xFFFFFFFF
        i += 4
        length -= 1
    if rem == 3:
        hash_val = (hash_val + (data[i] | (data[i+1] << 8))) & 0xFFFFFFFF
        hash_val = (hash_val ^ (hash_val << 16)) & 0xFFFFFFFF
        hash_val = (hash_val ^ (data[i+2] << 18)) & 0xFFFFFFFF
        hash_val = (hash_val + (hash_val >> 11)) & 0xFFFFFFFF
    elif rem == 2:
        hash_val = (hash_val + (data[i] | (data[i+1] << 8))) & 0xFFFFFFFF
        hash_val = (hash_val ^ (hash_val << 11)) & 0xFFFFFFFF
        hash_val = (hash_val + (hash_val >> 17)) & 0xFFFFFFFF
    elif rem == 1:
        hash_val = (hash_val + data[i]) & 0xFFFFFFFF
        hash_val = (hash_val ^ (hash_val << 10)) & 0xFFFFFFFF
        hash_val = (hash_val + (hash_val >> 1)) & 0xFFFFFFFF
    hash_val = (hash_val ^ (hash_val << 3)) & 0xFFFFFFFF
    hash_val = (hash_val + (hash_val >> 5)) & 0xFFFFFFFF
    hash_val = (hash_val ^ (hash_val << 4)) & 0xFFFFFFFF
    hash_val = (hash_val + (hash_val >> 17)) & 0xFFFFFFFF
    hash_val = (hash_val ^ (hash_val << 25)) & 0xFFFFFFFF
    hash_val = (hash_val + (hash_val >> 6)) & 0xFFFFFFFF
    return hash_val

def parse_po(po_path):
    with open(po_path, 'r', encoding='utf-8') as f:
        lines = f.readlines()

    entries = []
    cur_msgid = None
    cur_msgstr = None
    in_msgid = False
    in_msgstr = False

    for line in lines:
        line = line.strip()
        if line.startswith('msgid '):
            if cur_msgid and cur_msgstr:
                entries.append((cur_msgid, cur_msgstr))
            m = re.match(r'^msgid\s+"(.*)"$', line)
            cur_msgid = m.group(1) if m else ""
            cur_msgstr = None
            in_msgid = True
            in_msgstr = False
        elif line.startswith('msgstr '):
            m = re.match(r'^msgstr\s+"(.*)"$', line)
            cur_msgstr = m.group(1) if m else ""
            in_msgid = False
            in_msgstr = True
        elif line.startswith('"') and line.endswith('"'):
            m = re.match(r'^"(.*)"$', line)
            val = m.group(1) if m else ""
            if in_msgid and cur_msgid is not None:
                cur_msgid += val
            elif in_msgstr and cur_msgstr is not None:
                cur_msgstr += val
        elif line == "":
            in_msgid = False
            in_msgstr = False

    if cur_msgid and cur_msgstr:
        entries.append((cur_msgid, cur_msgstr))

    return entries

def po2lmo(po_path, lmo_path):
    entries = parse_po(po_path)
    data_bytes = bytearray()
    table = []

    for msgid, msgstr in entries:
        if not msgid or not msgstr:
            continue
        # Unescape escaped characters like \n, \", etc.
        msgid = msgid.encode('utf-8').decode('unicode_escape')
        msgstr = msgstr.encode('utf-8').decode('unicode_escape')
        val_bytes = msgstr.encode('utf-8')
        offset = len(data_bytes)
        length = len(val_bytes)
        data_bytes.extend(val_bytes)
        pad = (4 - (len(data_bytes) % 4)) % 4
        data_bytes.extend(b'\x00' * pad)
        key_hash = sfh_hash(msgid)
        table.append((key_hash, 1, offset, length))

    table.sort(key=lambda x: x[0])
    index_offset = len(data_bytes)
    for key_hash, val_id, offset, length in table:
        data_bytes.extend(struct.pack('>IIII', key_hash, val_id, offset, length))
    data_bytes.extend(struct.pack('>I', index_offset))

    with open(lmo_path, 'wb') as f:
        f.write(data_bytes)
    print(f"Compiled {po_path} -> {lmo_path} ({len(table)} entries, {len(data_bytes)} bytes)")

if __name__ == '__main__':
    po_file = sys.argv[1]
    lmo_file = sys.argv[2]
    po2lmo(po_file, lmo_file)
