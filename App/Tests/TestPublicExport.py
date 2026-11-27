"""Disposable Git repositories only; no accounts, remote operations or real credentials."""
from contextlib import redirect_stdout, redirect_stderr
import importlib.util
import io
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location('public_export', ROOT/'scripts/export_public.py')
EXPORT = importlib.util.module_from_spec(SPEC); SPEC.loader.exec_module(EXPORT)


class PublicExportTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='PublicExport-');self.addCleanup(self.temp.cleanup)
        self.source = Path(self.temp.name)/'source';self.source.mkdir()
        self.output = Path(self.temp.name)/'public'
        for name in ['export_public.py','export-public.sh','public-export-excludes.txt','oxford-sample-fingerprints.json']:
            p=self.source/'scripts'/name;p.parent.mkdir(exist_ok=True);shutil.copy2(ROOT/'scripts'/name,p)
        self.write('App/Config/Base.xcconfig','MARKETING_VERSION = 0.1.0\n')
        self.write('.gitignore','build/\nApp/Config/Local.xcconfig\n')
        self.write('source.swift','// authored public fixture\n')
        EXPORT.git(self.source,'init','--initial-branch=main');self.commit()

    def write(self,name,content):
        p=self.source/name;p.parent.mkdir(parents=True,exist_ok=True)
        if isinstance(content,bytes):p.write_bytes(content)
        else:p.write_text(content)

    def commit(self):
        EXPORT.git(self.source,'add','--all')
        EXPORT.git(self.source,'-c','user.name=SourceFixture','-c','user.email=source-fixture@users.noreply.github.com','commit','-m','fixture')

    def export(self,**kwargs):
        output=io.StringIO()
        with redirect_stdout(output),redirect_stderr(output):
            value=EXPORT.export(self.source,self.output,**kwargs)
        return value,output.getvalue()

    def test_initial_incremental_deletion_identity_and_configuration(self):
        self.write('docs/private.md','not public');self.write('spike/notes.md','not public')
        self.write('AGENTS.md','private instructions');self.write('build/cached.txt','ignored')
        self.write('nested/node_modules/fake/index.js','excluded');self.commit()
        self.write('download.gz',b'fixture archive');self.write('sample.zip',b'fixture archive');self.commit()
        self.write('untracked.txt','not committed')
        changed,_=self.export(name='Public Fixture',email='123+fixture@users.noreply.github.com')
        self.assertTrue(changed)
        for path in ['docs','spike','AGENTS.md','build','nested/node_modules','untracked.txt','download.gz','sample.zip']:
            self.assertFalse((self.output/path).exists())
        self.assertEqual(EXPORT.git(self.output,'rev-list','--count','HEAD').stdout.strip(),b'1')
        self.assertEqual(EXPORT.git(self.output,'log','-1','--format=%s').stdout.strip(),b'Initial public release v0.1.0')
        self.assertEqual(EXPORT.git(self.output,'log','-1','--format=%ae').stdout.strip(),b'123+fixture@users.noreply.github.com')
        EXPORT.git(self.output,'config','remote.origin.url','https://example.invalid/public.git')
        configuration=(self.output/'.git/config').read_bytes()
        changed,_=self.export();self.assertFalse(changed)
        (self.source/'source.swift').unlink();self.write('replacement.swift','// next fixture\n');self.commit()
        changed,_=self.export(message='Public update fixture');self.assertTrue(changed)
        self.assertFalse((self.output/'source.swift').exists());self.assertTrue((self.output/'replacement.swift').exists())
        self.assertEqual(EXPORT.git(self.output,'rev-list','--count','HEAD').stdout.strip(),b'2')
        self.assertEqual(EXPORT.git(self.output,'log','-1','--format=%s').stdout.strip(),b'Public update fixture')
        self.assertEqual((self.output/'.git/config').read_bytes(),configuration)

    def test_dirty_source_or_destination_is_preserved(self):
        self.write('source.swift','// uncommitted')
        with self.assertRaises(EXPORT.ExportError):self.export()
        self.assertFalse(self.output.exists())
        self.commit();self.export();(self.output/'source.swift').write_text('local edit')
        with self.assertRaises(EXPORT.ExportError):self.export()
        self.assertEqual((self.output/'source.swift').read_text(),'local edit')

    def test_cli_author_overrides_do_not_write_user_configuration(self):
        result=subprocess.run(['bash',str(self.source/'scripts/export-public.sh'),'--output',str(self.output),
                               '--author-name','Public Fixture','--author-email','456+fixture@users.noreply.github.com'],capture_output=True,text=True)
        self.assertEqual(result.returncode,0,result.stderr)
        self.assertEqual(EXPORT.git(self.output,'log','-1','--format=%an%n%ae%n%s').stdout.decode().splitlines(),
                         ['Public Fixture','456+fixture@users.noreply.github.com','Initial public release v0.1.0'])
        self.write('source.swift','// committed CLI update');self.commit()
        result=subprocess.run(['bash',str(self.source/'scripts/export-public.sh'),'--output',str(self.output),
                               '--message','CLI public update'],capture_output=True,text=True)
        self.assertEqual(result.returncode,0,result.stderr)
        self.assertEqual(EXPORT.git(self.output,'log','-1','--format=%s').stdout.strip(),b'CLI public update')
        self.assertNotIn('[user]',(self.output/'.git/config').read_text())

    def test_private_author_identity_is_not_exported(self):
        self.write('profile.txt','Private Fixture')
        EXPORT.git(self.source,'config','user.name','Private Fixture');self.commit()
        with self.assertRaises(EXPORT.ExportError):self.export()
        self.assertFalse((self.output/'.git').exists())

    def test_safety_findings_never_echo_material_and_never_commit(self):
        self.export();before=EXPORT.git(self.output,'rev-parse','HEAD').stdout
        values=['s'+'k-'+'F'*32,'Authorization'+': Bearer'+' fake-token','-----BEGIN '+'PRIVATE KEY-----',
                '/Users/'+'fixture-person/document','contact'+'@example.invalid','1'+'39'+'12345678','08'+'71234567']
        for index,value in enumerate(values):self.write('unsafe-'+str(index)+'.txt','safe\n'+value+'\n')
        self.write('binary.fixture',b'\xff'+values[0].encode());self.commit()
        buffer=io.StringIO()
        with redirect_stdout(buffer),redirect_stderr(buffer),self.assertRaises(EXPORT.ExportError):
            EXPORT.export(self.source,self.output)
        for index,value in enumerate(values):
            self.assertIn('unsafe-'+str(index)+'.txt:2:',buffer.getvalue());self.assertNotIn(value,buffer.getvalue())
        self.assertEqual(EXPORT.git(self.output,'rev-parse','HEAD').stdout,before)
        self.assertFalse((self.output/'unsafe-0.txt').exists())

    def test_local_team_original_samples_and_large_files_are_blocked(self):
        self.write('App/Config/Local.xcconfig','DEVELOPMENT_TEAM = '+ 'AB12'+'CD34EF\n')
        self.write('team.txt','AB12'+'CD34EF')
        self.write('App/Tests/Fixtures/Oxford'+'Detail.json','{}')
        sample='The cobalt lantern circles seven silver bridges before dawn'
        hashes=[x[0] for x in EXPORT.fingerprints(sample)]
        self.write(EXPORT.FINGERPRINTS,json.dumps(hashes));self.write('copied.txt',sample)
        self.write('large.fixture',b'x'*(EXPORT.MAX_BYTES+1));self.commit()
        buffer=io.StringIO()
        with redirect_stdout(buffer),redirect_stderr(buffer),self.assertRaises(EXPORT.ExportError):EXPORT.export(self.source,self.output)
        for code in ['private_identity','original_oxford_filename','original_oxford_fingerprint','over_10_MB']:
            self.assertIn(code,buffer.getvalue())
        self.assertFalse((self.output/'.git').exists())

    def test_unrecognized_directory_and_symbolic_links_are_not_overwritten(self):
        self.output.mkdir();(self.output/'keep.txt').write_text('keep')
        with self.assertRaises(EXPORT.ExportError):self.export()
        self.assertEqual((self.output/'keep.txt').read_text(),'keep')
        shutil.rmtree(self.output)
        (self.source/'linked.swift').symlink_to('source.swift');self.commit()
        with self.assertRaises(EXPORT.ExportError):self.export()


if __name__=='__main__':unittest.main()
