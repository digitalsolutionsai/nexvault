#!/usr/bin/env python3
"""Frame raw simulator shots like the Play set: caption on the green ground, screen below.
  frame.py RAW_DIR OUT_ROOT device(iphone|ipad) [WxH]
Output: OUT_ROOT/{vi,en}/<device>/0N-<name>.png at the App Store size: iPhone 6.9" (1320x2868) or
iPad 13" (2064x2752). Pass WxH to scale the result, e.g. 1206x2622 for the iPhone 6.3" slot."""
import os
import sys
from PIL import Image, ImageDraw, ImageFont

raw, out, dev = sys.argv[1], sys.argv[2], sys.argv[3]
size = tuple(int(v) for v in sys.argv[4].split('x')) if len(sys.argv) > 4 else None
F = os.path.join(os.path.dirname(os.path.abspath(__file__)), '../../app/assets/fonts/')
GROUND = (0x17, 0x3D, 0x3A); TEXT = (0xEA, 0xF2, 0xEF); SUB = (0xA9, 0xC4, 0xBC); EDGE = (0x0F, 0x2B, 0x28)
bold = lambda s: ImageFont.truetype(F + 'BeVietnamPro-Bold.ttf', s)
reg = lambda s: ImageFont.truetype(F + 'BeVietnamPro-Regular.ttf', s)
shots = [('home', 'Bí mật của nhóm, không qua máy chủ', 'Chỉ nằm trên máy các thành viên',
                  'Team secrets, no server', "Stored only on members' devices"),
         ('ws', 'Mật khẩu, chứng chỉ, khoá, .env', 'Sắp xếp theo thư mục',
                'Passwords, certs, keys, .env', 'Organized in folders'),
         ('reveal', 'Mỗi lần xem đều phải xác thực', 'Face ID hoặc PIN, tự ẩn sau 10 giây',
                    'Authenticate every time you look', 'Face ID or PIN, hides after 10 s'),
         ('secret', 'Ai xem, ai sao chép đều được ghi lại', 'Lịch sử có chữ ký, không sửa được',
                    'Every view and copy is recorded', 'Signed history that cannot be edited'),
         ('sync', 'Sync bằng mã QR có hạn 5 phút', 'Wi-Fi hoặc 4G/5G, mã hoá đầu cuối',
                  'Sync with a 5-minute QR code', 'Wi-Fi or 4G/5G, end-to-end encrypted'),
         ('lock', 'Khoá bằng PIN và chip bảo mật', 'Tự khoá khi rời app',
                  'Locked by PIN and secure hardware', 'Auto-locks when you leave')]
if dev == 'iphone':
    W, H = 1320, 2868; tb, ts, ty, sy, sh, bottom, rad = 66, 46, 150, 252, 2380, 90, 72
else:
    W, H = 2064, 2752; tb, ts, ty, sy, sh, bottom, rad = 88, 60, 140, 268, 2210, 100, 44

def center(d, y, t, f, c):
    w = d.textlength(t, font=f)
    assert w < W - 80, (t, w)
    d.text(((W - w) / 2, y), t, font=f, fill=c)

for i, (name, vt, vs, et, es) in enumerate(shots, 1):
    for lang, t, sub in (('vi', vt, vs), ('en', et, es)):
        s = Image.open(f'{raw}/{lang}_{name}.png').convert('RGB')
        if dev == 'ipad':  # hide the iPadOS window resize grip in the bottom-right corner
            box = (1985, 2675, s.width, s.height)
            ring = [s.getpixel((x, y)) for x in range(1975, s.width, 8) for y in (2665,)] + \
                   [s.getpixel((1975, y)) for y in range(2665, s.height, 8)]
            if len(set(ring)) == 1:
                ImageDraw.Draw(s).rectangle(box, fill=ring[0])
            else:
                print('grip left as is:', lang, name)
        w = round(s.width * sh / s.height)
        s = s.resize((w, sh), Image.LANCZOS)
        mask = Image.new('L', (w, sh), 0)
        ImageDraw.Draw(mask).rounded_rectangle((0, 0, w - 1, sh - 1), radius=rad, fill=255)
        c = Image.new('RGB', (W, H), GROUND)
        d = ImageDraw.Draw(c)
        center(d, ty, t, bold(tb), TEXT)
        center(d, sy, sub, reg(ts), SUB)
        x = (W - w) // 2; y = H - sh - bottom
        b = max(6, W // 200)
        d.rounded_rectangle((x - b, y - b, x + w + b - 1, y + sh + b - 1), radius=rad + b, fill=EDGE)
        c.paste(s, (x, y), mask)
        if size:
            c = c.resize(size, Image.LANCZOS)
        p = f'{out}/{lang}/{dev}/{i:02d}-{name}.png'
        os.makedirs(os.path.dirname(p), exist_ok=True)
        c.save(p, optimize=True)
        assert Image.open(p).size == (size or (W, H))
print('ok', dev)
