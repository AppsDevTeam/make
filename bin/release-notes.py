#!/usr/bin/env python3
"""Dopíše záznam nové verze do release notes (docs/release-notes.md).

    release-notes.py <verze> <soubor release notes> [<model>]

Kdo záznam napíše, v tomhle pořadí:
  1. claude CLI (Claude Code, přihlášení vývojáře) - lokálně vždy, i s ANTHROPIC_API_KEY v prostředí,
     ať se omylem neplatí API
  2. Claude API s ANTHROPIC_API_KEY - CI (adt/ci: publish stage vydá tag a GitLab Release), kde
     přihlášený Claude Code není
  3. nikdo: do souboru se vloží kostra záznamu, vypíšou se commity a otevře se $EDITOR

Zadání je vestavěné (DEFAULT_PROMPT, `$1` = verze, `$2` = soubor), projekt ho může nahradit
souborem v RELEASE_NOTES_PROMPT (YAML hlavička se zahodí). Claude dostane commity od posledního tagu
(zprávy, těla, změněné soubory) a začátek dosavadních release notes kvůli stylu; vrátí jen nový
záznam, skript ho vloží za oddělovač `---` pod blok „Schéma verzování" (nad nejnovější záznam).
Soubor bez oddělovače dostane záznam na konec, chybějící soubor se založí s hlavičkou.
"""

import datetime
import json
import os
import pwd
import shutil
import re
import subprocess
import sys
import urllib.error
import urllib.request

DEFAULT_MODEL = 'claude-opus-5-5'
API_URL = 'https://api.anthropic.com/v1/messages'

DEFAULT_PROMPT = """Připrav release notes pro verzi **$1** do `$2`.

## Formát záznamu

```
## $1 (D.M.RRRR)

**Oblast:**
- popis změny…
```

- Datum = dnešní den ve formátu `D.M.RRRR` (bez úvodních nul)
- Změny seskupuj podle funkčních oblastí, které už soubor používá — novou oblast zaveď,
  jen když žádná existující nesedí

## Pravidla

- Piš česky, věcně a konkrétně — uživatelsky viditelné změny popiš tak, aby jim rozuměl
  i ne-programátor; u technických změn uveď dotčené třídy/komponenty v backtickách
- Interní drobnosti (CI, refactoring, úpravy testů) shrň do jedné–dvou odrážek
  v sekci **Infrastruktura**
- Vynech commity typu „fix", „wip" bez obsahu — informaci dohledej z diffu,
  nebo je sluč do souhrnné odrážky
- Drž se přesně stylu dosavadních záznamů
"""

FILE_HEADER = """# Release Notes

Historie releasů projektu. Nový záznam dopisuje `make release`.

## Schéma verzování

Projekt používá kalendářní verzování (CalVer) **vRRRR.M.N** — nejde o sémantické verzování,
číslo verze nevypovídá o povaze změny:

- **RRRR** je rok
- **M** je měsíc (1 = leden … 12 = prosinec, bez úvodní nuly)
- **N** je pořadí releasu v rámci měsíce (od 1)

Příklad: `v2026.10.2` = druhý release v říjnu 2026.

---
"""

SYSTEM = (
    'Jsi technický redaktor projektu. Dostaneš zadání (skill release-notes), commity od '
    'posledního releasu a začátek dosavadního souboru release notes. Odpověz POUZE textem '
    'nového záznamu v Markdownu přesně ve formátu ze zadání (začíná řádkem `## <verze> (<datum>)`), '
    'bez úvodu, komentářů, ohraničení kódem ani čehokoli dalšího. Do záznamu nepiš commit, '
    'který jen přidává release notes.'
)


def sh(*args, check=True):
    return subprocess.run(args, capture_output=True, text=True, check=check).stdout


def die(message):
    print(f'release-notes: {message}', file=sys.stderr)
    sys.exit(1)


def load_prompt(version, path_notes):
    path = os.environ.get('RELEASE_NOTES_PROMPT', '')
    text = DEFAULT_PROMPT
    if path:
        if not os.path.exists(path):
            die(f'RELEASE_NOTES_PROMPT={path} neexistuje')
        with open(path, encoding='utf-8') as f:
            text = f.read()
        text = re.sub(r'\A---\n.*?\n---\n', '', text, count=1, flags=re.S)
    return text.replace('$1', version).replace('$2', path_notes)


def git_range():
    last = sh('git', 'describe', '--tags', '--abbrev=0', '--match', 'v*', check=False).strip()
    # první release bez tagu: celá historie by byla na stovky commitů, bere se posledních 50
    return last, ([f'{last}..HEAD'] if last else ['HEAD', '-n', '50'])


def git_context():
    last, rng = git_range()
    log = sh('git', 'log', *rng, '--no-merges', '--date=short',
             '--pretty=format:commit %h (%ad, %an)%n%s%n%n%b%n--')
    stat = sh('git', 'log', *rng, '--no-merges', '--stat=120', '--pretty=format:commit %h')
    if not log.strip():
        die(f'žádné commity od {last or "začátku"} - není co zapsat')
    return last, log[:80000], stat[:40000]


def call_api(model, system, user):
    key = os.environ.get('ANTHROPIC_API_KEY')
    if not key:
        die('ANTHROPIC_API_KEY chybí v prostředí')
    body = {
        'model': model,
        'max_tokens': 8000,
        'system': system,
        'messages': [{'role': 'user', 'content': user}],
        # při odmítnutí bezpečnostním klasifikátorem zkusí API jiný model samo
        'fallbacks': 'default',
    }
    req = urllib.request.Request(API_URL, data=json.dumps(body).encode(), headers={
        'content-type': 'application/json',
        'x-api-key': key,
        'anthropic-version': '2023-06-01',
        'anthropic-beta': 'server-side-fallback-2026-07-01',
    })
    try:
        with urllib.request.urlopen(req, timeout=600) as resp:
            data = json.load(resp)
    except urllib.error.HTTPError as e:
        die(f'Claude API {e.code}: {e.read().decode(errors="replace")[:2000]}')
    except urllib.error.URLError as e:
        die(f'Claude API nedostupné: {e.reason}')
    if data.get('stop_reason') == 'refusal':
        die(f'Claude API odmítlo požadavek: {data.get("stop_details")}')
    if data.get('stop_reason') == 'max_tokens':
        die('odpověď Claude API je useknutá (max_tokens)')
    text = ''.join(b.get('text', '') for b in data.get('content', []) if b.get('type') == 'text')
    usage = data.get('usage', {})
    print(f'release-notes: API {model}, tokeny in {usage.get("input_tokens")} / out {usage.get("output_tokens")}',
          file=sys.stderr)
    return clean_entry(text)


def call_cli(model, system, user):
    # USER=<uid> z .env projektu (make ho exportuje) by claude hledal přihlášení pod účtem "501"
    env = dict(os.environ, USER=pwd.getpwuid(os.getuid()).pw_name)
    # bez nástrojů: kontext (commity, soubor) dostane v zadání, vrátí jen text záznamu
    result = subprocess.run(
        ['claude', '-p', '--model', model, '--append-system-prompt', system,
         '--disallowedTools', 'Bash Edit Write NotebookEdit Read Glob Grep WebFetch WebSearch Task'],
        input=user, capture_output=True, text=True, env=env)
    if result.returncode != 0:
        die(f'claude CLI skončilo kódem {result.returncode}: {(result.stderr or result.stdout)[:2000]}')
    print(f'release-notes: claude CLI {model}', file=sys.stderr)
    return clean_entry(result.stdout)


def clean_entry(text):
    text = text.strip()
    text = re.sub(r'\A```(?:markdown|md)?\n(.*)\n```\Z', r'\1', text, flags=re.S).strip()
    if not text.startswith('## '):
        die(f'odpověď nezačíná záznamem `## <verze>`:\n{text[:500]}')
    return text


def write_by_hand(path, version, today, log):
    if not sys.stdin.isatty():
        die('není claude CLI ani ANTHROPIC_API_KEY a bez terminálu nejde otevřít editor')
    insert_entry(path, f'## {version} ({today.day}.{today.month}.{today.year})\n\n**Oblast:**\n- …')
    print(f'release-notes: bez Clauda - kostra záznamu je v {path}, doplň ho. Commity od posledního tagu:\n',
          file=sys.stderr)
    print(sh('git', 'log', *log, '--no-merges', '--pretty=format:  %h %s'), file=sys.stderr)
    subprocess.run([os.environ.get('VISUAL') or os.environ.get('EDITOR') or 'vi', path], check=True)


def insert_entry(path, entry):
    if os.path.exists(path):
        with open(path, encoding='utf-8') as f:
            content = f.read()
    else:
        os.makedirs(os.path.dirname(path) or '.', exist_ok=True)
        content = FILE_HEADER
    m = re.search(r'^---\n', content, flags=re.M)
    if m:
        content = content[:m.end()] + '\n' + entry + '\n\n' + content[m.end():].lstrip('\n')
    else:
        content = content.rstrip('\n') + '\n\n' + entry + '\n'
    with open(path, 'w', encoding='utf-8') as f:
        f.write(content)


def main():
    if len(sys.argv) < 3:
        die('použití: release-notes.py <verze> <soubor> [<model>]')
    version, path = sys.argv[1], sys.argv[2]
    model = sys.argv[3] if len(sys.argv) > 3 and sys.argv[3] else DEFAULT_MODEL
    if os.path.exists(path):
        with open(path, encoding='utf-8') as f:
            existing = f.read()
        if re.search(rf'^## {re.escape(version)}\b', existing, flags=re.M):
            die(f'{path} už záznam {version} má')
        head = '\n'.join(existing.splitlines()[:160])
    else:
        head = '(soubor zatím neexistuje, založí se s hlavičkou)'
    today = datetime.date.today()
    claude = shutil.which('claude')
    if not claude and not os.environ.get('ANTHROPIC_API_KEY'):
        write_by_hand(path, version, today, git_range()[1])
        return
    last, log, stat = git_context()
    user = (
        f'{load_prompt(version, path)}\n\n'
        f'Dnešní datum: {today.day}.{today.month}.{today.year}\n'
        f'Poslední tag: {last or "žádný (první release - níže je jen posledních 50 commitů, popiš je jako první verzi)"}\n\n'
        f'## Commity od posledního tagu\n\n{log}\n\n'
        f'## Změněné soubory po commitech\n\n{stat}\n\n'
        f'## Začátek dosavadního souboru {path} (drž se stylu záznamů)\n\n{head}\n'
    )
    entry = call_cli(model, SYSTEM, user) if claude else call_api(model, SYSTEM, user)
    insert_entry(path, entry)
    print(entry)


if __name__ == '__main__':
    main()
