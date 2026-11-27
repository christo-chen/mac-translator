#!/usr/bin/env python3
"""Build and verify a local Release ZIP; never publishes or notarizes."""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
from urllib.parse import urlsplit
import zipfile

APP = Path(__file__).resolve().parents[1]
DEBUG_MARKERS = ['-UITestMode','-UITestFundingNotice','-ForceMacOS26Paths','test.controls','UITestTransport','UITestDictionaryFixtures','ClosedUnitTestTransport']


def run(*args):
    result=subprocess.run(args,capture_output=True)
    if result.returncode: raise RuntimeError('Release verification command failed: '+str(args[0]))
    return result.stdout.decode('utf-8','replace')


def build(arguments,log):
    permitted={'CODE_SIGN_IDENTITY','CODE_SIGN_STYLE','DEVELOPMENT_TEAM','AI_PROXY_BASE_URL'}
    if any(argument.split('=',1)[0] not in permitted or '=' not in argument for argument in arguments):
        raise RuntimeError('Use only signing or AI_PROXY_BASE_URL build-setting overrides.')
    child=dict(os.environ);child['TRANSLATOR_CONFIGURATION']='Release'
    for key in ['DEEPSEEK_API_KEY','CLOUDFLARE_API_TOKEN','CLOUDFLARE_API_KEY','CF_API_TOKEN','CF_API_KEY']:child.pop(key,None)
    process=subprocess.Popen(['bash',str(APP/'scripts/build.sh'),*arguments],stdout=subprocess.PIPE,stderr=subprocess.STDOUT,env=child,text=True,errors='replace')
    block=False
    with log.open('w') as output:
        for line in process.stdout:
            if re.match(r'\s*Environment:\s*\{',line):block=True;continue
            if block:
                if line.strip()=='}':block=False
                continue
            if re.match(r'\s*export\s+\w+=',line) or re.match(r'\s*(?:DEVELOPMENT_TEAM|CODE_SIGN_IDENTITY)\s*=',line):continue
            if 'Signing Identity:' in line:continue
            output.write(re.sub('s'+'k-'+r'''[^\s"'<>\\]*''','',line));output.flush()
    if process.wait():raise RuntimeError('Release build failed; inspect App/build/release/build.log.')


def main(arguments):
    output=APP/'build/release';output.mkdir(parents=True,exist_ok=True)
    print('Building Release; filtered log: App/build/release/build.log',flush=True)
    build(arguments,output/'build.log')
    product=APP/'build/DerivedData/Build/Products/Release/MacTranslator.app'
    info=plistlib.loads((product/'Contents/Info.plist').read_bytes())
    version=info['CFBundleShortVersionString'];number=info['CFBundleVersion'];minimum=info['LSMinimumSystemVersion']
    config=(APP/'Config/Base.xcconfig').read_text()
    for key,value in [('MARKETING_VERSION',version),('CURRENT_PROJECT_VERSION',number),('MACOSX_DEPLOYMENT_TARGET',minimum)]:
        match=re.search(r'^'+key+r'\s*=\s*(\S+)\s*$',config,re.M)
        if not match or match[1]!=value:raise RuntimeError('Release version settings do not match Base.xcconfig.')
    executable=product/'Contents/MacOS'/info['CFBundleExecutable']
    architecture=run('lipo','-archs',str(executable)).strip()
    if architecture!='arm64':raise RuntimeError('Release must contain only arm64.')
    if re.findall(r'\bminos\s+(\S+)',run('otool','-l',str(executable)))!=[minimum]:raise RuntimeError('Mach-O minimum system version mismatch.')
    binary=executable.read_bytes()
    if any(marker.encode() in binary for marker in DEBUG_MARKERS):raise RuntimeError('DEBUG test entry found in Release binary.')
    if re.search(rb'/Users/[A-Za-z0-9._-]+(?:/|\b)',binary):raise RuntimeError('Personal home path found in Release binary; packaging refused.')
    if any(p.name in ('Tests','UITests','Fixtures') or p.name in ('Oxford'+'Detail.json','Oxford'+'Chinese.json') for p in product.rglob('*')):
        raise RuntimeError('Test fixtures must not be included in the Release bundle.')
    run('codesign','--verify','--deep','--strict',str(product))
    details=subprocess.run(['codesign','-dv','--verbose=2',str(product)],capture_output=True,text=True)
    if details.returncode:raise RuntimeError('Cannot inspect Release signature.')
    signature='ad-hoc (verified)' if 'Signature=adhoc' in details.stderr else 'certificate signature (verified)'
    proxy=info.get('AIProxyBaseURL','')
    if proxy:
        url=urlsplit(proxy)
        if url.scheme!='https' or not url.hostname or url.username or url.password or url.query or url.fragment:raise RuntimeError('Invalid public proxy configuration; address withheld.')
        print('将使用此中转地址（仅域名）：'+url.hostname)
    else:print('Free AI proxy: not configured; personal API key required.')
    metadata=json.loads((product/'Contents/Resources/Licenses/build-info.json').read_text())
    if not metadata:raise RuntimeError('Dictionary provenance metadata missing.')
    for source,target in [('LICENSE','APP-MIT.txt'),('THIRD_PARTY_NOTICES.md','THIRD_PARTY_NOTICES.md')]:
        if (APP.parent/source).read_bytes()!=(product/'Contents/Resources/Licenses'/target).read_bytes():
            raise RuntimeError('Bundled distribution notices differ from their canonical source.')
    archive=output/('MacTranslator-'+version+'.zip');temporary=archive.with_suffix('.zip.tmp')
    try:
        run('ditto','-c','-k','--sequesterRsrc','--keepParent',str(product),str(temporary))
        with zipfile.ZipFile(temporary) as z:
            if z.testzip() is not None or not any(name.startswith('MacTranslator.app/Contents/') for name in z.namelist()):raise RuntimeError('ZIP integrity check failed.')
        temporary.replace(archive)
    finally:temporary.unlink(missing_ok=True)
    digest=hashlib.sha256(archive.read_bytes()).hexdigest()
    checksum=archive.with_suffix('.zip.sha256');checksum.write_text(digest+'  '+archive.name+'\n')
    summary={'version':version,'build':number,'minimum_macos':minimum,'architecture':architecture,'signature':signature,'debug_markers_found':False,'notarized':False,'zip':archive.name,'sha256':digest}
    (output/'verification.json').write_text(json.dumps(summary,indent=2)+'\n')
    print('macOS '+minimum+'+ | '+architecture+' | '+signature+' | not notarized')
    print('Created App/build/release/'+archive.name+' and '+checksum.name)


if __name__=='__main__':
    try:main(sys.argv[1:])
    except (OSError,ValueError,KeyError,RuntimeError,zipfile.BadZipFile) as error:
        print(str(error) if isinstance(error,RuntimeError) else 'Packaging failed; inspect local artifacts and configuration.',file=sys.stderr);sys.exit(1)
