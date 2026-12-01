#!/usr/bin/env python3
"""Builds assets/content/catalog-<version>.ru.json from mindfriend-docs 21 and 22.

Usage: python3 tool/build_catalog.py <path-to-mindfriend-docs>
The output is DRAFT content (review_status=draft): development builds only.
"""
import json, re, sys, hashlib, pathlib

docs = pathlib.Path(sys.argv[1])
cat21 = (docs / '21-program-catalog.md').read_text(encoding='utf-8')
cat22 = (docs / '22-exercise-cards.md').read_text(encoding='utf-8')

VERSION = '0.1.0'
PROGRAMS = {
    'P01': {'metric': 'screen_minutes', 'check_in': 'perceived_control',
            'stop': 'Не блокировать важную связь. Не является лечением зависимости.'},
    'P02': {'metric': 'tasks_started', 'check_in': 'perceived_difficulty', 'stop': ''},
    'P03': {'metric': 'focus_intervals', 'check_in': 'perceived_fatigue',
            'stop': 'Без принудительной концентрации, остановка при усталости.'},
    'P04': {'metric': 'routine_events', 'check_in': 'perceived_rest',
            'stop': 'Никогда не сокращать время для сна.'},
    'P05': {'metric': None, 'check_in': 'perceived_tension',
            'stop': 'Не заменяет лечение тревоги; без проработки травмы и кризисного коучинга.'},
}
DEFAULT_STOP = 'Остановитесь при дискомфорте, усилении напряжения, усталости, небезопасной ситуации или просто по желанию.'

def stage(n):
    return 'selection' if n <= 3 else 'practice' if n <= 7 else 'consolidation' if n <= 10 else 'maintenance'

programs = []
for pid, meta in PROGRAMS.items():
    sec = re.search(rf'## {pid} — (.+?)\n(.*?)(?=\n## )', cat21, re.S)
    title = sec.group(1).strip()
    body = sec.group(2)
    goal = re.search(r'Цель: (.+?)\.', body).group(1)
    metrics = re.search(r'Метрики: (.+?)\.', body).group(1)
    titles = dict(re.findall(rf'\| ({pid}-T\d\d) \| (.+?) \|', body))
    sec22 = re.search(rf'## {pid}\n(.*?)(?=\n## |\Z)', cat22, re.S).group(1)
    cards = []
    for cid, method, instr, artifact in re.findall(
            rf'\| ({pid}-T\d\d) \| (M\d\d) \| (.+?) \| (.+?) \|', sec22):
        n = int(cid[-2:])
        cards.append({
            'id': cid, 'number': n, 'stage': stage(n), 'method_id': method,
            'title': titles[cid], 'instruction': instr.strip(),
            'completion_artifact': artifact.strip(),
            'duration_min': 2, 'duration_max': 5 if cid == 'P02-T06' else 10,
            'review_status': 'draft', 'source_ids': [],
        })
    assert len(cards) == 12, (pid, len(cards))
    programs.append({
        'id': pid, 'title': title, 'goal': goal, 'metrics': metrics,
        'observation_metric': meta['metric'], 'check_in_measure': meta['check_in'],
        'stop_conditions': ' '.join(x for x in [DEFAULT_STOP, meta['stop']] if x),
        'cards': cards,
    })

package = {'version': VERSION, 'locale': 'ru', 'review_status': 'draft',
           'source': 'mindfriend-docs 21-program-catalog.md, 22-exercise-cards.md',
           'programs': programs}
out = pathlib.Path(__file__).resolve().parent.parent / 'assets' / 'content' / f'catalog-{VERSION}.ru.json'
text = json.dumps(package, ensure_ascii=False, indent=1, sort_keys=True) + '\n'
out.write_text(text, encoding='utf-8')
print(out, hashlib.sha256(text.encode()).hexdigest(), sum(len(p['cards']) for p in programs))
