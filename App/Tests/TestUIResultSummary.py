"""Parser/runner plumbing tests with synthetic fixtures, not evidence of UI execution."""
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest

spec = importlib.util.spec_from_file_location('summary', Path(__file__).resolve().parents[1] / 'scripts/ui_test_summary.py')
summary = importlib.util.module_from_spec(spec)
spec.loader.exec_module(summary)

class SummaryTests(unittest.TestCase):
    def test_actual_xctest_log_failure_and_skip(self):
        text = """Test Case '-[Bundle.Example testFailure]' started.
/path/Test.swift:3: error: -[Bundle.Example testFailure] : expected useful diagnostic
Test Case '-[Bundle.Example testFailure]' failed (0.021 seconds).
/path/Test.swift:4: -[Bundle.Example testSkip] : Test skipped - dictionary unavailable
Test Case '-[Bundle.Example testSkip]' skipped (0.001 seconds).
Test Case '-[Bundle.Example testPass]' passed (0.002 seconds).
"""
        rows = summary.unit_results(text)
        self.assertEqual(rows['Example/testFailure']['status'], 'failed')
        self.assertIn('useful diagnostic', rows['Example/testFailure']['reason'])
        self.assertIn('dictionary unavailable', rows['Example/testSkip']['reason'])
        self.assertEqual(rows['Example/testPass']['status'], 'passed')
    def test_xcode_27_tree_failed_and_unrun_are_distinct(self):
        rows = summary.ui_results({'testNodes':[{'nodeType':'UI test bundle','name':'bundle','children':[
            {'nodeType':'Test Case','name':'testFailure()','nodeIdentifier':'Suite/testFailure()','result':'Failed','children':[{'nodeType':'Failure Message','name':'real failure'}]},
            {'nodeType':'Test Case','name':'testUnknown()','nodeIdentifier':'Suite/testUnknown()','result':'unknown'}]}]})
        self.assertEqual(rows['Suite/testFailure']['reason'],'real failure')
        self.assertEqual(rows['Suite/testUnknown']['status'],'not_run')
    def test_manifest_names_include_case_and_step_and_fallback(self):
        with tempfile.TemporaryDirectory() as directory:
            root=Path(directory); raw=root/'raw';raw.mkdir()
            (raw/'shot.png').write_bytes(b'synthetic fixture, not a real screenshot')
            (raw/'meta.json').write_text(json.dumps({'used_fallback_entry':True,'entry_attempts':[{'path':'fallback'}]}))
            manifest=[{'testIdentifier':'Suite/testMenu()','attachments':[
                {'exportedFileName':'shot.png','suggestedHumanReadableName':'menu-open'},
                {'exportedFileName':'meta.json','suggestedHumanReadableName':'ui-test-metadata.json'}]}]
            mapped=summary.collect_attachments(manifest,raw,root/'screenshots',root/'artifacts')
            self.assertIn('Suite_testMenu__menu-open',mapped['Suite/testMenu']['screenshots'][0])
            self.assertTrue(mapped['Suite/testMenu']['metadata']['used_fallback_entry'])
    def test_unit_failure_does_not_erase_ui_not_run_or_identity(self):
        with tempfile.TemporaryDirectory() as directory:
            app=Path(directory);(app/'Tests').mkdir();(app/'UITests').mkdir();(app/'build').mkdir()
            (app/'Tests/Test.swift').write_text('class Unit: XCTestCase {\n func testOne() {}\n}')
            (app/'UITests/Test.swift').write_text('class UI: XCTestCase {\n func testMenu() {}\n}')
            (app/'build/ui-unit-tests.log').write_text("Test Case '-[Unit testOne]' failed (0.01 seconds).")
            result=summary.summarize(app,1,0,None,'Automation Mode disabled','execute')
            self.assertEqual(result['overall_exit_code'],1)
            self.assertEqual(result['unit']['counts']['failed'],1)
            self.assertEqual(result['ui']['counts']['not_run'],1)
            self.assertEqual(result['tests'][-1]['application_identity'],'regular')
            self.assertIsNone(result['tests'][-1]['used_fallback_entry'])
            self.assertIn('accessory',result['menu_panel_identity_note'])
    def test_script_unit_failure_still_reaches_ui_build_and_summary(self):
        import os, shutil, subprocess
        with tempfile.TemporaryDirectory() as directory:
            app=Path(directory);(app/'scripts').mkdir();(app/'Tests').mkdir();(app/'UITests').mkdir();(app/'bin').mkdir()
            original=Path(__file__).resolve().parents[1]/'scripts'
            for name in ['ui-test.sh','ui_test_summary.py']: shutil.copy2(original/name,app/'scripts'/name)
            (app/'scripts/test.sh').write_text("#!/bin/bash\necho \"Test Case '-[Unit testOne]' failed (0.01 seconds).\"\nexit 1\n")
            (app/'Tests/T.swift').write_text('class Unit: XCTestCase {\nfunc testOne() {}\n}')
            (app/'UITests/T.swift').write_text('class UI: XCTestCase {\nfunc testMenu() {}\n}')
            command=app/'bin/xcodebuild';command.write_text('#!/bin/bash\necho UI_BUILD_REACHED\nexit 0\n');command.chmod(0o755)
            environment=dict(os.environ,PATH=str(app/'bin')+':'+os.environ['PATH'])
            executed=subprocess.run(['bash',str(app/'scripts/ui-test.sh'),'--build-only'],capture_output=True,text=True,env=environment)
            self.assertEqual(executed.returncode,1,executed.stderr)
            self.assertIn('UI_BUILD_REACHED',(app/'build/ui-test.log').read_text())
            result=json.loads((app/'build/ui-test-summary.json').read_text())
            self.assertEqual(result['unit']['counts']['failed'],1)
            self.assertEqual(result['ui']['build_exit_code'],0)
            self.assertEqual(result['ui']['counts']['not_run'],1)
    def test_passed_ui_cannot_mask_failed_units(self):
        from unittest.mock import patch
        from types import SimpleNamespace
        with tempfile.TemporaryDirectory() as directory:
            app=Path(directory);(app/'Tests').mkdir();(app/'UITests').mkdir();(app/'build').mkdir();(app/'build/ui-tests.xcresult').mkdir()
            (app/'Tests/T.swift').write_text('class Unit: XCTestCase {\nfunc testOne() {}\n}')
            (app/'UITests/T.swift').write_text('class UI: XCTestCase {\nfunc testMenu() {}\n}')
            (app/'build/ui-unit-tests.log').write_text("Test Case '-[Unit testOne]' failed (0.01 seconds).")
            tree={'testNodes':[{'nodeType':'Test Case','name':'testMenu()','nodeIdentifier':'UI/testMenu()','result':'Passed'}]}
            def export(*args,**kwargs):
                raw=app/'build/ui-attachments-raw'
                (raw/'metadata.json').write_text(json.dumps({'used_fallback_entry':False,'entry_attempts':[{'path':'optionZ','result':'passed'}]}))
                (raw/'manifest.json').write_text(json.dumps([{'testIdentifier':'UI/testMenu()','attachments':[{'exportedFileName':'metadata.json','suggestedHumanReadableName':'ui-test-metadata.json'}]}]))
                return SimpleNamespace(returncode=0)
            with patch.object(summary,'run_json',return_value=tree),patch.object(summary.subprocess,'run',side_effect=export):
                result=summary.summarize(app,1,0,0,'','execute')
            self.assertEqual(result['overall_exit_code'],1)
            self.assertEqual(result['ui']['counts']['passed'],1)
            self.assertEqual(result['unit']['counts']['failed'],1)
    def test_untrusted_attachment_path_is_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            root=Path(directory);raw=root/'raw';raw.mkdir();(root/'outside').write_text('fixture')
            with self.assertRaises(ValueError):
                summary.collect_attachments([{'testIdentifier':'S/testX','attachments':[{'exportedFileName':'../outside'}]}],raw,root/'s',root/'a')

if __name__ == '__main__': unittest.main()
