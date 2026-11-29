#!/usr/bin/env python3
"""Opt-in local dictionary screenshots; no real text/AX-tree logging or upload."""
from pathlib import Path
import argparse
import json
import os
import plistlib
import re
import shutil
import signal
import subprocess
import sys
import time

DEFAULT_WORDS = ['run','light','take','get','commit','打','行','长']
INSTALLED = '/Applications/MacTranslator.app'
TARGET = 'MacTranslatorRealShots'


def safe_line(line):
    return re.sub('s'+'k-'+r'''[^\s"'<>\\]*''','',line)


def patch_run(source, destination, config):
    """xctestrun(5): EnvironmentVariables supplies the test host, not App secrets."""
    root = source.parent
    def relocate(value):
        if isinstance(value,str):return value.replace('__TESTROOT__',str(root))
        if isinstance(value,list):return [relocate(v) for v in value]
        if isinstance(value,dict):return {k:relocate(v) for k,v in value.items()}
        return value
    value = relocate(plistlib.loads(source.read_bytes()))
    targets = []
    def visit(node):
        if isinstance(node,dict):
            if node.get('BlueprintName') == TARGET:
                node.setdefault('EnvironmentVariables',{}).update({'RUN_REAL_DICTIONARY_SHOTS':'1','REAL_DICTIONARY_SHOTS_CONFIGURATION':config.read_text(),'DEEPSEEK_API_KEY':''})
                node['SystemAttachmentLifetime']='keepNever';node['UserAttachmentLifetime']='keepAlways'
                node['ParallelizationEnabled']=False;targets.append(node)
            else:
                for child in node.values():visit(child)
        elif isinstance(node,list):
            for child in node:visit(child)
    visit(value)
    if len(targets)!=1:raise RuntimeError('shot_target_missing')
    destination.write_bytes(plistlib.dumps(value))


class RuntimeLogFilter:
    """Keep failures and their context, redact UI payloads / multiline AX dumps."""
    def __init__(self):self.tree=False
    def filter(self,line):
        line=safe_line(line)
        boundary=re.search(r"REAL_SHOTS_DIAGNOSTIC |\.swift:\d+|^Test Case |^Test Suite |^\s*Executed |^\*\* TEST|^\s*t = ",line)
        if boundary:self.tree=False
        marker=re.search(r'(?:Element subtree|Accessibility (?:tree|hierarchy)|Path to [Ee]lement|Query chain|Attributes):',line)
        if marker:
            self.tree=True
            # Keep any assertion message preceding the dump, never the dump itself.
            prefix=line[:marker.start()].rstrip()
            return prefix+' [accessibility payload omitted]\n' if boundary and prefix else None
        if self.tree:return None
        if re.match(r"\s*(?:[→↳{}]|(?:Application|Window|Dialog|Group|Other|StaticText|TextField|Button|ScrollView|MenuBarItem),?\s*(?:0x|\{))",line):return None
        opening=re.search(r"(?i)\b(?:label|value|title|placeholderValue):\s*(['\"])",line)
        if opening and opening[1] not in line[opening.end():]:self.tree=True
        line=re.sub(r"(?i)\b(label|value|title|placeholderValue):\s*(?:'[^']*(?:'|$)|\"[^\"]*(?:\"|$))",r'\1: <redacted>',line)
        return line


def diagnostic(log,stage,error=None,filename=None):
    value={'event':'driver_failure','stage':stage}
    if filename:value['filename']=filename
    if isinstance(error,OSError):value.update(error_type=type(error).__name__,errno=error.errno,message=error.strerror or type(error).__name__)
    elif error:value.update(error_type=type(error).__name__,message=str(error).splitlines()[0] if str(error) else type(error).__name__)
    line='REAL_SHOTS_DIAGNOSTIC '+json.dumps(value,ensure_ascii=False,sort_keys=True)+'\n'
    try:
        with log.open('a') as stream:stream.write(safe_line(line))
    except OSError:pass
    print(safe_line(line),end='')


def collect_attachments(raw,output,log):
    """Copy only our explicit PNGs and the latest safe index; never AX attachments."""
    manifest=json.loads((raw/'manifest.json').read_text())
    files={}
    for test in manifest:
        for item in test.get('attachments',[]):
            name=item.get('suggestedHumanReadableName','')
            name=re.sub(r'_\d+_[0-9A-Fa-f-]{36}(?=\.(?:png|json)$)','',name)
            if name.endswith('.png.png') or name.endswith('.json.json'):name=name.rsplit('.',1)[0]
            if not name.startswith('real-shot'):continue
            source=(raw/item['exportedFileName']).resolve()
            if not source.is_relative_to(raw.resolve()) or not source.is_file():raise ValueError('attachment_path_invalid')
            files[name]=source
    journals=sorted(name for name in files if re.fullmatch(r'real-shots-index-\d{6}\.json',name))
    if not journals:raise ValueError('runner_index_missing')
    value=json.loads(files[journals[-1]].read_text())
    for shot in value.get('screenshots',[]):
        name=shot.get('filename','')
        if Path(name).name!=name or not name.endswith('.png'):raise ValueError('shot_filename_invalid')
        source=files.get('real-shot-'+name)
        if source:
            try:shutil.copyfile(source,output/name)
            except OSError as error:
                diagnostic(log,'screenshot_write',error,name)
                for row in value.get('results',[]):
                    if row.get('word')==shot.get('word'):row.update(success=False,reason='screenshot_write_failed')
    try:(output/'index.json').write_text(json.dumps(value,ensure_ascii=False,indent=2))
    except OSError as error:
        diagnostic(log,'index_write',error,'index.json');raise


def export_attachments(desktop,bundle,run,output):
    raw=run/'attachments'
    if raw.exists():shutil.rmtree(raw)
    code=desktop.command(['xcrun','xcresulttool','export','attachments','--path',str(bundle),'--output-path',str(raw),'--filter','real-shot*'],run/'export.log')
    if code!=0:raise RuntimeError('attachment_export_failed')
    collect_attachments(raw,output,run/'run.log')


class Desktop:
    def processes(self):
        result = subprocess.run(['/bin/ps','-axo','pid=,comm='],capture_output=True,text=True,check=True)
        rows=[]
        for line in result.stdout.splitlines():
            pieces=line.strip().split(None,1)
            if len(pieces)==2 and pieces[0].isdigit():rows.append((int(pieces[0]),pieces[1]))
        return rows
    def installed_running(self):
        return any(path==INSTALLED+'/Contents/MacOS/MacTranslator' for _,path in self.processes())
    def stop(self, paths):
        for pid,path in self.processes():
            if path in paths:
                try:os.kill(pid,signal.SIGTERM)
                except ProcessLookupError:pass
        for _ in range(100):
            if not any(path in paths for _,path in self.processes()):return
            time.sleep(0.05)
        remaining=[(pid,path) for pid,path in self.processes() if path in paths]
        for pid,path in remaining:
            if path!=INSTALLED+'/Contents/MacOS/MacTranslator':
                try:os.kill(pid,signal.SIGKILL)
                except ProcessLookupError:pass
        if any(path in paths for _,path in self.processes()):raise RuntimeError('app_stop_timeout')
    def restore(self):
        return subprocess.run(['/usr/bin/open',INSTALLED],capture_output=True).returncode==0
    def command(self, arguments, log, real_run=False):
        child=dict(os.environ)
        for key in ['DEEPSEEK_API_KEY','CLOUDFLARE_API_TOKEN','CLOUDFLARE_API_KEY','CF_API_TOKEN','CF_API_KEY']:child.pop(key,None)
        process=subprocess.Popen(arguments,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,env=child,text=True,errors='replace',start_new_session=True)
        try:
            with log.open('w') as out:
                inside=False;runtime_filter=RuntimeLogFilter()
                for raw in process.stdout:
                    line=safe_line(raw)
                    if re.match(r'\s*Environment:\s*\{',line):inside=True;continue
                    if inside:
                        if line.strip()=='}':inside=False
                        continue
                    if re.match(r'\s*export\s+\w+=',line):continue
                    if real_run:line=runtime_filter.filter(line)
                    if line:out.write(line);out.flush()
            return process.wait()
        except BaseException:
            try:os.killpg(process.pid,signal.SIGTERM);process.wait(timeout=5)
            except (ProcessLookupError,subprocess.TimeoutExpired):
                if process.poll() is None:os.killpg(process.pid,signal.SIGKILL);process.wait()
            raise


def execute(app, words, desktop=None):
    desktop=desktop or Desktop()
    output=app/'build/real-shots';run=app/'build/real-shots-run'
    binary=str(app/'build/DerivedData/Build/Products/Debug/MacTranslator.app/Contents/MacOS/MacTranslator')
    runner=str(app/'build/DerivedData/Build/Products/Debug/MacTranslatorRealShots-Runner.app/Contents/MacOS/MacTranslatorRealShots-Runner')
    was_running=False
    status=1;reason='setup_failed';valid_output=False;apps_stopped=False;export_attempted=False
    bundle=run/'result.xcresult'
    results=[{'word':word,'success':False,'reason':'not_run','fallback':False} for word in words]
    try:
        was_running=desktop.installed_running()
        expected=app.resolve()/'build'
        if output.is_symlink() or run.is_symlink() or output.parent.resolve()!=expected:raise RuntimeError('unsafe_output')
        if output.exists():shutil.rmtree(output)
        output.mkdir(parents=True);run.mkdir(parents=True,exist_ok=True);valid_output=True
        (output/'index.json').write_text(json.dumps({'screenshots':[],'results':results},ensure_ascii=False,indent=2))
        apps_stopped=True
        desktop.stop([binary,runner,INSTALLED+'/Contents/MacOS/MacTranslator'])
        config=run/'configuration.json';config.write_text(json.dumps({'words':words},ensure_ascii=False))
        base=['xcodebuild','-hideShellScriptEnvironment','-project',str(app/'MacTranslator.xcodeproj'),'-scheme',TARGET,'-configuration','Debug','-derivedDataPath',str(app/'build/DerivedData'),'-destination','platform=macOS,arch=arm64','-parallel-testing-enabled','NO']
        reason='build_failed'
        if desktop.command(base+['build-for-testing'],run/'build.log')!=0:return 1
        reason='test_configuration_failed'
        products=app/'build/DerivedData/Build/Products'
        candidates=sorted(products.glob('*RealShots*.xctestrun'),key=lambda p:p.stat().st_mtime,reverse=True)
        if not candidates:raise RuntimeError(reason)
        prepared=run/'shots.xctestrun';patch_run(candidates[0],prepared,config)
        bundle=run/'result.xcresult'
        if bundle.exists():shutil.rmtree(bundle)
        reason='runner_incomplete'
        code=desktop.command(['xcodebuild','-hideShellScriptEnvironment','-xctestrun',str(prepared),'-destination','platform=macOS,arch=arm64','-parallel-testing-enabled','NO','-resultBundlePath',str(bundle),'test-without-building'],run/'run.log',real_run=True)
        export_attempted=True
        export_attachments(desktop,bundle,run,output)
        index=json.loads((output/'index.json').read_text())
        reason='runner_incomplete_at_'+index.get('active_stage','unknown')
        recorded=index.get('results',[])
        results=[recorded[i] if i<len(recorded) and recorded[i].get('word')==word else {'word':word,'success':False,'reason':reason,'fallback':False} for i,word in enumerate(words)]
        for i,row in enumerate(results):
            valid=any(shot.get('word')==row['word'] and str(shot.get('filename','')).startswith(f'{i+1:02d}-') and Path(shot.get('filename','')).name==shot.get('filename') and (output/shot['filename']).is_file() for shot in index.get('screenshots',[]))
            if row.get('success') and not valid:row.update(success=False,reason='screenshot_missing')
        index['results']=results;(output/'index.json').write_text(json.dumps(index,ensure_ascii=False,indent=2))
        status=0 if code==0 and all(row.get('success') is True for row in results) else 1
        return status
    except (KeyboardInterrupt,SystemExit):reason='interrupted';return 130
    except Exception as error:
        reason='script_failed'
        if valid_output:diagnostic(run/'run.log','script',error)
        return 1
    finally:
        try:
            if apps_stopped:desktop.stop([binary,runner])
        except Exception:pass
        if valid_output and bundle.exists() and not export_attempted:
            try:export_attachments(desktop,bundle,run,output)
            except Exception as error:diagnostic(run/'run.log','attachment_export',error)
        try:restored=not was_running or desktop.restore()
        except Exception:restored=False
        # Cleanup errors must not prevent the final directory / per-word summary.
        cleanup_ok=True
        try:
            if valid_output and not run.is_symlink():
                for artifact in [bundle,run/'attachments']:
                    if artifact.is_dir():shutil.rmtree(artifact)
        except OSError:cleanup_ok=False
        if valid_output:
            try:index=json.loads((output/'index.json').read_text())
            except (OSError,ValueError):index={'screenshots':[]}
            recorded=index.get('results',[])
            final=[]
            for i,word in enumerate(words):
                row=recorded[i] if i<len(recorded) and recorded[i].get('word')==word else results[i]
                if row.get('reason')=='not_run':row={**row,'reason':reason}
                final.append(row)
            index.update(results=final,restored_installed_app=was_running and restored,installed_app_was_running=was_running,script_success=status==0 and restored and cleanup_ok)
            try:(output/'index.json').write_text(json.dumps(index,ensure_ascii=False,indent=2))
            except OSError as error:diagnostic(run/'run.log','index_write',error,'index.json')
            results=final
        print('截图目录：'+str(output))
        for row in results:
            if row.get('reason')=='not_run':row['reason']=reason
            print(row['word']+'：'+('成功（开源词典兜底）' if row.get('success') and row.get('fallback') else '成功' if row.get('success') else '失败（'+row.get('reason',reason)+'）'))
        if status!=0:print('截图流程未完全成功，请检查逐词结果。')
        if was_running:print('正式版已恢复。' if restored else '正式版恢复失败，请手动打开 '+INSTALLED)
        if not cleanup_ok:print('临时测试结果清理失败，请删除 App/build/real-shots-run/result.xcresult。')
        if not restored:raise RuntimeError('installed_app_restore_failed')
        if not cleanup_ok:raise RuntimeError('shot_cleanup_failed')


def main():
    parser=argparse.ArgumentParser(description='本机真实词典逐屏截图；默认 run light take get commit 打 行 长')
    parser.add_argument('words',nargs='*');args=parser.parse_args()
    words=args.words or DEFAULT_WORDS
    if any(not word.strip() or len(word)>120 or any(ord(c)<32 for c in word) or 's'+'k-' in word for word in words):parser.error('invalid_word')
    def interrupted(_signal,_frame):raise KeyboardInterrupt()
    signal.signal(signal.SIGINT,interrupted);signal.signal(signal.SIGTERM,interrupted)
    try:return execute(Path(__file__).resolve().parents[1],words)
    except Exception:print('截图脚本未能完成退出恢复，请检查 index.json。');return 1

if __name__=='__main__':sys.exit(main())
