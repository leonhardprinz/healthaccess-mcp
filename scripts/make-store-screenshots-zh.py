#!/usr/bin/env python3
"""App Store screenshots for Simplified Chinese (China mainland): same look as make-store-screenshots.py, Chinese captions,
and only screens without the words AI, ChatGPT, Claude or MCP (App Review, Guideline 5, 27 Nov 2026).
Input: raw 1206x2622 simulator captures (synthetic data). Output: appstore/screenshots/zh-Hans/*.png at 1320x2868 (iPhone 6.9")."""
import os
import sys

from PIL import Image, ImageDraw, ImageFont

RAW = sys.argv[1] if len(sys.argv) > 1 else '.'
OUT = os.path.join(os.path.dirname(__file__), '..', 'appstore', 'screenshots', 'zh-Hans')
W, H = 1320, 2868
GROUND, INK, SUB = (13, 54, 107), (255, 255, 255), (205, 226, 251)
SHOTS = [
    ('01-workouts', 'workouts.png', '体能训练，存成文件\n放在你自己的文件夹', '跑步、游泳、骑行、划船，每一次都有一个文件'),
    ('02-detail', 'detail.png', '每一段的配速和心率\n都完整保留', '还有睡眠、静息心率、步数等每日数据'),
    ('03-plan', 'parts.png', '训练计划\n放到 Apple Watch 上', '每一步的名称都显示在手腕上'),
    ('04-privacy', 'privacy.png', '无需账号，没有服务器\n文件归你所有', '使用统计默认关闭，绝不包含健康数据'),
]
bold = ImageFont.truetype('/System/Library/Fonts/Hiragino Sans GB.ttc', 92, index=2)
semi = ImageFont.truetype('/System/Library/Fonts/Hiragino Sans GB.ttc', 46, index=0)

os.makedirs(OUT, exist_ok=True)
for name, raw, head, sub in SHOTS:
    img = Image.new('RGB', (W, H), GROUND)
    d = ImageDraw.Draw(img)
    y = 150
    for line in head.split('\n'):
        assert d.textlength(line, font=bold) <= W - 120, line
        d.text((W / 2, y), line, font=bold, fill=INK, anchor='ma')
        y += 122
    y += 24
    assert d.textlength(sub, font=semi) <= W - 160, sub
    d.text((W / 2, y), sub, font=semi, fill=SUB, anchor='ma')
    y += 64
    shot = Image.open(os.path.join(RAW, raw)).convert('RGB')
    sw = 1000
    sh = round(shot.height * sw / shot.width)
    shot = shot.resize((sw, sh), Image.LANCZOS)
    top = max(y + 70, H - sh - 60)
    mask = Image.new('L', (sw, sh), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, sw - 1, sh - 1), radius=118, fill=255)
    frame = Image.new('RGB', (sw + 16, sh + 16), (40, 84, 140))
    fmask = Image.new('L', frame.size, 0)
    ImageDraw.Draw(fmask).rounded_rectangle((0, 0, sw + 15, sh + 15), radius=126, fill=255)
    x = (W - sw) // 2
    img.paste(frame, (x - 8, top - 8), fmask)
    img.paste(shot, (x, top), mask)
    img.save(os.path.join(OUT, name + '.png'), optimize=True)
    print(name, img.size, 'screen', top, 'to', top + sh)
