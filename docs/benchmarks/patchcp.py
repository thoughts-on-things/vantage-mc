# Rewrite a prefix inside CONSTANT_Utf8 entries of a .class file.
import sys, struct
src, dst, old, new = sys.argv[1], sys.argv[2], sys.argv[3].encode(), sys.argv[4].encode()
b = open(src,'rb').read(); out = bytearray(b[:10]); n = struct.unpack('>H', b[8:10])[0]; i = 10; k = 1; hits = 0
sizes = {7:2,8:2,9:4,10:4,11:4,12:4,15:3,16:2,17:4,18:4,19:2,20:2,3:4,4:4,5:8,6:8}
while k < n:
    t = b[i]
    if t == 1:
        L = struct.unpack('>H', b[i+1:i+3])[0]; s = b[i+3:i+3+L]
        if s.startswith(old): s = new + s[len(old):]; hits += 1
        out += bytes([1]) + struct.pack('>H', len(s)) + s; i += 3+L
    else:
        sz = sizes[t]; out += b[i:i+1+sz]; i += 1+sz
        if t in (5,6): k += 1
    k += 1
out += b[i:]; open(dst,'wb').write(out); print('patched', hits)
