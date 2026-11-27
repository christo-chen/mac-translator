"""Exercise the actual importer/prepare script in disposable fixture directories."""
import csv
import json
import os
from pathlib import Path
import re
import shutil
import sqlite3
import subprocess
import tempfile
import unittest
from contextlib import closing


class ChineseImportTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix='ChineseImport-')
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        app = Path(__file__).resolve().parents[1]
        for relative in ['scripts/prepare.sh', 'scripts/platform-target.sh', 'Config/Base.xcconfig', 'Tools/ImportECDICT.swift', 'Sources/Engines/ChineseReverseIndex.swift']:
            destination = self.root / relative
            destination.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(app / relative, destination)
        (self.root / 'Resources').mkdir()
        (self.root / 'Resources/AppIcon.icns').write_bytes(b'fixture icon, never read')
        # This suite exercises the ECDICT stage. The independent open-dictionary
        # stage has its own parser/integrity/rollback suite and must not download.
        (self.root / 'Tools/OpenDictionaryBuild.py').write_text('# isolated open-dictionary stage\n')
        self.database = self.root / 'Resources/ecdict.sqlite'
        with closing(sqlite3.connect(self.database)) as db, db:
            db.execute('create table sentinel(value text)')
            db.execute("insert into sentinel values('preserve on failure')")
        self.csv = self.root / 'fixture.csv'
        columns = ['word','phonetic','definition','translation','pos','collins','oxford','tag','bnc','frq','exchange','detail','audio']
        with self.csv.open('w') as output:
            writer = csv.writer(output); writer.writerow(columns)
            writer.writerow(['omit','','','vt. 省略（说明，括号）；省略的\n[网络] 噪音','', '3','1','','100','0','','',''])
            writer.writerow(['Proper','','','省略','','5','1','','10','0','','',''])

    def prepare(self, success=True):
        environment = dict(os.environ)
        environment.pop('DEEPSEEK_API_KEY', None)
        environment['ECDICT_CSV'] = str(self.csv)
        result = subprocess.run(['bash', str(self.root / 'scripts/prepare.sh')], env=environment, capture_output=True, text=True)
        safe = re.sub('s'+'k-'+r'''[^\s"'<>\\]*''', '', result.stderr)
        if success:
            self.assertEqual(result.returncode, 0, safe)
        else:
            self.assertNotEqual(result.returncode, 0)

    def test_old_database_rebuilds_and_current_database_is_reused(self):
        self.prepare()
        with closing(sqlite3.connect(self.database)) as db, db:
            self.assertEqual(db.execute('pragma user_version').fetchone()[0], 2)
            self.assertEqual(db.execute('select term,word from chinese_reverse order by term').fetchall(), [('省略','omit'),('省略的','omit')])
            self.assertTrue(db.execute("select name from sqlite_master where type='index' and name='idx_chinese_reverse_rank'").fetchone())
        previous = self.database.stat().st_mtime_ns
        self.prepare()
        self.assertEqual(self.database.stat().st_mtime_ns, previous)
        self.assertEqual(json.loads((self.root / 'build/import-results.json').read_text())['chinese_reverse_rows'], 2)

    def test_missing_reverse_table_rebuilds_even_with_current_version(self):
        with closing(sqlite3.connect(self.database)) as db, db:
            db.execute('pragma user_version=2')
        self.prepare()
        with closing(sqlite3.connect(self.database)) as db, db:
            self.assertEqual(db.execute('select count(*) from chinese_reverse').fetchone()[0], 2)

    def test_failed_import_preserves_previous_database_and_cleans_staging(self):
        self.csv.write_text('invalid header\n')
        self.prepare(success=False)
        with closing(sqlite3.connect(self.database)) as db, db:
            self.assertEqual(db.execute('select value from sentinel').fetchone()[0], 'preserve on failure')
        self.assertFalse(list((self.root / 'Resources').glob('ecdict.sqlite.rebuild.*')))
