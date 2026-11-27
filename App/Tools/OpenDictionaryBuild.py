#!/usr/bin/env python3
"""Build redistributable dictionaries with Python's standard library only.

OEWN is pinned; CC-CEDICT accepts the latest official export and validates its
declared licence/date/count and real sample lookups. Existing resources survive
any download, parsing, licence or database-validation failure.
"""
from pathlib import Path
import argparse
import datetime
import gzip
import hashlib
import json
import os
import re
import sqlite3
import tempfile
import time
import urllib.request
import xml.etree.ElementTree as ET
from contextlib import closing
import fcntl

SCHEMA = 1
WORDNET_URL = 'https://en-word.net/static/english-wordnet-2025.xml.gz'
WORDNET_SHA256 = '9ca6d1dcb75f822fdd66617f7d9da48142ace38dd544d6ad5e2feca1674ad3fe'
CEDICT_URL = 'https://www.mdbg.net/chinese/export/cedict/cedict_1_0_ts_utf-8_mdbg.txt.gz'
WORDNET_LICENSE = 'https://creativecommons.org/licenses/by/4.0/'
CEDICT_LICENSE = 'https://creativecommons.org/licenses/by-sa/4.0/'
CEDICT_MINIMUM = 100000
CEDICT_MAXIMUM = 500000


class LicenseMismatch(ValueError):
    pass


def sha256(path):
    digest = hashlib.sha256()
    with Path(path).open('rb') as source:
        for block in iter(lambda: source.read(1024 * 1024), b''):
            digest.update(block)
    return digest.hexdigest()


def cedict_lines(path):
    header, entries = [], []
    # This dataset is small (~12MB); keep parsing deterministic and reject every
    # malformed entry, rather than silently dropping data and accepting a prefix.
    total = 0
    with gzip.open(path, 'rt', encoding='utf-8') as source:
        for number, line in enumerate(source, 1):
            total += len(line)
            if total > 64 * 1024 * 1024:
                raise ValueError('CC-CEDICT exceeds the input size limit')
            line = line.strip()
            if not line:
                continue
            if line.startswith('#'):
                header.append(line)
                continue
            match = re.fullmatch(r'(\S+)\s+(\S+)\s+\[([^\]]*)\]\s+/(.*)/', line)
            if not match:
                raise ValueError('Malformed CC-CEDICT entry at line ' + str(number))
            traditional, simplified, pinyin, body = match.groups()
            glosses = [s.replace(r'\/', '/').strip() for s in re.split(r'(?<!\\)/', body) if s.strip()]
            if not glosses:
                raise ValueError('Empty CC-CEDICT gloss at line ' + str(number))
            entries.append((traditional, simplified, pinyin, json.dumps(glosses, ensure_ascii=False)))
    return '\n'.join(header), entries


def validate_cedict(path, minimum=CEDICT_MINIMUM, maximum=CEDICT_MAXIMUM):
    header, entries = cedict_lines(path)
    if not header.startswith('# CC-CEDICT'):
        raise ValueError('Missing CC-CEDICT file header')
    if CEDICT_LICENSE.rstrip('/') not in header or 'Creative Commons Attribution-ShareAlike 4.0' not in header:
        raise LicenseMismatch('CC-CEDICT licence differs from CC BY-SA 4.0; integration stopped')
    licence = re.search(r'^#! license=(\S+)$', header, re.M)
    if not licence or licence[1].rstrip('/') != CEDICT_LICENSE.rstrip('/'):
        raise LicenseMismatch('CC-CEDICT licence declaration differs from CC BY-SA 4.0; integration stopped')
    declared = re.search(r'^#! entries=(\d+)$', header, re.M)
    date = re.search(r'^#! date=(\S+)$', header, re.M)
    if not declared or not date:
        raise ValueError('Missing CC-CEDICT version/date or declared count')
    datetime.datetime.strptime(date[1], '%Y-%m-%dT%H:%M:%SZ')
    if len(entries) != int(declared[1]) or not minimum <= len(entries) <= maximum:
        raise ValueError('CC-CEDICT count mismatch or count outside the accepted range')
    return date[1], entries


def download(url, target, validator):
    target = Path(target)
    target.parent.mkdir(parents=True, exist_ok=True)
    descriptor, temporary = tempfile.mkstemp(prefix=target.name+'.',suffix='.download',dir=target.parent)
    os.close(descriptor)
    staging = Path(temporary)
    try:
        request = urllib.request.Request(url, headers={'User-Agent': 'MacTranslatorDictionaryBuild/1'})
        with urllib.request.urlopen(request, timeout=60) as response, staging.open('wb') as out:
            count = 0
            for block in iter(lambda: response.read(1024 * 1024), b''):
                count += len(block)
                if count > 64 * 1024 * 1024:
                    raise ValueError('Dictionary download exceeds the compressed size limit')
                out.write(block)
        validator(staging)
        os.replace(staging, target)
    finally:
        staging.unlink(missing_ok=True)


def validate_wordnet(path):
    if sha256(path) != WORDNET_SHA256:
        raise ValueError('OEWN 2025 SHA-256 mismatch')
    with gzip.open(path, 'rb') as source:
        count = 0
        for block in iter(lambda: source.read(1024 * 1024), b''):
            count += len(block)
            if count > 256 * 1024 * 1024:
                raise ValueError('OEWN exceeds the uncompressed size limit')


def metadata(connection, values):
    connection.execute('CREATE TABLE metadata(key TEXT PRIMARY KEY,value TEXT NOT NULL)')
    connection.executemany('INSERT INTO metadata VALUES (?,?)', [(k, str(v)) for k, v in values.items()])
    connection.execute('PRAGMA user_version=' + str(SCHEMA))


def import_wordnet(path, destination):
    started = time.monotonic()
    connection = sqlite3.connect(destination)
    try:
        connection.executescript('''PRAGMA journal_mode=OFF; PRAGMA synchronous=OFF;
        CREATE TABLE lexical_entries(id TEXT PRIMARY KEY,lemma TEXT NOT NULL COLLATE NOCASE,pos TEXT NOT NULL);
        CREATE TABLE senses(entry_id TEXT NOT NULL,synset_id TEXT NOT NULL,ordinal INTEGER NOT NULL,PRIMARY KEY(entry_id,synset_id));
        CREATE TABLE synsets(id TEXT PRIMARY KEY,pos TEXT NOT NULL,definition TEXT NOT NULL);
        CREATE TABLE examples(synset_id TEXT PRIMARY KEY,text TEXT NOT NULL);''')
        lexicon = None
        local = lambda element: element.tag.rsplit('}', 1)[-1]
        with gzip.open(path, 'rb') as source:
            for event, element in ET.iterparse(source, events=('start', 'end')):
                tag = local(element)
                if event == 'start' and tag == 'Lexicon':
                    lexicon = dict(element.attrib)
                    if lexicon.get('license', '').rstrip('/') != WORDNET_LICENSE.rstrip('/'):
                        raise LicenseMismatch('OEWN licence differs from CC BY 4.0; integration stopped')
                    if lexicon.get('version') != '2025' or lexicon.get('language') != 'en':
                        raise ValueError('Unexpected OEWN edition or language')
                if event != 'end':
                    continue
                if tag == 'LexicalEntry':
                    lemma = next((c for c in element if local(c) == 'Lemma'), None)
                    if lemma is None:
                        raise ValueError('OEWN lexical entry has no lemma')
                    identifier = element.attrib['id']
                    connection.execute('INSERT INTO lexical_entries VALUES (?,?,?)', (identifier, lemma.attrib['writtenForm'].replace('_', ' '), lemma.attrib['partOfSpeech']))
                    senses = [c for c in element if local(c) == 'Sense']
                    connection.executemany('INSERT OR IGNORE INTO senses VALUES (?,?,?)', [(identifier, c.attrib['synset'], i) for i, c in enumerate(senses)])
                    element.clear()
                elif tag == 'Synset':
                    definition = next((''.join(c.itertext()).strip() for c in element if local(c) == 'Definition'), '')
                    if not definition:
                        raise ValueError('OEWN synset has no definition')
                    identifier = element.attrib['id']
                    connection.execute('INSERT INTO synsets VALUES (?,?,?)', (identifier, element.attrib['partOfSpeech'], definition))
                    example = next((''.join(c.itertext()).strip() for c in element if local(c) == 'Example'), None)
                    if example:
                        connection.execute('INSERT INTO examples VALUES (?,?)', (identifier, example))
                    element.clear()
        if lexicon is None:
            raise ValueError('Missing OEWN lexicon header')
        connection.executescript('CREATE INDEX lemma_index ON lexical_entries(lemma); CREATE INDEX synset_members ON senses(synset_id);')
        counts = {name: connection.execute('SELECT count(*) FROM ' + name).fetchone()[0] for name in ['lexical_entries', 'senses', 'synsets', 'examples']}
        if not all(counts.values()) or connection.execute('SELECT count(*) FROM senses s LEFT JOIN synsets y ON y.id=s.synset_id WHERE y.id IS NULL').fetchone()[0]:
            raise ValueError('Incomplete OEWN relationships')
        result = dict(name='Open English WordNet', version='2025', source=WORDNET_URL, sha256=sha256(path), license='CC BY 4.0 + Princeton WordNet notices', license_url=WORDNET_LICENSE, schema_version=SCHEMA, **counts)
        metadata(connection, result)
        connection.commit()
        if connection.execute('PRAGMA integrity_check').fetchone()[0] != 'ok':
            raise ValueError('OEWN SQLite integrity check failed')
    finally:
        connection.close()
    result.update(import_seconds=time.monotonic() - started, bytes=Path(destination).stat().st_size)
    return result


def import_cedict(path, destination, minimum=CEDICT_MINIMUM, maximum=CEDICT_MAXIMUM):
    started = time.monotonic()
    date, rows = validate_cedict(path, minimum, maximum)
    connection = sqlite3.connect(destination)
    try:
        connection.executescript('PRAGMA journal_mode=OFF; PRAGMA synchronous=OFF; CREATE TABLE entries(traditional TEXT NOT NULL,simplified TEXT NOT NULL,pinyin TEXT NOT NULL,glosses TEXT NOT NULL);')
        connection.executemany('INSERT INTO entries VALUES (?,?,?,?)', rows)
        connection.executescript('CREATE INDEX traditional_index ON entries(traditional); CREATE INDEX simplified_index ON entries(simplified);')
        result = dict(name='CC-CEDICT', version=date, source=CEDICT_URL, sha256=sha256(path), license='CC BY-SA 4.0', license_url=CEDICT_LICENSE, schema_version=SCHEMA, entries=len(rows))
        metadata(connection, result)
        connection.commit()
        if connection.execute('PRAGMA integrity_check').fetchone()[0] != 'ok':
            raise ValueError('CC-CEDICT SQLite integrity check failed')
    finally:
        connection.close()
    result.update(import_seconds=time.monotonic() - started, bytes=Path(destination).stat().st_size)
    return result


def sample_queries(path, kind):
    with closing(sqlite3.connect('file:' + str(path) + '?mode=ro', uri=True)) as db:
        words = ['commit', 'run', 'go', 'good', 'well'] if kind == 'wordnet' else ['方便', '省略', '苹果', '蘋果']
        for word in words:
            sql = 'SELECT count(*) FROM lexical_entries e JOIN senses s ON s.entry_id=e.id JOIN synsets y ON y.id=s.synset_id WHERE lemma=?' if kind == 'wordnet' else 'SELECT count(*) FROM entries WHERE simplified=? OR traditional=?'
            params = (word,) if kind == 'wordnet' else (word, word)
            if db.execute(sql, params).fetchone()[0] == 0:
                raise ValueError('Post-import sample lookup failed for ' + kind)


def atomic_import(source, destination, kind):
    destination = Path(destination)
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=destination.name + '.rebuild-', dir=destination.parent) as temp:
        stage = Path(temp) / destination.name
        result = (import_wordnet if kind == 'wordnet' else import_cedict)(source, stage)
        sample_queries(stage, kind)
        stage.chmod(0o444)
        os.replace(stage, destination)
    return result


def valid(path, kind):
    if not path.exists():
        return False
    try:
        with closing(sqlite3.connect('file:' + str(path) + '?mode=ro', uri=True)) as db:
            if db.execute('PRAGMA user_version').fetchone()[0] != SCHEMA:
                return False
            values = dict(db.execute('SELECT key,value FROM metadata'))
            if kind == 'wordnet' and values.get('sha256') != WORDNET_SHA256:
                return False
            sample_queries(path, kind)
            return values
    except (sqlite3.Error,ValueError):
        return False


def ensure_unlocked(app, refresh_cedict=False):
    app = Path(app)
    cache = app / 'build/open-dictionaries'
    cache.mkdir(parents=True, exist_ok=True)
    resources = app / 'Resources'
    results = {}
    for kind, url in [('wordnet', WORDNET_URL), ('cedict', CEDICT_URL)]:
        database = resources / (kind + '.sqlite')
        previous = valid(database, kind)
        if previous and not (kind == 'cedict' and refresh_cedict):
            results[kind] = previous
            continue
        source = cache / (kind + '.gz')
        if kind == 'wordnet':
            if source.exists():
                validate_wordnet(source)
            else:
                download(url, source, validate_wordnet)
        else:
            download(url, source, validate_cedict)
        result = atomic_import(source, database, kind)
        results[kind] = result
        (cache / (kind + '-import.json')).write_text(json.dumps(result, ensure_ascii=False, indent=2) + '\n')
        print(json.dumps(result, ensure_ascii=False))
    target = resources / 'Licenses/build-info.json'
    target.parent.mkdir(parents=True, exist_ok=True)
    # Preserve the original measured import times when only reusing databases.
    if target.exists():
        old = json.loads(target.read_text())
        for key, result in results.items():
            if old.get(key, {}).get('sha256') == result.get('sha256'):
                results[key] = {**old[key], **result}
    data = json.dumps(results, ensure_ascii=False, indent=2) + '\n'
    if not target.exists() or target.read_text() != data:
        descriptor, name = tempfile.mkstemp(prefix='.build-info-',suffix='.tmp',dir=target.parent)
        stage = Path(name)
        try:
            with os.fdopen(descriptor,'w') as output:
                output.write(data)
            stage.chmod(0o444)
            os.replace(stage, target)
        finally:
            stage.unlink(missing_ok=True)
    return results


def ensure(app, refresh_cedict=False):
    cache = Path(app)/'build/open-dictionaries'
    cache.mkdir(parents=True,exist_ok=True)
    with (cache/'prepare.lock').open('w') as lock:
        fcntl.flock(lock,fcntl.LOCK_EX)
        return ensure_unlocked(app,refresh_cedict)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument('--refresh-cedict', action='store_true', help='Accept and validate the latest official export; never auto-update OEWN')
    args = parser.parse_args()
    ensure(args.app, args.refresh_cedict)
