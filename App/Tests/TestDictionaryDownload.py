"""Downloader integrity and atomic replacement, using a local fake curl."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


class DictionaryDownloadTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory(prefix='DictionaryDownload-');self.addCleanup(self.temp.cleanup)
        self.root=Path(self.temp.name);self.destination=self.root/'cache/ecdict.csv'
        self.destination.parent.mkdir();self.destination.write_text('old source')
        self.input=self.root/'input.csv';self.bin=self.root/'bin';self.bin.mkdir()
        self.script=Path(__file__).resolve().parents[1]/'scripts/download-ecdict.sh'

    def run_download(self,fail=False):
        curl=self.bin/'curl'
        curl.write_text('#!/usr/bin/env python3\nimport pathlib,shutil,sys\n'
                        'shutil.copyfile('+repr(str(self.input))+',sys.argv[sys.argv.index("-o")+1])\n'
                        'sys.exit('+str(7 if fail else 0)+')\n');curl.chmod(0o755)
        child=dict(os.environ);child['PATH']=str(self.bin)+os.pathsep+child['PATH']
        for name in ['DEEPSEEK_API_KEY','CLOUDFLARE_API_TOKEN','CLOUDFLARE_API_KEY','CF_API_TOKEN','CF_API_KEY']:child.pop(name,None)
        return subprocess.run(['bash',str(self.script),str(self.destination)],env=child,capture_output=True,text=True)

    def test_valid_download_replaces_source_after_integrity_check(self):
        self.input.write_text('word,phonetic,translation,exchange\n'+('fixture,,,\n'*100000))
        result=self.run_download();self.assertEqual(result.returncode,0,result.stderr)
        self.assertEqual(self.destination.read_bytes(),self.input.read_bytes())
        self.assertFalse(list(self.destination.parent.glob('*.download.*')))

    def test_invalid_download_preserves_source_and_cleans_staging(self):
        self.input.write_text('<html>not dictionary data</html>')
        result=self.run_download();self.assertNotEqual(result.returncode,0)
        self.assertEqual(self.destination.read_text(),'old source')
        self.assertFalse(list(self.destination.parent.glob('*.download.*')))

    def test_failed_transfer_preserves_source_and_cleans_staging(self):
        self.input.write_text('partial transfer')
        result=self.run_download(fail=True);self.assertNotEqual(result.returncode,0)
        self.assertEqual(self.destination.read_text(),'old source')
        self.assertFalse(list(self.destination.parent.glob('*.download.*')))


if __name__=='__main__':unittest.main()
