import contextlib
import importlib.util
import io
import json
from pathlib import Path
import plistlib
import re
import tempfile
import sys
import unittest
from unittest import mock

APP=Path(__file__).resolve().parents[1]
spec=importlib.util.spec_from_file_location('real_shots',APP/'scripts/real_dictionary_shots.py')
shots=importlib.util.module_from_spec(spec);spec.loader.exec_module(shots)

class FakeDesktop:
    def __init__(self,app,running=True,fail=None):
        self.app=app;self.running=running;self.fail=fail;self.restores=0;self.stops=[]
    def installed_running(self):return self.running
    def stop(self,paths):self.stops.append(paths)
    def restore(self):self.restores+=1;return self.fail!='restore'
    def command(self,args,log,real_run=False):
        if args[0]=='xcrun':
            (self.app/'build/real-shots-run/staged').rename(self.app/'build/real-shots-run/attachments');return 0
        if self.fail=='exception':raise RuntimeError('simulated')
        if self.fail=='interrupt':raise KeyboardInterrupt()
        if not real_run:
            if self.fail=='build':return 65
            path=self.app/'build/DerivedData/Build/Products';path.mkdir(parents=True)
            (path/'MacTranslatorRealShots_macosx.xctestrun').write_bytes(plistlib.dumps({'shots':{'BlueprintName':shots.TARGET,'TestBundlePath':'__TESTROOT__/Debug/shots.xctest'}}))
            return 0
        output=self.app/'build/real-shots-run/staged';output.mkdir();manifest=[];results=[]
        (self.app/'build/real-shots-run/result.xcresult').mkdir()
        for i,word in enumerate(['plim','绒纸']):
            success=(self.fail!='partial' or i==0) and self.fail!='early'
            filename=f'{i+1:02d}-{word}-detail-first.png'
            if success and self.fail!='missing_png':
                (output/filename).write_bytes(b'synthetic png placeholder')
                manifest.append({'filename':filename,'word':word,'step':'detail-first','expanded':False})
            results.append({'word':word,'success':success,'reason':'oxford_absent' if self.fail=='oxford_absent' else 'not_run' if self.fail=='early' else 'completed' if success else 'simulated_failure','fallback':self.fail=='oxford_absent' or i==1})
        index='real-shots-index-000003.json'
        (output/index).write_text(json.dumps({'screenshots':manifest,'results':results,'active_stage':'controls_wait' if self.fail=='early' else 'return'},ensure_ascii=False))
        attachments=[{'exportedFileName':row['filename'],'suggestedHumanReadableName':'real-shot-'+row['filename']+'_0_12345678-1234-1234-1234-123456789ABC.png'} for row in manifest]
        attachments.append({'exportedFileName':index,'suggestedHumanReadableName':index+'_0_12345678-1234-1234-1234-123456789ABC.json'})
        older='real-shots-index-000002.json';(output/older).write_text('{}')
        attachments.append({'exportedFileName':older,'suggestedHumanReadableName':older+'_0_12345678-1234-1234-1234-123456789ABC.json'})
        (output/'manifest.json').write_text(json.dumps([{'testIdentifier':'RealDictionaryShotsTests/testRealDictionaryScreenshots()','attachments':attachments}]))
        return 1 if self.fail in ['partial','early'] else 0

class RealDictionaryShotScriptTests(unittest.TestCase):
    def exercise(self,running=True,fail=None):
        with tempfile.TemporaryDirectory() as directory:
            app=Path(directory)/'App';app.mkdir()
            output=app/'build/real-shots';output.mkdir(parents=True);(output/'old.png').write_bytes(b'old')
            desktop=FakeDesktop(app,running,fail);console=io.StringIO()
            original_remove=shots.shutil.rmtree
            def remove(path,*args,**kwargs):
                if fail=='cleanup' and Path(path).name=='result.xcresult':raise OSError('simulated')
                return original_remove(path,*args,**kwargs)
            with contextlib.redirect_stdout(console),mock.patch.object(shots.shutil,'rmtree',side_effect=remove):
                if fail in ['restore','cleanup']:
                    with self.assertRaisesRegex(RuntimeError,'restore_failed' if fail=='restore' else 'cleanup_failed'):shots.execute(app,['plim','绒纸'],desktop)
                    code=1
                else:code=shots.execute(app,['plim','绒纸'],desktop)
            self.assertFalse((output/'old.png').exists())
            value=json.loads((output/'index.json').read_text())
            self.assertIn(str(output),console.getvalue());self.assertIn('plim：',console.getvalue());self.assertIn('绒纸：',console.getvalue())
            self.assertEqual(desktop.restores,1 if running else 0)
            return code,value,console.getvalue()
    def testSuccessClearsOldShotsRestoresInstalledAppAndPrintsEveryWord(self):
        code,value,console=self.exercise();self.assertEqual(code,0)
        self.assertTrue(all(row['success'] for row in value['results']));self.assertIn('正式版已恢复',console)
    def testBuildFailureStillRestoresAppAndReportsEveryWord(self):
        code,value,_=self.exercise(fail='build');self.assertEqual(code,1)
        self.assertTrue(all(row['reason']=='build_failed' for row in value['results']))
    def testPartialFailureKeepsCompletedScreenshotsAndRestores(self):
        code,value,_=self.exercise(fail='partial');self.assertEqual(code,1)
        self.assertTrue(value['results'][0]['success']);self.assertFalse(value['results'][1]['success']);self.assertEqual(len(value['screenshots']),1)
    def testNeverOpensInstalledAppIfItWasNotRunning(self):
        code,value,_=self.exercise(running=False)
        self.assertEqual(code,0);self.assertFalse(value['installed_app_was_running']);self.assertFalse(value['restored_installed_app'])
    def testUnexpectedFailureAndInterruptionBothRestore(self):
        self.assertEqual(self.exercise(fail='exception')[0],1);self.assertEqual(self.exercise(fail='interrupt')[0],130)
    def testMissingScreenshotsCannotReportSuccess(self):
        code,value,_=self.exercise(fail='missing_png');self.assertEqual(code,1)
        self.assertTrue(all(row['reason']=='screenshot_missing' for row in value['results']))
    def testRestorationFailureIsReportedAfterPerWordSummary(self):
        code,value,console=self.exercise(fail='restore');self.assertEqual(code,1);self.assertFalse(value['restored_installed_app']);self.assertIn('恢复失败',console)
        code,value,console=self.exercise(fail='cleanup');self.assertEqual(code,1);self.assertFalse(value['script_success']);self.assertTrue(value['restored_installed_app']);self.assertIn('清理失败',console)
    def testRunFileGateRelocationAndNoAutomaticAttachments(self):
        with tempfile.TemporaryDirectory() as directory:
            root=Path(directory);source=root/'input.xctestrun';target=root/'output.xctestrun'
            for original in [{'target':{'BlueprintName':shots.TARGET,'TestBundlePath':'__TESTROOT__/Debug/test.xctest'}},{'TestConfigurations':[{'TestTargets':[{'BlueprintName':shots.TARGET,'TestBundlePath':'__TESTROOT__/Debug/test.xctest'}]}]}]:
                (root/'config.json').write_text(json.dumps({'words':['plim']}))
                source.write_bytes(plistlib.dumps(original));shots.patch_run(source,target,root/'config.json')
                parsed=plistlib.loads(target.read_bytes());entry=parsed.get('target') or parsed['TestConfigurations'][0]['TestTargets'][0]
                self.assertEqual(entry['EnvironmentVariables']['RUN_REAL_DICTIONARY_SHOTS'],'1')
                self.assertEqual(entry['EnvironmentVariables']['DEEPSEEK_API_KEY'],'')
                self.assertEqual(json.loads(entry['EnvironmentVariables']['REAL_DICTIONARY_SHOTS_CONFIGURATION']),{'words':['plim']})
                self.assertNotIn('REAL_DICTIONARY_SHOTS_CONFIG',entry['EnvironmentVariables'])
                self.assertEqual(entry['TestBundlePath'],str(root/'Debug/test.xctest'))
                self.assertEqual(entry['SystemAttachmentLifetime'],'keepNever');self.assertEqual(entry['UserAttachmentLifetime'],'keepAlways')
    def testScreenshotTargetExcludedFromNormalCatalogueAndPublicSnapshot(self):
        spec=importlib.util.spec_from_file_location('ui_summary',APP/'scripts/ui_test_summary.py');summary=importlib.util.module_from_spec(spec);spec.loader.exec_module(summary)
        normal=summary.declared_tests(APP/'UITests');self.assertEqual(len(normal),43)
        self.assertFalse(any('RealDictionaryShots' in name for name in normal))
        spec=importlib.util.spec_from_file_location('export_scan',APP.parent/'scripts/export_public.py');export=importlib.util.module_from_spec(spec);spec.loader.exec_module(export)
        patterns=(APP.parent/'scripts/public-export-excludes.txt').read_text().splitlines()
        self.assertTrue(export.excluded('App/build/real-shots/01-plim-detail-first.png',patterns))
        self.assertTrue(export.excluded('App/build/real-shots/index.json',patterns))
        self.assertFalse(export.excluded('App/scripts/real-dictionary-shots.sh',patterns))
        self.assertFalse(export.excluded('App/RealDictionaryUITests/RealDictionaryShotsTests.swift',patterns))
    def testCredentialSanitizerDoesNotRetainSyntheticPrefix(self):
        self.assertNotIn('s'+'k-',shots.safe_line('failure '+'s'+'k-'+'synthetic-token'))

    def testRuntimeDiagnosticsKeepAssertionsAndTimeoutButDropAccessibilityPayload(self):
        log=shots.RuntimeLogFilter()
        lines=["RealDictionaryShotsTests.swift:99: error: assertion failed: shot_timeout word=plim stage=input element=query.input timeout=12s\n",
               "Element subtree:\n", "    Other, 0x123, label: 'Synthetic dictionary payload'\n", "        more synthetic dictionary text\n",
               'REAL_SHOTS_DIAGNOSTIC {"event":"timeout","word":"plim","stage":"input","element":"query.input"}\n',
               "RealDictionaryShotsTests.swift:100: error: Multiple matching elements, label: 'Synthetic definition'\n"]
        result=''.join(value for line in lines if (value:=log.filter(line)))
        self.assertIn('swift:99: error: assertion failed',result);self.assertIn('element=query.input timeout=12s',result)
        self.assertIn('REAL_SHOTS_DIAGNOSTIC',result);self.assertIn('Multiple matching elements',result)
        self.assertNotIn('Synthetic',result);self.assertNotIn('more synthetic',result)
        self.assertNotIn('payload',log.filter("error: value: 'private payload first line\n"))
        self.assertIsNone(log.filter("payload continuation'\n"))
        self.assertIn('element=query.input',log.filter('REAL_SHOTS_DIAGNOSTIC element=query.input\n'))
    def testEarlyRunnerFailureReportsStageInsteadOfPretendingEveryWordWasTried(self):
        code,value,_=self.exercise(fail='early');self.assertEqual(code,1)
        self.assertEqual(value['screenshots'],[])
        self.assertTrue(all(row['reason']=='runner_incomplete_at_controls_wait' for row in value['results']))
    def testAttachmentCopyErrorRetainsFilenameAndOSErrorWithoutLosingSummary(self):
        original=shots.shutil.copyfile
        def denied(source,destination,*args,**kwargs):
            if Path(destination).name.endswith('.png'):raise PermissionError(13,'Permission denied')
            return original(source,destination,*args,**kwargs)
        with mock.patch.object(shots.shutil,'copyfile',side_effect=denied):
            code,value,_=self.exercise()
        self.assertEqual(code,1);self.assertTrue(all(row['reason']=='screenshot_write_failed' for row in value['results']))
        with tempfile.TemporaryDirectory() as directory:
            log=Path(directory)/'run.log';shots.diagnostic(log,'screenshot_write',PermissionError(13,'Permission denied'),'01-plim-detail-first.png')
            text=log.read_text();self.assertIn('Permission denied',text);self.assertIn('01-plim-detail-first.png',text);self.assertIn('"errno": 13',text)

    def testRealCommandRetainsFailureLocationAndPhaseWithoutDumpingUIValues(self):
        with tempfile.TemporaryDirectory() as directory:
            log=Path(directory)/'run.log'
            lines=["RealDictionaryShotsTests.swift:40: error: assertion failed: query.input timed out",'REAL_SHOTS_DIAGNOSTIC stage=input element=query.input',"Other, 0x123, label: 'Synthetic hidden body'",'Test Case example failed']
            code=shots.Desktop().command([sys.executable,'-c','print('+repr('\n'.join(lines))+')'],log,real_run=True)
            text=log.read_text();self.assertEqual(code,0);self.assertIn(lines[0],text);self.assertIn(lines[1],text);self.assertNotIn('Synthetic hidden body',text)
    def testRealScreenshotsUseElementStateWithoutAppRunnerFileWaits(self):
        runner=(APP/'RealDictionaryUITests/RealDictionaryShotsTests.swift').read_text()
        app='\n'.join((APP/path).read_text() for path in ['Sources/App/AppDelegate.swift','Sources/Panel/WordDetailView.swift','Sources/Panel/QueryView.swift'])
        for filename in ['real-dictionary-geometry.json','real-dictionary.json','dictionary-status.json']:
            self.assertNotIn(filename,runner);self.assertNotIn(filename,app)
        self.assertNotIn('Data(contentsOf:',runner)
        self.assertNotIn('FileManager.default.contents(',runner)
        self.assertNotIn('query.detail[value=ready]',runner)
        self.assertNotIn('offline_wait',runner)
        self.assertNotIn('realDictionaryReadiness',app)
        self.assertNotIn('ready:',runner)
        self.assertNotIn('loading:',app)

    def testOxfordQueryMatchesPassingRegularUITestLookupAndWaitAPI(self):
        runner=(APP/'RealDictionaryUITests/RealDictionaryShotsTests.swift').read_text()
        regular=(APP/'UITests/MacTranslatorUITests.swift').read_text()
        def lookup(source):
            match=re.search(r'private func element\(_ id: String,in parent: XCUIElement\? = nil\) -> XCUIElement \{([^}]+)\}',source)
            self.assertIsNotNone(match)
            return re.sub(r'\s+','',match[1])
        self.assertEqual(lookup(runner),lookup(regular))
        self.assertIn('element("query.detail.oxford",in: panel)',runner)
        self.assertIn('element("query.detail.oxford",in: panel).waitForExistence(timeout:',regular)
        self.assertIn('oxford.waitForExistence(timeout: Timeout.oxford)',runner)
        self.assertIn('oxford: TimeInterval = 10',runner)
        self.assertNotIn('require("query.detail.oxford",seconds: Timeout.oxford)',runner)
    def testAbsentOxfordKeepsFirstScreenAndSucceedsForEveryWord(self):
        code,value,console=self.exercise(fail='oxford_absent')
        self.assertEqual(code,0);self.assertTrue(value['script_success'])
        self.assertEqual(len(value['screenshots']),2)
        self.assertTrue(all(row['success'] and row['reason']=='oxford_absent' for row in value['results']))
        self.assertIn('plim：成功',console);self.assertIn('绒纸：成功',console)
