"""Refresh the shipped Qwen 3.1 catalogue. No credentials or voice samples are needed."""
from pathlib import Path
import json
import re
import sys
from urllib.request import urlopen

SOURCE = 'https://help.aliyun.com/zh/model-studio/qwen-audio-tts-voice-list'


def catalog(html):
    voices = {}
    for section in re.split(r'<h3\b[^>]*>', html):
        tier = re.match(r'qwen-audio-3\.1-tts-(flash|plus)\b', section)
        if not tier:
            continue
        tier = tier[1]
        for table in re.findall(r'<table\b.*?</table>', section, re.S):
            header = table.split('</thead>')[0]
            # Perspective has Chinese, English and Japanese reading modes.
            if '语种' in header:
                continue
            for row in re.findall(r'<tr\b[^>]*>(.*?)</tr>', table, re.S):
                cells = [re.sub('<[^>]+>', ' ', t).strip() for t in re.findall(r'<td\b[^>]*>(.*?)</td>', row, re.S)]
                if not cells:
                    continue
                name, voice = re.fullmatch(r'名称\s*[:：]\s*(.*?)\s*voice\s*参数\s*[:：]\s*([\w.-]+)', cells[0]).groups()
                gender = cells[1]
                if gender not in ('男', '女', '儿童'):
                    raise ValueError('Unrecognized voice row')
                multilingual = len(cells) == 4
                langs = 'zh,en,ja' if multilingual else 'en' if '口音' in header else 'zh'
                style = '多语种' if multilingual else cells[2]
                voices[tier, voice] = [tier, voice, name.removesuffix('_v3.1'), gender, langs, style]
    if not all(any(k[0] == tier for k in voices) for tier in ('flash', 'plus')):
        raise ValueError('Incomplete model catalogue')
    return sorted(voices.values(), key=lambda row: row[0])


if __name__ == '__main__':
    if len(sys.argv) > 1:
        source = Path(sys.argv[1]).read_text(encoding='utf-8')
    else:
        with urlopen(SOURCE, timeout=30) as response:
            source = response.read().decode()
    rows = catalog(source)
    target = Path(__file__).with_name('aliyun-voices.json')
    if target.exists() and len(rows) < len(json.loads(target.read_text(encoding='utf-8'))):
        raise ValueError('Voice count decreased. Check the official list before replacing the catalogue.')
    target.write_text('[\n' + ',\n'.join('  ' + json.dumps(row, ensure_ascii=False) for row in rows) + '\n]\n', encoding='utf-8')
    print(len(rows), 'model/voice combinations')
