import gzip
import importlib.util
import json
from pathlib import Path
import sqlite3
import tempfile
import unittest
from unittest.mock import patch
from contextlib import closing

spec = importlib.util.spec_from_file_location('open_build', Path(__file__).resolve().parents[1] / 'Tools/OpenDictionaryBuild.py')
build = importlib.util.module_from_spec(spec)
spec.loader.exec_module(build)


class OpenDictionaryImportTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary.name)

    def tearDown(self):
        self.temporary.cleanup()

    def gzip(self, name, text):
        path = self.root / name
        with gzip.open(path, 'wt', encoding='utf-8') as output:
            output.write(text)
        return path

    def cedict(self, count=3, licence=build.CEDICT_LICENSE, date='2026-11-26T03:10:43Z'):
        return '# CC-CEDICT\n# Creative Commons Attribution-ShareAlike 4.0 International License\n# ' + build.CEDICT_LICENSE + f'\n#! license={licence}\n#! entries={count}\n#! date={date}\n' + '方便 方便 [fang1 bian4] /a synthetic convenience/synthetic second sense/\n省略 省略 [sheng3 lu:e4] /synthetic omission/\n蘋果 苹果 [ping2 guo3] /synthetic fruit/\n'

    def testSyntheticWordNetSensesExamplesAndSynonymMembership(self):
        entries = ''.join(f'<LexicalEntry id="e{i}"><Lemma writtenForm="{word}" partOfSpeech="v"/><Sense synset="s1"/><Sense synset="s2"/></LexicalEntry>' for i, word in enumerate(['go', 'travel', 'commit', 'run', 'good', 'well']))
        xml = f'<LexicalResource><Lexicon language="en" version="2025" license="{build.WORDNET_LICENSE}">{entries}<Synset id="s1" partOfSpeech="v"><Definition>synthetic move</Definition><Example>First synthetic example.</Example><Example>Second example is not stored.</Example></Synset><Synset id="s2" partOfSpeech="n"><Definition>synthetic alternative</Definition></Synset></Lexicon></LexicalResource>'
        source = self.gzip('wn.gz', xml)
        database = self.root / 'wn.sqlite'
        result = build.import_wordnet(source, database)
        self.assertEqual((result['lexical_entries'], result['senses'], result['synsets'], result['examples']), (6, 12, 2, 1))
        build.sample_queries(database, 'wordnet')
        with closing(sqlite3.connect(database)) as db:
            self.assertEqual(db.execute('SELECT text FROM examples').fetchone()[0], 'First synthetic example.')
            self.assertEqual(db.execute('SELECT ordinal FROM senses WHERE entry_id=? ORDER BY ordinal', ('e0',)).fetchall(), [(0,), (1,)])
            self.assertEqual(db.execute('PRAGMA user_version').fetchone()[0], build.SCHEMA)

    def testSyntheticCcedictTraditionalSimplifiedPronunciationAndAllSenses(self):
        source = self.gzip('cc.gz', self.cedict())
        database = self.root / 'cc.sqlite'
        result = build.import_cedict(source, database, minimum=1, maximum=10)
        self.assertEqual(result['entries'], 3)
        build.sample_queries(database, 'cedict')
        with closing(sqlite3.connect(database)) as db:
            row = db.execute('SELECT pinyin,glosses FROM entries WHERE simplified=?', ('方便',)).fetchone()
            self.assertEqual(row[0], 'fang1 bian4')
            self.assertEqual(len(json.loads(row[1])), 2)
            self.assertEqual(db.execute('SELECT simplified FROM entries WHERE traditional=?', ('蘋果',)).fetchone()[0], '苹果')

    def testLatestCcedictAcceptsNewDigestAndRecordsDate(self):
        first = self.gzip('first.gz', self.cedict())
        second = self.gzip('second.gz', self.cedict(date='2026-11-27T03:10:43Z').replace('synthetic fruit', 'new synthetic fruit'))
        self.assertNotEqual(build.sha256(first), build.sha256(second))
        for source, date in [(first, '2026-11-26T03:10:43Z'), (second, '2026-11-27T03:10:43Z')]:
            result = build.import_cedict(source, self.root / (source.stem+'.sqlite'), minimum=1, maximum=10)
            self.assertEqual(result['version'], date)
            self.assertEqual(result['sha256'], build.sha256(source))

    def testLicencesHeaderTruncationAndCountAreMandatory(self):
        variants = [self.cedict().replace('# CC-CEDICT', '# unknown'), self.cedict(count=4), self.cedict().replace('/synthetic fruit/', '/unfinished'), self.cedict().replace('#! date=', '#! missing=')]
        for index, text in enumerate(variants):
            with self.subTest(index=index), self.assertRaises(ValueError):
                build.validate_cedict(self.gzip(str(index)+'.gz', text), minimum=1, maximum=10)
        with self.assertRaises(build.LicenseMismatch):
            build.validate_cedict(self.gzip('bad-licence.gz', self.cedict(licence='https://example.invalid/restricted')), minimum=1, maximum=10)
        with self.assertRaises(ValueError):
            build.validate_cedict(self.gzip('too-small.gz', self.cedict()))

    def testPinnedWordNetRejectsDifferentHashAndDifferentLicence(self):
        source = self.gzip('bad-wn.gz', '<LexicalResource><Lexicon version="2025" language="en" license="restricted"/></LexicalResource>')
        with self.assertRaises(ValueError):
            build.validate_wordnet(source)
        with self.assertRaises(build.LicenseMismatch):
            build.import_wordnet(source, self.root/'bad-wn.sqlite')

    def testFailedImportKeepsOldDatabaseAndCleansStaging(self):
        destination = self.root / 'cedict.sqlite'
        destination.write_bytes(b'previous complete resource')
        source = self.gzip('incomplete.gz', self.cedict(count=900000))
        with self.assertRaises(ValueError):
            build.atomic_import(source, destination, 'cedict')
        self.assertEqual(destination.read_bytes(), b'previous complete resource')
        self.assertEqual(list(self.root.glob('cedict.sqlite.rebuild-*')), [])

    def testFailedDownloadKeepsOldFileAndRemovesPartial(self):
        target = self.root/'latest.gz'
        target.write_bytes(b'old complete download')
        class FailedResponse:
            calls = 0
            def __enter__(self): return self
            def __exit__(self, *args): pass
            def read(self, count):
                self.calls += 1
                if self.calls == 1: return b'partial'
                raise OSError('synthetic connection failure')
        with patch.object(build.urllib.request, 'urlopen', return_value=FailedResponse()), self.assertRaises(OSError):
            build.download('https://example.invalid/dictionary', target, lambda _: None)
        self.assertEqual(target.read_bytes(), b'old complete download')
        self.assertFalse(target.with_suffix('.gz.download').exists())
        self.assertEqual(list(self.root.glob('latest.gz.*.download')), [])
