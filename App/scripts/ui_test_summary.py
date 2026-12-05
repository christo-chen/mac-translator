#!/usr/bin/env python3
"""Summarize actual XCTest output / Xcode 27 xcresult JSON (schema 0.4.0).

Missing execution is always not_run, never passed. No third-party modules.
"""
from pathlib import Path
import argparse
import json
import re
import shutil
import subprocess
from collections import Counter

IDENTITY_NOTE = '菜单栏面板相关 UI 测试在测试模式的普通 App（regular、有 Dock 图标）身份下运行，与正式版 accessory 身份不同。'


def declared_tests(directory, configuration="Debug"):
    result = []
    for source in sorted(directory.glob('*.swift')):
        current = None
        active = [True]
        for line in source.read_text().splitlines():
            directive = line.strip()
            if directive.startswith('#if '):
                condition = directive[4:]
                enabled = {'APP_STORE': configuration == 'AppStore', '!APP_STORE': configuration != 'AppStore'}.get(condition, True)
                active.append(active[-1] and enabled)
            elif directive == '#else':
                active[-1] = active[-2] and not active[-1]
            elif directive == '#endif':
                active.pop()
            if not active[-1]:
                continue
            declaration = re.search(r'class\s+(\w+)\s*:\s*XCTestCase', line)
            if declaration:
                current = declaration.group(1)
            method = re.search(r'func\s+(test\w+)\s*\(', line)
            if current and method:
                result.append(current + '/' + method.group(1))
    return result


def canonical(identifier):
    # xcresult identifiers can include a target prefix, xctest scheme URL, and ().
    pieces = identifier.rstrip('/').split('/')
    method = next((p.split('(')[0] for p in reversed(pieces) if p.startswith('test')), None)
    if method:
        index = next(i for i, p in enumerate(pieces) if p.startswith(method))
        return pieces[index - 1].split('.')[-1] + '/' + method
    match = re.search(r'-\[(?:\w+\.)?(\w+) (test\w+)\]', identifier)
    return '/'.join(match.groups()) if match else identifier


def unit_results(text):
    rows = {}
    for match in re.finditer(r"Test Case '(-\[[^\]]+\])' (passed|failed|skipped) \(([\d.]+) seconds\)", text):
        case = canonical(match.group(1))
        rows[case] = dict(id=case, status=match.group(2), duration_seconds=float(match.group(3)), reason=None, screenshots=[])
    for line in text.splitlines():
        if 'error:' not in line and 'Test skipped' not in line:
            continue
        case_match = re.search(r'-\[(?:\w+\.)?(\w+) (test\w+)\]', line)
        if not case_match:
            continue
        case = '/'.join(case_match.groups())
        if case in rows:
            # Keep actual failure / skip text, excluding verbose build environment dumps.
            rows[case]['reason'] = (rows[case]['reason'] + '\n' if rows[case]['reason'] else '') + line
    return rows


def message_nodes(node):
    messages = []
    if node.get('nodeType') in ('Failure Message', 'Skip Message', 'Runtime Warning'):
        messages.append(node.get('details') or node.get('name', ''))
    for child in node.get('children', []):
        messages.extend(message_nodes(child))
    return messages


def ui_results(tree):
    rows = {}
    def visit(node):
        if node.get('nodeType') == 'Test Case':
            identifier = node.get('nodeIdentifier') or node.get('nodeIdentifierURL') or node.get('name', '')
            case = canonical(identifier)
            result = node.get('result', 'unknown')
            status = {'Passed': 'passed', 'Failed': 'failed', 'Skipped': 'skipped', 'Expected Failure': 'expected_failure'}.get(result, 'not_run')
            rows[case] = dict(id=case, status=status, duration_seconds=node.get('durationInSeconds'), reason='\n'.join(message_nodes(node)) or None, screenshots=[], xcresult_identifier=node.get('nodeIdentifierURL') or identifier)
        for child in node.get('children', []):
            visit(child)
    for node in tree.get('testNodes', []):
        visit(node)
    return rows


def safe_name(value):
    return re.sub(r'[^\w.-]+', '_', value, flags=re.UNICODE).strip('._')[:140] or 'attachment'


def collect_attachments(manifest, raw, screenshots, artifacts):
    mapped = {}
    for test in manifest:
        case = canonical(test['testIdentifier'])
        info = mapped.setdefault(case, dict(screenshots=[], artifacts=[], metadata=None))
        for index, attachment in enumerate(test.get('attachments', [])):
            source = (raw / attachment['exportedFileName']).resolve()
            if not source.is_relative_to(raw.resolve()) or not source.is_file():
                raise ValueError('附件路径不存在或超出导出目录')
            suggested = attachment.get('suggestedHumanReadableName', source.name)
            name = safe_name(case) + '__' + safe_name(suggested) + '__' + str(index) + source.suffix
            is_image = source.suffix.lower() in {'.png', '.jpeg', '.jpg', '.heic', '.tiff'}
            destination = (screenshots if is_image else artifacts) / name
            destination.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(source, destination)
            info['screenshots' if is_image else 'artifacts'].append(str(destination))
            if 'ui-test-metadata' in suggested:
                info['metadata'] = json.loads(source.read_text())
    return mapped


def run_json(arguments, log):
    completed = subprocess.run(arguments, capture_output=True, text=True)
    with log.open('a') as output:
        output.write('\n$ ' + ' '.join(arguments) + '\n' + completed.stderr)
    if completed.returncode:
        raise RuntimeError('xcresulttool 退出 ' + str(completed.returncode) + ': ' + completed.stderr.strip()[:1000])
    return json.loads(completed.stdout)


def counts(rows):
    values = Counter(r['status'] for r in rows)
    return {'total': len(rows), **{key: values[key] for key in ('passed', 'failed', 'skipped', 'not_run', 'expected_failure')}}


def summarize(app, unit_exit, ui_build_exit, ui_exit, reason, mode, configuration="Debug"):
    build = app / 'build'
    log = build / 'ui-test.log'
    rows_unit = unit_results((build / 'ui-unit-tests.log').read_text(errors='replace') if (build / 'ui-unit-tests.log').exists() else '')
    infrastructure = []
    rows_ui = {}
    bundle = build / 'ui-tests.xcresult'
    attachments = {}
    if bundle.exists():
        try:
            tree = run_json(['xcrun','xcresulttool','get','test-results','tests','--path',str(bundle)], log)
            (build / 'ui-result-tests.json').write_text(json.dumps(tree,ensure_ascii=False,indent=2))
            rows_ui = ui_results(tree)
            # Details retain the failing activity/skip message even when the tree only says Failed.
            for row in rows_ui.values():
                if row['status'] in ('failed', 'skipped'):
                    detail = run_json(['xcrun','xcresulttool','get','test-results','test-details','--path',str(bundle),'--test-id',row['xcresult_identifier']],log)
                    messages = [message for run in detail.get('testRuns', []) for message in message_nodes(run)]
                    row['reason'] = '\n'.join(dict.fromkeys(messages)) or row['reason']
            raw = build / 'ui-attachments-raw'
            raw.mkdir(exist_ok=True)
            command = ['xcrun','xcresulttool','export','attachments','--path',str(bundle),'--output-path',str(raw)]
            with log.open('a') as output:
                exported = subprocess.run(command,stdout=output,stderr=output)
            if exported.returncode:
                raise RuntimeError('xcresulttool 导出附件失败，详见 ui-test.log')
            manifest = json.loads((raw / 'manifest.json').read_text())
            attachments = collect_attachments(manifest, raw, build / 'ui-screenshots', build / 'ui-artifacts')
        except (OSError, ValueError, RuntimeError, KeyError, TypeError) as error:
            infrastructure.append(str(error))
    for case in declared_tests(app / 'Tests', configuration):
        rows_unit.setdefault(case,dict(id=case,status='not_run',duration_seconds=None,reason='单元测试未执行（构建/运行失败），见 ui-unit-tests.log',screenshots=[]))
    for case in declared_tests(app / 'UITests', configuration):
        rows_ui.setdefault(case,dict(id=case,status='not_run',duration_seconds=None,reason=reason or 'UI 测试未执行或未返回结果，见 ui-test.log',screenshots=[]))
    for row in rows_unit.values():
        row['suite'] = 'unit'
        if row['status'] == 'failed' and not row['reason']:
            row['reason'] = '单元测试失败，见 ui-unit-tests.log'
    for row in rows_ui.values():
        info = attachments.get(row['id'], {})
        metadata = info.get('metadata') or {}
        row.update(suite='ui',application_identity='regular',production_identity='accessory',identity_note=IDENTITY_NOTE,test_mode=True,
                   used_fallback_entry=metadata.get('used_fallback_entry'),entry_attempts=metadata.get('entry_attempts', []),screenshots=info.get('screenshots', []),artifacts=info.get('artifacts', []),runtime_metadata=metadata or None)
        if row['status'] == 'failed' and not row['reason']:
            row['reason'] = 'UI 测试失败，详细活动见 xcresult 与 ui-test.log'
        if row['status'] == 'passed' and not metadata:
            infrastructure.append(row['id'] + ': 已执行但缺少运行元数据，后备入口状态未知')
    unit = sorted(rows_unit.values(),key=lambda r:r['id'])
    ui = sorted(rows_ui.values(),key=lambda r:r['id'])
    execution_ok = unit_exit == 0 and ui_build_exit == 0 and ui_exit == 0
    result_ok = bool(unit) and bool(ui) and all(r['status'] in ('passed','skipped','expected_failure') for r in unit+ui)
    success = execution_ok and result_ok and not infrastructure
    value = dict(schema_version=1,overall_result='passed' if success else 'failed_or_incomplete',overall_exit_code=0 if success else 1,
                 application_identity='regular',production_identity='accessory',menu_panel_identity_note=IDENTITY_NOTE,mode=mode,configuration=configuration,
                 unit=dict(exit_code=unit_exit,counts=counts(unit)),ui=dict(build_exit_code=ui_build_exit,exit_code=ui_exit,not_run_reason=reason or None,counts=counts(ui)),
                 counts=counts(unit+ui),tests=unit+ui,infrastructure_errors=infrastructure,
                 files=dict(log=str(log),unit_log=str(build/'ui-unit-tests.log'),result_bundle=str(bundle) if bundle.exists() else None,screenshots=str(build/'ui-screenshots')))
    (build / 'ui-test-summary.json').write_text(json.dumps(value,ensure_ascii=False,indent=2)+'\n')
    return value


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--app-dir',type=Path,required=True)
    parser.add_argument('--unit-exit',type=int,required=True)
    parser.add_argument('--ui-build-exit',type=int,required=True)
    parser.add_argument('--ui-exit',type=int)
    parser.add_argument('--ui-reason',default='')
    parser.add_argument('--mode',default='execute')
    parser.add_argument("--configuration", choices=["Debug", "AppStore"], default="Debug")
    args=parser.parse_args()
    result=summarize(args.app_dir.resolve(),args.unit_exit,args.ui_build_exit,args.ui_exit,args.ui_reason,args.mode,args.configuration)
    c=result['counts']
    print(f"总计 {c['total']}：通过 {c['passed']}，失败 {c['failed']}，跳过 {c['skipped']}，未运行 {c['not_run']}")
    print('结果：'+str(args.app_dir.resolve()/'build/ui-test-summary.json'))
    print('日志：'+result['files']['log']+'；截图：'+result['files']['screenshots'])
    return result['overall_exit_code']

if __name__ == '__main__':
    raise SystemExit(main())
